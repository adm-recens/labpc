# Architecture

LabPC is a single-host harness for developing and testing containerized
applications with opencode. It has no production zone and no remote control
plane.

## Runtime topology

```
Fedora/Debian/Ubuntu/Arch host (rootless Podman)
└── podman network: labpc-net
    ├── devbox-agent       opencode + MCPs + podman-remote
    ├── app-postgres       PostgreSQL (dev/test DBs; never published)
    ├── devbox-registry    registry (127.0.0.1:5000 only)
    └── testbox-<app>      optional LAN-exposed test containers
```

Only `testbox-<app>` publishes a LAN port. `app-postgres` is reachable only on
`labpc-net` as `app-postgres:5432`. Registry access is loopback-only and HTTP.

## Devbox

`devbox-agent` runs as the invoking UID/GID through `userns_mode: keep-id`.
The image is built with matching `DEVBOX_UID`/`DEVBOX_GID` build args, so named
volumes and host bind mounts stay writable.

Persistent volumes:

| Volume | Contents |
|---|---|
| `pgdata` | PostgreSQL data |
| `registrydata` | local registry blobs |
| `opencodedata` | opencode sessions/auth/DB |
| `opencodeconfig` | opencode config |
| `opencodecache` | Chrome/Puppeteer cache |

Host bind mounts:

- LabPC repo → `/workspace`
- `PROJECTS_DIR` → `/projects`

The host wrapper at `~/.local/bin/opencode` maps host paths into the container
and starts stopped containers.

## Testbox

The testbox keeps a generic multi-project compose engine. The only built-in
service is `testbox-sampleapp`; add a project with a compose block and
`<NAME>_*` variables. Each project gets:

- one container `testbox-<app>`;
- one database `<app>_test` and owning least-privilege role;
- one external uploads volume `testbox-uploads-<app>`;
- one explicit LAN host port.

`setup-testbox.sh` creates the DB/role, builds or pulls the image, chowns the
uploads volume to the app UID/GID, starts the service, opens the declared port,
and polls the health path.

## Versions

- Base images and libraries resolve to latest stable at build time.
- Node and testbox runtime use latest stable LTS.
- `tools/resolve-versions.sh` produces `.state/resolved.env`.
- After a successful build, `.state/versions.lock` records the resolved build
  inputs and image metadata.
- `--locked` builds from the lock; `--update` resolves and rebuilds.
- Postgres major is pinned to existing `pgdata`; fresh installs use latest
  stable. The 18+ image uses a versioned `/<major>/docker` subdirectory
  within the volume; legacy volumes (17 and earlier, data at the root) are
  detected and kept on their pinned major with the `/var/lib/postgresql/data`
  mount target. Major upgrades require an explicit backup and dump/restore.

## Skills, plugins, extras

All vendored skills and plugins under `devbox/skills/` and `devbox/plugins/`
are baked into the image. `devbox/extras/skills/` and `devbox/extras/plugins/`
are user-controlled, gitignored, and merged into the generated container
config by `install.sh` without editing `devbox/opencode.json`.

Extra plugins execute code inside the agent; only add trusted sources.

## Agents and code navigation

opencode runs as V1 (`1.19.6`); use the V1 `plugin`, `permission`, and `agent`
keys. LSP is disabled unless configured, so `devbox/opencode.json` defines the
`lsp` servers and the image bakes `typescript-language-server`, `typescript`,
`pyright`, and `bash-language-server`. The agent-facing `lsp` tool is
experimental and is enabled with `OPENCODE_EXPERIMENTAL_LSP_TOOL=1`; automatic
server downloads are disabled with `OPENCODE_DISABLE_LSP_DOWNLOAD=true`.

`devbox/agents/*.md` defines read-only `explore-nav`, `reviewer`, `verifier`,
and `design-review` subagents. `setup-laptop.sh` copies them into
`~/.config/opencode/agents/` in the `opencodeconfig` volume.

Chromium is the browser MCP (chrome-devtools). The `github` MCP (remote,
read-only PAT) stays disabled by default. Chromium can attach to a host Chrome
via `CHROME_DEBUG_URL`.

Parallel subagents are enabled with `OPENCODE_ENABLE_PARALLEL=1` and
`OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS=1`. The primary agent dispatches
independent work through the `task` tool with `background=true`; the custom
subagents are leaves (`task` denied), so they cannot fan out further.

## Security boundaries

See [security.md](security.md). The agent holds a writable host rootless
Podman socket and runs with `label=disable`; treat the agent as having the
host user's rootless-container authority.
