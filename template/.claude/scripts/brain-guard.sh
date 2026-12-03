#!/usr/bin/env bash
# brain-guard.sh <session|prompt|bash|tool|edit>: this repo's own fail-closed
# check for the dev-brain plugin (origin project story-53-4 AC "Fail closed when
# the plugin's guards are not loaded"). It is registered in .claude/settings.json
# and reads no plugin file, so it runs even when the plugin did not load (a fresh
# clone or worktree before `claude plugin install`, a failed fetch, the plugin
# uninstalled). GitHub protected branches stay the boundary; this stops a
# session without the plugin's guards from merging, launching /autopilot, or
# doing what only those guards otherwise stop (origin project #1991 review H3).
#
# The plugin's SessionStart hook writes <git common dir>/dev-brain/guards-<id>
# for each session, naming its plugin_root. The guards count as loaded only
# while that marker exists AND its plugin_root directory still exists; then
# every mode exits 0 before any matching (the plugin's own hooks are the
# guard). The checkout is the hook's cwd, or $CLAUDE_PROJECT_DIR when that cwd
# is outside any repository (after a `cd`). Without the guards:
#   session  SessionStart: warn (a SessionStart exit 2 cannot block)
#   prompt   UserPromptSubmit: block a /autopilot or /dev-brain:autopilot prompt
#   bash     PreToolUse Bash|Monitor: deny
#            - merges: `gh pr merge` (quoted too, flags between pr and merge),
#              the REST merge endpoints, the GraphQL mergePullRequest,
#              enablePullRequestAutoMerge and mergeBranch mutations, and a
#              GraphQL query read from a file or stdin (it cannot be inspected);
#            - review-label writes: `gh pr|issue edit|create` adding the review
#              label (--add-label, --label, -l, -l<label>), a REST write to an
#              issue or PR (or its /labels) naming it, a /labels write whose
#              body comes from a file or stdin (--input, =@),
#              addLabelsToLabelable;
#            - release tags: `git push` with a force/delete/prune/mirror flag or
#              a +ref / :ref refspec that names --tags, --mirror, refs/tags/ or
#              a release tag, `git tag -d/--delete/-f/--force`, `gh release
#              delete`, a REST DELETE/PATCH on git/refs/tags; and a force or
#              delete push naming a protected branch (HEAD and a missing
#              refspec resolved to the current branch);
#            - marker names: .approval-*, .green-* (the main checkout's
#              .claude/), dev-brain/guards-*.
#            The merge, label, marker, REST and release rules read the whole
#            command; only the git push/tag rules read one simple command at a
#            time (split on ; & | ( ) < > and backticks, quoting ignored).
#   tool     PreToolUse Skill|Agent|SlashCommand: deny the autopilot skill or
#            command and the autopilot-task agent
#   edit     PreToolUse Write|Edit|MultiEdit|NotebookEdit: deny a file_path or
#            notebook_path naming one of those markers
# The review label, the release-tag ERE and the protected branches come from
# the checkout's .claude/guard.conf (GUARD_REVIEW_LABEL, GUARD_RELEASE_TAG_ERE,
# GUARD_PROTECTED_BRANCHES), read with sed and never sourced (an unquoted
# value's trailing ` # comment` is dropped); without it the defaults lean to
# deny: security-reviewed; a whole ref name with no `/` that ends in a version
# (v1.2.3, app-v1.2.3, refs/tags/1.0); main, master and staging.
# Exit 2 with the reason on stderr blocks; every other path exits 0. When the
# hook input cannot be parsed, the raw input is matched instead, so unreadable
# input never allows a merge or a launch. A command's backslash-newline
# continuations are joined before matching; every match reads a variable
# through a here-string (no `printf | grep -q` pipe, which under pipefail can
# end in SIGPIPE on a large input and read as "no match"), and a grep that
# fails (an invalid ERE from guard.conf, status 2) counts as a match.
# Known limits (honest mistakes are caught, deliberate obfuscation is not
# chased; .claude/rules/merge-gates.md):
#   - missed: a merge word or flag built at run time (`X=merge; gh pr $X`); a
#     marker named without its prefix after a `cd` (`cd .claude && touch
#     .green-5`); a label write through curl or another HTTP client; a plugin
#     disabled mid-session (its marker stays until the next SessionStart); the
#     no-jq fallback not decoding \uXXXX escapes; `gh "pr" merge 5` (a quoted
#     `pr`); a truncated script that still exits 0 (only the header comments
#     survive) fails open, since the settings wrapper checks only that the
#     file is non-empty;
#   - cost: linear in the lines that look like `git ... push` or `git ... tag`
#     when the guards are not loaded (measured about 4 ms per plain push line,
#     20 ms per force-push line);
#   - denied with the guards loaded: a hook cwd inside a DIFFERENT repository
#     (a nested clone), whose git common dir holds no marker for the session;
#   - allowed by design: creating a tag (`git push origin HEAD:refs/tags/<new>`,
#     `git tag -a`): only moving or deleting one is denied;
#   - denied though harmless (lean to deny): a merge or label rule matched in
#     text that only mentions it (`grep -rn "gh pr merge" docs/`), a review
#     label removed while another is added in one `gh pr edit` (flags are not
#     paired with their values), and `git tag -d/-f` on any tag.
# Follow-up: origin project story-53-4 Notes.
set -uo pipefail

