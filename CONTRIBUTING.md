# Contributing to dev-brain

dev-brain is loaded by many projects, so nothing in it may name one project.
This file is the generalisation contract every moved or new component follows.
A CI test (`hooks/tests/test-conf.sh`, "no app-specific path") greps the plugin
for the forbidden literals.

## Where a project's own values live

| Value | Where the consumer sets it | How plugin code reads it |
|---|---|---|
| Protected, default and integration branches, release tags, locked files, review label, PR caps, required CI rows, stop-hook components | `.claude/guard.conf` | hooks: `guard_load_conf`; prose: name the key |
| The plan.json files, board options, generator inputs (schema file, API app dir, generated docs) | `plan_sync/board.config.json` | Python tools: `load_config()`; prose: name the key |
| Release components (their paths and version files), the changelog, the review record, the Dependabot manifests and lockfiles | `scripts/release/release.config.json` | the plugin's `scripts/release/*.py` (`release_config.load()`; keys in `scripts/release/release_config.py`; branches from `.claude/guard.conf`) |
| Docs that owe an update per path | `plan_sync/docs-impact.json` | consumer CI (`pr-body-check`) and `/dev-brain:save` |
| Workflows, always-on rules (`merge-gates.md`, `consoles.md`), the fail-closed check `.claude/scripts/brain-guard.sh` and its self-test `.claude/scripts/tests/test-brain-guard.sh`, the GitHub-side bootstrap `.github/scripts/bootstrap.sh` and its self-test, the CLAUDE.md core | the consumer repo, refreshed by `scripts/ci/sync-brain.sh` | not read by the plugin |
| The brain-guard hook registration, the plugin pin (`extraKnownMarketplaces.dev-brain`) and `enabledPlugins` | the consumer's `.claude/settings.json`, copied by hand once from `template/.claude/settings.example.json` (not synced) | the pin by consumer CI (`plan-lint-ci.sh`); the hooks by Claude Code |

`plan_sync/` is this toolkit's documentation directory, like `.claude/`: it is a
convention, not an app path, and `app-template` ships it.

## Writing rules for commands, agents and skills

1. **Plugin files by `${CLAUDE_PLUGIN_ROOT}`.** Claude Code substitutes it in
   command, agent and skill Markdown. `bash ${CLAUDE_PLUGIN_ROOT}/scripts/ci/wait-green.sh <pr>`,
   `python3 ${CLAUDE_PLUGIN_ROOT}/scripts/plan_lint.py`, `${CLAUDE_PLUGIN_ROOT}/hooks/tests/run-all.sh`,
   `${CLAUDE_PLUGIN_ROOT}/skills/plan-templates/STORY_TEMPLATE.md`. Never `scripts/ci/wait-green.sh`,
   `.claude/hooks/...`, `plan_sync/ops/scripts/...`, `scripts/plan_board.py`, `scripts/docs/...`.
2. **Commands are namespaced.** A command refers to another as `/dev-brain:<name>`
   (`/dev-brain:save`, `/dev-brain:autopilot`). `/code-review` is Claude Code's own and stays bare.
3. **Rules became skills.** `.claude/rules/ci.md` is now "the `ci` skill" (`${CLAUDE_PLUGIN_ROOT}/skills/ci/SKILL.md`);
   same for `tests`, `backend`, `frontend`, `monitoring`, `plan-docs`, `schema`. `merge-gates.md` and
   `consoles.md` stay `.claude/rules/` in the consumer. A project's own rules (`report-quality.md`,
   `scoring.md`) are "the project's `.claude/rules/`".
4. **Branches by role.** Write `staging` for the integration branch and `main` for the default
   branch, and say once near the top of the file: "Branch names here are the conventional ones;
   the project's are `GUARD_INTEGRATION_BRANCH` and `GUARD_DEFAULT_BRANCH` in `.claude/guard.conf`."
   The review label is `security-reviewed` the same way (`GUARD_REVIEW_LABEL`).
5. **Plans by configuration.** `backend/backend_plan/plan.json` becomes "each plan.json listed in
   `plan_sync/board.config.json` `plans`"; `backend/backend_plan/stories/x.md` becomes
   "`<plan dir>/stories/x.md`" where the plan dir is the directory of that plan.json. Component
   names (`backend`, `frontend`, `root`) are the `component` values of that list and the
   `GUARD_STOP_COMPONENT` names.
6. **Components by configuration.** `frontend/app` and `backend/apps/python-api` become "the
   component's directory (`GUARD_STOP_<name>_DIR`)"; `pnpm quality`, `pytest -q`, `uv run --no-sync mypy app/`
   become "the component's gate commands (`GUARD_STOP_<name>_GATES`)". A concrete command may stay
   as an example when marked "for example".
