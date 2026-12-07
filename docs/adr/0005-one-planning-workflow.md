# 0005. One planning workflow: epics and stories with a linted index

**Status**: Accepted
**Date**: 2026-12-05
**Decided**: the maintainer
**Replaces**: none

## Context

dev-brain already has a planning model. Work is planned as epics, stories and bugs, each a
Markdown file from the templates in `skills/plan-templates/`. Each component's `plan.json` is an
index of ids, statuses, sizes, dependencies and file paths, validated against
`skills/plan-templates/plan.schema.json`. `scripts/plan_lint.py` reconciles the index with the
files, and consumer CI runs it on every PR that touches a plan
(`template/.github/scripts/plan-lint-ci.sh`).

The maintainer reviewed public spec-driven workflows (GitHub Spec Kit, Kiro, BMAD, OpenSpec) as
a possible addition. The reason given for not adopting one: they duplicate the story model, and
they add many files per feature that are not kept current after the feature ships.

Options considered:

- Adopt one of those frameworks next to the story model.
- Replace the story model with one of them.
- Keep the story model, and keep the practices from them that it lacks or already shares.

## Decision

There is one planning workflow: epics, stories and bugs with a `plan.json` index that is
schema-validated and linted in CI. No second spec framework is added.

The practices kept are ones this workflow has:

- Generated docs with a CI staleness check: the generators in `scripts/docs/` have a `--check`
  mode, which `plan-lint-ci.sh` runs when the project enables them.
- A read-only consistency pass before coding: `/dev-brain:start` (`commands/start.md`) checks the
  story against the architecture docs, and the schema when models are touched, before work
  begins.
- Short decision records: this directory.

## Consequences

- One place to look for what is planned and what is done, and one linter to keep it honest.
- A project that wants a full spec per feature has no template for it here.
- Adding a second spec framework is ruled out unless a new ADR replaces this one.
