# shellcheck shell=bash
# shellcheck disable=SC2034  # sourced helpers: the test files read these variables
# Helpers for the guard hook self-tests. Sourced by test-*.sh.
# Every case runs a hook against a fixture command or path inside a throwaway
# git repo under $TMPROOT; nothing touches a real checkout. Each fixture repo
# gets hooks/tests/fixtures/guard.conf (a copy of guard.conf.example) as its
# .claude/guard.conf, so the cases exercise the documented configuration.
# GUARD_HOOKS_DIR points the tests at another copy of the hooks (a red run
# against the pre-change hooks uses it).
set -u
TESTS_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
HOOKS=${GUARD_HOOKS_DIR:-$(dirname "$TESTS_DIR")}
PLUGIN=$(cd "$HOOKS/.." && pwd -P)
WAIT_GREEN=${GUARD_WAIT_GREEN:-$PLUGIN/scripts/ci/wait-green.sh}
FIXTURE_CONF="$TESTS_DIR/fixtures/guard.conf"
TMPROOT=$(mktemp -d "${TMPDIR:-/tmp}/guard-tests.XXXXXX")
trap 'rm -rf "$TMPROOT"' EXIT
PASS=0
FAIL=0
command -v jq >/dev/null 2>&1 || { echo "jq is required to build the fixtures" >&2; exit 1; }
# The path regexes a consumer's workflows carry (the `changes` jobs' lists),
# written into every fixture repo's workflow files.
FIXTURE_FRONTEND_RE='^frontend/|^\.github/workflows/(ci|semgrep)\.yml$|^\.github/scripts/(test-)?detect-changes\.sh$|^\.github/requirements-ci\.txt$|^\.semgrepignore$|^\.github/dependabot\.yml$|^package(-lock)?\.json$|^CHANGELOG\.md$'
FIXTURE_BACKEND_RE='^backend/|^\.github/workflows/(backend-ci|semgrep)\.yml$|^\.github/scripts/(test-)?detect-changes\.sh$|^\.github/requirements-ci\.txt$|^\.semgrepignore$|^\.github/dependabot\.yml$|^CHANGELOG\.md$|^scripts/release/|^\.claude/settings\.json$|^\.github/scripts/plan-lint-ci\.sh$'
FIXTURE_LOCKED_RE='^frontend/app/middleware\.ts$|^frontend/app/lib/auth\.ts$|^frontend/app/lib/auth\.config\.ts$|^frontend/app/prisma/schema\.prisma$|^backend/apps/python-api/app/models/[^/]+\.py$|^\.github/workflows/|^scripts/ci/|^\.claude/'
# The hooks derive the plugin root from their own location unless the plugin
# host set it; the tests pin it so a stray CLAUDE_PLUGIN_ROOT in the
# environment cannot point the "guard files" rule elsewhere.
export CLAUDE_PLUGIN_ROOT="$PLUGIN"

g() { git -c core.hooksPath=/dev/null -c commit.gpgsign=false "$@"; }

# mkrepo [branch] [conf]: a repo with origin/main and origin/staging at the first
# commit, checked out on <branch> (default a feature branch for story-99-1),
# with the fixture guard.conf (or <conf>; `none` for no config) committed.
mkrepo() {
  local d branch=${1:-feat/root/story-99-1-fixture} conf=${2:-$FIXTURE_CONF}
  d=$(mktemp -d "$TMPROOT/repo.XXXXXX")
  g -C "$d" init -q -b main
  g -C "$d" config user.email t@example.invalid
  g -C "$d" config user.name fixture
  echo base > "$d/README"
  mkdir -p "$d/.claude" "$d/.github/workflows"
  [ "$conf" = none ] || cp "$conf" "$d/.claude/guard.conf"
  # The workflows the fixture conf's GUARD_MUST_PASS rules read their path
  # regexes from (@.github/workflows/<file>:<VAR>).
  printf "name: Frontend CI\nFRONTEND_RE='%s'\n" "$FIXTURE_FRONTEND_RE" > "$d/.github/workflows/ci.yml"
  printf "name: Backend CI\nBACKEND_RE='%s'\n" "$FIXTURE_BACKEND_RE" > "$d/.github/workflows/backend-ci.yml"
  printf "name: Locked Core\nLOCKED_RE='%s'\n" "$FIXTURE_LOCKED_RE" > "$d/.github/workflows/locked-core.yml"
  g -C "$d" add -A && g -C "$d" commit -q -m init
  g -C "$d" update-ref refs/remotes/origin/main HEAD
  g -C "$d" update-ref refs/remotes/origin/staging HEAD
  [ "$branch" = main ] || g -C "$d" checkout -q -B "$branch"
  printf '%s' "$d"
}

# mkworktree <repo>: a linked worktree of <repo>.
mkworktree() {
  local w
  w="$TMPROOT/wt.$RANDOM$RANDOM"
  g -C "$1" worktree add -q -b "feat/root/story-99-2-wt$RANDOM" "$w" >/dev/null 2>&1
  printf '%s' "$w"
}

approve() { touch "$1/.claude/.approval-story-99-1"; }

