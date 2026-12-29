#!/usr/bin/env bash
# tools/selftest.sh — LabPC self-tests for logging, audit, secret scrub, and push guard.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

ok()   { printf '  [OK] %s\n' "$*"; }
fail()  { printf '  [FAIL] %s\n' "$*" >&2; exit 1; }

TMPHOME=$(mktemp -d)
trap 'rm -rf "$TMPHOME"' EXIT
export HOME="$TMPHOME"
XDG_STATE_HOME="$HOME/.local/state"

# ---- stubs to avoid touching real git / ssh / podman host ----
mkdir -p "$HOME/.ssh" "$HOME/.gnupg"
touch "$HOME/.gnupg/noop"

# ---- logging level filter ----
echo "=== logging level filter ==="
unset LABPC_LOG_LEVEL LABPC_LOG_DEST LABPC_LOG_DIR LABPC_AUDIT DRY_RUN
export LABPC_LOG_DEST=off LABPC_AUDIT=0 LABPC_LOG_DIR="$XDG_STATE_HOME/labpc/logs"
# shellcheck source=lib/lifecycle.sh
. "$SCRIPT_DIR/lib/lifecycle.sh"
labpc_log_init
log testinfo >/dev/null 2>&1 || fail "log(info) failed"

out="$(LABPC_LOG_LEVEL=quiet debug 'quietprobe' 2>&1)"
[ -z "$out" ] || fail "debug emitted at quiet level: $out"
out="$(LABPC_LOG_LEVEL=quiet log 'quietinfo' 2>&1)"
[ -z "$out" ] || fail "info emitted at quiet level: $out"
out="$(LABPC_LOG_LEVEL=quiet warn 'quietwarn' 2>&1)"
printf '%s' "$out" | grep -q quietwarn || fail "warn suppressed at quiet level"
out="$(LABPC_LOG_LEVEL=debug debug 'debugprobe' 2>&1)"
printf '%s' "$out" | grep -q debugprobe || fail "debug suppressed at debug level"
ok "level filter OK"

# ---- rotation ----
echo "=== rotation ==="
export LABPC_LOG_LEVEL=debug LABPC_LOG_DEST=file LABPC_LOG_MAX_SIZE=200 LABPC_LOG_MAX_FILES=2
unset _LABPC_LOGGING_ACTIVE
labpc_log_init >/dev/null 2>&1
printf '%-300s\n' 'x' >> "$LABPC_LOG_DIR/labpc.log"
unset _LABPC_LOGGING_ACTIVE
labpc_log_init >/dev/null 2>&1
[ -f "$LABPC_LOG_DIR/labpc.log.1" ] || fail "rotation did not create labpc.log.1"
ok "rotation OK"

# ---- secret scrub ----
echo "=== secret scrub ==="
unset _LABPC_LOGGING_ACTIVE
export LABPC_LOG_DEST=file LABPC_AUDIT=0 LABPC_LOG_LEVEL=debug LABPC_LOG_DIR="$XDG_STATE_HOME/labpc/scrub"
export PG_PASSWORD=supersecretvalue LABPC_LOG_MAX_SIZE=1048576 LABPC_LOG_MAX_FILES=3
_LABPC_SCRUB_LIST=("$PG_PASSWORD")
_labpc_log_init() { mkdir -p "$LABPC_LOG_DIR"; : > "$LABPC_LOG_DIR/labpc.log"; chmod 600 "$LABPC_LOG_DIR/labpc.log"; exec 9>>"$LABPC_LOG_DIR/labpc.log"; _LABPC_LOGGING_ACTIVE=1; }
_labpc_log_init
log "test supersecretvalue hello" >/dev/null 2>&1
if grep -q supersecretvalue "$LABPC_LOG_DIR/labpc.log" 2>/dev/null; then
  fail "secret appeared in log"
fi
ok "scrub OK"

# ---- audit perms ----
echo "=== audit perms ==="
unset _LABPC_LOGGING_ACTIVE
export LABPC_AUDIT=1 LABPC_LOG_DIR="$XDG_STATE_HOME/labpc/perms" LABPC_LOG_DEST=file LABPC_LOG_LEVEL=info
LABPC_LOG_MAX_FILES=3 LABPC_LOG_MAX_SIZE=1048576
labpc_log_init >/dev/null 2>&1
audit test event=value >/dev/null 2>&1
if [ ! -f "$LABPC_LOG_DIR/audit.log" ]; then
  fail "audit.log not created"
fi
perms=$(stat -c %a "$LABPC_LOG_DIR/audit.log" 2>/dev/null || echo "???")
[ "$perms" = "600" ] || fail "audit.log perms $perms != 600"
ok "audit perms $perms OK"

# ---- git-setup check semantics ----
echo "=== git-setup checks ==="
(
  # shellcheck disable=SC1091
  . "$SCRIPT_DIR/tools/git-setup.sh"
  GIT_NAME="Test"; GIT_EMAIL="test@example.com"
  mkdir -p "$HOME/.ssh"; : > "$HOME/.ssh/id_ed25519"

  gpg() {
    case "$*" in
      *--with-colons*) printf 'sec:u:1:1:ABCDEF0123456789:1:::scESC::::::23::0:\n' ;;
      *) return 0 ;;
    esac
  }
  git() {
    case "$*" in
      *"user.signingkey"*) printf 'ABCDEF0123456789\n' ;;
      *"commit.gpgsign"*) printf 'true\n' ;;
      *) return 0 ;;
    esac
  }
  _check_identity >/dev/null 2>&1 || fail "identity check false negative"
  _check_ssh >/dev/null 2>&1 || fail "ssh check false negative"
  _check_gpg >/dev/null 2>&1 || fail "gpg check false negative"
  check --quiet >/dev/null 2>&1 || fail "check false negative when configured"

  git() {
    case "$*" in
      *"user.signingkey"*) return 0 ;;
      *"commit.gpgsign"*) printf 'true\n' ;;
      *) return 0 ;;
    esac
  }
  if check --quiet >/dev/null 2>&1; then
    fail "check false positive without user.signingkey"
  fi
  ok "git-setup return semantics OK"
)

