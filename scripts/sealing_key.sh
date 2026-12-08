#!/usr/bin/env bash
# Create this lab's Sealed Secrets keypair once, outside the repo and the cluster.
#
#   ./scripts/sealing_key.sh          # idempotent: keeps an existing key
#
# By default the controller invents a new key in every cluster, so SealedSecrets in Git
# stop decrypting after `make down && make up`. Terraform installs this keypair as the
# controller's active key instead, so a rebuilt lab decrypts the same files.
#
# The private key never enters Git. Back it up: lose it and every SealedSecret in the
# repo has to be resealed. The public certificate is committed (platform/sealed-secrets/
# pub-cert.pem) so anyone can seal without cluster access.
set -euo pipefail

dir="${SEALED_SECRETS_KEY_DIR:-$HOME/.config/devops-homelab/sealed-secrets}"
repo="$(cd "$(dirname "$0")/.." && pwd)"
cert_in_repo="$repo/platform/sealed-secrets/pub-cert.pem"

if [[ -s "$dir/tls.key" && -s "$dir/tls.crt" ]]; then
  echo "Sealing key present: $dir"
else
  mkdir -p "$dir"
  chmod 700 "$dir"
  ( umask 077
    openssl req -x509 -nodes -newkey rsa:4096 -days 3650 -sha256 \
      -keyout "$dir/tls.key" -out "$dir/tls.crt" -subj "/CN=sealed-secret/O=devops-homelab" 2>/dev/null )
  echo "Created sealing key: $dir (back it up; it is not in Git)"
fi

if ! cmp -s "$dir/tls.crt" "$cert_in_repo"; then
  echo "NOTE: $cert_in_repo differs from your key's certificate."
  echo "      SealedSecrets in the repo were sealed for another key (a fork, or a new key)."
  echo "      Reseal them for yours: make mlflow-password (and commit the results)."
fi
