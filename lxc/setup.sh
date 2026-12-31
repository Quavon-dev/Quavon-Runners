#!/usr/bin/env bash
# Provisioning inside the LXC. Called by install.sh on the Proxmox host.
#
#   setup.sh docker            install Docker Engine and verify it can run containers
#   setup.sh files             (re)install CLI + systemd units from this repo
#   setup.sh register <envfile> register runners from the bootstrap file (phase 1)
#   setup.sh start             build the image if missing, start all runners (phase 2)
#   setup.sh install <envfile> both phases
set -Eeuo pipefail
# Fixed environment: callers (pct exec, systemd, cron) may pass a minimal PATH
# or a locale that is not installed in the container.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export LANG=C.UTF-8 LC_ALL=C.UTF-8 LANGUAGE=

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONF_DIR=/etc/gha-runners
LIB_DIR=/usr/local/lib/gha-runners
export DEBIAN_FRONTEND=noninteractive

log() { printf '\n\e[36m==>\e[0m %s\n' "$*"; }
die() { printf '\e[31mERROR:\e[0m %s\n' "$*" >&2; exit 1; }

setup_docker() {
  log "Installing Docker Engine"
  apt-get update -qq
  apt-get install -y --no-install-recommends ca-certificates curl gnupg jq git sudo socat procps
  . /etc/os-release
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL "https://download.docker.com/linux/${ID}/gpg" | gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg
  chmod a+r /etc/apt/keyrings/docker.gpg
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/${ID} ${VERSION_CODENAME} stable" \
    >/etc/apt/sources.list.d/docker.list
  apt-get update -qq
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

  configure_daemon || true
  systemctl enable docker >/dev/null
  systemctl restart docker

  log "Verifying Docker can run containers"
  docker pull -q hello-world >/dev/null || die "cannot pull images - check DNS/proxy/internet in the LXC"
  local out driver
  if ! out="$(docker run --rm hello-world 2>&1)"; then
    echo "$out" >&2
    exit 3   # runtime failure: install.sh offers the AppArmor fallback
  fi
  driver="$(docker info --format '{{.Driver}}')"
  case "$driver" in
    vfs|native) die "Docker fell back to the '${driver}' storage driver, which copies the whole runner image
for every container and overloads the disk. Use Proxmox VE 8.1+ (ZFS 2.2+), or put the
container on LVM-thin or directory storage." ;;
  esac
  echo "Docker OK - storage driver: ${driver}"
}

