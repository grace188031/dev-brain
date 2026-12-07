#!/usr/bin/env bash
# .github/scripts/tests/test-bootstrap.sh: self-test of .github/scripts/bootstrap.sh
# against a stub gh (.github/scripts/tests/stub-gh/gh) that answers like the real
# one: an HTTP error exits 1 and prints its JSON body on stdout. No network, no
# token. Shipped by the dev-brain plugin and synced byte-identical.
#
# Consumer-independent: it builds a throwaway git repository with its own
# fixture .claude/guard.conf and plan_sync/board.config.json and runs the
# script from inside it, so it passes in any consumer whatever that
# consumer's own values are. The stub is copied to a temp dir and made
# executable there, so the checkout's file mode does not matter.
# Needs bash 3.2+, git, jq, python3. Exit 0 = every case passed.
# BOOTSTRAP_SCRIPT=<path> tests another copy (for example an older one, to see
# a case go red).
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
SCRIPT=${BOOTSTRAP_SCRIPT:-$HERE/../bootstrap.sh}
case $SCRIPT in /*) ;; *) SCRIPT="$PWD/$SCRIPT" ;; esac
unset STUB_FAIL STUB_FAIL_WRITE STUB_FAIL_LABEL_LIST STUB_BIG_404 STUB_SHA_SUFFIX STUB_REPO_VIEW STUB_LEGACY_CONTEXTS STUB_EMPTY_PROTECTION
WORK=$(mktemp -d "${TMPDIR:-/tmp}/test-bootstrap.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
STATE="$WORK/state.json"
BIN="$WORK/bin"
mkdir -p "$BIN"
{ cp "$HERE/stub-gh/gh" "$BIN/gh" && chmod +x "$BIN/gh"; } || { echo "test-bootstrap: cannot install the stub gh" >&2; exit 1; }
# Never let a real gh answer: the stub must be the one on PATH.
[ "$(PATH="$BIN:$PATH" command -v gh)" = "$BIN/gh" ] || { echo "test-bootstrap: the stub gh is not first on PATH" >&2; exit 1; }
SHA=0123456789abcdef0123456789abcdef01234567
PASS=0; FAILS=0

# The fixture consumer: its own guard.conf and board config, never the host repo's.
REPO_DIR="$WORK/consumer"
mkdir -p "$REPO_DIR/.claude" "$REPO_DIR/plan_sync"
git init -q "$REPO_DIR" || { echo "test-bootstrap: git init failed" >&2; exit 1; }
conf() {  # conf [extra guard.conf lines...]: the fixture guard.conf, extra lines last (last value wins)
  {
    echo "GUARD_DEFAULT_BRANCH=main"
    echo "GUARD_INTEGRATION_BRANCH=staging"
    echo "GUARD_REVIEW_LABEL=security-reviewed"
    echo "GUARD_EXPECTED_ROW='App CI|Quality Gate (app)'"
    echo "GUARD_EXPECTED_ROW='App CI|Security Gates'"
    echo "GUARD_EXPECTED_ROW='Locked Core|Locked Core Check'"
    echo "GUARD_EXPECTED_ROW='Secrets Scan|Secrets Scan'"
    for l in "$@"; do printf '%s\n' "$l"; done
  } > "$REPO_DIR/.claude/guard.conf"
}
conf
printf '{"releaseTagPatterns": ["frontend-v*", "backend-v*"]}\n' > "$REPO_DIR/plan_sync/board.config.json"

reset() {  # reset [extra jq filter applied to the initial state]
  jq -n --arg sha "$SHA" '{repo: {default_branch: "staging", allow_auto_merge: false, delete_branch_on_merge: false},
    branches: {main: $sha}, protection: {}, labels: ["bug", "docs"], rulesets: []}' | jq "${1:-.}" > "$STATE"
  : > "$STATE.log"
}
run() {  # run [bootstrap args...]: sets OUT and RC
  OUT=$(cd "$REPO_DIR" && STUB_STATE="$STATE" PATH="$BIN:$PATH" bash "$SCRIPT" --repo o/app "$@" 2>&1)
  RC=$?
}
run_raw() {  # run_raw [bootstrap args...]: like run, without the default --repo
  OUT=$(cd "$REPO_DIR" && STUB_STATE="$STATE" PATH="$BIN:$PATH" bash "$SCRIPT" "$@" 2>&1)
  RC=$?
}
check() {  # check <name> <expected> <got>
  if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); printf 'PASS  %s\n' "$1"
  else FAILS=$((FAILS + 1)); printf 'FAIL  %s: expected [%s] got [%s]\n' "$1" "$2" "$3"; fi
}
writes() { grep -cE -- '-X (PATCH|POST|PUT)|label create' "$STATE.log" || true; }
calls() { grep -c . "$STATE.log" || true; }
has() { grep -qF -- "$1" <<< "$OUT" && echo yes || echo no; }
logs() { grep -qF -- "$1" "$STATE.log" && echo yes || echo no; }

# 0. The stub answers an HTTP error like the real gh: exit 1, the JSON body on
#    STDOUT, the `(HTTP nnn)` line on stderr. bootstrap.sh's gh_read exists for
#    exactly this; a stub that exits 1 silently would hide the bug class.
reset
S_OUT=$(STUB_STATE="$STATE" "$BIN/gh" api repos/o/app/branches/nope --jq .commit.sha 2>"$WORK/stub.err"); S_RC=$?
check "stub: a 404 exits 1" 1 "$S_RC"
check "stub: a 404 prints the JSON body on stdout" yes "$(grep -qF '"status": "404"' <<< "$S_OUT" && echo yes || echo no)"
check "stub: a 404 prints gh's (HTTP 404) line on stderr" yes "$(grep -qF '(HTTP 404)' "$WORK/stub.err" && echo yes || echo no)"

# 1. A fresh repository: check differs, apply creates everything, re-apply is idempotent.
reset
run --check;  check "fresh: --check exits 1" 1 "$RC"
check "fresh: --check writes nothing" 0 "$(writes)"
run;          check "apply exits 0" 0 "$RC"
check "apply creates staging from main" yes "$(has 'creating staging at main')"
check "apply reads back all as expected" yes "$(has 'all read-backs as expected')"
check "apply passes the label after --" yes "$(logs '-- security-reviewed')"
run;          check "re-apply exits 0" 0 "$RC"
check "re-apply leaves staging as it is" yes "$(has 'staging exists; left as it is')"
check "re-apply creates staging once" 1 "$(grep -c 'git/refs' "$STATE.log")"
check "re-apply creates the ruleset once" 1 "$(grep -c -- '-X POST repos/o/app/rulesets' "$STATE.log")"
run --check;  check "--check after apply exits 0" 0 "$RC"

# 2. Tampered state: each difference is named and --check exits 1.
jq '.rulesets[0].bypass_actors = [{"actor_id": 5}] | .protection.staging.allow_force_pushes.enabled = true
    | .protection.main.required_status_checks.checks |= .[1:]' "$STATE" > "$STATE.t" && mv "$STATE.t" "$STATE"
run --check;  check "tampered: --check exits 1" 1 "$RC"
check "tampered: three differences" 3 "$(grep -c '^  FAIL' <<< "$OUT")"

# 3. A 404 body on stdout is "absent", never a SHA (app-template PR #1).
reset
run;          check "404 on staging means create it" yes "$(has 'creating staging at main')"
# ... also when the body is large: matched from a variable, never through a
# pipe into grep -q (an early match would kill the writer under pipefail).
reset
STUB_BIG_404=1 run
check "a large 404 body on staging still means create it" yes "$(has 'creating staging at main')"
check "a large 404 body: apply exits 0" 0 "$RC"

# 4. Any other gh failure stops the script before a write, with gh's error shown.
reset
STUB_FAIL=branches/main run
check "5xx on the default branch exits 2" 2 "$RC"
check "5xx: no write happened" 0 "$(writes)"
check "5xx: the error is shown" yes "$(has 'Server Error')"
reset
STUB_FAIL=rulesets run --check
check "5xx on the ruleset listing exits 2" 2 "$RC"
check "5xx on the ruleset listing is not reported as missing" no "$(has 'tag ruleset "release tags": missing')"

# 5. An answer that is not exactly one 40-hex SHA stops the script.
reset
STUB_SHA_SUFFIX=warning run
check "a SHA plus another line exits 2" 2 "$RC"
check "a SHA plus another line: no write happened" 0 "$(writes)"

# 6. An org ruleset of the same name is not this repository's ruleset.
RS_ACTIVE='enforcement: "active", bypass_actors: [], conditions: {ref_name: {include: ["refs/tags/backend-v*", "refs/tags/frontend-v*"], exclude: []}},
  rules: [{type: "update"}, {type: "deletion"}, {type: "non_fast_forward"}]'
reset ".rulesets = [{id: 77, name: \"release tags\", target: \"tag\", source_type: \"Organization\", $RS_ACTIVE}]"
run --check;  check "org ruleset only: --check reports the repo ruleset missing" yes "$(has 'tag ruleset "release tags": missing')"
run;          check "org ruleset only: apply creates the repo ruleset" yes "$(has 'creating tag ruleset')"
check "org ruleset only: apply never PUTs the org ruleset" 0 "$(grep -c 'rulesets/77' "$STATE.log")"

# 7. The label is found in a long list (read whole, not through grep -q on a pipe).
reset '.labels = ([range(0; 400) | "label-\(.)"] + ["security-reviewed"] + [range(400; 800) | "label-\(.)"])'
run;          check "label in a long list is found" yes "$(has 'label security-reviewed exists')"

# 8. A failed label listing stops the script (exit 2), never reads as "missing".
reset
STUB_FAIL_LABEL_LIST=1 run --check
check "failed label listing: --check exits 2" 2 "$RC"
check "failed label listing: not reported as missing" no "$(has 'label security-reviewed: missing')"
reset
STUB_FAIL_LABEL_LIST=1 run
check "failed label listing: apply exits 2" 2 "$RC"
check "failed label listing: apply creates no label" 0 "$(grep -c 'label create' "$STATE.log")"

# 9. Every failed write exits 2 (exit 1 means "a read-back differs") and stops
#    before the next step.
reset
STUB_FAIL_WRITE='PATCH repos/o/app' run
check "failed PATCH repo exits 2" 2 "$RC"
check "failed PATCH repo: nothing after it" 1 "$(writes)"
reset
STUB_FAIL_WRITE='POST repos/o/app/git/refs' run
check "failed POST ref exits 2" 2 "$RC"
check "failed POST ref: no protection written" 0 "$(grep -c -- '-X PUT .*/protection' "$STATE.log")"
reset
STUB_FAIL_WRITE='PUT repos/o/app/branches/main/protection' run
check "failed PUT protection exits 2" 2 "$RC"
check "failed PUT protection: staging not protected after it" 0 "$(grep -c -- '-X PUT repos/o/app/branches/staging/protection' "$STATE.log")"
reset
STUB_FAIL_WRITE='label create' run
check "failed label create exits 2" 2 "$RC"
check "failed label create: no ruleset written" 0 "$(grep -cE -- '-X (POST|PUT) repos/o/app/rulesets' "$STATE.log")"
reset
STUB_FAIL_WRITE='POST repos/o/app/rulesets' run
check "failed ruleset POST exits 2" 2 "$RC"
check "failed ruleset POST: the failure is named" yes "$(has 'creating the tag ruleset failed')"
reset ".rulesets = [{id: 12, name: \"release tags\", target: \"tag\", source_type: \"Repository\", $RS_ACTIVE}]"
STUB_FAIL_WRITE='PUT repos/o/app/rulesets/12' run
check "failed ruleset PUT exits 2" 2 "$RC"
check "failed ruleset PUT: the failure is named" yes "$(has 'updating ruleset 12 failed')"

