#!/usr/bin/env bash
# install.sh — LabPC interactive installer and updater.
# Host-only. Prefer this over calling setup-laptop.sh directly.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/lifecycle.sh
. "$REPO_DIR/lib/lifecycle.sh"
# shellcheck source=lib/platform.sh
. "$REPO_DIR/lib/platform.sh"

VERSION="$(cat "$REPO_DIR/VERSION" 2>/dev/null || echo 0.1.0)"
MODE="install"
ASSUME_YES=0
FORCE=0
NO_TESTBOX=0
WITH_TESTBOX=0
OFFLINE=0
FAST=0
LOCKED=0
UPDATE_SKILLS=0
EXTRA_SKILLS=""
EXTRA_PLUGINS=""
SKIP_VERIFY=0
GIT_SETUP=0
NO_GIT_SETUP=0
_FLAG_LOG_LEVEL=""
_FLAG_LOG_DEST=""
_FLAG_NO_AUDIT=0

usage() {
  cat <<EOF
LabPC installer ${VERSION}

Usage: ./install.sh [options]

  --yes                 non-interactive defaults
  --dry-run             print actions, change nothing
  --fresh               reinstall; keep DB/registry/uploads, remove sessions
  --clean               remove all LabPC data (needs --yes --force)
  --update              latest packages + skills, rebuild, restart
  --update-packages     latest packages only
  --update-skills       refresh vendored skills/plugins
  --update-extras       rebuild with current devbox/extras
  --locked              use .state/versions.lock
  --versions            print current and resolved versions
  --fast                allow cached package layers
  --offline             do not pull base images
  --no-testbox          skip sampleapp deployment
  --with-testbox        deploy sampleapp even if non-interactive
  --extra-skills DIR    copy extra skill packs into devbox/extras/skills
  --extra-plugins DIR   copy extra plugins into devbox/extras/plugins
  --skip-verify         skip post-install checks
  --force               allow destructive non-interactive actions
  --log-level quiet|info|debug (default info)
  --log-dest  file|journald|both|off (default file)
  --no-audit            disable audit trail
  --git-setup           configure GitHub SSH + GPG signing
  --no-git-setup        skip git setup even if interactive
  --version             print installer version
  -h, --help            show this help
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --yes) ASSUME_YES=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --fresh) MODE=fresh; shift ;;
    --clean) MODE=clean; shift ;;
    --update) MODE=update; UPDATE_SKILLS=1; shift ;;
    --update-packages) MODE=update; shift ;;
    --update-skills) MODE=update; UPDATE_SKILLS=1; shift ;;
    --update-extras) MODE=update; shift ;;
    --locked) LOCKED=1; shift ;;
    --versions) MODE=versions; shift ;;
    --fast) FAST=1; shift ;;
    --offline) OFFLINE=1; shift ;;
    --no-testbox) NO_TESTBOX=1; shift ;;
    --with-testbox) WITH_TESTBOX=1; shift ;;
    --extra-skills) EXTRA_SKILLS="${2:?}"; shift 2 ;;
    --extra-plugins) EXTRA_PLUGINS="${2:?}"; shift 2 ;;
    --skip-verify) SKIP_VERIFY=1; shift ;;
    --force) FORCE=1; shift ;;
    --log-level) _FLAG_LOG_LEVEL="${2:?}"; shift 2 ;;
    --log-dest) _FLAG_LOG_DEST="${2:?}"; shift 2 ;;
    --no-audit) _FLAG_NO_AUDIT=1; shift ;;
    --git-setup) GIT_SETUP=1; shift ;;
    --no-git-setup) NO_GIT_SETUP=1; shift ;;
    --version) echo "LabPC $VERSION"; exit 0 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1 (see --help)" ;;
  esac
done

require_host

if [ "$LOCKED" = 1 ] && { [ "$MODE" = "update" ] || [ "$MODE" = "fresh" ] || [ "$MODE" = "clean" ]; }; then
  die "--locked cannot be combined with --update/--fresh/--clean"
