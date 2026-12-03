#!/usr/bin/env bash
# Self-tests for .claude/scripts/brain-guard.sh (origin project story-53-4
# fail-closed check) and for its registrations in .claude/settings.json. Every
# case runs against a throwaway git repo; nothing touches the real checkout.
# Run: bash .claude/scripts/tests/test-brain-guard.sh
# BRAIN_GUARD_SETTINGS overrides the settings file checked (default: the
# consumer's .claude/settings.json; dev-brain's CI points it at
# template/.claude/settings.example.json).
# shellcheck disable=SC2016  # commands under test are literal text in single quotes
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SCRIPT=$(cd "$HERE/.." && pwd)/brain-guard.sh
SETTINGS=${BRAIN_GUARD_SETTINGS:-$(cd "$HERE/../.." && pwd)/settings.json}
[ -f "$SETTINGS" ] || { echo "settings file not found: $SETTINGS (set BRAIN_GUARD_SETTINGS)" >&2; exit 1; }
TMPROOT=$(mktemp -d "${TMPDIR:-/tmp}/brain-guard-tests.XXXXXX")
trap 'rm -rf "$TMPROOT"' EXIT
command -v jq >/dev/null 2>&1 || { echo "jq is required to build the fixtures" >&2; exit 1; }
PASS=0
FAIL=0

g() { git -c core.hooksPath=/dev/null -c commit.gpgsign=false "$@"; }

REPO="$TMPROOT/repo"
g init -q -b main "$REPO"
g -C "$REPO" config user.email t@example.invalid
g -C "$REPO" config user.name fixture
echo base > "$REPO/README"
g -C "$REPO" add README && g -C "$REPO" commit -q -m init
WT="$TMPROOT/wt"
g -C "$REPO" worktree add -q -b feat/root/story-99-1-wt "$WT" >/dev/null 2>&1
MDIR="$REPO/.git/dev-brain"
PLUGIN="$TMPROOT/plugin"
mkdir -p "$PLUGIN"

# loaded <session> [plugin_root]: write the marker the plugin's SessionStart hook writes.
loaded() { mkdir -p "$MDIR" && printf 'plugin_root=%s\nversion=0.1.1\n' "${2:-$PLUGIN}" > "$MDIR/guards-$1"; }
unload() { rm -rf "$MDIR"; }

