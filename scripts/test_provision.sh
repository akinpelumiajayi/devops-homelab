#!/usr/bin/env bash
# Run the provisioning playbook on a clean Ubuntu container, twice:
#   1. from a fresh install, which must succeed
#   2. again, which must report changed=0 (idempotency)
#
#   ./scripts/test_provision.sh               # ubuntu:24.04
#   ./scripts/test_provision.sh ubuntu:22.04
#
# Covers the path `make provision-wsl` takes: common, k8s_tools and homelab. The docker
# and firewall roles need systemd and a host firewall, which a container cannot provide.
set -euo pipefail

SKIP_TAGS="docker,firewall,deploy"

if [[ "${1:-}" != "--inside" ]]; then
  image="${1:-ubuntu:24.04}"
  repo="$(cd "$(dirname "$0")/.." && pwd)"
  echo "Provisioning test on a clean $image container"
  # --privileged lets the sysctl task write /proc/sys, as it would on a real host.
  exec docker run --rm --privileged -e USER=root -v "$repo:/src:ro" "$image" \
    bash /src/scripts/test_provision.sh --inside
fi

# ---------- inside the container ----------
export DEBIAN_FRONTEND=noninteractive
# shellcheck source=/dev/null
. /etc/os-release

echo "::group::Install Ansible the way the README says ($PRETTY_NAME)"
apt-get update -qq
apt-get install -y -qq sudo >/dev/null
# A real host sets the timezone through systemd's timedatectl. A container has no systemd,
# so the module falls back to hwclock, which 24.04 moved into util-linux-extra.
apt-get install -y -qq util-linux-extra >/dev/null 2>&1 || true
if [[ "$VERSION_ID" == "22.04" ]]; then
  # 22.04's apt Ansible (2.10) predates deb822_repository, so the README uses pip there.
  apt-get install -y -qq python3-pip >/dev/null
  python3 -m pip install --quiet ansible-core
else
  apt-get install -y -qq ansible >/dev/null
fi
ansible --version | head -1
echo "::endgroup::"

# Regression: a HashiCorp source added by following HashiCorp's own install docs, with a
# different Signed-By than the role's. apt refused every source once both existed.
echo "deb [signed-by=/usr/share/keyrings/hashicorp.gpg] https://apt.releases.hashicorp.com $VERSION_CODENAME main" \
  > /etc/apt/sources.list.d/hashicorp.list

# Only the playbook is needed. Copying the whole tree would drag in local virtualenvs.
cp -R /src/ansible /work
cd /work
ansible-galaxy collection install -r requirements.yml >/dev/null

run() {
  # Keep going on failure: the checks below report what went wrong.
  ansible-playbook site.yml -l local --skip-tags "$SKIP_TAGS" | tee "/tmp/$1.log" || true
  grep -E '^local +:' "/tmp/$1.log" | tail -1 | sed "s/^/RECAP $1: /"
}

echo "::group::Run 1: fresh install"
run first
echo "::endgroup::"

echo "::group::Run 2: idempotency"
run second
echo "::endgroup::"

status=0
grep -Eq 'failed=0' <(grep -E '^local +:' /tmp/first.log) || { echo "FAIL: first run had failures"; status=1; }
grep -Eq 'changed=0 +unreachable=0 +failed=0' <(grep -E '^local +:' /tmp/second.log) \
  || { echo "FAIL: second run changed something, so the playbook is not idempotent"; status=1; }
[[ ! -e /etc/apt/sources.list.d/hashicorp.list ]] || { echo "FAIL: legacy hashicorp.list still present"; status=1; }
for tool in kubectl kind helm terraform kubectl-argo-rollouts cosign kubeseal; do
  command -v "$tool" >/dev/null || { echo "FAIL: $tool not installed"; status=1; }
done

[[ $status -eq 0 ]] && echo "PASS: clean install works and a second run changes nothing"
exit $status