fi
if [ "$OFFLINE" = 1 ] && [ "$UPDATE_SKILLS" = 1 ]; then
  die "--offline cannot refresh skills; use --update-packages"
fi
if [ "$OFFLINE" = 1 ] && [ "$FAST" != 1 ]; then
  warn "offline mode implies --fast (use cached image layers)"
  FAST=1
fi

if [ "$MODE" = "versions" ]; then
  echo "LabPC $VERSION"
  if [ -f "$REPO_DIR/.state/versions.lock" ]; then
    echo "--- current (.state/versions.lock) ---"
    sed -n '1,40p' "$REPO_DIR/.state/versions.lock"
  else
    echo "no current version lock; run ./install.sh --update"
  fi
  if [ -x "$REPO_DIR/tools/resolve-versions.sh" ]; then
    echo "--- resolved ---"
    "$REPO_DIR/tools/resolve-versions.sh" --print 2>/dev/null || true
  fi
  exit 0
fi

gen_secret() { python3 -c 'import secrets; print(secrets.token_urlsafe(24))'; }

load_env_file() {
  [ -f "$1" ] || return 0
  set -a
  # shellcheck disable=SC1090
  . "$1"
  set +a
}

detect_auth_keys() {
  local auth="$HOME/.local/share/opencode/auth.json"
  [ -f "$auth" ] || return 1
  python3 - "$auth" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding='utf-8'))
except Exception:
    sys.exit(1)
found = 0
for prov, out in (('openrouter', 'OPENROUTER_API_KEY'), ('moonshotai', 'MOONSHOT_API_KEY'), ('gemini', 'GEMINI_API_KEY')):
    v = d.get(prov) or {}
    k = v.get('key') or v.get('apiKey') or v.get('api_key')
    if k:
        print(f'{out}={k}')
        found += 1
sys.exit(0 if found else 1)
PY
}

has_install() {
  grep -qx devbox-agent < <(podman ps -a --format '{{.Names}}' 2>/dev/null) || \
    [ -f "$REPO_DIR/devbox/.env" ]
}

detect_mode() {
  if [ "$ASSUME_YES" = 1 ] || [ ! -t 0 ]; then
    return 0
  fi
  if ! has_install; then
    MODE=install
    return 0
  fi
  cat >&2 <<'EOF'
Existing LabPC state detected:
  1) Update/reinstall (keep DB and data)
  2) Fresh (keep DB, remove sessions/config/cache)
  3) Clean (remove all LabPC data)
  4) Verify only
  5) Cancel
EOF
  local choice
  choice="$(prompt_value "Choice" "1")"
  case "$choice" in
    1) MODE=update ;;
    2) MODE=fresh ;;
    3) MODE=clean ;;
    4) MODE=verify ;;
    5) exit 0 ;;
    *) die "invalid choice" ;;
  esac
}

detect_mode

load_env_file "$REPO_DIR/devbox/.env"
load_env_file "$REPO_DIR/testbox/.env"

[ -n "$_FLAG_LOG_LEVEL" ] && LABPC_LOG_LEVEL="$_FLAG_LOG_LEVEL"
[ -n "$_FLAG_LOG_DEST" ] && LABPC_LOG_DEST="$_FLAG_LOG_DEST"
[ "$_FLAG_NO_AUDIT" = 1 ] && LABPC_AUDIT=0
_LABPC_LOG_DIR_CFG="${LABPC_LOG_DIR:-}"

labpc_log_init
trap 'rc=$?; audit install.end status=$rc; _labpc_tmpfile_cleanup' EXIT
audit install.start mode="$MODE" version="$VERSION" tty="$([ -t 0 ] && echo 1 || echo 0)"

if [ "$MODE" != "verify" ]; then
  if [ "$DRY_RUN" = 1 ]; then
    platform_detect
    log "dry-run: would ensure dependencies and compose provider"
  else
    platform_ensure_base_deps
    platform_ensure_compose
    platform_check_subuid
    platform_check_podman
  fi
fi

