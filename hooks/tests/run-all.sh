#!/usr/bin/env bash
# Run every guard hook self-test, test-regressions.sh included (pinned parser
# verdicts). Run by the plugin's own CI on every PR, and by a consumer's
# /audit from the installed plugin:
#   bash hooks/tests/run-all.sh                    # the hooks in this checkout
#   GUARD_HOOKS_DIR=<dir> bash .../run-all.sh      # another copy (red run)
# Exit 0 only when every case passes.
DIR=$(cd "$(dirname "$0")" && pwd)
pass=0 fail=0 rc=0
for t in "$DIR"/test-*.sh; do
  out=$(bash "$t" 2>&1) || rc=1
  printf '%s\n' "$out" | grep -E '^(FAIL|SUMMARY)'
  line=$(printf '%s\n' "$out" | grep '^SUMMARY' | tail -1)
  if [ -z "$line" ]; then echo "SUMMARY $(basename "$t") did not finish"; rc=1; continue; fi
  p=${line##*pass=}; p=${p%% *}; f=${line##*fail=}
  pass=$((pass + p)); fail=$((fail + f))
done
echo "TOTAL pass=$pass fail=$fail"
[ "$fail" -eq 0 ] && [ "$rc" -eq 0 ]
