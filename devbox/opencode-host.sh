#!/usr/bin/env bash
# opencode-host.sh — host wrapper for the containerized devbox opencode.
# Installed by setup-laptop.sh as ~/.local/bin/opencode.
#
# Maps host paths -> container paths and forwards all args/TTY to opencode:
#   <PROJECTS_DIR>/<rel> -> /projects/<rel>
#   <labpc repo>/<rel>   -> /workspace/<rel>
set -euo pipefail

die() { printf 'opencode(devbox): %s\n' "$*" >&2; exit 1; }

# Resolve symlinks so the wrapper works from ~/.local/bin/opencode.
SOURCE="${BASH_SOURCE[0]}"
while [ -L "$SOURCE" ]; do
  DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
  SOURCE="$(readlink "$SOURCE")"
  [[ "$SOURCE" != /* ]] && SOURCE="$DIR/$SOURCE"
done
SCRIPT_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
REPO_DIR="$(cd -P "$SCRIPT_DIR/.." && pwd)"
ENV_FILE="$REPO_DIR/devbox/.env"

[ -f "$REPO_DIR/devbox/compose.yaml" ] || \
  die "wrapper must be symlinked from the labpc repo (run setup-laptop.sh)"

# Read PROJECTS_DIR from env or devbox/.env without exporting secrets.
if [ -z "${PROJECTS_DIR:-}" ] && [ -f "$ENV_FILE" ]; then
  _line="$(grep -E '^[[:space:]]*PROJECTS_DIR=' "$ENV_FILE" | tail -n 1 || true)"
  if [ -n "$_line" ]; then
    PROJECTS_DIR="${_line#*=}"
    PROJECTS_DIR="${PROJECTS_DIR%$'\r'}"
    PROJECTS_DIR="${PROJECTS_DIR%\"}"; PROJECTS_DIR="${PROJECTS_DIR#\"}"
    PROJECTS_DIR="${PROJECTS_DIR%\'}"; PROJECTS_DIR="${PROJECTS_DIR#\'}"
  fi
fi
PROJECTS_DIR="${PROJECTS_DIR:-$HOME/Projects}"
[ -d "$PROJECTS_DIR" ] || die "projects dir not found: $PROJECTS_DIR"
PROJECTS_DIR="$(cd -P "$PROJECTS_DIR" && pwd)"
REPO_DIR="$(cd -P "$REPO_DIR" && pwd)"

CWD="$(pwd -P)"
if [ "$CWD" = "$PROJECTS_DIR" ]; then
  CONTAINER_CWD="/projects"
elif [ "${CWD#"$PROJECTS_DIR"/}" != "$CWD" ]; then
  CONTAINER_CWD="/projects/${CWD#"$PROJECTS_DIR"/}"
elif [ "$CWD" = "$REPO_DIR" ]; then
  CONTAINER_CWD="/workspace"
elif [ "${CWD#"$REPO_DIR"/}" != "$CWD" ]; then
  CONTAINER_CWD="/workspace/${CWD#"$REPO_DIR"/}"
else
  die "cwd not mounted in devbox: $CWD (use under $PROJECTS_DIR or $REPO_DIR)"
fi

command -v podman >/dev/null 2>&1 || die "podman missing"

podman container exists devbox-agent >/dev/null 2>&1 || \
  die "devbox-agent container not created; run: bash $REPO_DIR/setup-laptop.sh"

for _c in app-postgres devbox-registry devbox-agent; do
  if podman container exists "$_c" >/dev/null 2>&1 && \
     [ "$(podman inspect -f '{{.State.Running}}' "$_c" 2>/dev/null || echo false)" != "true" ]; then
    printf '[devbox] starting %s...\n' "$_c" >&2
    podman start "$_c" >/dev/null
  fi
done

PODMAN_EXEC_ARGS=(-i)
if [ -t 0 ] && [ -t 1 ]; then
  PODMAN_EXEC_ARGS+=(-t)
fi

exec podman exec "${PODMAN_EXEC_ARGS[@]}" -w "$CONTAINER_CWD" devbox-agent opencode "$@"
