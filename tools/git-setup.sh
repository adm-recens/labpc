#!/usr/bin/env bash
# tools/git-setup.sh — LabPC Git authority helper.
# Host-only. Configure SSH + GPG, guard pushes, keep the user authoritative.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/lifecycle.sh
. "$SCRIPT_DIR/lib/lifecycle.sh"
# shellcheck source=lib/platform.sh
. "$SCRIPT_DIR/lib/platform.sh"

require_cmds() {
  for c in git ssh-keygen ssh gpg; do
    command -v "$c" >/dev/null 2>&1 || die "missing $c; install openssh-clients gnupg2 git"
  done
}

_check_identity() {
  local rc=0
  if [ -z "$GIT_NAME" ]; then
    warn "git config user.name is empty"
    rc=1
  fi
  if [ -z "$GIT_EMAIL" ]; then
    warn "git config user.email is empty"
    rc=1
  fi
  if [ "$rc" = 0 ]; then
    ok "identity: $GIT_NAME <$GIT_EMAIL>"
  fi
  return "$rc"
}

_check_ssh() {
  local rc=0 key=""
  for f in ~/.ssh/id_ed25519 ~/.ssh/id_rsa; do
    [ -f "$f" ] && key="$f" && break
  done
  if [ -z "$key" ]; then
    warn "SSH private key not found (~/.ssh/id_ed25519 or id_rsa)"
    rc=1
  else
    ok "SSH key: $key"
  fi
  return "$rc"
}

_check_ssh_auth() {
  if [ "${1:-}" = "online" ]; then
    local out
    out="$(ssh -T -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 git@github.com 2>&1 || true)"
    if printf '%s' "$out" | grep -q "successfully authenticated"; then
      ok "SSH auth: github.com"
      return 0
    fi
    warn "SSH auth to github.com failed"
    return 1
  fi
  return 0
}

_gpg_keys() {
  gpg --batch --list-secret-keys --keyid-format=long --with-colons 2>/dev/null || true
}

_gpg_keyid() {
  printf '%s\n' "$(_gpg_keys)" | grep -m1 '^sec:' | cut -d: -f5 || true
}

_have_gpg_key() {
  printf '%s\n' "$(_gpg_keys)" | grep '^sec:' >/dev/null
}

_check_gpg() {
  local rc=0 keyid
  if ! _have_gpg_key; then
    warn "GPG secret key not found (run gpg --full-generate-key)"
    rc=1
  else
    keyid="$(_gpg_keyid)"
    ok "GPG key: $keyid"
  fi
  keyid="$(git config --global user.signingkey 2>/dev/null || true)"
  if [ -z "$keyid" ]; then
    warn "git config user.signingkey is empty"
    rc=1
  fi
  if [ "$(git config --global commit.gpgsign 2>/dev/null || echo false)" != "true" ]; then
    warn "git config commit.gpgsign is not true"
    rc=1
  fi
  return "$rc"
}

_check_remote() {
  local url
  url="$(git -C "$SCRIPT_DIR" remote get-url origin 2>/dev/null || true)"
  case "$url" in
    git@github.com:*) ok "remote: SSH ($url)" ;;
    https://github.com/*) warn "remote: HTTPS ($url) — recommend SSH" ;;
    *) warn "remote: $url" ;;
  esac
}

check() {
  local all=1 quiet="${1:-}"
  _check_identity || all=0
  _check_ssh || all=0
  if [ "$quiet" != "--quiet" ]; then
    _check_ssh_auth online || all=0
  fi
  _check_gpg || all=0
  if [ "$quiet" != "--quiet" ]; then
    _check_remote
  fi
  if [ "$quiet" != "--quiet" ]; then
    local hooks
    hooks="$(git -C "$SCRIPT_DIR" config --local core.hooksPath 2>/dev/null || true)"
    [ "$hooks" = ".githooks" ] && ok "push guard: active" || warn "push guard: not active (run init)"
  fi
  return "$([ "$all" = 1 ] && echo 0 || echo 1)"
}

