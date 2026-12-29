# Changelog

All notable changes to LabPC are recorded here. The format follows
Keep a Changelog; versions use semantic versioning.

## [Unreleased]

### Added
- Read-only subagents (`explore-nav`, `reviewer`, `verifier`, `design-review`)
  in `devbox/agents/`, installed into the config volume.
- Native LSP configuration for TypeScript, Python, and Bash, with the language
  servers baked into the image.
- Chromium browser MCP enabled (chrome-devtools); Playwright/Firefox removed.
  The `github` MCP (read-only PAT) stays disabled.
- Chromium live-attach via `CHROME_DEBUG_URL` and `tools/chrome-live.sh`.
- Parallel and background subagents enabled, so the primary agent can dispatch
  independent work concurrently.
- `design-review` saves screenshots into the project; docs cover image paste,
  headless browser output, and the no-host-browser boundary.
- File + journald installer logging with configurable level, destination,
  rotation, and secret scrubbing (`lib/lifecycle.sh`).
- JSONL audit trail (mutations, no secret values) at `~/.local/state/labpc/logs/`.
- Optional per-container capped file logging (`json-file`) via compose
  override files (`devbox/compose.file-logs.yaml`, `testbox/…`).
- Git authority helper (`tools/git-setup.sh`) with SSH + GPG guided setup,
  verification, and an explicit-confirmation push wrapper.
- `.githooks/pre-push` guard blocking raw `git push` without user token.
- OpenCode permission deny `*git push*` in `devbox/opencode.json`.
- `AGENTS.md` rule: user is the sole authority for remote Git operations.
- `tools/selftest.sh` for logging and push-guard self-tests.

### Changed
- `setup-laptop.sh` installs `devbox/agents/` and accepts `--agents-dir`.
- Destructive shell and database commands now prompt; remote writes stay denied.
- `tools/resolve-versions.sh` pins the LSP versions.
- Removed the dead `graphify` plugin; `caveman` now defaults to off.
- Postgres volume mount keyed by layout: fresh/18+ uses
  `/var/lib/postgresql`; legacy volumes (<18) stay on `/var/lib/postgresql/data`
  with major pinning.
- `setup-laptop.sh` waits for Postgres readiness after compose up.
- `setup-testbox.sh` waits for Postgres before creating databases, shows logs
  on failure.
- `install.sh` promotes logging config and Git setup near the end of the
  wizard.
- `.env.example` documents all new logging and container-log keys.
- `.state/` and generated config tightened to `0700`/`0600`.
- Temp provider-key file is now trap-cleaned on any exit.
- Docs refreshed: runbook logs, troubleshooting 18+ error and log bundle,
  security accepted risks, git-push-setup helper + GPG.
- Default devbox model is `openrouter/deepseek/deepseek-v4.1-flash-1017`.

### Fixed
- `devbox/opencode.json` used `plugins` (plural), which opencode V1 ignores;
  switched to `plugin` so caveman and superpowers load. Caveman defaults to
  off; enable it with `/caveman full`.
- Fresh installs no longer fail when `postgres:latest` resolves to 18+ (the
  image rejected the legacy `/var/lib/postgresql/data` mount). The layout is
  now detected and the mount/pinned major adapt automatically.
- The sampleapp step no longer aborts with a misleading "run ./install.sh"
  when Postgres is down; it waits for readiness and prints the DB logs.
- Log level filtering and `--log-*` flag precedence over `.env`.
- `uninstall.sh --purge` only removes a LabPC-shaped log directory.
- `tools/git-setup.sh` readiness checks no longer invert success and failure
  (the push wrapper and pre-push hook now allow valid pushes and block
  incomplete signing config).
- `tools/git-setup.sh init` prompts render on the terminal directly and a
  `--yes` mode configures signing, hooks, and remote without prompting; GPG
  listing is non-interactive.

## [0.1.0] - 2026-12-28

### Added
- Cross-distro installer (`install.sh`) and uninstaller (`uninstall.sh`) for
  Fedora, Debian/Ubuntu, and Arch on systemd with rootless Podman.
- Interactive setup for credentials, provider keys, projects directory,
  devbox, registry, database, and the optional sampleapp testbox.
- Latest-stable dependency resolution with `--update`, `--update-packages`,
  `--update-skills`, `--versions`, and `--locked`.
- Dynamic devbox UID/GID via container build args; writability probe for
  opencode state volumes.
- Built-in `sampleapp` testbox fixture replacing the retired farmerapp
  fixture; multi-project compose engine retained.
- Optional extra skills/plugins under `devbox/extras/`.
- Minimal CI for shell syntax, shellcheck, and JSON validation.

### Changed
- LabPC is now the only supported product. ProDesk/PROD/LAB material moved to
  `docs/archive/prodesk/`; farmerapp-specific material moved to
  `docs/archive/farmerapp/`.
- Active documentation consolidated into README, architecture, runbook,
  troubleshooting, security, and the app deployment guide.
- Compose files require explicit secrets; weak test-password fallbacks removed.
- Postgres major is pinned to the existing `pgdata` major; fresh installs use
  the latest stable image.
- Vendored skills refreshed from upstream latest; skill test fixtures are
  excluded from the image and release archive.
