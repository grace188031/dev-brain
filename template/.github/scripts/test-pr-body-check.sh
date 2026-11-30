#!/usr/bin/env bash
# Self-test for .github/scripts/pr-body-check.py (story-58-7). Runs locally, no
# network, and runs FIRST in .github/workflows/pr-body-check.yml:
#   bash .github/scripts/test-pr-body-check.sh
# Every case prints PASS or FAIL; the script exits 1 on any FAIL.
# Seen red 2026-11-08: against a stub that always exits 0 (and before the
# workflow file existed), 22 of 32 cases failed: every case that expects a red
# verdict, an exit 2, an error text or the workflow pin. The workflow pin is
# skipped (SKIP line) while .github/workflows/pr-body-check.yml does not exist.
# Second round (security review of #1844, findings 1-5): 26 new cases; 20 of
# them failed against the previous checker and the previous grep-only pin.
# Third round (2026-11-09, false-fails recorded on #1844): 17 new cases; 10
# seen red (7 false-fail positives: table delimiter row, --- rules, bare fence
# lines (2), doc name before a period, <!-- in inline code and in a fence; 2
# fail-opens: a ~~~ line and a 4-space-indented line each closed a backtick
# fence; 1 from the security review of the fix: `<doc>./other` named the doc).
# Fourth round (second review of #1851): 8 new cases; 3 seen red (cubic heading
# regex, U+2028 line split, link reference definitions); the other 5 each turn
# red when the fence/span/table rule they pin is removed (mutation, 2026-11-09).
# Fifth round (linear-regex salvage from closed #1852): 4 timing cases seen red
# (timeouts) against staging, 1 pin for the moved `/`-or-`.` test, 6 link-ref
# negatives that already fail on staging (no behaviour change).
# Sixth round (Dependabot exemption, user ruling 2026-11-09): 7 cases seen red
# against staging (6 exempt cases and the log line: a Dependabot PR has no headings);
# the 9 negatives already fail on staging and pin that the exemption stays narrow.
# Seventh round (#1855 security review): 5 more negatives; the U+2028 case seen
# red against 2cc9dc19 (splitlines() cut the name in two, both halves exempt).
# Eighth round (#1855 re-review P3s): 6 real-git-diff cases (a throwaway repo, no
# --files) each turn red when -z or the NUL split is removed (3 mutations, 4 reds each);
# the --owed U+2028 case seen red against staging (splitlines()).
# Ninth round (#1858 review): U+2028 committed name (red under the pre-#1855 code),
# rename and non-ASCII git cases, a bare-CR body case; GIT_* and BASE_REF cleared.
# Mutations: no -z 5 red, splitlines 5, both (pre-#1855) 1, renames on 1, NEWLINE_RE \n-only 1;
# dropping core.quotepath=off is an equivalent mutant while -z is set (git prints -z paths
# verbatim, never quoted), so no case can turn red on it alone.
set -uo pipefail
# A git hook exports GIT_DIR and friends; the throwaway repos below must never
# write into an outer repo (#1858 review).
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
CHECK="$HERE/pr-body-check.py"
WORKFLOW="$REPO/.github/workflows/pr-body-check.yml"
REAL_MAP="$REPO/plan_sync/docs-impact.json"
fails=0

TMP="$(mktemp -d)"
trap 'python3 -c "import shutil,sys; shutil.rmtree(sys.argv[1], ignore_errors=True)" "$TMP"' EXIT

check() { # name expected actual
  if [ "$2" = "$3" ]; then
    printf 'PASS  %-62s expected=%s got=%s\n' "$1" "$2" "$3"
  else
    printf 'FAIL  %-62s expected=%s got=%s\n' "$1" "$2" "$3"
    fails=1
  fi
}

# A small map so the cases do not move when the real map is edited.
MAP="$TMP/map.json"
cat >"$MAP" <<'JSON'
{
  "rows": [
    {"glob": "backend/apps/python-api/app/routes/**", "docs": ["plan_sync/API_CONTRACT.md"], "note": "routes"},
    {"glob": "frontend/app/app/api/**", "docs": ["plan_sync/API_CONTRACT.md"], "note": "BFF"},
    {"glob": "docs/*.md", "docs": ["plan_sync/DOCS_INDEX.md"], "note": "single star stays in one directory"},
    {"glob": "backend/apps/python-api/app/routes/payments.py", "docs": ["plan_sync/FLOWCHART.md"], "note": "a path owing two docs"},
    {"glob": ".github/workflows/**", "docs": [".claude/rules/merge-gates.md"], "note": "workflows"}
  ]
}
JSON

# mk_event <out> <base> <head_ref> <head_repo> <body_file|-null->
mk_event() {
  python3 - "$@" <<'PY'
import json, os, sys
out, base, head_ref, head_repo, body_file = sys.argv[1:6]
body = None if body_file == "-null-" else open(body_file, encoding="utf-8", newline="").read()
event = {"pull_request": {
    "number": 1, "body": body,
    "base": {"ref": base, "repo": {"full_name": "owner/repo"}},
    "head": {"ref": head_ref, "repo": {"full_name": head_repo}},
}}
# PR_USER_LOGIN / PR_USER_TYPE set the PR author (the Dependabot cases).
login = os.environ.get("PR_USER_LOGIN")
if login is not None:
    event["pull_request"]["user"] = {"login": login, "type": os.environ.get("PR_USER_TYPE", "User")}
json.dump(event, open(out, "w", encoding="utf-8"))
PY
}

# run_case <name> <expected_rc> <body_file|-null-> <files_file> [base] [head_ref] [head_repo]
# Leaves the output in $TMP/out.txt for follow-up assertions.
run_case() {
  local name="$1" want="$2" body="$3" files="$4"
  local base="${5:-staging}" head="${6:-feat/root/story-1-1-x}" repo="${7:-owner/repo}"
  mk_event "$TMP/event.json" "$base" "$head" "$repo" "$body"
  python3 "$CHECK" --event "$TMP/event.json" --files "$files" --map "$MAP" >"$TMP/out.txt" 2>&1
  check "$name" "$want" "$?"
}

body() { # body <name> ; reads the body text on stdin
  cat >"$TMP/$1.md"
  printf '%s' "$TMP/$1.md"
}

printf 'README.md\n' >"$TMP/unmapped.txt"
printf 'backend/apps/python-api/app/routes/score.py\nREADME.md\n' >"$TMP/routes.txt"
printf 'frontend/app/app/api/sessions/%s/route.ts\n' '[id]' >"$TMP/bff.txt"
printf 'docs/a/b.md\n' >"$TMP/deep.txt"
printf 'docs/top.md\n' >"$TMP/top.txt"

