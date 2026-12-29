# Security model

LabPC is a single-user development harness, not a hardened multi-tenant
platform.

## Trust boundary

`devbox-agent` mounts the host rootless Podman socket and runs with
`security_opt: label=disable` so it can build and push images through the host
Podman service. This means:

- The agent has the host user's rootless-container authority.
- Compromise of the agent is comparable to compromise of that user's Podman
  storage.
- Host SELinux stays Enforcing; only the agent has `label=disable`.
- The socket is mounted without `:Z` so the host socket is not relabeled.

Do not run untrusted plugins, skills, or project code in this agent.

## Secrets

- Real secrets live only in gitignored `devbox/.env`, `testbox/.env`, and
  `testbox/apps/<app>.env` (mode 0600).
- Compose files require explicit passwords; there are no `testpass` fallbacks.
- The installer can generate random database passwords.
- Never commit `.env` files, keys, or tokens. Only `CHANGE_ME_*` placeholders
  belong in templates.
- Installer & audit logs are stored at `~/.local/state/labpc/logs/` (0700 dir,
  0600 files). Secret values are scrubbed from all log and audit output; audit
  records only event names, never secret material.
- `.state/` and generated config are 0700 / 0600.
- Audit logs are same-user `0600` — tamper-evident by convention, not
  cryptographically signed.

## Network exposure

- `devbox-registry` binds `127.0.0.1` only.
- `app-postgres` is never published.
- Only `testbox-<app>` publishes a LAN port, explicitly declared per project.
- The registry is HTTP because it is loopback-only. Never expose it directly to
  the LAN.
- Firewall ports are opened per project; close them with
  `./uninstall.sh --close-ports`.

## Container isolation

- Rootless Podman only; no root daemon, no `docker` group.
- Testbox containers keep default SELinux/AppArmor confinement.
- Testbox apps run as non-root where the image supports it; uploads volumes are
  chowned to the declared container UID/GID.
- Podman images are pulled by immutable tag from the loopback registry.

## Host packages

LabPC installs missing dependencies only. It does not upgrade the host OS.
`./install.sh --update` updates the container stack and vendored skills, not
Fedora/Debian/Ubuntu/Arch system packages.

## Accepted risks

These are documented for transparency; they are acceptable on the single-user
LabPC host:

- The agent has the host user's rootless-Podman authority via the socket mount
  and `label=disable`. Compromise of the agent equals compromise of the user's
  container storage.
- The DB password appears briefly in `ps` during `podman exec … -v tpass=…`
  while databases are created (`ensure_db` in `setup-testbox.sh`). This is a
  single-user host and the exposure is momentary.
- The devbox Containerfile uses `curl … | bash` for NodeSource and fetches
  `opencode-ai@latest` / `superpowers@…#main`. Use `--locked` for reproducibility.
- The loopback registry (HTTP) has no authentication for its management API;
  any local process can delete images. On a single-user host this is the
  intended convenience.
- `.env` files are sourced as shell; they are 0600 and owned by the same
  user. Do not grant write to other users.
