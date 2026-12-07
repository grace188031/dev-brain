---
name: ci
description: Rules for editing CI workflows, CI scripts, release scripts, any shell script or file under scripts/, hook or command files, and for suppressing static-analysis findings: SHA pins, the reusable Semgrep workflow, advisory means green, nosemgrep check_ids, the PR Body Check parser, required checks that must start on every PR, pipefail and grep -q, the hooks' known limits.
paths:
  - ".github/**"
  - "scripts/**"
  - "scripts/ci/**"
  - "scripts/release/**"
  - "**/*.sh"
  - ".claude/**"
  - ".semgrepignore"
  - ".gitleaks.toml"
  - ".secretlintrc.json"
  - ".secretlintignore"
  - "**/pnpm-workspace.yaml"
  - "**/tests/e2e/**"
---
When editing CI workflows or suppressing static-analysis findings. Branch names here are the
conventional ones (`staging` integration, `main` default); the project's are
`GUARD_INTEGRATION_BRANCH` and `GUARD_DEFAULT_BRANCH` in `.claude/guard.conf`. Who merges, the
gates, markers, guard behaviour, release and Dependabot rules are always loaded from the
project's `.claude/rules/merge-gates.md` (refreshed by sync-brain); plan_lint in CI is in the
`plan-docs` skill. Working stories in parallel git worktrees: `${CLAUDE_PLUGIN_ROOT}/skills/ci/WORKTREES.md`.

- The release scripts are the plugin's (`${CLAUDE_PLUGIN_ROOT}/scripts/release/release_bump.py`,
  `release_tag.py`, `dependabot_check.py`, run from the project checkout); the project keeps only
  their data, `scripts/release/release.config.json` (components, version files, changelog, review
  record, `dependabot_files`; keys in `${CLAUDE_PLUGIN_ROOT}/scripts/release/release_config.py`),
  and the branch names in `.claude/guard.conf`. A change to the scripts is a dev-brain PR and a pin
  bump; a change to the config is a project PR, and the backend Quality Gate's release-scripts step
  runs the pinned plugin's release tests and `release_config.py --check` on it.

- The consumer's workflows are copies refreshed by `bash ${CLAUDE_PLUGIN_ROOT}/scripts/ci/sync-brain.sh`
  from the pinned dev-brain version; the pin is the source of truth. Project values live inside
  `# sync-brain:keep <name>` blocks, which the refresh preserves; an edit outside a keep block is
  made in dev-brain's `template/` and bumped into each consumer. Run `--check` first: it reports
  drift and, per file, the keep blocks a sync would default or drop; an existing file with no keep
  markers stops the sync with exit 4 before any write (`--force-defaults` takes the template
  defaults), and missing CLAUDE.md core markers stop it with exit 3.
- Every `uses:` is pinned by full commit SHA with a `# vX.Y.Z` trailing comment. CI-only tools
  are exact-pinned in `.github/requirements-ci.txt`, never inline in a `run:` line, where no
  Dependabot ecosystem sees them.
- dev-brain owns the action SHAs and the CI-tool pins (user ruling 2026-12-03): they arrive by
  sync, and dev-brain's own `.github/dependabot.yml` (`github-actions` over `.github/workflows`
  and `template/.github/workflows`, `pip` over `template/.github`) keeps them fresh. A consumer's
  `dependabot.yml` has no `github-actions` ecosystem and no `pip` block for `/.github`, and a
  consumer never bumps those pins by hand (the next refresh overwrites it). A bump reaches a
  consumer as: dev-brain Dependabot PR -> dev-brain release -> the consumer bumps its plugin pin
  in `.claude/settings.json` and runs sync-brain.
- Pin releases only. The plugin pin (`extraKnownMarketplaces.dev-brain.source.ref` in
  `.claude/settings.json`) is the commit a dev-brain `v*` tag points at
  (`git rev-parse 'v<x.y.z>^{commit}'`), never an arbitrary `main` commit: Claude Code installs a
  new copy of a plugin only when its `plugin.json` version changes, so a pin moved within one
  version leaves every local install (hooks, wait-green) on the old code while CI fetches the
  new SHA. Bump `ref` and `DEV_BRAIN_VERSION` in `.claude/guard.conf` together, in one PR;
  `plan-lint-ci.sh` is RED when the pin is not its version's release tag or the two disagree.
  After the merge, each session runs `claude plugin update dev-brain@dev-brain --scope project`
  and restarts (`claude plugin install` does not upgrade an installed plugin); the SessionStart
  hook warns while the loaded version differs from `DEV_BRAIN_VERSION`.