conf_off() { [[ "$(sed -n "s/^$1=//p" "${CONF_DIR}/config.env" 2>/dev/null)" == 0 ]]; }

# Returns 0 when daemon.json changed and Docker needs a restart. The mirrors
# listen on docker0; the ghcr.io one is pulled from directly (gha-runners build).
configure_daemon() {
  local file=/etc/docker/daemon.json cache_cap_gb ip mirror="" ghcr="" new
  install -d /etc/docker
  # Classic image store: the containerd store (Docker 29+ default) keeps
  # every image twice. Existing installs switch with: gha-runners migrate-storage
  [[ -f "$file" ]] || echo '{ "log-driver": "json-file", "log-opts": { "max-size": "20m", "max-file": "3" },
  "features": { "containerd-snapshotter": false } }' | jq --arg shared "${SHARED_DOCKER:-0}" 'if $shared == "1" then del(.features) else . end' >"$file"
  cache_cap_gb="$(df -BG --output=size / | awk 'NR == 2 { v = int($1 / 4); print (v < 2 ? 2 : v) }')"
  ip="$(ip -4 -o addr show docker0 2>/dev/null | awk '{ sub("/.*", "", $4); print $4; exit }')"
  ip="${ip:-172.17.0.1}"
  conf_off DOCKER_HUB_MIRROR || mirror="http://${ip}:29172"
  conf_off GHCR_MIRROR || ghcr="${ip}:29174"
  new="$(jq --arg cap "${cache_cap_gb}GB" --arg mirror "$mirror" --arg ghcr "$ghcr" '
    def ours($key; $port; $value): .[$key] = ([(.[$key] // [])[] | select(endswith(":" + $port) | not)]
      + (if $value == "" then [] else [$value] end)) | if .[$key] == [] then del(.[$key]) else . end;
    .builder.gc //= { enabled: true, defaultMaxUsedSpace: $cap }
    | ours("registry-mirrors"; "29172"; $mirror)
    | ours("insecure-registries"; "29174"; $ghcr)' "$file")"
  [[ "$new" != "$(jq . "$file")" ]] || return 1
  printf '%s\n' "$new" >"$file"
}

setup_files() {
  log "Installing gha-runners CLI and systemd units"
  install -d "$LIB_DIR" "$CONF_DIR" /srv/gha-runners
  command -v socat >/dev/null || apt-get install -y --no-install-recommends socat >/dev/null
  install -m 0755 "${REPO_DIR}/lxc/run-container.sh" "${LIB_DIR}/run-container.sh"
  install -m 0755 "${REPO_DIR}/lxc/gha-runners" /usr/local/bin/gha-runners
  install -m 0644 "${REPO_DIR}/lxc/seccomp/io-uring.json" "${LIB_DIR}/seccomp-io-uring.json"
  install -m 0644 "${REPO_DIR}"/lxc/systemd/* /etc/systemd/system/
  systemctl daemon-reload
  systemctl enable --now gha-runners-prune.timer >/dev/null
  systemctl enable gha-runners-diskguard.service >/dev/null
  systemctl restart gha-runners-diskguard.service   # picks up an updated gha-runners
  if configure_daemon; then systemctl restart docker; fi
  /usr/local/bin/gha-runners _caches
}

ensure_runner_user() {
  # Same uid as inside the image so bind-mounted files line up.
  id runner >/dev/null 2>&1 || useradd -m -u 1001 -U -s /bin/bash runner
  # Runner (.NET) runtime deps for registering from the LXC itself.
  apt-get install -y --no-install-recommends libicu-dev libkrb5-3 zlib1g >/dev/null
}

write_config() {   # write_config <flavor> <labels> <cpus> <mem MB> <shared docker>
  {
    printf 'REPO_DIR=%q\n' "$REPO_DIR"
    printf 'RUNNER_FLAVOR=%q\n' "$1"
    printf 'RUNNER_IMAGE=%q\n' "quavon/gha-runner:$1"
    printf 'DEFAULT_LABELS=%q\n' "$2"
    printf 'RUNNER_CPUS=%q\n' "${3:-}"
    printf 'RUNNER_MEM=%q\n' "${4:-}"
    if [[ "${5:-0}" == 1 ]]; then printf 'SHARED_DOCKER=1\n'; fi
  } >"${CONF_DIR}/config.env"
}

# Phase 1: register runners (tokens expire after 1 hour - do this first).
setup_register() {
  local bootstrap="${1:?bootstrap env file required}"
  [[ -f "$bootstrap" ]] || die "bootstrap file $bootstrap not found"
  # shellcheck source=/dev/null
  source "$bootstrap"
  rm -f "$bootstrap"   # contains the token - never keep it on disk

  : "${GH_URL:?}" "${RUNNER_PREFIX:?}" "${RUNNER_COUNT:?}" "${RUNNER_FLAVOR:?}"

  setup_files
  ensure_runner_user
  write_config "$RUNNER_FLAVOR" "${RUNNER_LABELS:-}" "${RUNNER_CPUS:-}" "${RUNNER_MEM:-}" "${SHARED_DOCKER:-0}"

  # Re-runs (e.g. after a name clash) only add the runners still missing.
  local i name args have
  have=0
  if [[ -d "${CONF_DIR}/runners" ]]; then
    have="$(find "${CONF_DIR}/runners" -name '*.env' | wc -l)"
  fi
  for ((i = have + 1; i <= RUNNER_COUNT; i++)); do
    name="$RUNNER_PREFIX"; [[ "$RUNNER_COUNT" -gt 1 ]] && name="${RUNNER_PREFIX}-${i}"
    log "Configuring runner ${name}"
    args=(--name "$name" --url "$GH_URL" --labels "${RUNNER_LABELS:-}" --no-start)
    [[ -n "${RUNNER_GROUP:-}" ]] && args+=(--group "$RUNNER_GROUP")
    [[ "${RUNNER_EPHEMERAL:-0}" == 1 ]] && args+=(--ephemeral)
    # Secrets via env, not argv (keeps them out of `ps`).
    # exit 4 = name already taken in GitHub; install.sh asks for another name
    GHA_TOKEN="${GH_TOKEN:-}" GHA_PAT="${GH_PAT:-}" /usr/local/bin/gha-runners add "${args[@]}"
  done
}

# Phase 2: make sure the image exists, then start every configured runner.
setup_start() {
  # shellcheck source=/dev/null
  source "${CONF_DIR}/config.env"
  docker image inspect "$RUNNER_IMAGE" >/dev/null 2>&1 || /usr/local/bin/gha-runners build --flavor "$RUNNER_FLAVOR"
  local f name
  for f in "${CONF_DIR}"/runners/*.env; do
    [[ -e "$f" ]] || continue
    name="${f##*/}"; name="${name%.env}"
    systemctl enable --now "gha-runner@${name}.service"
  done
  sleep 5
  /usr/local/bin/gha-runners list
}

case "${1:-}" in
  docker) setup_docker ;;
  files) setup_files ;;
  register) setup_register "${2:-}" ;;
  start) setup_start ;;
  install) setup_register "${2:-}"; setup_start ;;
  *) die "usage: setup.sh docker|files|register <envfile>|start|install <envfile>" ;;
esac
