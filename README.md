# dev-brain

I build more than one app with Claude Code, and I got tired of fixing the same mistake twice.
A guard I wrote in one project was missing in the next. A lesson one app paid for was
forgotten by the time I started another.

dev-brain is my answer: one shared toolkit and memory, packaged as a Claude Code plugin.
Every app loads it at a pinned release instead of copying it. I fix a guard, a command or a
lesson once here, release it, and every app has it after its next pin bump.

## How it works

```mermaid
flowchart TD
    subgraph BRAIN["dev-brain (this repository)"]
        REL["Release: a v-tag on main"]
        STG["staging branch: lessons wait here"]
        GATE{"Lesson gate: only new lesson rows, no secrets, no duplicates?"}
        REVIEW["Maintainer reads the batch and releases it into main"]
    end

    subgraph APP["Your app"]
        PIN["Pin the release by its full commit SHA"]
        SESSION["A Claude Code session loads the hooks, commands, agents and skills"]
        WORK["Work on a story with /dev-brain:start, autoloop or autopilot"]
        GUARD{"Guards and CI: protected branch, locked files, tests, coverage"}
        MERGE["Pull request merged after CI is green"]
        LESSON["A lesson is written in plan_sync/LESSONS.md"]
        SEND["/dev-brain:save or /dev-brain:promote-lesson asks you once, then opens one lesson PR"]
    end

    REL --> PIN --> SESSION --> WORK --> GUARD
    GUARD -- "blocked: fix it" --> WORK
    GUARD -- "pass" --> MERGE --> LESSON --> SEND --> GATE
    GATE -- "pass: dev-brain merges it" --> STG
    GATE -- "fail: stays open for the maintainer" --> REVIEW
    STG --> REVIEW --> REL
```

## Why I built it this way

**Rules that are enforced, not remembered.** I do not trust a reminder in a prompt, so the
rules are hooks. They run before a shell command, before a file edit and at the end of a
turn. They stop a push to a protected branch, a merge before CI is green, an edit to a locked
file, a deleted test and a lowered coverage floor. If the plugin is not loaded at all, a
small script in the app blocks merges, so a session never runs unguarded without me noticing.

**Nothing changes under an app's feet.** An app names one exact dev-brain commit: the full
SHA a `v<version>` tag points at. It stays on that commit until someone bumps the pin in a
pull request, and the app's own CI checks that the pin is a real release.

**The daily work is a handful of commands.** `/dev-brain:start` picks up a story,
`/dev-brain:autoloop` and `/dev-brain:autopilot` carry it through, `/dev-brain:save` closes
it after the merge, and `/dev-brain:release-review` prepares a release.

**What one app learns, every app gets.** This is the part I care about most. When an app
learns something the hard way, it writes one line in its `plan_sync/LESSONS.md`.
`/dev-brain:save` or `/dev-brain:promote-lesson` asks me once, then sends up to 10 lessons
here in one public pull request into the `staging` branch.

**A lesson is checked by a machine, then read by me.** A lesson is an instruction to every
agent in every app, so it does not go straight in. The "Lesson gate" check passes only a pull
request that adds new lesson rows and nothing else, with no secret and no duplicate, and
dev-brain then merges it into `staging` by itself. I read the waiting lessons as a batch and
release them into `main`. An app gets them with a later release and its own pin bump.

**No stored credentials, anywhere.** This repository is public and holds no token, no secret
and no project data. Apps fetch it without a token.

## How an app releases: patch, minor and major

Every app that loads dev-brain gets the same release flow. Daily work lands on the app's
`staging` branch. A release is one pull request from `staging` into `main`, and the version
number is worked out from what that release contains, not picked by hand.

```mermaid
flowchart LR
    WORK["Feature and fix PRs land on staging"] --> RPR["Release PR: staging into main"]
    RPR --> RR["/dev-brain:release-review reads the whole release"]
    RR --> BUMP["Version and changelog are written from the merged PRs"]
    BUMP --> YES{"I say merge"}
    YES --> TAG["Tag on main, one per app: app-vX.Y.Z"]
    TAG --> LIVE["Deploy is verified"]
    LIVE -- "bug found in production" --> BACK["Roll back to the previous tag in the hosting console"]
    BACK --> FIX["A fix PR lands on staging"]
    FIX --> RPR
```

| Release | Example | When |
|---|---|---|
| Patch | 1.4.2 to 1.4.3 | Only fixes, chores, docs, refactors or dependency updates. This is the bug-fix release. |
| Minor | 1.4.3 to 1.5.0 | At least one feature (a `feat/` branch). |
| Major | 1.5.0 to 2.0.0 | A breaking change, marked with `!` in the PR title, for example `feat(api)!: ...`. |

A few rules I hold every app to:

- **The highest level wins.** One feature among ten fixes makes the release a minor.
- **Before 1.0.0, a breaking change bumps the minor** (0.2.3 to 0.3.0), as SemVer allows.
- **Each deployable part has its own version and tag.** A release that only touches the
  frontend tags only the frontend; the backend keeps its version.
- **A bug in production is rolled back first, then fixed forward.** I redeploy the previous
  tag in the hosting console, the fix goes through `staging` like any other change, and it
  ships as a patch release. A hotfix straight into `main` is never allowed, and the guards
  deny it.
- **A tag is never moved.** A wrong release is answered by the next patch release.

The steps are in `/dev-brain:save` (Step 12) and `/dev-brain:release-review`; the version
rules are in `scripts/release/release_bump.py`.

## Database design and schema changes

A database mistake is the expensive kind, so every app gets the same design document and the
same order of work for a table change.

```mermaid
flowchart LR
    OWNER["1. Change the schema in the one tool that owns it"] --> MIG["2. Generate the migration with that tool (the agent asks first)"]
    MIG --> MIRROR["3. Update the mirror model in the backend (locked: needs my approval)"]
    MIRROR --> CHECK{"4. Owner and mirror match?"}
    CHECK -- "no" --> MIRROR
    CHECK -- "yes" --> DOC["5. Regenerate DATABASE.md and commit it"]
```

What an app gets:

| Piece | What it does |
|---|---|
| A design document starter | `plan_sync/DATABASE.md`, with the entity-relationship diagram and the enum tables. The starter is `skills/arch-docs/DATABASE_TEMPLATE.md`. |
| A generator that keeps the diagram true | `scripts/docs/prisma_to_mermaid.py` rewrites the diagram from the schema file, and CI fails when the document is out of date. |
| The schema rules | The order above, loaded whenever a schema, model or migration file is edited (`skills/schema/SKILL.md`). |
| A checking agent | `dev-brain:schema-guard` compares the schema owner with the mirror models. It only reads. |
| Guards | The schema file and the mirror models are locked files: an edit needs my approval, and the pull request needs the security review label. |
| A check before each story | `/dev-brain:start` reads the story against `DATABASE.md` when it touches models. |

Two rules I do not bend:

- **One tool owns every table.** There is never a second migration tool next to it.
- **The agent never runs a migration without asking.**

Where it fits and where it does not:

- The document, the order of work, the locked files and the story check work for any app.
- The diagram generator reads one schema language (for example a Prisma schema). An app with
  another tool leaves the generator off and keeps the diagram by hand.
- The rules assume one owner and one mirror (for example Prisma owns, SQLAlchemy mirrors). An
  app where a single tool does both skips the mirror steps.
- Comparing against the live database is set up per app, with the app's own read-only
  database connection. The plugin's agent reads files only.

The same starter set covers the other design documents: architecture, flowchart, API
contract, security and logging contract (`skills/arch-docs/`).

## Which tech stack it fits

I built dev-brain for the kind of web app I keep building, so that is where it is strongest.

