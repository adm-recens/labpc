#!/usr/bin/env bash
# setup-testbox.sh — deploy enabled testbox projects on the LabPC host.
# Prefer: ./install.sh. This script is the non-interactive engine.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TESTBOX_DIR="$SCRIPT_DIR/testbox"
COMPOSE_FILE="$TESTBOX_DIR/compose.yaml"
# shellcheck source=lib/lifecycle.sh
. "$SCRIPT_DIR/lib/lifecycle.sh"
# shellcheck source=lib/platform.sh
. "$SCRIPT_DIR/lib/platform.sh"

TARGET=""
NO_CACHE=1
FAST=0
PULL=always
VERSION_FILE=""

usage() {
  cat <<'EOF'
Usage: setup-testbox.sh [--project <name>] [--fast] [--no-cache] [--offline]

Deploys projects listed in TESTBOX_PROJECTS (default: sampleapp).
  --project <name>  deploy one project
  --fast            reuse build layers (may not be latest)
  --no-cache        force a fresh image build (default)
  --offline         do not pull from remote registries
  --version-file F  use pinned build versions from F
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --project) TARGET="${2:?}"; shift 2 ;;
    --fast) FAST=1; NO_CACHE=0; shift ;;
    --no-cache) NO_CACHE=1; shift ;;
    --offline) PULL=missing; shift ;;
    --version-file) VERSION_FILE="${2:?}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1 (see --help)" ;;
  esac
done

require_host
if [ "$PULL" = "missing" ] && [ "$FAST" != 1 ]; then
  warn "offline mode implies --fast (cached image layers)"
  FAST=1
  NO_CACHE=0
fi
for f in "$SCRIPT_DIR/devbox/.env" "$TESTBOX_DIR/.env"; do
  [ -f "$f" ] || die "missing $f; run ./install.sh first"
  set -a
  # shellcheck disable=SC1090
  . "$f"
  set +a
done
if [ -n "$VERSION_FILE" ]; then
  [ -f "$VERSION_FILE" ] || die "version file not found: $VERSION_FILE"
  set -a
  # shellcheck disable=SC1090
  . "$VERSION_FILE"
  set +a
fi

labpc_log_init

platform_detect
platform_ensure_compose
platform_check_podman

PROJECTS="${TESTBOX_PROJECTS:-sampleapp}"
REGISTRY_PORT="${REGISTRY_PORT:-5000}"
PG_USER="${PG_USER:-devbox}"
PG_PASSWORD="${PG_PASSWORD:-}"
PG_DB="${PG_DB:-app_dev}"
NODE_IMAGE="${NODE_IMAGE:-node:lts-alpine}"
[ -n "$PG_PASSWORD" ] || die "PG_PASSWORD empty in devbox/.env"

grep -qx app-postgres < <(podman ps --format '{{.Names}}') || {
  podman logs --tail 40 app-postgres 2>&1 || true
  die "app-postgres is not running; check the logs above and run ./install.sh"
}
podman network exists labpc-net >/dev/null 2>&1 || \
  die "labpc-net missing; run ./install.sh first"
curl -fsS --max-time 3 "http://127.0.0.1:${REGISTRY_PORT}/v2/" >/dev/null 2>&1 || \
  die "local registry unreachable at http://127.0.0.1:${REGISTRY_PORT}/v2/"

upper() { printf '%s' "$1" | tr '[:lower:]' '[:upper:]'; }
getv()  { printf '%s' "${!1:-}"; }

selected=()
for p in $PROJECTS; do
  [[ "$p" =~ ^[a-z][a-z0-9_]*$ ]] || die "invalid project name '$p' (lowercase letters, digits, underscore)"
  if [ -z "$TARGET" ] || [ "$p" = "$TARGET" ]; then
    selected+=("$p")
  fi
done
[ "${#selected[@]}" -gt 0 ] || die "project '$TARGET' not in TESTBOX_PROJECTS ($PROJECTS)"

