# Changelog

Consumers pin commits, not versions: a tag here is a label for humans. Each entry names the
merge commit it was tagged on.

## v0.1.3

From the IELTS reviews of #1986, round 2 (batch-2026-12-02).

- **Blocking fix.** The synced self-test `test-plan-lint-ci.sh` inherited the job-level
  `DEV_BRAIN_ROOT` in one case and turned IELTS's required Guard self-tests red (run
  46963206100). Every invocation now clears `DEV_BRAIN_ROOT` and `GITHUB_ENV` unless the case
  sets them, and dev-brain's CI runs the self-test a second time with both exported, exactly as
  a consumer's job does.
- The self-test is RED (SKIP, exit 1) outside dev-brain when it has no plugin to test against,
  never `pass=0 fail=0`.
- The hook suite runs once per guarded PR: the self-test's stand-in repository carries a stub
  `run-all.sh`, so `plan-lint-ci.sh guards` is the only run in a consumer (dev-brain's own CI
  runs it in the Hook self-tests job). The self-test went from four minutes to under one.
- `autopilot-pins.sh` runs its config readers under `python3 -I`, with a planted-`json.py` case.
- `locked-core.yml`: Plan lint and Guard self-tests run with
  `if: always() && steps.fetch.outcome == 'success'`, so one failure does not hide the next; the
  "Name the failed step" step covers the checkout and cancelled or timed-out steps and never
  prints "all passed" in a failing job.
- `on-pre-bash.sh` also denies the GraphQL `mergeBranch` mutation.
- `GUARD_LOCKED_BASENAMES_ERE` (example and fixture) lists the deploy-time test directory as an
  app-relative path, so `cp /tmp/x tests/e2e/a.spec.ts` from inside the app needs approval too.

## v0.1.2

`62effd0d4453703c2ed35fcbccd9b8237a57a800`. Hardening of the consumer CI script `template/.github/scripts/plan-lint-ci.sh` and of
`template/.github/workflows/locked-core.yml`, from the IELTS reviews of its first pin PR (#1986).

- **Provenance.** After the SHA check the script fetches dev-brain's `main` and requires the pin
  to be an ancestor of it. A fetch by SHA from the upstream URL also serves commits that exist
  only on a fork or a pull-request ref, so a verified SHA alone could be unreviewed code. A pin
  off `main` is RED. **A pin bump in a consumer must point at a commit on `main`.**
- **Source check.** The marketplace entry must say `source.source: "github"`,
  `source.repo: "grace188031/dev-brain"` and `autoUpdate: false` (derived from the URL the
  script fetches from), so CI never certifies one source while Claude Code installs another.
- **Retry.** Each fetch is tried up to three times with a short backoff; the script still fails
  closed after the last try.
- **Generator helper.** An empty or crashed helper is RED, never an empty loop that skips the
  generated-doc checks; the helper runs under `python3 -I`, so a planted `json.py` at the
  consumer root is not imported.
- **No local side effects.** No `git config --global` (a missing identity is supplied through
  `GIT_AUTHOR_*` / `GIT_COMMITTER_*`); `chmod` only inside the script's own temporary clone,
  never on a `DEV_BRAIN_ROOT` checkout.
- **One fetch per job.** New `fetch` mode: verifies once and appends `DEV_BRAIN_ROOT=<dir>` to
  `$GITHUB_ENV`; later `guards` / `plans` steps reuse it.
- **Self-test** `.github/scripts/tests/test-plan-lint-ci.sh` is synced into consumers and runs
  there without network, covering every fail-closed path.
- **locked-core.yml.** A `guard-tests` keep block for the project's own extra self-tests; the
  pinned plugin is fetched and checked before any project-owned code runs; the final error names
  the step that failed.

## v0.1.1

`780643af1a76c94e065742612887a22341eb6bae`. Board hook (PostToolUse Edit|Write, best effort),
no hook file names in synced consumer files (plus a contract test), pinned-SHA consumer CI fetch
with no token, public-repo preparation (history scan, README note).

## v0.1.0

First release: hooks with self-tests, commands, agents, skills, plan tools, doc generators,
sync-brain and `/promote-lesson`, extracted from the IELTS repository (story-53-4 step 3).
