# Devbox — Laptop Dev Environment

Containerized opencode + MCPs + `podman-remote` + Postgres sidecar + local
registry. Run the `admin`-user laptop's dev loop here; build/push app images to
the local registry for testbox, promote finished images to the ProDesk registry
later. End-to-end workflow:
[`docs/app-build-deploy-guide.md`](../docs/app-build-deploy-guide.md).
Everything the agent needs (opencode config, plugins, MCP packages, curated
skills) is baked into the image or mounted from the labpc repo — no host
`~/.config/opencode` copy/sync required.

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

# 4. edit devbox/.env — set PG_PASSWORD (or leave "devpass" for local dev).
#    Optional: PROJECTS_DIR=/home/admin/Projects (defaults to ~/Projects).

# 5. pre-flight
sudo dnf install -y git curl
sudo -v                       # confirm sudo works for `admin`
getenforce                    # expect "Enforcing" (leave it)
free -h && df -h /            # ~12 GB RAM, free disk

# 6. build + start (installs config + host `opencode` wrapper)
bash setup-laptop.sh
```

> **Where the config lives:** `devbox/opencode.json` (git-tracked).
> `setup-laptop.sh` copies it into the container at
> `/home/devbox/.config/opencode/opencode.json` (persisted in the
> `opencodeconfig` volume). It is deliberately NOT at repo root, so the host's
> opencode never reads it.

> **Fresh-laptop auth note:** a new laptop usually has no
> `~/.local/share/opencode/auth.json` (host opencode never ran there). Run the
> key-extraction snippet on the machine where opencode is authenticated (e.g.
> the Windows workstation), or paste `OPENROUTER_API_KEY` from the provider
> dashboard directly into `devbox/.env`. The laptop does not need `auth.json`
> when `devbox/.env` has the key.

## Run opencode on host projects

`setup-laptop.sh` installs `~/.local/bin/opencode` (symlink to
`devbox/opencode-host.sh`) and mounts `PROJECTS_DIR` (default `~/Projects`) into
the running agent at `/projects`.

```bash
cd ~/Projects/app1
opencode                  # TUI inside devbox-agent with cwd /projects/app1
opencode run "..."        # one-shot; args/TTY forwarded
opencode --version
```

Path mappings:

| Host path | Container path |
|-----------|----------------|
| `$PROJECTS_DIR` | `/projects` |
| `$PROJECTS_DIR/app1` | `/projects/app1` |
| `/home/admin/labpc` (repo) | `/workspace` |
| `/home/admin/labpc/<sub>` | `/workspace/<sub>` |

- Other directories are rejected; move/edit project under `PROJECTS_DIR` or set
  `PROJECTS_DIR` in `devbox/.env` and re-run `bash setup-laptop.sh`.
- Wrapper auto-starts `devbox-registry`/`app-postgres`/`devbox-agent` if stopped.
  If the container was never created, run `bash setup-laptop.sh`.
- `~/.local/bin` must be on `PATH` (else call `~/.local/bin/opencode`).
- Project files stay on the Fedora host at their original path; opencode runs in
  the container. Project dependencies/tooling live with the project (or in the
  image if added to the Containerfile).

Inside the container, edit the labpc repo config as usual:

```bash
podman exec -it devbox-agent bash
cd /workspace
git config user.name "Your Name"     # repo-local git identity persists on host
git config user.email "you@example.com"
opencode
```

## Verify (first run)

```bash
podman ps                                          # devbox-agent + app-postgres + devbox-registry "Up"
podman exec devbox-agent opencode --version         # binary on PATH?
podman exec devbox-agent sh -c 'test -n "$OPENROUTER_API_KEY" && echo key-set || echo key-empty'
podman exec devbox-agent sh -c 'for k in OPENROUTER_API_KEY MOONSHOT_API_KEY GEMINI_API_KEY; do eval "v=\$$k"; printf "%s=%s\n" "$k" "$([ -n "$v" ] && echo set || echo empty)"; done'
podman exec devbox-agent sh -c 'opencode models 2>&1 | grep -i "deepseek/deepseek-v4-pro"'

