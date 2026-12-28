# Multi-Project Testbed (Compose-Native) Implementation Plan

- **Status:** Planned (2026-12-28); supersedes the single-slot `testbox-app`
  assumption in `docs/superpowers/specs/2026-12-26-testbox-design.md`
- **Design refs:** `docs/superpowers/specs/2026-12-18-secure-homelab-design.md`
  (security principles), `docs/superpowers/specs/2026-12-26-testbox-design.md`
- **App-store direction spec:** `docs/superpowers/specs/2026-12-28-app-store-design.md`
- **Operator docs:** `testbox/README.md`, `docs/app-build-deploy-guide.md`

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans
> task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Host *N* independent projects as their own containers on the laptop
testbed, sharing one PostgreSQL container and one local registry, without
inventing a bespoke orchestrator. Multiple projects coexist; any one can be
promoted to PROD later by the same tested image tag.

**Architecture:** One `testbox/compose.yaml` with **one service per project**
(`testbox-<app>`). Native compose keys provide image/env/ports/volumes/memory
limits/healthchecks; no bash run loop, no env-dir manifest. A project = one
compose block + one gitignored `testbox/apps/<app>.env`. Shared infra stays
`app-postgres` (per-app DB + least-privilege role) and `devbox-registry`
(loopback only) on `labpc-net`.

**Tech Stack:** rootless podman + podman-compose, Bash (bootstrap only),
PostgreSQL 16, firewalld, `registry:2`.

## Security DNA (non-negotiable, applies to every task)

Security is a gate, not a phase. Any task that violates one of these is not
done.

1. **Isolation per project.** One container per project, one DB + one owning
   role per project on the shared `app-postgres`. Roles are least privilege:
   owner of their own DB only; **no `SUPERUSER`, no `CREATEROLE`, no access to
   another app's DB**. No shared app credentials.
2. **No shared secrets.** Per-app DB password and app env live only in
   gitignored `testbox/apps/<app>.env` (chmod 600), never in compose, images,
   git, prompts, or logs. `DATABASE_URL` is injected at runtime, not baked.
3. **Network least exposure.** Only `testbox-<app>` is LAN-published on an
   explicit `0.0.0.0:<port>`. `devbox-registry` stays `127.0.0.1:<port>`;
   `app-postgres` is **never** published to the host/LAN; app containers join
   only `labpc-net`, never `--network host`.
4. **Host hardening preserved.** Rootless podman; SELinux **Enforcing**; app
   containers keep default confinement (the pre-existing `label=disable` is
   only on `devbox-agent` for the podman socket and is unchanged).
5. **Supply chain.** Images come from the loopback registry by **immutable
   tag**; `--tls-verify=false` is allowed **only** for `127.0.0.1`/`localhost`
   registry refs. Never rebuild an image for promotion — promote the exact
   tested tag. Images run as non-root where the app supports it.
6. **Resource containment.** Per-service `mem_limit`/`cpus` so one project
   cannot starve others on the 12 GB laptop.
7. **Default-deny firewall.** Only explicit app host ports are opened via
   `firewall-cmd`; registry/DB ports are never opened.
8. **Fail loud, leak nothing.** Healthchecks and logs must not print secrets.
   A failed bootstrap aborts; no partial insecure state.

---

## Task 1: Compose-native multi-project skeleton

**Files:**
- Modify: `testbox/compose.yaml`
- Add: `testbox/apps/.env.example` (template), gitignored `testbox/apps/<app>.env`
- Modify: `testbox/.env.example` (document per-app envs; keep shared defaults)

**Interfaces:**
- Produces: services `testbox-<app>` (container/host name same), volumes
  `testbox-uploads-<app>`, host ports from compose.
- Consumes: `labpc-net`, `app-postgres`, `devbox-registry`.

- [ ] **Step 1: Convert `testbox/compose.yaml` to one service per project**

Keep the external `labpc-net`; replace the single `testbox-app` with explicit
per-project services:

```yaml
services:
  testbox-farmerapp:
    image: ${FARMERAPP_IMAGE}
    container_name: testbox-farmerapp
    hostname: testbox-farmerapp
    env_file: apps/farmerapp.env
    environment:
      - PORT=3000
      - DATABASE_URL=postgresql://farmerapp_test:${FARMERAPP_DB_PASSWORD}@app-postgres:5432/farmerapp_test
    ports: ["0.0.0.0:${FARMERAPP_HOST_PORT:-8080}:3000"]
    volumes: ["testbox-uploads-farmerapp:/data/uploads"]
    mem_limit: 1g
    networks: [labpc-net]
    healthcheck:
      test: ["CMD", "curl", "-fsS", "http://127.0.0.1:3000/healthz"]
      interval: 10s
      timeout: 5s
      retries: 10

networks:
  labpc-net: { external: true, name: labpc-net }
volumes:
  testbox-uploads-farmerapp: {}
```

- [ ] **Step 2: Per-app env template**

`testbox/apps/.env.example` documents non-secret app env; the real file is
gitignored and chmod 600. DB password is sourced from `testbox/.env`
(shared shell env) or a per-app file; it never appears in compose literals
committed to git — compose interpolates it.

- [ ] **Step 3: Add a second reference service** (e.g. `testbox-smoke` on
  `:8081`) to prove N services coexist, each with its own DB/volume/port.

- [ ] **Security gate:** `getenforce` = Enforcing; `podman inspect` shows no
  secret in image/env; registry bound `127.0.0.1` only; `app-postgres` has no
  published port.

