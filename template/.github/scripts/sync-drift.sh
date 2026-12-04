#!/usr/bin/env bash
# sync-drift.sh: the weekly Sync Drift check (.github/workflows/sync-drift.yml).
# Runs the PINNED dev-brain plugin's `sync-brain.sh --check --root .` and turns
# red when this repository's synced files differ from that version's template:
# a synced file edited by hand outside its keep blocks, or a plugin pin moved
# without the sync that should have followed it.
#
# Input: DEV_BRAIN_ROOT, the pinned plugin, fetched and verified by
# `plan-lint-ci.sh fetch` in an earlier step of the same job (no token: dev-brain
# is public). Without it, or without its scripts/ci/sync-brain.sh, this is red:
# a check that could not run is never green.
# Output: the result, with the per-file drift lines, in the job summary
# (GITHUB_STEP_SUMMARY; stdout without it) and on stdout.
# Exit (sync-brain --check's own codes, passed through):
#   0  no drift (green), only when sync-brain also printed its own final
#      `sync-brain: no drift` line (exit 0 without it is red, exit 1);
#   1  drift: red, with the list and the two commands that fix it;
#   2  usage or a missing template, 3 CLAUDE.md core markers missing,
#   4  keep markers missing: red, with the script's own message;
#   anything else, or no plugin: red (exit 1 when the code was 0..4 cannot be told).
# Self-test: .github/scripts/tests/test-sync-drift.sh (a stub sync-brain.sh).
#
# Usage: bash .github/scripts/sync-drift.sh   (from the repo root)
set -uo pipefail

SUMMARY=${GITHUB_STEP_SUMMARY:-/dev/stdout}
say() { printf '%s\n' "$@" >> "$SUMMARY"; }

if [ -z "${DEV_BRAIN_ROOT:-}" ] || [ ! -f "$DEV_BRAIN_ROOT/scripts/ci/sync-brain.sh" ]; then
  echo "::error::sync drift: no pinned dev-brain plugin (DEV_BRAIN_ROOT='${DEV_BRAIN_ROOT:-}' has no scripts/ci/sync-brain.sh); the fetch step did not run or failed. The check could not run: this is not 'no drift'."
  say "## Sync drift" "" "The check could not run: the pinned dev-brain plugin was not fetched (see the fetch step). This is not \"no drift\"."
  exit 1
fi

OUT=$(mktemp "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/sync-drift.XXXXXX") || exit 1
trap 'rm -f "$OUT"' EXIT
bash "$DEV_BRAIN_ROOT/scripts/ci/sync-brain.sh" --check --root . > "$OUT" 2>&1
rc=$?
cat "$OUT"

# The per-file lines sync-brain --check prints (drift and keep report).
LINES=$(grep -E '^sync-brain: (drift|keep): ' "$OUT" || true)
fence() { say '```'; [ -n "$1" ] && say "$1"; say '```'; }

case $rc in
  0)
    # Exit 0 alone is not "no drift": sync-brain --check's own last line must say so
    # (scripts/ci/sync-brain.sh prints exactly `sync-brain: no drift` and exits 0).
    if [ "$(tail -n 1 "$OUT")" != "sync-brain: no drift" ]; then
      echo "::error::sync drift: sync-brain exited 0 without its no-drift line (its last line must be 'sync-brain: no drift'); the check could not be confirmed."
      say "## Sync drift" "" "sync-brain exited 0 without its no-drift line, so \"no drift\" could not be confirmed. Its output:" ""
      fence "$(cat "$OUT")"
      exit 1
    fi
    say "## Sync drift" "" "No drift: every synced file matches the pinned dev-brain template."
    echo "sync drift: none"
    exit 0 ;;
  1)
    echo "::error::sync drift: synced files differ from the pinned dev-brain template (list above)."
    say "## Sync drift" "" "These synced files differ from the pinned dev-brain template:" ""
    fence "$LINES"
    say "" "Fix it on a branch (the files are locked paths, so the PR needs the review label):" "" '```' \
      'bash <plugin root>/scripts/ci/sync-brain.sh --root .          # rewrite them from the pinned template (keep blocks survive)' \
      'bash <plugin root>/scripts/ci/sync-brain.sh --root . --check  # then: sync-brain: no drift' '```' \
      "" "A value that must stay this project's belongs inside a \`sync-brain:keep\` block; an edit anywhere else is overwritten by the sync."
    exit 1 ;;
  2|3|4)
    echo "::error::sync drift: sync-brain --check could not compare (exit $rc); its message is above."
    say "## Sync drift" "" "sync-brain --check exited $rc (2 usage or missing template, 3 CLAUDE.md core markers missing, 4 keep markers missing). Its output:" ""
    fence "$(cat "$OUT")"
    exit "$rc" ;;
  *)
    echo "::error::sync drift: sync-brain --check exited $rc, which it never should; the check could not run."
    say "## Sync drift" "" "sync-brain --check exited $rc (unexpected). Its output:" ""
    fence "$(cat "$OUT")"
    exit 1 ;;
esac
