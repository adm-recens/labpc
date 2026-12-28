# Secure Homelab — Design Document

- **Date:** 2026-12-18
- **Status:** Approved design, pre-implementation
- **Host primary:** HP ProDesk 600 G2 SFF
- **Host secondary:** Fedora laptop (12 GB RAM)
- **Scope:** Run a web application + PostgreSQL in an isolated production zone, plus a fully-virtualized network-security lab (red + blue team), on a single small-form-factor server.

---

## 1. Goals

1. **Dual-purpose single box** with hard isolation between two zones that have conflicting security requirements:
   - **PROD** — a publicly reachable web app + PostgreSQL + Dockerized microservices.
   - **LAB** — an attack/defend playground (vulnerable targets, attacker VM, SIEM).
2. **No open inbound ports on the home network.** Public exposure happens only through Cloudflare Tunnel.
3. **The lab must never touch the home LAN or the prod zone** except through explicit, denied-by-default firewall rules.
4. **Lean footprint** — 256 GB SSD and 16 GB RAM must be budgeted; lab VMs are ephemeral (destroy after session).
5. **Dev loop stays on the laptop** — code, build, and containerized-agent (opencode) development happen locally; only finished, tested images are promoted to prod.

Non-goals (explicitly deferred): full offsite backup, high availability, multi-node clustering, public key distribution for services beyond the edge.

---

## 2. Hardware Inventory & Constraints

### 2.1 HP ProDesk 600 G2 SFF (server)

| Component | Assumed spec | Notes |
|-----------|-------------|-------|
| CPU | Intel Core i5, 6th gen (e.g. i5-6500), 4C/4T | Supports VT-x + VT-d — **must verify/enable in BIOS** |
| RAM | 16 GB DDR4 (2×8 GB) | The true binding constraint alongside disk |
| Boot disk | 256 GB SATA SSD | Single disk at launch |
| Expansion | 1× 3.5" bay (2.5" via adapter), optional M.2 | Second drive possible later |
| NIC | 1× onboard Intel I219-LM GigE | Single NIC — no LACP; USB3-to-GigE possible if a lab uplink ever needs a physical path |
| Form | SFF | Low power, quiet — good always-on server |

**Immediate capability checks (Phase 1 prep):**
- Confirm VT-x/VT-d present and enabled in BIOS.
- Confirm the SSD is healthy (`smartctl`), and RAM passes a memtest.
- Decide the mgmt IP strategy (static lease in the router for the ProDesk MAC is preferred).

### 2.2 Fedora laptop (workstation + dev)

| Component | Value | Role |
|-----------|-------|------|
| RAM | 12 GB | Dev container builds + local test stack |
| OS | Fedora (Workstation/Server edition) | Rootless Podman |
| Intent | Containerized opencode dev environment, MCP servers, local builds | Nothing hostile; **no Kali, no attack traffic, no SIEM** |

---

## 3. High-Level Architecture

Two hosts, three isolated zones, one public edge.

```
                          Internet
                             │
                 Cloudflare Tunnel (outbound-only; zero inbound ports)
                             │
                             ▼
   ┌───────────────────────────────────────────────────────────┐
   │  HP ProDesk 600 G2 SFF  —  Proxmox VE (type-1 hypervisor)  │
   │                                                            │
   │   vmbr0  LAN / MGMT  (physical NIC bridge)                  │
   │     • Proxmox UI :8006, SSH :22 (restricted)               │
   │     • Caddy LAN ingress → Gitea + private registry         │
   │     • OPNsense WAN uplink (NAT egress for lab, optional)    │
   │                                                            │
   │   vmbr1  PROD (internal-only, no physical path)             │
   │     cloudflared ─► Caddy ─► app + microservices (Docker)    │
   │                          └─► PostgreSQL (vmbr1-only)        │
   │                          └─► Gitea + private registry       │
   │                                                            │
   │   vmbr2  LAB (internal-only, behind OPNsense)               │
   │     OPNsense (router + Suricata IDS)                        │
   │        ├─ Kali (attacker)                                   │
   │        ├─ targets: DVWA, vulnerable containers              │
   │        └─ Wazuh AIO (SIEM)                                  │
   └───────────────────────────────────────────────────────────┘
        ▲
        │ git push / podman push (over LAN, TLS to internal CA)
   Fedora laptop
     opencode dev container + podman + dev Postgres + MCPs
```

