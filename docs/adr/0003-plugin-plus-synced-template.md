# 0003. Loaded as a plugin, with a synced template only for what a plugin cannot supply

**Status**: Accepted
**Date**: 2026-11-30
**Decided**: the maintainer
**Replaces**: none

## Context

The hooks, commands, rules and tools began as files inside the origin project. A second project
would have needed its own copy of each, and a fix made in one copy would not reach the others.
CONTRIBUTING.md records the move: the origin project's path-scoped rules became the plugin's
skills.

Some files cannot come from a plugin. GitHub Actions runs workflows and their scripts from the
repository itself. The always-on rules (`merge-gates.md`, `consoles.md`) must apply in sessions
that touch no matching file, so they are not path-scoped skills. The CLAUDE.md core lives in the
project's own CLAUDE.md.

Options considered:

- Copy everything into each project, as the origin project had it before the plugin.
- Load everything from a plugin, which leaves CI and the always-on rules without a source.
- Load what a plugin can supply, and copy only the rest from one template.

## Decision

Commands, skills, agents, hooks and scripts load from the pinned plugin. `scripts/ci/sync-brain.sh`
copies `template/` into the consumer: the CI workflows and scripts, the Dependabot and CI-tool
pins, the always-on rules and the CLAUDE.md core. The file list is `template/sync-brain.manifest`.
A consumer's own lines live inside `sync-brain:keep` blocks, which the sync preserves; the
CLAUDE.md core is replaced only between its markers.

README.md ("What a consumer gets", "Consuming the plugin") and CONTRIBUTING.md ("Where a
project's own values live") state the split.

## Consequences

- A fix to a hook, command or skill is made once here and reaches a consumer with its next pin
  bump.
- Synced files need a sync after each bump. A hand edit outside a keep block is drift: the
  weekly Sync Drift workflow and `sync-brain.sh --check` report it.
- `.claude/settings.json` is not synced: its hook wiring is copied by hand once.
- Copying the whole toolkit into each project is ruled out.