# 10. Two repository tag rulesets named "release tags": apply stops before any
#     write naming both ids; --check reports a FAIL line and exits 1.
reset ".rulesets = [{id: 12, name: \"release tags\", target: \"tag\", source_type: \"Repository\", $RS_ACTIVE},
                   {id: 13, name: \"release tags\", target: \"tag\", source_type: \"Repository\", $RS_ACTIVE}]"
run
check "two release-tags rulesets: apply exits 2" 2 "$RC"
check "two release-tags rulesets: apply writes nothing" 0 "$(writes)"
check "two release-tags rulesets: apply names both ids" yes "$(has 'ids 12, 13')"
run --check
check "two release-tags rulesets: --check exits 1" 1 "$RC"
check "two release-tags rulesets: --check FAIL line names both ids" 1 "$(grep -c '^  FAIL  tag ruleset "release tags": 2 repository rulesets.*ids 12, 13' <<< "$OUT")"

# 11. Branch names and the label from guard.conf are validated before any gh
#     call: nothing that can split, glob or parse as a flag reaches gh.
bad_conf() {  # bad_conf <name> <guard.conf line>
  conf "$2"; reset; run
  check "bad value $1: exits 2" 2 "$RC"
  check "bad value $1: no gh call" 0 "$(calls)"
}
bad_conf "integration branch with a space"   "GUARD_INTEGRATION_BRANCH='stag ing'"
bad_conf "integration branch with a glob"    "GUARD_INTEGRATION_BRANCH='st*'"
bad_conf "integration branch with a leading -" "GUARD_INTEGRATION_BRANCH=-staging"
bad_conf "integration branch with .."        "GUARD_INTEGRATION_BRANCH=a..b"
bad_conf "default branch with a ?"           "GUARD_DEFAULT_BRANCH='ma?n'"
bad_conf "label with a leading -"            "GUARD_REVIEW_LABEL=--help"
bad_conf "label with a space"                "GUARD_REVIEW_LABEL='security reviewed'"
bad_conf "label with a control character"    "GUARD_REVIEW_LABEL=$(printf 'sec\001rev')"
conf "GUARD_INTEGRATION_BRANCH=release-next_1.2"; reset; run
check "a branch name with - . _ digits is accepted" 0 "$RC"
conf

# 12. Existing protection STRICTER than the baseline is never lowered silently:
#     apply stops (exit 2, no write) naming each stricter setting, unless
#     --force-protection; --check reports it as info, not FAIL.
STRICT='.protection.main = {required_status_checks: {strict: true, checks: [
    {context: "Quality Gate (app)", app_id: 15368}, {context: "Security Gates", app_id: 15368},
    {context: "Locked Core Check", app_id: 15368}, {context: "Secrets Scan", app_id: 15368},
    {context: "Extra Check", app_id: 15368}]},
  enforce_admins: {enabled: true}, allow_force_pushes: {enabled: false}, allow_deletions: {enabled: false},
  required_pull_request_reviews: {required_approving_review_count: 2, require_code_owner_reviews: true,
    dismiss_stale_reviews: true, require_last_push_approval: true},
  restrictions: {users: [{login: "u"}], teams: [], apps: []},
  required_signatures: {enabled: true}, required_linear_history: {enabled: true},
  required_conversation_resolution: {enabled: true}}'
