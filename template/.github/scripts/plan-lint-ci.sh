#!/usr/bin/env bash
# plan-lint-ci.sh [guards|plans|all]: run the dev-brain checks on CI, from the
# plugin version this repository PINS.
#
# The tools and the guard hooks live in the public dev-brain repository, not
# here. This script reads the pin from .claude/settings.json
# (extraKnownMarketplaces.dev-brain.source.ref, a full 40-character commit
# SHA), fetches exactly that commit from https://github.com/grace188031/dev-brain
# with no token (git init + fetch --depth 1 <sha>), verifies that
# `git rev-parse HEAD` equals the pin, and runs against THIS checkout:
#   guards: the plugin's hook self-tests (hooks/tests/run-all.sh), this
#           repository's .claude/guard.conf validated by the pinned plugin
#           (hooks/tests/check-conf.sh), and the command pins
#           (scripts/ci/tests/autopilot-pins.sh with CONSUMER_ROOT=.)
#   plans:  plan_lint.py over every plan in plan_sync/board.config.json, and
#           the doc generators' --check / --offline-check when the config
#           enables them (generators.schema, generators.apiDir)
#   all:    both (the default)
# A missing or malformed pin, a failed fetch or a SHA mismatch is RED: this
# gate never degrades to a warning. DEV_BRAIN_URL overrides the repository URL
# (the self-test points it at a local bare repository); DEV_BRAIN_SETTINGS the
# settings file; DEV_BRAIN_ROOT skips the fetch and uses a checkout (local runs).
#
# Usage: bash .github/scripts/plan-lint-ci.sh [guards|plans|all]   (from the repo root)
set -uo pipefail

MODE=${1:-all}
case $MODE in guards|plans|all) ;; *) echo "usage: plan-lint-ci.sh [guards|plans|all]" >&2; exit 2 ;; esac
ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
CONFIG="$ROOT/plan_sync/board.config.json"
SETTINGS=${DEV_BRAIN_SETTINGS:-$ROOT/.claude/settings.json}
URL=${DEV_BRAIN_URL:-https://github.com/grace188031/dev-brain}

# ── the pin ──
if [ -n "${DEV_BRAIN_ROOT:-}" ]; then
  PLUGIN=$(cd "$DEV_BRAIN_ROOT" 2>/dev/null && pwd -P) || { echo "::error::DEV_BRAIN_ROOT=$DEV_BRAIN_ROOT is not a directory."; exit 1; }
  [ -f "$PLUGIN/scripts/plan_lint.py" ] || { echo "::error::DEV_BRAIN_ROOT=$DEV_BRAIN_ROOT is not a dev-brain checkout."; exit 1; }
  echo "dev-brain: using the local checkout $PLUGIN (DEV_BRAIN_ROOT; the pin is not checked)"
else
  [ -f "$SETTINGS" ] || { echo "::error::$SETTINGS is missing; the dev-brain plugin must be declared and pinned there."; exit 1; }
  PIN=$(jq -r '.extraKnownMarketplaces["dev-brain"].source.ref // empty' "$SETTINGS" 2>/dev/null) || { echo "::error::$SETTINGS is not valid JSON."; exit 1; }
  if ! [[ $PIN =~ ^[0-9a-f]{40}$ ]]; then
    echo "::error::the dev-brain pin must be a full 40-character lowercase commit SHA (extraKnownMarketplaces.dev-brain.source.ref in $SETTINGS); got '${PIN:-missing}'. A branch, 'latest' or a tag can move."
    exit 1
  fi
  PLUGIN=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/dev-brain.XXXXXX")
  trap 'rm -rf "$PLUGIN"' EXIT
  echo "dev-brain: fetching $PIN from $URL"
  if ! git -C "$PLUGIN" init -q || ! git -C "$PLUGIN" fetch -q --depth 1 "$URL" "$PIN" || ! git -C "$PLUGIN" -c advice.detachedHead=false checkout -q FETCH_HEAD; then
    echo "::error::could not fetch commit $PIN from $URL (is the repository public and the commit on it?). Fail closed."
    exit 1
  fi
  HEAD=$(git -C "$PLUGIN" rev-parse HEAD)
  if [ "$HEAD" != "$PIN" ]; then
    echo "::error::fetched $HEAD but the pin is $PIN. Fail closed."
    exit 1
  fi
  echo "dev-brain: $HEAD verified"
fi
[ -f "$PLUGIN/scripts/plan_lint.py" ] || { echo "::error::the pinned dev-brain commit has no scripts/plan_lint.py."; exit 1; }
chmod +x "$PLUGIN"/hooks/*.sh "$PLUGIN"/hooks/tests/*.sh "$PLUGIN"/scripts/ci/*.sh "$PLUGIN"/scripts/ci/tests/*.sh 2>/dev/null || true
# The hook self-tests commit in throwaway repos; a runner has no identity.
git config --global user.email >/dev/null 2>&1 || git config --global user.email ci@example.invalid
git config --global user.name >/dev/null 2>&1 || git config --global user.name ci

rc=0
if [ "$MODE" = guards ] || [ "$MODE" = all ]; then
  # The consumer's configuration first: an invalid guard.conf makes the rest moot,
  # and the full hook suite takes minutes.
  echo "== this repository's .claude/guard.conf, read by the pinned plugin"
  bash "$PLUGIN/hooks/tests/check-conf.sh" "$ROOT" || { echo "::error::.claude/guard.conf is not valid for the pinned plugin; fix it before the hook self-tests run."; exit 1; }
  echo "== dev-brain hook self-tests"
  bash "$PLUGIN/hooks/tests/run-all.sh" || { echo "::error::the pinned plugin's hook self-tests failed."; rc=1; }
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
  # Generator checks: only what the config enables.
  GENS=$(python3 - "$CONFIG" <<'PY'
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
  )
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
        esac
      done ;;
  esac
fi

if [ "$rc" -ne 0 ]; then
  echo "::error::dev-brain checks failed (mode $MODE); run them locally with DEV_BRAIN_ROOT=<plugin checkout> bash .github/scripts/plan-lint-ci.sh $MODE"
fi
exit "$rc"
