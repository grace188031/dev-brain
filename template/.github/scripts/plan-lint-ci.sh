#!/usr/bin/env bash
# plan-lint-ci.sh [fetch|guards|plans|all]: run the dev-brain checks on CI,
# from the plugin version this repository PINS.
#
# The tools and the guard hooks live in the public dev-brain repository, not
# here. This script reads the pin from .claude/settings.json
# (extraKnownMarketplaces.dev-brain: source.ref, a full 40-character commit
# SHA) and checks, in this order, each one RED on failure:
#   1. the marketplace entry installs what CI certifies: source.source and
#      source.repo (or source.url) name the dev-brain repository this script
#      fetches from, autoUpdate is false (a moving pin is no pin), and
#      source.ref is a full 40-character SHA;
#   2. exactly the pinned commit is fetched from https://github.com/grace188031/dev-brain
#      with no token (git init + fetch --depth 1 <sha>, up to 3 tries with a
#      short backoff for a transient GitHub error) and `git rev-parse HEAD`
#      equals the pin;
#   3. provenance: the pin is an ancestor of the repository's `main` (the
#      branch is fetched with the pin as the shallow boundary, so when the pin
#      is on main only the commits after it come down). A fetch by SHA from
#      the upstream URL also serves commits that exist only on a fork or a
#      pull-request ref, so a SHA alone can be unreviewed code. Not on main is
#      RED;
#   4. a pin is a release: the pinned commit's .claude-plugin/plugin.json
#      version must be x.y.z, this repository's .claude/guard.conf must say
#      DEV_BRAIN_VERSION=<that version> (read with sed, never sourced), and
#      the tag v<version> (fetched from the same URL, --depth 1, with the same
#      retries; annotated or lightweight, peeled) must name exactly the pin.
#      Claude Code installs a new copy of a plugin only when its version
#      changes, so a pin moved to a later main commit with the same version
#      would leave every local install on the old code while CI certifies
#      the new one. A malformed version, a missing or different
#      DEV_BRAIN_VERSION, a missing tag or a tag on another commit is RED.
# Then it runs, against THIS checkout:
#   guards: this repository's .claude/guard.conf validated by the pinned
#           plugin (hooks/tests/check-conf.sh), the plugin's hook self-tests
#           (hooks/tests/run-all.sh, unless DEV_BRAIN_HOOK_SUITE=skip) and the command pins
#           (scripts/ci/tests/autopilot-pins.sh with CONSUMER_ROOT=.)
#   plans:  plan_lint.py over every plan in plan_sync/board.config.json, and
#           the doc generators' --check / --offline-check when the config
#           enables them (generators.schema, generators.apiDir)
#   all:    both
#   fetch:  steps 1-4 only, keeping the clone, and appends
#           DEV_BRAIN_ROOT=<dir> to $GITHUB_ENV so the later guards/plans
#           steps of the SAME job reuse it (one fetch per job). With
#           DEV_BRAIN_ROOT set, guards/plans skip steps 1-4: `fetch` did them,
#           or the caller chose a local checkout for a local run.
# Order in a workflow: fetch, then plans/guards, then any project-owned code,
# so no PR code runs before the pin is verified (see locked-core.yml).
# A missing or malformed pin, a wrong source, a failed fetch, a SHA mismatch,
# a pin off main, a pin that is not its version's release (or disagrees with
# DEV_BRAIN_VERSION), or a generator helper that prints nothing is RED: this gate
# never degrades to a warning. Environment: DEV_BRAIN_URL overrides the
# repository URL (the self-test points it at a local bare repository, and the
# source check derives its expectations from the URL); DEV_BRAIN_BRANCH the
# provenance branch (main); DEV_BRAIN_SETTINGS the settings file;
# DEV_BRAIN_FETCH_TRIES / DEV_BRAIN_FETCH_BACKOFF the retry count and the
# backoff unit in seconds; DEV_BRAIN_HOOK_SUITE whether `guards` runs the
# plugin's hook suite (hooks/tests/run-all.sh): `run` (the default, also when
# unset or empty) or `skip`. That suite tests the pinned commit against its
# own fixtures, which dev-brain's CI already certified, so in a consumer it
# says something new only when the pin moves: locked-core.yml passes `skip`
# unless the PR changes .claude/settings.json. `skip` prints one notice line;
# check-conf and the command pins always run; any other value is a usage
# error (exit 2), never a silent skip. The script leaves no trace on the machine: no
# global git config (a missing identity is supplied through GIT_AUTHOR_* /
# GIT_COMMITTER_* for the hook self-tests' throwaway commits), and chmod only
# inside its own temporary clone, never on a DEV_BRAIN_ROOT checkout.
# Self-test: .github/scripts/tests/test-plan-lint-ci.sh (no network).
#
# Usage: bash .github/scripts/plan-lint-ci.sh [fetch|guards|plans|all]   (from the repo root)
set -uo pipefail

