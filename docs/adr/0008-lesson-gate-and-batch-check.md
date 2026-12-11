# 0008. The Lesson gate, the batch check and the batch notice

**Status**: Accepted, amended by 0009 (the paragraph "Auto-merge is the user's line, not the agent's")
**Date**: 2026-12-09
**Decided**: the maintainer
**Replaces**: none

## Context

ADR 0007 lets a lesson land on the public `staging` branch with no maintainer action, and keeps
`main` behind a reviewed batch. That needs three mechanisms: a check that decides alone whether a
lesson PR may merge into `staging`, a check on the release PR from `staging` into `main`, and a
signal that tells the maintainer when a batch is waiting. Each one reads text that anyone with
write access, or anyone whose account was taken over, can write. None of them may hold a stored
credential (ADR 0002).

Options considered for the merge decision on `staging`:

- A `pull_request` workflow. It runs the workflow file of the PR's own merge commit, so a PR
  could rewrite the code that judges it.
- A `pull_request_target` workflow. It runs the workflow file of the default branch, `main`, so
  the PR cannot change its judge.
- An AI model that judges whether a lesson is worth sharing.

Options considered for release and for the signal:

- Release `staging` into `main` automatically once the checks pass.
- Release by hand after a batch review, with a scheduled job that says when a batch is due.
- A bot account or a stored token that merges, labels or comments.

## Decision

**The Lesson gate.** `.github/workflows/lesson-gate.yml` runs on `pull_request_target` for PRs
into `staging` and is the required check "Lesson gate" there. It checks out `main` and verifies
that the checked-out commit is on `main`; it fetches the PR head and `staging` as git objects
only, never checking out or running anything from the PR; its token can only read; it uses no
secret. `main`'s copy of `scripts/lesson_gate.py` then decides, and its docstring is the full
rule set. In short, it passes only:

- a sync: the PR head is `main` or one of its ancestors (rule SYNC);
- one commit on the `staging` tip that only appends 1 to 10 rows to
  `skills/lessons/LESSONS.md` (rule LESSON-ONLY), where every released row of `main` is still
  there byte for byte, each row has the next id, sits at the end of an existing lessons table,
  is at most 1,500 characters of ASCII plus `§`, hides no text (no HTML, link, character
  reference, `$` or stray backslash outside a code span), passes the shape check, and is not a
  duplicate of a lesson on `staging` or of one in an older open lesson PR;
- one commit on the `staging` tip that only removes whole candidate rows, rows that never
  reached `main` (rule RETRACT).

The commit may carry only the tree, parent, author, committer and signature headers; its message
and the PR title are held to the same character rules and scanned too; and the workflow runs
gitleaks over every text the verdict covered. Any other path
in the commit is refused; a draft check under `checks/drafts/` is refused as code that needs the
maintainer's review.

`lesson-gate.yml` is meant to be the only workflow in this repository that uses
`pull_request_target`.
That trigger runs with the base repository's context on a PR's input, so each extra workflow
using it would be one more place where that input meets a token. The whole file is pinned by its
sha256 in `scripts/ci/tests/test-literals.sh` section 11, and section 11b fails if any other
workflow on `main` or in the template mentions "lesson gate", because GitHub matches a required
check by its name.

