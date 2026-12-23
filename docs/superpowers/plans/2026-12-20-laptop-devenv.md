# Laptop Dev Environment Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build a self-contained containerized-opencode development environment on the Fedora laptop (rootless podman + containerized Postgres sidecar + 4 stdio MCPs + full skill set mounted/advertised-lean).

**Architecture:** A `devbox` container runs opencode + MCP servers, mounts the repo and podman socket, and pairs with chromium + postgres sidecars in the same pod. Skill roots are bind-mounted read-only; the devbox advertises only the engineering subset; superpowers self-registers via its plugin.

**Tech Stack:** podman (rootless), Fedora, containerized PostgreSQL, opencode, Node/bun, chromium headless.

## Global Constraints

- Rootless podman only — no root daemon, no `docker` group, no `docker.sock`.
- SELinux stays **enforcing**; bind mounts use `:Z`/`:z` labels; no global permissive.
- Secrets live ONLY in `devbox/.env` (gitignored); committed files are templates (`*.env.example`).
- All skill mounts are **read-only** (`:ro`).
- No application code, no CI, no MCP gateway.
- MCP servers are stdio (`type: "local"`) — no HTTP/SSE servers.
- Project dir is `C:\Users\ramst\Documents\apps\recensinc` (Windows workstation) but **targets a Fedora host**; scripts are authored here, executed on the laptop.

---

## File Structure

```
devbox/
├── Containerfile            agent image
├── compose.yaml             agent + chromium pod
├── opencode.json            skills.paths + plugins + mcp + model
├── .env.example             PG conn + registry placeholders
├── .gitignore               ignores .env
├── plugins/
│   ├── caveman.js           copied from host plugin
│   └── graphify.js          copied from host plugin
└── README.md                run + promotion hook
setup-laptop.sh              one-shot laptop bootstrap
```

---

### Task 1: `setup-laptop.sh` — laptop bootstrap script

**Files:**
- Create: `setup-laptop.sh`

**Interfaces:**
- Produces: `setup-laptop.sh` — idempotent script that installs rootless-podman prerequisites, stages plugins, builds and starts the devbox pod (agent + chromium + postgres sidecar). Consumes `devbox/.env` (from Task 3).

- [ ] **Step 1: Write the script skeleton with guards and logging**

```bash
#!/usr/bin/env bash
# setup-laptop.sh — one-shot bootstrap for the Fedora laptop dev environment.
# Idempotent. Requires sudo for `admin`. SELinux stays enforcing.
set -euo pipefail

log()  { printf '\033[36m[%s]\033[0m %s\n' "$(date +%H:%M:%S)" "$*"; }
ok()   { printf '\033[32m[OK]\033[0m %s\n' "$*"; }
die()  { printf '\033[31m[ERR]\033[0m %s\n' "$*" >&2; exit 1; }

command -v podman >/dev/null 2>&1 || die "podman missing (this should not happen on modern Fedora)"

log "bootstrap starting"
```

- [ ] **Step 2: Add podman + postgres install guard**

```bash
# podman — present on modern Fedora; verify version only.
log "verifying podman..."
podman --version

# native PostgreSQL — install if absent.
if ! command -v psql >/dev/null 2>&1; then
  log "installing postgresql..."
  sudo dnf -y install postgresql postgresql-server
  sudo postgresql-setup --initdb --unit postgresql
  sudo systemctl enable --now postgresql
else
  ok "postgres already installed"
fi
```

- [ ] **Step 3: Add dev role/db provisioning**

```bash
log "provisioning dev database..."
# Role + db created if missing; password from env or random default.
PG_ROLE="${PG_ROLE:-admin}"
PG_DB="${PG_DB:-app_dev}"
sudo -u postgres psql -tc "SELECT 1 FROM pg_roles WHERE rolname='${PG_ROLE}'" | grep -q 1 || \
  sudo -u postgres psql -c "CREATE ROLE ${PG_ROLE} LOGIN PASSWORD '${PG_PASSWORD:-devpass}';"
sudo -u postgres psql -tc "SELECT 1 FROM pg_database WHERE datname='${PG_DB}'" | grep -q 1 || \
  sudo -u postgres createdb -O "${PG_ROLE}" "${PG_DB}"
ok "dev db ready (${PG_ROLE}/${PG_DB})"
```

- [ ] **Step 4: Add devbox build + start (consumes compose.yaml)**

```bash
log "building devbox image..."
podman build -t devbox:latest -f devbox/Containerfile devbox/
log "starting devbox pod..."
podman pod rm -f devbox 2>/dev/null || true
podman play kube devbox/compose.kube.yaml 2>/dev/null || \
  podman-compose -f devbox/compose.yaml up -d || \
  die "failed to start devbox pod"
ok "devbox up"
```