# local registry + agent podman-remote socket
curl -fsS http://127.0.0.1:5000/v2/ && echo registry-ok
systemctl --user status podman.socket --no-pager
podman exec devbox-agent podman-remote info
podman exec devbox-agent sh -c 'echo "$LOCAL_REGISTRY"'

# postgres-mcp smoke test — expect "Connection to database 'main' established
# successfully". timeout exit 124 is expected (stdio server waits for input).
podman exec devbox-agent sh -c 'DB_MAIN_URL="$DATABASE_URL" timeout 5 node /opt/opencode/node_modules/postgres-mcp/dist/index.js'

podman exec devbox-agent sh -c 'getent hosts app-postgres'   # DNS -> IP
podman exec app-postgres psql -U admin -d app_dev -c 'select 1'
podman exec devbox-agent sh -c 'echo "$DATABASE_URL"'         # app-postgres:5432 form

# config landed in the container
podman exec devbox-agent head -5 /home/devbox/.config/opencode/opencode.json

# baked skills + MCP packages present
podman exec devbox-agent sh -c 'ls /opt/opencode/skills; ls /opt/opencode/node_modules/superpowers/skills | head'
podman exec devbox-agent sh -c 'ls /opt/opencode/node_modules/@modelcontextprotocol/server-filesystem/dist/index.js /opt/opencode/node_modules/chrome-devtools-mcp/out/Default/gen/src/bin/chrome-devtools-mcp.js'

# full config smoke test (model + plugins + skills + MCP startup)
podman exec devbox-agent sh -c 'cd /workspace && timeout 60 opencode run --print-logs "reply OK" 2>&1 | tail -50'

# host wrapper
test -L ~/.local/bin/opencode && readlink -f ~/.local/bin/opencode
cd ~/Projects && mkdir -p demo && cd demo && opencode --version
```

Most likely fresh-run failures:
1. **`opencode` not found** (`npm i -g opencode-ai` bin not on PATH) →
   `podman exec devbox-agent bash -c 'curl -fsSL https://opencode.ai/install | bash'`
2. **chrome-devtools stalls on first browser use** (it downloads
   Chrome-for-Testing once; needs outbound https) →
   `podman exec devbox-agent curl -I https://example.com`; cached in the
   `opencodecache` volume afterwards.
3. **`key-empty`** → set `OPENROUTER_API_KEY` in `devbox/.env` (or run
   `opencode auth login` inside the agent), then re-run `bash setup-laptop.sh`
   (or recreate the agent) so the env is loaded. Default model
   `openrouter/deepseek/deepseek-v4-pro` needs an OpenRouter key.
4. **`cwd not mounted in devbox`** from wrapper → project must live under
   `PROJECTS_DIR` or the labpc repo; adjust `PROJECTS_DIR` in `devbox/.env` and
   re-run setup.

## Rebuild (after changing config/toolchain, or starting over)

```bash
git pull
podman rm -f devbox-agent devbox-registry app-postgres  # or podman-compose down with env exported
bash setup-laptop.sh                           # rebuild image + start + re-copy config
```

Fresh/clean state: also remove the devbox named volumes (`podman volume ls`;
remove `devbox_*`/project volumes). That wipes the dev DB, opencode sessions,
and the browser cache. Pre-keep-id volumes must be removed once because their
ownership differs.

## Authentication

- Config lives at **`devbox/opencode.json`** — NOT repo-root — and
  `setup-laptop.sh` copies it into the agent's `/home/devbox/.config/opencode/`
  (the persistent `opencodeconfig` volume).
- `OPENROUTER_API_KEY` / `MOONSHOT_API_KEY` / `GEMINI_API_KEY` in `devbox/.env`
  are passed into the container env; opencode reads them from the environment
  (no `providers` block needed). Keys survive rebuilds because they come from
  env, not container state.
- Otherwise run `opencode auth login` inside the agent; `auth.json` persists in
  the `opencodedata` named volume.
