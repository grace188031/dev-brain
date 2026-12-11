# Contributing to dev-brain

dev-brain is loaded by many projects, so nothing in it may name one project.
This file is the generalisation contract every moved or new component follows.
A CI test (`hooks/tests/test-conf.sh`, "no app-specific path") greps the plugin
for the forbidden literals.

## Where a project's own values live

| Value | Where the consumer sets it | How plugin code reads it |
|---|---|---|
| Protected, default and integration branches, release tags, locked files, review label, PR caps, required CI rows, stop-hook components | `.claude/guard.conf` | hooks: `guard_load_conf`; prose: name the key |
| The plan.json files, board options, generator inputs (schema file, API app dir, generated docs) | `plan_sync/board.config.json` | Python tools: `load_config()`; prose: name the key |
| Release components (their paths and version files), the changelog, the review record, the Dependabot manifests and lockfiles | `scripts/release/release.config.json` | the plugin's `scripts/release/*.py` (`release_config.load()`; keys in `scripts/release/release_config.py`; branches from `.claude/guard.conf`) |
| Docs that owe an update per path | `plan_sync/docs-impact.json` | consumer CI (`pr-body-check`) and `/dev-brain:save` |
| Workflows, always-on rules (`merge-gates.md`, `consoles.md`), the fail-closed check `.claude/scripts/brain-guard.sh` and its self-test `.claude/scripts/tests/test-brain-guard.sh`, the GitHub-side bootstrap `.github/scripts/bootstrap.sh` and its self-test, the CLAUDE.md core | the consumer repo, refreshed by `scripts/ci/sync-brain.sh` | not read by the plugin |
| The brain-guard hook registration, the plugin pin (`extraKnownMarketplaces.dev-brain`) and `enabledPlugins` | the consumer's `.claude/settings.json`, copied by hand once from `template/.claude/settings.example.json` (not synced) | the pin by consumer CI (`plan-lint-ci.sh`); the hooks by Claude Code |

`plan_sync/` is this toolkit's documentation directory, like `.claude/`: it is a
convention, not an app path, and `app-template` ships it.

## Writing rules for commands, agents and skills

1. **Plugin files by `${CLAUDE_PLUGIN_ROOT}`.** Claude Code substitutes it in
   command, agent and skill Markdown. `bash ${CLAUDE_PLUGIN_ROOT}/scripts/ci/wait-green.sh <pr>`,
   `python3 ${CLAUDE_PLUGIN_ROOT}/scripts/plan_lint.py`, `${CLAUDE_PLUGIN_ROOT}/hooks/tests/run-all.sh`,
   `${CLAUDE_PLUGIN_ROOT}/skills/plan-templates/STORY_TEMPLATE.md`. Never `scripts/ci/wait-green.sh`,
   `.claude/hooks/...`, `plan_sync/ops/scripts/...`, `scripts/plan_board.py`, `scripts/docs/...`.
2. **Commands are namespaced.** A command refers to another as `/dev-brain:<name>`
   (`/dev-brain:save`, `/dev-brain:autopilot`). `/code-review` is Claude Code's own and stays bare.
3. **Rules became skills.** `.claude/rules/ci.md` is now "the `ci` skill" (`${CLAUDE_PLUGIN_ROOT}/skills/ci/SKILL.md`);
   same for `tests`, `backend`, `frontend`, `monitoring`, `plan-docs`, `schema`. `merge-gates.md` and
   `consoles.md` stay `.claude/rules/` in the consumer. A project's own rules (`report-quality.md`,
   `scoring.md`) are "the project's `.claude/rules/`".
4. **Branches by role.** Write `staging` for the integration branch and `main` for the default
   branch, and say once near the top of the file: "Branch names here are the conventional ones;
   the project's are `GUARD_INTEGRATION_BRANCH` and `GUARD_DEFAULT_BRANCH` in `.claude/guard.conf`."
   The review label is `security-reviewed` the same way (`GUARD_REVIEW_LABEL`).
5. **Plans by configuration.** `backend/backend_plan/plan.json` becomes "each plan.json listed in
   `plan_sync/board.config.json` `plans`"; `backend/backend_plan/stories/x.md` becomes
   "`<plan dir>/stories/x.md`" where the plan dir is the directory of that plan.json. Component
   names (`backend`, `frontend`, `root`) are the `component` values of that list and the
   `GUARD_STOP_COMPONENT` names.
