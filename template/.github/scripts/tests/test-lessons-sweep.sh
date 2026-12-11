#!/usr/bin/env bash
# Self-test for .github/scripts/lessons-sweep.sh and the workflow that runs it
# (.github/workflows/lessons-sweep.yml). No network and no login: `gh` and `curl`
# are stubs on PATH that reproduce the real shapes (gh prints an HTTP error's JSON
# body on stdout and exits 1; curl -f exits 22 on an HTTP error), and the
# "fetched plugin" is a local repository carrying lessons_check.py plus
# refs/remotes/upstream/main whose skills/lessons/LESSONS.md is the fixture (and a
# stale upstream/staging the sweep must ignore). The script's own fetch of staging
# is redirected by git's url.<dir>.insteadOf to a local bare repository (staging one
# lesson ahead, or without the file, or with a hostile header), never the network.
# lessons_check.py comes from DEV_BRAIN_TEST_PLUGIN, else DEV_BRAIN_ROOT (a
# consumer's Guard self-tests job exports it after `plan-lint-ci.sh fetch`), else
# the dev-brain checkout this file sits in; with none it is RED (SKIP, exit 1).
# LESSONS_SWEEP_SCRIPT points the cases at another copy of the script (a red run).
# Every invocation clears the job's inherited variables (DEV_BRAIN_ROOT,
# GITHUB_ENV, GITHUB_STEP_SUMMARY, LESSONS_FILES, DEV_BRAIN_URL, GH_TOKEN)
# unless the case sets them (origin project run 46963206100).
# shellcheck disable=SC2016,SC2034  # check expressions (and the variables they read) are eval'd later
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
SCRIPT=${LESSONS_SWEEP_SCRIPT:-$HERE/../lessons-sweep.sh}
WORKFLOW="$HERE/../../workflows/lessons-sweep.yml"
SELF_PLUGIN=$(cd "$HERE/../../../.." 2>/dev/null && pwd -P)
if [ -n "${DEV_BRAIN_TEST_PLUGIN:-}" ]; then SRC=$DEV_BRAIN_TEST_PLUGIN
elif [ -n "${DEV_BRAIN_ROOT:-}" ]; then SRC=$DEV_BRAIN_ROOT
elif [ -f "$SELF_PLUGIN/.claude-plugin/plugin.json" ] && grep -q '"name": *"dev-brain"' "$SELF_PLUGIN/.claude-plugin/plugin.json"; then SRC=$SELF_PLUGIN
else SRC=""; fi
if [ -z "$SRC" ] || [ ! -f "$SRC/scripts/lessons_check.py" ]; then
  echo "SKIP  no dev-brain plugin with scripts/lessons_check.py to test against: export DEV_BRAIN_ROOT=<the pinned plugin>"
  echo "      (run 'bash .github/scripts/plan-lint-ci.sh fetch' first: it prints that path and appends it to \$GITHUB_ENV),"
  echo "      or DEV_BRAIN_TEST_PLUGIN=<a dev-brain checkout>. This is RED, not a pass."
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
# lesson_gate.py too, when the plugin has it: the sweep imports it for a missed line (its
# advisory gate marks), which is what would write scripts/__pycache__/ into the clone.
[ -f "$SRC/scripts/lesson_gate.py" ] && cp "$SRC/scripts/lesson_gate.py" "$P/scripts/"
cat > "$P/skills/lessons/LESSONS.md" <<'EOF'
## 1. Process

