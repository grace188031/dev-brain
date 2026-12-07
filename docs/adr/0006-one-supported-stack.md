# 0006. One supported kind of stack

**Status**: Accepted
**Date**: 2026-12-06
**Decided**: the maintainer
**Replaces**: none

## Context

Part of dev-brain is stack-specific. The skills that load with code files assume one kind of
application:

- `skills/backend/SKILL.md`: a Python API service (`paths:` `**/*.py`).
- `skills/frontend/SKILL.md`: a Next.js-style web frontend with BFF routes (`paths:` the
  TypeScript and JavaScript files, `package.json`, `pnpm-workspace.yaml`).
- `skills/schema/SKILL.md`: one tool owns the database schema and another runtime mirrors it
  (`paths:` `prisma/`, `models/`, `schemas/`, `migrations/`).

Some synced CI workflows assume the same stack too, for example
`template/.github/workflows/backend-ci.yml` for the Python service. The process commands, the
merge gates, the guard hooks and the security rules are stack-neutral. Project values come from
`.claude/guard.conf` and `plan_sync/board.config.json` (CONTRIBUTING.md).

Options considered:

- Write stack-specific skills for several stacks.
- Support one kind of stack, and keep the process, guard and security rules neutral.

## Decision

dev-brain supports one kind of stack: a web app with a Python API service, a Next.js-style
frontend, and one tool owning the database schema with a runtime mirror. Other stacks are out of
scope by decision.

## Consequences

- The stack-specific skills can be concrete, because they describe one stack.
- A project on another stack gets the process, guard and security rules, but its code files
  either load no stack skill or load one written for a different stack, and some synced
  workflows do not fit it.
- Adding skills for another stack is ruled out unless a new ADR replaces this one.

Revisit when a project on a different stack needs the plugin.
