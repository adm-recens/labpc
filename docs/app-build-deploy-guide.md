# App Build & Deployment Guide (Laptop Dev → Multi-Project Testbed → Future Prod)

This guide explains how an application moves through the laptop environments:
where the source lives, where the image goes, which database it uses, and how
iterations and rollbacks work. Multiple projects coexist on the testbed, each in
its own container, sharing the local registry and PostgreSQL.

> Scope: Fedora laptop, rootless podman, loose test controls. The laptop local
> registry is loopback-only, HTTP, no auth/TLS — laptop-test-only. Production
> promotion (ProDesk) will use a TLS + scoped-token registry and an app-store
> front door (direction: `docs/superpowers/specs/2026-12-28-app-store-design.md`).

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
  URL:  http://127.0.0.1:<dev-port>     DB: app_dev on app-postgres
        │
        │  when a version is ready: build image + push immutable tag
        ▼
LOCAL REGISTRY (loopback only, persisted in `registrydata`)
  URL:  http://127.0.0.1:5000/v2/
  ref:  localhost:5000/<app>:<tag>
        │
        │  host runs setup-testbox.sh --project <app>
        │  (adds/uses one testbox-<app> service, pulls the tag, creates <app>_test)
        ▼
TESTBED (LAN exposed, loose controls; N projects coexist)
  container: testbox-<app>   URL: http://<laptop-lan-ip>:<host-port>
  DB:        <app>_test on app-postgres (farmerapp keeps app_test)
        │
        │  later: same image tag pushed to PROD registry
        ▼
PRODESK PROD (future app store)
  registry with Caddy TLS + scoped push token -> per-project containers
  edge: Cloudflare Tunnel -> Caddy -> subscribed app; DBs in prod Postgres
```

### Three separate things

1. **Source code** — lives on the Fedora host under `PROJECTS_DIR`
   (default `~/Projects`, mounted as `/projects` inside devbox-agent). It is
   never copied into testbox. The agent edits it; the host sees changes
   immediately.
2. **Image artifact** — built from source; stored in host rootless podman;
   pushed by tag to `localhost:5000/<app>:<tag>`. Testbox runs the **pulled
   image**, not the source directory.
3. **Database** — one shared container `app-postgres`, one DB + owning role per
   project:
   - Dev: `app_dev` (role `admin`).
   - Test: `<app>_test` (role `<app>_test`); `farmerapp` retains the older
     `app_test` DB to avoid data loss.
   Data persists across redeploys. Projects never share tables/data.

### Containers and networks

| Component | Role | Network / exposure |
|---|---|---|
| `devbox-agent` | opencode + MCPs + `podman-remote` | `labpc-net`; no app exposure; host podman socket mounted |
| `devbox-registry` | local `registry:2` | `labpc-net`; published `127.0.0.1:${REGISTRY_PORT:-5000}` only |
| `app-postgres` | `postgres:16` | `labpc-net`; DNS `app-postgres:5432`; never published |
| `testbox-<app>` | one tested app image per project | `labpc-net`; LAN `0.0.0.0:<host-port>` → container `<port>` |

`podman-remote` inside `devbox-agent` talks to the host rootless podman service
through `/run/podman/podman.sock`. The agent builds from `/projects/<app>`; the
client streams the build context to the host podman service, so the image lands
in the **host** rootless storage. Pushing `localhost:5000/...` is performed by
the host podman service, reaching the registry's loopback port.

---

## 2. App contract (required before testbox can run it)

Every app must satisfy:

1. **Dockerfile** in the app project directory (default `Dockerfile`; override
   with `<NAME>_DOCKERFILE`).
2. **Listen on `0.0.0.0:${PORT:-3000}`** — do not bind `127.0.0.1` inside the
   container; testbox publishes `<NAME>_PORT`.
3. **Honor `DATABASE_URL`** — testbox injects
   `postgresql://<app>_test:<password>@app-postgres:5432/<app>_test`. Never
   hardcode a DB host or the dev DB.
4. **Health endpoint** — e.g. `/health` or `/healthz` returning 2xx when app +
   DB are OK (set `<NAME>_HEALTH_PATH`). `setup-testbox.sh` polls it from the
   host.
5. **App-specific env** — put non-secret/default values in gitignored
   `testbox/apps/<app>.env`. Do not put `DATABASE_URL` there; compose injects
   it. Secrets stay out of git.
6. **Ignore noise in build context** — add `.dockerignore` excluding `.git`,
   `node_modules`, `.venv`, caches, local env files.
7. **Migrations** — testbed does not auto-migrate. Run migrations from the app
   entrypoint against `DATABASE_URL`, or a one-off command before/after deploy.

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

Dev is laptop-local only (`127.0.0.1:3000`); never publish dev apps to LAN.

### 3.2 Build and push test version (agent)

```bash
cd /projects/notes-app
app-push 0.1.0        # APP_NAME=<repo> if dir name differs (e.g. farmer-erp -> farmerapp)
```