**Auto-merge is the user's line, not the agent's.** The guard hook denies an agent's
`gh pr merge`, `--auto` included, without a GREEN marker for that PR. An exception for the
throwaway clone in which `/dev-brain:promote-lesson` works could not be tied to this repository
(review of PR #46; `hooks/tests/test-pre-bash.sh`), so there is none. The command prints one
`gh pr merge <n> --auto --merge --match-head-commit <sha>` line, and the user types it. Merging
is then GitHub's, once the required "Lesson gate" check passes.

**The batch check.** `ci.yml`'s "Python tools" job, a required check on `main`, runs
`scripts/lesson_batch.py --check` and `--summary` on every PR into `main`. It judges the whole
change to the lessons file at once, because the gate judged each lesson PR against the `staging`
tip of its moment and two verdicts made in parallel can leave a duplicate or a clashing id. It
passes a change that only inserts rows (released rows and prose unchanged, the gate's row rules
on each new row, ids above `main`'s, no duplicate, a clean shape check and gitleaks scan, at
most 100 rows), and writes a summary with the risky rows first. An edit of released rows or
prose passes only with the `lessons-maintainer-edit` label added after the CI run was created
in a normal PR into `main`, never in a release PR from `staging` (CONTRIBUTING.md, "Editing
released rows or prose"). Anyone with write or triage access can add a label, so the label
records the maintainer's read by convention, not by enforcement. The check runs the PR's own
copy of the script, so it guards against mistakes and stale verdicts; the maintainer's reading
of the summary is the control. By rule only the maintainer opens and merges a release PR; no
GitHub setting enforces it (`main` requires status checks, not a review), so anyone with write
access could, and write access is given only to people trusted with that.

**The batch notice.** `.github/workflows/lesson-batch-notice.yml` runs once a day, and by hand
from `main` only. It has no pull request trigger, so no PR can start it. Its token can read
contents and write issues, and only its last step, which runs `gh` and no Python, holds that
token. It fetches `staging` as git objects and never checks it out; `main`'s
`scripts/lesson_notice.py` reads them. It opens or updates one issue, "Lesson batch ready for
review", when 15 new rows wait, when the oldest has waited 14 days since GitHub merged it into
`staging`, or when `staging` changes the lessons file in any other way (irregular); otherwise it
closes that issue. A red run opens no issue: GitHub's failed-run email is the signal.

15 rows and 14 days keep a batch small enough to read row by row in one sitting, far below the
batch check's 100-row cap, and keep a contributor's wait for a release bounded. The dates come
from the merge commit GitHub wrote, never from a date the contributor wrote.

**Repository settings this design relies on**, set by the maintainer and read back through
the API except where noted:

- `staging` is protected: a PR is required, "Lesson gate" is a required check, and the rules
  apply to administrators too.
- `main` is protected with six required checks, branches must be up to date, and the rules
  apply to administrators too. No pull request review is required.
- Force pushes and deletions are off on both branches.
- The Actions policy allows `pull_request_target` only for `.github/workflows/lesson-gate.yml`.
  The maintainer set this in GitHub's web settings, and it could NOT be read back through the
  API. What backs it in the repository: the required check "zizmor (workflow security)" runs
  zizmor over `.github/workflows/` on every PR, and zizmor's `dangerous-triggers` audit reports
  a workflow that uses `pull_request_target`. `lesson-gate.yml` carries the only inline
  `zizmor: ignore[dangerous-triggers]` comment. That is a guard against mistakes: a PR could
  add the same comment to its own workflow, which the PR's review must catch.
- Auto-merge is allowed on the repository.
- A tag ruleset protects `refs/tags/v*`.
- No token, bot account or stored credential is used anywhere: contributors use their own `gh`
  session, and workflows use the built-in token.

GitHub disables a scheduled workflow after 60 days without activity in the repository, so the
notice can stop on its own; it is re-enabled from the Actions tab.

## Consequences

- A lesson PR merges into `staging` without a person, and the code that decides is always
  `main`'s.
- **Contained, not prevented.** Someone with write access, or a contributor whose account was
  taken over, can submit a hostile row, and it lands on public `staging`. The gate is a control
  against mistakes and against people without write access, not against a malicious writer:
  such a writer could add a workflow with a job of the same name. In the live experiment of
  2026-12-09 a PR's own passing job of that name left the PR blocked while the real gate's run
  failed or was cancelled; that is one observation, not a guarantee. What contains a hostile
  row: the lesson-only rule (a row of text in one file, never code), the risk list at the top of
  the batch summary, the maintainer's batch review, and the apps, which pin release commits on
  `main` only.
- A gate that does not run blocks every merge into `staging`; it never lets one through.
- `staging` is public: a hostile or mistaken row is published there until it is retracted, and
  stays in git history after that.
- The maintainer must act on the notice. A batch that is never released never reaches the apps.
- Rejected: an AI judge of a lesson's worth (its verdict could be argued with by the very text
  it reads, and the maintainer's review judges worth); automatic release into `main` (it would
  remove the only review before the apps); a bot token or bot account (ADR 0002).
