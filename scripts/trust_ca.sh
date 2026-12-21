#!/usr/bin/env bash
# Trust the lab CA on this machine, so https://*.localtest.me shows a padlock.
#
#   make trust-ca
#
# Linux and WSL: adds it to the system store, which curl, Python and kubectl use.
# WSL: also imports it into your Windows user's Root store, which Chrome and Edge use.
# Windows asks you to confirm once. Firefox keeps its own store: import the same file
# under Settings, Certificates, Authorities.
set -euo pipefail

dir="${CA_DIR:-$HOME/.config/devops-homelab/ca}"
cert="$dir/tls.crt"
[[ -s $cert ]] || { echo "no lab CA at $cert: run ./scripts/lab_ca.sh (make up does it)"; exit 1; }

sudo install -m 0644 "$cert" /usr/local/share/ca-certificates/devops-homelab-ca.crt
sudo update-ca-certificates >/dev/null
echo "Trusted in the Linux system store."

if command -v powershell.exe >/dev/null && command -v wslpath >/dev/null; then
  # PowerShell cannot read \\wsl$ paths reliably, so copy the cert to Windows temp first.
  win_tmp=$(powershell.exe -NoProfile -Command '[IO.Path]::GetTempPath()' | tr -d '\r')
  dest="$(wslpath -u "$win_tmp")devops-homelab-ca.crt"
  cp "$cert" "$dest"
  powershell.exe -NoProfile -Command \
    "Import-Certificate -FilePath '$(wslpath -w "$dest")' -CertStoreLocation Cert:\\CurrentUser\\Root | Out-Null"
  rm -f "$dest"
  echo "Trusted in the Windows user store. Restart the browser to pick it up."
fi
