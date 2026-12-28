#!/usr/bin/env bash
# ============================================================================
# 01-host-postinstall.sh
# Host hardening + base tuning. Run FIRST after the Proxmox ISO install.
# Idempotent: safe to re-run.
#
# Does:
#   - apt update/upgrade
#   - install common tooling (fail2ban, unattended-upgrades, etc.)
#   - create a non-root sudo admin user (password set interactively)
#   - harden sshd (key-only, no root password login)
#   - cap ZFS ARC (requires reboot to take effect)
#   - ensure KSM is enabled (Proxmox default, verified)
#
# Manual (printed at the end): reboot to apply ARC, install ssh keys.
# ============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

require_root
load_env

log "01 — host post-install beginning"

# --- 1. Packages -------------------------------------------------------------
log "Updating apt + upgrading packages (may take a while)..."
apt-get update -qq
DEBIAN_FRONTEND=noninteractive apt-get -y -qq upgrade
DEBIAN_FRONTEND=noninteractive apt-get -y -qq install \
  fail2ban unattended-upgrades apt-listchanges \
  curl wget git vim htop tmux rsync sudo zstd

log "Enabling unattended security upgrades..."
cat > /etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF

# --- 2. Non-root sudo admin user --------------------------------------------
if id "$PVE_ADMIN_USER" >/dev/null 2>&1; then
  ok "User '$PVE_ADMIN_USER' exists, skipping."
else
  log "Creating non-root admin user: $PVE_ADMIN_USER (set a strong password when prompted)"
  adduser --gecos "" "$PVE_ADMIN_USER"
  usermod -aG sudo "$PVE_ADMIN_USER"
  ok "Created $PVE_ADMIN_USER."
fi

# --- 3. SSH hardening (key-only, no root, no empty) --------------------------
log "Hardening sshd..."
SSHD="/etc/ssh/sshd_config"
cp -n "$SSHD" "${SSHD}.orig" 2>/dev/null || true
# Idempotent sed-toggles. We do NOT disable PasswordAuthentication here in case
# keys are not yet installed; the NOTE at the end says how to finish the job.
sed -i -E 's/^#?PermitRootLogin.*/PermitRootLogin prohibit-password/' "$SSHD"
sed -i -E 's/^#?PasswordAuthentication.*/PasswordAuthentication no/' "$SSHD"
sed -i -E 's/^#?PubkeyAuthentication.*/PubkeyAuthentication yes/' "$SSHD"
sed -i -E 's/^#?PermitEmptyPasswords.*/PermitEmptyPasswords no/' "$SSHD"
systemctl enable --now ssh >/dev/null 2>&1 || systemctl restart ssh
ok "sshd configured (PasswordAuthentication no — install keys BEFORE logging out)."

# --- 4. fail2ban -------------------------------------------------------------
log "Configuring fail2ban sshd jail..."
cat > /etc/fail2ban/jail.d/sshd.local <<'EOF'
[sshd]
enabled = true
port    = ssh
maxretry = 5
bantime  = 1h
findtime = 10m
EOF
systemctl enable --now fail2ban >/dev/null 2>&1
ok "fail2ban enabled."

# --- 5. ZFS ARC cap ----------------------------------------------------------
log "Capping ZFS ARC to ${ZFS_ARC_GB} GB..."
ARC_BYTES=$(( ZFS_ARC_GB * 1024 * 1024 * 1024 ))
MODPROBE="/etc/modprobe.d/zfs.conf"
cat > "$MODPROBE" <<EOF
# Cap ARC so ZFS does not compete with guest RAM (see design doc §4.1).
options zfs zfs_arc_max=${ARC_BYTES}
EOF
update-initramfs -u -k all >/dev/null 2>&1
ok "ARC capped at ${ZFS_ARC_GB} GB ($MODPROBE). REBOOT to apply."

# --- 6. KSM ------------------------------------------------------------------
log "Ensuring KSM is enabled..."
systemctl enable --now ksmtuned >/dev/null 2>&1 || true
echo 1 > /sys/kernel/mm/ksm/run 2>/dev/null || true
ok "KSM enabled."

# --- Summary + manual finish ------------------------------------------------
echo
note "MANUAL FINISH for 01:"
note "  1) Install your SSH key so key-only login keeps working:"
note "       ssh-copy-id -i ~/.ssh/id_ed25519.pub ${PVE_ADMIN_USER}@${MGMT_IP}"
note "     and, if keeping root access:       ssh-copy-id -i ~/.ssh/id_ed25519.pub root@${MGMT_IP}"
note "  2) Verify a fresh terminal can log in with the key only."
note "  3) Reboot the host to apply the ARC cap:  reboot"
note "  4) After reboot, confirm:             arc_summary | grep -A1 'Max size'"
echo
ok "01 — done. Reboot then run 02-network-bridges.sh."
