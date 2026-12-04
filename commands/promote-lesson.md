---
description: Promote one lesson line from this repo to dev-brain's shared LESSONS.md by opening a PR on the dev-brain repository, after a shape check and a duplicate check; adds a draft check when the lesson is mechanically checkable. `--sweep` lists the lessons not yet in dev-brain.
argument-hint: "<the lesson line> | <path:line> | --from-pr <n> <path:line> | --sweep"
allowed-tools: Bash, Read, Grep, Write
---

Promote a lesson to the shared knowledge base. You judge nothing about the lesson's merit: the
dev-brain PR review does. The consumer keeps its own line until the dev-brain PR merges and
this repo's pin is bumped.

Project configuration: the dev-brain repository is the marketplace this repo declares in
`.claude/settings.json` (`extraKnownMarketplaces`, the `dev-brain` entry's `repo` or `url`);
the lessons file in dev-brain is `skills/lessons/LESSONS.md`; this repo's template-grade lessons
file is `plan_sync/LESSONS.md` (`/dev-brain:save` Step 4d). The mechanical decisions are made by
`python3 ${CLAUDE_PLUGIN_ROOT}/scripts/lessons_check.py` (its docstring is the contract); never
redo one of them by eye.

## Forms

- `<the lesson line>` or `<path:line>`: one lesson, by hand. Ask when something is unclear.
- `--from-pr <n> <path:line>`: the automatic form, run by `/dev-brain:save` Step 11a after PR
  `<n>` merged. Read the line from that PR's merge commit (`git show <merge sha>:<path>`), not
  from the working tree. Ask nothing; every stop prints exactly one result line (step 9) and
  returns, and nothing here can fail the caller.
- `--sweep`: list this repo's lessons that are neither in dev-brain nor in an open lesson PR
  (the weekly `Lessons Sweep` workflow runs the same check). Promotes nothing: go to "Sweep".

Every run keeps three rules: one lesson per run; never paraphrase the line (it is copied
verbatim, its date and provenance included); and work only in a throwaway clone, never in
another checkout of dev-brain.

## Steps

1. **Read the lesson.** `$ARGUMENTS` is the lesson text or a `path:line` reference into this repo
   (`CLAUDE.md`, `plan_sync/LESSONS.md`, a `.claude/rules/*.md` file or a bug doc's `## Lesson`
   section). With a reference, read that line (and its bullet continuation lines) verbatim; from a
   table row take the Lesson cell. With nothing, ask the user for the line (the automatic form
   never gets here). Write the line with the Write tool to `$S/lesson.txt`, where
   `S=$(mktemp -d "${TMPDIR:-/tmp}/promote-lesson.XXXXXX")`: the lesson travels in files from
   here on, because the guard hooks read a command's text and a lesson that mentions a command
   (`.env`, `gh pr merge`) can trip them.
2. **Shape: refuse what is not template-grade by shape, not by merit.**
   ```bash
   python3 ${CLAUDE_PLUGIN_ROOT}/scripts/lessons_check.py shape --text-file "$S/lesson.txt"
   ```
   Exit 1 is a refusal: stop and print its `REFUSED <class>` lines (a hostname, private URL or
   IP address, an account or org id, a connection string, an email address, a secret-looking
   token; the script never echoes a secret in full, and neither do you). Exit 2 is a stop too.
   Then read the line yourself for what a pattern cannot see: user or learner data, a private
   resource named without a URL; refuse the same way. A project file path is fine (it becomes
   provenance).
3. **Find the source and the target.**
   - Source repo: `gh repo view --json nameWithOwner --jq .nameWithOwner` in this checkout.
   - Date: today, `YYYY-MM-DD`.
   - dev-brain repo: read `.claude/settings.json`; the `extraKnownMarketplaces` entry whose
     plugin is `dev-brain` gives `source.repo` (`owner/name`) or `source.url`. Without it, ask
     (the automatic form stops: "no dev-brain marketplace entry").
4. **Throwaway clone, inside this checkout's top level.** A session in this repo never writes
   into another repo's working copy, so the clone is new and is deleted in step 10. It lives
   under this checkout's top level because step 8 must run `gh pr create` with the Bash call's
   working directory inside the clone: the guard hook judges that directory (a `cd` inside the
   command does not move it, and `--repo` does not lift this repo's rule that only the
   integration branch opens a PR into `main`), and Claude Code keeps a `cd` only inside the
   session's working directories. The clone has no `.claude/guard.conf`, so the hook judges it
   as a repository with no integration branch (pinned in the plugin's `hooks/tests/test-pre-bash.sh`,
   "lesson clone"). The exclude line keeps it out of `git status` and `git add -A` here.
   ```bash
   TOP=$(git rev-parse --show-toplevel)
   EX=$(git rev-parse --path-format=absolute --git-path info/exclude)
   grep -qxF '/.dev-brain-promote.*/' "$EX" 2>/dev/null || printf '%s\n' '/.dev-brain-promote.*/' >> "$EX"
   D=$(mktemp -d "$TOP/.dev-brain-promote.XXXXXX")
   gh repo clone <owner>/<repo> "$D" -- --depth 1 --branch main
   ```
   (`gh repo clone` uses the operator's existing login; no token is written anywhere.) A failed
   clone stops the run ("could not clone dev-brain").
5. **Duplicate check, before anything is appended.** Against the clone's current `main` and the
   open lesson PRs:
   ```bash
   gh pr list --repo <owner>/<repo> --state open --search 'docs(lessons) in:title' --limit 100 \
     --json number,title,body > "$S/prs.json"; echo "rc=$?"
   python3 ${CLAUDE_PLUGIN_ROOT}/scripts/lessons_check.py dedupe --lessons "$D/skills/lessons/LESSONS.md" \
     --open-prs-json "$S/prs.json" --text-file "$S/lesson.txt"; echo "rc=$?"
   ```
   A non-zero `gh pr list` stops the run ("could not list the open lesson PRs"): `gh` prints an
   HTTP error's JSON body on stdout, and the script refuses a body that is not a PR list (exit 2),
   so an error never reads as "no open PR". Then, by the dedupe exit code:
   - `1` duplicate: stop. Print `already in dev-brain as <id>` with the first `nearest` id (a row
     id, or `PR #<n>` for an open lesson PR); open nothing.
   - `3` near: read the `nearest` rows. Append only when the line adds a rule none of them
     states, and name that rule in the PR body (`## Lesson`, "Adds to <id>: ..."). Otherwise
     stop as a duplicate of the nearest row: `already in dev-brain as <id> (near)`. The automatic
     form decides the same way, without asking.
   - `0` new: go on. `2`: stop with the script's message.
6. **Append the row.** Pick the section by the lesson's subject (`P` process, `C` CI and release,
   `D` data and schema, `O` observability, `S` security, `F` frontend, `B` backend, `L` LLM
   pipelines; the `lessons` skill), and the preventing rule: the pin or gate the line names,
   else `doctrine`. Write that rule to `$S/prevents.txt`, then:
   ```bash
   git -C "$D" switch -c "lesson/<source repo name>-<date>-<slug>"
   python3 ${CLAUDE_PLUGIN_ROOT}/scripts/lessons_check.py append --lessons "$D/skills/lessons/LESSONS.md" \
     --prefix <P|C|D|O|S|F|B|L> --lesson-file "$S/lesson.txt" \
     --origin "<source repo>, <date>, <path:line if given>[, PR #<n>]" --prevents-file "$S/prevents.txt"
   ```
   It appends one row after the section's last row with the next id never used in the file
   (prints it) and changes no other line. `<slug>` is three to five lowercase words of the lesson,
   `[a-z0-9-]` only.
7. **Draft check (only when the lesson is mechanically checkable).** A lesson is checkable when
   all three hold: (a) breaking it leaves a mark in a file's text (a line pattern, a missing flag,
   an order of lines), not in a decision, a conversation or a console; (b) a grep, a lint rule or
   a short script over a bounded set of files (workflows, shell scripts, a config) finds that mark
   without running the app; (c) its false positives can be named and are rare or can be silenced
   with a comment. Checkable, for example: "never pipe into `grep -q` under `set -o pipefail`"
   (shell files that set pipefail and contain `| grep -q`), "pass `--no-renames` to a
   `git diff --name-only` that gates a job", "never expand `${{ github.event.* }}` inside a
   `run:` script". Doctrine only, for example: "critique the user's UX suggestion before agreeing"
   (P8), "a research question gets an answer in chat" (P9), "verify infrastructure in the live
   system before asserting it is missing" (P15). When checkable, write ONE file with the Write
   tool, `$D/checks/drafts/<slug>.sh` (or `.py`), that starts with this header and then the check:
   ```
   # DRAFT CHECK for LESSONS <id>: unreviewed, unwired, never run by CI or hooks.
   # Flags: <what it reports, one line>
   # Known false positives: <cases, or "none known">
   # Would be wired: <where; a shell-text pattern becomes a rule in template/.github/scripts/lint-shell.sh>
   # Usage: bash checks/drafts/<slug>.sh <file>...   (exit 0 clean, 1 findings, 2 usage)
   ```
   The lesson PR never wires it into CI, a hook or the template; `checks/drafts/README.md` says
   why, and promotion to a real check is a separate PR with tests seen red. Not checkable: no file.
