<!-- dev-brain core: refreshed by sync-brain.sh from the pinned dev-brain version; edit it there. Project sections go outside the markers. -->

Branch names in this core are the conventional ones (`staging` integration, `main` default); the project's are `GUARD_INTEGRATION_BRANCH` and `GUARD_DEFAULT_BRANCH` in `.claude/guard.conf`, the review label `security-reviewed` is `GUARD_REVIEW_LABEL`, the components are the `component` values of the `plans` in `plan_sync/board.config.json` (also the `GUARD_STOP_COMPONENT` names), and a component's directory and gate commands are `GUARD_STOP_<name>_DIR` and `GUARD_STOP_<name>_GATES`. The plugin's files are written `<plugin root>/...`, where `<plugin root>` is the installed dev-brain plugin's directory: this file is not a plugin file, so Claude Code does not substitute `${CLAUDE_PLUGIN_ROOT}` in it and the Bash tool has no such variable; use the absolute command the plugin's SessionStart hook prints.

## Workflow Commands (Claude Code)

When working on stories, ALWAYS use the dev-brain workflow commands:
- `/dev-brain:start {story-id}` — Begin a story (validates deps, creates branch, checks architecture)
- `/dev-brain:autoloop {component} {story-id}` — Autonomous implementation loop
- `/dev-brain:test` — Smart test runner (auto-detects component from changes)
- `/dev-brain:audit` — Check for broken refs, lint, schema mismatches
- `/dev-brain:verify` — Verify acceptance criteria with fresh-context subagent
- `/dev-brain:save` — Commit, push, PR, merge (includes quality review)
- `/dev-brain:sync-plan` — Detect schema/plan inconsistencies across all layers, generate fix plan
- `/dev-brain:release-review {pr}` — Verified full review of a staging → main release PR; writes `plan_sync/reviews/release-{pr}.md`
- `/dev-brain:autopilot` — Unattended batches: every task writes the failing test first and runs `/dev-brain:verify`; the orchestrator merges only through `bash <plugin root>/scripts/ci/wait-green.sh <pr>` + `--match-head-commit`, opens a revert PR on a regression, and pauses every 10 merges for `/code-review high` plus one verifier, recorded in `plan_sync/reviews/batch-<date>.md` (story-58-2)
- `/dev-brain:screenshot` — Playwright screenshot capture + visual assessment
- `/dev-brain:progress --board` — regenerate the project board (the plugin's board generator: seven derived columns, WIP banner, cycle times; `plan_sync/BOARD.html` + `BOARD.md`, gitignored, also refreshed by a PostToolUse hook on plan edits); the board is read-only, never edited by hand, and its Artifact stays private (story-58-6)
- `/dev-brain:find-next` — Find next priority story
- `/dev-brain:check-bugs` — Scan documented bugs for files related to current work
- `/dev-brain:promote-lesson` — Append a template-grade lesson to the plugin's `lessons` skill (source repo and date in the origin column)

Do NOT manually replicate what these commands do. If you need to run tests, use `/dev-brain:test`.
If you need to commit, use `/dev-brain:save`. If you need to check quality, use `/dev-brain:audit`.

**Model routing (user rule, restated 2026-11-08): planning is always Fable, implementing is always Opus.** Any subagent that plans, researches, inventories or drafts a plan (Explore, Plan, general-purpose planning passes) is spawned with `model: "fable"`. Implementation (code, tests, fixes, applying review findings, commits, PRs) runs on Opus; if the session itself is on Fable when implementation starts, ask the user to `/model opus`. Report-only reviewers (`security-reviewer`, `/code-review`) keep their configured model.

## Review Tiers (when to use which review tool)

Reviews are cheap → deep. Use the lowest tier that covers the risk:

| Tier | Tool                    | Cost                  | When to use                                                              |
|------|-------------------------|-----------------------|--------------------------------------------------------------------------|
| 0    | the components' gate commands (`GUARD_STOP_<name>_GATES`) | $0 (automated) | Every commit — already gated in `/dev-brain:save` and every `/dev-brain:autopilot` agent |
| 1    | `security-reviewer` agent | $0 (in-session)       | Every `/dev-brain:save` Step 4b — already automated; the merge gate on every PR head, every class |
| 2    | `/dev-brain:audit`      | $0 (in-session)       | On demand: dead refs, schema parity, cross-component impact, story alignment |
| 3    | `/code-review low <pr#>` / `/code-review medium <pr#>` | $ (normal API usage) | Review class B (tests: `low` on the hand-written part) and class C (app code under 400 changed lines: `medium`) |
| 4    | `/code-review high <pr#>` | $ (normal API usage) | Review class D: locked, security and guard paths, workflows, hooks, any CLAUDE.md, auth, payments, schema, a pin bump, 400+ changed lines; and the every-10-merges batch review |
| 5    | `/dev-brain:release-review <pr#>` | $ (normal API usage) | **Every** staging → main release PR, before promotion                  |

**Rule (story-58-4, ruling 2026-11-08; review classes v0.1.7, ruling 2026-12-04)**: daily review = the PR's review class: class A (routine docs) gets the merge-gate security reviewer only, B `/code-review low`, C `/code-review medium`, D `/code-review high`, decided by `python3 <plugin root>/scripts/review_class.py classify` from the PR's full file list; any path that fits no class, and any failure, is D. The review class (A to D) and the `/code-review` level it sets are stated once, in `.claude/rules/merge-gates.md` "Per-PR review classes". **every staging → main release PR gets `/dev-brain:release-review <pr>`** (`/code-review high` over the full `origin/main...origin/staging` diff, one fresh agent verifies each finding, verdicts recorded in `plan_sync/reviews/release-<pr>.md`). The record on staging is the artefact `/dev-brain:save`'s release checklist checks; a PR comment is not. **No finding is applied or dismissed without a recorded verdict** (a `release-<pr>.md` or `batch-<date>.md` row). The release-PR heuristic and its clauses (a), (b), (c) (rulings 2026-10-13 and 2026-10-18) are retired. The review-loop stop rule in `.claude/rules/merge-gates.md` says which findings block, when the review rounds end and where the remaining nits go.

- `/code-review` runs in-session on the normal API budget, at a level from `low` to `max` written FIRST (`/code-review high 1734`); `ultra` is a separately billed cloud review (below). It returns its findings in the session; record them as the Review Tiers rule says. Claude runs `/code-review` itself (user ruling 2026-11-08); it no longer waits for the user to type it.
- `/ultrareview` is a separately billed Anthropic cloud product; never suggest it unless the user says the account has it.
- The review class, not a judgement call, sets the per-PR `/code-review` level; the merge-gate security reviewer runs on every head in every class. The level goes FIRST on the command line (`/code-review high 1734`).

## Custom Agents

| Agent | Purpose | Used By |
|-------|---------|---------|
| **schema-guard** | 3-layer schema validation (the schema source of truth vs its runtime mirror vs the live database; the `schema` skill); the project's own `.claude/agents/schema-guard.md` wins where it exists (below) | `/dev-brain:audit`, `/dev-brain:sync-plan`, `/dev-brain:start`, `/dev-brain:autoloop` |
| **security-reviewer** | OWASP security audit (auth bypass, injection, ownership and tenant isolation, secrets) | `/dev-brain:audit`, `/dev-brain:save`, `/simplify`, every merge gate |
| **autopilot-task** | One unattended task in its own worktree: failing test first, implement, `/dev-brain:verify`; never merges | `/dev-brain:autopilot` |

These agents come from the dev-brain plugin (its `agents/` directory), not from the project's `.claude/agents/`. They use specialized prompts and tool restrictions (schema-guard is read-only, security-reviewer is report-only). A project's own agents live in `.claude/agents/` beside them.

One exception (origin project #1992 review J1): the plugin's schema-guard has Read, Grep and Glob only, so it cannot reach the live database. When the project defines `.claude/agents/schema-guard.md` (for example one with a read-only database MCP server), every command that runs a schema check launches it (`subagent_type=schema-guard`) instead of the plugin's (`subagent_type=dev-brain:schema-guard`); when the plugin's agent ran, the report says the live-database layer was not checked unless the agent states it was. Each command carries this check itself. security-reviewer and autopilot-task are always the plugin's: the merge gate must not be replaceable by a project file, so a `.claude/agents/security-reviewer.md` or `.claude/agents/autopilot-task.md` is never launched in their place.

## Git & Branching

- **Branch flow**: feature branch → `staging` (via PR) → `main` (via PR)
- **Branch naming**: `{type}/{component}/story-{epic}-{seq}-{slug}` (e.g., `feat/frontend/story-3-1-session-proxy`)
- **Types**: `feat/`, `fix/`, `refactor/`, `chore/`, `docs/`
- **Components**: the `component` values of `plan_sync/board.config.json` `plans` (for example `backend`, `frontend`, and `root` for monorepo-level changes)
- **Never** commit or push directly to `main` or `staging`
- **Releases (story-58-5):** every staging -> main promotion is a release, never an epic; `/dev-brain:save` Step 12 bumps the versions and `CHANGELOG.md` with the dev-brain plugin's release scripts (the dev-brain plugin's `scripts/release/release_bump.py` and `release_tag.py`; the project's own data is its `scripts/release/release.config.json`: components, version files, changelog, review record, Dependabot manifests) in a release-prep PR, and after the user's "merge #N" Claude tags each app that changed with a release tag matching `GUARD_RELEASE_TAG_ERE` (for example `frontend-vX.Y.Z` / `backend-vX.Y.Z`; SemVer 0.x per app; 1.0.0 = public launch) on main's merge commit. The plugin's release tagger gates the merge and the tags (it refuses to tag until the user's GitHub tag ruleset reads back active, with no bypass); tags are annotated, never moved or deleted, and are the redeploy handle
- **Who merges (user ruling 2026-11-08, fail-closed allow-list):** Claude merges a PR into `staging` itself only when every changed path (old and new) is in the routine allow-list in `/dev-brain:autopilot` Phase 2e, none is in its security list, wait-green is GREEN and an independent security review of the same commit is PASS; everything else (staging -> main always, guard and pipeline files, CLAUDE.md files, security paths, any unlisted path, a non-clean review) is "merge #N?" and waits for an explicit yes; an ambiguous reply is not approval. The paths come from `gh api --paginate repos/{owner}/{repo}/pulls/<n>/files --jq '.[] | .filename, (.previous_filename // empty)'` (a failed call means "merge #N?"); the review is a fresh security-reviewer agent the merging session spawns on that SHA's diff, PASS with no P0 or P1 (the security reviewer on the head is the merge gate for every review class, and `/code-review` at the class's level is required on top of it for classes B, C and D: `.claude/rules/merge-gates.md` "Per-PR review classes"), never the PR body or a comment written by the agent under review. Merge with the `--match-head-commit <sha>` line `bash <plugin root>/scripts/ci/wait-green.sh <pr>` prints; a red gate has no override (protected branches, administrators included). `/dev-brain:save` Step 9 and `/dev-brain:autopilot` Phase 2e carry the same rule (the Dependabot exception below is `/dev-brain:save` only)
- **Docs-only widening (user ruling 2026-11-15, story-58-13):** the routine allow-list also admits the plan epic docs, and Claude merges only PRs whose base is `staging`; the admitted and excluded docs are listed once, in the note under `/dev-brain:autopilot` Phase 2e's regexes, and the project's allow-list pin test tests them against the live regexes. App code is a later ruling after a soak
- **Dependabot exception (user ruling 2026-11-14):** Claude also merges a Dependabot minor/patch PR into `staging` itself when the Dependabot check (the dev-brain plugin's `scripts/release/dependabot_check.py <pr>`, run from the project checkout; the allowed manifests and lockfiles are `dependabot_files` in the project's `scripts/release/release.config.json`) prints AUTO-MERGE OK (opened by `app/dependabot` into staging; only the components' manifests and lockfiles; every non-merge commit a verified `dependabot[bot]` commit and every merge a clean merge from staging; all `update-type` entries in Dependabot's commit metadata semver-minor or semver-patch), wait-green is GREEN and a fresh security review of that SHA is PASS. Majors and main-targeted security PRs stay "merge #N?" (the GitHub Actions and CI-tool pins are dev-brain's and arrive by a plugin pin bump plus sync-brain, not as a Dependabot PR here); `/dev-brain:autopilot` never applies it (`/dev-brain:save` Step 9)

## Non-Negotiables

This file is the one policy lineage: every still-true rule lives here or in the project's `.claude/rules/`. A **P0 surface** is anything that can leak another user's data (another tenant's, with the tenant module), grant access, or charge money. The **tenant module** (an organisation/membership model with a tenant id column) is opt-in: a rule marked "(tenant module)" applies to any code that queries a table with a tenant id column; the per-user ownership rules apply always.

### Security & Data (P0)
1. **Never** commit secrets, tokens, private keys, or credentials; examples and docs use placeholders such as `your-secret-here`
2. **Never** read from `.env` files — use `.env.example` for shape only
3. **Never** bypass data isolation: no query reads or changes a row another user owns (for example sessions, results, payments, credits, OAuth accounts and every other per-user table; the list is not closed), so every per-user query filters by the owning user id, taken from the verified session, never from the request body or URL (always; the admin surface is the one exception: every admin route depends on the full-scope internal-key dependency only, and the admin UI requires a session whose identity is in the admin allowlist, re-checked server-side before it calls the API with that key; the project's security doc names the files, for example `plan_sync/SECURITY.md` §1). (tenant module) Every org-scoped query also filters by the tenant id taken from the verified session; without a scoped database accessor, each query writes the filter and a cross-tenant test (rule 26) proves it
4. **Never** accept a tenant id from request body or URL params (tenant module)
5. **Never** use `eval`, dynamic code execution, or unsafe raw SQL
6. **Never** skip input validation — validate all external/user input with the project validation layer
7. **Never** use `console.log` — use structured logger
8. **Never** commit `.env` files or hardcode secrets
9. **Never** modify production data without explicit confirmation
10. **Never** disable CORS, CSP, auth or rate limiting, or skip webhook signature verification, without explicit approval. Webhook handlers verify the signature on the raw body and are idempotent: a replayed event changes nothing (`lessons` skill S29)

### Code Quality (P0)
11. Keep strict typing enabled (`tsconfig strict`, `mypy` for Python)
12. **No `any` type** (TS) / no untyped public interfaces (Python) — use `unknown` and narrow
13. Use structured logging — no debug prints in production code; logs and error events redact secrets, tokens and PII (the project's logging contract, `lessons` skill O25)
14. Every new function gets automated tests; add/update tests for ownership isolation, auth boundaries and core logic changes (and tenant isolation, with the tenant module)
15. **Vendor SDKs live behind adapters.** A new vendor SDK integration (cloud storage, payments, email, speech, LLM, monitoring) goes in the backend's adapters package behind an interface in its ports package, selected by a `*_PROVIDER` setting, and no new vendor SDK import is added to domain, metrics or ports code. Direct vendor imports that predate the rule are legacy, not a precedent: add none (the project's own CLAUDE.md lists its known ones)
16. **No new dependencies by default** — propose alternatives first (prefer what is already installed) and ask before adding one. Before adding a package, verify its exact name on npmjs.com or pypi.org (typosquatting; never install an unfamiliar name unverified), its licence (MIT, Apache-2.0, BSD fine; GPL or AGPL only after review), its maintenance, downloads and advisories; commit the lockfile (for example `pnpm-lock.yaml`, `uv.lock`) in the same change
17. **Prefer small diffs and the simplest solution** — avoid wide refactors and unnecessary abstraction unless requested

### Design Consistency
18-20. The design system (token source, neutral ramps, typography) is the project's: its rules live in the project's own CLAUDE.md section outside this core, and are followed for all UI work
21. **Always** implement all component states: default, hover, focus, active, disabled

### Git Rules (P0)
22. Do not commit or push directly to `main`/`master`
23. Do not bypass hooks with `--no-verify` except emergency hotfix workflows
24. Do not force-push shared branches without explicit team approval

### Required Actions
25. **Always** authenticate data-modifying actions through the project's auth path (there is no separate "auth wrapper"): the BFF route reads the verified session and forwards the user as a short-lived signed token, and the API route depends on one of the project's auth aliases (for example `RequireJWT`; an optional-auth alias only where an anonymous flow is allowed, with the handler checking ownership or the one-time token; the internal-key alias for admin; the payment provider's signature, verified in the handler, for webhooks). The expected alias of every route is pinned in a committed auth-pins file with a test (for example `plan_sync/api-auth-pins.json`); a route with no auth dependency is public and is pinned `none` on purpose
26. **Always** add ownership isolation tests for new models: another user cannot read or change the owner's rows (`lessons` skill B22); with the tenant module, cross-tenant isolation tests too
27. **Always** add authorization checks — new actions check roles/permissions
28. **Always** check documented bugs before planning or implementing code changes:
    - each plan's `bugs/` directory (the directory of every plan.json listed in `plan_sync/board.config.json` `plans`) — that component's bug reports
    - `plan_sync/` docs — cross-component architectural issues
    Search for bugs mentioning the same files, routes, or features being modified. Reference any relevant bug IDs in commit messages or PR descriptions to maintain traceability.
29. **Never** run a login-capable CLI (`vercel login`, `npx vercel whoami`, `railway login`, `gh auth login`, `sentry-cli login`, `neon auth`, `aws sso login`) in a session or in any agent prompt that can shell out: a device-auth prompt pages the user's phone (a review subagent did this with `npx vercel whoami`, 2026-09). Vendor consoles are the operator's; Claude observes and proposes, and holds no write credentials for any vendor console (for example Sentry, Vercel, Railway or Neon; the project's alerting doc records it). Put this line in every agent prompt that may run shell commands.
30. **Always** handle every edge case and check the task's completion criteria before declaring it done
31. **Always** get the user's explicit approval before coding a complex feature that has no merged story or bug doc (a doc in the same unmerged PR as the code does not count). An agent may write a story, bug or epic doc and its `plan.json` entry, and that doc is merged and queued only under the merge rules ("Git & Branching" above and `/dev-brain:autopilot` Phase 2e: the routine allow-list, wait-green GREEN and a fresh security review of the same SHA); a merged doc is the plan for `/dev-brain:start`, `/dev-brain:autoloop` and `/dev-brain:autopilot` (user ruling 2026-11-21, batch-2026-11-21 B2). Everything the merge rules already gate still needs the user's explicit approval ("merge #N?" and, where it applies, the approval file or the `security-reviewed` label): locked core files, guard and pipeline paths, every `CLAUDE.md` file, security-class paths (a doc whose path carries a security word included), any path outside the allow-list, a PR whose base is not `staging`, and every staging -> main release. Call out every Locked Core change; never modify a security file silently
32. **Always** make sure the architecture doc set in `plan_sync/` (ARCHITECTURE, FLOWCHART, DATABASE, API_CONTRACT, SECURITY, LOGGING_CONTRACT) exists before the first feature story: diagrams are Mermaid text, generated blocks are never hand-edited (change the source and re-run the generator), one copy of each doc, and a claim about the code names its file. The starters are in the plugin's `arch-docs` skill; plan-lint fails when a listed doc is missing (`archDocs` in `plan_sync/board.config.json`; dropping a doc from it needs the user's approval)

**Default decision rule:** if unsure whether something is safe, deny by default, add a test that proves the unsafe path is blocked, and record the rule in the doc that owns it.

## Lessons That Bind (record new ones here or in `.claude/rules/`, same PR as the fix)

Every reusable lesson from a review finding or an incident goes into this file or the matching `.claude/rules/*.md` in the same cycle, never only into session memory: subagents and `/dev-brain:autoloop` read these files, not memory. Where the entries live: template-grade lessons every project starts with are the plugin's `lessons` skill (`<plugin root>/skills/lessons/LESSONS.md`, one row per lesson: rule, origin, what prevents it now; a project lesson travels there through `/dev-brain:promote-lesson`); always loaded in this repo, `.claude/rules/merge-gates.md` (who merges, gates, markers, guards, release, Dependabot) and `.claude/rules/consoles.md` (vendor consoles, alerting, scanners, browser-side agents, secret rotation, the breach lessons), both refreshed by sync-brain with a keep block for the project's own lines; path-scoped (they load with matching files), the plugin's `tests`, `backend`, `frontend`, `schema`, `plan-docs` (plan docs, plan.json, plan lint, bulk doc edits), `ci` (workflows, hooks, commands, Semgrep, the PR Body Check parser) and `monitoring` (SDK options) skills, and the project's own `.claude/rules/`. Project history (dated lesson blocks) stays in this file below the core, outside the markers. When `/code-review` or `/dev-brain:save`'s security review finds something caused by process rather than a typo, add one actionable line before merging. Every PR body carries `## Docs updated` and `## Lessons recorded` (a file list or `None: <reason>`), enforced by the `pr-body-check` CI job; `plan_sync/docs-impact.json` says which doc a path owes (story-58-7). User rule (2026-10-17): lessons from a session land here continuously, not only in memory; no `Edit(CLAUDE.md)` deny rule in `.claude/settings.json` for that reason.

## Locked Core Files (require explicit approval before modifying)

The list is the project's: see `.claude/guard.conf` `GUARD_LOCKED_PATHS_ERE` (and `GUARD_LOCKED_BASENAMES_ERE`, `GUARD_EXTRA_APPROVAL_PATHS_ERE`, `GUARD_APPROVAL_DIRS`) and the project's own Locked Core Files section outside this core. The guard hooks deny an agent edit of any of them without the user's `.claude/.approval-<story>` file.

**Schema changes, in this order** (also when only planning one in a bug or story doc): the schema source of truth first, then its migration, then the runtime mirror (locked), then verify parity; one migration tool only. The full protocol is the `schema` skill "Schema Change Protocol". Ask before running any migration command ("Requires migration. Run <command>?").

## Context Management

Compact proactively, at about 70% context use, before quality degrades.

### Compaction Preservation Rules
When compacting, ALWAYS preserve:
- Complete list of modified files (from git diff)
- Test commands that were run and their results
- Key architectural decisions made during the session
- Any bug IDs referenced
- Current story ID and acceptance criteria status

## Command Patterns (avoid permission prompts)

- **Never use `rm`** — use `python -c "import os; os.remove('path')"` for file deletion
- **Never prefix git commands with env vars** — use `git -c core.hooksPath=/dev/null push` instead of `HUSKY=0 git push`
- **Prefer dedicated tools** over Bash equivalents: use `Grep` not `bash grep`, `Glob` not `bash find`, `Read` not `bash cat`
- **Never use `cd path && git`** compound commands — use `git -C path` instead (built-in bare-repo protection blocks `cd && git`)
- **Chain with `&&`, not newlines, when a later step must not run after a failure** — a failed heredoc `python - <<EOF` followed by `git commit` on its own line still commits; verify with `git show --stat` before reporting what landed
- **`/code-review` takes the level FIRST**: `/code-review high 1734`. `/code-review 1734 high` parses `1734 high` as the target and silently reuses the last level (observed three times, 2026-10-12/13)
- **Locked Core Check needs the `security-reviewed` label** (`GUARD_REVIEW_LABEL`) on every PR whose diff touches a locked path, including the staging→main release PR that re-carries the change; the user grants it, then re-run the job
- **The guard hooks come from dev-brain and deny, with a reason and a way out (story-58-1; self-tests `bash <plugin root>/hooks/tests/run-all.sh`; every value below comes from `.claude/guard.conf`):** pushes to or from the protected branches (`GUARD_PROTECTED_BRANCHES`) in any refspec spelling (including `-c remote.*.push` and `git config remote.*.push`), `gh pr merge` unless it names the PR number and `--match-head-commit <sha>` matching a fresh GREEN marker from the pinned plugin's `bash <plugin root>/scripts/ci/wait-green.sh <pr>`, `--admin`, `gh api` merges and contents/git-data writes, `gh alias`, unknown `gh` subcommands, `GUARD_REVIEW_LABEL` writes, `git stash` in a worktree, `--theirs` on `GUARD_THEIRS_FILES_ERE` files (plan.json by default) or a wide pathspec, `-X theirs`. Edits to locked files (`GUARD_LOCKED_PATHS_ERE`), `.claude/guard.conf`, `.claude/settings.json` and the plugin's own files, test deletion (`GUARD_TEST_FILE_TEXT_ERE`), lowering a coverage floor and a `gh pr create` over the size cap (`GUARD_PR_MAX_FILES` / `GUARD_PR_MAX_LINES`, 25 files / 600 changed lines outside `GUARD_TEST_PATH_ERE` by default; a staging -> main release PR is exempt) need `.claude/.approval-<story>` (`story-58-1`, `bug-123`, taken from the branch name), which only the user creates by hand; an approval older than `GUARD_APPROVAL_TTL_HOURS` (24 by default) or dated in the future is ignored, so the user never deletes one (story-58-2 part B). `gh pr create` without `--base` is denied (it would open against the default branch), and so is any PR into `main` whose head is not `staging`. Release tag pushes matching `GUARD_RELEASE_TAG_ERE` stay allowed from any branch. The rules read the command string, so put text that only mentions a denied command in a file (`git commit -F`, `gh pr create --body-file`) or a `cat <<EOF` heredoc
- **Local git hooks (for example Husky) may not be executable on the dev machine**, so the pre-push gate does not run locally; CI's Quality Gate is the full run. Never describe a push as "gate-checked" unless CI says so
- **zsh expands unquoted globs** (`--include=*.md` fails with "no matches found" and silently skips the files); quote them. **zsh does not word-split an unquoted variable**: `for f in $files` over a multi-line `git grep -l` result passes one joined path (seen twice 2026-10-17); iterate with `| while IFS= read -r f`. **The shell cwd drifts into whichever worktree was last used**; when several branches are in flight, address the repo with absolute paths or `git -C <path>` and confirm `git branch --show-current` before committing (2026-10-17: a date fix landed in the wrong checkout)
