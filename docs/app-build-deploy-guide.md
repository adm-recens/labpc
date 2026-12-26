# App Build & Deployment Guide (Laptop Dev → Testbox → Future Prod)

This guide explains how an application moves through the laptop environments:
where the source lives, where the image goes, which database is used, and how
iterations and rollbacks work. It is the mental model for the local registry
workflow added to devbox + testbox.

> Scope: Fedora laptop, rootless podman, loose test controls. The laptop local
> registry is loopback-only, HTTP, no auth/TLS — laptop-test-only. Production
> promotion (ProDesk) uses the same image/health/env contract with a real TLS +
> token registry later.

---

## 1. Mental map

```
SOURCE CODE (host bind mount, persists on Fedora)
  $HOME/Projects/<app>   <-->   devbox-agent:/projects/<app>
        │
        │  edit code in devbox-agent (opencode / shell)
        ▼
DEV RUN (local only, no LAN)
  app container built/run by agent/host
  URL:  http://127.0.0.1:<dev-port>
  DB:   app_dev on app-postgres
        │
        │  when version is ready: build image + push tag
        ▼
LOCAL REGISTRY (loopback only, persisted in `registrydata`)
  URL:  http://127.0.0.1:5000/v2/
  ref:  localhost:5000/<app>:<version>
        │
        │  host runs setup-testbox.sh; it pulls the tag + recreates testbox-app
        ▼
TEST RUN (LAN exposed, loose controls)
  container: testbox-app
  URL:  http://<laptop-lan-ip>:8080
  DB:   app_test on app-postgres
        │
        │  later: same image tag pushed to PROD registry
        ▼
PRODESK PROD (future)
  registry with Caddy TLS + scoped push token -> CT 103 docker compose
  URL: public Cloudflare Tunnel; DB: prod Postgres
```

### Three separate things

1. **Source code** — lives on the Fedora host under `PROJECTS_DIR`
   (default `~/Projects`, mounted as `/projects` inside devbox-agent). It is
   never copied into testbox. The agent edits it; the host sees changes
   immediately.
2. **Image artifact** — built from source + `Dockerfile`; stored in host
   rootless podman; pushed by tag to `localhost:5000/<app>:<tag>`. Testbox runs
   the **pulled image**, not the source directory.
3. **Database** — shared container `app-postgres`, separate DBs:
   - Dev: `app_dev` (role `admin`).
   - Test: `app_test` (role `app_test`).
   Data persists across redeploys. Dev and test never share tables/data.

### Containers and networks

| Component | Role | Network / exposure |
|---|---|---|
| `devbox-agent` | opencode + MCPs + `podman-remote` | `labpc-net`; no app exposure; host podman socket mounted |
| `devbox-registry` | local `registry:2` | `labpc-net`; published `127.0.0.1:${REGISTRY_PORT:-5000}` only |
| `app-postgres` | `postgres:16` | `labpc-net`; DNS `app-postgres:5432` |
| `testbox-app` | current tested app image | `labpc-net`; LAN `0.0.0.0:8080` → container `:3000` |

`podman-remote` inside `devbox-agent` talks to the host rootless podman service
through `/run/podman/podman.sock` (`CONTAINER_HOST` is set by compose). The
agent builds from `/projects/<app>`; the client streams the build context to
the host podman service, so the image lands in the **host** rootless storage.
Pushing `localhost:5000/...` is performed by the host podman service, reaching
the registry's loopback port.

---

## 2. App contract (required before testbox can run it)

Every app must satisfy:

1. **Dockerfile** in the app project directory (default `Dockerfile`; override
   with `APP_DOCKERFILE`).
2. **Listen on `0.0.0.0:${PORT:-3000}`** — do not bind `127.0.0.1` inside the
   container; testbox publishes `${APP_PORT:-3000}`.
3. **Honor `DATABASE_URL`** — testbox injects
   `postgresql://app_test:<password>@app-postgres:5432/app_test`. Never hardcode
   a DB host or the dev DB.
