# dev-brain

One shared toolkit and knowledge base for every project, packaged as a Claude Code plugin and
loaded, not copied: fix a hook, a command or a lesson once here, bump the pin in each consumer,
and every project has it. This repository is also its own marketplace
(`.claude-plugin/marketplace.json` points at `./`).

It is the "second brain" of story-53-4: what one project learned becomes the next project's
guard, command and lesson, enforced by hooks and CI rather than remembered.

## What a consumer gets

| Component | Where | What it is |
|---|---|---|
| Hooks | `hooks/` | Eight hook scripts registered by `hooks/hooks.json`: the pre-bash and pre-edit guards (protected branches, GREEN-marker merges, locked files, markers, coverage floors, test deletion, PR size), the stop hook (lint and gates per touched component), session-start context plus the guards-loaded marker, the formatter, the board refresh after a plan edit, compaction context, the notification. Self-tests: `hooks/tests/run-all.sh` (its last line prints the case count). |
| Commands | `commands/` | 19 workflow commands, invoked as `/dev-brain:<name>`: `save`, `start`, `autoloop`, `autopilot`, `find-next`, `progress`, `sync-plan`, `troubleshoot`, `release-review`, `audit`, `verify`, `test`, `fix`, `research`, `screenshot`, `simplify`, `check-bugs`, `compact-checkpoint`, `promote-lesson`. |
| Agents | `agents/` | `dev-brain:security-reviewer` (the per-user ownership check is an unconditional P0; the tenant half applies only with a tenant module), `dev-brain:schema-guard` (read-only three-way schema compare), `dev-brain:autopilot-task`. |
| Skills | `skills/` | Path-scoped rules that load with matching files (`ci`, `tests`, `backend`, `frontend`, `monitoring`, `plan-docs`, `schema`), the plan templates and `plan.schema.json` (`plan-templates`), and the shared `lessons` (180 rows). |
| Scripts | `scripts/` | `ci/wait-green.sh` (waits for a PR's required rows, writes the GREEN marker), `ci/sync-brain.sh` (refreshes the consumer files GitHub cannot load from a plugin), `plan_lint.py`, `plan_migrate.py`, `plan_board.py`, `docs/prisma_to_mermaid.py`, `docs/openapi_to_table.py`, the release scripts `release/release_bump.py` (computes and writes the next version per component and the CHANGELOG section), `release/release_tag.py` (the fail-closed gates around a promotion and its tags) and `release/dependabot_check.py` (may Claude merge this Dependabot PR), with `release/release_config.py` (their config contract) and `release/release.config.example.json`, all stdlib. |
| Template | `template/` | What `sync-brain.sh` copies into a consumer: the CI workflows and scripts, `dependabot.yml`, `requirements-ci.txt`, `.semgrepignore`, the always-on rules `merge-gates.md` and `consoles.md`, and the CLAUDE.md core. |

This repository is public: it holds no secrets, no credentials and no project data (a history
scan with gitleaks and the contract test ran before it was opened), and consumers pin a full
40-character commit SHA, never a branch or a tag.

Nothing in the plugin names one project. A test (`scripts/ci/tests/test-literals.sh`) fails the
build on any app path, vendor fact, account id or private URL; `CONTRIBUTING.md` is the contract.

## Consuming the plugin

1. **Declare it**, pinned to a full 40-character commit SHA that is on this repository's
   `main`, in the project's `.claude/settings.json`: the `extraKnownMarketplaces` entry for this
   repository (`source.source` `github`, `source.repo` `grace188031/dev-brain`, `source.ref` the
   SHA, `autoUpdate` `false`) and `enabledPlugins` with `dev-brain@dev-brain`. The source is read with the operator's existing
   `gh`/`git` login; no token is ever written to a settings or workflow file. Each clone then
   runs `claude plugin install dev-brain@dev-brain --scope project`.
2. **Configure the guards**: copy `hooks/guard.conf.example` to `.claude/guard.conf` and set the
   protected branches, locked files, release tags, required CI rows, must-pass rules and stop-hook
   components. The file is parsed, never sourced, and is itself a guard (editing it needs the
   user's approval file).
3. **Configure the plan tools**: `plan_sync/board.config.json` lists each component's `plan.json`
   and holds the board options and the `generators` block (schema file, API app, generated docs).
   `scripts/devbrain_config.py` documents every key. For releases, `scripts/release/release.config.json`
   lists the components (their paths and version files), the changelog, the review record and the
   Dependabot manifests (`dependabot_files`); start from `scripts/release/release.config.example.json`,
   and `scripts/release/release_config.py` documents every key. The branches come from `.claude/guard.conf`.
4. **Sync the consumer files**: `bash ${CLAUDE_PLUGIN_ROOT}/scripts/ci/sync-brain.sh` copies the
   template files, preserving the project's own lines inside `# sync-brain:keep <name>` blocks and
   replacing the CLAUDE.md core between `<!-- dev-brain:core:start -->` and `<!-- dev-brain:core:end -->`.
   It prints the diff for a PR, touches nothing else, and a second run is a no-op (`--check`
   reports drift and a per-file keep-block report without writing). Before any write it exits 3
   when CLAUDE.md lacks the core markers, and 4 when an existing file has no keep markers while
   the template has some (a never-synced copy whose project values would take the template
   defaults; `--force-defaults` accepts that). Run `--check` first on a new consumer.
5. **Fail closed without the plugin**: the SessionStart hook writes
   `<git common dir>/dev-brain/guards-<session_id>`; the consumer keeps its own check in
   `.claude/settings.json` that denies `gh pr merge` and an `/autopilot` launch while that marker
   is absent (story-53-4 acceptance criterion; written in the consumer, not here).

Bumping the pin is a PR in the consumer like any dependency bump; its body carries
`git diff <old>..<new> -- .claude-plugin/ hooks/ agents/ commands/ skills/ scripts/ template/`
from this repository so the guard change is reviewed, not only a SHA.
The new pin must be a commit on `main` here: the consumer's `.github/scripts/plan-lint-ci.sh`
(synced from `template/`) fetches that commit, then fetches `main` and fails RED unless the pin is
an ancestor of it, so a commit that exists only on a fork, a pull-request ref or a side branch
cannot be pinned (v0.1.2). It also requires the marketplace entry to name this repository with
`autoUpdate: false`, so Claude Code installs exactly what CI certified.

## Developing

```
bash hooks/tests/run-all.sh
python3 -m unittest discover -s scripts/tests
python3 -m unittest discover -s scripts/release/tests
python3 scripts/plan_lint.py --root scripts/tests/fixtures/consumer      # TOTAL 0
for t in scripts/ci/tests/*.sh template/.github/scripts/test-*.sh template/.github/scripts/tests/*.sh; do bash "$t"; done
shellcheck -x -P SCRIPTDIR hooks/*.sh hooks/lib/*.sh hooks/tests/*.sh scripts/ci/*.sh scripts/ci/tests/*.sh template/.github/scripts/*.sh template/.github/scripts/tests/*.sh
claude plugin validate .
```

The self-tests need `git`, `jq`, `bash` 3.2+ and Python 3.9+; `gh`, `pnpm`, `uv`, `ruff`,
`osascript` and `powershell.exe` are stubbed. CI (`.github/workflows/ci.yml`) runs the same six
checks on every PR with no secret.

Every change goes through a PR into `main`. `main` is protected with the five CI jobs as required
checks (see "Protecting main" below); consumers pin commits, so a tag is a label for humans, never
the pin.

## Protecting main

Required status checks (the job names in `.github/workflows/ci.yml`): `Hook self-tests`,
`Python tools`, `sync-brain, template scripts, command pins, contract`, `shellcheck`,
`Plugin manifest`. Strict (branches must be up to date), no force pushes, no deletions, enforced
for administrators, a PR required before merging. Read back with
`gh api repos/<owner>/dev-brain/branches/main/protection`.