`app-push` builds + pushes `$LOCAL_REGISTRY/notes-app:0.1.0`, then applies
per-app hygiene: keeps the last 3 deployed tags in a gitignored state file and
removes older **local images** and **registry tags** for this app. Raw
`podman-remote build/push` still works but skips that hygiene.

`LOCAL_REGISTRY` defaults to `localhost:5000`. Use immutable tags (`0.1.0`,
git short SHA); avoid `latest` for traceability. Confirm on the host:

```bash
curl -s http://127.0.0.1:5000/v2/_catalog   # → {"repositories":["notes-app", ...]}
```

### 3.3 Deploy to the testbed (Fedora host)

1. Add a service block to `testbox/compose.yaml` (`testbox-notes`), modeled on
   the existing `testbox-farmerapp`/`testbox-smoke` blocks: `image:
   ${NOTES_IMAGE}`, `env_file: apps/notes.env`, `DATABASE_URL` to
   `notes_test`, `ports: 0.0.0.0:${NOTES_HOST_PORT}:${NOTES_PORT}`, a per-app
   uploads volume, `mem_limit`, `networks: [labpc-net]`.
2. Add vars to `testbox/.env` and append `notes` to `TESTBOX_PROJECTS`:

```dotenv
TESTBOX_PROJECTS="farmerapp smoke notes"
NOTES_IMAGE=localhost:5000/notes-app:0.1.0
NOTES_PORT=3000
NOTES_HOST_PORT=8082
NOTES_HEALTH_PATH=/health
NOTES_DB_NAME=notes_test
NOTES_DB_USER=notes_test
NOTES_DB_PASSWORD=<test-only-password>
NOTES_MEM=512m
```

3. Create the app env file from the template and deploy:

```bash
cd ~/labpc
cp testbox/apps/.env.example testbox/apps/notes.env   # then edit non-secrets
bash setup-testbox.sh --project notes
```

The script verifies `app-postgres`, `labpc-net`, registry `/v2/`; creates the
`notes_test` role/DB (least privilege); pulls `localhost:5000/notes-app:0.1.0`
(`--tls-verify=false`, loopback only); recreates `testbox-notes`; opens the
firewalld port; polls `/health`.

Verify from laptop and LAN device:

```bash
curl -s http://127.0.0.1:8082/health
curl -s http://<laptop-lan-ip>:8082/health
```

From devbox-agent (shared network):

```bash
curl -fsS http://testbox-notes:3000/health
```

---

## 4. Iteration: v0.2.0 after more development

```text
edit in devbox-agent → test dev (127.0.0.1, app_dev)
  → app-push 0.2.0   (build + push, keeps last 3 tags for this app)
  → update NOTES_IMAGE in testbox/.env
  → bash setup-testbox.sh --project notes   (pull + recreate + health)
  → test LAN URL again
```

Other projects keep running while one project is redeployed. The last 3 tags
remain in the registry for rollback. Each project's DB persists across
redeploys. Intermediate build layers/registry blobs are reclaimed by an
occasional host `gc.sh images|registry --apply`.

### Rollback (no rebuild)

```dotenv
NOTES_IMAGE=localhost:5000/notes-app:0.1.0
```

```bash
bash setup-testbox.sh --project notes
```

### Reset one project's test DB (example)

```bash
podman stop testbox-notes
podman exec app-postgres psql -U admin -d app_dev -c \
  "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='notes_test' AND pid<>pg_backend_pid();"
podman exec app-postgres psql -U admin -d app_dev -c 'DROP DATABASE IF EXISTS notes_test;'
bash setup-testbox.sh --project notes
```

(`app_dev` and other projects are untouched.)

### Migrations

- **Preferred:** app entrypoint runs idempotent migrations on startup using
  `DATABASE_URL` (works identically in test/prod). New tag = code + migration.
- **Manual:** run a one-off migration command against the project DB before
  redeploying; verify health, then redeploy.
- Rollback caveat: rolling back the image does not revert schema migrations.

---

## 5. Build & deployment mechanics reference

### Agent side (`devbox-agent`)

```bash
podman-remote version
echo "$LOCAL_REGISTRY"               # localhost:5000
# primary per-app path (build + push + keep last 3 tags for this app):
app-push <tag>
# raw fallback (no hygiene):
podman-remote build -t "$LOCAL_REGISTRY/<app>:<tag>" .
podman-remote push "$LOCAL_REGISTRY/<app>:<tag>"
```

- Socket: `${XDG_RUNTIME_DIR}/podman/podman.sock` (host) →
  `/run/podman/podman.sock` (agent, writable mount, no `:Z`).
- `CONTAINER_HOST=unix:///run/podman/podman.sock` is set in devbox compose.
- `devbox-agent` has `security_opt: label=disable` (host SELinux stays
  enforcing; tradeoff in `AGENTS.md`). App containers keep default confinement.
- Registry `devbox-registry` is loopback-published; managed by devbox compose.

### Host side (`setup-testbox.sh` per-project image resolution)

For each project `<NAME>`:

