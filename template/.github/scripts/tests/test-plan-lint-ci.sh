#!/usr/bin/env bash
# Self-test for .github/scripts/plan-lint-ci.sh: the pin is read from
# .claude/settings.json, the marketplace entry is checked against the
# repository URL, exactly that commit is fetched (from a local bare repository
# standing in for GitHub), verified and required to be on main, and every
# fail-closed path is RED: a missing or malformed pin, a wrong source, repo or
# autoUpdate, a failed fetch, a SHA mismatch, a pin that exists only on a side
# ref, an empty or crashed generator helper. No network: the only remote is the
# bare repository built here, and the GitHub-URL cases fail before any fetch.
# Runs from the dev-brain checkout (the plugin under test is this checkout),
# or from a consumer whose Guard self-tests step ran `plan-lint-ci.sh fetch`
# first (DEV_BRAIN_ROOT is then the pinned plugin), or with DEV_BRAIN_TEST_PLUGIN.
# Outside dev-brain with no plugin to test against it is RED (SKIP, exit 1),
# never a pass=0 fail=0 success.
#
# A consumer's job exports DEV_BRAIN_ROOT (and GITHUB_ENV) for every later
# step, so every invocation of the script here clears both unless the case
# sets them itself (origin project run 46963206100: one case inherited DEV_BRAIN_ROOT,
# took the "nothing to fetch" branch and turned the required check red).
# dev-brain's own CI runs this file a second time with both exported, exactly
# as a consumer's job does; locally: DEV_BRAIN_ROOT=$PWD GITHUB_ENV=/tmp/e bash <this file>.
#
# The hook suite is NOT run here: the stand-in repository carries a stub
# hooks/tests/run-all.sh (STUB_HOOK_FAIL=1 makes it red), so the real suite
# runs once per guarded PR, in `plan-lint-ci.sh guards` (a consumer) or the
# Hook self-tests job (dev-brain), never twice.
#
# DEV_BRAIN_HOOK_SUITE is set by locked-core.yml for the Guard self-tests step
# this file runs in ("skip" unless the pin changed), so it is cleared here once
# for every invocation; the cases that test it set it themselves.
# shellcheck disable=SC2016  # check expressions are eval'd later
set -u
unset DEV_BRAIN_HOOK_SUITE
HERE=$(cd "$(dirname "$0")" && pwd -P)
SCRIPT="$HERE/../plan-lint-ci.sh"
SELF_PLUGIN=$(cd "$HERE/../../../.." 2>/dev/null && pwd -P)
# Inside dev-brain, the checkout; elsewhere, what the caller or the job's fetch step gives.
if [ -n "${DEV_BRAIN_TEST_PLUGIN:-}" ]; then PLUGIN=$DEV_BRAIN_TEST_PLUGIN
elif [ -n "${DEV_BRAIN_ROOT:-}" ]; then PLUGIN=$DEV_BRAIN_ROOT
elif [ -f "$SELF_PLUGIN/.claude-plugin/plugin.json" ] && grep -q '"name": *"dev-brain"' "$SELF_PLUGIN/.claude-plugin/plugin.json"; then PLUGIN=$SELF_PLUGIN
else PLUGIN=""; fi
if [ -z "$PLUGIN" ] || [ ! -f "$PLUGIN/scripts/plan_lint.py" ]; then
  echo "SKIP  no dev-brain checkout to test against (run plan-lint-ci.sh fetch first, or set DEV_BRAIN_TEST_PLUGIN); this is RED, not a pass"
  echo "SUMMARY $(basename "$0") pass=0 fail=1"
  exit 1
