# Changelog

Consumers pin a release: the full SHA of the commit a `v<version>` tag points at (from v0.1.5 a
consumer's CI checks this). Each entry names the merge commit it was tagged on, added in the
following release.

## Unreleased

- **dev-brain merges a lesson PR itself (ADR 0009).** `.github/workflows/lesson-gate.yml` has a
  second job, "Lesson auto-merge", that runs after the "Lesson gate" job and merges the PR into
  `staging` with a merge commit of exactly the judged head SHA, using the built-in token
  (`contents: write`, in that job only; it checks out nothing and runs no file of any branch).
  It acts only on the gate's LESSON-ONLY verdict (never a sync or a retract), only for a PR from
  a `lesson/...` branch of this repository (never a fork) opened by someone with write access,
  re-read live (open, not a draft, same base, branch, head and title, read again right before
  the merge), and only while `staging` and `main` are still the commits the gate read; one
  merge at a time. The gate job keeps its read-only token and its steps; one step is appended
  that turns the judge's first line into fixed-word outputs, and fails red (never a silent
  skip) if the gate scanned rows but that line is not recognised (`test_lesson_gate.py` runs
  it over the judge's real output). A red auto-merge job turns the workflow run red (a
  failed-run email) while the required check "Lesson gate" stays green; CONTRIBUTING.md,
  "Sending a lesson from an app", says what a red, cancelled or skipped job means.
