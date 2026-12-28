#!/usr/bin/env bash
# ============================================================================
# 03-datasets.sh
# Creates ZFS datasets for templates + ISO and registers Proxmox storage.
# `rpool/data` (the VM/CT storage `local-zfs`) already exists from install.
# ============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

require_root
load_env

log "03 — datasets beginning"

create_dataset() {
  local ds="$1" mount_pt="$2"
  if zfs list -o name -H | grep -qx "$ds"; then
    ok "dataset $ds exists, skipping."
  else
    log "Creating $ds (zstd, mounted at $mount_pt)..."
    zfs create -o compression=zstd -o mountpoint="$mount_pt" "$ds"
    ok "Created $ds."
  fi
}

create_dataset "${POOL}/templates" "/${POOL}/templates"
create_dataset "${POOL}/iso"       "/${POOL}/iso"

register_storage() {
  local name="$1" path="$2"
  if pvesm status | awk '{print $1}' | grep -qx "$name"; then
    ok "storage '$name' exists, skipping."
  else
    log "Registering Proxmox directory storage '$name' -> $path ..."
    pvesm add dir "$name" --path "$path" --content "$3"
    ok "Registered $name ($3)."
  fi
}

register_storage "iso"       "/${POOL}/iso"       "iso"
register_storage "templates" "/${POOL}/templates" "vztmpl,iso"

echo
ok "03 — done. Template/iso storage ready. Next: 04-firewall.sh"