reset "$STRICT"
run
check "stricter protection: apply exits 2" 2 "$RC"
check "stricter protection: apply writes nothing" 0 "$(writes)"
for s in 'required approving reviews: 2' 'code-owner reviews required' 'stale reviews dismissed' \
         'approval of the last push required' 'push restricted' 'required checks not in guard.conf: Extra Check' \
         'signed commits required' 'linear history required' 'conversation resolution required' '--force-protection'; do
  check "stricter protection: apply names '$s'" yes "$(has "$s")"
done
check "stricter protection: main still has 2 approvals" 2 "$(jq '.protection.main.required_pull_request_reviews.required_approving_review_count' "$STATE")"
reset "$STRICT"; run --check
check "stricter protection: --check is not a FAIL for the stricter settings" 0 "$(grep -c '^  FAIL  main' <<< "$OUT")"
check "stricter protection: --check names them as info" 1 "$(grep -c '^  info  main stricter than the baseline: required approving reviews: 2' <<< "$OUT")"
reset "$STRICT"; run --force-protection
check "stricter protection with --force-protection: apply exits 0" 0 "$RC"
check "... the baseline replaces it (0 approvals)" 0 "$(jq '.protection.main.required_pull_request_reviews.required_approving_review_count' "$STATE")"
check "... and the extra check is gone" 4 "$(jq '.protection.main.required_status_checks.checks | length' "$STATE")"
check "... and the replacement is announced" yes "$(has 'replacing stricter protection on main')"
# An equal state (a second apply) and an unprotected one behave as before.
run;          check "equal protection: re-apply exits 0" 0 "$RC"
check "equal protection: no stricter note" no "$(has 'stricter')"
reset
run;          check "unprotected: apply exits 0" 0 "$RC"
STRICT_STAGING='.branches.staging = "'"$SHA"'" | .protection.staging = {required_status_checks: null, enforce_admins: {enabled: false},
  allow_force_pushes: {enabled: true}, allow_deletions: {enabled: true}, required_linear_history: {enabled: true}}'
