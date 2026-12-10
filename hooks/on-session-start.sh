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
#   - Warns when the checkout has no .claude/guard.conf, and when the loaded
#     plugin's version differs from DEV_BRAIN_VERSION there (a note when the
#     key is missing).
#   - In an app, one count-only line when its plan_sync/LESSONS.md holds lessons
#     the loaded plugin's skills/lessons/LESSONS.md does not (lesson_count below).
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

# The version this project pins (DEV_BRAIN_VERSION in .claude/guard.conf)
# against the version that actually loaded. Claude Code installs a new copy
# only when the plugin's version changes, so a stale install keeps running
# old hooks and an old wait-green after the pin moved. Printed, never blocks.
if [ -n "${GUARD_CONF:-}" ]; then
  # Printed into the context: only version characters, bounded.
  WANT=$(guard_conf_get DEV_BRAIN_VERSION '' | tr -cd '0-9A-Za-z.+_-' | cut -c1-40)
  if [ -z "$WANT" ]; then
    echo "Note: .claude/guard.conf has no DEV_BRAIN_VERSION; add DEV_BRAIN_VERSION=${VERSION:-<the pinned plugin.json version>} (the version pinned in .claude/settings.json) so a stale plugin install is detected."
    echo ""
  elif [ "$WANT" != "${VERSION:-}" ]; then
    echo "WARNING: dev-brain version mismatch"
    echo "  The loaded plugin is ${VERSION:-unknown} ($GUARD_PLUGIN_ROOT), but this project pins"
    # Echo only an x.y.z value into the context; anything else is named, not repeated.
    SHOW=$WANT
    [[ $WANT =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || SHOW="(malformed)"
    echo "  DEV_BRAIN_VERSION=$SHOW (.claude/guard.conf). The hooks and wait-green running in this"
    echo "  session are not the ones CI certified."
    echo "  Fix: claude plugin update dev-brain@dev-brain --scope project, then restart the session."
    echo "  (claude plugin install does not upgrade an installed plugin.)"
    echo ""
  fi
fi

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

# ── lessons here that the loaded plugin does not hold ──
# lesson_count: the number of this app's lesson lines that are neither in the
# LOADED plugin's skills/lessons/LESSONS.md nor skip-marked, counted by
# `lessons_check.py sweep --count` (the weekly sweep's own logic). Offline: it
# cannot see dev-brain's staging or open lesson PRs, so a lesson already sent
# but not yet released still counts, and the line says so and points at
# `/dev-brain:promote-lesson --sweep`, which reads staging and the open PRs.
# One file, the one promote-lesson reads: plan_sync/LESSONS.md, only when it is
# a regular file (not a symlink, nor under a symlinked plan_sync/) of at most
# LESSON_COUNT_MAX_KIB; anything else is skipped before python runs. The only
# other app file read is .claude-plugin/plugin.json (is this dev-brain itself?),
# under the same kind of guard and LESSON_COUNT_PLUGIN_JSON_KIB. Every read of an
# app file is size-bounded (stat first), and python is also time-bounded.
# Prints a bare integer or nothing. Lesson files are untrusted text: only a
# validated integer leaves here. Any failure (no python, a crash, a missing
# plugin file, more than LESSON_COUNT_SECONDS) prints nothing, so the rest of
# the context is unchanged. Silent in dev-brain itself.
LESSON_COUNT_SECONDS=5
LESSON_COUNT_MAX_KIB=1024
LESSON_COUNT_PLUGIN_JSON_KIB=64
lesson_count() {
  local top=$1 lessons="$GUARD_PLUGIN_ROOT/skills/lessons/LESSONS.md" f out pid i rc
  command -v python3 >/dev/null 2>&1 || return 0
  [ -f "$GUARD_PLUGIN_ROOT/scripts/lessons_check.py" ] && [ -f "$lessons" ] || return 0
  [ "$top" = "$GUARD_PLUGIN_ROOT" ] && return 0
  # dev-brain itself: its .claude-plugin/plugin.json names it. That file is the app's too, so it
  # is read only as a regular file (not a symlink, not under a symlinked .claude-plugin/) of at
  # most LESSON_COUNT_PLUGIN_JSON_KIB; anything else there means "cannot tell": stay silent.
  local pj="$top/.claude-plugin/plugin.json"
  if [ -L "$top/.claude-plugin" ] || [ -L "$pj" ] || [ -e "$pj" ]; then
    [ ! -L "$top/.claude-plugin" ] || return 0
    [ -n "$(find "$pj" -prune -type f 2>/dev/null)" ] || return 0
    [ -z "$(find "$pj" -prune -size +"${LESSON_COUNT_PLUGIN_JSON_KIB}"k 2>/dev/null)" ] || return 0
    grep -qE '^[[:space:]]*"name"[[:space:]]*:[[:space:]]*"dev-brain"' "$pj" 2>/dev/null && return 0
  fi
  f="$top/plan_sync/LESSONS.md"
  [ ! -L "$top/plan_sync" ] || return 0
  # A regular file, not a symlink: find's -type f does not follow a link, and a FIFO,
  # a directory or a missing path prints nothing. -size reads stat, never the file.
  [ -n "$(find "$f" -prune -type f 2>/dev/null)" ] || return 0
  [ -z "$(find "$f" -prune -size +"${LESSON_COUNT_MAX_KIB}"k 2>/dev/null)" ] || return 0
  out=$(mktemp "${TMPDIR:-/tmp}/dev-brain-lessons.XXXXXX") || return 0
  python3 -I "$GUARD_PLUGIN_ROOT/scripts/lessons_check.py" sweep --count --lessons "$lessons" \
    --project-lessons "$f" < /dev/null > "$out" 2> /dev/null &
  pid=$!
  i=0
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$i" -ge $((LESSON_COUNT_SECONDS * 10)) ]; then kill -9 "$pid" 2>/dev/null; break; fi
    sleep 0.1; i=$((i + 1))
  done
  wait "$pid" 2>/dev/null; rc=$?
  # The whole output (at most 16 bytes read; $() drops the trailing newline)
  # must be 1 to 6 digits.
  f=$(head -c 16 "$out" 2>/dev/null)
  rm -f "$out"
  [ "$rc" -eq 0 ] && [[ $f =~ ^[0-9]{1,6}$ ]] || return 0
  printf '%s' "$((10#$f))"
}
N_LESSONS=$(lesson_count "$TOP" 2>/dev/null)
case $N_LESSONS in ''|*[!0-9]*) N_LESSONS=0 ;; esac
if [ "$N_LESSONS" -gt 0 ]; then
  # Printed into the context: an x.y.z version only, else no version.
  WHERE="the loaded dev-brain release"
  [[ ${VERSION:-} =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && WHERE="the loaded dev-brain release $VERSION"
  if [ "$N_LESSONS" -eq 1 ]; then
    echo "1 lesson here is not in $WHERE (it may already be sent): /dev-brain:promote-lesson --sweep shows whether it still needs sending."
  else
    echo "$N_LESSONS lessons here are not in $WHERE (some may already be sent): /dev-brain:promote-lesson --sweep shows which still need sending."
  fi
  echo ""
fi
exit 0