4. **Health endpoint** — default `/health` returning 2xx when app + DB are OK
   (change via `TESTBOX_HEALTH_PATH`). `setup-testbox.sh` polls it.
5. **App-specific env** — put non-secret/default values in `testbox/app.env`
   (gitignored); secrets stay out of git. Do not put `DATABASE_URL` there;
   compose injects it.
6. **Ignore noise in build context** — add `.dockerignore` excluding
   `.git`, `node_modules`, `.venv`, caches, local env files. Agent builds tar
   the context on every build.
7. **Migrations** — testbox does not auto-migrate. Either run migrations from
   the app entrypoint against `DATABASE_URL`, or run a one-off migration command
   before/after deploy (see §5).

---

## 3. First version end-to-end (example: `notes-app`)

### 3.1 Develop and test locally (dev)

Inside `devbox-agent` (via host `opencode`, or `podman exec -it devbox-agent bash`):

```bash
cd /projects/notes-app
# write app + Dockerfile; test against app_dev on 127.0.0.1 only
podman-remote build -t localhost/notes-app:dev .
podman-remote run --rm -p 127.0.0.1:3000:3000 \
  --network labpc-net \
  -e DATABASE_URL="postgresql://admin:devpass@app-postgres:5432/app_dev" \
  localhost/notes-app:dev
```

Dev is laptop-local only (`127.0.0.1:3000`); never publish dev app to LAN.
If your app needs env vars for dev, pass `-e KEY=value` or `--env-file` with
a local file. (Exact dev DB creds come from `devbox/.env`.)

### 3.2 Build and push test version (agent)

Inside `devbox-agent`:

```bash
cd /projects/notes-app
podman-remote build -t "$LOCAL_REGISTRY/notes-app:0.1.0" .
podman-remote push "$LOCAL_REGISTRY/notes-app:0.1.0"
```

`LOCAL_REGISTRY` defaults to `localhost:5000` (set by devbox compose). Use an
immutable version tag per build (`0.1.0`, `0.2.0`, or git short SHA); avoid
`latest` for test/prod traceability. Confirm the push on the Fedora host:

```bash
curl -s http://127.0.0.1:5000/v2/_catalog
# → {"repositories":["notes-app"]}
```

### 3.3 Deploy to testbox (Fedora host)

Edit `testbox/.env`:

```dotenv
APP_IMAGE=localhost:5000/notes-app:0.1.0
APP_BUILD_CONTEXT=
APP_PORT=3000
TESTBOX_HOST_PORT=8080
TESTBOX_HEALTH_PATH=/health
```

Then on the Fedora host:

```bash
cd ~/labpc
bash setup-testbox.sh
```

What the script does: verifies `app-postgres`, `labpc-net`, local registry
`/v2/`; ensures `app_test` role/DB; pulls
`localhost:5000/notes-app:0.1.0` (`--tls-verify=false`, loopback only);
recreates `testbox-app`; waits for `/health`; prints local/LAN/devbox URLs.

Verify from laptop and LAN device:

```bash
curl -s http://127.0.0.1:8080/health
# → {"status":"ok",...}
curl -s http://<laptop-lan-ip>:8080/health
```

From devbox-agent (shared network):

```bash
curl -fsS http://testbox-app:3000/health
```

---

## 4. Iteration: v0.2.0 after more development

```text
edit in devbox-agent → test dev (127.0.0.1, app_dev)
  → build+push new tag localhost:5000/notes-app:0.2.0
  → update APP_IMAGE in testbox/.env
  → bash setup-testbox.sh (pull + recreate + health)
  → test LAN URL again
```

Commands inside `devbox-agent`:

```bash
cd /projects/notes-app
podman-remote build -t "$LOCAL_REGISTRY/notes-app:0.2.0" .
podman-remote push "$LOCAL_REGISTRY/notes-app:0.2.0"
```

Host `testbox/.env`:

