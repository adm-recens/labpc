# LabPC

LabPC is a private, Fedora/Debian/Ubuntu/Arch host harness for a containerized
opencode development environment, a shared PostgreSQL instance, a local
container registry, and an optional LAN testbox. It is intended for a single
trusted Linux workstation.

Distribution is private: see [LICENSE](LICENSE). Historical design material is
kept in `docs/archive/` but is not part of the product.

## What you get

- `devbox-agent` — opencode, MCP servers, skills, plugins, and
  `podman-remote` in a rootless container.
- `app-postgres` — PostgreSQL for dev and test databases, never LAN-published.
- `devbox-registry` — loopback-only local registry at `127.0.0.1:5000`.
- `testbox-sampleapp` — optional LAN-exposed fixture proving image → registry →
  database → health flow.
- Host `opencode` wrapper that maps `~/Projects/<project>` into the agent.

## Requirements

- Linux with systemd and rootless Podman.
- Supported: Fedora 40+, Debian 12+, Ubuntu 24.04+, Arch (rolling).
- `x86_64` or `arm64`.
- Compose provider available as `podman compose` or `podman-compose`.
- Network access at install time for base images and latest packages.
- A normal non-root user with `sudo`.

## Install

```bash
tar xf labpc-0.1.0.tar.gz
cd labpc-0.1.0
./install.sh
```

Or from a clone:

```bash
git clone <private-repo-url> labpc
cd labpc
./install.sh
```

The wizard configures:

1. PostgreSQL user/database/password and registry port.
2. Provider API keys (optionally reused from host opencode).
3. `PROJECTS_DIR` (default `~/Projects`).
4. Devbox UID/GID (detected automatically).
5. Optional `sampleapp` testbox.
6. Logging profile (level, destination, audit trail).
7. Optional GitHub SSH + GPG signing (push guard).

Non-interactive:

```bash
./install.sh --yes --with-testbox
```

Use `./install.sh --dry-run` to inspect the plan first.

## Release archive

```bash
# after committing the release tree
tools/release.sh
# dist/labpc-0.1.0.tar.gz + .sha256
```

`git archive` honors `.gitattributes` export-ignore, so historical docs,
AGENTS.md, and CI files are excluded.

## Verify

```bash
podman ps
curl -fsS http://127.0.0.1:5000/v2/
podman exec devbox-agent opencode --version
podman exec devbox-agent podman-remote info
cd ~/Projects && mkdir -p demo && cd demo && opencode --version
curl -fsS http://127.0.0.1:8081/health
```

Full checks, logs, and audit: [docs/runbook.md](docs/runbook.md). Architecture:
[docs/architecture.md](docs/architecture.md). Git push setup:
[docs/operations/git-push-setup.md](docs/operations/git-push-setup.md).

## Versions and updates

LabPC defaults to the latest stable LTS runtimes and latest stable libraries.
It records what it built in `.state/versions.lock`.

```bash
./install.sh --versions          # show current and resolved versions
./install.sh --update            # latest packages + skills, rebuild, verify
./install.sh --update-packages   # latest base images and npm packages
./install.sh --update-skills     # refresh vendored skill snapshots
./install.sh --update-extras     # rebuild with devbox/extras
./install.sh --locked            # reproducible build from versions.lock
./install.sh --fast              # allow cached package layers
```

Postgres major upgrades are explicit: existing `pgdata` keeps its Postgres
major. Back up and migrate with dump/restore before changing it.

Extra skills/plugins:

```bash
./install.sh --extra-skills /path/to/skills --extra-plugins /path/to/plugins
```

## Testbox

```bash
./setup-testbox.sh                 # deploy sampleapp
./setup-testbox.sh --project sampleapp
```

LAN URL: `http://<laptop-lan-ip>:8081/health`. Add a real project by adding a
compose block and `<NAME>_*` variables; see [testbox/README.md](testbox/README.md).

## Development workflow

See [docs/app-build-deploy-guide.md](docs/app-build-deploy-guide.md) for the
source → image → local registry → testbox loop.

## Uninstall

```bash
./uninstall.sh              # remove containers/network/wrapper, keep data
./uninstall.sh --purge      # also remove volumes, images, and .env files
```

See [docs/security.md](docs/security.md) before granting the agent access to a
host podman socket.

## Security

Review secrets/SELinux/Podman trust boundaries in
[docs/security.md](docs/security.md). Never commit `.env` files or provider
keys.
