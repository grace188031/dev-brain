#!/usr/bin/env bash
# brain-guard.sh <session|prompt|bash|tool>: this repo's own fail-closed check
# for the dev-brain plugin (origin project story-53-4 AC "Fail closed when the plugin's guards
# are not loaded"). It is registered in .claude/settings.json and reads no
# plugin file, so it runs even when the plugin did not load (a fresh clone or
# worktree before `claude plugin install`, a failed fetch, the plugin
# uninstalled). GitHub protected branches stay the boundary; this stops a
# session without the plugin's guards from merging or launching /autopilot.
#
# The plugin's SessionStart hook writes <git common dir>/dev-brain/guards-<id>
# for each session, naming its plugin_root. The guards count as loaded only
# while that marker exists AND its plugin_root directory still exists. Else:
#   session  SessionStart: warn (a SessionStart exit 2 cannot block)
#   prompt   UserPromptSubmit: block a /autopilot or /dev-brain:autopilot prompt
#   bash     PreToolUse Bash|Monitor: deny `gh pr merge` (quoted too), the
#            REST merge endpoints, the GraphQL
#            merge and auto-merge mutations, and a GraphQL query read from a
#            file or stdin (it cannot be inspected)
#   tool     PreToolUse Skill|Agent|SlashCommand: deny the autopilot skill or
#            command and the autopilot-task agent
# Exit 2 with the reason on stderr blocks; every other path exits 0. When the
# hook input cannot be parsed, the raw input is matched instead, so unreadable
# input never allows a merge or a launch. Known limits (honest mistakes are
# caught, deliberate obfuscation is not chased; .claude/rules/merge-gates.md):
# a merge word built at run time (`X=merge; gh pr $X`), a marker an agent
# writes by hand, a plugin disabled mid-session (its marker stays until the
# next SessionStart); and, recorded after the origin project #1985 second
# review round
# (hard-stop rule: a fix round reopened its own class, so fixing stopped):
# a merge split over a backslash-newline, a hook input over ~64 KB (pipefail
# plus grep -q can end in SIGPIPE), and the no-jq fallback not unescaping
# \\ or \t. Follow-up: origin project story-53-4 Notes.
set -uo pipefail

MODE=${1:-}
INPUT=$(cat)

json() {
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$INPUT" | jq -r ".$1 // empty" 2>/dev/null
    return 0
  fi
  local key=${1##*.}
  printf '%s' "$INPUT" \
    | sed -nE 's/.*"'"$key"'"[[:space:]]*:[[:space:]]*"(([^"\\]|\\.)*)".*/\1/p' | head -1 \
    | sed -e 's/\\"/"/g' -e 's/\\n/\
/g'
}

# parse_ok: the input is a JSON object (jq), or looks like one (no jq).
parse_ok() {
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$INPUT" | jq -e 'type == "object"' >/dev/null 2>&1
  else
    printf '%s' "$INPUT" | grep -Eq '^[[:space:]]*\{'
  fi
}

guards_loaded() {
  local cwd session common marker root
  cwd=$(json cwd)
  { [ -n "$cwd" ] && [ -d "$cwd" ]; } || cwd=$PWD
  session=$(json session_id | tr -cd 'A-Za-z0-9_-')
  [ -n "$session" ] || return 1
  common=$(git -C "$cwd" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  marker="$common/dev-brain/guards-$session"
  [ -f "$marker" ] || return 1
  root=$(sed -n 's/^plugin_root=//p' "$marker" 2>/dev/null | head -1)
  [ -n "$root" ] && [ -d "$root" ]
}

HOW='Install and enable it: claude plugin install dev-brain@dev-brain --scope project, then restart the session (the pin is extraKnownMarketplaces.dev-brain in .claude/settings.json).'
AUTOPILOT_PROMPT_ERE='^[[:space:]]*/(dev-brain:)?autopilot([[:space:]]|$)'

case "$MODE" in
  session)
    # The plugin's own SessionStart hook may still be writing the marker.
    guards_loaded && exit 0
    sleep 0.5
    guards_loaded && exit 0
    echo "WARNING: the dev-brain plugin's guard hooks are NOT loaded in this session. gh pr merge and /autopilot are denied until they are. $HOW"
    exit 0
    ;;
  prompt)
    if parse_ok; then
      MATCH=$(json prompt | grep -E "$AUTOPILOT_PROMPT_ERE")
    else
      MATCH=$(printf '%s\n' "$INPUT" | grep -E '/(dev-brain:)?autopilot([^A-Za-z0-9_-]|$)')
    fi
    if [ -n "$MATCH" ]; then
      guards_loaded && exit 0
      echo "brain-guard: /autopilot is blocked because the dev-brain plugin's guard hooks are not loaded in this session. $HOW" >&2
      exit 2
    fi
    exit 0
    ;;
  bash)
    if parse_ok; then
      TEXT=$(json tool_input.command)
    else
      TEXT=$INPUT
    fi
    MERGE_ERE="gh([[:space:]]+[^[:space:]]+)*[[:space:]]+pr[[:space:]]+['\"]?merge['\"]?([^A-Za-z0-9_-]|\$)|pulls/[^[:space:]/]+/merge|/merges([^A-Za-z0-9_-]|\$)|mergePullRequest|enablePullRequestAutoMerge|gh[[:space:]]+api[[:space:]]+graphql.*(=@|--input)"
    if printf '%s\n' "$TEXT" | grep -Eq "$MERGE_ERE"; then
      guards_loaded && exit 0
      echo "brain-guard: this merge is denied because the dev-brain plugin's guard hooks are not loaded in this session (no wait-green or merge guard is active). $HOW" >&2
      exit 2
    fi
    exit 0
    ;;
  tool)
    if parse_ok; then
      TEXT=$(printf '%s\n%s\n%s' "$(json tool_input.skill)" "$(json tool_input.subagent_type)" "$(json tool_input.command)")
    else
      TEXT=$INPUT
    fi
    if printf '%s\n' "$TEXT" | grep -Eq '(^|[^A-Za-z0-9_-])autopilot(-task)?([^A-Za-z0-9_-]|$)'; then
      guards_loaded && exit 0
      echo "brain-guard: /autopilot and its task agents are blocked because the dev-brain plugin's guard hooks are not loaded in this session. $HOW" >&2
      exit 2
    fi
    exit 0
    ;;
  *)
    echo "brain-guard: unknown mode '$MODE' (session|prompt|bash|tool)" >&2
    exit 2
    ;;
esac
