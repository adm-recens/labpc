# AGENTS.md — Project Context & Working Rules

> Loaded automatically at the start of every session in this repo. Read this
> first before doing anything. It replaces context that would otherwise be lost
> between sessions.

## Working principles (non-negotiable)

- **No hallucinated building.** Think carefully before writing/configuring
  anything. Verify facts against authoritative sources (docs, live registry,
  JSON schema) before acting. A wrong config is worse than a slow config.
- **Perfect solution over speed.** Don't rush. Plan → verify → execute. Ask when
  ambiguous rather than guessing.
- **Plan mode is read-only.** When in plan mode, investigate + present a plan;
  take no writes until the user approves and (if needed) exits plan mode.
- **Two scopes must never leak into each other:** the Windows workstation host
  opencode, and the containerized devbox opencode. See the `.opencode/` lesson
  below.

## What this repo is

`labpc` — a secure homelab project (GitHub: `https://github.com/adm-recens/labpc`).

Three sub-projects:

1. **HP ProDesk 600 G2 SFF server** (i5/16GB/256GB) → Proxmox VE host running
   two isolated zones (PROD web app + Postgres; LAB red/blue security practice).
2. **Fedora laptop** (12GB, `admin` user) → dev/build workstation + containerized
   opencode (`devbox`) + LAN-exposed app testing mimic (`testbox`) + local
   loopback container registry.
3. **DNS monitoring practice** — deferred (documented as a future extension).

## Repo layout (source of truth)

```
AGENTS.md                        ← this file
docs/
  runbook.md                     ← ordered ops; Phase 7 = laptop devbox, Phase 7b = testbox
  app-build-deploy-guide.md      ← dev → local registry → testbox → future prod mental map
  operations/data-migration.md   ← laptop→laptop backup/restore runbook (DB + uploads)
  operations/git-push-setup.md   ← new-laptop SSH/token push + key setup
  superpowers/specs/             ← design docs (homelab + laptop-devenv + testbox)
  superpowers/plans/             ← implementation plans (devbox 2026-12-20, testbox 2026-12-26)
devbox/                          ← the containerized opencode dev env (LAPTOP)
  Containerfile                  ← UBI9 image: Node24 + podman-remote + opencode + plugins + baked MCPs/skills
  compose.yaml                   ← agent + app-postgres:16 + registry:2 on shared labpc-net
  opencode.json                  ← THE opencode config (plugins/skills/mcp)
  opencode-host.sh               ← host wrapper installed as ~/.local/bin/opencode
  bin/app-push                   ← agent helper: per-app build+push+GC hygiene
  .env.example                   ← template; copy → .env (gitignored)
  plugins/{caveman.js,caveman-config.cjs,graphify.js}
  skills/                        ← baked curated skills (engineering, ponytail, ui) + licenses
  README.md                      ← fresh-run + verify + host projects + rebuild + troubleshooting
testbox/                         ← laptop multi-project app host (LAPTOP, LAN-exposed)
  compose.yaml                   ← one testbox-<app> service per project; shared labpc-net
  Containerfile                  ← Node24 Alpine smoke app image (built by setup)
  app/{package.json,server.js}   ← smoke GET / + DB-backed GET /health
  .env.example                   ← TESTBOX_PROJECTS + per-project vars (copy → .env)
  apps/.env.example              ← per-app runtime env (copy → apps/<app>.env, gitignored)
  README.md                      ← multi-project run/verify/add/rollback/security/GC
scripts/                         ← ProDesk build scripts (00–04, 10, 20)
gc.sh                            ← infra GC (image prune, registry tag retention + GC)
setup-laptop.sh                  ← one-shot laptop devbox bootstrap
setup-testbox.sh                 ← one-shot multi-project testbed bootstrap
export-testbox-backup.sh         ← encrypt DB+uploads bundle for off-machine backup
  docs/operations/data-migration.md ← laptop→laptop data migration runbook
.gitattributes                   ← LF enforcement for .sh/.cjs/Containerfile
```

## CRITICAL lesson (the `.opencode/` incident)

**Do NOT put an `opencode.json` (or `.opencode/` dir) at the repo root.**

- This directory is opened by the Windows workstation's opencode too.
- A repo-root `.opencode/opencode.json` gets merged into the HOST opencode's
  config, which points at container-only paths (`/opt/opencode/...`) and a
  mismatched model → **breaks the host session entirely**.
- The devbox config MUST stay at `devbox/opencode.json`, and `setup-laptop.sh`
  copies it into the container (`/home/devbox/.config/opencode/opencode.json`,
  the `opencodeconfig` volume). Container-only. Host never sees it.