declare -A seen_port=()
for p in $PROJECTS; do
  pre="$(upper "$p")"
  hp="$(getv "${pre}_HOST_PORT")"
  [ -n "$hp" ] || continue
  if [ -n "${seen_port[$hp]:-}" ]; then die "duplicate host port $hp ($p / ${seen_port[$hp]})"; fi
  seen_port[$hp]="$p"
done

app_env_file() {
  local f="$TESTBOX_DIR/apps/$1.env"
  if [ ! -f "$f" ]; then
    cp "$TESTBOX_DIR/apps/.env.example" "$f"
    chmod 600 "$f"
    ok "created $f"
  fi
}

ensure_db() { # $1=db $2=user $3=pass
  for _ in $(seq 1 30); do
    podman exec app-postgres pg_isready -U "$PG_USER" -d "$PG_DB" >/dev/null 2>&1 && break
    sleep 1
  done
  podman exec app-postgres pg_isready -U "$PG_USER" -d "$PG_DB" >/dev/null 2>&1 || {
    podman logs --tail 40 app-postgres 2>&1 || true
    die "app-postgres is not ready; check the logs above"
  }
  podman exec -i app-postgres psql -U "$PG_USER" -d "$PG_DB" -v ON_ERROR_STOP=1 \
    -v tuser="$2" -v tpass="$3" -v tdb="$1" <<'SQL'
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'tuser', :'tpass')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'tuser')
\gexec
SELECT format('ALTER ROLE %I WITH LOGIN PASSWORD %L', :'tuser', :'tpass')
\gexec
SELECT format('CREATE DATABASE %I OWNER %I', :'tdb', :'tuser')
WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = :'tdb')
\gexec
SELECT format('ALTER DATABASE %I OWNER TO %I', :'tdb', :'tuser')
\gexec
SQL
}

ensure_volume() { # $1=volume $2=uid $3=gid
  local vol="$1" uid="$2" gid="$3" mp
  if ! podman volume exists "$vol" >/dev/null 2>&1; then
    log "creating external volume $vol"
    podman volume create "$vol" >/dev/null
  fi
  mp="$(podman volume inspect -f '{{.Mountpoint}}' "$vol")"
  [ -n "$mp" ] || die "cannot resolve mountpoint for $vol"
  podman unshare chown -R "$uid:$gid" "$mp"
  ok "volume $vol writable by $uid:$gid"
}

resolve_image() { # $1=prefix $2=image
  local pre="$1" img="$2" ctx df
  if [ "$img" = "testbox-sampleapp:latest" ]; then
    local flags=(build --pull="$PULL")
    if [ "$NO_CACHE" = 1 ]; then flags+=(--no-cache); fi
    log "building sampleapp image"
    podman "${flags[@]}" --build-arg "NODE_IMAGE=$NODE_IMAGE" \
      -t "$img" -f "$TESTBOX_DIR/Containerfile" "$TESTBOX_DIR"
    return 0
  fi
  ctx="$(getv "${pre}_BUILD_CONTEXT")"
  if [ -n "$ctx" ]; then
    df="$(getv "${pre}_DOCKERFILE")"; df="${df:-Dockerfile}"
    [ -f "$ctx/$df" ] || die "Dockerfile not found: $ctx/$df"
    local flags=(build --pull="$PULL")
    if [ "$NO_CACHE" = 1 ]; then flags+=(--no-cache); fi
    log "building $img from $ctx"
    podman "${flags[@]}" -t "$img" -f "$ctx/$df" "$ctx"
  elif [[ "$img" == "localhost:${REGISTRY_PORT}/"* || "$img" == "127.0.0.1:${REGISTRY_PORT}/"* ]]; then
    log "pulling $img from local registry"
    podman pull --tls-verify=false "$img" >/dev/null
  else
    podman image exists "$img" >/dev/null 2>&1 || \
      die "image '$img' not found and no build context"
  fi
}

