# Testbox — Multi-Project Application Hosting Mimic

Testbox runs **one container per project** on the Fedora laptop the way
production runs them (containerized, env-driven, network-reachable, backed by
PostgreSQL), using **loose test controls** so apps can be exercised from other
LAN devices before promotion to the ProDesk PROD zone.

Projects share infrastructure but are isolated at runtime:

- one shared **`app-postgres`** container, **one DB + owning role per project**;
- one shared **`devbox-registry`** (local, `127.0.0.1:5000`, loopback only);
- one shared podman network **`labpc-net`**;
- one LAN-published container per project: `testbox-<app>`.

Plan: `docs/superpowers/plans/2026-12-28-multi-project-testbed.md`.
Build/deploy mental map: `docs/app-build-deploy-guide.md`.

## Architecture

```
Fedora laptop (rootless podman, SELinux enforcing)
└── podman network: labpc-net
    ├── devbox-agent          opencode + MCPs (no LAN app exposure)
    ├── devbox-registry       registry:2  (127.0.0.1:5000 only)
    ├── app-postgres          postgres:16 (per-project DB + role)
    ├── testbox-farmerapp     LAN 0.0.0.0:8080 → :3000  DB app_test
    └── testbox-smoke         LAN 0.0.0.0:8081 → :3000  DB smoke_test
```

## Fresh run

Requires devbox already set up (`bash setup-laptop.sh` creates `app-postgres`,
`devbox-registry`, `labpc-net`).

```bash
cd ~/labpc
cp testbox/.env.example testbox/.env   # set TESTBOX_PROJECTS + per-project vars
bash setup-testbox.sh                  # all projects
bash setup-testbox.sh --project smoke  # just one
```

`setup-testbox.sh` is idempotent: validates devbox, creates each project's
DB/role, builds/pulls its image, recreates `testbox-<app>`, opens the firewalld
port, and polls the health path from the host.

## Verify

```bash
curl -sS http://127.0.0.1:8080/healthz        # farmerapp
curl -sS http://127.0.0.1:8081/health         # smoke
curl -sS http://<laptop-lan-ip>:8080/healthz
podman exec devbox-agent sh -c 'curl -fsS http://testbox-smoke:3000/health'
podman ps --format '{{.Names}} {{.Status}}'
curl -fsS http://127.0.0.1:5000/v2/_catalog   # registry (loopback)
```

## Env contract

`testbox/.env` (gitignored) — one block per project, `<NAME>_*` (upper-case):

| Variable | Meaning |
|----------|---------|
| `TESTBOX_PROJECTS` | space-separated project names (maps to `testbox-<name>`) |
| `<NAME>_IMAGE` | image tag to run (registry ref recommended) |
| `<NAME>_PORT` | container listen port (default 3000) |
| `<NAME>_HOST_PORT` | LAN host port (unique per project) |
| `<NAME>_HEALTH_PATH` | health path polled by the script |
| `<NAME>_DB_NAME` / `_DB_USER` / `_DB_PASSWORD` | per-project DB + owning role |
| `<NAME>_MEM` | container memory cap (protect the 12 GB laptop) |
| `<NAME>_BUILD_CONTEXT` / `_DOCKERFILE` | optional host-side build |

App-specific runtime env lives in gitignored `testbox/apps/<name>.env`
(template `apps/.env.example`). `DATABASE_URL`/`PORT` are injected by compose;
never put secrets there, never commit them.

Apps must listen on `0.0.0.0:${PORT}` and honor `DATABASE_URL`.

## Add a project

1. Add a service block to `testbox/compose.yaml`:
   `testbox-<name>` with `image: ${<NAME>_IMAGE}`, `env_file: apps/<name>.env`,
   `DATABASE_URL` to `app-postgres`, `ports: 0.0.0.0:${<NAME>_HOST_PORT}:...`,
   a per-app volume, `mem_limit`, `networks: [labpc-net]`.
2. Add `<NAME>_*` vars + append the name to `TESTBOX_PROJECTS` in `testbox/.env`.
3. `bash setup-testbox.sh --project <name>`.

## Rollback / promotion

Set `<NAME>_IMAGE` to an older immutable tag and re-run the script. The same
tested tag is the promotion artifact; PROD uses a TLS/token registry. Never
rebuild for promotion — promote the exact tested tag.

## Security rules (non-negotiable)

- Per project: own container, own DB + **least-privilege owning role** (no
  SUPERUSER/CREATEROLE, no cross-project DB access).
- Only `testbox-<app>` is LAN-published. Registry stays loopback; `app-postgres`
  is never published; app containers join only `labpc-net`.
- Secrets only in gitignored `testbox/.env` and `testbox/apps/<name>.env`
  (chmod 600); never in compose, images, git, or logs.
- Rootless podman; SELinux Enforcing; app containers keep default confinement.
- Images from the loopback registry by immutable tag; `--tls-verify=false` only
  for `127.0.0.1`/`localhost`. Default-deny firewall; open only declared ports.

## Garbage collection

**Per app, on each build/push (agent):** `app-push` (`devbox/bin/app-push`)
records the tag, pushes it, and keeps only the last 3 tags for that app —
deleting older **local images** and **registry tags**. This is inherited by any
project; override the repo name with `APP_NAME=<repo>` when the directory name
differs (e.g. `farmer-erp` -> `farmerapp`).

**Global sweep (host):** intermediate build layers and registry layer blobs
can only be reclaimed globally, so run `gc.sh` occasionally; it never touches
data volumes:

```bash
bash gc.sh report             # disk, pinned tags, registry tags, volumes
bash gc.sh images --apply     # reclaim unused/intermediate images
bash gc.sh registry --apply   # retire non-kept tags + offline registry GC
bash gc.sh all --apply
```

Registry keep-set = every `<NAME>_IMAGE` tag in `testbox/.env` + `GC_KEEP_TAGS`.
Tag deletion requires `REGISTRY_STORAGE_DELETE_ENABLED=true`
(`devbox/compose.yaml`; recreate the registry once). Registry GC stops the
registry briefly, runs `garbage-collect` (dry-run then real), and restarts it.
