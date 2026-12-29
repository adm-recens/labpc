# Devbox

Containerized opencode with MCP servers, skills, plugins, and `podman-remote`.
Start it with `./install.sh`; this directory holds the image and compose
definition.

## Layout

| File | Purpose |
|---|---|
| `Containerfile` | UBI9 + latest LTS Node + opencode + MCPs + skills/plugins |
| `compose.yaml` | agent + app-postgres + devbox-registry on `labpc-net` |
| `opencode.json` | base opencode config (skills, plugins, MCPs, model, lsp) |
| `agents/` | read-only subagent markdown installed into the config volume |
| `opencode-host.sh` | host wrapper installed at `~/.local/bin/opencode` |
| `bin/` | `app-push` and `chrome-mcp` helpers |
| `skills/` | vendored curated skills and licenses |
| `plugins/` | caveman and superpowers plugin |
| `extras/` | optional user skills/plugins (gitignored contents) |
| `.env.example` | config template |

## Run

```bash
./install.sh
podman exec -it devbox-agent bash
cd ~/Projects/<project> && opencode
```

The wrapper maps `PROJECTS_DIR` to `/projects` and the LabPC repo to
`/workspace`, starts stopped containers, then runs opencode in the agent.

## Verify

```bash
podman exec devbox-agent opencode --version
podman exec devbox-agent podman-remote info
curl -fsS http://127.0.0.1:5000/v2/
podman exec devbox-agent sh -c 'cd /workspace && timeout 60 opencode run --print-logs "reply OK"'
```

## Update

```bash
./install.sh --update            # latest packages + skills, rebuild
./install.sh --update-packages   # latest packages only
./install.sh --update-skills     # refresh vendored skills
./install.sh --versions
./install.sh --locked            # reproducible build
```

The image defaults to latest stable LTS Node and latest stable npm packages.
`--fast` reuses cached layers and may not install the newest packages.

## Session data

Named volumes:

- `opencodedata` — sessions, auth, logs, `opencode.db`
- `opencodeconfig` — opencode config
- `opencodecache` — Chrome/Puppeteer cache
- `pgdata` — PostgreSQL
- `registrydata` — local registry

Deleting volumes wipes the corresponding data. Project files live under
`PROJECTS_DIR` on the host and are not in volumes.

## Skills and plugins

All vendored skills and plugins are baked into the image. Extra skills/plugins
can be placed in `devbox/extras/skills/` and `devbox/extras/plugins/`; the
installer merges them into the generated container config. Extra plugins run
arbitrary code; only use trusted sources.

See `skills/ATTRIBUTION.md` for sources and licenses.

## Agents and optional MCPs

`agents/` defines `explore-nav`, `reviewer`, `verifier`, and `design-review`
subagents. They install to `~/.config/opencode/agents/` with the config.

opencode V1 reads `plugin` (singular). Language servers
(`typescript-language-server`, `typescript`, `pyright-langserver`,
`bash-language-server`) are baked in and mapped under `lsp`. The agent `lsp`
tool is experimental and enabled with `OPENCODE_EXPERIMENTAL_LSP_TOOL=1`.

Chromium is the browser MCP (chrome-devtools). The `github` MCP is disabled;
enable it with `"enabled": true` and a read-only `GITHUB_TOKEN`.

## Services

| Service | Role |
|---|---|
| `devbox-agent` | opencode + MCPs + podman-remote |
| `app-postgres` | shared PostgreSQL (dev/test DBs) |
| `devbox-registry` | loopback-only registry |

`app-postgres` and `devbox-registry` are reachable by service name on
`labpc-net`. The registry publishes only `127.0.0.1:${REGISTRY_PORT:-5000}`.

## Troubleshooting

See [../docs/troubleshooting.md](../docs/troubleshooting.md) and
[../docs/security.md](../docs/security.md).
