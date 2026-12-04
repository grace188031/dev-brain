#!/usr/bin/env bash
# Self-test for .github/scripts/sync-drift.sh and the workflow that runs it
# (.github/workflows/sync-drift.yml). No network: the "fetched plugin" is a fake
# DEV_BRAIN_ROOT whose scripts/ci/sync-brain.sh is a stub that prints what the
# real --check prints and exits with the code each case asks for (0 no drift,
# 1 drift, 2/3/4 its own failures, anything else). Every invocation clears the
# job's inherited variables (DEV_BRAIN_ROOT, GITHUB_STEP_SUMMARY, GITHUB_ENV)
# unless the case sets them, so a consumer's Guard self-tests job (which exports
# DEV_BRAIN_ROOT) runs it exactly as a laptop does.
# SYNC_DRIFT_SCRIPT points the cases at another copy of the script (a red run).
#   bash .github/scripts/tests/test-sync-drift.sh
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
SCRIPT=${SYNC_DRIFT_SCRIPT:-$HERE/../sync-drift.sh}
WORKFLOW="$HERE/../../workflows/sync-drift.yml"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/sync-drift-test.XXXXXX") && TMP=$(cd "$TMP" && pwd -P) || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "PASS  $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL  $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/      /'; return 0; }
has() { grep -qF -- "$2" "$1"; }

# ── the fake pinned plugin: a stub sync-brain.sh ──
P="$TMP/plugin"
mkdir -p "$P/scripts/ci"
cat > "$P/scripts/ci/sync-brain.sh" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "$PWD $*" > "$STUB_LOG"
case $STUB_RC in
  0) echo "sync-brain: no drift" ;;
  1) echo "sync-brain: keep: .github/workflows/sync-drift.yml: new file, created from the template"
     echo "sync-brain: drift: .github/workflows/ci.yml"
     echo "sync-brain: drift: .github/workflows/sync-drift.yml"
     echo "sync-brain: 2 file(s) differ from the pinned dev-brain template" ;;
  2) echo "sync-brain: manifest names x but template/x is missing" >&2 ;;
  3) echo "sync-brain: CLAUDE.md has no dev-brain core markers; add these two lines where the shared core should go and run again:" >&2 ;;
  4) echo "sync-brain: keep: .github/workflows/ci.yml: no keep markers; template has: pr-branches" >&2 ;;
  *) echo "something odd" ;;
esac
exit "$STUB_RC"
EOS
chmod +x "$P/scripts/ci/sync-brain.sh"
NOSYNC="$TMP/plugin-nosync"; mkdir -p "$NOSYNC/scripts"
C="$TMP/consumer"; mkdir -p "$C"

# run <stub rc> [DEV_BRAIN_ROOT]: runs the script in the consumer; sets RC, OUT, SUM.
run() {
  SUM="$TMP/summary.md"; OUT="$TMP/out.txt"; : > "$SUM"; : > "$TMP/stub.log"
  (cd "$C" && env -u DEV_BRAIN_ROOT -u GITHUB_ENV -u GITHUB_STEP_SUMMARY \
      ${2+DEV_BRAIN_ROOT="$2"} GITHUB_STEP_SUMMARY="$SUM" STUB_RC="$1" STUB_LOG="$TMP/stub.log" \
      bash "$SCRIPT") > "$OUT" 2>&1
  RC=$?
}

run 0 "$P"
if [ "$RC" -eq 0 ] && has "$SUM" "No drift" && has "$TMP/stub.log" "$C --check --root ."; then
  ok "exit 0 from sync-brain --check: green, 'No drift' in the summary, run as --check --root . from the repo root"
else bad "no drift" "rc=$RC log=$(cat "$TMP/stub.log") summary=$(cat "$SUM")"; fi

run 1 "$P"
if [ "$RC" -eq 1 ] && has "$SUM" "sync-brain: drift: .github/workflows/ci.yml" && has "$SUM" "sync-brain: drift: .github/workflows/sync-drift.yml" \
   && has "$SUM" "sync-brain.sh --root .          #" && has "$SUM" "sync-brain.sh --root . --check" && has "$OUT" "::error::"; then
  ok "exit 1 (drift): red, the per-file drift lines and the two fix commands in the summary"
else bad "drift" "rc=$RC summary=$(cat "$SUM")"; fi
if has "$SUM" "keep: .github/workflows/sync-drift.yml: new file"; then
  ok "drift: the keep-report lines are listed too"
else bad "drift: keep-report line missing" "$(cat "$SUM")"; fi
if ! has "$SUM" "2 file(s) differ" ; then ok "drift: only the per-file lines are listed (not the totals line)"
else bad "drift: the totals line leaked into the per-file list" "$(cat "$SUM")"; fi

