#!/usr/bin/env bash
# Self-test for the Lesson auto-merge of .github/workflows/lesson-gate.yml (ADR 0009): the
# run: text of the gate job's last step ("Verdict for the auto-merge job") and of the
# auto-merge job's one step, taken from the workflow file (so the test runs what ships), run
# with plain bash (no -e: the text's own first line must turn the options on).
#   - The verdict step runs over a fake gate.out and scan directory in a throwaway git
#     repository; each case compares the outputs it writes. It must never fail.
#   - The merge step runs with a stub `gh` on PATH that serves the PR, the author's
#     permission, the staging ref, the merge answer and the merge commit, and logs every
#     call. Every condition the job checks has a case that must end with NO merge call (or,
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

# --- the verdict step ---------------------------------------------------------------------
VR="$TMP/vrepo"
mkdir -p "$VR"
( cd "$VR" && git init -q . && git -c user.email=t@example.invalid -c user.name=t commit -q --allow-empty -m staging \
  && git update-ref refs/remotes/origin/staging HEAD ) || { echo "FAIL  could not build the verdict test repository"; exit 1; }
VSTAGING=$(git -C "$VR" rev-parse HEAD)
LINE1='Lesson gate: PASS (rule LESSON-ONLY): 2 row(s) appended: P31, C9'
# vcase <name> <want rule> <gate.out text> <row file: yes|no> [head sha]
vcase() {
  rm -rf "$TMP/vrt"; mkdir -p "$TMP/vrt/gate/scan"
  printf '%s\n' "$3" > "$TMP/vrt/gate/gate.out"
  if [ "$4" = yes ]; then echo row > "$TMP/vrt/gate/scan/row-01.txt"; fi
  : > "$TMP/vout"
  local rc want_head want_staging got
  (cd "$VR" && env RUNNER_TEMP="$TMP/vrt" GITHUB_OUTPUT="$TMP/vout" HEAD_SHA="${5-$H}" bash "$TMP/verdict.sh") > "$TMP/vlog" 2>&1
  rc=$?
  if [ "$2" = LESSON-ONLY ]; then want_head=$H; want_staging=$VSTAGING; else want_head=""; want_staging=""; fi
  if [ "$2" = OTHER ] && [ -n "${6:-}" ]; then want_head=$H; want_staging=$VSTAGING; fi
  got=$(cat "$TMP/vout")
  if [ "$rc" -eq 0 ] && [ "$got" = "rule=$2
head=$want_head
staging=$want_staging" ]; then ok "verdict: $1"
  else ko "verdict: $1" "rc=$rc; outputs:
$got
log:
$(cat "$TMP/vlog")"; fi
}
ROWS="$LINE1
- P31  sha256 0000
    Lesson: a lesson
note: something"
vcase "the lesson-only pass with its rows: LESSON-ONLY, the head and the staging the judge read" LESSON-ONLY "$ROWS" yes
vcase "SYNC: OTHER (a sync is merged by a person)" OTHER "Lesson gate: PASS (rule SYNC)
The PR head is main's tip or one of its ancestors; nothing else is checked." no "$H" sha
vcase "RETRACT: OTHER (a retract is merged by a person)" OTHER "Lesson gate: PASS (rule RETRACT): 1 candidate row(s) removed: P31" no "$H" sha
vcase "the lesson-only line but no row file: OTHER" OTHER "$ROWS" no "$H" sha
vcase "a second line starting 'Lesson gate:': OTHER" OTHER "$ROWS
Lesson gate: PASS (rule LESSON-ONLY): 1 row(s) appended: P32" yes "$H" sha
vcase "the lesson-only line not first: OTHER" OTHER "something else
$LINE1" yes "$H" sha
vcase "the lesson-only line indented: OTHER" OTHER " $LINE1" yes "$H" sha
vcase "zero rows appended: OTHER" OTHER "Lesson gate: PASS (rule LESSON-ONLY): 0 row(s) appended: " yes "$H" sha
vcase "a refusal line: OTHER" OTHER "Lesson gate: REFUSED (rule TREE)" yes "$H" sha
vcase "an empty gate.out: OTHER" OTHER "" yes "$H" sha
vcase "a head sha that is not 40 hex: OTHER, no SHAs written" OTHER "$ROWS" yes "HEAD"
vcase "a head sha with a newline: OTHER, no SHAs written" OTHER "$ROWS" yes "$H
rule=LESSON-ONLY"

# --- the merge step -----------------------------------------------------------------------
mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
# The stub: every call is logged; `gh api` serves the file its MODE_<what> says:
# (unset) the file, fail (an error body, exit 1), silent-fail (exit 1), empty (exit 0).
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
    *) cat "$2"; exit 0 ;;
  esac
}
[ "$1" = api ] || { echo "unexpected gh call: $*" >&2; exit 1; }
case "$*" in
  "api -X PUT repos/o/r/pulls/7/merge "*) serve "${MODE_MERGE:-}" "$STUB/merge.json" ;;
  "api repos/o/r/pulls/7") serve "${MODE_PR:-}" "$STUB/pr.json" ;;
  "api repos/o/r/collaborators/"*"/permission") serve "${MODE_PERM:-}" "$STUB/permission.json" ;;
  "api repos/o/r/git/ref/heads/staging") serve "${MODE_STAGING:-}" "$STUB/staging.json" ;;
  "api repos/o/r/git/commits/"*) serve "${MODE_COMMIT:-}" "$STUB/commit.json" ;;
  *) echo "unexpected api call: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$TMP/bin/gh"

