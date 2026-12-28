# Runbook

Host-only operations. Run as your normal user, never as root and never inside
`devbox-agent`.

## First install

```bash
git clone <private-repo-url> labpc
cd labpc
./install.sh
```

The installer detects the distro, installs missing dependencies, configures
`devbox/.env` and `testbox/.env`, builds the devbox image, starts the stack,
and verifies it. Use `./install.sh --dry-run` first if you want to inspect
the plan.

## Verify

```bash
podman ps
podman exec devbox-agent opencode --version
podman exec devbox-agent podman-remote info
set -a; . devbox/.env; set +a
podman exec app-postgres psql -U "$PG_USER" -d "$PG_DB" -c 'select 1'
curl -fsS http://127.0.0.1:5000/v2/
systemctl --user status podman.socket --no-pager
```

If the sampleapp is enabled:

```bash
curl -fsS http://127.0.0.1:8081/health
curl -fsS http://<laptop-lan-ip>:8081/health
podman exec devbox-agent sh -c 'curl -fsS http://testbox-sampleapp:3000/health'
```

Host wrapper:

```bash
cd ~/Projects/demo
opencode --version
```

## Update

```bash
./install.sh --versions          # current + resolved versions
./install.sh --update            # latest packages + skills, rebuild, verify
./install.sh --update-packages   # packages only
./install.sh --update-skills     # re-vendor upstream skills
./install.sh --locked            # reproducible build from versions.lock
```

Updates preserve `pgdata`, `registrydata`, testbox uploads, and opencode
sessions. Use `--fresh` to drop sessions/config/cache or `--clean` to erase all
LabPC data.

## Fresh / clean reinstall

```bash
./install.sh --fresh    # keep DB/registry/uploads; remove sessions/config/cache
./install.sh --clean    # remove all LabPC data (requires --yes --force)
```

If opencode reports `PermissionDenied` on its log path, the state volume is
stale or owned by another UID/GID:

```bash
./install.sh --fresh
```

## Uninstall

```bash
./uninstall.sh              # containers/network/wrapper; keep data
./uninstall.sh --purge      # volumes, images, env files too
./uninstall.sh --close-ports --disable-socket  # optional host cleanup
```

Back up anything you need before `--purge`. `uninstall.sh` never touches
`PROJECTS_DIR` or host opencode data.

## Testbox project

```bash
./setup-testbox.sh --project sampleapp
./setup-testbox.sh --fast
```

Add a real project by adding a compose service and `<NAME>_*` variables. See
[../testbox/README.md](../testbox/README.md).

## Recovery

- Registry down: `podman logs devbox-registry`; rerun `./install.sh`.
- Postgres down: `podman logs app-postgres`; rerun `./install.sh`.
- Agent socket denied: `systemctl --user enable --now podman.socket`; confirm
  the agent has `label=disable` and the socket mount has no `:Z`.
- Stale image after update: `./install.sh --update`.
- More: [troubleshooting.md](troubleshooting.md).
