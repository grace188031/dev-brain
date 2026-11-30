#!/usr/bin/env bash
# wait-green.sh <pr> [--timeout SECONDS] [--interval SECONDS]
#
# The one executable form of the "every check is green" rule. Watches a PR's
# checks until they settle and classifies EVERY row by `bucket`:
#   fail, cancel -> RED      pending -> PENDING      pass, skipping -> GREEN
# and applies the expected-rows rule: each required `workflow|name` row
# (GUARD_EXPECTED_ROW in the consumer's .claude/guard.conf) must be present;
# an absent row is PENDING, never GREEN, whatever mergeStateStatus says.
#
# A required row that reports `skipping` is RED when the PR's files say it
# should have run (GUARD_MUST_PASS rules: a paths ERE, or `@workflow:VAR` read
# from the consumer's workflow so the two cannot drift).
#
# Exit 0  GREEN: writes .claude/.green-<pr> in the main checkout (pr, head sha,
#         epoch ts, script_sha = blob of this script). on-pre-bash.sh allows
#         `gh pr merge <pr> --match-head-commit <sha>` only while that marker is
#         under GUARD_GREEN_MAX_AGE old, its sha equals the PR's live head, and
#         its script_sha equals this plugin's wait-green.sh.
# Exit 1  RED (any marker for the PR is removed).
# Exit 2  PENDING at the timeout (default 1800 s), or the head moved meanwhile,
#         or the configuration cannot be read (fail closed).
# Exit 64 usage.
#
# Does not use `gh pr checks --watch --fail-fast`: that watches only the rows
# GitHub reports, so it cannot see an expected row that never started.
set -uo pipefail

PR=${1:-}
case $PR in ''|*[!0-9]*) echo "usage: wait-green.sh <pr-number> [--timeout S] [--interval S]" >&2; exit 64 ;; esac
shift
TIMEOUT=1800
INTERVAL=30
while [ $# -gt 0 ]; do
  case $1 in
    --timeout) TIMEOUT=$2; shift 2 ;;
    --interval) INTERVAL=$2; shift 2 ;;
    *) echo "unknown option: $1" >&2; exit 64 ;;
  esac
done

ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "run inside the repo" >&2; exit 64; }
# The guard lib ships with this script in the plugin (one config reader).
# shellcheck source=../../hooks/lib/guard.sh
. "$(cd "$(dirname "$0")/../.." && pwd)/hooks/lib/guard.sh" || { echo "guard lib missing" >&2; exit 64; }
guard_load_conf "$ROOT"
MD=$(guard_marker_dir "$ROOT") || { echo "cannot locate the main checkout" >&2; exit 64; }
MARKER="$MD/.green-$PR"
EXPECTED=$(guard_expected_rows)
if [ -z "$EXPECTED" ]; then
  echo "Verdict: PENDING (no GUARD_EXPECTED_ROW in ${GUARD_CONF:-.claude/guard.conf}; without the required rows nothing can be GREEN; fail closed, never merge)." >&2
  exit 2
fi

head_sha() { gh pr view "$PR" --json headRefOid --jq .headRefOid 2>/dev/null; }
SHA=$(head_sha)
[ -n "$SHA" ] || { echo "could not read PR $PR's head SHA (gh access?)" >&2; exit 2; }
# A required row may report `skipping` only when the PR gives it nothing to do:
# fail closed if the file list cannot be read. The paginated files API, never
# `gh pr diff --name-only` (HTTP 406 above 300 files) or `gh pr view --json
# files` (silently stops at 100): a capped list can drop the very path that
# makes a gate required. Old and new names of a rename both count; the count
# must match changedFiles. One fetch, tagged: F = a file's name (counted
# against changedFiles), P = the old name of a rename (counted as a path, not a
# file), so the count checks the very list the must-pass rows are built from.
LISTING=$(gh api --paginate "repos/{owner}/{repo}/pulls/$PR/files" \
  --jq '.[] | "F\t\(.filename)", (.previous_filename // empty | "P\t\(.)")' 2>/dev/null) \
  || { echo "Verdict: PENDING (could not list PR $PR's changed files; fail closed, never merge)." >&2; exit 2; }
FILES=$(printf '%s\n' "$LISTING" | awk -F'\t' '($1 == "F" || $1 == "P") && NF > 1 { print $2 }')
GOT=$(printf '%s\n' "$LISTING" | awk -F'\t' '$1 == "F"' | grep -c .)
WANT=$(gh pr view "$PR" --json changedFiles --jq .changedFiles 2>/dev/null)
case $WANT in ''|*[!0-9]*) WANT=-1 ;; esac
if [ "$GOT" != "$WANT" ]; then
  echo "Verdict: PENDING (PR $PR lists ${GOT:-0} files but changedFiles says $WANT; the list may be truncated; fail closed, never merge)." >&2
  exit 2
