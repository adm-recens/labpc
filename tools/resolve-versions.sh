#!/usr/bin/env bash
# Resolve latest stable dependency versions for a LabPC build.
# Prints shell-safe KEY=VALUE lines, or writes them to --write FILE.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="$(cat "$REPO_DIR/VERSION" 2>/dev/null || echo 0.1.0)"
OUT=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --write) OUT="${2:?}"; shift 2 ;;
    --print) OUT=""; shift ;;
    -h|--help) echo "usage: $0 [--print] [--write FILE]"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 1 ;;
  esac
done

SUPERPOWERS_REF="main"
if command -v curl >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
  _tag="$(curl -fsSL --max-time 10 \
    https://api.github.com/repos/obra/superpowers/releases/latest 2>/dev/null \
    | python3 -c 'import json,sys; print(json.load(sys.stdin).get("tag_name",""))' 2>/dev/null || true)"
  if [ -n "$_tag" ]; then SUPERPOWERS_REF="$_tag"; fi
fi

emit() {
  printf '%s=%q\n' "DEVBOX_VERSION" "$VERSION"
  printf '%s=%q\n' "OPENCODE_VERSION" "latest"
  printf '%s=%q\n' "MCP_VERSION" "latest"
  printf '%s=%q\n' "LSP_VERSION" "latest"
  printf '%s=%q\n' "SUPERPOWERS_REF" "$SUPERPOWERS_REF"
  printf '%s=%q\n' "NODE_SETUP" "setup_lts.x"
  printf '%s=%q\n' "NODE_IMAGE" "node:lts-alpine"
  printf '%s=%q\n' "BASE_IMAGE" "registry.access.redhat.com/ubi9/ubi:latest"
  printf '%s=%q\n' "PG_IMAGE" "docker.io/library/postgres:latest"
  printf '%s=%q\n' "REGISTRY_IMAGE" "docker.io/library/registry:latest"
}

if [ -n "$OUT" ]; then
  mkdir -p "$(dirname "$OUT")"
  umask 077
  emit > "$OUT"
  chmod 600 "$OUT"
else
  emit
fi