**Isolation principle.** The three bridges share no L2 path. Anything that must cross zones does so through a single well-defined choke point (OPNsense for lab, Caddy/Tunnel for prod, host firewall for mgmt). Default posture everywhere is deny.

---

## 4. Storage Design

### 4.1 Filesystem

- **ZFS `rpool`** on the single SSD, `compression=zstd` (default), single-disk vdev.
- Rationale: VM images are mostly-sparse/zeros → zstd compresses them hard; snapshots give free lab revert; thin provisioning keeps 256 GB workable.
- **Cap ZFS ARC at 2 GB** via `zfs_arc_max` so it does not compete with guest RAM.

```
rpool/
  rpool/data            # VM + LXC virtual disks (thin, compressed)
  rpool/templates       # golden images, cloud-init base templates
  rpool/iso             # ISO store (Proxmox, Debian, Kali, ...)
```

### 4.2 Disk budget (256 GB)

| Item | Size | Persistence |
|------|------|-------------|
| Proxmox OS + ISO/templates | ~12 GB | permanent |
| PROD: app images + volumes + Postgres + Gitea + registry | ~40 GB | permanent, grows |
| OPNsense VM | 8 GB | permanent |
| LAB VMs (Kali, DVWA, targets, Wazuh) | 20–55 GB per scenario | **ephemeral** |
| Headroom | remaining ~140 GB | rotated for lab sessions |

**Rule:** lab VMs are created from templates, used for a session, then destroyed. You cannot keep Kali + Windows + Wazuh + full prod resident simultaneously. ZFS `zstd` + thin provisioning is what makes this fit.

---

## 5. Resource Budget (RAM)

| Zone | Component | Type | RAM | Disk | Persistent |
|------|-----------|------|-----|------|-----------|
| Host | Proxmox + services | host | 2 GB | — | yes |
| Host | ZFS ARC | host | 2 GB (capped) | — | yes |
| Prod | cloudflared | LXC | 512 MB | 2 GB | yes |
| Prod | Caddy reverse proxy | LXC | 512 MB | 2 GB | yes |
| Prod | PostgreSQL | LXC | 2 GB | 8 GB | yes |
| Prod | app + microservices | LXC (Docker) | 3 GB | 25 GB | yes |
| Prod | Gitea + registry | in same Docker-host LXC | (within 3 GB) | 5 GB | yes |
| Lab | OPNsense | VM | 1.5 GB | 8 GB | yes |
| Lab | Kali (attacker) | VM | 4 GB | 20 GB | ephemeral |
| Lab | DVWA + vulnerable containers | LXC/containers | 2 GB | ~8 GB | ephemeral |
| Lab | Wazuh AIO | VM | 4–6 GB | 30 GB | semi (lab session) |

**Resident baseline:** host + prod + OPNsense ≈ 11 GB, leaving ~5 GB + ballooning/KSM for one lab scenario at a time. Lab VMs start only when needed; prod apps balloon down while lab runs. **KSM** enabled on the host to dedupe near-identical guest pages.

---

## 6. Zone Detail

### 6.1 Proxmox Host

- Proxmox VE 8.x, ZFS root, `zstd`, ARC cap 2 GB, KSM on.
- Bridges: `vmbr0` (physical), `vmbr1`, `vmbr2` (internal, no port).
- Host firewall (`pve-firewall`) default-DENY inbound; allow only:
  - `vmbr0` → host `:8006` (web UI, optionally restricted to LAN subnet or a mgmt IP),
  - `vmbr0` → host `:22` (SSH, **key-only**, restricted to laptop/mgmt IP),
  - ICMP/echo for health.
- Ensure Proxmox packages are apt-updated; `unattended-upgrades` for security patches.

### 6.2 PROD Zone (vmbr1)

