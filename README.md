# dev-brain

One shared toolkit for every project, packaged as a Claude Code plugin and
loaded, not copied: fix a hook or add a lesson once here, bump the pin in each
consumer, and every project has it. This repository is also its own
marketplace (`.claude-plugin/marketplace.json` points at `./`).

Status: step 3 of story-53-4, in progress. Shipped so far: the plugin layout,
the guard hooks with their self-tests, `wait-green.sh`, and the plugin's own
CI. Still to come in this repository: the commands, the agents, the skills
(templates, LESSONS.md, path-scoped rules), `plan_lint.py` and friends,
`scripts/ci/sync-brain.sh`, `/promote-lesson`.

## Layout

```
.claude-plugin/plugin.json       the manifest (name, version)
.claude-plugin/marketplace.json  this repo as a one-plugin marketplace
hooks/hooks.json                 hook registrations, scripts via ${CLAUDE_PLUGIN_ROOT}
hooks/*.sh                       the hooks (below)
hooks/lib/guard.sh               shared helpers and the guard.conf reader
hooks/guard.conf.example         every configuration key, documented
hooks/tests/                     the self-tests (run-all.sh runs them all)
scripts/ci/wait-green.sh         waits for a PR's checks and writes the GREEN marker
commands/ agents/ skills/        (next steps of story-53-4)
.github/workflows/ci.yml         self-tests, shellcheck, manifest checks
```

## The hooks

| Hook | Event | What it does |
|------|-------|--------------|
| `on-pre-bash.sh` | PreToolUse `Bash|Monitor` | Denies pushes to or from protected branches (release tags excepted), `gh pr merge` without a fresh GREEN marker bound to the PR head, `--admin`, API merges, review-label writes, `git stash` in a worktree, `--theirs` on index files, `.env` reads, marker writes; and, without the user's `.claude/.approval-<story>`: test deletion, coverage-floor writes, oversized PRs, Bash writes to locked files and to the guards. |
| `on-pre-edit.sh` | PreToolUse `Edit|Write|MultiEdit|NotebookEdit` | Denies edits of markers always; of locked core files, `.claude/guard.conf`, `.claude/settings.json` and the plugin's own files without approval; coverage floors may rise, never fall; the `/autoloop` component scope. |
| `on-stop.sh` | Stop, SubagentStop | Lints the changed files and runs the touched component's gates (tests, typecheck) before the turn may end; cached per tree, 3-block limit, borrowed environments for worktrees. |
| `on-session-start.sh` | SessionStart | Prints the plugin root, the wait-green command, branch, story and uncommitted changes; writes the guards-loaded marker a consumer's fail-closed check reads. |
| `on-edit.sh` | PostToolUse `Edit|Write` | Runs the component's formatter on the edited file (best effort). |
| `on-pre-compact.sh` | PreCompact | Context to preserve through compaction. |
| `on-notify.sh` | Notification | A fixed-text desktop notification; the payload never reaches a command. |

The guards catch agent mistakes. They are not the security boundary: GitHub
protected branches, required checks and the consumer's Locked Core Check are.

## Configuration: `.claude/guard.conf`

Nothing project-specific is a literal in a hook. A consumer copies
`hooks/guard.conf.example` to `.claude/guard.conf` and sets its protected
branches, locked core files, release-tag pattern, required CI rows, must-pass
rules and stop-hook components there. The file is parsed (`KEY=value`), never
sourced, and is itself a guard: an agent edits it only with the user's
approval. Without the file the hooks run with defaults (`main` protected, no
locked files, no stop gates), the SessionStart hook warns, and `wait-green.sh`
refuses to write a GREEN marker.

## Consuming the plugin

In the consumer's `.claude/settings.json`, declare this repository as a
marketplace pinned to a full 40-character commit SHA and enable the plugin.
The source is read with the operator's existing `gh`/`git` login; no token is
ever written to a settings or workflow file. The exact keys are written in
step 3 of story-53-4 (the IELTS repo) and verified against the docs there.

Each clone then runs:

```
claude plugin install dev-brain@dev-brain --scope project
```

Commands are invoked as `/dev-brain:<name>` once they land.

## Developing

```
bash hooks/tests/run-all.sh      # every self-test; exit 0 only when all pass
shellcheck -x -P SCRIPTDIR hooks/*.sh hooks/lib/*.sh hooks/tests/*.sh scripts/ci/*.sh
claude plugin validate .
```

The self-tests need `git`, `jq` and `bash`; `gh`, `pnpm`, `uv`, `ruff`,
`osascript` and `powershell.exe` are stubbed. A red run against a previous
copy of the hooks: `GUARD_HOOKS_DIR=<dir> bash hooks/tests/run-all.sh`.