- `/dev-brain:promote-lesson` states the branch pattern the job merges and checks the branch
  against it before anything is published; `lessons_check.py origin` stops on a repository
  name with no letter or digit when no nickname is set (it gives no branch slug).
  `/dev-brain:promote-lesson` no longer prints a merge line; the agent still never merges and
  never turns auto-merge on. `test-literals.sh` sections 11 and 11e pin the new job (the file's
  sha256, both run blocks' own sha256, semantic pins with broken-copy cases), 11b allows no
  other workflow to merge or use `workflow_run`, and `scripts/ci/tests/test-lesson-auto-merge.sh`
  runs both run blocks against a stub `gh`, one case per condition.
- **Takes effect when this is merged into `main`.** `pull_request_target` runs the workflow file
  of the default branch (`main`), not of the PR's base branch (GitHub, since 2025-12-08); a sync
  of `main` into `staging` is not needed for it. A lesson PR already open then gets no new
  event: edit its title, or close and reopen it, to run the gate and the job.
- **Releasing a lesson batch:** a lesson merged by the job moves `staging` with the built-in
  token, which starts no ordinary run on an open release PR: approve the waiting runs on the
  release PR, or close and reopen it (CONTRIBUTING.md, "Releasing a lesson batch", step 5).
  Retract and sync PRs are merged by the maintainer as before.

### Upgrading

- The synced weekly sweep's issue text (`lessons-sweep.sh`) now says dev-brain merges the
  lesson PR itself; it arrives with the next pin bump's sync, nothing to hand-edit.
- Nothing else to do in an app. An app on v0.1.10 still prints the
  `! gh pr merge ... --auto ...` line after opening a lesson PR, and the next release drops it.
  Do not type it: after the job merged it does nothing, but on a PR whose "Lesson auto-merge"
  job is red because `staging` moved, the gate's check is still green from the stale verdict
  and gh would merge it at once. Turning dev-brain's "Allow auto-merge" setting off does not
  prevent that: gh merges a PR that is already mergeable directly, even with `--auto` (gh's `pr merge`: auto-merge is used only when the PR is not immediately mergeable).
- README: the page now opens with a diagram of the whole loop (release, pin, guarded work,
  lesson, `staging`, batch review, release), a short summary, the tech stack it fits, what the lessons file can take in and a table of
  where to read next. The reference sections below it are unchanged.
- README, "Which tech stack it fits": the hosting and database provider are the app's
  choice (vendor names in the rules and lessons are examples); the synced CI workflows are
  written for `pnpm`, `uv`, `ruff`, `mypy`, Dependabot and Semgrep; `preview-smoke.yml` only
  acts on a Vercel preview; the doc generators are optional.
- README, "How an app releases: patch, minor and major": the release flow every app gets,
  with a diagram, the three version levels and the rule for a bug in production (roll back,
  then a patch release through `staging`).
- README, "Which tech stack it fits": a "Security scanning" row listing the built-in checks,
  and a note that an outside scanner or in-app firewall is the app's own choice, connected in
  that service's console.
- README, "Database design and schema changes": the order of work for a table change, with a
  diagram, what an app gets (the `DATABASE.md` starter, the generator, the schema rules, the
  checking agent, the guards) and where it fits.

## v0.1.10

2026-12-10. The staging lesson loop: lesson PRs from the apps land on dev-brain's `staging`
after the Lesson gate, and the maintainer reviews them in batches before they reach `main`; a
session-start line in the apps for lessons not in the loaded release; the weekly sweep compares
with `staging`. **An existing consumer reads "Upgrading from v0.1.9" below before it bumps its
pin: lesson PRs change target, and a `GUARD_PROJECT_NICKNAME` that names the repository now
stops `/dev-brain:promote-lesson`.**

Lesson loop, on dev-brain (nothing to do in an app):

- **Lesson batch notice.** `.github/workflows/lesson-batch-notice.yml` runs once a day (and by
  hand, from `main` only) and asks `scripts/lesson_notice.py` what `staging` holds of its own
  since it forked from `main`. That is the new lesson rows, and how long the oldest has waited,
  counted from the date GitHub merged it into staging (a date the contributor wrote is never
  read). It also asks whether staging changes the lessons file in any other way. At 15 new rows,
  when the oldest is 14 days old, or on any other change, it opens one issue "Lesson batch
  ready for review" holding the batch summary of `scripts/lesson_batch.py`, or updates the open
  one. It closes the issue when staging holds nothing of its own ("Batch released.") or when
  the batch is no longer due. It does not reopen an issue a person closed by hand until a new
  lesson lands. It writes only to this repository's issues with the built-in token and reads
  staging as git objects only. `test-literals.sh` section 12 pins the workflow (its run blocks
  by sha256), and `test-notice-notify.sh` runs its Notify
  step against a stub `gh`. Sync `main` into `staging` by pull request only: a local merge with
  `main` as the first parent resets the waiting dates. GitHub turns a scheduled workflow off
  after 60 days without repository activity.
- **Lesson gate (first step of the staging lesson loop).**
  `.github/workflows/lesson-gate.yml` judges PRs into `staging` with `scripts/lesson_gate.py`
  (rules in its docstring), from git objects bound to the PR's head SHA: a PR whose head is on
  `main` (a sync) passes; otherwise the PR must be exactly one commit on the staging tip that
  either appends rows to `skills/lessons/LESSONS.md` (the next ids, ASCII plus an allow-list,
  a length cap, a clean shape check, a clean gitleaks scan of the rows and the commit message,
  no duplicate) or removes candidate rows that never reached `main`. It runs on
  `pull_request_target` from `main`'s code, checks out no PR code, and has a read-only token;
  `test-literals.sh` section 11 pins the workflow by its sha256. The workflow's header states
  what it does not protect against. From this release `/dev-brain:promote-lesson` opens lesson
  PRs into `staging`; apps on an older pin still open them into `main`.
- **Lesson gate: the round-2 review gaps closed.** A lesson PR must keep every row of `main`'s
  `LESSONS.md` in the head byte for byte (rule RELEASED), and the next id counts `main`'s ids
  too, so a released id is never reused. A retraction removes whole candidate rows only, never
  a line that is on `main`; it is not bound by RELEASED, so a candidate whose id `main` took
  for another row can still be retracted. The tree check lists tree entries
  (`git diff-tree -t`), so an added empty tree is refused like any other path, and a refusal
  names the offending path, not its parent trees. A new row may not hide text (rule R10):
  outside code spans no backslash except `\|`, no HTML or autolink, nothing that may be a
  character reference, no Markdown link, image or footnote, and no `$` (GitHub math); no
  backtick or backslash in a URL token (GitHub's autolink would swallow it); and its
  unescaped `|` count must match its table, since GitHub splits a row on a `|` inside
  backticks too. The head commit may carry only the tree, parent, author, committer and
  gpgsig headers. An empty commit message or PR title is refused, and the gate scans the
  message and the PR title itself (the title reaches it through `env:` and
  `--pr-title-file`); the one email address allowed is `noreply@anthropic.com` on a whole
  `Co-Authored-By:` trailer line. The secret scan reads each inserted row, the title and the
  message as separate files (`--scan-dir`), so no pattern runs from one text into the next,
  and the gate's own verdict covers those exact texts. A refusal names every rule that
  refused. The workflow has no `concurrency` group any more (a PR's own workflow could join
  it and cancel the gate). `test-literals.sh` section 11b fails if any other workflow on
  `main` or in the template mentions "lesson gate": a mistake guard on `main`'s own
  workflows only; a job name built from an expression, or a workflow on a PR branch, is not
  caught by it. In the live experiment (2026-12-09) a PR's own same-named passing job left
  the PR blocked while the real gate's run failed or was cancelled.
- **The lesson batch check and the batch summary.** `scripts/lesson_batch.py` judges the whole
  change to `skills/lessons/LESSONS.md` between `main` and a PR into it (rules in its
  docstring), so rows that landed on `staging` one PR at a time, each against the staging tip
  of its moment, are judged together before a release. `--check` passes a change that only
  inserts rows: every released row stays byte for byte and in order, no prose line changes,
  each new row passes the gate's per-row rules, no two rows share an id, new ids rise above
  `main`'s (a gap left by a retracted candidate passes with a note), no new row duplicates a
  released row or another new row, the shape check is clean, and a batch holds at most 100
  rows. A change that leaves the file alone passes ("no lesson rows in this change").
  `--summary` writes the review body, naming the base and head commits and the PR first:
  totals by section; the rows that need your eyes with their reasons (under a security
  heading at any level; a "what prevents it now" cell that starts with `doctrine`; any cell
  that says run, execute, skip, disable, allow, approve, ignore, bypass, delete, remove, drop,
  force, override, suppress, silence or always, in any inflection, or turns or switches
  something off, or uses `--no-verify`, `--force`, `-f`, `sudo`, "as root" or curl or wget
  piped to a shell; a near match to another row; an origin with no released row yet, the
  origin being free text nobody verifies); the rows with no automatic flag, collapsed; counts
  per origin; and every row in full beside its nearest released row. On the live file these
  rules flag 116 of 201 rows (58%); over-flagging only moves a row to the top list. Row text
  is shown only in code spans and blocks it cannot close.
- **The batch check in CI.** `ci.yml`'s "Python tools" job runs the check and the summary on
  every PR into `main` (now also on `edited`, which a base-branch change fires), scans the new
  texts with the pinned gitleaks, fails on a summary over 900 KiB (GitHub drops it silently),
  and writes the summary to the job summary; a refusal fails the job. The check runs the PR's
  own copy of the script, so the human review stays the control. `test-literals.sh` 11c pins
  the two steps by sha256.
- **A deliberate maintainer edit.** An edit of released rows or of the file's prose (a
  superseded rule rewritten in place, a preamble change) passes only with
  `--maintainer-edit`. CI gives it when the PR carries the label `lessons-maintainer-edit`,
  read live from the API, AND the label's newest `labeled` event is later than the run's own
  `created_at` (fixed across re-runs): the maintainer adds the label after reading the change
  and re-runs the job, and a later push starts a new run that refuses the label until it is
  added again. Only that step holds the token (`pull-requests: read`); the PR's own Python
  runs without it. Every changed, removed, moved or added line is listed old and new
  (trailing whitespace shown), in the check's output and at the top of the summary with its
  risk flags. Every other rule still holds: released rows stay in lessons tables of their own
  prefix and in their base order (an id moved or reused is refused), a rewritten row passes
  the row, hidden-text, shape and duplicate rules, new prose passes the character and
  hidden-text rules, new rows (also in a new section, ignoring fenced code) are judged
  against the edited file, a released row removed for good must have its id added to
  `lessons_check.RESERVED_IDS` in the same PR, and an edit of more than 500 lines or with a
  line over 1,500 characters is refused. Without the label, a refusal under RELEASED or
  PROSE says how to get it.

In the apps (the plugin and the synced files a pin bump brings):

- **`/dev-brain:promote-lesson` sends lessons to `staging`, several in one PR.** The command
  clones dev-brain's `staging`, checks duplicates against it, and opens the lesson PR into
  `staging` (the sweep reads `staging` too). A run carries 1 to 10 lessons (the gate's limit)
  and opens ONE PR with ONE commit that appends all of them, after ONE publish confirmation
  that shows everything that leaves for every lesson; a lesson refused by the scan or found to
  be a duplicate is dropped with its own result line and the rest go on. New form `--all`:
  every lesson of `plan_sync/LESSONS.md` not yet in dev-brain, listed for the user to trim,
  then one confirmation. `--from-pr <n>` takes several `path:line` references, so
  `/dev-brain:save` Step 11a sends all the lines a merged PR added (at most 10, was 3) in one
  lesson PR with one question. Every lesson is checked against the Lesson gate's own text rules
  (`scan --gate-row`, calling `lesson_gate.py`'s functions) before anything is asked, so a line
  with an em dash, an arrow, a `$` or a backslash outside a code span, a tag or link syntax is
  dropped alone with the rule's name, never after the user's yes; the sweep marks such a line
  "not promotable as written: gate <rule>". Dropped lessons move out of the run's files, so
  they never stop the others. Every row cell is checked before anything is appended, the
  staged rows are compared with the lesson lines after `append`'s escaping (`same-text`), and
  the final scan writes a sha256 manifest that the commit, push, PR and draft-copy calls each
  verify first (the yes binds to those bytes; the committed diff must equal the staged diff the
  scan read). After the commit and before the push, the command runs the plugin's own
  `scripts/lesson_gate.py` on the clone (advisory: dev-brain's copy on `main` is the judge); a
  refusal stops before anything is pushed. The commit message and PR title take the forms the
  gate accepts for one and for several rows. A branch name already on dev-brain is never
  reused or force-pushed (a numeric suffix is taken). **The agent never merges and never
  enables auto-merge**: after the PR opens it prints the PR URL, says the PR merges into
  `staging` once dev-brain's checks pass if auto-merge is on for it, and prints the one line the
  user may type to turn it on (`! gh pr merge <n> --repo <owner>/<repo> --auto --merge
  --match-head-commit <sha>`); the user skips it only when the PR page already shows auto-merge
  on (no release turns it on by itself yet). A draft
  check no longer rides in the lesson PR (the gate refuses it): it goes in a separate PR into
  `main` for the maintainer's review, never auto-merged, shown and scanned in the same
  confirmation. No `python3 -c` is chained with a plugin script any more (the guard hook
  denies it; `/dev-brain:save` Step 11a's cleanup was one): `lessons_check.py` gained
  `added-lines --expect/--write-rows`, `same-text`, `manifest` and `cleanup`. A referenced
  lesson is written by `lesson-text` (a bullet's continuation lines joined by one space, the
  sweep's reading; the one exception to "verbatim", shown in the confirmation). The nickname's
  `--forbid` options run in the per-lesson scans, so such a lesson is dropped alone early.
  `added-lines --write-rows` runs the gate's row rules on each whole row (the 1,500-character
  cap counts every cell) before the question, and a refusal by the local gate after the yes
  names the rows to leave out. `manifest --verify --same-dir` refuses a file the user did not
  confirm (one added to the drafts after the scan), `manifest --write` refuses a symlink, the
  push proves the branch is the one shown, and `cleanup` removes only mktemp names that hold
  the command's marker (`kept/` or `.git/`), never through a symlink, and lists what `--stale`
  removed. The lessons reach apps only when the maintainer releases `staging` into `main` after
  a batch review.
- **`lessons_check.py`.** `origin` exits 2 when `GUARD_PROJECT_NICKNAME`, normalised as the
  branch slug is, equals or contains the repository's bare name, or equals `owner/name` (it hid
  nothing; before, only the final `--forbid` scan caught it). An open lesson PR holds a lesson
  when its `## Lesson` section, or one line of it, matches: CRLF bodies are read, an `(Adds to
  <id>: ...)` note is not scored, one line needs at least four shared tokens, and only the
  first ten lines count. `dedupe --project-short` says when the holding PR is this project's
  own. `dedupe` also reads the lesson as the gate's rule R8 does a second time (text in
  parentheses or links included). The Lesson gate's rule R9 uses the same `pr_holding`. The
  sweep report names `--all`.
- **Self-tests.** `hooks/tests/test-command-blocks.sh` runs every fenced bash command of
  `/dev-brain:promote-lesson` and of `/dev-brain:save` Step 11a, placeholders filled, through
  the guard hook and expects each to be allowed. `test-pre-bash.sh` pins that a throwaway
  clone gets no auto-merge exception. `test-literals.sh` section 13 pins the staging target,
  the order commit, local gate, push, PR, the manifest check before each publishing call,
  and that no fenced command anywhere enables auto-merge.
- **A session-start line for lessons not in dev-brain.** In a consumer app, the SessionStart
  hook prints one line when the app's `plan_sync/LESSONS.md` holds lessons that the loaded
  plugin's `skills/lessons/LESSONS.md` does not, for example `3 lessons here are not in the
  loaded dev-brain release 0.1.10 (some may already be sent): /dev-brain:promote-lesson --sweep
  shows which still need sending.` (`1 lesson here is not in ... (it may already be sent):
  ... shows whether it still needs sending.` for one). It is offline: it cannot see `staging`
  or open lesson PRs, so a lesson already sent but not yet released still counts, and so does
  one `--sweep` marks "not promotable as written"; the line says so and points at `--sweep`,
  which reads `staging` and the open PRs. It reads `plan_sync/LESSONS.md` only (the file
  `/dev-brain:promote-lesson` reads), and only when it is a regular file of at most 1 MiB, not
  a symlink and not under a symlinked `plan_sync/`; anything else is skipped before python
  runs. The "is this dev-brain itself" check reads the app's `.claude-plugin/plugin.json` only
  as a regular file of at most 64 KiB, not a symlink; anything else there keeps the hook
  silent. The count comes from the sweep's own logic, through the
  new `lessons_check.py sweep --count` (one integer on stdout, nothing else; no report, no
  per-line marks). Only that integer, and the plugin version when it is `x.y.z`, reach the
  output: no lesson text. The hook says nothing at 0, without a lessons file, and in dev-brain
  itself, and when anything fails (no `python3`, a crash, odd output, a missing plugin file, or
  more than 5 seconds, after which the count is killed) its output is exactly what it is without
  the line. Self-test: `hooks/tests/test-session-lessons.sh`. The sweep's duplicate check now
  reads each dev-brain row's words once per run instead of once per project line (a 183-line
  file: about 1 s to 0.2 s).
- **The weekly Lessons Sweep compares with dev-brain's `staging`.** `lessons-sweep.sh`
  compares with `staging` (was `main`). The branch is `LESSONS_SWEEP_BRANCH`, a name of its own
  for the self-test only; the script no longer reads `DEV_BRAIN_BRANCH`, which is
  `plan-lint-ci.sh`'s branch for the pin's provenance check, so neither setting can move the
  other. The fetch step still fetches `main` for the pin's provenance
  check; the script fetches `staging` afresh on every run into a throwaway repository of its
  own (no token, two tries) and never writes into the fetched plugin clone. When `staging`
  cannot be fetched, the sweep compares with `main` and says so in a `::warning::`, at the top
  of the run summary and in the issue; a lesson already on `staging` may then be listed as
  missed, and a clean result is not trusted: the issue is left as it is, with a warning saying
  why. A `staging` that fetches but has no `skills/lessons/LESSONS.md` is "could not run", as is
  having neither branch. A run that finds missed lessons now prints one `::warning::` with the
  count (no lesson text) and stays green. When the checker fails, "could not run" gives its
  exit code and, when it names one, the file (dev-brain's `LESSONS.md` or the configured app
  file) and line number; it no longer copies the checker's message, which can quote table
  header cells, into the log, the summary or the issue comment.

Docs:

- **The lesson loop written down.** `docs/adr/0007-lessons-land-on-staging-and-release-in-reviewed-batches.md`
  replaces ADR 0004 (now "Superseded by 0007", its body unchanged): the author's one yes stays,
  lessons land on public `staging` after automatic checks with no maintainer action, and the
  maintainer reviews a batch before anything reaches `main`. `docs/adr/0008-lesson-gate-and-batch-check.md`
  records the gate, batch check and notice design, the repository settings it relies on, what
  is contained rather than prevented, and the alternatives rejected. `CONTRIBUTING.md` gains
  "Sending a lesson from an app" and "Releasing a lesson batch" (the section the notice issue
  points at: the issue, an irregular comparison, the sync, the release PR, noting the `staging`
  commit the summary was read for and merging only that commit, dropping a row, the sync back,
  a red run) and "Editing released rows or prose" (the `lessons-maintainer-edit` label, in a
  normal PR into `main` only, and its timing). `README.md` describes lesson PRs into `staging`,
  the session-start line, the sweep's comparison with `staging`, the six required checks on
  `main` and the protection of `staging`. `lesson_notice.py`'s docstring says a line `main` gained since the
  fork can be any line, and three new tests pin that removing a line that existed at the fork,
  beside one new row, is irregular, and one that a synced `staging` after `main` gained a blank
  line and a paragraph is not.

- **The batch review of this release** (`/code-review high`, a security review and a verifier
  over everything since the v0.1.7 record), fixed here:
  - **The user's yes binds every cell of a lesson row.** `same-text` compared only the lesson
    cell, so a row could leave with an origin or a "what prevents it now" cell other than the
    one the confirmation showed. `added-lines --write-rows` now writes every cell of each staged
    row (`row-<id>.txt`, `row-<id>.origin.txt`, `row-<id>.prevents.txt`, all in the manifest),
    refuses a row without exactly the 4 cells `append` writes, and `same-text --row LESSON
    ORIGIN PREVENTS ROW` compares all three with the files shown (`--pair` is gone).
    `/dev-brain:promote-lesson` step 9 and its pins follow. In the verifier's round:
    `--write-rows` reads every cell from the staged diff's own added line, and exits 2 with
    nothing written when the clone's file holds another line at that number (a working-tree
    edit after `git add` could otherwise put text the user never saw into the commit), and
    `same-text --rows-dir <S>/rows` fails unless every staged row is compared exactly once (one
    `--row` for two staged rows used to pass). When the final scan refuses `<S>/body.md` or
    `<S>/commit.txt` for a class no lesson file shows (an attribution line or link in the
    body), the command rewrites that file from its template and scans once more; only a second
    refusal stops the run.
  - **The final scan reads the commit message and the PR title as the Lesson gate does.** It
    refused the `Co-Authored-By: <name> <noreply@anthropic.com>` trailer the gate allows, which
    stopped the whole run at step 9. A `--gate-message` or `--gate-title` file is now shape- and
    gitleaks-scanned on the gate's own `scanned_text`; a test feeds the same messages to both and
    gets the same verdict. The gate does not read the PR body, so the body stays scanned as
    before and the command now says it is exactly the template, with no attribution line or link.
  - **`lesson-text` stops a bullet at an indented code fence**, as the sweep, `added-lines` and
    the session count read it (it joined the fenced lines into the lesson).
  - **The sweep and the session count read each line twice, as `dedupe` does** (the Lesson
    gate's rule R8 reading, text in parentheses included), so a line whose provenance note holds
    a released lesson is no longer offered and then dropped at step 5. Without `lesson_gate.py`
    beside the script it reads once.
  - `added-lines --write-rows` without `--file` is an error (it skipped the gate's row rules).
    The sweep issue's text and `/dev-brain:save` Step 11a say the lesson PR merges into `staging`
    once the Lesson gate passes, if auto-merge is on (not "the dev-brain owner's"). A repository
    named like a hostname (`app.io`) needs `GUARD_PROJECT_NICKNAME`: the scan refuses its
    `owner/name` origin as a hostname (said in `guard.conf.example` and the command).
- **Two stale comments.** `ci.yml`'s header no longer says zizmor is not yet a required
  check (it is one on `main`, with the other five jobs). The template's `lessons-sweep.yml`
  header says `/dev-brain:save` Step 11a misses lessons when a PR adds more than ten lines (the
  limit is 10 since this release, was 3). Comments only.

Known limits, planned for v0.1.11 (found by this release's batch review or earlier, recorded
not fixed):

- The plugin helpers' output paths (`lesson-text --out`, `manifest --write`, `sweep --json`)
  can name any path, the guard's own configuration file `.claude/guard.conf` included, and the
  Bash guard passes them.
- A bullet line with a `|` directly after a table row, with no blank line between, is a lesson
  for `lesson-text` and unparsed for the sweep (older than this release).
- The second reading roughly doubles `sweep --count`'s time, so a 1 MiB project lessons file of
  very short lines can make the session-start line go silent (the 5-second watchdog still holds:
  the session starts, the line is just missing).
- The lesson commit's author name and email are not shown in the publish confirmation or
  scanned (the gate does not judge them either).
- `dedupe` prints the nearest `staging` rows' text, which no maintainer has reviewed yet, into
  the agent session.
- `ci.yml`'s comment on the lesson batch label step says it "runs no code of the PR's tree",
  which claims more than the step guarantees.
- `classify` tests only the top-ranked row for "duplicate" (reported, not reproduced).
- The shell and Python readers of `LOCKED_RE` differ on an empty first assignment.
- `test-literals.sh` section 13 does not read `template/` or `README.md`.
- The Bash guard: the edit-mode fallback, case-insensitive markers, gaps in push refspec
  parsing, and subdirectories of approval directories.
- A test-only PR item (review classes) left open.
- `manifest --staged` compares names only, not contents (the `--same-dir` check before it
  compares the bytes).
- A hostile `python3` can leave a child process after the session-start count is killed.
- CRLF line endings in the session-start path are not handled.
- Dependabot PR #50 (template workflow actions) is not in this release.

Upgrading from v0.1.9, in the pin-bump PR:

1. From a dev-brain clone checked out at `v0.1.10`: `bash <clone>/scripts/update-plugin.sh
   --prepare` in the consumer checkout. It moves the pin and `DEV_BRAIN_VERSION` to 0.1.10,
   installs the new plugin version on this machine, and runs `sync-brain`, which rewrites
   `.github/scripts/lessons-sweep.sh`, its self-test `.github/scripts/tests/test-lessons-sweep.sh`
   and `.github/workflows/lessons-sweep.yml`, keeping your `sweep-schedule` and `sweep-files`
   keep blocks. No other synced file changes in this release, so the drift that
   `sync-brain --check` reports before the sync is these three files. The new sweep script
   compares with dev-brain's `staging` by itself (its default); nothing to hand-edit.
2. Do not set `DEV_BRAIN_BRANCH` anywhere in `lessons-sweep.yml`, a keep block included: it
   is `plan-lint-ci.sh fetch`'s branch for the pin's provenance check, which must stay on
   `main`. The sweep itself no longer reads that name (its own, `LESSONS_SWEEP_BRANCH`, is for
   the self-test only; leave it unset too). The synced self-test fails when the workflow sets
   `DEV_BRAIN_BRANCH`. `--prepare` does not run that
   self-test (CI's Guard self-tests job does, on the bump PR); to run it before you push:
   `DEV_BRAIN_ROOT=<plugin root> bash .github/scripts/tests/test-lessons-sweep.sh`.
3. If `.claude/guard.conf` sets `GUARD_PROJECT_NICKNAME`, check that it does not name the
   repository: `/dev-brain:promote-lesson` (and `/dev-brain:save` Step 11a) now stop when the
   nickname, normalised as a branch slug, equals or contains the repository's bare name, or
   equals `owner/name` (it would hide nothing). CI does not check this (`check-conf.sh` checks
   only the nickname's form), so read it yourself. Change it, or remove it to have lesson PRs
   name the repository, in a normal PR, before you send lessons.
4. Merge the bump PR as usual (it touches locked files, so it needs your review label). Then
   run `bash <clone>/scripts/update-plugin.sh` without `--prepare`, as after every bump.

What changes after the bump:

5. Lesson PRs go to dev-brain's `staging` branch, not `main`, as one PR for up to 10 lessons
   with one confirmation (`/dev-brain:save` Step 11a now sends up to 10 lines a merged PR
   added, was 3). Opening one still needs write access to dev-brain. The agent never merges
   the PR and never turns auto-merge on: after the PR opens it prints one line, `! gh pr merge
   <n> --repo <owner>/<repo> --auto --merge --match-head-commit <sha>`. Paste it to have the PR
   merge into `staging` once the required "Lesson gate" check passes; without it the PR waits
   for a manual merge. A lesson the gate's text rules refuse (an em dash, an arrow, a `$`, a
   backslash outside a code span, a tag or link syntax) is dropped before the question, with
   the rule's name: reword it in `plan_sync/LESSONS.md` and send it again.
6. Lessons on `staging` reach your app only after the maintainer releases a batch into
   dev-brain's `main`, a later dev-brain release is cut, and you bump your pin to it.
7. A new SessionStart line, in a session started on the new version, when
   `plan_sync/LESSONS.md` holds lessons that the loaded plugin's lessons file does not: for
   example `3 lessons here are not in the loaded dev-brain release 0.1.10 (some may already be
   sent): /dev-brain:promote-lesson --sweep shows which still need sending.` Nothing to set
   up. It reads `plan_sync/LESSONS.md` only, whatever `LESSONS_FILES` says in the sweep
   workflow.
8. The weekly Lessons Sweep compares with dev-brain's `staging` and the open lesson PRs. A run
   that finds missed lessons prints a `::warning::` with the count and stays green. When
   `staging` cannot be fetched it compares with `main`, says so in a warning, and leaves the
   issue as it is.

What may look odd during and after the bump:

9. A session restarted before the bump PR merges, in a checkout still on the old pin, shows
   the SessionStart "dev-brain version mismatch" warning, and `--prepare` may end "1 check(s)
   failed" with "the local plugin is not verified ... The install record still shows the old
   pin": both are expected before the merge (as in v0.1.9).
10. The new session-start line counts lessons you have already sent and that wait on `staging`
    or in an open lesson PR, because it is offline and compares only with the loaded release;
    v0.1.10 carries the same 201 released lessons as v0.1.9, so every lesson sent since then
    counts until a later release ships it. It also counts lines `--sweep` marks "not
    promotable as written". `/dev-brain:promote-lesson --sweep` is the list of what still
    needs sending.
11. The weekly sweep is a scheduled workflow, so it runs from your default branch's copy. Until
    the bump reaches that branch (after your next release, if you integrate on `staging`), it
    still reads dev-brain's `main` and lists lessons already on `staging` as missing.
    `/dev-brain:promote-lesson --sweep` and `--all` already read `staging` and are right. When
    the new copy runs, the open "Lessons not yet in dev-brain" issue drops the lessons that
    reached `staging`.
12. A lesson PR a v0.1.9 checkout opened into dev-brain's `main` stays there for the
    maintainer's review; do not send the same lessons again from v0.1.10 while it is open
    (the duplicate check counts it as holding them).

## v0.1.9

Tagged on `2def747402470fbb9a04ffd713b217edd711d1d3`.

2026-12-08. A plan-lint trigger that could skip in silence, the lessons sweep's PR list paging,
clearer `update-plugin.sh --prepare` output, and the origin app's name out of the plan
templates. **An existing consumer reads "Upgrading from v0.1.8" below before it bumps its
pin: its own `plan-lint-paths` keep block needs a one-line edit.**

CI:

- `locked-core.yml`: the `PLAN=` line in the `plan-lint-paths` keep block takes the
  fail-on-error form of the `GUARDED=` and `PINNED=` lines below it. Before, `|| true` turned a
  grep error (exit 2, for example a broken pattern) into an empty list, so Plan lint was skipped
  with "No plan files touched". Now a grep error fails the Decide step.
- `test-detect-changes.sh` reads only that form, and only when the workflow holds exactly one
  `PLAN=` line (a new line added above the old one would pass while the old one, assigned
  later, wins at run time) and the pattern holds no single quote (a quote closes the pattern
  early, so a crafted line could pass while grepping an empty string). Any other case is a FAIL
  that says why (the number of `PLAN=` lines, a quote in the pattern, or not the exact form)
  and prints the line to write; new cases show the old form, two `PLAN=` lines and a quoted
  pattern are not read and the new form is.
- `locked-core.yml`, Locked core check: the `LOCKED=` line (outside every keep block, so the
  sync brings it) reads the diff from a here-string and fails on a grep error. Before,
  `| grep -E "$LOCKED_RE" || true` turned a `LOCKED_RE` that is not a valid extended regex into
  an empty list, so the security gate printed "No locked core files touched" and passed. Now
  the step fails with an `::error::` line. `test-detect-changes.sh` runs the workflow's own
  `LOCKED=` line with a broken, a matching and a non-matching pattern.

Lessons:

- `lessons-sweep.sh`, when `gh` is refused and the unauthenticated REST list is read: pages are
  asked for oldest first (`sort=created&direction=asc`), a PR seen on two pages counts once, and
  when the first read fills a whole page (100 or more open PRs) and reaches its end, the list is
  read a second time (at most 2 x 10 page requests). The sweep runs on the union of the PRs of
  both reads, so the first complete read is never thrown away and a PR either read saw counts as
  proposed. When the second read fails on any page, or the two sets of PR numbers differ (a PR
  that closed between page requests can move another PR across a page boundary, where neither
  request sees it), the report says the list may be incomplete and why ("the second read ...
  failed on page N" or "the open-PR list changed between two reads"). Only a failure on page 1
  of the first read means the sweep could not run. A run prints how many open PRs it read, the
  number of pages that held a PR, and whether the list was read once or twice. The "may be
  incomplete" note on a clean report that a consumer reported was not reproduced; new cases check
  that a clean report over one or two pages carries no note.

Pin bump (`update-plugin.sh --prepare`):

- Step 3 installs the new version on this machine for the project before the bump PR merges.
  When the install record shows it, the output now says so. When the old checkout's
  `.claude/guard.conf` has a `DEV_BRAIN_VERSION` that differs from the new version, it also says
  that a session restarted before the merge in a checkout that still pins the old version shows
  the SessionStart "dev-brain version mismatch" warning, which is expected until the PR merges
  (without that value the SessionStart hook prints no such warning, so the note is left out).
- When the record does not show it, the FAIL line and the closing "check(s) failed" line call
  it expected before the merge, cleared by running `update-plugin.sh` without `--prepare` after
  the merge, only when every install record entry for this project is still at the old pin and
  no user-level install is off the pin. Any other state (a user-level install off the pin, a
  missing or unreadable install record, no entry, an entry at another commit) is a plain FAIL
  to fix, since the post-merge run is not known to clear it. The exit code is 1 either way.

Plan templates and docs:

- `STORY_TEMPLATE.md`, `EPIC_TEMPLATE.md` and `BUG_TEMPLATE.md` cite "the origin project"
  instead of the origin app's name. `test-literals.sh` check 9 now reads every file copied into
  a new app (`template/`, `hooks/guard.conf.example`, `skills/plan-templates/` and the
  `skills/arch-docs/` starters) against one list of origin words.
- `release_tag.py` (usage and `--help`), `/dev-brain:save` Step 12g and
  `/dev-brain:release-review` say what `--release-sha` is. For a normal `--tag` it is exactly
  the `RELEASE_SHA` that `--pre-merge` printed; the tagger's only link to what `--pre-merge`
  checked is that the merged PR's `headRefOid` equals it, so when the tagger refuses because the
  merged head differs, the agent stops and asks the user and never re-reads the head to make it
  pass. Only `--tag --past` (a release never pre-merge checked) reads it from the merged PR's
  `headRefOid`. It is never the merge commit and never the review record's `HEAD_SHA`. The
  usage text now says which mode reads the record: `--pre-merge` (the head may differ from its
  `HEAD_SHA` only in release files) and `--tag --past` (its `HEAD_SHA` must be an ancestor of
  the merge commit); a plain `--tag` does not read it. No code change.

Upgrading from v0.1.8, in the pin-bump PR:

1. From a dev-brain clone checked out at `v0.1.9`: `bash <clone>/scripts/update-plugin.sh
   --prepare` in the consumer checkout.
2. In `.github/workflows/locked-core.yml`, inside `# sync-brain:keep plan-lint-paths`, keep your
   own pattern and change the end of the `PLAN=` line, so it reads (with your pattern in place
   of `<your pattern>`):

   ```
             PLAN=$(grep -E '<your pattern>' <<< "$CHANGED") || [ "$?" -eq 1 ] || { echo "::error::Decide: the plan path match failed."; exit 1; }
   ```

   The sync does not change a keep block, so this edit is yours. Make it, and run
   `bash .github/scripts/test-detect-changes.sh` until it passes, BEFORE you push the bump PR.
   `--prepare` does not run that script (it lists it as "not run here"), so `--prepare` will
   not show this failure; CI will (the Guard self-tests job, the bump PR's own included, and
   the CI workflows that run it), and the script's FAIL line says why and prints the line to
   write. The script reads the line only when:
   - the workflow holds exactly one `PLAN=` line: replace the old line, do not add the new one
     next to it;
   - the line matches the one above exactly, apart from your pattern: any number of leading
     spaces is fine, but no tab indent, no trailing spaces, no CRLF line ending, no trailing
     comment and no error text of your own in the `echo`;
   - your pattern holds no single quote (`'`).
3. The plan templates no longer name the origin app. Stories, epics and bugs already written
   from the old templates keep their header comment as it is; new ones get the new wording.
   Nothing to do.
4. `--prepare` now says when the plugin on this machine is already the new version, and (when
   your old `DEV_BRAIN_VERSION` is set) that a session restarted before the merge on the old
   pin shows the version mismatch warning (expected). If it ends "1 check(s) failed" and the
   only FAIL is "the local plugin is not verified" with the words "The install record still
   shows the old pin", that is expected before the merge: after the merge, run
   `bash <clone>/scripts/update-plugin.sh` (without `--prepare`) from the consumer. Any other
   "not verified" FAIL (a user-level install off the pin, a missing or unreadable install
   record, an entry at another commit) is yours to fix as the output lists.
5. The weekly lessons sweep, when it falls back to the unauthenticated list, reads the list
   twice when dev-brain has 100 or more open PRs, so it makes up to twice as many API calls (at
   most 20 of the 60 an hour). Nothing to do.
6. The Locked core check now fails when `LOCKED_RE` is not a valid extended regex, where it
   used to pass with "No locked core files touched". The sync brings the change; nothing to
   do, unless your own `locked-re` keep block holds an invalid pattern: then the check goes
   red until you fix it.

## v0.1.8

Tagged on `74774ce7e93acfb2fc538470033fe977af32bc66`.

The architecture doc set every app keeps, a tagger for the template's own releases, and the
findings of the first real pin bump and of the v0.1.7 gate review. **An existing consumer reads
"Upgrading from v0.1.7" below before it bumps its pin.**

Architecture docs:

- New skill `skills/arch-docs/`: starters for six docs (`ARCHITECTURE`, `FLOWCHART`, `DATABASE`,
  `API_CONTRACT`, `SECURITY`, `LOGGING_CONTRACT`), copied into `plan_sync/` once and then owned
  by the project. Diagrams are Mermaid text; generated blocks are rewritten by
  `scripts/docs/prisma_to_mermaid.py` and `openapi_to_table.py`, never by hand.
- `plan_lint.py` checks the set on a whole-repo lint: `arch.doc_missing` (a doc in `archDocs` is
  absent or has no title), `arch.generated_markers` (only when the matching generator is
  configured), `arch.generator_off` and `arch.docs_impact`. `archDocs` in the project config
  lists the docs (default: the six above); `[]` switches the existence check off with a NOTICE.
  A whole-repo run of a single-plan project now also prints the `plan_lint arch-docs` block and
  a `plan_lint all` total, and an internal error exits 3.
- Plan and story files are read inside the repository only, as regular files, strict UTF-8, with
  a size cap; an oversized or non-UTF-8 file, or a symlink that leads outside the repository or
  to something that is not a regular file, is a finding (`index.unreadable_file`), not a crash
  (a symlink to a regular file inside the repository is still read).
  `plan_lint.dangling_dependencies` takes the repository root as a fourth argument; the v0.1.7
  three-argument call with absolute plan dirs still works. Text from a plan file is sanitised before it is printed, so a story title cannot
  write a GitHub Actions workflow command.
- CLAUDE.md core rule 32 (the doc set exists before the first feature story);
  `/dev-brain:start` warns on a missing doc; `API_TYPES.md` is retired from `sync-plan`,
  `autoloop` and `autopilot`.
- `skills/plan-docs/SKILL.md` gains the decision-record (ADR) section; `skills/ci/WORKTREES.md`
  describes the worktree workflow.
- dev-brain's own decisions are recorded in `docs/adr/` (six records: pins, no stored
  credential, plugin plus synced template, lesson confirmation, one planning workflow, one
  supported kind of stack).

Releases:

- `release_tag.py` can tag a template: a `template` block in `release.config.json` names a
  series and a version file of kind `plain` (the whole file is `X.Y.Z`). It applies only where
  the repository is a GitHub template (`is_template`).
- `release_tag.py --tag --past` tags a release that was not tagged when it merged; it needs the
  release's review record, whose `HEAD_SHA` must be an ancestor of the merge commit, and reads
  the release config committed at the default branch's tip on origin (so a `template` block added
  later counts).
- `release_tag.py --push` reads only `scripts/release/release.config.json`; another `--config` is
  a dry run only. The changelog checks read only real headings (no fence, comment or HTML block,
  newline-separated lines), refuse a heading with the word `unreleased` or `WIP` (after the
  version in a template changelog, anywhere in a component's section heading), and a
  component's section must name its tag as a whole token. The release scripts accept GitHub's ssh
  port forms of origin (`ssh://git@github.com:22/`, `ssh://git@ssh.github.com:443/`,
  `git@ssh.github.com:`). Any other origin (an ssh host alias, a GitHub Enterprise host) is
  refused by `release_tag.py` and `dependabot_check.py`, which read the repository from
  `remote.origin.url` instead of letting `gh` resolve it; `update-plugin.sh` and `new-app.sh`
  still accept only the three plain github.com forms.
- The review record's `HEAD_SHA` may be a list line or a table row (`| HEAD_SHA | <id> |`); with
  several versions in one record the first counts (`/dev-brain:release-review` says so).
- The tagger reads full ref names (`refs/remotes/origin/<branch>`), requires the committed
  release config to equal the working-tree one, and names origin's repository on every `gh`
  call, and reads the repository's `is_template` flag in every mode (a failed read is a
  refusal). `release_bump.py --apply` refuses the `template` series.

Pin bump (`update-plugin.sh`, from the first real run):

- A `dev-brain` entry under `extraKnownMarketplaces` in the user's own `~/.claude/settings.json`
  or in `.claude/settings.local.json` is checked first; a stale one is a refusal with the fix
  order, before anything is changed. Only a `github` source of the pinned marketplace repo at
  the pin counts as at the pin; another source or repo, or an entry or source that is not an
  object, is refused naming the entry. `--check` stops on a stale entry too, before it reads
  the install record.
- `--prepare` reuses its branch when the branch has no commits, no longer counts the drift the
  sync is about to fix as a failed check, checks the sync afterwards, and runs the whole-repo
  plan lint so a bump PR shows what the next plan PR would fail on.

Review gates (the nits of the v0.1.7 gate review):

- `review_class.py`: a well-known dependency manifest or lockfile name is class D at any depth
  even when no `DEPS_ERE` lists it (B in an accepted Dependabot PR); a `guard.conf` that names no
  component directory is class D for every path. `check-conf.sh` prints a WARNING for a
  component without a `DEPS_ERE`. The `LOCKED_RE='...'` line of `locked-core.yml` is read under
  the rule of `guard_rule_paths_ere` below (text after the closing quote is class D).
- `review_class.py round` prints `HIGHEST`, and the commands record it, so the review level
  never drops within a PR. A `Review round:` line read from a PR comment (`--floor-class`) can
  only raise the review.
- Phase 2e accepts PASS only from a report with exactly one line holding the word `verdict` (any
  case, a whole word: `**VERDICT**: FINDINGS`, `Verdict - FINDINGS`, `VERDICT= FINDINGS` and a
  prose mention count). The security reviewer's plain-lines format drops its `**Verdict:**` line
  when the prompt asks for its own `VERDICT:` line.
- `guard_rule_paths_ere` reads only an uncommented `VAR='...'` assignment of a plain identifier;
  two different values, or a commented line only, are unreadable (fail closed). Text after the
  closing quote other than spaces or a ` #` comment makes the reference unreadable.
- The autopilot deny list gains loggers, logs, monitors, telemetry, OpenTelemetry (`otel` at a
  word start), tracing, observability and the error tracker, also written `error_tracker` (file
  paths, any case). A camelCase `auditLog.ts` is not caught (under `grep -i` it cannot be told
  from `catalog.ts`). The words match anywhere in a path, so `plan_sync/LOGGING_CONTRACT.md` and
  a story file named `...-blogging-page.md` go to the user as well.

Lessons:

- `lessons-sweep.sh` reads every open dev-brain PR (pagination), and says so when the list may
  be incomplete.
- `lessons_check.py shape` accepts the IPv4 documentation ranges (192.0.2.0/24, 198.51.100.0/24,
  203.0.113.0/24) in canonical form. Every other address stays refused.
- Lesson S36: two readers of the same configuration line follow one written rule and one table
  of cases.

New app:

- `new-app.sh` prints the template version the app was created from, warns when the app
  inherited the template's release `template` block, and with `--run-init` runs the template's
  `scripts/init-app.sh` as a final step, leaving its changes uncommitted. Without the flag it
  only prints the command. The init script runs with the caller's environment: read it first.
  Its output is shown with control characters removed (a non-UTF-8 byte no longer stops the
  script half-way on macOS).

Upgrading from v0.1.7, in the pin-bump PR:

1. From a dev-brain clone checked out at `v0.1.8`: `bash <clone>/scripts/update-plugin.sh
   --prepare` in the consumer checkout. If it refuses at the start, remove the `dev-brain` entry
   it names from `~/.claude/settings.json` or `.claude/settings.local.json` and run it again.
2. The sync rewrites `lessons-sweep.sh`, `lessons-sweep.yml`, `merge-gates.md`, the CLAUDE.md
   core (rule 32) and three self-tests. No keep block is defaulted or dropped.
3. `--prepare` prints the plan-lint result and ends "check(s) failed" (exit 1) while it has
   findings; the bump PR's own CI is not affected, the next plan PR is. What it can report:
   a doc of the six missing or without a `# ` title (copy the starters from
   `skills/arch-docs/`, or list the project's own docs in `archDocs`; dropping a doc is the
   user's decision); `arch.docs_impact` when `plan_sync/docs-impact.json` is missing while a
   story is Done; `arch.generator_off` when a tracked `schema.prisma` or pinned routes exist and
   the `generators` keys are unset.
4. A plan or story file that is not UTF-8, is over the size cap or is a symlink out of the
   repository now fails the lint; so does such a `board.config.json` (exit 2). The `generators`
   path keys (`databaseDoc`, `apiContractDoc`, `authPins`) must be paths inside the repository.
5. Review classes rise: an unlisted `package.json`, lockfile, `requirements*.txt`,
   `constraints*.txt`, `setup.py`, `setup.cfg`, `pyproject.toml`, `pnpm-workspace.yaml`,
   `npm-shrinkwrap.json`, `go.mod`, `Cargo.toml`, `Gemfile`, `Pipfile` or `composer.json` anywhere in a PR is
   class D. A `guard.conf` that names no component directory makes every PR class D. List each
   component's dependency files in `GUARD_STOP_<name>_DEPS_ERE` (check-conf warns when it is
   empty).
6. A `GUARD_MUST_PASS` rule that reads `@workflow:VAR` needs a real `VAR='...'` line in that
   workflow: uncommented, on its own line (after optional spaces or `export `), with nothing after
   the closing quote but spaces or a ` #` comment. A commented line is no longer read, and a line
   with anything else after the quote (`'...'"..."`, `; ...`) makes the rule unreadable.
7. Stories whose files touch logging, monitoring, telemetry, OpenTelemetry, tracing or the error
   tracker are no longer merged unattended.
8. Releases: `release_tag.py` and `dependabot_check.py` need `origin` to be a github.com URL
   (https, ssh, `git@`, or the ssh port forms), and the release config in the working tree must
   be the committed one.
9. The Backend CI step that runs the plugin's release tests now runs about three times as many
   (210, all git-based); allow for the extra minutes.
10. A template repository only: add a `template` block to `scripts/release/release.config.json`,
    `template` to the series in `GUARD_RELEASE_TAG_ERE` and `template-v*` to the board's
    `releaseTagPatterns`. The template's own init script should remove all three from a new app
    (`new-app.sh` warns when the block was inherited).

## v0.1.7

Tagged on `02b489162029785e74402bc0df73d73550a5fa27`.

The follow-ups of the v0.1.6 reviews, checked against current practice (user rulings
2026-12-04): per-PR review depth by risk class, one script for a pin bump, an established
secret scanner behind the lesson leak filter, reviewer-marked blocking findings, and three CI
additions. **An existing consumer reads "Upgrading from v0.1.6"
below before it bumps its pin.**

Lesson loop:

- `lessons_check.py scan` runs the hand-written filter (`shape`) and, when gitleaks 8.19.0 or
  later is installed, `gitleaks stdin` with the default rules (`scripts/lessons-gitleaks.toml`,
  never the project's own allow-list) on everything a lesson PR publishes. A crash, a timeout or
  gitleaks that is not installed or older than 8.19.0 is "not available (shape only)", never
  "clean", and the publish confirmation shows which; a gitleaks that is installed but fails on
  the input (crash, timeout, no report) is a refusal. `/dev-brain:promote-lesson` uses `scan`
  in step 2 and before the push, on the files git will actually publish (the branch name and
  the PR title included), and with a nickname set it also refuses the repository's own name.
- `shape`'s credential rule is rebuilt in three steps (name part, introducer, value). Fourteen
  ordinary lines it refused now pass (prose after `--password`, `docker run -p 8080:8080`,
  `password = os.environ[...]`, and others). It is stricter than v0.1.6 elsewhere: a comparison
  over 69,650 generated credential lines finds none that v0.1.6 refused and v0.1.7 passes (a
  unit test keeps a smaller version of that comparison), and it now also refuses any tag
  content or quoted value after a credential name, any URL carrying userinfo, a token over
  1,000 characters and a line over 20,000. On the tested inputs (200,000 characters of each
  filler, spaces and tabs included) it runs in a fraction of a second.
- `GUARD_PROJECT_NICKNAME` (optional, `.claude/guard.conf`): with it, a lesson PR's origin,
  commit, title, body and branch name the nickname and the date, with no repository name, path,
  line or PR number. Without it the origin names the repository, and the confirmation says so.

Review rules:

- Per-PR review depth follows the risk class of the change (`merge-gates.md`, "Per-PR review
  classes"; it replaces "/code-review high on any code PR"). `scripts/review_class.py` decides
  the class from the PR's full file list with the lists autopilot already uses: A (routine
  plan docs: the security reviewer only), B (tests only, or a Dependabot PR the existing check
  accepts: plus `/code-review low`), C (app code in a component directory, under 400 changed
  lines outside tests: plus `/code-review medium`), D (any locked, guard or security path, a
  pin bump, a dependency or lock file outside an accepted Dependabot PR, 400 lines or more,
  anything that fits no class, or a list that cannot be read: plus `/code-review high`). A
  Dockerfile or a migration is D only when the project's locked paths cover it. The two reviews start in parallel when the PR opens; a fix round
  reviews only the delta, unless the class rose or the history was rewritten (then the whole PR,
  at the new level); a head that only merges the integration branch in cleanly needs no new
  `/code-review`; the loop stops after the third round. Unchanged: the security reviewer on
  every head, wait-green, the label on locked paths, who merges, the release review, and the
  every-10-merges batch review, which runs at `/code-review high`, records each PR's class and
  covers what classes A to C did not get.
- Each finding is blocking or non-blocking, and the reviewer marks it. P0/P1, `important` and
  critical/high always block. A P2 or medium carries `blocking` or `non-blocking` with a reason;
  an unmarked one blocks; one about a gate that can fail open, data published where it should not
  go, a destructive or privileged action on the wrong target, or a silently weakened protection
  always blocks. The stop rule's condition is now "no blocking finding" plus the security review
  PASS on the head. `VERDICT: PASS` keeps its meaning. `/dev-brain:release-review` holds a
  release on a blocking medium.
- `/dev-brain:save` Step 9 and the CLAUDE.md core no longer read as "the security reviewer or
  `/code-review`": the security reviewer is the gate for every class, and `/code-review` at the
  class's level comes on top for classes B to D.
- `/dev-brain:autopilot` accepts a PASS for an unattended merge only when the report carries
  the exact line `OPEN FINDINGS: none` and names P2 or P3 nowhere else; anything else goes to
  the user as "merge #N?", and the security reviewer's own default verdict
  fails on a P1 as well as a P0.

Scripts:

- `bootstrap.sh` reads existing required checks from both `checks` and the legacy `contexts`
  list (the API returns both), so a legacy extra check counts as stricter protection.
- `scripts/update-plugin.sh` (plugin, not synced): one script for both moments of a pin bump.
  `--prepare`, from a dev-brain clone on the release tag: checks the target is a release on
  `main`, creates the bump branch, moves the pin and `DEV_BRAIN_VERSION`, updates the local
  plugin, runs the sync and the synced checks, prints every "Upgrading from" block in between,
  and stops before any commit. Without a flag, after the merge: updates the local plugin,
  restores `.claude/settings.json` only for the known rewrite, fails unless the install record
  shows a project-scope install and every entry for the project at `DEV_BRAIN_VERSION` and the
  pinned commit, and warns about a user-level marketplace entry. `--check` only reads. No workflow opens the bump PR in this release.
- `lint-shell.sh` strips a trailing carriage return (a CRLF file's `set -o pipefail` was not
  seen), and a line over 20,000 characters is a finding of its own instead of a scan that runs
  for minutes (a comment line is skipped; a marker on the line above covers a data line).
- `new-app.sh` strips credentials from the `origin` URL before comparing or printing it, checks
  every `enabledPlugins` entry (id, a JSON boolean, a declared marketplace), and never echoes a
  refused value in its recovery text.

CI:

- dev-brain CI runs zizmor 1.33.1 (pinned with hashes in `.github/requirements-ci.txt`, offline,
  no token) over its own workflows and the template's, and over a known-bad fixture that must
  fail. Two `self-repository` findings on the template's reusable Semgrep calls are accepted
  inline with the reason. The job is `zizmor (workflow security)`.
- `sync-drift.yml` (synced, weekly and on demand, `contents: read`, not a required check) runs
  the pinned plugin's `sync-brain.sh --check` and is red on drift; a failed scheduled run emails
  the watchers.
- The default `LOCKED_RE` gains `scripts/release/release.config.json` (new consumers only).
- The "Python tools" job installs the pinned, sha256-verified gitleaks so the real-scanner test
  runs in CI.

Docs:

- Lessons S35 (a hand-written secret filter does not converge), P41 (a severity band is not a
  blocking decision), P42 (cap the agents running suites at once), P43 (review depth follows
  the risk of the change), P44 (a policy plugin is never auto-updated), C31 (the plugin CLI
  rewrites the project settings file; restore only the known rewrite).
- CONTRIBUTING: this repository follows the every-10-merges batch review on its own `main`;
  README "Bumping the pin" is rewritten around `update-plugin.sh`, with the rollout order
  (canary first) and the line not to keep a user-level marketplace entry.

Upgrading from v0.1.6, in the pin-bump PR:

1. This once, by hand (v0.1.6 has no `update-plugin.sh`): `.claude/settings.json`: set `ref` to
   the v0.1.7 release commit. `.claude/guard.conf`: set `DEV_BRAIN_VERSION=0.1.7`. Then
   `claude plugin update dev-brain@dev-brain --scope project`, restart the session, run
   `sync-brain.sh --check` and the sync. Or, from a dev-brain clone checked out at `v0.1.7`:
   `bash <clone>/scripts/update-plugin.sh --prepare` in the consumer checkout does all of that.
   From the next release on, that command is the bump.
2. The sync adds `sync-drift.yml`, `sync-drift.sh` and its self-test, and rewrites
   `locked-core.yml`, `ci.yml` and `backend-ci.yml` (one comment line each for the last two),
   `bootstrap.sh`, `lint-shell.sh`, `lessons-sweep.sh`, the first two's self-tests and the stub `gh`,
   `test-detect-changes.sh`, `merge-gates.md` and the CLAUDE.md core. No keep block is defaulted
   or dropped.
3. Optional: `GUARD_PROJECT_NICKNAME=<name>` in `.claude/guard.conf`, so a lesson PR does not
   name the repository.
4. Optional: add `|^scripts/release/release\.config\.json$` to the `locked-re` keep block (and
   CODEOWNERS); see README "Upgrading to v0.1.7 from v0.1.6".
5. Run `bash .github/scripts/lint-shell.sh` after the sync: a CRLF shell file and a very long
   line are now seen.
6. Per-PR review: nothing to edit. The sync writes the review classes into
   `.claude/rules/merge-gates.md` and the CLAUDE.md core; until it lands, the commands apply
   the deeper of the old and the new rule.
7. Remove any `dev-brain` entry under `extraKnownMarketplaces` in your own
   `~/.claude/settings.json`: the project's `.claude/settings.json` is the only pin.

## v0.1.6

Tagged on `d5be250b96da2c2d598adf929a75eb850921ab9c`.

A new app is a one-script path, lessons reach dev-brain on their own, and two shell mistakes are
caught by a check instead of a lesson (user rulings 2026-12-03 and 2026-12-04; the app-template
PRs 1 and 2). **An existing consumer reads "Upgrading from v0.1.5" below before it bumps its pin.**

New app:

- `.github/scripts/bootstrap.sh` is a synced template file (with `tests/test-bootstrap.sh` and
  the stub `tests/stub-gh/gh`): it sets the default branch, auto-merge and delete-branch-on-merge,
  creates the integration branch, protects both branches with the `GUARD_EXPECTED_ROW` checks,
  creates the review label and the "release tags" tag ruleset, then reads everything back
  (`--check` only reads). It lives under `.github/scripts/`, which every consumer's `LOCKED_RE`
  already covers. Against the app-template version: a failed write exits 2; no pipe into a quiet
  grep; branch names, the label, `--repo` and the tag patterns are validated; two rulesets of the
  same name stop the run; `guard.conf` is parsed with the hooks' own rules; labels compare
  case-insensitively; and it stops rather than lower existing branch protection or an existing tag
  ruleset that is stricter than its baseline (`--force-protection` replaces it). The stub prints an HTTP error's JSON body on
  stdout, as the real `gh` does, and the suite asserts that.
- `scripts/new-app.sh <owner/name> --template <owner/name>` (plugin, not synced): creates the
  repository from a template, runs this checkout's `bootstrap.sh` and its `--check`, installs the
  plugin for the clone before the first session, restores `.claude/settings.json` when the only
  difference is the known rewrite, and runs `sync-brain.sh --check`. Verified on Claude Code
  2.1.331: `claude plugin install` does not resolve the marketplace in a fresh, untrusted clone;
  `claude plugin marketplace add <repo>#<pin> --scope project` followed by the install does, and
  the add also drops `"autoUpdate": false` from the file (hence the restore). It never runs a
  script from the new clone, and it validates the pin, the marketplace and the plugin id it reads.

Lessons reach the work:

- `lint-shell.sh` (synced, with its self-test): fails on a pipe into a quiet `grep` in a script
  that turns on `pipefail`, and on `$(gh api ... || true)`. A deliberate use carries
  `# lint-shell: ok <reason>` on the same line. Locked Core runs it on every pull request over
  every tracked shell script; dev-brain CI runs it on this repository. Its header lists what it
  does not see (workflow `run:` blocks, pipelines split across lines, and others).
- The ci skill loads for every shell script and every file under `scripts/`.
- The lesson loop: after a merge, `/dev-brain:save` (Step 11a) sends each line the PR added to
  the project's `plan_sync/LESSONS.md` to dev-brain through `/dev-brain:promote-lesson
  --from-pr`, at most three per save; a failure never fails the save. It asks once per lesson,
  right before anything is published (the lesson PR is public and the leak filter is a pattern
  filter: four review rounds each found a credential form it missed), and never publishes
  unattended.
  `scripts/lessons_check.py` makes the mechanical decisions: `shape` (the leak filter, run on
  everything that is published), `dedupe` (against the rows and dev-brain's own open `lesson/`
  PRs), `append`, `added-lines` and `sweep`. A mechanically checkable lesson gets an unwired draft
  under `checks/drafts/` in the same PR. The lesson PR is public and its origin names the
  consumer repository, the file path and the PR number.
- `lessons-sweep.yml` (synced, weekly and on demand, not a required check, `contents: read` and
  `issues: write`): lists the project lessons that are neither in dev-brain nor in an open lesson
  PR and keeps one issue in the consumer repository up to date. It never closes the issue when a
  lessons file is missing or unparsed, and "could not run" is never reported as "nothing missed".
- Fixed: `/dev-brain:promote-lesson` was denied by the plugin's own hook in a consumer with an
  integration branch (the hook judges the call's working directory); the lesson clone now sits
  under the checkout and the PR is opened from inside it.

Fixes:

- `/dev-brain:start` Step 5 and two `/dev-brain:autopilot` steps created a branch and pushed in
  one Bash call, which the guard denies as a whole on a protected branch; each now pushes in its
  own call, and a pin fails on any command block that does both.
- `backend-ci.yml` no longer assumes a database: `HEALTH_CHECK_KEYS` defaults to empty and the
  `pytest` block exports no `DATABASE_URL` (both keep-block defaults, with the database form as a
  comment). `check-health-ready.sh` no longer falls back to `database` when the list is empty.
- The review loop has a stop rule, stated once in `merge-gates.md`: once a round has no important
  finding and the security review of the head is PASS, the remaining nits go to the user at
  "merge #N?" with a proposed owner each. The per-head security review, the P0/P1 rule and the
  locked-path label are unchanged.
- `test-detect-changes.sh`: `.github/CODEOWNERS` moved from the fixed not-locked cases into the
  default `PROJECT_NOT_LOCKED`, so a project may lock it.

Docs:

- README "New consumer bootstrap" leads with `new-app.sh`; "Bumping the pin" explains the
  `settings.json` rewrite; "Upgrading to v0.1.6 from v0.1.5".
- Lessons C27 (`gh api` prints the error body on stdout), C28 (a stub reproduces the real tool's
  failure shape), C29 and C30 (uv `exclude-newer`, pin the build backend), P37 (a lesson needs a
  check), P38 (a template promises only checks it can run), P39 (a review loop needs a stop
  rule), P40 (branch and push in separate calls), B25 (`httpx2`), S33 and S34 (reading a public
  repository's PRs; a leak filter before text goes public).

Upgrading from v0.1.5, in the pin-bump PR:

1. `.claude/settings.json`: set `ref` to the v0.1.6 release commit. `.claude/guard.conf`: set
   `DEV_BRAIN_VERSION=0.1.6`. Then `claude plugin update dev-brain@dev-brain --scope project`,
   restart the session, run `sync-brain.sh --check` and the sync.
2. The sync adds eight files (`bootstrap.sh`, `lint-shell.sh`, `lessons-sweep.sh`, their three
   self-tests, the stub `gh`, `lessons-sweep.yml`) and rewrites `locked-core.yml`,
   `backend-ci.yml`, `test-detect-changes.sh`, `check-health-ready.sh`, its self-test,
   `test-brain-guard.sh`, `merge-gates.md` and the CLAUDE.md core. No keep block is defaulted or
   dropped. A CODEOWNERS that lists files one by one adds the new ones.
3. Shell lint: Locked Core now fails on a tracked shell script (hook scripts with a shell shebang
   included) that pipes into a quiet `grep` under `pipefail` or uses `$(gh api ... || true)`.
   Run `bash .github/scripts/lint-shell.sh` after the sync and rewrite or mark each finding in
   the same PR.
4. Lessons sweep: mark project-only rows of `plan_sync/LESSONS.md` with
   `<!-- dev-brain:skip <reason> -->`, and any table in it that has no Lesson or Rule column (the
   sweep reports "could not run" on such a table). Otherwise the first issue lists them all.
5. Readiness: if the `readiness-health` block leaves `HEALTH_CHECK_KEYS` empty while the route
   reports a `database` check, set `HEALTH_CHECK_KEYS: database`.

## v0.1.5

Tagged on `6cce91f2351fb91b95473a899e80665bd7260d03`.

A slim release before the app template (user rulings 2026-12-03): the fail-closed check moves
into the synced template, template defaults are app-neutral, and a pin must be a release.
**An existing consumer reads "Upgrading from v0.1.4" below before it bumps its pin.**

brain-guard (the consumer-side fail-closed check):

- `.claude/scripts/brain-guard.sh` and `.claude/scripts/tests/test-brain-guard.sh` are synced
  template files (one copy, in the manifest). `template/.claude/settings.example.json` holds the
  hook registration a consumer copies by hand; sync-brain does not own `.claude/settings.json`.
- Without the plugin's guards-loaded marker it now also denies (origin project #1991 review H3):
  adding the review label (`gh pr|issue edit|create`, REST label writes, `addLabelsToLabelable`),
  the `mergeBranch` mutation, tag deletes and force moves (`git push`, `git tag -d/-f`,
  `gh release delete`, REST on `git/refs/tags`), force or delete pushes to a protected branch,
  and any command or `Write|Edit|MultiEdit|NotebookEdit` call naming an approval, GREEN or
  guards-loaded marker (new `edit` mode). The label, release-tag pattern and protected branches
  come from `.claude/guard.conf`, read with sed and never sourced.
- Fail-open paths closed: a large hook input (a `printf | grep -q` pipe could end in SIGPIPE and
  read as "no match"), a merge split over a backslash-newline, a quoted argument holding
  `;`, `&`, `|` or a newline before the label flag, `gh pr -R o/r merge`, a branch name glued to
  `)` or a redirect, a zero-byte or failing script, an invalid ERE or a comment-only value in
  `guard.conf`. The registration treats an empty script as missing, maps any failure to a deny
  and says how to restore the script; its missing-script fallback covers every class the script
  denies.
- With the guards loaded the script exits before any matching (a 500-line heredoc took 12 s per
  call, now 0.07 s).
- The template `locked-core.yml` runs the brain-guard self-test from a fixed line outside the
  `guard-tests` keep block; the default `LOCKED_RE` gains `^\.claude/scripts/`.
- `check-conf.sh` rejects a `GUARD_REVIEW_LABEL` with whitespace or `#` (an unquoted trailing
  comment silently disabled the label rule in the plugin's own guard too).

A pin is a release:

- `plan-lint-ci.sh` (check 4): the pinned commit's `plugin.json` version must be x.y.z,
  `.claude/guard.conf` must say `DEV_BRAIN_VERSION=<that version>`, and the tag `v<version>` must
  name exactly the pinned commit. Claude Code installs a new copy of a plugin only when its
  version changes, so a pin on a later `main` commit with the same version left local installs
  on old code while CI certified the new SHA.
- The SessionStart hook prints a WARNING when the loaded plugin's version differs from
  `DEV_BRAIN_VERSION` (a note when the key is missing). `guard.conf.example` carries the key and
  a test keeps it equal to `plugin.json`.

Template defaults:

- App-neutral keep-block defaults for a fresh consumer: `backend-ci.yml` `spacy-model` is empty
  (a comment shows a step's shape), `strip-local-version-step` loops over an empty `STRIP=(...)`
  list, `pip-audit-ignores` is an empty `IGNORES=(...)`, `readiness-health` checks `database`
  only, and the `pytest` env has one neutral placeholder. `preview-smoke.yml` `smoke-env` is
  empty and `.semgrepignore` `project-paths` keeps only `plan_sync/` and the fixture directories.
  The component layout paths (`LOCKED_RE`, `plan-lint-paths`, `project-locked-cases`) are
  unchanged. An existing consumer keeps its own block contents.
- `test-literals.sh` section 10: a deny-list of origin values in template keep-block defaults.
- `test-detect-changes.sh` reads `${PROJECT_LOCKED:-}` / `${PROJECT_NOT_LOCKED:-}`, so an
  emptied `project-locked-cases` block no longer aborts under `set -u`.

Docs:

- README "New consumer bootstrap" (what GitHub's "Use this template" does not copy, ten steps,
  ending with `sync-brain.sh --check`), "Bumping the pin", and the note that a fresh clone and a
  Claude Code cloud session run without the plugin's guards until the plugin is installed.
  `claude plugin install` does not upgrade; `claude plugin update dev-brain@dev-brain --scope
  project` does.
- Lessons C26 (pin a release, not a commit), S31 (a command guard must not split on shell
  characters inside quotes) and S32 (a fail-closed hook is only as closed as its wrapper).
- CONTRIBUTING "Cutting a release". It ends with publishing a GitHub Release from the entry. The stale "fetched with the operator's login" wording is
  gone: the repository is public and fetched with no token.

Upgrading from v0.1.4, in the pin-bump PR:

1. `.claude/settings.json`: set `ref` to the v0.1.5 release commit, and replace the brain-guard
   hook commands with the five in `template/.claude/settings.example.json` (the
   `Write|Edit|MultiEdit|NotebookEdit` entry is new; the other four changed).
2. `.claude/guard.conf`: add `DEV_BRAIN_VERSION=0.1.5`. Remove any trailing comment from an
   unquoted `GUARD_REVIEW_LABEL` line.
3. `claude plugin update dev-brain@dev-brain --scope project`, restart the session, then run
   `sync-brain.sh --check` and the sync. Whole files change (no keep block is defaulted or
   dropped): `locked-core.yml`, `plan-lint-ci.sh`, `test-plan-lint-ci.sh`,
   `test-detect-changes.sh`, `test-check-health-ready.sh`, and the two brain-guard files, which
   replace a consumer's own copies.
4. `locked-core.yml` keep blocks: `locked-re` must cover `^\.claude/scripts/` (the synced
   `test-detect-changes.sh` expects it); a `guard-tests` block that ran the brain-guard
   self-test drops that line (it now runs from the fixed line above the block).

## v0.1.4

Tagged on `352f58aea878e41e996467efade39eefca38abda`.

From a `/code-review high` of the IELTS consumer's sync plan (2026-12-03), which ran
`sync-brain.sh` v0.1.3 against a scratch copy of the consumer, and the consumer reviews of its
PRs #1990 to #1993. **A consumer reads "Before the first sync" below before it bumps its pin.**

sync-brain safety:

- `sync-brain.sh` checks the `CLAUDE.md` core markers **before** it writes anything; without
  them it exits 3 and the tree is byte-identical (it used to rewrite the manifest files first).
- `--check` prints, per file, the keep blocks each side has, every template block the consumer
  lacks and every consumer block the template would drop. An existing consumer file with **no**
  keep markers, where the template has some, stops the run with exit 4 before any write;
  `--force-defaults` accepts the template defaults. Exit codes: 1 drift, 2 usage, 3 core markers,
  4 keep markers.
- `test-detect-changes.sh` has a `project-locked-cases` keep block for a project's own
  `LOCKED_RE` cases.

Ownership (user rulings 2026-12-03):

- **dev-brain owns the CI pins.** Its own `.github/dependabot.yml` covers `.github/workflows`,
  `template/.github/workflows` and `template/.github/requirements-ci.txt` (grouped, 7-day
  cooldown). The consumer's `dependabot.yml` no longer has the `github-actions` ecosystem or the
  `/.github` pip block. Bumped: semgrep 1.186.0, `astral-sh/setup-uv` v10.4.0.
- **The release scripts are the plugin's**: `scripts/release/release_bump.py`, `release_tag.py`,
  `dependabot_check.py` and the new `release_config.py`, with their tests. They read the
  consumer's `scripts/release/release.config.json` (new key `dependabot_files`) and the branch
  names in `.claude/guard.conf`. `/dev-brain:save` runs them from the plugin root; the template
  backend gate runs the pinned plugin's release tests and `release_config.py --check`.

Template CI:

- `backend-ci.yml` fetches and verifies the pinned plugin right after checkout, so backend tests
  can load the plugin through `DEV_BRAIN_ROOT`; the Gate has a `dev-brain fetch` row.
  `BACKEND_RE` gains `.claude/settings.json` and `.github/scripts/plan-lint-ci.sh`.
- `locked-core.yml` (#1990 G3, G5, G6, G8): a decide step computes what the PR needs; the plugin
  is fetched only when Plan lint or the guard self-tests will run; the hook suite runs only when
  the pin file changed (`DEV_BRAIN_HOOK_SUITE`, read by `plan-lint-ci.sh guards`); a
  `guard-extra-steps` keep block holds a project's own steps; the `LOCKED_RE` comment states its
  real relation to the `guard.conf` keys.
- `merge-gates.md` takes the consumer's generic rewordings (`<plugin root>/`, the
  `GUARD_MUST_PASS` wording, `dev-brain:security-reviewer`); `CLAUDE.core.md` writes
  `<plugin root>/` too, since neither file is a plugin file.
- `template/` and `hooks/guard.conf.example` no longer name the origin app: a lesson there cites
  "(origin project bug-N)", and a self-test runs the grep.

Guards and hooks:

- **Protected directories cover any file name** (#1990 S1): the edit hook matches a path and its
  parent directories, so a file whose name has a space or a quote needs approval, with an
  unchanged v0.1.3 conf too. New optional keys `GUARD_APPROVAL_DIRS` and
  `GUARD_APPROVAL_DIR_ROOTS` replace the hand-written directory EREs; an app-relative directory
  matches bare only, so another component's `tests/e2e` is no longer locked (G7). `cp`/`mv` onto
  a quoted path with a space is denied.
- The Stop hook treats an environment directory holding only dot-entry caches (a `node_modules`
  with only `.vite`) as not installed, never links over it, and skips the lint with a notice
  when the linter binary does not resolve instead of reporting a lint failure.

Commands:

- `audit`, `sync-plan`, `start` and `autoloop` launch the project's own
  `.claude/agents/schema-guard.md` when it exists (#1992 J1); `security-reviewer` and
  `autopilot-task` stay the plugin's.
- `find-next`, `start` and `save` name the `plan-templates` skill path wherever they cite a
  template file.
- The command pins (`autopilot-pins.sh`) pass against a consumer whose `CLAUDE.md` core is the
  synced template (merge rule naming `/dev-brain:autopilot`; lessons P32/P33 pinned in the
  plugin's `LESSONS.md`), and dev-brain's CI runs them that way (`test-sync-brain.sh`).

Before the first sync, a consumer:

1. runs `sync-brain.sh --check` and wraps its project values in the keep blocks it names (exit 4
   lists the files with none), and adds the two `CLAUDE.md` core markers;
2. adds `.claude/settings.json` and `.github/scripts/plan-lint-ci.sh` to its `BACKEND_RE`;
3. adds `dependabot_files` to `scripts/release/release.config.json` and deletes its own copies of
   the release scripts and their tests;
4. may move its hand-written directory EREs to `GUARD_APPROVAL_DIRS` /
   `GUARD_APPROVAL_DIR_ROOTS` (`check-conf.sh` prints a note until it does);
5. moves any extra step of its Guard self-tests job into `guard-extra-steps`.

## v0.1.3

`dc32b09266b51f741637bbecb0e186e330469969`. From the IELTS reviews of #1986, round 2 (batch-2026-12-02).

- **Blocking fix.** The synced self-test `test-plan-lint-ci.sh` inherited the job-level
  `DEV_BRAIN_ROOT` in one case and turned IELTS's required Guard self-tests red (run
  46963206100). Every invocation now clears `DEV_BRAIN_ROOT` and `GITHUB_ENV` unless the case
  sets them, and dev-brain's CI runs the self-test a second time with both exported, exactly as
  a consumer's job does.
- The self-test is RED (SKIP, exit 1) outside dev-brain when it has no plugin to test against,
  never `pass=0 fail=0`.
- The hook suite runs once per guarded PR: the self-test's stand-in repository carries a stub
  `run-all.sh`, so `plan-lint-ci.sh guards` is the only run in a consumer (dev-brain's own CI
  runs it in the Hook self-tests job). The self-test went from four minutes to under one.
- `autopilot-pins.sh` runs its config readers under `python3 -I`, with a planted-`json.py` case.
- `locked-core.yml`: Plan lint and Guard self-tests run with
  `if: always() && steps.fetch.outcome == 'success'`, so one failure does not hide the next; the
  "Name the failed step" step covers the checkout and cancelled or timed-out steps and never
  prints "all passed" in a failing job.
- `on-pre-bash.sh` also denies the GraphQL `mergeBranch` mutation.
- `GUARD_LOCKED_BASENAMES_ERE` (example and fixture) lists the deploy-time test directory as an
  app-relative path, so `cp /tmp/x tests/e2e/a.spec.ts` from inside the app needs approval too.

## v0.1.2

`62effd0d4453703c2ed35fcbccd9b8237a57a800`. Hardening of the consumer CI script `template/.github/scripts/plan-lint-ci.sh` and of
`template/.github/workflows/locked-core.yml`, from the IELTS reviews of its first pin PR (#1986).

- **Provenance.** After the SHA check the script fetches dev-brain's `main` and requires the pin
  to be an ancestor of it. A fetch by SHA from the upstream URL also serves commits that exist
  only on a fork or a pull-request ref, so a verified SHA alone could be unreviewed code. A pin
  off `main` is RED. **A pin bump in a consumer must point at a commit on `main`.**
- **Source check.** The marketplace entry must say `source.source: "github"`,
  `source.repo: "grace188031/dev-brain"` and `autoUpdate: false` (derived from the URL the
  script fetches from), so CI never certifies one source while Claude Code installs another.
- **Retry.** Each fetch is tried up to three times with a short backoff; the script still fails
  closed after the last try.
- **Generator helper.** An empty or crashed helper is RED, never an empty loop that skips the
  generated-doc checks; the helper runs under `python3 -I`, so a planted `json.py` at the
  consumer root is not imported.
- **No local side effects.** No `git config --global` (a missing identity is supplied through
  `GIT_AUTHOR_*` / `GIT_COMMITTER_*`); `chmod` only inside the script's own temporary clone,
  never on a `DEV_BRAIN_ROOT` checkout.
- **One fetch per job.** New `fetch` mode: verifies once and appends `DEV_BRAIN_ROOT=<dir>` to
  `$GITHUB_ENV`; later `guards` / `plans` steps reuse it.
- **Self-test** `.github/scripts/tests/test-plan-lint-ci.sh` is synced into consumers and runs
  there without network, covering every fail-closed path.
- **locked-core.yml.** A `guard-tests` keep block for the project's own extra self-tests; the
  pinned plugin is fetched and checked before any project-owned code runs; the final error names
  the step that failed.

## v0.1.1

`780643af1a76c94e065742612887a22341eb6bae`. Board hook (PostToolUse Edit|Write, best effort),
no hook file names in synced consumer files (plus a contract test), pinned-SHA consumer CI fetch
with no token, public-repo preparation (history scan, README note).

## v0.1.0

First release: hooks with self-tests, commands, agents, skills, plan tools, doc generators,
sync-brain and `/promote-lesson`, extracted from the IELTS repository (story-53-4 step 3).
