#!/usr/bin/env bash
# setup-testbox.sh — idempotent multi-project testbed bootstrap (Fedora host).
# One compose service per project (testbox-<app>) on the shared app-postgres +
# devbox-registry + labpc-net. See testbox/README.md and
# docs/superpowers/plans/2026-12-28-multi-project-testbed.md.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TESTBOX_DIR="$SCRIPT_DIR/testbox"
COMPOSE_FILE="$TESTBOX_DIR/compose.yaml"

log()  { printf '\033[36m[%s]\033[0m %s\n' "$(date +%H:%M:%S)" "$*"; }
ok()   { printf '\033[32m[OK]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[WARN]\033[0m %s\n' "$*"; }
die()  { printf '\033[31m[ERR]\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Usage: setup-testbox.sh [--project <name>]

Bootstraps enabled testbox projects (one container each) from testbox/.env.
Without --project, all TESTBOX_PROJECTS are deployed. Re-run to redeploy.
EOF
}

TARGET=""
while [ $# -gt 0 ]; do
  case "$1" in
    --project) TARGET="${2:-}"; [ -n "$TARGET" ] || die "--project needs a name"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1 (see --help)" ;;
  esac
done

# --- load env (devbox DB creds + testbox per-project config) ------------------
for f in "$SCRIPT_DIR/devbox/.env" "$TESTBOX_DIR/.env"; do
  if [ -f "$f" ]; then
    set -a
    # shellcheck disable=SC1090
    source "$f"
    set +a
  fi
done

PROJECTS="${TESTBOX_PROJECTS:-}"
[ -n "$PROJECTS" ] || die "TESTBOX_PROJECTS is empty (set it in testbox/.env)"
REGISTRY_PORT="${REGISTRY_PORT:-5000}"
PG_USER="${PG_USER:-admin}"
PG_PASSWORD="${PG_PASSWORD:-devpass}"
PG_DB="${PG_DB:-app_dev}"

# --- validations -------------------------------------------------------------
for c in podman podman-compose curl; do
  command -v "$c" >/dev/null 2>&1 || die "$c missing"
done
podman info >/dev/null 2>&1 || die "rootless podman not functional"

if ! podman ps --format '{{.Names}}' | grep -qx 'app-postgres'; then
  if podman ps -a --format '{{.Names}}' | grep -qx 'devbox-postgres'; then
    die "legacy devbox-postgres still exists. Run 'bash setup-laptop.sh' first."
  fi
  die "app-postgres is not running. Run 'bash setup-laptop.sh' first."
fi
podman network exists labpc-net >/dev/null 2>&1 || \
  die "shared network labpc-net missing. Run 'bash setup-laptop.sh' first."
curl -fsS --max-time 3 "http://127.0.0.1:${REGISTRY_PORT}/v2/" >/dev/null 2>&1 || \
  die "local registry not reachable at http://127.0.0.1:${REGISTRY_PORT}/v2/ (run 'bash setup-laptop.sh' first)."

# --- migration safety --------------------------------------------------------
# External literal volume: reuse existing uploads data (compose would prefix it).
if ! podman volume exists testbox-uploads >/dev/null 2>&1; then
  log "creating external volume testbox-uploads"
  podman volume create testbox-uploads >/dev/null
fi
if podman rm -f testbox-app >/dev/null 2>&1; then
  warn "removed legacy testbox-app container (superseded by testbox-<app>)"
fi

upper() { printf '%s' "$1" | tr '[:lower:]' '[:upper:]'; }
getv()  { printf '%s' "${!1:-}"; }

# --- select projects ---------------------------------------------------------
selected=()
for p in $PROJECTS; do
  if [ -z "$TARGET" ] || [ "$p" = "$TARGET" ]; then
    selected+=("$p")
  fi
done
[ "${#selected[@]}" -gt 0 ] || die "project '$TARGET' not in TESTBOX_PROJECTS ($PROJECTS)"

# reject duplicate host ports across all projects
declare -A seen_port=()
for p in $PROJECTS; do
  hp="$(getv "$(upper "$p")_HOST_PORT")"
  [ -n "$hp" ] || continue
  [ -n "${seen_port[$hp]:-}" ] && die "duplicate host port $hp ($p / ${seen_port[$hp]})"
  seen_port[$hp]="$p"
done

app_env_file() { # $1=project
  local f="$TESTBOX_DIR/apps/$1.env"
  if [ ! -f "$f" ]; then
    cp "$TESTBOX_DIR/apps/.env.example" "$f"
    chmod 600 "$f" 2>/dev/null || true
    ok "created $f from apps/.env.example"
  fi
}

