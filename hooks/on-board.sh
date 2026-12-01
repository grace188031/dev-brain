#!/usr/bin/env bash
# PostToolUse hook (Edit|Write): regenerate the project board when the edited
# file is a plan.json listed in the consumer's plan_sync/board.config.json, or a
# story, bug or epic doc under one of those plan directories. The decision and
# the rendering are plan_board.py --hook (it reads the same tool call on stdin,
# resolves the consumer root from the call's cwd, and regenerates only for a
# matching path). Best effort: no config, no python3, a parse error or a
# generator error never blocks the tool call; always exits 0.
# Self-test: hooks/tests/test-board.sh
set -uo pipefail
HOOK_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/guard.sh
. "$HOOK_DIR/lib/guard.sh"

# shellcheck disable=SC2034  # read by guard_json
INPUT=$(cat)
FILE_PATH=$(guard_json tool_input.file_path)
[ -z "$FILE_PATH" ] && exit 0
CWD=$(guard_json cwd 2>/dev/null || true)
{ [ -n "$CWD" ] && [ -d "$CWD" ]; } || CWD=$PWD
TOP=$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null) || exit 0
[ -f "$TOP/plan_sync/board.config.json" ] || exit 0
command -v python3 >/dev/null 2>&1 || exit 0
BOARD="$GUARD_PLUGIN_ROOT/scripts/plan_board.py"
[ -f "$BOARD" ] || exit 0
# plan_board.py --hook decides from the payload (a configured plan.json or a
# stories/, bugs/ or epics/ doc under a configured plan dir) and never fails
# the call; its stderr is kept for the user, its stdout dropped.
printf '%s' "$INPUT" | (cd "$CWD" && python3 "$BOARD" --hook ${GUARD_BOARD_NO_GH:+--no-gh} >/dev/null) || true
exit 0
