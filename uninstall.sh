#!/usr/bin/env bash
# uninstall.sh — remove LabPC runtime resources from the host.
# Default keeps volumes, images, and env files.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/lifecycle.sh
. "$REPO_DIR/lib/lifecycle.sh"
# shellcheck source=lib/platform.sh
. "$REPO_DIR/lib/platform.sh"

VERSION="$(cat "$REPO_DIR/VERSION" 2>/dev/null || echo 0.1.0)"
PURGE=0
ASSUME_YES=0
FORCE=0
CLOSE_PORTS=0
DISABLE_SOCKET=0
MODE="remove"

usage() {
  cat <<EOF
LabPC uninstaller ${VERSION}

Usage: ./uninstall.sh [options]

  --purge            also remove volumes, images, and .env files
  --close-ports      close testbox firewall ports
  --disable-socket   disable the rootless podman socket
  --yes              non-interactive
  --force            required with --yes --purge
  --dry-run          print actions, change nothing
  --help             show this help
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --purge) PURGE=1; shift ;;
    --close-ports) CLOSE_PORTS=1; shift ;;
    --disable-socket) DISABLE_SOCKET=1; shift ;;
    --yes) ASSUME_YES=1; shift ;;
    --force) FORCE=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1 (see --help)" ;;
  esac
done

require_host
load() {
  if [ -f "$1" ]; then
    set -a
    # shellcheck disable=SC1090
    . "$1"
    set +a
  fi
}
load "$REPO_DIR/devbox/.env"
load "$REPO_DIR/testbox/.env"

labpc_log_init
audit uninstall.start "purge=${PURGE}" "close-ports=${CLOSE_PORTS}" "disable-socket=${DISABLE_SOCKET}"

REGISTRY_PORT="${REGISTRY_PORT:-5000}"
containers=()
while IFS= read -r c; do
  if [ -n "$c" ]; then containers+=("$c"); fi
done < <(podman ps -a --format '{{.Names}}' 2>/dev/null | grep -E '^(devbox-agent|devbox-registry|app-postgres|devbox-postgres|testbox-app|testbox-)' || true)

volumes=()
while IFS= read -r v; do
  if [ -n "$v" ]; then volumes+=("$v"); fi
done < <(podman volume ls --format '{{.Name}}' 2>/dev/null | grep -E '^(devbox_|testbox[-_])' || true)

images=()
while IFS= read -r i; do
  if [ -n "$i" ]; then images+=("$i"); fi
done < <(podman images --format '{{.Repository}}:{{.Tag}}' 2>/dev/null | \
  grep -E "^(localhost:${REGISTRY_PORT}/|devbox:|testbox-sampleapp:)" || true)

ports=()
if [ -f "$REPO_DIR/testbox/.env" ]; then
  while IFS= read -r line; do
    key="${line%%=*}"; val="${line#*=}"
    val="${val%\'}"; val="${val#\'}"
    case "$key" in *_HOST_PORT) ports+=("${val//\"/}") ;; esac
  done < <(grep -E '^[A-Z0-9_]+_HOST_PORT=' "$REPO_DIR/testbox/.env" || true)
fi

echo "LabPC uninstall plan:"
echo "  containers: ${containers[*]:-none}"
echo "  network:    labpc-net"
echo "  wrapper:    $HOME/.local/bin/opencode (only if it points here)"
echo "  volumes:    $([ "$PURGE" = 1 ] && echo "${volumes[*]:-none}" || echo 'kept')"
echo "  images:     $([ "$PURGE" = 1 ] && echo "${images[*]:-none}" || echo 'kept')"
echo "  env files:  $([ "$PURGE" = 1 ] && echo 'removed' || echo 'kept')"
echo "  firewall:   $([ "$CLOSE_PORTS" = 1 ] && echo "${ports[*]:-none}" || echo 'unchanged')"

if [ "$PURGE" = 1 ]; then
  if [ "$ASSUME_YES" != 1 ] || [ "$FORCE" != 1 ]; then
    warn "purge deletes the dev DB, registry images, sessions, uploads, and secrets."
    confirm_word ERASE "Type ERASE to confirm" || die "aborted"
  fi
fi

for c in "${containers[@]}"; do
  run podman rm -f "$c" >/dev/null 2>&1 || true
done
run podman network rm labpc-net >/dev/null 2>&1 || true

wrapper="$HOME/.local/bin/opencode"
if [ -L "$wrapper" ] && [ "$(readlink -f "$wrapper" 2>/dev/null || true)" = "$(readlink -f "$REPO_DIR/devbox/opencode-host.sh" 2>/dev/null || true)" ]; then
  run rm -f "$wrapper"
fi

if [ "$PURGE" = 1 ]; then
  for v in "${volumes[@]}"; do
    run podman volume rm -f "$v" >/dev/null 2>&1 || true
  done
  for i in "${images[@]}"; do
    run podman rmi -f "$i" >/dev/null 2>&1 || true
  done
  run rm -f "$REPO_DIR/devbox/.env" "$REPO_DIR/testbox/.env"
  run rm -rf "$REPO_DIR/.state"
  while IFS= read -r f; do
    run rm -f "$f"
  done < <(find "$REPO_DIR/testbox/apps" -maxdepth 1 -name '*.env' ! -name '.env.example' -print 2>/dev/null || true)
fi

if [ "$CLOSE_PORTS" = 1 ]; then
  platform_detect
  for p in "${ports[@]}"; do
    platform_close_port "$p"
  done
fi

if [ "$DISABLE_SOCKET" = 1 ]; then
  run systemctl --user disable --now podman.socket || warn "could not disable podman.socket"
fi

if [ "$PURGE" = 1 ]; then
  audit uninstall.complete status=purge
  _logdir="${LABPC_LOG_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/labpc/logs}"
  case "$_logdir" in
    ""|"/") warn "refusing to remove unsafe log dir: $_logdir" ;;
    */labpc/logs|*/labpc) rm -rf "$_logdir" 2>/dev/null || true ;;
    *) warn "not removing non-standard log dir: $_logdir" ;;
  esac
  ok "LabPC removed (volumes, images, env purged)."
else
  audit uninstall.complete status=kept
  ok "LabPC containers and network removed; data volumes, images, and env kept."
fi
