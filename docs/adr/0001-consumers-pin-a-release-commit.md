# 0001. Consumers pin a release commit; no auto-update

**Status**: Accepted
**Date**: 2026-12-03
**Decided**: the maintainer
**Replaces**: none

## Context

Every consumer loads its hooks, guards and commands from this repository. What a consumer runs
must be the code its CI checked. Claude Code installs a new copy of a plugin only when the
`plugin.json` version changes. A pin moved to a later commit with the same version would leave
every local install on the old code while CI certified the new one.

Options considered:

- Track a branch. A branch moves, so the installed code is whatever it points at that day.
- Turn on auto-update. The installed plugin then drifts from the commit CI verified.
- Pin a tag name. A tag can be moved or recreated, and can name a commit that is not on `main`.
- Pin the full commit SHA of a release, checked in CI.

## Decision

A consumer's committed `.claude/settings.json` pins the dev-brain marketplace to one full
40-character commit SHA, with `autoUpdate: false`. `DEV_BRAIN_VERSION` in `.claude/guard.conf`
names the version. The pinned commit must be on `main` and must be the target of the release tag
`v<version>` for its `plugin.json` version.

The consumer CI script `template/.github/scripts/plan-lint-ci.sh` enforces this and is red on
any other pin. `scripts/update-plugin.sh` makes and verifies the bump. README.md ("Bumping the
pin") states the rule.

## Consequences

- What CI certified is what Claude Code installs. A pin off `main`, an unreleased commit, or a
  version that disagrees with `DEV_BRAIN_VERSION` fails closed.
- Each release a consumer takes needs a bump PR in that consumer. It touches locked files, so it
  needs the user's review label. A consumer may skip a release and take a later one.
- A fix reaches consumers only after a release is cut and each consumer bumps.
- Pinning a branch, a tag name, an arbitrary `main` commit, or turning on auto-update is ruled
  out.
