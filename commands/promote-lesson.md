---
description: Promote one lesson line from this repo's CLAUDE.md or LESSONS.md to dev-brain's shared LESSONS.md by opening a PR on the dev-brain repository. Judges nothing; appends with the source repo and date.
argument-hint: "<the lesson line, or a file:line reference>"
allowed-tools: Bash, Read, Grep
---

Promote a lesson to the shared knowledge base. You judge nothing about the lesson's merit: the
dev-brain PR review does. The consumer keeps its own line until the dev-brain PR merges and
this repo's pin is bumped.

Project configuration: the dev-brain repository is the marketplace this repo declares in
`.claude/settings.json` (`extraKnownMarketplaces`, the `dev-brain` entry's `repo` or `url`);
the lessons file in dev-brain is `skills/lessons/LESSONS.md`.

## Steps

1. **Read the lesson.** `$ARGUMENTS` is either the lesson text or a `path:line` reference into
   this repo (`CLAUDE.md`, `plan_sync/LESSONS.md`, a `.claude/rules/*.md` file or a bug doc's
   `## Lesson` section). With a reference, read that line (and its bullet continuation lines)
   verbatim. With nothing, ask the user for the line. Never paraphrase it; never promote more
   than one lesson per run.
2. **Refuse anything that is not template-grade by shape, not by merit:** a line that names a
   hostname, URL of a private resource, account or org id, connection string, email address,
   learner data or a secret is not promoted; tell the user which token stopped it. A line that
   names a project file path is fine (it becomes provenance).
3. **Find the source and the target.**
   - Source repo: `gh repo view --json nameWithOwner --jq .nameWithOwner` in this checkout.
   - Date: today, `YYYY-MM-DD`.
   - dev-brain repo: read `.claude/settings.json`; the `extraKnownMarketplaces` entry whose
     plugin is `dev-brain` gives `source.repo` (`owner/name`) or `source.url`. Without it, ask.
4. **Work in a throwaway clone, never in another checkout.** A session in this repo never
   writes into another repo's working copy, so:
   ```bash
   D=$(mktemp -d "${TMPDIR:-/tmp}/promote-lesson.XXXXXX")
   gh repo clone <owner>/dev-brain "$D" -- --depth 1 --branch main
   git -C "$D" switch -c "lesson/<source repo name>-<date>-<slug>"
   ```
   (`gh repo clone` uses the operator's existing login; no token is written anywhere.)
5. **Append the row.** In `$D/skills/lessons/LESSONS.md`, under the section
   `## Promoted lessons` (create it at the end of the file if absent, with the table header
   `| # | Lesson | Origin | What prevents it now |`), add one row:
   `| L<next number> | <the lesson line> | <source repo>, <date>, <path:line if given> | <the pin or gate named in the line, else "doctrine"> |`.
   The number is one more than the highest `L<n>` in that section (`L1` when it is new).
   Append only; change no other line.
6. **Commit, push, open the PR** from inside `$D` (the guard hooks allow a feature-branch push
   and a `gh pr create` with an explicit `--base`):
   ```bash
   git -C "$D" add skills/lessons/LESSONS.md
   git -C "$D" commit -F - <<'EOF'
   docs(lessons): promote a lesson from <source repo>

   <the lesson line>

   Source: <source repo> <path:line or "CLAUDE.md">, <date>. Promoted by /dev-brain:promote-lesson.
   EOF
   git -C "$D" push -u origin HEAD
   cd "$D" && gh pr create --base main --title "docs(lessons): <first 60 characters of the lesson>" --body-file - <<'EOF'
   ## Lesson
   <the lesson line>

   ## Source
   <source repo>, <path:line or CLAUDE.md>, <date>.

   ## Docs updated
   skills/lessons/LESSONS.md

   ## Lessons recorded
   None: this PR is the lesson.
   EOF
   ```
7. **Report.** Print the PR URL, and tell the user: the consumer keeps its own line until this PR
   merges and the dev-brain pin in `.claude/settings.json` is bumped (a PR in this repo, like any
   dependency bump); record the PR link in the story or bug doc's Progress where the lesson came
   from.
8. Clean up: `python3 -c "import shutil; shutil.rmtree('$D')"` (never `rm`).