6. **Components by configuration.** `frontend/app` and `backend/apps/python-api` become "the
   component's directory (`GUARD_STOP_<name>_DIR`)"; `pnpm quality`, `pytest -q`, `uv run --no-sync mypy app/`
   become "the component's gate commands (`GUARD_STOP_<name>_GATES`)". A concrete command may stay
   as an example when marked "for example".
7. **No vendor or domain as fact.** Stripe, Neon, Vercel, Railway, Sentry, Auth.js, Prisma,
   SQLAlchemy, Aikido, IELTS, learners, scoring, bands: write the role instead ("the payment
   webhook", "the hosting console", "the error tracker", "the schema source of truth and its
   mirrors"). A vendor name may appear only inside "for example (...)".
8. **Provenance stays, identifiers go.** A lesson keeps its rationale and may cite its origin as
   "(IELTS #1929 review)" or "(IELTS bug-617)". In `template/` and `hooks/guard.conf.example`
   (files that land in or are copied by a consumer) the origin is cited without the app's name, as
   "(origin project #1929 review)" or "(origin project bug-617)" (`test-literals.sh` section 9). No hostname, URL of a private resource, account or
   org id, connection string, email address, or learner data. The Neon org id, the Artifact URL
   and the alert addresses never enter this repository.
9. **No tokens.** No credential in any file, example or workflow. The repository is public, so
   the plugin is fetched with no token (consumer CI's `plan-lint-ci.sh` included).
10. **Only the IELTS repo is read, never written.** When porting from `~/tools/ielts_auto_loop_prod_monoplan`,
    `cat` is the only operation on it.

## Writing rules for Python tools

- stdlib only, Python 3.9+; `#!/usr/bin/env python3`.
- `--root` defaults to the git top level of the current directory (`git rev-parse --show-toplevel`),
  never to a path relative to the script: the script lives in the plugin, the data in the consumer.
- `--config` defaults to `<root>/plan_sync/board.config.json`; `load_config()` from `scripts/devbrain_config.py`
  returns the plans, the board options and the `generators` block with documented defaults.
- The schema and templates are the plugin's: `Path(__file__).resolve().parent.parent / "skills" / "plan-templates"`.
- Tests live in `scripts/tests/`, build throwaway consumer repos under a temp dir with their own
  `board.config.json`, and run with `python3 -m unittest discover -s scripts/tests`.
- The release scripts follow the same rules with their own config: `--config` defaults to
  `<root>/scripts/release/release.config.json` (read by `scripts/release/release_config.py`, a
  missing file or key is exit 2 naming it), the branch names come from the consumer's
  `.claude/guard.conf`, and their tests (`scripts/release/tests/`, `python3 -m unittest discover
  -s scripts/release/tests`) build throwaway consumers with their own config, guard.conf and a stub `gh`.

## Cutting a release

1. One release commit bumps `.claude-plugin/plugin.json` `version`, `DEV_BRAIN_VERSION` in
   `hooks/guard.conf.example` and in `hooks/tests/fixtures/guard.conf` (a test requires the
   example's value to equal `plugin.json`'s), and `CHANGELOG.md`.
2. Before tagging, run the consumer job shape against a scratch consumer synced from
   `template/` and pinned to the candidate, with `DEV_BRAIN_URL` pointing at a local clone that
   carries the candidate tag.
3. Put the annotated tag `v<version>` on exactly the merge commit on `main` that carries that
   version. Consumers' CI requires the tag to name the pinned commit.
4. Never move a tag. A wrong release is answered by the next patch release.
5. Publish a GitHub Release for the tag, with the version's `CHANGELOG.md` entry as its notes:
   `gh release create v<version> --verify-tag --title v<version> --notes-file <entry>`. The
   Release is a notes page for people (watchers are notified, and a pin-bump PR can link it);
   Claude Code and consumers' CI read the tag and `plugin.json`, never the Release.

Lessons released into `main` (see "Releasing a lesson batch" below) reach the apps only with the
next version cut this way and each app's own pin bump. Releasing a lesson batch is not a version
release.

## Sending a lesson from an app

Lessons do not go straight into `main`. The design is in `docs/adr/0007-lessons-land-on-staging-and-release-in-reviewed-batches.md`
and `docs/adr/0008-lesson-gate-and-batch-check.md`.

1. In the app, `/dev-brain:promote-lesson` (or `/dev-brain:save` Step 11a after a merge) checks
   each lesson (the shape and secret scan, the Lesson gate's text rules, the duplicate check
   against dev-brain's `staging`) and drops the ones that fail, each with its reason.
2. It asks once, showing everything that will leave. The repository is public: a lesson is
   published as soon as its branch is pushed here, merged or not.
3. On a yes it opens one PR into `staging` with one commit that appends 1 to 10 rows to
   `skills/lessons/LESSONS.md`, from the contributor's own `gh` session (this needs write
   access to this repository). A draft check, when one was written, goes in a separate PR into
   `main` for the maintainer's review.
4. The agent never merges and never turns on auto-merge, and nobody types a merge command.
   When the required check "Lesson gate" passes with the lesson-only rule, the workflow's
   second job, "Lesson auto-merge", merges the PR into `staging` itself, with a merge commit of
   exactly the commit the gate judged (ADR 0009,
   `docs/adr/0009-dev-brain-merges-lesson-prs-itself.md`). No maintainer action is needed.
   It merges only a PR from a `lesson/...` branch of this repository opened by someone with
   write access, never a fork, and only while `staging` is still the commit the gate read.
   A sync PR and a retract PR are never merged by it: a person merges them. When a lesson PR
   stays open after its "Lesson gate" check passed, look at the "Lesson auto-merge" job on the
   PR page:
   - **Red:** its log's `Not merged: ...` line says why. "staging moved after the gate judged
     this PR" is handled like the gate's "staging has moved" below. "main moved" means a new
     gate run is needed: edit the PR's title, or close and reopen it.
   - **Red on a transient error** ("could not read ...", or GitHub refused with HTTP 5xx), or
     **cancelled** (grey: GitHub cancels a pending merge job when a third one queues behind it):
     "Re-run failed jobs" on the run re-runs it. That is safe, because the job re-reads every ref
     live and merges only the commit the gate judged.
   - **Skipped** under a green gate: the PR is a draft (mark it ready for review; that runs the
     gate again), or its branch is not a `lesson/...` branch of this repository (a person merges
     it, or it is sent again with `/dev-brain:promote-lesson`).

   A red "Lesson auto-merge" job turns the whole workflow run red, and GitHub's failed-run email
   goes out, while the required check "Lesson gate" stays green. That is expected, not a
   failure of the gate.
   A lesson PR that was already open when the auto-merge reached `main` gets no new event by
   itself: edit its title, or close and reopen it, to run the gate and the job.
   Apps on v0.1.10 still print a `gh pr merge ... --auto ...` line. Do not type it when "Lesson
   auto-merge" is red. On a PR the job refused because `staging` moved, the gate's check is
   still green from the stale verdict, and gh would merge it at once. The repository's "Allow
   auto-merge" setting does not prevent that: gh merges a PR that is already mergeable directly, even with `--auto` (gh's `pr merge`: auto-merge is used only when the PR is not immediately mergeable).

The Lesson gate (`scripts/lesson_gate.py`; its docstring is the full rule set) refuses a PR
into `staging` unless it is exactly one commit on the current `staging` tip that either only
appends rows or only removes candidate rows, or its head is on `main` (a sync). For appended rows
it refuses, among other things:

- any other file in the commit, a draft check included;
- a head that lacks any row of `main`'s lessons file, byte for byte (a `staging` behind `main`
  is synced first);
- more than 10 rows, a row over 1,500 characters, or a character outside printable ASCII and
  `§`;
- a row that is not at the end of an existing lessons table, has the wrong number of cells, or
  does not take the next id;
- text that renders as something other than itself: HTML, a link, a character reference, a `$`,
  or a backslash outside a code span (except `\|`);
- anything the shape check or gitleaks finds, in the rows, the commit message or the PR title;
- a duplicate of a lesson already on `staging` or in an older open lesson PR.

When the gate says "staging has moved", another lesson PR merged first: close the refused PR
and run `/dev-brain:promote-lesson` again. Any other refused or conflicted lesson PR is closed
the same way before its lessons are sent again.

## Releasing a lesson batch

Lessons wait on `staging` until the maintainer releases them into `main`. Branch names here are
dev-brain's own.

1. **The issue.** Once a day `.github/workflows/lesson-batch-notice.yml` compares `staging`
   with the commit where it forked from `main`. When 15 new rows wait, when the oldest has
   waited 14 days since it merged into `staging`, or when `staging` changes the lessons file in
   any other way, it opens one issue "Lesson batch ready for review" (or updates the open one)
   with the batch summary. It closes the issue when nothing is due any more, and with "Batch
   released." once `staging` holds nothing of its own. An issue you close by hand is not
   reopened for the same `staging` commit; the next lesson that lands opens a new one. You may
   also release a batch before the issue asks. The notice is a scheduled run: lessons merged
   by the "Lesson auto-merge" job count the same as any other, from the date of the merge
   commit GitHub wrote.
2. **If the issue says the comparison is irregular** ("Staging changes the lessons file in a
   way that is not only new rows ... This needs a person now"), do not release yet. The notice
   compares `staging` with the commit where it forked from `main`, not with `main` itself. The
   issue lists the lines that are not counted new rows. Find the commits that brought them
   first: `git fetch origin && git log --first-parent -p origin/staging -- skills/lessons/LESSONS.md`.
   - Two new rows with one id, or a candidate row that should not ship: remove the candidate
     rows with a retract PR (step 5).
   - A row `staging` started from that the issue names as missing or different: `staging`
     itself changed a row it started from, which no PR the gate passed can do. Only when the
     commit you found is `main`'s own edit copied onto `staging` by hand is a sync (step 3) the
     answer. Otherwise treat it as the next case.
   - Anything that reached `staging` outside the gate, or that you cannot explain: stop and find
     out how it got there. It is already public; do not carry it into `main`, and do not use the
     maintainer-edit label to let it through ("Editing released rows or prose" below).
3. **Sync `main` into `staging` first** when `git log --oneline origin/staging..origin/main`
   prints anything (the issue also says "staging does not contain main's latest commit"). `main`
   requires branches to be up to date, so a release PR from a `staging` that lacks `main`'s
   commits cannot merge. Open a PR whose head is `main` itself:
   `gh pr create --repo <owner>/dev-brain --base staging --head main --title "Sync main into staging" --body "Sync."`.
   The Lesson gate passes it (rule SYNC); the "Lesson auto-merge" job never merges a sync. Merge
   it yourself with a merge commit, never squash or rebase,
   and never by a local merge pushed by hand: GitHub's merge commit keeps `staging` as its first
   parent, and the notice dates each row from that first-parent history. When the sync
   conflicts because `main` gave a candidate's id to another row, retract the candidate
   (step 5), sync, and ask its author to send the lesson again: it gets the next id. Never use
   GitHub's "Update branch" button on the release PR: it tries to push a merge of `main`
   straight onto `staging`, outside any PR.
4. **Open the release PR** from `staging` into `main`:
   `gh pr create --repo <owner>/dev-brain --base main --head staging --title "Release lesson batch <YYYY-MM-DD>" --body "Lesson batch."`.
   CI runs on it like any PR into `main`. Its "Python tools" job runs the batch check
   (`scripts/lesson_batch.py --check`) and writes the batch summary to that job's summary page.
   Never enable auto-merge on a release PR.
5. **Read the summary, and note which `staging` commit it is for.** The release PR's head is
   the live `staging` branch: any lesson PR that merges into `staging` while the release PR is
   open joins the batch, and CI runs again and writes a new summary. **A lesson merged by the
   "Lesson auto-merge" job does not start that run by itself:** the job merges with the
   built-in token, and GitHub starts no workflow run for an event that token caused, except
   that a pull request update it caused creates runs that wait for approval. So the release
   PR's checks for its new head either wait ("Approve workflows to run" in the PR's merge box:
   approve them, as a person with write access) or are missing. If no run for the new head
   appears, close the release PR and reopen it (`gh pr close <n> --repo <owner>/dev-brain`, then
   `gh pr reopen <n> --repo <owner>/dev-brain`): your `reopened` event starts CI on the current
   head. Re-running an earlier run does not help, because a re-run uses the commit of its
   original event. Until a run on the new head passes, the release PR cannot merge (its
   required checks are missing), and step 7 merges only the commit you read, so nothing is
   released unread. So before reading, note the
   `staging` commit the run judged:
   `gh run view <run id> --repo <owner>/dev-brain --json headSha --jq .headSha` (the run id is in
   the run's URL), and check that it equals `gh pr view <n> --repo <owner>/dev-brain --json headRefOid --jq .headRefOid`
   (when it does not, `staging` has moved and a newer run holds the summary to read).
   The summary's own "head" line names GitHub's test merge of that commit with `main`, not the
   `staging` commit, so use the run's head commit. Then read the summary on the job's summary
   page. It names the base and head commits first, then gives the totals by section, then
   "Needs your eyes" (each row a risk rule flagged, with its reasons: a security section, a
   "what prevents it now" cell that starts with `doctrine`, risky wording, a near match to
   another row, or an origin never seen before), then the rows with no automatic flag,
   collapsed, the counts per origin, and every row in full beside its nearest released row.
   Read every row in the first list, and open the collapsed list too.
   - **To accept a row**, do nothing: it ships with the batch.
   - **To drop a row**, remove it from `staging` with a retract PR: a branch off
     `origin/staging` with one commit that removes 1 to 10 whole candidate rows from
     `skills/lessons/LESSONS.md` and changes nothing else, then a PR into `staging`. The commit
     message and the PR title must pass the gate's MESSAGE rule (not empty, printable ASCII and
     `§` only, no email address except Claude Code's `Co-Authored-By` trailer, nothing the
     shape check finds). The gate passes it (rule RETRACT); the "Lesson auto-merge" job never
     merges a retract, so merge it yourself with a merge commit once the gate is green
     (`gh pr merge <n> --repo <owner>/dev-brain --merge --match-head-commit <its head sha>`). Your
     merge starts the release PR's CI as usual. The release PR's head is
     `staging`, so it picks up the change and CI writes a new summary: note its `staging` commit
     and read it again. When the removed row held the highest id of its prefix, the next lesson
     PR takes that id again (the gate counts the ids on `staging` and `main`); otherwise the id
     stays a gap, which the batch check passes with a note. The row stays in git history.
   - **To reword a row**, drop it and ask its author to send it again, or release it and change
     it later on `main` ("Editing released rows or prose" below).
6. **What the batch check requires.** It passes a change that only inserts rows: every
   released row stays byte for byte and in order, no prose line changes, each new row passes the
   gate's row rules, no two rows share an id, new ids rise above `main`'s, no new row duplicates
   another, the shape check and the pinned gitleaks find nothing, and the batch holds at most
   100 rows. CI also fails on a summary over 900 KiB, which GitHub would drop: split the batch
   with retract PRs. A change that leaves the lessons file alone passes. A refusal under rule
   RELEASED or PROSE on a release PR means something reached `staging` outside the gate: that is
   the irregular case of step 2. Stop; never add the maintainer-edit label to a release PR.
7. **Merge only the `staging` commit you read**, once every required check is green, with a
   merge commit so each lesson's own commit stays in `main`'s history:
   `gh pr merge <n> --repo <owner>/dev-brain --merge --match-head-commit <the staging commit from step 5>`.
   If it refuses because the head moved, `staging` moved after you read: go back to step 5 and
   read the new summary first. If `main` moved since step 3, the up-to-date rule blocks the
   merge: repeat step 3, which moves `staging` and so gives a new summary to read (step 5). The
   release PR is one merge into `main` for the every-10-merges count below.
8. **Sync `main` back into `staging`** as in step 3, so `staging` holds the release's merge
   commit and the next release PR starts up to date. The notice closes the issue with "Batch
   released." on its next run after the release merge, sync or not, once `staging` holds no
   lesson change of its own.
9. **Ship to the apps** with the next version release ("Cutting a release" above). Until the
   apps bump their pins, the session-start line in an app counts the released lessons as not in
   the loaded release, and `/dev-brain:promote-lesson --sweep` lists none of them as still to
   send.

**When a scheduled run is red.** A red run opens no issue; GitHub's failed-run email is the
only signal, and an open notice issue keeps its last content. Read the run's log. The script
stops on purpose when the lessons file at either tip cannot be read, when `main` and `staging`
have no common commit, and when they have several merge bases ("sync main into staging by pull
request": step 3). Fix the cause, then run the workflow by hand from `main`
(`gh workflow run lesson-batch-notice.yml --repo <owner>/dev-brain --ref main`). GitHub also
turns a scheduled workflow off after 60 days without activity in the repository; turn it on
again from the Actions tab.

## Editing released rows or prose (a normal PR into main, never a release PR from staging)

A released row or the lessons file's prose is changed only in a normal PR from a branch into
`main`, never through `staging`. Without help the batch check refuses such a change (rule
RELEASED or PROSE). The label `lessons-maintainer-edit` lets it pass: every changed, removed,
moved or added line is then listed old and new, in the check's output and in a maintainer-edit
section at the top of the summary, and every other rule still holds.

The label does not exist yet. Create it once:
`gh label create lessons-maintainer-edit --repo <owner>/dev-brain --description "A deliberate edit of released lesson rows or prose"`.

Anyone with write or triage access to the repository can add a label. The label records the
maintainer's read by convention; nothing enforces who adds it. The check counts it only when it
was added after the CI run was created:

1. Read the change in full first, in the PR's "Files changed" diff.
2. Add the label to the PR.
3. Re-run the failed "Python tools" job. A re-run keeps the run's creation time, so the label
   is now later than it.
4. Read the maintainer-edit section of the new summary: it lists every line the edit changes.
5. Any later push, or an edit of the PR's title, body or base, starts a new run, created after
   the label, which refuses it. Remove the label, read the new change, add the label again, and
   re-run.

A RELEASED or PROSE refusal on a release PR from `staging` is not a case for the label: see
step 6 of "Releasing a lesson batch".

## The every-10-merges batch review

This repository follows the rule it gives its consumers (`template/.claude/rules/merge-gates.md`,
the batch review; user ruling 2026-12-04), on `main`:

- Before each merge into `main`, count the merges since the last record:
  `git log --first-parent --merges --oneline <C>..origin/main`, where `<C>` is the commit that
  ADDED the newest `reviews/batch-*.md`
  (`git log --diff-filter=A --format=%H -1 origin/main -- 'reviews/batch-*.md'`; a later edit of
  a record does not reset the count). If that command prints nothing there is no record yet:
  never run the count with an empty `<C>` (`..origin/main` would count nothing); the first
  record is `reviews/batch-2026-12-04.md`, added by the v0.1.7 release, and until it is on
  `main` every merge counts.
- Lesson PRs merged into `staging` are not counted: the count reads `main`'s first-parent
  history, where a lesson batch release (and its review of the batch summary, "Releasing a
  lesson batch" above) is one merge.
- At 10, pause merging and run the batch review before the next merge: `/code-review high` and a
  fresh `dev-brain:security-reviewer` over the combined diff since `<C>`, then one verifier that
  re-runs every reproduced input. Blocking findings are fixed (or verified false) in a PR of
  their own before merging resumes; the rest go to the user with a proposed owner each, as in
  the review-loop stop rule. The batch review
  runs at `/code-review high` and covers what classes A to C did not get at the PR: the per-PR review classes (`merge-gates.md` "Per-PR
  review classes", decided by `scripts/review_class.py`) give routine docs, tests and small app
  changes a lighter review or none, so cross-PR problems are caught here.
- The record is `reviews/batch-<YYYY-MM-DD>.md`: the range reviewed (`<C>..<head>`), the merges
  it covers with each one's review class, each finding with its disposition, and the suite counts on the reviewed head. It is
  committed in the PR that closes the review.
- A release review counts: when a release PR's security review, correctness review and verifier
  ran on the combined tree of everything since `<C>`, the release PR adds the record and the
  count restarts there. A release that bundles many branches in one merge is therefore reviewed
  at least as often as this rule asks.

## Checks before a PR

```
bash hooks/tests/run-all.sh
python3 -m unittest discover -s scripts/tests
python3 -m unittest discover -s scripts/release/tests
python3 scripts/plan_lint.py --root scripts/tests/fixtures/consumer      # TOTAL 0
for t in scripts/ci/tests/*.sh template/.github/scripts/test-*.sh template/.github/scripts/tests/*.sh; do bash "$t"; done
BRAIN_GUARD_SETTINGS=template/.claude/settings.example.json bash template/.claude/scripts/tests/test-brain-guard.sh
shellcheck -x -P SCRIPTDIR hooks/*.sh hooks/lib/*.sh hooks/tests/*.sh scripts/*.sh scripts/lib/*.sh scripts/ci/*.sh scripts/ci/tests/*.sh template/.github/scripts/*.sh template/.github/scripts/tests/*.sh template/.claude/scripts/*.sh template/.claude/scripts/tests/*.sh
bash template/.github/scripts/lint-shell.sh      # no pipe into a quiet grep under pipefail, no gh api || true
python3 -m venv /tmp/zz && /tmp/zz/bin/pip install --require-hashes --only-binary :all: -r .github/requirements-ci.txt
/tmp/zz/bin/zizmor --offline .github/workflows template/.github/workflows        # no findings, exit 0
/tmp/zz/bin/zizmor --offline scripts/ci/tests/fixtures/zizmor-bad.yml             # MUST fail (exit 11-14)
claude plugin validate .
```
