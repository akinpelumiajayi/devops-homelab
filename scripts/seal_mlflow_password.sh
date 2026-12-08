#!/usr/bin/env bash
# Set (or rotate) the MLflow UI login and commit it encrypted.
#
#   ./scripts/seal_mlflow_password.sh            # random 32-character password
#   MLFLOW_PASSWORD=... ./scripts/seal_mlflow_password.sh
#
# Writes mlops/mlflow-basic-auth.sealed.yaml, a SealedSecret only this lab's controller
# can decrypt (sealed offline with platform/sealed-secrets/pub-cert.pem), and keeps the
# plaintext password in ~/.config/devops-homelab/mlflow-password for make promote-model.
#
# Envoy Gateway only accepts {SHA} htpasswd entries (unsalted SHA-1), which is why the
# default password is long and random rather than chosen by a person.
set -euo pipefail
cd "$(dirname "$0")/.."

cert="${SEALING_CERT:-platform/sealed-secrets/pub-cert.pem}"
out="${OUT:-mlops/mlflow-basic-auth.sealed.yaml}"
user="${MLFLOW_USER:-admin}"
password="${MLFLOW_PASSWORD:-$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 32)}"
store="${MLFLOW_PASSWORD_FILE:-$HOME/.config/devops-homelab/mlflow-password}"

command -v kubeseal >/dev/null || { echo "kubeseal not found: run make provision (or provision-wsl)"; exit 1; }
[[ -s $cert ]] || { echo "no sealing certificate at $cert: run ./scripts/sealing_key.sh"; exit 1; }

hash=$(printf '%s' "$password" | openssl dgst -binary -sha1 | openssl base64)
{
  echo "# MLflow UI login (htpasswd) for the Envoy Gateway SecurityPolicy, sealed for this"
  echo "# lab's key. Regenerate with: make mlflow-password"
  printf '%s:{SHA}%s\n' "$user" "$hash" \
    | kubectl create secret generic mlflow-basic-auth -n mlops --from-file=.htpasswd=/dev/stdin \
        --dry-run=client -o yaml \
    | kubeseal --cert "$cert" --format yaml
} > "$out"

mkdir -p "$(dirname "$store")"
( umask 077; printf '%s\n' "$password" > "$store" )
echo "Sealed the login for user '$user' into $out"
echo "Password saved to $store (also used by make promote-model)."
echo "Commit $out; Argo CD syncs it and the controller decrypts it in the cluster."