- Semgrep is ONE reusable workflow, `.github/workflows/semgrep.yml`, called with `target`, `packs`
  and `advisory`; edit the scan there, never copy it back into a caller. It runs
  `semgrep scan ... --metrics=off` (CE, no app token). It is NOT offline: the rule packs are
  fetched live on every run, so a pack update can change a result with no repo change; the log
  step prints the version and `date -u` for that reason.
- Advisory means green: with `advisory: true` only exit code 1 (findings) is advisory, it prints
  a `::warning::` and the step exits 0; any other exit code (2 fatal, 4 rule parse, 7 missing
  config, ...) fails the job, because that is a tooling failure. Never job-level
  `continue-on-error` for an advisory gate: it still draws a red row. Any workflow that calls
  `semgrep.yml` lists it, `.github/requirements-ci.txt` and `.semgrepignore` in its `changes`
  job regex and, for a push trigger, in its `on.push.paths`.
- A `nosemgrep` suppression only works with the FULL `check_id` (registry ids are doubled per
  language: `<path>.<rule>.<rule>`); copy it verbatim from the CLI or SARIF output. Put the
  reason on its own comment line and the `# nosemgrep: <check_id>` line directly above the
  statement, never trailing: a formatter wraps long lines and moves a trailing comment off the
  statement. Suppressed results still appear in the SARIF artifact.
- `.semgrepignore` REPLACES Semgrep's built-in ignore list, so it re-lists the defaults before
  the project prefixes. Never add the default `test/` unanchored when the app has a `/test`
  route or a `components/test/` directory (26 production files silently unscanned, IELTS
  story-52-7). After editing the ignore file, compare `semgrep scan --x-ls <target> | wc -l`
  before and after and explain every file that disappeared. Tests are not scanned by Semgrep on
  purpose; secrets in tests are covered by `secrets-scan.yml`.
- An accepted-advisory list has ONE home per ecosystem (the workspace file's audit config for
  the frontend; the `IGNORES=(` list inside its keep block for the backend); a workflow comment
  points at it, never copies it. Each entry's severity and withdrawal come from
  `gh api advisories/<GHSA>`, not from memory. An entry whose fix has shipped is removed in the
  bump that clears it.
- `PR Body|PR Body Check` (`.github/workflows/pr-body-check.yml`, logic in
  `.github/scripts/pr-body-check.py`, self-test first) requires `## Docs updated` and
  `## Lessons recorded` in every PR body, each with a line beneath (a file list or
  `None: <reason>`), and, for each path matched in `plan_sync/docs-impact.json`, the mapped doc
  named under `## Docs updated` or waived by its own `None: <doc path>: <reason>` line. It reads
  the body from `$GITHUB_EVENT_PATH` only (never a `${{ github.event.pull_request.* }}`
  expression in a `run:`, the script-injection pattern), judges presence of a line, never
  content, exempts `staging -> main` release PRs from this repo and Dependabot PRs whose author is
  `dependabot[bot]` with type `Bot` that change only dependency manifests, lockfiles or top-level
  workflows. An exemption keyed on a bot author always carries a file allow-list too. Fix a red
  row by editing the PR body: `edited` re-runs it without a push.
- Policy for every change to a body-parsing gate: relax no hiding rule. A false-fail is fixed by
  rewording the PR body, never by modelling more CommonMark (relaxing reopened fail-opens twice).
  Every parser fix gets a positive case seen red and a negative case proving the gate did not
  open, and each rule is pinned by a mutation case. No two adjacent quantifiers in a body regex
  may match the same character (the old heading regex took ~59 s on 4,000 spaces).
