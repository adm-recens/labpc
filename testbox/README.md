# Testbox — Laptop Application Hosting Mimic

Testbox runs an application container on the Fedora laptop the way production
runs it (containerized, env-driven, network-reachable, backed by PostgreSQL),
using **loose test controls** so applications can be exercised from other LAN
devices before promotion to the ProDesk PROD zone.

- Reuses the existing **`app-postgres`** container (shared with devbox).
- Uses dedicated DB **`app_test`** / role **`app_test`** — dev `app_dev` untouched.
- Joins shared podman network **`labpc-net`** (devbox-agent can reach it as
  `testbox-app:3000`).
- Pulls app images from the **local loopback registry** (`devbox-registry`,
  `http://127.0.0.1:5000/v2/`) built/pushed from devbox-agent.
- Exposes **only `testbox-app`** to the LAN: `0.0.0.0:8080 -> :3000`.
- No Caddy/TLS/Cloudflare, no Gitea/registry auth, no auth: laptop-test-only.
- End-to-end mental map + app build/deploy guide:
  [`docs/app-build-deploy-guide.md`](../docs/app-build-deploy-guide.md).

## Architecture

```
Fedora laptop (rootless podman, SELinux enforcing)
└── podman network: labpc-net
    ├── devbox-agent        opencode + MCPs + podman-remote (no app exposure)
    ├── devbox-registry     local registry:2 (127.0.0.1:5000 only)
    ├── app-postgres        postgres:16 (dev app_dev + test app_test)
    └── testbox-app         LAN 0.0.0.0:8080 → container :3000
          └── DATABASE_URL=postgresql://app_test:***@app-postgres:5432/app_test
```

## Fresh-run

Requires devbox already set up (`bash setup-laptop.sh` creates `app-postgres`,
`devbox-registry`, and `labpc-net`).

```bash
cd ~/labpc
cp testbox/.env.example testbox/.env
# optional: adjust TESTBOX_HOST_PORT, TEST_DB_PASSWORD, APP_* (see env contract)
bash setup-testbox.sh
```

`setup-testbox.sh` is idempotent: it checks the local registry, creates the
test role/DB, builds the smoke image or pulls the configured registry image,
recreates `testbox-app`, opens the firewalld port if active, waits for
`/health`, and prints URLs.

## Verify

```bash
# local (incidental)
curl -sS http://127.0.0.1:8080/health
# → {"status":"ok","database":"up"}

curl -sS http://127.0.0.1:8080/
# → {"service":"testbox-smoke",...}

# from another LAN device (replace with laptop LAN IP)
curl -sS http://<laptop-lan-ip>:8080/health

# from inside devbox-agent (shared network DNS)
podman exec devbox-agent sh -c 'curl -fsS http://testbox-app:3000/health'

# test DB works; dev DB remains intact
podman exec app-postgres psql -U app_test -d app_test -c 'select 1'
podman exec app-postgres psql -U admin -d app_dev -c 'select 1'

# containers + network + local registry
podman ps --format '{{.Names}} {{.Status}}'
podman network inspect labpc-net >/dev/null && echo labpc-net-ok
curl -fsS http://127.0.0.1:5000/v2/ && echo registry-ok

# firewalld (if active)
firewall-cmd --query-port=8080/tcp
```

## URLs / naming

| What | Where |
|------|-------|
| Test app on laptop | `http://127.0.0.1:8080` (incidental) |
| Test app on LAN | `http://<laptop-lan-ip>:8080` |
| Test app from devbox-agent | `http://testbox-app:3000` |
| Test DB | `podman exec app-postgres psql -U app_test -d app_test` |
| Shared network | `labpc-net` |
| Local registry | `http://127.0.0.1:5000/v2/` (loopback only) |

`APP_PORT` is the container port; `TESTBOX_HOST_PORT` is the host/LAN port.

## App contract (swap the smoke app for a real app)

`testbox/.env` drives the image contract:

| Variable | Meaning | Default |
|----------|---------|---------|
| `APP_IMAGE` | Image tag to run | `testbox-smoke:latest` |
| `APP_BUILD_CONTEXT` | Optional Docker build context (relative to `testbox/` or absolute) | empty |
| `APP_DOCKERFILE` | Dockerfile path/name inside build context | `Dockerfile` |
| `APP_PORT` | Port the app listens on inside container | `3000` |
| `TESTBOX_HOST_PORT` | Host/LAN published port | `8080` |
| `TESTBOX_HEALTH_PATH` | Path polled by `setup-testbox.sh` | `/health` |
| `TEST_DB_USER` / `TEST_DB_PASSWORD` / `TEST_DB_NAME` | Dedicated test DB credentials | `app_test` / `testpass` / `app_test` |

To run a real app (registry workflow — recommended):

1. App must listen on `0.0.0.0:${APP_PORT}`, honor `DATABASE_URL`, expose a
   health endpoint, and ship a `Dockerfile` (add `.dockerignore`).