```dotenv
APP_IMAGE=localhost:5000/notes-app:0.2.0
```

Host:

```bash
bash setup-testbox.sh
```

One test version runs at a time on `:8080`. Old tags remain in the registry for
rollback. `app_test` data persists across redeploys.

### Rollback (no rebuild)

```dotenv
APP_IMAGE=localhost:5000/notes-app:0.1.0
```

```bash
bash setup-testbox.sh
```

### Clean test DB slate

```bash
podman stop testbox-app
podman exec app-postgres psql -U admin -d app_dev -c \
  "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='app_test' AND pid<>pg_backend_pid();"
podman exec app-postgres psql -U admin -d app_dev -c 'DROP DATABASE IF EXISTS app_test;'
bash setup-testbox.sh
```

(`app_dev` is untouched.)

### Migrations

- **Preferred:** app entrypoint runs idempotent migrations on startup using
  `DATABASE_URL` (works identically in test/prod). New image tag = code +
  migration.
- **Manual:** run a one-off migration container/command against `app_test`
  before redeploying the new image; verify `/health`, then redeploy.
- Rollback caveat: rolling back the image does not automatically revert schema
  migrations. Prefer backward-compatible migrations or restore a clean test DB
  when iterating.

---

## 5. Build & deployment mechanics reference

### Agent side (`devbox-agent`)

```bash
podman-remote version                 # talks to host rootless podman socket
echo "$LOCAL_REGISTRY"               # localhost:5000 (from devbox compose env)
podman-remote images                  # host image store
podman-remote build -t "$LOCAL_REGISTRY/<app>:<tag>" .
podman-remote push "$LOCAL_REGISTRY/<app>:<tag>"
```

- Socket: `${XDG_RUNTIME_DIR}/podman/podman.sock` (host) →
  `/run/podman/podman.sock` (agent, writable mount, no `:Z`). `setup-laptop.sh`
  enables `systemctl --user enable --now podman.socket` and smoke-tests
  `podman-remote info`.
- `CONTAINER_HOST=unix:///run/podman/podman.sock` is set in devbox compose.
- `devbox-agent` has `security_opt: label=disable` (host SELinux stays
  enforcing; agent needs to connect to host rootless socket; tradeoff in
  `AGENTS.md`).
- Build context is streamed from `/projects/<app>` to host podman; image is
  stored in host rootless podman storage. No source files are copied to
  testbox.
- Registry container `devbox-registry` is loopback-published on the host; it
  is managed by devbox compose (`bash setup-laptop.sh` starts it;
  `devbox/opencode-host.sh` auto-starts it).

### Host side (`setup-testbox.sh` image resolution order)

1. `APP_BUILD_CONTEXT` non-empty → host-side `podman build` from that context.
2. `APP_IMAGE=testbox-smoke:latest` → build the built-in smoke app.
3. `APP_IMAGE=localhost:${REGISTRY_PORT}/...` (or `127.0.0.1:...`) → pull from
   local registry, then recreate `testbox-app`.
4. Anything else → require the image to exist locally (`podman image exists`).

`testbox/.env` values (set on host):

| Variable | Meaning | Default |
|---|---|---|
| `APP_IMAGE` | Image ref to test | `testbox-smoke:latest` |
| `APP_BUILD_CONTEXT` | Optional source dir for host-side build | empty (registry workflow) |
| `APP_DOCKERFILE` | Dockerfile inside build context | `Dockerfile` |
| `APP_PORT` | App listen port inside container | `3000` |
| `TESTBOX_HOST_PORT` | Host/LAN published port | `8080` |
| `TESTBOX_HEALTH_PATH` | Health path polled on deploy | `/health` |
| `TEST_DB_USER` / `TEST_DB_PASSWORD` / `TEST_DB_NAME` | Test DB role/creds | `app_test` / `testpass` / `app_test` |

Registry port comes from `devbox/.env` `REGISTRY_PORT` (default `5000`); the
same value is used by devbox compose and testbox pull checks.

