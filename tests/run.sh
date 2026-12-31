#!/usr/bin/env bash
# Runs the whole test suite in a Debian 13 container (same base as Proxmox VE 9).
#   tests/run.sh            all tests
#   tests/run.sh e2e NAME   one e2e case, e.g. tests/run.sh e2e happy_shared
set -euo pipefail
cd "$(dirname "$0")/.."

echo "== shellcheck"
shellcheck install.sh lxc/*.sh lxc/gha-runners image/*.sh image/hooks/*.sh image/tools/* image/scripts/*.sh tests/*.sh tests/lxc/host.sh tests/fake-pve/bin/{pct,pvesh,pvesm,pveam,ip,zfs,lsblk,sleep,df,mount}
echo "ok"

docker build -q -t gha-runners-tests - >/dev/null <<'EOF'
FROM debian:13
RUN apt-get update && apt-get install -y whiptail python3-pexpect git iproute2 procps bsdextrautils ncurses-bin e2fsprogs
EOF
in_container() { docker run --rm -v "$PWD":/src:ro -v "$PWD/tests/fake-pve/meminfo":/proc/meminfo:ro gha-runners-tests "$@"; }

if [[ "${1:-}" != e2e ]]; then echo "== unit"; in_container bash /src/tests/unit.sh; fi
echo "== e2e"
cases=("${@:2}")
if (( ! ${#cases[@]} )); then while read -r name; do cases+=("$name"); done < <(sed -n 's/^def case_\(.*\)():/\1/p' tests/e2e.py); fi
out="$(mktemp -d)" pids=() failed=0
trap 'rm -rf "$out"' EXIT
for shard in 0 1 2 3; do
  mine=()
  for i in "${!cases[@]}"; do if (( i % 4 == shard )); then mine+=("${cases[i]}"); fi; done
  (( ${#mine[@]} )) || continue
  in_container python3 /src/tests/e2e.py "${mine[@]}" >"$out/$shard" 2>&1 &
  pids+=("$!")
done
for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
cat "$out"/*
exit "$failed"
