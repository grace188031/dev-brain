#!/usr/bin/env bash
# Self-test for the Notify step of .github/workflows/lesson-batch-notice.yml: the step's
# own run: text, taken from the workflow file (so the test runs what ships), run under
# bash -e with a stub `gh` on PATH that serves fixed issue lists and logs every other call.
# Each case gives a state.txt and the open/closed issues, and compares the gh calls made
# (and the exit code) with what the action must do. No network, no token. Needs jq.
# Runs on bash 3.2 (macOS) and bash 5 (CI).
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
PLUGIN=$(cd "$HERE/../../.." && pwd -P)
WF="$PLUGIN/.github/workflows/lesson-batch-notice.yml"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/notice-notify-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0

# The Notify step's `run: |` body, de-indented, up to the first less-indented line.
awk '/^      - name: Notify$/ { s = 1; next }
     s && /^      - name:/ { exit }
     s && /^        run: \|$/ { r = 1; next }
     r { if ($0 !~ /^          / && $0 !~ /^[[:space:]]*$/) exit; sub(/^          /, ""); print }' "$WF" > "$TMP/notify.sh"
if [ ! -s "$TMP/notify.sh" ] || ! command -v jq >/dev/null 2>&1; then
  echo "FAIL  the Notify step's run: text was not found in $WF, or jq is missing"
  echo "SUMMARY $(basename "$0") pass=0 fail=1"
  exit 1
fi

mkdir -p "$TMP/bin" "$TMP/rt/notice"
cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
# The stub: `gh api` serves the open or closed list (or fails), anything else is logged.
if [ "$1" = api ]; then
  case "$*" in
    *state=open*) [ "${FAIL_OPEN:-}" = 1 ] && { echo '{"message":"Server Error"}'; exit 1; }; cat "$STUB/open.json" ;;
    *state=closed*) [ "${FAIL_CLOSED:-}" = 1 ] && { echo '{"message":"Server Error"}'; exit 1; }; cat "$STUB/closed.json" ;;
    *) echo "unexpected api call: $*" >&2; exit 1 ;;
  esac
  exit 0
fi
printf 'gh' >> "$STUB/log"
for a in "$@"; do printf ' [%s]' "$a" >> "$STUB/log"; done
printf '\n' >> "$STUB/log"
EOF
chmod +x "$TMP/bin/gh"

