#!/usr/bin/env bash
# PreToolUse hook for Edit|Write|MultiEdit|NotebookEdit (notebook_path). Exit 0 = allow, exit 2 = deny (reason on stderr).
# Always on:
#   - approval and GREEN markers (.claude/.approval-*, .claude/.green-*) are never agent-written;
#   - locked core files (GUARD_LOCKED_PATHS_ERE in the consumer's .claude/guard.conf), the
#     guard.conf and .claude/settings.json themselves and every file of this plugin need the
#     user's .claude/.approval-<story>;
#   - a coverage floor (fail_under, --cov-fail-under, vitest thresholds) may rise, never fall,
#     without that approval.
# Then the /autoloop component scope, active only when .claude/.autoloop-scope exists.
# These catch agent MISTAKES; GitHub required checks and the Locked Core Check are the boundary.
set -o pipefail
HOOK_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/guard.sh
. "$HOOK_DIR/lib/guard.sh"

# shellcheck disable=SC2034  # read by guard_json
INPUT=$(cat)
guard_require_json
FILE_PATH=$(guard_json tool_input.file_path)
[ -z "$FILE_PATH" ] && FILE_PATH=$(guard_json tool_input.notebook_path)   # NotebookEdit
[ -z "$FILE_PATH" ] && exit 0
CWD=$(guard_json cwd)
{ [ -n "$CWD" ] && [ -d "$CWD" ]; } || CWD=$PWD
# Windows-style paths: backslashes to forward slashes.
FILE_PATH=$(printf '%s' "$FILE_PATH" | sed 's|\\|/|g')
# Normalise: collapse //, /./ and .., then resolve the nearest existing parent
# with pwd -P so a symlinked directory cannot hide a locked file.
FILE_PATH=$(printf '%s' "$FILE_PATH" | awk -F/ '{
  n = 0; abs = (substr($0, 1, 1) == "/")
  for (i = 1; i <= NF; i++) {
    if ($i == "" || $i == ".") continue
    if ($i == ".." && n > 0 && seg[n] != "..") { n--; continue }
    seg[++n] = $i
  }
  out = abs ? "" : "."; for (i = 1; i <= n; i++) out = out "/" seg[i]
  print (abs ? out : substr(out, 3))
}')
FILE_DIR=$(guard_existing_dir "$(dirname "$FILE_PATH")")
REAL_DIR=$(cd "$FILE_DIR" 2>/dev/null && pwd -P)
[ -n "$REAL_DIR" ] && FILE_PATH="$REAL_DIR${FILE_PATH#"$FILE_DIR"}"
# The config is the edited file's checkout's; the approval is looked up in the
# session's checkout first (a plugin file lives outside any consumer repo),
# then in the file's.
guard_load_conf "$FILE_DIR"
[ -n "${GUARD_CONF:-}" ] || guard_load_conf "$CWD"

deny() {
  printf '[GUARD] Blocked: %s\n  How to proceed: %s\n' "$1" "$2" >&2
  exit 2
}
approved() { guard_has_approval "$CWD" || guard_has_approval "$FILE_DIR"; }
hint() { guard_approval_hint "$CWD"; }

# ── markers ──
if grep -qE "$GUARD_MARKER_BASENAME_ERE" <<< "$(basename "$FILE_PATH")"; then
  deny "$FILE_PATH is an approval or GREEN marker; agents never write them." \
    "approvals are created by the user by hand; GREEN markers only by $GUARD_WAIT_GREEN_CMD <pr>"
fi

# ── locked core files and the guards themselves (case-insensitive) ──
# The path and each parent directory are matched, anchored: a directory in
# GUARD_APPROVAL_DIRS, or one written as an ERE (dir(/[^[:space:]']*)?<end>,
# whose file part stops at a space or a quote), then covers every file under
# it, whatever its name.
if { grep -qiE "(^|/)($GUARD_APPROVAL_PATHS_ERE)$" <<< "$(guard_path_and_parents "$FILE_PATH")" || guard_is_plugin_path "$FILE_PATH"; } && ! approved; then
  deny "$FILE_PATH is a locked core file or a guard (CLAUDE.md \"Locked Core Files\", .claude/guard.conf, .claude/settings.json, the dev-brain plugin files)." \
    "$(hint); the PR then needs /code-review high and the user's $GUARD_REVIEW_LABEL label"
fi

# ── coverage floors ──
# cov_floor <key> <text>: every number assigned to <key>, one per line, sorted
# ascending (a workflow can set --cov-fail-under twice), or empty.
cov_floor() {
  grep -oE "$1[\"']?[[:space:]]*[:= ][[:space:]]*[0-9]+(\.[0-9]+)?" <<< "$2" | grep -oE '[0-9]+(\.[0-9]+)?$' | sort -n
}
case $(basename "$FILE_PATH") in
  pyproject.toml|setup.cfg|.coveragerc|tox.ini) KEYS='fail_under cov-fail-under' ;;
  vitest.config.*|vite.config.*|jest.config.*) KEYS='lines branches functions statements' ;;
  *.yml|*.yaml) KEYS='cov-fail-under' ;;
  *) KEYS='' ;;