fi
MUST_PASS=$(printf '%s\n' "$FILES" | guard_must_pass_rows "$ROOT")
UNREADABLE=$(printf '%s\n' "$MUST_PASS" | grep '^!unreadable ' || true)
if [ -n "$UNREADABLE" ]; then
  printf 'Verdict: PENDING (a GUARD_MUST_PASS rule cannot be read, so a skipped gate cannot be judged; fail closed, never merge):\n%s\n' "$UNREADABLE" >&2
  exit 2
fi
SCRIPT_SHA=$(git hash-object "$0")

deadline=$(( $(date +%s) + TIMEOUT ))
while :; do
  # `|| true`: gh pr checks exits 1 on a failed check and 8 on a pending one.
  ROWS=$(gh pr checks "$PR" --json workflow,name,bucket,link 2>/dev/null || true)
  [ -n "$ROWS" ] || ROWS='[]'
  TABLE=$(printf '%s' "$ROWS" | jq -r '.[] | "\(.bucket)\t\(.workflow)|\(.name)\t\(.link // "")"')
  PRESENT=$(printf '%s\n' "$TABLE" | cut -f2)
  MISSING=$(printf '%s\n' "$EXPECTED" | while IFS= read -r row; do
    [ -n "$row" ] && ! grep -Fxq -- "$row" <<< "$PRESENT" && printf 'MISSING  %s\n' "$row"
  done)
  RED=$(printf '%s\n' "$TABLE" | awk -F'\t' '$1 == "fail" || $1 == "cancel"')
  if [ -n "$MUST_PASS" ]; then
    SKIPPED=$(printf '%s\n' "$TABLE" | MUST="$MUST_PASS" awk -F'\t' \
      'BEGIN { n = split(ENVIRON["MUST"], m, "\n"); for (i = 1; i <= n; i++) need[m[i]] = 1 }
       $1 == "skipping" && ($2 in need) { printf "skipping\t%s\tskipped, but the PR touches its paths\n", $2 }')
    [ -n "$SKIPPED" ] && RED=$(printf '%s\n%s' "$RED" "$SKIPPED" | sed '/^$/d')
  fi
  PENDING=$(printf '%s\n' "$TABLE" | awk -F'\t' '$1 == "pending"')

  if [ -n "$RED" ]; then
    rm -f "$MARKER"
    printf '%s\n' "$TABLE" | awk -F'\t' 'NF { printf "  %-8s %s\n", $1, $2 }'
    printf 'Failing:\n%s\n' "$(printf '%s\n' "$RED" | awk -F'\t' '{ printf "  %s  %s\n", $2, $3 }')"
    echo "Verdict: RED (PR $PR, head $SHA). Fix it, or the user explicitly authorises a merge over it."
    exit 1
  fi
  if [ -z "$PENDING" ] && [ -z "$MISSING" ]; then break; fi
  if [ "$(date +%s)" -ge "$deadline" ]; then
    printf '%s\n' "$TABLE" | awk -F'\t' 'NF { printf "  %-8s %s\n", $1, $2 }'
    [ -n "$MISSING" ] && printf '%s\n' "$MISSING"
    echo "Verdict: PENDING after ${TIMEOUT}s (an expected gate is still running or never ran; re-run or re-push, never merge)."
    exit 2
  fi
  sleep "$INTERVAL"
done

NOW_SHA=$(head_sha)
if [ "$NOW_SHA" != "$SHA" ]; then
  rm -f "$MARKER"
  echo "Verdict: PENDING (head moved from $SHA to ${NOW_SHA:-unknown} during the wait; run again)."
  exit 2
fi
printf '%s\n' "$TABLE" | awk -F'\t' 'NF { printf "  %-8s %s\n", $1, $2 }'
mkdir -p "$(dirname "$MARKER")"
printf 'pr=%s\nsha=%s\nts=%s\nscript_sha=%s\nverdict=GREEN\n' "$PR" "$SHA" "$(date +%s)" "$SCRIPT_SHA" > "$MARKER" \
  || { echo "Verdict: GREEN, but the marker could not be written to $MARKER" >&2; exit 2; }
echo "Verdict: GREEN (PR $PR, head $SHA). Marker written; for $((GUARD_GREEN_MAX_AGE / 60)) minutes, or until the next push, merge with:"
echo "  gh pr merge $PR --merge --match-head-commit $SHA"
exit 0
