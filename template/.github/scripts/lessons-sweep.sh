#!/usr/bin/env bash
# lessons-sweep.sh: the weekly Lessons Sweep (.github/workflows/lessons-sweep.yml).
# Lists this repository's template-grade lessons (LESSONS_FILES, by default
# plan_sync/LESSONS.md) that are neither in dev-brain's skills/lessons/LESSONS.md
# on its CURRENT main nor in an open dev-brain lesson PR, writes the report to
# the job summary, and keeps ONE issue in this repository up to date:
#   - lessons missed: the open issue titled exactly "Lessons not yet in dev-brain"
#     that carries the marker comment below (and the dev-brain-lessons label)
#     gets the new list as its body; with none, one is opened;
#   - nothing missed: that issue, if open, is closed with a comment.
# An issue with the same title but without the marker is never touched.
#
# Inputs, all without a token (dev-brain is public):
#   - DEV_BRAIN_ROOT: the pinned plugin, fetched by `plan-lint-ci.sh fetch` in an
#     earlier step of the same job. That fetch also fetched dev-brain's main to
#     check the pin's provenance (refs/remotes/upstream/<branch>), so dev-brain's
#     current LESSONS.md is read from there with no further network call. The
#     file is data only: lessons_check.py (from the PINNED commit) reads it, and
#     nothing from it is executed;
#   - one unauthenticated GitHub API call for dev-brain's open PRs (the public
#     API allows 60 such calls an hour per runner address).
# A failure to obtain either input means the sweep could not run: a warning in
# the job summary and exit 0, never a false "nothing missed". A failure to read
# or write the issue (this repository's own GITHUB_TOKEN, `issues: write`) is
# exit 1: the run goes red, and GitHub notifies about a failed scheduled run.
# Untrusted text (lesson lines, PR titles and bodies from a public repository)
# reaches gh only through --body-file, never through a command line or a
# workflow expression.
# Environment: DEV_BRAIN_ROOT; DEV_BRAIN_URL (default the public repository, the
# same default as plan-lint-ci.sh); DEV_BRAIN_BRANCH (main); DEV_BRAIN_API
# (https://api.github.com); LESSONS_FILES (space-separated paths);
# GITHUB_STEP_SUMMARY (stdout without it); GH_TOKEN for gh.
# Self-test: .github/scripts/tests/test-lessons-sweep.sh (stub gh and curl, no network).
#
# Usage: bash .github/scripts/lessons-sweep.sh   (from the repo root)
set -uo pipefail

