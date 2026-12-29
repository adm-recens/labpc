# AGENTS.md — LabPC

LabPC is a private Linux host harness for a containerized opencode devbox, a
shared PostgreSQL container, a loopback registry, and an optional LAN testbox.
It is **not** a ProDesk/PROD deployment repository.

## Rules

- The user is the sole authority for remote Git operations. Never run
  `git push`, `gh pr create`, `gh release`, or any command that writes to a
  remote unless the user explicitly asks in the current message. Prefer
  printing the exact command. Local commits only when explicitly asked;
  never sign, rebase, or tag without instruction. If SSH/GPG signing is not
  configured, stop and point to `tools/git-setup.sh check`.
- Verify before writing: docs, live registry, JSON schema. A wrong config is
  worse than a slow config.
- Plan → verify → execute. Ask when ambiguous; do not guess.
- Plan mode is read-only. Wait for approval before writes.
- Prefer deletion over addition. No speculative abstractions or config.
- Keep secrets out of git. Only `CHANGE_ME_*` placeholders belong in templates.
- Never put `opencode.json` or `.opencode/` at the repo root: the host opencode
  would merge container-only paths and break. Config lives at
  `devbox/opencode.json` and is copied into the agent.
- `docs/archive/` is historical only. Do not read/execute it for current work.
- Do not commit unless the user explicitly asks.

## Current scope

- Fedora 40+, Debian 12+, Ubuntu 24.04+, Arch; systemd; rootless Podman.
- Latest stable LTS runtimes, latest stable libraries. `--update` refreshes;
  `--locked` builds from `.state/versions.lock`.
- Postgres major is pinned to existing `pgdata`; fresh installs use latest
  stable. Major upgrades require backup + dump/restore.
- Testbox keeps the multi-project engine; only `sampleapp` is built in.
- Keep all vendored skills/plugins; extras go under `devbox/extras/`.

## Layout

```
README.md  LICENSE  VERSION  CHANGELOG.md
install.sh  uninstall.sh  gc.sh
lib/{lifecycle,platform}.sh
tools/{resolve-versions,vendor-update,git-setup,selftest}.sh
.githooks/ pre-push
devbox/    Containerfile compose.yaml compose.file-logs.yaml opencode.json
           agents/ opencode-host.sh bin/{app-push,chrome-mcp} skills/ plugins/
           extras/ .env.example
testbox/   Containerfile compose.yaml compose.file-logs.yaml app/ apps/.env.example .env.example
docs/      architecture.md runbook.md troubleshooting.md security.md
           app-build-deploy-guide.md operations/git-push-setup.md
docs/archive/   prodesk/ farmerapp/ dev-history/   (historical, excluded)
```

## Commands

```bash
./install.sh                     # interactive install/update
./install.sh --dry-run
./install.sh --update            # latest packages + skills
./install.sh --versions
./install.sh --locked
./tools/git-setup.sh init|check|verify|push
./setup-testbox.sh --project sampleapp
./uninstall.sh [--purge]
```

## Runtime facts

- `devbox-agent` runs as the invoking UID/GID via `userns_mode: keep-id`; image
  build args must match.
- The agent mounts the host rootless Podman socket and uses
  `security_opt: [label=disable]`; the socket mount has no `:Z`. Host SELinux
  stays Enforcing. Treat the agent as having the host user's rootless Podman
  authority.
- Network: `labpc-net`; Postgres at `app-postgres:5432`; registry only
  `127.0.0.1:${REGISTRY_PORT:-5000}`.
- Persistent volumes: `pgdata`, `registrydata`, `opencodedata`,
  `opencodeconfig`, `opencodecache`; testbox uploads are external.
- The agent has Node 24+ LTS, Python 3, git, curl, gcc/make, and
  `podman-remote`. No pip/venv/Bun/Rust/Go/Java; durable tools belong in the
  Containerfile.
- opencode is V1: use `plugin` (singular). Native LSP is configured under `lsp`
  and the agent `lsp` tool needs `OPENCODE_EXPERIMENTAL_LSP_TOOL=1`.
- Subagents live in `devbox/agents/` and install into the config volume; never
  create a repo-root `.opencode/`.
- Parallel/background subagents are enabled (`OPENCODE_ENABLE_PARALLEL=1`,
  `OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS=1`); dispatch only independent,
  non-overlapping work.

## Git

- Conventional commit messages; verify `git status`/`git diff` before commit.
- LF enforced by `.gitattributes`; `.env` files are gitignored.
- Push from the host; the agent has no SSH key and `*git push*` is denied.
  When enabled by `tools/git-setup.sh init`, `.githooks/pre-push` requires an
  explicit confirmation token. Use `tools/git-setup.sh push`.
  See `docs/operations/git-push-setup.md`.
