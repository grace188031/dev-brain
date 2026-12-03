#!/usr/bin/env bash
# Self-tests for .claude/scripts/brain-guard.sh (origin project story-53-4
# fail-closed check) and for its registrations in .claude/settings.json. Every
# case runs against a throwaway git repo; nothing touches the real checkout.
# Run: bash .claude/scripts/tests/test-brain-guard.sh
# BRAIN_GUARD_SETTINGS overrides the settings file checked (default: the
# consumer's .claude/settings.json; dev-brain's CI points it at
# template/.claude/settings.example.json).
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

# ── session mode: warns, never blocks ──
unload
out=$(prompt_in '' | bash "$SCRIPT" session 2>&1); rc=$?
if [ "$rc" = 0 ] && printf '%s' "$out" | grep -q 'NOT loaded'; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: session warns without marker (exit $rc)"; fi
loaded s1
out=$(prompt_in '' | bash "$SCRIPT" session 2>&1); rc=$?
if [ "$rc" = 0 ] && [ -z "$out" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: session silent with marker (exit $rc)"; fi

check "unknown mode refused" 2 nope "$(bash_in 'ls')"

# ── the settings.json registrations: every mode is wired, and a missing script fails closed ──
for mode in session prompt bash tool; do
  n=$(jq --arg m "\"\$f\" $mode;" '[.hooks[][].hooks[].command | select(contains("brain-guard.sh") and contains($m))] | length' "$SETTINGS")
  if [ "$n" = 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: settings.json registers brain-guard $mode $n times, want 1"; fi
done
HOOKCMD=$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Bash|Monitor") | .hooks[].command | select(contains("brain-guard.sh"))' "$SETTINGS")
EMPTY="$TMPROOT/no-script"
mkdir -p "$EMPTY"
printf '%s' "$(bash_in 'gh pr merge 12')" | CLAUDE_PROJECT_DIR=$EMPTY bash -c "$HOOKCMD" >/dev/null 2>&1; rc=$?
if [ "$rc" = 2 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: missing script must deny a merge (exit $rc)"; fi
printf '%s' "$(bash_in 'ls')" | CLAUDE_PROJECT_DIR=$EMPTY bash -c "$HOOKCMD" >/dev/null 2>&1; rc=$?
if [ "$rc" = 0 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: missing script must allow other commands (exit $rc)"; fi
if jq -e '.extraKnownMarketplaces["dev-brain"].source.ref | test("^[0-9a-f]{40}$")' "$SETTINGS" >/dev/null; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: the dev-brain pin must be a full commit SHA"; fi

echo "brain-guard: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
