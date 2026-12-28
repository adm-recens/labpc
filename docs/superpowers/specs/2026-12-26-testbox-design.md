# Laptop Testbox — Design Document

- **Date:** 2026-12-26
- **Status:** Approved design, implemented
- **Superseded 2026-12-28:** the single-slot `testbox-app` model below was
  replaced by the multi-project compose host. See
  `docs/superpowers/plans/2026-12-28-multi-project-testbed.md` and
  `testbox/README.md`. Kept for historical context.
- **Host:** Fedora laptop (12 GB RAM, `admin` user, rootless podman, SELinux enforcing)
- **Scope:** A laptop-local application hosting platform ("testbox") that mimics the production app runtime closely enough to test applications before promoting them to the ProDesk production zone.

---

## 1. Goals

1. Provide a single **testbox-app** container on the laptop that runs an application the way production runs it: containerized, env-driven, reachable over the network, backed by PostgreSQL.
2. **Reuse** the existing devbox PostgreSQL container for the test database instead of starting a second Postgres.
3. Keep **dev** and **test** concerns clearly separated: devbox = coding/agent inner loop; testbox = application hosting environment.
4. Expose **only testbox-app** to the LAN; never expose devbox agent/dev apps.
5. Provide an env-driven contract so a future real application image can replace the smoke app without changing testbox infrastructure.
6. Keep the laptop footprint small and the setup idempotent, matching `devbox/` and `setup-laptop.sh` conventions.

Non-goals (explicitly out of scope for step 2): Caddy/Cloudflare Tunnel, TLS, auth, Gitea/registry, systemd units, CI, production deployment automation, building a dev-app service.

---

## 2. Naming & Shared Network

### 2.1 Rename `devbox-postgres` → `app-postgres`

Because both dev and test share the database container, name it for its role, not for devbox:

- Compose service: `app-postgres`
- Container name: `app-postgres`
- Hostname / DNS on shared network: `app-postgres`
- Devbox `DATABASE_URL`: `postgresql://${PG_USER}:${PG_PASSWORD}@app-postgres:5432/${PG_DB}`
- Existing named volume `pgdata` is unchanged, so `app_dev` data survives the container recreate.

Legacy migration: `setup-laptop.sh` removes any pre-existing container named
`devbox-postgres` before starting the renamed service, preventing two Postgres
containers from locking the same data volume.

### 2.2 Shared podman network `labpc-net`

- `devbox/compose.yaml` declares an explicit network named `labpc-net` and
  attaches `devbox-agent` + `app-postgres`.
- `testbox/compose.yaml` joins `labpc-net` as an external network and attaches
  `testbox-app`.
- Result: testbox reaches Postgres at `app-postgres:5432`; devbox-agent can
  reach the test app at `testbox-app:3000` for automated/browser tests.

---

## 3. Environment Separation

| Aspect | Dev | Test |
|--------|-----|------|
| Purpose | opencode agent + coding inner loop | application hosting platform mimic |
| Screens/services | `devbox-agent`, `app-postgres` | `testbox-app` (+ shared `app-postgres`) |
| Database | `app_dev` | `app_test` (dedicated role `app_test`) |
| Exposure | no LAN app exposure; local-only convention documented | LAN `0.0.0.0:8080` → container `:3000` |
| Credentials | `devbox/.env` | `testbox/.env` + dedicated `app_test` DB role |

### 3.1 Dev-app convention (documented, not built)

Devbox does not host an application service. When an application must be run in
dev, it runs on-demand inside the devbox context and stays laptop-local:
bind `127.0.0.1:<dev-port>` (example `127.0.0.1:3000`) and use the `app_dev`
database. It must never be published to the LAN.

### 3.2 Test exposure

Testbox publishes `0.0.0.0:${TESTBOX_HOST_PORT:-8080}` to container
`${APP_PORT:-3000}` so other LAN devices can exercise it like the public
production edge. `setup-testbox.sh` opens the host port in firewalld when
firewalld is active (sudo, idempotent). Localhost access works incidentally.

---

## 4. Architecture

```
Fedora laptop (rootless podman, SELinux enforcing)
└── podman network: labpc-net
    ├── devbox-agent        (unchanged; opencode + MCPs)
    ├── app-postgres        (shared postgres:16; existing app_dev untouched)
    │     └── app_test DB   (dedicated role app_test, created idempotently)
    └── testbox-app         (LAN 0.0.0.0:8080 → container :3000)
          └── DATABASE_URL=postgresql://app_test:***@app-postgres:5432/app_test
```

---

## 5. Testbox Components

### 5.1 `testbox/compose.yaml`

Single service `testbox-app`:

- image: `${APP_IMAGE:-testbox-smoke:latest}`
- container/hostname: `testbox-app`
- environment: `PORT=${APP_PORT:-3000}`, `DATABASE_URL` built from
  `TEST_DB_USER`/`TEST_DB_PASSWORD`/`TEST_DB_NAME` at `app-postgres:5432`
- `env_file: ${APP_ENV_FILE:-./app.env}` for app-specific variables (secrets
  stay out of git)
