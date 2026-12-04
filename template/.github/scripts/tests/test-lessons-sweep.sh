#!/usr/bin/env bash
# Self-test for .github/scripts/lessons-sweep.sh and the workflow that runs it
# (.github/workflows/lessons-sweep.yml). No network and no login: `gh` and `curl`
# are stubs on PATH that reproduce the real shapes (gh prints an HTTP error's JSON
# body on stdout and exits 1; curl -f exits 22 on an HTTP error), and the
# "fetched plugin" is a local repository carrying lessons_check.py plus a
# refs/remotes/upstream/main whose skills/lessons/LESSONS.md is the fixture.
# lessons_check.py comes from the dev-brain checkout this file sits in, or from
# DEV_BRAIN_TEST_PLUGIN / DEV_BRAIN_ROOT; with none it is RED (SKIP, exit 1).
# Every invocation clears the job's inherited variables (DEV_BRAIN_ROOT,
# GITHUB_ENV, GITHUB_STEP_SUMMARY, LESSONS_FILES, DEV_BRAIN_URL, GH_TOKEN)
# unless the case sets them (origin project run 46963206100).
# shellcheck disable=SC2016,SC2034  # check expressions (and the variables they read) are eval'd later
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
SCRIPT="$HERE/../lessons-sweep.sh"
WORKFLOW="$HERE/../../workflows/lessons-sweep.yml"
SELF_PLUGIN=$(cd "$HERE/../../../.." 2>/dev/null && pwd -P)
if [ -n "${DEV_BRAIN_TEST_PLUGIN:-}" ]; then SRC=$DEV_BRAIN_TEST_PLUGIN
elif [ -n "${DEV_BRAIN_ROOT:-}" ]; then SRC=$DEV_BRAIN_ROOT
elif [ -f "$SELF_PLUGIN/scripts/lessons_check.py" ]; then SRC=$SELF_PLUGIN
else SRC=""; fi
if [ -z "$SRC" ] || [ ! -f "$SRC/scripts/lessons_check.py" ]; then
  echo "SKIP  no dev-brain checkout with scripts/lessons_check.py to test against; this is RED, not a pass"
  echo "SUMMARY $(basename "$0") pass=0 fail=1"
  exit 1
fi
TMP=$(mktemp -d "${TMPDIR:-/tmp}/lessons-sweep-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); echo "PASS  $1"; else FAIL=$((FAIL + 1)); echo "FAIL  $1  (rc=$RC ${3:-})"; fi; }
g() { git -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.email=t@example.invalid -c user.name=t "$@"; }

# ── the fetched plugin stand-in ──
P="$TMP/plugin"
mkdir -p "$P/scripts" "$P/skills/lessons"
cp "$SRC/scripts/lessons_check.py" "$P/scripts/"
cat > "$P/skills/lessons/LESSONS.md" <<'EOF'
## 1. Process

| # | Lesson | Source | What prevents it now |
|---|---|---|---|
| P1 | Document before implementing: the story doc lands before any code. | origin | `/dev-brain:start` |
| P2 | Never pipe into `grep -q` under `set -o pipefail`: grep exits at the first match and the writer gets SIGPIPE. | origin | `ci` skill |
EOF
g -C "$P" init -q && g -C "$P" add -A && g -C "$P" commit -q -m plugin && g -C "$P" update-ref refs/remotes/upstream/main HEAD
NOREF="$TMP/plugin-noref"
cp -R "$P" "$NOREF" && g -C "$NOREF" update-ref -d refs/remotes/upstream/main

# ── the consumer ──
C="$TMP/consumer"
mkdir -p "$C/plan_sync"
g -C "$C" init -q
MISSED_LINE='Rotate every secret a breached hosting platform held, on every platform that shares it.'
cat > "$C/plan_sync/LESSONS.md" <<EOF
| # | Lesson | Source | What prevents it now |
|---|---|---|---|
| P1 | Document before implementing: the story doc lands before any code. | app | x |
| P2 | $MISSED_LINE | app | x |
| P3 | A tutoring rule for this app only. <!-- dev-brain:skip project-only --> | app | x |
EOF
CLEAN="$TMP/clean.md"
printf -- '- Document before implementing: the story doc lands before any code.\n' > "$CLEAN"

# ── stubs ──
BIN="$TMP/bin"; ST="$TMP/stub"
mkdir -p "$BIN" "$ST"
cat > "$BIN/curl" <<'EOS'
#!/usr/bin/env bash
out=""; while [ $# -gt 0 ]; do [ "$1" = -o ] && { out=$2; shift; }; shift; done
echo "curl $*" >> "$STUB/log"
case ${STUB_CURL:-ok} in
  fail) echo "curl: (22) The requested URL returned error: 403" >&2; exit 22 ;;
  garbage) printf '{"message": "API rate limit exceeded"}' > "$out"; exit 0 ;;
  *) cat "$STUB/pulls.json" > "$out" ;;