# ---- push guard ----
echo "=== push guard ==="
if [ -x "$SCRIPT_DIR/.githooks/pre-push" ]; then
  LABPC_PUSH_CONFIRM=0 "$SCRIPT_DIR/.githooks/pre-push" 2>/dev/null && fail "guard should have blocked" || true
  ok "guard blocks without token"
else
  ok "guard hook not found (skipped)"
fi

# ---- opencode config ----
echo "=== opencode config ==="
python3 - "$SCRIPT_DIR/devbox/opencode.json" <<'PY' || fail "opencode config checks failed"
import json, sys
cfg = json.load(open(sys.argv[1], encoding='utf-8'))
assert 'plugin' in cfg and 'plugins' not in cfg, "use V1 'plugin' key, not 'plugins'"
assert cfg.get('lsp'), "lsp servers must be configured"
servers = cfg.get('mcp', {}).get('servers', {})
assert 'github' in servers, "github MCP entry missing"
assert servers['github'].get('enabled') is False, "github MCP must default disabled"
assert 'playwright' not in servers, "playwright must not be configured (Chromium only)"
assert servers['chrome-devtools'].get('enabled', True) is True, "chrome-devtools must be enabled"
bash = cfg.get('permission', {}).get('bash', {})
assert bash.get('*git push*') == 'deny', "remote push must be denied"
assert bash.get('*rm -rf*') == 'ask', "destructive rm must ask"
PY
ok "opencode config OK"

echo "=== lsp tool enabled ==="
grep -q 'OPENCODE_EXPERIMENTAL_LSP_TOOL=1' "$SCRIPT_DIR/devbox/compose.yaml" || \
  fail "lsp tool flag missing from compose.yaml"
ok "lsp tool flag OK"

echo "=== parallel subagents enabled ==="
grep -q 'OPENCODE_ENABLE_PARALLEL=1' "$SCRIPT_DIR/devbox/compose.yaml" || \
  fail "parallel flag missing from compose.yaml"
grep -q 'OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS=1' "$SCRIPT_DIR/devbox/compose.yaml" || \
  fail "background subagent flag missing from compose.yaml"
ok "parallel subagent flags OK"

echo "=== chromium only ==="
grep -q 'chrome-devtools-mcp@' "$SCRIPT_DIR/devbox/Containerfile" || \
  fail "Containerfile must install chrome-devtools-mcp"
if grep -qi 'playwright' "$SCRIPT_DIR/devbox/Containerfile"; then
  fail "Containerfile must not install Playwright (Chromium only)"
fi
ok "chromium only OK"

echo "=== live browser wiring ==="
[ -x "$SCRIPT_DIR/devbox/bin/chrome-mcp" ] || fail "chrome-mcp wrapper missing or not executable"
[ -x "$SCRIPT_DIR/tools/chrome-live.sh" ] || fail "chrome-live.sh missing or not executable"
python3 - "$SCRIPT_DIR/devbox/opencode.json" <<'PY' || fail "chrome-devtools must use the wrapper"
import json, sys
cfg = json.load(open(sys.argv[1], encoding='utf-8'))
cmd = cfg['mcp']['servers']['chrome-devtools']['command']
assert cmd == ['/workspace/devbox/bin/chrome-mcp'], cmd
PY
grep -q 'CHROME_DEBUG_URL=' "$SCRIPT_DIR/devbox/compose.yaml" || \
  fail "CHROME_DEBUG_URL missing from compose.yaml"
ok "live browser wiring OK"

echo "=== chrome-mcp URL rewrite ==="
_tmp=$(mktemp -d)
cat > "$_tmp/getent" <<'SH'
#!/bin/sh
echo "10.0.0.1 host.containers.internal"
SH
cat > "$_tmp/node" <<'SH'
#!/bin/sh
printf '%s\n' "$@"
SH
chmod +x "$_tmp/getent" "$_tmp/node"
: > "$_tmp/fake.js"
_out=$(PATH="$_tmp:$PATH" CHROME_MCP_BIN="$_tmp/fake.js" \
  CHROME_DEBUG_URL=http://host.containers.internal:9222 \
  "$SCRIPT_DIR/devbox/bin/chrome-mcp" 2>&1 || true)
printf '%s' "$_out" | grep -q 'http://10.0.0.1:9222' || {
  rm -rf "$_tmp"
  fail "chrome-mcp did not rewrite the hostname to its IP"
}
rm -rf "$_tmp"
ok "chrome-mcp URL rewrite OK"

# ---- subagents ----
echo "=== subagents ==="
[ ! -e "$SCRIPT_DIR/.opencode" ] || fail "repo-root .opencode must not exist"
count=0
for f in "$SCRIPT_DIR"/devbox/agents/*.md; do
  [ -f "$f" ] || continue
  grep -q '^description:' "$f" || fail "$(basename "$f") missing description"
  grep -q '^mode: subagent' "$f" || fail "$(basename "$f") is not a subagent"
  count=$((count + 1))
done
[ "$count" -gt 0 ] || fail "no subagent markdown found"
ok "$count subagents OK"

ok "selftest complete"