- ports: `0.0.0.0:${TESTBOX_HOST_PORT:-8080}:${APP_PORT:-3000}`
- network: external `labpc-net`
- no image-specific healthcheck in compose; `setup-testbox.sh` polls HTTP from
  the host so the contract works for any app image

### 5.2 Smoke app (`testbox/Containerfile`, `testbox/app/`)

- Node 24 Alpine image (`docker.io/library/node:24-alpine`) with `pg`.
- `GET /` → JSON service info (no secrets).
- `GET /health` → `SELECT 1` against `DATABASE_URL`: `200 {"status":"ok","database":"up"}` or `503 {"status":"degraded","database":"down"}`.
- Listens on `0.0.0.0:${PORT:-3000}`; graceful SIGTERM.
- Proves image build, env wiring, LAN publish, DB connectivity.

### 5.3 Env contract

`testbox/.env.example` (gitignored copy `testbox/.env`):

- `APP_IMAGE=testbox-smoke:latest`
- `APP_BUILD_CONTEXT=` (optional path to a real app Docker build context)
- `APP_DOCKERFILE=` (optional, default `Dockerfile` inside build context)
- `APP_PORT=3000`
- `TESTBOX_HOST_PORT=8080`
- `TESTBOX_HEALTH_PATH=/health`
- `TEST_DB_USER=app_test`
- `TEST_DB_PASSWORD=testpass` (laptop-test-only default; change as desired)
- `TEST_DB_NAME=app_test`

`testbox/app.env.example` → copied to gitignored `testbox/app.env`; contains
optional app variables and is passed via compose `env_file`.

Token substitution in `compose.yaml` is not recursive, so app-specific values
in `app.env` cannot reference `${TEST_DB_*}`; the app reads `DATABASE_URL`
injected by compose directly.

### 5.4 App-swap contract

For a future real app:

1. Build or provide an image and set `APP_IMAGE=localhost/<app>:tag`; or set
   `APP_BUILD_CONTEXT=/path/to/app` and optional `APP_DOCKERFILE=Dockerfile`
   so setup rebuilds it.
2. App listens on `0.0.0.0:${APP_PORT}` and honors `DATABASE_URL`.
3. Put app-specific config in `testbox/app.env`.
4. Re-run `bash setup-testbox.sh`.

If `APP_IMAGE` is set to a prebuilt ref and no build context is supplied,
setup verifies the image exists locally instead of building the smoke app.

### 5.5 `setup-testbox.sh`

Root-level idempotent bootstrap:

1. Validate rootless podman, podman-compose, `app-postgres` container running,
   and `labpc-net` network present (otherwise instruct to run
   `bash setup-laptop.sh`).
2. Create/update dedicated role `app_test` with login/password and database
   `app_test` on `app-postgres` via `podman exec ... psql` (psql variables +
   `\gexec`, safe quoting).
3. Ensure `testbox/.env` is loaded (defaults applied) and `testbox/app.env`
   exists from example (chmod 600).
4. Build `APP_IMAGE`: from `APP_BUILD_CONTEXT` if set; else build the smoke
   image for the default tag; else verify prebuilt image exists.
5. Recreate `testbox-app` and bring it up with `podman-compose`.
6. Open firewalld port `TESTBOX_HOST_PORT/tcp` when firewalld is active.
7. Poll `http://127.0.0.1:${TESTBOX_HOST_PORT}${TESTBOX_HEALTH_PATH}` until
   healthy; on failure show recent container logs and exit non-zero.
8. Print localhost URL, LAN URL, and devbox internal URL
   `http://testbox-app:${APP_PORT}`.

No extra control wrapper or systemd unit; README documents podman-compose
commands for logs/up/down.

---

## 6. Verification Gates

- `curl http://127.0.0.1:8080/health` → 200 `{"status":"ok","database":"up"}`.
- From another LAN device: `curl http://<laptop-lan-ip>:8080/health` works;
  firewalld rule present.
- From `devbox-agent`: `curl http://testbox-app:3000/health` works.
- `podman exec app-postgres psql -U app_test -d app_test -c 'select 1'` works;
  `app_dev` remains intact.
- Re-running `setup-testbox.sh` is idempotent.
- Existing devbox sessions/pgdata survive the `app-postgres` + `labpc-net`
  migration.

---

## 7. Out of Scope / Deferred / Follow-ups

- **Local registry workflow (added after approval):** `devbox-registry`
  (`registry:2`, loopback `127.0.0.1:5000`) in `devbox/compose.yaml` +
  `podman-remote` in devbox-agent; agent builds/pushes
  `localhost:5000/<app>:<tag>`, `setup-testbox.sh` pulls it. Guide:
  `docs/app-build-deploy-guide.md`. Still out of scope: local registry TLS/auth,
  CI runner, PROD registry TLS/token promotion.
- Caddy/Cloudflare/TLS/auth on testbox.
- Gitea/private PROD registry/local promotion automation.
- Dev-app service or compose file (only documented local-only convention).
- systemd user service, CI, production deployment.
- Testbox image/DATABASE credentials are laptop-test-only and never promoted
  as production credentials.