reset "$STRICT_STAGING"
run
check "a looser state with one stricter setting (staging linear history): apply exits 2" 2 "$RC"
check "... and names it on staging" yes "$(has 'staging: linear history required')"

# 13. --repo must be exactly OWNER/NAME.
for r in a/b/c ../../orgs/x 'o/..' '-o/app' 'o/' '/app' 'o/app x'; do
  reset; run_raw --repo "$r"
  check "--repo '$r' is refused (exit 2)" 2 "$RC"
  check "--repo '$r': no gh call" 0 "$(calls)"
done
reset; run_raw --repo o.k/a_pp-1.x
check "--repo o.k/a_pp-1.x is accepted (reaches the read-back)" yes "$(has 'bootstrap: repository o.k/a_pp-1.x')"

# 14. Without --repo: the resolved repository is printed; apply requires it to
#     equal the origin remote (gh repo view resolves a fork's parent).
git -C "$REPO_DIR" remote add origin https://github.com/o/app.git
reset; STUB_REPO_VIEW=parent/app run_raw
check "no --repo, gh resolves another repo than origin: apply exits 2" 2 "$RC"
check "... no write" 0 "$(writes)"
check "... and says to pass --repo" yes "$(has 'pass --repo')"
reset; STUB_REPO_VIEW=parent/app run_raw --check
check "no --repo, --check prints the resolved repository" yes "$(has 'bootstrap: repository parent/app')"
reset; STUB_REPO_VIEW=O/App run_raw
check "no --repo, gh resolves origin's repo (case-insensitive): apply exits 0" 0 "$RC"
git -C "$REPO_DIR" remote set-url origin git@github.com:o/app.git
reset; STUB_REPO_VIEW=o/app run_raw
check "no --repo, an ssh origin is matched too" 0 "$RC"
git -C "$REPO_DIR" remote remove origin
reset; STUB_REPO_VIEW=o/app run_raw
check "no --repo and no origin remote: apply exits 2" 2 "$RC"