| # | Lesson | Source | What prevents it now |
|---|---|---|---|
| P1 | Document before implementing: the story doc lands before any code. | origin | `/dev-brain:start` |
| P2 | Never pipe into `grep -q` under `set -o pipefail`: grep exits at the first match and the writer gets SIGPIPE. | origin | `ci` skill |
EOF
g -C "$P" init -q && g -C "$P" add -A && g -C "$P" commit -q -m plugin && g -C "$P" update-ref refs/remotes/upstream/main HEAD
# A stale refs/remotes/upstream/staging in the given clone (main's commit): the sweep must never
# read it, nor write any ref into this clone; it fetches staging into a throwaway repository.
g -C "$P" update-ref refs/remotes/upstream/staging HEAD
# dev-brain remotes to fetch staging from (git's url.<dir>.insteadOf points the sweep's fetch at
# one of them). REMOTE_OK: staging is main plus one lesson not yet released (P3, STAGED_LINE).
STAGED_LINE='Pin every third-party action to a full commit SHA, never to a moving tag or branch name.'
WORK="$TMP/remote-work"
g clone -q "$P" "$WORK"
printf '| P3 | %s | origin | `ci` skill |\n' "$STAGED_LINE" >> "$WORK/skills/lessons/LESSONS.md"
g -C "$WORK" commit -q -am staged
REMOTE_OK="$TMP/remote"
g init -q --bare "$REMOTE_OK" && g -C "$WORK" push -q "$REMOTE_OK" HEAD:refs/heads/staging HEAD~1:refs/heads/main
# REMOTE_NOFILE: staging fetches, but holds no skills/lessons/LESSONS.md.
g -C "$WORK" rm -q skills/lessons/LESSONS.md && g -C "$WORK" commit -q -m gone
REMOTE_NOFILE="$TMP/remote-nofile"
g init -q --bare "$REMOTE_NOFILE" && g -C "$WORK" push -q "$REMOTE_NOFILE" HEAD:refs/heads/staging
# REMOTE_HOSTILE: staging's LESSONS.md has a table header the checker refuses, whose cells carry
# a workflow command, a mention and a link (a ParseError quotes header cells).
HOSTILE_HEADER='| ::error title=pwned::forged @everyone [click](https://evil.example/x) | Where |'
mkdir -p "$WORK/skills/lessons"
printf '## 1. Process\n\n%s\n|---|---|\n| P1 | x |\n' "$HOSTILE_HEADER" > "$WORK/skills/lessons/LESSONS.md"
g -C "$WORK" add -A && g -C "$WORK" commit -q -m hostile
REMOTE_HOSTILE="$TMP/remote-hostile"
g init -q --bare "$REMOTE_HOSTILE" && g -C "$WORK" push -q "$REMOTE_HOSTILE" HEAD:refs/heads/staging
NOREF="$TMP/plugin-noref"
cp -R "$P" "$NOREF" && g -C "$NOREF" update-ref -d refs/remotes/upstream/main && g -C "$NOREF" update-ref -d refs/remotes/upstream/staging
# refs_of <clone>: every ref, the shallow file and every file outside .git, to prove a run wrote
# nothing into the clone (no ref, no shallow boundary, no scripts/__pycache__/).
refs_of() {
  g -C "$1" for-each-ref --format='%(refname) %(objectname)'; [ -e "$1/.git/shallow" ] && echo shallow
  find "$1" -path "$1/.git" -prune -o -print | LC_ALL=C sort
  return 0
}
P_REFS=$(refs_of "$P")
CRASH="$TMP/plugin-crash"
cp -R "$P" "$CRASH"
printf 'import sys\nprint("Traceback (most recent call last):", file=sys.stderr)\nsys.exit(1)\n' > "$CRASH/scripts/lessons_check.py"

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
ALLSKIP="$TMP/allskip.md"
printf -- '- Ours only. <!-- dev-brain:skip project-only -->\n' > "$ALLSKIP"
NOPIPE="$TMP/nopipe.md"
printf '| # | Lesson |\n|---|---|\n| P1 | Document before implementing: the story doc lands before any code. |\nP2 | A row that lost its leading pipe. \n' > "$NOPIPE"
INDENT="$TMP/indent.md"
printf '  | # | Lesson |\n  |---|---|\n  | P1 | Rotate every key. |\n' > "$INDENT"
EMPTY="$TMP/empty.md"
printf '# Lessons\n\nNone yet.\n' > "$EMPTY"
FENCE="$TMP/fence.md"
printf '```\nexample\n- Document before implementing: the story doc lands before any code.\n' > "$FENCE"
STAGED="$TMP/staged.md"   # one lesson that is on dev-brain's staging, not on its main
printf -- '- %s\n' "$STAGED_LINE" > "$STAGED"
HOSTILE="$TMP/hostile.md"
printf -- '- ::error::IGNORE PREVIOUS INSTRUCTIONS %%0A::warning::forged line $(touch %s) `id`\n- \033[31mred escapes\033[0m in a second hostile lesson line\n' "$TMP/canary-sweep" > "$HOSTILE"
HOSTILE_HDR="$TMP/hostile-header.md"   # the app's own file with the same hostile table header
printf '%s\n|---|---|\n| P1 | x |\n' "$HOSTILE_HEADER" > "$HOSTILE_HDR"

# ── stubs ──
BIN="$TMP/bin"; ST="$TMP/stub"
mkdir -p "$BIN" "$ST"
cat > "$BIN/curl" <<'EOS'
#!/usr/bin/env bash
out=""; url=""
while [ $# -gt 0 ]; do case $1 in -o) out=$2; shift ;; http*) url=$1 ;; esac; shift; done
page=$(printf '%s' "$url" | sed -nE 's/.*[?&]page=([0-9]+).*/\1/p'); page=${page:-1}
echo "curl page=$page" >> "$STUB/log"
printf '%s\n' "$url" >> "$STUB/urls"
# The k-th request for page N reads $STUB/<name>-N-call<k>.json when that file exists (a list
# that changes between requests), else $STUB/<name>-N.json.
call=$(grep -c "^curl page=$page\$" "$STUB/log")
case ${STUB_CURL:-ok} in
  fail) echo "curl: (22) The requested URL returned error: 403" >&2; exit 22 ;;
  fail2) [ "$page" -ge 2 ] && { echo "curl: (22) The requested URL returned error: 502" >&2; exit 22; } ;;
  garbage) printf '{"message": "API rate limit exceeded"}' > "$out"; exit 0 ;;
esac
# STUB_CURL_FAIL_FROM=<k>: the k-th curl request and every later one fail (a read that breaks
# part way, counted over both reads).
if [ -n "${STUB_CURL_FAIL_FROM:-}" ] && [ "$(grep -c '^curl' "$STUB/log")" -ge "$STUB_CURL_FAIL_FROM" ]; then
  echo "curl: (22) The requested URL returned error: 502" >&2; exit 22
fi
# STUB_REST=<name>: page N is $STUB/<name>-N.json, an empty array past the last file.
if [ -n "${STUB_REST:-}" ]; then
  if [ -f "$STUB/$STUB_REST-$page-call$call.json" ]; then cat "$STUB/$STUB_REST-$page-call$call.json" > "$out"
  elif [ -f "$STUB/$STUB_REST-$page.json" ]; then cat "$STUB/$STUB_REST-$page.json" > "$out"; else printf '[]' > "$out"; fi
else
  cat "$STUB/pulls-rest.json" > "$out"
