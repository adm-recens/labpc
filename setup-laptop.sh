#!/usr/bin/env bash
# setup-laptop.sh — one-shot bootstrap for the Fedora laptop dev environment.
# Idempotent. Requires sudo for `admin` only for optional steps. SELinux enforcing.
# Docs: devbox/README.md
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
log()  { printf '\033[36m[%s]\033[0m %s\n' "$(date +%H:%M:%S)" "$*"; }
ok()   { printf '\033[32m[OK]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[WARN]\033[0m %s\n' "$*"; }
die()  { printf '\033[31m[ERR]\033[0m %s\n' "$*" >&2; exit 1; }

# --- load env (optional devbox/.env, else defaults) --------------------------
if [ -f "$SCRIPT_DIR/devbox/.env" ]; then
  set -a
  # shellcheck disable=SC1091
  source "$SCRIPT_DIR/devbox/.env"
  set +a
fi
PG_USER="${PG_USER:-admin}"
PG_PASSWORD="${PG_PASSWORD:-devpass}"
PG_DB="${PG_DB:-app_dev}"
# repo root = parent of devbox/ (and this script)
export REPO_DIR="${REPO_DIR:-$SCRIPT_DIR}"
# rootless runtime dir (fallback for odd setups)
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
# Agent runs as the invoking user (option B1 + UID-a): repo files created
# inside /workspace are owned by the same uid you use on the laptop.
export DEVBOX_UID="${DEVBOX_UID:-$(id -u)}"
export DEVBOX_GID="${DEVBOX_GID:-$(id -g)}"
# Provider API keys arrive from devbox/.env (gitignored); empty is fine —
# opencode will fall back to `opencode auth login` for missing providers.
export OPENROUTER_API_KEY="${OPENROUTER_API_KEY:-}"
export MOONSHOT_API_KEY="${MOONSHOT_API_KEY:-}"

# --- prerequisites -----------------------------------------------------------
command -v podman >/dev/null 2>&1 || die "podman missing. Install: sudo dnf install podman"
log "rootless podman: $(podman --version)"

# podman functional check (early, friendly message)
if ! podman info >/dev/null 2>&1; then
  warn "podman rootless not functional — running 'podman info' for diagnostics:"
  podman info 2>&1 | head -20 || true
  die "Fix podman (see https://docs.podman.io rootless setup) then re-run."
fi

log "bootstrap starting"

# --- ensure subuid/subgid ranges exist (rootless containers) -----------------
if ! grep -q "^$(id -un):" /etc/subuid 2>/dev/null; then
  log "adding subuid/subgid ranges for $(id -un)..."
  sudo usermod --add-subuids 100000-165535 --add-subgids 100000-165535 "$(id -un)"
  ok "subuid/subgid added (log out/in may be required)"
else
  ok "subuid/subgid already present"
fi

# --- plugins (copy from host if present) -------------------------------------
mkdir -p "$SCRIPT_DIR/devbox/plugins"
log "staging plugins..."
copy_plugin() {
  local dest="$1" src="$2"
  if [ -f "$src" ]; then
    cp "$src" "$dest"; ok "copied $(basename "$dest")"
  else
    warn "skip $(basename "$dest") (source missing: $src)"
  fi
}
copy_plugin "$SCRIPT_DIR/devbox/plugins/caveman.js"        "$HOME/.config/opencode/plugins/caveman/plugin.js"
copy_plugin "$SCRIPT_DIR/devbox/plugins/caveman-config.cjs" "$HOME/.config/opencode/plugins/caveman/caveman-config.cjs"
copy_plugin "$SCRIPT_DIR/devbox/plugins/graphify.js"       "$HOME/.config/opencode/plugins/graphify.js"

# --- SELinux label pre-check (informational only; compose uses :Z) -----------
if command -v getenforce >/dev/null 2>&1 && [ "$(getenforce)" = "Enforcing" ]; then
  ok "SELinux enforcing — compose :Z labels will relabel mounts"
fi

# --- podman-compose dependency ----------------------------------------------
if ! command -v podman-compose >/dev/null 2>&1; then
  log "installing podman-compose..."
  sudo dnf -y install podman-compose
fi

# --- build + start -----------------------------------------------------------
log "building devbox image..."
podman build -t devbox:latest -f "$SCRIPT_DIR/devbox/Containerfile" "$SCRIPT_DIR/devbox/"

log "starting devbox (agent + postgres)..."
export HOME PG_USER PG_PASSWORD PG_DB REPO_DIR XDG_RUNTIME_DIR \
       DEVBOX_UID DEVBOX_GID OPENROUTER_API_KEY MOONSHOT_API_KEY
podman-compose -f "$SCRIPT_DIR/devbox/compose.yaml" up -d

# --- install opencode config into the container (NOT repo-root .opencode/, so
# the Windows host opencode never sees it). The agent reads it from its own
# $HOME/.config/opencode (persisted in the `opencodeconfig` volume).
log "installing opencode config into the agent..."
podman exec devbox-agent mkdir -p /home/devbox/.config/opencode
podman cp "$SCRIPT_DIR/devbox/opencode.json" devbox-agent:/home/devbox/.config/opencode/opencode.json
ok "config installed at /home/devbox/.config/opencode/opencode.json"

ok "devbox up."
ok "  enter agent:   podman exec -it devbox-agent bash"
ok "  verify pg:     podman exec devbox-postgres psql -U $PG_USER -d $PG_DB -c 'select 1'"
ok "  then run the smoke test in devbox/README.md"