---

## Task 2: Least-privilege per-app DB bootstrap

**Files:**
- Modify: `setup-testbox.sh` (or a small documented snippet in `testbox/README.md`)

**Interfaces:**
- Produces: role `<app>_test` owning DB `<app>_test` only.

- [ ] **Step 1: Idempotent, least-privilege SQL** (reuse existing `\gexec`
  pattern) creating role with `LOGIN`, owning only `<app>_test`, and explicitly
  **not** granting CREATEROLE/SUPERUSER or access to `app_dev`/`app_test`/other
  apps.

- [ ] **Step 2: Verify isolation:** from role `<app>_test`, `select 1` works on
  its DB; connecting to another app's DB fails with permission denied.

- [ ] **Security gate:** roles list shows no elevated attributes; cross-DB
  access denied; password not echoed.

---

## Task 3: Collapse the single-slot bootstrap (no dual paths)

**Files:**
- Modify: `setup-testbox.sh` → thin wrapper: `setup-testbox.sh [--project <svc>]`
  runs the DB bootstrap for that app then `podman-compose -f testbox/compose.yaml
  up -d <svc>` and opens that one host port.
- Remove: env-dir manifest / `testbed.sh` idea and generated compose (never
  built); single source of truth is `testbox/compose.yaml`.

- [ ] **Step 1:** Implement wrapper; default with no arg starts all enabled
  services.
- [ ] **Step 2:** Delete the legacy `testbox-app` code path once two projects
  are verified (do not maintain both).
- [ ] **Security gate:** wrapper never `0.0.0.0`-publishes registry/DB; only
  opens ports declared in compose.

---

## Task 4: Replace the single-slot `testbox-app` running now

**Files:**
- Modify: `testbox/compose.yaml`, `testbox/README.md`
- Recreate `testbox-farmerapp` from the current `APP_IMAGE` pinned tag.

- [ ] **Step 1:** Bring `farmerapp` up as `testbox-farmerapp` on `:8080` with
  DB `farmerapp_test`; verify `/healthz`.
- [ ] **Step 2:** Bring smoke up as `testbox-smoke` on `:8081`; verify.
- [ ] **Step 3:** `podman-compose down testbox-smoke` leaves `farmerapp` up.

- [ ] **Security gate:** only `:8080`/`:8081` LAN-open; both DBs isolated;
  rollback by changing the pinned tag + rerun wrapper.

---

## Task 5: GC — native prune + one registry-retention script

**Files:**
- Add: `gc.sh` (registry retention only; ~30 lines) or documented commands
- Modify: `devbox/compose.yaml` (`REGISTRY_STORAGE_DELETE_ENABLED: "true"`)

- [ ] **Step 1:** `report` = `podman system df`, registry tags per repo, volume
  sizes (read-only).
- [ ] **Step 2:** `images --apply` = `podman image prune -a -f` (keeps every
  running `testbox-<app>`); documented, not a framework.
- [ ] **Step 3:** `registry --apply` = per-repo keep-set = **all pinned tags in
  compose** + 2 rollback tags; delete others via API; offline
  `garbage-collect` (registry stopped; dry-run first); restart; verify catalog.
- [ ] **Security gate:** registry loopback-only; GC never runs while a build is
  active; no `volume rm`/`system reset`/`down -v`; no data volume touched.

### Per-app GC on build/push (agent) — inherited

- [ ] **Step 4:** Add `devbox/bin/app-push` (on agent PATH via compose) that
  builds+pushes `${LOCAL_REGISTRY}/<repo>:<tag>`, records tag history in a
  gitignored `testbox/.state/<repo>.tags` (last 3), then rises strictly
  per-app: removes older local images and registry tags for that repo only.
  `APP_NAME=<repo>` overrides the directory-name default.
- [ ] **Caveat:** intermediate `<none>` layers and registry layer blobs are
  global-only — reclaimed by the occasional `gc.sh images|registry --apply`,
  not per push (strict per-app decision).

---

## Task 6: Docs

**Files:**
- Modify: `testbox/README.md` (multi-project, per-app env, ports, rollback,
  security rules)
- Modify: `AGENTS.md` (architecture: N `testbox-<app>`; shared DB/registry;
  security model line)

- [ ] **Security gate:** README states secrets are gitignored/chmod 600;
  registry loopback; DB never exposed; role isolation.

---

## Acceptance / Verification

- [ ] Two projects healthy simultaneously (`:8080`, `:8081`); `curl` from LAN.
- [ ] `podman exec devbox-agent curl http://testbox-<app>:3000/...` works.
- [ ] Per-app DB/role isolation proven (cross-access denied).
- [ ] `getenforce` Enforcing; registry `127.0.0.1`; DB unpublished.
- [ ] Secrets only in gitignored files; `git status` clean of them.
- [ ] `gc.sh report` lists all pinned tags in keep-set; prune keeps running.
- [ ] Adding a third project = one compose block + one env file + wrapper run.

## Risks

- Port collisions and DB-name collisions validated by the wrapper.
- Laptop RAM: `mem_limit` per service; disable projects by commenting a block.
- Registry retention now keyed to compose pinned tags; a removed project's tag
  can roll off — re-pin before rollback.
- Migrating the live `testbox-app` to `testbox-farmerapp` must preserve the
  existing `testbox-uploads` data (mount the old volume or copy it once).