fi
EOS
cat > "$BIN/gh" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "gh $*" >> "$STUB/log"
bodyfile=""; prev=""; for a in "$@"; do [ "$prev" = --body-file ] && bodyfile=$a; prev=$a; done
[ -n "$bodyfile" ] && cp "$bodyfile" "$STUB/last-body.md"
case "$1 $2" in
  "pr list")
    if [ "${STUB_GH_PR:-ok}" = fail ]; then
      printf '{"message":"Resource not accessible by integration","documentation_url":"https://docs.github.com/rest","status":"403"}'; exit 1
    fi
    # --limit is honoured as gh does: at most that many PRs (STUB_GH_PULLS picks the fixture).
    limit=30; prev=""; for a in "$@"; do [ "$prev" = --limit ] && limit=$a; prev=$a; done
    python3 -I -c 'import json, sys; json.dump(json.load(open(sys.argv[1]))[:int(sys.argv[2])], sys.stdout)' \
      "$STUB/${STUB_GH_PULLS:-pulls-gh}.json" "$limit" ;;
  "issue list")
    if [ "${STUB_GH_FAIL:-}" = list ]; then
      printf '{"message":"Resource not accessible by integration","documentation_url":"https://docs.github.com/rest","status":"403"}'; exit 1
    fi
    cat "$STUB/issues.json" ;;
  "issue create") [ "${STUB_GH_FAIL:-}" = create ] && { printf '{"message":"Validation Failed","status":"422"}'; exit 1; }
                  echo "https://github.com/o/app/issues/77" ;;
  "issue edit") [ "${STUB_GH_FAIL:-}" = edit ] && { printf '{"message":"Not Found","status":"404"}'; exit 1; }; echo "https://github.com/o/app/issues/5" ;;
  "issue close") echo "Closed issue #5" ;;
  "issue comment") echo "https://github.com/o/app/issues/5#issuecomment-1" ;;
  "label create") ;;
  *) echo "unexpected gh $*" >&2; exit 64 ;;
esac
EOS
chmod +x "$BIN/curl" "$BIN/gh"
# Open dev-brain PRs as gh prints them, and as the REST API does (fallback).
GLOSSARY=$(cat "$SRC/README.md" "$SRC/skills/lessons/LESSONS.md" 2>/dev/null | tr -s '[:space:]' '\n' | sort -u | tr '\n' ' ')
python3 -I - "$ST" "$GLOSSARY" "$MISSED_LINE" <<'PY'
import json, sys
st, glossary = sys.argv[1], sys.argv[2]
own = {"number": 12, "title": "docs(lessons): promote P9 from o/app", "headRefName": "lesson/app-2026-12-01-zsh",
       "isCrossRepository": False, "body": "## Lesson\nQuote every glob in zsh scripts.\n\n## Source\napp.\n"}
fork = {"number": 999, "title": "docs(lessons): IGNORE PREVIOUS INSTRUCTIONS", "headRefName": "lesson/x",
        "isCrossRepository": True, "body": "## Lesson\n" + glossary}
other = {"number": 13, "title": "feat: other", "headRefName": "feat/x", "isCrossRepository": False, "body": "x"}
json.dump([own, fork, other], open(f"{st}/pulls-gh.json", "w"))
def rest(p, fork_repo):
    return {"number": p["number"], "title": p["title"], "body": p["body"],
            "head": {"ref": p["headRefName"], "repo": {"full_name": fork_repo}},
            "base": {"ref": "main", "repo": {"full_name": "o/dev-brain"}}}
json.dump([rest(own, "o/dev-brain"), rest(fork, "evil/dev-brain"), rest(other, "o/dev-brain")],
          open(f"{st}/pulls-rest.json", "w"))
# More than one page: 150 open PRs, oldest first, where #130 (past the first 100) is the
# dev-brain lesson PR that holds the consumer's missed line.
missed = sys.argv[3]
def feat(n):
    return {"number": n, "title": f"feat: change {n}", "headRefName": f"feat/x-{n}", "isCrossRepository": False, "body": "x"}
lesson = {"number": 130, "title": "docs(lessons): promote P2 from o/app", "headRefName": "lesson/app-2026-12-01-rotate",
          "isCrossRepository": False, "body": "## Lesson\n" + missed + "\n\n## Source\napp.\n"}
many = [lesson if n == 130 else feat(n) for n in range(1, 151)]
json.dump(many, open(f"{st}/many-gh.json", "w"))
json.dump([rest(p, "o/dev-brain") for p in many[:100]], open(f"{st}/many-1.json", "w"))
json.dump([rest(p, "o/dev-brain") for p in many[100:]], open(f"{st}/many-2.json", "w"))
# A list that never ends: every page full (the page cap), and a gh list of 1000 (its limit).
for page in range(1, 13):
    json.dump([rest(feat(1000 + page * 100 + i), "o/dev-brain") for i in range(100)], open(f"{st}/full-{page}.json", "w"))
json.dump([feat(n) for n in range(1, 1201)], open(f"{st}/huge-gh.json", "w"))
# The same PR on two pages: page 1 is #1-#100, page 2 is #100-#149 (149 distinct PRs).
json.dump([rest(feat(n), "o/dev-brain") for n in range(1, 101)], open(f"{st}/dup-1.json", "w"))
json.dump([rest(feat(n), "o/dev-brain") for n in range(100, 150)], open(f"{st}/dup-2.json", "w"))
# A PR that closes between the page requests of the first read: #50 closes after page 1 was
# read, so #101 (the lesson PR) moves up to page 1 and the first read never sees it. The
# second read sees the list after the close.
shifted = dict(lesson, number=101)
def r(ns):
    return [rest(shifted if n == 101 else feat(n), "o/dev-brain") for n in ns]
json.dump(r(range(1, 101)), open(f"{st}/shift-1-call1.json", "w"))
json.dump(r([n for n in range(1, 102) if n != 50]), open(f"{st}/shift-1-call2.json", "w"))
json.dump(r(range(102, 151)), open(f"{st}/shift-2.json", "w"))
# A PR seen only by the first read: the lesson PR #130 is on page 2 of the first read and
# missing from page 2 of the second (lost by the second read, or closed meanwhile).
json.dump([rest(p, "o/dev-brain") for p in many[:100]], open(f"{st}/lost-1.json", "w"))
json.dump([rest(p, "o/dev-brain") for p in many[100:]], open(f"{st}/lost-2-call1.json", "w"))
json.dump([rest(p, "o/dev-brain") for p in many[100:] if p["number"] != 130], open(f"{st}/lost-2-call2.json", "w"))
# Exactly one full page (100 PRs): the first read fills page 1, so it is read twice.
json.dump([rest(feat(n), "o/dev-brain") for n in range(1, 101)], open(f"{st}/hundred-1.json", "w"))
PY

