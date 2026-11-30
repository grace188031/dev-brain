#!/usr/bin/env bash
# SessionStart hook: session context for Claude (stdout is injected into the
# context on start/resume/clear/compact) and the proof that the dev-brain
# guards are loaded.
#   - Writes <git common dir>/dev-brain/guards-<session_id> (plugin root and
#     version). A consumer's own fail-closed check (kept in its
#     .claude/settings.json, independent of this plugin) reads that marker and
#     denies `gh pr merge` or an /autopilot launch while it is absent, so a
#     session where the plugin did not load cannot merge. Markers older than
#     two days are pruned.
#   - Prints the plugin root and the wait-green command (the Bash tool has no
#     ${CLAUDE_PLUGIN_ROOT}), the branch, recent commits, the active story
#     (GUARD_PLAN_DIRS), uncommitted changes and the autoloop scope.
#   - Warns when the checkout has no .claude/guard.conf.
# Best effort: never blocks; always exits 0.
set -uo pipefail
HOOK_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/guard.sh
. "$HOOK_DIR/lib/guard.sh"

# shellcheck disable=SC2034  # read by guard_json
INPUT=$(cat)
CWD=$(guard_json cwd 2>/dev/null || true)
{ [ -n "$CWD" ] && [ -d "$CWD" ]; } || CWD=$PWD
SESSION=$(guard_json session_id 2>/dev/null | tr -cd 'A-Za-z0-9_-')
guard_load_conf "$CWD"
VERSION=$(sed -nE 's/^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/p' "$GUARD_PLUGIN_ROOT/.claude-plugin/plugin.json" 2>/dev/null | head -1)

# ── guards-loaded marker (read by the consumer's fail-closed check) ──
COMMON=$(git -C "$CWD" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)
if [ -n "$COMMON" ] && [ -n "$SESSION" ]; then
  MDIR="$COMMON/dev-brain"
  if mkdir -p "$MDIR" 2>/dev/null; then
    printf 'plugin_root=%s\nversion=%s\nts=%s\n' "$GUARD_PLUGIN_ROOT" "${VERSION:-unknown}" "$(date +%s)" > "$MDIR/guards-$SESSION" 2>/dev/null || true
    find "$MDIR" -name 'guards-*' -type f -mtime +2 -delete 2>/dev/null || true
  fi
fi

echo "SESSION CONTEXT"
echo "==============="
echo "dev-brain plugin ${VERSION:-} loaded from $GUARD_PLUGIN_ROOT"
echo "  wait for a PR's checks: $GUARD_WAIT_GREEN_CMD <pr>"
W=$(guard_conf_warning)
[ -n "$W" ] && echo "  WARNING: $W"
echo ""

BRANCH=$(git -C "$CWD" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "unknown")
echo "Branch: $BRANCH"
echo ""
echo "Recent commits:"
git -C "$CWD" log --oneline -5 2>/dev/null | sed 's/^/  /' || echo "  (no commits)"
echo ""

# Story detection from the branch name, in the configured plan directories.
STORY_ID=$(printf '%s' "$BRANCH" | sed -n 's|.*/story-\([0-9]*-[0-9]*[a-z]*\).*|\1|p')
TOP=$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null || printf '%s' "$CWD")
if [ -n "$STORY_ID" ] && [ -n "$GUARD_PLAN_DIRS" ]; then
  STORY_FILE=""
  for d in $GUARD_PLAN_DIRS; do
    for f in "$TOP/$d/stories/story-$STORY_ID"*; do
      [ -f "$f" ] && { STORY_FILE=$f; break 2; }
    done
  done
  if [ -n "$STORY_FILE" ]; then
    TITLE=$(head -5 "$STORY_FILE" | sed -n 's/^#[[:space:]]*//p' | head -1)
    echo "Active story: story-$STORY_ID"
    echo "  Title: $TITLE"
    echo "  File: ${STORY_FILE#"$TOP"/}"
  else
    echo "Active story: story-$STORY_ID (no story file found)"
  fi
  echo ""
fi

CHANGED=$(git -C "$CWD" status --porcelain 2>/dev/null || true)
if [ -n "$CHANGED" ]; then
  COUNT=$(printf '%s\n' "$CHANGED" | wc -l | tr -d ' ')
  echo "WARNING: $COUNT uncommitted change(s)"
  printf '%s\n' "$CHANGED" | head -20 | sed 's/^/  /'
  [ "$COUNT" -gt 20 ] && echo "  ... and $((COUNT - 20)) more"
  echo ""
fi

if [ -f "$TOP/.claude/.autoloop-scope" ]; then
  SCOPE=$(tr -d '[:space:]' < "$TOP/.claude/.autoloop-scope" 2>/dev/null || true)
  [ -n "$SCOPE" ] && { echo "Autoloop scope: $SCOPE"; echo ""; }
fi
exit 0
