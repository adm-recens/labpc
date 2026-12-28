# Farmerapp Testbed Backup & Restore Runbook

Move the farmerapp testbed data (PostgreSQL DB + uploaded receipt images) from
the old Fedora test laptop to the original developer laptop, backing it up to an
allowed SharePoint folder as a **single encrypted archive**.

> Financial / PII data. Encrypt locally first; only ciphertext ever leaves the
> machine. Passphrase lives only in your password manager.

---

## 1. Backup record (fill from SharePoint)

| Field | Value |
|---|---|
| Backup date | 2026-12-28 |
| Source | Fedora test laptop (labpc testbed, rootless podman) |
| Destination | SharePoint — allowed folder: `________________` |
| Archive file | `<archive>.tar.gpg` → `________________` |
| Checksum file | `<archive>.tar.gpg.sha256` → `________________` |
| SHA-256 of archive | `________________` (from the `.sha256` file) |
| Passphrase | password manager only (never written here) |
| DB | `app_test`, role `app_test`, ~22 MB |
| Uploads volume | `testbox-uploads`, ~249 MB |
| App image at export | `localhost:5000/farmerapp:suppliers-8ef3174-6` |
| Row counts at export | vouchers 1663, images 1754, suppliers 245, agents 38 |
| Export tool | `bash export-testbox-backup.sh` (or the legacy manual `gpg`/`tar` commands) |
| Method (fill in) | `________________` (script bundle or legacy manual bundle) |

Row counts are a snapshot at export time; verify against the restored dump.

## 2. What moves (and what does not)

| Artifact | Needed | Notes |
|---|---|---|
| DB `app_test` | **yes** | owner role `app_test`; receipts/vouchers/suppliers/agents |
| volume `testbox-uploads` | **yes** | receipt files referenced by `mod_vouchers.images` |
| `farmer_test` | no | test-run DB (fixtures) |
| `app_dev` | no | dev DB |
| `devbox_registrydata` | no | rebuild the app image from source on the new laptop |
| `pgdata` | no | whole cluster; per-DB dump is cleaner |

Restore the DB **and** the uploads together; otherwise image links break.

## 3. How the backup was produced (source laptop)

`export-testbox-backup.sh` (repo root, run on the host):
1. `pg_dump -U app_test -d app_test -Fc` → `db.dump` (custom compressed format).
2. `podman volume export testbox-uploads -o uploads.tar`.
3. `sha256sum db.dump uploads.tar > SHA256SUMS` (relative names).
4. `tar -czf farmerapp-backup-app_test-<stamp>.tar db.dump uploads.tar SHA256SUMS`.
5. `gpg --symmetric --cipher-algo AES256` → `…tar.gpg` (interactive passphrase).
6. `sha256sum …tar.gpg > …tar.gpg.sha256`.
7. Plaintext is shredded; only the two encrypted/checksum files remain.

**Archive contents:** `db.dump`, `uploads.tar`, `SHA256SUMS`.
(If you instead used the older manual commands, the names may be
`app_test.dump` / `testbox-uploads.tar`; confirm with `tar -tzf` and substitute
names below accordingly.)

> **Known bundle caveat:** bundles produced before this fix may contain
> `SHA256SUMS` with absolute temp paths, so `sha256sum -c SHA256SUMS` fails
> after extraction. That is harmless — the definitive integrity check is the
> outer `…tar.gpg.sha256`; for the inner files just run
> `sha256sum db.dump uploads.tar` and eyeball, or recompute a fresh checksum.

## 4. Upload to SharePoint (already done for 2026-12-28)

Browser upload of **both** `…tar.gpg` and `…tar.gpg.sha256` into the allowed
folder. Only ciphertext; never plaintext, never a synced OneDrive plaintext copy.

---

## 5. Restore prerequisites (new developer laptop)

- Fedora, rootless podman, `git`, `gpg`.
- The two SharePoint files downloaded (e.g. to `~/farmermig`).
- Password manager access for: the archive passphrase, the DB password
  (`testpass` in test-only setups), and provider keys (`GEMINI_API_KEY`).
- Network for building/pulling the app image (or the farmer-erp source in
  `~/Projects/farmer-erp`).

## 6. Restore procedure (primary, non-destructive path)

Do this **before** the app ever starts so no schema is created then replaced.

### 6.1 Verify + decrypt + extract
```bash
cd ~/farmermig
sha256sum -c <archive>.tar.gpg.sha256          # -> OK (definitive check)
gpg -d <archive>.tar.gpg > backup.tar          # prompts for the passphrase
tar -xzf backup.tar
tar -tzf backup.tar                            # lists db.dump, uploads.tar, SHA256SUMS
sha256sum -c SHA256SUMS                        # OK (older bundles may differ — see §3)
```
Do not delete `backup.tar` yet; shred it only after the restore is verified.

### 6.2 Base harness + config
```bash
git clone https://github.com/adm-recens/labpc ~/labpc
cd ~/labpc
cp devbox/.env.example devbox/.env             # set PG_PASSWORD (same test password)
bash setup-laptop.sh                           # app-postgres, labpc-net, registry, agent PATH

cp testbox/.env.example testbox/.env
# edit testbox/.env: TESTBOX_PROJECTS includes farmerapp; FARMERAPP_DB_NAME=app_test,
# FARMERAPP_DB_USER=app_test, FARMERAPP_DB_PASSWORD=testpass, FARMERAPP_HOST_PORT=8080
cp testbox/apps/.env.example testbox/apps/farmerapp.env
# re-enter non-secret app env + GEMINI key from the password manager
```

