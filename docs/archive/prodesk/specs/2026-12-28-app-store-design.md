# PROD App Store — Direction Design

- **Date:** 2026-12-28
- **Status:** Direction only (no implementation); implement after the laptop
  multi-project testbed
  (`docs/superpowers/plans/2026-12-28-multi-project-testbed.md`) is proven
- **Supersedes:** the single-app CT 103 assumption in
  `docs/superpowers/specs/2026-12-18-secure-homelab-design.md` §3/Phase 3
  (`docs/runbook.md` Phase 3)
- **Security baselines:** `docs/superpowers/specs/2026-12-18-secure-homelab-design.md`

**Goal:** A curated, subscription-style "app store" on the HP ProDesk PROD
zone where end users reach their subscribed projects, each project running in
its own container against its own database, promoted only from a tested image
tag.

## Security DNA (non-negotiable)

1. **No inbound ports.** Public reachability only via Cloudflare Tunnel
   (outbound-only). Caddy is the sole ingress; DB and registry never on the
   public path.
2. **Tenant isolation.** Per project: its own container, its own DB + role, its
   own secrets. No cross-project DB or network access. Least privilege roles.
3. **Identity & authorization.** A portal service owns accounts,
   subscriptions/entitlements, and session auth. Cloudflare Access/Zero-Trust
   in front of any admin surface. Deny-by-default: an unsubscribed user cannot
   reach a project's container.
4. **Supply chain.** Promote the exact tested tag from the registry; registry
   behind Caddy TLS with a scoped push token (never a human password); images
   minimal, non-root where feasible.
5. **Secrets** live in env-files/secret stores outside git; per-app, never
   shared; rotated on compromise.
6. **Containment & resilience.** Resource caps per project (ProDesk 16 GB),
   per-app health monitoring, graceful failure (one project down ≠ store down),
   per-app backup/restore.
7. **Auditability.** Access and deploy events logged without secrets; clear
   promotion history (tag → project → time).

## Architecture (sketch)

```
Internet
  └─ Cloudflare Tunnel (no inbound ports)
        └─ Caddy (CT 101)  ──► portal (storefront: catalog, auth, subscriptions)
                            └─► app-<project> (per-project container, its DB in CT 102)
Registry (CT 103, TLS + token) ── promoted tags only
Postgres (CT 102) ── per-project DB + role; vmbr1-only
```

- **Storefront/portal**: catalog of projects, login, subscription state,
  entitlement checks, redirects/links into subscribed apps. Small, audited,
  admin behind Cloudflare Access.
- **Per-project runtime**: `app-<project>` containers on CT 103 (or dedicated
  CTs as needed), each published only to Caddy, each with its own DB in CT 102.
- **Routing**: Caddy virtual hosts/subdomains per project (or path mapping);
  entitlement-gated. Tunnel ingress rules map edge hostnames → Caddy.
- **Promotion**: laptop testbed tag → registry (TLS/token) → Caddy/CT 103
  deploy of the same tag; never rebuild.

## Decisions deferred (need a build-time spec)

- Storefront implementation (custom app vs static catalog + auth proxy).
- Subscription model (manual grants vs self-serve) and enforcement point
  (portal gate vs Caddy auth).
- Per-project container placement (all on CT 103 vs a CT per heavy project).
- SSO/identity provider; billing out of scope.
- Backup/restore granularity per project.

## Non-goals (now)

- Billing/payments, multi-node HA, public self-service onboarding.
- Registry auth done right is required before any public deploy; laptop
  loopback HTTP registry never promotes.

## Acceptance (future implementation)

- Unsubscribed user cannot reach a project container (403/redirect).
- Each project's DB reachable only by its own role/container.
- No inbound ports beyond the tunnel; Caddy TLS valid; registry token-scoped.
- Promotion of a tested tag is reproducible and auditable.
