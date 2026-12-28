# Laptop Dev Environment Implementation Plan

- **Status:** Implemented (updated 2026-12-26 to match the current implemented devbox)
- **Design spec:** `docs/superpowers/specs/2026-12-20-laptop-devenv-design.md` (historical; final deviations captured in this plan)
- **Test environment plan:** `docs/superpowers/plans/2026-12-28-multi-project-testbed.md` — laptop multi-project app host (separate from devbox)
- **Operator docs:** `devbox/README.md`, `docs/runbook.md` Phase 7

> **For future agents:** this plan reflects the final shipped devbox architecture,
> not the earlier draft (native Postgres, chromium sidecar, host skill mounts,
> runtime `npx` MCPs). Working source of truth is the repo files under `devbox/`
> plus `setup-laptop.sh`; update AGENTS.md/README when behavior changes.

**Goal:** Self-contained containerized-opencode development environment on the
Fedora laptop: rootless podman + `app-postgres` sidecar on shared `labpc-net`,
baked plugins/skills/MCPs, host path-mapping wrapper, env-var auth, persistent
sessions/DB/cache.

**Architecture:** Two containers via rootless `podman-compose`:
`devbox-agent` (UBI9 + Node 24 + opencode + baked MCP packages/skills/plugins;
runs as invoking uid/gid via `userns_mode: keep-id`) and `app-postgres`
(`postgres:16`, shared with testbox). No chromium container —
`chrome-devtools-mcp` self-launches headless Chrome-for-Testing. Config lives
at `devbox/opencode.json` and is copied into the agent's config volume.

**Tech Stack:** rootless podman + podman-compose, Fedora, UBI9, Node 24,
`postgres:16`, opencode, superpowers plugin, pinned stdio MCP packages.

## Global Constraints

- Rootless podman only — no root daemon, no `docker` group, no host `docker.sock`.
- Host SELinux stays **enforcing**; non-agent containers keep default
  confinement and bind mounts use `:Z` where applicable. Exception:
  `devbox-agent` uses `security_opt: label=disable` to reach host rootless
  podman socket (`container_t` → `user_tmp_t` denial); socket mount has no `:Z`;
  tradeoff recorded in AGENTS.md. No global permissive mode.
- Secrets live only in gitignored `devbox/.env`; committed templates only.
- Never put `opencode.json` or `.opencode/` at repo root — it leaks into the
  Windows host opencode config. Config stays at `devbox/opencode.json` and is
  copied into the container by `setup-laptop.sh`.
- Shared network name is `labpc-net`; Postgres container/DNS is `app-postgres`
  (renamed from legacy `devbox-postgres`; migration removes legacy container
  and preserves `pgdata`).
- MCPs are stdio, baked under `/opt/opencode/node_modules`; no runtime `npx`.
- Git is native to opencode — no git MCP; archived
  `@modelcontextprotocol/server-postgres` / `server-git` never reintroduced.
- Durable reusable tools must be baked into `devbox/Containerfile`; project
  deps install into project dirs (`/workspace`, `/projects/<project>`).
- Scripts are authored on Windows but executed on the Fedora host.

---

## Final File Structure

```
devbox/
├── Containerfile                UBI9 + Node 24 + podman-remote + opencode + baked MCPs/plugins/skills
├── compose.yaml                 devbox-agent + app-postgres + devbox-registry on shared labpc-net
├── opencode.json                model + plugins + skills + stdio MCPs
├── opencode-host.sh             host wrapper -> ~/.local/bin/opencode
├── .env.example                 PG creds + PROJECTS_DIR + provider keys + registry
├── .gitignore                   ignores .env
├── plugins/
│   ├── caveman.js               local plugin
│   ├── caveman-config.cjs       sibling config required by caveman
│   └── graphify.js              standalone local plugin
├── skills/                      baked curated skills (engineering, ponytail, ui)
└── README.md                    fresh-run, verify, wrapper, rebuild, troubleshooting
setup-laptop.sh                  one-shot idempotent laptop bootstrap
```

`testbox/` and `setup-testbox.sh` are covered separately by
`docs/superpowers/plans/2026-12-28-multi-project-testbed.md`.

---

### Task 1: `setup-laptop.sh` — laptop bootstrap

**Files:** `setup-laptop.sh`

**Interfaces:** consumes `devbox/.env`; produces `devbox:latest` image, running
`devbox-agent` + `app-postgres`, copied container config, and host wrapper.

- [x] Load `devbox/.env`; default `PG_USER=admin`, `PG_PASSWORD=devpass`,
  `PG_DB=app_dev`, `PROJECTS_DIR=$HOME/Projects`, `XDG_RUNTIME_DIR`, keep-id
  UID/GID, provider keys.
