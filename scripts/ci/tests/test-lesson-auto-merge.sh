#!/usr/bin/env bash
# Self-test for the Lesson auto-merge of .github/workflows/lesson-gate.yml (ADR 0009): the
# run: text of the gate job's last step ("Verdict for the auto-merge job") and of the
# auto-merge job's one step, taken from the workflow file (so the test runs what ships), run
# with plain bash (no -e: the text's own first line must turn the options on).
#   - The verdict step runs over a fake gate.out and scan directory in a throwaway git
#     repository; each case compares the outputs it writes, or wants the step red when the
#     gate scanned rows but no verdict line is recognised.
#   - The merge step runs with a stub `gh` on PATH that serves the PR (a second read may
#     differ), the author's permission, the staging and main refs, the merge answer and the
#     merge commit, and logs every call. Every condition the job checks has a case that must end with NO merge call (or,
#     where only GitHub can refuse, with GitHub's refusal and a red job), and the good cases
#     must make exactly the one pinned merge call.
# The two blocks also pass shellcheck (when installed) and the synced lint-shell rules.
# No network, no token. Needs jq and git. Runs on bash 3.2 (macOS) and bash 5 (CI).
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
PLUGIN=$(cd "$HERE/../../.." && pwd -P)
# AUTO_MERGE_TEST_WF: another copy of the workflow (to see this test go red on a broken one).
WF=${AUTO_MERGE_TEST_WF:-"$PLUGIN/.github/workflows/lesson-gate.yml"}
TMP=$(mktemp -d "${TMPDIR:-/tmp}/auto-merge-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "PASS  $1"; }
ko() { FAIL=$((FAIL + 1)); echo "FAIL  $1"; [ -z "${2:-}" ] || printf '%s\n' "$2" | sed 's/^/      /'; }

# run_text <step name>: that step's `run: |` body, de-indented, up to the first less-indented line.
run_text() {
  awk -v n="      - name: $1" '$0 == n { s = 1; next }
    s && /^      - name:/ { exit }
    s && /^        run: \|$/ { r = 1; next }
    r { if ($0 !~ /^          / && $0 !~ /^[[:space:]]*$/) exit; sub(/^          /, ""); print }' "$WF"
}
run_text 'Verdict for the auto-merge job (fixed words only)' > "$TMP/verdict.sh"
run_text 'Merge the judged commit (merge commit, bound to the head SHA)' > "$TMP/merge.sh"
if [ ! -s "$TMP/verdict.sh" ] || [ ! -s "$TMP/merge.sh" ] || ! command -v jq >/dev/null 2>&1; then
  echo "FAIL  a step's run: text was not found in $WF, or jq is missing"
  echo "SUMMARY $(basename "$0") pass=0 fail=1"
  exit 1
fi

# --- the two blocks as shell files: shellcheck and the synced lint-shell rules ------------
if command -v shellcheck >/dev/null 2>&1; then
  for b in verdict merge; do
    if out=$(shellcheck -s bash "$TMP/$b.sh" 2>&1); then ok "shellcheck: the $b step's run: text is clean"
    else ko "shellcheck: the $b step's run: text" "$out"; fi
  done
else
  echo "NOTE  shellcheck not installed: the run: texts were not shellchecked here (CI's shellcheck job has it)"
fi
mkdir -p "$TMP/lint"
cp "$TMP/verdict.sh" "$TMP/lint/verdict.sh"; cp "$TMP/merge.sh" "$TMP/lint/merge.sh"
if out=$(cd "$TMP/lint" && git init -q . && git add verdict.sh merge.sh && bash "$PLUGIN/template/.github/scripts/lint-shell.sh" 2>&1); then
  ok "lint-shell: both run: texts have no finding"
else
  ko "lint-shell: the run: texts" "$out"
fi

S=$(printf 'a%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40)
H=$(printf 'b%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40)
X=$(printf 'c%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40)
M=$(printf 'd%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40)
MN=$(printf 'e%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40)

# --- the verdict step ---------------------------------------------------------------------
# (scripts/tests/test_lesson_gate.py also runs this step over lesson_gate.py's real output.)
VR="$TMP/vrepo"
mkdir -p "$VR"
( cd "$VR" && git init -q . && git -c user.email=t@example.invalid -c user.name=t commit -q --allow-empty -m staging \
  && git update-ref refs/remotes/origin/staging HEAD \
  && git -c user.email=t@example.invalid -c user.name=t commit -q --allow-empty -m main \
  && git update-ref refs/remotes/origin/main HEAD ) || { echo "FAIL  could not build the verdict test repository"; exit 1; }
VSTAGING=$(git -C "$VR" rev-parse refs/remotes/origin/staging)
VMAIN=$(git -C "$VR" rev-parse refs/remotes/origin/main)
LINE1='Lesson gate: PASS (rule LESSON-ONLY): 2 row(s) appended: P31, C9'
# vcase <name> <want: LESSON-ONLY | OTHER | RED> <gate.out text> <row file: yes|no> [head sha] [sha]
# LESSON-ONLY: rc 0, rule and the three SHAs written. OTHER: rc 0, rule OTHER, the SHAs written
# when the sixth argument is given, else empty. RED: the step fails (rc != 0).
vcase() {
  rm -rf "$TMP/vrt"; mkdir -p "$TMP/vrt/gate/scan"
  printf '%s\n' "$3" > "$TMP/vrt/gate/gate.out"
  if [ "$4" = yes ]; then echo row > "$TMP/vrt/gate/scan/row-01.txt"; fi
  : > "$TMP/vout"
  local rc wh ws wm got good=1
  (cd "$VR" && env RUNNER_TEMP="$TMP/vrt" GITHUB_OUTPUT="$TMP/vout" HEAD_SHA="${5-$H}" bash "$TMP/verdict.sh") > "$TMP/vlog" 2>&1
  rc=$?
  got=$(cat "$TMP/vout")
  if [ "$2" = RED ]; then
    if [ "$rc" -eq 0 ] || ! grep -qF '::error::' "$TMP/vlog"; then good=0; fi
  else
    wh=""; ws=""; wm=""
    if [ "$2" = LESSON-ONLY ] || [ -n "${6:-}" ]; then wh=$H; ws=$VSTAGING; wm=$VMAIN; fi
    if [ "$rc" -ne 0 ] || [ "$got" != "rule=$2
head=$wh
staging=$ws
main=$wm" ]; then good=0; fi
  fi
  if [ "$good" -eq 1 ]; then ok "verdict: $1"
  else ko "verdict: $1" "want $2; rc=$rc; outputs:
$got
log:
$(cat "$TMP/vlog")"; fi
}
ROWS="$LINE1
- P31  sha256 0000
    Lesson: a lesson
note: something"
vcase "the lesson-only pass with its rows: LESSON-ONLY, the head and the staging and main the judge read" LESSON-ONLY "$ROWS" yes
vcase "SYNC: OTHER (a sync is merged by a person)" OTHER "Lesson gate: PASS (rule SYNC)
The PR head is main's tip or one of its ancestors; nothing else is checked." no "$H" sha
vcase "RETRACT (no row files): OTHER (a retract is merged by a person)" OTHER "Lesson gate: PASS (rule RETRACT): 1 candidate row(s) removed: P31" no "$H" sha
vcase "the lesson-only line but no row file: OTHER" OTHER "$ROWS" no "$H" sha
vcase "rows scanned, but a second line starts 'Lesson gate:': red" RED "$ROWS
Lesson gate: PASS (rule LESSON-ONLY): 1 row(s) appended: P32" yes
vcase "rows scanned, but a stderr line came first (gate.out is stdout and stderr): red, never a silent skip" RED "Traceback (most recent call last):
$ROWS" yes
vcase "rows scanned, but the verdict line is indented: red" RED " $LINE1" yes
vcase "rows scanned, but the pass line was reworded: red" RED "Lesson gate: PASS (rule LESSON_ONLY): 2 rows appended: P31" yes
vcase "rows scanned, but zero rows appended: red" RED "Lesson gate: PASS (rule LESSON-ONLY): 0 row(s) appended: " yes
vcase "rows scanned, but an empty gate.out: red" RED "" yes
vcase "a refusal line and no rows: OTHER" OTHER "Lesson gate: REFUSED (rule TREE)" no "$H" sha
vcase "a head sha that is not 40 hex: OTHER, no SHAs written" OTHER "$ROWS" yes "HEAD"
vcase "a head sha with a newline: OTHER, no SHAs written" OTHER "$ROWS" yes "$H
rule=LESSON-ONLY"

# --- the merge step -----------------------------------------------------------------------
mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
# The stub: every call is logged; `gh api` serves the file its MODE_<what> says:
# (unset) the file, fail (an error body, exit 1), silent-fail (exit 1), empty (exit 0).
# The PR: read number PR2_FROM (default 2) and later serve pr2.json when it exists.
# The permission: only for a login that has its own permission-<login>.json.
printf 'gh' >> "$STUB/log"
for a in "$@"; do printf ' [%s]' "$a" >> "$STUB/log"; done
printf '\n' >> "$STUB/log"
serve() {
  case "$1" in
    fail) echo '{"message":"Server Error"}'; exit 1 ;;
    silent-fail) exit 1 ;;
    empty) exit 0 ;;
    not-mergeable) echo '{"message":"Pull Request is not mergeable"}'; echo 'gh: Pull Request is not mergeable (HTTP 405)' >&2; exit 1 ;;
    head-moved) echo '{"message":"Head branch was modified. Review and try the merge again."}'; echo 'gh: Head branch was modified (HTTP 409)' >&2; exit 1 ;;
    echo-title) echo '{"message":"TITLE-ECHO"}'; echo 'gh: TITLE-ECHO (HTTP 422)' >&2; exit 1 ;;
    *) cat "$2"; exit 0 ;;
  esac
}
[ "$1" = api ] || { echo "unexpected gh call: $*" >&2; exit 1; }
case "$*" in
  "api -X PUT repos/o/r/pulls/7/merge "*)
    serve "${MODE_MERGE:-}" "$STUB/merge.json" ;;
  "api repos/o/r/pulls/7")
    n=$(($(cat "$STUB/prcount" 2>/dev/null || echo 0) + 1)); echo "$n" > "$STUB/prcount"
    if [ "$n" -ge "${PR2_FROM:-2}" ] && [ -f "$STUB/pr2.json" ]; then serve "${MODE_PR:-}" "$STUB/pr2.json"; fi
    serve "${MODE_PR:-}" "$STUB/pr.json" ;;
  "api repos/o/r/collaborators/"*"/permission")
    l=${2#repos/o/r/collaborators/}; l=${l%/permission}
    [ -f "$STUB/permission-$l.json" ] || { echo '{"message":"Not Found"}'; exit 1; }
    serve "${MODE_PERM:-}" "$STUB/permission-$l.json" ;;
  "api repos/o/r/git/ref/heads/staging") serve "${MODE_STAGING:-}" "$STUB/staging.json" ;;
  "api repos/o/r/git/ref/heads/main") serve "${MODE_MAIN:-}" "$STUB/main.json" ;;
  "api repos/o/r/git/commits/"*) serve "${MODE_COMMIT:-}" "$STUB/commit.json" ;;
  *) echo "unexpected api call: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$TMP/bin/gh"

