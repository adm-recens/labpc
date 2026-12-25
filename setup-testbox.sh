#!/usr/bin/env bash
# setup-testbox.sh — one-shot bootstrap for the Fedora laptop testbox.
# Idempotent. Reuses app-postgres (devbox) on the shared labpc-net network.
# Docs: testbox/README.md
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TESTBOX_DIR="$SCRIPT_DIR/testbox"
log()  { printf '\033[36m[%s]\033[0m %s\n' "$(date +%H:%M:%S)" "$*"; }
ok()   { printf '\033[32m[OK]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[WARN]\033[0m %s\n' "$*"; }
die()  { printf '\033[31m[ERR]\033[0m %s\n' "$*" >&2; exit 1; }

# --- load env (devbox DB creds + testbox config) -----------------------------
if [ -f "$SCRIPT_DIR/devbox/.env" ]; then
  set -a
  # shellcheck disable=SC1091
  source "$SCRIPT_DIR/devbox/.env"
  set +a
fi
if [ -f "$TESTBOX_DIR/.env" ]; then
  set -a
  # shellcheck disable=SC1091
  source "$TESTBOX_DIR/.env"
  set +a
fi

PG_USER="${PG_USER:-admin}"
PG_PASSWORD="${PG_PASSWORD:-devpass}"
PG_DB="${PG_DB:-app_dev}"

APP_IMAGE="${APP_IMAGE:-testbox-smoke:latest}"
APP_BUILD_CONTEXT="${APP_BUILD_CONTEXT:-}"
APP_DOCKERFILE="${APP_DOCKERFILE:-Dockerfile}"
APP_PORT="${APP_PORT:-3000}"
TESTBOX_HOST_PORT="${TESTBOX_HOST_PORT:-8080}"
TESTBOX_HEALTH_PATH="${TESTBOX_HEALTH_PATH:-/health}"
TEST_DB_USER="${TEST_DB_USER:-app_test}"
TEST_DB_PASSWORD="${TEST_DB_PASSWORD:-testpass}"
TEST_DB_NAME="${TEST_DB_NAME:-app_test}"
REGISTRY_PORT="${REGISTRY_PORT:-5000}"

export PG_USER PG_PASSWORD PG_DB \
       APP_IMAGE APP_BUILD_CONTEXT APP_DOCKERFILE APP_PORT \
       TESTBOX_HOST_PORT TESTBOX_HEALTH_PATH \
       TEST_DB_USER TEST_DB_PASSWORD TEST_DB_NAME REGISTRY_PORT
export APP_ENV_FILE="$TESTBOX_DIR/app.env"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"

# --- validations -------------------------------------------------------------
for c in podman podman-compose curl; do
  command -v "$c" >/dev/null 2>&1 || die "$c missing"
done
podman info >/dev/null 2>&1 || die "rootless podman not functional"

[[ "$TEST_DB_USER" =~ ^[a-z_][a-z0-9_]*$ ]] || die "invalid TEST_DB_USER (use lowercase SQL identifier)"
[[ "$TEST_DB_NAME" =~ ^[a-z_][a-z0-9_]*$ ]] || die "invalid TEST_DB_NAME (use lowercase SQL identifier)"
[[ "$APP_PORT" =~ ^[0-9]+$ ]] || die "APP_PORT must be a number"
[[ "$TESTBOX_HOST_PORT" =~ ^[0-9]+$ ]] || die "TESTBOX_HOST_PORT must be a number"

if ! podman ps --format '{{.Names}}' | grep -qx 'app-postgres'; then
  if podman ps -a --format '{{.Names}}' | grep -qx 'devbox-postgres'; then
    die "legacy devbox-postgres still exists. Run 'bash setup-laptop.sh' first (renames app-postgres + labpc-net)."
  fi
  die "app-postgres is not running. Run 'bash setup-laptop.sh' first."
fi
podman network exists labpc-net >/dev/null 2>&1 || \
  die "shared network labpc-net missing. Run 'bash setup-laptop.sh' first."

if ! curl -fsS --max-time 3 "http://127.0.0.1:${REGISTRY_PORT}/v2/" >/dev/null 2>&1; then
  die "local registry not reachable at http://127.0.0.1:${REGISTRY_PORT}/v2/ (run 'bash setup-laptop.sh' first)."
fi

log "bootstrap starting"

