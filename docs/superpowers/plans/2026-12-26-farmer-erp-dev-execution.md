# Farmer ERP Dev/Test Execution Plan (labpc devbox)

- **Status:** In progress (updated 2026-12-26) — completed through Prompt 3
  (farmer-erp Plans P1–P4); next is Prompt 4 (Plan P5)
- **Application repo:** `https://github.com/adm-recens/farmer-erp.git` on
  `build/v1`, host path `~/Projects/farmer-erp`, container path
  `/projects/farmer-erp`
- **Environment:** labpc devbox-agent + app-postgres + devbox-registry +
  testbox (`docs/superpowers/plans/2026-12-20-laptop-devenv.md`,
  `docs/superpowers/plans/2026-12-26-testbox.md`)
- **Operator guides:** `devbox/README.md`, `docs/app-build-deploy-guide.md`

**Goal:** build and verify the real farmer-erp application (voucher
digitization + plug-and-play Farmer ERP) on the laptop dev/test stack, then
package a testbox-deployable image. Farmer-erp owns its own spec, plans,
requirements, task packets, and canonical `docs/execution/state.json`; this
document tracks orchestration, environment adaptations, prompt sequence, and
progress.

## Execution contract (farmer-erp repo)

- Implementation branch: `build/v1`; `main` holds specs/plans only. Never
  implement on `main`; merge only after Plan 5 + whole-branch review + human
  approval.
- Controller never implements app code. Strict serial tasks: fresh implementer
  -> fresh reviewer -> fix loop -> state/journal commit
  (`docs(exec): complete <ID>`). Task commits end with `[<TASK_ID>]`.
- Canonical state: `docs/execution/state.json` + `journal/` + `reviews/`.
  On recovery, reconcile git vs state per `docs/execution/PROTOCOL.md` §9.
- 29 tasks: P1 foundation (11), P2 vouchers domain/API (4), P3 AI extraction
  (3), P4 frontend PWA (7), P5 hardening/release (4).
- Secrets never in prompts, logs, reports, state, or commits. `devbox/.env`
  and `testbox/app.env` are gitignored.

## Devbox runtime adapter (farmer-erp D-011)

Farmer-erp packets assume host Docker Compose v2.24+. The devbox agent has no
Docker CLI/Compose; it has Node 24/npm/git, `podman-remote` to the host
rootless podman socket, shared Postgres (`app-postgres:5432`), and network
`labpc-net`. D-011 records the adaptation:

- Keep all Dockerfiles, compose files, `nginx.conf`, `.env.example`, and
  devcontainer files as required deliverables for portable Docker hosts.
- Tools command mapping: `docker compose -f docker-compose.tools.yml run --rm
  node <args>` -> `npm <args>` from repo root; `--entrypoint node node
  tools/agent/<script>.mjs` -> `node tools/agent/<script>.mjs`.
- Tests: create/use dedicated database `farmer_test` on `app-postgres`; derive
  `TEST_DATABASE_URL` from `$DATABASE_URL` by replacing the DB name (never
  print/commit credentials; never touch `app_dev`/`app_test`). Run `npm ci
  --no-audit --no-fund` then `npm test` with `NODE_ENV=test`,
  `AI_PROVIDER=fake`, `MIGRATIONS_ROOT=$PWD`,
  `UPLOAD_DIR=$PWD/.tmp-test-uploads`, `TEST_DATABASE_URL` set.
- Container proofs: `podman-remote build` with `Dockerfile.api`/
  `Dockerfile.web`; local dev containers publish only `127.0.0.1`, join
  `labpc-net`, use `DATABASE_URL` pointing at `app-postgres`; never publish
  `0.0.0.0`. Agent-local Node/Vite on `127.0.0.1` is allowed for fast checks.
- Unexecuted Compose checks must be reported verbatim as concerns; never fake
  evidence.

## Preflight fixes completed (2026-12-26)

- `2f06591` — enable host user `podman.socket` in `setup-laptop.sh` and
  smoke-test `podman exec devbox-agent podman-remote info`; `devbox-agent`
  uses `security_opt: label=disable` and mounts the socket without `:Z`
  (host SELinux stays Enforcing; tradeoff recorded in AGENTS.md).