8. **Commit, push, open the PR.** Write the commit message to `$S/commit.txt` and the PR body to
   `$S/body.md` with the Write tool:
   ```
   docs(lessons): promote <id> from <source repo>

   <the lesson line>

   Source: <source repo> <path:line or "CLAUDE.md">, <date>[, PR #<n>]. Promoted by /dev-brain:promote-lesson.
   ```
   ```
   ## Lesson
   <the lesson line>[ (Adds to <near id>: <the rule the near rows lack>)]

   ## Source
   <source repo>, <path:line or CLAUDE.md>, <date>[, merged PR #<n>].

   ## Draft check
   <checks/drafts/<slug>.sh: flags ...; a draft only, NOT wired into any CI or hook by this PR; the reviewer decides whether it becomes a check (a separate PR with tests seen red)>
   <or: None: doctrine only (<why no file pattern catches it>)>

   ## Docs updated
   skills/lessons/LESSONS.md

   ## Lessons recorded
   None: this PR is the lesson.
   ```
   Then, from this checkout (the hooks allow a `lesson/...` push with `git -C`, from any branch here):
   ```bash
   git -C "$D" add skills/lessons/LESSONS.md        # plus checks/drafts/<slug>.sh when step 7 wrote one
   git -C "$D" commit -q -F "$S/commit.txt"
   git -C "$D" push -u origin HEAD
   ```
   and open the PR with the working directory inside the clone, as three separate Bash calls
   (step 4 says why): `cd "$D"`; then
   `gh pr create --base main --title "docs(lessons): promote <id> from <source repo name>" --body-file "$S/body.md"`;
   then `cd "$TOP"`. The title carries no lesson text (step 1). If the PR call is denied or fails,
   the pushed branch stays: report the compare link
   `https://github.com/<owner>/<repo>/compare/main...<branch>?expand=1` so a person can open it.
