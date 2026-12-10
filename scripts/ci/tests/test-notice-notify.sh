#!/usr/bin/env bash
# Self-test for the Notify step of .github/workflows/lesson-batch-notice.yml: the step's
# own run: text, taken from the workflow file (so the test runs what ships), run with plain
# bash (no -e: the text's own first line must turn the options on) and a stub `gh` on PATH
# that serves fixed issue lists and single issues, and logs every other call. Each case
# gives a state.txt and the issues, and compares the gh calls made (and the exit code) with
# what the action must do. No network, no token. Needs jq. Runs on bash 3.2 (macOS) and
# bash 5 (CI).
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
# The stub. `gh api` serves the open list, the closed list or one issue, each as its
# MODE_OPEN / MODE_CLOSED / MODE_ONE says: (unset) the file, fail (an error body, exit 1),
# silent-fail (no output, exit 1), empty (no output, exit 0), object (a JSON object, exit 0).
# Any other gh call is logged.
serve() {
  case "$1" in
    fail) echo '{"message":"Server Error"}'; exit 1 ;;
    silent-fail) exit 1 ;;
    empty) exit 0 ;;
    object) echo '{"message":"Not a list"}'; exit 0 ;;
    *) cat "$2"; exit 0 ;;
  esac
}
if [ "$1" = api ]; then
  case "$*" in
    *state=open*) serve "${MODE_OPEN:-}" "$STUB/open.json" ;;
    *state=closed*) serve "${MODE_CLOSED:-}" "$STUB/closed.json" ;;
    *repos/o/r/issues/[0-9]*) serve "${MODE_ONE:-}" "$STUB/issue-${2##*/}.json" ;;
    *) echo "unexpected api call: $*" >&2; exit 1 ;;
  esac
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
# closer <number> <login, or empty for none>: the issue as GET issues/<n> returns it.
closer() {
  if [ -n "$2" ]; then jq -cn --argjson n "$1" --arg l "$2" '{number: $n, closed_by: {login: $l}}'
  else jq -cn --argjson n "$1" '{number: $n, closed_by: null}'; fi > "$TMP/issue-$1.json"
}
# state <action> [count] [oldest]: a valid state.txt.
state() {
  printf 'count=%s\noldest_days=%s\ndue=%s\nirregular=false\nstaging=%s\nmain=%s\naction=%s\n' "${2:-3}" "${3:-2}" \
    "$([ "$1" = notify ] && echo true || echo false)" "$S" "$M" "$1" > "$TMP/rt/notice/state.txt"
  echo body > "$BODY"
}
# set_line <key> <value>: change one line of state.txt.
set_line() { sed "s/^$1=.*/$1=$2/" "$TMP/rt/notice/state.txt" > "$TMP/s" && mv "$TMP/s" "$TMP/rt/notice/state.txt"; }
# run_case <name> <want rc: 0 or nonzero> <want gh calls, one per line>
run_case() {
  : > "$TMP/log"
  env PATH="$TMP/bin:$PATH" RUNNER_TEMP="$TMP/rt" REPO=o/r STUB="$TMP" bash "$TMP/notify.sh" > "$TMP/out" 2>&1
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
NOT_DUE='No longer due: 3 rows wait, oldest 2 days.'

# Each action with 0, 1 and 2 open notices.
state notify 15; lists "" ""; run_case "notify, none open: create" 0 "$CREATE"
state notify 15; lists "$(issue 7)" ""; run_case "notify, one open: edit it" 0 "$(edit 7)"
state notify 15; lists "$TWO" ""; run_case "notify, two open: close the higher as a duplicate, edit the lowest" 0 "$(close 9 'Duplicate of #4.')
$(edit 4)"
state close_released 0; lists "" ""; run_case "close_released, none open: nothing" 0 ""
state close_released 0; lists "$(issue 7)" ""; run_case "close_released, one open: close it" 0 "$(close 7 'Batch released.')"
state close_released 0; lists "$TWO" ""; run_case "close_released, two open: close both" 0 "$(close 4 'Batch released.')
$(close 9 'Batch released.')"
state close_not_due 3 2; lists "" ""; run_case "close_not_due, none open: nothing" 0 ""
state close_not_due 3 2; lists "$(issue 7)" ""; run_case "close_not_due, one open: close with the counts" 0 "$(close 7 "$NOT_DUE")"
state close_not_due 3 2; lists "$TWO" ""; run_case "close_not_due, two open: close both" 0 "$(close 4 "$NOT_DUE")
$(close 9 "$NOT_DUE")"

# Look-alikes: another user's issue, a bot PR, another title.
state notify 15; lists "$(issue 3 "$T" someone User),$(issue 5 "$T" 'github-actions[bot]' Bot pull),$(issue 6 "$T x")" ""
run_case "notify: a look-alike issue, a bot PR and another title are ignored: create" 0 "$CREATE"
state close_released 0; lists "$(issue 3 "$T" someone User)" ""
run_case "close_released: another user's issue with the title is never closed" 0 ""

# The last closed notice: not reopened only when a person closed it for this staging commit.
MARKED="<!-- lesson-batch staging=$S -->
# Lesson batch ready for review"
state notify 15; lists "" "$(issue 8 "$T" 'github-actions[bot]' Bot issues "$MARKED")"; closer 8 maintainer
run_case "notify: closed by a person for the same staging commit: nothing" 0 ""
state notify 15; lists "" "$(issue 8 "$T" 'github-actions[bot]' Bot issues "<!-- lesson-batch staging=$S -->"$'\r'"
x")"; closer 8 maintainer
run_case "notify: the same marker with CRLF line ends, closed by a person: nothing" 0 ""
state notify 15; lists "" "$(issue 8 "$T" 'github-actions[bot]' Bot issues "$MARKED")"; closer 8 'github-actions[bot]'
run_case "notify: closed by the bot itself (close_not_due earlier) for the same staging commit: create" 0 "$CREATE"
state notify 15; lists "" "$(issue 8 "$T" 'github-actions[bot]' Bot issues "$MARKED")"; closer 8 ""
run_case "notify: the closed notice names no closer: create" 0 "$CREATE"
state notify 15; lists "" "$(issue 8 "$T" 'github-actions[bot]' Bot issues "<!-- lesson-batch staging=$M -->")"
run_case "notify: the last closed notice was for another staging commit: create" 0 "$CREATE"
state notify 15; lists "" "$(issue 8 "$T" someone User issues "$MARKED")"
run_case "notify: a look-alike closed issue carrying the marker does not stop a create" 0 "$CREATE"
state notify 15; lists "" "$(issue 8 "$T" 'github-actions[bot]' Bot issues "text <!-- lesson-batch staging=$S -->")"
run_case "notify: the marker must be a whole line: create" 0 "$CREATE"

# API errors and answers that are not what was asked: the step fails and never writes.
for mode in fail silent-fail empty object; do
  state notify 15; lists "" ""; MODE_OPEN=$mode; export MODE_OPEN
  run_case "notify: the open list answers '$mode': the step fails, nothing created" 1 ""
  state close_released 0; lists "$(issue 7)" ""
  run_case "close_released: the open list answers '$mode': the step fails, nothing closed" 1 ""
  unset MODE_OPEN
  state notify 15; lists "" ""; MODE_CLOSED=$mode; export MODE_CLOSED
  run_case "notify: the closed list answers '$mode': the step fails, nothing created" 1 ""
  unset MODE_CLOSED
done
for mode in fail silent-fail empty; do
  state notify 15; lists "" "$(issue 8 "$T" 'github-actions[bot]' Bot issues "$MARKED")"; closer 8 maintainer
  MODE_ONE=$mode; export MODE_ONE
  run_case "notify: reading the closed notice answers '$mode': the step fails, nothing created" 1 ""
  unset MODE_ONE
done

# A bad state.txt: the step fails before any gh call.
lists "$(issue 7)" ""
state notify 15; set_line action refresh; run_case "an unknown action (refresh is gone) fails the step" 1 ""
state close_not_due; set_line count '3;x'; run_case "a count that is not digits fails the step" 1 ""
state close_not_due; set_line irregular maybe; run_case "an irregular that is not true or false fails the step" 1 ""
state notify; echo "action=notify" >> "$TMP/rt/notice/state.txt"; run_case "an eighth line fails the step" 1 ""
state notify; set_line staging HEAD; run_case "a staging value that is not 40 hex fails the step" 1 ""

echo "SUMMARY $(basename "$0") pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