MODE=${1:-}
case $MODE in session|prompt|bash|tool|edit) ;; *)
  echo "brain-guard: unknown mode '$MODE' (session|prompt|bash|tool|edit)" >&2
  exit 2 ;;
esac
INPUT=$(cat)

# has <text> <ERE> / has_i: match through a here-string, never a pipe. A grep
# error (status 2: an invalid ERE, grep unusable) counts as a match: fail closed.
has() { grep -Eq -- "$2" <<< "$1"; [ $? -ne 1 ]; }
has_i() { grep -Eiq -- "$2" <<< "$1"; [ $? -ne 1 ]; }
ere_escape() { printf '%s' "$1" | sed -e 's/[][\.*^$+?(){}|/]/\\&/g'; }

json() {
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$INPUT" | jq -r ".$1 // empty" 2>/dev/null
    return 0
  fi
  # No jq: the first "<key>":"..." string, then the JSON escapes \\ \" \t \n \/
  # (\\ goes through a placeholder byte so `\\n` stays a backslash and an n).
  local key=${1##*.} so=$'\001' tab=$'\t'
  printf '%s' "$INPUT" \
    | sed -nE 's/.*"'"$key"'"[[:space:]]*:[[:space:]]*"(([^"\\]|\\.)*)".*/\1/p' | head -1 \
    | sed -e 's/\\\\/'"$so"'/g' -e 's/\\"/"/g' -e 's/\\t/'"$tab"'/g' -e 's/\\\//\//g' -e 's/\\n/\
/g' -e 's/'"$so"'/\\/g'
}

# parse_ok: the input is a JSON object (jq), or looks like one (no jq).
parse_ok() {
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$INPUT" | jq -e 'type == "object"' >/dev/null 2>&1
  else
    has "$INPUT" '^[[:space:]]*\{'
  fi
}

CWD=$(json cwd)
{ [ -n "$CWD" ] && [ -d "$CWD" ]; } || CWD=$PWD
if ! git -C "$CWD" rev-parse --git-dir >/dev/null 2>&1 && [ -n "${CLAUDE_PROJECT_DIR:-}" ] && [ -d "$CLAUDE_PROJECT_DIR" ]; then
  CWD=$CLAUDE_PROJECT_DIR
fi

guards_loaded() {
  local session common marker root
  session=$(json session_id | tr -cd 'A-Za-z0-9_-')
  [ -n "$session" ] || return 1
  common=$(git -C "$CWD" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  marker="$common/dev-brain/guards-$session"
  [ -f "$marker" ] || return 1
  root=$(sed -n 's/^plugin_root=//p' "$marker" 2>/dev/null | head -1)
  [ -n "$root" ] && [ -d "$root" ]
}

# conf_get <KEY> <default>: the last value of KEY in the checkout's
# .claude/guard.conf: an unquoted value's comment (a value that is only a
# comment is empty, so the default applies), then the quotes,
# stripped. Parsed, never sourced.
conf_get() {
  local top v=""
  top=$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null)
  if [ -n "$top" ] && [ -f "$top/.claude/guard.conf" ]; then
    v=$(sed -nE "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$top/.claude/guard.conf" \
      | sed -E -e "/^['\"]/!s/(^|[[:space:]]+)#.*\$//" \
               -e "s/^'(.*)'[[:space:]]*(#.*)?\$/\1/; s/^\"(.*)\"[[:space:]]*(#.*)?\$/\1/; s/[[:space:]]+\$//" | tail -1)
  fi
  printf '%s' "${v:-$2}"
}

HOW='Install and enable it: claude plugin install dev-brain@dev-brain --scope project, then restart the session (the pin is extraKnownMarketplaces.dev-brain in .claude/settings.json).'
AUTOPILOT_PROMPT_ERE='^[[:space:]]*/(dev-brain:)?autopilot([[:space:]]|$)'
MARKER_ERE='\.(approval|green)-[A-Za-z0-9_]|dev-brain/guards-'
MARKER_WHY="approval and GREEN markers (.claude/.approval-*, .claude/.green-*) and the plugin's guards-loaded marker (dev-brain/guards-*) are written by the user, wait-green.sh and the plugin only; inspect one with the Read tool"

deny() {
  echo "brain-guard: $1 is denied because the dev-brain plugin's guard hooks are not loaded in this session. $HOW" >&2
  exit 2
}

# push_refs <segment>: the ref names a `git push` names, one per line: the
# first word after `push` is the remote and is skipped (so are -o and --repo
# values); quotes, a leading +, a src: side and refs/heads/ are stripped; HEAD
# and @ are resolved, and with no refspec the current branch is the ref.
push_refs() {
  local w seen=no skip=no remote=no n=0 ws=()
  read -ra ws <<< "$1"
  [ "${#ws[@]}" -gt 0 ] || return 0
  for w in "${ws[@]}"; do
    w=${w//\'/}; w=${w//\"/}
    if [ "$seen" = no ]; then [ "$w" = push ] && seen=yes; continue; fi
    if [ "$skip" = yes ]; then skip=no; continue; fi
    case $w in
      -o|--push-option|--repo|--receive-pack|--exec) skip=yes; continue ;;
      -*|'') continue ;;
    esac
    if [ "$remote" = no ]; then remote=yes; continue; fi
    n=$((n + 1))
    w=${w#+}; w=${w##*:}; w=${w#refs/heads/}
    case $w in HEAD|@) w=$(git -C "$CWD" symbolic-ref --short -q HEAD 2>/dev/null) ;; esac
    [ -n "$w" ] && printf '%s\n' "$w"
  done
  [ "$n" -gt 0 ] || git -C "$CWD" symbolic-ref --short -q HEAD 2>/dev/null
  return 0
}

