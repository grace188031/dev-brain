# Changelog

Consumers pin a release: the full SHA of the commit a `v<version>` tag points at (from v0.1.5 a
consumer's CI checks this). Each entry names the merge commit it was tagged on, added in the
following release.

## v0.1.5

A slim release before the app template (user rulings 2026-12-03): the fail-closed check moves
into the synced template, template defaults are app-neutral, and a pin must be a release.
**An existing consumer reads "Upgrading from v0.1.4" below before it bumps its pin.**

brain-guard (the consumer-side fail-closed check):

- `.claude/scripts/brain-guard.sh` and `.claude/scripts/tests/test-brain-guard.sh` are synced
  template files (one copy, in the manifest). `template/.claude/settings.example.json` holds the
  hook registration a consumer copies by hand; sync-brain does not own `.claude/settings.json`.
- Without the plugin's guards-loaded marker it now also denies (origin project #1991 review H3):
  adding the review label (`gh pr|issue edit|create`, REST label writes, `addLabelsToLabelable`),
  the `mergeBranch` mutation, tag deletes and force moves (`git push`, `git tag -d/-f`,
  `gh release delete`, REST on `git/refs/tags`), force or delete pushes to a protected branch,
  and any command or `Write|Edit|MultiEdit|NotebookEdit` call naming an approval, GREEN or
  guards-loaded marker (new `edit` mode). The label, release-tag pattern and protected branches
  come from `.claude/guard.conf`, read with sed and never sourced.
- Fail-open paths closed: a large hook input (a `printf | grep -q` pipe could end in SIGPIPE and
  read as "no match"), a merge split over a backslash-newline, a quoted argument holding
  `;`, `&`, `|` or a newline before the label flag, `gh pr -R o/r merge`, a branch name glued to
  `)` or a redirect, a zero-byte or failing script, an invalid ERE or a comment-only value in
  `guard.conf`. The registration treats an empty script as missing, maps any failure to a deny
  and says how to restore the script; its missing-script fallback covers every class the script
  denies.
- With the guards loaded the script exits before any matching (a 500-line heredoc took 12 s per
  call, now 0.07 s).
- The template `locked-core.yml` runs the brain-guard self-test from a fixed line outside the
  `guard-tests` keep block; the default `LOCKED_RE` gains `^\.claude/scripts/`.
- `check-conf.sh` rejects a `GUARD_REVIEW_LABEL` with whitespace or `#` (an unquoted trailing
  comment silently disabled the label rule in the plugin's own guard too).

A pin is a release:

- `plan-lint-ci.sh` (check 4): the pinned commit's `plugin.json` version must be x.y.z,
  `.claude/guard.conf` must say `DEV_BRAIN_VERSION=<that version>`, and the tag `v<version>` must
  name exactly the pinned commit. Claude Code installs a new copy of a plugin only when its
  version changes, so a pin on a later `main` commit with the same version left local installs
  on old code while CI certified the new SHA.
- The SessionStart hook prints a WARNING when the loaded plugin's version differs from
  `DEV_BRAIN_VERSION` (a note when the key is missing). `guard.conf.example` carries the key and
  a test keeps it equal to `plugin.json`.

Template defaults:

- App-neutral keep-block defaults for a fresh consumer: `backend-ci.yml` `spacy-model` is empty
  (a comment shows a step's shape), `strip-local-version-step` loops over an empty `STRIP=(...)`
  list, `pip-audit-ignores` is an empty `IGNORES=(...)`, `readiness-health` checks `database`
  only, and the `pytest` env has one neutral placeholder. `preview-smoke.yml` `smoke-env` is
  empty and `.semgrepignore` `project-paths` keeps only `plan_sync/` and the fixture directories.
  The component layout paths (`LOCKED_RE`, `plan-lint-paths`, `project-locked-cases`) are
  unchanged. An existing consumer keeps its own block contents.
- `test-literals.sh` section 10: a deny-list of origin values in template keep-block defaults.
- `test-detect-changes.sh` reads `${PROJECT_LOCKED:-}` / `${PROJECT_NOT_LOCKED:-}`, so an
  emptied `project-locked-cases` block no longer aborts under `set -u`.

Docs:

- README "New consumer bootstrap" (what GitHub's "Use this template" does not copy, ten steps,
  ending with `sync-brain.sh --check`), "Bumping the pin", and the note that a fresh clone and a
  Claude Code cloud session run without the plugin's guards until the plugin is installed.
  `claude plugin install` does not upgrade; `claude plugin update dev-brain@dev-brain --scope
  project` does.
- Lessons C26 (pin a release, not a commit), S31 (a command guard must not split on shell
  characters inside quotes) and S32 (a fail-closed hook is only as closed as its wrapper).
- CONTRIBUTING "Cutting a release". It ends with publishing a GitHub Release from the entry. The stale "fetched with the operator's login" wording is
  gone: the repository is public and fetched with no token.

Upgrading from v0.1.4, in the pin-bump PR:

1. `.claude/settings.json`: set `ref` to the v0.1.5 release commit, and replace the brain-guard
   hook commands with the five in `template/.claude/settings.example.json` (the
   `Write|Edit|MultiEdit|NotebookEdit` entry is new; the other four changed).
2. `.claude/guard.conf`: add `DEV_BRAIN_VERSION=0.1.5`. Remove any trailing comment from an
   unquoted `GUARD_REVIEW_LABEL` line.
3. `claude plugin update dev-brain@dev-brain --scope project`, restart the session, then run
   `sync-brain.sh --check` and the sync. Whole files change (no keep block is defaulted or
   dropped): `locked-core.yml`, `plan-lint-ci.sh`, `test-plan-lint-ci.sh`,
   `test-detect-changes.sh`, `test-check-health-ready.sh`, and the two brain-guard files, which
   replace a consumer's own copies.
4. `locked-core.yml` keep blocks: `locked-re` must cover `^\.claude/scripts/` (the synced
   `test-detect-changes.sh` expects it); a `guard-tests` block that ran the brain-guard
   self-test drops that line (it now runs from the fixed line above the block).

## v0.1.4

Tagged on `352f58aea878e41e996467efade39eefca38abda`.

From a `/code-review high` of the IELTS consumer's sync plan (2026-12-03), which ran
`sync-brain.sh` v0.1.3 against a scratch copy of the consumer, and the consumer reviews of its
PRs #1990 to #1993. **A consumer reads "Before the first sync" below before it bumps its pin.**

sync-brain safety:

- `sync-brain.sh` checks the `CLAUDE.md` core markers **before** it writes anything; without
  them it exits 3 and the tree is byte-identical (it used to rewrite the manifest files first).
- `--check` prints, per file, the keep blocks each side has, every template block the consumer
  lacks and every consumer block the template would drop. An existing consumer file with **no**
  keep markers, where the template has some, stops the run with exit 4 before any write;
  `--force-defaults` accepts the template defaults. Exit codes: 1 drift, 2 usage, 3 core markers,
  4 keep markers.
- `test-detect-changes.sh` has a `project-locked-cases` keep block for a project's own
  `LOCKED_RE` cases.

Ownership (user rulings 2026-12-03):

- **dev-brain owns the CI pins.** Its own `.github/dependabot.yml` covers `.github/workflows`,
  `template/.github/workflows` and `template/.github/requirements-ci.txt` (grouped, 7-day
  cooldown). The consumer's `dependabot.yml` no longer has the `github-actions` ecosystem or the
  `/.github` pip block. Bumped: semgrep 1.186.0, `astral-sh/setup-uv` v10.4.0.
- **The release scripts are the plugin's**: `scripts/release/release_bump.py`, `release_tag.py`,
  `dependabot_check.py` and the new `release_config.py`, with their tests. They read the
  consumer's `scripts/release/release.config.json` (new key `dependabot_files`) and the branch
  names in `.claude/guard.conf`. `/dev-brain:save` runs them from the plugin root; the template
  backend gate runs the pinned plugin's release tests and `release_config.py --check`.

Template CI:

- `backend-ci.yml` fetches and verifies the pinned plugin right after checkout, so backend tests
  can load the plugin through `DEV_BRAIN_ROOT`; the Gate has a `dev-brain fetch` row.
  `BACKEND_RE` gains `.claude/settings.json` and `.github/scripts/plan-lint-ci.sh`.
- `locked-core.yml` (#1990 G3, G5, G6, G8): a decide step computes what the PR needs; the plugin
  is fetched only when Plan lint or the guard self-tests will run; the hook suite runs only when
  the pin file changed (`DEV_BRAIN_HOOK_SUITE`, read by `plan-lint-ci.sh guards`); a
  `guard-extra-steps` keep block holds a project's own steps; the `LOCKED_RE` comment states its
  real relation to the `guard.conf` keys.
- `merge-gates.md` takes the consumer's generic rewordings (`<plugin root>/`, the
  `GUARD_MUST_PASS` wording, `dev-brain:security-reviewer`); `CLAUDE.core.md` writes
  `<plugin root>/` too, since neither file is a plugin file.
- `template/` and `hooks/guard.conf.example` no longer name the origin app: a lesson there cites
  "(origin project bug-N)", and a self-test runs the grep.

Guards and hooks:

- **Protected directories cover any file name** (#1990 S1): the edit hook matches a path and its
  parent directories, so a file whose name has a space or a quote needs approval, with an
  unchanged v0.1.3 conf too. New optional keys `GUARD_APPROVAL_DIRS` and
  `GUARD_APPROVAL_DIR_ROOTS` replace the hand-written directory EREs; an app-relative directory
  matches bare only, so another component's `tests/e2e` is no longer locked (G7). `cp`/`mv` onto
  a quoted path with a space is denied.
- The Stop hook treats an environment directory holding only dot-entry caches (a `node_modules`
  with only `.vite`) as not installed, never links over it, and skips the lint with a notice
  when the linter binary does not resolve instead of reporting a lint failure.

Commands:

- `audit`, `sync-plan`, `start` and `autoloop` launch the project's own
  `.claude/agents/schema-guard.md` when it exists (#1992 J1); `security-reviewer` and
  `autopilot-task` stay the plugin's.
- `find-next`, `start` and `save` name the `plan-templates` skill path wherever they cite a
  template file.
- The command pins (`autopilot-pins.sh`) pass against a consumer whose `CLAUDE.md` core is the
  synced template (merge rule naming `/dev-brain:autopilot`; lessons P32/P33 pinned in the
  plugin's `LESSONS.md`), and dev-brain's CI runs them that way (`test-sync-brain.sh`).

Before the first sync, a consumer:

1. runs `sync-brain.sh --check` and wraps its project values in the keep blocks it names (exit 4
   lists the files with none), and adds the two `CLAUDE.md` core markers;
2. adds `.claude/settings.json` and `.github/scripts/plan-lint-ci.sh` to its `BACKEND_RE`;
3. adds `dependabot_files` to `scripts/release/release.config.json` and deletes its own copies of
   the release scripts and their tests;
4. may move its hand-written directory EREs to `GUARD_APPROVAL_DIRS` /
   `GUARD_APPROVAL_DIR_ROOTS` (`check-conf.sh` prints a note until it does);
5. moves any extra step of its Guard self-tests job into `guard-extra-steps`.

## v0.1.3

`dc32b09266b51f741637bbecb0e186e330469969`. From the IELTS reviews of #1986, round 2 (batch-2026-12-02).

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
