# 0007. Lesson PRs land on staging automatically through the Lesson gate; consumers get them only through a reviewed release

**Status**: Proposed (Accepted when the trust-boundary experiment passes and the lesson loop ships)
**Date**: 2026-12-08
**Decided**: the maintainer
**Replaces**: none (changes part of 0004, see below)

## Context

Under ADR 0004 every lesson PR targets `main` and the maintainer reviews and merges each one.
With several consumer projects sending lessons, that review is the bottleneck, and most of what
it checks is mechanical: one file changed, rows appended in the right place with the right id,
no secret, no duplicate.

A public repository cannot let a pull request judge itself. For a same-repository PR, a
`pull_request` workflow runs the workflow file of the PR's own merge commit, so a PR could
rewrite the check that decides whether it merges.

Options considered:

- Keep one maintainer review per lesson PR into `main` (ADR 0004 as it stands).
- Merge lesson PRs into `main` automatically after mechanical checks.
- Merge lesson PRs into a `staging` branch automatically after mechanical checks, and review
  the lessons as a batch before a release to `main`.

## Decision

Lesson PRs will target a public `staging` branch and merge automatically (GitHub auto-merge)
when the required status check "Lesson gate" passes. Apps only ever pin a release commit on
`main` (ADR 0001), so `staging` holds candidates until a reviewed release.

- The gate is `.github/workflows/lesson-gate.yml`. Its rules are the docstring of
  `scripts/lesson_gate.py`: a PR whose head commits are all on `main` (a main -> staging sync)
  passes; any other PR passes only when it changes `skills/lessons/LESSONS.md` alone and only by
  appending rows to the end of existing sections, with the next ids, the right column count, no
  empty cell, a clean shape check, a clean gitleaks scan and no duplicate. A draft check file
  (`checks/drafts/`) is code and goes to the maintainer as a normal PR.
- The judge always runs from `main`: the workflow uses `pull_request_target` (the workflow file
  and checkout of the default branch), checks out no PR code, verifies the checked-out commit is
  on `main`, and reads the PR's files and its copy of `LESSONS.md` from the API as data.
  `scripts/ci/tests/test-literals.sh` section 11 pins each of these properties.
- No stored credential and no bot (ADR 0002): the job uses its own read-only `GITHUB_TOKEN`
  (contents and pull requests, read) and no secret. Auto-merge is GitHub's, enabled per PR.
- `staging` is public, so the author's confirmation in the app (`/dev-brain:promote-lesson`) is
  what publishes a lesson. `staging` only delays when apps receive it.
- The maintainer reviews the lessons that reached `staging` as a batch before a release to
  `main`, instead of reviewing each lesson PR.

What this changes in ADR 0004 when the loop ships: publishing still needs the author's yes;
merging to `staging` is automatic after mechanical checks ("each lesson costs one PR review" no
longer holds); reaching consumers still needs a reviewed release ("automatic publishing is ruled
out" becomes "automatic release is ruled out"). ADR 0004 is superseded by a record that states
this when the loop ships, not before.

## Consequences

- A lesson costs the author one question and the maintainer one line in a batch review, not one
  PR review.
- A lesson the mechanical checks miss (a private fact in plain words) is public on `staging`
  until the batch review removes it; the author's read at the confirmation stays the last check
  before publishing, as in ADR 0004.
- The gate is only as strong as its rules and its trust boundary. Changing either is a normal
  PR into `main`, reviewed like any workflow or script change.
- Ruled out: a gate that runs the PR's own code, a `pull_request` trigger for the gate, a stored
  token or bot account, and any automatic merge into `main`.
