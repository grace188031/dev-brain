#!/usr/bin/env bash
# Self-tests for hooks/on-board.sh: the board is regenerated after an edit of
# a configured plan.json or a plan doc, and only then; never blocks.
# shellcheck disable=SC2016,SC1091,SC2034  # check expressions are eval'd later and read the variables; the lib is sourced by path
. "$(dirname "$0")/lib.sh"

check() { if eval "$2"; then _record "$1" 0 ""; else _record "$1" 1 "rc=$RC ${3:-}"; fi; }

# A consumer: the shipped fixture consumer (two plans, valid against the schema).
FIX="$PLUGIN/scripts/tests/fixtures/consumer"
C=$(mkrepo)
cp -R "$FIX"/. "$C"/
g -C "$C" add -A && g -C "$C" commit -q -m consumer
BOARD_MD="$C/plan_sync/BOARD.md"; BOARD_HTML="$C/plan_sync/BOARD.html"
rm -f "$BOARD_MD" "$BOARD_HTML"
export GUARD_BOARD_NO_GH=1   # no gh on the test machine's PATH is assumed; stay offline

edit() { # <file_path> [cwd]
  local d=${2:-$C}
  OUT=$(cd "$d" && jq -cn --arg p "$1" --arg d "$d" '{tool_name:"Edit",tool_input:{file_path:$p,old_string:"a",new_string:"b"},cwd:$d}' | bash "$HOOKS/on-board.sh" 2>"$TMPROOT/board.err"); RC=$?
  ERR=$(cat "$TMPROOT/board.err")
}

edit "$C/README.md"
check "an unrelated edit: exit 0, no board written" '[ "$RC" -eq 0 ] && [ ! -f "$BOARD_MD" ]'
edit "$C/backend/backend_plan/plan.json"
check "a configured plan.json edit: exit 0 and the board is written" '[ "$RC" -eq 0 ] && [ -f "$BOARD_MD" ] && [ -f "$BOARD_HTML" ]' "$ERR"
rm -f "$BOARD_MD" "$BOARD_HTML"
edit "$C/frontend/frontend_plan/stories/story-1-1-first-step.md"
check "a story doc under a plan dir: board written" '[ "$RC" -eq 0 ] && [ -f "$BOARD_MD" ]' "$ERR"
rm -f "$BOARD_MD" "$BOARD_HTML"
edit "$C/backend/backend_plan/bugs/bug-1-first-defect.md"
check "a bug doc under a plan dir: board written" '[ "$RC" -eq 0 ] && [ -f "$BOARD_MD" ]' "$ERR"
rm -f "$BOARD_MD" "$BOARD_HTML"
edit "backend/backend_plan/plan.json"
check "a repo-relative path resolves against the call's cwd" '[ "$RC" -eq 0 ] && [ -f "$BOARD_MD" ]' "$ERR"
rm -f "$BOARD_MD" "$BOARD_HTML"
edit "$C/backend/other/plan.json"
check "a plan.json outside the configured plans: nothing written" '[ "$RC" -eq 0 ] && [ ! -f "$BOARD_MD" ]'
edit "$C/backend/backend_plan/notes/x.md"
check "a doc outside stories/, bugs/, epics/: nothing written" '[ "$RC" -eq 0 ] && [ ! -f "$BOARD_MD" ]'
W=$(mkworktree "$C")
edit "$W/backend/backend_plan/plan.json" "$W"
check "from a linked worktree: the worktree's own board is written" '[ "$RC" -eq 0 ] && [ -f "$W/plan_sync/BOARD.md" ]' "$ERR"

echo "## never blocks"
N=$(mkrepo feat/root/story-99-1-noconf none)
mkdir -p "$N/backend/backend_plan"; echo '{"epics":[],"bugs":[]}' > "$N/backend/backend_plan/plan.json"
edit "$N/backend/backend_plan/plan.json" "$N"
check "no board.config.json: exit 0, nothing written" '[ "$RC" -eq 0 ] && [ ! -e "$N/plan_sync" ]'
printf 'not json' > "$C/plan_sync/board.config.json"
edit "$C/backend/backend_plan/plan.json"
check "a broken board.config.json: exit 0 (the generator reports on stderr)" '[ "$RC" -eq 0 ] && [ ! -f "$BOARD_MD" ]'
g -C "$C" checkout -q -- plan_sync/board.config.json
run_hook on-board.sh 'not json {' "$C"; check "unparseable stdin: exit 0" '[ "$RC" -eq 0 ]'
run_hook on-board.sh '' "$C"; check "empty stdin: exit 0" '[ "$RC" -eq 0 ]'
mkdir -p "$TMPROOT/nopy"; for t in git jq bash cat sed grep awk tr head dirname basename; do ln -s "$(command -v $t)" "$TMPROOT/nopy/$t" 2>/dev/null; done
OUT=$(cd "$C" && jq -cn --arg p "$C/backend/backend_plan/plan.json" --arg d "$C" '{tool_name:"Edit",tool_input:{file_path:$p},cwd:$d}' | PATH="$TMPROOT/nopy" bash "$HOOKS/on-board.sh" 2>/dev/null); RC=$?
check "no python3 on PATH: exit 0, nothing written" '[ "$RC" -eq 0 ] && [ ! -f "$BOARD_MD" ]'
grep -q '"matcher": "Edit|Write"' "$PLUGIN/hooks/hooks.json" && grep -q 'on-board.sh' "$PLUGIN/hooks/hooks.json"; _record "hooks.json registers on-board.sh on PostToolUse Edit|Write" $? "registration"
[ "$(jq -r '[.hooks.PostToolUse[].hooks[] | select(.command | test("on-board")) | .timeout][0]' "$PLUGIN/hooks/hooks.json")" = 30 ]; _record "the board hook has a 30 s timeout" $? "timeout"

summary
