#!/usr/bin/env bash
# Plan lint for CI (locked-core.yml "Plan lint (when the plans change)").
#
# The plan tools live in the dev-brain plugin, not in this repository:
#   <plugin>/scripts/plan_lint.py                  every plan.json against its stories and bugs
#   <plugin>/scripts/docs/prisma_to_mermaid.py     the generated ER/enum blocks of the database doc
#   <plugin>/scripts/docs/openapi_to_table.py      the generated endpoint table of the API contract doc
# A private plugin needs a token that CI does not have, so the plugin is
# usually NOT on the runner. Then this script prints a ::warning:: and exits
# 0: the lint is still enforced locally, by /dev-brain:save Step 4, before
# every PR. When the plugin IS available (an operator's self-hosted runner,
# a checkout next to this one, or DEV_BRAIN_ROOT set in the workflow env),
# the lint and the generator checks run here and a failure fails the job.
#
# Where the plugin is looked for, in order:
#   1. $DEV_BRAIN_ROOT (when set)
#   2. $HOME/.claude/plugins/cache/*/dev-brain*       (Claude Code's plugin cache,
#      the newest cached version when several are present)
#   3. ../dev-brain                                   (a sibling checkout)
# The generator checks run only when plan_sync/board.config.json has a
# `generators` block (the plugin's load_config() defaults every key, but a
# project that never configured a schema or an API app has nothing to check);
# `schema` enables prisma_to_mermaid --check, `apiDir` enables
# openapi_to_table --offline-check.
#
# Usage: bash .github/scripts/plan-lint-ci.sh        (from the repository root)
set -uo pipefail

ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
CONFIG="$ROOT/plan_sync/board.config.json"

find_plugin() {
  local candidate
  if [ -n "${DEV_BRAIN_ROOT:-}" ]; then
    if [ -f "$DEV_BRAIN_ROOT/scripts/plan_lint.py" ]; then
      printf '%s\n' "$DEV_BRAIN_ROOT"
      return 0
    fi
    echo "::warning::DEV_BRAIN_ROOT=$DEV_BRAIN_ROOT has no scripts/plan_lint.py; looking elsewhere." >&2
  fi
  # The cache holds <marketplace>/<plugin>/<version>/; take the newest version.
  # shellcheck disable=SC2045  # newest version first; plugin cache paths carry no spaces
  for candidate in $(ls -td "${HOME:-/nonexistent}"/.claude/plugins/cache/*/dev-brain*/*/ "${HOME:-/nonexistent}"/.claude/plugins/cache/*/dev-brain*/ 2>/dev/null); do
    if [ -f "$candidate/scripts/plan_lint.py" ]; then
      printf '%s\n' "${candidate%/}"
      return 0
    fi
  done
  candidate="$ROOT/../dev-brain"
  if [ -f "$candidate/scripts/plan_lint.py" ]; then
    printf '%s\n' "$(cd "$candidate" && pwd)"
    return 0
  fi
  return 1
}

if ! PLUGIN=$(find_plugin); then
  echo "::warning::dev-brain plugin not available on this runner; plan lint runs locally in /dev-brain:save Step 4"
  exit 0
fi
echo "dev-brain plugin: $PLUGIN"

if [ ! -f "$CONFIG" ]; then
  echo "::error::plan_sync/board.config.json is missing; every consumer of dev-brain needs it (see the plugin's CONTRIBUTING.md)."
  exit 1
fi

rc=0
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
  error*)
    echo "::error::plan_sync/board.config.json: ${GENS#error }"
    rc=1
    ;;
  none)
    echo "::notice::plan_sync/board.config.json has no \`generators\` block; the generated-doc checks are skipped."
    ;;
  empty)
    echo "::notice::\`generators\` sets neither \`schema\` nor \`apiDir\`; the generated-doc checks are skipped."
    ;;
  *)
    for g in $GENS; do
      case "$g" in
        schema)
          TOOL="$PLUGIN/scripts/docs/prisma_to_mermaid.py"
          if [ -f "$TOOL" ]; then
            python3 "$TOOL" --root "$ROOT" --check || { echo "::error::the database doc's generated blocks are stale: run python3 $TOOL and commit the doc (never edit inside its generated markers)."; rc=1; }
          else
            echo "::notice::$TOOL is not in this plugin version; the database doc check is skipped."
          fi
          ;;
        api)
          TOOL="$PLUGIN/scripts/docs/openapi_to_table.py"
          if [ -f "$TOOL" ]; then
            python3 "$TOOL" --root "$ROOT" --offline-check || { echo "::error::the API contract doc's generated block is stale: run python3 $TOOL with the API's interpreter and commit the doc (never edit inside its generated markers)."; rc=1; }
          else
            echo "::notice::$TOOL is not in this plugin version; the API contract doc check is skipped."
          fi
          ;;
      esac
    done
    ;;
esac

if [ "$rc" -ne 0 ]; then
  echo "::error::plan lint failed; run python3 <plugin>/scripts/plan_lint.py --details locally (or /dev-brain:save Step 4)."
fi
exit "$rc"
