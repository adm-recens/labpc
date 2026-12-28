# Runbook — After Hardware Ready & Proxmox Installed

Use this the moment the HP ProDesk has Proxmox VE installed and is reachable at
`https://<MGMT_IP>:8006`. It assumes you completed `scripts/00-manual-notes.md`
(BIOS, ISOs downloaded, static lease set, health checks).

Every phase ends with a **verification gate** — don't skip ahead on a failing gate.

---

## Phase 0 — Confirm prerequisites

**Gate ✅ you can:**
- [ ] Log into PVE web UI at `https://<MGMT_IP>:8006` (root).
- [ ] Confirm ZFS pool `rpool` exists (`zfs list` shows `rpool`, `rpool/data`).
- [ ] Confirm VT-x/VT-d enabled (`grep -E 'vmx|svm' /proc/cpuinfo` shows output).
- [ ] All ISOs from `00-manual-notes.md §B` downloaded (OPNsense, Kali, Ubuntu Server 24.04). Proxmox + Debian template come later.

---

## Phase 1 — Get scripts + config onto the host

```bash
# from your workstation
scp -r scripts/ root@<MGMT_IP>:/root/scripts

# on the host
cd /root/scripts
chmod +x *.sh lib/*.sh
cp config/env.example config/host.env
vi config/host.env      # fill LAN_SUBNET, MGMT_IP, CADDY_LAN_IP, secrets, CT/VM IDs
bash -n *.sh lib/*.sh   # syntax check — should print nothing
```

**Gate ✅** `bash -n` prints no errors, `host.env` has no `CHANGE_ME` left.

---

## Phase 2 — Host baseline (scripts 01 → 04, in order)

```bash
bash 01-host-postinstall.sh   # apt, admin user, sshd key-only, fail2ban, ARC cap, KSM
# → follow its [MANUAL] notes: ssh-copy-id your key, then REBOOT
reboot
```

After reboot — verify ARC cap stuck:
```bash
arc_summary | grep -A1 'Max size'     # should show ~2GB, not 7.xGB
```

Then, reconnected via SSH key:
```bash
bash 02-network-bridges.sh            # vmbr1 (prod) + vmbr2 (lab)
bash 03-datasets.sh                   # rpool/templates + rpool/iso, pvesm storage
bash 04-firewall.sh                   # default-DENY inbound + mgmt allow rules
```

**Gate ✅ after 02–04:**
- [ ] `ip a` shows `vmbr0` (mgmt IP), `vmbr1`, `vmbr2`.
- [ ] Web UI still loads from laptop; SSH works from allowed IP, refused from elsewhere.
- [ ] `pvesm status` lists `local`, `local-zfs`, `iso`, `templates`.

---

## Phase 3 — Prod zone (script 10 + manual in-VM setup)

```bash
bash 10-prod-zone.sh   # creates CT 100 cloudflared, 101 caddy, 102 postgres, 103 app
```

Then do each `[MANUAL]` block printed by the script, in order:

1. **cloudflared (CT 100)** — install, `tunnel login`, create tunnel, config.yml ingress → `10.10.0.2:80`, systemd service, route DNS.
2. **caddy (CT 101)** — install, Caddyfile (public path → `10.10.0.20`; LAN git/registry via internal CA TLS).
3. **postgres (CT 102)** — install, create role/db from `host.env`, bind `listen_addresses='10.10.0.10'`, `pg_hba` allows only `10.10.0.20`.
4. **app/docker (CT 103)** — install docker.io, run `registry:2` on :5000, Gitea, your compose stack.

**Gate ✅ (prod):**
- [ ] Public URL (Cloudflare tunnel) serves the app.
- [ ] `psql` reachable only from CT 103 — **not** from LAN/lab.
- [ ] Laptop `podman login` succeeds against `REGISTRY_HOST`; `podman push` works.

---

## Phase 4 — Laptop dev environment (manual, not yet scripted)

On the Fedora laptop:
1. Enable/use **rootless podman** (`podman info | grep rootless`).
2. Build the **opencode dev container**: repo mounted + `$XDG_RUNTIME_DIR/podman/podman.sock` mounted.
3. Wire MCPs: chrome-devtools (chromium `--remote-debugging-port=9222` sidecar), Postgres, Git, Filesystem.
4. Dev Postgres container + local compose for the inner loop.

