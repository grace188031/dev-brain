#!/usr/bin/env bash
# Self-test for .github/scripts/plan-lint-ci.sh: the pin is read from
# .claude/settings.json, exactly that commit is fetched (from a local bare
# repository standing in for GitHub) and verified, and a bad pin, a missing
# settings file or a failed fetch is RED. Runs from the dev-brain checkout (the
# plugin under test is this checkout) or from a consumer that has one next to it.
# shellcheck disable=SC2016  # check expressions are eval'd later
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
SCRIPT="$HERE/../plan-lint-ci.sh"
# The plugin under test: this checkout when the test runs inside dev-brain,
# else DEV_BRAIN_TEST_PLUGIN.
PLUGIN=${DEV_BRAIN_TEST_PLUGIN:-$(cd "$HERE/../../../.." && pwd -P)}
[ -f "$PLUGIN/scripts/plan_lint.py" ] || { echo "SKIP  no dev-brain checkout to test against (set DEV_BRAIN_TEST_PLUGIN)"; echo "SUMMARY $(basename "$0") pass=0 fail=0"; exit 0; }
TMP=$(mktemp -d "${TMPDIR:-/tmp}/plan-lint-ci-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); echo "PASS  $1"; else FAIL=$((FAIL + 1)); echo "FAIL  $1  (rc=$RC ${3:-})"; fi; }
g() { git -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.email=t@example.invalid -c user.name=t "$@"; }

# A bare "GitHub" holding the plugin's current tree as one commit.
BARE="$TMP/dev-brain.git"; g init -q --bare "$BARE"
WORK="$TMP/work"; mkdir -p "$WORK"
# Tracked and untracked (not ignored) files, so a change under test is in the stand-in too.
(cd "$PLUGIN" && git ls-files -z --cached --others --exclude-standard | tar --null -T - -cf - 2>/dev/null) | (cd "$WORK" && tar -xf -)
g -C "$WORK" init -q -b main && g -C "$WORK" add -A && g -C "$WORK" commit -q -m plugin
g -C "$WORK" push -q "$BARE" main
PIN=$(g -C "$WORK" rev-parse HEAD)

# A consumer: the plugin's fixture consumer plus a guard.conf and a settings pin.
C="$TMP/consumer"; mkdir -p "$C/.claude"
cp -R "$PLUGIN/scripts/tests/fixtures/consumer"/. "$C"/
cp "$PLUGIN/hooks/guard.conf.example" "$C/.claude/guard.conf"
mkdir -p "$C/frontend/app" "$C/backend/apps/python-api" "$C/.github/workflows"
# The example conf's must-pass rules read these workflows.
printf "name: Frontend CI\n# FRONTEND_RE='^frontend/'\n" > "$C/.github/workflows/ci.yml"
printf "name: Backend CI\n# BACKEND_RE='^backend/'\n" > "$C/.github/workflows/backend-ci.yml"
printf "name: Locked Core\n# LOCKED_RE='^frontend/app/lib/auth\\\\.ts$'\n" > "$C/.github/workflows/locked-core.yml"
settings() { printf '{"extraKnownMarketplaces":{"dev-brain":{"source":{"source":"github","repo":"grace188031/dev-brain","ref":"%s"}}},"enabledPlugins":{"dev-brain@dev-brain":true}}\n' "$1" > "$C/.claude/settings.json"; }
settings "$PIN"
g -C "$C" init -q && g -C "$C" add -A && g -C "$C" commit -q -m consumer

run() { OUT=$(cd "$C" && HOME="$TMP/home" DEV_BRAIN_URL="$BARE" bash "$SCRIPT" "$@" 2>&1); RC=$?; }
mkdir -p "$TMP/home"

run plans
check "plans: the pinned commit is fetched, verified and plan_lint runs (TOTAL 0)" '[ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -q "dev-brain: $PIN verified" && printf "%s" "$OUT" | grep -qE "TOTAL[[:space:]]+0"' "$(printf '%s' "$OUT" | tail -3)"
run guards
check "guards: hook self-tests, check-conf and the command pins run from the pinned plugin" '[ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -q "TOTAL pass=" && printf "%s" "$OUT" | grep -q "check-conf: OK" && printf "%s" "$OUT" | grep -q "SUMMARY autopilot-pins.sh"' "$(printf '%s' "$OUT" | grep -E 'FAIL|error' | head -3)"

settings "main"
run plans
check "a branch name as the pin is RED" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "full 40-character"'
settings "v0.1.0"
run plans
check "a tag as the pin is RED" '[ "$RC" -eq 1 ]'
settings "latest"
run plans
check "latest as the pin is RED" '[ "$RC" -eq 1 ]'
settings "$(printf '%040d' 0)"
run plans
check "a well-formed SHA that is not on the repository is RED (failed fetch)" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "could not fetch"'
settings "$PIN"
rm "$C/.claude/settings.json"
run plans
check "no settings file is RED" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "missing"'
printf 'not json' > "$C/.claude/settings.json"
run plans
check "an unparseable settings file is RED" '[ "$RC" -eq 1 ]'
settings "$PIN"
OUT=$(cd "$C" && DEV_BRAIN_URL="$TMP/nowhere.git" bash "$SCRIPT" plans 2>&1); RC=$?
check "an unreachable repository is RED, never a warning" '[ "$RC" -eq 1 ] && ! printf "%s" "$OUT" | grep -q "::warning::"'

# guard.conf problems are RED in guards mode.
printf '# empty\n' > "$C/.claude/guard.conf"
run guards
check "a guard.conf without GUARD_EXPECTED_ROW fails check-conf (RED)" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "GUARD_EXPECTED_ROW is unset"'
cp "$PLUGIN/hooks/guard.conf.example" "$C/.claude/guard.conf"

# DEV_BRAIN_ROOT: a local checkout, no fetch.
OUT=$(cd "$C" && DEV_BRAIN_ROOT="$PLUGIN" bash "$SCRIPT" plans 2>&1); RC=$?
check "DEV_BRAIN_ROOT runs the local checkout without a fetch" '[ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -q "the pin is not checked"'
OUT=$(cd "$C" && bash "$SCRIPT" bogus 2>&1); RC=$?
check "an unknown mode is a usage error" '[ "$RC" -eq 2 ]'

echo "SUMMARY $(basename "$0") pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