- Known limits of the guard hooks (record, do not chase): a command word or marker path built
  from a variable or a command substitution, an alias or function defined earlier in the same
  shell, a patch fed on stdin, a `cd` earlier in the same command, in-place editors it does not
  parse (`ed -s`, `awk -i inplace`), a wrapper with options before `gh`/`git` (`timeout N`,
  `nice -n N`, `env -u NAME`, `npx`), text piped into a shell, `eval` of a quoted redirect, an
  interpreter reading a heredoc. GitHub protected branches catch the push and merge cases; the
  Locked Core Check still catches a locked-file change in the PR. `hooks/tests/test-regressions.sh`
  pins every such probe as a `known limit` row; the parser is frozen, so a row flips only in a
  dev-brain PR that argues why the new rule cannot open another bypass.
- A check that guards files outside its own component never lives only in that component's
  suite: a component gate skipped on a docs-only PR let a cross-tree test merge green and go red
  on the next PR (IELTS bug-628). Before adding a cross-tree test, name the gate that runs it on
  the PR that can break it.
- A generated doc block is checked in a step that runs on every PR with no path filter
  (`--check` compares in memory and writes nothing: exit 0 current, 1 stale, 2 marker or parse
  error); the sibling generators share the `<!-- generated:<name>:start -->` / `end` markers and
  the exit codes.
- A required check must come from a workflow that starts on every PR, with the skip condition
  failing toward running: a job-level `if:` skip reports success; a workflow `paths` filter skip
  leaves the check pending forever. A skipped reusable-workflow job is reported under its
  unevaluated name expression, so skip at step level inside the called workflow.
- Never pipe into `grep -q` under `set -o pipefail`: grep exits at the first match, the writer
  gets SIGPIPE on inputs over the pipe buffer, and the pipeline reads as no-match; capture with
  `M=$(... | grep -E re || true); [ -n "$M" ]` or use a here-string. Pass `--no-renames` and
  `-c core.quotepath=off` to any `git diff --name-only` that gates a job. The same goes for
  `$(gh api ... || true)`: gh prints an HTTP error's JSON body on stdout, so the substitution
  keeps the error body as if it were the answer; branch on gh's exit status instead.
  `.github/scripts/lint-shell.sh` (synced, run by Locked Core on every pull request and by
  dev-brain CI) finds both in every tracked shell script; a deliberate use carries
  `# lint-shell: ok <reason>` on the same line. A lesson that is not loaded prevents nothing:
  the pattern was written twice in the bootstrap script while this rule existed.
- A `deployment_status` workflow that hands a secret to repo code runs that code FROM THE
  DEPLOYED COMMIT: the files it runs are guard files (locked, CODEOWNERS, approval paths), the
  guard script requires the platform bot as creator and THE preview host pattern, the header is
  attached per request to the preview origin only, and the secret is in the env of the final
  step only. The boundary is the platform's fork protection, confirmed by the operator before the
  secret exists.
- Advisory reports (coverage, dead code) never run inside a required job. A new gate starts
  advisory with a dated comment; after 7 clean days the operator adds its row to the required
  checks and to `GUARD_EXPECTED_ROW`, and a one-line PR flips the flag. On Actions, `run:` is
  `bash -e`: an advisory step captures the exit code (`rc=0; cmd || rc=$?`) and then decides.
- A workflow with a `push: main` trigger keeps its `paths:` list, the `changes` job's regex and
  the sibling workflow's pattern in step (all inside keep blocks).
- **A failed `gh api` call still prints the error JSON on stdout**, so `gh api ... > file`
  followed by a non-empty check can feed `{"message":"Server Error"}` into a write. Check the
  exit status and validate the payload's shape before any PUT.
- **A command file that contradicts the hooks is a regression even if nobody runs it:** every
  removed string gets a negative pin in `${CLAUDE_PLUGIN_ROOT}/scripts/ci/tests/autopilot-pins.sh`.
- **A test file that a deploy-time workflow runs with a secret is a guard file, not a test**
  (IELTS release-1966 F1): lock it in the same PR that gives the workflow the secret
  (`GUARD_APPROVAL_DIRS` for its directory, `GUARD_EXTRA_APPROVAL_PATHS_ERE` for single files,
  `LOCKED_RE`, CODEOWNERS).