| Component | Detail |
|-----------|--------|
| `cloudflared` (LXC) | Named Cloudflare Tunnel, daemonized, outbound-only. No ports opened. **Prerequisite:** a Cloudflare account + a domain routed through Cloudflare (a Quick Tunnel works for initial testing without a domain). |
| Caddy (LXC) | Two NICs: `vmbr1` (prod) + `vmbr0` (LAN). Auto-TLS at Cloudflare edge; over LAN it terminates TLS for Gitea/registry with an internal CA. Rate limiting + Cloudflare Access in front of any admin surface. |
| PostgreSQL (LXC) | Binds **only** to vmbr1. Strong random password, TCP auth. Never reachable from vmbr0/vmbr2. |
| app + microservices (LXC+Docker) | Runtime images only (built on laptop). Compose stack: web app, workers, Postgres reachable via internal DNS. Secrets via env-file outside git. |
| Gitea + registry (in Docker host) | Git server (self-contained SCM) + `registry:2`. Reachable from vmbr1 (prod pulls) and proxied to the laptop via Caddy LAN ingress (TLS), git over HTTPS only. Gitea SSH (if desired) goes on a non-standard port (e.g. `:2222`) to avoid colliding with the Proxmox host `:22`. **Not public.** |
| Tunnel ingress rule | `Cloudflare edge → cloudflared → Caddy → app`. DB and registry never on the public path. |

**Registry TLS (gotcha).** Podman refuses plain-HTTP pushes. The registry is served by Caddy over HTTPS with a self-hosted CA; the laptop trusts that CA (or uses `registries.insecure` for a flat lab network — CA is preferred). Podman login uses a scoped robot/push token, not a human password.

### 6.3 Dev Workflow (Fedora laptop)

- **Runtime:** rootless Podman (daemonless, no root daemon, Fedora-native).
- **Containerized opencode dev container:**
  - Repo bind-mounted (read/write).
  - `podman.sock` at `$XDG_RUNTIME_DIR/podman/podman.sock` mounted so opencode can trigger builds.
  - MCP servers wired: **chrome-devtools** (browser/console/network/screenshot), **Postgres**, **Git**, **Filesystem**.
  - `chromium --remote-debugging-port=9222` sidecar feeds the devtools MCP.
- **Local dev DB:** a `postgres:16` container (or Compose: app + dev DB).
- **Inner loop:** opencode edits → browser MCP verifies UI → Postgres MCP inspects data → Git MCP commits → `podman build` → local Compose test.

**Promotion (manual push + deploy):**
1. `podman build -t registry.<lan-host>/app:tag .`
2. `podman login registry.<lan-host>` (robot token).
3. `podman push registry.<lan-host>/app:tag`.
4. On prod Docker host: `docker pull` + `docker compose up -d`; run DB migration (`pg_upgrade`/`alembic`) if schema changed.
5. Verify over the Cloudflare-tunneled public URL.

**Rootless podman socket note.** The exact socket path differs between Fedora versions (`$XDG_RUNTIME_DIR/podman/podman.sock` is standard on recent releases). Confirm before wiring the dev container.

### 6.4 LAB Zone (vmbr2, behind OPNsense)

| Component | Detail |
|-----------|--------|
| OPNsense VM | NAT/router/firewall for the lab subnet. Default-deny. Ingress from home LAN → lab is blocked (unless you explicitly add a rule). |
| Suricata (on OPNsense) | IDS on the lab LAN interface; forwards alerts to Wazuh via syslog. |
| Kali VM | The lab attacker. Lives **inside** the lab, never on the home LAN. |
| Targets | DVWA (container or VM), custom vulnerable containers, plus one modern victim VM when needed. |
| Wazuh AIO VM | Ubuntu 24.04 minimal + Wazuh all-in-one (indexer + manager + dashboard). Agents on modern targets; OPNsense/Suricata feeds network logs. |

**Lab connectivity modes (toggleable):**
- **Online:** OPNsense WAN on `vmbr0` as a NAT uplink → lab reaches internet (for tooling updates), home LAN cannot initiate into lab.
- **Offline (air-gapped):** deactivate the WAN uplink; lab is fully self-contained for detonation/evil-POC work.
- **Kill-switch:** an OPNsense alias/firewall rule that cuts all lab egress instantly.

**Wazuh placement rationale.** Wazuh is a blue-team practice instrument, so it lives *inside* the lab near the traffic. It is **not** on the laptop (portable, dev-only) and **not** in prod (separate concern). Metasploitable 2 (Ubuntu 8.04) is too old for a modern Wazuh agent — observe it via OPNsense/Suricata flow logs instead; put agents on modern targets (DVWA container, custom vulnerable containers).