BR='lesson/acme-2026-12-10-pin-every-action-sha'
BRANCH=$BR
TITLE='docs(lessons): acme: 1 lesson (P31)'
# pr_json [jq edits] [file]: the PR as GET pulls/7 returns it, then the edits.
pr_json() {
  jq -n --arg h "$H" --arg br "$BRANCH" --arg t "$TITLE" '{number: 7, state: "open", merged: false, draft: false, title: $t,
    user: {login: "alice"}, base: {ref: "staging", repo: {full_name: "o/r", id: 42}},
    head: {ref: $br, sha: $h, repo: {full_name: "o/r", id: 42}}}' | jq "${1:-.}" > "$TMP/${2:-pr.json}"
}
# perm <permission> [login]: what GET collaborators/<login>/permission answers.
perm() { rm -f "$TMP"/permission-*.json; jq -n --arg p "$1" '{permission: $p, role_name: $p}' > "$TMP/permission-${2:-alice}.json"; }
ref_json() { jq -n --arg r "$1" --arg s "$2" --arg ty "${3:-commit}" '{ref: $r, object: {type: $ty, sha: $s}}'; }
staging_ref() { ref_json refs/heads/staging "${1:-$S}" "${2:-commit}" > "$TMP/staging.json"; }
main_ref() { ref_json refs/heads/main "${1:-$MN}" "${2:-commit}" > "$TMP/main.json"; }
merge_answer() { jq -n --arg m "${1:-$M}" --argjson ok "${2:-true}" '{sha: $m, merged: $ok, message: "Pull Request successfully merged"}' > "$TMP/merge.json"; }
commit_json() { jq -n --arg a "${1:-$S}" --arg b "${2:-$H}" '{sha: "x", parents: [{sha: $a}, {sha: $b}]}' > "$TMP/commit.json"; }
fresh() {
  BRANCH=$BR; rm -f "$TMP/pr2.json" "$TMP/prcount"; pr_json; perm write; staging_ref; main_ref; merge_answer; commit_json
  unset MODE_PR MODE_PERM MODE_STAGING MODE_MAIN MODE_MERGE MODE_COMMIT PR2_FROM
}
# The event and the gate's outputs, as the workflow's env: gives them; a case overrides some.
EV=(REPO=o/r REPO_ID=42 EVENT_NAME=pull_request_target PR_NUMBER=7 "PR_TITLE=$TITLE" BASE_REF=staging
    BASE_REPO=o/r "HEAD_REF=$BR" HEAD_REPO=o/r HEAD_REPO_ID=42 "HEAD_SHA=$H" RULE=LESSON-ONLY
    "JUDGED_HEAD=$H" "JUDGED_STAGING=$S" "JUDGED_MAIN=$MN" GH_TOKEN=stub-not-a-token)