| Part of the app | What dev-brain knows best |
|---|---|
| Backend | A Python API service, with `uv`, `ruff`, `pytest` and `mypy` |
| Frontend | A Next.js-style app in TypeScript with server-side (BFF) routes, with `pnpm`, ESLint and Playwright |
| Database | One tool owns the schema and the other runtime mirrors it, for example Prisma owns and SQLAlchemy mirrors |
| Monitoring | An error tracker SDK such as Sentry |
| CI and hosting of code | GitHub, GitHub Actions and pull requests |
| Security scanning | Built in, no account needed: Semgrep for the code, gitleaks and secretlint for secrets, `pnpm audit`, `npm audit` and `pip-audit` for dependencies, Dependabot for updates, and the `security-reviewer` agent on every change |
| Hosting and database provider | Your choice. Vercel, Railway, Neon and Sentry appear in the rules and lessons as examples of a role, not as requirements |
| AI features | LLM pipelines inside the app |

Not everything is tied to that stack:

- **Works with any stack.** The guards, the workflow commands, the plan tools and the release
  scripts read their commands and paths from the app's own `.claude/guard.conf` and config
  files. The lint, test and type-check commands the guards run are whatever the app sets. The
  app does need git, GitHub and Claude Code.
- **Tied to the stack above: the coding rules.** The rules in `skills/` load by file type
  (`*.py`, `*.ts`, `prisma/`, and so on) and speak about Python, Next.js and Prisma. On
  another stack they simply do not load, or do not apply.
- **Tied to the stack above: the CI workflows.** The workflows copied into every app are
  written for these tools, and only the directories, lockfile paths and a few commands are
  the app's to edit:
  - `ci.yml` installs and runs the frontend with `pnpm` and Node;
  - `backend-ci.yml` uses `uv`, `ruff`, `mypy` and `pytest`;
  - the secrets scan expects a `package.json` at the repository root;
  - dependency updates come from Dependabot (`uv` and `npm`), and static analysis from
    Semgrep.
- **Tied to one host: the preview smoke test.** `preview-smoke.yml` only acts on a Vercel
  preview deployment. On any other host it never runs, or ends green with a "not configured"
  warning. It is not a required check. There is no switch to turn it off yet.
- **Your choice: an outside scanner or firewall.** A security platform or an in-app firewall
  (for example Aikido) is connected in that service's own console, per app. I keep it out of
  dev-brain on purpose: it needs an account, and dev-brain stores no token. The always-loaded
  console rules cover it as "the scanner".
- **Optional and tool-specific: the doc generators.** One reads a Prisma schema and one reads
  a FastAPI app. An app without them leaves the `generators` settings empty and writes those
  docs by hand.

I have only run it on apps of this kind. On a different stack, expect the guards to work, the
coding rules to be thin, and the CI workflows to need replacing.

## What it can learn

The shared lessons file has eight sections, and a lesson from any app can go into one of them:

1. Process: how we work with Claude Code
2. CI and release
3. Data and schema
4. Observability
5. Security
6. Frontend
7. Backend
8. LLM pipelines

Sections 1, 2 and 5 are mostly independent of the stack, so an app in any language can add
to them and benefit from them. Sections 3, 4, 6, 7 and 8 are where stack-specific lessons
go, and today they are written from the stack above.

Two limits are on purpose:

- **A lesson about one app's own business rules stays in that app.** It belongs in that
  app's `plan_sync/LESSONS.md`, not here.
- **A new area needs me.** The automatic path only adds rows to the sections that exist. A
  new section, for example for a mobile app or another backend language, is a normal pull
  request into `main` that I review.

## Where to go next