### 6.3 Create the empty volume + DB/role (no app start yet)
```bash
podman volume exists testbox-uploads >/dev/null 2>&1 || podman volume create testbox-uploads

podman exec -i app-postgres psql -U admin -d app_dev -v ON_ERROR_STOP=1 \
  -v tuser=app_test -v tpass=testpass -v tdb=app_test <<'SQL'
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'tuser', :'tpass')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'tuser')
\gexec
SELECT format('ALTER ROLE %I WITH LOGIN PASSWORD %L', :'tuser', :'tpass')
\gexec
SELECT format('CREATE DATABASE %I OWNER %I', :'tdb', :'tuser')
WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = :'tdb')
\gexec
SELECT format('ALTER DATABASE %I OWNER TO %I', :'tdb', :'tuser')
\gexec
SQL
```

### 6.4 Import uploads, restore DB (empty target)
```bash
podman volume import testbox-uploads uploads.tar
podman exec -i app-postgres pg_restore -U app_test -d app_test < db.dump
```
**Use the exact filenames from `ls` after extraction.** The script bundle uses
`db.dump` / `uploads.tar`; a legacy manual bundle uses `app_test.dump` /
`testbox-uploads.tar` — substitute accordingly.

If `app_test` already contains data you intend to overwrite, stop the app first
and add `--clean --if-exists --no-owner`.

### 6.5 Deploy the same app tag (schema must match)
The registry is per-laptop; build/push the exact tag from farmer-erp source:
```bash
# inside devbox-agent
cd /projects/farmer-erp
APP_NAME=farmerapp app-push suppliers-8ef3174-6   # or another tag you intend
# host: set FARMERAPP_IMAGE=localhost:5000/farmerapp:<tag> in testbox/.env
bash setup-testbox.sh --project farmerapp
```
`setup-testbox.sh` re-ensures the role/DB (idempotent), pulls the image, starts
`testbox-farmerapp`, opens firewalld, and polls `/healthz`. Existing
`schema_migrations` from the dump make startup migrations a no-op.

## 7. Post-restore verification
```bash
curl -sS http://127.0.0.1:8080/healthz
podman exec app-postgres psql -U app_test -d app_test -tAc \
 "select 'vouchers',count(*) from mod_vouchers.vouchers union all
        select 'images',count(*) from mod_vouchers.images union all
        select 'suppliers',count(*) from mod_vouchers.suppliers union all
        select 'agents',count(*) from mod_vouchers.agents"
# expect: 1663 / 1754 / 245 / 38 (per §1 snapshot)
```
Then open a voucher with a receipt and confirm the image renders (proves the
`testbox-uploads` volume matched the DB rows). LAN check:
`http://<laptop-lan-ip>:8080/healthz`.

## 8. Cleanup after verified restore
```bash
shred -u backup.tar db.dump uploads.tar SHA256SUMS 2>/dev/null || true
```
Keep the SharePoint ciphertext as backup (org retention permitting). Do not
delete the source laptop data until the new laptop is verified.

## 9. If restore fails / rollback
- Do **not** run `podman volume rm`, `podman-compose down -v`, or
  `podman system reset`.
- DB problem: stop the app, `DROP DATABASE app_test;`, recreate it (§6.3), and
  re-run `pg_restore` from the same `db.dump`.
- Wrong schema/app version: deploy the exact tag that produced the dump; rebuilding
  a newer tag may run migrations that alter the schema.
- Uploads problem: re-run `podman volume import testbox-uploads uploads.tar`
  (additive). Confirm files under the volume mountpoint
  (`podman volume inspect testbox-uploads`).
- Image missing on the new laptop: rebuild/push from source (`app-push`); the
  backup does not contain the registry.

## 10. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `sha256sum -c SHA256SUMS` fails | older bundle used absolute temp paths | verify outer `…tar.gpg.sha256`; ignore inner or `sha256sum db.dump uploads.tar` |
| `gpg: decryption failed` | wrong passphrase / truncated download | re-download, verify outer checksum, retry |
| `pg_restore: relation exists` | target DB not empty | stop app, re-run with `--clean --if-exists --no-owner`, or drop/recreate DB |
| `permission denied for schema` | restored as wrong role | restore with `-U app_test` |
| receipts missing in UI | uploads volume not imported / wrong volume | `podman volume import testbox-uploads uploads.tar`; check mountpoint |
| `/healthz` 503 | `DATABASE_URL` wrong / DB down | check `testbox/.env` `FARMERAPP_DB_*`, `podman logs testbox-farmerapp` |
| `app-push: not found` | agent not recreated after PATH change | `bash setup-laptop.sh` |
| registry tag delete 405 | registry not recreated with delete enabled | `bash setup-laptop.sh` |
| `testbox-farmerapp` not found | still on old single-slot model | run `bash setup-laptop.sh` then `bash setup-testbox.sh` |

## 11. Security rules
- Encrypt before upload; only ciphertext touches SharePoint/OneDrive.
- Passphrase only in the password manager; never in files, git, shell history,
  or chat.
- Secrets (`devbox/.env`, `testbox/.env`, `testbox/apps/*.env`) stay gitignored
  and are re-entered from the password manager — never part of the backup.
- `gc.sh` never touches data volumes; image/registry GC is safe for data.
- Verify the outer archive checksum after every download before restoring.