# 15. A malformed board config exits 2 (documented), never jq's 5, before any gh call.
printf '{"releaseTagPatterns": [\n' > "$REPO_DIR/plan_sync/board.config.json"
reset; run
check "malformed board.config.json exits 2" 2 "$RC"
check "malformed board.config.json: no gh call" 0 "$(calls)"
printf '{"releaseTagPatterns": ["frontend-v*", "backend-v*"]}\n' > "$REPO_DIR/plan_sync/board.config.json"

# 16. guard.conf is parsed as the hooks parse it (guard_conf_all): blanks
#     around `=`, a leading blank, a trailing comment after a quoted value.
{
  echo "GUARD_DEFAULT_BRANCH=main"
  echo "  GUARD_INTEGRATION_BRANCH = staging"
  echo "GUARD_EXPECTED_ROW='App CI|Quality Gate (app)'  # the gate"
  echo "GUARD_EXPECTED_ROW = 'App CI|Security Gates'"
} > "$REPO_DIR/.claude/guard.conf"
reset; run
check "hook-style guard.conf: apply exits 0" 0 "$RC"
check "hook-style guard.conf: staging is created" yes "$(has 'creating staging at main')"
check "hook-style guard.conf: main requires exactly the two checks" '["Quality Gate (app)","Security Gates"]' \
  "$(jq -c '[.protection.main.required_status_checks.checks[].context] | sort' "$STATE")"
check "hook-style guard.conf: staging is protected" 2 "$(jq '.protection.staging.required_status_checks.checks | length' "$STATE")"
printf 'GUARD_DEFAULT_BRANCH=main\r\nGUARD_INTEGRATION_BRANCH=staging\r\nGUARD_EXPECTED_ROW='"'"'App CI|Security Gates'"'"'\r\n' > "$REPO_DIR/.claude/guard.conf"
reset; run
check "CRLF guard.conf: apply exits 0" 0 "$RC"
check "CRLF guard.conf: the check name has no CR" '["Security Gates"]' "$(jq -c '[.protection.main.required_status_checks.checks[].context]' "$STATE")"
conf