---

## 6. CI/CD mapping (how this becomes automated later)

The laptop workflow is the manual version of a pipeline. Stage mapping:

| Pipeline stage | Laptop manual command | Future CI (e.g. Gitea Actions on ProDesk) |
|---|---|---|
| Test/lint | run tests in devbox/agent | job on runner |
| Build image | `podman-remote build -t localhost:5000/<app>:<sha> .` | same build in CI |
| Publish artifact | `podman-remote push ...` | push tagged image to registry |
| Deploy to test | host `bash setup-testbox.sh` with `APP_IMAGE=<tag>` | runner pulls tag + recreates testbox/staging |
| Smoke check | script polls `/health` | pipeline step `curl /health` |
| Approval/promote | same tag pushed/used in PROD | manual gate → PROD deploy |

What is intentionally not on the laptop: CI runner, SCM webhooks, pipeline
files, automated promotion. Prod registry adds Caddy TLS + scoped push token;
image ref/health/env contract stays the same. Test credentials (`testpass`) and
smoke image never promote.

---

## 7. Promotion to PROD (future, same artifact)

1. Push the approved image tag to the ProDesk registry (behind Caddy TLS with
   robot token) instead of only the laptop local registry.
2. On CT 103: `docker pull <prod-registry>/<app>:<tag>` + compose up.
3. Point prod env at prod Postgres (`DATABASE_URL`); run migrations.
4. Verify via Cloudflare Tunnel public URL.

Never rebuild the image for promotion — promote the exact tested tag.

---

## 8. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `podman-remote: command not found` | devbox image not rebuilt after adding podman-remote | run `bash setup-laptop.sh` (rebuild image) |
| `podman-remote` cannot connect / permission denied | rootless socket inactive, socket relabeled `:Z`, or SELinux blocks `container_t` → `user_tmp_t` socket | `systemctl --user enable --now podman.socket`; ensure compose mounts socket **without `:Z`** and `agent` has `security_opt: [label=disable]` (recorded tradeoff in AGENTS.md); rerun `bash setup-laptop.sh` |
| `Cannot connect to Podman socket` / permission denied | socket unit inactive or mount wrong | `systemctl --user status podman.socket --no-pager`; `ls -l $XDG_RUNTIME_DIR/podman/podman.sock`; rerun `bash setup-laptop.sh` |
| push fails `connection refused` on `localhost:5000` | `devbox-registry` not up | `podman ps`; `bash setup-laptop.sh`; `curl http://127.0.0.1:5000/v2/` |
| registry reachable from LAN | wrong port binding | registry must bind `127.0.0.1:5000`, never `0.0.0.0` |
| `setup-testbox.sh` says registry unreachable | devbox not started/registry down | run `bash setup-laptop.sh`; check `podman logs devbox-registry` |
| `podman pull` TLS/HTTP error | local registry HTTP | script uses `--tls-verify=false` for loopback refs; confirm image ref is `localhost:<REGISTRY_PORT>/...` |
| health 503 / `database: down` | wrong creds, DB not ready, app ignores `DATABASE_URL` | `podman logs testbox-app`; `podman exec app-postgres psql -U app_test -d app_test -c 'select 1'`; verify app reads `DATABASE_URL` |
| LAN cannot reach `:8080` | firewalld / app binding | `sudo firewall-cmd --permanent --add-port=8080/tcp && sudo firewall-cmd --reload`; ensure app binds `0.0.0.0` |
| `APP_IMAGE ... not found` | wrong tag/ref or not pushed | `curl http://127.0.0.1:5000/v2/_catalog`; re-push tag from agent; use exact `localhost:5000/<app>:<tag>` |
| build sends huge context/slow | `.git`/`node_modules` in context | add `.dockerignore` |
| old app version runs after deploy | wrong `APP_IMAGE` tag in `testbox/.env` | check `podman inspect testbox-app --format '{{.ImageName}}'`; update tag; rerun `setup-testbox.sh` |