- [x] Validate rootless `podman info`; enable rootless API socket
  (`systemctl --user enable --now podman.socket` + assert
  `$XDG_RUNTIME_DIR/podman/podman.sock` exists); add subuid/subgid if missing;
  install `podman-compose` when absent; note host SELinux enforcing + agent
  `label=disable` exception.
- [x] Build image:
  `podman build -t devbox:latest -f devbox/Containerfile devbox/`.
- [x] Remove legacy/old containers so config changes apply while preserving
  named volumes (`pgdata`, `opencodedata`, `opencodeconfig`, `opencodecache`):
  remove `devbox-postgres` (legacy) and `devbox-agent`, then
  `podman-compose -f devbox/compose.yaml up -d`.
- [x] Install config into container:
  `podman cp devbox/opencode.json devbox-agent:/home/devbox/.config/opencode/opencode.json`.
- [x] Install host wrapper symlink: `~/.local/bin/opencode` →
  `devbox/opencode-host.sh`; warn if `~/.local/bin` not on PATH.
- [x] Print entry/verify hints; syntax gate: `bash -n setup-laptop.sh`.

### Task 2: `devbox/Containerfile` — agent image

**Files:** `devbox/Containerfile`

**Interfaces:** produces `devbox:latest` with baked tooling/plugins/MCPs/skills.

- [x] Base `registry.access.redhat.com/ubi9/ubi:latest` (quay anonymous pull of
  RedHat UBI is gated).
- [x] Install git, curl-minimal, ca-certificates, tar, gzip, gcc, make,
  python3, `podman-remote` (agent build/push via host podman socket); add
  NodeSource Node 24, install `nodejs`.
- [x] `npm install -g opencode-ai`.
- [x] Pre-create fixed `HOME=/home/devbox` dirs (`.config/opencode`,
  `.local/share/opencode`, `.local/state`, `.cache`) owned by uid/gid 1000 so
  keep-id volumes work.
- [x] Bake pinned packages under `/opt/opencode`:
  `superpowers@git+https://github.com/obra/superpowers.git#v7.1.0`,
  `postgres-mcp@1.0.4`, `@modelcontextprotocol/server-filesystem@2.5.0`,
  `chrome-devtools-mcp@1.17.0`.
- [x] Copy `plugins/` and `skills/` into `/opt/opencode/{plugins,skills}`;
  `WORKDIR /workspace`; `CMD ["sleep", "infinity"]`.

### Task 3: `devbox/plugins/`, `.env.example`, `.gitignore`

**Files:** `devbox/plugins/{caveman.js,caveman-config.cjs,graphify.js}`,
`devbox/.env.example`, `devbox/.gitignore`

- [x] `.gitignore` ignores `.env`.
- [x] `.env.example` documents `PG_USER`, `PG_PASSWORD`, `PG_DB`,
  `PROJECTS_DIR`, `OPENROUTER_API_KEY`, `MOONSHOT_API_KEY`, `REGISTRY_HOST`,
  `REGISTRY_PUSH_TOKEN`.
- [x] Plugins: `caveman.js` (needs sibling `caveman-config.cjs`) and
  `graphify.js`; copied unchanged into image.

### Task 4: `devbox/compose.yaml` — agent + shared Postgres

**Files:** `devbox/compose.yaml`

- [x] Service `agent` (`container_name: devbox-agent`, `hostname: agent`) uses
  image `devbox:latest`, `user`/`userns_mode: "keep-id"`,
  `working_dir: /workspace`, `HOME=/home/devbox`.
- [x] Env `DATABASE_URL=postgresql://${PG_USER}:${PG_PASSWORD}@app-postgres:5432/${PG_DB}`;
  provider keys passed through from `devbox/.env`.
- [x] Volumes: repo → `/workspace:Z`; `${PROJECTS_DIR}` → `/projects:Z`;
  rootless podman socket rw → `/run/podman/podman.sock` (no `:Z`); named volumes
  for opencode data/config/cache.
- [x] Agent env `CONTAINER_HOST=unix:///run/podman/podman.sock`,
  `LOCAL_REGISTRY=localhost:${REGISTRY_PORT:-5000}`.
- [x] Service `registry`: `docker.io/library/registry:2`, container
  `devbox-registry`, hostname `registry`, network `labpc-net`, loopback port
  `127.0.0.1:${REGISTRY_PORT:-5000}:5000`, volume `registrydata`.
- [x] Service `app-postgres`: `docker.io/library/postgres:16`,
  `container_name: app-postgres`, `hostname: app-postgres`, volume
  `pgdata:/var/lib/postgresql/data`, env from `PG_*`, `pg_isready` healthcheck.
