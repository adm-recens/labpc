# Troubleshooting

## `opencode` is not found on the host

`~/.local/bin` must be on `PATH`. Check `ls -l ~/.local/bin/opencode`; rerun
`./install.sh`.

## `PermissionDenied .../opencode/log/opencode.log`

The opencode state volume is stale or has the wrong UID/GID. Run:

```bash
./install.sh --fresh
```

The devbox image is now built with the invoking UID/GID, so a fresh state volume
matches automatically.

## `cwd not mounted in devbox`

The wrapper only accepts paths under `PROJECTS_DIR` (default `~/Projects`) or
the LabPC repo. Move the project or change `PROJECTS_DIR` in `devbox/.env` and
rerun `./install.sh`.

## `podman-remote` cannot connect

```bash
systemctl --user enable --now podman.socket
podman exec devbox-agent podman-remote info
```

The socket mount must not use `:Z`, and `devbox-agent` must keep
`security_opt: [label=disable]`.

## Registry connection refused

```bash
podman ps
podman logs devbox-registry
curl -fsS http://127.0.0.1:5000/v2/
./install.sh --update-packages
```

## Postgres fails to start after changing versions

`pgdata` is pinned to its original Postgres major. Do not change it silently.
Back up and restore through the new major:

```bash
set -a; . devbox/.env; set +a
podman exec app-postgres pg_dumpall -U "$PG_USER" > /tmp/labpc-pg.sql
./install.sh --clean
./install.sh
podman exec -i app-postgres psql -U "$PG_USER" -d postgres < /tmp/labpc-pg.sql
```

## Provider model errors

`OPENROUTER_API_KEY` is empty or wrong. Set it in `devbox/.env` or run
`opencode auth login` inside the agent; then rerun `./install.sh`.

## Chrome devtools first run is slow

Chrome-for-Testing downloads once on first browser use and is cached in the
`opencodecache` volume. Confirm outbound HTTPS from the agent.

## Plugins do not load

opencode V1 reads `plugin` (singular), not `plugins`. Check the resolved config:

```bash
podman exec devbox-agent opencode debug config | grep -A3 '"plugin"'
```

If it is empty, fix `devbox/opencode.json` and rerun `./install.sh`.

## LSP returns no symbols

LSP is disabled unless the `lsp` block exists in `devbox/opencode.json`. The
agent-facing `lsp` tool is experimental and needs
`OPENCODE_EXPERIMENTAL_LSP_TOOL=1` in the container environment. Check the
binaries and config:

```bash
podman exec devbox-agent sh -c 'command -v typescript-language-server pyright-langserver bash-language-server'
podman exec devbox-agent opencode debug config | grep -A3 '"lsp"'
```

Rebuild with `./install.sh --update-packages` after changing the Containerfile.

## Agent cannot see my Chromium browser

Live Chromium mode needs `CHROME_DEBUG_URL` in `devbox/.env` and a re-run of
`./install.sh`. From the agent:

```bash
podman exec devbox-agent curl -fsS http://host.containers.internal:9222/json/version
```

If that fails, Chrome is not listening on a reachable address. Start it with
`CHROME_DEBUG_BIND=0.0.0.0 ./tools/chrome-live.sh`, allow the port from the
podman subnet, and use a dedicated profile.

## `opencode debug config` shows credentials

That command resolves environment values, including the Postgres URL. Do not
paste its output into issues or logs without redacting the password.

## Sampleapp health fails

```bash
podman logs testbox-sampleapp
podman exec app-postgres psql -U sampleapp_test -d sampleapp_test -c 'select 1'
```

Check `testbox/.env` credentials and that `app-postgres` is healthy.

## Postgres 18+ mount error

The Postgres 18+ Docker image changed its data-directory layout. If you see
`Error: in 18+, these Docker images are configured to store database data`
and `there appears to be PostgreSQL data in: /var/lib/postgresql/data`:

LabPC now detects the layout and adapts the mount accordingly. This should
not appear on a fresh install. If it does:

```bash
podman rm -f app-postgres
podman volume prune -f
./install.sh
```

## Collecting logs for support

```bash
LABPC_LOG_LEVEL=debug ./install.sh > install.out 2>&1
cp -a ~/.local/state/labpc/logs support-bundle/
podman logs devbox-agent    > support-bundle/agent.log
podman logs app-postgres    > support-bundle/pg.log
podman logs devbox-registry > support-bundle/registry.log
podman ps > support-bundle/ps.out
podman images > support-bundle/images.out
```

## Available updates or versions

```bash
./install.sh --versions
./install.sh --update
```

`--fast` reuses cached package layers and may not install the newest packages.