# 17. releaseTagPatterns must be an array of plain pattern strings.
for b in '{"releaseTagPatterns": "frontend-v*"}' '{"releaseTagPatterns": [1]}' '{"releaseTagPatterns": ["front end-v*"]}' \
         '{"releaseTagPatterns": ["-v*"]}' '{"releaseTagPatterns": ["a/../b"]}' '{"releaseTagPatterns": ["v[0-9]*"]}'; do
  printf '%s\n' "$b" > "$REPO_DIR/plan_sync/board.config.json"
  reset; run
  check "board $b: exit 2" 2 "$RC"
  check "board $b: no gh call" 0 "$(calls)"
done
# A third series (a template repository's own `template-v*`, release_tag.py's template mode)
# is one more pattern: the ruleset covers it, and --check reads it back.
printf '{"releaseTagPatterns": ["frontend-v*", "backend-v*", "template-v*"]}\n' > "$REPO_DIR/plan_sync/board.config.json"
reset; run
check "three releaseTagPatterns: apply exits 0" 0 "$RC"
check "three releaseTagPatterns: the ruleset includes all three" '["refs/tags/backend-v*","refs/tags/frontend-v*","refs/tags/template-v*"]' \
  "$(jq -c '.rulesets[0].conditions.ref_name.include | sort' "$STATE")"
run --check
check "three releaseTagPatterns: --check reads them back" yes "$(has 'tag ruleset include: refs/tags/backend-v*, refs/tags/frontend-v*, refs/tags/template-v*')"
printf '{"plans": []}\n' > "$REPO_DIR/plan_sync/board.config.json"
reset; run
check "no releaseTagPatterns: apply exits 0, no ruleset" yes "$(has 'no releaseTagPatterns')"
printf '{"releaseTagPatterns": ["frontend-v*", "backend-v*"]}\n' > "$REPO_DIR/plan_sync/board.config.json"

# 18. A branch name with `/` reaches the stub the way the REST path carries it.
conf "GUARD_INTEGRATION_BRANCH=release/next"; reset; run
check "integration branch release/next: apply exits 0" 0 "$RC"
check "integration branch release/next: created and protected" 1 "$(jq '[.protection["release/next"]] | length' "$STATE")"
conf

# 19. Label names are case-insensitive, as on GitHub.
S_OUT=$(reset '.labels = ["Security-Reviewed"]'; STUB_STATE="$STATE" "$BIN/gh" label create --repo o/app -- security-reviewed 2>&1); S_RC=$?
check "stub: creating a case variant of a label fails (422)" 1 "$S_RC"
reset '.labels = ["Security-Reviewed"]'; run
check "an existing Security-Reviewed is the label: apply exits 0" 0 "$RC"
check "... and creates no label" 0 "$(grep -c 'label create' "$STATE.log")"

# 20. A STRICTER existing "release tags" ruleset (extra include pattern, extra
#     rules) is never replaced silently: apply stops (exit 2, no write) naming
#     the extras unless --force-protection; --check reports them as info. A
#     weaker one (bypass actors, a missing rule) is simply updated.
RS_STRICT='.rulesets = [{id: 12, name: "release tags", target: "tag", source_type: "Repository", enforcement: "active", bypass_actors: [],
  conditions: {ref_name: {include: ["refs/tags/backend-v*", "refs/tags/frontend-v*", "refs/tags/v*"], exclude: []}},
  rules: [{type: "update"}, {type: "deletion"}, {type: "non_fast_forward"}, {type: "creation"}, {type: "required_signatures"}]}]'
reset "$RS_STRICT"; run
check "stricter ruleset: apply exits 2" 2 "$RC"
check "stricter ruleset: apply writes nothing" 0 "$(writes)"
check "stricter ruleset: names the extra include pattern" yes "$(has 'include patterns not in releaseTagPatterns: refs/tags/v*')"
check "stricter ruleset: names the extra rules" yes "$(has 'rules beyond the baseline: creation, required_signatures')"
check "stricter ruleset: names --force-protection" yes "$(has '--force-protection')"
reset "$RS_STRICT"; run --check
check "stricter ruleset: --check has no tag ruleset FAIL" 0 "$(grep -c '^  FAIL  tag ruleset' <<< "$OUT")"
check "stricter ruleset: --check reports the extras as info" 2 "$(grep -c '^  info  tag ruleset 12 stricter than the baseline: ' <<< "$OUT")"
reset "$RS_STRICT"; run --force-protection
check "stricter ruleset with --force-protection: apply exits 0" 0 "$RC"
check "... the baseline rules replace it" 3 "$(jq '.rulesets[0].rules | length' "$STATE")"
check "... and the replacement is announced" yes "$(has 'replacing the stricter tag ruleset 12')"
reset '.rulesets = [{id: 12, name: "release tags", target: "tag", source_type: "Repository", enforcement: "evaluate", bypass_actors: [{actor_id: 5}],
  conditions: {ref_name: {include: ["refs/tags/backend-v*", "refs/tags/frontend-v*"], exclude: []}}, rules: [{type: "update"}]}]'