S=$(printf 'a%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40)
M=$(printf 'b%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40)
T='Lesson batch ready for review'
BODY="$TMP/rt/notice/body.md"
# issue <number> [title] [login] [type] [kind] [body]: one issue as the REST API lists it.
issue() {
  jq -cn --argjson n "$1" --arg t "${2:-$T}" --arg l "${3:-github-actions[bot]}" --arg y "${4:-Bot}" \
    --arg k "${5:-issues}" --arg b "${6:-}" \
    '{number: $n, title: $t, html_url: ("https://github.com/o/r/" + $k + "/" + ($n | tostring)),
      user: {login: $l, type: $y}, body: $b, closed_at: ("2026-12-0" + (($n % 9) + 1 | tostring) + "T00:00:00Z")}'
}
# lists <open issues json, comma-joined> <closed issues json, comma-joined>: one page each.
lists() { printf '[[%s]]' "$1" > "$TMP/open.json"; printf '[[%s]]' "$2" > "$TMP/closed.json"; }
# state <action> [count] [oldest]: a valid state.txt.
state() {
  printf 'count=%s\noldest_days=%s\ndue=%s\nstaging=%s\nmain=%s\naction=%s\n' "${2:-3}" "${3:-2}" \
    "$([ "$1" = notify ] && echo true || echo false)" "$S" "$M" "$1" > "$TMP/rt/notice/state.txt"
  echo body > "$BODY"
}
# run_case <name> <want rc: 0 or nonzero> <want gh calls, one per line>
run_case() {
  : > "$TMP/log"
  env PATH="$TMP/bin:$PATH" RUNNER_TEMP="$TMP/rt" REPO=o/r STUB="$TMP" bash -e "$TMP/notify.sh" > "$TMP/out" 2>&1
  local rc=$? got
  got=$(cat "$TMP/log")
  local okrc=0
  if [ "$2" = 0 ]; then [ "$rc" -eq 0 ] || okrc=1; else [ "$rc" -ne 0 ] || okrc=1; fi
  if [ "$okrc" -eq 0 ] && [ "$got" = "$3" ]; then
    PASS=$((PASS + 1)); echo "PASS  $1"
  else
    FAIL=$((FAIL + 1)); echo "FAIL  $1"
    printf 'rc=%s want rc %s\ngot calls:\n%s\nwant calls:\n%s\noutput:\n%s\n' "$rc" "$2" "$got" "$3" "$(cat "$TMP/out")" | sed 's/^/      /'
  fi
}
CREATE="gh [issue] [create] [--repo] [o/r] [--title] [$T] [--body-file] [$BODY]"
edit() { echo "gh [issue] [edit] [$1] [--repo] [o/r] [--body-file] [$BODY]"; }
close() { echo "gh [issue] [close] [$1] [--repo] [o/r] [--comment] [$2]"; }
TWO="$(issue 9),$(issue 4)"

# notify
state notify 15; lists "" ""; run_case "notify, none open: create" 0 "$CREATE"
state notify 15; lists "$(issue 7)" ""; run_case "notify, one open: edit it" 0 "$(edit 7)"
state notify 15; lists "$TWO" ""; run_case "notify, two open: close the higher as a duplicate, edit the lowest" 0 "$(close 9 'Duplicate of #4.')
$(edit 4)"
# close_released
state close_released 0; lists "" ""; run_case "close_released, none open: nothing" 0 ""
state close_released 0; lists "$(issue 7)" ""; run_case "close_released, one open: close it" 0 "$(close 7 'Batch released.')"
state close_released 0; lists "$TWO" ""; run_case "close_released, two open: close both" 0 "$(close 4 'Batch released.')
$(close 9 'Batch released.')"
# close_not_due
state close_not_due 3 2; lists "" ""; run_case "close_not_due, none open: nothing" 0 ""
state close_not_due 3 2; lists "$(issue 7)" ""; run_case "close_not_due, one open: close with the counts" 0 "$(close 7 'No longer due: 3 rows wait, oldest 2 days.')"
state close_not_due 3 2; lists "$TWO" ""; run_case "close_not_due, two open: close both" 0 "$(close 4 'No longer due: 3 rows wait, oldest 2 days.')
$(close 9 'No longer due: 3 rows wait, oldest 2 days.')"
# refresh
state refresh 0; lists "" ""; run_case "refresh, none open: never create" 0 ""
state refresh 0; lists "$(issue 7)" ""; run_case "refresh, one open: edit it, never close" 0 "$(edit 7)"
state refresh 0; lists "$TWO" ""; run_case "refresh, two open: close the duplicate, edit the lowest" 0 "$(close 9 'Duplicate of #4.')
$(edit 4)"
# look-alikes: another user's issue, a bot PR, another title
state notify 15; lists "$(issue 3 "$T" someone User),$(issue 5 "$T" 'github-actions[bot]' Bot pull),$(issue 6 "$T x")" ""
run_case "notify: a look-alike issue, a bot PR and another title are ignored: create" 0 "$CREATE"
state close_released 0; lists "$(issue 3 "$T" someone User)" ""
run_case "close_released: another user's issue with the title is never closed" 0 ""
# hand-closed issues
state notify 15; lists "" "$(issue 8 "$T" 'github-actions[bot]' Bot issues "<!-- lesson-batch staging=$S -->
# Lesson batch ready for review")"
run_case "notify: the last notice was closed by hand for the same staging commit: nothing" 0 ""
state notify 15; lists "" "$(issue 8 "$T" 'github-actions[bot]' Bot issues "<!-- lesson-batch staging=$S -->"$'\r'"
x")"
run_case "notify: the same marker with CRLF line ends: nothing" 0 ""
state notify 15; lists "" "$(issue 8 "$T" 'github-actions[bot]' Bot issues "<!-- lesson-batch staging=$M -->")"
run_case "notify: the last closed notice was for another staging commit: create" 0 "$CREATE"
state notify 15; lists "" "$(issue 8 "$T" someone User issues "<!-- lesson-batch staging=$S -->")"
run_case "notify: a look-alike closed issue carrying the marker does not stop a create" 0 "$CREATE"
state notify 15; lists "" "$(issue 8 "$T" 'github-actions[bot]' Bot issues "text <!-- lesson-batch staging=$S -->")"
run_case "notify: the marker must be a whole line: create" 0 "$CREATE"
# API errors: the step fails and never writes
state notify 15; lists "" ""; FAIL_OPEN=1; export FAIL_OPEN
run_case "notify: the open-issue list fails: the step fails, nothing created" 1 ""
unset FAIL_OPEN
state notify 15; lists "" ""; FAIL_CLOSED=1; export FAIL_CLOSED
run_case "notify: the closed-issue list fails: the step fails, nothing created" 1 ""
unset FAIL_CLOSED
# a bad state.txt: the step fails before any gh call
lists "$(issue 7)" ""
state notify 15; sed 's/^action=.*/action=open/' "$TMP/rt/notice/state.txt" > "$TMP/s" && mv "$TMP/s" "$TMP/rt/notice/state.txt"
run_case "an unknown action fails the step" 1 ""
state close_not_due; sed 's/^count=.*/count=3;x/' "$TMP/rt/notice/state.txt" > "$TMP/s" && mv "$TMP/s" "$TMP/rt/notice/state.txt"
run_case "a count that is not digits fails the step" 1 ""
state notify; echo "action=refresh" >> "$TMP/rt/notice/state.txt"
run_case "a seventh line fails the step" 1 ""
state notify; sed 's/^staging=.*/staging=HEAD/' "$TMP/rt/notice/state.txt" > "$TMP/s" && mv "$TMP/s" "$TMP/rt/notice/state.txt"
run_case "a staging value that is not 40 hex fails the step" 1 ""

echo "SUMMARY $(basename "$0") pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