- [x] Both services attached to explicit top-level network
  `labpc-net` (`name: labpc-net`) so testbox can join externally.
- [x] `depends_on: app-postgres`; `sleep infinity` TTY/stdin.

### Task 5: `devbox/opencode.json` — plugins, skills, MCPs, model

**Files:** `devbox/opencode.json`

- [x] Model `openrouter/deepseek/deepseek-v4-pro`.
- [x] `plugins` (plural): `/opt/opencode/plugins/caveman.js`,
  `/opt/opencode/plugins/graphify.js`,
  `/opt/opencode/node_modules/superpowers`.
- [x] `skills`: `/opt/opencode/skills/{engineering,ponytail,ui}` plus
  `/opt/opencode/node_modules/superpowers/skills`.
- [x] MCP `mcp.servers`:
  - `filesystem`: `node /opt/opencode/node_modules/@modelcontextprotocol/server-filesystem/dist/index.js /workspace /projects`
  - `postgres`: `node /opt/opencode/node_modules/postgres-mcp/dist/index.js`
    with `DB_MAIN_URL: "{env:DATABASE_URL}"` (package has no bin shebang)
  - `chrome-devtools`: baked entry script `--no-usage-statistics --headless`
    with `CHROME_DEVTOOLS_MCP_NO_UPDATE_CHECKS=1`.
- [x] JSON validation via `python3 -m json.tool` / `ConvertFrom-Json`.

### Task 6: `devbox/opencode-host.sh` — host wrapper

**Files:** `devbox/opencode-host.sh` (symlinked to `~/.local/bin/opencode`)

- [x] Resolve symlink to repo; refuse if not symlinked from labpc repo.
- [x] Read `PROJECTS_DIR` from env or `devbox/.env` (default `~/Projects`).
- [x] Map cwd: `PROJECTS_DIR` → `/projects`, `PROJECTS_DIR/<rel>` →
  `/projects/<rel>`; repo → `/workspace`, repo subdir → `/workspace/<rel>`;
  reject other cwd.
- [x] Auto-start stopped `app-postgres` and `devbox-agent`; require
  `devbox-agent` exists.
- [x] `exec podman exec` with TTY/i-o flags into `devbox-agent` running
  `opencode "$@"` at mapped cwd.

### Task 7: `devbox/README.md` + operator docs

**Files:** `devbox/README.md`, `docs/runbook.md`, `AGENTS.md`

- [x] Document clone/env/keys/pre-flight/setup, host wrapper usage/mappings,
  verify commands, rebuild/reset, auth, sessions/data, runtime installs,
  services, MCPs, promotion, baked skills, troubleshooting.
- [x] Update runbook Phase 7 (devbox) + Phase 7b (testbox), known risks table.
- [x] Keep AGENTS.md current state (architecture, sessions, runtime installs,
  testbox, migration notes).

### Task 8: Final verification (Fedora laptop)

- [x] `bash -n setup-laptop.sh` (and `setup-testbox.sh`).
- [x] `podman ps` shows `devbox-agent` + `app-postgres` Up.
- [x] `podman exec devbox-agent opencode --version`.
- [x] `podman exec devbox-agent sh -c 'getent hosts app-postgres'`.
- [x] `podman exec app-postgres psql -U admin -d app_dev -c 'select 1'`.
- [x] `curl -fsS http://127.0.0.1:5000/v2/` and
  `podman exec devbox-agent podman-remote info` succeed (setup also enables
  `podman.socket` + smoke-tests this); agent builds/pushes
  `$LOCAL_REGISTRY/<app>:<tag>` (guide: `docs/app-build-deploy-guide.md`).
- [x] postgres-mcp smoke: `DB_MAIN_URL="$DATABASE_URL" timeout 5 node /opt/opencode/node_modules/postgres-mcp/dist/index.js`
  (expect connection established; timeout 124 expected).
- [x] Config copied: `podman exec devbox-agent head -5 /home/devbox/.config/opencode/opencode.json`.
- [x] Baked skills + MCP packages present under `/opt/opencode`.
- [x] Full smoke: `cd /workspace && timeout 60 opencode run --print-logs "reply OK"`.
- [x] Host wrapper: `test -L ~/.local/bin/opencode` and
  `cd ~/Projects/demo && opencode --version`.

---

## Known / Deferred

- Toolchain deferred by user: pip/venv, Bun, Rust, Go, Java, etc. (`devbox/README.md`
  runtime-install table is authoritative; durable tools need image rebuild).
- Deferred: testbox CA/TLS/auth/registry, production deploy, CI.
- Legacy `devbox-postgres` container is removed once by `setup-laptop.sh`;
  named `pgdata` volume is preserved so `app_dev` survives.