GOOD=$(body good <<'MD'
## Summary
x

## Docs updated
None: no doc covers this change

## Lessons recorded
None: nothing new
MD
)

# ---- headings -----------------------------------------------------------------
run_case "both headings with None: reason pass" 0 "$GOOD" "$TMP/unmapped.txt"

B=$(body no_docs <<'MD'
## Summary
x

## Lessons recorded
None: nothing new
MD
)
run_case "missing ## Docs updated fails" 1 "$B" "$TMP/unmapped.txt"
OUT=$(grep -F 'Docs updated' "$TMP/out.txt" || true)
check "missing heading is named in the error" "named" "$([ -n "$OUT" ] && echo named || echo silent)"

B=$(body no_lessons <<'MD'
## Docs updated
None: nothing owed
MD
)
run_case "missing ## Lessons recorded fails" 1 "$B" "$TMP/unmapped.txt"

B=$(body empty_docs <<'MD'
## Docs updated

## Lessons recorded
None: nothing new
MD
)
run_case "## Docs updated with no line beneath fails" 1 "$B" "$TMP/unmapped.txt"

B=$(body empty_tail <<'MD'
## Docs updated
None: nothing owed

## Lessons recorded


MD
)
run_case "heading at end of body with only blank lines fails" 1 "$B" "$TMP/unmapped.txt"

B=$(body bare_none <<'MD'
## Docs updated
None:

## Lessons recorded
None: nothing new
MD
)
run_case "None: with no reason fails" 1 "$B" "$TMP/unmapped.txt"

B=$(body file_lines <<'MD'
## Docs updated
- plan_sync/FLOWCHART.md: checkout step

## Lessons recorded
- CLAUDE.md: one new lesson line
MD
)
run_case "file lines under both headings pass" 0 "$B" "$TMP/unmapped.txt"

B=$(body fenced <<'MD'
## Lessons recorded
None: nothing new

```
## Docs updated
None: inside a code fence
```
MD
)
run_case "heading inside a code fence does not count" 1 "$B" "$TMP/unmapped.txt"

printf '## Docs updated\r\nNone: nothing owed\r\n\r\n## Lessons recorded\r\nNone: nothing new\r\n' >"$TMP/crlf.md"
run_case "CRLF body (web editor) passes" 0 "$TMP/crlf.md" "$TMP/unmapped.txt"

B=$(body case <<'MD'
## docs updated
None: nothing owed

##  Lessons Recorded
None: nothing new
MD
)
run_case "heading case and spacing are tolerated" 0 "$B" "$TMP/unmapped.txt"

run_case "null body fails" 1 "-null-" "$TMP/unmapped.txt"

# ---- docs-impact map ------------------------------------------------------------
B=$(body routes_wrong <<'MD'
## Docs updated
- plan_sync/FLOWCHART.md

## Lessons recorded
None: nothing new
MD
)
run_case "mapped route path without its doc fails" 1 "$B" "$TMP/routes.txt"
OUT=$(grep -F 'backend/apps/python-api/app/routes/score.py' "$TMP/out.txt" | grep -F 'plan_sync/API_CONTRACT.md' || true)
check "error names the path and the doc owed" "named" "$([ -n "$OUT" ] && echo named || echo silent)"

B=$(body routes_doc <<'MD'
## Docs updated
- `plan_sync/API_CONTRACT.md`: new score route

## Lessons recorded
None: nothing new
MD
)
run_case "mapped route path with its doc passes" 0 "$B" "$TMP/routes.txt"
# Security review of #1844, finding 1: a `None:` waives only the doc it names.
run_case "owed doc with a bare None: <reason> fails" 1 "$GOOD" "$TMP/routes.txt"
OUT=$(grep -F 'plan_sync/API_CONTRACT.md' "$TMP/out.txt" || true)
check "bare None: error names the doc owed" "named" "$([ -n "$OUT" ] && echo named || echo silent)"
B=$(body none_doc <<'MD'
## Docs updated
None: plan_sync/API_CONTRACT.md: the route shape did not change

## Lessons recorded
None: nothing new
MD
)
run_case "None: <doc>: <reason> waives that doc" 0 "$B" "$TMP/routes.txt"
B=$(body none_doc_noreason <<'MD'
## Docs updated
None: plan_sync/API_CONTRACT.md:

## Lessons recorded
None: nothing new
MD
)
run_case "None: <doc>: with no reason fails" 1 "$B" "$TMP/routes.txt"
printf 'backend/apps/python-api/app/routes/payments.py\n' >"$TMP/payments.txt"
run_case "two docs owed, only one waived, fails" 1 "$TMP/none_doc.md" "$TMP/payments.txt"
B=$(body two_docs <<'MD'
## Docs updated
None: plan_sync/API_CONTRACT.md: no new endpoint
- plan_sync/FLOWCHART.md: webhook step

## Lessons recorded
None: nothing new
MD
)
run_case "two docs owed, one waived and one named, passes" 0 "$B" "$TMP/payments.txt"

# Finding 2: the doc is matched on path boundaries, never as a raw substring.
B=$(body bak <<'MD'
## Docs updated
- x/plan_sync/API_CONTRACT.md.bak

## Lessons recorded
None: nothing new
MD
)
run_case "x/plan_sync/API_CONTRACT.md.bak does not name the doc" 1 "$B" "$TMP/routes.txt"
printf '.github/workflows/x.yml\n' >"$TMP/wf.txt"
B=$(body tilde <<'MD'
## Docs updated
- .claude/rules/merge-gates.md~

## Lessons recorded
None: nothing new
MD
)
run_case ".claude/rules/merge-gates.md~ does not name the doc" 1 "$B" "$TMP/wf.txt"
B=$(body colon <<'MD'
## Docs updated
- .claude/rules/merge-gates.md: new bullet

## Lessons recorded
None: nothing new
MD
)
run_case "doc followed by a colon names the doc" 0 "$B" "$TMP/wf.txt"

# Finding 3: HTML comments and word-less lines are not content.
B=$(body comment <<'MD'
## Docs updated
<!-- list the docs -->

## Lessons recorded
None: nothing new
MD
)
run_case "comment-only section fails" 1 "$B" "$TMP/unmapped.txt"
B=$(body comment_ml <<'MD'
## Docs updated
<!--
None: a reason hidden in a comment
-->

## Lessons recorded
None: nothing new
MD
)
run_case "multi-line comment section fails" 1 "$B" "$TMP/unmapped.txt"
B=$(body comment_heading <<'MD'
<!--
## Docs updated
None: inside a comment
-->
## Lessons recorded
None: nothing new
MD
)
run_case "heading inside a comment does not count" 1 "$B" "$TMP/unmapped.txt"
for junk in '-' '.' 'None: -' 'None: .'; do
  printf '## Docs updated\n%s\n\n## Lessons recorded\nNone: nothing new\n' "$junk" >"$TMP/junk.md"
  run_case "word-less line '$junk' fails" 1 "$TMP/junk.md" "$TMP/unmapped.txt"
