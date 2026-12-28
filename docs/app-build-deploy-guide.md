# App build and test deployment

This guide covers the laptop loop only: source → dev run → local registry →
testbox. Production deployment is out of scope for this repository.

## Mental map

```
$PROJECTS_DIR/<app>  (host, mounted at /projects/<app> in devbox-agent)
        │ edit + test
        ▼
dev run: 127.0.0.1:<dev-port>     DB app_dev on app-postgres
        │ build + push immutable tag
        ▼
devbox-registry: localhost:5000/<app>:<tag>   (loopback only)
        │ setup-testbox.sh pulls + recreates
        ▼
testbox-<app>: http://<laptop-lan-ip>:<host-port>
        DB <app>_test on app-postgres
```

A built-in `sampleapp` proves the path without a real project.

## App contract

An app image must:

1. Be built from a Dockerfile in the project directory.
2. Listen on `0.0.0.0:${PORT:-3000}`.
3. Read `DATABASE_URL`.
4. Expose a health path returning 2xx (default `/health`).
5. Keep app env in gitignored `testbox/apps/<app>.env`; compose injects
   `DATABASE_URL` and `PORT`.
6. Exclude `.git`, `node_modules`, caches, and env files via `.dockerignore`.
7. Run migrations itself or via an explicit one-off step.

## Dev run

Inside `devbox-agent`:

```bash
cd /projects/<app>
podman-remote build -t "localhost/<app>:dev" .
podman-remote run --rm -p 127.0.0.1:3000:3000 \
  --network labpc-net \
  -e DATABASE_URL="$DATABASE_URL" \
  localhost/<app>:dev
```

Only loopback. Never publish dev runs to the LAN.

## Build and push

```bash
cd /projects/<app>
app-push 0.1.0        # APP_NAME=<repo> if the directory name differs
```

`app-push` builds and pushes `localhost:5000/<app>:<tag>` and keeps the last
three tags for that app. Use immutable tags (semver or git SHA). Verify:

```bash
curl -fsS http://127.0.0.1:5000/v2/_catalog
```

## Deploy to testbox

1. Add a `testbox-<app>` service to `testbox/compose.yaml`.
2. Add `<APP>_*` variables in `testbox/.env`:
   `IMAGE`, `PORT`, `HOST_PORT`, `HEALTH_PATH`, `DB_NAME`, `DB_USER`,
   `DB_PASSWORD`, `MEM`, `UID`, `GID`, optional `BUILD_CONTEXT`/`DOCKERFILE`.
3. Add the project name to `TESTBOX_PROJECTS`.
4. Put non-secret app env in `testbox/apps/<app>.env`.
5. Run:

```bash
./setup-testbox.sh --project <app>
```

The script creates the DB/role, builds or pulls the image, starts the container,
opens the firewall port, and polls the health path.

## Iterate and roll back

```bash
# build/push a new immutable tag
app-push 0.2.0

# update <APP>_IMAGE in testbox/.env to localhost:5000/<app>:0.2.0
./setup-testbox.sh --project <app>
```

Rollback is the same flow with the previous tag. Never mutate a tag.

## Databases

- Dev: `app_dev` (role configured in `devbox/.env`).
- Test: `<app>_test`, owned by `<app>_test`.
- Data persists in `pgdata`; redeploying a container does not migrate it.
- Reset one test DB intentionally:

```bash
set -a; . devbox/.env; set +a
podman exec app-postgres psql -U "$PG_USER" -d "$PG_DB" -c \
  'DROP DATABASE IF EXISTS <app>_test;'
./setup-testbox.sh --project <app>
```

## Garbage collection

```bash
bash gc.sh report
bash gc.sh images --apply
bash gc.sh registry --apply
```

`app-push` keeps the last three tags per app. `gc.sh` reclaims intermediate
layers and non-kept registry tags; it never touches data volumes.

## Sampleapp

```bash
./setup-testbox.sh --project sampleapp
curl -fsS http://127.0.0.1:8081/health
```

The sample app is a tiny Node/Postgres service used only to validate the
harness.
