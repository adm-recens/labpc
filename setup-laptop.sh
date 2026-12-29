#!/usr/bin/env bash
# setup-laptop.sh — build and start the LabPC devbox on the host.
# Prefer: ./install.sh. This script is the non-interactive engine.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/lifecycle.sh
. "$SCRIPT_DIR/lib/lifecycle.sh"
# shellcheck source=lib/platform.sh
. "$SCRIPT_DIR/lib/platform.sh"

NO_CACHE=0
FAST=0
PULL=always
RESET_VOLUMES=0
PURGE_DATA=0
ASSUME_YES=0
FORCE=0
VERSION_FILE=""
CONFIG_FILE=""
AGENTS_DIR="$SCRIPT_DIR/devbox/agents"
DEVBOX_VERSION="$(cat "$SCRIPT_DIR/VERSION" 2>/dev/null || echo 0.1.0)"

usage() {
  cat <<'EOF'
Usage: setup-laptop.sh [options]

Build the devbox image and start agent + app-postgres + registry.

  --no-cache          rebuild all image layers (slowest, freshest)
  --fast              reuse cached package layers (may not be latest)
  --offline           do not pull base images
  --reset-volumes     remove opencode data/config/cache volumes (wipes sessions)
  --purge-data        remove all devbox volumes (wipes DB, registry, sessions)
  --version-file F    source build versions from F
  --config-file F     opencode.json to install (default devbox/opencode.json)
  --agents-dir D      subagent markdown to install (default devbox/agents)
  --yes               non-interactive confirmation for destructive flags
  --force             required with --yes --purge-data
  -h, --help          show this help
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --no-cache) NO_CACHE=1; shift ;;
    --fast) FAST=1; shift ;;
    --offline) PULL=missing; shift ;;
    --reset-volumes) RESET_VOLUMES=1; shift ;;
    --purge-data) PURGE_DATA=1; shift ;;
    --version-file) VERSION_FILE="${2:?}"; shift 2 ;;
    --config-file) CONFIG_FILE="${2:?}"; shift 2 ;;
    --agents-dir) AGENTS_DIR="${2:?}"; shift 2 ;;
    --yes) ASSUME_YES=1; shift ;;
    --force) FORCE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1 (see --help)" ;;
  esac
done

require_host
if [ "$PULL" = "missing" ] && [ "$FAST" != 1 ]; then
  warn "offline mode implies --fast (cached image layers)"
  FAST=1
fi
if [ -f "$SCRIPT_DIR/devbox/.env" ]; then
  set -a
  # shellcheck disable=SC1091
  . "$SCRIPT_DIR/devbox/.env"
  set +a
else
  die "missing devbox/.env; run ./install.sh (or copy devbox/.env.example and edit)"
fi

if [ -n "$VERSION_FILE" ]; then
  [ -f "$VERSION_FILE" ] || die "version file not found: $VERSION_FILE"
  set -a
  # shellcheck disable=SC1090
  . "$VERSION_FILE"
  set +a
fi

labpc_log_init
audit devbox.build.start

platform_ensure_base_deps
platform_ensure_compose
platform_check_subuid
platform_enable_podman_socket
platform_check_podman

PG_USER="${PG_USER:-devbox}"
PG_PASSWORD="${PG_PASSWORD:-}"
PG_DB="${PG_DB:-app_dev}"
[ -n "$PG_PASSWORD" ] || die "PG_PASSWORD is empty in devbox/.env"
[[ "$PG_USER" =~ ^[a-z_][a-z0-9_]*$ ]] || die "invalid PG_USER"
[[ "$PG_DB" =~ ^[a-z_][a-z0-9_]*$ ]] || die "invalid PG_DB"
case "$PG_PASSWORD" in CHANGE_ME*) die "set a real PG_PASSWORD in devbox/.env" ;; esac
REGISTRY_PORT="${REGISTRY_PORT:-5000}"
[[ "$REGISTRY_PORT" =~ ^[0-9]+$ ]] || die "invalid REGISTRY_PORT"
PROJECTS_DIR="${PROJECTS_DIR:-$HOME/Projects}"
PROJECTS_DIR="${PROJECTS_DIR/#\~/$HOME}"
mkdir -p "$PROJECTS_DIR"
PROJECTS_DIR="$(cd -P "$PROJECTS_DIR" && pwd)"
REPO_DIR="$SCRIPT_DIR"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
DEVBOX_UID="$(id -u)"
DEVBOX_GID="$(id -g)"

