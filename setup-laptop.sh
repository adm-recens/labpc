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
# Local loopback registry for dev -> testbox image push/pull workflow.
export REGISTRY_PORT="${REGISTRY_PORT:-5000}"
# repo root = parent of devbox/ (and this script)
export REPO_DIR="${REPO_DIR:-$SCRIPT_DIR}"
# host projects root mounted at /projects for the host opencode wrapper
export PROJECTS_DIR="${PROJECTS_DIR:-$HOME/Projects}"
mkdir -p "$PROJECTS_DIR"
PROJECTS_DIR="$(cd -P "$PROJECTS_DIR" && pwd)"
# rootless runtime dir (fallback for odd setups)
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
# Agent runs as the invoking user via userns_mode=keep-id (host and container
# UID/GID map 1:1), so files in /workspace and /projects stay host-owned.
export DEVBOX_UID="${DEVBOX_UID:-$(id -u)}"
export DEVBOX_GID="${DEVBOX_GID:-$(id -g)}"
# Provider API keys arrive from devbox/.env (gitignored); empty is fine —
# opencode will fall back to `opencode auth login` for missing providers.
export OPENROUTER_API_KEY="${OPENROUTER_API_KEY:-}"
export MOONSHOT_API_KEY="${MOONSHOT_API_KEY:-}"
export GEMINI_API_KEY="${GEMINI_API_KEY:-}"
if [ -z "$OPENROUTER_API_KEY" ]; then
  warn "OPENROUTER_API_KEY empty — default model (openrouter/deepseek/deepseek-v4-pro) will fail; set it in devbox/.env or run opencode auth login inside the agent"
fi

# --- prerequisites -----------------------------------------------------------
command -v podman >/dev/null 2>&1 || die "podman missing. Install: sudo dnf install podman"
log "rootless podman: $(podman --version)"

# podman functional check (early, friendly message)
if ! podman info >/dev/null 2>&1; then
  warn "podman rootless not functional — running 'podman info' for diagnostics:"
  podman info 2>&1 | head -20 || true
  die "Fix podman (see https://docs.podman.io rootless setup) then re-run."
fi

# --- ensure rootless podman API socket (bind-mounted into agent) -------------
log "enabling rootless podman socket..."
systemctl --user enable --now podman.socket || \
  die "failed to enable podman.socket; run 'systemctl --user enable --now podman.socket' manually, then re-run"
PODMAN_SOCKET="${XDG_RUNTIME_DIR}/podman/podman.sock"
[ -S "$PODMAN_SOCKET" ] || \
  die "rootless podman socket not found at $PODMAN_SOCKET (is systemd --user available?)"
ok "podman socket ready: $PODMAN_SOCKET"

log "bootstrap starting"

# --- ensure subuid/subgid ranges exist (rootless containers) -----------------
if ! grep -q "^$(id -un):" /etc/subuid 2>/dev/null; then
  log "adding subuid/subgid ranges for $(id -un)..."
  sudo usermod --add-subuids 100000-165535 --add-subgids 100000-165535 "$(id -un)"
  ok "subuid/subgid added (log out/in may be required)"
else
  ok "subuid/subgid already present"
fi

# --- SELinux pre-check (host stays Enforcing; agent uses label=disable so it
# can reach the host rootless podman socket; see compose + AGENTS decision) ---
if command -v getenforce >/dev/null 2>&1 && [ "$(getenforce)" = "Enforcing" ]; then
  ok "SELinux enforcing (host) — bind mounts with :Z relabeled; devbox-agent label=disable"
fi

# --- podman-compose dependency ----------------------------------------------
if ! command -v podman-compose >/dev/null 2>&1; then
  log "installing podman-compose..."
  sudo dnf -y install podman-compose
fi

# --- build + start -----------------------------------------------------------
log "building devbox image..."
podman build -t devbox:latest -f "$SCRIPT_DIR/devbox/Containerfile" "$SCRIPT_DIR/devbox/"

log "starting devbox (agent + app-postgres + local registry)..."
export HOME PG_USER PG_PASSWORD PG_DB REPO_DIR PROJECTS_DIR XDG_RUNTIME_DIR \
       DEVBOX_UID DEVBOX_GID OPENROUTER_API_KEY MOONSHOT_API_KEY GEMINI_API_KEY REGISTRY_PORT
