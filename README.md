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
   `<git common dir>/dev-brain/guards-<session_id>`; the consumer's `.claude/settings.json`
   registers `.claude/scripts/brain-guard.sh`, which denies `gh pr merge` and an `/autopilot`
   launch while that marker is absent (story-53-4 acceptance criterion). The script and its
   self-test are synced from `template/.claude/scripts/` by step 4; the registration is the
   project's own (see "The fail-closed hook wiring" below).

### The fail-closed hook wiring

`brain-guard.sh` reads no plugin file, so it runs even when the plugin did not load (a fresh
clone before `claude plugin install`, a failed fetch, the plugin uninstalled). Claude Code only
runs it if the consumer's `.claude/settings.json` registers it. sync-brain does not own
`settings.json` (it holds the project's permissions and the plugin pin), so the wiring is copied
by hand once from `template/.claude/settings.example.json`, which holds exactly the hook entries
plus the `extraKnownMarketplaces.dev-brain` pin (its `ref` is forty zeros, a placeholder for the
real commit SHA) and `enabledPlugins`:

| Event | Matcher | Mode | What it does without the plugin's marker |
|---|---|---|---|
| `SessionStart` | (all) | `session` | warns (a SessionStart hook cannot block) |
| `UserPromptSubmit` | (all) | `prompt` | blocks a `/autopilot` or `/dev-brain:autopilot` prompt |
| `PreToolUse` | `Bash\|Monitor` | `bash` | denies `gh pr merge`, the REST merge endpoints and the GraphQL merge mutations; review-label writes; release-tag deletes and force-pushes, and force or delete pushes to a protected branch; any command naming a marker file |
| `PreToolUse` | `Skill\|Agent\|SlashCommand` | `tool` | denies the autopilot skill or command and the `autopilot-task` agent |
| `PreToolUse` | `Write\|Edit\|MultiEdit\|NotebookEdit` | `edit` | denies a Write or Edit of a marker file (`.claude/.approval-*`, `.claude/.green-*`, `dev-brain/guards-*`) |

The review label, the release-tag pattern and the protected branches come from the project's
`.claude/guard.conf` (`GUARD_REVIEW_LABEL`, `GUARD_RELEASE_TAG_ERE`, `GUARD_PROTECTED_BRANCHES`),
parsed, never sourced; without one the defaults lean to deny (see the script's header). With the
plugin's guards loaded every mode exits 0: the plugin's own hooks are then the guard.

Each command first resolves `"${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel)}/.claude/scripts/brain-guard.sh"`.
When that file exists and is not empty (`[ -s "$f" ]`), it runs it and turns any non-zero exit
into exit 2 (block), so a broken or half-written script denies instead of allowing; for an exit
other than 2 it prints one line naming the exit code and the restore commands. A script that is
present but failing therefore blocks every hooked call, prompts included, so recovery (the
plugin's `sync-brain.sh`, or `git checkout -- .claude/scripts/brain-guard.sh`) happens in a plain
terminal, not in the Claude session. When it is
missing or empty (a branch that deleted it, a checkout before the first sync), the
`elif grep -Eqi '...'` branch matches the WHOLE raw hook input (the JSON on stdin: command,
prompt, file path, cwd, everything) against one fallback pattern, the same in all five entries:

```
merge|autopilot|\.approval-|\.green-|dev-brain/guards-|label|--force|--delete|--mirror|--prune|push.*[[:space:]](-[a-z]*[fd]|[+:])|tag[[:space:]](.*[[:space:]])?-[a-z]*[df]|release[[:space:]]+delete|refs/tags
```

and exits 2 on a match, with a message saying how to restore the script (run the plugin's
`sync-brain.sh`, or `git checkout -- .claude/scripts/brain-guard.sh`). So with the script missing,
merges, `/autopilot`, anything naming a label, force, delete, prune and mirror pushes, `git tag
-d/-f`, `gh release delete`, tag refs and marker files are all denied, and so is any other call
whose input merely contains one of those words: a prompt that says "merge", or a session whose
cwd is `/Users/u/emergency-app`, is blocked too. A new consumer therefore runs its first sync
(which creates the script) before starting a Claude session in the repository, or expects those
denials until the script exists. `test-brain-guard.sh` checks that each of the five modes is
registered exactly once (other hooks, with or without a `command`, are ignored), that all five
carry the same fallback, that the missing, zero-byte and failing-script cases deny, and that an
ordinary call still runs; it reads `.claude/settings.json` (or `BRAIN_GUARD_SETTINGS`; dev-brain's
CI points it at the example).

The hook commands changed in the version after v0.1.4 (the `edit` entry is new, and all five use
`[ -s ]`, the exit-code mapping and the wider fallback): every existing consumer copies the five
entries from `template/.claude/settings.example.json` into its `.claude/settings.json` in the
same PR as that pin bump. The synced `test-brain-guard.sh` requires them, so the consumer's Guard
self-tests job is red until they are there.

Consumer impact: a consumer that already keeps its own `brain-guard.sh` and
`test-brain-guard.sh` gets them replaced by the synced copies at its next pin bump (they have no
keep blocks, so they are byte-identical to the template afterwards and `--check` reports any
local edit as drift). Both paths belong in `locked-core.yml` `LOCKED_RE` (the template default
has `^\.claude/scripts/`) and in CODEOWNERS. `locked-core.yml` runs the self-test from a fixed
line just above the `guard-tests` keep block, so a consumer that already runs it inside that
block removes its own line there (else it runs twice).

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
BRAIN_GUARD_SETTINGS=template/.claude/settings.example.json bash template/.claude/scripts/tests/test-brain-guard.sh
shellcheck -x -P SCRIPTDIR hooks/*.sh hooks/lib/*.sh hooks/tests/*.sh scripts/ci/*.sh scripts/ci/tests/*.sh template/.github/scripts/*.sh template/.github/scripts/tests/*.sh template/.claude/scripts/*.sh template/.claude/scripts/tests/*.sh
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