fi
TMP=$(mktemp -d "${TMPDIR:-/tmp}/plan-lint-ci-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); echo "PASS  $1"; else FAIL=$((FAIL + 1)); echo "FAIL  $1  (rc=$RC ${3:-})"; fi; }
g() { git -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.email=t@example.invalid -c user.name=t "$@"; }

# A bare "GitHub" whose main holds, oldest first:
#   OLD_PIN   version 0.0.1, lightweight tag v0.0.1 (a valid older release pin)
#   NOTAG_PIN version 0.0.2, no tag v0.0.2
#   ELSE_PIN  version 0.0.3, but tag v0.0.3 names OLD_PIN
#   BADV_PIN  version "0.1" (malformed)
#   PIN       the plugin's current tree and version, annotated tag v<version>
#   AFTER_PIN a later main commit with the same version (not the tag's commit)
# plus a commit that exists only on a pull-request ref (a fork's or an unmerged
# PR's code).
BARE="$TMP/dev-brain.git"; g init -q --bare "$BARE"
WORK="$TMP/work"; mkdir -p "$WORK"
# Tracked and untracked (not ignored) files, so a change under test is in the stand-in too.
(cd "$PLUGIN" && git ls-files -z --cached --others --exclude-standard | tar --null -T - -cf - 2>/dev/null) | (cd "$WORK" && tar -xf -)
# The stub hook suite (see the header): a summary line like the real one.
# STUB_HOOK_MARK=<file>: the stub creates it, so a case can prove the suite was (not) invoked.
printf '#!/usr/bin/env bash\n# stand-in for the self-test; the real suite runs in plan-lint-ci.sh guards\n[ -z "${STUB_HOOK_MARK:-}" ] || : > "$STUB_HOOK_MARK"\necho "SUMMARY stub pass=1 fail=${STUB_HOOK_FAIL:-0}"\necho "TOTAL pass=1 fail=${STUB_HOOK_FAIL:-0}"\n[ "${STUB_HOOK_FAIL:-0}" = 0 ]\n' > "$WORK/hooks/tests/run-all.sh"
chmod +x "$WORK/hooks/tests/run-all.sh"
PJ="$WORK/.claude-plugin/plugin.json"
VERSION=$(jq -r .version "$PJ")
cp "$PJ" "$TMP/plugin.json.real"
# set_version <v>: the stand-in's plugin.json with another version string.
set_version() { jq --arg v "$1" '.version = $v' "$TMP/plugin.json.real" > "$PJ"; }
set_version 0.0.1
g -C "$WORK" init -q -b main && g -C "$WORK" add -A && g -C "$WORK" commit -q -m plugin-old
OLD_PIN=$(g -C "$WORK" rev-parse HEAD)
g -C "$WORK" tag v0.0.1
set_version 0.0.2 && g -C "$WORK" commit -qam no-tag
NOTAG_PIN=$(g -C "$WORK" rev-parse HEAD)
set_version 0.0.3 && g -C "$WORK" commit -qam tag-elsewhere
ELSE_PIN=$(g -C "$WORK" rev-parse HEAD)
g -C "$WORK" tag v0.0.3 "$OLD_PIN"
set_version 0.1 && g -C "$WORK" commit -qam bad-version
BADV_PIN=$(g -C "$WORK" rev-parse HEAD)
cp "$TMP/plugin.json.real" "$PJ"
echo "# v-next" >> "$WORK/CONTRIBUTING.md" && g -C "$WORK" commit -qam plugin
PIN=$(g -C "$WORK" rev-parse HEAD)
g -C "$WORK" tag -a -m "release v$VERSION" "v$VERSION"
echo "# after the release" >> "$WORK/CONTRIBUTING.md" && g -C "$WORK" commit -qam after-release
AFTER_PIN=$(g -C "$WORK" rev-parse HEAD)
g -C "$WORK" checkout -q -b side "$OLD_PIN" && echo "unreviewed" > "$WORK/UNREVIEWED.md" && g -C "$WORK" add -A && g -C "$WORK" commit -qm side
SIDE_PIN=$(g -C "$WORK" rev-parse HEAD)
g -C "$WORK" checkout -q main
g -C "$WORK" push -q "$BARE" main "side:refs/pull/1/head" "refs/tags/v0.0.1" "refs/tags/v0.0.3" "refs/tags/v$VERSION"
g -C "$WORK" branch -q -D side

# A consumer: the plugin's fixture consumer plus a guard.conf and a settings pin.
C="$TMP/consumer"; mkdir -p "$C/.claude"
cp -R "$PLUGIN/scripts/tests/fixtures/consumer"/. "$C"/
cp "$PLUGIN/hooks/guard.conf.example" "$C/.claude/guard.conf"
mkdir -p "$C/frontend/app" "$C/backend/apps/python-api" "$C/.github/workflows"
# The example conf's must-pass rules read these workflows.
printf "name: Frontend CI\n# FRONTEND_RE='^frontend/'\n" > "$C/.github/workflows/ci.yml"
printf "name: Backend CI\n# BACKEND_RE='^backend/'\n" > "$C/.github/workflows/backend-ci.yml"
printf "name: Locked Core\n# LOCKED_RE='^frontend/app/lib/auth\\\\.ts$'\n" > "$C/.github/workflows/locked-core.yml"
# settings <ref> [source] [repo-or-url] [autoUpdate json]: the local bare repo
# is a "git" source with its url; the GitHub cases use "github" + "owner/repo".
settings() {
  local src=${2:-git} key=repo auto=${4:-false}
  [ "$src" = git ] && key=url
  printf '{"extraKnownMarketplaces":{"dev-brain":{"source":{"source":"%s","%s":"%s","ref":"%s"},"autoUpdate":%s}},"enabledPlugins":{"dev-brain@dev-brain":true}}\n' "$src" "$key" "${3:-$BARE}" "$1" "$auto" > "$C/.claude/settings.json"
}
# conf_version <x.y.z|->: the consumer's DEV_BRAIN_VERSION line ("-" = none).
conf_version() {
  grep -vE '^[[:space:]]*DEV_BRAIN_VERSION[[:space:]]*=' "$C/.claude/guard.conf" > "$C/.claude/guard.conf.new"
  [ "$1" = - ] || printf "DEV_BRAIN_VERSION='%s'\n" "$1" >> "$C/.claude/guard.conf.new"
  mv "$C/.claude/guard.conf.new" "$C/.claude/guard.conf"
}
settings "$PIN"
g -C "$C" init -q && g -C "$C" add -A && g -C "$C" commit -q -m consumer

mkdir -p "$TMP/home"
# run [mode...]: against the bare repository, no backoff, never a pre-set DEV_BRAIN_ROOT.
run() { OUT=$(cd "$C" && env -u DEV_BRAIN_ROOT -u GITHUB_ENV HOME="$TMP/home" DEV_BRAIN_URL="$BARE" DEV_BRAIN_FETCH_BACKOFF=0 bash "$SCRIPT" "$@" 2>&1); RC=$?; }
# run_gh [mode...]: against the default GitHub URL; every case using it must
# fail before the fetch (a wrong entry, or a correct entry with a branch ref).
run_gh() { OUT=$(cd "$C" && env -u DEV_BRAIN_ROOT -u GITHUB_ENV -u DEV_BRAIN_URL -u DEV_BRAIN_BRANCH HOME="$TMP/home" DEV_BRAIN_FETCH_TRIES=1 DEV_BRAIN_FETCH_BACKOFF=0 bash "$SCRIPT" "$@" 2>&1); RC=$?; }

echo "## the happy paths"
run plans
check "plans: the pinned commit is fetched, verified, on main, and plan_lint runs (TOTAL 0)" '[ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -q "dev-brain: $PIN verified (on main, release v$VERSION)" && printf "%s" "$OUT" | grep -qE "TOTAL[[:space:]]+0"' "$(printf '%s' "$OUT" | tail -3)"
check "plans: the pin is the commit its own release tag names (annotated tag peeled)" '[ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -q "release v$VERSION"' "$(printf '%s' "$OUT" | grep -E 'error|verified' | head -2)"
settings "$OLD_PIN"; conf_version 0.0.1
run plans
check "an older release on main is a valid pin (lightweight tag, DEV_BRAIN_VERSION matching it)" '[ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -q "$OLD_PIN verified (on main, release v0.0.1)"' "$(printf '%s' "$OUT" | grep -E 'error' | head -2)"
settings "$PIN"; cp "$PLUGIN/hooks/guard.conf.example" "$C/.claude/guard.conf"

echo "## a pin is a release: the commit its own version's tag names"
settings "$AFTER_PIN"
run plans
check "a main commit after the release, with the same version, is RED (local cache would keep the old code)" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "::error::.*tag v$VERSION names" && printf "%s" "$OUT" | grep -q "Pin the commit a v\* release tag points at"' "$(printf '%s' "$OUT" | grep -E 'error' | head -2)"
run guards
check "... in guards mode too, before any test runs" '[ "$RC" -eq 1 ] && ! printf "%s" "$OUT" | grep -q "check-conf:"'
OUT=$(cd "$C" && env -u DEV_BRAIN_ROOT -u GITHUB_ENV HOME="$TMP/home" DEV_BRAIN_URL="$BARE" DEV_BRAIN_FETCH_BACKOFF=0 GITHUB_ENV="$TMP/after.env" bash "$SCRIPT" fetch 2>&1); RC=$?
check "... and in fetch mode, with no DEV_BRAIN_ROOT handed to later steps" '[ "$RC" -eq 1 ] && [ ! -s "$TMP/after.env" ]'
settings "$NOTAG_PIN"; conf_version 0.0.2
run plans
check "a commit whose version has no release tag is RED (after the fetch retries)" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "::error::.*tag v0.0.2" && printf "%s" "$OUT" | grep -q "Pin the commit a v\* release tag points at"' "$(printf '%s' "$OUT" | grep -E 'error' | head -2)"
settings "$ELSE_PIN"; conf_version 0.0.3
run plans
check "a tag v<version> naming a different commit is RED" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "::error::.*tag v0.0.3 names $OLD_PIN"' "$(printf '%s' "$OUT" | grep -E 'error' | head -2)"
settings "$BADV_PIN"; conf_version 0.1
run plans
check "a malformed plugin.json version is RED before any tag fetch" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "::error::.*version .0\.1. .*not x.y.z" && ! printf "%s" "$OUT" | grep -q "fetch of tag"' "$(printf '%s' "$OUT" | grep -E 'error' | head -2)"
settings "$PIN"; cp "$PLUGIN/hooks/guard.conf.example" "$C/.claude/guard.conf"

echo "## DEV_BRAIN_VERSION in .claude/guard.conf"
conf_version -
run plans
check "no DEV_BRAIN_VERSION in guard.conf is RED" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "::error::.*DEV_BRAIN_VERSION" && printf "%s" "$OUT" | grep -q "DEV_BRAIN_VERSION=$VERSION"' "$(printf '%s' "$OUT" | grep -E 'error' | head -2)"
conf_version 9.9.9
run plans
check "a DEV_BRAIN_VERSION that differs from the pinned plugin.json is RED, naming both" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "::error::.*DEV_BRAIN_VERSION=9.9.9" && printf "%s" "$OUT" | grep -q "$VERSION"' "$(printf '%s' "$OUT" | grep -E 'error' | head -2)"
conf_version "$VERSION"
run plans
check "a DEV_BRAIN_VERSION equal to the pinned plugin.json is green" '[ "$RC" -eq 0 ]' "$(printf '%s' "$OUT" | grep -E 'error' | head -2)"
cp "$PLUGIN/hooks/guard.conf.example" "$C/.claude/guard.conf"
run guards
check "guards: check-conf, the hook self-tests and the command pins run from the pinned plugin" '[ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -q "TOTAL pass=" && printf "%s" "$OUT" | grep -q "check-conf: OK" && printf "%s" "$OUT" | grep -q "SUMMARY autopilot-pins.sh"' "$(printf '%s' "$OUT" | grep -E 'FAIL|error' | head -3)"
check "guards leaves no global git identity behind" '[ ! -f "$TMP/home/.gitconfig" ]'
OUT=$(cd "$C" && env -u DEV_BRAIN_ROOT -u GITHUB_ENV STUB_HOOK_FAIL=1 HOME="$TMP/home" DEV_BRAIN_URL="$BARE" DEV_BRAIN_FETCH_BACKOFF=0 bash "$SCRIPT" guards 2>&1); RC=$?
check "guards: a red hook suite is RED, and the command pins still run after it" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "hook self-tests failed" && printf "%s" "$OUT" | grep -q "SUMMARY autopilot-pins.sh"' "$(printf '%s' "$OUT" | grep -E 'error' | head -3)"

echo "## DEV_BRAIN_HOOK_SUITE: the hook suite only when the pin changes"
MARK="$TMP/hook-suite-ran"
# hs <value|-> : guards with DEV_BRAIN_HOOK_SUITE=<value> ("-" = unset); MARKED=yes when the stub suite ran.
hs() {
  rm -f "$MARK"
  if [ "$1" = - ]; then
    OUT=$(cd "$C" && env -u DEV_BRAIN_ROOT -u GITHUB_ENV -u DEV_BRAIN_HOOK_SUITE STUB_HOOK_MARK="$MARK" HOME="$TMP/home" DEV_BRAIN_URL="$BARE" DEV_BRAIN_FETCH_BACKOFF=0 bash "$SCRIPT" guards 2>&1); RC=$?
  else
    OUT=$(cd "$C" && env -u DEV_BRAIN_ROOT -u GITHUB_ENV DEV_BRAIN_HOOK_SUITE="$1" STUB_HOOK_MARK="$MARK" HOME="$TMP/home" DEV_BRAIN_URL="$BARE" DEV_BRAIN_FETCH_BACKOFF=0 bash "$SCRIPT" guards 2>&1); RC=$?
  fi
  if [ -f "$MARK" ]; then MARKED=yes; else MARKED=no; fi
}
hs skip
check "guards, DEV_BRAIN_HOOK_SUITE=skip: the hook suite (run-all.sh) is not invoked" '[ "$RC" -eq 0 ] && [ "$MARKED" = no ] && ! printf "%s" "$OUT" | grep -q "TOTAL pass="' "marked=$MARKED $(printf '%s' "$OUT" | grep -E 'TOTAL|error' | head -2)"
check "guards, DEV_BRAIN_HOOK_SUITE=skip: check-conf and the command pins still run" '[ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -q "check-conf: OK" && printf "%s" "$OUT" | grep -q "SUMMARY autopilot-pins.sh"' "$(printf '%s' "$OUT" | grep -E 'FAIL|error' | head -3)"
check "guards, DEV_BRAIN_HOOK_SUITE=skip: one notice line says the suite was skipped and why" '[ "$(printf "%s\n" "$OUT" | grep -c "^::notice::dev-brain hook self-tests skipped (DEV_BRAIN_HOOK_SUITE=skip)")" -eq 1 ] && printf "%s" "$OUT" | grep -q "pin did not change"' "$(printf '%s' "$OUT" | grep -i notice | head -2)"
printf '# empty but for the version\nDEV_BRAIN_VERSION=%s\n' "$VERSION" > "$C/.claude/guard.conf"
hs skip
check "guards, DEV_BRAIN_HOOK_SUITE=skip: an invalid guard.conf is still RED (check-conf always runs)" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "GUARD_EXPECTED_ROW is unset"'
cp "$PLUGIN/hooks/guard.conf.example" "$C/.claude/guard.conf"
hs -
check "guards, DEV_BRAIN_HOOK_SUITE unset (the default): the hook suite runs" '[ "$RC" -eq 0 ] && [ "$MARKED" = yes ] && printf "%s" "$OUT" | grep -q "TOTAL pass=" && ! printf "%s" "$OUT" | grep -q "hook self-tests skipped"' "marked=$MARKED"
hs run
check "guards, DEV_BRAIN_HOOK_SUITE=run: the hook suite runs" '[ "$RC" -eq 0 ] && [ "$MARKED" = yes ]' "marked=$MARKED"
hs skpi
check "guards, an unknown DEV_BRAIN_HOOK_SUITE value is a usage error before any fetch (never a silent skip)" '[ "$RC" -eq 2 ] && [ "$MARKED" = no ] && printf "%s" "$OUT" | grep -q "DEV_BRAIN_HOOK_SUITE" && ! printf "%s" "$OUT" | grep -q "fetching"' "$(printf '%s' "$OUT" | head -2)"

echo "## fetch mode: one fetch per job"
ENVF="$TMP/github.env"; : > "$ENVF"
OUT=$(cd "$C" && env -u DEV_BRAIN_ROOT HOME="$TMP/home" DEV_BRAIN_URL="$BARE" DEV_BRAIN_FETCH_BACKOFF=0 GITHUB_ENV="$ENVF" bash "$SCRIPT" fetch 2>&1); RC=$?
FETCHED=$(sed -n 's/^DEV_BRAIN_ROOT=//p' "$ENVF")
check "fetch: verifies the pin and appends DEV_BRAIN_ROOT=<dir> to \$GITHUB_ENV" '[ "$RC" -eq 0 ] && [ -n "$FETCHED" ] && [ -d "$FETCHED" ] && [ "$(git -C "$FETCHED" rev-parse HEAD)" = "$PIN" ]' "$(printf '%s' "$OUT" | tail -2)"
check "fetch: the clone's scripts are executable (chmod inside the clone only)" '[ -x "$FETCHED/hooks/on-stop.sh" ]'
OUT=$(cd "$C" && env -u GITHUB_ENV HOME="$TMP/home" DEV_BRAIN_URL="$TMP/nowhere.git" DEV_BRAIN_ROOT="$FETCHED" bash "$SCRIPT" plans 2>&1); RC=$?
check "plans with DEV_BRAIN_ROOT reuses the clone and does not fetch again (the URL is unreachable here)" '[ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -q "reusing " && ! printf "%s" "$OUT" | grep -q "fetching"' "$(printf '%s' "$OUT" | grep error | head -2)"
OUT=$(cd "$C" && env -u GITHUB_ENV HOME="$TMP/home" DEV_BRAIN_URL="$TMP/nowhere.git" DEV_BRAIN_ROOT="$FETCHED" bash "$SCRIPT" fetch 2>&1); RC=$?
check "fetch with DEV_BRAIN_ROOT already set is a no-op" '[ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -q "nothing to fetch"'
rm -rf "$FETCHED"
OUT=$(cd "$C" && env -u DEV_BRAIN_ROOT -u GITHUB_ENV HOME="$TMP/home" DEV_BRAIN_URL="$BARE" DEV_BRAIN_FETCH_BACKOFF=0 bash "$SCRIPT" fetch 2>&1); RC=$?
check "fetch without \$GITHUB_ENV prints the DEV_BRAIN_ROOT to use" '[ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -q "DEV_BRAIN_ROOT="'
rm -rf "$(printf '%s' "$OUT" | sed -n 's/.*DEV_BRAIN_ROOT=\([^ ]*\).*/\1/p' | tail -1)"

echo "## the pin"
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
check "a well-formed SHA that is not on the repository is RED after 3 tries (failed fetch)" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "could not fetch commit" && printf "%s" "$OUT" | grep -q "try 1/3" && printf "%s" "$OUT" | grep -q "try 2/3" && ! printf "%s" "$OUT" | grep -q "try 3/3"' "$(printf '%s' "$OUT" | tail -2)"
settings "$SIDE_PIN"
run plans
check "a commit that exists only on a pull-request ref is RED (not on main)" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "is not on its main branch"' "$(printf '%s' "$OUT" | tail -2)"
run guards
check "... in guards mode too, before any test runs" '[ "$RC" -eq 1 ] && ! printf "%s" "$OUT" | grep -q "check-conf:"'
settings "$PIN"
rm "$C/.claude/settings.json"
run plans
check "no settings file is RED" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "missing"'
printf 'not json' > "$C/.claude/settings.json"
run plans
check "an unparseable settings file is RED" '[ "$RC" -eq 1 ]'
printf '{"enabledPlugins":{}}' > "$C/.claude/settings.json"
run plans
check "a settings file without the dev-brain entry is RED" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "no extraKnownMarketplaces.dev-brain"'
settings "$PIN"
OUT=$(cd "$C" && env -u DEV_BRAIN_ROOT HOME="$TMP/home" DEV_BRAIN_URL="$TMP/nowhere.git" DEV_BRAIN_FETCH_BACKOFF=0 bash "$SCRIPT" plans 2>&1); RC=$?
check "an unreachable repository is RED, never a warning (the entry names that url)" '[ "$RC" -eq 1 ] && ! printf "%s" "$OUT" | grep -q "::warning::" && printf "%s" "$OUT" | grep -q "source.url must be"'
settings "$PIN" git "$TMP/nowhere.git"
OUT=$(cd "$C" && env -u DEV_BRAIN_ROOT HOME="$TMP/home" DEV_BRAIN_URL="$TMP/nowhere.git" DEV_BRAIN_FETCH_BACKOFF=0 bash "$SCRIPT" plans 2>&1); RC=$?
check "an unreachable repository with a matching entry is RED at the fetch" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "could not fetch commit"'

echo "## the marketplace entry must install what CI certifies (checked before any fetch)"
settings main github grace188031/dev-brain
run_gh plans
check "GitHub URL: the right entry passes the source check (control: it fails later, at the pin format)" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "full 40-character" && ! printf "%s" "$OUT" | grep -qE "source\.(source|repo|url) must be|autoUpdate must be"' "$(printf '%s' "$OUT" | head -3)"
settings "$PIN" github someone-else/dev-brain
run_gh plans
check "GitHub URL: source.repo naming a fork is RED before the fetch" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "source.repo must be \"grace188031/dev-brain\"" && ! printf "%s" "$OUT" | grep -q "fetching"'
settings "$PIN" git https://github.com/grace188031/dev-brain
run_gh plans
check "GitHub URL: source.source \"git\" instead of \"github\" is RED before the fetch" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "source.source must be \"github\"" && ! printf "%s" "$OUT" | grep -q "fetching"'
settings "$PIN" github grace188031/dev-brain true
run_gh plans
check "GitHub URL: autoUpdate true is RED before the fetch" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "autoUpdate must be false (got true)" && ! printf "%s" "$OUT" | grep -q "fetching"'
printf '{"extraKnownMarketplaces":{"dev-brain":{"source":{"source":"github","repo":"grace188031/dev-brain","ref":"%s"}}}}\n' "$PIN" > "$C/.claude/settings.json"
run_gh plans
check "GitHub URL: a missing autoUpdate is RED before the fetch (it must be false explicitly)" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "autoUpdate must be false (got null)" && ! printf "%s" "$OUT" | grep -q "fetching"'
settings main github GRACE188031/dev-brain.git
run_gh plans
check "GitHub URL: repo case and a .git suffix do not matter" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "full 40-character" && ! printf "%s" "$OUT" | grep -qE "source\.(source|repo|url) must be|autoUpdate must be"'
settings "$PIN" github grace188031/dev-brain
OUT=$(cd "$C" && env -u DEV_BRAIN_ROOT HOME="$TMP/home" DEV_BRAIN_URL="$BARE" DEV_BRAIN_FETCH_BACKOFF=0 bash "$SCRIPT" plans 2>&1); RC=$?
check "local URL: a \"github\" entry is RED (CI would certify one source while Claude Code installs another)" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "source.source must be \"git\""'
settings "$PIN"

echo "## guard.conf and the generator helper"
printf '# empty but for the version\nDEV_BRAIN_VERSION=%s\n' "$VERSION" > "$C/.claude/guard.conf"
run guards
check "a guard.conf without GUARD_EXPECTED_ROW fails check-conf (RED)" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "GUARD_EXPECTED_ROW is unset"'
cp "$PLUGIN/hooks/guard.conf.example" "$C/.claude/guard.conf"
# A python3 shim: the inline helper (invoked as `python3 -I -`) prints nothing
# or crashes; every other python3 call goes to the real interpreter.
REAL_PY=$(command -v python3)
mk_shim() { # <behaviour: empty|crash>
  mkdir -p "$TMP/shim"
  printf '#!/usr/bin/env bash\nif [ "$1" = -I ] && [ "$2" = - ]; then cat >/dev/null; %s; fi\nexec %q "$@"\n' "$1" "$REAL_PY" > "$TMP/shim/python3"
  chmod +x "$TMP/shim/python3"
}
mk_shim 'exit 0'
OUT=$(cd "$C" && env -u DEV_BRAIN_ROOT PATH="$TMP/shim:$PATH" HOME="$TMP/home" DEV_BRAIN_URL="$BARE" DEV_BRAIN_FETCH_BACKOFF=0 bash "$SCRIPT" plans 2>&1); RC=$?
check "a generator helper that prints nothing is RED, never a silent skip" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "generator helper failed (rc=0"' "$(printf '%s' "$OUT" | tail -2)"
mk_shim 'exit 3'
OUT=$(cd "$C" && env -u DEV_BRAIN_ROOT PATH="$TMP/shim:$PATH" HOME="$TMP/home" DEV_BRAIN_URL="$BARE" DEV_BRAIN_FETCH_BACKOFF=0 bash "$SCRIPT" plans 2>&1); RC=$?
check "a generator helper that crashes is RED" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "generator helper failed (rc=3"'
rm -rf "$TMP/shim"
printf 'raise SystemExit("planted json.py imported")\n' > "$C/json.py"
run plans
check "a json.py planted at the consumer root is not imported by the helper (python3 -I)" '[ "$RC" -eq 0 ] && ! printf "%s" "$OUT" | grep -q "planted"' "$(printf '%s' "$OUT" | grep -E 'planted|error' | head -2)"
rm -f "$C/json.py"
printf '{"plans": [], "generators": {"schema": "frontend/app/prisma/schema.prisma"}}\n' > "$C/plan_sync/board.config.json"
run plans
check "a generators.schema without the schema file: the generator check is RED" '[ "$RC" -eq 1 ]'
g -C "$C" checkout -q -- plan_sync/board.config.json

echo "## local runs"
OUT=$(cd "$C" && env -u GITHUB_ENV DEV_BRAIN_ROOT="$PLUGIN" bash "$SCRIPT" plans 2>&1); RC=$?
check "DEV_BRAIN_ROOT runs the local checkout without a fetch" '[ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -q "reusing"'
OUT=$(cd "$C" && env -u GITHUB_ENV DEV_BRAIN_ROOT="$TMP/nowhere" bash "$SCRIPT" plans 2>&1); RC=$?
check "a DEV_BRAIN_ROOT that is not a directory is RED" '[ "$RC" -eq 1 ]'
OUT=$(cd "$C" && env -u DEV_BRAIN_ROOT -u GITHUB_ENV bash "$SCRIPT" bogus 2>&1); RC=$?
check "an unknown mode is a usage error" '[ "$RC" -eq 2 ]'

echo "## this test outside dev-brain"
O="$TMP/other"; mkdir -p "$O/.github/scripts/tests"; cp "$SCRIPT" "$O/.github/scripts/"; cp "$0" "$O/.github/scripts/tests/"
OUT=$(cd "$O" && env -u DEV_BRAIN_ROOT -u DEV_BRAIN_TEST_PLUGIN bash "$O/.github/scripts/tests/$(basename "$0")" 2>&1); RC=$?
check "no plugin to test against (a consumer without the fetch step): SKIP and RED, never pass=0 fail=0" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "^SKIP" && printf "%s" "$OUT" | grep -q "pass=0 fail=1"' "$(printf '%s' "$OUT" | tail -2)"

echo "SUMMARY $(basename "$0") pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