done
printf '## Docs updated\n\342\200\213\n\n## Lessons recorded\nNone: nothing new\n' >"$TMP/zwsp.md"
run_case "zero-width-space-only line fails" 1 "$TMP/zwsp.md" "$TMP/unmapped.txt"

# Finding 5: a lone surrogate in the body must not crash the printer.
printf '{"pull_request": {"body": "## Summary \\ud800 x\\n\\n## Lessons recorded\\nNone: nothing new", "base": {"ref": "staging", "repo": {"full_name": "owner/repo"}}, "head": {"ref": "feat/x", "repo": {"full_name": "owner/repo"}}}}' >"$TMP/surrogate.json"
python3 "$CHECK" --event "$TMP/surrogate.json" --files "$TMP/unmapped.txt" --map "$MAP" >"$TMP/out.txt" 2>&1
check "lone surrogate in a heading fails on the heading (exit 1)" "1" "$?"
OUT=$(grep -F '::error::PR body has no' "$TMP/out.txt" | grep -F 'ud800' || true)
check "lone surrogate is printed escaped inside ::error::" "escaped" "$([ -n "$OUT" ] && echo escaped || echo crashed)"
printf '{"pull_request": {"body": "\355\240\200"}}' >"$TMP/badutf8.json"
python3 "$CHECK" --event "$TMP/badutf8.json" --files "$TMP/unmapped.txt" --map "$MAP" >"$TMP/out.txt" 2>&1
check "raw surrogate bytes in the payload exit 2" "2" "$?"
OUT=$(grep -F '::error::' "$TMP/out.txt" || true)
check "raw surrogate bytes report ::error::" "said" "$([ -n "$OUT" ] && echo said || echo silent)"

B=$(body routes_empty <<'MD'
## Docs updated
- frontend/app/README.md

## Lessons recorded
None: nothing new
MD
)
run_case "** glob matches a deep BFF path (doc missing) fails" 1 "$B" "$TMP/bff.txt"
run_case "single * does not cross a directory (no doc owed)" 0 "$B" "$TMP/deep.txt"
run_case "single * matches in its own directory (doc missing)" 1 "$B" "$TMP/top.txt"

python3 "$CHECK" --owed --files "$TMP/routes.txt" --map "$MAP" >"$TMP/out.txt" 2>&1
OUT=$(grep -Fx 'plan_sync/API_CONTRACT.md <- backend/apps/python-api/app/routes/score.py' "$TMP/out.txt" || true)
check "--owed lists the doc and the path that owes it (/dev-brain:save 4d)" "listed" "$([ -n "$OUT" ] && echo listed || echo absent)"

# ---- false-fails recorded on #1844 (fix 2026-11-09) ------------------------------
# Each positive case below failed against the 2026-11-08 checker (seen red); each
# negative case proves the fix did not open the gate. Plain heredocs: backticks
# in a heredoc inside $(...) mis-parse (see the injection case below).
cat >"$TMP/table.md" <<'MD'
## Docs updated
| Doc | Change |
| :--- | :----- |
| plan_sync/API_CONTRACT.md | new score route |

## Lessons recorded
None: nothing new
MD
B="$TMP/table.md"
run_case "fp: doc named inside a markdown table passes" 0 "$B" "$TMP/routes.txt"
cat >"$TMP/table_wrong.md" <<'MD'
## Docs updated
| Doc | Change |
| --- | --- |
| plan_sync/FLOWCHART.md | step |

## Lessons recorded
None: nothing new
MD
B="$TMP/table_wrong.md"
run_case "neg: table naming a different doc still fails" 1 "$B" "$TMP/routes.txt"
cat >"$TMP/table_only_delim.md" <<'MD'
## Docs updated
| --- | --- |

## Lessons recorded
None: nothing new
MD
B="$TMP/table_only_delim.md"
run_case "neg: section holding only a table delimiter row fails" 1 "$B" "$TMP/unmapped.txt"

cat >"$TMP/hrule.md" <<'MD'
## Summary
x

---

## Docs updated
None: no doc covers this change

***

## Lessons recorded
None: nothing new

___
MD
B="$TMP/hrule.md"
run_case "fp: --- / *** / ___ horizontal rules pass" 0 "$B" "$TMP/unmapped.txt"
cat >"$TMP/hrule_only.md" <<'MD'
## Docs updated
---

## Lessons recorded
None: nothing new
MD
B="$TMP/hrule_only.md"
run_case "neg: section holding only a --- rule fails" 1 "$B" "$TMP/unmapped.txt"

cat >"$TMP/fence_ok.md" <<'MD'
## Docs updated
None: no doc covers this change

## Lessons recorded
None: nothing new
```
bash .github/scripts/test-pr-body-check.sh
```
MD
B="$TMP/fence_ok.md"
run_case "fp: a plain triple-backtick fence under a heading passes" 0 "$B" "$TMP/unmapped.txt"
cat >"$TMP/fence_doc.md" <<'MD'
## Docs updated
```
plan_sync/API_CONTRACT.md
```

## Lessons recorded
None: nothing new
MD
B="$TMP/fence_doc.md"
run_case "fp: doc named inside a fenced block passes" 0 "$B" "$TMP/routes.txt"
cat >"$TMP/fence_empty.md" <<'MD'
## Docs updated
```
```

## Lessons recorded
None: nothing new
MD
B="$TMP/fence_empty.md"
run_case "neg: section holding only an empty fence fails" 1 "$B" "$TMP/unmapped.txt"
cat >"$TMP/fence_mixed.md" <<'MD'
## Lessons recorded
None: nothing new

## Notes
```
~~~
## Docs updated
None: inside the backtick fence
## Still in the fence
~~~
```
MD
B="$TMP/fence_mixed.md"
run_case "neg: a ~~~ line does not close a backtick fence" 1 "$B" "$TMP/unmapped.txt"
cat >"$TMP/fence_indented_close.md" <<'MD'
## Lessons recorded
None: nothing new

## Notes
```
    ```
