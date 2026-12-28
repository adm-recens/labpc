#!/usr/bin/env bash
# ============================================================================
# 10-prod-zone.sh
# Creates the PROD-zone LXC containers on vmbr1 (isolated) and prints the
# manual setup notes for each.
#
#   CT 100 cloudflared   (vmbr1)  512MB / 2G
#   CT 101 caddy         (vmbr1 + vmbr0 LAN)  512MB / 2G   <-- two NICs
#   CT 102 postgres      (vmbr1)  2GB / 8G
#   CT 103 app+docker    (vmbr1)  3GB / 25G     (nesting+keyctl for Docker)
#
# All containers are unprivileged Debian 12. The app/DB/registry/Gitea services
# are configured INSIDE the containers via the printed manual notes.
# ============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

require_root
load_env

TPL="local:vztmpl/${CT_TEMPLATE}"

log "10 — prod zone beginning (template: $CT_TEMPLATE)"

# --- Ensure Debian CT template is present -----------------------------------
log "Updating template index..."
pveam update >/dev/null 2>&1 || warn "pveam update failed (no internet?)."
if ! pveam list local 2>/dev/null | grep -q "${CT_TEMPLATE}"; then
  log "Downloading CT template $CT_TEMPLATE ..."
  pveam download local "$CT_TEMPLATE" || {
    warn "Could not download '$CT_TEMPLATE'. Names drift — find the current one with:"
    warn "    pveam available"
    warn "then update CT_TEMPLATE in config/host.env and re-run."
    exit 1
  }
  ok "Template downloaded."
fi

create_ct() {
  # $1=id $2=hostname $3=rootfs(GB) $4=mem(MB) $5=cores  $6...=extra args (nets/features)
  local id="$1" hostname="$2" rootfs="$3" mem="$4" cores="$5"; shift 5
  if is_ct "$id"; then
    ok "CT $id ($hostname) exists, skipping."
    return 0
  fi
  log "Creating CT $id ($hostname) ..."
  # shellcheck disable=SC2068  # intentional word-splitting of extra args
  pct create "$id" "$TPL" \
    --hostname "$hostname" \
    --storage local-zfs \
    --rootfs "local-zfs:${rootfs}" \
    --memory "$mem" \
    --cores "$cores" \
    --swap 512 \
    --unprivileged 1 \
    --onboot 1 \
    $@
  ok "CT $id created."
}

# --- 100 cloudflared (vmbr1 only) -------------------------------------------
create_ct "$CT_CLOUDFLARED" "cloudflared" "2" "512" "1" \
  --net0 "name=eth0,bridge=${BRIDGE_PROD},ip=10.10.0.5/24"

# --- 101 caddy (vmbr1 + vmbr0 LAN) ------------------------------------------
# Two NICs: eth0 = prod (isolated), eth1 = LAN (git/registry ingress for laptop).
# CADDY LAN IP must be free on your subnet. See config/host.env.
create_ct "$CT_CADDY" "caddy" "2" "512" "1" \
  --net0 "name=eth0,bridge=${BRIDGE_PROD},ip=10.10.0.2/24" \
  --net1 "name=eth1,bridge=vmbr0,ip=${CADDY_LAN_IP}/24,gw=${LAN_GATEWAY}"

# --- 102 postgres (vmbr1 only) ----------------------------------------------
create_ct "$CT_POSTGRES" "postgres" "8" "2048" "2" \
  --net0 "name=eth0,bridge=${BRIDGE_PROD},ip=10.10.0.10/24"

# --- 103 app + docker host (vmbr1 only) -------------------------------------
# nesting + keyctl enable Docker inside the unprivileged container.
create_ct "$CT_APPDOCKER" "app" "25" "3072" "2" \
  --features nesting=1,keyctl=1 \
  --net0 "name=eth0,bridge=${BRIDGE_PROD},ip=10.10.0.20/24"

# Start everything
for id in "$CT_CLOUDFLARED" "$CT_CADDY" "$CT_POSTGRES" "$CT_APPDOCKER"; do
  log "Starting CT $id ..."
  pct start "$id" >/dev/null 2>&1 || warn "failed to start $id"
done

echo
note "MANUAL SETUP — prod containers (pct enter <id>):"
note ""
note "  [${CT_CLOUDFLARED}] cloudflared:"
note "    1) pct enter ${CT_CLOUDFLARED}"
note "    2) apt install -y cloudflared"
note "    3) cloudflared tunnel login                       # opens browser, auth to Cloudflare"
note "    4) cloudflared tunnel create <app-tunnel>         # records tunnel ID + creds"
note "    5) Create ~/.cloudflared/config.yml (tunnel_id + credentials-file + ingress -> 10.10.0.2:80)"
note "    6) Install as systemd service: cloudflared service install"
note "    7) cloudflared tunnel route dns <app-tunnel> app.<your-domain>"
note ""
note "  [${CT_CADDY}] reverse proxy:"
note "    1) pct enter ${CT_CADDY}"
note "    2) apt install -y caddy"
note "    3) /etc/caddy/Caddyfile:"
note "         - public path: app.<domain> -> 10.10.0.20 (app)   (TLS from CF edge; internal http)"
note "         - LAN path:    git.${REGISTRY_HOST}:443 + registry.${REGISTRY_HOST}:5000 -> Gitea/registry"
note "    4) Generate an internal CA + certs for git/registry (podman push needs TLS)."
note "       (self-signed CA: install cert on laptop as trusted)"
note ""
note "  [${CT_POSTGRES}]:"
note "    1) pct enter ${CT_POSTGRES}; apt install -y postgresql"
note "    2) Create role/db from env (POSTGRES_USER/POSTGRES_DB/POSTGRES_PASSWORD)."
note "    3) Ensure postgresql.conf/listen_addresses = '10.10.0.10'  AND  pg_hba allows 10.10.0.20 only."
note "       NEVER bind to 0.0.0.0. This stays vmbr1-only."
note ""
note "  [${CT_APPDOCKER}] app + Gitea + registry:"
note "    1) pct enter ${CT_APPDOCKER}; apt install -y docker.io docker-compose-plugin"
note "    2) Private registry: docker run -d -p 5000:5000 --restart unless-stopped --name registry registry:2"
note "       (TLS terminates at Caddy; registry listens on 5000 internally)"
note "    3) Gitea: run via docker compose (or apt) — mount a git-data volume."
note "    4) Your app: compose stack (web app + workers) -> Postgres at 10.10.0.10."
note "    5) Set docker login htp://registry token = REGISTRY_PUSH_TOKEN for the laptop push."
echo
ok "10 — done. Prod containers created + started. Follow the notes above."