## Security decisions

- **`devbox-agent` runs with `security_opt: label=disable` (2026-12-26).**
  Host SELinux stays **Enforcing**; `app-postgres`, `devbox-registry`,
  `testbox-<app>` keep default confinement. Reason: agent needs to reach the host
  rootless podman socket (`$XDG_RUNTIME_DIR/podman/podman.sock`, `user_tmp_t`)
  via `container_t`; SELinux denies `connectto`, and mounting with `:Z` does not
  fix cross-domain access. Socket is mounted **without `:Z`** so the host socket
  is not relabeled; `setup-laptop.sh` runs
  `systemctl --user enable --now podman.socket` and smoke-tests
  `podman exec devbox-agent podman-remote info`.
  **Tradeoff:** the agent already holds a writable host rootless podman socket,
  so the effective trust boundary is the host user's rootless podman (no root
  daemon). `label=disable` does not expand that practical authority; it prevents
  SELinux from blocking the socket. Compromise of the agent ≈ compromise of the
  host `admin` user's rootless podman/container storage.

## Devbox (containerized opencode) — current state

Architecture (all decisions locked):
- **Rootless podman** + `podman-compose` (3 containers: `devbox-agent`,
  `app-postgres`, `devbox-registry`). No chromium container —
  chrome-devtools MCP self-launches Chrome-for-Testing. `app-postgres` was
  renamed from `devbox-postgres`; `setup-laptop.sh` removes the legacy container
  once (pgdata preserved).
- **Networking = shared podman network `labpc-net` + service-name**, not
  127.0.0.1. Agent reaches Postgres at `app-postgres:5432` via `DATABASE_URL`;
  testbox joins `labpc-net` as an external network. Local registry
  `devbox-registry` (`registry:2`) publishes only `127.0.0.1:${REGISTRY_PORT:-5000}`.
- **App image workflow:** agent has `podman-remote` + writable host rootless
  podman socket (`CONTAINER_HOST=unix:///run/podman/podman.sock`, socket mounted
  without `:Z`, agent `security_opt: label=disable`), builds/pushes
  `localhost:5000/<app>:<tag>` to the local registry (agent helper `app-push`
  builds, pushes, and keeps last-3 tags); host `setup-testbox.sh`
  pulls that ref and recreates `testbox-<app>`. Guide:
  `docs/app-build-deploy-guide.md`. CI runner/pipeline deferred (contract maps to
  future Gitea Actions; local registry is HTTP/loopback, prod uses TLS+token).
- **Agent runs as invoking uid/gid via `userns_mode: "keep-id"`**
  (`DEVBOX_UID`/`DEVBOX_GID`, default `$(id -u)`), `HOME=/home/devbox`.
  Persistent volumes: `pgdata`, `registrydata`, `opencodedata`,
  `opencodeconfig`, `opencodecache`.
  Host bind mounts: labpc repo → `/workspace`; `${PROJECTS_DIR}` (default
  `~/Projects`) → `/projects`.
- **Host wrapper** = `devbox/opencode-host.sh` symlinked to `~/.local/bin/opencode`
  by `setup-laptop.sh`. Maps host cwd under `PROJECTS_DIR` → `/projects/<rel>`
  and labpc repo → `/workspace/<rel>`, auto-starts stopped containers, then
  `podman exec` runs opencode in the agent (`opencode`, `opencode run ...`).
- **Auth** = env-var provider keys (`OPENROUTER_API_KEY`/`MOONSHOT_API_KEY`/
  `GEMINI_API_KEY`) in gitignored `devbox/.env`; compose forwards all three and
  opencode reads them automatically from env.
  Model = `openrouter/deepseek/deepseek-v4-pro`.
- **Skills** = baked into image under `/opt/opencode/skills/{engineering,
  ponytail,ui}` from vendored `devbox/skills/` (see `ATTRIBUTION.md`), plus
  superpowers skills auto-registered by its plugin (npm package pinned
  `v7.1.0`). No host skill mounts, no `sync-skills.sh`. `opencode.json` lists
  the baked roots for automatic discovery; project-local `.opencode/skills/`
  also works.
