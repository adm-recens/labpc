#!/usr/bin/env bash
# Build a release tarball from a committed tree, honoring export-ignore.
set -euo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="$(cat "$REPO_DIR/VERSION")"
OUT_DIR="$REPO_DIR/dist"
if [ -n "$(git -C "$REPO_DIR" status --porcelain)" ]; then
  echo "warning: working tree is dirty; archive contains committed HEAD only" >&2
fi
mkdir -p "$OUT_DIR"
ARCHIVE="$OUT_DIR/labpc-$VERSION.tar.gz"
git -C "$REPO_DIR" archive --format=tar.gz \
  --prefix="labpc-$VERSION/" -o "$ARCHIVE" HEAD
sha256sum "$ARCHIVE" > "$ARCHIVE.sha256"
echo "wrote $ARCHIVE"
echo "wrote $ARCHIVE.sha256"