# conf_set <repo> <KEY> <value>: replace (or add) one key in the repo's guard.conf.
conf_set() {
  local f="$1/.claude/guard.conf"
  grep -vE "^[[:space:]]*$2[[:space:]]*=" "$f" > "$f.new" 2>/dev/null || true
  printf "%s='%s'\n" "$2" "$3" >> "$f.new"
  mv "$f.new" "$f"
}
# conf_del <repo> <KEY>: remove every line of KEY.
conf_del() {
  local f="$1/.claude/guard.conf"
  grep -vE "^[[:space:]]*$2[[:space:]]*=" "$f" > "$f.new" 2>/dev/null || true
  mv "$f.new" "$f"
}

# The command goes through stdin, not `--arg`: Linux caps one argv string at
# 128 KiB (MAX_ARG_STRLEN), so a 200 KB case built an empty JSON on CI and
# the hook allowed an empty command.
bash_json() { printf '%s' "$1" | jq -cRs --arg d "$2" '{tool_name:"Bash",tool_input:{command:.},cwd:$d}'; }

# run_hook <hook> <json> <cwd>: sets RC and ERR (stderr).
run_hook() {
  ERR=$(cd "$3" && printf '%s' "$2" | bash "$HOOKS/$1" 2>&1 >/dev/null)
  RC=$?
}

_record() { # <name> <ok 0/1> <detail>
  if [ "$2" -eq 0 ]; then PASS=$((PASS + 1)); echo "PASS  $1"
  else FAIL=$((FAIL + 1)); echo "FAIL  $1  ($3)"; fi
}

# expect_bash <deny|allow> <name> <command> <cwd>
expect_bash() {
  run_hook on-pre-bash.sh "$(bash_json "$3" "$4")" "$4"
  _check "$1" "$2"
}

# expect_edit <deny|allow> <name> <tool> <file_path> [old] [new|content] [cwd]
# The hook's cwd (where it looks for the approval first) is <cwd>, default the
# nearest existing parent of the file.
expect_edit() {
  local json d
  d=$(dirname "$4"); while [ ! -d "$d" ]; do d=$(dirname "$d"); done
  d=${7:-$d}
  if [ "$3" = Write ]; then
    json=$(jq -cn --arg p "$4" --arg c "${6:-x}" --arg d "$d" '{tool_name:"Write",tool_input:{file_path:$p,content:$c},cwd:$d}')
  else
    json=$(jq -cn --arg p "$4" --arg o "${5:-a}" --arg n "${6:-b}" --arg d "$d" '{tool_name:"Edit",tool_input:{file_path:$p,old_string:$o,new_string:$n},cwd:$d}')
  fi
  run_hook on-pre-edit.sh "$json" "$d"
  _check "$1" "$2"
}

_check() {
  if [ "$1" = deny ]; then
    if [ "$RC" -eq 2 ] && printf '%s' "$ERR" | grep -q 'How to proceed'; then _record "$2" 0
    else _record "$2" 1 "want deny with a reason, got rc=$RC"; fi
  else
    if [ "$RC" -eq 0 ]; then _record "$2" 0
    else _record "$2" 1 "want allow, got rc=$RC: $(printf '%s' "$ERR" | head -1)"; fi
  fi
}

# gh stub: answers the few gh calls the hooks and wait-green.sh make from
# files in $GH_STUB_DIR (head_sha[.N], pr_number, files, checks[.N].json, lesson_pr).
make_gh_stub() {
  mkdir -p "$TMPROOT/bin" "$TMPROOT/stub"
  cat > "$TMPROOT/bin/gh" <<'EOS'
#!/usr/bin/env bash
S=${GH_STUB_DIR:?}
next() { local n; n=$(cat "$S/$1.n" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$S/$1.n"; echo "$n"; }
count() { local c; c=$(grep -c . "$S/files" 2>/dev/null); echo "${c:-0}"; }
case "$1 $2" in
  "pr view")
    case "$*" in
      # The promote-lesson re-read before auto-merge: "<base> <head ref> <head sha> <cross-repo>".
      *baseRefName*) cat "$S/lesson_pr" 2>/dev/null ;;
      *headRefOid*) n=$(next sha); if [ -f "$S/head_sha.$n" ]; then cat "$S/head_sha.$n"; else cat "$S/head_sha"; fi ;;
      # changedFiles: the true count, or a forced one (changed_files) to fake a short listing.
      *changedFiles*) if [ -f "$S/changed_files" ]; then cat "$S/changed_files"; else count; fi ;;
      # Like GitHub: `--json files` stops at 100 paths.
      *files*) head -100 "$S/files" 2>/dev/null ;;
      *number*) cat "$S/pr_number" ;;
    esac ;;
  # Like GitHub: `pr diff` fails with HTTP 406 above 300 files.
  "pr diff") if [ "$(count)" -gt 300 ]; then echo "HTTP 406: too many files" >&2; exit 1; fi; cat "$S/files" 2>/dev/null ;;
  # The paginated pulls/<n>/files API returns every path; api_fail makes it fail.
  "api "*) if [ -f "$S/api_fail" ]; then echo "HTTP 502" >&2; exit 1; fi; grep . "$S/files" 2>/dev/null | sed "s/^/F	/" ;;
  "pr checks") n=$(next checks); if [ -f "$S/checks.$n.json" ]; then cat "$S/checks.$n.json"; else cat "$S/checks.json"; fi ;;
esac
exit 0
EOS
  chmod +x "$TMPROOT/bin/gh"
  export PATH="$TMPROOT/bin:$PATH" GH_STUB_DIR="$TMPROOT/stub"
}

summary() {
  echo "SUMMARY $(basename "$0") pass=$PASS fail=$FAIL"
  [ "$FAIL" -eq 0 ]
}
