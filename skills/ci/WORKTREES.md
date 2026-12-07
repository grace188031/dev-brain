# Parallel stories in git worktrees

Two interactive sessions can each work one story at the same time, each in its own git worktree.
`/dev-brain:autopilot` already does this for a batch (its own worktree agents and cleanup); this
note is for running stories side by side by hand. `staging` stands for the project's
`GUARD_INTEGRATION_BRANCH` in `.claude/guard.conf`.

**When:** `/dev-brain:find-next` offers stories in different components, or a hot fix must go
out while a long `/dev-brain:autoloop` runs. **Not when:** two stories touch the same files (the
second PR conflicts at merge), or a story is already in an autopilot batch.

**Per worktree:** the working directory, the branch and `.claude/.autoloop-scope` (the edit hook
resolves the scope file from `git rev-parse --show-toplevel`, so each worktree enforces its own
scope). **Shared:** the git object database (every branch is visible from every worktree), the
tracked `.claude/settings.json` and hook configuration, and the stash stack.

## Starting one

- `claude --worktree <name>` creates `.claude/worktrees/<name>/` on a branch cut from the
  repository's default branch, not `staging`. Run `/dev-brain:start <component> story-<id>` first:
  it detects the worktree, rebases onto `origin/staging` and renames the branch to the standard
  name. Never build on the default-branch base as it is. On exit, a clean unnamed worktree is
  removed; a named one, or one with work in it, asks keep or remove, and remove deletes the work.
- Manual fallback, from the main checkout:
  `git worktree add .claude/worktrees/<name> --detach origin/staging`, open a session there,
  then `/dev-brain:start` as above.
- Then `/dev-brain:autoloop` and `/dev-brain:save` as usual. `/dev-brain:save` flips the story
  status inside the PR branch and merges only under the project's merge rule; nothing is written
  to `staging` directly.
- A dev server for the worktree runs on the next free port (for example 3001 beside 3000); pass
  `--port` to `/dev-brain:screenshot`, or the screenshots show the main checkout's code.

## Rules

- **One story, one session, one fresh worktree.** One `.autoloop-scope` per session; a reused
  worktree carries another story's branch and state.
- **never stash in a worktree:** the stash stack is shared, so a pop can land another session's
  changes (the guard hook denies `git stash` there). Commit work in progress instead.
- **Story status travels in the PR**, so two parallel PRs that both edit `plan.json` conflict at
  merge time. In the later branch: `git fetch origin staging && git merge origin/staging`, keep
  both status changes by hand (never `--theirs`, which the guard denies on index files), run
  `python3 ${CLAUDE_PLUGIN_ROOT}/scripts/plan_lint.py` to TOTAL 0, push.
- "`staging` is already checked out" in a worktree is expected; the commands do not check it out.
- **Clean up when the PR is merged:** `git worktree remove .claude/worktrees/<name>` from the main
  checkout, then `git worktree prune`.
  Note: a refused `git worktree remove` means work is still in the tree; commit or push it, or
  have the user confirm it is disposable, before reaching for `--force`.
- Board refreshes and publishes run only from the main checkout (`/dev-brain:progress --board`).