**Gate ✅ (dev loop):** opencode edits → build → local test → `podman push` to the host registry → pull + run in CT 103 → verify via public URL.

---

## Phase 5 — Lab zone (script 20 + manual installs)

```bash
bash 20-lab-zone.sh   # creates VM 200 OPNsense, 201 Kali, 202 Wazuh (shells + ISO attach)
```

Do each `[MANUAL]` block:
1. **OPNsense (200)** — install, LAN = vmbr2 `10.20.0.1/24`, optional WAN on vmbr0 for NAT egress, enable Suricata, default-deny, forward logs to Wazuh.
2. **Kali (201)** — install, static `10.20.0.100/24` gw `10.20.0.1`.
3. **Wazuh AIO (202)** — Ubuntu install, `10.20.0.10/24`, Wazuh AIO via `wazuh-install.sh`; enroll agents on modern targets.

**Gate ✅ (lab isolation):**
- [ ] From Kali: cannot ping/reach `vmbr0` mgmt IP, prod subnet `10.10.0.0/24`, or home LAN.
- [ ] Lab internet (if WAN enabled) works via OPNsense NAT only; home LAN cannot initiate into lab.
- [ ] Wazuh dashboard shows agents + OPNsense/Suricata events.

---

## Phase 6 — Hardening + backup baseline + acceptance

Run the **§7 hardening checklist** of the design doc against host/prod/lab.

Backup baseline (from design §8):
```bash
# nightly-ish: pg_dump + configs + repos → laptop
pg_dump -U app app | gzip > app.sql.gz
tar czf pve-config.tgz /etc/pve /etc/network /root/scripts
scp app.sql.gz pve-config.tgz <laptop>
```
- [ ] ZFS snapshot schedule in place (`zfs list -t snapshot`).
- [ ] Nightly dump + config tarball automated (cron).

**Final acceptance checklist:**
- [ ] Public app reachable, TLS valid, no open inbound ports on router (Cloudflare only).
- [ ] Postgres + registry + Gitea never exposed publicly.
- [ ] Lab ↔ prod ↔ LAN are three-way isolated (verified in Phase 5).
- [ ] Lab VMs are ephemeral (snapshot → attack → revert/destroy works).
- [ ] Credentials in password manager; nothing secret in git (`git grep CHANGE_ME` clean).

---

## Quick reference — port/IP map

| Thing | Where | Note |
|-------|-------|------|
| PVE web UI | `MGMT_IP:8006` | LAN only, firewall-restricted |
| SSH (host) | `MGMT_IP:22` | key-only |
| Caddy LAN ingress | `CADDY_LAN_IP:443` | git + registry (internal CA) |
| Registry | CT 103 `:5000` | behind Caddy for TLS; push token auth |
| App | CT 103 → via Caddy/tunnel | public |
| Postgres | CT 102 `10.10.0.10:5432` | vmbr1 only |
| OPNsense | `10.20.0.1` (lab LAN) | lab gateway |
| Wazuh | `10.20.0.10` | lab SIEM + dashboard |
| Kali | `10.20.0.100` | lab attacker |

## Phase 7 — Laptop devbox (separate machine, anytime)

The laptop dev environment is independent of the ProDesk — you can set it up
now or later. Detailed guide: `devbox/README.md`; build/deploy workflow:
`docs/app-build-deploy-guide.md`. Order:

```bash
git clone https://github.com/adm-recens/labpc.git && cd labpc
cp devbox/.env.example devbox/.env   # set PG_PASSWORD; optionally add provider keys/PROJECTS_DIR
vi devbox/.env

# Skills, plugins and MCP packages are baked into the image — no host skill sync.

# pre-flight (from the checklist)
sudo dnf install -y git curl
sudo -v                              # sudo works for `admin`
getenforce                           # expect "Enforcing" (leave it)
free -h && df -h /                   # ~12GB RAM, free disk

bash setup-laptop.sh                 # builds image, starts agent+app-postgres+registry, config + wrapper
curl -fsS http://127.0.0.1:5000/v2/ && echo registry-ok
systemctl --user status podman.socket --no-pager
podman exec devbox-agent podman-remote info
```