- The agent runs as your uid/gid via `userns_mode: "keep-id"` (host and
  container UID/GID map 1:1), with fixed `HOME=/home/devbox`. Persistent named
  volumes: `pgdata`, `registrydata`, `opencodedata`, `opencodeconfig`,
  `opencodecache`.

## Sessions & data

- OpenCode sessions/messages/logs live in the `opencodedata` volume
  (`/home/devbox/.local/share/opencode` → `opencode.db`), keyed by the container
  project path (`/projects/<project>`).
- Creating a new host project (e.g. `~/Projects/app2`) is automatically visible
  as `/projects/app2`; no setup rerun needed. It gets its own session history
  while `app1` sessions remain separate. Project files stay on the Fedora host.
- Sessions survive container stop/start/recreate and image rebuilds
  (`bash setup-laptop.sh`) as long as named volumes are kept. Deleting volumes
  (`podman volume rm`, `down -v`, `podman system reset`) wipes sessions, auth
  state, DB, and cache.
- Renaming/moving a project changes its container path (`/projects/app1` →
  `/projects/app2`), so old sessions remain in the DB under the old path; keep
  stable project names/paths to retain session association.
- Other persistent data: `opencodeconfig` = opencode config; `opencodecache` =
  Chrome/Puppeteer cache/profile; `pgdata` = shared Postgres container
  `app-postgres` (`app_dev` dev + `app_test` test DBs); `registrydata` = local
  registry images. The repo bind mount `/workspace` (`~/labpc`) persists on the
  host separately.

## Runtime tool installs

The agent runs as uid 1000 (`keep-id`), no sudo/root.

| Action | Allowed? | Where | Persists? |
|---|---|---|---|
| `npm install` / project deps | Yes | Project dir (`/projects/app1/node_modules`, `/workspace/node_modules`) | Yes — host project dir |
| Git clones / files in project | Yes | Project dirs via bind mounts | Yes |
| `npx` / one-off tools | Yes | `/home/devbox/.npm` (container rootfs) | No — lost on recreate/rebuild |
| Write under `/home/devbox` outside mounted volumes | Yes | Container rootfs | No |
| `pip install` | No by default | pip/venv not baked yet | — |
| `npm i -g`, `dnf`/system packages, other language toolchains (Bun/Rust/Go/Java) | No | root-owned image; uid 1000 cannot install | — |
| Shared Postgres DB/schema changes | Yes | `pgdata` volume (`app_dev`; projects may create `app2_dev` etc.) | Yes |

Durable reusable tools must be added to `devbox/Containerfile` (and image
rebuilt with `bash setup-laptop.sh`). Project-local deps belong in the project
dir; `.gitignore` `node_modules`/`.venv`.

## Services

| Service | Role | Reach from agent |
|---------|------|------------------|
| `devbox-agent` | opencode + MCPs + podman-remote | — |
| `app-postgres` | dev/test DB (postgres:16) | `app-postgres:5432` (service name) |
| `devbox-registry` | local registry:2 (loopback only) | host `127.0.0.1:${REGISTRY_PORT:-5000}`; push/pull via `podman-remote` uses host podman |

`app-postgres`, `devbox-registry`, and `devbox-agent` join the explicit shared
podman network `labpc-net` (testbox joins the same network as an external
network). The Postgres container was previously named `devbox-postgres`;
`setup-laptop.sh` removes that legacy container once and preserves the `pgdata`
volume.

## Build & push app images (local registry)

`devbox-agent` has `podman-remote` and talks to the host rootless podman socket
(`CONTAINER_HOST=unix:///run/podman/podman.sock`); build context is streamed to
the host podman service, and images are stored in host rootless storage.

```bash
# inside devbox-agent
cd /projects/<app>
podman-remote build -t "$LOCAL_REGISTRY/<app>:test" .
podman-remote push "$LOCAL_REGISTRY/<app>:test"

# on Fedora host
curl -s http://127.0.0.1:5000/v2/_catalog
```