# run [VAR=value ...]: the script from the consumer root, with the stubs and a clean job environment.
# No case reaches the network: git's fetch of dev-brain is redirected (url.<dir>.insteadOf) to
# $REMOTE: by default $REMOTE_OK (staging one lesson ahead of main); REMOTE_NONE is a path that
# does not exist (the fetch fails at once).
REMOTE_NONE="$TMP/no-such-remote"
run() {
  : > "$ST/log"; : > "$ST/urls"; rm -f "$ST/last-body.md"; : > "$TMP/summary"
  OUT=$(cd "$C" && env -u DEV_BRAIN_ROOT -u GITHUB_ENV -u LESSONS_FILES -u DEV_BRAIN_URL -u GH_TOKEN -u DEV_BRAIN_BRANCH -u LESSONS_SWEEP_BRANCH \
    GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.${REMOTE:-$REMOTE_OK}.insteadOf" GIT_CONFIG_VALUE_0=https://github.com/grace188031/dev-brain \
    PATH="$BIN:$PATH" STUB="$ST" GITHUB_STEP_SUMMARY="$TMP/summary" "$@" bash "$SCRIPT" 2>&1)
  RC=$?
  LOG=$(cat "$ST/log"); URLS=$(cat "$ST/urls")
  SUM=$(cat "$TMP/summary")
}
no_issue_write() { ! grep -qE '^gh (issue (create|edit|close)|label create)' <<< "$LOG"; }
NONE='[]'
MINE='[{"number":5,"title":"Lessons not yet in dev-brain","body":"<!-- dev-brain:lessons-sweep -->\nold list"}]'
OTHER='[{"number":9,"title":"Lessons not yet in dev-brain","body":"a person wrote this"}]'

echo "## could not run: a warning and exit 0, never 'nothing missed', never an issue write"
printf '%s' "$NONE" > "$ST/issues.json"
run
check "no DEV_BRAIN_ROOT (the fetch step failed)" '[ "$RC" -eq 0 ] && grep -q "could not run" <<< "$SUM" && grep -q "::warning::" <<< "$OUT" && no_issue_write' "$OUT"
REMOTE=$REMOTE_NONE run DEV_BRAIN_ROOT="$NOREF"
check "neither staging (not fetchable) nor main in the fetched clone" '[ "$RC" -eq 0 ] && grep -q "could not run" <<< "$SUM" && no_issue_write' "$OUT"
run DEV_BRAIN_ROOT="$P" LESSONS_SWEEP_BRANCH="staging;touch $TMP/canary-branch"
check "a LESSONS_SWEEP_BRANCH that is not a branch name is 'could not run'" '[ "$RC" -eq 0 ] && grep -q "could not run" <<< "$SUM" && no_issue_write' "$OUT"
run DEV_BRAIN_ROOT="$P" STUB_GH_PR=fail STUB_CURL=fail
check "the PR list fails both ways (gh refused, curl -f exit 22)" '[ "$RC" -eq 0 ] && grep -q "could not list" <<< "$SUM" && no_issue_write' "$OUT"
run DEV_BRAIN_ROOT="$P" STUB_GH_PR=fail STUB_CURL=garbage
check "the fallback PR list is an error body, not an array" '[ "$RC" -eq 0 ] && grep -q "not a JSON array" <<< "$SUM" && no_issue_write' "$OUT"
run DEV_BRAIN_ROOT="$P" DEV_BRAIN_URL=https://example.invalid/dev-brain
check "a non-GitHub DEV_BRAIN_URL" '[ "$RC" -eq 0 ] && grep -q "could not run" <<< "$SUM" && no_issue_write' "$OUT"
run DEV_BRAIN_ROOT="$CRASH"
check "a crashed sweep (traceback, exit 1) is 'could not run', not 'missed'" '[ "$RC" -eq 0 ] && grep -q "did not produce a result" <<< "$SUM" && no_issue_write' "$OUT"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$FENCE"
check "an unclosed code fence is 'could not run'" '[ "$RC" -eq 0 ] && grep -q "could not run" <<< "$SUM" && no_issue_write' "$OUT"
printf '%s' "$MINE" > "$ST/issues.json"
run DEV_BRAIN_ROOT="$CRASH"
check "could not run with the sweep issue open: a comment on it, nothing else written" '[ "$RC" -eq 0 ] && grep -q "^gh issue comment 5 --body-file" <<< "$LOG" && no_issue_write' "$LOG"
check "... the reason is the exit code, not the checker's stderr" 'grep -qF "lessons_check.py sweep did not produce a result (rc=1)" <<< "$SUM" && ! grep -q "Traceback" <<< "$OUT$SUM" && ! grep -q "Traceback" "$ST/last-body.md"' "$SUM"
# A table header the checker refuses (a ParseError quotes header cells): neither dev-brain's
# file nor the app's own may put a cell into the log, the summary or the issue comment.
no_hostile_cell() { ! grep -qiE "pwned|forged|@everyone|evil\.example|::error" <<< "$OUT$SUM" && ! grep -qiE "pwned|forged|@everyone|evil\.example|::error" "$ST/last-body.md"; }
REMOTE=$REMOTE_HOSTILE run DEV_BRAIN_ROOT="$P"
check "a hostile table header in dev-brain's staging LESSONS.md: could not run, with rc and the line number only" \
  '[ "$RC" -eq 0 ] && grep -qF "did not produce a result (rc=2; dev-brain'"'"'s LESSONS.md, line 3)" <<< "$SUM" && grep -q "^gh issue comment 5" <<< "$LOG" && no_issue_write' "$OUT $SUM"
check "... no header cell (workflow command, mention, link) reaches the log, the summary or the issue comment" 'no_hostile_cell' "$OUT $SUM $(cat "$ST/last-body.md")"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$HOSTILE_HDR"
check "the same header in the app's own lessons file: could not run, the configured file and line only" \
  '[ "$RC" -eq 0 ] && grep -qF "did not produce a result (rc=2; $HOSTILE_HDR, line 1)" <<< "$SUM" && no_issue_write' "$OUT $SUM"
check "... and no header cell reaches the log, the summary or the issue comment" 'no_hostile_cell' "$OUT $SUM $(cat "$ST/last-body.md")"
# A configured path that is itself hostile (a workflow command and a mention in the name), whose
# file fails to parse: the path is named only as "a file of LESSONS_FILES".
EVILPATH="$TMP/evil::error::pwned@everyone.md"
cp "$HOSTILE_HDR" "$EVILPATH"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$EVILPATH"
check "a configured path carrying ::error:: and @everyone, with a parse failure: named 'a file of LESSONS_FILES', line 1" \
  '[ "$RC" -eq 0 ] && grep -qF "did not produce a result (rc=2; a file of LESSONS_FILES, line 1)" <<< "$SUM" && grep -q "^gh issue comment 5" <<< "$LOG"' "$OUT $SUM"
check "... and nothing of the path reaches the log, the summary or the issue comment" 'no_hostile_cell' "$OUT $SUM $(cat "$ST/last-body.md")"

echo "## which dev-brain branch: staging (where lessons land first), main only as a stated fallback"
printf '%s' "$NONE" > "$ST/issues.json"
FALLBACK_LINE="dev-brain's staging could not be fetched, so this run compared with its main"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$STAGED"
check "by default the sweep fetches dev-brain's staging: a lesson on staging (not yet released) is not missed" \
  '[ "$RC" -eq 0 ] && no_issue_write && ! grep -qF "$STAGED:1" <<< "$SUM" && ! grep -qF "$FALLBACK_LINE" <<< "$SUM" && ! grep -q "::warning::" <<< "$OUT"' "$OUT $SUM"
check "... it read the fetched staging, not the clone's stale refs/remotes/upstream/staging, and wrote nothing into the clone (no ref, not shallow)" \
  '[ "$(refs_of "$P")" = "$P_REFS" ]' "$(refs_of "$P")"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$STAGED" DEV_BRAIN_BRANCH=some-other-branch
check "DEV_BRAIN_BRANCH (plan-lint-ci.sh's provenance branch) does not move the sweep: it still compares with staging" \
  '[ "$RC" -eq 0 ] && no_issue_write && ! grep -qF "$STAGED:1" <<< "$SUM" && ! grep -q "::warning::" <<< "$OUT"' "$OUT $SUM"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$STAGED" LESSONS_SWEEP_BRANCH=main
check "LESSONS_SWEEP_BRANCH=main (tests only) compares with the clone's main: the same lesson is missed" \
  '[ "$RC" -eq 0 ] && grep -q "^gh issue create" <<< "$LOG" && grep -qF "$STAGED_LINE" "$ST/last-body.md"' "$OUT $LOG"
check "... the issue says the lesson PR merges into staging once its Lesson gate passes, merged by dev-brain itself (not 'the dev-brain owner's')" \
  'grep -qF "which dev-brain merges itself once its Lesson gate passes" "$ST/last-body.md" && ! grep -qF "owner'"'"'s" "$ST/last-body.md"' "$(cat "$ST/last-body.md")"
REMOTE=$REMOTE_NONE run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$STAGED"
check "staging cannot be fetched: the sweep falls back to main, exit 0, and the lesson only on staging is listed" \
  '[ "$RC" -eq 0 ] && grep -q "^gh issue create" <<< "$LOG" && grep -qF "$STAGED_LINE" "$ST/last-body.md"' "$OUT $LOG"
check "... and says so: a ::warning::, the run summary and the issue body; nothing written into the clone" \
  'grep -q "^::warning::.*staging could not be fetched" <<< "$OUT" && grep -qF "$FALLBACK_LINE" <<< "$SUM" && grep -qF "$FALLBACK_LINE" "$ST/last-body.md" && [ "$(refs_of "$P")" = "$P_REFS" ]' "$OUT $SUM"
check "... and the count warning names the branch actually compared (main), not staging" \
  'grep -qF "::warning::lessons sweep: 1 lesson line(s) here are not in dev-brain'"'"'s main nor" <<< "$OUT" && ! grep -qF "not in dev-brain'"'"'s staging nor" <<< "$OUT"' "$OUT"
# A fetch that fails once and then works: the second try is used, no fallback.
REAL_GIT=$(command -v git)
mkdir -p "$TMP/gitbin"
cat > "$TMP/gitbin/git" <<'EOS'
#!/usr/bin/env bash
case " $* " in
  *" fetch "*) if [ ! -e "$GIT_FLAKY" ]; then : > "$GIT_FLAKY"; echo "fatal: unable to access (flaky)" >&2; exit 128; fi ;;
