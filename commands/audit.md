---
description: Audit current changes for broken references, lint issues, and inconsistencies
allowed-tools: Read, Glob, Grep, Bash(git diff:*), Bash(git status:*), Bash(git log:*), Bash(ruff:*), Bash(pnpm:*), Bash(npx:*), Bash(secretlint:*), Bash(cd:*), Bash(python3:*), Bash(bash ${CLAUDE_PLUGIN_ROOT}/hooks/tests/run-all.sh), Agent
---

Project configuration: branch names here are the conventional ones (`staging` integration, `main` default); the project's are `GUARD_INTEGRATION_BRANCH` and `GUARD_DEFAULT_BRANCH` in `.claude/guard.conf`, the review label is `GUARD_REVIEW_LABEL`, the plans are the `plans` of `plan_sync/board.config.json`, and the components and their gate commands are `GUARD_STOP_<name>_*`.

# Audit Current Changes

Verify changes don't introduce broken references, import errors, lint violations, or security issues.

---

## Step 1: Identify Changed Files

```bash
git diff --name-only staging
git diff --cached --name-only
git status --short
```

Collect all changed files (staged, unstaged, untracked). Separate them by component: a file belongs to the component whose `GUARD_STOP_<name>_TOUCH_ERE` it matches (for example paths starting with `backend/` or `frontend/`):
- **Backend files**: the backend component's files
- **Frontend files**: the frontend component's files
- **Other files**: root-level configs, plan files, etc.

If no changes detected → report "No changes to audit" and stop.

## Step 2a: Dead Reference Check (Explore subagent)

Spawn an Explore subagent (Agent tool, subagent_type=Explore) with the list of changed files.

Prompt:
"For each of these changed files: {changed_file_list}
1. Identify any removed or renamed symbols (functions, classes, exports, constants)
2. Search the entire codebase for remaining references to those symbols
3. Report: CRITICAL (dead ref found), or CLEAN per file."

Display results inline in the audit report under the CRITICAL section.

## Step 2b: Schema Parity Check (schema-guard agent)

If any changed files are the schema source of truth or one of its mirrors (the schema file and the API app dir of `plan_sync/board.config.json` `generators`; for example `schema.prisma` or `app/models/*.py`), launch a **schema-guard** agent (Agent tool): when `.claude/agents/schema-guard.md` exists at the repo root, launch the project's own agent (subagent_type=schema-guard), otherwise the plugin's (subagent_type=dev-brain:schema-guard), which reads files only; when the plugin's agent ran, the report says the live-database layer was not checked unless the agent states it was.

Prompt:
"Compare the schema source of truth, its ORM mirrors, and the live database for parity on tables related to these changed model files: {changed_model_files}. Report CRITICAL/WARNING/INFO mismatches."

If no model files changed, skip this step.

Display schema-guard results inline in the audit report under the CRITICAL section (for CRITICAL findings) and SUGGESTED section (for WARNING/INFO).

## Step 3: Import Integrity

For each changed file, verify imports resolve:

**Backend (Python, for example)**:
- Check that all `from app.xxx import yyy` statements reference existing modules
- Check that imported names exist in target modules
- Run, from the backend component's directory (`GUARD_STOP_<name>_DIR`): `ruff check --select F401,F811,E402 {changed_files}`

**Frontend (TypeScript, for example)**:
- Check that path alias imports (for example `@/*`, `@lib/*`, `@core/*`, `@adapters/*`) resolve to existing files
- Run the component's typecheck gate from its directory (`pnpm typecheck`, for example; if frontend files changed)

Report broken imports as CRITICAL.

## Step 4: Lint Check (Changed Files Only)

Run each touched component's lint from its directory (`GUARD_STOP_<name>_DIR`; the quick lint is `GUARD_STOP_<name>_LINT`). For example:

**Backend**:
```bash
cd <backend component dir> && ruff check {changed_backend_files}
```

**Frontend**:
```bash
cd <frontend component dir> && pnpm lint
```

Report lint errors as REQUIRED. Report lint warnings as SUGGESTED.

## Step 5: Format Check

Run each touched component's formatter in check mode (`GUARD_STOP_<name>_FORMAT`). For example:

**Backend**:
```bash
cd <backend component dir> && ruff format --check {changed_backend_files}
```

Report format violations as REQUIRED.

## Step 6: Security Scan

### 6a. Secret detection
The secret scanner on the changed files (secretlint, for example):
```bash
npx secretlint {changed_files}
```

Report any findings as CRITICAL.

### 6b. Deep security review (security-reviewer agent)

Launch a **security-reviewer** agent (Agent tool, subagent_type=dev-brain:security-reviewer) in parallel with Step 6a.

Prompt:
"Review these changed files for security issues: {changed_file_list}. Check OWASP patterns: SQL injection, auth bypass, tenant isolation violations, secret leakage, XSS, CORS misconfig, missing input validation. Report P0/P1/P2 findings."

Merge results into the audit report:
- P0 findings → CRITICAL section
- P1 findings → REQUIRED section
- P2 findings → SUGGESTED section