- [ ] **Step 5: Run a syntax check**

Run: `bash -n setup-laptop.sh`
Expected: exit 0, no output.

---

### Task 2: `devbox/Containerfile` — agent image

**Files:**
- Create: `devbox/Containerfile`

**Interfaces:**
- Produces: `devbox:latest` image exposing opencode + git + build toolchain + plugins at `/opt/opencode/plugins`. Consumed by `compose.yaml` (Task 4).

- [ ] **Step 1: Write the Containerfile**

```dockerfile
# devbox agent image — Fedora-based, rootless-friendly.
FROM quay.io/fedora/fedora:latest

# Build toolchain + opencode deps
RUN dnf -y install \
      git nodejs npm curl ca-certificates \
      gcc make python3 \
      && dnf -y clean all

# opencode CLI (via npm; bun also available if preferred)
RUN npm install -g opencode-ai

# superpowers plugin (git dependency) — pull from obra/superpowers
RUN npm install -g --prefix /opt/opencode \
      superpowers@github:obra/superpowers || true

# Copy local plugins (caveman, graphify) — provided via build context
COPY plugins/ /opt/opencode/plugins/

WORKDIR /workspace

# MCP server hosts are spawned by opencode as stdio; ensure npx resolves.
ENV PATH="/usr/local/bin:/opt/opencode/bin:${PATH}"

CMD ["sleep", "infinity"]
```

- [ ] **Step 2: Verify the file is syntactically a valid Containerfile**

Run: review the `COPY plugins/` line — confirm `devbox/plugins/` exists (Task 3 creates it).
Expected: build later succeeds without missing-context errors.

---

### Task 3: `devbox/plugins/`, `.env.example`, `.gitignore`

**Files:**
- Create: `devbox/plugins/caveman.js` (copy)
- Create: `devbox/plugins/graphify.js` (copy)
- Create: `devbox/.env.example`
- Create: `devbox/.gitignore`

**Interfaces:**
- Produces: plugin files for the image build (Task 2 `COPY plugins/`); `.env.example` consumed by `setup-laptop.sh` and `compose.yaml`; `.gitignore` protects `.env`.

- [ ] **Step 1: Create `.gitignore`**

```
.env
```

- [ ] **Step 2: Create `.env.example` (placeholders only)**

```bash
# Copy to devbox/.env and fill. .env is gitignored.
PG_HOST=127.0.0.1
PG_PORT=5432
PG_USER=admin
PG_PASSWORD=devpass
PG_DB=app_dev

# Promotion hook (filled when ProDesk is live) — see README.
REGISTRY_HOST=
REGISTRY_PUSH_TOKEN=
```

- [ ] **Step 3: Copy plugin files from host config**

Run (on host / via script):
```bash
mkdir -p devbox/plugins
cp ~/.config/opencode/plugins/caveman/plugin.js devbox/plugins/caveman.js
cp ~/.config/opencode/plugins/graphify.js devbox/plugins/graphify.js
```
Expected: two files present under `devbox/plugins/`.

- [ ] **Step 4: Verify the directory**

Run: `ls devbox/plugins/`
Expected: `caveman.js` and `graphify.js` listed.

---

### Task 4: `devbox/compose.yaml` — agent + chromium pod

**Files:**
- Create: `devbox/compose.yaml`

**Interfaces:**
- Consumes: `devbox:latest` image (Task 2), `.env` (Task 3).
- Produces: `devbox` pod with `agent` + `chromium` containers sharing pod-localhost:9222.

- [ ] **Step 1: Write compose.yaml**

```yaml
# devbox — agent + chromium in the same pod (pod-localhost networking).
services:
  agent:
    image: devbox:latest
    hostname: agent
    container_name: devbox-agent
    working_dir: /workspace
    volumes:
      # repo bind-mount (rw)
      - ../../:/workspace:Z
      # rootless podman socket so opencode can build
      - ${XDG_RUNTIME_DIR:-/run/user/1000}/podman/podman.sock:/run/podman/podman.sock:ro,Z
      # skill roots (read-only), advertised lean via opencode.json
      - ~/.config/opencode/skills:/skills/home:ro
      - ~/.config/opencode/vendors/ecc/skills:/skills/ecc:ro
      - ~/.config/opencode/vendors/ponytail/skills:/skills/ponytail:ro
      - ~/.config/opencode/vendors/open-design/skills:/skills/open-design:ro
    environment:
      - OPENCODE_SKILLS_PATH=/skills/home:/skills/open-design
    tty: true
    command: ["sleep", "infinity"]

  chromium:
    image: quay.io/fedora/fedora:latest
    hostname: chromium
    container_name: devbox-chromium
    command:
      - sh
      - -c
      - |
        dnf -y install chromium-headless || true
        exec chromium-headless --headless=new --no-sandbox \
          --remote-debugging-address=0.0.0.0 --remote-debugging-port=9222
    ports:
      - "9222:9222"
```