PG_USER="${PG_USER:-devbox}"
PG_PASSWORD="${PG_PASSWORD:-}"
PG_DB="${PG_DB:-app_dev}"
REGISTRY_PORT="${REGISTRY_PORT:-5000}"
PROJECTS_DIR="${PROJECTS_DIR:-$HOME/Projects}"
PG_IMAGE="${PG_IMAGE:-}"
REGISTRY_IMAGE="${REGISTRY_IMAGE:-}"
TESTBOX_PROJECTS="${TESTBOX_PROJECTS:-sampleapp}"
SAMPLEAPP_HOST_PORT="${SAMPLEAPP_HOST_PORT:-8081}"
SAMPLEAPP_DB_NAME="${SAMPLEAPP_DB_NAME:-sampleapp_test}"
SAMPLEAPP_DB_USER="${SAMPLEAPP_DB_USER:-sampleapp_test}"
SAMPLEAPP_DB_PASSWORD="${SAMPLEAPP_DB_PASSWORD:-}"

pgdata_exists=0
if podman volume exists devbox_pgdata >/dev/null 2>&1; then pgdata_exists=1; fi

if [ "$MODE" != "verify" ]; then
  if [ "$ASSUME_YES" != 1 ] && [ -t 0 ]; then
    PG_USER="$(prompt_value "Postgres user" "$PG_USER")"
    PG_DB="$(prompt_value "Postgres database" "$PG_DB")"
    PROJECTS_DIR="$(prompt_value "Projects directory" "$PROJECTS_DIR")"
    REGISTRY_PORT="$(prompt_value "Local registry port" "$REGISTRY_PORT")"
  fi
  PROJECTS_DIR="${PROJECTS_DIR/#\~/$HOME}"

  if [ "$MODE" = "clean" ]; then
    PG_PASSWORD=""
    SAMPLEAPP_DB_PASSWORD=""
  fi
  if [ -z "$PG_PASSWORD" ] || [ "$PG_PASSWORD" = "CHANGE_ME_generate_me" ]; then
    if [ "$pgdata_exists" = 1 ] && [ "$MODE" != "clean" ]; then
      die "PG_PASSWORD is missing while pgdata exists; restore the previous devbox/.env or rerun with --clean"
    fi
    PG_PASSWORD="$(gen_secret)"
    ok "generated a new Postgres password"
    audit secret.generate name=PG_PASSWORD
  elif [ "$PG_PASSWORD" = "devpass" ]; then
    if [ "$pgdata_exists" = 1 ] && [ "$MODE" != "clean" ]; then
      warn "using legacy devpass with existing pgdata; rotate it manually when convenient"
    else
      PG_PASSWORD="$(gen_secret)"
      ok "generated a new Postgres password"
      audit secret.generate name=PG_PASSWORD
    fi
  fi

  if [ -z "$SAMPLEAPP_DB_PASSWORD" ] || [ "$SAMPLEAPP_DB_PASSWORD" = "CHANGE_ME_generate_me" ]; then
    SAMPLEAPP_DB_PASSWORD="$(gen_secret)"
    audit secret.generate name=SAMPLEAPP_DB_PASSWORD
  fi

  # Provider keys: reuse host auth.json when available, otherwise keep env/prompt.
  if [ "$ASSUME_YES" != 1 ] && [ -t 0 ]; then
    _keys="$(mktemp)"
    chmod 600 "$_keys"
    _LABPC_TMPFILES+=("$_keys")
    if detect_auth_keys >"$_keys" 2>/dev/null; then
      if ask_yes_no "Reuse provider keys from host opencode auth?" y; then
        while IFS='=' read -r k v; do
          case "$k" in
            OPENROUTER_API_KEY) OPENROUTER_API_KEY="$v" ;;
            MOONSHOT_API_KEY) MOONSHOT_API_KEY="$v" ;;
            GEMINI_API_KEY) GEMINI_API_KEY="$v" ;;
          esac
        done < "$_keys"
        ok "imported host provider keys"
      fi
    fi
    _new_key="$(prompt_secret "OPENROUTER_API_KEY (blank to keep $(mask_secret "${OPENROUTER_API_KEY:-}"))")"
    if [ -n "$_new_key" ]; then OPENROUTER_API_KEY="$_new_key"; fi
    rm -f "$_keys"
  fi
  OPENROUTER_API_KEY="${OPENROUTER_API_KEY:-}"
  MOONSHOT_API_KEY="${MOONSHOT_API_KEY:-}"
  GEMINI_API_KEY="${GEMINI_API_KEY:-}"

  if [ "$NO_TESTBOX" != 1 ] && [ "$WITH_TESTBOX" = 1 ]; then
    NO_TESTBOX=0
  elif [ "$NO_TESTBOX" != 1 ] && [ "$ASSUME_YES" != 1 ] && [ -t 0 ]; then
    ask_yes_no "Deploy the built-in sampleapp testbox?" y || NO_TESTBOX=1
  elif [ "$ASSUME_YES" = 1 ]; then
    [ "$WITH_TESTBOX" = 1 ] || NO_TESTBOX=1
  fi

  if [ "$ASSUME_YES" != 1 ] && [ -t 0 ] && [ "$NO_TESTBOX" != 1 ]; then
    SAMPLEAPP_HOST_PORT="$(prompt_value "sampleapp host port" "$SAMPLEAPP_HOST_PORT")"
  fi

  if [ "$ASSUME_YES" != 1 ] && [ -t 0 ]; then
    log "logging profile: quiet( errors), info(recommended), debug( commands)"
    _level="$(prompt_value "Log level" "${LABPC_LOG_LEVEL:-info}")"
    case "$_level" in quiet|info|debug) LABPC_LOG_LEVEL="$_level" ;; *) warn "invalid; using info"; LABPC_LOG_LEVEL=info ;; esac
    _dest="$(prompt_value "Log destination (file|journald|both|off)" "${LABPC_LOG_DEST:-file}")"
    case "$_dest" in file|journald|both|off) LABPC_LOG_DEST="$_dest" ;; *) warn "invalid; using file"; LABPC_LOG_DEST=file ;; esac
    _audit_default="n"; [ "${LABPC_AUDIT:-1}" = 1 ] && _audit_default="y"
    if ask_yes_no "Enable audit trail?" "$_audit_default"; then
      LABPC_AUDIT=1
    else
      LABPC_AUDIT=0
    fi
    labpc_log_init
  fi

  [[ "$PG_USER" =~ ^[a-z_][a-z0-9_]*$ ]] || die "invalid PG_USER"
  [[ "$PG_DB" =~ ^[a-z_][a-z0-9_]*$ ]] || die "invalid PG_DB"
  [[ "$REGISTRY_PORT" =~ ^[0-9]+$ ]] || die "invalid REGISTRY_PORT"
  [[ "$SAMPLEAPP_HOST_PORT" =~ ^[0-9]+$ ]] || die "invalid SAMPLEAPP_HOST_PORT"
  [[ "$SAMPLEAPP_DB_NAME" =~ ^[a-z_][a-z0-9_]*$ ]] || die "invalid SAMPLEAPP_DB_NAME"
  [[ "$SAMPLEAPP_DB_USER" =~ ^[a-z_][a-z0-9_]*$ ]] || die "invalid SAMPLEAPP_DB_USER"

  if [ "$DRY_RUN" != 1 ] && [ -d "$EXTRA_SKILLS" ]; then
    log "copying extra skills from $EXTRA_SKILLS"
    mkdir -p "$REPO_DIR/devbox/extras/skills"
    cp -a "$EXTRA_SKILLS"/. "$REPO_DIR/devbox/extras/skills"/
  elif [ "$DRY_RUN" != 1 ] && [ -n "$EXTRA_SKILLS" ]; then
    die "extra skills directory not found: $EXTRA_SKILLS"
  fi
  if [ "$DRY_RUN" != 1 ] && [ -d "$EXTRA_PLUGINS" ]; then
    log "copying extra plugins from $EXTRA_PLUGINS"
    mkdir -p "$REPO_DIR/devbox/extras/plugins"
    cp -a "$EXTRA_PLUGINS"/. "$REPO_DIR/devbox/extras/plugins"/
  elif [ "$DRY_RUN" != 1 ] && [ -n "$EXTRA_PLUGINS" ]; then
    die "extra plugins directory not found: $EXTRA_PLUGINS"
  fi
