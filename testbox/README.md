# Testbox

LAN-exposed application hosting on the LabPC laptop. One compose service per
project on `labpc-net`, sharing `app-postgres` and the loopback registry.

The built-in `sampleapp` is the only default service. It validates the full
image → registry → database → health path without requiring a real project.

## Run

```bash
./install.sh --with-testbox
# or
./setup-testbox.sh --project sampleapp
```

```bash
curl -fsS http://127.0.0.1:8081/health
curl -fsS http://<laptop-lan-ip>:8081/health
podman exec devbox-agent sh -c 'curl -fsS http://testbox-sampleapp:3000/health'
```

`setup-testbox.sh` validates the devbox, creates the project DB/role, builds or
pulls the image, creates and chowns the uploads volume, starts the service,
opens the declared firewall port, and polls the health path.

## Env contract

`testbox/.env` (gitignored), one block per project:

| Variable | Meaning |
|---|---|
| `TESTBOX_PROJECTS` | space-separated project names |
| `<NAME>_IMAGE` | image tag to run |
| `<NAME>_PORT` | container listen port (default 3000) |
| `<NAME>_HOST_PORT` | unique LAN host port |
| `<NAME>_HEALTH_PATH` | health path polled by the script |
| `<NAME>_DB_NAME` / `_DB_USER` / `_DB_PASSWORD` | project DB and owner |
| `<NAME>_MEM` | memory limit |
| `<NAME>_UID` / `<NAME>_GID` | container user for uploads ownership |
| `<NAME>_UPLOADS_VOLUME` | optional external volume name |
| `<NAME>_BUILD_CONTEXT` / `_DOCKERFILE` | optional host-side build |

App runtime env lives in gitignored `testbox/apps/<name>.env` (mode 0600).
`DATABASE_URL` and `PORT` are injected by compose; never put secrets there.

## Add a project

1. Add a `testbox-<name>` service to `testbox/compose.yaml` using
   `${<NAME>_IMAGE}`, `env_file: apps/<name>.env`, `DATABASE_URL`, ports,
   an external uploads volume, `mem_limit`, and `labpc-net`.
2. Add `<NAME>_*` variables and append the name to `TESTBOX_PROJECTS`.
3. Add env values to `testbox/apps/<name>.env`.
4. Run `./setup-testbox.sh --project <name>`.

## Rollback

Set `<NAME>_IMAGE` to an older immutable tag and rerun the script. Never
rebuild a tag you intend to roll back to.

## Security

- Only `testbox-<app>` is LAN-published.
- Registry is loopback-only; `app-postgres` is never published.
- Secrets live only in gitignored env files (mode 0600).
- Rootless Podman; SELinux/AppArmor confinement; default-deny firewall.
- Images come from the loopback registry by immutable tag.

## GC

`app-push` keeps the last three tags per app. Run `bash gc.sh report` and
`bash gc.sh images|registry --apply` on the host; it never touches data volumes.

See [../docs/app-build-deploy-guide.md](../docs/app-build-deploy-guide.md).