init() {
  local assume_yes=0
  case "${1:-}" in -y|--yes) assume_yes=1 ;; esac
  if [ "$assume_yes" != 1 ] && [ ! -t 0 ]; then
    die "init needs an interactive terminal (or use --yes)"
  fi
  labpc_log_init
  audit git-setup.init.start

  # identity
  if [ -z "$GIT_NAME" ] || [ -z "$GIT_EMAIL" ]; then
    echo "Configure git identity first:"
    echo "  git config --global user.name \"Your Name\""
    echo "  git config --global user.email \"your-email@domain.com\""
    die "identity missing; run the commands above and re-run"
  fi

  # SSH
  if ! _check_ssh; then
    if ask_yes_no "Generate a new SSH Ed25519 key? [y/N]" n; then
      _gen_ssh
    else
      echo "Create one and add the public key at https://github.com/settings/ssh/new"
      echo "  ssh-keygen -t ed25519 -a 100 -C \"$(id -un)@$(hostname)\""
    fi
    if ! ask_yes_no "Have you added the key to GitHub? (press Enter when done, n to skip)" y; then
      warn "SSH setup skipped; push via HTTPS or complete SSH manually"
    fi
  fi
  _check_ssh_auth online || warn "SSH auth check failed; you can still configure signing"

  # GPG
  local keyid
  keyid="$(_gpg_keyid)"
  if [ -n "$keyid" ]; then
    ok "GPG key: $keyid"
  else
    warn "no GPG secret key found"
    if ask_yes_no "Generate a new GPG Ed25519 sign-only key (2 year expiry)? [y/N]" n; then
      _gen_gpg
      keyid="$(_gpg_keyid)"
    else
      echo "Generate one and add the public key at https://github.com/settings/gpg/new"
      echo "  gpg --quick-generate-key \"$GIT_NAME <$GIT_EMAIL>\" ed25519 sign 2y"
      echo "  gpg --list-secret-keys --keyid-format=long"
      echo "  gpg --armor --export <KEYID>  # paste at the URL above"
    fi
  fi

  # signing config
  if [ -n "$keyid" ]; then
    if [ "$assume_yes" = 1 ] || ask_yes_no "Set global git signing (commit.gpgsign=true, user.signingkey=$keyid)? [Y/n]" y; then
      run git config --global user.signingkey "$keyid"
      run git config --global commit.gpgsign true
      run git config --global tag.gpgsign true
      ok "global signing configured"
    fi
  fi

  # hooksPath
  if [ -f "$SCRIPT_DIR/.githooks/pre-push" ]; then
    if [ "$assume_yes" = 1 ] || ask_yes_no "Enable push guard (core.hooksPath=.githooks)? [Y/n]" y; then
      run git -C "$SCRIPT_DIR" config core.hooksPath .githooks
      ok "push guard enabled"
    fi
  fi

  # remote
  local url
  url="$(git -C "$SCRIPT_DIR" remote get-url origin 2>/dev/null || true)"
  if [[ "$url" == https://github.com/* ]]; then
    if [ "$assume_yes" = 1 ] || ask_yes_no "Switch origin to SSH (git@github.com:...)? [Y/n]" y; then
      local ssh_url
      ssh_url="$(printf '%s' "$url" | sed 's|https://github.com/|git@github.com:|')"
      run git -C "$SCRIPT_DIR" remote set-url origin "$ssh_url"
      ok "origin → $ssh_url"
    fi
  fi

  audit git-setup.init.done
  ok "git setup complete. Use tools/git-setup.sh push to push."
}

_gen_ssh() {
  local keyfile="$HOME/.ssh/id_ed25519"
  if [ -f "$keyfile" ]; then
    warn "$keyfile exists; keeping it"
    return 0
  fi
  mkdir -p "$HOME/.ssh"
  chmod 700 "$HOME/.ssh"
  ssh-keygen -t ed25519 -a 100 -C "$(id -un)@$(hostname)" -f "$keyfile"
  chmod 600 "$keyfile"
  chmod 644 "${keyfile}.pub"
  ok "SSH key generated"
  echo "Public key:"
  cat "${keyfile}.pub"
  echo ""
  echo "Add it at https://github.com/settings/ssh/new (Authentication key)"
  echo "Load it for this session:"
  echo "  eval \"\$(ssh-agent -s)\" && ssh-add $keyfile"
}

_gen_gpg() {
  local keyid
  if _have_gpg_key; then
    warn "GPG secret key(s) already exist; not overwriting"
    return 0
  fi
  log "Generating GPG key (may take a minute and prompt for a passphrase)..."
  gpg --quick-generate-key "$GIT_NAME <$GIT_EMAIL>" ed25519 sign 2y
  keyid="$(_gpg_keyid)"
  ok "GPG key generated: $keyid"
  echo "Public key:"
  gpg --armor --export "$keyid"
  echo ""
  echo "Add it at https://github.com/settings/gpg/new"
}

verify() {
  local ok=1
  echo "=== identity ==="
  _check_identity || ok=0
  echo "=== SSH ==="
  _check_ssh || ok=0
  _check_ssh_auth online || ok=0
  echo "=== GPG ==="
  _check_gpg || ok=0
  echo "=== GPG sign test ==="
  local keyid
  keyid="$(git config --global user.signingkey 2>/dev/null || true)"
  if [ -n "$keyid" ] && printf 'test' | gpg --clearsign --default-key "$keyid" >/dev/null 2>&1; then
    ok "gpg signing works"
  else
    warn "gpg signing failed (check GPG_TTY, passphrase, and user.signingkey)"
    ok=0
  fi
  echo "=== remote ==="
  _check_remote
  echo "=== hook ==="
  local hooks
  hooks="$(git -C "$SCRIPT_DIR" config --local core.hooksPath 2>/dev/null || true)"
  [ "$hooks" = ".githooks" ] && ok "push guard: active" || warn "push guard: not active"
  return "$([ "$ok" = 1 ] && echo 0 || echo 1)"
}

push() {
  if ! check --quiet; then
    die "push readiness check failed; run 'tools/git-setup.sh init' or fix issues"
  fi
  git -C "$SCRIPT_DIR" status -sb
  echo "--- outgoing ---"
  git -C "$SCRIPT_DIR" log --oneline '@{u}..HEAD' 2>/dev/null || git -C "$SCRIPT_DIR" log --oneline -5 HEAD
  local arg
  for arg in "$@"; do
    case "$arg" in
      -f|--force|--force-with-lease|--force-if-includes)
        die "force-push refused by the LabPC push wrapper" ;;
    esac
  done
  if ! ask_yes_no "Push the commits above to origin? [y/N]" n; then
    die "push cancelled by user"
  fi
  LABPC_PUSH_CONFIRM=1 git -C "$SCRIPT_DIR" push "$@"
}

main() {
  require_host
  require_cmds
  GIT_EMAIL="$(git config --global user.email 2>/dev/null || true)"
  GIT_NAME="$(git config --global user.name 2>/dev/null || true)"
  local cmd="${1:-check}"
  shift || true
  case "$cmd" in
    check) check "$@" ;;
    init) init "$@" ;;
    verify) verify "$@" ;;
    push) push "$@" ;;
    *) die "usage: tools/git-setup.sh {check|init|verify|push} [args]" ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