esac
EOS
cat > "$BIN/gh" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "gh $*" >> "$STUB/log"
bodyfile=""; prev=""; for a in "$@"; do [ "$prev" = --body-file ] && bodyfile=$a; prev=$a; done
[ -n "$bodyfile" ] && cp "$bodyfile" "$STUB/last-body.md"
case "$1 $2" in
  "issue list")
    if [ "${STUB_GH_FAIL:-}" = list ]; then
      printf '{"message":"Resource not accessible by integration","documentation_url":"https://docs.github.com/rest","status":"403"}'; exit 1
    fi
    cat "$STUB/issues.json" ;;
  "issue create") [ "${STUB_GH_FAIL:-}" = create ] && { printf '{"message":"Validation Failed","status":"422"}'; exit 1; }
                  echo "https://github.com/o/app/issues/77" ;;
  "issue edit") [ "${STUB_GH_FAIL:-}" = edit ] && { printf '{"message":"Not Found","status":"404"}'; exit 1; }; echo "https://github.com/o/app/issues/5" ;;
  "issue close") echo "Closed issue #5" ;;
  "label create") ;;
  *) echo "unexpected gh $*" >&2; exit 64 ;;
esac
EOS
chmod +x "$BIN/curl" "$BIN/gh"
printf '[{"number":12,"title":"docs(lessons): zsh","body":"## Lesson\\nQuote every glob in zsh scripts.\\n"},{"number":13,"title":"feat: other","body":"x"}]' > "$ST/pulls.json"

# run [VAR=value ...]: the script from the consumer root, with the stubs and a clean job environment.
run() {
  : > "$ST/log"; rm -f "$ST/last-body.md"; : > "$TMP/summary"
  OUT=$(cd "$C" && env -u DEV_BRAIN_ROOT -u GITHUB_ENV -u LESSONS_FILES -u DEV_BRAIN_URL -u GH_TOKEN \
    PATH="$BIN:$PATH" STUB="$ST" GITHUB_STEP_SUMMARY="$TMP/summary" "$@" bash "$SCRIPT" 2>&1)
  RC=$?
  LOG=$(cat "$ST/log")
  SUM=$(cat "$TMP/summary")
}
no_issue_write() { ! grep -qE '^gh (issue (create|edit|close)|label create)' <<< "$LOG"; }
NONE='[]'
MINE='[{"number":5,"title":"Lessons not yet in dev-brain","body":"<!-- dev-brain:lessons-sweep -->\nold list"}]'
OTHER='[{"number":9,"title":"Lessons not yet in dev-brain","body":"a person wrote this"}]'

echo "## could not run: a warning and exit 0, never 'nothing missed', never an issue write"
printf '%s' "$NONE" > "$ST/issues.json"
run
check "no DEV_BRAIN_ROOT (the fetch step failed)" '[ "$RC" -eq 0 ] && grep -q "could not run" <<< "$SUM" && grep -q "::warning::" <<< "$OUT" && [ -z "$LOG" ]' "$OUT"
run DEV_BRAIN_ROOT="$NOREF"
check "no upstream main in the fetched clone" '[ "$RC" -eq 0 ] && grep -q "could not run" <<< "$SUM" && [ -z "$LOG" ]' "$OUT"
run DEV_BRAIN_ROOT="$P" STUB_CURL=fail
check "the PR list call fails (curl -f exit 22: rate limit)" '[ "$RC" -eq 0 ] && grep -q "could not list" <<< "$SUM" && no_issue_write && ! grep -q "^gh issue list" <<< "$LOG"' "$OUT"
run DEV_BRAIN_ROOT="$P" STUB_CURL=garbage
check "the PR list is an error body, not an array" '[ "$RC" -eq 0 ] && grep -q "not a JSON array" <<< "$SUM" && no_issue_write' "$OUT"
run DEV_BRAIN_ROOT="$P" DEV_BRAIN_URL=https://example.invalid/dev-brain
check "a non-GitHub DEV_BRAIN_URL" '[ "$RC" -eq 0 ] && grep -q "could not run" <<< "$SUM" && [ -z "$LOG" ]' "$OUT"

echo "## lessons missed: one issue, opened or updated"
printf '%s' "$NONE" > "$ST/issues.json"
run DEV_BRAIN_ROOT="$P"
check "no issue yet: label, then one issue with the exact title, the label and a body file" \
  '[ "$RC" -eq 0 ] && grep -q "^gh label create dev-brain-lessons .*--force" <<< "$LOG" && [ "$(grep -c "^gh issue create" <<< "$LOG")" -eq 1 ] && grep -qF -- "--title Lessons not yet in dev-brain --label dev-brain-lessons --body-file" <<< "$LOG"' "$OUT $LOG"
check "... the body carries the marker, the missed line with its path:line and promote command" \
  'grep -qF "<!-- dev-brain:lessons-sweep -->" "$ST/last-body.md" && grep -qF "$MISSED_LINE" "$ST/last-body.md" && grep -qF "/dev-brain:promote-lesson plan_sync/LESSONS.md:4" "$ST/last-body.md"'