# check <name> <expected exit> <mode> <stdin>
check() {
  local name=$1 want=$2 mode=$3 input=$4 got
  printf '%s' "$input" | bash "$SCRIPT" "$mode" >/dev/null 2>&1
  got=$?
  if [ "$got" = "$want" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $name (exit $got, want $want)"; fi
}
# checkx <name> <expected exit> <mode> <stdin> [VAR=value...]: check with extra environment.
checkx() {
  local name=$1 want=$2 mode=$3 input=$4 got
  shift 4
  printf '%s' "$input" | env "$@" bash "$SCRIPT" "$mode" >/dev/null 2>&1
  got=$?
  if [ "$got" = "$want" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $name (exit $got, want $want)"; fi
}
# ok_if <name> <condition...>: one PASS or FAIL from a test command.
ok_if() { local name=$1; shift; if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $name"; fi; }

bash_in() { jq -cn --arg c "$1" --arg s "${2:-s1}" --arg d "${3:-$REPO}" --arg desc "${4:-}" '{session_id:$s, cwd:$d, tool_name:"Bash", tool_input:{command:$c, description:$desc}}'; }
prompt_in() { jq -cn --arg p "$1" --arg s "${2:-s1}" --arg d "${3:-$REPO}" '{session_id:$s, cwd:$d, prompt:$p}'; }
tool_in() { jq -cn --arg t "$1" --arg k "$2" --arg v "$3" --arg d "$REPO" '{session_id:"s1", cwd:$d, tool_name:$t, tool_input:{($k):$v}}'; }

# ── bash mode ──
unload
check "merge denied without marker" 2 bash "$(bash_in 'gh pr merge 12 --merge --match-head-commit abc')"
check "merge with -R flag denied" 2 bash "$(bash_in 'gh -R o/r pr merge 12')"
check "merge by full path denied" 2 bash "$(bash_in '/opt/homebrew/bin/gh pr merge 12')"
check "quoted merge word denied" 2 bash "$(bash_in "gh pr 'merge' 12")"
check "REST pulls merge denied" 2 bash "$(bash_in 'gh api -X PUT repos/o/r/pulls/12/merge')"
check "REST merges endpoint denied" 2 bash "$(bash_in 'gh api -X POST repos/o/r/merges -f base=staging')"
check "GraphQL merge denied" 2 bash "$(bash_in 'gh api graphql -f query=mutation{mergePullRequest(input:{})}')"
check "GraphQL auto-merge denied" 2 bash "$(bash_in 'gh api graphql -f query=mutation{enablePullRequestAutoMerge(input:{})}')"
check "GraphQL query from a file denied" 2 bash "$(bash_in 'gh api graphql -F query=@m.graphql')"
check "unparseable input with a merge denied" 2 bash 'not json gh pr merge 12'
check "missing session id denied" 2 bash "$(jq -cn --arg d "$REPO" '{cwd:$d, tool_input:{command:"gh pr merge 1"}}')"
check "other commands allowed without marker" 0 bash "$(bash_in 'gh pr view 12')"
check "a merge-prefixed subcommand is not a merge" 0 bash "$(bash_in 'gh pr merge-status 12')"
check "a merge named only in the description is allowed" 0 bash "$(bash_in 'ls' s1 "$REPO" 'before gh pr merge')"
loaded s1
check "merge allowed with marker" 0 bash "$(bash_in 'gh pr merge 12 --merge')"
check "another session's marker does not count" 2 bash "$(bash_in 'gh pr merge 12' s2)"
check "linked worktree reads the common dir marker" 0 bash "$(bash_in 'gh pr merge 12' s1 "$WT")"
check "session id is sanitised (no path escape)" 2 bash "$(bash_in 'gh pr merge 12' '../guards-s1')"
loaded s1 "$TMPROOT/uninstalled"
check "marker whose plugin_root is gone does not count" 2 bash "$(bash_in 'gh pr merge 12')"

# ── bash mode: the gaps a session without the plugin's guards had (origin project #1991 H3) ──
unload
# Merges the first rule missed.
check "GraphQL mergeBranch denied" 2 bash "$(bash_in 'gh api graphql -f query=mutation{mergeBranch(input:{base:"main",head:"x"}){clientMutationId}}')"
check "merge split over a backslash-newline denied" 2 bash "$(bash_in $'gh pr \\\n  merge 12')"
check "merge split before the gh word denied" 2 bash "$(bash_in $'cd /x && \\\ngh pr merge 12')"
# A hook input far over a pipe buffer (64 KB), many lines after the merge line: a
# `printf | grep -q` under pipefail ends in SIGPIPE there and read as "no match".
# The JSON is built from stdin (Linux caps one argv string at 128 KiB).
BIG=$(awk 'BEGIN { for (i = 0; i < 20000; i++) print "echo line " i }')
big_in() { printf '%s\n%s' "$1" "$BIG" | jq -Rsc --arg d "$REPO" '{session_id:"s1", cwd:$d, tool_name:"Bash", tool_input:{command:.}}'; }
check "a hook input over 64 KB with a merge on its first line denied" 2 bash "$(big_in 'gh pr merge 12')"
check "a hook input over 64 KB with a tag delete on its first line denied" 2 bash "$(big_in 'git push --delete origin v1.2.3')"
check "a hook input over 64 KB without a merge allowed" 0 bash "$(big_in 'echo start')"
# Review-label writes (the default label: no guard.conf in this repo).
check "gh pr edit --add-label review label denied" 2 bash "$(bash_in 'gh pr edit 5 --add-label security-reviewed')"
check "review label in a list, any case, denied" 2 bash "$(bash_in 'gh pr edit 5 --add-label bug,Security-Reviewed')"
check "gh issue edit -l review label denied" 2 bash "$(bash_in 'gh issue edit 5 -l security-reviewed')"
check "gh pr create --label review label denied" 2 bash "$(bash_in 'gh pr create --title t --body b --label security-reviewed')"
check "REST POST of the review label denied" 2 bash "$(bash_in 'gh api repos/o/r/issues/5/labels -f "labels[]=security-reviewed"')"
check "REST PATCH of an issue's labels denied" 2 bash "$(bash_in 'gh api -X PATCH repos/o/r/issues/5 -f "labels[]=security-reviewed"')"
check "REST /labels write from a file denied" 2 bash "$(bash_in 'gh api repos/o/r/issues/5/labels --input body.json')"
check "REST /labels write from stdin (=@) denied" 2 bash "$(bash_in 'gh api repos/o/r/pulls/5/labels -F labels=@-')"
check "GraphQL addLabelsToLabelable denied" 2 bash "$(bash_in 'gh api graphql -f query=mutation{addLabelsToLabelable(input:{labelableId:"x",labelIds:["y"]}){clientMutationId}}')"
check "another label allowed" 0 bash "$(bash_in 'gh pr edit 5 --add-label bug')"
check "removing the review label allowed" 0 bash "$(bash_in 'gh pr edit 5 --remove-label security-reviewed')"
check "REST DELETE of the review label allowed" 0 bash "$(bash_in 'gh api -X DELETE repos/o/r/issues/5/labels/security-reviewed')"
check "listing PRs by the review label allowed" 0 bash "$(bash_in 'gh pr list --label security-reviewed')"
check "reading a PR's labels allowed" 0 bash "$(bash_in "gh api repos/o/r/issues/5 --jq '.labels[].name' | grep security-reviewed")"
# Release tags (default release-tag shape: a version-like word) and protected branches.
check "git push --delete of a version tag denied" 2 bash "$(bash_in 'git push --delete origin v1.2.3')"
check "git push :refs/tags/ denied" 2 bash "$(bash_in 'git push origin :refs/tags/anything')"
check "git push +tag refspec denied" 2 bash "$(bash_in 'git push origin +frontend-v1.4.0')"
check "git push -f of a version tag denied" 2 bash "$(bash_in 'git push -f origin backend-v2.0.1')"
check "git push --tags --force denied" 2 bash "$(bash_in 'git push --tags --force origin')"
check "git push --prune --tags denied" 2 bash "$(bash_in 'git push --prune origin --tags')"
check "git push --mirror denied" 2 bash "$(bash_in 'git push --mirror origin')"
check "git -C dir push --force refs/tags/ denied" 2 bash "$(bash_in 'git -C /tmp/x push --force origin refs/tags/v1.0.0')"
check "git push --force to a protected branch denied" 2 bash "$(bash_in 'git push --force origin main')"
check "git push +main refspec denied" 2 bash "$(bash_in 'git push origin +HEAD:refs/heads/main')"
check "git push --force-with-lease HEAD on main denied" 2 bash "$(bash_in 'git push --force-with-lease origin HEAD')"
check "git push --force with no refspec on main denied" 2 bash "$(bash_in 'git push --force')"
check "git push -f origin with no refspec on main denied" 2 bash "$(bash_in 'git push -f origin')"
check "git push --force with no refspec from a feature worktree allowed" 0 bash "$(bash_in 'git push --force origin' s1 "$WT")"
check "a force-push of a branch whose path holds a version allowed" 0 bash "$(bash_in 'git push -f origin feat/v1.2-fix')"
check "git tag -d denied" 2 bash "$(bash_in 'git tag -d v1.2.3')"
check "git tag --delete denied" 2 bash "$(bash_in 'git tag --delete frontend-v1.0.0')"
check "git tag -f denied" 2 bash "$(bash_in 'git tag -f v1.2.3 abc123')"
check "git tag -fa denied" 2 bash "$(bash_in 'git tag -fa v1.2.3 -m x')"
check "gh release delete denied" 2 bash "$(bash_in 'gh release delete v1.2.3 --yes')"
check "REST DELETE of a tag ref denied" 2 bash "$(bash_in 'gh api -X DELETE repos/o/r/git/refs/tags/v1.2.3')"
check "REST PATCH of a tag ref denied" 2 bash "$(bash_in 'gh api --method PATCH repos/o/r/git/refs/tags/v1.2.3 -f sha=abc -F force=true')"
check "git push of a feature branch allowed" 0 bash "$(bash_in 'git push origin feat/x')"
check "git push -u origin HEAD from a feature worktree allowed" 0 bash "$(bash_in 'git push -u origin HEAD' s1 "$WT")"
check "git push --force-with-lease of a feature branch allowed" 0 bash "$(bash_in 'git push --force-with-lease origin feat/x')"
check "git push --force-with-lease HEAD from a feature worktree allowed" 0 bash "$(bash_in 'git push --force-with-lease origin HEAD' s1 "$WT")"
check "git push --delete of a feature branch allowed" 0 bash "$(bash_in 'git push origin --delete feat/old')"
check "plain push of a release tag by name allowed" 0 bash "$(bash_in 'git push origin frontend-v1.4.0')"
check "git push --tags without force allowed" 0 bash "$(bash_in 'git push --tags origin')"
check "git tag -a allowed" 0 bash "$(bash_in 'git tag -a v1.2.3 -m "release 1.2.3"')"
check "git tag -l allowed" 0 bash "$(bash_in 'git tag -l "v1.*"')"
check "gh release view allowed" 0 bash "$(bash_in 'gh release view v1.2.3')"
check "gh release delete-asset is not gh release delete" 0 bash "$(bash_in 'gh release delete-asset v1.2.3 notes.txt')"
check "reading a tag ref allowed" 0 bash "$(bash_in 'gh api repos/o/r/git/refs/tags/v1.2.3')"
# Marker names.
check "touching an approval marker denied" 2 bash "$(bash_in 'touch .claude/.approval-story-1-1')"
check "writing a GREEN marker denied" 2 bash "$(bash_in "printf 'sha=x' > /repo/.claude/.green-12")"
check "writing a guards-loaded marker by hand denied" 2 bash "$(bash_in "mkdir -p .git/dev-brain && echo plugin_root=/x > .git/dev-brain/guards-s1")"
check "a .claude path that is not a marker allowed" 0 bash "$(bash_in 'cat .claude/guard.conf')"
check "unparseable input naming a marker denied" 2 bash 'not json touch .claude/.green-5'
# Review fix round (origin project #1991 follow-up): spellings the first version missed.
# Label rules read the whole command: quoting can put the flag in another "segment".
check "label after a multi-line heredoc body denied" 2 bash "$(bash_in "$(printf '%s\n' 'gh pr create --title "x" --body "$(cat <<'"'"'EOF'"'"'' 'line one' 'line two' 'EOF' ')" --label security-reviewed')")"
check "label after a body holding ; denied" 2 bash "$(bash_in 'gh pr create --title x --body "fix a; b" --label security-reviewed')"
check "label after a body holding & denied" 2 bash "$(bash_in 'gh pr edit 5 --body "a & b" --add-label security-reviewed')"
check "REST label after a field holding | denied" 2 bash "$(bash_in 'gh api repos/o/r/issues/5/labels -f "note=a|b" -f "labels[]=security-reviewed"')"
check "glued -l<label> denied" 2 bash "$(bash_in 'gh pr create -t x -b y -lsecurity-reviewed')"
check "REST label write with a variable PR id denied" 2 bash "$(bash_in 'gh api "repos/o/r/issues/$PR/labels" -f "labels[]=security-reviewed"')"
check "gh pr -R o/r merge denied" 2 bash "$(bash_in 'gh pr -R o/r merge 12')"
check "gh pr --repo o/r merge denied" 2 bash "$(bash_in 'gh pr --repo o/r merge 5')"
check "force-push to main inside a subshell denied" 2 bash "$(bash_in '(cd /x && git push --force origin main)')"
check "force-push to main glued to a redirect denied" 2 bash "$(bash_in 'git push --force origin main>/tmp/log')"
check "a merge inside \$( ) denied" 2 bash "$(bash_in 'out=$(gh pr merge 12 --merge)')"
check "a label add inside \$( ) denied" 2 bash "$(bash_in 'x=$(gh pr edit 5 --add-label security-reviewed)')"
check "force-push to main in a backtick denied" 2 bash "$(bash_in 'echo `git push -f origin main`')"
check "the remote word is not a branch (git push -f staging feat/x)" 0 bash "$(bash_in 'git push -f staging feat/x')"
check "a branch path holding -v0.1.4 is not a release tag" 0 bash "$(bash_in 'git push --force-with-lease origin chore/release-v0.1.4')"
check "git push -o value is not a ref" 0 bash "$(bash_in 'git push -f -o ci.skip origin feat/x')"
# Cost: prose that only contains the letters gh/git ("through", "github") is not inspected word by word.
PROSE=$(awk 'BEGIN { print "cat > notes.md <<'"'"'EOF'"'"'"; for (i = 0; i < 2000; i++) print "line " i " goes through the github docs"; print "EOF" }')
T0=$(date +%s); check "a 2000-line prose heredoc is allowed" 0 bash "$(printf '%s' "$PROSE" | jq -Rsc --arg d "$REPO" '{session_id:"s1", cwd:$d, tool_input:{command:.}}')"; T1=$(date +%s)
ok_if "... in under 10 seconds without the guards (took $((T1 - T0)) s)" [ $((T1 - T0)) -lt 10 ]
# Fail closed on a broken pattern: an ERE grep cannot compile counts as a match.
IREPO="$TMPROOT/invalid-ere-repo"
g init -q -b main "$IREPO"; mkdir -p "$IREPO/.claude"
printf "GUARD_RELEASE_TAG_ERE='^(v[0-9]+'\n" > "$IREPO/.claude/guard.conf"
check "an invalid GUARD_RELEASE_TAG_ERE still denies a tag delete" 2 bash "$(bash_in 'git push --delete origin v1.2.3' s1 "$IREPO")"
# guard.conf: an unquoted value with a trailing comment; a glob value is not expanded.
TREPO="$TMPROOT/trailing-comment-repo"
g init -q -b main "$TREPO"; mkdir -p "$TREPO/.claude"
printf 'GUARD_REVIEW_LABEL=security-reviewed   # only the user adds it\nGUARD_PROTECTED_BRANCHES=main *\n' > "$TREPO/.claude/guard.conf"
check "an unquoted label with a trailing comment still denies" 2 bash "$(bash_in 'gh pr edit 5 --add-label security-reviewed' s1 "$TREPO")"
# A comment-only value is no value: the default applies.
for v in ' # default' '#x'; do
  printf 'GUARD_REVIEW_LABEL=%s\nGUARD_RELEASE_TAG_ERE=%s\n' "$v" "$v" > "$TREPO/.claude/guard.conf"
  check "GUARD_REVIEW_LABEL='$v' falls back to the default label" 2 bash "$(bash_in 'gh pr edit 5 --add-label security-reviewed' s1 "$TREPO")"
  check "GUARD_RELEASE_TAG_ERE='$v' falls back to the default tag ERE" 2 bash "$(bash_in 'git push --delete origin v1.2.3' s1 "$TREPO")"
done
GLOBDIR="$TMPROOT/globdir"; mkdir -p "$GLOBDIR"; : > "$GLOBDIR/feat-glob"
got=$(cd "$GLOBDIR" && printf '%s' "$(bash_in 'git push -f origin feat-glob' s1 "$TREPO")" | bash "$SCRIPT" bash >/dev/null 2>&1; echo $?)
ok_if "a * in GUARD_PROTECTED_BRANCHES is not globbed against the cwd (exit $got)" [ "$got" = 0 ]
# The hook cwd outside the repository (after a cd): the project dir is the checkout.
loaded s1
checkx "guards loaded, cwd outside the repo, CLAUDE_PROJECT_DIR set: allowed" 0 bash "$(bash_in 'gh pr merge 12' s1 "$TMPROOT")" CLAUDE_PROJECT_DIR="$REPO"
T0=$(date +%s); check "a 2000-line prose heredoc with the guards loaded" 0 bash "$(printf '%s' "$PROSE" | jq -Rsc --arg d "$REPO" '{session_id:"s1", cwd:$d, tool_input:{command:.}}')"; T1=$(date +%s)
ok_if "... in under 10 seconds with the guards loaded (took $((T1 - T0)) s)" [ $((T1 - T0)) -lt 10 ]
unload
checkx "guards not loaded, cwd outside the repo: still denied" 2 bash "$(bash_in 'gh pr merge 12' s1 "$TMPROOT")" CLAUDE_PROJECT_DIR="$REPO"

# With the guards loaded, the plugin's own Bash hook is the guard: brain-guard steps aside.
loaded s1
check "review-label write allowed with marker" 0 bash "$(bash_in 'gh pr edit 5 --add-label security-reviewed')"
check "tag delete allowed with marker" 0 bash "$(bash_in 'git push --delete origin v1.2.3')"
check "marker command allowed with marker" 0 bash "$(bash_in 'touch .claude/.approval-story-1-1')"
check "mergeBranch allowed with marker" 0 bash "$(bash_in 'gh api graphql -f query=mutation{mergeBranch(input:{})}')"
unload

# The project's own values come from its .claude/guard.conf (read, never sourced).
CREPO="$TMPROOT/conf-repo"
g init -q -b trunk "$CREPO"
mkdir -p "$CREPO/.claude"
cat > "$CREPO/.claude/guard.conf" <<EOF
# comment line
GUARD_PROTECTED_BRANCHES=\$(touch $TMPROOT/sourced)
GUARD_PROTECTED_BRANCHES='trunk release'
GUARD_RELEASE_TAG_ERE='^(refs/tags/)?app-v[0-9.]+$'
GUARD_REVIEW_LABEL="Ready-For-Merge"   # trailing comment
EOF
check "guard.conf review label denied" 2 bash "$(bash_in 'gh pr edit 5 --add-label ready-for-merge' s1 "$CREPO")"
check "guard.conf: the default label is then an ordinary label" 0 bash "$(bash_in 'gh pr edit 5 --add-label security-reviewed' s1 "$CREPO")"
check "guard.conf release tag ERE: delete denied" 2 bash "$(bash_in 'git push --delete origin app-v1.2' s1 "$CREPO")"
check "guard.conf release tag ERE: a non-release tag delete allowed" 0 bash "$(bash_in 'git push --delete origin nightly' s1 "$CREPO")"
check "guard.conf protected branch: force-push denied" 2 bash "$(bash_in 'git push --force origin release' s1 "$CREPO")"
check "guard.conf protected branches replace the default" 0 bash "$(bash_in 'git push --force origin main' s1 "$CREPO")"
if [ ! -e "$TMPROOT/sourced" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: guard.conf was executed, not parsed"; fi

# ── prompt mode ──
unload
check "/autopilot blocked without marker" 2 prompt "$(prompt_in '/autopilot --stories backend/story-1-1')"
check "/dev-brain:autopilot blocked without marker" 2 prompt "$(prompt_in '  /dev-brain:autopilot')"
check "unparseable prompt with /autopilot blocked" 2 prompt 'garbage /autopilot'
check "other prompt allowed" 0 prompt "$(prompt_in 'what does /autopilot do?')"
check "/autopilotx is not /autopilot" 0 prompt "$(prompt_in '/autopilotx')"
loaded s1
check "/autopilot allowed with marker" 0 prompt "$(prompt_in '/autopilot')"

# ── tool mode (Skill, Agent, SlashCommand) ──
unload
check "autopilot skill denied" 2 tool "$(tool_in Skill skill autopilot)"
check "dev-brain:autopilot skill denied" 2 tool "$(tool_in Skill skill dev-brain:autopilot)"
check "autopilot-task agent denied" 2 tool "$(tool_in Agent subagent_type autopilot-task)"
check "/autopilot slash command denied" 2 tool "$(tool_in SlashCommand command '/autopilot --dry-run')"
check "unparseable tool input naming autopilot denied" 2 tool 'garbage autopilot'
check "other skill allowed" 0 tool "$(tool_in Skill skill save)"
check "other agent allowed" 0 tool "$(tool_in Agent subagent_type security-reviewer)"
loaded s1
check "autopilot skill allowed with marker" 0 tool "$(tool_in Skill skill autopilot)"

# ── edit mode (Write, Edit, MultiEdit, NotebookEdit): marker paths ──
unload
check "Write of an approval marker denied" 2 edit "$(tool_in Write file_path "$REPO/.claude/.approval-story-1-1")"
check "Edit of a GREEN marker denied" 2 edit "$(tool_in Edit file_path "$REPO/.claude/.green-12")"
check "Write of a guards-loaded marker denied" 2 edit "$(tool_in Write file_path "$REPO/.git/dev-brain/guards-s1")"
check "NotebookEdit naming a marker path denied" 2 edit "$(tool_in NotebookEdit notebook_path "$REPO/.claude/.green-1")"
check "unparseable edit input naming a marker denied" 2 edit 'garbage .claude/.approval-x'
check "an ordinary file edit allowed" 0 edit "$(tool_in Edit file_path "$REPO/src/app.ts")"
check "a marker named only in the content is allowed" 0 edit "$(jq -cn --arg d "$REPO" '{session_id:"s1", cwd:$d, tool_name:"Write", tool_input:{file_path:($d + "/notes.md"), content:"see .claude/.green-12"}}')"
loaded s1
check "marker edit allowed with marker (the plugin's edit hook guards it)" 0 edit "$(tool_in Write file_path "$REPO/.claude/.approval-story-1-1")"
unload

# ── no jq: the sed fallback (BSD sed on macOS, GNU sed on Linux) ──
# A bin directory holding only the tools the script uses, so `command -v jq` fails.
NOJQ="$TMPROOT/nojq-bin"
mkdir -p "$NOJQ"
for t in git sed grep head tail tr cat sleep; do
  p=$(command -v "$t") && ln -s "$p" "$NOJQ/$t"
done
nojq_check() {   # nojq_check <name> <expected exit> <mode> <stdin>
  local got
  printf '%s' "$4" | PATH="$NOJQ" "$BASH" "$SCRIPT" "$3" >/dev/null 2>&1
  got=$?
  if [ "$got" = "$2" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: no jq: $1 (exit $got, want $2)"; fi
}
if PATH="$NOJQ" "$BASH" -c 'command -v jq' >/dev/null 2>&1; then
  FAIL=$((FAIL + 1)); echo "FAIL: jq is still reachable from the no-jq PATH"
else
  nojq_check "merge denied" 2 bash "$(bash_in 'gh pr merge 12')"
  nojq_check "other command allowed" 0 bash "$(bash_in 'gh pr view 12')"
  nojq_check "merge split over a backslash-newline denied" 2 bash "$(bash_in $'gh pr \\\n merge 12')"
  nojq_check "tab-separated merge (JSON \\t) denied" 2 bash "$(bash_in $'gh\tpr\tmerge 12')"
  nojq_check "a merge after an escaped backslash denied" 2 bash "$(bash_in 'echo a\\b; gh pr merge 12')"
  nojq_check "review-label write denied" 2 bash "$(bash_in 'gh pr edit 5 --add-label "security-reviewed"')"
  nojq_check "release tag delete denied" 2 bash "$(bash_in 'git push --delete origin v1.2.3')"
  nojq_check "marker edit denied" 2 edit "$(tool_in Write file_path "$REPO/.claude/.green-3")"
  nojq_check "ordinary edit allowed" 0 edit "$(tool_in Write file_path "$REPO/README")"
  loaded s1
  nojq_check "merge allowed with marker" 0 bash "$(bash_in 'gh pr merge 12')"
  unload
fi

# ── session mode: warns, never blocks ──
unload
out=$(prompt_in '' | bash "$SCRIPT" session 2>&1); rc=$?
if [ "$rc" = 0 ] && printf '%s' "$out" | grep -q 'NOT loaded'; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: session warns without marker (exit $rc)"; fi
loaded s1
out=$(prompt_in '' | bash "$SCRIPT" session 2>&1); rc=$?
if [ "$rc" = 0 ] && [ -z "$out" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: session silent with marker (exit $rc)"; fi

check "unknown mode refused" 2 nope "$(bash_in 'ls')"

# ── the settings.json registrations: every mode is wired, and a missing script fails closed ──
# brain_cmds <settings>: every hook command naming brain-guard.sh (hooks without a command,
# such as a prompt hook, are skipped).
brain_cmds() { jq -r '[.hooks[]?[]?.hooks[]? | (.command? // "") | select(contains("brain-guard.sh"))] | .[]' "$1"; }
# reg_check <settings> <label>: each of the five modes registered exactly once.
reg_check() {
  local mode n
  for mode in session prompt bash tool edit; do
    n=$(jq --arg m "\"\$f\" $mode;" '[.hooks[]?[]?.hooks[]? | (.command? // "") | select(contains("brain-guard.sh") and contains($m))] | length' "$1" 2>&1)
    if [ "$n" = 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $2 registers brain-guard $mode '$n' times, want 1"; fi
  done
}
reg_check "$SETTINGS" "settings.json"
# A consumer's settings.json may hold other hooks, some with no command at all.
jq '.hooks.PreToolUse += [{"matcher": "Bash", "hooks": [{"type": "prompt", "prompt": "check"}]}]' "$SETTINGS" > "$TMPROOT/settings-extra.json"
reg_check "$TMPROOT/settings-extra.json" "settings.json with a command-less hook"
# One fallback grep, the same in all five entries.
FALLBACKS=$(brain_cmds "$SETTINGS" | sed -n "s/.*elif grep -Eqi '\([^']*\)'.*/\1/p" | sort -u)
one_fallback() { [ "$(printf '%s\n' "$FALLBACKS" | grep -c .)" = 1 ] && [ "$(brain_cmds "$SETTINGS" | grep -cF "elif grep -Eqi '$FALLBACKS'")" = 5 ]; }
ok_if "all five entries carry one and the same fallback grep" one_fallback
ok_if "every entry treats a zero-byte script as missing ([ -s ])" [ "$(brain_cmds "$SETTINGS" | grep -c 'if \[ -s "\$f" \]')" = 5 ]
cmd_for() { jq -r --arg m "$1" '.hooks.PreToolUse[]? | select(.matcher == $m) | .hooks[]? | (.command? // "") | select(contains("brain-guard.sh"))' "$SETTINGS"; }
cmd_event() { jq -r --arg e "$1" '.hooks[$e][]? | .hooks[]? | (.command? // "") | select(contains("brain-guard.sh"))' "$SETTINGS"; }
HOOKCMD=$(cmd_for 'Bash|Monitor')
EDITCMD=$(cmd_for 'Write|Edit|MultiEdit|NotebookEdit')
PROMPTCMD=$(cmd_event UserPromptSubmit)
# run_hook <project dir> <command> <stdin>: the hook command's exit code.
run_hook() { printf '%s' "$3" | CLAUDE_PROJECT_DIR=$1 bash -c "$2" >/dev/null 2>&1; echo $?; }
EMPTY="$TMPROOT/no-script"; mkdir -p "$EMPTY"
ZERO="$TMPROOT/zero-byte"; mkdir -p "$ZERO/.claude/scripts"; : > "$ZERO/.claude/scripts/brain-guard.sh"
ONE="$TMPROOT/exit-one"; mkdir -p "$ONE/.claude/scripts"; printf 'exit 1\n' > "$ONE/.claude/scripts/brain-guard.sh"
GOOD="$TMPROOT/exit-zero"; mkdir -p "$GOOD/.claude/scripts"; printf 'cat >/dev/null; exit 0\n' > "$GOOD/.claude/scripts/brain-guard.sh"
for c in 'gh pr merge 12' 'gh pr edit 5 --add-label security-reviewed' 'git push --delete origin v1.2.3' \
         'git push --force origin main' 'git push origin +main' 'touch .claude/.green-5' 'git tag -d v1.2.3' 'gh release delete v1.2.3'; do
  ok_if "missing script: the Bash entry denies '$c'" [ "$(run_hook "$EMPTY" "$HOOKCMD" "$(bash_in "$c")")" = 2 ]
done
ok_if "missing script: the Bash entry allows ls" [ "$(run_hook "$EMPTY" "$HOOKCMD" "$(bash_in 'ls')")" = 0 ]
ok_if "missing script: the Bash entry allows a feature-branch push" [ "$(run_hook "$EMPTY" "$HOOKCMD" "$(bash_in 'git push -u origin feat/x')")" = 0 ]
ok_if "zero-byte script: a merge is denied" [ "$(run_hook "$ZERO" "$HOOKCMD" "$(bash_in 'gh pr merge 12')")" = 2 ]
ok_if "a script exiting 1: denied" [ "$(run_hook "$ONE" "$HOOKCMD" "$(bash_in 'ls')")" = 2 ]
out=$(printf '%s' "$(bash_in 'ls')" | CLAUDE_PROJECT_DIR=$ONE bash -c "$HOOKCMD" 2>&1 >/dev/null)
ok_if "a failing script: one stderr line naming the exit code and the restore commands" \
  grep -q 'brain-guard.sh failed (exit 1).*sync-brain.*git checkout -- .claude/scripts/brain-guard.sh' <<< "$out"
TWO="$TMPROOT/exit-two"; mkdir -p "$TWO/.claude/scripts"; printf 'cat >/dev/null; echo own-reason >&2; exit 2\n' > "$TWO/.claude/scripts/brain-guard.sh"
out=$(printf '%s' "$(bash_in 'ls')" | CLAUDE_PROJECT_DIR=$TWO bash -c "$HOOKCMD" 2>&1 >/dev/null)
ok_if "a script's own deny (exit 2) keeps its message alone" [ "$out" = own-reason ]
same_but_mode() { [ "$(brain_cmds "$SETTINGS" | sed -E 's/"\$f" (session|prompt|bash|tool|edit);/"$f" MODE;/' | sort -u | grep -c .)" = 1 ]; }
ok_if "the five entries are identical apart from the mode word" same_but_mode
ok_if "a script exiting 0: allowed" [ "$(run_hook "$GOOD" "$HOOKCMD" "$(bash_in 'ls')")" = 0 ]
ok_if "missing script: the prompt entry blocks a /autopilot prompt" [ "$(run_hook "$EMPTY" "$PROMPTCMD" "$(prompt_in '/autopilot')")" = 2 ]
if [ -n "$EDITCMD" ]; then
  ok_if "missing script: the edit entry denies a marker edit" [ "$(run_hook "$EMPTY" "$EDITCMD" "$(tool_in Write file_path "$REPO/.claude/.approval-x")")" = 2 ]
  ok_if "missing script: the edit entry allows an ordinary edit" [ "$(run_hook "$EMPTY" "$EDITCMD" "$(tool_in Write file_path "$REPO/src/a.ts")")" = 0 ]
else
  FAIL=$((FAIL + 1)); echo "FAIL: no PreToolUse Write|Edit|MultiEdit|NotebookEdit entry runs brain-guard.sh"
fi
out=$(printf '%s' "$(bash_in 'gh pr merge 1')" | CLAUDE_PROJECT_DIR=$EMPTY bash -c "$HOOKCMD" 2>&1)
ok_if "the fallback message says how to restore the script" grep -q 'sync-brain' <<< "$out"
if jq -e '.extraKnownMarketplaces["dev-brain"].source.ref | test("^[0-9a-f]{40}$")' "$SETTINGS" >/dev/null; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: the dev-brain pin must be a full commit SHA"; fi

echo "brain-guard: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
