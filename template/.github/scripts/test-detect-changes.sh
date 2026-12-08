#!/usr/bin/env bash
# Self-test for .github/scripts/detect-changes.sh and the Locked Core diff
# (story-58-9 security review on PR #1829). Runs locally, no network:
#   bash .github/scripts/test-detect-changes.sh
# Every case prints `PASS` or `FAIL`; the script exits 1 on any FAIL.
# "OLD" cases replay the first story-58-9 snippet and must show the defect
# (seen red); "NEW" cases run the shipped code and must be correct.
#
# SEEN_RED=1 also runs the OLD cases. They are opt-in because the SIGPIPE one
# is a race by nature, so CI (ci.yml / backend-ci.yml Detect jobs) runs the
# deterministic NEW cases only and never sets the flag:
#   SEEN_RED=1 bash .github/scripts/test-detect-changes.sh   # old + new
#   bash .github/scripts/test-detect-changes.sh              # new only (CI)
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
DETECT="$HERE/detect-changes.sh"
BACKEND_RE='^backend/'
fails=0
SEEN_RED="${SEEN_RED:-0}"

check() { # name expected actual
  if [ "$2" = "$3" ]; then
    printf 'PASS  %-58s expected=%s got=%s\n' "$1" "$2" "$3"
  else
    printf 'FAIL  %-58s expected=%s got=%s\n' "$1" "$2" "$3"
    fails=1
  fi
}

# The first story-58-9 detection, verbatim apart from taking the list as $1.
old_detect() {
  local CHANGED="$1" RE="$2"
  set -o pipefail
  if printf '%s\n' "$CHANGED" | grep -qE "$RE"; then echo true; else echo false; fi # lint-shell: ok the seen-red replay of the SIGPIPE defect; the pipe is the thing under test
}

# ---- 1. SIGPIPE: >100 KB list, the only match on line 1 -------------------
filler=$(for i in $(seq 1 20000); do printf 'plan_sync/archive/some-long-docs-path-%06d.md\n' "$i"; done)
big_match="backend/app/main.py
$filler"
big_nomatch="$filler"
printf 'list size: %s bytes\n' "$(printf '%s' "$big_match" | wc -c | tr -d ' ')"

# The OLD result is racy by nature (it depends on grep exiting before the
# writer finishes); with ~1 MB it loses every time we have measured. It is
# reported, and the case FAILS only if the old code unexpectedly gets it right
# 5 times out of 5, because then this test no longer demonstrates the bug.
if [ "$SEEN_RED" = 1 ]; then
  old_hits=0
  for _ in 1 2 3 4 5; do
    [ "$(old_detect "$big_match" "$BACKEND_RE")" = "true" ] && old_hits=$((old_hits + 1))
  done
  printf 'OLD   large list, match on line 1: %s/5 runs saw the match (defect = fewer than 5)\n' "$old_hits"
  check "OLD large list, match on line 1 (seen red: misses)" "lt5" "$([ "$old_hits" -lt 5 ] && echo lt5 || echo 5of5)"
fi
check "NEW large list, match on line 1" "true" "$(printf '%s\n' "$big_match" | bash "$DETECT" "$BACKEND_RE")"
check "NEW large list, no match" "false" "$(printf '%s\n' "$big_nomatch" | bash "$DETECT" "$BACKEND_RE")"
check "NEW empty list" "false" "$(printf '' | bash "$DETECT" "$BACKEND_RE")"
bash "$DETECT" '([' </dev/null >/dev/null 2>&1
check "NEW bad regex exits 2 (gates run)" "2" "$?"