# Remove legacy/old containers so the rename devbox-postgres -> app-postgres,
# the shared labpc-net network, registry port/env and the new DATABASE_URL
# take effect. Named volumes (pgdata, registrydata, opencodedata, ...) are
# preserved.
if podman ps -a --format '{{.Names}}' 2>/dev/null | grep -qx 'devbox-postgres'; then
  log "removing legacy devbox-postgres container (renamed app-postgres; pgdata volume preserved)..."
  podman rm -f devbox-postgres >/dev/null 2>&1 || warn "could not remove legacy devbox-postgres"
fi
for _c in devbox-agent devbox-registry; do
  if podman ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "$_c"; then
    podman rm -f "$_c" >/dev/null 2>&1 || warn "could not remove old $_c"
  fi
done
podman-compose -f "$SCRIPT_DIR/devbox/compose.yaml" up -d

# --- wait for local registry -------------------------------------------------
registry_url="http://127.0.0.1:${REGISTRY_PORT}/v2/"
log "waiting for local registry ($registry_url)..."
registry_ok=false
for _ in $(seq 1 60); do
  if curl -fsS --max-time 2 "$registry_url" >/dev/null 2>&1; then
    registry_ok=true
    break
  fi
  sleep 1
done
if [ "$registry_ok" = true ]; then
  ok "local registry up: $registry_url"
else
  warn "local registry did not respond; recent logs:"
  podman logs --tail 20 devbox-registry 2>&1 || true
  die "local registry unavailable at $registry_url"
fi

# --- smoke-test podman-remote from agent through host rootless socket --------
log "smoke-testing podman-remote from devbox-agent..."
if ! podman exec devbox-agent podman-remote info >/dev/null 2>&1; then
  warn "podman-remote info failed; output:"
  podman exec devbox-agent podman-remote info 2>&1 | head -20 || true
  die "podman-remote cannot reach host rootless podman socket"
fi
ok "podman-remote -> host podman socket OK"

# --- install opencode config into the container (NOT repo-root .opencode/, so
# the Windows host opencode never sees it). The agent reads it from its own
# $HOME/.config/opencode (persisted in the `opencodeconfig` volume).
log "installing opencode config into the agent..."
podman exec devbox-agent mkdir -p /home/devbox/.config/opencode
podman cp "$SCRIPT_DIR/devbox/opencode.json" devbox-agent:/home/devbox/.config/opencode/opencode.json
ok "config installed at /home/devbox/.config/opencode/opencode.json"

# Named volumes inherit the host user's ownership under keep-id; the image
# pre-creates ~/.config, ~/.local and ~/.cache, so no root chown is needed.

# Host wrapper: `opencode` on the Fedora host maps PROJECTS_DIR/<rel> -> /projects/<rel>
# and the labpc repo -> /workspace, then execs opencode inside devbox-agent.
WRAPPER_SRC="$SCRIPT_DIR/devbox/opencode-host.sh"
WRAPPER_DEST="$HOME/.local/bin/opencode"
chmod +x "$WRAPPER_SRC" 2>/dev/null || true
mkdir -p "$HOME/.local/bin"
if [ -e "$WRAPPER_DEST" ] && \
   [ "$(readlink -f "$WRAPPER_DEST" 2>/dev/null || true)" != "$(readlink -f "$WRAPPER_SRC" 2>/dev/null || true)" ]; then
  warn "$WRAPPER_DEST already exists and is not this wrapper — not overwriting"
else
  ln -sfn "$WRAPPER_SRC" "$WRAPPER_DEST"
  ok "host wrapper installed: $WRAPPER_DEST -> $WRAPPER_SRC"
fi
case ":$PATH:" in
  *":$HOME/.local/bin:"*) ;;
  *) warn "$HOME/.local/bin is not on PATH — add it to use host \`opencode\`" ;;
esac

ok "devbox up."
ok "  enter agent:   podman exec -it devbox-agent bash"
ok "  host projects: cd $PROJECTS_DIR/<project> && opencode"
ok "  labpc repo:    cd $REPO_DIR && opencode"
ok "  verify pg:     podman exec app-postgres psql -U $PG_USER -d $PG_DB -c 'select 1'"
ok "  registry:      curl http://127.0.0.1:${REGISTRY_PORT}/v2/"
ok "  agent remote:  podman exec devbox-agent podman-remote info"
ok "  build+push:    cd /projects/<app> && podman-remote build -t \$LOCAL_REGISTRY/<app>:test . && podman-remote push \$LOCAL_REGISTRY/<app>:test"
ok "  then deploy:   set <NAME>_IMAGE=localhost:${REGISTRY_PORT}/<app>:test in testbox/.env (add TESTBOX_PROJECTS) and run bash setup-testbox.sh --project <name>"
ok "  guide:         docs/app-build-deploy-guide.md"
ok "  then run the smoke test in devbox/README.md"