for code in 2 3 4; do
  run "$code" "$P"
  case $code in 2) msg="template/x is missing" ;; 3) msg="no dev-brain core markers" ;; 4) msg="no keep markers" ;; esac
  if [ "$RC" -eq "$code" ] && has "$SUM" "$msg" && has "$SUM" "exited $code" && has "$OUT" "$msg"; then
    ok "exit $code from sync-brain --check: red with exit $code and the script's own message in the summary"
  else bad "exit $code" "rc=$RC summary=$(cat "$SUM")"; fi
done

run 7 "$P"
if [ "$RC" -eq 1 ] && has "$SUM" "unexpected"; then ok "an unexpected exit (7) is red, never green"
else bad "unexpected exit" "rc=$RC summary=$(cat "$SUM")"; fi

run 0
if [ "$RC" -eq 1 ] && has "$SUM" "could not run" && [ ! -s "$TMP/stub.log" ]; then
  ok "no DEV_BRAIN_ROOT (a failed or skipped fetch): red, 'could not run', never 'no drift'"
else bad "no DEV_BRAIN_ROOT" "rc=$RC summary=$(cat "$SUM")"; fi
run 0 "$NOSYNC"
if [ "$RC" -eq 1 ] && has "$SUM" "could not run"; then ok "a DEV_BRAIN_ROOT without scripts/ci/sync-brain.sh: red"
else bad "DEV_BRAIN_ROOT without sync-brain.sh" "rc=$RC summary=$(cat "$SUM")"; fi
run 0 "$TMP/does-not-exist"
if [ "$RC" -eq 1 ]; then ok "a DEV_BRAIN_ROOT that does not exist: red"
else bad "missing DEV_BRAIN_ROOT dir" "rc=$RC"; fi

# ── the workflow ──
if [ ! -f "$WORKFLOW" ]; then
  bad "the workflow exists" "missing: $WORKFLOW"
else
  W=$(grep -vE '^[[:space:]]*#' "$WORKFLOW")
  H=""
  grep -qE '^  schedule:$' <<< "$W" || H="${H}no schedule trigger"$'\n'
  grep -qE '^  workflow_dispatch:' <<< "$W" || H="${H}no workflow_dispatch"$'\n'
  grep -qE 'pull_request|push:' <<< "$W" && H="${H}a pull_request or push trigger (it must never be a PR check)"$'\n'
  [ "$(awk '/^permissions:/ { p = 1; next } p && /^[^ ]/ { p = 0 } p && /^  [a-z-]+:/ { print }' "$WORKFLOW" | tr -d ' ')" = "contents:read" ] \
    || H="${H}permissions is not exactly contents: read"$'\n'
  grep -qE 'persist-credentials: false' <<< "$W" || H="${H}checkout without persist-credentials: false"$'\n'
  grep -qE 'run: bash \.github/scripts/plan-lint-ci\.sh fetch$' <<< "$W" || H="${H}the pinned plugin is not fetched with plan-lint-ci.sh fetch"$'\n'
  grep -qE 'continue-on-error' <<< "$W" && H="${H}a continue-on-error step (a failed fetch must be red)"$'\n'
  grep -qE 'run: bash \.github/scripts/sync-drift\.sh$' <<< "$W" || H="${H}does not run .github/scripts/sync-drift.sh"$'\n'
  grep -qE '\$\{\{' <<< "$W" && H="${H}a workflow expression (nothing here needs one)"$'\n'
  grep -qE 'secrets\.|GH_TOKEN|github\.token' <<< "$W" && H="${H}a token or secret (none is needed)"$'\n'
  o=$(grep -cE '^    # sync-brain:keep drift-schedule$' "$WORKFLOW"); e=$(grep -cE '^    # sync-brain:end drift-schedule$' "$WORKFLOW")
  [ "$o" -eq 1 ] && [ "$e" -eq 1 ] || H="${H}the drift-schedule keep block is missing or doubled"$'\n'
  CRON=$(awk '/sync-brain:keep drift-schedule/ { k = 1; next } /sync-brain:end drift-schedule/ { k = 0 } k && /cron:/' "$WORKFLOW")
  [ -n "$CRON" ] || H="${H}no cron line inside the drift-schedule keep block"$'\n'
  if [ -z "$H" ]; then
    ok "sync-drift.yml: schedule (cron in the drift-schedule keep block) + workflow_dispatch, no PR trigger, contents: read only, no token, persist-credentials false, plan-lint-ci.sh fetch then sync-drift.sh, no continue-on-error"
  else bad "sync-drift.yml" "$H"; fi
fi

echo "SUMMARY $(basename "$0") pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