fi

if [ "$DRY_RUN" = 1 ]; then
  log "dry-run plan"
  echo "  mode: $MODE"
  echo "  user: $PG_USER  db: $PG_DB  projects: $PROJECTS_DIR"
  echo "  registry: 127.0.0.1:$REGISTRY_PORT"
  echo "  testbox: $([ "$NO_TESTBOX" = 1 ] && echo disabled || echo sampleapp:$SAMPLEAPP_HOST_PORT)"
  echo "  cache: $([ "$FAST" = 1 ] && echo cached || echo fresh-package-layers)"
  exit 0
fi

if [ "$MODE" = "clean" ]; then
  if [ "$ASSUME_YES" != 1 ] || [ "$FORCE" != 1 ]; then
    confirm_word ERASE "This deletes all LabPC containers and volumes. Type ERASE" || die "aborted"
  fi
fi

remove_containers() {
  run podman rm -f devbox-agent devbox-registry app-postgres >/dev/null 2>&1 || true
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    run podman rm -f "$c" >/dev/null 2>&1 || true
  done < <(podman ps -a --format '{{.Names}}' 2>/dev/null | grep '^testbox-' || true)
}

remove_volumes() {
  local v
  while IFS= read -r v; do
    [ -n "$v" ] || continue
    run podman volume rm -f "$v" >/dev/null 2>&1 || true
  done < <(podman volume ls --format '{{.Name}}' 2>/dev/null | grep -E '^(devbox_|testbox-uploads-)' || true)
}