# bash_reason <command>: what the command does that needs the plugin's guards, or nothing.
bash_reason() {
  local text=$1 seg segs refs label_ere tag_ere prot_ere b
  local gh='(^|[^A-Za-z0-9_.-])gh([[:space:]]+[^[:space:]]+)*[[:space:]]+'
  local git='(^|[^A-Za-z0-9_.-])git([[:space:]]+[^[:space:]]+)*[[:space:]]+'
  # flags (with an optional value) between a gh group and its subcommand
  local flags='([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*'
  local merge_ere="${gh}pr${flags}[[:space:]]+['\"]?merge['\"]?([^A-Za-z0-9_-]|\$)|pulls/[^[:space:]/]+/merge|/merges([^A-Za-z0-9_-]|\$)|mergePullRequest|enablePullRequestAutoMerge|mergeBranch|gh[[:space:]]+api[[:space:]]+graphql.*(=@|--input)"
  local write='(-X|--method)[[:space:]=]*(post|put|patch)|(^|[[:space:]])(-f|--field|--raw-field|--input)([[:space:]=]|$)'
  local body_in='(^|[[:space:]])--input([[:space:]=]|$)|=@'
  local destructive="(^|[[:space:]])(--force|--force-with-lease|--force-if-includes|--delete|--prune|--mirror)([[:space:]=]|\$)|(^|[[:space:]])-[A-Za-z]*[fd][A-Za-z]*([[:space:]]|\$)|(^|[[:space:]])['\"]?[+:][^[:space:]]"
  local tag_flags='(^|[[:space:]])(--delete|--force)([[:space:]=]|$)|(^|[[:space:]])-[A-Za-z]*[df][A-Za-z]*([[:space:]]|$)'
  local git_word='(^|[^A-Za-z0-9_.-])git[[:space:]]'
  local tag_re="${git}tag([[:space:]]|\$)" push_re="${git}push([[:space:]]|\$)"

  # Whole-command rules: quoting cannot move a flag away from its command here.
  has "$text" "$merge_ere" && { echo "this merge"; return; }
  has "$text" "$MARKER_ERE" && { echo "a command naming a marker file ($MARKER_WHY)"; return; }
  has_i "$text" 'addLabelsToLabelable' && { echo "a GraphQL label mutation"; return; }
  if has_i "$text" '(^|[^A-Za-z0-9_.-])gh[[:space:]]'; then
    label_ere=$(ere_escape "$(conf_get GUARD_REVIEW_LABEL security-reviewed)")
    if has_i "$text" "${gh}(pr|issue)([[:space:]]+[^[:space:]]+)*[[:space:]]+(edit|create)([[:space:]]|\$)" && has_i "$text" "$label_ere" \
       && has_i "$text" '(^|[[:space:]])(--add-label|--label)([[:space:]=]|$)|(^|[[:space:]])-l'; then
      echo "adding the review label (only the user adds it)"; return
    fi
    if has_i "$text" "${gh}api([[:space:]]|\$)" && has_i "$text" '(issues|pulls)/[^/[:space:]]+'; then
      if { has_i "$text" "$label_ere" && has_i "$text" "$write"; } || { has_i "$text" '/labels' && has_i "$text" "$body_in"; }; then
        echo "a REST label write that adds (or may add) the review label"; return
      fi
    fi
    if has_i "$text" 'git/refs/tags' && has_i "$text" '(-X|--method)[[:space:]=]*(delete|patch)'; then
      echo "a REST delete or move of a tag ref"; return
    fi
    has "$text" "${gh}release${flags}[[:space:]]+delete([[:space:]]|\$)" && { echo "gh release delete"; return; }
  fi

  # git push / git tag: one simple command at a time.
  has "$text" "$git_word" || return 0
  tag_ere=$(conf_get GUARD_RELEASE_TAG_ERE '^(refs/tags/)?([^/[:space:]]*[_-])?v?[0-9]+(\.[0-9]+)+[^/[:space:]]*$')
  prot_ere=""
  set -f   # a * in the value is a branch name, never a glob
  for b in $(conf_get GUARD_PROTECTED_BRANCHES 'main master staging'); do
    prot_ere="${prot_ere:+$prot_ere|}$(ere_escape "$b")"
  done
  set +f
  prot_ere="^(${prot_ere:-main})\$"
  # shellcheck disable=SC2020  # each of the eight characters becomes a newline
  segs=$(printf '%s\n' "$text" | tr ';&|()<>`' '\n\n\n\n\n\n\n\n')
  while IFS= read -r seg; do
    # bash regex first (no fork per line); grep only for a git tag or push command
    [[ $seg =~ $tag_re || $seg =~ $push_re ]] || continue
    if [[ $seg =~ $tag_re ]] && has "$seg" "$tag_flags"; then
      echo "git tag -d/-f (deletes or moves a tag)"; return
    fi
    if [[ $seg =~ $push_re ]] && has "$seg" "$destructive"; then
      refs=$(push_refs "$seg")
      if has "$seg" '(^|[[:space:]])--(tags|mirror)([[:space:]=]|$)|refs/tags/' || has "$refs" "$tag_ere"; then
        echo "a push that deletes or force-updates tags (release tags are never moved or deleted)"; return
      fi
      has "$refs" "$prot_ere" && { echo "a force or delete push to a protected branch"; return; }
    fi
  done <<< "$segs"
}