> Host usage: `cd ~/Projects/<project> && opencode` (wrapper installed at
> `~/.local/bin/opencode`; maps `PROJECTS_DIR` → `/projects` and labpc repo →
> `/workspace`, running opencode inside `devbox-agent`). No need to enter the
> container manually.

> **Config lives at `devbox/opencode.json`** and `setup-laptop.sh` copies it into
> the agent's `/home/devbox/.config/opencode/` (container-only — the host opencode
> never sees it).

If you want to reuse the provider keys already stored on the laptop's host
openCode (so no re-entry in the container), extract them into `.env`:
```bash
python3 - <<'EOF'
import json, os
a = json.load(open(os.path.expanduser('~/.local/share/opencode/auth.json')))
for prov in ('openrouter', 'moonshotai'):
    if prov in a:
        k = a[prov].get('key') or a[prov].get('apiKey') or a[prov].get('api_key')
        if k:
            print(f"{prov.upper()}_API_KEY={k}")
EOF
# paste the printed lines into devbox/.env (the values never leave your terminal)
```

> **Fresh laptop:** `~/.local/share/opencode/auth.json` usually does not exist
> (host opencode never ran there). Run the extraction snippet on the machine
> where opencode is authenticated (e.g. Windows workstation), or paste
> `OPENROUTER_API_KEY` (and optional `MOONSHOT_API_KEY`/`GEMINI_API_KEY`) from
> the provider dashboard into `devbox/.env`. The laptop does not need
> `auth.json` when `.env` has the key.

smoke tests in `devbox/README.md`, then inside the agent:
```bash
podman exec -it devbox-agent bash
cd /workspace
git config user.name "Your Name"
git config user.email "you@example.com"
# only if you skipped the .env keys:
# opencode auth login
```

> **Sessions & data (see `devbox/README.md`):** sessions live in the
> `opencodedata` volume (`opencode.db`), keyed by container project path
> `/projects/<project>`. New projects under `PROJECTS_DIR` get their own history
> automatically; project files stay on the host. Keep the named volumes across
> rebuilds; deleting them wipes sessions/auth/DB/cache.

### Laptop recovery — known first-run risks

| # | Symptom | Fix |
|---|---------|-----|
| 1 | `opencode` not found after `npm i -g opencode-ai` | The npm bin may not be on PATH. Install opencode's own installer inside the agent: `curl -fsSL https://opencode.ai/install | bash`, or add `$(npm bin -g)` to PATH. Verify: `opencode --version`. |
| 2 | `postgres-mcp` fails / status failed | **Resolved in repo**: package `postgres-mcp@1.0.4` reads `DB_MAIN_URL` (mapped from `DATABASE_URL`) and its npm bin lacks a shebang — image installs it under `/opt/opencode` and `devbox/opencode.json` runs `node /opt/opencode/node_modules/postgres-mcp/dist/index.js`. Verify: `podman exec devbox-agent sh -c 'DB_MAIN_URL="$DATABASE_URL" timeout 5 node /opt/opencode/node_modules/postgres-mcp/dist/index.js'` (expect `Connection to database 'main' established successfully`). |
| 3 | chrome-devtools first run slow/stalls | First browser use downloads Chrome-for-Testing once — needs outbound https, then cached in `opencodecache` volume. Confirm egress: `podman exec devbox-agent curl -I https://example.com`. MCP packages themselves are baked (no npx download). |
| 4 | `cwd not mounted in devbox` | Host wrapper only mounts `PROJECTS_DIR` (default `~/Projects`) and the labpc repo. Move project or set `PROJECTS_DIR` in `devbox/.env`, then re-run `setup-laptop.sh`. |
| 5 | write denied / files owned root in `/workspace` or `/projects` | `userns_mode: "keep-id"` missing, or old non-keep-id volumes; remove old devbox volumes and re-run setup (fresh clone is clean). |
| 6 | `PermissionDenied .../opencode/log/opencode.log` (or `opencode models` blank/errors) | stale pre-keep-id `opencodedata`/config/cache volumes; remove old devbox containers + volumes and re-run `setup-laptop.sh` (wipes sessions/DB/cache; fresh clone clean). |
| 7 | fresh laptop missing `auth.json` / `key-empty` | run key extraction on authenticated machine (Windows) or paste `OPENROUTER_API_KEY` into `devbox/.env`; model/providers need the env key, no `auth.json` required. |
| 8 | `podman.socket` missing/inactive or `podman-remote` connection denied | `systemctl --user enable --now podman.socket`; confirm compose mounts host socket without `:Z` and `devbox-agent` has `security_opt: label=disable` (host SELinux still enforcing; tradeoff in AGENTS.md); rerun `bash setup-laptop.sh`. |