| I want to | Read |
|---|---|
| Check whether my stack fits | [Which tech stack it fits](#which-tech-stack-it-fits) |
| Start a new app | [New consumer bootstrap](#new-consumer-bootstrap) |
| Add dev-brain to an existing app | [Consuming the plugin](#consuming-the-plugin) |
| Release an app, or fix a bug in production | [How an app releases](#how-an-app-releases-patch-minor-and-major) |
| Change a database table | [Database design and schema changes](#database-design-and-schema-changes) |
| Move an app to a newer release | [Bumping the pin](#bumping-the-pin) |
| See every part of the plugin | [What a consumer gets](#what-a-consumer-gets) |
| Send a lesson, or release a batch of them | [`CONTRIBUTING.md`](CONTRIBUTING.md) |
| Change dev-brain itself | [Developing](#developing) and [`CONTRIBUTING.md`](CONTRIBUTING.md) |
| See why it is built this way | [`docs/adr/README.md`](docs/adr/README.md) |
| See what changed in each release | [`CHANGELOG.md`](CHANGELOG.md) |

The rest of this page is the reference. This repository is also its own marketplace
(`.claude-plugin/marketplace.json` points at `./`). It is the "second brain" of story-53-4:
what one project learned becomes the next project's guard, command and lesson, enforced by
hooks and CI rather than remembered.

## What a consumer gets

| Component | Where | What it is |
|---|---|---|
| Hooks | `hooks/` | Eight hook scripts registered by `hooks/hooks.json`: the pre-bash and pre-edit guards (protected branches, GREEN-marker merges, locked files, markers, coverage floors, test deletion, PR size), the stop hook (lint and gates per touched component), session-start context plus the guards-loaded marker (and, in an app, a count-only line when its `plan_sync/LESSONS.md` holds lessons the loaded release does not; it works offline, so it also counts lessons already sent to `staging` and not yet released, and points at `/dev-brain:promote-lesson --sweep`), the formatter, the board refresh after a plan edit, compaction context, the notification. Self-tests: `hooks/tests/run-all.sh` (its last line prints the case count). |
| Commands | `commands/` | 19 workflow commands, invoked as `/dev-brain:<name>`: `save`, `start`, `autoloop`, `autopilot`, `find-next`, `progress`, `sync-plan`, `troubleshoot`, `release-review`, `audit`, `verify`, `test`, `fix`, `research`, `screenshot`, `simplify`, `check-bugs`, `compact-checkpoint`, `promote-lesson`. After a merge, `save` sends the lessons the PR added to the project's `plan_sync/LESSONS.md` to dev-brain (Step 11a: `promote-lesson --from-pr`, at most 10 per save), asking once for all of them before anything is published; `promote-lesson` drops a line refused by shape (`lessons_check.py scan`: the pattern filter, plus gitleaks' default rules when gitleaks 8.19.0 or later is installed), by the Lesson gate's text rules or as a duplicate, then opens ONE lesson PR with one commit into dev-brain's public `staging` branch. dev-brain merges that PR itself once its required check "Lesson gate" passes with the lesson-only rule (the gate workflow's "Lesson auto-merge" job, `docs/adr/0009-dev-brain-merges-lesson-prs-itself.md`): the agent never merges and never turns auto-merge on, and nobody types a merge command. The maintainer reviews the lessons waiting on `staging` in a batch and releases them into `main`; an app gets them with the next dev-brain release and its own pin bump (`CONTRIBUTING.md`, "Sending a lesson from an app" and "Releasing a lesson batch"; `docs/adr/0007-lessons-land-on-staging-and-release-in-reviewed-batches.md`). A draft check for a mechanically checkable lesson goes in a separate PR into dev-brain's `main` for the maintainer's review. `promote-lesson --sweep` and `--all` compare with `staging` and the open lesson PRs, so a lesson already sent is not listed again. The lesson PR is public: with `GUARD_PROJECT_NICKNAME` set in the consumer's committed `.claude/guard.conf`, its origin, commit, title, body and branch name the nickname and the date (plus a story or bug id the lesson line carries), with no repo name, path, line or PR number; without it, the origin names the consumer repo (`owner/name`), the file path and line, the date and the merged PR's number, and the publish confirmation says so. The lesson line itself is published verbatim either way. |
| Agents | `agents/` | `dev-brain:security-reviewer` (the per-user ownership check is an unconditional P0; the tenant half applies only with a tenant module), `dev-brain:schema-guard` (read-only three-way schema compare), `dev-brain:autopilot-task`. |
| Skills | `skills/` | Path-scoped rules that load with matching files (`ci`, `tests`, `backend`, `frontend`, `monitoring`, `plan-docs`, `schema`), the plan templates and `plan.schema.json` (`plan-templates`), the starters for the `plan_sync/` architecture docs (`arch-docs`), and the shared `lessons` (one table row per lesson). |
| Scripts | `scripts/` | `ci/wait-green.sh` (waits for a PR's required rows, writes the GREEN marker), `ci/sync-brain.sh` (refreshes the consumer files GitHub cannot load from a plugin), `plan_lint.py`, `plan_migrate.py`, `new-app.sh` (the one-script path for a new app from an app template), `update-plugin.sh` (the pin bump: `--prepare` makes the bump PR's changes before it, the default mode makes the local plugin match the merged pin and verifies it, `--check` only reads), `lib/plugin-install.sh` (the pin, install and settings-restore logic those two share), `plan_board.py`, `lessons_check.py` (the lesson loop's shape, secret scan, duplicate, sweep and append checks; `lessons-gitleaks.toml` is its gitleaks config), `docs/prisma_to_mermaid.py`, `docs/openapi_to_table.py`, the release scripts `release/release_bump.py` (computes and writes the next version per component and the CHANGELOG section), `release/release_tag.py` (the fail-closed gates around a promotion and its tags) and `release/dependabot_check.py` (may Claude merge this Dependabot PR), with `release/release_config.py` (their config contract) and `release/release.config.example.json`, all stdlib. |
| Template | `template/` | What `sync-brain.sh` copies into a consumer: the CI workflows and scripts, `dependabot.yml`, `requirements-ci.txt`, `.semgrepignore`, the always-on rules `merge-gates.md` and `consoles.md`, the fail-closed check `.claude/scripts/brain-guard.sh` and its self-test `.claude/scripts/tests/test-brain-guard.sh`, the GitHub-side setup script `.github/scripts/bootstrap.sh` and its self-test, the shell lint `.github/scripts/lint-shell.sh` and its self-test (Locked Core runs the lint on every pull request over every tracked shell script: a pipe into a quiet `grep` under `pipefail` and a `$(gh api ... || true)` are findings, a deliberate use carries `# lint-shell: ok <reason>` on the same line), the weekly `lessons-sweep.yml` (not a required check; it opens one issue listing the project lessons not yet in dev-brain, compared with dev-brain's `staging`, where sent lessons wait before a release, and with `main` plus a warning when `staging` cannot be fetched), the weekly `sync-drift.yml` and its script `.github/scripts/sync-drift.sh` with its self-test (not a required check; it runs the pinned plugin's `sync-brain.sh --check` and is red on drift, so a hand-edited synced file or a pin moved without a sync shows within a week; a failed scheduled run emails the watchers, no issue is opened), and the CLAUDE.md core. Not synced: `template/.claude/settings.example.json`, which a consumer copies by hand into its `.claude/settings.json` once. |

This repository is public (since 2026-12-01): it holds no secrets, no credentials and no project
data (a history scan with gitleaks and the contract test ran before it was opened). Anyone can
fetch it with no token, and consumer CI does. Consumers pin a full 40-character commit SHA, never
a branch name or a tag name, and that commit is a release: the commit a `v<version>` tag points at.

Nothing in the plugin names one project. A test (`scripts/ci/tests/test-literals.sh`) fails the
build on any app path, vendor fact, account id or private URL; `CONTRIBUTING.md` is the contract.

## Consuming the plugin

> **No guards until the plugin is installed.** A fresh clone, and a Claude Code cloud session,
> run WITHOUT the plugin's guards until the plugin is installed in them. An Anthropic-hosted
> cloud session does not add the marketplaces a repository lists under
> `extraKnownMarketplaces` (Claude Code docs, plugins/loading, "Plugins shared through a
> repository"). The synced fail-closed `brain-guard.sh` is the mitigation (see "The fail-closed
> hook wiring"). GitHub branch protection plus the review label remain the boundary.

A new repository made from an app template follows "New consumer bootstrap" below, step by
step. The list here is the reference for each part.

1. **Declare it**, pinned to a release of this repository, in the project's
   `.claude/settings.json`: the `extraKnownMarketplaces` entry for this repository
   (`source.source` `github`, `source.repo` `grace188031/dev-brain`, `source.ref` the full
   40-character SHA the release tag points at, `git rev-parse 'v<version>^{commit}'`,
   `autoUpdate` `false`) and `enabledPlugins` with `dev-brain@dev-brain`. The repository is
   public, so no token is needed, and none is ever written to a settings or workflow file. Each
   clone then installs it (`claude plugin install dev-brain@dev-brain --scope project`; to move
   to a new pin, `claude plugin update`, see "Bumping the pin" below).
2. **Configure the guards**: copy `hooks/guard.conf.example` to `.claude/guard.conf` and set the
   protected branches, locked files, release tags, required CI rows, must-pass rules and stop-hook
   components, plus `DEV_BRAIN_VERSION=<x.y.z>`, the `plugin.json` version of the pinned commit.
   The file is parsed, never sourced, and is itself a guard (editing it needs the user's approval
   file).
3. **Configure the plan tools**: `plan_sync/board.config.json` lists each component's `plan.json`
   and holds the board options and the `generators` block (schema file, API app, generated docs).
   `scripts/devbrain_config.py` documents every key. For releases, `scripts/release/release.config.json`
   lists the components (their paths and version files), the changelog, the review record and the
   Dependabot manifests (`dependabot_files`); start from `scripts/release/release.config.example.json`,
   and `scripts/release/release_config.py` documents every key. The branches come from `.claude/guard.conf`.
4. **Sync the consumer files**: `bash <plugin root>/scripts/ci/sync-brain.sh --root .` copies the
   template files, preserving the project's own lines inside `# sync-brain:keep <name>` blocks and
   replacing the CLAUDE.md core between `<!-- dev-brain:core:start -->` and `<!-- dev-brain:core:end -->`.
   It prints the diff for a PR, touches nothing else, and a second run is a no-op (`--check`
   reports drift and a per-file keep-block report without writing). Before any write it exits 3
   when CLAUDE.md lacks the core markers, and 4 when an existing file has no keep markers while
   the template has some (a never-synced copy whose project values would take the template
   defaults; `--force-defaults` accepts that). Run `--check` first on a new consumer.
   `<plugin root>` is the installed plugin's directory: the SessionStart hook prints it
   ("dev-brain plugin <version> loaded from <plugin root>"). This README is not a plugin file,
   so `${CLAUDE_PLUGIN_ROOT}` is not set in your shell.
5. **Fail closed without the plugin**: the SessionStart hook writes
   `<git common dir>/dev-brain/guards-<session_id>`; the consumer's `.claude/settings.json`
   registers `.claude/scripts/brain-guard.sh`, which denies merges, `/autopilot` launches and
   the other actions listed below while that marker is absent (story-53-4 acceptance
   criterion). The consumer does not write this check: the script and its self-test are synced
   from `template/.claude/scripts/` by step 4. Only the registration in `.claude/settings.json`
   is copied by hand, once, from `template/.claude/settings.example.json` (see "The fail-closed
   hook wiring" below).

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

### Bumping the pin

Bumping the pin is a PR in the consumer like any dependency bump; its body carries
`git diff <old>..<new> -- .claude-plugin/ hooks/ agents/ commands/ skills/ scripts/ template/`
from this repository so the guard change is reviewed, not only a SHA.
The new pin must be a commit on `main` here: the consumer's `.github/scripts/plan-lint-ci.sh`
(synced from `template/`) fetches that commit with no token, then fetches `main` and fails RED
unless the pin is an ancestor of it, so a commit that exists only on a fork, a pull-request ref or
a side branch cannot be pinned (v0.1.2). It also requires the marketplace entry to name this
repository with `autoUpdate: false`, so Claude Code installs exactly what CI certified.

Pin releases only. `plan-lint-ci.sh` also requires the pinned
commit to be the target of the `v<version>` tag that matches its `.claude-plugin/plugin.json`
version, and `.claude/guard.conf` to say `DEV_BRAIN_VERSION=<x.y.z>` with that same version. The
plugin's SessionStart hook prints a WARNING when the loaded plugin's version differs from
`DEV_BRAIN_VERSION`.

**Two commands: `scripts/update-plugin.sh`.** Before the PR, in a plain terminal (not a Claude
Code session), from a dev-brain clone checked out at the release (`git -C <dev-brain clone> fetch
--tags origin` first):

```
git -C <dev-brain clone> checkout v<version>
cd <consumer checkout> && bash <dev-brain clone>/scripts/update-plugin.sh --prepare
```

`--prepare` refuses a dev-brain checkout that is dirty, not exactly on its `v<version>` tag, or
not on `origin/main` (the facts consumer CI checks), and a consumer whose working tree is not
clean or whose pin does not validate. Every mode first reads `~/.claude/settings.json` and the
consumer's untracked `.claude/settings.local.json`: a dev-brain `extraKnownMarketplaces` entry
off the target pin (or a file it cannot read) refuses, naming the file and the fix (below). A
branch `chore/root/dev-brain-v<version>` that already exists is reused only when its tip, local
and on origin (read live with `git ls-remote`), is the base commit; one behind the base is
refused with "delete it", and nothing is ever deleted or forced. It then does the hand steps below in the working tree: a
branch `chore/root/dev-brain-v<version>` from the integration branch, the one `ref` string in
`.claude/settings.json` and the `DEV_BRAIN_VERSION` line in `.claude/guard.conf` edited in
place, the local plugin updated (and `.claude/settings.json` settled against that edit, as in
"The settings.json rewrite" below), the install record verified, `sync-brain.sh --check` and
the sync from the release checkout, the synced self-tests and `check-conf.sh` (one PASS or FAIL
line each; `--full` adds `plan-lint-ci.sh guards`, the whole hook suite), the sync-brain check
again after the sync (drift left is a FAIL), the new version's plan lint (`plan_lint.py`, as CI
runs it; a missing `plan_sync/board.config.json` is a FAIL when a consumer workflow runs
`plan-lint-ci.sh plans`; the generator checks CI runs are named, not run), and the "Upgrading
from" notes of every release since the pin, oldest first. It stops before any commit: the
upgrade notes' hand edits, the review, the commit and PR (`/dev-brain:save` or by hand), your
review label, the merge and the session restart stay yours. `--dry-run` prints every edit and
command; it still reads remote state (the two `git fetch` calls of step 0, which update only
remote-tracking refs), but it writes nothing in the consumer and calls no `claude`. An older
release is refused unless `--allow-downgrade`. The synced self-tests it runs are only copies
byte-identical to the release's `template/` without a `sync-brain` keep block: one with a keep
block (today `test-detect-changes.sh`) carries the project's own lines, so it is listed as "not
run here" and left to CI.

After the PR merges, on each machine with a clone of the consumer (pull first), run the default
mode from that consumer checkout, with any dev-brain checkout or the installed plugin root:

```
bash <dev-brain clone or plugin root>/scripts/update-plugin.sh
```

It reads the committed pin and `DEV_BRAIN_VERSION`, runs `claude plugin marketplace update
dev-brain` (or `marketplace add <repo>#<pin> --scope project` when the marketplace is unknown)
and `claude plugin update dev-brain@dev-brain --scope project`, restores
`.claude/settings.json` only when the change is the known rewrite, and fails (exit 1) unless the
install record (`installed_plugins.json`) has a project-scope entry for this project and every
entry for this project is at `DEV_BRAIN_VERSION` and the pinned commit; a user-level install of
the plugin at another commit is a WARNING and also leaves the run unverified (which one Claude
Code loads is not verified). Any other file the `claude` commands changed fails the run too,
listed, nothing reverted. Then restart the session; SessionStart must read "dev-brain plugin <version>
loaded". On the machine that ran `--prepare` this is usually already true. `--check` makes the
same reads without running `claude` (exit 0 in step, 1 not), and also says whether the dev-brain
checkout it runs from is a newer release than the pin.

Do not keep a dev-brain `extraKnownMarketplaces` entry in `~/.claude/settings.json` or in the
project's `.claude/settings.local.json`; the project's `.claude/settings.json` is the only pin. A
user-level copy goes stale at the next bump (observed: `claude plugin update` then reported an old
version as the latest; whether Claude Code reads the key from `settings.local.json` is not
verified, so it may). Every mode refuses at step 0 while such an entry is off the target pin (one
at the pin is a WARNING), and prints the fix: remove the entry by hand, then the plugin commands,
`--check` and a restart. The script never edits those files.

**Rollout order.** Bump the canary app first, and the other apps after the canary's bump PR is
green. A security release may skip the wait. An app may skip a release and take a later one:
`--prepare` prints the upgrade notes of every release in between, and meanwhile the weekly Sync
Drift workflow keeps the app's current pin honest. No workflow opens the bump PR in this
release.

The hand steps, for reference (what `--prepare` and the default mode do). An existing consumer
bumps in ONE PR, in this order:

1. Set `source.ref` in `.claude/settings.json` to the release commit,
   `git rev-parse 'v<version>^{commit}'`, and `DEV_BRAIN_VERSION` in `.claude/guard.conf` to
   `<version>`.
2. Run `claude plugin update dev-brain@dev-brain --scope project` and restart the session, so
   the new plugin root exists locally. The SessionStart line prints it ("dev-brain plugin
   <version> loaded from <plugin root>"). `claude plugin install` does not upgrade an installed
   plugin.
3. Run `bash <plugin root>/scripts/ci/sync-brain.sh --root . --check`, read the keep-block
   report, then run the sync (the same command without `--check`).
4. Apply the release's upgrade steps from `CHANGELOG.md` (and the subsection below). The sync
   never edits a keep block or `.claude/settings.json`; those edits are yours.
5. Run the synced self-tests the Guard self-tests job runs:
   `bash .github/scripts/test-detect-changes.sh`,
   `bash .github/scripts/tests/test-plan-lint-ci.sh`,
   `bash .claude/scripts/tests/test-brain-guard.sh`, and
   `DEV_BRAIN_ROOT=<plugin root> bash .github/scripts/plan-lint-ci.sh guards`.
6. Open the PR. It touches locked files, so it needs the user's review label.

No pull-request workflow runs `sync-brain.sh --check`, so the bump PR's CI does not flag a
bumped pin with stale synced files: step 3 is the check (the weekly Sync Drift workflow finds
it later).

**The settings.json rewrite.** Observed with Claude Code 2.1.331, not documented: `claude plugin
install` can reorder the keys of `.claude/settings.json` (same content), and `claude plugin
marketplace add --scope project` also drops `"autoUpdate": false` from the marketplace entry.
The committed file is the reviewed, locked one, so after either command check that
`git diff -- .claude/settings.json` shows only that, then restore it:
`git restore .claude/settings.json`. Any other difference is not this rewrite: read it before
restoring anything. `scripts/new-app.sh` (a new app) and `scripts/update-plugin.sh` (a bump)
make this check and restore the file only in those two cases; the logic they share is
`scripts/lib/plugin-install.sh`.

Claude Code installs a new copy of a plugin only when its version changes, and it reads the
`plugin.json` `version` first. A pin moved to a later commit with the same version would leave
every local install on the old code while CI certifies the new one. That is why a pin must be
a release.

#### Upgrading to v0.1.10 from v0.1.9

- The bump: from a dev-brain clone checked out at `v0.1.10`, run
  `bash <clone>/scripts/update-plugin.sh --prepare` in this checkout. The sync rewrites the
  weekly lessons sweep (`lessons-sweep.sh`, its self-test and `lessons-sweep.yml`, your keep
  blocks kept); nothing to hand-edit. Never set `DEV_BRAIN_BRANCH` in `lessons-sweep.yml`: it
  is the fetch step's branch for the pin's provenance check, which must stay on `main` (the
  synced self-test fails on it); the sweep reads its own name, `LESSONS_SWEEP_BRANCH`, for the
  self-test only.
- If `.claude/guard.conf` sets `GUARD_PROJECT_NICKNAME`, it must not name the repository
  (equal to or containing its name, or `owner/name`): `/dev-brain:promote-lesson` now stops on
  it, and CI does not check it.
- Lesson PRs now go to dev-brain's `staging`. The agent never merges them and never turns
  auto-merge on; paste the one `! gh pr merge ... --auto ...` line it prints to let the PR merge
  once the "Lesson gate" check passes. (Since ADR 0009, dev-brain merges a lesson PR itself.
  v0.1.10 still prints the line: do not paste it, above all when the PR's "Lesson auto-merge"
  job is red, where it would merge a stale verdict at once, whatever dev-brain's "Allow
  auto-merge" setting is.)
- A new session-start line counts the lessons in `plan_sync/LESSONS.md` that the loaded
  release lacks, already-sent ones included; `/dev-brain:promote-lesson --sweep` says which
  still need sending. The weekly sweep compares with `staging` once the bump reaches your
  default branch (until then it lists lessons already on `staging` as missing).
- The full list is in CHANGELOG.md, "Upgrading from v0.1.9".

#### Upgrading to v0.1.9 from v0.1.8

- The bump: from a dev-brain clone checked out at `v0.1.9`, run
  `bash <clone>/scripts/update-plugin.sh --prepare` in this checkout.
- One hand edit: in `.github/workflows/locked-core.yml`, inside the `plan-lint-paths` keep
  block, keep your pattern and end the `PLAN=` line the way the `GUARDED=` line below it ends:
  `PLAN=$(grep -E '<your pattern>' <<< "$CHANGED") || [ "$?" -eq 1 ] || { echo "::error::Decide: the plan path match failed."; exit 1; }`.
  Make the edit and run `bash .github/scripts/test-detect-changes.sh` until it passes BEFORE you
  push the bump PR: the sync never changes a keep block, and `--prepare` does not run that
  script, so it will not show the failure (CI will, the bump PR's Guard self-tests included).
  The workflow must hold exactly one `PLAN=` line (replace the old one, do not add a second),
  and the line must match exactly apart from your pattern: leading spaces are free, but no tab
  indent, trailing spaces, CRLF line ending, trailing comment or error text of your own, and no
  single quote in the pattern.
- `--prepare` now says when the plugin on this machine is already the new version, and (when
  your old `DEV_BRAIN_VERSION` is set) that a session restarted before the merge on the old pin
  shows the SessionStart version mismatch warning. A "local plugin is not verified" FAIL that
  says the install record still shows the old pin is expected before the merge: run the script
  without `--prepare` after the merge. Any other "not verified" FAIL is yours to fix.
- The Locked core check now goes red when `LOCKED_RE` is not a valid extended regex (it used to
  pass with "No locked core files touched"); the sync brings it.
- The weekly lessons sweep, on its unauthenticated fallback, reads the open-PR list twice when
  dev-brain has 100 or more open PRs (the first read fills a whole page) and sweeps the union of
  both reads; nothing to do.
- The full list is in CHANGELOG.md, "Upgrading from v0.1.8".

#### Upgrading to v0.1.8 from v0.1.7

- The bump: from a dev-brain clone checked out at `v0.1.8`, run
  `bash <clone>/scripts/update-plugin.sh --prepare` in this checkout. It refuses at the start
  when your own `~/.claude/settings.json` or `.claude/settings.local.json` still pins dev-brain:
  remove the entry it names and run it again.
- Architecture docs: `plan-lint` now expects six docs in `plan_sync/` (ARCHITECTURE, FLOWCHART,
  DATABASE, API_CONTRACT, SECURITY, LOGGING_CONTRACT). `--prepare` prints which are missing;
  copy the starters from `skills/arch-docs/`, or list your own set in `archDocs`. A missing doc
  fails the next plan PR, not the bump PR.
- Dependency files: list each component's manifest and lockfile in
  `GUARD_STOP_<name>_DEPS_ERE`. Well-known names (`package.json`, `requirements*.txt`, ...) are
  the highest review class anywhere in a PR even when unlisted.
- A `GUARD_MUST_PASS` rule that reads `@workflow:VAR` needs an uncommented `VAR='...'` line of
  its own (after optional spaces or `export `), with nothing after the closing quote but a
  comment.
- Changes to logging, monitoring, telemetry, OpenTelemetry, tracing or the error tracker are no
  longer merged unattended.
- The full list is in CHANGELOG.md, "Upgrading from v0.1.7".

#### Upgrading to v0.1.7 from v0.1.6

- Pin: set `ref` in `.claude/settings.json` to the v0.1.7 release commit and
  `DEV_BRAIN_VERSION=0.1.7` in `.claude/guard.conf`.
- Optional: `GUARD_PROJECT_NICKNAME=<name>` in `.claude/guard.conf`. With it a lesson PR names
  the nickname and the date instead of the repository, path, line and PR number.
- The sync adds the weekly `sync-drift.yml` (red when a synced file drifted from the pinned
  template) with its script and self-test. Nothing to configure; its schedule sits in the
  `drift-schedule` keep block.
- Reviews now mark each P2 / medium finding `blocking` or `non-blocking`; an unmarked one blocks
  (`.claude/rules/merge-gates.md`, written by the sync).
- Per-PR review depth now follows the PR's risk class (A to D, decided by
  `scripts/review_class.py`; "Per-PR review classes" in `merge-gates.md`). Nothing to edit: the
  sync writes the rule, and until it lands the commands apply the deeper of the old and the new.
- The bump itself: from a dev-brain clone checked out at `v0.1.7`, run
  `bash <clone>/scripts/update-plugin.sh --prepare` in this checkout; after the PR merges, run
  it again without a flag if the session does not show the new version. Remove any `dev-brain`
  entry under `extraKnownMarketplaces` in your own `~/.claude/settings.json`.
- Run `bash .github/scripts/lint-shell.sh` after the sync: a shell file with CRLF line endings
  and a line over 20,000 characters are now seen.
- `.github/workflows/locked-core.yml`: in the `locked-re` keep block, add
  `|^scripts/release/release\.config\.json$` to `LOCKED_RE` (the release configuration decides
  what the release scripts tag and bump, so a PR editing it needs the review label). The sync
  does not touch that block, so only a new consumer gets it from the template default. Add the
  path to `.github/CODEOWNERS` too if you keep one, and in `test-detect-changes.sh`'s
  `project-locked-cases` keep block add `scripts/release/release.config.json` to
  `PROJECT_LOCKED` and its neighbours (for example `scripts/release/release.config.json.bak`,
  `scripts/release/release.config.example.json`) to `PROJECT_NOT_LOCKED`; nothing turns red if
  you skip it, the path is just not gated.

#### Upgrading to v0.1.6 from v0.1.5

- `backend-ci.yml`: a database is opt-in. The template defaults of two keep blocks changed:
  `readiness-health` now has `HEALTH_CHECK_KEYS: ''` (v0.1.5: `database`) and the `pytest`
  step's `env:` no longer exports `DATABASE_URL`. The sync keeps your blocks as they are, so an
  existing consumer sees no change in them. Only the fixed line of `check-health-ready.sh`
  changed: an empty or unset `HEALTH_CHECK_KEYS` no longer falls back to `database`, it allows
  no `checks` key at all (HTTP 200 and `status: ready` are still required). If your
  `readiness-health` block sets `HEALTH_CHECK_KEYS` empty, or leaves it out, while your route
  reports a `database` check, set `HEALTH_CHECK_KEYS: database` in that block in the pin-bump PR.
- Pin: set `ref` in `.claude/settings.json` to the v0.1.6 release commit and
  `DEV_BRAIN_VERSION=0.1.6` in `.claude/guard.conf`.
- Shell lint: Locked Core now runs `.github/scripts/lint-shell.sh` on every pull request. After
  the sync run it yourself and rewrite each finding (or mark it `# lint-shell: ok <reason>` on
  the same line) in the pin-bump PR; hook scripts with a shell shebang are scanned too.
- Lessons sweep: the new weekly `lessons-sweep.yml` lists the rows of `plan_sync/LESSONS.md`
  that are not in dev-brain. Mark project-only rows `<!-- dev-brain:skip <reason> -->`, and any
  table without a Lesson or Rule column (the sweep reports "could not run" on one).
- `.claude/rules/merge-gates.md` (shared part) and the CLAUDE.md core gain the review-loop stop
  rule; the sync writes both, and your `project` keep block in `merge-gates.md` is untouched.

#### Upgrading to v0.1.5 from v0.1.4

- `.claude/guard.conf`: add `DEV_BRAIN_VERSION=0.1.5`.
- `.claude/settings.json`: replace the brain-guard hook commands with the five from
  `template/.claude/settings.example.json`. The fifth entry (`Write|Edit|MultiEdit|NotebookEdit`)
  is new, and the four existing commands changed.
- `.github/workflows/locked-core.yml`: in the `locked-re` keep block, add `|^\.claude/scripts/`
  to `LOCKED_RE` unless it already covers that directory. The sync does not touch that block,
  and the synced `test-detect-changes.sh` expects `.claude/scripts/brain-guard.sh` to be locked
  (otherwise: `FAIL B2 locked: .claude/scripts/brain-guard.sh expected=hit got=empty`).
- `.claude/scripts/brain-guard.sh` and `.claude/scripts/tests/test-brain-guard.sh`: a
  consumer's own copies are replaced by the synced ones.
- The brain-guard self-test now runs from a fixed line of `locked-core.yml`, outside the
  `guard-tests` keep block. If your `guard-tests` block runs it, remove that line, or it runs
  twice.

## New consumer bootstrap

For a repository created from an app template. Branch names here are the conventional ones
(`main` default, `staging` integration); the project's are `GUARD_DEFAULT_BRANCH` and
`GUARD_INTEGRATION_BRANCH` in `.claude/guard.conf`.

### The one-script path: `scripts/new-app.sh`

From a clone of this repository checked out at the release tag your template pins (v0.1.6 or
later: the script runs that checkout's `template/.github/scripts/bootstrap.sh`), in a plain
terminal (not a Claude Code session) where `gh` is logged in as you, for example with the
`grace188031/app-template` template:

```
git -C <dev-brain clone> checkout v<version>
bash <dev-brain clone>/scripts/new-app.sh <owner>/<new-app> --template grace188031/app-template --dir ~/code
```

`--template` (or the environment variable `DEV_BRAIN_APP_TEMPLATE`) is required; there is no
default. The repository is private unless `--public`; on a GitHub Free account a private
repository cannot have branch protection, rulesets or auto-merge, so step 2 stops there with
exit 2. A repository name starting with `.` is refused. `--dry-run` prints every command without
running any write; `--allow-other-marketplace` is described in step 1, `--run-init` in step 5; `--help` prints the
script's header. The script never logs in. Each step is announced with a numbered line, and the
first failure stops the run (exit 1; exit 2 is a usage error, a missing tool, or a dev-brain
checkout older than v0.1.6) and prints what is actually done (repository created, clone present,
bootstrap applied, plugin installed, `.claude/settings.json` restored), what is not, and the
commands for the rest from that state:

0. Checks that `gh`, `git`, `jq` and `claude` are on `PATH`, that this checkout has
   `template/.github/scripts/bootstrap.sh`, that `<dir>/<new-app>` and the
   repository do not exist yet, and that the template repository has GitHub's **"Template
   repository"** flag (`gh repo view <template> --json isTemplate`). Without the flag `gh repo
   create --template` fails, so the script stops and prints the fix: the template's Settings ->
   General -> tick "Template repository", or `gh repo edit <template> --template`. It never
   changes the flag itself.
   Later, on the new clone's committed `.claude/settings.json`, it (like `update-plugin.sh`)
   checks every `enabledPlugins` entry: each key must be a plain `<plugin>@<marketplace>` and
   each value the JSON boolean `true` or `false` (a string such as `"true"` stops the run), and
   exactly one plugin must be enabled from the pinned dev-brain marketplace; a plugin of another
   marketplace that is neither declared under `extraKnownMarketplaces` nor built into Claude
   Code only prints a warning naming its key.
1. `gh repo create <owner>/<new-app> --private --template <template> --clone`. A repository made
   from a template can be empty for a few seconds; the script fetches again (10 tries, 3 seconds
   apart) and stops if the clone still has no commit (the recovery is `git -C <clone> pull`).
   Then it reads the pin from the clone's committed `.claude/settings.json`, each field on its
   own: exactly one marketplace with a `github` source, a plain `<owner>/<name>` repository and a
   `ref` of exactly 40 lower-case hex characters, and exactly one enabled plugin
   `<name>@<that marketplace>` with plain names. Anything else stops the run before step 2. The
   marketplace repository must be the `origin` of the dev-brain clone you run the script from
   (https and ssh URLs compare equal); otherwise a WARNING names both and the run stops, unless
   `--allow-other-marketplace`. It also prints the template's version, from a committed
   `TEMPLATE_VERSION` at the clone's root in the `X.Y.Z` shape `release_tag.py` accepts (otherwise
   one line says there is none, or that it could not be read as a version, without its content).
2. Runs THIS dev-brain checkout's `template/.github/scripts/bootstrap.sh --repo <owner>/<new-app>`
   with the clone as the working directory (it reads the clone's `.claude/guard.conf` and
   `plan_sync/board.config.json`), then the same with `--check` (manual steps 1 to 3 below). It
   never executes a script from the new clone: the bootstrap runs with your admin `gh` session.
   Its exit 2 (usage, a prerequisite, a failed read or write, or existing protection stricter
   than its baseline, which its own `--force-protection` lowers) stops the run with its message.
3. Installs the plugin for this clone at project scope, before the first Claude Code session, so
   no restart is needed, with the plugin and marketplace read in step 1. In a clone Claude Code has never trusted, `claude plugin install` cannot see the repository's
   `extraKnownMarketplaces` (it fails with `Plugin "dev-brain" not found in marketplace
   "dev-brain"`), so the script then runs `claude plugin marketplace add <repo>#<ref> --scope
   project` and installs again. It restores the committed `.claude/settings.json` after checking
   that the difference is only the rewrite described under "Bumping the pin", and stops with the
   diff, restoring nothing, on any other change. Any other new or changed file in the clone also
   stops it. It prints `claude plugin list` as a best-effort confirmation. Unverified risk: when a
   `dev-brain` marketplace is already known on this machine at another ref, the first install may
   come from THAT ref, not the clone's pin. The script therefore reads
   `~/.claude/plugins/installed_plugins.json` (or `$CLAUDE_CONFIG_DIR/plugins/...`; entries
   `{scope, version, gitCommitSha, projectPath}` under `.plugins["dev-brain@dev-brain"]`, as seen
   on Claude Code 2.1.331) and prints a WARNING with both SHAs when this clone's entry is at
   another commit, or says the check could not be made; it never fails the run on this. The fix
   is `claude plugin marketplace update dev-brain`, or a marketplace remove and add at the pin,
   then `claude plugin update dev-brain@dev-brain --scope project`.
4. Runs this checkout's `scripts/ci/sync-brain.sh --check --root <clone>` and prints this
   checkout's version and commit next to the clone's pin, with a WARNING when they differ (the
   check then compares against another template). Drift or a sync-brain error fails the run,
   naming the exit code.
5. Only with `--run-init`: runs the template's `scripts/init-app.sh` (it renames things and
   removes template-only content) once, as `bash scripts/init-app.sh` from the clone's root with
   stdin from `/dev/null`. It is code from the new repository, so it is opt-in, and it is not run
   (left for you, with the reason) when it is a symlink, not tracked, or the clone is not clean.
   A non-zero exit stops the run. Its changes stay uncommitted for you to review and commit.
6. (5 without `--run-init`) Prints where the clone is, the template's version, and what is left
   for you. A WARNING when the clone inherited the template's release `template` block (the key in
   `scripts/release/release.config.json`): `release_tag.py` refuses in an app until it is gone, so
   remove that key, the series from `GUARD_RELEASE_TAG_ERE` in `.claude/guard.conf` and from
   `releaseTagPatterns` in `plan_sync/board.config.json`, in a PR. The script never edits them.

What the script leaves for you:
- Open Claude Code in the clone and trust the folder.
- Set the repository variables and secrets (step 4 below).
- Anything step 2's `--check` or step 4's sync check reported.
- Without `--run-init`, the template's `scripts/init-app.sh` when it has one: read it, then run
  `bash scripts/init-app.sh` in the clone.

A re-run after a failure never destroys anything: the clone or the repository already exists,
so it stops at step 0 and prints the commands for the remaining steps, each of which you can run
by hand. The manual steps below are the reference for what each part sets, and the fallback for
a dev-brain checkout without the bootstrap script.

### The manual steps

> **No guards until step 8.** Until the plugin is installed, a clone of the new repository runs
> WITHOUT the plugin's guards. An Anthropic-hosted Claude Code cloud session does not add the
> marketplaces a repository lists under `extraKnownMarketplaces` (Claude Code docs,
> plugins/loading, "Plugins shared through a repository"), so a cloud session runs without them
> too. The mitigation is the synced fail-closed `brain-guard.sh`, registered in the
> repository's own `.claude/settings.json`. Without the plugin's marker it denies: `gh pr merge`,
> the REST merge endpoints and the GraphQL merge and auto-merge mutations; any write that adds
> the review label; release-tag deletes and force-pushes, `git tag -d` / `-f`, `gh release
> delete`, and force or delete pushes to a protected branch; any command, Write or Edit naming a
> marker file (`.approval-*`, `.green-*`, `dev-brain/guards-*`); and a `/autopilot` prompt, skill,
> command or the `autopilot-task` agent. It only warns at session start. Before the first sync
> (step 9) the script may be missing; the registration's fallback then blocks any call whose
> hook input mentions a merge, autopilot, a label, a marker, a tag or a force or delete push.
> GitHub branch protection plus the review label remain the boundary.

What "Use this template" does NOT copy, and the step that supplies it. `bootstrap.sh` (in a
consumer at `.github/scripts/bootstrap.sh`, synced from `template/`; `new-app.sh` runs the
dev-brain checkout's copy, never the new clone's) does steps 1 to 3: run
`bash .github/scripts/bootstrap.sh --repo <owner>/<repo>` yourself, then the same with `--check`
to verify. The steps below say what it sets.

| Not copied | Step |
|---|---|
| The integration branch (for example `staging`), unless "Include all branches" is ticked | 1 |
| Branch protection and its required check rows | 2 |
| The review label (`GUARD_REVIEW_LABEL`, default `security-reviewed`) | 3 |
| Repository variables (and secrets) | 4 |
| The plugin install (it is per clone, never in git) | 8 |

1. **Create the integration branch** (`bootstrap.sh` does this; by hand, skip it when "Include
   all branches" was ticked):

   ```
   git fetch origin
   git push origin origin/main:refs/heads/staging
   ```

2. **Protect `main` and `staging`** (`bootstrap.sh` does this; `--check` reads it back).
   Required status checks are the job names of the template workflows: the name half of each `GUARD_EXPECTED_ROW` line (`workflow|name`) in
   `hooks/guard.conf.example`. The default two-component shape:

   | Workflow | Required check |
   |---|---|
   | Frontend CI | `Quality Gate (frontend)` |
   | Frontend CI | `Security Gates` |
   | Frontend CI | `Semgrep (frontend) / Semgrep` |
   | Backend CI | `Quality Gate (backend)` |
   | Backend CI | `Semgrep (backend) / Semgrep` |
   | Secrets Scan | `Secrets Scan` |
   | Locked Core | `Locked Core Check` |
   | PR Body | `PR Body Check` |

   `Guard self-tests` and `Detect changes (...)` are not required rows: `Locked Core Check` is
   red unless `Guard self-tests` succeeded. `Preview Smoke` and `Backend readiness (after
   deploy)` do not run on a PR. A project with other components lists its own rows, the same
   ones as its `GUARD_EXPECTED_ROW` lines. Set each check to come from GitHub Actions, strict (up
   to date with the base), administrators included, a pull request required, no force pushes,
   no deletions (`.claude/rules/merge-gates.md` has the full rule). Read it back:
   `gh api repos/<owner>/<repo>/branches/<branch>/protection`.

3. **Create the review label** (`bootstrap.sh` does this; only the user adds it to a PR):

   ```
   gh label create security-reviewed --description "Security review done by the user"
   ```

   Use the `GUARD_REVIEW_LABEL` value if the project changes it.

4. **Set the repository variables** the template workflows read (`vars.*`). All are optional:
   without one, the job prints a warning or skips, and no required check turns red.

   | Variable | Read by | Without it |
   |---|---|---|
   | `BACKEND_API_BASE_URL` | `backend-ci.yml`, `Backend readiness (after deploy)` (push only) | readiness not checked (warning) |
   | `VERCEL_TEAM_SLUG` | `preview-smoke.yml` (the hosting console's team) | Preview Smoke not configured (warning), nothing sent |
   | `PREVIEW_CUSTOM_HOST` | `preview-smoke.yml` | no custom preview host |
   | any `SMOKE_<NAME>` the project adds to the `smoke-env` keep block | `preview-smoke.yml` | the spec that needs it should skip |

   The readiness job needs the route (`HEALTH_PATH`, default `/health/ready`) to answer HTTP
   200 with `status: ready`. The `checks` keys it may report are `HEALTH_CHECK_KEYS` in
   `backend-ci.yml`'s `readiness-health` keep block, empty by default (no checks, no database
   assumed); an app with a database sets `HEALTH_CHECK_KEYS: database` there, and adds its test
   database URL (for example `DATABASE_URL: 'sqlite+aiosqlite:///test.db'`) to the `pytest` keep
   block's `env:`, which has no database by default either.

   Set one with `gh variable set <NAME> --body <value>`. `preview-smoke.yml` also reads one
   optional secret, `VERCEL_AUTOMATION_BYPASS_SECRET`; without it the smoke does not run
   (warning). Read `.github/workflows/preview-smoke.yml` before creating it.

5. **Write `.claude/settings.json`.** Copy the `hooks`, `extraKnownMarketplaces.dev-brain` and
   `enabledPlugins` entries from `template/.claude/settings.example.json` (merge them into the
   file if the template already has one). Replace the forty-zero `ref` with the release commit:
   the full 40-character SHA the release tag points at. From any clone of this repository:

   ```
   git rev-parse 'v<version>^{commit}'
   ```

   Keep `autoUpdate` `false`. The hook entries are explained in "The fail-closed hook wiring";
   do not change them.

   Do steps 5 to 9 from a plain terminal, and use a Claude Code session in step 8 only to read
   the plugin root. Until the first sync
   (step 9) writes `brain-guard.sh`, the registered hooks' missing-script fallback denies any
   call whose hook input mentions a merge, autopilot, a label, a marker, a tag or a force or
   delete push, prompts and file paths included (see "The fail-closed hook wiring").

6. **Write `.claude/guard.conf`** from `hooks/guard.conf.example`: the branches, locked files,
   release tags, review label, required rows (step 2), must-pass rules and stop-hook
   components. Add `DEV_BRAIN_VERSION=<version>`, the same version as the tag in step 5.

7. **Create the files the consumer owns.**
   - `CLAUDE.md`: a shell with the project's own sections and the two core markers on their own
     lines, where the shared core goes:

     ```
     <!-- dev-brain:core:start -->
     <!-- dev-brain:core:end -->
     ```

     Without both markers the sync exits 3 before it writes anything.
   - `plan_sync/board.config.json`: the list of each component's `plan.json` (`plans`, the only
     required key), the board options and the `generators` block (schema file, API app, generated
     docs). Keys: `scripts/devbrain_config.py`.
   - `scripts/release/release.config.json`: the release components (their paths and version
     files), the changelog, the review record path and the Dependabot files Claude may merge
     (`dependabot_files`). Start from `scripts/release/release.config.example.json`; keys:
     `scripts/release/release_config.py`. The backend Quality Gate runs
     `release_config.py --check` on it.

8. **Install the plugin.** The main path: trust the folder, and Claude Code adds the marketplace
   declared in the repository's `.claude/settings.json` (`extraKnownMarketplaces.dev-brain`, at
   its `ref`). Then install:

   ```
   claude plugin install dev-brain@dev-brain --scope project
   ```

   By hand, as an alternative, add the marketplace first:

   ```
   claude plugin marketplace add grace188031/dev-brain#<ref> --scope project
   ```

   The docs show `owner/repo#ref` for this command but give no example with a commit SHA after
   `#`. Either way, CI checks the committed `extraKnownMarketplaces` entry, not your local add.

   Start a new session. The SessionStart hook prints "dev-brain plugin <version> loaded from
   <plugin root>"; that path is `<plugin root>` below. Facts to know:
   - Pinning a marketplace by full commit SHA in `ref` needs a recent Claude Code version (the
     docs name v2.1.324 or later).
   - `claude plugin install` does NOT upgrade an installed plugin: it reports "already
     installed" and exits 0. To upgrade: `claude plugin update dev-brain@dev-brain --scope
     project`. The new version loads in the next session or after `/reload-plugins`; restarting
     the session is the simple way.
   - Claude Code installs a new copy only when the plugin's version changes, and it reads the
     `plugin.json` `version` first. That is why a pin must be a release.
   - Observed, not documented: a user-level settings `extraKnownMarketplaces.dev-brain` entry
     with an old `ref` can block the marketplace add at the new pin. Remove or update the
     user-level entry.
   - Both commands can rewrite the committed `.claude/settings.json`: see "The settings.json
     rewrite" under "Bumping the pin". Restore it after checking the diff.

9. **Run the first sync.** Check first, from the repository root:

   ```
   bash <plugin root>/scripts/ci/sync-brain.sh --root . --check
   ```

   It lists, per file, the keep blocks each side has. Put the project's values (component
   directories, path filters, lockfiles, the hosting project name) inside the
   `# sync-brain:keep <name>` blocks it names. Exit 4 lists files with no keep markers; exit 3
   means the `CLAUDE.md` markers are missing (step 7). Then write:

   ```
   bash <plugin root>/scripts/ci/sync-brain.sh --root .
   ```

   Review the printed diff and open the bootstrap PR into `staging`. It touches locked paths, so
   it needs the user's review label.

10. **Confirm.** The check must print `sync-brain: no drift` and exit 0:

    ```
    bash <plugin root>/scripts/ci/sync-brain.sh --root . --check
    ```

## Developing

```
bash hooks/tests/run-all.sh
python3 -m unittest discover -s scripts/tests
python3 -m unittest discover -s scripts/release/tests
python3 scripts/plan_lint.py --root scripts/tests/fixtures/consumer      # TOTAL 0
for t in scripts/ci/tests/*.sh template/.github/scripts/test-*.sh template/.github/scripts/tests/*.sh; do bash "$t"; done
BRAIN_GUARD_SETTINGS=template/.claude/settings.example.json bash template/.claude/scripts/tests/test-brain-guard.sh
shellcheck -x -P SCRIPTDIR hooks/*.sh hooks/lib/*.sh hooks/tests/*.sh scripts/*.sh scripts/lib/*.sh scripts/ci/*.sh scripts/ci/tests/*.sh template/.github/scripts/*.sh template/.github/scripts/tests/*.sh template/.claude/scripts/*.sh template/.claude/scripts/tests/*.sh
bash template/.github/scripts/lint-shell.sh      # no pipe into a quiet grep under pipefail, no gh api || true
python3 -m venv /tmp/zz && /tmp/zz/bin/pip install --require-hashes --only-binary :all: -r .github/requirements-ci.txt
/tmp/zz/bin/zizmor --offline .github/workflows template/.github/workflows        # no findings, exit 0
/tmp/zz/bin/zizmor --offline scripts/ci/tests/fixtures/zizmor-bad.yml             # MUST fail (exit 11-14)
claude plugin validate .
```

The self-tests need `git`, `jq`, `bash` 3.2+ and Python 3.9+; `gh`, `pnpm`, `uv`, `ruff`,
`osascript` and `powershell.exe` are stubbed. CI (`.github/workflows/ci.yml`) runs every command
above on every PR with no secret, except `claude plugin validate .`: its `Plugin manifest` job
checks that the JSON files parse, that `hooks.json` points at existing scripts and that every
skill has frontmatter instead.

Every change goes through a PR into `main`, except lessons: a lesson PR goes into `staging`, and the maintainer releases a batch of them into `main` with a PR from `staging` (`CONTRIBUTING.md`, "Releasing a lesson batch"). `main` is protected with the six CI jobs as required
checks (see "Protecting main" below). A release is a `v<version>` tag on a `main` commit whose
`plugin.json` `version` is that version; consumers pin that commit's full SHA, never the tag name.

Design decisions and the rules for recording new ones: [`docs/adr/README.md`](docs/adr/README.md).

## Protecting main

Required status checks (the job names in `.github/workflows/ci.yml`): `Hook self-tests`,
`Python tools`, `sync-brain, template scripts, command pins, contract`, `shellcheck`,
`Plugin manifest` and `zizmor (workflow security)` (zizmor, offline, over `.github/workflows/`
and `template/.github/workflows/`, plus its known-bad fixture). Strict (branches must be up to
date), no force pushes, no deletions, enforced for administrators. No pull request review is
required as a setting: changes reach `main` by PR because the checks are required. Read back
with `gh api repos/<owner>/dev-brain/branches/main/protection`.

`staging`, where lesson PRs land, is protected too: a PR required, the required check
`Lesson gate`, no force pushes, no deletions, enforced for administrators
(`gh api repos/<owner>/dev-brain/branches/staging/protection`).