if [ "$MODE" = "fresh" ] || [ "$MODE" = "clean" ]; then
  log "removing LabPC containers"
  remove_containers
fi
if [ "$MODE" = "fresh" ]; then
  log "removing opencode state volumes"
  for v in devbox_opencodedata devbox_opencodeconfig devbox_opencodecache; do
    run podman volume rm -f "$v" >/dev/null 2>&1 || true
  done
fi
if [ "$MODE" = "clean" ]; then
  log "removing LabPC data volumes"
  remove_volumes
  run podman network rm labpc-net >/dev/null 2>&1 || true
  run rm -rf "$REPO_DIR/.state"
fi

write_env() {
  local dev_env="$REPO_DIR/devbox/.env" tb_env="$REPO_DIR/testbox/.env"
  [ -f "$dev_env" ] || cp "$REPO_DIR/devbox/.env.example" "$dev_env"
  [ -f "$tb_env" ] || cp "$REPO_DIR/testbox/.env.example" "$tb_env"
  chmod 600 "$dev_env" "$tb_env"
  env_upsert "$dev_env" PG_USER "$PG_USER"
  env_upsert "$dev_env" PG_PASSWORD "$PG_PASSWORD"
  env_upsert "$dev_env" PG_DB "$PG_DB"
  env_upsert "$dev_env" PG_IMAGE "$PG_IMAGE"
  env_upsert "$dev_env" REGISTRY_IMAGE "$REGISTRY_IMAGE"
  env_upsert "$dev_env" REGISTRY_PORT "$REGISTRY_PORT"
  env_upsert "$dev_env" PROJECTS_DIR "$PROJECTS_DIR"
  env_upsert "$dev_env" OPENROUTER_API_KEY "$OPENROUTER_API_KEY"
  env_upsert "$dev_env" MOONSHOT_API_KEY "$MOONSHOT_API_KEY"
  env_upsert "$dev_env" GEMINI_API_KEY "$GEMINI_API_KEY"
  env_upsert "$dev_env" GITHUB_TOKEN "${GITHUB_TOKEN:-}"
  env_upsert "$dev_env" CHROME_DEBUG_URL "${CHROME_DEBUG_URL:-}"

  env_upsert "$dev_env" LABPC_LOG_LEVEL "${LABPC_LOG_LEVEL:-info}"
  env_upsert "$dev_env" LABPC_LOG_DEST "${LABPC_LOG_DEST:-file}"
  env_upsert "$dev_env" LABPC_LOG_DIR "${_LABPC_LOG_DIR_CFG:-}"
  env_upsert "$dev_env" LABPC_AUDIT "${LABPC_AUDIT:-1}"
  env_upsert "$dev_env" LABPC_LOG_MAX_SIZE "${LABPC_LOG_MAX_SIZE:-1M}"
  env_upsert "$dev_env" LABPC_LOG_MAX_FILES "${LABPC_LOG_MAX_FILES:-3}"
  env_upsert "$dev_env" LABPC_CONTAINER_LOG "${LABPC_CONTAINER_LOG:-journald}"
  env_upsert "$dev_env" LABPC_CONTAINER_LOG_MAX_SIZE "${LABPC_CONTAINER_LOG_MAX_SIZE:-10m}"
  env_upsert "$dev_env" LABPC_CONTAINER_LOG_MAX_FILES "${LABPC_CONTAINER_LOG_MAX_FILES:-3}"

  env_upsert "$tb_env" TESTBOX_PROJECTS "sampleapp"
  env_upsert "$tb_env" REGISTRY_PORT "$REGISTRY_PORT"
  env_upsert "$tb_env" SAMPLEAPP_IMAGE "testbox-sampleapp:latest"
  env_upsert "$tb_env" SAMPLEAPP_PORT "3000"
  env_upsert "$tb_env" SAMPLEAPP_HOST_PORT "$SAMPLEAPP_HOST_PORT"
  env_upsert "$tb_env" SAMPLEAPP_HEALTH_PATH "/health"
  env_upsert "$tb_env" SAMPLEAPP_DB_NAME "$SAMPLEAPP_DB_NAME"
  env_upsert "$tb_env" SAMPLEAPP_DB_USER "$SAMPLEAPP_DB_USER"
  env_upsert "$tb_env" SAMPLEAPP_DB_PASSWORD "$SAMPLEAPP_DB_PASSWORD"
  env_upsert "$tb_env" SAMPLEAPP_MEM "512m"
  env_upsert "$tb_env" SAMPLEAPP_UID "1000"
  env_upsert "$tb_env" SAMPLEAPP_GID "1000"
  env_upsert "$tb_env" SAMPLEAPP_BUILD_CONTEXT ""
  env_upsert "$tb_env" SAMPLEAPP_DOCKERFILE "Dockerfile"
  mkdir -p "$REPO_DIR/testbox/apps"
  [ -f "$REPO_DIR/testbox/apps/sampleapp.env" ] || \
    cp "$REPO_DIR/testbox/apps/.env.example" "$REPO_DIR/testbox/apps/sampleapp.env"
  chmod 600 "$REPO_DIR/testbox/apps/sampleapp.env"
}

