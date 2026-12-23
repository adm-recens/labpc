#!/usr/bin/env bash
# ============================================================================
# 04-firewall.sh
# Enables the Proxmox VE firewall (cluster + host) with a default-DENY inbound
# policy and explicit allow rules for management traffic.
#
# Files live on pmxcfs:
#   /etc/pve/firewall/cluster.fw
#   /etc/pve/nodes/<node>/host.fw
#
# Default posture: DROP inbound to the HYPERVISOR; allow only mgmt ports from the
# LAN. Guest-to-guest / guest isolation is handled by the fact that vmbr1/vmbr2
# have no hypervisor IP and share no L2 (see 02 script), plus per-VM rules later.
#
# WARNING: set LAN_SUBNET and MGMT_IP correctly in config/host.env, or you can
# lock yourself out of :8006 and SSH. A wrong rule is easily fixed from the
# physical console (edit /etc/pve/firewall/cluster.fw).
# ============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

require_root
load_env

NODE="$(hostname -s)"
CLUSTER_FW="/etc/pve/firewall/cluster.fw"
HOST_FW="/etc/pve/nodes/${NODE}/host.fw"

mkdir -p /etc/pve/firewall "/etc/pve/nodes/${NODE}"

log "04 — firewall beginning (node: $NODE, allow-source: $LAN_SUBNET / $MGMT_IP)"

confirm "Enable PVE firewall with default-DENY inbound and only mgmt ports allowed from ${LAN_SUBNET}? " \
  || die "Aborted by user."

cat > "$CLUSTER_FW" <<EOF
[OPTIONS]
enable: 1

[RULES]
EOF

cat > "$HOST_FW" <<EOF
[OPTIONS]
enable: 1
policy_in: DROP
policy_out: ACCEPT

[RULES]
IN ACCEPT -source ${MGMT_IP} -p tcp -dport 8006 -log nolog   # Proxmox web UI
IN ACCEPT -source ${MGMT_IP} -p tcp -dport 22   -log nolog   # SSH
IN ACCEPT -source ${LAN_SUBNET} -p tcp -dport 8006 -log nolog # optional wider UI access
IN ACCEPT -proto icmp -icmp-type echo-request                 # ping
EOF

log "Reloading firewall..."
pve-firewall compile >/dev/null 2>&1 || warn "pve-firewall compile reported issues (check console)."

echo
note "MANUAL VERIFY for 04:"
note "  1) From the laptop, confirm https://${MGMT_IP}:8006 still loads."
note "  2) Confirm SSH from a NON-allowed IP is refused, from allowed IP works."
note "  3) Tighten the second rule (LAN-wide :8006) by removing it if only ${MGMT_IP} should reach the UI."
echo
ok "04 — done. Host ingress default-deny. Next phase: 10-prod-zone.sh"