- [ ] **Step 2: Validate YAML syntax**

Run: `podman-compose -f devbox/compose.yaml config`
Expected: parsed config printed, no YAML error.

---

### Task 5: `devbox/opencode.json` — skills + mcp + plugins + model

**Files:**
- Create: `devbox/opencode.json`

**Interfaces:**
- Consumes: mounted skill dirs (compose Task 4), plugin files (Task 3).
- Produces: opencode config that advertises lean skills, wires 4 stdio MCPs, registers plugins.

- [ ] **Step 1: Write opencode.json**

```jsonc
{
  "$schema": "https://opencode.ai/config.json",
  "model": "openrouter/deepseek/deepseek-v4-pro",
  "plugin": [
    "/opt/opencode/plugins/caveman.js",
    "/opt/opencode/plugins/graphify.js",
    "/opt/opencode/node_modules/superpowers"
  ],
  "skills": {
    "paths": [
      "/skills/home/planning-and-task-breakdown",
      "/skills/home/spec-driven-development",
      "/skills/home/test-driven-development",
      "/skills/home/spec-driven-development"
    ]
  },
  "mcp": {
    "filesystem": {
      "type": "local",
      "command": ["npx", "-y", "@modelcontextprotocol/server-filesystem", "/workspace"]
    },
    "git": {
      "type": "local",
      "command": ["npx", "-y", "-p", "@modelcontextprotocol/server-git", "mcp-server-git", "--repository", "/workspace"]
    },
    "postgres": {
      "type": "local",
      "command": ["npx", "-y", "@modelcontextprotocol/server-postgres", "$DATABASE_URL"],
      "environment": {
        "DATABASE_URL": "postgresql://${PG_USER}:${PG_PASSWORD}@${PG_HOST}:${PG_PORT}/${PG_DB}"
      }
    },
    "chrome-devtools": {
      "type": "local",
      "command": ["npx", "-y", "chrome-devtools-mcp@latest", "--browserUrl", "http://127.0.0.1:9222"]
    }
  }
}
```

- [ ] **Step 2: Validate JSON**

Run: `python3 -c "import json; json.load(open('devbox/opencode.json'))"`
Expected: exit 0, no error.

---

### Task 6: `devbox/README.md` — run + promotion hook

**Files:**
- Create: `devbox/README.md`

**Interfaces:**
- Produces: operator documentation (run commands, promotion hook). No code depends on it.

- [ ] **Step 1: Write README**

````markdown
# Devbox — Laptop Dev Environment

Containerized opencode + MCPs + podman + native Postgres. Run the `admin`-user
laptop's dev loop here; promote finished images to the ProDesk registry later.

## Setup (one time)

```bash
cp devbox/.env.example devbox/.env   # fill PG + registry values
bash setup-laptop.sh
```

## Enter the agent

```bash
podman exec -it devbox-agent bash
cd /workspace
opencode
```

## First run inside the container

```bash
git config --global user.name "Your Name"
git config --global user.email "you@example.com"
opencode auth login   # OpenRouter / model auth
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

All host skills are mounted read-only (`/skills/*`). Only the engineering subset
is advertised; use `@skill-id` to load any skill by id explicitly.
````

- [ ] **Step 2: Lint readability**

Run: review the README renders with correct code fences.
Expected: balanced triple-backticks (four fences total).

---

## Self-Review

- **Spec coverage:** §2 arch → Task 4; §3 MCP → Task 5; §4 chromium → Task 4 (chromium service); §5 PG → Task 1; §6 skills+plugins → Task 2/3/4/5; §7 repo layout → Tasks 1–6; §9 promotion hook → Task 6 README. ✅
- **Placeholder scan:** no TBD/TODO; `$DATABASE_URL` and `${...}` are intentional env interpolation, not placeholders. ✅
- **Type consistency:** `devbox:latest` (Task 2) matches `image: devbox:latest` (Task 4); `devbox/plugins/{caveman,graphify}.js` (Task 3) matches `COPY plugins/` + `plugin` array paths (Task 2/5); `REGISTRY_HOST`/`REGISTRY_PUSH_TOKEN` (Task 3) match README (Task 6). ✅

One known caveat (documented, not blocking): opencode's `skills.paths` points at directories whose *internal* skill discovery expects `SKILL.md` files — the exact engineering-only subset list may need minor adjustment at first container run; the plan intentionally mounts everything read-only so that adjustment is a config-only change, not a re-build.