MODE=${1:-all}
case $MODE in fetch|guards|plans|all) ;; *) echo "usage: plan-lint-ci.sh [fetch|guards|plans|all]" >&2; exit 2 ;; esac
HOOK_SUITE=${DEV_BRAIN_HOOK_SUITE:-run}
case $HOOK_SUITE in run|skip) ;; *) echo "::error::DEV_BRAIN_HOOK_SUITE must be run or skip (got '$HOOK_SUITE')." >&2; exit 2 ;; esac
ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
CONFIG="$ROOT/plan_sync/board.config.json"
SETTINGS=${DEV_BRAIN_SETTINGS:-$ROOT/.claude/settings.json}
URL=${DEV_BRAIN_URL:-https://github.com/grace188031/dev-brain}
BRANCH=${DEV_BRAIN_BRANCH:-main}
TRIES=${DEV_BRAIN_FETCH_TRIES:-3}
BACKOFF=${DEV_BRAIN_FETCH_BACKOFF:-3}

# What the marketplace entry must say, derived from the URL: a GitHub URL
# means source "github" with repo "<owner>/<repo>"; any other URL (a local
# bare repository in the self-test) means source "git" with that url.
if [[ $URL =~ ^https://github\.com/([^/[:space:]]+/[^/[:space:]]+)/?$ ]]; then
  WANT_SOURCE=github; WANT_REPO=${BASH_REMATCH[1]%.git}; WANT_KEY=repo
else
  WANT_SOURCE=git; WANT_REPO=$URL; WANT_KEY=url
fi

# fetch_retry <what> <git fetch arguments...>: up to $TRIES attempts, backoff
# BACKOFF, 2*BACKOFF, ... seconds between them; fails closed after the last.
fetch_retry() {
  local what=$1 try=1; shift
  while :; do
    git -C "$PLUGIN" fetch -q "$@" && return 0
    [ "$try" -ge "$TRIES" ] && return 1
    echo "dev-brain: fetch of $what failed (try $try/$TRIES); retrying in $((BACKOFF * try)) s"
    sleep "$((BACKOFF * try))"
    try=$((try + 1))
  done
}

# ── the pin ──
if [ -n "${DEV_BRAIN_ROOT:-}" ]; then
  PLUGIN=$(cd "$DEV_BRAIN_ROOT" 2>/dev/null && pwd -P) || { echo "::error::DEV_BRAIN_ROOT=$DEV_BRAIN_ROOT is not a directory."; exit 1; }
  [ -f "$PLUGIN/scripts/plan_lint.py" ] || { echo "::error::DEV_BRAIN_ROOT=$DEV_BRAIN_ROOT is not a dev-brain checkout."; exit 1; }
  echo "dev-brain: reusing $PLUGIN (DEV_BRAIN_ROOT: verified by an earlier \`fetch\` step, or a local checkout; the pin is not re-checked here)"
  if [ "$MODE" = fetch ]; then echo "dev-brain: fetch: DEV_BRAIN_ROOT is already set; nothing to fetch"; exit 0; fi
else
  [ -f "$SETTINGS" ] || { echo "::error::$SETTINGS is missing; the dev-brain plugin must be declared and pinned there."; exit 1; }
  ENTRY=$(jq -c '.extraKnownMarketplaces["dev-brain"] // empty' "$SETTINGS" 2>/dev/null) || { echo "::error::$SETTINGS is not valid JSON."; exit 1; }
  [ -n "$ENTRY" ] || { echo "::error::$SETTINGS has no extraKnownMarketplaces.dev-brain entry."; exit 1; }
  # The entry must install the same repository CI certifies, and never move.
  GOT_SOURCE=$(jq -r '.source.source // empty' <<< "$ENTRY")
  GOT_REPO=$(jq -r --arg k "$WANT_KEY" '.source[$k] // empty' <<< "$ENTRY")
  GOT_AUTO=$(jq -c '.autoUpdate' <<< "$ENTRY")
  [ "$GOT_SOURCE" = "$WANT_SOURCE" ] || { echo "::error::extraKnownMarketplaces.dev-brain.source.source must be \"$WANT_SOURCE\" (got '${GOT_SOURCE:-missing}'): CI certifies $URL, so Claude Code must install from the same place."; exit 1; }
  if [ "$(printf '%s' "$GOT_REPO" | tr '[:upper:]' '[:lower:]' | sed -E 's/\.git$//; s#/$##')" != "$(printf '%s' "$WANT_REPO" | tr '[:upper:]' '[:lower:]' | sed -E 's/\.git$//; s#/$##')" ]; then
    echo "::error::extraKnownMarketplaces.dev-brain.source.$WANT_KEY must be \"$WANT_REPO\" (got '${GOT_REPO:-missing}'): CI certifies $URL, so Claude Code must install from the same place."; exit 1
  fi
  [ "$GOT_AUTO" = false ] || { echo "::error::extraKnownMarketplaces.dev-brain.autoUpdate must be false (got ${GOT_AUTO:-missing}): with auto-update on, the installed plugin is not the pinned commit CI checked."; exit 1; }
  PIN=$(jq -r '.source.ref // empty' <<< "$ENTRY")
  if ! [[ $PIN =~ ^[0-9a-f]{40}$ ]]; then
    echo "::error::the dev-brain pin must be a full 40-character lowercase commit SHA (extraKnownMarketplaces.dev-brain.source.ref in $SETTINGS); got '${PIN:-missing}'. A branch, 'latest' or a tag can move."
    exit 1
  fi
  PLUGIN=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/dev-brain.XXXXXX")
  # In fetch mode the clone outlives this process (the later steps reuse it).
  [ "$MODE" = fetch ] || trap 'rm -rf "$PLUGIN"' EXIT
  echo "dev-brain: fetching $PIN from $URL"
  git -C "$PLUGIN" init -q || { echo "::error::git init failed in $PLUGIN."; exit 1; }
  if ! fetch_retry "commit $PIN" --depth 1 "$URL" "$PIN"; then
    echo "::error::could not fetch commit $PIN from $URL in $TRIES tries: the repository must be public and the commit must exist there. Fail closed."
    exit 1
  fi
  git -C "$PLUGIN" -c advice.detachedHead=false checkout -q FETCH_HEAD || { echo "::error::could not check out $PIN. Fail closed."; exit 1; }
  HEAD=$(git -C "$PLUGIN" rev-parse HEAD)
  if [ "$HEAD" != "$PIN" ]; then
    echo "::error::fetched $HEAD but the pin is $PIN. Fail closed."
    exit 1
  fi
  # Provenance: the pin must be on the repository's default branch.
  if ! fetch_retry "branch $BRANCH" "$URL" "+refs/heads/$BRANCH:refs/remotes/upstream/$BRANCH"; then
    echo "::error::could not fetch branch $BRANCH of $URL in $TRIES tries, so the pin's provenance cannot be checked. Fail closed."
    exit 1
  fi
  if ! git -C "$PLUGIN" merge-base --is-ancestor "$PIN" "refs/remotes/upstream/$BRANCH"; then
    echo "::error::commit $PIN exists on $URL but is not on its $BRANCH branch: a commit reachable only from a fork, a pull-request ref or a side branch is not reviewed code. Pin a commit on $BRANCH. Fail closed."
    exit 1
  fi
  # A pin is a release. Claude Code installs a new copy of a plugin only when
  # its version changes, so a pin moved to a later commit with the same
  # plugin.json version leaves every local cache on the old code while CI
  # certifies the new one.
  FIX="Pin the commit a v* release tag points at (git rev-parse 'v<version>^{commit}'), never an arbitrary $BRANCH commit, and set DEV_BRAIN_VERSION in .claude/guard.conf to that version in the same change."
  PIN_VERSION=$(jq -r '.version // empty' "$PLUGIN/.claude-plugin/plugin.json" 2>/dev/null)
  if ! [[ $PIN_VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "::error::the pinned commit's .claude-plugin/plugin.json version '${PIN_VERSION:-missing}' is not x.y.z, so it cannot be a release. $FIX Fail closed."
    exit 1
  fi
  CONF_FILE="$ROOT/.claude/guard.conf"
  # Read like the hooks read guard.conf (hooks/lib/guard.sh): sed, never sourced; the last line wins.
  CONF_VERSION=$(sed -nE 's/^[[:space:]]*DEV_BRAIN_VERSION[[:space:]]*=[[:space:]]*//p' "$CONF_FILE" 2>/dev/null \
    | sed -E "s/^'(.*)'[[:space:]]*(#.*)?\$/\1/; s/^\"(.*)\"[[:space:]]*(#.*)?\$/\1/; s/[[:space:]]+\$//" | tail -1)
  if [ -z "$CONF_VERSION" ]; then
    echo "::error::.claude/guard.conf has no DEV_BRAIN_VERSION: add DEV_BRAIN_VERSION=$PIN_VERSION (the pinned plugin's version), so a session can tell when its installed plugin is not the pinned one. Fail closed."
    exit 1
  fi
  if [ "$CONF_VERSION" != "$PIN_VERSION" ]; then
    echo "::error::.claude/guard.conf says DEV_BRAIN_VERSION=$CONF_VERSION but the pinned commit $PIN is version $PIN_VERSION: bump source.ref and DEV_BRAIN_VERSION together. Fail closed."
    exit 1
  fi
  TAG="v$PIN_VERSION"
  if ! fetch_retry "tag $TAG" --no-tags --depth 1 "$URL" "+refs/tags/$TAG:refs/tags/$TAG"; then
    echo "::error::the pinned commit $PIN is version $PIN_VERSION, but tag $TAG could not be fetched from $URL in $TRIES tries: that version is not released. $FIX Fail closed."
    exit 1
  fi
  TAGGED=$(git -C "$PLUGIN" rev-parse -q --verify "refs/tags/$TAG^{commit}" 2>/dev/null)
  if [ "$TAGGED" != "$PIN" ]; then
    echo "::error::the pin $PIN is version $PIN_VERSION, but release tag $TAG names ${TAGGED:-no commit}: a commit that is not its version's release is never installed by Claude Code (the version did not change, so local caches keep the old code). $FIX Fail closed."
    exit 1
  fi
  echo "dev-brain: $HEAD verified (on $BRANCH, release $TAG)"
  chmod +x "$PLUGIN"/hooks/*.sh "$PLUGIN"/hooks/tests/*.sh "$PLUGIN"/scripts/ci/*.sh "$PLUGIN"/scripts/ci/tests/*.sh 2>/dev/null || true
  if [ "$MODE" = fetch ]; then
    if [ -n "${GITHUB_ENV:-}" ]; then
      echo "DEV_BRAIN_ROOT=$PLUGIN" >> "$GITHUB_ENV"
      echo "dev-brain: DEV_BRAIN_ROOT=$PLUGIN appended to \$GITHUB_ENV; the later steps of this job reuse it"
    else
      echo "dev-brain: run the next modes with DEV_BRAIN_ROOT=$PLUGIN (no \$GITHUB_ENV to append to)"
    fi
    exit 0
  fi
fi
[ -f "$PLUGIN/scripts/plan_lint.py" ] || { echo "::error::the pinned dev-brain commit has no scripts/plan_lint.py."; exit 1; }
# The hook self-tests commit in throwaway repos; a runner has no identity.
# Supplied through the environment, never written to the machine.
if ! git config user.email >/dev/null 2>&1; then
  export GIT_AUTHOR_NAME=ci GIT_AUTHOR_EMAIL=ci@example.invalid GIT_COMMITTER_NAME=ci GIT_COMMITTER_EMAIL=ci@example.invalid
fi

rc=0
if [ "$MODE" = guards ] || [ "$MODE" = all ]; then
  # The consumer's configuration first: an invalid guard.conf makes the rest moot,
  # and the full hook suite takes minutes.
  echo "== this repository's .claude/guard.conf, read by the pinned plugin"
  bash "$PLUGIN/hooks/tests/check-conf.sh" "$ROOT" || { echo "::error::.claude/guard.conf is not valid for the pinned plugin; fix it before the hook self-tests run."; exit 1; }
  if [ "$HOOK_SUITE" = skip ]; then
    echo "::notice::dev-brain hook self-tests skipped (DEV_BRAIN_HOOK_SUITE=skip): the plugin pin did not change, and dev-brain's own CI certified the pinned commit's hook suite; check-conf and the command pins still run."
  else
    echo "== dev-brain hook self-tests"
    bash "$PLUGIN/hooks/tests/run-all.sh" || { echo "::error::the pinned plugin's hook self-tests failed."; rc=1; }
  fi
  echo "== command pins against this repository"
  CONSUMER_ROOT="$ROOT" bash "$PLUGIN/scripts/ci/tests/autopilot-pins.sh" || { echo "::error::the command pins failed."; rc=1; }
fi

if [ "$MODE" = plans ] || [ "$MODE" = all ]; then
  if [ ! -f "$CONFIG" ]; then
    echo "::error::plan_sync/board.config.json is missing; every consumer of dev-brain needs it (see the plugin's CONTRIBUTING.md)."
    exit 1
  fi
  echo "== plan lint"
  python3 "$PLUGIN/scripts/plan_lint.py" --root "$ROOT" || rc=1
  # Generator checks: only what the config enables. -I: isolated mode, so a
  # json.py planted at the consumer root is not imported by this helper.
  GENS=$(python3 -I - "$CONFIG" <<'PY'
import json, sys
try:
    cfg = json.load(open(sys.argv[1], encoding="utf-8"))
except (OSError, ValueError) as exc:
    print(f"error {exc}")
    sys.exit(0)
gens = cfg.get("generators") if isinstance(cfg, dict) else None
if not isinstance(gens, dict):
    print("none")
    sys.exit(0)
flags = []
if gens.get("schema"):
    flags.append("schema")
if gens.get("apiDir"):
    flags.append("api")
print(" ".join(flags) or "empty")
PY
  ); GENS_RC=$?
  if [ "$GENS_RC" -ne 0 ] || [ -z "$GENS" ]; then
    echo "::error::the generator helper failed (rc=$GENS_RC, output '${GENS:-}'); the generated-doc checks cannot be decided, so this is RED, not a skip."
    rc=1
  else
    case "$GENS" in
      error*) echo "::error::plan_sync/board.config.json: ${GENS#error }"; rc=1 ;;
      none) echo "::notice::plan_sync/board.config.json has no \`generators\` block; the generated-doc checks are skipped." ;;
      empty) echo "::notice::\`generators\` sets neither \`schema\` nor \`apiDir\`; the generated-doc checks are skipped." ;;
      *)
        for g in $GENS; do
          case "$g" in
            schema)
              TOOL="$PLUGIN/scripts/docs/prisma_to_mermaid.py"
              python3 "$TOOL" --root "$ROOT" --check || { echo "::error::the database doc's generated blocks are stale: run python3 \${CLAUDE_PLUGIN_ROOT}/scripts/docs/prisma_to_mermaid.py and commit the doc (never edit inside its generated markers)."; rc=1; } ;;
            api)
              TOOL="$PLUGIN/scripts/docs/openapi_to_table.py"
              python3 "$TOOL" --root "$ROOT" --offline-check || { echo "::error::the API contract doc's generated block is stale: run python3 \${CLAUDE_PLUGIN_ROOT}/scripts/docs/openapi_to_table.py with the API's interpreter and commit the doc (never edit inside its generated markers)."; rc=1; } ;;
            *) echo "::error::unknown generator flag '$g' from the helper."; rc=1 ;;
          esac
        done ;;
    esac
  fi
fi

if [ "$rc" -ne 0 ]; then
  echo "::error::dev-brain checks failed (mode $MODE); run them locally with DEV_BRAIN_ROOT=<plugin checkout> bash .github/scripts/plan-lint-ci.sh $MODE"
fi
exit "$rc"
