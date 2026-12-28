# Build Scripts — HP ProDesk (Proxmox host)

Scripts and notes to build the HP ProDesk 600 G2 SFF into the Proxmox
hypervisor described in `docs/superpowers/specs/2026-12-18-secure-homelab-design.md`.

> **These scripts run ON the Proxmox host (Debian) as `root`.** They are authored
> here on your workstation, then copied to the host (USB/scp) and executed there.

## Order of operations

| Step | File | Type | What it does |
|------|------|------|--------------|
| 0 | `00-manual-notes.md` | 📖 manual | BIOS, hardware checks, ISO downloads, static lease, initial install. **Read first, do by hand.** |
| — | `config/env.example` | 📋 placeholder | Copy to `config/host.env`, fill secrets/variables. **Never commit `host.env`.** |
| 1 | `01-host-postinstall.sh` | ⚙️ auto | Host hardening: apt, non-root admin, key-only SSH, fail2ban, unattended-upgrades, ZFS ARC cap, KSM. |
| 2 | `02-network-bridges.sh` | ⚙️ auto | Create internal bridges `vmbr1` (prod) and `vmbr2` (lab). |
| 3 | `03-datasets.sh` | ⚙️ auto | Create `rpool/templates` + `rpool/iso`, register Proxmox storage. |
| 4 | `04-firewall.sh` | ⚙️ auto | Enable PVE firewall, write `cluster.fw` + `host.fw` (default-deny inbound). |
| 5 | `10-prod-zone.sh` | ⚙️ auto + notes | Create prod LXC containers (cloudflared, caddy, postgres, app/Docker) and print manual setup notes. |
| 6 | `20-lab-zone.sh` | ⚙️ auto + notes | Create lab VM shells (OPNsense, Kali, Wazuh) and print manual install notes. |

## Conventions

- All scripts assume `root` and are run **on the Proxmox host**.
- Scripts are designed to be **re-runnable** where practical (idempotent guards).
- Anything interactive (ISO installers, Cloudflare login, OPNsense console) is left as a printed NOTE with exact steps.
- Secrets live ONLY in `config/host.env` (see `config/env.example`). `host.env` is gitignored.

## Quick start (summary — see 00-manual-notes.md for detail)

1. Do every step in `00-manual-notes.md` up through "Proxmox installed and reachable".
2. `scp -r scripts/ root@<proxmox-ip>:/root/`
3. On host: `cd /root/scripts && cp config/env.example config/host.env && vi config/host.env`
4. Run `bash 01-host-postinstall.sh`, then `02`, `03`, `04` in order, reviewing output.
5. Run `10-prod-zone.sh` and `20-lab-zone.sh` when you reach those design phases; follow the printed manual notes.

## What each script must NOT do

- Never reorder/wipe an existing `vmbr0` (the mgmt bridge) — only ADD internal bridges.
- Never write secrets into git or into script output.
- Never fully automate the ISO installers (OPNsense/Kali/Ubuntu) — network + disk need eyes.