ensure_db() { # $1=dbname $2=dbuser $3=dbpass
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

resolve_image() { # $1=prefix $2=image
  local pre="$1" img="$2" ctx df
  if [ "$img" = "testbox-smoke:latest" ]; then
    if ! podman image exists "$img" >/dev/null 2>&1; then
      log "building smoke image $img ..."
      podman build -t "$img" -f "$TESTBOX_DIR/Containerfile" "$TESTBOX_DIR"
    fi
    return 0
  fi
  ctx="$(getv "${pre}_BUILD_CONTEXT")"
  if [ -n "$ctx" ]; then
    df="$(getv "${pre}_DOCKERFILE")"; df="${df:-Dockerfile}"
    [ -f "$ctx/$df" ] || die "Dockerfile not found: $ctx/$df"
    log "building $img from $ctx ..."
    podman build -t "$img" -f "$ctx/$df" "$ctx"
  elif [[ "$img" == "localhost:${REGISTRY_PORT}/"* || "$img" == "127.0.0.1:${REGISTRY_PORT}/"* ]]; then
    log "pulling $img from local registry ..."
    podman pull --tls-verify=false "$img" >/dev/null
  else
    podman image exists "$img" >/dev/null 2>&1 || \
      die "image '$img' not found and no build context (${pre}_BUILD_CONTEXT empty)"
  fi
}

open_port() { # $1=hostport
  local port="$1/tcp"
  if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
    if firewall-cmd --query-port="$port" >/dev/null 2>&1; then
      ok "firewalld already allows $port"
    elif sudo firewall-cmd --permanent --add-port="$port" >/dev/null && sudo firewall-cmd --reload >/dev/null; then
      ok "firewalld opened $port"
    else
      warn "could not open $port; run: sudo firewall-cmd --permanent --add-port=$port && sudo firewall-cmd --reload"
    fi
  fi
}

wait_health() { # $1=hostport $2=healthpath $3=service
  local url="http://127.0.0.1:${1}${2}"
  log "waiting for $url ..."
  for _ in $(seq 1 30); do
    curl -fsS --max-time 3 "$url" >/dev/null 2>&1 && { ok "$3 healthy"; return 0; }
    sleep 1
  done
  podman logs --tail 30 "$3" 2>&1 || true
  die "$3 did not become healthy at $url"
}

deploy_project() { # $1=project
  local p="$1" pre img port hp health dbn dbu dbp
  pre="$(upper "$p")"
  img="$(getv "${pre}_IMAGE")"
  port="$(getv "${pre}_PORT")";  port="${port:-3000}"
  hp="$(getv "${pre}_HOST_PORT")"
  health="$(getv "${pre}_HEALTH_PATH")"; health="${health:-/health}"
  dbn="$(getv "${pre}_DB_NAME")"
  dbu="$(getv "${pre}_DB_USER")"
  dbp="$(getv "${pre}_DB_PASSWORD")"

  [ -n "$img" ] || die "${pre}_IMAGE empty in testbox/.env"
  [ -n "$hp" ]  || die "${pre}_HOST_PORT empty in testbox/.env"
  [[ "$port" =~ ^[0-9]+$ ]] || die "${pre}_PORT must be numeric"
  [[ "$hp" =~ ^[0-9]+$ ]]   || die "${pre}_HOST_PORT must be numeric"
  [ "$hp" != "$REGISTRY_PORT" ] || die "${pre}_HOST_PORT collides with registry port"
  [[ "$dbn" =~ ^[a-z_][a-z0-9_]*$ ]] || die "${pre}_DB_NAME invalid SQL identifier"
  [[ "$dbu" =~ ^[a-z_][a-z0-9_]*$ ]] || die "${pre}_DB_USER invalid SQL identifier"
  [ -n "$dbp" ] || die "${pre}_DB_PASSWORD empty"

  log "project $p (service testbox-$p, LAN :$hp)"
  app_env_file "$p"
  log "ensuring DB $dbn (role $dbu) on app-postgres ..."
  ensure_db "$dbn" "$dbu" "$dbp"
  ok "DB ready: $dbn (role $dbu)"
  resolve_image "$pre" "$img"
  podman rm -f "testbox-$p" >/dev/null 2>&1 || true
  podman-compose -f "$COMPOSE_FILE" up -d "testbox-$p"
  open_port "$hp"
  wait_health "$hp" "$health" "testbox-$p"
}

log "bootstrap starting (projects: ${selected[*]})"
for p in "${selected[@]}"; do
  deploy_project "$p"
done

lan_ip="$(hostname -I 2>/dev/null | awk '{print $1}')"; [ -n "$lan_ip" ] || lan_ip="<laptop-lan-ip>"
ok "testbed up."
for p in "${selected[@]}"; do
  pre="$(upper "$p")"
  hp="$(getv "${pre}_HOST_PORT")"; health="$(getv "${pre}_HEALTH_PATH")"; health="${health:-/health}"
  port="$(getv "${pre}_PORT")"; port="${port:-3000}"
  ok "  $p: local http://127.0.0.1:${hp}${health}  LAN http://${lan_ip}:${hp}${health}  devbox http://testbox-${p}:${port}${health}"
done