# --- ensure dedicated test role + database on app-postgres -------------------
log "ensuring test role/db on app-postgres..."
podman exec -i app-postgres psql -U "$PG_USER" -d "$PG_DB" -v ON_ERROR_STOP=1 \
  -v tuser="$TEST_DB_USER" -v tpass="$TEST_DB_PASSWORD" -v tdb="$TEST_DB_NAME" <<'SQL'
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
ok "test DB ready: $TEST_DB_NAME (role $TEST_DB_USER)"

# --- app env file ------------------------------------------------------------
if [ ! -f "$APP_ENV_FILE" ]; then
  cp "$TESTBOX_DIR/app.env.example" "$APP_ENV_FILE"
  chmod 600 "$APP_ENV_FILE" 2>/dev/null || true
  ok "created $APP_ENV_FILE from example"
fi

# --- resolve app image -------------------------------------------------------
resolve_path() {
  case "$1" in
    /*) printf '%s' "$1" ;;
    *)  printf '%s' "$TESTBOX_DIR/$1" ;;
  esac
}

if [ -n "$APP_BUILD_CONTEXT" ]; then
  ctx="$(resolve_path "$APP_BUILD_CONTEXT")"
  [ -d "$ctx" ] || die "APP_BUILD_CONTEXT not found: $ctx"
  case "$APP_DOCKERFILE" in
    /*) df="$APP_DOCKERFILE" ;;
    *)  df="$ctx/$APP_DOCKERFILE" ;;
  esac
  [ -f "$df" ] || die "APP_DOCKERFILE not found: $df"
  log "building app image $APP_IMAGE from $ctx ..."
  podman build -t "$APP_IMAGE" -f "$df" "$ctx"
elif [ "$APP_IMAGE" = "testbox-smoke:latest" ]; then
  log "building smoke app image $APP_IMAGE ..."
  podman build -t "$APP_IMAGE" -f "$TESTBOX_DIR/Containerfile" "$TESTBOX_DIR"
elif [[ "$APP_IMAGE" == "localhost:${REGISTRY_PORT}/"* || "$APP_IMAGE" == "127.0.0.1:${REGISTRY_PORT}/"* ]]; then
  log "pulling $APP_IMAGE from local registry..."
  podman pull --tls-verify=false "$APP_IMAGE" >/dev/null
  ok "pulled $APP_IMAGE"
else
  podman image exists "$APP_IMAGE" >/dev/null 2>&1 || \
    die "APP_IMAGE '$APP_IMAGE' not found and APP_BUILD_CONTEXT is empty"
  ok "using prebuilt app image $APP_IMAGE"
fi

# --- start testbox-app -------------------------------------------------------
log "starting testbox-app..."
podman rm -f testbox-app >/dev/null 2>&1 || true
podman-compose -f "$TESTBOX_DIR/compose.yaml" up -d

# --- firewalld: open LAN port -------------------------------------------------
port="${TESTBOX_HOST_PORT}/tcp"
if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
  if firewall-cmd --query-port="$port" >/dev/null 2>&1; then
    ok "firewalld already allows $port"
  else
    log "opening $port in firewalld (sudo)..."
    if sudo firewall-cmd --permanent --add-port="$port" >/dev/null && \
       sudo firewall-cmd --reload >/dev/null; then
      ok "firewalld opened $port"
    else
      warn "could not open $port; run: sudo firewall-cmd --permanent --add-port=$port && sudo firewall-cmd --reload"
    fi
  fi
else
  warn "firewalld not active; ensure host firewall allows $port if needed"
fi

# --- health wait -------------------------------------------------------------
health_url="http://127.0.0.1:${TESTBOX_HOST_PORT}${TESTBOX_HEALTH_PATH}"
log "waiting for $health_url ..."
healthy=false
for _ in $(seq 1 30); do
  if curl -fsS --max-time 3 "$health_url" >/dev/null 2>&1; then
    healthy=true
    break
  fi
  sleep 1
done
if [ "$healthy" != true ]; then
  warn "healthcheck failed; recent logs:"
  podman logs --tail 30 testbox-app 2>&1 || true
  die "testbox-app did not become healthy at $health_url"
fi
ok "testbox-app healthy"

lan_ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
[ -n "$lan_ip" ] || lan_ip="<laptop-lan-ip>"

ok "testbox up."
ok "  local:   $health_url"
ok "  LAN:     http://${lan_ip}:${TESTBOX_HOST_PORT}${TESTBOX_HEALTH_PATH}"
ok "  devbox:  http://testbox-app:${APP_PORT}${TESTBOX_HEALTH_PATH}  (from devbox-agent)"
ok "  DB:      podman exec app-postgres psql -U $TEST_DB_USER -d $TEST_DB_NAME -c 'select 1'"
