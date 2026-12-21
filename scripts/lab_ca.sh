#!/usr/bin/env bash
# Create this lab's certificate authority once, outside the repo and the cluster.
#
#   ./scripts/lab_ca.sh          # idempotent: keeps an existing CA
#
# cert-manager signs the Gateway's *.localtest.me certificate with this CA. Terraform
# installs it in every cluster, so you trust it once (make trust-ca) and a rebuilt lab
# keeps working in your browser.
#
# The CA is name-constrained to the lab domain: even though your machine trusts it, it
# cannot issue a certificate any browser accepts for another site. The private key
# never enters Git. Back it up together with the sealing key.
set -euo pipefail

dir="${CA_DIR:-$HOME/.config/devops-homelab/ca}"
domain="${BASE_DOMAIN:-localtest.me}"

if [[ -s "$dir/tls.key" && -s "$dir/tls.crt" ]]; then
  echo "Lab CA present: $dir"
  exit 0
fi

mkdir -p "$dir"
chmod 700 "$dir"
( umask 077
  openssl req -x509 -new -nodes -days 3650 -sha256 \
    -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
    -keyout "$dir/tls.key" -out "$dir/tls.crt" \
    -subj "/CN=devops-homelab CA/O=devops-homelab" \
    -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -addext "nameConstraints=critical,permitted;DNS:$domain,permitted;DNS:.$domain" \
    2>/dev/null )
echo "Created lab CA for *.$domain: $dir (back it up; it is not in Git)"
echo "Trust it on this machine with: make trust-ca"