Then set `<NAME>_IMAGE=localhost:5000/<app>:<tag>` (and the other `<NAME>_*`
vars, plus add `<name>` to `TESTBOX_PROJECTS`) in `testbox/.env`, then run
`bash setup-testbox.sh --project <name>` on the host to pull + deploy. Full
mental map, version iteration, rollback, migrations, and CI/CD mapping:
[`docs/app-build-deploy-guide.md`](../docs/app-build-deploy-guide.md).

There is **no chromium container**: the chrome-devtools MCP launches its own
Chrome-for-Testing instance (`--headless`) inside the agent on demand.

## MCP servers (all stdio, baked into image)

All packages are installed at build time under `/opt/opencode/node_modules` and
launched via absolute `node` paths — no runtime `npx` downloads.

- **filesystem** — `@modelcontextprotocol/server-filesystem@2.5.0`, allowed
  roots `/workspace` and `/projects` (`node .../dist/index.js`)
- **postgres** — `postgres-mcp@1.0.4` (llm-graph), launched as
  `node /opt/opencode/node_modules/postgres-mcp/dist/index.js`; reads
  `DB_MAIN_URL` mapped from `DATABASE_URL` via `{env:DATABASE_URL}`
- **chrome-devtools** — `chrome-devtools-mcp@1.17.0`, `--headless
  --no-usage-statistics`, update checks disabled; cache in `opencodecache`
- git — **not a separate MCP**; opencode has native git tools

## Promotion (when the ProDesk is live)

```bash
podman build -t "${REGISTRY_HOST}/devbox:latest" -f devbox/Containerfile devbox/
podman login "${REGISTRY_HOST}" --username admin --password "${REGISTRY_PUSH_TOKEN}"
podman push "${REGISTRY_HOST}/devbox:latest"
# on ProDesk CT 103 (app docker host):
#   docker pull ... && docker compose up -d
```

## Skills (baked into image)

Curated skill sets are vendored under `devbox/skills/`, copied to
`/opt/opencode/skills/` in the image, and listed in `devbox/opencode.json`.
No host skill directory, mount, or sync script is needed.

- **Superpowers** — npm package + plugin (`v7.1.0`), auto-registers 15 skills
  (brainstorming, writing-plans, systematic-debugging, TDD, etc.)
- **Engineering** — 18 skills from `addyosmani/agent-skills`
  (planning-and-task-breakdown, spec-driven-development,
  incremental-implementation, test-driven-development,
  debugging-and-error-recovery, code-review-and-quality, code-simplification,
  api-and-interface-design, security-and-hardening, frontend-ui-engineering,
  ci-cd-and-automation, observability-and-instrumentation,
  performance-optimization, documentation-and-adrs, deprecation-and-migration,
  git-workflow-and-versioning, shipping-and-launch, context-engineering)
- **Ponytail** — 6 skills (`ponytail`, `ponytail-audit`, `ponytail-debt`,
  `ponytail-gain`, `ponytail-help`, `ponytail-review`)
- **UI** — `ui-ux-pro-max` (full data + scripts; Python3 is baked) plus curated
  substantive open-design skills (`frontend-design`, `redesign-skill`,
  `impeccable-design-polish`, `stitch-skill`, `minimalist-skill`,
  `brutalist-skill`, `taste-skill`, `design-brief`, `soft-skill`,
  `gpt-tasteskill`, `emilkowalski-motion`, `image-to-code-skill`, `brandkit`)

Use a skill with `@skill-id` (or the `skill` tool). Project-local skills under
`<project>/.opencode/skills/` also work automatically. To add/change baked
skills, edit `devbox/skills/` (keep `ATTRIBUTION.md`/licenses current) and
re-run `bash setup-laptop.sh`.

## Notes & troubleshooting