generate_config() {
  local base="$REPO_DIR/devbox/opencode.json" out="$REPO_DIR/.state/opencode.generated.json"
  install -d -m 700 "$REPO_DIR/.state"
  chmod 700 "$REPO_DIR/.state"
  python3 - "$base" "$REPO_DIR/devbox/extras" "$out" <<'PY'
import json, os, sys
base, extras, out = sys.argv[1:4]
cfg = json.load(open(base, encoding='utf-8'))
skills = cfg.setdefault('skills', [])
if '/opt/opencode/extras/skills' not in skills:
    skills.append('/opt/opencode/extras/skills')
plugins = cfg.setdefault('plugin', [])
pdir = os.path.join(extras, 'plugins')
if os.path.isdir(pdir):
    for name in sorted(os.listdir(pdir)):
        if name.endswith(('.js', '.cjs', '.mjs')):
            p = '/opt/opencode/extras/plugins/' + name
            if p not in plugins:
                plugins.append(p)
json.dump(cfg, open(out, 'w', encoding='utf-8'), indent=2)
os.chmod(out, 0o600)
print(out)
PY
}

if [ "$UPDATE_SKILLS" = 1 ]; then
  if [ -x "$REPO_DIR/tools/vendor-update.sh" ]; then
    log "updating vendored skills/plugins from upstream"
    "$REPO_DIR/tools/vendor-update.sh" --apply
  else
    warn "tools/vendor-update.sh missing; keeping vendored snapshots"
  fi
