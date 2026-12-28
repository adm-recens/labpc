#!/usr/bin/env bash
# export-testbox-backup.sh — export farmerapp testbed data (DB + uploads) into
# one encrypted archive for off-machine backup (e.g. SharePoint).
# Run on the Fedora host. gpg prompts for a symmetric passphrase interactively;
# this script never stores or prints it. Plaintext lives only in a temp dir and
# is shredded on exit.
#
#   bash export-testbox-backup.sh
#   DB=app_test DB_USER=app_test VOLUME=testbox-uploads OUTDIR=~/farmermig bash export-testbox-backup.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DB="${DB:-app_test}"
DB_USER="${DB_USER:-app_test}"
VOLUME="${VOLUME:-testbox-uploads}"
OUTDIR="${OUTDIR:-$HOME/farmermig}"
STAMP="$(date +%Y%m%d-%H%M%S)"
NAME="farmerapp-backup-${DB}-${STAMP}"

log()  { printf '\033[36m[backup]\033[0m %s\n' "$*"; }
ok()   { printf '\033[32m[ok]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[warn]\033[0m %s\n' "$*"; }
die()  { printf '\033[31m[err]\033[0m %s\n' "$*" >&2; exit 1; }

for c in podman gpg tar sha256sum shred; do
  command -v "$c" >/dev/null 2>&1 || die "$c missing"
done
podman ps --format '{{.Names}}' | grep -qx 'app-postgres' || \
  die "app-postgres not running (run 'bash setup-laptop.sh' first)"
podman volume exists "$VOLUME" >/dev/null 2>&1 || die "volume '$VOLUME' missing"

work="$(mktemp -d)"
cleanup() {
  shred -u "$work"/db.dump "$work"/uploads.tar "$work"/SHA256SUMS "$work"/"$NAME".tar 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

log "dumping DB '$DB' (role $DB_USER) ..."
podman exec app-postgres pg_dump -U "$DB_USER" -d "$DB" -Fc > "$work/db.dump"

log "exporting uploads volume '$VOLUME' ..."
podman volume export "$VOLUME" -o "$work/uploads.tar"

# inner checksums must use relative names so they verify after extraction
( cd "$work" && sha256sum db.dump uploads.tar > SHA256SUMS )
tar -czf "$work/$NAME.tar" -C "$work" db.dump uploads.tar SHA256SUMS

mkdir -p "$OUTDIR"
log "encrypting (gpg will prompt for a passphrase) ..."
gpg --symmetric --cipher-algo AES256 --output "$OUTDIR/$NAME.tar.gpg" "$work/$NAME.tar"
sha256sum "$OUTDIR/$NAME.tar.gpg" > "$OUTDIR/$NAME.tar.gpg.sha256"

ok "encrypted bundle: $OUTDIR/$NAME.tar.gpg"
ok "checksum:         $OUTDIR/$NAME.tar.gpg.sha256"
warn "upload BOTH files to the allowed SharePoint folder via the browser;"
warn "never upload plaintext; keep the passphrase in your password manager."
