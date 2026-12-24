# Devbox — Laptop Dev Environment

Containerized opencode + MCPs + podman + Postgres sidecar. Run the `admin`-user
laptop's dev loop here; promote finished images to the ProDesk registry later.

## Fresh-run instructions (first time on the laptop)

```bash
# 1. clone + enter
git clone https://github.com/adm-recens/labpc.git
cd labpc

# 2. create env from template
cp devbox/.env.example devbox/.env

# 3. (recommended) reuse your host provider keys so opencode is pre-authenticated
python3 - <<'EOF'
import json, os
a = json.load(open(os.path.expanduser('~/.local/share/opencode/auth.json')))
for p in ('openrouter','moonshotai'):
    if p in a:
        k = a[p].get('key') or a[p].get('apiKey') or a[p].get('api_key')
        if k: print(f"{p.upper()}_API_KEY={k}")
EOF
#    paste the printed lines into devbox/.env  (values never leave your terminal)

# 4. edit devbox/.env — set PG_PASSWORD (or leave "devpass" for local dev)

# 4b. sync the skill set from your Windows workstation (the laptop starts empty).
#     On the WINDOWS machine (git-bash/WSL), run:
#       bash scripts/sync-skills.sh <laptop-user> <laptop-ip>
#     then on the LAPTOP:
#       mkdir -p ~/.config/opencode && cd ~/.config/opencode
#       tar -xzf /tmp/opencode-skills.*.tar.gz && rm /tmp/opencode-skills.*.tar.gz

# 5. pre-flight
sudo dnf install -y git curl
sudo -v                       # confirm sudo works for `admin`
getenforce                    # expect "Enforcing" (leave it)
free -h && df -h /            # ~12 GB RAM, free disk

# 6. build + start (also installs the opencode config into the container)
bash setup-laptop.sh
```

> **Where the config lives:** `devbox/opencode.json` (git-tracked). `setup-laptop.sh`
> copies it into the container at `/home/devbox/.config/opencode/opencode.json`
> (persisted in the `opencodeconfig` volume). It is deliberately NOT at repo root,
> so your host opencode never reads it.

## Verify (first run — catches the 3 known unknowns)

```bash
podman ps                                          # devbox-agent + devbox-postgres "Up"
podman exec devbox-agent opencode --version         # unknown #1: binary on PATH?
podman exec devbox-agent npx -y postgres-mcp --help # unknown #2: postgres-mcp CLI
podman exec devbox-agent sh -c 'getent hosts postgres'       # DNS -> IP
podman exec devbox-postgres psql -U admin -d app_dev -c 'select 1'
podman exec devbox-agent sh -c 'echo "$DATABASE_URL"'         # postgres:5432 form

# config actually landed in the container (the fix that makes plugins/skills load)
podman exec devbox-agent head -5 /home/devbox/.config/opencode/opencode.json

# skills + plugins + provider now discoverable
podman exec devbox-agent sh -c 'cd /workspace && opencode run --print-logs "list skills" 2>&1 | grep -iE "superpowers|brainstorming|spec-driven|openrouter|error|unauth"'
```

Two most likely fresh-run failures:
1. **`opencode` not found** (`npm i -g opencode-ai` bin not on PATH) →
   `podman exec devbox-agent bash -c 'curl -fsSL https://opencode.ai/install | bash'`
2. **chrome-devtools stalls** (needs outbound https to download Chrome-for-Testing) →
   `podman exec devbox-agent curl -I https://example.com`

## Rebuild (after changing config/toolchain, or starting over)

```bash
git pull                                        # get latest labpc
podman-compose -f devbox/compose.yaml down      # stop + remove containers (keeps volumes)
# or wipe everything including data: podman-compose down -v
bash setup-laptop.sh                            # rebuild image + start + re-copy config
```

## Enter the agent

```bash
podman exec -it devbox-agent bash
git config --global user.name "Your Name"
git config --global user.email "you@you.com"
# only if you skipped the .env keys above:
# opencode auth login
cd /workspace
opencode
```

