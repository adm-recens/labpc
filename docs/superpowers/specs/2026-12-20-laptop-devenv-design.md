# Laptop Dev Environment — Design Document

- **Date:** 2026-12-20 (revised after config-schema + package forensics)
- **Status:** Approved design, pre-implementation
- **Host:** Fedora laptop (12 GB RAM, `admin` user, Zed IDE installed)
- **Scope:** Self-contained containerized-opencode development environment + containerized Postgres, with the full host skill set available (advertised lean).

---

## 1. Goals

1. **Containerized opencode dev loop** on the Fedora laptop using **rootless podman**.
2. Isolate the agent (opencode + MCP servers) from the host filesystem/keys while still able to drive image builds.
3. Wire three stdio MCP servers: Filesystem, Postgres, chrome-devtools. (Git is native to opencode — no separate git MCP.)
4. Provide a local **containerized PostgreSQL 16 sidecar** (official `postgres:16` image, service-name networking).
5. Make the **full host skill set** available inside the devbox — mounted read-only, advertise only the engineering subset.
6. Document (not wire) the promotion path to the ProDesk private registry + Gitea.

Non-goals (deferred): CI, Gitea-in-devbox, remote dev, Kubernetes, application code, MCP gateway, email/alerting.

---

## 2. Component Architecture

```
Fedora laptop (rootless podman, SELinux enforcing)
├── devbox agent container
│     ├── /workspace             ← repo bind-mount (rw)
│     ├── /run/podman/podman.sock ← $XDG_RUNTIME_DIR/podman/podman.sock (ro)
│     ├── /skills/*              ← skill roots bind-mount (ro)
│     ├── plugins (superpowers, caveman, graphify) — baked into image
│     └── MCPs (stdio, spawned by opencode):
│           Filesystem, Postgres, chrome-devtools
├── app test stack            containers built on-demand by devbox via podman
└── postgres sidecar container (official postgres:16, shared compose network)
```

- Both containers share a podman-compose **network**, so the agent reaches
  Postgres by **service name** `postgres` (not `127.0.0.1` — each container has
  its own network namespace under rootless podman-compose).
- **No chromium container.** The chrome-devtools MCP launches its own
  Chrome-for-Testing browser inside the agent (`--headless`) on demand.

---

## 3. MCP Servers (all stdio, maintained packages)

| MCP | Package | Notes |
|-----|---------|-------|
| Filesystem | `@modelcontextprotocol/server-filesystem` | scoped to `/workspace`; requires **Node 24+** |
| Postgres | `postgres-mcp` (llm-graph) | connects via `DATABASE_URL` env |
| chrome-devtools | `chrome-devtools-mcp@latest` | `--headless --no-usage-statistics`; self-launches Chrome-for-Testing |

- **Git is NOT a separate MCP** — opencode has native git tools.
- The archived `@modelcontextprotocol/server-postgres` and `server-git` are **not used** (deprecated/archived).

Declared in `devbox/opencode.json` under `mcp.servers`, each `type: "local"`.

---

## 4. Browser Placement (corrected)

No separate chromium container. `chrome-devtools-mcp` bundles puppeteer and
downloads/manages **Chrome for Testing** itself. The agent runs it with
`--headless`. First use downloads the browser (~150 MB) inside the agent
container; subsequent runs reuse the cache. (This replaced the earlier
"chromium sidecar on `:9222`" plan — the MCP does not connect to an external
browser by default.)

---

## 5. PostgreSQL (official postgres:16 sidecar)

- Service `postgres`, image `docker.io/library/postgres:16`, managed by its own
  entrypoint (no hand-rolled initdb/sed bootstrap).
- Dev role/db via `POSTGRES_USER/POSTGRES_PASSWORD/POSTGRES_DB` from `.env`.
- Persistent named volume `pgdata` (survives `down`; destroyed only on `down -v`).
- Healthcheck `pg_isready`.
- Agent reaches it at `postgres:5432`; `DATABASE_URL` exported to the agent as
  `postgresql://${PG_USER}:${PG_PASSWORD}@postgres:5432/${PG_DB}`.

---

## 6. Skill Transfer (mount all, advertise lean)

Mount every skill root read-only into the devbox:

| Host path | Container path |
|-----------|----------------|
| `~/.config/opencode/skills` | `/skills/home` |
| `~/.config/opencode/vendors/ecc/skills` | `/skills/ecc` |
| `~/.config/opencode/vendors/ponytail/skills` | `/skills/ponytail` |
| `~/.config/opencode/vendors/open-design/skills` | `/skills/open-design` |
| superpowers skills | (self-registered by plugin — NOT mounted) |

- `devbox/opencode.json` `skills` array lists **only the engineering/process/UI subset** to advertise. Full set (1,245 skills, ~34 MB) remains loadable by explicit id.
- **superpowers** skills auto-register via its plugin (no manual mount/listing).

### Plugins

Consumed via the `plugins` array (plural — current schema; `plugin` singular is deprecated):
- `superpowers` — `npm install superpowers@git+https://github.com/obra/superpowers.git`, referenced at `/root/.config/opencode/node_modules/superpowers`.
- `caveman` — copied from `~/.config/opencode/plugins/caveman/`; needs **both** `caveman.js` (renamed `plugin.js`) **and** sibling `caveman-config.cjs`.
- `graphify.js` — copied verbatim; standalone single-file plugin.

---

## 7. Repo Layout (project `recensinc`)

```
devbox/
├── Containerfile            agent image (Node 24 + git + toolchain + opencode + plugins)
├── compose.yaml             agent + postgres (service-name network)
├── opencode.json            skills array + plugins + mcp.servers + model
├── .env.example             PG + registry placeholders
├── .gitignore               ignores .env
├── plugins/                 caveman.js, caveman-config.cjs, graphify.js
└── README.md                run + smoke test + promotion hook
setup-laptop.sh              one-shot bootstrap (podman, subuid, plugins, build, start)
```

---

## 8. Resource Guard (12 GB)

- Agent ~2 GB + Chrome-for-Testing download cache; Postgres sidecar ~200 MB idle;
  app test stack on-demand. Browser launches only when chrome-devtools is used.

---

## 9. Promotion Hook (documented, not wired)

Documented in `devbox/README.md` + `.env.example`: `podman login` → build → push
→ ProDesk CT 103 pull + compose up. Filled when the ProDesk is live.

---

## 10. Out of Scope

No CI, no Gitea-in-devbox, no remote dev, no Kubernetes, no application code, no MCP gateway, no email/alerting, no SELinux-permissive relaxation.