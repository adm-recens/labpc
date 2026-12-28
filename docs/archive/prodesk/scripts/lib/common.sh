#!/usr/bin/env bash
# ============================================================================
# common.sh — shared helpers for the build scripts.
# Source this from the same directory as the calling script:
#   SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
#   source "$SCRIPT_DIR/lib/common.sh"
# ============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$SCRIPT_DIR/../config/host.env"

# --- Colors (disabled when not a TTY) ---------------------------------------
if [ -t 1 ]; then
  C_RESET=$'\033[0m' C_BOLD=$'\033[1m'
  C_RED=$'\033[31m' C_GREEN=$'\033[32m' C_YELLOW=$'\033[33m' C_CYAN=$'\033[36m'
else
  C_RESET="" C_BOLD="" C_RED="" C_GREEN="" C_YELLOW="" C_CYAN=""
fi

log()  { printf '%s[%s]%s %s\n' "$C_CYAN" "$(date +%H:%M:%S)" "$C_RESET" "$*"; }
ok()   { printf '%s[OK]%s   %s\n' "$C_GREEN" "$C_RESET" "$*"; }
warn() { printf '%s[WARN]%s %s\n' "$C_YELLOW" "$C_RESET" "$*"; }
err()  { printf '%s[ERR]%s  %s\n' "$C_RED" "$C_RESET" "$*" >&2; }
die()  { err "$*"; exit 1; }

note() {
  # Print a clearly-marked manual-instruction block.
  printf '%s[MANUAL]%s %s\n' "$C_BOLD" "$C_RESET" "$*"
}

# --- Environment loading -----------------------------------------------------
load_env() {
  if [ ! -f "$ENV_FILE" ]; then
    die "Missing $ENV_FILE — run: cp config/env.example config/host.env and edit it."
  fi
  # shellcheck disable=SC1090
  source "$ENV_FILE"
}

# --- Root guard --------------------------------------------------------------
require_root() {
  [ "$(id -u)" -eq 0 ] || die "Run as root."
}

# --- Confirmation for anything potentially disruptive ------------------------
confirm() {
  local msg="${1:-Continue?}"
  read -r -p "${C_YELLOW}${msg} [y/N] ${C_RESET}" ans
  case "$ans" in
    y|Y|yes|YES) return 0 ;;
    *) return 1 ;;
  esac
}

# --- Idempotency helpers -----------------------------------------------------
is_bridge() { ip link show "$1" >/dev/null 2>&1; }
is_ct() { pct status "$1" >/dev/null 2>&1; }
is_vm() { qm status "$1" >/dev/null 2>&1; }

# Export an env file as a portable block for reuse by other scripts.
export_env() {
  load_env
}