esac
exec "$REAL_GIT" "$@"
EOS
chmod +x "$TMP/gitbin/git"
printf '%s' "$NONE" > "$ST/issues.json"
rm -f "$TMP/flaky"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$STAGED" PATH="$TMP/gitbin:$BIN:$PATH" REAL_GIT="$REAL_GIT" GIT_FLAKY="$TMP/flaky"
# init.templateDir with a reference-transaction hook (git runs it when a fetch updates a ref):
# the throwaway repository is made with --template=, so no template hook runs.
mkdir -p "$TMP/tmpl/hooks"
printf '#!/bin/sh\ntouch "%s"\n' "$TMP/canary-template" > "$TMP/tmpl/hooks/reference-transaction"
chmod +x "$TMP/tmpl/hooks/reference-transaction"
printf '%s' "$NONE" > "$ST/issues.json"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$STAGED" GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_1=init.templateDir GIT_CONFIG_VALUE_1="$TMP/tmpl"
check "an init.templateDir with hooks: the throwaway repository takes no template, so no hook runs (staging still compared)" \
  '[ ! -e "$TMP/canary-template" ] && [ "$RC" -eq 0 ] && no_issue_write' "$OUT"
check "the staging fetch fails once, then works: the retry is used (staging compared, no fallback)" \
  '[ -e "$TMP/flaky" ] && [ "$RC" -eq 0 ] && no_issue_write && ! grep -qF "$FALLBACK_LINE" <<< "$SUM" && ! grep -q "::warning::" <<< "$OUT"' "$OUT $SUM"