esac
# check_floors <old> <new>: deny when a floor in <old> falls or disappears in
# <new>: both sides' values for a key, sorted ascending, are compared pairwise,
# so lowering or removing any one of several floors is caught.
check_floors() {
  local key o n
  for key in $KEYS; do
    o=$(cov_floor "$key" "$1"); [ -z "$o" ] && continue
    n=$(cov_floor "$key" "$2")
    # Values pass through ENVIRON: some awks reject a newline inside -v.
    if [ -z "$n" ] || O="$o" N="$n" awk 'BEGIN {
         no = split(ENVIRON["O"], a, "\n"); nn = split(ENVIRON["N"], b, "\n")
         if (nn < no) exit 0
         for (i = 1; i <= no; i++) if (b[i] + 0 < a[i] + 0) exit 0
         exit 1 }'; then
      approved && return 0
      deny "this edit lowers or removes the coverage floor $key ($(tr '\n' ' ' <<< "$o" | sed 's/ $//') -> $(tr '\n' ' ' <<< "${n:-removed}" | sed 's/ $//')) in $FILE_PATH." \
        "raise coverage instead, or $(hint)"
    fi
  done
}
# has_floor <text>: 0 when <text> sets any coverage floor for $KEYS.
has_floor() {
  local key
  for key in $KEYS; do [ -n "$(cov_floor "$key" "$1")" ] && return 0; done
  return 1
}
if [ -n "$KEYS" ]; then
  TOOL=$(guard_json tool_name)
  if [ "$TOOL" = Write ]; then
    check_floors "$(cat "$FILE_PATH" 2>/dev/null || true)" "$(guard_json tool_input.content)"
  elif [ "$TOOL" = MultiEdit ]; then
    # Every edit is judged on its own; the sed fallback can read only one
    # field, so without jq a coverage config fails closed.
    if [ -n "${GUARD_NO_JQ:-}" ] || ! command -v jq >/dev/null 2>&1; then
      deny "MultiEdit on $FILE_PATH (a coverage config) cannot be checked without jq." "use one Edit per change, or install jq"
    fi
    N=$(printf '%s' "$INPUT" | jq -r '.tool_input.edits | length' 2>/dev/null || echo 0)
    i=0
    while [ "$i" -lt "${N:-0}" ]; do
      check_floors "$(printf '%s' "$INPUT" | jq -r ".tool_input.edits[$i].old_string // empty")" \
                   "$(printf '%s' "$INPUT" | jq -r ".tool_input.edits[$i].new_string // empty")"
      i=$((i + 1))
    done
  else
    check_floors "$(guard_json tool_input.old_string)" "$(guard_json tool_input.new_string)"
  fi
  # The fragments alone miss an edit of the number only (old "70", new "10"),
  # so also judge the whole file before and after the edits. jq applies them
  # the way the tools do: literal text, first occurrence unless replace_all,
  # MultiEdit edits in order. Without jq a coverage config fails closed, as
  # MultiEdit already does. Only when the file sets a floor today, so an edit
  # to a file with no floor (most workflows) never needs jq.
  if { [ "$TOOL" = Edit ] || [ "$TOOL" = MultiEdit ]; } && [ -f "$FILE_PATH" ] && has_floor "$(cat "$FILE_PATH")"; then
    if [ -n "${GUARD_NO_JQ:-}" ] || ! command -v jq >/dev/null 2>&1; then
      deny "$TOOL on $FILE_PATH (a coverage config) cannot be checked without jq." "install jq, or use Write with the whole file"
    fi
    AFTER=$(printf '%s' "$INPUT" | jq -r --rawfile c "$FILE_PATH" '
      def rep($s; $o; $n; $all):
        if ($o // "") == "" then $s
        elif $all then ($s | split($o) | join($n // ""))
        else ($s | split($o)) as $p
          | if ($p | length) < 2 then $s else $p[0] + ($n // "") + ($p[1:] | join($o)) end
        end;
      .tool_input as $t
      | if ($t.edits | type) == "array"
        then reduce $t.edits[] as $e ($c; rep(.; $e.old_string; $e.new_string; ($e.replace_all // false)))
        else rep($c; $t.old_string; $t.new_string; ($t.replace_all // false)) end' 2>/dev/null) \
      || deny "could not apply this $TOOL to $FILE_PATH to check its coverage floors." "use Write with the whole file"
    check_floors "$(cat "$FILE_PATH")" "$AFTER"
  fi
fi

# ── /autoloop component scope: only active when .claude/.autoloop-scope exists ──
REPO_ROOT=$(git -C "$FILE_DIR" rev-parse --show-toplevel 2>/dev/null || git -C "$CWD" rev-parse --show-toplevel 2>/dev/null || pwd)
SCOPE_FILE="$REPO_ROOT/.claude/.autoloop-scope"
[ ! -f "$SCOPE_FILE" ] && exit 0
SCOPE=$(tr -d '[:space:]' < "$SCOPE_FILE")
[ -z "$SCOPE" ] && exit 0
grep -qE "$GUARD_SCOPE_ALWAYS_ERE" <<< "$FILE_PATH" && exit 0
# The scope must name a configured component; its region is
# GUARD_STOP_<name>_SCOPE_ERE, else (^|/)<name>(/|$). Anything else fails
# closed so a typo cannot disable the enforcement.
VALID=$(guard_components | tr '\n' ' ')
FOUND=no
for c in $VALID; do [ "$c" = "$SCOPE" ] && FOUND=yes; done
[ "$FOUND" = yes ] || deny "[SCOPE] unrecognized scope '$SCOPE'. Valid scopes: ${VALID:-none configured (GUARD_STOP_COMPONENT in .claude/guard.conf)}." "fix .claude/.autoloop-scope"
SCOPE_ERE=$(guard_component "$SCOPE" SCOPE_ERE "(^|/)$SCOPE(/|$)")
grep -qE "$SCOPE_ERE" <<< "$FILE_PATH" && exit 0
deny "[SCOPE] autoloop locked to $SCOPE. Cannot edit: $FILE_PATH" "keep this change inside the $SCOPE component, or split the rest into its own story"