wait_health() { # $1=port $2=path $3=service
  local url="http://127.0.0.1:${1}${2}"
  log "waiting for $url"
  for _ in $(seq 1 30); do
    curl -fsS --max-time 3 "$url" >/dev/null 2>&1 && { ok "$3 healthy"; return 0; }
    sleep 1
  done
  podman logs --tail 40 "$3" 2>&1 || true
  die "$3 did not become healthy at $url"
}

deploy_project() { # $1=project
  local p="$1" pre img port hp health dbn dbu dbp uid gid vol
  pre="$(upper "$p")"
  img="$(getv "${pre}_IMAGE")"
  port="$(getv "${pre}_PORT")";  port="${port:-3000}"
  hp="$(getv "${pre}_HOST_PORT")"
  health="$(getv "${pre}_HEALTH_PATH")"; health="${health:-/health}"
  dbn="$(getv "${pre}_DB_NAME")"
  dbu="$(getv "${pre}_DB_USER")"
  dbp="$(getv "${pre}_DB_PASSWORD")"
  uid="$(getv "${pre}_UID")"; uid="${uid:-1000}"
  gid="$(getv "${pre}_GID")"; gid="${gid:-1000}"
  vol="$(getv "${pre}_UPLOADS_VOLUME")"; vol="${vol:-testbox-uploads-$p}"

  [ -n "$img" ] || die "${pre}_IMAGE empty"
  [ -n "$hp" ] || die "${pre}_HOST_PORT empty"
  [[ "$port" =~ ^[0-9]+$ ]] || die "${pre}_PORT must be numeric"
  [[ "$hp" =~ ^[0-9]+$ ]] || die "${pre}_HOST_PORT must be numeric"
  [ "$hp" != "$REGISTRY_PORT" ] || die "${pre}_HOST_PORT collides with registry"
  [[ "$dbn" =~ ^[a-z_][a-z0-9_]*$ ]] || die "${pre}_DB_NAME invalid"
  [[ "$dbu" =~ ^[a-z_][a-z0-9_]*$ ]] || die "${pre}_DB_USER invalid"
  [ -n "$dbp" ] || die "${pre}_DB_PASSWORD empty"
  [[ "$uid" =~ ^[0-9]+$ ]] || die "${pre}_UID must be numeric"
  [[ "$gid" =~ ^[0-9]+$ ]] || die "${pre}_GID must be numeric"
  case "$dbp" in CHANGE_ME*) die "set ${pre}_DB_PASSWORD in testbox/.env" ;; esac

  log "project $p (testbox-$p, LAN :$hp)"
  app_env_file "$p"
  ensure_db "$dbn" "$dbu" "$dbp"
  audit testbox.db.create "db=${dbn}" "user=${dbu}"
  ensure_volume "$vol" "$uid" "$gid"
  resolve_image "$pre" "$img"
  podman rm -f "testbox-$p" >/dev/null 2>&1 || true
  _tb_compose_args=(-f "$COMPOSE_FILE")
  if [ "${LABPC_CONTAINER_LOG:-journald}" = "json-file" ] && [ -f "$TESTBOX_DIR/compose.file-logs.yaml" ]; then
    _tb_compose_args+=(-f "$TESTBOX_DIR/compose.file-logs.yaml")
  fi
  compose "${_tb_compose_args[@]}" up -d "testbox-$p"
  audit testbox.deploy "project=${p}" "port=${hp}"
  platform_open_port "$hp"
  wait_health "$hp" "$health" "testbox-$p"
}

log "deploying: ${selected[*]}"
for p in "${selected[@]}"; do
  deploy_project "$p"
done

lan_ip="$(platform_lan_ip)"
ok "testbed up."
for p in "${selected[@]}"; do
  pre="$(upper "$p")"
  hp="$(getv "${pre}_HOST_PORT")"; health="$(getv "${pre}_HEALTH_PATH")"; health="${health:-/health}"
  port="$(getv "${pre}_PORT")"; port="${port:-3000}"
  ok "  $p: http://127.0.0.1:${hp}${health}  LAN http://${lan_ip}:${hp}${health}  devbox http://testbox-${p}:${port}${health}"
done