BR='lesson/acme-2026-12-10-pin-every-action-sha'
BRANCH=$BR
TITLE='docs(lessons): acme: 1 lesson (P31)'
# pr_json [jq edits]: the PR as GET pulls/7 returns it, then the edits.
pr_json() {
  jq -n --arg h "$H" --arg br "$BRANCH" --arg t "$TITLE" '{number: 7, state: "open", merged: false, draft: false, title: $t,
    user: {login: "alice"}, base: {ref: "staging", repo: {full_name: "o/r", id: 42}},
    head: {ref: $br, sha: $h, repo: {full_name: "o/r", id: 42}}}' | jq "${1:-.}" > "$TMP/pr.json"
}
perm() { jq -n --arg p "$1" '{permission: $p, role_name: $p}' > "$TMP/permission.json"; }
staging_ref() { jq -n --arg s "${1:-$S}" --arg ty "${2:-commit}" '{ref: "refs/heads/staging", object: {type: $ty, sha: $s}}' > "$TMP/staging.json"; }
merge_answer() { jq -n --arg m "${1:-$M}" --argjson ok "${2:-true}" '{sha: $m, merged: $ok, message: "Pull Request successfully merged"}' > "$TMP/merge.json"; }
commit_json() { jq -n --arg a "${1:-$S}" --arg b "${2:-$H}" '{sha: "x", parents: [{sha: $a}, {sha: $b}]}' > "$TMP/commit.json"; }
fresh() { BRANCH=$BR; pr_json; perm write; staging_ref; merge_answer; commit_json; unset MODE_PR MODE_PERM MODE_STAGING MODE_MERGE MODE_COMMIT; }
# The event and the gate's outputs, as the workflow's env: gives them; a case overrides some.
EV=(REPO=o/r REPO_ID=42 EVENT_NAME=pull_request_target PR_NUMBER=7 "PR_TITLE=$TITLE" BASE_REF=staging
    BASE_REPO=o/r "HEAD_REF=$BR" HEAD_REPO=o/r HEAD_REPO_ID=42 "HEAD_SHA=$H" RULE=LESSON-ONLY
    "JUDGED_HEAD=$H" "JUDGED_STAGING=$S" GH_TOKEN=stub-not-a-token)
# mcase <name> <want: merged | none | refused | stale | noop> [VAR=value ...]: run the merge
# step with the event plus the overrides. merged: rc 0 and exactly the pinned merge call;
# none: rc != 0 and no merge call at all; refused: rc != 0, the pinned merge call made and
# refused by GitHub; stale: rc != 0 after the pinned merge call (merged, but not on the
# judged staging: flagged red); noop: rc 0 and no merge call (already merged).
mcase() {
  local name=$1 want=$2 rc calls n good=1 call
  shift 2
  call="gh [api] [-X] [PUT] [repos/o/r/pulls/7/merge] [-f] [merge_method=merge] [-f] [sha=$H] [-f] [commit_title=Merge pull request #7 from o/$BRANCH] [-f] [commit_message=$TITLE]"
  : > "$TMP/log"; rm -rf "$TMP/rt"; mkdir -p "$TMP/rt"
  env PATH="$TMP/bin:$PATH" RUNNER_TEMP="$TMP/rt" STUB="$TMP" "${EV[@]}" "$@" bash "$TMP/merge.sh" > "$TMP/out" 2>&1
  rc=$?
  calls=$(cat "$TMP/log")
  n=$(grep -c -- '\[-X\] \[PUT\]' "$TMP/log")
  case $want in
    merged) if [ "$rc" -ne 0 ] || [ "$n" -ne 1 ] || ! grep -qxF -- "$call" "$TMP/log"; then good=0; fi ;;
    none) if [ "$rc" -eq 0 ] || [ "$n" -ne 0 ]; then good=0; fi ;;
    noop) if [ "$rc" -ne 0 ] || [ "$n" -ne 0 ]; then good=0; fi ;;
    refused|stale) if [ "$rc" -eq 0 ] || [ "$n" -ne 1 ] || ! grep -qxF -- "$call" "$TMP/log"; then good=0; fi ;;
  esac
  if [ "$want" = stale ] && ! grep -qF 'its parents are not the judged staging and head commits' "$TMP/out"; then good=0; fi
  if [ "$want" != merged ] && grep -qF 'Merged #7' "$TMP/out"; then good=0; fi
  if [ "$good" -eq 1 ]; then ok "merge: $name"
  else ko "merge: $name" "want $want; rc=$rc; calls:
$calls
output:
$(cat "$TMP/out")"; fi
}

# The good cases: exactly one merge call, merge method, bound to the judged head, judged title.
fresh; mcase "a lesson-only PR from a lesson branch here, by a writer: merged, bound to the judged head" merged
fresh; perm admin; mcase "the author is an admin: merged" merged
for sfx in 2 9; do
  fresh; BRANCH="$BR-$sfx"; pr_json; mcase "a -$sfx suffix branch (promote-lesson step 6), the PR on that branch: merged" merged "HEAD_REF=$BRANCH"
done
fresh; mcase "a whole-run re-run of the gate (fresh verdict on the same staging): merged" merged

# Invariant 2: each condition, failing closed with no merge call.
fresh; mcase "the event is pull_request, not pull_request_target: none" none EVENT_NAME=pull_request
for r in SYNC RETRACT OTHER "" lesson-only 'LESSON-ONLY '; do
  fresh; mcase "the gate's verdict is '$r': none" none "RULE=$r"
done
fresh; mcase "the gate judged another head: none" none "JUDGED_HEAD=$X"
fresh; mcase "the gate's head output is empty (the gate job wrote no SHAs): none" none "JUDGED_HEAD="
fresh; mcase "the gate's staging output is empty: none" none "JUDGED_STAGING="
fresh; mcase "the gate's staging output is not hex: none" none "JUDGED_STAGING=refs/heads/staging"
fresh; mcase "the head sha is not 40 hex: none" none "HEAD_SHA=HEAD" "JUDGED_HEAD=HEAD"
fresh; mcase "the PR number is not a number: none" none "PR_NUMBER=7;x"
fresh; mcase "the repository name is malformed: none" none "REPO=o/r/x"
fresh; mcase "the base is not staging (main): none" none BASE_REF=main
fresh; mcase "the base is another repository: none" none BASE_REPO=x/r
fresh; mcase "a fork (head repository another one): none" none HEAD_REPO=mallory/r
fresh; mcase "a fork named like this repository but another id: none" none HEAD_REPO_ID=99
fresh; mcase "a fork with no head repository (deleted): none" none HEAD_REPO= HEAD_REPO_ID=
for b in lesson-check/acme-2026-12-10-pin-every-action-sha lesson/Acme-2026-12-10-pin-sha lesson/acme-pin-every-sha \
         lesson/acme-2026-12-10 lessons/acme-2026-12-10-pin-sha feature/acme-2026-12-10-x 'lesson/acme-2026-12-10-pin sha' \
         'lesson/acme-2026-12-10-pin-sha;x' lesson/acme-2026-12-10-pin-sha-; do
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
fresh; perm read; mcase "the author has read access only (a PR from someone else's branch): none" none
fresh; perm triage; mcase "the author has triage access: none" none
fresh; perm none; mcase "the author has no access: none" none
fresh; staging_ref "$S" tag; mcase "staging's ref names a tag object: none" none

# Invariant 8: re-runs, a moved head, a moved staging, a closed PR.
fresh; staging_ref "$X"; mcase "staging moved after the gate judged (another lesson PR merged first; a re-run of this job alone): none" none
fresh; pr_json ".head.sha = \"$X\""; mcase "a force-push after the gate passed (the live head differs): none" none
fresh; MODE_MERGE=head-moved; export MODE_MERGE
mcase "a force-push between the live read and the merge: GitHub refuses (409), red" refused
fresh; MODE_MERGE=not-mergeable; export MODE_MERGE
mcase "closed or conflicted between the live read and the merge: GitHub refuses (405), red" refused
fresh; merge_answer "$M" false; mcase "the merge answer says merged false: red" refused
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
done
fresh; echo '[]' > "$TMP/pr.json"; mcase "the PR read is a list, not an object: none" none
fresh; echo '{}' > "$TMP/pr.json"; mcase "the PR read is an empty object: none" none
fresh; echo '{"message":"Not Found"}' > "$TMP/staging.json"; mcase "the staging read is an error object: none" none

echo "SUMMARY $(basename "$0") pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