run
check "weaker ruleset (bypass actors, one rule): apply exits 0" 0 "$RC"
check "... no bypass actors after it" "[]" "$(jq -c '.rulesets[0].bypass_actors' "$STATE")"
reset '.rulesets = [{id: 12, name: "release tags", target: "tag", source_type: "Repository", enforcement: "active", bypass_actors: [],
  conditions: {ref_name: {include: ["refs/tags/frontend-v*", "refs/tags/v*"], exclude: []}},
  rules: [{type: "update"}, {type: "deletion"}, {type: "non_fast_forward"}]}]'
run --check
check "a ruleset missing a baseline pattern: --check FAIL names it" 1 "$(grep -c '^  FAIL  tag ruleset include: missing \["refs/tags/backend-v\*"\]' <<< "$OUT")"
check "... and its extra pattern is info" 1 "$(grep -c '^  info  tag ruleset 12 stricter than the baseline: include patterns not in releaseTagPatterns: refs/tags/v\*' <<< "$OUT")"

# 21. Validation gaps: an empty or name-less required-check row, an empty tag
#     pattern, a repository name `.` or `..`, a branch whose last segment is
#     `protection` (its REST path would read as the protection endpoint).
bad_conf "empty GUARD_EXPECTED_ROW"        "GUARD_EXPECTED_ROW="
bad_conf "GUARD_EXPECTED_ROW with no name" "GUARD_EXPECTED_ROW='App CI|'"
bad_conf "GUARD_EXPECTED_ROW without |"    "GUARD_EXPECTED_ROW='Quality Gate'"
bad_conf "integration branch staging/protection" "GUARD_INTEGRATION_BRANCH=staging/protection"
bad_conf "default branch protection"       "GUARD_DEFAULT_BRANCH=protection"
conf
printf '{"releaseTagPatterns": [""]}\n' > "$REPO_DIR/plan_sync/board.config.json"
reset; run
check "an empty releaseTagPatterns entry: exit 2" 2 "$RC"
check "an empty releaseTagPatterns entry: no gh call" 0 "$(calls)"
printf '{"releaseTagPatterns": ["frontend-v*", ""]}\n' > "$REPO_DIR/plan_sync/board.config.json"
reset; run
check "an empty entry after a good one: exit 2" 2 "$RC"
printf '{"releaseTagPatterns": ["frontend-v*", "backend-v*"]}\n' > "$REPO_DIR/plan_sync/board.config.json"
for r in o/. o/..; do
  reset; run_raw --repo "$r"
  check "--repo '$r' is refused (exit 2)" 2 "$RC"
  check "--repo '$r': no gh call" 0 "$(calls)"
done

# 22. The real GET carries both required_status_checks.checks and contexts
#     (contexts mirrors the checks' names); a protection set long ago through
#     the old API or the web UI can name a check in contexts only. The existing
#     required names are the union of both lists; the app pin comes from checks.
unset_legacy() { jq 'del(.put_branches)' "$STATE" > "$STATE.t" && mv "$STATE.t" "$STATE"; }
reset; run
S_OUT=$(STUB_STATE="$STATE" "$BIN/gh" api repos/o/app/branches/main/protection 2>&1)
check "stub: a GET protection carries contexts mirroring checks" true \
  "$(jq -c '([.required_status_checks.checks[].context] | sort) == (.required_status_checks.contexts | sort)' <<< "$S_OUT")"
