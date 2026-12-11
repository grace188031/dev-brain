#!/usr/bin/env bash
# lessons-sweep.sh: the weekly Lessons Sweep (.github/workflows/lessons-sweep.yml).
# Lists this repository's template-grade lessons (LESSONS_FILES, by default
# plan_sync/LESSONS.md) that are neither in dev-brain's skills/lessons/LESSONS.md
# on its CURRENT staging (where lesson PRs land before a release takes them to
# main) nor in an open dev-brain lesson PR (a same-repository lesson/... branch:
# a fork PR never counts), writes the report to the job summary, warns with the
# count (`::warning::`, never lesson text; the run stays green) when lessons are
# missed, and keeps ONE issue in this repository up to date:
#   - lessons missed: the open issue opened by GitHub Actions (author
#     app/github-actions), with the dev-brain-lessons label, the exact title
#     "Lessons not yet in dev-brain" and the marker comment below, gets the new
#     list as its body; with none, one is opened;
#   - nothing missed: that issue is closed with a comment, but only when every
#     configured file exists and parsed to at least one lesson and no line was
#     unreadable (a typo in LESSONS_FILES or a broken table is not "clean").
# An issue missing any of those four marks (a person's look-alike) is never
# touched.
#
# Inputs, with no credential beyond this repository's own GITHUB_TOKEN:
#   - DEV_BRAIN_ROOT: the pinned plugin, fetched by `plan-lint-ci.sh fetch` in an
#     earlier step of the same job. That fetch also fetched dev-brain's main to
#     check the pin's provenance (refs/remotes/upstream/main). This script fetches
#     dev-brain's staging afresh into a throwaway repository of its own (no token,
#     two tries; the given clone is never written to) and reads the current
#     LESSONS.md from it. When staging cannot be fetched it reads main's instead
#     and says so (a ::warning::, a note in the summary and the issue), and a clean
#     result then leaves the issue as it is. The file is data only: lessons_check.py
#     (from the PINNED commit) reads it;
#   - dev-brain's open PRs: first `gh pr list --repo` with GH_TOKEN, this job's own
#     GITHUB_TOKEN (sent only to GitHub's API, like the issue calls). GitHub's docs
#     limit that token's permissions to the repository that contains the workflow
#     and do not say whether it may READ another public repository's pull requests,
#     so when that call is refused, unauthenticated REST calls read the same public
#     list page by page, oldest first (at most 10 pages of 100; 60 calls an hour per
#     runner address), and read it twice when the first read fills a whole page (100
#     or more open PRs), sweeping the union of both reads. A list that may be cut
#     short is said so in the report and the issue.
# A failure to obtain either input, or a sweep that does not produce a valid
# result, means the sweep could not run: a warning in the job summary, a
# comment on the open sweep issue when there is one, and exit 0, never a false
# "nothing missed". A failure to read or write the issue is exit 1 (red).
# Untrusted text (lesson lines; PR text from a public repository) reaches gh only
# through --body-file, and no PR title or body is ever written to the issue. The
# only lesson text written anywhere is the app's own missed lines, in the report
# (summary and issue body); an error from the checker is reported as its exit code
# and a file and line number, never its message (which may quote either file).
# Environment: DEV_BRAIN_ROOT; DEV_BRAIN_URL (default the public repository, the
# same default as plan-lint-ci.sh); LESSONS_SWEEP_BRANCH (staging; for the
# self-test only, not a consumer setting). This script never reads
# DEV_BRAIN_BRANCH: that is plan-lint-ci.sh's name for its provenance check,
# which must stay on main, so setting it can never move the comparison and the
# comparison's name can never move the provenance check; DEV_BRAIN_API
# (https://api.github.com); LESSONS_FILES (space-separated paths);
# GITHUB_STEP_SUMMARY (stdout without it); GH_TOKEN for gh.
# Self-test: .github/scripts/tests/test-lessons-sweep.sh (stub gh and curl, no network).
#
# Usage: bash .github/scripts/lessons-sweep.sh   (from the repo root)
set -uo pipefail

