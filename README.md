# LabPC

LabPC is a private, single-user Linux host harness for a containerized opencode
development environment, a shared PostgreSQL instance, a loopback container
registry, and an optional LAN testbox. It runs rootless Podman and is designed
for one trusted workstation, not a multi-tenant server.

Distribution is private; see [LICENSE](LICENSE). `docs/archive/` is historical
material only.

## Contents

- [What runs](#what-runs)
- [Requirements](#requirements)
- [Install](#install)
- [Verify the install](#verify-the-install)
- [Logging and audit](#logging-and-audit)
- [Git and push authority](#git-and-push-authority)
- [Daily workflow](#daily-workflow)
- [Testbox](#testbox)
- [Versions and updates](#versions-and-updates)
- [Configuration](#configuration)
- [Security](#security)
- [Troubleshooting](#troubleshooting)
- [Uninstall](#uninstall)
- [Repository layout](#repository-layout)
- [Documentation](#documentation)

## What runs

| Container | Role |
|---|---|
| `devbox-agent` | opencode, MCP servers, skills, plugins, and `podman-remote`. Runs as your UID/GID. |
| `app-postgres` | PostgreSQL for dev and test databases. Reachable only on `labpc-net`. |
| `devbox-registry` | Local image registry, published only on `127.0.0.1:${REGISTRY_PORT:-5000}`. |
| `testbox-sampleapp` | Optional LAN-exposed fixture proving image → registry → database → health. |

Persistent volumes: `devbox_pgdata`, `devbox_registrydata`,
`devbox_opencodedata`, `devbox_opencodeconfig`, `devbox_opencodecache`, and an
external uploads volume per testbox project.

The default opencode model is `openrouter/deepseek/deepseek-v4.1-flash-1017`;
change it in [`devbox/opencode.json`](devbox/opencode.json).

## Requirements

- Linux with systemd and rootless Podman.
- Fedora 40+, Debian 12+, Ubuntu 24.04+, or Arch (rolling).
- `x86_64` or `arm64`.
- A compose provider: `podman compose` or `podman-compose`.
- A normal non-root user with `sudo`.
- Network access at install time for base images and packages.

## Install

From the release archive:

```bash
tar xf labpc-0.1.0.tar.gz
cd labpc-0.1.0
./install.sh
```

From a clone:

```bash
git clone <private-repo-url> labpc
cd labpc
./install.sh
```

The wizard configures:

1. PostgreSQL user, database, generated password, and registry port.
2. Provider API keys (optionally reused from the host opencode `auth.json`).
3. `PROJECTS_DIR` (default `~/Projects`).
4. Devbox UID/GID (detected automatically).
5. Optional `sampleapp` testbox.
6. Logging profile (level, destination, audit trail).
7. Optional GitHub SSH + GPG signing and the push guard.

Non-interactive variants:

```bash
./install.sh --yes --with-testbox
./install.sh --dry-run                 # print the plan, change nothing
./install.sh --yes --no-testbox
```

Useful install flags:

```bash
./install.sh --log-level debug --log-dest both
./install.sh --no-audit
./install.sh --git-setup               # requires an interactive terminal
./install.sh --offline                 # cached image layers only
./install.sh --skip-verify
./install.sh --version
```

The first install builds the agent image and can take several minutes.

## Verify the install

```bash
podman ps
curl -fsS http://127.0.0.1:5000/v2/
podman exec devbox-agent opencode --version
podman exec devbox-agent podman-remote info
podman exec app-postgres pg_isready

cd ~/Projects && mkdir -p demo && cd demo && opencode --version
```

If the sampleapp is enabled:

```bash
curl -fsS http://127.0.0.1:8081/health
```

Full checks are in [docs/runbook.md](docs/runbook.md).

## Logging and audit

Installer and audit logs live in `~/.local/state/labpc/logs/` (directory
`0700`, files `0600`) by default:

| File | Contents |
|---|---|
| `labpc.log` | Human-readable lifecycle steps. |
| `audit.log` | JSONL record of mutations. Never contains secret values. |

Configure in `devbox/.env`:

| Variable | Values |
|---|---|
| `LABPC_LOG_LEVEL` | `quiet`, `info` (default), `debug`. |
| `LABPC_LOG_DEST` | `file` (default), `journald`, `both`, `off`. |
| `LABPC_LOG_DIR` | Blank resolves to `~/.local/state/labpc/logs`. |
| `LABPC_AUDIT` | `1` (default) or `0`. |
| `LABPC_LOG_MAX_SIZE` / `LABPC_LOG_MAX_FILES` | Rotation, default `1M` × `3`. |
| `LABPC_CONTAINER_LOG` | `journald` (default) or `json-file`. |
| `LABPC_CONTAINER_LOG_MAX_SIZE` / `LABPC_CONTAINER_LOG_MAX_FILES` | Caps for `json-file`, default `10m` × `3`. |

Examples:

```bash
LABPC_LOG_LEVEL=debug LABPC_LOG_DEST=both ./install.sh
grep '"event":"pg.pin"' ~/.local/state/labpc/logs/audit.log
```

Container logs use journald by default (`podman logs <name>`). Set
`LABPC_CONTAINER_LOG=json-file` for per-container capped files. To collect a
support bundle, see [docs/troubleshooting.md](docs/troubleshooting.md).

## Git and push authority

The user is the sole authority for remote Git operations. The agent has no SSH
or GPG keys and `*git push*` is denied in `devbox/opencode.json`. Push from the
host only.

```bash
./tools/git-setup.sh check      # readiness report
./tools/git-setup.sh init       # guided SSH + GPG + push guard
./tools/git-setup.sh init --yes # apply signing/hooks/remote without prompts
./tools/git-setup.sh verify     # sign test + SSH auth
./tools/git-setup.sh push       # review, confirm, push
```

`init` adds the public keys to GitHub only as printed instructions; it never
uploads them. Once enabled, `.githooks/pre-push` blocks raw `git push` unless
you use the wrapper or set `LABPC_PUSH_CONFIRM=1`.

See [docs/operations/git-push-setup.md](docs/operations/git-push-setup.md) for
SSH/GPG setup and troubleshooting.

## Daily workflow

`opencode` is installed on the host at `~/.local/bin/opencode` and maps:

- `~/Projects/<project>` → `/projects/<project>` in the agent;
- the LabPC repo → `/workspace`.

```bash
cd ~/Projects/myapp
opencode
```

Inside the agent, build and push an app image to the local registry and retire
old tags:

```bash
app-push 1.2.3        # or run with no tag to use the git short SHA
```

`app-push` keeps the last `APP_KEEP_TAGS` (default 3) tags per app. See
[docs/app-build-deploy-guide.md](docs/app-build-deploy-guide.md).

Database:

```bash
set -a; . devbox/.env; set +a
podman exec -it app-postgres psql -U "$PG_USER" -d "$PG_DB"
```

Registry:

```bash
curl -fsS http://127.0.0.1:5000/v2/_catalog
```

Maintenance:

```bash
./gc.sh report              # disk, images, volumes, registry catalog
./gc.sh images --apply      # prune unused images
./gc.sh registry --apply    # retire unpinned registry tags + offline GC
```

## Agents and navigation

Read-only subagents (`explore-nav`, `reviewer`, `verifier`, `design-review`)
install with the config. Navigation uses opencode's native `lsp` tool, backed by
baked-in TypeScript, Python, and Bash language servers:

```bash
podman exec devbox-agent opencode agent list
podman exec devbox-agent sh -c 'cd /workspace && opencode debug lsp symbols install'
podman exec devbox-agent opencode stats --days 7
```

Chromium is the browser MCP (chrome-devtools). The read-only `github` MCP is
disabled; enable it and set a read-only `GITHUB_TOKEN` in `devbox/.env` when
needed. Chromium can attach to a host Chrome via `CHROME_DEBUG_URL` (see
`./tools/chrome-live.sh`). Parallel/background subagents are enabled. See
[docs/runbook.md](docs/runbook.md).

## Testbox

```bash
./setup-testbox.sh
./setup-testbox.sh --project sampleapp
./setup-testbox.sh --fast
```

LAN URL: `http://<laptop-lan-ip>:8081/health`. The testbox creates one
database/role per project and one external uploads volume. Add a project with a
compose service and `<NAME>_*` variables; see [testbox/README.md](testbox/README.md).

## Versions and updates

LabPC builds from latest stable inputs and records the result in
`.state/versions.lock`.

```bash
./install.sh --versions          # current lock + resolved versions
./install.sh --update            # latest packages + skills, rebuild, verify
./install.sh --update-packages   # base images and npm packages only
./install.sh --update-skills     # refresh vendored skills/plugins
./install.sh --update-extras     # rebuild with devbox/extras
./install.sh --locked            # reproducible build from versions.lock
./install.sh --fast              # reuse cached package layers
```

Postgres is pinned to the existing `pgdata` major. Fresh installs use the
latest stable image (18+ layout); legacy volumes are detected and kept on their
pinned major. Major upgrades require an explicit backup and dump/restore.

Extra skills and plugins:

```bash
./install.sh --extra-skills /path/to/skills --extra-plugins /path/to/plugins
```

## Configuration

Secrets live only in gitignored files:

| File | Purpose |
|---|---|
| `devbox/.env` | Postgres, registry, projects, provider keys, logging. |
| `testbox/.env` | Testbox projects and per-project `<NAME>_*` settings. |
| `testbox/apps/<app>.env` | App runtime variables (no secrets/DATABASE_URL). |

Templates: [`devbox/.env.example`](devbox/.env.example) and
[`testbox/.env.example`](testbox/.env.example). Files are created with mode
`0600`; never commit them.

Lifecycle engines (normally called by `install.sh`):
`setup-laptop.sh` and `setup-testbox.sh`.

## Security

- Rootless Podman only; no root daemon.
- The agent mounts the host rootless Podman socket and runs with
  `security_opt: [label=disable]`; treat it as having your container authority.
- `app-postgres` is never published; the registry is loopback-only.
- Only `testbox-<app>` publishes an explicit LAN port.
- `devbox/.env`, `testbox/.env`, and app env files are `0600`.
- Installer/audit logs are `0700`/`0600` and secrets are scrubbed.
- Push from the host; the agent cannot push. The optional GitHub MCP is
  disabled and must use a read-only PAT.

Read [docs/security.md](docs/security.md), including the accepted risks, before
granting the agent access to the socket.

## Troubleshooting

- Registry down: `podman logs devbox-registry`.
- Postgres down: `podman logs app-postgres`.
- Sampleapp unhealthy: `podman logs testbox-sampleapp`.
- opencode `PermissionDenied` on its state volume: `./install.sh --fresh`.
- Agent socket denied: `systemctl --user enable --now podman.socket`.
- Postgres 18+ mount error: see [docs/troubleshooting.md](docs/troubleshooting.md).
- More: [docs/troubleshooting.md](docs/troubleshooting.md); logs in
  `~/.local/state/labpc/logs/`.

## Uninstall

```bash
./uninstall.sh              # containers/network/wrapper; keep data
./uninstall.sh --purge      # also volumes, images, env, and LabPC logs
./uninstall.sh --close-ports --disable-socket
```

`uninstall.sh` never touches `PROJECTS_DIR` or host opencode data.

## Repository layout

```
install.sh  uninstall.sh  gc.sh
lib/{lifecycle,platform}.sh
tools/{resolve-versions,vendor-update,git-setup,selftest,release}.sh
.githooks/pre-push
devbox/    Containerfile compose.yaml compose.file-logs.yaml opencode.json
           agents/ opencode-host.sh bin/{app-push,chrome-mcp} skills/ plugins/
           extras/ .env.example
testbox/   Containerfile compose.yaml compose.file-logs.yaml app/ apps/ .env.example
docs/      architecture.md runbook.md troubleshooting.md security.md
           app-build-deploy-guide.md operations/git-push-setup.md
docs/archive/   historical material (not part of the product)
```

## Documentation

| Document | Contents |
|---|---|
| [docs/architecture.md](docs/architecture.md) | Runtime topology, volumes, versions. |
| [docs/runbook.md](docs/runbook.md) | Install, verify, update, logs, recovery. |
| [docs/troubleshooting.md](docs/troubleshooting.md) | Symptoms and log collection. |
| [docs/security.md](docs/security.md) | Trust boundaries and accepted risks. |
| [docs/app-build-deploy-guide.md](docs/app-build-deploy-guide.md) | Source → image → registry → testbox. |
| [docs/operations/git-push-setup.md](docs/operations/git-push-setup.md) | SSH/GPG and push guard. |
| [testbox/README.md](testbox/README.md) | Adding testbox projects. |
| [devbox/README.md](devbox/README.md) | Devbox image and wrapper details. |
| [CHANGELOG.md](CHANGELOG.md) | Release notes. |

## Development

```bash
bash tools/selftest.sh
bash -n install.sh setup-laptop.sh setup-testbox.sh uninstall.sh \
  lib/lifecycle.sh lib/platform.sh tools/git-setup.sh tools/selftest.sh \
  tools/chrome-live.sh devbox/bin/chrome-mcp
python3 -m json.tool devbox/opencode.json >/dev/null
git diff --check
```

CI runs shell syntax, `shellcheck -S error`, the self-test, YAML/JSON
validation, and whitespace checks. Remote Git operations are user-only.