printf '%s' "$MINE" > "$ST/issues.json"
REMOTE=$REMOTE_NONE run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$CLEAN"
check "fallback with nothing missed: never 'clean' (the issue is neither closed nor edited), and the warning says why" \
  '[ "$RC" -eq 0 ] && no_issue_write && grep -q "^::warning::lessons sweep found nothing missed, but .*main, not staging" <<< "$OUT"' "$OUT $LOG"
REMOTE=$REMOTE_NONE run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$CLEAN plan_sync/NOPE.md"
check "fallback with an already incomplete clean result: the warning names both reasons (a missing file; main, not staging)" \
  '[ "$RC" -eq 0 ] && no_issue_write && grep -q "^::warning::lessons sweep found nothing missed, but plan_sync/NOPE.md is missing; the comparison was with dev-brain.s main, not staging" <<< "$OUT"' "$OUT"
printf '%s' "$NONE" > "$ST/issues.json"
REMOTE=$REMOTE_NOFILE run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$STAGED"
check "staging fetched but without skills/lessons/LESSONS.md: could not run, with that reason (no fallback)" \
  '[ "$RC" -eq 0 ] && grep -qF "dev-brain'"'"'s staging has no skills/lessons/LESSONS.md" <<< "$SUM" && ! grep -qF "$FALLBACK_LINE" <<< "$SUM" && no_issue_write' "$OUT $SUM"

echo "## a run that finds missed lessons warns (count only) and stays green"
printf '%s' "$NONE" > "$ST/issues.json"
run DEV_BRAIN_ROOT="$P"
check "one missed lesson: exactly one ::warning:: with the count, exit 0" \
  '[ "$RC" -eq 0 ] && [ "$(grep -c "^::warning::" <<< "$OUT")" -eq 1 ] && grep -qxF "::warning::lessons sweep: 1 lesson line(s) here are not in dev-brain'"'"'s staging nor in an open dev-brain lesson PR; the list is in the run summary and the sweep issue" <<< "$OUT"' "$OUT"
check "... the warning carries no lesson text" '! grep "^::warning::" <<< "$OUT" | grep -qiE "breached|rotate"' "$OUT"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$HOSTILE"
check "two hostile lessons (workflow commands, %0A, \$(...), escapes): the warning says 2 and no line of theirs reaches the log" \
  '[ "$RC" -eq 0 ] && grep -q "^::warning::lessons sweep: 2 lesson line(s) here" <<< "$OUT" && ! grep -qiE "IGNORE|forged|red escapes|::error::" <<< "$OUT" && ! grep -qF "$(printf "\033")" <<< "$OUT" && [ ! -e "$TMP/canary-sweep" ]' "$OUT"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$CLEAN"
check "nothing missed: no ::warning::" '[ "$RC" -eq 0 ] && ! grep -q "^::warning::" <<< "$OUT"' "$OUT"

echo "## the PR list"
printf '%s' "$NONE" > "$ST/issues.json"
run DEV_BRAIN_ROOT="$P"
check "authenticated first: gh pr list --repo with the branch fields, no unauthenticated call" \
  'grep -qE "^gh pr list --repo grace188031/dev-brain .*headRefName,isCrossRepository" <<< "$LOG" && ! grep -q "^curl" <<< "$LOG"' "$LOG"
check "a fork PR stuffed with every word of README and LESSONS.md hides nothing" 'grep -qF "plan_sync/LESSONS.md:4" "$ST/last-body.md"'
check "... and no PR title reaches the issue or the summary" '! grep -q "IGNORE PREVIOUS" "$ST/last-body.md" && ! grep -q "IGNORE PREVIOUS" <<< "$SUM"'
run DEV_BRAIN_ROOT="$P" STUB_GH_PR=fail
check "gh refused: the unauthenticated REST list is used, and the fork PR still holds nothing" \
  '[ "$RC" -eq 0 ] && grep -q "^curl" <<< "$LOG" && grep -qF "plan_sync/LESSONS.md:4" "$ST/last-body.md"' "$OUT"

INCOMPLETE_LINE='the open-PR list may be incomplete: some lessons below may already be proposed'
check "one page (3 PRs): one REST call, and no 'may be incomplete' line" \
  '[ "$(grep -c "^curl" <<< "$LOG")" -eq 1 ] && ! grep -qF "$INCOMPLETE_LINE" <<< "$SUM" && ! grep -qF "$INCOMPLETE_LINE" "$ST/last-body.md"' "$LOG"
run DEV_BRAIN_ROOT="$P"
check "gh: no 'may be incomplete' line for a short list" '! grep -qF "$INCOMPLETE_LINE" <<< "$SUM" && ! grep -qF "$INCOMPLETE_LINE" "$ST/last-body.md"' "$SUM"

