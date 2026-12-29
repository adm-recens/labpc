#!/usr/bin/env bash
# chrome-live.sh — launch a dedicated host Chrome with remote debugging so the
# devbox agent can attach to the tabs you drive. Host-only helper.
set -euo pipefail

PORT="${CHROME_DEBUG_PORT:-9222}"
BIND="${CHROME_DEBUG_BIND:-127.0.0.1}"
PROFILE="${CHROME_LIVE_PROFILE:-$HOME/.cache/labpc-chrome}"

BIN=""
for c in google-chrome-stable google-chrome chromium chromium-browser brave-browser; do
  if command -v "$c" >/dev/null 2>&1; then BIN="$c"; break; fi
done
[ -n "$BIN" ] || { echo "no Chrome/Chromium found on PATH" >&2; exit 1; }

mkdir -p "$PROFILE"

cat <<EOF
Launching $BIN
  profile: $PROFILE
  CDP:     $BIND:$PORT

Add to devbox/.env, then re-run ./install.sh:
  CHROME_DEBUG_URL=http://host.containers.internal:$PORT

Open the app in this window and drive it yourself; ask the agent to attach and
follow along. Use a dedicated profile (no personal logins). The default binds
loopback only; set CHROME_DEBUG_BIND=0.0.0.0 for the container to reach it, and
restrict port $PORT to the podman subnet in your firewall. Ctrl+C closes Chrome.
EOF

exec "$BIN" \
  --user-data-dir="$PROFILE" \
  --remote-debugging-port="$PORT" \
  --remote-debugging-address="$BIND" \
  --remote-allow-origins='*' \
  --no-first-run \
  --no-default-browser-check \
  "$@"
