# Devbox — Laptop Dev Environment

Containerized opencode + MCPs + podman + Postgres sidecar. Run the `admin`-user
laptop's dev loop here; promote finished images to the ProDesk registry later.

## Setup (one time)

```bash
cp devbox/.env.example devbox/.env   # set PG password + (optional) provider keys
bash setup-laptop.sh
```

## Enter the agent

```bash
podman exec -it devbox-agent bash
cd /workspace
opencode
```

## Authentication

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

## First-run smoke test

```bash
# 1. both containers up
podman ps --format '{{.Names}}  {{.Status}}'
#    expect: devbox-agent, devbox-postgres  (Up ...)

# 2. postgres reachable from the agent
podman exec devbox-agent sh -c 'getent hosts postgres'
#    expect: an IP for "postgres" (confirms service-name DNS)

# 3. postgres accepts connections
podman exec devbox-postgres psql -U "$PG_USER" -d "$PG_DB" -c 'select 1'

# 4. agent env has the right DATABASE_URL
podman exec devbox-agent sh -c 'echo "$DATABASE_URL"'
#    expect: postgresql://...@postgres:5432/app_dev

# 5. skills + superpowers loaded
podman exec devbox-agent sh -c 'cd /workspace && opencode run --print-logs "list available skills" 2>&1 | grep -iE "superpowers|brainstorming|spec-driven"'

# 6. chrome-devtools MCP launches its own browser (first run downloads Chrome-for-Testing)
podman exec devbox-agent sh -c 'cd /workspace && opencode run --print-logs "use chrome-devtools to navigate to example.com and report the title" 2>&1 | tail -30'
```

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