- **MCPs (stdio, maintained packages, baked into image):**
  `@modelcontextprotocol/server-filesystem@2.5.0` (Node24; roots `/workspace`
  + `/projects`), `postgres-mcp@1.0.4` (llm-graph; launched with `node` because
  its bin lacks shebang, env `DB_MAIN_URL` mapped from `DATABASE_URL`),
  `chrome-devtools-mcp@1.17.0` (`--headless --no-usage-statistics`, update
  checks disabled, cache/persistent Chrome profile in `opencodecache`). No
  runtime `npx`; git is NATIVE — no git MCP.
- **Sessions/data:** sessions/messages/logs live in `opencodedata` volume
  (`/home/devbox/.local/share/opencode/opencode.db`), keyed by container project
  path `/projects/<rel>`. New project under `PROJECTS_DIR` is auto-visible as
  `/projects/<project>` with its own history (no setup rerun). Stable project
  path required; volume deletion wipes sessions/auth/DB/cache. `opencodeconfig`
  = config, `opencodecache` = Chrome/Puppeteer cache, `pgdata` = shared
  Postgres container `app-postgres` (`app_dev` dev DB; projects may create
  their own DBs; testbox uses `app_test`), `registrydata` = local registry
  image storage. Project files stay on host dirs (`/workspace`, `/projects`).
- **Runtime installs:** agent is uid 1000 `keep-id`, no sudo. `npm install` and
  git clones in project dirs persist on host (`/projects/<project>/node_modules`
  etc.); `npx`/`~/.npm`/`~/.local/bin`/global npm/dnf/system installs are
  ephemeral container rootfs or unavailable (pip/venv/Bun/Rust/Go/Java not
  baked). Durable reusable tools must be baked into Containerfile + rebuilt.
- **Archived packages AVOIDED:** `@modelcontextprotocol/server-postgres` +
  `server-git` are deprecated/archived — do not reintroduce.

### Laptop setup sequence (from `devbox/README.md`, Phase 7)

1. `git clone https://github.com/adm-recens/labpc.git && cd labpc`
2. `cp devbox/.env.example devbox/.env` (set `PG_PASSWORD`; optionally paste keys
   and `PROJECTS_DIR`, default `~/Projects`)
3. pre-flight (`dnf install git curl`, `sudo -v`, `getenforce`=Enforcing,
   `free -h`/`df -h`)
4. `bash setup-laptop.sh` (enables user `podman.socket`; builds image + starts
   agent/app-postgres/registry; copies config; installs `~/.local/bin/opencode`
   wrapper; smoke-tests `podman-remote info`)
5. verify (see README) — `opencode --version`, key-set, postgres smoke, baked
   skills/MCPs, `opencode run --print-logs "reply OK"`, host
   `cd ~/Projects/<project> && opencode`; local registry
   `curl http://127.0.0.1:5000/v2/`, `systemctl --user status podman.socket`,
   and `podman exec devbox-agent podman-remote info`.
6. testbox (optional, app testing): `cp testbox/.env.example testbox/.env` (set
   `TESTBOX_PROJECTS` + per-project vars), then `bash setup-testbox.sh`;
   LAN URL `http://<laptop-lan-ip>:<host-port><health>` (e.g. farmerapp
   `:8080/healthz`, smoke `:8081/health`). Each project is one `testbox-<app>`
   container with its own DB/role. Local registry verify:
   `curl http://127.0.0.1:5000/v2/`; agent build/push
   `podman-remote build/push "$LOCAL_REGISTRY/<app>:<tag>"`; host deploy sets
   `<NAME>_IMAGE=localhost:5000/<app>:<tag>` in `testbox/.env`
   (see `docs/app-build-deploy-guide.md`).
Fresh clone + clean-volume rebuild was validated end to end with keep-id, baked
skills/MCPs, and the host wrapper (old pre-keep-id volumes must be removed once).

### Known first-run risks (from forensics)
1. `opencode` binary may not be on PATH after `npm i -g opencode-ai` → use
   opencode's installer `curl -fsSL https://opencode.ai/install | bash`.
2. ~~`postgres-mcp` may want a flag other than `DATABASE_URL`~~ → **resolved**:
   package reads `DB_MAIN_URL`; config maps it from `DATABASE_URL`, and image
   runs `node /opt/opencode/node_modules/postgres-mcp/dist/index.js` (no npm bin
   shebang). Do not test with `npx -y postgres-mcp --help` (bin broken; no --help).
3. chrome-devtools first browser use downloads Chrome-for-Testing once (needs
   outbound https); cached in `opencodecache` volume.
4. `OPENROUTER_API_KEY` empty in `devbox/.env` → default model fails with
   `ProviderModelNotFoundError`/no OpenRouter models; set key then recreate agent.
