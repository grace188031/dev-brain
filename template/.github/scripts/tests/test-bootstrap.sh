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
unset STUB_FAIL STUB_FAIL_WRITE STUB_FAIL_LABEL_LIST STUB_BIG_404 STUB_SHA_SUFFIX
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
check "failed POST ref: no protection written" 0 "$(grep -c '/protection' "$STATE.log")"
reset
STUB_FAIL_WRITE='PUT repos/o/app/branches/main/protection' run
check "failed PUT protection exits 2" 2 "$RC"
check "failed PUT protection: staging not protected after it" 0 "$(grep -c 'branches/staging/protection' "$STATE.log")"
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

echo "test-bootstrap: $PASS passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
