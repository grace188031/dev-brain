# 0007. Lessons land on public staging after automatic checks, and reach main only in a batch the maintainer reviews

**Status**: Accepted, amended by 0009 (who merges a lesson PR)
**Date**: 2026-12-09
**Decided**: the maintainer
**Replaces**: 0004

## Context

ADR 0004 sent each lesson to this repository as its own pull request into `main`, after one
yes from its author, and the maintainer reviewed every such PR before it merged. That kept two
promises: nothing leaves a project without the author's yes, and nothing reaches the apps
without review. It also cost one maintainer review per lesson, and a lesson waited until that
review happened.

Two facts did not change. The repository is public, so a lesson is public the moment its commit
is pushed here, whatever branch it is on and whether or not it is ever merged. And the apps read
lessons only from a release commit on `main` (ADR 0001), never from another branch.

Options considered:

- Keep one reviewed PR into `main` per lesson (ADR 0004).
- Let lessons land on `main` automatically after checks.
- Let lessons land on a public `staging` branch automatically after checks, and have the
  maintainer review them in batches before anything moves from `staging` to `main`.

## Decision

The author's one yes stays. `/dev-brain:promote-lesson` (`commands/promote-lesson.md`) checks
each lesson first (the shape and secret scan, the Lesson gate's own text rules from
`scripts/lesson_gate.py`, and the duplicate check, all run through `scripts/lessons_check.py`),
then asks once for everything that will leave, before
anything is committed or pushed. One run carries 1 to 10 lessons and opens one pull request,
with one commit, into this repository's `staging` branch. `/dev-brain:save` Step 11a
(`commands/save.md`) sends a merged PR's lessons through the same command with the same single
question. The nickname rules of ADR 0004 are unchanged: with `GUARD_PROJECT_NICKNAME` set, the
PR names the nickname and the date instead of the repository, path, line or PR number, and the
lesson line itself is published verbatim either way.

On `staging` a lesson lands with no maintainer action. The required check "Lesson gate"
(`.github/workflows/lesson-gate.yml`, running `scripts/lesson_gate.py`) passes only a PR that
appends lesson rows and nothing else, removes candidate rows, or syncs `main` into `staging`.
The PR merges when that check passes and auto-merge is on for it; the user turns auto-merge on
with the one line the command prints. A draft check, which is code, never goes to `staging`: it
goes in a separate PR into `main` for the maintainer's review and is never auto-merged.

By rule, only the maintainer opens and merges a release PR from `staging` into `main`. No
GitHub setting enforces that: `main` requires its status checks but no pull request review, so
anyone with write access could open and merge one, and write access is given only to people
trusted with that. A daily workflow
(`.github/workflows/lesson-batch-notice.yml`, `scripts/lesson_notice.py`) opens one issue when a
batch is due. The maintainer then opens a release PR from `staging` into `main`, reads the batch
summary that `scripts/lesson_batch.py` writes in CI, drops what should not ship, and merges. The
steps are in CONTRIBUTING.md, "Releasing a lesson batch". A lesson reaches an app only after that
merge, a version release of dev-brain, and the app's own pin bump (ADR 0001).

## Consequences

- The two promises of ADR 0004 still hold: nothing leaves a project without its author's yes,
  and nothing reaches an app without the maintainer's review. The second holds by rule and by
  who has write access, not by a GitHub setting (see above). What moved is the review: it now
  happens once per batch, before `main`, not once per lesson, before `staging`.
- A lesson is public as soon as its PR is pushed, as before. Landing on `staging` adds no new
  exposure; removing a row later (the gate's rule RETRACT) does not unpublish git history.
- The maintainer reads many lessons at once, with the risky rows listed first, instead of one PR
  at a time. A batch can wait up to the notice's 14 days before the issue asks for it.
- A writer to this repository can now get a row onto `staging` without a person reading it
  first. ADR 0008 records why that is contained rather than prevented.
- Opening a lesson PR needs write access to this repository, because the command pushes its
  branch here.
- The scan is still a filter, not a guarantee: the author's read at the confirmation is the last
  check before a lesson is public.
- Releasing lessons to `main` automatically, and judging a lesson's worth by any automatic means,
  are ruled out.
