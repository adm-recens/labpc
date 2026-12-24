#!/usr/bin/env bash
# sync-skills.sh — copy the host skill set from a SOURCE machine to the laptop.
#
# Run this ON THE MACHINE THAT HAS THE SKILLS (your Windows workstation, in
# git-bash or WSL). It tars the 4 skill roots and scp's them to the laptop, then
# the laptop-side extraction is a one-liner (printed at the end).
#
# Usage:
#   bash sync-skills.sh <laptop-user> <laptop-ip>
#   e.g. bash sync-skills.sh admin 192.168.1.11
#
# Prereqs on source: tar, scp (git-bash / WSL / Linux has both).
set -euo pipefail

SRC_BASE="${SRC_BASE:-$HOME/.config/opencode}"
LAPTOP_USER="${1:?usage: sync-skills.sh <laptop-user> <laptop-ip>}"
LAPTOP_IP="${2:?usage: sync-skills.sh <laptop-user> <laptop-ip>}"
TARBALL="opencode-skills.$$.tar.gz"

log() { printf '\033[36m[%s]\033[0m %s\n' "$(date +%H:%M:%S)" "$*"; }

log "packaging skills from $SRC_BASE ..."
tar -czf "$TARBALL" \
  -C "$SRC_BASE" \
  skills \
  vendors/ecc/skills \
  vendors/ponytail/skills \
  vendors/open-design/skills
log "tarball: $TARBALL ($(du -h "$TARBALL" | cut -f1))"

log "copying to laptop $LAPTOP_USER@$LAPTOP_IP ..."
scp "$TARBALL" "${LAPTOP_USER}@${LAPTOP_IP}:/tmp/"

cat <<EOF
${C_CYAN:-}Now run ON THE LAPTOP to extract into ~/.config/opencode:
  cd ~/.config/opencode
  tar -xzf /tmp/$TARBALL
  rm /tmp/$TARBALL
EOF

rm -f "$TARBALL"
log "done."