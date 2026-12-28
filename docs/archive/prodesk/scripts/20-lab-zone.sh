#!/usr/bin/env bash
# ============================================================================
# 20-lab-zone.sh
# Creates the LAB-zone VM SHELLS (disks + CD-ROM ISO attached). The OS installs
# themselves are interactive — follow the printed MANUAL notes.
#
#   VM 200 OPNsense  (router/firewall for vmbr2 LAB)        1.5GB / 8G
#   VM 201 Kali      (attacker)                              4GB   / 20G
#   VM 202 Wazuh AIO (SIEM, Ubuntu-based)                   6GB   / 30G
#
# Network model:
#   OPNsense: net0 = vmbr2 (LAB LAN side). Optionally net1 = vmbr0 (WAN/NAT
#             uplink) — see notes. Default here: LAB is air-gapped first.
#   Kali/Wazuh: net0 = vmbr2 (they sit behind OPNsense).
#
# ISO/qcow2 paths must exist. Put ISOs in the `iso` storage; the script expects
# them and warns if missing. It does NOT block — you can attach later.
# ============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

require_root
load_env

ISO_DIR="/${POOL}/iso"

log "20 — lab zone beginning"

# --- Known good ISO filenames (change in place or drop files after) ----------
OPNSENSE_ISO="${ISO_DIR}/${OPNSENSE_ISO_NAME:-opnsense.iso}"
KALI_ISO="${ISO_DIR}/${KALI_ISO_NAME:-kali-linux.iso}"
UBUNTU_ISO="${ISO_DIR}/${UBUNTU_ISO_NAME:-ubuntu-24.04-server.iso}"

create_vm() {
  # $1=vmid $2=name $3=diskGB $4=memMB $5=cores  $6...=extra
  local vmid="$1" name="$2" disk="$3" mem="$4" cores="$5"; shift 5
  if is_vm "$vmid"; then
    ok "VM $vmid ($name) exists, skipping."
    return 0
  fi
  log "Creating VM $vmid ($name) ..."
  # shellcheck disable=SC2068
  qm create "$vmid" \
    --name "$name" \
    --memory "$mem" \
    --cores "$cores" \
    --scsihw virtio-scsi-pci \
    --scsi0 "local-zfs:${disk},discard=on" \
    --net0 "virtio,bridge=${BRIDGE_LAB}" \
    --boot order=scsi0 \
    $@
  ok "VM $vmid created."
}

# OPNsense wants a second NIC for WAN if going online (net1 = vmbr0). We add it
# commented out; uncomment + re-run the qm set below when you want lab internet.
create_vm "$VM_OPNSENSE" "opnsense" "8" "1536" "2"
# OPNsense is UEFI-friendly; add UEFI support + a WAN NIC:
qm set "$VM_OPNSENSE" --bios ovmf --machine q35 --efidisk0 "local-zfs:1,efitype=4m,pre-enrolled-keys=0" >/dev/null 2>&1 || true
# WAN uplink (enable when desired):
# qm set "$VM_OPNSENSE" --net1 "virtio,bridge=vmbr0"

create_vm "$VM_KALI" "kali" "20" "4096" "2"
create_vm "$VM_WAZUH" "wazuh" "30" "6144" "2"

# --- Attach ISOs -------------------------------------------------------------
attach_iso() {
  local vmid="$1" iso="$2" label="$3"
  if [ -f "$iso" ]; then
    log "Attaching $label ISO to VM $vmid..."
    qm set "$vmid" --ide2 "iso:${iso##*/},media=cdrom" --boot order=scsi0\;ide2 >/dev/null 2>&1 \
      && ok "Attached $label."
  else
    warn "ISO not found: $iso  ($label) — upload to '$iso' then attach with:"
    warn "  qm set $vmid --ide2 iso:${iso##*/},media=cdrom"
  fi
}

attach_iso "$VM_OPNSENSE" "$OPNSENSE_ISO" "OPNsense"
attach_iso "$VM_KALI"     "$KALI_ISO"     "Kali"
attach_iso "$VM_WAZUH"    "$UBUNTU_ISO"   "Ubuntu Server (Wazuh AIO)"

echo
note "MANUAL INSTALL — lab VMs (qm terminal <vmid> opens the console):"
note ""
note "  [${VM_OPNSENSE}] OPNsense:"
note "    1) qm start ${VM_OPNSENSE}; qm terminal ${VM_OPNSENSE}"
note "    2) Boot installer: 'login as installer', default root/toor, assign LAN = vmbr2 (e.g. 10.20.0.1/24)."
note "    3) OPTIONAL WAN: if net1 was added on vmbr0, set WAN to DHCP/NAT for lab internet."
note "    4) Web UI: https://10.20.0.1 (from a jump point on vmbr2 — no route from LAN)."
note "    5) Enable Suricata (Services -> Intrusion Detection) on the LAB interface."
note "    6) Forward Suricata/firewall logs to Wazuh (10.20.0.10:1514) via syslog."
note "    7) Default-deny rules; add an explicit kill-switch alias to drop all lab egress."
note ""
note "  [${VM_KALI}] Kali:"
note "    1) qm start ${VM_KALI}; qm terminal ${VM_KALI}"
note "    2) Install from ISO (or import the Kali qcow2 image via:"
note "       qm importdisk ${VM_KALI} kali.qcow2 local-zfs)."
note "    3) Static IP on the lab subnet (e.g. 10.20.0.100/24, gw 10.20.0.1)."
note ""
note "  [${VM_WAZUH}] Wazuh AIO:"
note "    1) qm start ${VM_WAZUH}; qm terminal ${VM_WAZUH}"
note "    2) Install Ubuntu Server 24.04 minimal; IP 10.20.0.10/24, gw 10.20.0.1."
note "    3) Wazuh all-in-one (indexer + manager + dashboard):"
note "         curl -sO https://packages.wazuh.com/4.x/wazuh-install.sh"
note "         bash wazuh-install.sh --generate-config-files"
note "         bash wazuh-install.sh --wazuh-indexer node-1 --start-cluster"
note "         bash wazuh-install.sh --wazuh-server wazuh-1"
note "         bash wazuh-install.sh --start-cluster"
note "    4) Install Wazuh AGENTS on modern targets (DVWA container, custom victims)."
note "       Metasploitable2 is too old for a modern agent — watch it via OPNsense logs."
note ""
note "  [Targets] DVWA + vulnerable containers:"
note "    1) Place on vmbr2 (behind OPNsense). DVWA can run as a container inside another"
note "       lab LXC, or as a small VM. Custom vulnerable containers = your own docker images."
echo
ok "20 — done. Lab VM shells ready. Finish installs per the notes above."