1. `<NAME>_BUILD_CONTEXT` non-empty → host-side `podman build` from it.
2. `<NAME>_IMAGE=testbox-smoke:latest` → build the built-in smoke app.
3. `<NAME>_IMAGE=localhost:${REGISTRY_PORT}/...` → pull from local registry.
4. Anything else → require the image to exist locally.

`testbox/.env` values (one block per project):

| Variable | Meaning | Default |
|---|---|---|
| `TESTBOX_PROJECTS` | space-separated project names | (required) |
| `<NAME>_IMAGE` | image ref to test | `testbox-smoke:latest` (smoke) |
| `<NAME>_BUILD_CONTEXT` | optional source dir for host-side build | empty |
| `<NAME>_DOCKERFILE` | Dockerfile inside build context | `Dockerfile` |
| `<NAME>_PORT` | app listen port inside container | `3000` |
| `<NAME>_HOST_PORT` | host/LAN published port (unique) | `8080` (farmerapp) |
| `<NAME>_HEALTH_PATH` | health path polled on deploy | `/health` |
| `<NAME>_DB_NAME` / `_DB_USER` / `_DB_PASSWORD` | per-project DB + role | required |
| `<NAME>_MEM` | container memory cap | `1g` (farmerapp) |

Registry port comes from `devbox/.env` `REGISTRY_PORT` (default `5000`).

---

## 6. CI/CD mapping (how this becomes automated later)

| Pipeline stage | Laptop manual command | Future CI (e.g. Gitea Actions on ProDesk) |
|---|---|---|
| Test/lint | run tests in devbox/agent | job on runner |
| Build image | `podman-remote build -t localhost:5000/<app>:<sha> .` | same build in CI |
| Publish artifact | `podman-remote push ...` | push tagged image to registry |
| Deploy to test | `bash setup-testbox.sh --project <app>` with `<NAME>_IMAGE=<tag>` | runner pulls tag + recreates `testbox-<app>` |
| Smoke check | script polls `<NAME>_HEALTH_PATH` | pipeline step curl |
| Approval/promote | same tag pushed/used in PROD app store | manual gate → PROD deploy |

Intentionally not on the laptop: CI runner, SCM webhooks, pipeline files,
automated promotion. Test credentials (`testpass`) and smoke image never promote.

---

## 7. Promotion to PROD (future app store, same artifact)

1. Push the approved image tag to the ProDesk registry (Caddy TLS + scoped
   robot token) instead of only the laptop local registry.
2. Deploy the same tag as a per-project prod container (CT 103 or dedicated CT).
3. Point it at a prod Postgres DB for that project; run migrations.
4. Gate access via the app-store portal/subscription layer; verify over the
   Cloudflare Tunnel public URL.

Direction: `docs/superpowers/specs/2026-12-28-app-store-design.md`.
Never rebuild the image for promotion — promote the exact tested tag.

---

## 8. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `podman-remote: command not found` | devbox image not rebuilt after adding podman-remote | run `bash setup-laptop.sh` |
| `podman-remote` cannot connect / permission denied | rootless socket inactive, relabeled `:Z`, or SELinux blocks the socket | `systemctl --user enable --now podman.socket`; keep socket mount without `:Z` + agent `security_opt: [label=disable]`; rerun `setup-laptop.sh` |
| push fails `connection refused` on `localhost:5000` | `devbox-registry` not up | `podman ps`; `bash setup-laptop.sh`; `curl http://127.0.0.1:5000/v2/` |
| registry reachable from LAN | wrong port binding | registry must bind `127.0.0.1:5000`, never `0.0.0.0` |
| `setup-testbox.sh` says registry unreachable | devbox not started/registry down | run `bash setup-laptop.sh`; check `podman logs devbox-registry` |
| `podman pull` TLS/HTTP error | local registry HTTP | script uses `--tls-verify=false` for loopback refs; confirm `localhost:<REGISTRY_PORT>/...` |
| health 503 / `database: down` | wrong creds, DB not ready, app ignores `DATABASE_URL` | `podman logs testbox-<app>`; `podman exec app-postgres psql -U <app>_test -d <app>_test -c 'select 1'` |
| LAN cannot reach `<host-port>` | firewalld / app binding | `sudo firewall-cmd --permanent --add-port=<host-port>/tcp && sudo firewall-cmd --reload`; app must bind `0.0.0.0` |
| `<NAME>_IMAGE ... not found` | wrong tag/ref or not pushed | `curl http://127.0.0.1:5000/v2/_catalog`; re-push tag; use exact `localhost:5000/<app>:<tag>` |
| old app version runs after deploy | stale `<NAME>_IMAGE` | `podman inspect testbox-<app> --format '{{.ImageName}}'`; update tag; rerun `setup-testbox.sh --project <app>` |
| duplicate host port error | two projects share `<NAME>_HOST_PORT` | give each project a unique host port |
| `testbox-uploads` external volume missing | fresh host | `setup-testbox.sh` creates it; or `podman volume create testbox-uploads` |
