# 0009. dev-brain merges a lesson PR itself once the Lesson gate passes

**Status**: Accepted
**Date**: 2026-12-10
**Decided**: the maintainer
**Replaces**: in part, ADR 0008's paragraph "Auto-merge is the user's line, not the agent's",
and ADR 0007's sentence that the user turns auto-merge on with the line the command prints

## Context

ADR 0007 lets a lesson land on `staging` with no maintainer action, and ADR 0008 makes the
required check "Lesson gate" the judge. But nothing merged a lesson PR by itself: auto-merge had
to be turned on for each PR, and the agent may not do that. The guard hook denies an agent's
`gh pr merge` without a GREEN marker, and an exception for the throwaway clone of
`/dev-brain:promote-lesson` could not be bound to this repository (review of PR #46). So the
command printed one `gh pr merge <n> --auto --merge --match-head-commit <sha>` line for the user
to type. A user who did not type it left the PR open, and a lesson that waits for a person is
what ADR 0007 set out to remove.

Options considered:

- Keep the printed line.
- An exception in the guard hook again. Rejected for the same reason as before, and the hook
  stays byte-identical.
- A second workflow on `workflow_run` that merges after the gate's run. It runs in the default
  branch's context like `pull_request_target`, but it must carry the verdict from another run
  (an artifact or the check run's output), it is one more trigger that zizmor's
  `dangerous-triggers` audit reports (a second ignore), and the PR, its head and its verdict are
  no longer one event.
- A bot account or a stored token. Rejected by ADR 0002.
- A second job in `lesson-gate.yml` that needs the gate job and merges with the built-in token.

## Decision

`.github/workflows/lesson-gate.yml` has a second job, "Lesson auto-merge", that `needs` the gate
job and merges the PR it judged, with a merge commit, server-side. No agent and no user command
is involved. `/dev-brain:promote-lesson` prints no merge line any more, and the agent still never
merges and never turns auto-merge on.

- **The judge does not change.** The gate job keeps its read-only token and every step it had.
  One step is appended at its end, after the secret scan. It reads the judge's first output
  line and writes four job outputs: `rule` (the fixed word `LESSON-ONLY` or `OTHER`) and the
  40-hex SHAs of the head, and of the `staging` and `main` commits the judge read.
  `LESSON-ONLY` is written only when three things hold: that first line is the lesson-only
  pass, it is the only line that starts `Lesson gate:`, and the gate wrote the rows it scanned.
  The step holds no token and runs no script. It fails, red, in one case only: the gate scanned
  appended rows (which only a lesson-only pass writes) but no first line was recognised. That
  means the judge's output and this step disagree, and every lesson PR would otherwise be
  skipped silently under a green check. `scripts/tests/test_lesson_gate.py` runs the step over
  the script's real output.
- **Only the second job writes.** Its token is the built-in one with `contents: write` (the
  REST merge endpoint, `PUT /repos/{owner}/{repo}/pulls/{pull_number}/merge`, needs Contents
  write) and `pull-requests: read`. Nothing else in the file can write. It checks out nothing
  and runs no file of any branch: bash, jq and gh, with the text of its own `run:` block. Every
  event value reaches it through `env:`.
- **It merges only when all of these hold.** Each is checked in the step, and any doubt ends
  the job red with nothing merged:
  - the event is `pull_request_target`;
  - the gate job succeeded in this run with `rule=LESSON-ONLY` for this head SHA (a SYNC or a
    RETRACT PR is never merged by it);
  - the base is `staging` of this repository;
  - the head repository is this repository, by name and by id (never a fork);
  - the head branch is `lesson/<source>-<date>-<slug>` with the optional `-2` to `-9` suffix of
    `/dev-brain:promote-lesson`, which states the same pattern and checks it before the push;
  - read live from the API, because a re-run reuses the event's payload: the PR is open, not a
    draft, still into `staging`, still on that branch, at the judged head SHA, with the title the
    gate judged, and opened by someone with write access to this repository;
  - every other ref the judge read, `staging` and `main`, is still the commit it read.

  Right before the merge call the job reads the PR once more (open, base, head). A draft is
  skipped, not red; `ready_for_review` runs the gate again.
- **The merge is bound to the judged commit.**
  - The call names the judged head SHA (`sha`, so GitHub refuses with 409 if the head moved).
  - It uses the merge method: the notice dates rows by first-parent merge commits, so never
    squash or rebase.
  - It sets the merge commit's message to the title the gate judged.
  - A refused call re-reads the PR. If another run or a person merged the judged head
    meanwhile, there is nothing to do. Otherwise the job goes red, naming only GitHub's HTTP
    code, never text the PR controls.
  - After a merge the job reads the merge commit back. It fails red if the commit's parents are
    not the judged `staging` commit and the judged head.
- **One merge at a time.** The job has the concurrency group `lesson-auto-merge`, with
  `cancel-in-progress: false`. GitHub keeps at most one running and one pending job in a group,
  and a new arrival cancels the pending one
  (https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/control-workflow-concurrency).
  - Of two lesson PRs judged on the same `staging` tip, the second finds `staging` moved and is
    not merged. Its author sends the lesson again, as when the gate says "staging has moved".
  - Of three passing at once, the middle one's job can end cancelled (grey) under a green gate.
    That PR is not merged until someone uses "Re-run failed jobs", which is safe because the job
    re-reads every ref live. The documented `queue: max` option would keep it pending instead.
    It is not used: a key the runner did not accept would stop the whole workflow, the required
    gate included, and it cannot be tried without a live run.
  - The gate job keeps no concurrency group (ADR 0008).

**It grants no account anything new.** Pushing a `lesson/...` branch to this repository needs
write access, and the job checks that the PR's author has write access too. Such a person
could merge the PR by hand once the required check passed; the job does the same merge, of the
same commit. A PR from a fork is never merged by it: that would let someone without write access
land text on public `staging`. A RETRACT PR, a sync and any PR from another branch still need a
person. This holds under two assumptions about credentials:
- The repository has no deploy key with write access.
- No token can open a PR without also being able to push. A fine-grained token with Pull
  requests write but not Contents write could open a PR from a branch that someone else
  pushed. The job checks the PR opener's permission, not who pushed the judged commit.

What does change for a compromised contributor account is the timing, not the capability. A
hostile row reaches public `staging` within minutes of the push. Closing the PR is no longer a
usable stop, and the author's one yes in `/dev-brain:promote-lesson` is the only human step
before `staging`. `main` keeps the maintainer's batch review, and the apps pin `main` only.

**Where it runs from.** `pull_request_target` runs the workflow file and the checkout of the
default branch, `main`, not of the PR's base branch (GitHub changed this on 2025-12-08). So the
job takes effect for every lesson PR event once this change is on `main`; syncing `main` into
`staging` is not needed for it. A lesson PR, which may only change
`skills/lessons/LESSONS.md`, cannot change this job, the gate or their outputs. A lesson PR that
was already open when this reached `main` gets no new event by itself. An edit of its title, or
closing and reopening it, runs the gate and this job.

**What a merge by the built-in token does not start.** Events caused by `GITHUB_TOKEN` start no
new workflow run, except that a `pull_request` event of type `opened`, `synchronize` or
`reopened` caused by it creates runs that wait for approval. The push to `staging` updates the
head of an open release PR (`staging` into `main`), so that PR's CI for the new head waits for a
person to approve it, or does not start. That fails closed: `main`'s required checks are
missing for the new head, and the release is merged with `--match-head-commit` on the commit
whose summary the maintainer read. CONTRIBUTING.md, "Releasing a lesson batch", says what the
maintainer does. The daily notice is a scheduled run and is unaffected; a sync PR is opened by
a person, so its gate run starts as before.

## Consequences

- A lesson PR that the gate passes with the lesson-only rule merges within minutes, with
  nobody's action.
- The Lesson loop now has a write token in a `pull_request_target` workflow. It is confined to
  one job that runs no code but its own `run:` text. Sections 11 and 11e of
  `scripts/ci/tests/test-literals.sh` pin the file by its sha256 and both run blocks by their
  own. `scripts/ci/tests/test-lesson-auto-merge.sh` runs both blocks against a stub `gh`, one
  case per condition.
- A red auto-merge job turns the workflow run red (a failed-run email) while the required check
  "Lesson gate" stays green.
- Residual races stay. In each, the job cannot undo a merge GitHub has made; it only flags it.
  - A person merges another PR into `staging` between the job's `staging` read and its merge
    call. `staging` does not require branches to be up to date, because a sync PR from `main`
    could never be up to date, so GitHub does not refuse that merge.
  - A writer retargets the PR between the job's last read and its merge call, for example onto
    `main`. GitHub then merges into the new base, and the parents check goes red after the fact.
  - A job is cancelled or times out between the merge call and the parents check. The PR is
    then merged unchecked, and the run shows cancelled, not green.

  The first is the outcome ADR 0008 already accepts for two verdicts made in parallel, and the
  batch check on the release PR catches a duplicate or a clashing id. A merge onto `main`
  bypasses nothing more than that writer's own merge by hand would.
- A malicious writer is still not stopped (ADR 0008): they could merge by hand anyway.
- Apps on v0.1.10 still print the old `gh pr merge ... --auto ...` line. Typing it after this
  job merged does nothing. Typing it on a PR whose job refused because `staging` moved is
  **not** harmless: the gate's check is still green from the stale verdict, so GitHub merges at
  once. Users of v0.1.10 must not type the line when "Lesson auto-merge" is red. Turning the
  repository's "Allow auto-merge" setting off does not close that route: gh merges a PR that is already mergeable directly, even with `--auto` (gh's `pr merge`: auto-merge is used only when the PR is not immediately mergeable).
  It only stops auto-merge being queued on a PR whose check has not passed yet. A person's merge
  by hand stays possible either way.