## Docs updated
None: still inside the fence
## Still in the fence
```
MD
B="$TMP/fence_indented_close.md"
run_case "neg: a 4-space-indented fence line does not close a fence" 1 "$B" "$TMP/unmapped.txt"

cat >"$TMP/period.md" <<'MD'
## Docs updated
- Added the score route to plan_sync/API_CONTRACT.md.

## Lessons recorded
None: nothing new
MD
B="$TMP/period.md"
run_case "fp: doc name immediately before a period passes" 0 "$B" "$TMP/routes.txt"
cat >"$TMP/period_ext.md" <<'MD'
## Docs updated
- plan_sync/API_CONTRACT.md.old

## Lessons recorded
None: nothing new
MD
B="$TMP/period_ext.md"
run_case "neg: doc name followed by .old still does not name the doc" 1 "$B" "$TMP/routes.txt"
# Security review of this fix, finding 3: a period followed by a path is not a sentence end.
printf '## Docs updated\n- plan_sync/API_CONTRACT.md./other\n\n## Lessons recorded\nNone: nothing new\n' >"$TMP/period_path.md"
run_case "neg: doc name followed by ./other does not name the doc" 1 "$TMP/period_path.md" "$TMP/routes.txt"

cat >"$TMP/comment_code.md" <<'MD'
## Summary
The check strips `<!--` comments before it reads the body.

## Docs updated
None: no doc covers this change

## Lessons recorded
None: nothing new
MD
B="$TMP/comment_code.md"
run_case "fp: <!-- inside an inline code span passes" 0 "$B" "$TMP/unmapped.txt"
cat >"$TMP/comment_fence.md" <<'MD'
## Summary
```
<!--
```

## Docs updated
None: no doc covers this change

## Lessons recorded
None: nothing new
MD
B="$TMP/comment_fence.md"
run_case "fp: <!-- inside a fenced block passes" 0 "$B" "$TMP/unmapped.txt"
cat >"$TMP/comment_after_code.md" <<'MD'
## Summary
`<!--` is a comment opener; the next one is real. <!--
## Docs updated
None: hidden in a comment
--> done

## Lessons recorded
None: nothing new
MD
B="$TMP/comment_after_code.md"
run_case "neg: a real comment after an inline-code <!-- still hides" 1 "$B" "$TMP/unmapped.txt"
cat >"$TMP/comment_unmatched_tick.md" <<'MD'
## Summary
a stray ` then <!--
## Docs updated
None: hidden in a comment
--> done

## Lessons recorded
None: nothing new
MD
B="$TMP/comment_unmatched_tick.md"
run_case "neg: an unmatched backtick does not shield a comment" 1 "$B" "$TMP/unmapped.txt"