- Host SELinux stays **enforcing**; non-agent containers keep default
  confinement and bind mounts carry `:Z` labels. **`devbox-agent` runs with
  `security_opt: label=disable`** so it can connect to the host rootless podman
  socket (`container_t` → `user_tmp_t` socket is otherwise denied). The socket
  mount is intentionally without `:Z` (does not relabel the host socket).
  Tradeoff: agent already holds the writable host rootless podman socket, so
  the effective trust boundary is the host user's rootless podman; decision
  recorded in `AGENTS.md`. `setup-laptop.sh` enables
  `systemctl --user enable --now podman.socket` and smoke-tests
  `podman-remote info` from the agent.
- Rootless podman only — no root daemon, no `docker` group.
- First chrome-devtools browser launch downloads Chrome-for-Testing once
  (`opencodecache` volume persists it across rebuilds).
- `scripts/sync-skills.sh` was removed; skills are baked in the image.

**Troubleshooting map**

| Symptom | Cause | Fix |
|---------|-------|-----|
| `podman ps` missing a container | first-run crash | `podman logs <name>` |
| `opencode` not found on Fedora host | `~/.local/bin` not on PATH or setup not run | check `ls -l ~/.local/bin/opencode`; add `~/.local/bin` to PATH; re-run `bash setup-laptop.sh` |
| `cwd not mounted in devbox` | project outside `PROJECTS_DIR` and repo | move project under `PROJECTS_DIR`, or set `PROJECTS_DIR` in `devbox/.env` and rerun setup |
| write denied / files owned root in `/projects` or `/workspace` | userns mapping not `keep-id`, or old pre-keep-id volumes | confirm `userns_mode: "keep-id"` in `devbox/compose.yaml`; remove old devbox volumes and rerun setup |
| `PermissionDenied ... /home/devbox/.local/share/opencode/log/opencode.log` (or `opencode models` blank/errors) | stale pre-keep-id `opencodedata`/`opencodeconfig`/`opencodecache` volume ownership | remove old devbox containers + volumes, rerun `setup-laptop.sh` (wipes sessions/DB/cache; fresh clones are clean) |
| `getent hosts app-postgres` empty | not on same network | confirm both services use `labpc-net` and `DATABASE_URL` host is `app-postgres` |
| postgres `select 1` fails | bad env / not ready | `podman logs app-postgres`; healthcheck retries |
| postgres MCP unavailable | wrong command/env or DB unreachable | confirm `node .../postgres-mcp/dist/index.js` + `DB_MAIN_URL: {env:DATABASE_URL}`; run node smoke test above |
| skills not discovered | baked paths missing / wrong config | check `ls /opt/opencode/skills`; `podman exec devbox-agent head -5 /home/devbox/.config/opencode/opencode.json`; look for `skill path not found` in `opencode run --print-logs` |
| filesystem MCP errors "Node 24+" | node too old | `podman exec devbox-agent node --version` should be v24.x |
| chrome-devtools fails/slow first time | browser download blocked/slow | `podman logs devbox-agent`; confirm outbound https; cache in `opencodecache` |
| mount permission denied | no subuid/subgid | `podman info`; re-run setup (adds ranges) |
| `podman.sock` not found | XDG_RUNTIME_DIR wrong | confirm socket at `$XDG_RUNTIME_DIR/podman/podman.sock` |
| `podman-remote: command not found` | image not rebuilt with podman-remote | rerun `bash setup-laptop.sh` |
| `podman-remote` cannot connect / permission denied | socket unit inactive, socket mounted `:ro`/`:Z`, or missing `container_t` access + `label=disable` | `systemctl --user enable --now podman.socket`; confirm compose socket mount without `:Z` + `security_opt: [label=disable]` + `CONTAINER_HOST=unix:///run/podman/podman.sock`; rerun setup |
| `podman.socket` missing / inactive | rootless socket unit not enabled | `systemctl --user enable --now podman.socket`; verify `$XDG_RUNTIME_DIR/podman/podman.sock`; rerun `bash setup-laptop.sh` |
| push to `localhost:5000` connection refused | `devbox-registry` down | `podman ps`; `bash setup-laptop.sh`; `curl http://127.0.0.1:5000/v2/` |
| `registrydata` lost? | volume removed | named volume persists unless explicitly removed (`podman volume ls`) |