# ---- 2/3. Renames and non-ASCII paths, in a throwaway repo -----------------
TMP="$(mktemp -d)"
trap 'python3 -c "import shutil,sys; shutil.rmtree(sys.argv[1], ignore_errors=True)" "$TMP"' EXIT
g() { git -C "$TMP" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
g init -q -b base
mkdir -p "$TMP/backend/app" "$TMP/backend/apps/python-api/app/models" "$TMP/docs"
printf 'x = 1\n' >"$TMP/backend/app/moved.py"
printf 'class User: ...\n' >"$TMP/backend/apps/python-api/app/models/user.py"
printf 'readme\n' >"$TMP/docs/README.md"
g add -A && g commit -q -m base
g update-ref refs/remotes/origin/base HEAD

# Old diff form = what the first story-58-9 commit ran.
old_list() { git -C "$TMP" diff --name-only "origin/base...HEAD"; }
new_detect() { (cd "$TMP" && bash "$DETECT" "$1" base); }

g checkout -q -b rename-out
g mv backend/app/moved.py docs/moved.py && g commit -q -m mv
[ "$SEEN_RED" = 1 ] && check "OLD rename out of backend/ (seen red: missed)" "false" "$(old_detect "$(old_list)" "$BACKEND_RE")"
check "NEW rename out of backend/" "true" "$(new_detect "$BACKEND_RE")"

g checkout -q base && g checkout -q -b non-ascii
printf 'y = 2\n' >"$TMP/backend/é.py"
g add -A && g commit -q -m accent
[ "$SEEN_RED" = 1 ] && check "OLD non-ASCII backend/é.py (seen red: missed)" "false" "$(old_detect "$(old_list)" "$BACKEND_RE")"
check "NEW non-ASCII backend/é.py" "true" "$(new_detect "$BACKEND_RE")"

g checkout -q base && g checkout -q -b docs-only
printf 'more\n' >>"$TMP/docs/README.md"
g commit -q -am docs
check "NEW docs-only change stays false" "false" "$(new_detect "$BACKEND_RE")"

# ---- Locked Core: git mv of a models file out of models/ -------------------
LC="$REPO/.github/workflows/locked-core.yml"
grep -q 'git -c core.quotepath=off diff --no-renames --name-only' "$LC"
check "locked-core.yml diff carries --no-renames + quotepath=off" "0" "$?"
LOCKED_RE=$(sed -n "s/^ *LOCKED_RE='\(.*\)'$/\1/p" "$LC")
rc=1; [ -n "$LOCKED_RE" ] && rc=0
check "LOCKED_RE read from locked-core.yml" "0" "$rc"
g checkout -q base && g checkout -q -b model-out
g mv backend/apps/python-api/app/models/user.py backend/apps/python-api/app/user.py && g commit -q -m mv-model
old_locked=$(old_list | grep -E "$LOCKED_RE" || true)
new_locked=$(git -C "$TMP" -c core.quotepath=off diff --no-renames --name-only "origin/base...HEAD" | grep -E "$LOCKED_RE" || true)
[ "$SEEN_RED" = 1 ] && check "OLD Locked Core on models/ move (seen red: empty)" "empty" "$([ -n "$old_locked" ] && echo hit || echo empty)"
check "NEW Locked Core on models/ move" "hit" "$([ -n "$new_locked" ] && echo hit || echo empty)"

# ---- Locked Core: a grep error is RED, not "No locked core files touched" (v0.1.9) ----
# The workflow's own LOCKED= line (outside every keep block), run as the step runs it
# (bash -e, then the step's set -uo pipefail): a LOCKED_RE that is not a valid extended
# regex must fail the step, never read as an empty list.
check "locked-core.yml has exactly one LOCKED= line" "1" "$(grep -c -E '^[[:space:]]*LOCKED=' "$LC")"
LOCKED_LINE=$(grep -E '^[[:space:]]*LOCKED=' "$LC" | sed 's/^[[:space:]]*//')
# lc_gate <LOCKED_RE> <CHANGED>: prints "<exit status>:<LOCKED>".
lc_gate() {
  local out rc
  # shellcheck disable=SC2016  # $LOCKED is expanded by the child shell
  out=$(LOCKED_RE=$1 CHANGED=$2 bash -e -c 'set -uo pipefail; '"$LOCKED_LINE"'; printf "%s" "$LOCKED"' 2>/dev/null)
  rc=$?
  printf '%s:%s\n' "$rc" "$out"
}
LC_BROKEN=$(lc_gate '^(\.github/' '.github/workflows/ci.yml')
check "Locked core: a broken LOCKED_RE fails the step" "1" "${LC_BROKEN%%:*}"
check "... with an ::error:: line, never 'No locked core files touched'" "1:::error::Locked core check:" "${LC_BROKEN%% the locked path*}"
check "Locked core: a valid LOCKED_RE, no locked path: empty, exit 0" "0:" "$(lc_gate '^\.github/' 'README.md')"
check "Locked core: a valid LOCKED_RE, a locked path: listed, exit 0" "0:.github/workflows/ci.yml" "$(lc_gate '^\.github/' 'README.md
.github/workflows/ci.yml')"
check "Locked core: an empty diff: empty, exit 0" "0:" "$(lc_gate '^\.github/' '')"

# ---- Locked Core: the paths a required check runs from (story-58-2 part B2) --
# pull_request workflows run the PR branch's own workflow files and scripts, so
# a PR editing them can change what a check enforces; each needs the user's
# security-reviewed label. One case per path class, plus neighbours that stay
# unlocked (the label must not be asked for on ordinary PRs). The guard hooks
# themselves live in the dev-brain plugin: what the consumer locks is their
# configuration (.claude/guard.conf) and the plugin pin (.claude/settings.json).
lc_hit() { M=$(grep -E "$LOCKED_RE" <<< "$1" || true); [ -n "$M" ] && echo hit || echo empty; }
for p in .github/workflows/ci.yml .github/workflows/locked-core.yml .github/scripts/pr-body-check.py \
         .github/scripts/test-detect-changes.sh .github/scripts/plan-lint-ci.sh .github/requirements-ci.txt \
         .semgrepignore scripts/ci/tests/own-pins.sh .claude/guard.conf .claude/settings.json .gitleaks.toml \
         .secretlintrc.json .secretlintignore plan_sync/docs-impact.json \
         .claude/scripts/brain-guard.sh .claude/scripts/tests/test-brain-guard.sh \
         .github/scripts/bootstrap.sh .github/scripts/tests/test-bootstrap.sh .github/scripts/tests/stub-gh/gh \
         .github/scripts/lint-shell.sh .github/scripts/tests/test-lint-shell.sh \
         .github/workflows/lessons-sweep.yml .github/scripts/lessons-sweep.sh .github/scripts/tests/test-lessons-sweep.sh \
         .github/workflows/sync-drift.yml .github/scripts/sync-drift.sh .github/scripts/tests/test-sync-drift.sh; do
  check "B2 locked: $p" "hit" "$(lc_hit "$p")"
done
for p in .github/dependabot.yml .claude/commands/save.md .claude/rules/merge-gates.md \
         .claude/scriptsx/a.sh x/.claude/scripts/brain-guard.sh \
         scripts/other.sh docs/.semgrepignore x/.github/workflows/ci.yml backend/scripts/ci/x.sh \
         .claude/settings.local.json .claude/guard.conf.bak plan_sync/docs-impact.json.bak \
         frontend/app/lib/other.ts README.md; do
  check "B2 not locked: $p" "empty" "$(lc_hit "$p")"
done

# ---- Locked Core: the board config and the agent definitions (batch-2026-11-21 FU-1) ----
# The board config names the private board URL and the title deny-list (the board and
# doc generators themselves live in the dev-brain plugin); .claude/agents/ defines the
# project's own agents; api-auth-pins.json is the pinned expected-auth list (FU-2, #1958).
for p in plan_sync/board.config.json .claude/agents/autopilot-task.md .claude/agents/security-reviewer.md \
         plan_sync/api-auth-pins.json; do
  check "FU-1 locked: $p" "hit" "$(lc_hit "$p")"
done
for p in plan_sync/board.config.json.bak plan_sync/BOARD.md .claude/agentsx/a.md x/.claude/agents/a.md \
         plan_sync/api-auth-pins.json.bak; do
  check "FU-1 not locked: $p" "empty" "$(lc_hit "$p")"
done

# ---- Locked Core: this project's own paths ----------------------------------
# The cases above cover the shared CI/guard surface every consumer locks. The
# paths a project adds to its own LOCKED_RE (the locked-re keep block of
# locked-core.yml) are listed in the keep block below, which a sync preserves:
# PROJECT_LOCKED must hit LOCKED_RE, PROJECT_NOT_LOCKED must not (whitespace-
# separated paths; neighbours belong in the second list, so a widened regex
# that would ask for the label on ordinary PRs turns red). For example:
#   PROJECT_LOCKED="src/auth/session.ts db/schema.sql"
#   PROJECT_NOT_LOCKED="src/auth/session.ts.bak src/authx/a.ts"
# Either variable may be left out (an empty block runs no project case).
# The default is the template's own project shape: the preview-smoke files
# that send the hosting bypass secret (release-1966 F1), and .github/CODEOWNERS
# as not locked. CODEOWNERS is a project case, not a fixed one: the template's
# LOCKED_RE does not lock it, but a project may. A project that adds
# `^\.github/CODEOWNERS$` to its locked-re block moves the path from
# PROJECT_NOT_LOCKED to PROJECT_LOCKED here.
# The release configuration scripts/release/release.config.json (what the
# plugin's release scripts tag and bump) is a project case too: the template's
# locked-re default locks it since v0.1.7, but a keep-block default reaches new
# consumers only, so a fixed case would turn an existing consumer red on its pin
# bump. A consumer that adds `^scripts/release/release\.config\.json$` to its
# own locked-re block adds the path and its neighbours to the lists below.
# sync-brain:keep project-locked-cases
PROJECT_LOCKED="frontend/app/tests/e2e/bypass.ts frontend/app/tests/e2e/fixtures.ts
  frontend/app/tests/e2e/results.smoke.ts frontend/app/playwright.config.ts
  scripts/release/release.config.json"
PROJECT_NOT_LOCKED="frontend/app/tests/unit/x.test.ts frontend/app/tests/e2ex/a.ts x/frontend/app/tests/e2e/a.ts
  frontend/app/playwright.config.ts.bak frontend/app/vitest.config.ts .github/CODEOWNERS
  scripts/release/release.config.json.bak scripts/release/release.config.example.json
  x/scripts/release/release.config.json scripts/releasex/release.config.json scripts/release/other.json"
# sync-brain:end project-locked-cases
set -f # the lists are split on whitespace only, never globbed
for p in ${PROJECT_LOCKED:-}; do
  check "project locked: $p" "hit" "$(lc_hit "$p")"
done
for p in ${PROJECT_NOT_LOCKED:-}; do
  check "project not locked: $p" "empty" "$(lc_hit "$p")"
done
set +f

# ---- Backend gate trigger: the plugin pin and the script the gate runs -----
# The Quality Gate (backend) job fetches the pinned dev-brain plugin through
# plan-lint-ci.sh, so a pin bump or a change to that script must re-run it.
# Read from backend-ci.yml's own BACKEND_RE (not the fixed '^backend/' above);
# a project with no backend component has no such workflow.
BCI="$REPO/.github/workflows/backend-ci.yml"
if [ -f "$BCI" ]; then
  BACKEND_CI_RE=$(sed -n "s/^ *BACKEND_RE='\(.*\)'$/\1/p" "$BCI")
  rc=1; [ -n "$BACKEND_CI_RE" ] && rc=0
  check "BACKEND_RE read from backend-ci.yml" "0" "$rc"
  bk_hit() { M=$(grep -E "$BACKEND_CI_RE" <<< "$1" || true); [ -n "$M" ] && echo hit || echo empty; }
  for p in .claude/settings.json .github/scripts/plan-lint-ci.sh; do
    check "backend gate runs for: $p" "hit" "$(bk_hit "$p")"
  done
  for p in .claude/settings.local.json .claude/settings.json.bak; do
    check "backend gate skips: $p" "empty" "$(bk_hit "$p")"
  done
else
  echo "SKIP  backend gate trigger: no .github/workflows/backend-ci.yml (no backend component)"
fi

# ---- Plan lint trigger covers the plans, plan_sync/ and the schema source (batch-2026-11-21 A2) ----
# The PLAN= line lives in the project's `plan-lint-paths` keep block, which sync-brain never
# overwrites. Only the fail-on-error form is read (v0.1.9): the old `|| true)` ending turned a
# grep error (exit 2, for example a bad pattern) into an empty PLAN, so plan lint was skipped
# in silence.
# shellcheck disable=SC2016  # literal workflow text: `$` in single quotes is intended
PLAN_HEAD='PLAN=$(grep -E '"'"
# shellcheck disable=SC2016
PLAN_TAIL="' <<< \"\$CHANGED\")"' || [ "$?" -eq 1 ] || { echo "::error::Decide: the plan path match failed."; exit 1; }'
# plan_trigger_re <file> [why]: the pattern of its fail-on-error PLAN= line; nothing when the
# file does not hold exactly one PLAN= line (a second one, for example the old line left below
# the new one, wins at run time), when that line is in another form, or when the pattern holds
# a single quote (it would close the quote early). With "why", prints the reason instead.
plan_trigger_re() {
  local line n why=''
  n=$(grep -c -E '^[[:space:]]*PLAN=' "$1")
  if [ "$n" -ne 1 ]; then
    why="the workflow has $n PLAN= lines; it must have exactly one (remove the old one)"
  else
    line=$(grep -E '^ *PLAN=' "$1" | sed 's/^ *//')
    case "$line" in
      "$PLAN_HEAD"*"$PLAN_TAIL") line=${line#"$PLAN_HEAD"}; line=${line%"$PLAN_TAIL"}
        case "$line" in
          *"'"*) why="the pattern in the PLAN= line holds a single quote" ;;
        esac ;;
      *) why="the PLAN= line is not in the fail-on-error form, exactly (leading spaces only: no tab indent, trailing spaces, CRLF, trailing comment or other error text)" ;;
    esac
  fi
  if [ "${2:-}" = why ]; then printf '%s\n' "$why"
  elif [ -z "$why" ]; then printf '%s\n' "$line"; fi
}
printf '          %s%s%s\n' "$PLAN_HEAD" '^plan_sync/' "' <<< \"\$CHANGED\" || true)" > "$TMP/plan-old.yml"
printf '          %s%s%s\n' "$PLAN_HEAD" '^plan_sync/' "$PLAN_TAIL" > "$TMP/plan-new.yml"
check "B5 the old '|| true)' PLAN= form is not read" "" "$(plan_trigger_re "$TMP/plan-old.yml")"
check "B5 the fail-on-error PLAN= form is read" "^plan_sync/" "$(plan_trigger_re "$TMP/plan-new.yml")"
# The new line added above the old one, the old one left below: at run time the later
# assignment wins, so the reader must read nothing.
cat "$TMP/plan-new.yml" "$TMP/plan-old.yml" > "$TMP/plan-two.yml"
check "B5 two PLAN= lines (new above old) are not read" "" "$(plan_trigger_re "$TMP/plan-two.yml")"
# A quote inside the pattern slot closes the quote early: the line has the right head and
# tail but greps an empty string at run time.
printf '          %s%s%s\n' "$PLAN_HEAD" "^plan_sync/' <<< \"\" || true; : '" "$PLAN_TAIL" > "$TMP/plan-quote.yml"
check "B5 a pattern holding a single quote is not read" "" "$(plan_trigger_re "$TMP/plan-quote.yml")"
PLAN_TRIGGER_RE=$(plan_trigger_re "$LC")
rc=1; [ -n "$PLAN_TRIGGER_RE" ] && rc=0
check "Plan lint trigger read from locked-core.yml" "0" "$rc"
if [ "$rc" -ne 0 ]; then
  echo "      Why: $(plan_trigger_re "$LC" why)."
  echo "      The plan-lint-paths keep block in .github/workflows/locked-core.yml must hold exactly one"
  echo "      PLAN= line, in the fail-on-error form. Keep your own pattern and replace the line's ending, so it reads:"
  echo "      $PLAN_HEAD<your pattern>$PLAN_TAIL"
  echo "      (dev-brain CHANGELOG v0.1.9, \"Upgrading from v0.1.8\")."
  PLAN_TRIGGER_RE='^$'
fi
pt_hit() { M=$(grep -E "$PLAN_TRIGGER_RE" <<< "$1" || true); [ -n "$M" ] && echo hit || echo empty; }
for p in plan_sync/board.config.json backend/backend_plan/plan.json frontend/frontend_plan/stories/story-1-1-x.md \
         plan_sync/DATABASE.md frontend/app/prisma/schema.prisma; do
  check "A2 plan lint runs for: $p" "hit" "$(pt_hit "$p")"
done
for p in plan_syncx/BOARD.md x/plan_sync/BOARD.md README.md frontend/app/prisma/schema.prisma.bak backend/app/main.py; do
  check "A2 plan lint skips: $p" "empty" "$(pt_hit "$p")"
done

if [ "$fails" -ne 0 ]; then
  echo "detect-changes self-test: FAILED"
  exit 1
fi
echo "detect-changes self-test: all cases passed"