9. **Report.** One result line, the form `/dev-brain:save` Step 11a records:
   `PROMOTE-LESSON: opened <PR url> (<id>)`, `PROMOTE-LESSON: already in dev-brain as <id>`, or
   `PROMOTE-LESSON: not promoted: <reason>`. By hand, also tell the user: the consumer keeps its
   own line until this PR merges and the dev-brain pin in `.claude/settings.json` is bumped (a PR
   in this repo, like any dependency bump); record the PR link in the story or bug doc's Progress
   where the lesson came from. Merging the dev-brain PR is the user's.
10. **Clean up, on every path after step 1.** `cd "$TOP"` first if the shell is inside the clone,
    then `python3 -c "import shutil, sys; [shutil.rmtree(p, ignore_errors=True) for p in sys.argv[1:]]" "$D" "$S"`
    (never `rm`).

## Sweep (`--sweep`)

Reads; writes nothing in either repository.
```bash
S=$(mktemp -d "${TMPDIR:-/tmp}/promote-lesson.XXXXXX")
gh api "repos/<owner>/<repo>/contents/skills/lessons/LESSONS.md?ref=main" -H 'Accept: application/vnd.github.raw' > "$S/LESSONS.md"; echo "rc=$?"
gh pr list --repo <owner>/<repo> --state open --search 'docs(lessons) in:title' --limit 100 --json number,title,body > "$S/prs.json"; echo "rc=$?"
python3 ${CLAUDE_PLUGIN_ROOT}/scripts/lessons_check.py sweep --project-lessons plan_sync/LESSONS.md \
  --lessons "$S/LESSONS.md" --open-prs-json "$S/prs.json"; echo "rc=$?"
```
A non-zero `gh` call means the sweep could not run: say so, never "nothing missed". Print the
report (exit 0 nothing missed, 1 some missed, 2 error). Each missed line comes with its
`/dev-brain:promote-lesson <path:line>` command: run one per lesson, when the user picks it. A
project-only line is kept out of every sweep by `<!-- dev-brain:skip project-only -->` on it, in a
PR here. Clean up `$S` as in step 10.
