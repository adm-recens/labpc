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

## Git and push

Remote operations are user-only. The agent has no SSH/GPG keys and `git push`
is denied; push from the host.

```bash
./tools/git-setup.sh check     # readiness report
./tools/git-setup.sh init      # guided SSH + GPG + push guard
./tools/git-setup.sh verify    # sign test + ssh auth
./tools/git-setup.sh push      # review, confirm, push
```

Once `core.hooksPath` is enabled by `init`, the `.githooks/pre-push` guard
blocks raw `git push`; the wrapper asks for explicit confirmation. See
[operations/git-push-setup.md](operations/git-push-setup.md).

## Self-test

```bash
bash tools/selftest.sh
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

## Logs

Installer & audit logs go to `~/.local/state/labpc/logs/` (`0700` dir, `0600`
files) by default. Customise with `LABPC_LOG_LEVEL`, `LABPC_LOG_DEST`,
`LABPC_LOG_DIR`, `LABPC_AUDIT`, and rotation limits in `devbox/.env`.

| File | Contents |
|---|---|
| `labpc.log` | Human-readable lifecycle steps |
| `audit.log` | JSONL machine record of mutations, no secret values |

Levels: `quiet` (warnings+errors), `info` (steps), `debug` (commands).
Destinations: `file`, `journald`, `both`, `off`.

```bash
LABPC_LOG_LEVEL=debug LABPC_LOG_DEST=both ./install.sh
grep '"event":"pg.pin"' ~/.local/state/labpc/logs/audit.log
```

Container logs use the host's `journald` driver by default (`podman logs`).
Opt-in to per-container capped files via `LABPC_CONTAINER_LOG=json-file` in
`devbox/.env`. Collect a support bundle:

```bash
LABPC_LOG_LEVEL=debug ./install.sh > install.out 2>&1
cp -a ~/.local/state/labpc/logs support-bundle/
podman logs devbox-agent > support-bundle/agent.log
```