# mcase <name> <want> [VAR=value ...]: run the merge step with the event plus the overrides.
#   merged: rc 0 and exactly the pinned merge call; none: rc != 0 and no merge call at all;
#   refused: rc != 0, the pinned merge call made and refused by GitHub; stale: rc != 0 after
#   the pinned merge call (merged, but not on the judged staging: flagged red); noop: rc 0 and
#   no merge call (already merged); late-noop: rc 0 after a refused merge call (merged
#   meanwhile at the judged head).
mcase() {
  local name=$1 want=$2 rc calls n good=1 call
  shift 2
  call="gh [api] [-X] [PUT] [repos/o/r/pulls/7/merge] [-f] [merge_method=merge] [-f] [sha=$H] [-f] [commit_title=Merge pull request #7 from o/$BRANCH] [-f] [commit_message=$TITLE]"
  : > "$TMP/log"; rm -f "$TMP/prcount"; rm -rf "$TMP/rt"; mkdir -p "$TMP/rt"
  env PATH="$TMP/bin:$PATH" RUNNER_TEMP="$TMP/rt" STUB="$TMP" "${EV[@]}" "$@" bash "$TMP/merge.sh" > "$TMP/out" 2>&1
  rc=$?
  calls=$(cat "$TMP/log")
  n=$(grep -c -- '\[-X\] \[PUT\]' "$TMP/log")
  case $want in
    merged) if [ "$rc" -ne 0 ] || [ "$n" -ne 1 ] || ! grep -qxF -- "$call" "$TMP/log"; then good=0; fi ;;
    none) if [ "$rc" -eq 0 ] || [ "$n" -ne 0 ]; then good=0; fi ;;
    noop) if [ "$rc" -ne 0 ] || [ "$n" -ne 0 ]; then good=0; fi ;;
    late-noop) if [ "$rc" -ne 0 ] || [ "$n" -ne 1 ]; then good=0; fi ;;
    refused|stale) if [ "$rc" -eq 0 ] || [ "$n" -ne 1 ] || ! grep -qxF -- "$call" "$TMP/log"; then good=0; fi ;;
  esac
  if [ "$want" = stale ] && ! grep -qF 'its parents are not the judged staging and head commits' "$TMP/out"; then good=0; fi
  if [ "$want" != merged ] && grep -qF 'Merged #7' "$TMP/out"; then good=0; fi
  if [ -n "${WANT_OUT:-}" ] && ! grep -qF -- "$WANT_OUT" "$TMP/out"; then good=0; fi
  if [ -n "${NOT_OUT:-}" ] && grep -qF -- "$NOT_OUT" "$TMP/out"; then good=0; fi
  if [ "$good" -eq 1 ]; then ok "merge: $name"
  else ko "merge: $name" "want $want; rc=$rc; calls:
$calls
output:
$(cat "$TMP/out")"; fi
  WANT_OUT=""; NOT_OUT=""
}
WANT_OUT=""; NOT_OUT=""

# The good cases: exactly one merge call, merge method, bound to the judged head, judged title.
fresh; mcase "a lesson-only PR from a lesson branch here, by a writer: merged, bound to the judged head" merged
fresh; perm admin; mcase "the author is an admin: merged" merged
for sfx in 2 9; do
  fresh; BRANCH="$BR-$sfx"; pr_json; mcase "a -$sfx suffix branch (promote-lesson step 6), the PR on that branch: merged" merged "HEAD_REF=$BRANCH"
done

# Invariant 2: each condition, failing closed with no merge call.
fresh; mcase "the event is pull_request, not pull_request_target: none" none EVENT_NAME=pull_request
for r in SYNC RETRACT OTHER "" lesson-only 'LESSON-ONLY '; do
  fresh; mcase "the gate's verdict is '$r': none" none "RULE=$r"
done
fresh; mcase "the gate judged another head: none" none "JUDGED_HEAD=$X"
fresh; mcase "the gate's head output is empty (the gate job wrote no SHAs): none" none "JUDGED_HEAD="
fresh; mcase "the gate's staging output is empty: none" none "JUDGED_STAGING="
fresh; mcase "the gate's staging output is not hex: none" none "JUDGED_STAGING=refs/heads/staging"
fresh; mcase "the gate's main output is empty: none" none "JUDGED_MAIN="
fresh; mcase "the gate's main output is not hex: none" none "JUDGED_MAIN=refs/heads/main"
fresh; mcase "the head sha is not 40 hex: none" none "HEAD_SHA=HEAD" "JUDGED_HEAD=HEAD"
fresh; mcase "the PR number is not a number: none" none "PR_NUMBER=7;x"
fresh; mcase "the repository name is malformed: none" none "REPO=o/r/x"
fresh; mcase "the repository id is not a number: none" none "REPO_ID=42x" "HEAD_REPO_ID=42x"
fresh; mcase "the base is not staging (main): none" none BASE_REF=main
fresh; mcase "the base is another repository: none" none BASE_REPO=x/r
fresh; mcase "a fork (head repository another one): none" none HEAD_REPO=mallory/r
fresh; mcase "a fork named like this repository but another id: none" none HEAD_REPO_ID=99
fresh; mcase "a fork with no head repository (deleted): none" none HEAD_REPO= HEAD_REPO_ID=
for b in lesson-check/acme-2026-12-10-pin-every-action-sha lesson/Acme-2026-12-10-pin-sha lesson/acme-pin-every-sha \
         lesson/acme-2026-12-10 lessons/acme-2026-12-10-pin-sha feature/acme-2026-12-10-x 'lesson/acme-2026-12-10-pin sha' \
         'lesson/acme-2026-12-10-pin-sha;x' lesson/acme-2026-12-10-pin-sha- lesson/my-app-2-2026-12-10-a--b; do
  fresh; pr_json ".head.ref = \"$b\""; mcase "the head branch '$b' is not a lesson branch: none" none "HEAD_REF=$b"