## Authentication

- Config lives at **`devbox/opencode.json`** — NOT repo-root — and
  `setup-laptop.sh` copies it into the agent's `/home/devbox/.config/opencode/`
  (the persistent `opencodeconfig` volume). This keeps the config out of the
  host opencode's discovery path, so only the in-container opencode reads it.
- If you paste `OPENROUTER_API_KEY` / `MOONSHOT_API_KEY` into `devbox/.env`,
  opencode reads them via `{env:...}` — **no interactive login, and the keys
  survive rebuilds** (they come from env, not the container filesystem).
- Otherwise, run `opencode auth login` once inside the agent; the resulting
  `auth.json` persists in the `opencodedata` named volume.
- The agent runs as your uid (default `$(id -u)`, i.e. `admin` = 1000), with
  a fixed `HOME=/home/devbox`. Session/cache state lives in two named volumes
  (`opencodedata`, `opencodeconfig`), so nothing is lost on `down`/rebuild.

## Services

| Service | Role | Reach from agent |
|---------|------|------------------|
| `devbox-agent` | opencode + MCPs | — |
| `devbox-postgres` | dev DB (postgres:16) | `postgres:5432` (service name) |

There is **no chromium container**: the chrome-devtools MCP launches its own
Chrome-for-Testing instance (`--headless`) inside the agent on demand.

## MCP servers (all stdio)

- **filesystem** — `@modelcontextprotocol/server-filesystem`, scoped to `/workspace` (needs Node 24 — baked into image)
- **postgres** — `postgres-mcp`, uses `DATABASE_URL` env (inherited from agent)
- **chrome-devtools** — `chrome-devtools-mcp@latest`, `--headless --no-usage-statistics`
- git — **not a separate MCP**; opencode has native git tools

## Promotion (when the ProDesk is live)

```bash
podman build -t "${REGISTRY_HOST}/$(basename "$PWD"):latest" .
podman login "${REGISTRY_HOST}" --username admin --password "${REGISTRY_PUSH_TOKEN}"
podman push "${REGISTRY_HOST}/$(basename "$PWD"):latest"
# on ProDesk CT 103 (app docker host):
#   docker pull ... && docker compose up -d
```

## Skills

All host skills are mounted read-only under `/skills/*`. Only the engineering
subset is advertised (see `devbox/opencode.json` `skills` array). Load any other
mounted skill by id with `@skill-id`. Superpowers self-registers via its plugin.

Skill placement is done by `scripts/sync-skills.sh` (source host → laptop);
without that sync, `<$HOME/.config/opencode/skills>` and `vendors/*` on the
laptop are empty and nothing is imported.

## Notes & troubleshooting

- SELinux stays **enforcing**; bind mounts carry `:Z`/`:z` labels.
- Rootless podman only — no root daemon, no `docker` group.
- Browser + Chrome-for-Testing download on first chrome-devtools use (12 GB budget swing factor).

**Troubleshooting map**

| Symptom | Cause | Fix |
|---------|-------|-----|
| `podman ps` missing a container | first-run crash | `podman logs <name>` |
| `getent hosts postgres` empty | not on same network | confirm compose file's `postgres` service name matches `DATABASE_URL` |
| postgres `select 1` fails | bad env / not ready | `podman logs devbox-postgres`; healthcheck retries |
| skills not discovered | plugin not loaded | `podman exec devbox-agent opencode plugin list` |
| filesystem MCP errors "Node 24+" | node too old | `podman exec devbox-agent node --version` should be v24.x |
| chrome-devtools fails | browser download blocked | `podman logs devbox-agent`; ensure outbound https works |
| mount permission denied | no subuid/subgid | `podman info`; re-run setup (adds ranges) |
| `podman.sock` not found | XDG_RUNTIME_DIR wrong | confirm socket at `$XDG_RUNTIME_DIR/podman/podman.sock` |