## Step 7: Schema Consistency

> **Note:** Schema consistency is now checked by the schema-guard agent in Step 2b.
> If Step 2b reported schema mismatches, they appear in the CRITICAL section above.

## Step 8: Story Alignment

If a story ID is detected from the current branch:
1. Read the story's acceptance criteria from the markdown file
2. Compare against the actual changes
3. Report any acceptance criteria that appear unaddressed as SUGGESTED (informational only)

## Step 8b: Plan Hygiene (plan_lint.py, read-only)

Run the reconciliation lint for every plan whose directory the branch touches (or all of them, when
unsure). It reads each plan.json against its story and bug files and never writes without `--fix`:

```bash
python3 ${CLAUDE_PLUGIN_ROOT}/scripts/plan_lint.py
```

Without arguments it lints every plan listed in `plan_sync/board.config.json` `plans`; `--plan <component>`
lints one of them (for example `--plan backend`); `--details` lists the offending items.

Classes (IELTS story-56-2), each for stories and bugs: malformed id, duplicate id, unparsed file name,
entry without file, file without entry, duplicate file, `file` field missing or wrong, missing
Status line, more than one Status line, status outside the template vocabulary (spelled exactly;
`${CLAUDE_PLUGIN_ROOT}/skills/plan-templates/STORY_TEMPLATE.md` / `BUG_TEMPLATE.md` section A), and status drift between
the file and plan.json. Only the header block (before the first `## `) is read. Report:
- **every plan**: once a plan's classes are all 0 (as every IELTS plan has been since story-56-2 and
  frontend story-56-4), ANY non-zero class is **REQUIRED**, with the items from `--details` (a new story
  or bug was filed without its plan.json entry, or a status changed on one side only).

Never run `--fix` from `/dev-brain:audit`: it is a reporting step. `--fix` only backfills `file` fields and is
run deliberately by the story that owns the reconciliation.

## Step 8c: Guard Hook Self-Tests (IELTS story-58-1)

```bash
bash ${CLAUDE_PLUGIN_ROOT}/hooks/tests/run-all.sh
```

Run it from the repo root, exactly as written: the `allowed-tools` entry
`Bash(bash ${CLAUDE_PLUGIN_ROOT}/hooks/tests/run-all.sh)` is an exact match, so a different path,
a `cd ... &&` prefix or an extra argument falls back to a permission prompt.

It runs every deny, allowance and escape case of `on-pre-bash.sh`, `on-pre-edit.sh`, `on-stop.sh`
and `${CLAUDE_PLUGIN_ROOT}/scripts/ci/wait-green.sh` against throwaway git repos and a `gh` stub (no network, no real
checkout touched). Any `FAIL` line, or a `TOTAL` with `fail` above 0, is **REQUIRED**: a guard that
no longer denies what it should, or blocks routine work it should allow.

## Step 9: Cross-Component Check

If backend API routes changed (new endpoints, changed request/response schemas):
- Check if the frontend API client or BFF routes (for example `lib/api.ts`) need corresponding updates
- Report as SUGGESTED if frontend types may need updating

## Step 9b: Visual Spot-Check (optional, non-blocking)

**Only run if ALL of the following are true:**
1. Changed files include at least one UI file (`.tsx`, for example) under the frontend component's directory
2. Dev server is already running on localhost (check port 3000 first; in a worktree, also try port 3001 — do NOT start it)

If conditions met:
1. Determine affected pages using the same page-to-route mapping as `/dev-brain:autoloop` (see the `/dev-brain:screenshot` command docs)
2. Run the component's screenshot script from its directory (`pnpm screenshot {affected_pages}`, for example; add `--port {port}` if using a non-default port)
3. Read each PNG via Read tool
4. Report visual anomalies (broken layout, invisible text, overlapping elements) as **SUGGESTED** only

If dev server is NOT running → skip with note:
  "Run /dev-brain:screenshot manually to verify visual changes."

**Never** report visual issues as CRITICAL or REQUIRED. Visual checks in audit are informational only and never cause audit FAIL.

## Step 10: Report

Present results in this format:

```
AUDIT REPORT
════════════
Branch: {branch-name}
Files changed: {count}

CRITICAL (must fix before save)
───────────────────────────────
  {number}. {description}
     {file}:{line}

REQUIRED (should fix)
─────────────────────
  {number}. {description}
     {file}:{line}

SUGGESTED (optional improvements)
─────────────────────────────────
  {number}. {description}

────────────────────────────────────────
Result: {PASS | FAIL}
  CRITICAL: {count}  REQUIRED: {count}  SUGGESTED: {count}

{If FAIL}: Fix issues with `/dev-brain:fix` or manually, then re-run `/dev-brain:audit`.
{If PASS}: Ready to save. Run `/dev-brain:save` to commit and merge.
```

A result of **PASS** means zero CRITICAL issues. REQUIRED issues generate a warning but don't block. SUGGESTED issues are informational.