done
LONG="lesson/acme-2026-12-10-$(printf 'abcdefghij%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19)"
fresh; pr_json ".head.ref = \"$LONG\""; mcase "a lesson branch name over 200 characters: none" none "HEAD_REF=$LONG"
fresh; pr_json '.state = "closed"'; mcase "the PR was closed (between the jobs): none" none
fresh; pr_json '.draft = true'; mcase "the PR is a draft: none" none
fresh; pr_json '.base.ref = "main"'; mcase "the PR was retargeted onto main since: none" none
fresh; pr_json '.base.repo.full_name = "x/r"'; mcase "the live base repository differs: none" none
fresh; pr_json '.head.repo = null'; mcase "the live PR has no head repository: none" none
fresh; pr_json '.head.repo.full_name = "mallory/r"'; mcase "the live head repository is a fork: none" none
fresh; pr_json '.head.repo.id = 99'; mcase "the live head repository id differs: none" none
fresh; pr_json '.head.ref = "lesson/other-2026-12-10-x-y-z"'; mcase "the live head branch differs from the event's: none" none
fresh; pr_json ".title = \"$TITLE (edited)\""; mcase "the title was edited after the gate judged it: none" none
fresh; pr_json '.user.login = "github-actions[bot]"'; mcase "the author is a bot login: none" none
fresh; pr_json '.user = null'; perm write null; mcase "the PR has no user (null never becomes the login 'null'): none" none
fresh; pr_json '.user.login = "bob"'; perm write alice; mcase "the permission read names the PR's author (bob, who has none here), not another login: none" none
fresh; perm read; mcase "the author has read access only (a PR from someone else's branch): none" none
fresh; perm triage; mcase "the author has triage access: none" none
fresh; perm none; mcase "the author has no access: none" none
fresh; staging_ref "$S" tag; mcase "staging's ref names a tag object: none" none