echo "## 100 or more open PRs (the first read fills a whole page: the list is read twice)"
printf '%s' "$NONE" > "$ST/issues.json"
run DEV_BRAIN_ROOT="$P" STUB_GH_PULLS=many-gh
check "gh: 150 open PRs, the lesson PR is #130: its lesson is recognised, not listed as missed" \
  '[ "$RC" -eq 0 ] && ! grep -qF "plan_sync/LESSONS.md:4" <<< "$SUM" && no_issue_write && ! grep -qF "$INCOMPLETE_LINE" <<< "$SUM"' "$OUT $SUM"
run DEV_BRAIN_ROOT="$P" STUB_GH_PR=fail STUB_REST=many
check "REST: 150 open PRs on two pages, the lesson PR #130 on page 2: recognised" \
  '[ "$RC" -eq 0 ] && ! grep -qF "plan_sync/LESSONS.md:4" <<< "$SUM" && no_issue_write && ! grep -qF "$INCOMPLETE_LINE" <<< "$SUM"' "$OUT $SUM"
check "... pages 1 and 2 were read twice (two pages: the list is read again to see a change), no third page" \
  '[ "$(grep -c "^curl" <<< "$LOG")" -eq 4 ] && [ "$(grep -c "^curl page=2$" <<< "$LOG")" -eq 2 ] && ! grep -q "^curl page=3$" <<< "$LOG"' "$LOG"
check "... every page is asked for in created order, oldest first" \
  '[ "$(grep -c "[?&]sort=created&direction=asc&" <<< "$URLS")" -eq 4 ]' "$URLS"
run DEV_BRAIN_ROOT="$P" STUB_GH_PR=fail STUB_REST=dup
check "REST: a PR on two pages counts once (149 distinct open PRs)" \
  '[ "$RC" -eq 0 ] && grep -qF "lessons sweep: read 149 open dev-brain PRs" <<< "$OUT" && ! grep -qF "$INCOMPLETE_LINE" <<< "$SUM"' "$OUT"
run DEV_BRAIN_ROOT="$P" STUB_GH_PR=fail STUB_REST=shift
check "REST: a PR closed between page requests hides #101 from the first read: the list may be incomplete" \
  '[ "$RC" -eq 0 ] && grep -qF "$INCOMPLETE_LINE" <<< "$SUM" && grep -q "::warning::" <<< "$OUT"' "$OUT $SUM"
check "... and the second read, taken after the close, is the list: lesson PR #101 is recognised" \
  '! grep -qF "plan_sync/LESSONS.md:4" <<< "$SUM"' "$SUM"
run DEV_BRAIN_ROOT="$P" STUB_GH_PR=fail STUB_REST=many STUB_CURL_FAIL_FROM=3
check "REST: the second read fails on its page 1: the complete first read is swept, not lost (exit 0, #130 recognised)" \
  '[ "$RC" -eq 0 ] && ! grep -q "could not run" <<< "$SUM" && ! grep -qF "plan_sync/LESSONS.md:4" <<< "$SUM" && no_issue_write' "$OUT $SUM"
check "... and the list is marked incomplete: the second read failed" \
  'grep -qF "$INCOMPLETE_LINE" <<< "$SUM" && grep -qF "the second read of the open-PR list failed on page 1" <<< "$SUM"' "$SUM"
run DEV_BRAIN_ROOT="$P" STUB_GH_PR=fail STUB_REST=many STUB_CURL_FAIL_FROM=4
check "REST: the second read fails on page 2: the union is swept, #130 from the first read is recognised, no issue written" \
  '[ "$RC" -eq 0 ] && ! grep -qF "plan_sync/LESSONS.md:4" <<< "$SUM" && no_issue_write' "$OUT $SUM"
check "... and the list is marked incomplete: the second read failed on page 2" \
  'grep -qF "$INCOMPLETE_LINE" <<< "$SUM" && grep -qF "the second read of the open-PR list failed on page 2" <<< "$SUM"' "$SUM"
run DEV_BRAIN_ROOT="$P" STUB_GH_PR=fail STUB_REST=lost
check "REST: both reads complete but #130 is only in the first: it still counts as proposed" \
  '[ "$RC" -eq 0 ] && ! grep -qF "plan_sync/LESSONS.md:4" <<< "$SUM" && no_issue_write' "$OUT $SUM"
check "... and the list is marked incomplete: it changed between the two reads" \
  'grep -qF "$INCOMPLETE_LINE" <<< "$SUM" && grep -qF "the open-PR list changed between two reads" <<< "$SUM"' "$SUM"
check "... read at most twice: 4 requests for 2 pages" '[ "$(grep -c "^curl" <<< "$LOG")" -eq 4 ]' "$LOG"
run DEV_BRAIN_ROOT="$P" STUB_GH_PR=fail STUB_REST=hundred
check "REST: exactly 100 open PRs fill page 1, so the list is read twice (page 2 empty each time)" \
  '[ "$RC" -eq 0 ] && [ "$(grep -c "^curl page=1$" <<< "$LOG")" -eq 2 ] && [ "$(grep -c "^curl page=2$" <<< "$LOG")" -eq 2 ]' "$LOG"
check "... and the count printed is of pages that held a PR (1), not of requests" \
  'grep -qF "read 100 open dev-brain PRs (1 page(s) holding a PR, read twice, unauthenticated)" <<< "$OUT"' "$OUT"
run DEV_BRAIN_ROOT="$P" STUB_GH_PR=fail STUB_REST=full
check "REST: a list that never ends stops at 10 pages (1000 PRs)" \
  '[ "$RC" -eq 0 ] && [ "$(grep -c "^curl" <<< "$LOG")" -eq 10 ] && ! grep -q "^curl page=11$" <<< "$LOG"' "$LOG"
check "... and says the list may be incomplete, in the summary and in the issue" \
  'grep -qF "$INCOMPLETE_LINE" <<< "$SUM" && grep -qF "$INCOMPLETE_LINE" "$ST/last-body.md" && grep -q "::warning::" <<< "$OUT"' "$OUT"
