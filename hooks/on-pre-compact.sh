#!/usr/bin/env bash
# PreCompact hook: inject critical context that must survive compaction.
# Outputs git state so Claude preserves it through context compression.
# Best effort: never blocks; always exits 0.
set -uo pipefail
HOOK_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/guard.sh
. "$HOOK_DIR/lib/guard.sh"

# shellcheck disable=SC2034  # read by guard_json
INPUT=$(cat)
CWD=$(guard_json cwd 2>/dev/null || true)
{ [ -n "$CWD" ] && [ -d "$CWD" ]; } || CWD=$PWD
guard_load_conf "$CWD"
TOP=$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null || printf '%s' "$CWD")

echo "CONTEXT TO PRESERVE THROUGH COMPACTION:"
echo "- Branch: $(git -C "$CWD" branch --show-current 2>/dev/null || echo 'unknown')"

BASE="origin/${GUARD_INTEGRATION_BRANCH:-$GUARD_DEFAULT_BRANCH}"
git -C "$CWD" rev-parse --verify "$BASE" >/dev/null 2>&1 || BASE="origin/$GUARD_DEFAULT_BRANCH"
MODIFIED=$(git -C "$CWD" diff --name-only "$BASE" 2>/dev/null | head -20)
if [ -n "$MODIFIED" ]; then
  echo "- Modified files vs $BASE:"
  printf '%s\n' "$MODIFIED" | sed 's/^/    /'
fi

echo "- Recent commits:"
git -C "$CWD" log --oneline -5 2>/dev/null | sed 's/^/    /' || true

if [ -f "$TOP/.claude/.autoloop-scope" ]; then
  echo "- Autoloop scope: $(cat "$TOP/.claude/.autoloop-scope")"
fi
exit 0
