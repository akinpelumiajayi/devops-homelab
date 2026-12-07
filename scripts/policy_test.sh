#!/usr/bin/env bash
# Prove the admission policies in platform/policies do what they claim, using server-side
# dry runs: nothing is created, but every admission webhook and policy is evaluated.
#
#   ./scripts/policy_test.sh            # against the current kubectl context
#
# Needs Kyverno running and platform/policies applied. Uses the digest prod runs, read
# from the prod overlay, as the known-good signed image.
set -euo pipefail
cd "$(dirname "$0")/.."

owner_repo=$(grep -oE 'ghcr\.io/[^/]+/housing-api' k8s/overlays/prod/kustomization.yaml | head -1)
digest=$(grep -oE 'sha256:[a-f0-9]{64}' k8s/overlays/prod/kustomization.yaml | head -1)
signed="$owner_repo@$digest"
pass=0; fail=0

expect() { # expect allow|deny <description> <namespace> <image> [regex the denial must match]
  local want=$1 what=$2 ns=$3 image=$4 reason=${5:-} out got
  if out=$(kubectl -n "$ns" run "policy-test-$RANDOM" --image="$image" --restart=Never \
      --dry-run=server -o name 2>&1); then got=allow; else got=deny; fi
  # A denial only counts for the expected reason: an outage (DNS, webhook down) also denies.
  if [[ $got == deny && -n $reason ]] && ! grep -qE "$reason" <<<"$out"; then got="deny for another reason"; fi
  if [[ $got == "$want" ]]; then
    printf '  \033[32mPASS\033[0m %-6s %s\n' "$want" "$what"; pass=$((pass + 1))
  else
    printf '  \033[31mFAIL\033[0m wanted %s, got %s: %s\n       %s\n' "$want" "$got" "$what" "$out"; fail=$((fail + 1))
  fi
}

# Fresh namespaces per run, so a previous run's cleanup (still terminating) cannot interfere.
run=$(date +%s)
test_ns=policy-test-$run
enforced_ns=policy-enforced-$run
kubectl create namespace "$test_ns" >/dev/null
kubectl create namespace "$enforced_ns" >/dev/null
kubectl label namespace "$enforced_ns" homelab.dev/image-policy=enforced >/dev/null

# A copy of the signature policy that trusts a different signer, scoped to $test_ns.
# The real, signed image must fail it: proof that the identity is checked, not just presence.
sed -e 's/name: verify-housing-api$/name: verify-housing-api-wrong-signer/' \
    -e 's#refs/heads/main\$#refs/heads/not-a-real-branch$#' \
    -e "s/^  matchConstraints:/  matchConstraints:\n    namespaceSelector:\n      matchLabels:\n        kubernetes.io\/metadata.name: $test_ns/" \
    platform/policies/verify-housing-api.yaml | kubectl apply -f - >/dev/null
trap 'kubectl delete ivpol verify-housing-api-wrong-signer --ignore-not-found >/dev/null; kubectl delete namespace "$test_ns" "$enforced_ns" --wait=false >/dev/null' EXIT
for p in verify-housing-api verify-housing-api-wrong-signer; do
  for _ in $(seq 1 60); do
    [[ $(kubectl get ivpol "$p" -o jsonpath='{.status.conditionStatus.ready}' 2>/dev/null) == true ]] && break
    sleep 2
  done
done

echo "Admission policy tests (signed image: $signed)"
expect allow "image signed by this repo's CI on main"          "$enforced_ns" "$signed"
expect deny  "same image, policy trusting a different signer"  "$test_ns"     "$signed" "CertificateIdentity"
expect deny  "housing-api by mutable tag, no digest"           default         "$owner_repo:1.0.0" "does not have a digest"
expect deny  "unlisted image in an enforced namespace"         "$enforced_ns" "busybox:1.37" "images not allowed here"
expect allow "unlisted image outside enforced namespaces"      default         "busybox:1.37"

echo "passed=$pass failed=$fail"
[[ $fail -eq 0 ]]
