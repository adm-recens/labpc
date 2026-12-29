#!/usr/bin/env bash
# Shared lifecycle helpers: terminal UI, prompts, env writes, dry-run,
# logging and audit trail.
# Sourced by install.sh, uninstall.sh, setup-laptop.sh, setup-testbox.sh.

if [ -t 1 ]; then
  C_RESET=$'\033[0m'
  C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'; C_CYAN=$'\033[36m'
else
  C_RESET=""; C_RED=""; C_GREEN=""; C_YELLOW=""; C_CYAN=""
fi

# ---- log config defaults (environment overrides) ----
: "${LABPC_LOG_LEVEL:=info}"
: "${LABPC_LOG_DEST:=file}"
: "${LABPC_LOG_DIR:=${XDG_STATE_HOME:-$HOME/.local/state}/labpc/logs}"
: "${LABPC_LOG_MAX_SIZE:=1M}"
: "${LABPC_LOG_MAX_FILES:=3}"
: "${LABPC_AUDIT:=1}"
_LABPC_LOG_FD=9
_LABPC_LOGGING_ACTIVE=0
_LABPC_TMPFILES=()

# ---- internal helpers ----

_labpc_sed_escape() {
  printf '%s' "$1" | sed 's/[][\\^$.*+?(){}|&/]/\\&/g'
}

_labpc_scrub() {
  local s esc sed_script=""
  for s in "${_LABPC_SCRUB_LIST[@]:-}"; do
    [ -n "$s" ] && [ "${#s}" -ge 8 ] || continue
    esc="$(_labpc_sed_escape "$s")"
    sed_script="${sed_script}s|${esc}|***|g;"
  done
  if [ -n "$sed_script" ]; then
    sed "$sed_script"
  else
    cat
  fi
}

_labpc_parse_size() {
  numfmt --from=iec "${1:-1M}" 2>/dev/null || echo 1048576
}

_labpc_rotate() { # $1=file $2=max_bytes $3=keep
  local f="$1" max="$2" k="$3" i sz
  [ -f "$f" ] || return 0
  sz=$(wc -c <"$f" 2>/dev/null || echo 0)
  [ "$sz" -ge "$max" ] || return 0
  i="$k"
  while [ "$i" -gt 1 ]; do
    mv -f "$f.$((i-1))" "$f.$i" 2>/dev/null || true
    i=$((i-1))
  done
  cp -f "$f" "$f.1" 2>/dev/null || true
  : > "$f"
}

_labpc_log_write() { # $1=level(0 always,1 info,2 debug) $2=fd $3=color $4=prefix $5..=msg
  local lvl="$1" fd="$2" clr="$3" pfx="$4" ts
  shift 4
  case "$LABPC_LOG_LEVEL" in
    quiet) [ "$lvl" -le 0 ] || return 0 ;;
    debug) ;;
    *) [ "$lvl" -le 1 ] || return 0 ;;
  esac
  ts="$(date '+%Y-%m-%d %H:%M:%S')"

  # terminal
  if [ -t "$fd" ]; then
    printf '%s%s %s%s %s\n' "$clr" "$pfx" "$ts" "$C_RESET" "$*" | _labpc_scrub >&"$fd"
  else
    printf '%s %s %s\n' "$pfx" "$ts" "$*" | _labpc_scrub >&"$fd"
  fi

  # file / journald
  if [ "${_LABPC_LOGGING_ACTIVE:-0}" = 1 ]; then
    case "$LABPC_LOG_DEST" in
      file|both)
        printf '%s [%s] %s\n' "$ts" "$pfx" "$*" | _labpc_scrub >&"${_LABPC_LOG_FD}" 2>/dev/null || true
        ;;
    esac
    case "$LABPC_LOG_DEST" in
      journald|both)
        printf '[%s] %s' "$pfx" "$*" | _labpc_scrub \
          | systemd-cat -t labpc 2>/dev/null \
          || logger -t labpc 2>/dev/null \
          || true
        ;;
    esac
  fi
}

# ---- public logging ----

log()   { _labpc_log_write 1 1 "$C_CYAN"  "[   ]" "$@"; }
ok()    { _labpc_log_write 1 1 "$C_GREEN" "[ OK ]" "$@"; }
warn()  { _labpc_log_write 0 2 "$C_YELLOW" "[WARN]" "$@"; }
die()   { _labpc_log_write 0 2 "$C_RED"   "[ ERR]" "$@"; exit 1; }
debug() { _labpc_log_write 2 2 "" "[DBG]" "$@"; }

audit() { # $1=event [key=val ...]
  [ "${LABPC_AUDIT:-0}" = 1 ] || return 0
  [ "${_LABPC_LOGGING_ACTIVE:-0}" = 1 ] || return 0
  local ts esc details kv item event
  event="$1"; shift
  ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  esc() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
  details=""
  for item in "$@"; do
    details="${details}, $(esc "$item")"
  done
  printf '{"ts":"%s","user":"%s","uid":%s,"host":"%s","event":"%s"%s}\n' \
    "$ts" "$(id -un 2>/dev/null || echo unknown)" \
    "$(id -u 2>/dev/null || echo 0)" \
    "$(hostname 2>/dev/null || echo unknown)" \
    "$(esc "$event")" "$details" >> "$LABPC_LOG_DIR/audit.log" 2>/dev/null || true
}

