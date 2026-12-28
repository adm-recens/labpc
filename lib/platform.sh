#!/usr/bin/env bash
# Cross-distro host helpers. Source after lib/lifecycle.sh.
# Supported: Fedora, Debian/Ubuntu, Arch; systemd; rootless Podman.

OS_ID=""; OS_NAME=""; PKG_MGR=""; COMPOSE_KIND=""

platform_detect() {
  if [ -r /etc/os-release ]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    OS_ID="${ID:-unknown}"
    OS_NAME="${PRETTY_NAME:-$OS_ID}"
  fi
  if command -v dnf >/dev/null 2>&1; then
    PKG_MGR=dnf
  elif command -v apt-get >/dev/null 2>&1; then
    PKG_MGR=apt
  elif command -v pacman >/dev/null 2>&1; then
    PKG_MGR=pacman
  else
    PKG_MGR=unknown
  fi
  case "$OS_ID" in
    fedora|debian|ubuntu|arch|archlinux) ;;
    *) warn "unsupported distro: ${OS_NAME:-unknown} (supported: Fedora, Debian, Ubuntu, Arch)" ;;
  esac
  [ "$PKG_MGR" != unknown ] || die "no supported package manager found"
}

platform_ensure_sudo() {
  command -v sudo >/dev/null 2>&1 || die "sudo is required for package installation"
  sudo -v || die "sudo failed"
}

platform_pkg_install() { # $@=package names
  [ "$#" -gt 0 ] || return 0
  case "$PKG_MGR" in
    dnf)    sudo dnf install -y "$@" ;;
    apt)    sudo apt-get update && sudo apt-get install -y "$@" ;;
    pacman) sudo pacman -S --needed --noconfirm "$@" ;;
    *) die "unsupported package manager" ;;
  esac
}

platform_ensure_cmd() { # $1=command, $2..=package names
  local cmd="$1"; shift
  command -v "$cmd" >/dev/null 2>&1 && return 0
  log "installing dependency: $cmd ($*)"
  platform_pkg_install "$@"
  command -v "$cmd" >/dev/null 2>&1 || die "could not install $cmd"
}

platform_ensure_base_deps() {
  platform_detect
  platform_ensure_sudo
  platform_ensure_cmd git git
  platform_ensure_cmd curl curl
  if ! command -v python3 >/dev/null 2>&1; then
    case "$PKG_MGR" in
      pacman) platform_pkg_install python ;;
      *) platform_pkg_install python3 ;;
    esac
  fi
  command -v python3 >/dev/null 2>&1 || die "python3 is required"
  if ! command -v podman >/dev/null 2>&1; then
    case "$PKG_MGR" in
      apt) platform_pkg_install podman uidmap slirp4netns fuse-overlayfs ;;
      pacman) platform_pkg_install podman slirp4netns ;;
      *) platform_pkg_install podman ;;
    esac
  fi
  command -v podman >/dev/null 2>&1 || die "podman is required"
}

platform_ensure_compose() {
  if podman compose version >/dev/null 2>&1; then
    COMPOSE_KIND=podman
    return 0
  fi
  if command -v podman-compose >/dev/null 2>&1; then
    COMPOSE_KIND=podman-compose
    return 0
  fi
  log "installing podman-compose"
  platform_pkg_install podman-compose || true
  if command -v podman-compose >/dev/null 2>&1; then
    COMPOSE_KIND=podman-compose
  elif podman compose version >/dev/null 2>&1; then
    COMPOSE_KIND=podman
  else
    die "podman compose provider missing; install podman-compose for your distro"
  fi
}

compose() {
  case "$COMPOSE_KIND" in
    podman) podman compose "$@" ;;
    podman-compose) podman-compose "$@" ;;
    *) die "compose not initialized (call platform_ensure_compose)" ;;
  esac
}

platform_enable_podman_socket() {
  command -v systemctl >/dev/null 2>&1 || die "systemd is required for the rootless podman socket"
  systemctl --user enable --now podman.socket || die "could not enable podman.socket"
  if command -v loginctl >/dev/null 2>&1; then
    loginctl enable-linger "$(id -un)" 2>/dev/null || \
      warn "could not enable linger; socket works while logged in"
  fi
  export PODMAN_SOCKET="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/podman/podman.sock"
  [ -S "$PODMAN_SOCKET" ] || die "podman socket not found at $PODMAN_SOCKET"
}

platform_check_subuid() {
  if ! grep -q "^$(id -un):" /etc/subuid 2>/dev/null || \
     ! grep -q "^$(id -un):" /etc/subgid 2>/dev/null; then
    log "adding subuid/subgid ranges for $(id -un)"
    sudo usermod --add-subuids 100000-165535 --add-subgids 100000-165535 "$(id -un)"
    warn "log out/in may be required for subuid/subgid"
  fi
}

platform_check_podman() {
  podman info >/dev/null 2>&1 || die "rootless podman is not functional"
}

platform_selinux() {
  if command -v getenforce >/dev/null 2>&1; then
    getenforce 2>/dev/null || true
  else
    printf 'disabled\n'
  fi
}

platform_lan_ip() {
  local ip
  ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
  if [ -z "$ip" ] && command -v ip >/dev/null 2>&1; then
    ip="$(ip route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") print $(i+1)}' | head -n1)"
  fi
  printf '%s' "${ip:-<laptop-lan-ip>}"
}

platform_open_port() { # $1=host port
  local port="$1"
  if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
    if firewall-cmd --query-port="$port/tcp" >/dev/null 2>&1; then
      ok "firewalld already allows $port/tcp"
    elif sudo firewall-cmd --permanent --add-port="$port/tcp" >/dev/null && sudo firewall-cmd --reload >/dev/null; then
      ok "firewalld opened $port/tcp"
    else
      warn "could not open $port/tcp; run: sudo firewall-cmd --permanent --add-port=$port/tcp && sudo firewall-cmd --reload"
    fi
    return 0
  fi
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi '^Status: active'; then
    if sudo ufw allow "$port/tcp" >/dev/null 2>&1; then
      ok "ufw allowed $port/tcp"
    else
      warn "could not open $port/tcp; run: sudo ufw allow $port/tcp"
    fi
    return 0
  fi
  warn "no active firewalld/ufw; open $port/tcp manually if needed"
}

platform_close_port() { # $1=host port
  local port="$1"
  if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
    sudo firewall-cmd --permanent --remove-port="$port/tcp" >/dev/null 2>&1 || true
    sudo firewall-cmd --reload >/dev/null 2>&1 || true
    ok "firewalld closed $port/tcp"
    return 0
  fi
  if command -v ufw >/dev/null 2>&1; then
    sudo ufw delete allow "$port/tcp" >/dev/null 2>&1 || true
    ok "ufw removed $port/tcp"
    return 0
  fi
  warn "no firewall tool found; close $port/tcp manually"
}