TITLE='Lessons not yet in dev-brain'
MARKER='<!-- dev-brain:lessons-sweep -->'
LABEL=dev-brain-lessons
AUTHOR=app/github-actions
URL=${DEV_BRAIN_URL:-https://github.com/grace188031/dev-brain}
BRANCH=${LESSONS_SWEEP_BRANCH:-staging}
API=${DEV_BRAIN_API:-https://api.github.com}
SUMMARY=${GITHUB_STEP_SUMMARY:-/dev/stdout}
read -r -a FILES <<< "${LESSONS_FILES:-plan_sync/LESSONS.md}"
T=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/lessons-sweep.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT

fail() { echo "::error::lessons sweep: $1"; printf '## Lessons sweep\n\nFAILED: %s\n' "$1" >> "$SUMMARY"; exit 1; }

# find_issue: prints the number of the open sweep issue, "none", or fails.
find_issue() {
  gh issue list --state open --label "$LABEL" --author "$AUTHOR" --limit 50 --json number,title,body > "$T/issues.json" 2> "$T/gh.err" \
    || return 1
  python3 -I - "$T/issues.json" "$TITLE" "$MARKER" <<'PY'
import json, sys
try:
    data = json.load(open(sys.argv[1], encoding="utf-8"))
except ValueError:
    sys.exit(1)
if not isinstance(data, list):
    sys.exit(1)
hits = sorted(i["number"] for i in data if isinstance(i, dict) and isinstance(i.get("number"), int)
              and i.get("title") == sys.argv[2] and sys.argv[3] in (i.get("body") or ""))
print(hits[0] if hits else "none")
PY
}

# cannot <reason>: the sweep could not run. Say so in the summary and, when the
# sweep issue is open, on it (a sweep that never runs must not stay silent).
cannot() {
  echo "::warning::lessons sweep could not run: $1"
  printf '## Lessons sweep\n\nThe sweep could not run: %s.\nNothing was decided this week: this is not "nothing missed". The issue was left open.\n' "$1" >> "$SUMMARY"
  local n
  if n=$(find_issue) && [ "$n" != none ]; then
    printf 'The weekly sweep could not run (%s): nothing was decided this week. The list above is from the last run that could.\n' "$1" > "$T/cannot.md"
    gh issue comment "$n" --body-file "$T/cannot.md" > /dev/null || echo "::warning::could not comment on issue #$n"
  fi
  exit 0
}

[ "${#FILES[@]}" -gt 0 ] || cannot "LESSONS_FILES is empty"
SLUG=$(printf '%s' "$URL" | sed -nE 's#^https://github\.com/([^/[:space:]]+/[^/[:space:]]+)/?$#\1#p' | sed -E 's/\.git$//')
[[ $SLUG =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ ]] || cannot "DEV_BRAIN_URL ($URL) is not a https://github.com/<owner>/<repo> URL"
PLUGIN=${DEV_BRAIN_ROOT:-}
{ [ -n "$PLUGIN" ] && [ -f "$PLUGIN/scripts/lessons_check.py" ]; } \
  || cannot "the pinned dev-brain plugin was not fetched (the fetch step failed, or the pin predates lessons_check.py)"
[[ $BRANCH =~ ^[A-Za-z0-9._/-]+$ ]] || cannot "LESSONS_SWEEP_BRANCH is not a branch name"
# dev-brain's LESSONS.md on BRANCH (staging: lesson PRs land there first and reach main only
# with a release). main is read from the fetch step's clone (refs/remotes/upstream/main, fetched
# there for the provenance check). Any other branch is fetched afresh on every run, with no
# token (dev-brain is public), two tries, into a throwaway repository under $T: the given clone
# is never written to (a fetch into it would make a full checkout shallow, and would leave an
# existing ref unrefreshed). Its error text is never shown.
#   - fetched, with the file: the sweep compares with it;
#   - fetched, without skills/lessons/LESSONS.md: could not run (that is not a network fault);
#   - not fetched: the sweep compares with main instead and says so (a ::warning::, the run
#     summary, the issue). main is not staging: a lesson already on staging may be listed as
#     missed, and a row staging has removed may still match, so a clean result under the
#     fallback is not "nothing missed": the issue is left as it is (see clean-incomplete).
# With neither, the sweep could not run.
FALLBACK=''
show_main() { git -C "$PLUGIN" show "refs/remotes/upstream/main:skills/lessons/LESSONS.md" > "$T/LESSONS.md" 2>/dev/null; }
if [ "$BRANCH" = main ]; then
  show_main || cannot "dev-brain's main copy of skills/lessons/LESSONS.md is not in the fetched clone"
else
  FETCHED=''
  if git init -q --template= "$T/dev-brain" > /dev/null 2>&1; then
    for try in 1 2; do
      if GIT_TERMINAL_PROMPT=0 git -C "$T/dev-brain" fetch -q --no-tags --depth 1 "$URL" "+refs/heads/$BRANCH:refs/sweep/branch" > /dev/null 2>&1; then
        FETCHED=1; break
      fi
      [ "$try" -eq 1 ] && sleep 3
    done
  fi
  if [ -n "$FETCHED" ]; then
    git -C "$T/dev-brain" show "refs/sweep/branch:skills/lessons/LESSONS.md" > "$T/LESSONS.md" 2>/dev/null \
      || cannot "dev-brain's $BRANCH has no skills/lessons/LESSONS.md"
  else
    show_main || cannot "dev-brain's $BRANCH could not be fetched, and its main copy of skills/lessons/LESSONS.md is not in the fetched clone"
    FALLBACK="dev-brain's $BRANCH could not be fetched, so this run compared with its main: a lesson already on $BRANCH but not yet released may be listed as missed, and a clean result is not trusted (the issue is left as it is)"
    echo "::warning::lessons sweep: $FALLBACK"
    BRANCH=main
  fi
fi

# dev-brain's open PRs: the job token through gh first (whether it may read another
# public repository is not documented), the unauthenticated REST call when gh is refused;
# both are reduced to number, headRefName, isCrossRepository, body. Both read up to
# MAX_PRS: gh with that --limit, REST page by page until a short page, at most
# MAX_PAGES pages (a broken or hostile server cannot loop it), oldest first, and a PR
# seen on two pages counts once. A PR that closes between two page requests moves a
# later PR up across the page boundary, where neither request sees it, so when the first
# REST read fills a whole page (100 or more open PRs) and reaches its end, the list is read
# a second time (so at most 2 x MAX_PAGES requests). The sweep runs on the UNION of the PRs
# of both reads, so the first complete read is never thrown away: a failed second read
# (on any page) and two reads whose PR numbers differ each mark the list incomplete. A
# list that may be cut short (the limit or the cap reached, a later page of the first read
# failed, the second read failed, the two reads differ) still runs the sweep, whose report
# then says so (a lesson already proposed may be listed as missed). Only page 1 of the
# first read failing means the sweep could not run.
PER_PAGE=100; MAX_PAGES=10; MAX_PRS=$((PER_PAGE * MAX_PAGES))
INCOMPLETE=''
# add_page <page file> <list file>: append a page (a JSON array of PRs) to the list,
# leaving out a PR number the list already holds, and print the page's length; exit 1
# when the page is not such an array.
add_page() {
  python3 -I - "$1" "$2" <<'PY'
import json, sys
try:
    page = json.load(open(sys.argv[1], encoding="utf-8"))
    acc = json.load(open(sys.argv[2], encoding="utf-8"))
except (OSError, ValueError):
    sys.exit(1)
if not isinstance(page, list) or not isinstance(acc, list) \
        or not all(isinstance(p, dict) and isinstance(p.get("number"), int) for p in page):
    sys.exit(1)
seen = {p["number"] for p in acc if isinstance(p, dict)}
new = []
for p in page:
    if p["number"] not in seen:
        seen.add(p["number"])
        new.append(p)
json.dump(acc + new, open(sys.argv[2], "w", encoding="utf-8"))
print(len(page))
PY
}
if gh pr list --repo "$SLUG" --state open --limit "$MAX_PRS" --json number,title,headRefName,isCrossRepository,body \
     > "$T/pulls.json" 2> "$T/gh-pr.err"; then
  SHAPE=gh
  N=$(python3 -I -c 'import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
print(len(d) if isinstance(d, list) else 0)' "$T/pulls.json" 2>/dev/null) || N=0
  [ "$N" -ge "$MAX_PRS" ] && INCOMPLETE="gh pr list returned $N PRs, its limit"
else
  SHAPE=rest
  # read_rest <list file>: the whole list into <list file>. Sets PAGES to the number of
  # pages that held a PR, and FAILED to "" (the read reached a short page), or to the reason
  # it stopped early. FAILED_PAGE is the page that failed (0 when none). Never exits.
  read_rest() {
    local page=1 n
    printf '[]' > "$1"
    PAGES=0; FAILED=''; FAILED_PAGE=0
    while :; do
      if ! curl -fsS --max-time 30 -H 'Accept: application/vnd.github+json' \
           "$API/repos/$SLUG/pulls?state=open&sort=created&direction=asc&per_page=$PER_PAGE&page=$page" -o "$T/page.json" 2> "$T/curl.err"; then
        FAILED="page $page of the unauthenticated list failed"; FAILED_PAGE=$page
        break
      fi
      if ! n=$(add_page "$T/page.json" "$1"); then
        FAILED="page $page of the unauthenticated list is not a JSON array of pull requests"; FAILED_PAGE=$page
        break
      fi
      [ "$n" -gt 0 ] && PAGES=$((PAGES + 1))
      [ "$n" -lt "$PER_PAGE" ] && break
      if [ "$page" -ge "$MAX_PAGES" ]; then
        FAILED="the unauthenticated list stopped at $MAX_PAGES pages ($MAX_PRS PRs)"; FAILED_PAGE=0
        break
      fi
      page=$((page + 1))
    done
    LAST_PAGE=$page
  }
  # numbers <list file>: the list's PR numbers, sorted, one per line.
  numbers() { python3 -I -c 'import json, sys
print("\n".join(sorted(str(p["number"]) for p in json.load(open(sys.argv[1], encoding="utf-8")))))' "$1"; }
  # The first read. Its page 1 failing means there is no list at all: the sweep cannot run.
  read_rest "$T/pulls.json"
  if [ "$FAILED_PAGE" -eq 1 ]; then
    case $FAILED in
      *"not a JSON array"*) cannot "dev-brain's open PR list is not a JSON array of pull requests" ;;
      *) cannot "could not list dev-brain's open PRs (gh: $(head -c 150 "$T/gh-pr.err" | tr '\n' ' '); unauthenticated API: $(head -c 150 "$T/curl.err" | tr '\n' ' '))" ;;
    esac
  fi
  INCOMPLETE=$FAILED
  HELD=$PAGES; READS=once
  # The first read filled at least one whole page (100 or more open PRs) and reached its
  # end: read it again. The first complete read is never thrown away: the sweep runs on the
  # union of both reads (a PR counts once), so a PR either read saw counts as proposed.
  if [ "$LAST_PAGE" -gt 1 ] && [ -z "$INCOMPLETE" ]; then
    READS=twice
    read_rest "$T/second.json"
    numbers "$T/pulls.json" > "$T/first.txt" || cannot "dev-brain's open PR list could not be read back"
    numbers "$T/second.json" > "$T/second.txt" || cannot "dev-brain's open PR list could not be read back"
    add_page "$T/second.json" "$T/pulls.json" > /dev/null || cannot "dev-brain's open PR list could not be read back"
    if [ "$FAILED_PAGE" -gt 0 ]; then
      INCOMPLETE="the second read of the open-PR list failed on page $FAILED_PAGE ($FAILED); the sweep used the first read plus what the second returned"
    elif [ -n "$FAILED" ]; then
      INCOMPLETE="the second read of the open-PR list did not end ($FAILED); the sweep used the first read plus what the second returned"
    elif ! cmp -s "$T/first.txt" "$T/second.txt"; then
      INCOMPLETE="the open-PR list changed between two reads (a PR opened or closed meanwhile); the sweep used the PRs of both reads"
    fi
  fi
  echo "lessons sweep: read $(python3 -I -c 'import json, sys; print(len(json.load(open(sys.argv[1], encoding="utf-8"))))' "$T/pulls.json") open dev-brain PRs ($HELD page(s) holding a PR, read $READS, unauthenticated)"
fi
python3 -I - "$T/pulls.json" "$T/prs.json" "$SHAPE" <<'PY' || cannot "dev-brain's open PR list is not a JSON array of pull requests"
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
if not isinstance(data, list) or not all(isinstance(p, dict) and isinstance(p.get("number"), int) for p in data):
    sys.exit(1)
keep = []
for p in data:
    if "docs(lessons)" not in (p.get("title") or ""):
        continue
    if sys.argv[3] == "gh":
        ref, cross = p.get("headRefName"), p.get("isCrossRepository")
    else:
        head, base = p.get("head") or {}, p.get("base") or {}
        hrepo, brepo = (head.get("repo") or {}).get("full_name"), (base.get("repo") or {}).get("full_name")
        ref, cross = head.get("ref"), not (hrepo and brepo and hrepo == brepo)
    if not isinstance(ref, str) or not isinstance(cross, bool):
        sys.exit(1)
    keep.append({"number": p["number"], "headRefName": ref, "isCrossRepository": cross, "body": p.get("body") or ""})
json.dump(keep, open(sys.argv[2], "w", encoding="utf-8"))
PY

# -B: no scripts/__pycache__/ written into the given clone (it imports lesson_gate.py).
python3 -I -B "$PLUGIN/scripts/lessons_check.py" sweep --project-lessons "${FILES[@]}" --lessons "$T/LESSONS.md" \
  --open-prs-json "$T/prs.json" --json "$T/out.json" > "$T/report.md" 2> "$T/sweep.err"
RC=$?
# The verdict comes from the JSON, never from the exit code alone: a crash also exits 1.
STATE=$(python3 -I - "$T/out.json" "$RC" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
    files, missed, unparsed = d["files"], d["missed"], d["unparsed"]
except (OSError, ValueError, KeyError, TypeError):
    print("bad"); sys.exit(0)
rc = sys.argv[2]
if rc == "1" and missed:
    print("missed")
elif rc == "0" and not missed:
    gaps = [f"{f['path']} is missing" for f in files if not f["exists"]]
    gaps += [f"{f['path']} has no lesson lines" for f in files if f["exists"] and not f["lessons"] and not f.get("skipped")]
    gaps += [f"{len(unparsed)} line(s) could not be read"] if unparsed else []
    absent_only = gaps and all(not f["exists"] for f in files) and not unparsed
    print(("clean-absent:" if absent_only else "clean-incomplete:" if gaps else "clean") + "; ".join(gaps))
else:
    print("bad")
PY
)
# where_failed: which file and line the checker refused, from its first stderr line, or nothing.
# Its message quotes text from the lessons files (a ParseError names table header cells), so
# only the file (dev-brain's, or one of LESSONS_FILES as configured, when that is a plain path)
# and the line number are kept, never the message.
# Paths are compared as Python prints them: runs of / collapsed, a leading ./ dropped.
norm_path() {
  local p=$1
  while [[ $p == *//* ]]; do p=${p//\/\//\/}; done
  while [[ $p == ./* ]]; do p=${p#./}; done
  printf '%s' "$p"
}
where_failed() {
  local first f path line
  first=$(head -n 1 "$T/sweep.err" 2>/dev/null | head -c 4096)
  [[ $first =~ ^lessons_check\.py:\ (.+):([0-9]{1,7}):\  ]] || return 0
  path=${BASH_REMATCH[1]}; line=${BASH_REMATCH[2]}
  if [ "$path" = "$(norm_path "$T/LESSONS.md")" ]; then
    printf "; dev-brain's LESSONS.md, line %s" "$line"; return 0
  fi
  for f in "${FILES[@]}"; do
    if [ "$path" = "$(norm_path "$f")" ]; then
      [[ $f =~ ^[A-Za-z0-9._/-]{1,200}$ ]] || f='a file of LESSONS_FILES'
      printf '; %s, line %s' "$f" "$line"; return 0
    fi
  done
}
case $STATE in
  bad) cannot "lessons_check.py sweep did not produce a result (rc=$RC$(where_failed))" ;;
esac
# A clean result against main (the fallback) is weaker than the comparison asked for: never
# "nothing missed", so the issue is left as it is (the clean-incomplete path below).
case $STATE in
  clean) [ -n "$FALLBACK" ] && STATE="clean-incomplete:the comparison was with dev-brain's main, not staging" ;;
  clean-incomplete:*) [ -n "$FALLBACK" ] && STATE="$STATE; the comparison was with dev-brain's main, not staging" ;;
esac
if [ -n "$INCOMPLETE" ]; then
  echo "::warning::lessons sweep: the open-PR list may be incomplete ($INCOMPLETE)"
  { printf '**Note:** the open-PR list may be incomplete: some lessons below may already be proposed (%s).\n\n' "$INCOMPLETE"
    cat "$T/report.md"; } > "$T/report.tmp" && mv "$T/report.tmp" "$T/report.md"
fi
if [ -n "$FALLBACK" ]; then
  { printf '**Note:** %s.\n\n' "$FALLBACK"; cat "$T/report.md"; } > "$T/report.tmp" && mv "$T/report.tmp" "$T/report.md"
fi
cat "$T/report.md" >> "$SUMMARY"
# A run that finds missed lessons stays green but is not silent: one warning with the count
# only (lesson lines are untrusted text and never reach the log; the list is in the summary).
if [ "$STATE" = missed ]; then
  MISSED=$(python3 -I -c 'import json, sys; print(len(json.load(open(sys.argv[1], encoding="utf-8"))["missed"]))' "$T/out.json" 2>/dev/null)
  [[ $MISSED =~ ^[0-9]{1,6}$ ]] || MISSED='some'
  echo "::warning::lessons sweep: $MISSED lesson line(s) here are not in dev-brain's $BRANCH nor in an open dev-brain lesson PR; the list is in the run summary and the sweep issue"
fi

ISSUE=$(find_issue) || fail "gh issue list failed or did not return a JSON array of issues: $(head -c 300 "$T/issues.json" "$T/gh.err" | tr '\n' ' ')"

case $STATE in
  clean)
    if [ "$ISSUE" != none ]; then
      printf 'The weekly sweep found every lesson of %s in dev-brain or in an open dev-brain lesson PR. Closing.\n' "${FILES[*]}" > "$T/close.md"
      gh issue close "$ISSUE" --comment "$(cat "$T/close.md")" > /dev/null || fail "could not close issue #$ISSUE"
      echo "lessons sweep: nothing missed; closed issue #$ISSUE"
    else
      echo "lessons sweep: nothing missed"
    fi
    exit 0 ;;
  clean-absent:*|clean-incomplete:*)
    GAPS=${STATE#*:}
    if [ "$ISSUE" = none ] && [ "${STATE%%:*}" = clean-absent ]; then
      echo "lessons sweep: no project lessons file yet; nothing to sweep"   # a new app
      exit 0
    fi
    echo "::warning::lessons sweep found nothing missed, but $GAPS; the issue is left as it is"
    printf '\nNothing missed, but %s: not treated as clean, so the sweep issue (if any) stays open. Check LESSONS_FILES in .github/workflows/lessons-sweep.yml and the file itself.\n' "$GAPS" >> "$SUMMARY"
    exit 0 ;;
esac

{
  echo "$MARKER"
  echo "Written by the weekly Lessons Sweep (\`.github/workflows/lessons-sweep.yml\`); it rewrites this body each week and closes the issue when nothing is missed."
  echo
  cat "$T/report.md"
  echo
  echo "Promote a line with \`/dev-brain:promote-lesson <path:line>\` in a Claude Code session in this repository (it checks shape and duplicates first and opens the dev-brain lesson PR into dev-brain's staging, which merges once its Lesson gate passes if auto-merge is on for it), or mark a project-only line with \`<!-- dev-brain:skip project-only -->\` in a PR here."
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
