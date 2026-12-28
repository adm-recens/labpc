#!/usr/bin/env bash
# Shared lifecycle helpers: terminal UI, prompts, env writes, dry-run.
# Sourced by install.sh, uninstall.sh, setup-laptop.sh, setup-testbox.sh.

if [ -t 1 ]; then
  C_RESET=$'\033[0m'
  C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'; C_CYAN=$'\033[36m'
else
  C_RESET=""; C_RED=""; C_GREEN=""; C_YELLOW=""; C_CYAN=""
fi

log()  { printf '%s[%s]%s %s\n' "$C_CYAN" "$(date +%H:%M:%S)" "$C_RESET" "$*"; }
ok()   { printf '%s[OK]%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
warn() { printf '%s[WARN]%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }
die()  { printf '%s[ERR]%s %s\n' "$C_RED" "$C_RESET" "$*" >&2; exit 1; }

DRY_RUN="${DRY_RUN:-0}"

run() {
  if [ "$DRY_RUN" = "1" ]; then
    printf '[dry-run]'; printf ' %q' "$@"; printf '\n'
    return 0
  fi
  "$@"
}

is_container() {
  [ -f /.dockerenv ] || [ -f /run/.containerenv ] || \
    grep -qaE '(docker|podman|libpod|containerd)' /proc/1/cgroup 2>/dev/null
}

require_host() {
  is_container && die "run this on the Linux host, not inside devbox-agent"
  [ "$(id -u)" -ne 0 ] || die "run as your normal user, not root"
}

prompt_value() { # $1=label $2=default
  local label="$1" default="${2:-}" value
  if [ -n "$default" ]; then
    printf '%s [%s]: ' "$label" "$default" >&2
  else
    printf '%s: ' "$label" >&2
  fi
  IFS= read -r value || value=""
  value="${value:-$default}"
  value="${value//$'\r'/}"
  value="${value//$'\n'/ }"
  printf '%s' "$value"
}

prompt_secret() { # $1=label
  local label="$1" value
  printf '%s: ' "$label" >&2
  IFS= read -rs value || value=""
  printf '\n' >&2
  value="${value//$'\r'/}"
  value="${value//$'\n'/}"
  printf '%s' "$value"
}

ask_yes_no() { # $1=label $2=default(y/n)
  local label="$1" default="${2:-y}" answer suffix
  [ "$default" = "y" ] && suffix="[Y/n]" || suffix="[y/N]"
  printf '%s %s ' "$label" "$suffix" >&2
  IFS= read -r answer || answer=""
  answer="${answer:-$default}"
  case "$answer" in
    y|Y|yes|YES) return 0 ;;
    *) return 1 ;;
  esac
}

confirm_word() { # $1=word $2=message
  local word="$1" answer
  local msg="${2:-Type $word to continue}"
  printf '%s: ' "$msg" >&2
  IFS= read -r answer || answer=""
  [ "$answer" = "$word" ]
}

mask_secret() {
  local v="${1:-}"
  if [ -z "$v" ]; then printf '(empty)'; else printf '********'; fi
}

env_get() { # $1=file $2=key
  [ -f "$1" ] || return 1
  python3 - "$1" "$2" <<'PY'
import re, shlex, sys
path, key = sys.argv[1], sys.argv[2]
rx = re.compile(r'^\s*' + re.escape(key) + r'\s*=\s*(.*)$')
for line in open(path, encoding='utf-8', errors='replace'):
    m = rx.match(line)
    if not m:
        continue
    v = m.group(1).strip()
    if v:
        try:
            parts = shlex.split(v)
            v = parts[0] if parts else ''
        except ValueError:
            pass
    print(v)
    break
PY
}

env_upsert() { # $1=file $2=key $3=value
  mkdir -p "$(dirname "$1")"
  python3 - "$1" "$2" "$3" <<'PY'
import os, re, sys, tempfile
path, key, val = sys.argv[1], sys.argv[2], sys.argv[3]
val = val.replace('\r', '').replace('\n', ' ')
quoted = "'" + val.replace("'", "'\\''") + "'"
rx = re.compile(r'^\s*' + re.escape(key) + r'\s*=')
lines = []
found = False
if os.path.exists(path):
    with open(path, encoding='utf-8', errors='replace') as f:
        for line in f:
            if rx.match(line):
                if not found:
                    lines.append(f'{key}={quoted}\n')
                    found = True
            else:
                lines.append(line)
if not found:
    if lines and not lines[-1].endswith('\n'):
        lines[-1] += '\n'
    lines.append(f'{key}={quoted}\n')
fd, tmp = tempfile.mkstemp(prefix='.env.', dir=os.path.dirname(path) or '.')
with os.fdopen(fd, 'w', encoding='utf-8') as f:
    f.writelines(lines)
os.chmod(tmp, 0o600)
os.replace(tmp, path)
PY
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "missing command: $1"
}
