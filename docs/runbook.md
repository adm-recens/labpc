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

## Agents and optional MCPs

Subagents install with the config:

```bash
podman exec devbox-agent opencode agent list
podman exec devbox-agent sh -c 'cd /workspace && opencode debug lsp symbols install'
podman exec devbox-agent opencode stats --days 7
```

The agent `lsp` tool is enabled with `OPENCODE_EXPERIMENTAL_LSP_TOOL=1`; LSP
servers are declared under `lsp`, and automatic downloads are disabled because
the servers are baked into the image.

Parallel subagents are enabled. Ask the primary agent to dispatch independent
work, or call `task` with `background=true`. Use it only for non-overlapping
tasks (separate files or read-only reviews); the custom subagents cannot launch
more subagents. The TUI also exposes a "Background subagents" command.

`caveman` now loads (V1 `plugin` key) but defaults to off. Enable it with
`/caveman full` when you want trimmed prose.

Chromium is the only browser MCP: chrome-devtools. The `github` MCP stays
disabled; enable it and put a read-only fine-grained `GITHUB_TOKEN` in
`devbox/.env` when needed.

`opencode debug config` prints the Postgres URL including its password. Treat
its output as secret and redact it before sharing.

### Browser and screenshots

The agent has no host display and no host browser. chrome-devtools runs headless
Chromium for browsing, screenshots, Lighthouse, and performance audits. Testbox
containers have no browser.

Headless is not blind: the browser tools return screenshots, accessibility
snapshots, DOM, console/network output, and Lighthouse results to the agent. The
configured model accepts image attachments. To keep a screenshot for yourself,
write it into the project (for example `.labpc/screenshots/…`); `design-review`
does this by default.

You can also attach your own images:

```bash
opencode run -f shot.png "match this layout"
```

In the TUI, paste an image or PDF into the prompt; unsupported files are
rejected.

### Live Chromium: you drive, the agent guides

To show live Chromium actions, run Chrome on the host and let the agent attach
over CDP. The app can be a testbox app (`http://127.0.0.1:8081`) or a host dev
server.

```bash
CHROME_DEBUG_BIND=0.0.0.0 ./tools/chrome-live.sh   # container-reachable CDP
# then in devbox/.env:
#   CHROME_DEBUG_URL=http://host.containers.internal:9222
./install.sh                           # recreate the agent with the new env
```

Verify from the agent, then drive the browser yourself:

```bash
podman exec devbox-agent curl -fsS http://host.containers.internal:9222/json/version
```

With `CHROME_DEBUG_URL` set, chrome-devtools attaches to your tabs; the wrapper
resolves `host.containers.internal` to its IP because Chrome rejects hostname
`Host` headers. Unset it and re-run `./install.sh` to return to headless.
Security: use a dedicated profile and restrict port 9222 to the podman subnet;
CDP grants full control of that browser. The helper binds loopback by default;
`CHROME_DEBUG_BIND=0.0.0.0` is what makes it reachable from the container.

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