labpc_log_init() {
  local is_child="${_LABPC_LOGGING_ACTIVE:-0}"
  [ "${DRY_RUN:-0}" = 1 ] && return 0

  : "${LABPC_LOG_LEVEL:=info}"
  : "${LABPC_LOG_DEST:=file}"
  : "${LABPC_LOG_DIR:=${XDG_STATE_HOME:-$HOME/.local/state}/labpc/logs}"
  : "${LABPC_LOG_MAX_SIZE:=1M}"
  : "${LABPC_LOG_MAX_FILES:=3}"
  : "${LABPC_AUDIT:=1}"

  _LABPC_SCRUB_LIST=()
  for _v in PG_PASSWORD SAMPLEAPP_DB_PASSWORD OPENROUTER_API_KEY MOONSHOT_API_KEY GEMINI_API_KEY; do
    [ -n "${!_v:-}" ] && _LABPC_SCRUB_LIST+=("${!_v}")
  done

  if [ "$is_child" = 0 ]; then
    local lgdir maxbytes
    lgdir="$LABPC_LOG_DIR"
    if ! mkdir -p "$lgdir" 2>/dev/null; then
      warn "cannot create log dir $lgdir; logging to terminal only"
      LABPC_LOG_DEST=off
      return 0
    fi
    if [ -L "$lgdir/labpc.log" ] || [ -L "$lgdir/audit.log" ]; then
      warn "log file is a symlink; refusing file logging"
      LABPC_LOG_DEST=off
      LABPC_AUDIT=0
      return 0
    fi

    maxbytes=$(_labpc_parse_size "$LABPC_LOG_MAX_SIZE" 2>/dev/null || echo 1048576)
    [ "${maxbytes:-0}" -ge 1 ] || maxbytes=1048576
    _labpc_rotate "$lgdir/labpc.log" "$maxbytes" "$LABPC_LOG_MAX_FILES"
    _labpc_rotate "$lgdir/audit.log" "$maxbytes" "$LABPC_LOG_MAX_FILES"

    : >> "$lgdir/labpc.log"
    : >> "$lgdir/audit.log"
    chmod 600 "$lgdir/labpc.log" "$lgdir/audit.log" 2>/dev/null || true
    chmod 700 "$lgdir" 2>/dev/null || true
  fi

  case "$LABPC_LOG_DEST" in file|both)
    exec 9>>"$LABPC_LOG_DIR/labpc.log" 2>/dev/null || {
      warn "cannot open $LABPC_LOG_DIR/labpc.log; logging to terminal only"
      LABPC_LOG_DEST=off
      return 0
    }
    ;;
  esac

  _LABPC_LOGGING_ACTIVE=1
  export _LABPC_LOGGING_ACTIVE LABPC_LOG_LEVEL LABPC_LOG_DEST LABPC_LOG_DIR
}

_labpc_tmpfile_cleanup() {
  local f
  for f in "${_LABPC_TMPFILES[@]:-}"; do
    [ -n "$f" ] && rm -f "$f" 2>/dev/null || true
  done
}

# ---- original lifecycle helpers ----

DRY_RUN="${DRY_RUN:-0}"

run() {
  if [ "$DRY_RUN" = "1" ]; then
    printf '[dry-run]'; printf ' %q' "$@"; printf '\n'
    return 0
  fi
  debug "command:" "$@"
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

_labpc_tty() { [ -r /dev/tty ] && [ -w /dev/tty ]; }

_labpc_prompt() { # $1=text
  if _labpc_tty; then
    printf '%s' "$1" >/dev/tty
  else
    printf '%s' "$1" >&2
  fi
}

_labpc_read() { # $1=secret -> reads one line from the terminal
  local reply=""
  if _labpc_tty; then
    if [ "${1:-}" = "secret" ]; then
      IFS= read -rs reply </dev/tty || reply=""
    else
      IFS= read -r reply </dev/tty || reply=""
    fi
  else
    if [ "${1:-}" = "secret" ]; then
      IFS= read -rs reply || reply=""
    else
      IFS= read -r reply || reply=""
    fi
  fi
  printf '%s' "$reply"
}

prompt_value() { # $1=label $2=default
  local label="$1" default="${2:-}" value
  if [ -n "$default" ]; then
    _labpc_prompt "$label [$default]: "
  else
    _labpc_prompt "$label: "
  fi
  value="$(_labpc_read)"
  value="${value:-$default}"
  value="${value//$'\r'/}"
  value="${value//$'\n'/ }"
  printf '%s' "$value"
}

prompt_secret() { # $1=label
  local label="$1" value
  _labpc_prompt "$label: "
  value="$(_labpc_read secret)"
  _labpc_prompt $'\n'
  value="${value//$'\r'/}"
  value="${value//$'\n'/}"
  printf '%s' "$value"
}

ask_yes_no() { # $1=label $2=default(y/n)
  local label="$1" default="${2:-y}" answer suffix
  [ "$default" = "y" ] && suffix="[Y/n]" || suffix="[y/N]"
  _labpc_prompt "$label $suffix "
  answer="$(_labpc_read)"
  answer="${answer:-$default}"
  case "$answer" in
    y|Y|yes|YES) return 0 ;;
    *) return 1 ;;
  esac
}

confirm_word() { # $1=word $2=message
  local word="$1" answer
  local msg="${2:-Type $word to continue}"
  _labpc_prompt "$msg: "
  answer="$(_labpc_read)"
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
