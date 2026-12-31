#!/usr/bin/env bash
# flavors: full full-plus
# PowerShell (pwsh) from the Microsoft repo, so `shell: pwsh` steps work.
source "$(dirname "$0")/lib.sh"

log "PowerShell"
if ! is_amd64; then
  echo "PowerShell apt package is amd64-only, skipping"
  exit 0
fi
. /etc/os-release
add_apt_repo microsoft-prod https://packages.microsoft.com/keys/microsoft.asc \
  "https://packages.microsoft.com/ubuntu/${VERSION_ID}/prod ${VERSION_CODENAME} main"
apt_install powershell
# Jobs add this repository themselves; a second entry with another key breaks apt-get update.
rm /etc/apt/sources.list.d/microsoft-prod.list /etc/apt/keyrings/microsoft-prod.gpg