# Invariant 8: re-runs, a moved head, a moved staging or main, a closed or retargeted PR.
fresh; staging_ref "$X"; mcase "staging moved after the gate judged (another lesson PR merged first; a re-run of this job alone): none" none
fresh; main_ref "$X"; mcase "main moved after the gate judged (a re-run of this job alone after a release): none" none
fresh; main_ref "$MN" tag; mcase "main's ref names a tag object: none" none
fresh; pr_json ".head.sha = \"$X\""; mcase "a force-push after the gate passed (the live head differs): none" none
fresh; pr_json '.base.ref = "main"' pr2.json; mcase "retargeted onto main between the first read and the merge (the second read): none" none
fresh; pr_json '.state = "closed"' pr2.json; mcase "closed between the first read and the merge: none" none
fresh; pr_json ".head.sha = \"$X\"" pr2.json; mcase "pushed between the first read and the merge: none" none
fresh; MODE_MERGE=head-moved; export MODE_MERGE; WANT_OUT='HTTP 409'
mcase "a force-push between the last read and the merge: GitHub refuses (409), red, the code named" refused
fresh; MODE_MERGE=not-mergeable; export MODE_MERGE; WANT_OUT='HTTP 405'
mcase "closed or conflicted between the last read and the merge: GitHub refuses (405), red, the code named" refused
fresh; MODE_MERGE=echo-title; export MODE_MERGE; WANT_OUT='HTTP 422'; NOT_OUT='TITLE-ECHO'
mcase "a refusal whose answer carries other text: only the HTTP code is printed" refused
fresh; MODE_MERGE=not-mergeable; PR2_FROM=3; export MODE_MERGE PR2_FROM; pr_json '.state = "closed" | .merged = true' pr2.json
mcase "GitHub refuses because another run merged the judged head meanwhile: nothing to do" late-noop
fresh; MODE_MERGE=not-mergeable; PR2_FROM=3; export MODE_MERGE PR2_FROM; pr_json ".state = \"closed\" | .merged = true | .head.sha = \"$X\"" pr2.json
mcase "GitHub refuses and the PR was merged at another head: red" refused
fresh; merge_answer "$M" false; mcase "the merge answer says merged false: red" refused
fresh; merge_answer "HEAD"; mcase "the merge answer's sha is not 40 hex: red" refused
fresh; commit_json "$X" "$H"; mcase "staging moved between the check and the merge (a race): merged, flagged red" stale
fresh; commit_json "$S" "$X"; mcase "the merge commit's second parent is not the judged head: flagged red" stale
fresh; MODE_COMMIT=fail; export MODE_COMMIT; mcase "the merge commit cannot be read back: red" refused
fresh; pr_json '.state = "closed" | .merged = true'; mcase "already merged at the judged head (an earlier run of the same head): nothing to do" noop
fresh; pr_json ".state = \"closed\" | .merged = true | .head.sha = \"$X\""; mcase "merged, but at another head: none" none

# API errors and answers that are not what was asked: no merge.
for mode in fail silent-fail empty; do
  fresh; MODE_PR=$mode; export MODE_PR; mcase "the PR read answers '$mode': none" none
  fresh; MODE_PERM=$mode; export MODE_PERM; mcase "the permission read answers '$mode': none" none
  fresh; MODE_STAGING=$mode; export MODE_STAGING; mcase "the staging read answers '$mode': none" none
  fresh; MODE_MAIN=$mode; export MODE_MAIN; mcase "the main read answers '$mode': none" none
done
fresh; echo '[]' > "$TMP/pr.json"; mcase "the PR read is a list, not an object: none" none
fresh; echo '{}' > "$TMP/pr.json"; mcase "the PR read is an empty object: none" none
fresh; echo '{"message":"Not Found"}' > "$TMP/staging.json"; mcase "the staging read is an error object: none" none

echo "SUMMARY $(basename "$0") pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
