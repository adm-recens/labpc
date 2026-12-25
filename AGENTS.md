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
   opencode (`devbox`).
3. **DNS monitoring practice** — deferred (documented as a future extension).

## Repo layout (source of truth)

```
AGENTS.md                        ← this file
docs/
  runbook.md                     ← ordered ops; Phase 7 = laptop devbox
  superpowers/specs/             ← design docs (homelab + laptop-devenv)
  superpowers/plans/             ← implementation plans
devbox/                          ← the containerized opencode dev env (LAPTOP)
  Containerfile                  ← UBI9 image: Node24 + opencode + plugins
  compose.yaml                   ← agent + postgres:16 (service-name network)
  opencode.json                  ← THE opencode config (plugins/skills/mcp/providers)
  .env.example                   ← template; copy → .env (gitignored)
  plugins/{caveman.js,caveman-config.cjs,graphify.js}
  README.md                      ← fresh-run + verify + rebuild + troubleshooting
scripts/                         ← ProDesk build scripts (00–04, 10, 20) + sync-skills.sh
setup-laptop.sh                  ← one-shot laptop bootstrap
.gitattributes                   ← LF enforcement for .sh/.cjs/Containerfile
```

## CRITICAL lesson (the `.opencode/` incident)

**Do NOT put an `opencode.json` (or `.opencode/` dir) at the repo root.**

- This directory is opened by the Windows workstation's opencode too.
- A repo-root `.opencode/opencode.json` gets merged into the HOST opencode's
  config, which points at container-only paths (`/opt/opencode/...`, `/skills/...`)
  and a mismatched model → **breaks the host session entirely**.
- The devbox config MUST stay at `devbox/opencode.json`, and `setup-laptop.sh`
  copies it into the container (`/home/devbox/.config/opencode/opencode.json`,
  the `opencodeconfig` volume). Container-only. Host never sees it.

## Devbox (containerized opencode) — current state

Architecture (all decisions locked):
- **Rootless podman** + `podman-compose` (2 containers: `devbox-agent`,
  `devbox-postgres`). No chromium container — chrome-devtools MCP self-launches
  Chrome-for-Testing.
- **Networking = service-name**, not 127.0.0.1. Agent reaches Postgres at
  `postgres:5432` via `DATABASE_URL`.
- **Agent runs as invoking uid/gid** (`DEVBOX_UID`/`DEVBOX_GID`, default
  `$(id -u)`), `HOME=/home/devbox`. Persistent volumes: `pgdata`, `opencodedata`,
  `opencodeconfig`.
- **Auth** = env-var provider keys (`OPENROUTER_API_KEY`/`MOONSHOT_API_KEY`) in
  gitignored `devbox/.env`, wired via `providers.*.options.apiKey` = `{env:...}`.
  Model = `openrouter/deepseek/deepseek-v4-pro`.
- **Skills** = mounted read-only from laptop host `~/.config/opencode/{skills,
  vendors/*/skills}` → `/skills/*`. Only an engineering subset (18 skill dirs) is
  advertised in `devbox/opencode.json` `skills` array (lean token cost). Full set
  loadable by `@skill-id`. Superpowers self-registers via its plugin.
- **MCPs (stdio, maintained packages):** `@modelcontextprotocol/server-filesystem`
  (Node24 required), `postgres-mcp` (llm-graph), `chrome-devtools-mcp@latest`
  (`--headless --no-usage-statistics`). Git is NATIVE — no git MCP.
- **Archived packages AVOIDED:** `@modelcontextprotocol/server-postgres` +
  `server-git` are deprecated/archived — do not reintroduce.

### Laptop setup sequence (from `devbox/README.md`, Phase 7)

1. `git clone https://github.com/adm-recens/labpc.git && cd labpc`
2. `cp devbox/.env.example devbox/.env` (set `PG_PASSWORD`; optionally paste keys)
3. **Sync skills** (laptop starts with none): from Windows run
   `bash scripts/sync-skills.sh admin <laptop-ip>`, then on laptop extract into
   `~/.config/opencode/`.
4. pre-flight (`dnf install git curl`, `sudo -v`, `getenforce`=Enforcing,
   `free -h`/`df -h`)
5. `bash setup-laptop.sh` (builds image, starts, copies config into container)
6. verify (see README) — especially `podman exec devbox-agent head -5
   /home/devbox/.config/opencode/opencode.json`.

### Known first-run risks (from forensics)
1. `opencode` binary may not be on PATH after `npm i -g opencode-ai` → use
   opencode's installer `curl -fsSL https://opencode.ai/install | bash`.
2. `postgres-mcp` may want a flag other than `DATABASE_URL` → check
   `npx -y postgres-mcp --help`.
3. chrome-devtools first-run downloads Chrome-for-Testing (needs outbound https).

## Toolchain status

- Image currently has: Node 24 (+npm), Python 3, git, curl, gcc, make.
- **Missing (deferred by user, "work on toolchain later"):** pip/venv, Bun, Rust,
  Go, Java, etc.
- **Rule agreed:** bake global/system tools into the Containerfile (survive
  rebuild); install project deps at runtime into `/workspace` (persistent, it's
  the repo bind-mount). Never rely on `npm i -g`/`dnf install` for long-term deps.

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
- Remote origin: `https://github.com/adm-recens/labpc.git`, branch `master`.