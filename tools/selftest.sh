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

ok "selftest complete"