5. Rootless UBI pull: use `registry.access.redhat.com/ubi9/ubi:latest` (quay
   anonymous pull of `redhat/ubi9` is gated).
6. Rootless UID mapping: compose uses `userns_mode: "keep-id"` so host files in
   `/workspace` and `/projects` are writable; volumes created with the old
   non-keep-id mapping must be removed once (fresh clones are already clean).
7. Host wrapper requires `~/.local/bin` on PATH; it rejects cwd outside
   `PROJECTS_DIR` and the labpc repo.
8. Fresh laptop has no `~/.local/share/opencode/auth.json` (host opencode never
   ran there): run key extraction on the authenticated workstation (Windows) or
   paste `OPENROUTER_API_KEY` into `devbox/.env`; `auth.json` is unnecessary
   when the env key is set.
9. `PermissionDenied .../opencode/log/opencode.log` (or `opencode models`
   blank/errors) after rebuild → stale pre-keep-id `opencodedata`/config/cache
   volumes; remove old devbox volumes and rerun `setup-laptop.sh` (wipes
   sessions/DB/cache).

## Testbox (laptop multi-project app host) — current state

- **Purpose:** pre-production app testing on the laptop; each project runs in
  its own container, sharing `app-postgres` + `devbox-registry` + `labpc-net`.
  Only `testbox-<app>` containers are LAN-exposed.
- **Compose:** `testbox/compose.yaml` — one service `testbox-<app>` per project
  on external `labpc-net`, published `0.0.0.0:${<APP>_HOST_PORT}` → container
  `${<APP>_PORT}`; env `DATABASE_URL` → per-project DB+role on `app-postgres`.
- **Image source:** `podman-compose` uses the exported `<APP>_IMAGE`; registry
  refs pulled with `--tls-verify=false` (loopback only); host-side
  `<APP>_BUILD_CONTEXT`/`_DOCKERFILE` rebuilds; `testbox-smoke:latest` builds the
  smoke app. Immutable tags; same tag is the promotion artifact.
- **Shared DB, isolated roles:** `app-postgres`; `setup-testbox.sh` creates each
  project's DB + owning least-privilege role idempotently. `farmerapp` retains
  the existing `app_test` DB (no data loss); new projects use `<app>_test`.
  Smoke uses `smoke_test`. Dev `app_dev` untouched.
- **Security:** per-project container/DB/role; only app ports LAN-open; registry
  loopback; DB never published; secrets only in gitignored `testbox/.env` +
  `testbox/apps/<app>.env` (chmod 600); SELinux Enforcing; per-service
  `mem_limit`; default-deny firewall.
- **Bootstrap:** `setup-testbox.sh [--project <name>]` validates devbox
  (`app-postgres` + `labpc-net`) + registry `/v2/`, creates DB/role, resolves
  image, recreates `testbox-<app>`, opens firewalld port, polls health.
- **GC:** per-app on each `app-push` (`devbox/bin/app-push`): keeps last-3 tag
  history, removes older local images + registry tags for that app. Global
  `gc.sh report|images|registry [--apply]` reclaims intermediate build layers
  and registry blobs (keep-set = pinned `<APP>_IMAGE` tags + `GC_KEEP_TAGS`);
  registry tag delete needs `REGISTRY_STORAGE_DELETE_ENABLED=true`.
- **Dev convention (documented only):** devbox hosts no app service; dev apps
  run on-demand, laptop-local only (`127.0.0.1:<dev-port>`), DB `app_dev`; never
  LAN-exposed.
- **Out of scope (now):** Caddy/TLS/Cloudflare, Gitea/registry auth, CI runner,
  systemd, dev-app compose service, PROD app-store (direction only:
  `docs/superpowers/specs/2026-12-28-app-store-design.md`). Test creds
  (`testpass`), smoke app, and local HTTP loopback registry never promote.

## Building a real app — quick start

This harness is project-agnostic: any project under `PROJECTS_DIR`
(`~/Projects/<app>`, mounted as `/projects/<app>` in `devbox-agent`) uses it for
dev runs, registry push, and testbox deploys. Full mental map, iteration,
rollback, migrations, and CI-CD mapping: `docs/app-build-deploy-guide.md`.

1. **Create project on host** under `PROJECTS_DIR` (`~/Projects/<app>`); inside
   `devbox-agent` it is `/projects/<app>` (bind-mounted, persists on host).
   Project needs: `Dockerfile` (+ `.dockerignore`), listens on
   `0.0.0.0:${PORT:-3000}`, reads `DATABASE_URL`, exposes `/health`.
