#!/usr/bin/env bash
# Self-tests for scripts/ci/wait-green.sh against a gh stub: bucket rules, the
# required rows (GUARD_EXPECTED_ROW), the must-pass rules (GUARD_MUST_PASS,
# literal and @workflow:VAR) and the head-SHA-bound marker. The merge hook
# reading a marker this script wrote is covered in test-pre-bash.sh.
# shellcheck disable=SC2016,SC1091  # check expressions are eval'd later; the lib is sourced by path
. "$(dirname "$0")/lib.sh"
make_gh_stub
R=$(mkrepo)
SHA=0123456789abcdef0123456789abcdef01234567
MARK="$R/.claude/.green-42"
REQUIRED=('Frontend CI|Quality Gate (frontend)' 'Frontend CI|Security Gates' 'Frontend CI|Semgrep (frontend) / Semgrep'
  'Backend CI|Quality Gate (backend)' 'Backend CI|Semgrep (backend) / Semgrep' 'Secrets Scan|Secrets Scan' 'Locked Core|Locked Core Check'
  'PR Body|PR Body Check')

# rows <file> <default bucket> [<workflow|name>=<bucket> | -<workflow|name>]...
# Writes every required row with the default bucket; `=` overrides one, `-` drops one.
rows() {
  local out=$1 def=$2 r b sep="" json="["
  shift 2
  for r in "${REQUIRED[@]}" "Frontend CI|Detect changes (frontend)"; do
    b=$def
    for o in "$@"; do
      case $o in "-$r") b=drop ;; "$r="*) b=${o#*=} ;; esac
    done
    [ "$b" = drop ] && continue
    json="$json$sep{\"workflow\":\"${r%%|*}\",\"name\":\"${r#*|}\",\"bucket\":\"$b\",\"link\":\"https://example.invalid/$b\"}"
    sep=,
  done
  echo "$json]" > "$GH_STUB_DIR/$out"
}
reset() {
  rm -f "$GH_STUB_DIR"/*.n "$GH_STUB_DIR"/checks.*.json "$GH_STUB_DIR"/head_sha.* "$GH_STUB_DIR/changed_files" "$GH_STUB_DIR/api_fail" "$MARK"
  echo "$SHA" > "$GH_STUB_DIR/head_sha"; echo 42 > "$GH_STUB_DIR/pr_number"
  printf '%s\n' "$@" > "$GH_STUB_DIR/files"
}
wg() { OUT=$(cd "${WG_REPO:-$R}" && bash "$WAIT_GREEN" 42 --timeout "${1:-0}" --interval 0 2>&1); RC=$?; }
check() { if eval "$2"; then _record "$1" 0 ""; else _record "$1" 1 "rc=$RC out=$(printf '%s' "$OUT" | tail -3 | tr '\n' ';')"; fi; }

reset docs/notes.md; rows checks.json pass
wg
check "every required row pass: GREEN exit 0" '[ "$RC" -eq 0 ]'
check "marker written with the head SHA" 'grep -qx "sha=$SHA" "$MARK" && grep -qx "pr=42" "$MARK" && grep -q "^ts=[0-9]" "$MARK"'
check "the GREEN line prints the merge command with --match-head-commit" 'printf "%s" "$OUT" | grep -q "gh pr merge 42 --merge --match-head-commit $SHA"'

reset docs/notes.md; rows checks.json skipping 'Frontend CI|Quality Gate (frontend)=pass' 'Secrets Scan|Secrets Scan=pass'
wg
check "not-applicable gates report skipping: GREEN" '[ "$RC" -eq 0 ] && [ -f "$MARK" ]'

check "marker carries the plugin script's blob SHA" 'grep -qx "script_sha=$(git hash-object "$WAIT_GREEN")" "$MARK"'

echo "## skipping is green only when the PR's files agree (GUARD_MUST_PASS)"
reset docs/notes.md; rows checks.json skipping
wg
check "docs-only PR, every gate skipping: GREEN" '[ "$RC" -eq 0 ]'
reset frontend/app/a.ts; rows checks.json pass 'Frontend CI|Quality Gate (frontend)=skipping'
wg
check "frontend/app file, Quality Gate (frontend) skipping: RED" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "skipped, but the PR touches"'
reset frontend/app/a.ts; rows checks.json pass 'Frontend CI|Security Gates=skipping'
wg
check "frontend/app file, Security Gates skipping: RED" '[ "$RC" -eq 1 ]'
reset backend/apps/python-api/app/a.py; rows checks.json pass 'Backend CI|Quality Gate (backend)=skipping'
wg
check "backend file, Quality Gate (backend) skipping: RED" '[ "$RC" -eq 1 ]'
reset backend/apps/python-api/app/a.py; rows checks.json pass 'Frontend CI|Quality Gate (frontend)=skipping' 'Frontend CI|Security Gates=skipping'
wg
check "backend-only PR, frontend gates skipping: GREEN" '[ "$RC" -eq 0 ]'
reset frontend/app/lib/Auth.ts; rows checks.json pass 'Locked Core|Locked Core Check=skipping'
wg
check "locked path (any case), Locked Core Check skipping: RED" '[ "$RC" -eq 1 ]'

reset docs/notes.md; rows checks.json pass 'Frontend CI|Quality Gate (frontend)=fail'
echo stale > "$MARK"
wg
check "a failing row: RED exit 1" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "RED"'
check "RED removes any earlier marker" '[ ! -f "$MARK" ]'

reset docs/notes.md; rows checks.json pass 'Backend CI|Quality Gate (backend)=cancel'
wg
check "a cancelled row is RED, not GREEN" '[ "$RC" -eq 1 ] && [ ! -f "$MARK" ]'

reset docs/notes.md; rows checks.json pass '-Backend CI|Quality Gate (backend)'
wg
check "required row absent: PENDING exit 2" '[ "$RC" -eq 2 ] && printf "%s" "$OUT" | grep -q "MISSING  Backend CI|Quality Gate (backend)"'
check "no marker on PENDING" '[ ! -f "$MARK" ]'

reset docs/notes.md; rows checks.json pass '-Locked Core|Locked Core Check'
wg
check "Locked Core Check absent: PENDING" '[ "$RC" -eq 2 ] && printf "%s" "$OUT" | grep -q "MISSING  Locked Core|Locked Core Check"'

reset docs/notes.md; rows checks.json pass 'Backend CI|Quality Gate (backend)=pending'
wg
check "a pending Quality Gate twin behind a passing one: PENDING" '[ "$RC" -eq 2 ] && [ ! -f "$MARK" ]'

reset docs/notes.md; rows checks.json pass 'Frontend CI|Detect changes (frontend)=fail'
wg
check "a failing non-required row is still RED (every row is classified)" '[ "$RC" -eq 1 ]'

reset docs/notes.md; rows checks.1.json pending; rows checks.json pass
wg 30
check "pending then pass: GREEN after waiting" '[ "$RC" -eq 0 ] && [ -f "$MARK" ]'

reset docs/notes.md; rows checks.json pass
echo fedcba9876543210fedcba9876543210fedcba98 > "$GH_STUB_DIR/head_sha.2"
wg
check "head moved during the wait: not GREEN, no marker" '[ "$RC" -eq 2 ] && [ ! -f "$MARK" ]'

echo "## PR Body Check is a required row like any other"
reset docs/notes.md; rows checks.json pass '-PR Body|PR Body Check'
wg
check "PR Body Check absent: PENDING" '[ "$RC" -eq 2 ] && printf "%s" "$OUT" | grep -q "MISSING  PR Body|PR Body Check"'
reset docs/notes.md; rows checks.json pass 'PR Body|PR Body Check=fail'
wg
check "PR Body Check failing: RED" '[ "$RC" -eq 1 ]'

echo "## the file list comes from the paginated API, never a capped listing"
big() { for i in $(seq 1 "$1"); do echo "docs/f$i.md"; done; }
reset; big 349 > "$GH_STUB_DIR/files"; echo frontend/app/zz.ts >> "$GH_STUB_DIR/files"
rows checks.json pass 'Frontend CI|Quality Gate (frontend)=skipping'
wg
check "350 files, frontend/app path last, Quality Gate (frontend) skipping: RED" '[ "$RC" -eq 1 ]'
reset; big 150 > "$GH_STUB_DIR/files"; echo backend/apps/python-api/app/z.py >> "$GH_STUB_DIR/files"
rows checks.json pass 'Backend CI|Quality Gate (backend)=skipping'
wg
check "151 files, backend path last, Quality Gate (backend) skipping: RED" '[ "$RC" -eq 1 ]'
reset docs/a.md; rows checks.json pass; touch "$GH_STUB_DIR/api_fail"
wg
check "the files API fails: not GREEN (fail closed)" '[ "$RC" -eq 2 ] && [ ! -f "$MARK" ]'
reset docs/a.md docs/b.md; rows checks.json pass; echo 3 > "$GH_STUB_DIR/changed_files"
wg
check "listing shorter than changedFiles: not GREEN (fail closed)" '[ "$RC" -eq 2 ] && [ ! -f "$MARK" ]'

echo "## the must-pass set follows the workflows' own path regexes (@workflow:VAR)"
reset .github/workflows/ci.yml; rows checks.json pass 'Frontend CI|Quality Gate (frontend)=skipping'
wg
check "ci.yml changed, Quality Gate (frontend) skipping: RED" '[ "$RC" -eq 1 ]'
reset .github/dependabot.yml; rows checks.json pass 'Backend CI|Quality Gate (backend)=skipping'
wg
check "dependabot.yml changed, Quality Gate (backend) skipping: RED" '[ "$RC" -eq 1 ]'
reset frontend/frontend_plan/plan.json; rows checks.json pass 'Frontend CI|Security Gates=skipping'
wg
check "any frontend/ path (not only frontend/app), Security Gates skipping: RED" '[ "$RC" -eq 1 ]'
reset .semgrepignore; rows checks.json pass 'Frontend CI|Quality Gate (frontend)=skipping'
wg
check ".semgrepignore changed, Quality Gate (frontend) skipping: RED" '[ "$RC" -eq 1 ]'
reset docs/x.md; rows checks.json skipping 'Secrets Scan|Secrets Scan=pass' 'PR Body|PR Body Check=pass'
wg
check "docs-only PR, gates skipping: still GREEN" '[ "$RC" -eq 0 ]'
# The workflow regex changes: the rule follows it with no edit to guard.conf.
printf "name: Frontend CI\n# FRONTEND_RE='^frontend/|^docs/'\n" > "$R/.github/workflows/ci.yml"
reset docs/x.md; rows checks.json pass 'Frontend CI|Quality Gate (frontend)=skipping'
wg
check "the workflow now lists docs/: Quality Gate (frontend) skipping on a docs PR is RED" '[ "$RC" -eq 1 ]'
printf "name: Frontend CI\n# FRONTEND_RE='%s'\n" "$FIXTURE_FRONTEND_RE" > "$R/.github/workflows/ci.yml"
# An unreadable reference fails closed.
rm "$R/.github/workflows/backend-ci.yml"
reset docs/x.md; rows checks.json pass
wg
check "a @workflow:VAR rule whose file is missing: PENDING, no marker (fail closed)" '[ "$RC" -eq 2 ] && [ ! -f "$MARK" ] && printf "%s" "$OUT" | grep -q "cannot be read"'
printf "name: Backend CI\n# NOTHING_HERE=1\n" > "$R/.github/workflows/backend-ci.yml"
wg
check "a @workflow:VAR rule whose VAR line is missing: PENDING (fail closed)" '[ "$RC" -eq 2 ] && [ ! -f "$MARK" ]'
printf "name: Backend CI\n# BACKEND_RE='%s'\n" "$FIXTURE_BACKEND_RE" > "$R/.github/workflows/backend-ci.yml"
wg
check "the reference restored: GREEN again" '[ "$RC" -eq 0 ]'

echo "## literal must-pass rules and the configured row set"
L=$(mkrepo); MARK_L="$L/.claude/.green-42"
conf_del "$L" GUARD_MUST_PASS
conf_set "$L" GUARD_MUST_PASS '^api/ => Backend CI|Quality Gate (backend)'
reset api/x.py; rows checks.json pass 'Backend CI|Quality Gate (backend)=skipping'
WG_REPO=$L wg
check "literal rule: api/ file, Quality Gate (backend) skipping: RED" '[ "$RC" -eq 1 ]'
reset frontend/app/a.ts; rows checks.json pass 'Frontend CI|Quality Gate (frontend)=skipping'
WG_REPO=$L wg
check "literal rule only: a frontend skip is no longer judged (GREEN)" '[ "$RC" -eq 0 ] && [ -f "$MARK_L" ]'
conf_del "$L" GUARD_EXPECTED_ROW
conf_set "$L" GUARD_EXPECTED_ROW 'CI|Lint'
printf '[{"workflow":"CI","name":"Lint","bucket":"pass","link":""}]' > "$GH_STUB_DIR/checks.json"
reset docs/x.md
WG_REPO=$L wg
check "one configured row, present and passing: GREEN" '[ "$RC" -eq 0 ]'
printf '[{"workflow":"CI","name":"Other","bucket":"pass","link":""}]' > "$GH_STUB_DIR/checks.json"
reset docs/x.md; rm -f "$MARK_L"
WG_REPO=$L wg
check "the configured row absent: PENDING" '[ "$RC" -eq 2 ] && printf "%s" "$OUT" | grep -q "MISSING  CI|Lint"'
conf_del "$L" GUARD_EXPECTED_ROW
reset docs/x.md; rm -f "$MARK_L"
WG_REPO=$L wg
check "no GUARD_EXPECTED_ROW at all: PENDING, never a marker (fail closed)" '[ "$RC" -eq 2 ] && [ ! -f "$MARK_L" ] && printf "%s" "$OUT" | grep -q "GUARD_EXPECTED_ROW"'
N=$(mkrepo feat/root/story-99-1-noconf none)
reset docs/x.md; rows checks.json pass
WG_REPO=$N wg
check "no guard.conf: PENDING, never a marker (fail closed)" '[ "$RC" -eq 2 ] && [ ! -f "$N/.claude/.green-42" ]'

OUT=$(cd "$R" && bash "$WAIT_GREEN" 2>&1); RC=$?
check "no PR number: usage error" '[ "$RC" -eq 64 ]'

summary