- `8452423` — forward `GEMINI_API_KEY` from gitignored `devbox/.env` into
  `devbox-agent` via `devbox/compose.yaml` + `setup-laptop.sh`.
- Controller model: DeepSeek V4.1 Flash, pinned
  `openrouter/deepseek/deepseek-v4.1-flash-1017` (set as devbox default or
  pass `--model`); verify subagents do not fall back to another model.
- Repo clone checked out to `build/v1`; repo-local git identity configured
  inside agent (`podman exec -w /projects/farmer-erp devbox-agent git config
  user.name/user.email`).
- Prompt delivery: write prompts to `~/Projects/_prompts/*.md` (visible in
  agent as `/projects/_prompts/*.md`; outside repo) and type a short
  instruction in the opencode TUI to read the prompt file. Avoids TUI paste
  issues.
- Gemini live smoke (Plan 3 / D-006): key supplied via env only; verify
  current official Gemini model + installed `@google/genai` types; run
  `LIVE_AI_TEST=1` smoke against a real fixture; never commit keys.

## Prompt sequence and progress

| Prompt | farmer-erp scope | Status | Gate / notes |
|---|---|---|---|
| Preflight | devbox socket, env keys, branch, identity, model, prompt files | Done 2026-12-26 | `podman-remote info`, `gemini-key-set`, `validate-state` 29 pending |
| Prompt 0 | Plan 1 — Foundation & Kernel (`P1-T01..P1-T11`) | Done 2026-12-26 | `D-011` recorded; plugin-free Node/podman adapter; Plan 1 acceptance evidence in journals |
| Prompt 1 | Plan 2 — Vouchers Domain & API (`P2-T01..P2-T04`) | Done 2026-12-26 | Packetized 02; D-005 lookup endpoints `/agents`, `/suppliers`; migrations/domain/API tests |
| Prompt 2 | Plan 3 — AI Extraction (`P3-T01..P3-T03`) | Done 2026-12-26 | Fake/disabled tests AI-free; D-006 live smoke evidence recorded; key never committed |
| Prompt 3 | Plan 4 — Frontend PWA (`P4-T01..P4-T07`) | Done 2026-12-26 | D-007 file-level packet expansion; mobile 390×844; dashboard/capture/review/list/detail/settings; compile gate |
| Prompt 4 | Plan 5 — Hardening & Release (`P5-T01..P5-T04`) | **Next** | Fixture contract tests, Playwright E2E adaptation, ops/backup/deploy docs, final CI, whole-branch review |
| Prompt 5 | Final whole-branch review + human merge approval | Pending | Fresh reviewer from `git merge-base main HEAD`; human merges `build/v1` -> `main` |
| Prompt 6 | Testbox packaging/deploy (single-image) | Pending | Farmer prod stack is api+web+db; testbox runs one image; needs recorded decision/addendum |

Progress noted from operator report on 2026-12-26; before Prompt 4, reconcile
`state.json` + git log in the farmer-erp repo per PROTOCOL §9 instead of
trusting this table alone.

## Next session — Prompt 4 (Plan 5)

Prerequisites:

- Confirm the 7 unique receipt photos are available in
  `~/Projects/farmer-erp/` as `*.jpg` or `fixtures/receipts/*.jpg`. If
  missing, stop with `NEEDS_CONTEXT`.
- Confirm `GEMINI_API_KEY` availability remains env-only; verify no key in
  git status/logs.
- Start opencode in `~/Projects/farmer-erp` on `build/v1` with Flash model.

Controller prompt:

```text
You are Controller for farmer-erp on branch build/v1. Execute Plan 5 only (P5-T01..P5-T04).
Workspace: /projects/farmer-erp. Active model: DeepSeek V4.1 Flash (openrouter/deepseek/deepseek-v4.1-flash-1017).

Recovery:
Read AGENTS.md, PROTOCOL.md, state.json, decisions.md, context-map.md, REQUIREMENTS.md, BUILDING.md, latest Plan 4 journals. Check git/state consistency; never re-dispatch done tasks.

Preflight:
Confirm the 7 unique receipt photos are available at repo root *.jpg or fixtures/receipts/*.jpg. If missing, stop with NEEDS_CONTEXT and report exactly what is missing.

Packetization:
Run `node tools/agent/build-packets.mjs 05`; validate interfaces; add addenda/decisions if stale.

Execution:
- Strict PROTOCOL.md loop; fresh implementer/reviewer; review package via node helper; max 2 fix cycles.
- Include D-011 adapter in every dispatch. For Playwright/E2E container profile: attempt using podman-remote-compatible approach inside devbox; if immutable container profile cannot execute there, do not fabricate results — record exact blocker and DONE_WITH_CONCERNS/release concern. Prefer real exec evidence where feasible.
- Requirements: fixture expected JSON + contract tests, E2E profile (mobile 390x844, fake AI), ops docs including backup/restore and deployment matrix, final CI verification, final README/release checks, traceability to REQUIREMENTS.md.
- Update state/journal/context-map/backlog; commit docs(exec): complete <ID>.
- P5-T04 final gate: run adapted full-branch verification. Dispatch a fresh final whole-branch reviewer using `git merge-base main HEAD` as BASE and HEAD; review package via node helper. Do not merge to main. Return release readiness, verification evidence, concerns, and explicit human approval request.
```

## Then — Prompt 5 (final approval / merge)

Fresh session after P5 reports green:

```text
Fresh final release review for farmer-erp branch build/v1.
Read AGENTS.md, docs/execution/PROTOCOL.md, docs/execution/state.json, docs/execution/decisions.md, final journals, final whole-branch review, and docs/execution/REQUIREMENTS.md.
Verify all 29 tasks are done, no pending/blocked tasks, state validates, final whole-branch review is clean, all concerns are resolved or explicitly accepted, and commit history matches state. Do not implement code. Do not merge. Produce a concise release-readiness report and request explicit human approval to merge build/v1 to main.
```

Human merges `build/v1` to `main` only after approval. Never deploy mid-build
branch to production.

## Finally — Prompt 6 (testbox packaging/deploy, human-approved)

Testbox runs one `testbox-app` image on `labpc-net` against `app_test`; farmer
prod compose is db+api+web. Add a recorded decision/addendum in farmer-erp
before adding a single-container packaging artifact.

```text
Post-release testbox integration for farmer-erp, human-approved.
Workspace: /projects/farmer-erp.
Goal: produce one testbox-compatible image that runs the app against the shared app-postgres database and serves API + web on a single container port.

Constraints:
- Read AGENTS.md, PROTOCOL.md, decisions.md, REQUIREMENTS.md, and labpc docs/app-build-deploy-guide.md first.
- Record a decision in docs/execution/decisions.md before adding a new Dockerfile/entrypoint/packaging script. Prefer minimal changes; do not alter v1 prod compose contract.
- Image must: listen on 0.0.0.0:${PORT:-3000}; honor DATABASE_URL; run migrations at startup; serve web and /api same origin; expose /healthz returning 2xx only when app+DB ready; not require secrets baked into image; run as non-root where feasible.
- Build and push with podman-remote from devbox-agent to $LOCAL_REGISTRY/farmerapp:<immutable-tag>.
- On Fedora host set testbox/.env APP_IMAGE=localhost:5000/farmerapp:<tag>, APP_PORT=3000, TESTBOX_HEALTH_PATH=/healthz, APP_BUILD_CONTEXT=; run bash setup-testbox.sh and verify local + LAN /healthz and basic login/voucher flow. Put non-secret app env in gitignored testbox/app.env; secrets never committed. Test credentials never promote to prod.
- Record commands/evidence and report exact URLs; do not expose registry to LAN.
```

## Security / operations guardrails

- Never print or commit secrets; `devbox/.env`, farmer `.env`, and
  `testbox/app.env` stay gitignored. Use `grep -q`/`test -n` checks instead of
  echoing values.
- Do not run destructive volume commands (`down -v`, `podman volume rm`) or
  delete volumes without explicit human approval.
- Registry stays loopback-only (`127.0.0.1:5000`); only `testbox-app` is
  LAN-exposed (`0.0.0.0:${TESTBOX_HOST_PORT:-8080}`).
- Devbox agent runs with SELinux `label=disable` solely to reach the host
  rootless podman socket; other containers keep default confinement. Host
  SELinux stays Enforcing.