OPENCODE_VERSION="${OPENCODE_VERSION:-latest}"
MCP_VERSION="${MCP_VERSION:-latest}"
LSP_VERSION="${LSP_VERSION:-latest}"
SUPERPOWERS_REF="${SUPERPOWERS_REF:-main}"
NODE_SETUP="${NODE_SETUP:-setup_lts.x}"
BASE_IMAGE="${BASE_IMAGE:-registry.access.redhat.com/ubi9/ubi:latest}"
NODE_IMAGE="${NODE_IMAGE:-node:lts-alpine}"
REGISTRY_IMAGE="${REGISTRY_IMAGE:-docker.io/library/registry:latest}"

PG_VOLUME_TARGET="/var/lib/postgresql"
if podman volume exists devbox_pgdata >/dev/null 2>&1; then
  _mp="$(podman volume inspect -f '{{.Mountpoint}}' devbox_pgdata 2>/dev/null || true)"
  _major=""
  if [ -n "$_mp" ]; then
    for _f in "$_mp"/*/docker/PG_VERSION; do
      [ -f "$_f" ] || continue
      _major="$(cat "$_f")"; break
    done
    if [ -z "$_major" ] && [ -f "$_mp/data/PG_VERSION" ]; then
      _major="$(cat "$_mp/data/PG_VERSION")"
    fi
    if [ -z "$_major" ] && [ -f "$_mp/PG_VERSION" ]; then
      _major="$(cat "$_mp/PG_VERSION")"
      PG_VOLUME_TARGET="/var/lib/postgresql/data"
    fi
  fi
  _major="${_major%%.*}"
  if [ -n "$_major" ]; then
    case "${PG_IMAGE:-}" in
      ""|*:latest|*":$_major")
        PG_IMAGE="docker.io/library/postgres:$_major"
        log "existing pgdata detected (target=${PG_VOLUME_TARGET}); pinning Postgres major $_major"
        ;;
      *)
        if [ "${ALLOW_PG_MAJOR_CHANGE:-0}" = "1" ]; then
          warn "ALLOW_PG_MAJOR_CHANGE=1: using $PG_IMAGE with pgdata major $_major"
        else
          warn "pgdata is $_major; ignoring $PG_IMAGE (set ALLOW_PG_MAJOR_CHANGE=1 to override)"
          PG_IMAGE="docker.io/library/postgres:$_major"
        fi
        ;;
    esac
  fi
fi
PG_IMAGE="${PG_IMAGE:-docker.io/library/postgres:latest}"
if [ -n "${_major:-}" ]; then
  audit pg.pin "major=${_major}" "target=${PG_VOLUME_TARGET}" "image=${PG_IMAGE}"
fi
unset _major
if [ "$PG_PASSWORD" = "devpass" ]; then
  if podman volume exists devbox_pgdata >/dev/null 2>&1; then
    warn "using legacy devpass with existing pgdata; rotate it manually when convenient"
  else
    die "set a real PG_PASSWORD in devbox/.env (devpass is not allowed for a fresh DB)"
  fi
fi

export PG_USER PG_PASSWORD PG_DB REGISTRY_PORT REGISTRY_IMAGE PG_IMAGE PG_VOLUME_TARGET
export PROJECTS_DIR REPO_DIR XDG_RUNTIME_DIR DEVBOX_UID DEVBOX_GID
export OPENROUTER_API_KEY="${OPENROUTER_API_KEY:-}"
export MOONSHOT_API_KEY="${MOONSHOT_API_KEY:-}"
export GEMINI_API_KEY="${GEMINI_API_KEY:-}"
export DEVBOX_IMAGE="devbox:latest"

if [ "$PURGE_DATA" = 1 ]; then
  if [ "$ASSUME_YES" = 1 ] && [ "$FORCE" != 1 ]; then
    die "--purge-data with --yes requires --force"
  fi
  if [ "$ASSUME_YES" != 1 ]; then
    confirm_word ERASE "This deletes the dev DB, registry images, and sessions. Type ERASE" || die "aborted"
  fi
  log "purging devbox data volumes"
  run podman rm -f devbox-agent devbox-registry app-postgres >/dev/null 2>&1 || true
  for v in devbox_opencodedata devbox_opencodeconfig devbox_opencodecache devbox_pgdata devbox_registrydata; do
    run podman volume rm -f "$v" >/dev/null 2>&1 || true
  done
fi

if [ "$RESET_VOLUMES" = 1 ]; then
  if [ "$ASSUME_YES" != 1 ]; then
    confirm_word ERASE "This deletes opencode sessions/config/cache. Type ERASE" || die "aborted"
  fi
  log "removing opencode data/config/cache volumes"
  run podman rm -f devbox-agent >/dev/null 2>&1 || true
  for v in devbox_opencodedata devbox_opencodeconfig devbox_opencodecache; do
    run podman volume rm -f "$v" >/dev/null 2>&1 || true
  done
fi

[ -f "$CONFIG_FILE" ] || CONFIG_FILE="$SCRIPT_DIR/devbox/opencode.json"
[ -f "$CONFIG_FILE" ] || die "opencode config missing: $CONFIG_FILE"

if [ "$PULL" = "always" ]; then
  log "pulling latest base images"
  run podman pull "$PG_IMAGE" >/dev/null
  run podman pull "$REGISTRY_IMAGE" >/dev/null
fi

BUILD_ARGS=(
  --build-arg BASE_IMAGE="$BASE_IMAGE"
  --build-arg NODE_SETUP="$NODE_SETUP"
  --build-arg DEVBOX_UID="$DEVBOX_UID"
  --build-arg DEVBOX_GID="$DEVBOX_GID"
  --build-arg OPENCODE_VERSION="$OPENCODE_VERSION"
  --build-arg MCP_VERSION="$MCP_VERSION"
  --build-arg LSP_VERSION="$LSP_VERSION"
  --build-arg SUPERPOWERS_REF="$SUPERPOWERS_REF"
  --build-arg DEVBOX_VERSION="$DEVBOX_VERSION"
)
if [ "$FAST" != 1 ]; then
  BUILD_ARGS+=(--build-arg CACHE_BUST="$(date +%s)")
fi
BUILD_FLAGS=(build --pull="$PULL")
if [ "$NO_CACHE" = 1 ]; then
  BUILD_FLAGS+=(--no-cache)
fi

log "building devbox image (uid/gid $DEVBOX_UID/$DEVBOX_GID, opencode $OPENCODE_VERSION, MCP $MCP_VERSION)"
run podman "${BUILD_FLAGS[@]}" "${BUILD_ARGS[@]}" \
  -t devbox:latest -t "devbox:$DEVBOX_VERSION" \
  -f "$SCRIPT_DIR/devbox/Containerfile" "$SCRIPT_DIR/devbox/"

log "recreating devbox containers"
run podman rm -f devbox-agent devbox-registry app-postgres >/dev/null 2>&1 || true
_sl_compose_args=(-f "$SCRIPT_DIR/devbox/compose.yaml")
if [ "${LABPC_CONTAINER_LOG:-journald}" = "json-file" ] && [ -f "$SCRIPT_DIR/devbox/compose.file-logs.yaml" ]; then
  _sl_compose_args+=(-f "$SCRIPT_DIR/devbox/compose.file-logs.yaml")
fi
run compose "${_sl_compose_args[@]}" up -d
audit compose.up

log "waiting for local registry"
registry_url="http://127.0.0.1:${REGISTRY_PORT}/v2/"
for _ in $(seq 1 60); do
  curl -fsS --max-time 2 "$registry_url" >/dev/null 2>&1 && break
  sleep 1
done
curl -fsS --max-time 2 "$registry_url" >/dev/null 2>&1 || {
  podman logs --tail 30 devbox-registry 2>&1 || true
  die "local registry unavailable at $registry_url"
}

log "waiting for app-postgres"
for _ in $(seq 1 60); do
  podman exec app-postgres pg_isready -U "$PG_USER" -d "$PG_DB" >/dev/null 2>&1 && break
  sleep 1
done
podman exec app-postgres pg_isready -U "$PG_USER" -d "$PG_DB" >/dev/null 2>&1 || {
  podman logs --tail 40 app-postgres 2>&1 || true
  die "app-postgres did not become ready; check the logs above"
}

log "checking agent permissions"
podman exec devbox-agent sh -c 'mkdir -p /home/devbox/.local/share/opencode/log && touch /home/devbox/.local/share/opencode/log/.write-test && rm -f /home/devbox/.local/share/opencode/log/.write-test' >/dev/null 2>&1 || \
  die "opencodedata is not writable by uid $DEVBOX_UID; rerun with --reset-volumes or ./install.sh --fresh"
podman exec devbox-agent podman-remote info >/dev/null 2>&1 || \
  die "podman-remote cannot reach the host rootless podman socket"

log "installing opencode config"
podman exec devbox-agent mkdir -p /home/devbox/.config/opencode
podman exec -i devbox-agent sh -c 'cat > /home/devbox/.config/opencode/opencode.json' < "$CONFIG_FILE"

if [ -d "$AGENTS_DIR" ]; then
  log "installing opencode subagents"
  podman exec devbox-agent mkdir -p /home/devbox/.config/opencode/agents
  tar -C "$AGENTS_DIR" -cf - . | \
    podman exec -i devbox-agent tar -C /home/devbox/.config/opencode/agents -xf -
fi

WRAPPER_SRC="$SCRIPT_DIR/devbox/opencode-host.sh"
WRAPPER_DEST="$HOME/.local/bin/opencode"
chmod +x "$WRAPPER_SRC"
mkdir -p "$HOME/.local/bin"
if [ -e "$WRAPPER_DEST" ] && \
   [ "$(readlink -f "$WRAPPER_DEST" 2>/dev/null || true)" != "$(readlink -f "$WRAPPER_SRC" 2>/dev/null || true)" ]; then
  warn "$WRAPPER_DEST exists and is not this wrapper; not overwriting"
else
  ln -sfn "$WRAPPER_SRC" "$WRAPPER_DEST"
fi

install -d -m 700 "$SCRIPT_DIR/.state"
chmod 700 "$SCRIPT_DIR/.state"
{
  printf 'DEVBOX_VERSION=%q\n' "$DEVBOX_VERSION"
  printf 'OPENCODE_VERSION=%q\n' "$OPENCODE_VERSION"
  printf 'MCP_VERSION=%q\n' "$MCP_VERSION"
  printf 'LSP_VERSION=%q\n' "$LSP_VERSION"
  printf 'SUPERPOWERS_REF=%q\n' "$SUPERPOWERS_REF"
  printf 'NODE_SETUP=%q\n' "$NODE_SETUP"
  printf 'BASE_IMAGE=%q\n' "$BASE_IMAGE"
  printf 'PG_IMAGE=%q\n' "$PG_IMAGE"
  printf 'REGISTRY_IMAGE=%q\n' "$REGISTRY_IMAGE"
  printf 'IMAGE_CREATED=%q\n' "$(podman image inspect devbox:latest --format '{{.Created}}' 2>/dev/null || true)"
  printf 'IMAGE_DIGEST=%q\n' "$(podman image inspect devbox:latest --format '{{.Digest}}' 2>/dev/null || true)"
  printf 'OPENCODE_BUILT=%q\n' "$(podman exec devbox-agent opencode --version 2>/dev/null || true)"
  printf 'NODE_BUILT=%q\n' "$(podman exec devbox-agent node --version 2>/dev/null || true)"
} > "$SCRIPT_DIR/.state/versions.lock"
chmod 600 "$SCRIPT_DIR/.state/versions.lock"

audit devbox.ready
ok "devbox up."
ok "  enter:    podman exec -it devbox-agent bash"
ok "  project:  cd $PROJECTS_DIR/<project> && opencode"
ok "  repo:     cd $REPO_DIR && opencode"
ok "  verify:   ./install.sh --versions"
ok "  testbox:  ./setup-testbox.sh"