2. **Dev run (laptop-local only):** inside `devbox-agent`,
   ```bash
   cd /projects/<app>
   podman-remote build -t "localhost/<app>:dev" .
   podman-remote run --rm -p 127.0.0.1:3000:3000 --network labpc-net \
     -e DATABASE_URL="$DATABASE_URL" localhost/<app>:dev
   ```
   `$DATABASE_URL` in agent points at `app-postgres:5432/app_dev`. Never
   publish dev apps to LAN. Stop with Ctrl+C.
3. **Build + push test artifact (agent):**
   ```bash
   cd /projects/<app>
   app-push 0.1.0        # APP_NAME=<repo> if the dir name differs (e.g. farmer-erp -> farmerapp)
   ```
   `app-push` builds + pushes `$LOCAL_REGISTRY/<repo>:<tag>` and keeps only the
   last 3 tags (local images + registry tags) for that app. Raw
   `podman-remote build/push` still works but skips that hygiene. Use immutable
   tags (`0.1.0`, git SHA). Host verify:
   `curl -s http://127.0.0.1:5000/v2/_catalog`. Intermediate build layers and
   registry blobs are reclaimed only by the occasional host `bash gc.sh
   images|registry --apply`.
4. **Deploy test (host):** add a `testbox-<app>` compose service + `<APP>_*`
   vars in `testbox/.env` (`<APP>_IMAGE=localhost:5000/<app>:0.1.0`, unique
   `<APP>_HOST_PORT`, `<APP>_DB_*`), put app env in gitignored
   `testbox/apps/<app>.env`, add the name to `TESTBOX_PROJECTS`, then
   `bash setup-testbox.sh --project <app>`; verify
   `curl http://127.0.0.1:<host-port><health>` and LAN.
5. **Iterate:** new tag (`0.2.0`) → push → update `<APP>_IMAGE` → rerun
   `bash setup-testbox.sh --project <app>`. Roll back by setting the old tag.
   Per-project DB persists; migrations are the app's responsibility.
6. **Any stack allowed:** image builds happen on the Fedora host podman via
   `podman-remote`; the app Dockerfile can use any base/runtime. Devbox baked
   local toolchain is Node 24 + Python 3 (no pip/venv); add project deps in the
   project dir or inside the app Dockerfile. Durable agent tools go into
   `devbox/Containerfile` + `bash setup-laptop.sh`.
7. **Promotion later (PROD, not wired):** push the exact tested tag to the
   ProDesk registry (Caddy TLS + token) and pull/run in CT 103; test creds and
   the local loopback HTTP registry never promote.

## Toolchain status

- Image currently has: Node 24 (+npm), Python 3, git, curl, gcc, make,
  `podman-remote` (client to host rootless podman socket).
- **Missing (deferred by user, "work on toolchain later"):** pip/venv, Bun, Rust,
  Go, Java, etc.
- **Rule agreed:** bake global/system tools into the Containerfile (survive
  rebuild); install project deps at runtime into the project dir (`/workspace`
  for labpc, `/projects/<project>` for host projects) — these persist on the
  host. `npx`/`~/.npm`, `~/.local/bin`, global npm, and system installs are
  ephemeral container rootfs or unavailable (uid 1000, no sudo); pip/venv and
  other toolchains are not baked yet. Never rely on `npm i -g`/`dnf install` for
  long-term deps.

## ProDesk server — current state

- Design + runbook done (`docs/runbook.md` Phases 0–6). Scripts in `scripts/`
  (00 manual notes, 01–04 host, 10 prod, 20 lab).
- **Not yet executed** — hardware not on hand. When ready, follow runbook from P0.
- Key seams: ZFS `rpool` (zstd), ARC cap 2GB, `vmbr0/1/2` bridges, firewall
  default-deny, Cloudflare Tunnel (no inbound ports), OPNsense lab gateway,
  Wazuh in LAB, native PG in PROD (vmbr1-only bind).

## Git / commit conventions

- Plenty of commits; each change committed with a conventional-commit message.
- `.env` is gitignored; secrets NEVER committed (only `CHANGE_ME_*` placeholders).
- `.gitattributes` forces LF for `.sh`/`.cjs`/`Containerfile`/`.yaml`/`.json`/`.md`.
- Remote origin: `git@github.com:adm-recens/labpc.git` (SSH), branch `master`.
- New-laptop push/auth setup (SSH keys / HTTPS token): `docs/operations/git-push-setup.md`.
  Pushes run on the host; the devbox-agent container has no key.