TITLE='Lessons not yet in dev-brain'
MARKER='<!-- dev-brain:lessons-sweep -->'
LABEL=dev-brain-lessons
URL=${DEV_BRAIN_URL:-https://github.com/grace188031/dev-brain}
BRANCH=${DEV_BRAIN_BRANCH:-main}
API=${DEV_BRAIN_API:-https://api.github.com}
SUMMARY=${GITHUB_STEP_SUMMARY:-/dev/stdout}
read -r -a FILES <<< "${LESSONS_FILES:-plan_sync/LESSONS.md}"
T=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/lessons-sweep.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT

cannot() {
  echo "::warning::lessons sweep could not run: $1"
  printf '## Lessons sweep\n\nThe sweep could not run: %s.\nNothing was decided this week: this is not "nothing missed". The issue was left as it was.\n' "$1" >> "$SUMMARY"
  exit 0
}
fail() { echo "::error::lessons sweep: $1"; printf '## Lessons sweep\n\nFAILED: %s\n' "$1" >> "$SUMMARY"; exit 1; }

[ "${#FILES[@]}" -gt 0 ] || cannot "LESSONS_FILES is empty"
SLUG=$(printf '%s' "$URL" | sed -nE 's#^https://github\.com/([^/[:space:]]+/[^/[:space:]]+)/?$#\1#p' | sed -E 's/\.git$//')
[ -n "$SLUG" ] || cannot "DEV_BRAIN_URL ($URL) is not a https://github.com/<owner>/<repo> URL"
PLUGIN=${DEV_BRAIN_ROOT:-}
{ [ -n "$PLUGIN" ] && [ -f "$PLUGIN/scripts/lessons_check.py" ]; } \
  || cannot "the pinned dev-brain plugin was not fetched (the fetch step failed, or the pin predates lessons_check.py)"
git -C "$PLUGIN" show "refs/remotes/upstream/$BRANCH:skills/lessons/LESSONS.md" > "$T/LESSONS.md" 2>/dev/null \
  || cannot "dev-brain's $BRANCH copy of skills/lessons/LESSONS.md is not in the fetched clone"

# One unauthenticated call; -f turns an HTTP error (rate limit, 404) into a failure.
curl -fsS --max-time 30 -H 'Accept: application/vnd.github+json' \
  "$API/repos/$SLUG/pulls?state=open&per_page=100" -o "$T/pulls.json" 2> "$T/curl.err" \
  || cannot "could not list dev-brain's open PRs ($(head -c 200 "$T/curl.err" | tr '\n' ' '))"
python3 -I - "$T/pulls.json" "$T/prs.json" <<'PY' || cannot "dev-brain's open PR list is not a JSON array of pull requests"
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
if not isinstance(data, list) or not all(isinstance(p, dict) and isinstance(p.get("number"), int) for p in data):
    sys.exit(1)
keep = [{"number": p["number"], "title": p.get("title") or "", "body": p.get("body") or ""}
        for p in data if "docs(lessons)" in (p.get("title") or "")]
json.dump(keep, open(sys.argv[2], "w", encoding="utf-8"))
PY

python3 -I "$PLUGIN/scripts/lessons_check.py" sweep --project-lessons "${FILES[@]}" --lessons "$T/LESSONS.md" \
  --open-prs-json "$T/prs.json" --json "$T/out.json" > "$T/report.md" 2> "$T/sweep.err"
RC=$?
[ "$RC" -le 1 ] || cannot "lessons_check.py sweep failed: $(head -c 300 "$T/sweep.err" | tr '\n' ' ')"
cat "$T/report.md" >> "$SUMMARY"

# The one issue: exact title AND the marker, among open issues with the label.
gh issue list --state open --label "$LABEL" --limit 50 --json number,title,body > "$T/issues.json" 2> "$T/gh.err" \
  || fail "gh issue list failed: $(head -c 300 "$T/issues.json" "$T/gh.err" | tr '\n' ' ')"
ISSUE=$(python3 -I - "$T/issues.json" "$TITLE" "$MARKER" <<'PY'
import json, sys
try:
    data = json.load(open(sys.argv[1], encoding="utf-8"))
except ValueError:
    print("error"); sys.exit(0)
if not isinstance(data, list):
    print("error"); sys.exit(0)
hits = sorted(i["number"] for i in data if isinstance(i, dict) and isinstance(i.get("number"), int)
              and i.get("title") == sys.argv[2] and sys.argv[3] in (i.get("body") or ""))
print(hits[0] if hits else "none")
PY
)
case $ISSUE in
  none|[0-9]*) ;;
  *) fail "gh issue list did not return a JSON array of issues" ;;
esac

if [ "$RC" -eq 0 ]; then
  if [ "$ISSUE" != none ]; then
    printf 'The weekly sweep found every lesson of %s in dev-brain or in an open dev-brain lesson PR. Closing.\n' "${FILES[*]}" > "$T/close.md"
    gh issue close "$ISSUE" --comment "$(cat "$T/close.md")" > /dev/null || fail "could not close issue #$ISSUE"
    echo "lessons sweep: nothing missed; closed issue #$ISSUE"
  else
    echo "lessons sweep: nothing missed"
  fi
  exit 0
fi

{
  echo "$MARKER"
  echo "Written by the weekly Lessons Sweep (\`.github/workflows/lessons-sweep.yml\`); it rewrites this body each week and closes the issue when nothing is missed."
  echo
  cat "$T/report.md"
  echo
  echo "Promote a line with \`/dev-brain:promote-lesson <path:line>\` in a Claude Code session in this repository (it checks shape and duplicates first and opens the dev-brain lesson PR; merging it is the dev-brain owner's), or mark a project-only line with \`<!-- dev-brain:skip project-only -->\` in a PR here."
} > "$T/body.md"
if [ "$ISSUE" != none ]; then
  gh issue edit "$ISSUE" --body-file "$T/body.md" > /dev/null || fail "could not update issue #$ISSUE"
  echo "lessons sweep: lessons missed; updated issue #$ISSUE"
else
  gh label create "$LABEL" --color 5319e7 --description "Lessons sweep: lessons not yet in dev-brain" --force > /dev/null \
    || fail "could not create the $LABEL label"
  gh issue create --title "$TITLE" --label "$LABEL" --body-file "$T/body.md" > "$T/new.txt" || fail "could not open the issue"
  echo "lessons sweep: lessons missed; opened $(head -1 "$T/new.txt")"
fi
exit 0