2. Inside `devbox-agent`, build and push an immutable tag:
   ```bash
   cd /projects/<app>
   podman-remote build -t "$LOCAL_REGISTRY/<app>:0.1.0" .
   podman-remote push "$LOCAL_REGISTRY/<app>:0.1.0"
   ```
3. On host, set `testbox/.env`:
   ```dotenv
   APP_IMAGE=localhost:5000/<app>:0.1.0
   APP_BUILD_CONTEXT=
   ```
4. Put app-specific env in `testbox/app.env` (gitignored; see
   `app.env.example`). Do not add `TEST_DB_*` there; compose injects
   `DATABASE_URL`.
5. Run `bash setup-testbox.sh` on host → pulls image from local registry,
   recreates `testbox-app`, waits for health.

Alternatives:
- Host-side source build (no registry): set `APP_BUILD_CONTEXT=/path/to/app`
  (plus optional `APP_DOCKERFILE`) and `APP_IMAGE=localhost/<app>:test`.
- Prebuilt local image: set `APP_IMAGE=<ref>` and leave `APP_BUILD_CONTEXT`
  empty; script checks the image exists locally.

Iterate with a new tag (`0.2.0`), push, update `APP_IMAGE`, rerun
`bash setup-testbox.sh`. Roll back by setting the old tag. Full guide:
[`docs/app-build-deploy-guide.md`](../docs/app-build-deploy-guide.md).

`testbox/app.env` is created from `app.env.example` on first setup. Env tokens
in `app.env` do not expand `${...}` references; use literal values there.

## Dev-app convention (not hosted by devbox)

Devbox hosts no application service. For dev runs, start the app on-demand and
keep it laptop-local:

```bash
# example only — on-demand dev container, local-only publish
podman run --rm -p 127.0.0.1:3000:3000 \
  --network labpc-net \
  -e DATABASE_URL=postgresql://admin:devpass@app-postgres:5432/app_dev \
  <dev-image>
```

- Dev URL: `http://127.0.0.1:<dev-port>` (example `3000`) — never publish dev apps to the LAN.
- Dev DB: `app_dev` on `app-postgres`.
- Testbox is the only LAN-exposed app environment.

## Operations

```bash
# logs / status
podman logs -f testbox-app
podman ps --format '{{.Names}} {{.Status}}'

# stop / start the testbox compose project (does not remove labpc-net)
set -a; . testbox/.env; set +a
export APP_ENV_FILE="$PWD/testbox/app.env"
podman-compose -f testbox/compose.yaml down
podman-compose -f testbox/compose.yaml up -d

# rebuild/redeploy after changing code/config/image
podman rm -f testbox-app
bash setup-testbox.sh
```

`setup-testbox.sh` pulls `localhost:5000/...` refs from the local registry
(`--tls-verify=false` for loopback HTTP) before recreating `testbox-app`; check
pushed tags with `curl http://127.0.0.1:5000/v2/_catalog`.

Reset test data (drops/recreates only the test DB):

```bash
podman stop testbox-app
podman exec app-postgres psql -U admin -d app_dev -c \
  "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='app_test' AND pid<>pg_backend_pid();"
podman exec app-postgres psql -U admin -d app_dev -c 'DROP DATABASE IF EXISTS app_test;'
bash setup-testbox.sh
```

## Troubleshooting

| Symptom | Cause | Fix |
|---------|-------|-----|
| `app-postgres is not running` / `labpc-net missing` | devbox not migrated/set up | run `bash setup-laptop.sh` (removes legacy `devbox-postgres`, preserves `pgdata`) |
| `legacy devbox-postgres still exists` | old devbox container | run `bash setup-laptop.sh` |
| `local registry not reachable` | `devbox-registry` not running | run `bash setup-laptop.sh`; `curl http://127.0.0.1:5000/v2/`; `podman logs devbox-registry` |
| pull fails / wrong tag | tag not pushed or wrong registry ref | `curl http://127.0.0.1:5000/v2/_catalog`; use `localhost:5000/<app>:<tag>` |
| health 503 / `database: down` | wrong test creds, DB not ready, or app can't resolve `app-postgres` | `podman logs testbox-app`; `podman exec app-postgres psql -U app_test -d app_test -c 'select 1'`; re-run `setup-testbox.sh` |
| LAN clients can't connect | firewalld port closed or app not bound | `sudo firewall-cmd --permanent --add-port=${TESTBOX_HOST_PORT:-8080}/tcp && sudo firewall-cmd --reload`; check `podman port testbox-app` |
| `APP_IMAGE ... not found` | prebuilt ref missing and no build context | build the image first or set `APP_BUILD_CONTEXT` |
| legacy `devbox-postgres` container still shown by `podman ps -a` | setup not rerun | `bash setup-laptop.sh` |

Laptop-test-only note: `testpass` and the smoke app are not production
credentials/artifacts; never promote them.
