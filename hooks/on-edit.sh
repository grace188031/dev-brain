#!/usr/bin/env bash
# PostToolUse hook (Edit|Write): format the edited file with the component's
# formatter (GUARD_STOP_<name>_FORMAT on files matching
# GUARD_STOP_<name>_FORMAT_ERE in the consumer's .claude/guard.conf), run in
# the component directory. Always exits 0: formatting is best-effort, never
# blocks. A formatter missing from PATH is looked up in the component's ENV/bin.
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
guard_load_conf "$CWD"
TOP=$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null) || exit 0
FILE_PATH=$(printf '%s' "$FILE_PATH" | sed 's|\\|/|g')
case $FILE_PATH in /*) ;; *) FILE_PATH="$CWD/$FILE_PATH" ;; esac
# Resolve symlinked directories (macOS /var -> /private/var) so the repo-relative
# path can be taken against git's resolved top level.
D=$(cd "$(dirname "$FILE_PATH")" 2>/dev/null && pwd -P) || exit 0
FILE_PATH="$D/$(basename "$FILE_PATH")"
REL=${FILE_PATH#"$TOP"/}
[ "$REL" = "$FILE_PATH" ] && exit 0   # outside this checkout
[ -f "$FILE_PATH" ] || exit 0

for C in $(guard_components); do
  FMT=$(guard_component "$C" FORMAT); FMT_ERE=$(guard_component "$C" FORMAT_ERE)
  DIR=$(guard_component "$C" DIR)
  [ -n "$FMT" ] && [ -n "$FMT_ERE" ] && [ -n "$DIR" ] || continue
  grep -qE "$FMT_ERE" <<< "$REL" || continue
  case $REL in "$DIR"/*) ;; *) continue ;; esac
  W=${FMT%% *}; REST=""; case $FMT in *' '*) REST=" ${FMT#* }" ;; esac
  ENV=$(guard_component "$C" ENV)
  if ! command -v "$W" >/dev/null 2>&1; then
    if [ -n "$ENV" ] && [ -x "$TOP/$DIR/$ENV/bin/$W" ]; then W="$TOP/$DIR/$ENV/bin/$W"; else continue; fi
  fi
  # shellcheck disable=SC2086  # the formatter's own options are word-split on purpose
  (cd "$TOP/$DIR" && "$W" $REST "${REL#"$DIR"/}") >/dev/null 2>&1 || true
done
exit 0