fi

CONFIG_FILE=""
if [ "$MODE" != "verify" ]; then
  mkdir -p "$PROJECTS_DIR"
  write_env
  CONFIG_FILE="$(generate_config)"
fi

VERSION_FILE=""
if [ "$LOCKED" = 1 ]; then
  [ -f "$REPO_DIR/.state/versions.lock" ] || die "--locked requires .state/versions.lock"
  VERSION_FILE="$REPO_DIR/.state/versions.lock"
elif [ "$MODE" != "verify" ] && [ "$OFFLINE" = 0 ] && [ -x "$REPO_DIR/tools/resolve-versions.sh" ]; then
  VERSION_FILE="$REPO_DIR/.state/resolved.env"
  "$REPO_DIR/tools/resolve-versions.sh" --write "$VERSION_FILE"
fi

SETUP_ARGS=(--config-file "$CONFIG_FILE")
if [ -n "$VERSION_FILE" ]; then SETUP_ARGS+=(--version-file "$VERSION_FILE"); fi
if [ "$FAST" = 1 ]; then SETUP_ARGS+=(--fast); fi
if [ "$OFFLINE" = 1 ]; then SETUP_ARGS+=(--offline); fi
if [ "$MODE" = "update" ] || [ "$MODE" = "fresh" ] || [ "$MODE" = "clean" ]; then
  SETUP_ARGS+=(--no-cache)
fi

if [ "$MODE" = "verify" ]; then
  log "verifying existing LabPC"
else
  log "running devbox setup"
  "$REPO_DIR/setup-laptop.sh" "${SETUP_ARGS[@]}"
fi

if [ "$MODE" != "verify" ] && [ "$NO_TESTBOX" != 1 ]; then
  log "deploying sampleapp testbox"
  TB_ARGS=()
  if [ "$FAST" = 1 ]; then TB_ARGS+=(--fast); fi
  if [ "$OFFLINE" = 1 ]; then TB_ARGS+=(--offline); fi
  if [ -n "$VERSION_FILE" ]; then TB_ARGS+=(--version-file "$VERSION_FILE"); fi
  "$REPO_DIR/setup-testbox.sh" "${TB_ARGS[@]}"
fi

if [ "$SKIP_VERIFY" != 1 ]; then
  log "verifying"
  curl -fsS --max-time 3 "http://127.0.0.1:${REGISTRY_PORT}/v2/" >/dev/null || die "registry check failed"
  podman exec devbox-agent opencode --version >/dev/null || die "opencode check failed"
  podman exec devbox-agent podman-remote info >/dev/null || die "podman-remote check failed"
  test -L "$HOME/.local/bin/opencode" || warn "host wrapper missing at ~/.local/bin/opencode"
  if [ "$MODE" != "verify" ] && [ "$NO_TESTBOX" != 1 ]; then
    curl -fsS --max-time 5 "http://127.0.0.1:${SAMPLEAPP_HOST_PORT}/health" >/dev/null || die "sampleapp health check failed"
  fi
  ok "verification passed"
fi

if [ "$GIT_SETUP" = 1 ] && [ ! -t 0 ]; then
  warn "--git-setup requires an interactive terminal; skipping"
  GIT_SETUP=0
fi
if [ "$GIT_SETUP" = 1 ] || { [ "$NO_GIT_SETUP" != 1 ] && [ "$ASSUME_YES" != 1 ] && [ -t 0 ] && ask_yes_no "Configure GitHub SSH + GPG signing now?" n; }; then
  if [ -x "$REPO_DIR/tools/git-setup.sh" ]; then
    "$REPO_DIR/tools/git-setup.sh" init || warn "git setup completed with issues"
  fi
fi

ok "LabPC ${VERSION} ready."
ok "  opencode: cd $PROJECTS_DIR/<project> && opencode"
ok "  update:   ./install.sh --update"
ok "  versions: ./install.sh --versions"
ok "  remove:   ./uninstall.sh"
