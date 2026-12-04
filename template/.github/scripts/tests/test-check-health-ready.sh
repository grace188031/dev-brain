#!/usr/bin/env bash
# story-58-3: self-test for check-health-ready.sh.
# Run: bash .github/scripts/tests/test-check-health-ready.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CHECK="$HERE/../check-health-ready.sh"
TMP="$(mktemp -d)"
trap 'python3 -c "import shutil,sys; shutil.rmtree(sys.argv[1], ignore_errors=True)" "$TMP"' EXIT
fail=0

# expect <name> <want exit> <http status> <body>   (HEALTH_CHECK_KEYS from the env)
expect() {
  printf '%s' "$4" > "$TMP/body.json"
  bash "$CHECK" "$3" "$TMP/body.json" > "$TMP/out.txt" 2>&1
  local rc=$?
  if [ "$rc" = "$2" ]; then
    echo "ok   $1"
  else
    echo "FAIL $1: exit $rc, want $2"; sed 's/^/     /' "$TMP/out.txt"; fail=1
  fi
}

# ---- a project with three checks keys ----
export HEALTH_CHECK_KEYS="database,queue_enabled,dead_jobs"
READY='{"status":"ready","checks":{"database":true,"queue_enabled":true,"dead_jobs":0}}'
expect "ready, real shape" 0 200 "$READY"
expect "ready, dead_jobs absent" 0 200 '{"status":"ready","checks":{"database":true,"queue_enabled":true}}'
expect "not_ready" 1 200 '{"status":"not_ready","checks":{"database":false,"queue_enabled":true,"dead_jobs":-1}}'
expect "HTTP 404 (wrong path)" 1 404 '{"detail":"Not Found"}'
expect "HTTP 503" 1 503 "$READY"
expect "not JSON" 1 200 '<html>oops</html>'
expect "extra top-level key (could carry a host)" 1 200 '{"status":"ready","checks":{"database":true},"host":"db.internal"}'
expect "string check value (could carry a DSN)" 1 200 '{"status":"ready","checks":{"database":"postgresql://u:pw@h/db"}}'
expect "unknown checks key" 1 200 '{"status":"ready","checks":{"database":true,"version":1}}'
expect "free-text status" 1 200 '{"status":"db at 10.0.0.5 down","checks":{}}'
expect "array body" 1 200 '[1,2]'

# ---- spaces around the commas are tolerated; an empty entry adds no key ----
HEALTH_CHECK_KEYS=" database , queue_enabled,, dead_jobs " expect "keys list with spaces and an empty entry" 0 200 "$READY"

# ---- a database is opt-in: the backend-ci.yml keep-block form for an app with one ----
HEALTH_CHECK_KEYS="database" expect "keys database: ready" 0 200 '{"status":"ready","checks":{"database":true}}'
HEALTH_CHECK_KEYS="database" expect "keys database: a project-specific key is unknown" 1 200 "$READY"

# ---- no keys configured (v0.1.6 default: HEALTH_CHECK_KEYS empty or unset) ----
# The route must still answer HTTP 200 with JSON `status == "ready"`; it may report no checks
# (absent or {}), and ANY checks key is unknown, `database` included (no silent fallback).
for form in unset empty blank; do
  case $form in
    unset) unset HEALTH_CHECK_KEYS ;;
    empty) export HEALTH_CHECK_KEYS="" ;;
    blank) export HEALTH_CHECK_KEYS=" , " ;;
  esac
  expect "no keys ($form): checks absent, ready" 0 200 '{"status":"ready"}'
  expect "no keys ($form): checks {}, ready" 0 200 '{"status":"ready","checks":{}}'
  expect "no keys ($form): a database check is unknown (no fallback)" 1 200 '{"status":"ready","checks":{"database":true}}'
  expect "no keys ($form): any other check is unknown" 1 200 '{"status":"ready","checks":{"queue_enabled":true}}'
  expect "no keys ($form): not_ready" 1 200 '{"status":"not_ready"}'
  expect "no keys ($form): status missing" 1 200 '{}'
  expect "no keys ($form): empty body" 1 200 ''
  expect "no keys ($form): HTTP 503 with a ready body" 1 503 '{"status":"ready"}'
  expect "no keys ($form): HTTP 000 (no answer)" 1 000 ''
  expect "no keys ($form): checks is not an object" 1 200 '{"status":"ready","checks":[]}'
done
unset HEALTH_CHECK_KEYS

# A failing body must never be echoed (it may hold what the shape check rejected).
printf '%s' '{"status":"ready","checks":{"database":"postgresql://u:pw@h/db"}}' > "$TMP/body.json"
OUT=$(bash "$CHECK" 200 "$TMP/body.json" 2>&1)
if grep -F 'postgresql://' <<<"$OUT" > /dev/null; then
  echo "FAIL rejected body was printed"; fail=1
else
  echo "ok   rejected body is not printed"
fi

if [ "$fail" -ne 0 ]; then
  echo "check-health-ready self-test FAILED"
  exit 1
fi
echo "check-health-ready self-test passed"