run --check
check "mirrored lists: --check exits 0" 0 "$RC"
check "mirrored lists: no stricter note" no "$(has 'stricter')"
run
check "mirrored lists: re-apply exits 0" 0 "$RC"
# A legacy extra name in contexts only (STUB_LEGACY_CONTEXTS) is a stricter setting.
unset_legacy
: > "$STATE.log"
STUB_LEGACY_CONTEXTS='Old Check' run
check "legacy contexts-only check: apply exits 2" 2 "$RC"
check "legacy contexts-only check: apply writes nothing" 0 "$(writes)"
check "legacy contexts-only check: apply names it" yes "$(has 'main: required checks not in guard.conf: Old Check')"
STUB_LEGACY_CONTEXTS='Old Check' run --check
check "legacy contexts-only check: --check exits 0" 0 "$RC"
check "legacy contexts-only check: --check reports it as info" 1 \
  "$(grep -c '^  info  main stricter than the baseline: required checks not in guard.conf: Old Check' <<< "$OUT")"
STUB_LEGACY_CONTEXTS='Old Check' run --force-protection
check "legacy contexts-only check with --force-protection: apply exits 0" 0 "$RC"
check "... and the replacement is announced" yes "$(has 'replacing stricter protection on main')"
check "... and the legacy name is gone" '[]' \
  "$(STUB_STATE="$STATE" STUB_LEGACY_CONTEXTS='Old Check' "$BIN/gh" api repos/o/app/branches/main/protection --jq '[.required_status_checks.contexts[] | select(. == "Old Check")]' | jq -c .)"
# A baseline name in contexts only (no app pin in checks) is a FAIL naming the pin.
reset; run
jq '.protection.main.required_status_checks.checks |= map(select(.context != "Secrets Scan"))
    | .protection.main.required_status_checks.contexts = ["Quality Gate (app)", "Security Gates", "Locked Core Check", "Secrets Scan"]' \
  "$STATE" > "$STATE.t" && mv "$STATE.t" "$STATE"
run --check
check "baseline name in contexts only: --check exits 1" 1 "$RC"
check "baseline name in contexts only: FAIL names the app pin" 1 \
  "$(grep -c '^  FAIL  main required checks: not pinned to app_id 15368: Secrets Scan' <<< "$OUT")"
check "baseline name in contexts only: not reported as missing" no "$(has 'missing ["Secrets Scan"]')"
# ... and so is a baseline name pinned to another app.
reset; run
jq '(.protection.main.required_status_checks.checks[] | select(.context == "Secrets Scan") | .app_id) = 99' \
  "$STATE" > "$STATE.t" && mv "$STATE.t" "$STATE"
run --check
check "baseline name on another app: FAIL names the app pin" 1 \
  "$(grep -c '^  FAIL  main required checks: not pinned to app_id 15368: Secrets Scan' <<< "$OUT")"
# A baseline name in neither list is still reported missing.
reset; run
jq '.protection.main.required_status_checks.checks |= map(select(.context != "Secrets Scan"))' "$STATE" > "$STATE.t" && mv "$STATE.t" "$STATE"
run --check
check "baseline name in neither list: FAIL names it missing" 1 \
  "$(grep -c '^  FAIL  main required checks: missing: Secrets Scan' <<< "$OUT")"

# 23. A protection with no required_status_checks at all (an empty body, or the
#     key null) is a FAIL on the required-checks row, never ok.
reset; run
jq '.protection.main = {}' "$STATE" > "$STATE.t" && mv "$STATE.t" "$STATE"
run --check
check "empty protection body: --check exits 1" 1 "$RC"
check "empty protection body: the required-checks row is a FAIL" 1 "$(grep -c '^  FAIL  main required checks: no required status checks' <<< "$OUT")"
check "empty protection body: no ok required-checks row for main" 0 "$(grep -c '^  ok    main required checks' <<< "$OUT")"
reset; run
jq '.protection.main.required_status_checks = null' "$STATE" > "$STATE.t" && mv "$STATE.t" "$STATE"
run --check
check "required_status_checks null: the required-checks row is a FAIL" 1 "$(grep -c '^  FAIL  main required checks: no required status checks' <<< "$OUT")"
# ... and an empty response body (gh exits 0, prints nothing): jq reads no input,
# so a diff computed from it is empty; the row must still be a FAIL, never ok.
reset; run
STUB_EMPTY_PROTECTION=main run --check
check "empty protection response: --check exits 1" 1 "$RC"
check "empty protection response: the required-checks row is a FAIL" 1 "$(grep -c '^  FAIL  main required checks: no required status checks' <<< "$OUT")"
check "empty protection response: no ok required-checks row for main" 0 "$(grep -c '^  ok    main required checks' <<< "$OUT")"

echo "test-bootstrap: $PASS passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
