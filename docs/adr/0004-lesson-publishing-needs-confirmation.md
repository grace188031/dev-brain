# 0004. A lesson is published only after its author's confirmation, and reaches consumers only through a reviewed release

**Status**: Superseded by 0007
**Date**: 2026-12-03
**Decided**: the maintainer
**Replaces**: none

## Context

A lesson learned in one project is worth sharing with every project. The shared lessons file is
in this public repository, so sending a lesson here publishes it. A lesson line can carry a host
name, a path, a private fact or a secret. Pattern checks catch some of these, not all.

Options considered:

- Publish lessons automatically after a merge.
- Publish only after checks and one explicit yes from the user, through a reviewed pull request.

## Decision

`/dev-brain:promote-lesson` (`commands/promote-lesson.md`) runs the shape and secret scan and the
duplicate check of `scripts/lessons_check.py`. It then asks once, per lesson, before anything is
committed or pushed. On a yes it opens a pull request on this repository. The PR review judges
the lesson's merit; the command does not. `/dev-brain:save` Step 11a (`commands/save.md`) sends
a merged PR's lessons through the same command and asks once per lesson.

With `GUARD_PROJECT_NICKNAME` set in the consumer's `.claude/guard.conf`, the PR names the
nickname and the date instead of the repository, path, line or PR number. The lesson line itself
is published verbatim either way.

A lesson reaches other consumers only when it is merged here, released, and their pin is bumped
(ADR 0001).

## Consequences

- Nothing leaves a project without the user's yes, and nothing reaches consumers without review.
- The scan is a filter, not a guarantee: the user's read at the confirmation is the last check.
- A nickname hides where a lesson came from, not what the line says.
- Each lesson costs one question and one PR review.
- Automatic publishing is ruled out.
