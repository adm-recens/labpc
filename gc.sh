#!/usr/bin/env bash
# gc.sh — infra garbage collection for the laptop harness (host).
#   gc.sh report            # read-only: disk/image/volume/registry state
#   gc.sh images [--apply]  # reclaim unused/intermediate images
#   gc.sh registry [--apply]# per-repo tag retention + offline registry GC
#   gc.sh all [--apply]     # images then registry
#
# Keep-set for registry = every pinned tag in testbox/.env (<APP>_IMAGE) plus
# GC_KEEP_TAGS. Deletion needs REGISTRY_STORAGE_DELETE_ENABLED=true on the
# registry (devbox/compose.yaml). Never touches volumes or data.
# See testbox/README.md and docs/architecture.md.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REGISTRY_VOLUME="${REGISTRY_VOLUME:-devbox_registrydata}"
REGISTRY_IMAGE="${REGISTRY_IMAGE:-docker.io/library/registry:latest}"
REGISTRY_CFG="/etc/docker/registry/config.yml"

log()  { printf '\033[36m[%s]\033[0m %s\n' "$(date +%H:%M:%S)" "$*"; }
ok()   { printf '\033[32m[OK]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[WARN]\033[0m %s\n' "$*"; }
die()  { printf '\033[31m[ERR]\033[0m %s\n' "$*" >&2; exit 1; }

for f in "$SCRIPT_DIR/devbox/.env" "$SCRIPT_DIR/testbox/.env"; do
  if [ -f "$f" ]; then
    set -a
    # shellcheck disable=SC1090
    source "$f"
    set +a
  fi
done
REGISTRY_PORT="${REGISTRY_PORT:-5000}"
REGISTRY_URL="http://127.0.0.1:${REGISTRY_PORT}"
command -v podman >/dev/null 2>&1 || die "podman missing (run on host)"
command -v curl   >/dev/null 2>&1 || die "curl missing"
command -v python3 >/dev/null 2>&1 || die "python3 missing"

upper() { printf '%s' "$1" | tr '[:lower:]' '[:upper:]'; }
getv()  { printf '%s' "${!1:-}"; }

json_list() { python3 -c 'import sys,json;d=json.load(sys.stdin);print("\n".join(d.get(sys.argv[1]) or []))' "$1"; }

pinned_tags() {
  local p pre img
  for p in ${TESTBOX_PROJECTS:-}; do
    pre="$(upper "$p")"; img="$(getv "${pre}_IMAGE")"
    [ -n "$img" ] && printf '%s\n' "${img##*:}"
  done
}

keep_tokens() {
  { pinned_tags; for t in ${GC_KEEP_TAGS:-}; do printf '%s\n' "$t"; done; } | sort -u
}

report() {
  log "podman system df"
  podman system df || true
  echo
  log "pinned project images (keep)"
  pinned_tags || true
  echo
  log "registry catalog"
  curl -fsS "$REGISTRY_URL/v2/_catalog" 2>/dev/null || warn "registry not reachable";
  echo
  local repos repo
  repos="$(curl -fsS "$REGISTRY_URL/v2/_catalog" 2>/dev/null | json_list repositories || true)"
  for repo in $repos; do
    printf '  %s: ' "$repo"
    curl -fsS "$REGISTRY_URL/v2/$repo/tags/list" 2>/dev/null | json_list tags | tr '\n' ' '; echo
  done
  echo
  log "volumes"
  podman volume ls || true
}

images_apply() {
  report
  log "pruning images not used by any container (registry keeps rollback tags)"
  podman image prune -a -f
  ok "image prune done"
}

registry_delete() { # $1=repo $2=tag -> delete via API
  local code
  code="$(curl -s -o /dev/null -w '%{http_code}' -X DELETE "$REGISTRY_URL/v2/$1/manifests/$2")"
  case "$code" in
    202) ok "deleted $1:$2"; return 0 ;;
    404) warn "already gone $1:$2"; return 1 ;;
    405) warn "delete not enabled (set REGISTRY_STORAGE_DELETE_ENABLED=true and recreate registry)"; return 2 ;;
    *)   warn "delete $1:$2 -> HTTP $code"; return 1 ;;
  esac
}

registry_gc() {
  command -v podman >/dev/null 2>&1 || die "podman missing"
  podman volume exists "$REGISTRY_VOLUME" >/dev/null 2>&1 || die "volume $REGISTRY_VOLUME missing"
  log "stopping devbox-registry for offline GC"
  podman stop devbox-registry >/dev/null 2>&1 || true
  log "GC dry-run"
  podman run --rm --network none -v "$REGISTRY_VOLUME":/var/lib/registry \
    "$REGISTRY_IMAGE" garbage-collect "$REGISTRY_CFG" --dry-run || warn "dry-run reported issues"
  log "GC apply"
  if ! podman run --rm --network none -v "$REGISTRY_VOLUME":/var/lib/registry \
    "$REGISTRY_IMAGE" garbage-collect "$REGISTRY_CFG"; then
    podman start devbox-registry >/dev/null 2>&1 || true
    die "registry GC failed; registry restarted"
  fi
  podman start devbox-registry >/dev/null 2>&1 || true
  ok "registry GC done; registry restarted"
}

registry_apply() {
  report
  local repo tag repos deleted=0 delete_enabled=0 rc
  repos="$(curl -fsS "$REGISTRY_URL/v2/_catalog" | json_list repositories)"
  local keep; keep="$(keep_tokens)"
  for repo in $repos; do
    for tag in $(curl -fsS "$REGISTRY_URL/v2/$repo/tags/list" | json_list tags); do
      if grep -qx -- "$tag" < <(printf '%s\n' "$keep"); then
        continue
      fi
      log "retire $repo:$tag"
      rc=0
      registry_delete "$repo" "$tag" || rc=$?
      if [ "$rc" = 2 ]; then delete_enabled=1; fi
      if [ "$rc" = 0 ]; then deleted=$((deleted+1)); fi
    done
  done
  if [ "$delete_enabled" = 1 ]; then
    die "enable REGISTRY_STORAGE_DELETE_ENABLED=true in devbox/compose.yaml, recreate registry, re-run"
  fi
  if [ "$deleted" -gt 0 ]; then
    registry_gc
  else
    ok "no tags retired; skipping GC"
  fi
}

apply=0
[ "${2:-}" = "--apply" ] && apply=1
cmd="${1:-report}"
case "$cmd" in
  report|"") report ;;
  images)   if [ "$apply" = 1 ]; then images_apply; else report; fi ;;
  registry) if [ "$apply" = 1 ]; then registry_apply; else report; fi ;;
  all)      if [ "$apply" = 1 ]; then images_apply; registry_apply; else report; fi ;;
  -h|--help) sed -n '2,9p' "$0" ;;
  *) die "usage: gc.sh [report|images|registry|all] [--apply]" ;;
esac
