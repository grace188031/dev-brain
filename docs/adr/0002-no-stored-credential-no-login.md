# 0002. No stored credential, no login by a script

**Status**: Accepted
**Date**: 2026-12-01
**Decided**: the maintainer
**Replaces**: none

## Context

This repository is public and is loaded by many projects. Its scripts create repositories,
install the plugin and bump pins, so they need GitHub access. A token stored in a settings file,
a manifest, a workflow or an example would be published, or copied into every consumer.

Options considered:

- A bot account with a stored token that scripts and workflows share.
- Scripts that log in on the user's behalf.
- Scripts that use the session the user already has, and a public repository that needs no
  token to fetch.

## Decision

No script logs in, and no token is written into a settings file, a manifest, a workflow or an
example. Scripts use the user's own `gh` session: `scripts/new-app.sh` and
`scripts/update-plugin.sh` say in their headers that they never log in. Consumer CI fetches the
pinned plugin with no token (`template/.github/scripts/plan-lint-ci.sh`), because this
repository is public. The template workflows that call the GitHub API use the repository's own
`GITHUB_TOKEN` (for example `template/.github/workflows/lessons-sweep.yml` and
`locked-core.yml`).

README.md ("Consuming the plugin") states that no token is needed and none is ever written to a
settings or workflow file. `scripts/ci/tests/test-literals.sh` fails the build on any
token-shaped string in the repository.

## Consequences

- There is no bot account and no shared credential to rotate or leak.
- Some steps stay manual: the user runs the scripts in a plain terminal with their own `gh`
  session, and sets the repository variables and secrets by hand.
- A project's own deployment secrets are the project's. The one the template reads,
  the optional preview-smoke bypass secret in `template/.github/workflows/preview-smoke.yml`,
  is created by the operator in the project's own repository; dev-brain ships no value for it.
- A stored dev-brain token, or a script that logs in, is ruled out.