---

## 7. Security Hardening Checklist

**BIOS**
- VT-x + VT-d enabled; legacy boot + unintended boot devices disabled; admin/BIOS password set; TPM enabled if present.

**Proxmox host**
- SSH key-only, `PermitRootLogin prohibit-password` (or no root), `fail2ban`.
- `pve-firewall` default-deny as specified in §6.1.
- `unattended-upgrades` for security patches; non-root sudo admin account.

**Edge / remote exposure**
- Cloudflare Tunnel only — no router port-forwarding, ever.
- Cloudflare Access/Zero-Trust policy in front of any admin dashboard.
- Caddy: automatic TLS, sane rate limits, no `/.git`, no admin endpoints on the public path.

**Prod application + DB**
- PostgreSQL binds vmbr1-only; strong random credential; no public exposure.
- Secrets via environment files/secret stores **outside** git; images built minimal (non-root `USER`).
- Keep applications patched; pin base images.

**Lab**
- OPNsense default-deny; restricted egress; kill-switch ready.
- Lab never routes to vmbr0 home LAN or vmbr1 prod.
- Snapshot lab targets before each attack session for fast revert.

---

## 8. Backup & Recovery (baseline)

Per decision, full offsite backup is deferred. Minimum viable baseline:

1. **ZFS snapshots** on `rpool` (daily, short retention) for rollback/accidental-change recovery.
2. **Nightly job** on prod: `pg_dump` → tarball with `/etc/pve`, compose files, and Gitea repos → `rsync`/`scp` to the laptop (off-box).
3. Lab VMs: no backup (ephemeral by design); templates are the restore point.

**Deferred:** rotating external-disk backups, tested restore playbook, database PITR (`wal-g`/`pgBackRest`).

---

## 9. Phased Implementation Plan

1. **Prep** — download ISOs (Proxmox 8.x, Debian cloud-image/template, Kali, Metasploitable, OPNsense, Ubuntu 24.04 server); verify BIOS VT-x/VT-d; SMART-check SSD; static-lease the ProDesk on the router.
2. **Proxmox install** — ZFS `rpool` (zstd), ARC 2 GB, KSM, host hardening, create vmbr0/1/2 + host firewall rules.
3. **PROD zone** — `cloudflared` LXC + tunnel; Caddy LXC (LAN + prod NICs, internal CA); PostgreSQL LXC; app Docker LXC; Gitea + `registry:2`. Verify public URL over the tunnel.
4. **Laptop dev env** — rootless Podman; opencode dev container with repo + podman.sock + 4 MCPs + chromium sidecar; dev Postgres. Prove the inner loop (edit → build → test).
5. **Promotion path** — push an image to the private registry from the laptop; pull + run in prod; verify end-to-end. (Closes the whole prod loop.)
6. **LAB zone** — OPNsense VM (+ Suricata); Kali; DVWA + vulnerable containers; Wazuh AIO VM; enroll agents. Verify isolation (lab cannot reach home LAN or prod).
7. **Harden + document** — full §7 pass; implement §8 baseline backup; write runbook (power, port map, credential locations, restore).

---

## 10. Runtime Operations Notes

- **Port map (mgmt LAN only):** Proxmox `:8006`, SSH `:22`, Caddy LAN ingress `:443` (git/registry). Nothing else on vmbr0 from the ProDesk.
- **Credentials:** one admin set for Proxmox, scoped robot tokens for registry push, random DB password; all in a password manager, none in git.
- **Lab lifecycle:** create from template → snapshot → attack → revert/destroy. Wazuh can be rebuilt from a base template if its indexer state grows too large.

---

## 11. Open / Future Extensions

- **Second drive** for VM/LAB storage when 256 GB squeezes.
- **Full offsite backup** (VZDump → NAS/external) with a tested restore runbook.
- **Gitea Actions CI** to replace the manual push + deploy promotion.
- **Dedicated MONITOR zone** if prod security monitoring is later desired (separate from lab Wazuh).
- **Physical lab uplink** via USB3-GigE NIC + optionally a managed switch + VLANs, if a physical device ever needs to join the lab.
