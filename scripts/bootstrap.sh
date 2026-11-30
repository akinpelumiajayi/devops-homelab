#!/usr/bin/env bash
# One command from a fresh Ubuntu box to a running homelab.
#   curl -sL https://raw.githubusercontent.com/akinpelumiajayi/devops-homelab/main/scripts/bootstrap.sh | bash
set -euo pipefail

REPO="${REPO:-https://github.com/akinpelumiajayi/devops-homelab.git}"
DIR="${DIR:-$HOME/devops-homelab}"

sudo apt-get update -q
sudo apt-get install -y -q git python3-pip python3-venv make
python3 -m pip install --user --break-system-packages -q ansible

[[ -d "$DIR" ]] || git clone "$REPO" "$DIR"
cd "$DIR"

make provision

if [[ -z "${TF_VAR_grafana_admin_password:-}" ]]; then
  TF_VAR_grafana_admin_password="$(openssl rand -base64 18)"
  export TF_VAR_grafana_admin_password
  echo "Generated Grafana admin password: $TF_VAR_grafana_admin_password"
fi

# The docker group membership from Ansible applies to new sessions, so use sg here.
sg docker -c "make up"
echo "Done. Run 'make status' to see the cluster."
