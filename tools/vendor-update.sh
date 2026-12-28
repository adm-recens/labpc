#!/usr/bin/env bash
# Refresh vendored skill snapshots from upstream latest.
# Usage: tools/vendor-update.sh --apply
# Network required. Keeps the curated skill list, not every upstream skill.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKILLS="$REPO_DIR/devbox/skills"
APPLY=0
case "${1:-}" in
  --apply) APPLY=1 ;;
  -h|--help) echo "usage: $0 --apply"; exit 0 ;;
  *) echo "usage: $0 --apply" >&2; exit 2 ;;
esac

ENGINEERING=(
  api-and-interface-design ci-cd-and-automation code-review-and-quality
  code-simplification context-engineering debugging-and-error-recovery
  deprecation-and-migration documentation-and-adrs frontend-ui-engineering
  git-workflow-and-versioning incremental-implementation
  observability-and-instrumentation performance-optimization
  planning-and-task-breakdown security-and-hardening shipping-and-launch
  spec-driven-development test-driven-development
)
PONYTAIL=(ponytail ponytail-audit ponytail-debt ponytail-gain ponytail-help ponytail-review)
OPEN_DESIGN=(
  frontend-design redesign-skill impeccable-design-polish stitch-skill
  minimalist-skill brutalist-skill taste-skill design-brief soft-skill
  gpt-tasteskill emilkowalski-motion image-to-code-skill brandkit
)

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

clone_sparse() { # $1=repo $2=dest $3...=paths
  local repo="$1" dest="$2"; shift 2
  git clone --depth 1 --filter=blob:none --sparse "$repo" "$dest" >/dev/null 2>&1
  git -C "$dest" sparse-checkout set "$@" >/dev/null 2>&1
}

copy_dirs() { # $1=src_root $2=dest_root $3...=names
  local src="$1" dest="$2"; shift 2
  local name
  for name in "$@"; do
    [ -d "$src/$name" ] || { echo "missing upstream skill: $name" >&2; exit 1; }
    rm -rf "${dest:?}/$name"
    cp -a "$src/$name" "$dest/$name"
  done
}

if [ "$APPLY" != 1 ]; then
  echo "dry run: pass --apply to update vendored skills" >&2
  exit 0
fi

echo "updating engineering skills"
clone_sparse https://github.com/addyosmani/agent-skills "$TMP/engineering" skills
copy_dirs "$TMP/engineering/skills" "$SKILLS/engineering" "${ENGINEERING[@]}"
cp -a "$TMP/engineering/LICENSE" "$SKILLS/LICENSE-engineering-MIT.txt"

echo "updating ponytail skills"
clone_sparse https://github.com/DietrichGebert/ponytail "$TMP/ponytail" skills
copy_dirs "$TMP/ponytail/skills" "$SKILLS/ponytail" "${PONYTAIL[@]}"
cp -a "$TMP/ponytail/LICENSE" "$SKILLS/LICENSE-ponytail-MIT.txt"

echo "updating curated UI skills"
clone_sparse https://github.com/nexu-io/open-design "$TMP/open-design" \
  skills
copy_dirs "$TMP/open-design/skills" "$SKILLS/ui" "${OPEN_DESIGN[@]}"
cp -a "$TMP/open-design/LICENSE" "$SKILLS/LICENSE-open-design-Apache-2.0.txt"

echo "updating ui-ux-pro-max data/scripts"
clone_sparse https://github.com/nextlevelbuilder/ui-ux-pro-max-skill "$TMP/ui-ux" \
  src/ui-ux-pro-max/data src/ui-ux-pro-max/scripts
rm -rf "$SKILLS/ui/ui-ux-pro-max/data" "$SKILLS/ui/ui-ux-pro-max/scripts"
cp -a "$TMP/ui-ux/src/ui-ux-pro-max/data" "$SKILLS/ui/ui-ux-pro-max/data"
cp -a "$TMP/ui-ux/src/ui-ux-pro-max/scripts" "$SKILLS/ui/ui-ux-pro-max/scripts"
rm -rf "$SKILLS/ui/ui-ux-pro-max/scripts/tests"
cp -a "$TMP/ui-ux/LICENSE" "$SKILLS/LICENSE-ui-ux-pro-max-MIT.txt"

echo "updating ATTRIBUTION revisions"
python3 - "$SKILLS/ATTRIBUTION.md" \
  "$TMP/engineering" "$TMP/ponytail" "$TMP/open-design" "$TMP/ui-ux" <<'PY'
import re, subprocess, sys
path, *repos = sys.argv[1:]
revs = {
    'addyosmani/agent-skills': subprocess.check_output(['git','-C',repos[0],'rev-parse','--short=12','HEAD'], text=True).strip(),
    'DietrichGebert/ponytail': subprocess.check_output(['git','-C',repos[1],'rev-parse','--short=12','HEAD'], text=True).strip(),
    'nexu-io/open-design': subprocess.check_output(['git','-C',repos[2],'rev-parse','--short=12','HEAD'], text=True).strip(),
    'nextlevelbuilder/ui-ux-pro-max-skill': subprocess.check_output(['git','-C',repos[3],'rev-parse','--short=12','HEAD'], text=True).strip(),
}
lines = []
for line in open(path, encoding='utf-8'):
    for repo, rev in revs.items():
        if f'https://github.com/{repo}' in line:
            parts = line.rstrip('\n').split('|')
            if len(parts) >= 5:
                parts[3] = f' `{rev}` '
                line = '|'.join(parts) + '\n'
    lines.append(line)
open(path, 'w', encoding='utf-8').writelines(lines)
PY

echo "done. Rebuild with: ./install.sh --update"
