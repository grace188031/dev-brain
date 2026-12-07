#!/usr/bin/env bash
# check-conf.sh [<consumer root>]: validate a consumer's .claude/guard.conf
# against the plugin that will read it. Run by the consumer's CI (through
# .github/scripts/plan-lint-ci.sh) with the pinned plugin, and by hand.
#   - the file parses and names the keys the guards need (GUARD_EXPECTED_ROW);
#   - every GUARD_STOP_COMPONENT has a DIR that exists (and a component with no
#     DEPS_ERE prints a WARNING, never a problem);
#   - every GUARD_MUST_PASS rule's paths can be read (a literal ERE, or a
#     @workflow:VAR reference that resolves in this checkout);
#   - every ERE compiles;
#   - GUARD_APPROVAL_DIRS / GUARD_APPROVAL_DIR_ROOTS list plain repo-relative
#     directories (a note, not a problem, for a v0.1.3 hand-written directory
#     ERE that GUARD_APPROVAL_DIRS now replaces);
#   - DEV_BRAIN_VERSION, when set, is x.y.z (plan-lint-ci.sh requires it and
#     compares it with the pinned plugin.json version).
#   - GUARD_PROJECT_NICKNAME, when set, is a short plain name (the name a public
#     dev-brain lesson PR gives this project): letters, digits, space, . _ -,
#     starting with a letter or digit, at most 40 characters; no / # @ (the
#     same rule as scripts/lessons_check.py NICKNAME_RE).
# Exit 0 = valid; 1 = problems (listed); 2 = usage.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck source=../lib/guard.sh
. "$HERE/../lib/guard.sh"
ROOT=${1:-$(git rev-parse --show-toplevel 2>/dev/null)} || { echo "check-conf: run inside the consumer or pass its root" >&2; exit 2; }
ROOT=$(cd "$ROOT" && pwd -P)
guard_load_conf "$ROOT"
PROBLEMS=0
problem() { echo "check-conf: $1"; PROBLEMS=$((PROBLEMS + 1)); }
ere_ok() { grep -qE -- "$1" </dev/null 2>/dev/null; [ $? -ne 2 ]; }

if [ -z "${GUARD_CONF:-}" ]; then
  problem "no .claude/guard.conf in $ROOT (copy the plugin's hooks/guard.conf.example)"
else
  echo "check-conf: $GUARD_CONF"
  [ -n "$(guard_expected_rows)" ] || problem "GUARD_EXPECTED_ROW is unset: wait-green.sh can never certify a PR"
  dbv=$(guard_conf_get DEV_BRAIN_VERSION '')
  [ -z "$dbv" ] || grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$' <<< "$dbv" || problem "DEV_BRAIN_VERSION must be x.y.z, the pinned plugin.json version (got '$dbv')"
  nick=$(guard_conf_get GUARD_PROJECT_NICKNAME '')
  [ -z "$nick" ] || grep -qE '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,39}$' <<< "$nick" \
    || problem "GUARD_PROJECT_NICKNAME must be a short plain name: letters, digits, space, . _ - (no / # @), starting with a letter or digit, at most 40 characters; quote it and put a comment on its own line (got '$nick')"
  for v in GUARD_LOCKED_PATHS_ERE GUARD_LOCKED_BASENAMES_ERE GUARD_EXTRA_APPROVAL_PATHS_ERE GUARD_RELEASE_TAG_ERE GUARD_THEIRS_FILES_ERE GUARD_TEST_PATH_ERE GUARD_TEST_FILE_TEXT_ERE GUARD_SCOPE_ALWAYS_ERE; do
    val=${!v}
    [ -z "$val" ] || ere_ok "$val" || problem "$v is not a valid ERE: $val"
  done
  # One label name: an unquoted value with a trailing comment reads back whole,
  # and a label rule comparing against it would never match.
  case $GUARD_REVIEW_LABEL in
    ''|*[[:space:]]*|*'#'*) problem "GUARD_REVIEW_LABEL must be one label name with no whitespace or '#' (quote the value; put a comment on its own line): '$GUARD_REVIEW_LABEL'" ;;
  esac
  for v in GUARD_APPROVAL_DIRS GUARD_APPROVAL_DIR_ROOTS; do
    set -f
    for d in ${!v}; do
      n=$(guard_norm_dir "$d")
      if ! grep -qE '^[A-Za-z0-9_.@+-]+(/[A-Za-z0-9_.@+-]+)*$' <<< "$n" || grep -qE '/\.\.?/' <<< "/$n/"; then
        problem "$v entry '$d' is not a repo-relative directory (names of letters, digits and _ . - @ +, joined by /; no leading /, no . or .. part, no ERE)"
      fi
    done
    set +f
  done
  for v in GUARD_EXTRA_APPROVAL_PATHS_ERE GUARD_LOCKED_BASENAMES_ERE; do
    case ${!v} in *'[^[:alnum:]_.-]'*)
      echo "check-conf: note: $v hand-writes a directory terminator; list the directory in GUARD_APPROVAL_DIRS (and its app root in GUARD_APPROVAL_DIR_ROOTS) instead, see hooks/guard.conf.example" ;;
    esac
  done
  for c in $(guard_components); do
    d=$(guard_component "$c" DIR)
    [ -n "$d" ] || { problem "GUARD_STOP_${c}_DIR is unset"; continue; }
    [ -d "$ROOT/$d" ] || problem "GUARD_STOP_${c}_DIR=$d does not exist in $ROOT"
    for k in TOUCH_ERE LINT_ERE DEPS_ERE FORMAT_ERE SCOPE_ERE; do
      val=$(guard_component "$c" "$k"); [ -z "$val" ] || ere_ok "$val" || problem "GUARD_STOP_${c}_$k is not a valid ERE: $val"
    done
    # A warning, not a problem: scripts/review_class.py still makes the well-known manifests and
    # lockfiles class D at any depth, but the project's own dependency files are not listed.
    [ -n "$(guard_component "$c" DEPS_ERE)" ] \
      || echo "check-conf: WARNING: component $c has no GUARD_STOP_${c}_DEPS_ERE: list its dependency files (manifest, lockfile) there so the stop gate and the review class know them; only the built-in manifest names are class D without it"
  done
  while IFS= read -r rule; do
    [ -n "$rule" ] || continue
    case $rule in *'=>'*) ;; *) problem "GUARD_MUST_PASS has no '=>': $rule"; continue ;; esac
    lhs=$(printf '%s' "${rule%%=>*}" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
    if ! re=$(guard_rule_paths_ere "$ROOT" "$lhs"); then problem "GUARD_MUST_PASS paths cannot be read: $lhs"
    elif ! ere_ok "$re"; then problem "GUARD_MUST_PASS paths are not a valid ERE: $lhs -> $re"; fi
  done < <(guard_conf_all GUARD_MUST_PASS)
fi
if [ "$PROBLEMS" -eq 0 ]; then echo "check-conf: OK"; exit 0; fi
echo "check-conf: $PROBLEMS problem(s)"; exit 1