# ---- second review of the fix (#1851, 2026-11-09) ---------------------------------
# Finding 1: the heading regex was cubic on a run of spaces ("## a" + 4000
# spaces + "x" took ~59 s). 64 KB of spaces must finish in under 2 s.
# fast_case <name> <body file>: the check exits 0 within 2 s (killed at 10 s).
# Used for every regex timing pin.
fast_case() {
  local verdict
  verdict=$(python3 - "$CHECK" "$2" "$TMP/unmapped.txt" "$MAP" "$TMP" <<'PY'
import json, subprocess, sys, time
check, body, files, m, tmp = sys.argv[1:6]
ev = {"pull_request": {"body": open(body, encoding="utf-8").read(), "base": {"ref": "staging", "repo": {"full_name": "o/r"}}, "head": {"ref": "feat/x", "repo": {"full_name": "o/r"}}}}
json.dump(ev, open(tmp + "/slow.json", "w"))
t = time.time()
try:
    rc = subprocess.run([sys.executable, check, "--event", tmp + "/slow.json", "--files", files, "--map", m], capture_output=True, timeout=10).returncode
except subprocess.TimeoutExpired:
    print("timeout")
    sys.exit(0)
print("fast" if rc == 0 and time.time() - t < 2 else f"slow rc={rc} {time.time() - t:.1f}s")
PY
)
  check "$1" "fast" "$verdict"
}
# 64 KB adversarial bodies, one file each.
python3 - "$TMP" <<'PY'
import sys
tmp, N = sys.argv[1], 65536
tail = "\n\n## Lessons recorded\nNone: y\n"
bodies = {
    "slow_heading": "## a" + " " * N + "x\n\n## Docs updated\nNone: x" + tail,
    "slow_delim_trail": "## Docs updated\nNone: x\n|-" + " " * N + "x" + tail,
    "slow_delim_lead": "## Docs updated\nNone: x\n" + " " * N + "x|" + tail,
    "slow_nonedoc_path": "## Docs updated\nNone: " + "a/" * (N // 2) + " x" + tail,
    "slow_nonedoc_dots": "## Docs updated\nNone: " + "." * N + "`x" + tail,
}
for name, body in bodies.items():
    open(f"{tmp}/{name}.md", "w", encoding="utf-8").write(body)
PY
fast_case "fp: 64 KB of spaces in a heading finishes in under 2 s" "$TMP/slow_heading.md"
# Linear-regex salvage (2026-11-09, from closed #1852): TABLE_DELIM_RE was
# quadratic on leading or trailing spaces, NONE_DOC_RE on a long path-like
# reason (11-32 s each; seen red as timeouts against staging d332c441).
fast_case "fp: table delimiter with 64 KB of trailing spaces is fast" "$TMP/slow_delim_trail.md"
fast_case "fp: table delimiter with 64 KB of leading spaces is fast" "$TMP/slow_delim_lead.md"
fast_case "fp: None: reason of 64 KB a/a/a is fast" "$TMP/slow_nonedoc_path.md"
fast_case "fp: None: reason of 64 KB dots is fast" "$TMP/slow_nonedoc_dots.md"
# The `/`-or-`.` test moved from NONE_DOC_RE into Python: a `None: <word>:`
# with no path is a reason, not a doc waiver with an empty reason.
printf '## Docs updated\nNone: unchanged:\n\n## Lessons recorded\nNone: nothing new\n' >"$TMP/none_word_colon.md"
run_case "fp: None: <word>: without a path is a reason" 0 "$TMP/none_word_colon.md" "$TMP/unmapped.txt"
# Closed #1852 (review FAIL, two P1 fail-opens): every `[x]:`-shaped line stays
# hidden. GitHub renders each of these definitions as nothing, so none may
# name the doc (all fail on staging too; pinned so a relaxed rule shows red).
python3 - "$TMP" <<'PY'
import sys
tmp, D = sys.argv[1], "plan_sync/API_CONTRACT.md"
tail = "\n\n## Lessons recorded\nNone: nothing new\n"
bodies = {
    "lr_fn_words": f"## Docs updated\n[^1]: {D} was updated" + tail,
    "lr_after_h3": f"## Docs updated\n ### Notes\n[{D}]: /x" + tail,
    "lr_after_code": f"## Docs updated\n    code\n[{D}]: /x" + tail,
    "lr_after_pre": f"## Docs updated\n<pre>x</pre>\n[{D}]: /x" + tail,
    "lr_after_ol": f"## Docs updated\n1.\n[{D}]: /x" + tail,
    "lr_after_decl": f"## Docs updated\n<!X>\n[{D}]: /x" + tail,
}
for name, body in bodies.items():
    open(f"{tmp}/{name}.md", "w", encoding="utf-8").write(body)
PY
run_case "neg: a multi-word [^1]: footnote does not name the doc" 1 "$TMP/lr_fn_words.md" "$TMP/routes.txt"
run_case "neg: a definition after ' ### Notes' does not name the doc" 1 "$TMP/lr_after_h3.md" "$TMP/routes.txt"
run_case "neg: a definition after an indented code line does not name the doc" 1 "$TMP/lr_after_code.md" "$TMP/routes.txt"
run_case "neg: a definition after <pre>x</pre> does not name the doc" 1 "$TMP/lr_after_pre.md" "$TMP/routes.txt"
run_case "neg: a definition after '1.' does not name the doc" 1 "$TMP/lr_after_ol.md" "$TMP/routes.txt"
run_case "neg: a definition after <!X> does not name the doc" 1 "$TMP/lr_after_decl.md" "$TMP/routes.txt"

# Finding 2: GitHub splits lines on \n, \r\n and \r only; U+2028 does not start
# a new line, so a heading after it is paragraph text.
printf 'see\342\200\250## Docs updated\342\200\250plan_sync/API_CONTRACT.md\n\n## Lessons recorded\nNone: nothing new\n' >"$TMP/u2028.md"
run_case "neg: a heading after U+2028 is not a heading" 1 "$TMP/u2028.md" "$TMP/routes.txt"

# Finding 3: a link reference definition renders nothing.
cat >"$TMP/linkref.md" <<'MD'
## Docs updated
[plan_sync/API_CONTRACT.md]: /x

## Lessons recorded
[lesson]: /y
MD
run_case "neg: sections holding only link reference definitions fail" 1 "$TMP/linkref.md" "$TMP/routes.txt"

# Finding 4: one case per fence / span / table rule (each proven by mutation).
cat >"$TMP/fence_short_close.md" <<'MD'
## Lessons recorded
None: nothing new

## Notes
````
```
## Docs updated
None: inside the four-backtick fence
## Still in the fence
````
MD
run_case "neg: a closer shorter than the opener does not close the fence" 1 "$TMP/fence_short_close.md" "$TMP/unmapped.txt"
cat >"$TMP/fence_info_tick.md" <<'MD'
## Lessons recorded
None: nothing new

## Notes
```not`a fence
## Docs updated
None: outside any fence
MD
run_case "fp: a backtick in a backtick info string is not a fence opener" 0 "$TMP/fence_info_tick.md" "$TMP/unmapped.txt"
cat >"$TMP/tick_unequal.md" <<'MD'
## Summary
``a <!-- `
## Docs updated
None: hidden in a comment
--> done

## Lessons recorded
None: nothing new
MD
run_case "neg: backtick runs of unequal length do not pair" 1 "$TMP/tick_unequal.md" "$TMP/unmapped.txt"
cat >"$TMP/fence_indented_open.md" <<'MD'
## Lessons recorded
None: nothing new

## Notes
    ```
## Docs updated
None: an indented code line opened no fence
MD
run_case "fp: a 4-space-indented fence line opens no fence" 0 "$TMP/fence_indented_open.md" "$TMP/unmapped.txt"
cat >"$TMP/delim_nopipe.md" <<'MD'
## Docs updated
None: no doc covers this change
---:

## Lessons recorded
None: nothing new
MD
run_case "neg: ---: without a pipe is not a table delimiter (word-less line)" 1 "$TMP/delim_nopipe.md" "$TMP/unmapped.txt"

# ---- release PR (staging -> main) ----------------------------------------------
run_case "release PR staging->main, same repo, empty body is exempt" 0 "-null-" "$TMP/routes.txt" main staging owner/repo
OUT=$(grep -F 'release PR' "$TMP/out.txt" || true)
check "release exemption is announced in the log" "said" "$([ -n "$OUT" ] && echo said || echo silent)"
run_case "head named staging from a fork is NOT exempt" 1 "-null-" "$TMP/routes.txt" main staging fork/repo
run_case "feature PR into main is NOT exempt" 1 "-null-" "$TMP/routes.txt" main feat/root/x owner/repo
run_case "staging as head into staging is NOT exempt" 1 "-null-" "$TMP/routes.txt" staging staging owner/repo

# ---- Dependabot PR (author dependabot[bot], type Bot, dependency files only) ------
# dep_case <name> <expected_rc> <login> <type> <path...>: null body, files as given.
dep_case() {
  local name="$1" want="$2" login="$3" type="$4"
  shift 4
  : >"$TMP/dep.txt"
  local f
  for f in "$@"; do printf '%s\n' "$f" >>"$TMP/dep.txt"; done
  PR_USER_LOGIN="$login" PR_USER_TYPE="$type" run_case "$name" "$want" "-null-" "$TMP/dep.txt"
}
dep_case "dependabot: npm manifest + pnpm lock, empty body is exempt" 0 'dependabot[bot]' Bot frontend/app/package.json frontend/app/pnpm-lock.yaml
OUT=$(grep -F 'Dependabot' "$TMP/out.txt" || true)
check "dependabot exemption is announced in the log" "said" "$([ -n "$OUT" ] && echo said || echo silent)"
dep_case "dependabot: uv.lock only is exempt" 0 'dependabot[bot]' Bot backend/apps/python-api/uv.lock
dep_case "dependabot: pyproject.toml + uv.lock is exempt" 0 'dependabot[bot]' Bot backend/apps/python-api/pyproject.toml backend/apps/python-api/uv.lock
dep_case "dependabot: .github/requirements-ci.txt is exempt" 0 'dependabot[bot]' Bot .github/requirements-ci.txt
dep_case "dependabot: a workflow uses: bump is exempt" 0 'dependabot[bot]' Bot .github/workflows/backend-ci.yml
dep_case "dependabot: root package-lock.json is exempt" 0 'dependabot[bot]' Bot package-lock.json
dep_case "neg: dependabot + a non-dependency file is NOT exempt" 1 'dependabot[bot]' Bot frontend/app/pnpm-lock.yaml README.md
dep_case "neg: dependabot + an app/routes file is NOT exempt" 1 'dependabot[bot]' Bot backend/apps/python-api/uv.lock backend/apps/python-api/app/routes/score.py
dep_case "neg: dependabot with no changed file is NOT exempt" 1 'dependabot[bot]' Bot
dep_case "neg: user login 'dependabot' (no [bot]) is NOT exempt" 1 'dependabot' User frontend/app/pnpm-lock.yaml
dep_case "neg: login dependabot[bot] with type User is NOT exempt" 1 'dependabot[bot]' User frontend/app/pnpm-lock.yaml
dep_case "neg: another bot is NOT exempt" 1 'renovate[bot]' Bot frontend/app/pnpm-lock.yaml
dep_case "neg: lock-file lookalike name is NOT exempt" 1 'dependabot[bot]' Bot frontend/app/pnpm-lock.yaml.bak
dep_case "neg: a script under .github/workflows/ is NOT exempt" 1 'dependabot[bot]' Bot .github/workflows/scripts/x.sh
dep_case "neg: a nested workflow-looking path is NOT exempt" 1 'dependabot[bot]' Bot x/.github/workflows/ci.yml
# #1855 security review finding 3: regex shape pins (each survived a mutation).
dep_case "neg: a workflow in a subdirectory is NOT exempt" 1 'dependabot[bot]' Bot .github/workflows/sub/x.yml
dep_case "neg: .github/workflows/x.yml.bak is NOT exempt" 1 'dependabot[bot]' Bot .github/workflows/x.yml.bak
dep_case "neg: requirements.txt.py is NOT exempt" 1 'dependabot[bot]' Bot .github/requirements.txt.py
dep_case "neg: dev_requirements.txt is NOT exempt" 1 'dependabot[bot]' Bot .github/dev_requirements.txt
# Finding 1: a name holding U+2028 is one path; its last segment does not make it a dependency file.
dep_case "neg: a path holding U+2028 is NOT exempt" 1 'dependabot[bot]' Bot "$(printf 'frontend/app/package.json\342\200\250/package.json')"

# ---- real git diff (no --files): -z output and the NUL split stay paired ----------
# #1855 re-review P3: every case above passes --files, so nothing ran the git path.
# If changed_files() drops -z or splits on newlines, the paths below join into one
# string that matches no glob and no dependency name: the owed-doc case goes green
# and the Dependabot exempt case goes red.
# mk_git <dir> <path...>: base commit, origin/staging at it, then HEAD adds the paths.
mk_git() {
  local dir="$1"; shift
  local g=(git -C "$dir" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null)
  mkdir -p "$dir"
  "${g[@]}" init -q
  printf 'base\n' >"$dir/BASE.md"
  "${g[@]}" add BASE.md && "${g[@]}" commit -q -m base
  "${g[@]}" update-ref refs/remotes/origin/staging HEAD
  local f
  for f in "$@"; do mkdir -p "$dir/$(dirname "$f")"; printf 'x\n' >"$dir/$f"; done
  "${g[@]}" add -A && "${g[@]}" commit -q -m head
}
# git_case <name> <expected_rc> <body_file|-null-> <dir>: the checker runs git diff itself.
git_case() {
  mk_event "$TMP/event.json" staging feat/root/story-1-1-x owner/repo "$3"
  BASE_REF='' python3 "$CHECK" --event "$TMP/event.json" --repo "$4" --map "$MAP" >"$TMP/out.txt" 2>&1
  check "$1" "$2" "$?"
}
mk_git "$TMP/git-app" "README.md" "docs dir/a b.md" "backend/apps/python-api/app/routes/score.py"
git_case "git diff: 3 files, owed API_CONTRACT.md not named, fails" 1 "$GOOD" "$TMP/git-app"
OUT=$(grep -F 'routes/score.py is mapped to plan_sync/API_CONTRACT.md' "$TMP/out.txt" || true)
check "git diff: the routes path is reported on its own" "split" "$([ -n "$OUT" ] && echo split || echo joined)"
cat >"$TMP/git-named.md" <<'MD'
## Docs updated
- plan_sync/API_CONTRACT.md

## Lessons recorded
None: nothing new
MD
git_case "git diff: 3 files, owed doc named, passes" 0 "$TMP/git-named.md" "$TMP/git-app"
mk_git "$TMP/git-dep" "frontend/app/package.json" "frontend/app/pnpm-lock.yaml" "package-lock.json"
PR_USER_LOGIN='dependabot[bot]' PR_USER_TYPE=Bot git_case "git diff: dependabot, 3 dependency files, exempt" 0 "-null-" "$TMP/git-dep"
OUT=$(grep -F 'dependency files (3)' "$TMP/out.txt" || true)
check "git diff: dependabot sees 3 files" "three" "$([ -n "$OUT" ] && echo three || echo other)"
mk_git "$TMP/git-dep2" "frontend/app/pnpm-lock.yaml" "README.md"
PR_USER_LOGIN='dependabot[bot]' PR_USER_TYPE=Bot git_case "neg: git diff: dependabot + README.md is NOT exempt" 1 "-null-" "$TMP/git-dep2"
# #1858 review P2: the pre-#1855 code (no -z AND splitlines()) passed every case above;
# a committed name holding U+2028 is one path, never two exempt halves.
mk_git "$TMP/git-u2028" "$(printf 'frontend/app/package.json\342\200\250/package.json')"
PR_USER_LOGIN='dependabot[bot]' PR_USER_TYPE=Bot git_case "neg: git diff: dependabot, a U+2028 name is NOT exempt" 1 "-null-" "$TMP/git-u2028"
# #1858 review P3: --no-renames (a routes file renamed away still owes its doc) and
# core.quotepath=off (a non-ASCII routes name is matched, not quoted past the glob).
mk_git "$TMP/git-ren" "backend/apps/python-api/app/routes/old.py"
git -C "$TMP/git-ren" update-ref refs/remotes/origin/staging HEAD
git -C "$TMP/git-ren" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null mv backend/apps/python-api/app/routes/old.py README2.md
git -C "$TMP/git-ren" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -m rename
git_case "git diff: a routes file renamed away still owes its doc" 1 "$GOOD" "$TMP/git-ren"
mk_git "$TMP/git-utf8" "$(printf 'backend/apps/python-api/app/routes/caf\303\251.py')"
git_case "git diff: a non-ASCII routes name owes its doc" 1 "$GOOD" "$TMP/git-utf8"

# ---- --owed (/save Step 4d) splits lines like GitHub ------------------------------
# #1855 re-review P3: one path holding U+2028 must stay one path; splitlines() made its
# second half a routes file that owed API_CONTRACT.md.
printf 'README.md\342\200\250backend/apps/python-api/app/routes/x.py\n' >"$TMP/owed-u2028.txt"
OUT=$(python3 "$CHECK" --owed --files "$TMP/owed-u2028.txt" --map "$MAP" 2>&1)
check "--owed: a U+2028 path is one path and owes nothing" "none" "$(grep -Fq 'No doc owed' <<<"$OUT" && echo none || echo owed)"
printf 'backend/apps/python-api/app/routes/x.py\r\nREADME.md\r\n' >"$TMP/owed-crlf.txt"
OUT=$(python3 "$CHECK" --owed --files "$TMP/owed-crlf.txt" --map "$MAP" 2>&1)
check "--owed: CRLF list still owes the routes doc (read_text newlines)" "owed" "$(grep -Fq 'plan_sync/API_CONTRACT.md <- backend/apps/python-api/app/routes/x.py' <<<"$OUT" && echo owed || echo none)"

# #1858 review P3: a body with bare CR line endings (old Mac editors) has its headings;
# NEWLINE_RE must split on \r alone, or the body is one line and fails.
printf '## Docs updated\rNone: no doc covers this change\r\r## Lessons recorded\rNone: nothing new\r' >"$TMP/cr.md"
run_case "bare-CR body passes (lines end at \\r too)" 0 "$TMP/cr.md" "$TMP/unmapped.txt"

# ---- injection: the body is data, never shell ----------------------------------
# A plain heredoc, not $(body ...): bash mis-parses unbalanced quotes in a
# heredoc nested inside a command substitution.
cat >"$TMP/inject.md" <<'MD'
## Test `$(id)` "double" 'single' %0A::warning::x
$(id) `id` "; id; echo '

## Lessons recorded
None: nothing new
MD
B="$TMP/inject.md"
run_case "injection body without Docs heading fails on the heading" 1 "$B" "$TMP/unmapped.txt"
# shellcheck disable=SC2016  # the literal `$(id)` is the injection probe under test
OUT=$(grep -F '`$(id)` "double" '"'"'single'"'"'' "$TMP/out.txt" || true)
check "body characters appear verbatim in the ::error:: text" "verbatim" "$([ -n "$OUT" ] && echo verbatim || echo absent)"
OUT=$(grep -E 'uid=[0-9]' "$TMP/out.txt" || true)
check "no output of id in the log" "none" "$([ -z "$OUT" ] && echo none || echo leaked)"
OUT=$(grep -E '^::warning::' "$TMP/out.txt" || true)
check "body cannot start its own workflow command (%0A escaped)" "none" "$([ -z "$OUT" ] && echo none || echo injected)"

# ---- fail closed ------------------------------------------------------------------
printf '{ not json' >"$TMP/badmap.json"
mk_event "$TMP/event.json" staging feat/x owner/repo "$GOOD"
python3 "$CHECK" --event "$TMP/event.json" --files "$TMP/unmapped.txt" --map "$TMP/badmap.json" >/dev/null 2>&1
check "unreadable map exits 2" "2" "$?"

mkdir -p "$TMP/repo"
g() { git -C "$TMP/repo" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
g init -q -b base
g commit -q --allow-empty -m base
BASE_REF=no-such-branch python3 "$CHECK" --repo "$TMP/repo" --event "$TMP/event.json" --map "$MAP" >/dev/null 2>&1
check "a failed git diff exits 2 (never an empty pass)" "2" "$?"

# ---- the real map and the workflow ----------------------------------------------
# The map is this repository's own (plan_sync/docs-impact.json). When the test
# runs from the dev-brain template tree, which ships no map, the case is a SKIP
# line, like the workflow pin below; in a consumer the map must exist (the
# checker exits 2 on every PR without it).
if [ -f "$REAL_MAP" ]; then
  python3 "$CHECK" --validate-map "$REAL_MAP" >"$TMP/out.txt" 2>&1
  rc=$?
  check "plan_sync/docs-impact.json: valid, every doc tracked, every glob live" "0" "$rc"
  # bug-628: on failure, show which doc or glob died (the temp file is deleted on exit).
  if [ "$rc" -ne 0 ]; then cat "$TMP/out.txt"; fi
else
  printf 'SKIP  %-62s (no %s yet)\n' "plan_sync/docs-impact.json: valid, every doc tracked, every glob live" "plan_sync/docs-impact.json"
fi

# bug-628: --validate-map also proves every glob matches a tracked file, so a
# row killed by a rename or a mistyped glob turns this job red on the PR that
# kills it (it runs on every PR), not a later backend PR. Seen red 2026-11-16:
# the dead-glob cases exited 0 before the check existed.
# The checker reads `git ls-files` of ITS OWN checkout (two directories above
# the script), so these cases run a copy of it inside a throwaway repository
# that tracks exactly two files: the copy and a doc. The verdicts then do not
# depend on what the surrounding checkout tracks.
VREPO="$TMP/vrepo"
mkdir -p "$VREPO/.github/scripts" "$VREPO/.claude/rules"
cp "$CHECK" "$VREPO/.github/scripts/pr-body-check.py"
printf '# ci\n' >"$VREPO/.claude/rules/ci.md"
vg() { git -C "$VREPO" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
vg init -q
vg add -A && vg commit -q -m fixtures
VCHECK="$VREPO/.github/scripts/pr-body-check.py"
vmap() { # name rows-json -> writes $TMP/vmap-<name>.json
  printf '{"rows": %s}\n' "$2" >"$TMP/vmap-$1.json"
}
vmap live '[{"glob": ".github/scripts/pr-body-check.py", "docs": [".claude/rules/ci.md"], "note": "x"}]'
python3 "$VCHECK" --validate-map "$TMP/vmap-live.json" >"$TMP/out.txt" 2>&1
check "validate-map: a live glob and a real doc pass" "0" "$?"
vmap dead '[{"glob": "no/such/dir/**", "docs": [".claude/rules/ci.md"], "note": "x"}]'
python3 "$VCHECK" --validate-map "$TMP/vmap-dead.json" >"$TMP/out.txt" 2>&1
check "validate-map: a glob matching no tracked file fails" "1" "$?"
grep -q "glob no/such/dir/\*\* matches no tracked file" "$TMP/out.txt"
check "validate-map: the dead glob is named in the error" "0" "$?"
vmap deadfile '[{"glob": ".github/scripts/no-such-checker.py", "docs": [".claude/rules/ci.md"], "note": "x"}]'
python3 "$VCHECK" --validate-map "$TMP/vmap-deadfile.json" >"$TMP/out.txt" 2>&1
check "validate-map: an exact path to a deleted file fails" "1" "$?"
# `.git` is on disk in a clone (a directory) and in a worktree (a file), and is never tracked.
vmap untracked '[{"glob": ".git", "docs": [".claude/rules/ci.md"], "note": "x"}]'
python3 "$VCHECK" --validate-map "$TMP/vmap-untracked.json" >"$TMP/out.txt" 2>&1
check "validate-map: a file on disk but not tracked is a dead glob" "1" "$?"
# A file on disk that was never added is not tracked either.
printf 'x\n' >"$VREPO/.claude/rules/untracked.md"
vmap untrackedglob '[{"glob": ".claude/rules/untracked.md", "docs": [".claude/rules/ci.md"], "note": "x"}]'
python3 "$VCHECK" --validate-map "$TMP/vmap-untrackedglob.json" >"$TMP/out.txt" 2>&1
check "validate-map: an untracked file on disk is a dead glob" "1" "$?"
vmap nodoc '[{"glob": ".github/scripts/pr-body-check.py", "docs": ["plan_sync/NO_SUCH_DOC.md"], "note": "x"}]'
python3 "$VCHECK" --validate-map "$TMP/vmap-nodoc.json" >"$TMP/out.txt" 2>&1
check "validate-map: a missing doc still fails" "1" "$?"
vmap untrackeddoc '[{"glob": ".github/scripts/pr-body-check.py", "docs": [".git"], "note": "x"}]'
python3 "$VCHECK" --validate-map "$TMP/vmap-untrackeddoc.json" >"$TMP/out.txt" 2>&1
check "validate-map: a doc on disk but not tracked fails" "1" "$?"
vmap emptydocs '[{"glob": ".github/scripts/pr-body-check.py", "docs": [], "note": "x"}]'
python3 "$VCHECK" --validate-map "$TMP/vmap-emptydocs.json" >"$TMP/out.txt" 2>&1
check "validate-map: a row with an empty docs list is a tool error" "2" "$?"

# Workflow pin (security review of #1844, finding 4). The PR body, title and
# head ref are attacker text and must never reach a run: script. Pinned: no
# `${{` inside any run: value (inline or block); github.base_ref only as a
# value directly under env:; github.head_ref and github.event. nowhere.
# pin_workflow <file> prints `ok` or the first violation.
pin_workflow() {
  python3 - "$1" <<'PY'
import re, sys

lines = open(sys.argv[1], encoding="utf-8").read().splitlines()


def indent(line):
    return len(line) - len(line.lstrip(" "))


def bad(n, why):
    print(f"line {n}: {why}: {lines[n - 1].strip()}")
    sys.exit(0)


for n, line in enumerate(lines, 1):
    if re.search(r"github\.head_ref|github\.event\.", line):
        bad(n, "github.head_ref / github.event. named")
for n, line in enumerate(lines, 1):
    m = re.match(r"^(\s*)(-\s+)?run:\s*(.*)$", line)
    if not m:
        continue
    key_indent = len(m.group(1)) + len(m.group(2) or "")
    if "${{" in m.group(3):
        bad(n, "expression in a run: value")
    if m.group(3).startswith(("|", ">")):
        for k in range(n, len(lines)):
            nxt = lines[k]
            if nxt.strip() and indent(nxt) <= key_indent:
                break
            if "${{" in nxt:
                bad(k + 1, "expression inside a run: block")
for n, line in enumerate(lines, 1):
    if "github.base_ref" not in line:
        continue
    if not re.match(r"^\s+[A-Z_][A-Z0-9_]*:\s*\$\{\{\s*github\.base_ref\s*\}\}\s*$", line):
        bad(n, "github.base_ref outside a plain env: value")
    k = n - 2
    while k >= 0 and (not lines[k].strip() or lines[k].lstrip().startswith("#") or indent(lines[k]) >= indent(line)):
        k -= 1
    if k < 0 or lines[k].strip() not in ("env:", "- env:"):
        bad(n, "github.base_ref not directly under env:")
print("ok")
PY
}
pin_fails() { [ "$(pin_workflow "$1")" = ok ] && echo pass || echo fail; }
wf() { cat >"$TMP/wf-$1.yml"; printf '%s' "$TMP/wf-$1.yml"; }

W=$(wf good <<'YML'
on:
  pull_request:
jobs:
  j:
    steps:
      - name: Check
        env:
          BASE_REF: ${{ github.base_ref }}
        run: python3 check.py
YML
)
check "pin: env-only base_ref and a plain run: pass" "ok" "$(pin_workflow "$W")"
W=$(wf inline <<'YML'
jobs:
  j:
    steps:
      - run: echo ${{ env.X }}
YML
)
check "pin: an expression in an inline run: fails" "fail" "$(pin_fails "$W")"
W=$(wf block <<'YML'
jobs:
  j:
    steps:
      - name: x
        run: |
          set -e
          echo "origin/${{ github.base_ref }}"
YML
)
check "pin: an expression inside a run: | block fails" "fail" "$(pin_fails "$W")"
W=$(wf headref <<'YML'
jobs:
  j:
    steps:
      - env:
          REF: ${{ github.head_ref }}
        run: true
YML
)
check "pin: github.head_ref anywhere fails" "fail" "$(pin_fails "$W")"
W=$(wf event <<'YML'
concurrency:
  group: pr-${{ github.event.number }}
jobs: {}
YML
)
check "pin: github.event. anywhere fails" "fail" "$(pin_fails "$W")"
W=$(wf basewith <<'YML'
jobs:
  j:
    steps:
      - uses: actions/checkout@0000000000000000000000000000000000000000 # v0
        with:
          ref: ${{ github.base_ref }}
YML
)
check "pin: github.base_ref outside env: fails" "fail" "$(pin_fails "$W")"

if [ -f "$WORKFLOW" ]; then
  check "pin: .github/workflows/pr-body-check.yml" "ok" "$(pin_workflow "$WORKFLOW")"
else
  # The checker lands one PR before its workflow (size cap split, story-58-7).
  printf 'SKIP  %-62s (no %s yet)\n' "pin: .github/workflows/pr-body-check.yml" ".github/workflows/pr-body-check.yml"
fi

if [ "$fails" -ne 0 ]; then
  echo "pr-body-check self-test: FAILED"
  exit 1
fi
echo "pr-body-check self-test: all cases passed"