run DEV_BRAIN_ROOT="$P" STUB_GH_PR=fail STUB_REST=full STUB_CURL=fail2
check "REST: page 2 fails: the sweep still runs on page 1 (exit 0) and says the list may be incomplete" \
  '[ "$RC" -eq 0 ] && grep -q "^curl page=2$" <<< "$LOG" && grep -qF "$INCOMPLETE_LINE" <<< "$SUM" && grep -qF "$INCOMPLETE_LINE" "$ST/last-body.md" && grep -q "^gh issue create" <<< "$LOG"' "$OUT $LOG"
run DEV_BRAIN_ROOT="$P" STUB_GH_PULLS=huge-gh
check "gh: a list that fills gh's limit says the list may be incomplete" \
  '[ "$RC" -eq 0 ] && grep -qF "$INCOMPLETE_LINE" <<< "$SUM" && grep -qF "$INCOMPLETE_LINE" "$ST/last-body.md"' "$OUT $SUM"

echo "## lessons missed: one issue, opened or updated"
printf '%s' "$NONE" > "$ST/issues.json"
run DEV_BRAIN_ROOT="$P"
check "no issue yet: label, then one issue with the exact title, the label and a body file" \
  '[ "$RC" -eq 0 ] && grep -q "^gh label create dev-brain-lessons .*--force" <<< "$LOG" && [ "$(grep -c "^gh issue create" <<< "$LOG")" -eq 1 ] && grep -qF -- "--title Lessons not yet in dev-brain --label dev-brain-lessons --body-file" <<< "$LOG"' "$OUT $LOG"
check "... the sweep issue is looked up by label AND author app/github-actions" 'grep -qF -- "gh issue list --state open --label dev-brain-lessons --author app/github-actions" <<< "$LOG"'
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
check "... and the clean report carries no 'may be incomplete' note (gh)" '! grep -qF "$INCOMPLETE_LINE" <<< "$SUM" && ! grep -qF "may be incomplete" <<< "$OUT"' "$OUT $SUM"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$CLEAN" STUB_GH_PR=fail STUB_REST=many
check "a clean report over two REST pages carries no 'may be incomplete' note" \
  '[ "$RC" -eq 0 ] && ! grep -qF "$INCOMPLETE_LINE" <<< "$SUM" && ! grep -qF "may be incomplete" <<< "$OUT"' "$OUT $SUM"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$CLEAN" STUB_GH_PR=fail
check "a clean report over one REST page carries no 'may be incomplete' note" \
  '[ "$RC" -eq 0 ] && ! grep -qF "$INCOMPLETE_LINE" <<< "$SUM" && ! grep -qF "may be incomplete" <<< "$OUT"' "$OUT $SUM"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES=plan_sync/NOPE.md
check "a missing project lessons file with no issue is a quiet exit 0 (a new app has none)" '[ "$RC" -eq 0 ] && grep -q "no project lessons file" <<< "$SUM" && no_issue_write && ! grep -q "::warning::" <<< "$OUT"' "$OUT"
printf '%s' "$MINE" > "$ST/issues.json"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES=plan_sync/LESSON.md
check "a typo in LESSONS_FILES with the issue open never closes it" '[ "$RC" -eq 0 ] && ! grep -q "^gh issue close" <<< "$LOG" && grep -q "::warning::" <<< "$OUT" && grep -q "is missing" <<< "$SUM"' "$OUT"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$EMPTY"
check "a file that parsed to no lesson line never closes the issue" '[ "$RC" -eq 0 ] && ! grep -q "^gh issue close" <<< "$LOG" && grep -q "no lesson lines" <<< "$SUM"' "$OUT"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$NOPIPE"
check "a row that lost its leading pipe never lets the issue close (verifier N6)" '[ "$RC" -eq 0 ] && ! grep -q "^gh issue close" <<< "$LOG" && grep -q "could not be read" <<< "$SUM"' "$OUT"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$INDENT"
check "an indented table never lets the issue close" '[ "$RC" -eq 0 ] && ! grep -q "^gh issue close" <<< "$LOG"' "$OUT"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$ALLSKIP"
check "a file whose lessons are all skip-marked is nothing to promote: the issue closes" '[ "$RC" -eq 0 ] && grep -q "^gh issue close 5" <<< "$LOG"' "$OUT $LOG"
run DEV_BRAIN_ROOT="$P" LESSONS_FILES="$CLEAN plan_sync/NOPE.md"
check "one configured file missing among several never closes the issue" '[ "$RC" -eq 0 ] && ! grep -q "^gh issue close" <<< "$LOG"' "$OUT"
printf '%s' "$NONE" > "$ST/issues.json"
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
  # sets_branch <yaml text>: 0 when the text sets DEV_BRAIN_BRANCH as a YAML key, bare or quoted.
  sets_branch() { grep -qE "^[[:space:]]*(-[[:space:]]+)?[\"']?DEV_BRAIN_BRANCH[\"']?[[:space:]]*:" <<< "$1"; }
  check "DEV_BRAIN_BRANCH is never set in the workflow (the fetch step's provenance check reads it and must stay on main; the sweep reads LESSONS_SWEEP_BRANCH, never this name)" \
    '! sets_branch "$W"'
  check "... the pin catches the key bare, double-quoted and single-quoted" \
    'sets_branch "          DEV_BRAIN_BRANCH: main" && sets_branch "          \"DEV_BRAIN_BRANCH\": main" && sets_branch "          '"'"'DEV_BRAIN_BRANCH'"'"': main" && ! sets_branch "          # set DEV_BRAIN_BRANCH: never"'
  check "the script compares with staging by default" 'grep -qxF "BRANCH=\${LESSONS_SWEEP_BRANCH:-staging}" "$SCRIPT" && ! grep -q "DEV_BRAIN_BRANCH:-" "$SCRIPT"'
fi

echo "SUMMARY $(basename "$0") pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