Other laptop fixes:
- `podman-compose` missing → `sudo dnf install podman-compose`.
- subuid/subgid missing → `setup-laptop.sh` adds them; **log out/in**, then re-run.
- Skills/plugins not discovered → they are baked in `/opt/opencode/skills` and `/opt/opencode/node_modules/superpowers`; verify config copied (`podman exec devbox-agent cat /home/devbox/.config/opencode/opencode.json`) and look for `skill path not found` in `opencode run --print-logs`. No host sync needed.
- Devbox Postgres is now `app-postgres` on shared `labpc-net` (was
  `devbox-postgres`); re-run `bash setup-laptop.sh` once to migrate — the
  legacy container is removed and `pgdata` (`app_dev`) is preserved.

---

## Phase 7b — Laptop multi-project testbed (app hosting, optional)

The testbed runs one container per project on the laptop with loose controls so
apps can be exercised from the LAN before promoting to PROD. It reuses the
devbox `app-postgres` container (one DB + least-privilege role per project),
joins `labpc-net`, and pulls app images from loopback `devbox-registry`
(`127.0.0.1:5000`). Only `testbox-<app>` containers are LAN-exposed.
Docs: `testbox/README.md`; workflow: `docs/app-build-deploy-guide.md`.
Requires Phase 7 devbox up first (includes registry).

```bash
# all projects listed in TESTBOX_PROJECTS (default farmerapp + smoke)
cd ~/labpc
cp testbox/.env.example testbox/.env   # set TESTBOX_PROJECTS + <NAME>_* vars
bash setup-testbox.sh

# one project only
bash setup-testbox.sh --project smoke

# real app (registry workflow)
# inside devbox-agent:
#   cd /projects/<app>
#   podman-remote build -t "$LOCAL_REGISTRY/<app>:0.1.0" .
#   podman-remote push "$LOCAL_REGISTRY/<app>:0.1.0"
# on host: add a testbox-<app> compose service + <NAME>_* vars in testbox/.env,
# add the name to TESTBOX_PROJECTS, put app env in testbox/apps/<app>.env,
# then: bash setup-testbox.sh --project <app>
```

**Gate ✅ (testbed):**
- [ ] `curl http://127.0.0.1:8080/healthz` (farmerapp) and
      `http://127.0.0.1:8081/health` (smoke) return 2xx.
- [ ] From another LAN device the same URLs work.
- [ ] From devbox-agent: `curl http://testbox-smoke:3000/health` works.
- [ ] `curl http://127.0.0.1:5000/v2/` responds; `v2/_catalog` lists pushed
      repositories; registry is loopback-only (not LAN).
- [ ] Each project's DB/role works (`podman exec app-postgres psql -U <app>_test
      -d <app>_test -c 'select 1'`); `app_dev` unchanged.
- [ ] Re-running `bash setup-testbox.sh` is idempotent.

> Only `testbox-<app>` containers are LAN-exposed (`0.0.0.0:<host-port>`) plus
> the laptop loopback registry `127.0.0.1:5000`. Devbox serves no app; dev runs
> are on-demand and local-only (`127.0.0.1:<dev-port>`, DB `app_dev`). Testbed
> has no Caddy/TLS/auth; local registry is HTTP/loopback. Test credentials
> (`testpass`) and the local registry never promote; PROD uses a TLS + scoped
> token registry and an app-store front door (direction:
> `docs/superpowers/specs/2026-12-28-app-store-design.md`).

---

## If something breaks

- **Locked out of host**: physical console → `nano /etc/pve/firewall/cluster.fw` (disable) or fix `host.fw`.
- **Bridge mistake**: vmbr0 is untouched by scripts; fix only `interfaces.d/*.br`.
- **CT/VM collision**: change IDs in `host.env`, re-run the zone script (it skips existing IDs).