7. **No vendor or domain as fact.** Stripe, Neon, Vercel, Railway, Sentry, Auth.js, Prisma,
   SQLAlchemy, Aikido, IELTS, learners, scoring, bands: write the role instead ("the payment
   webhook", "the hosting console", "the error tracker", "the schema source of truth and its
   mirrors"). A vendor name may appear only inside "for example (...)".
8. **Provenance stays, identifiers go.** A lesson keeps its rationale and may cite its origin as
   "(IELTS #1929 review)" or "(IELTS bug-617)". In `template/` and `hooks/guard.conf.example`
   (files that land in or are copied by a consumer) the origin is cited without the app's name, as
   "(origin project #1929 review)" or "(origin project bug-617)" (`test-literals.sh` section 9). No hostname, URL of a private resource, account or
   org id, connection string, email address, or learner data. The Neon org id, the Artifact URL
   and the alert addresses never enter this repository.
9. **No tokens.** No credential in any file, example or workflow. The repository is public, so
   the plugin is fetched with no token (consumer CI's `plan-lint-ci.sh` included).
10. **Only the IELTS repo is read, never written.** When porting from `~/tools/ielts_auto_loop_prod_monoplan`,
    `cat` is the only operation on it.

## Writing rules for Python tools

- stdlib only, Python 3.9+; `#!/usr/bin/env python3`.
- `--root` defaults to the git top level of the current directory (`git rev-parse --show-toplevel`),
  never to a path relative to the script: the script lives in the plugin, the data in the consumer.
- `--config` defaults to `<root>/plan_sync/board.config.json`; `load_config()` from `scripts/devbrain_config.py`
  returns the plans, the board options and the `generators` block with documented defaults.
- The schema and templates are the plugin's: `Path(__file__).resolve().parent.parent / "skills" / "plan-templates"`.
- Tests live in `scripts/tests/`, build throwaway consumer repos under a temp dir with their own
  `board.config.json`, and run with `python3 -m unittest discover -s scripts/tests`.
- The release scripts follow the same rules with their own config: `--config` defaults to
  `<root>/scripts/release/release.config.json` (read by `scripts/release/release_config.py`, a
  missing file or key is exit 2 naming it), the branch names come from the consumer's
  `.claude/guard.conf`, and their tests (`scripts/release/tests/`, `python3 -m unittest discover
  -s scripts/release/tests`) build throwaway consumers with their own config, guard.conf and a stub `gh`.

## Cutting a release

1. One release commit bumps `.claude-plugin/plugin.json` `version`, `DEV_BRAIN_VERSION` in
   `hooks/guard.conf.example` and in `hooks/tests/fixtures/guard.conf` (a test requires the
   example's value to equal `plugin.json`'s), and `CHANGELOG.md`.
2. Before tagging, run the consumer job shape against a scratch consumer synced from
   `template/` and pinned to the candidate, with `DEV_BRAIN_URL` pointing at a local clone that
   carries the candidate tag.
3. Put the annotated tag `v<version>` on exactly the merge commit on `main` that carries that
   version. Consumers' CI requires the tag to name the pinned commit.
4. Never move a tag. A wrong release is answered by the next patch release.
5. Publish a GitHub Release for the tag, with the version's `CHANGELOG.md` entry as its notes:
   `gh release create v<version> --verify-tag --title v<version> --notes-file <entry>`. The
   Release is a notes page for people (watchers are notified, and a pin-bump PR can link it);
   Claude Code and consumers' CI read the tag and `plugin.json`, never the Release.

## The every-10-merges batch review

This repository follows the rule it gives its consumers (`template/.claude/rules/merge-gates.md`,
the batch review; user ruling 2026-12-04), on `main`:

- Before each merge into `main`, count the merges since the last record:
  `git log --first-parent --merges --oneline <C>..origin/main`, where `<C>` is the commit that
  ADDED the newest `reviews/batch-*.md`
  (`git log --diff-filter=A --format=%H -1 origin/main -- 'reviews/batch-*.md'`; a later edit of
  a record does not reset the count). If that command prints nothing there is no record yet:
  never run the count with an empty `<C>` (`..origin/main` would count nothing); the first
  record is `reviews/batch-2026-12-04.md`, added by the v0.1.7 release, and until it is on
  `main` every merge counts.
- At 10, pause merging and run the batch review before the next merge: `/code-review high` and a
  fresh `dev-brain:security-reviewer` over the combined diff since `<C>`, then one verifier that
  re-runs every reproduced input. Blocking findings are fixed (or verified false) in a PR of
  their own before merging resumes; the rest go to the user with a proposed owner each, as in
  the review-loop stop rule. The batch review
  runs at `/code-review high` and covers what classes A to C did not get at the PR: the per-PR review classes (`merge-gates.md` "Per-PR
  review classes", decided by `scripts/review_class.py`) give routine docs, tests and small app
  changes a lighter review or none, so cross-PR problems are caught here.
- The record is `reviews/batch-<YYYY-MM-DD>.md`: the range reviewed (`<C>..<head>`), the merges
  it covers with each one's review class, each finding with its disposition, and the suite counts on the reviewed head. It is
  committed in the PR that closes the review.
- A release review counts: when a release PR's security review, correctness review and verifier
  ran on the combined tree of everything since `<C>`, the release PR adds the record and the
  count restarts there. A release that bundles many branches in one merge is therefore reviewed
  at least as often as this rule asks.

## Checks before a PR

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
