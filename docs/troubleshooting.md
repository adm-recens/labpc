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

## Sampleapp health fails

```bash
podman logs testbox-sampleapp
podman exec app-postgres psql -U sampleapp_test -d sampleapp_test -c 'select 1'
```

Check `testbox/.env` credentials and that `app-postgres` is healthy.

## Available updates or versions

```bash
./install.sh --versions
./install.sh --update
```

`--fast` reuses cached package layers and may not install the newest packages.