check "... and leaves out the dev-brain row (P1) and the skip-marked line" '! grep -qF "plan_sync/LESSONS.md:3" "$ST/last-body.md" && ! grep -q "tutoring" "$ST/last-body.md"'
check "... the report is in the job summary" 'grep -qF "plan_sync/LESSONS.md:4" <<< "$SUM"'
check "... the lesson text never reaches a gh command line" '! grep -qF "breached" <<< "$LOG"'
printf '%s' "$MINE" > "$ST/issues.json"
run DEV_BRAIN_ROOT="$P"
check "an open issue with the title and the marker is updated, not doubled" '[ "$RC" -eq 0 ] && grep -q "^gh issue edit 5 --body-file" <<< "$LOG" && ! grep -q "^gh issue create" <<< "$LOG"' "$LOG"
printf '%s' "$OTHER" > "$ST/issues.json"
run DEV_BRAIN_ROOT="$P"
check "an issue with the same title but no marker is not hijacked" '[ "$RC" -eq 0 ] && ! grep -q "^gh issue edit" <<< "$LOG" && grep -q "^gh issue create" <<< "$LOG"' "$LOG"

echo "## nothing missed"
printf '%s' "$MINE" > "$ST/issues.json"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$CLEAN"
check "the open sweep issue is closed with a comment" '[ "$RC" -eq 0 ] && grep -q "^gh issue close 5 --comment" <<< "$LOG" && ! grep -qE "^gh issue (create|edit)" <<< "$LOG"' "$LOG"
printf '%s' "$NONE" > "$ST/issues.json"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$CLEAN"
check "no issue: nothing written" '[ "$RC" -eq 0 ] && no_issue_write' "$LOG"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES=plan_sync/NOPE.md
check "a missing project lessons file is clean (a new app has none)" '[ "$RC" -eq 0 ] && grep -q "no project lessons file" <<< "$SUM" && no_issue_write' "$OUT"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$CLEAN" STUB_GH_FAIL=list
check "gh issue list failing even when nothing is missed is red (exit 1)" '[ "$RC" -eq 1 ] && no_issue_write' "$OUT"

echo "## issue errors are red, never a second issue"
printf '%s' "$NONE" > "$ST/issues.json"
run DEV_BRAIN_ROOT="$P" STUB_GH_FAIL=list
check "gh issue list prints an error body and exits 1: red, nothing opened" '[ "$RC" -eq 1 ] && ! grep -q "^gh issue create" <<< "$LOG" && grep -q "::error::" <<< "$OUT"' "$OUT"
printf '{"message":"Bad credentials"}' > "$ST/issues.json"
run DEV_BRAIN_ROOT="$P"
check "gh issue list exits 0 with a non-array body: red, nothing opened" '[ "$RC" -eq 1 ] && ! grep -q "^gh issue create" <<< "$LOG"' "$OUT"
printf '%s' "$NONE" > "$ST/issues.json"
run DEV_BRAIN_ROOT="$P" STUB_GH_FAIL=create
check "gh issue create fails: red" '[ "$RC" -eq 1 ]' "$OUT"
printf '%s' "$MINE" > "$ST/issues.json"
run DEV_BRAIN_ROOT="$P" STUB_GH_FAIL=edit
check "gh issue edit fails: red, and no second issue is opened" '[ "$RC" -eq 1 ] && ! grep -q "^gh issue create" <<< "$LOG"' "$OUT"

echo "## the workflow"
if [ ! -f "$WORKFLOW" ]; then
  FAIL=$((FAIL + 1)); echo "FAIL  $WORKFLOW is missing"
else
  W=$(cat "$WORKFLOW"); RC=0
  ON=$(awk '/^on:/ { f = 1; next } f && /^[^[:space:]#]/ { exit } f' "$WORKFLOW")
  PERMS=$(awk '/^permissions:/ { f = 1; next } f && /^[^[:space:]#]/ { exit } f && /^[[:space:]]+[a-z-]+:/' "$WORKFLOW" | sed -E 's/^[[:space:]]+//; s/[[:space:]]*#.*//' | sort | paste -sd, -)
  check "triggers: schedule and workflow_dispatch only (never pull_request: not a required check)" \
    'grep -qE "^[[:space:]]+schedule:" <<< "$ON" && grep -qE "^[[:space:]]+workflow_dispatch:" <<< "$ON" && ! grep -qE "pull_request|push:|workflow_run|issue" <<< "$ON"' "$ON"
  check "permissions are exactly contents: read and issues: write" '[ "$PERMS" = "contents: read,issues: write" ]' "$PERMS"
  check "no job-level permissions block widens them" '[ "$(grep -cE "^[[:space:]]*permissions:" <<< "$W")" -eq 1 ]'
  check "no event text is expanded in the workflow (\${{ github.event... }}, head_ref)" '! grep -qE "\\$\\{\\{[^}]*(github\\.event|head_ref|inputs\\.)" <<< "$W"'
  check "the plugin comes from plan-lint-ci.sh fetch, and the sweep runs this script" 'grep -qF "bash .github/scripts/plan-lint-ci.sh fetch" <<< "$W" && grep -qF "bash .github/scripts/lessons-sweep.sh" <<< "$W"'
  check "the checkout does not keep the token" 'grep -qE "persist-credentials: false" <<< "$W"'
fi

echo "SUMMARY $(basename "$0") pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