if [ "$MODE" = session ]; then
  # The plugin's own SessionStart hook may still be writing the marker.
  guards_loaded && exit 0
  sleep 0.5
  guards_loaded && exit 0
  echo "WARNING: the dev-brain plugin's guard hooks are NOT loaded in this session. gh pr merge, /autopilot, review-label writes, release-tag deletes and marker writes are denied until they are. $HOW"
  exit 0
fi

# Every other mode: with the guards loaded there is nothing to check.
guards_loaded && exit 0

case "$MODE" in
  prompt)
    if parse_ok; then
      has "$(json prompt)" "$AUTOPILOT_PROMPT_ERE" && deny "/autopilot"
    else
      has "$INPUT" '/(dev-brain:)?autopilot([^A-Za-z0-9_-]|$)' && deny "/autopilot"
    fi
    ;;
  bash)
    if parse_ok; then
      TEXT=$(json tool_input.command)
    else
      TEXT=$INPUT
    fi
    BSNL=$'\\\n'
    TEXT=${TEXT//"$BSNL"/}   # join backslash-newline continuations, as the shell does
    REASON=$(bash_reason "$TEXT")
    [ -n "$REASON" ] && deny "$REASON"
    ;;
  tool)
    if parse_ok; then
      TEXT=$(printf '%s\n%s\n%s' "$(json tool_input.skill)" "$(json tool_input.subagent_type)" "$(json tool_input.command)")
    else
      TEXT=$INPUT
    fi
    has "$TEXT" '(^|[^A-Za-z0-9_-])autopilot(-task)?([^A-Za-z0-9_-]|$)' && deny "/autopilot or its task agent"
    ;;
  edit)
    if parse_ok; then
      TEXT=$(printf '%s\n%s' "$(json tool_input.file_path)" "$(json tool_input.notebook_path)")
    else
      TEXT=$INPUT
    fi
    has "$TEXT" "$MARKER_ERE" && deny "an edit of a marker file ($MARKER_WHY)"
    ;;
esac
exit 0
