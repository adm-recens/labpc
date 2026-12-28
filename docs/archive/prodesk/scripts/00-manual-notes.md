# 00 — Manual prerequisites (do these BEFORE any script)

Everything here is done by hand, once, on the physical machine. Scripts assume
these are complete.

## A. Physical / hardware

1. **Open the case** and confirm:
   - CPU is 6th-gen i5 (or newer), 4 cores.
   - RAM present (16 GB — 2×8 GB DDR4 recommended for dual-channel).
   - The boot drive is the 256 GB SSD on SATA.

2. **BIOS / UEFI setup** (hammer F10 at the HP splash → press F9 for boot menu if needed):
   - Enable **Intel Virtualization Technology (VT-x)** and **VT-d / Directed I/O**.
     - Usually under *Advanced → System Options* or *Security → Virtualization*.
   - Set **boot mode to UEFI** (disable legacy/CSM where possible).
   - Disable **unneeded boot devices** (PXE/network boot) if present.
   - Set an **admin/BIOS password** (record it in your password manager).
   - Enable **TPM** if the model exposes it (optional, note the model may not).
   - Reorder boot so USB/ISO first, then SSD.

3. **Health checks** (boot any Linux live USB):
   - `smartctl -a /dev/sda` → look for `SMART overall-health: PASSED`, low reallocated/pending sectors.
   - Run `memtest86+` for one pass if you want certainty before trusting it.

## B. Downloads (put on a USB stick or a staging machine)

| ISO / image | Where | Notes |
|-------------|-------|-------|
| Proxmox VE 8.x ISO | https://www.proxmox.com/downloads | use the `.iso` for UEFI boot |
| Debian 12 `cloud`/`standard` CT template | download *on the host* via `pveam` (script 10 does this) | not an ISO |
| OPNsense DVD `.iso.bz2` | https://opnsense.org/download/ | extract the `.iso` |
| Kali Linux ISO or qcow2 | https://www.kali.org/get-kali/ | qcow2 cloud image is fastest |
| Metasploitable 2 (if used) | https://sourceforge.net/projects/metasploitable/ | note: too old for modern Wazuh agent (see design) |
| Ubuntu Server 24.04 LTS ISO | https://ubuntu.com/download/server | for the Wazuh AIO VM |

## C. Network (home LAN) — before install

- Reserve a **static DHCP lease** on your router for the ProDesk's NIC MAC.
  - Write down the IP (default throughout: `192.168.1.10` — change in `config/host.env`).
- Confirm you know the **LAN subnet / gateway / DNS** (defaults in env: `192.168.1.0/24`, `.1`).
- Confirm the laptop (fedora) can reach this IP later — it's where Gitea/registry will be served.

## D. Cloudflare prerequisite (needed for prod web exposure)

- Have a **Cloudflare account**.
- Either route a **domain through Cloudflare** (named tunnel), or plan to test with a
  **Quick Tunnel** (no domain, but URL changes each launch). Named tunnel + domain is the
  real goal; Quick Tunnel is fine for smoke-testing in Phase 3.

## E. Install Proxmox (interactive, ~15 min)

1. Boot the Proxmox ISO via USB.
2. **Target disk = 256 GB SSD.** Filesystem **ZFS (RAID0)** — this is a single disk, so
   "RAID0" here is just a ZFS pool on one disk, which is what we want (compression + snapshots).
3. Set your country/timezone/keyboard, and set the **root password** (record it).
4. Set **management IP** to the reserved static lease IP, netmask, gateway, DNS.
   - Hostname suggestion: `pve1` (or `prodesk`). Keep the FQDN simple.
5. Reboot → confirm you can reach `https://<ip>:8006`.

> NOTE: The installer's chosen ZFS pool is `rpool` and it already creates `rpool/data`
> for the `local-zfs` VM/CT storage. Scripts assume this layout.

## F. Get this repo onto the host

```bash
# from your workstation
scp -r scripts/ root@<proxmox-ip>:/root/scripts
# then on the host
cd /root/scripts
cp config/env.example config/host.env
vi config/host.env    # fill LAN_SUBNET, MGMT_IP, secrets, etc.
```

After `env` is filled, proceed to `01-host-postinstall.sh`.
