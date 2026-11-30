---
description: Investigate an issue — root cause analysis, document bug story, plan and implement fix
argument-hint: <issue description, error message, or file:line>
allowed-tools: Read, Edit, Write, Glob, Grep, Bash(git:*), Bash(gh:*), Bash(pnpm:*), Bash(npx:*), Bash(secretlint:*), Bash(node:*), Agent
---

Project configuration: branch names here are the conventional ones (`staging` integration, `main` default); the project's are `GUARD_INTEGRATION_BRANCH` and `GUARD_DEFAULT_BRANCH` in `.claude/guard.conf`, the review label is `GUARD_REVIEW_LABEL`, the plans are the `plans` of `plan_sync/board.config.json`, and the components and their gate commands are `GUARD_STOP_<name>_*`.

# Troubleshoot: $ARGUMENTS

Investigate the reported issue, perform root cause analysis, document findings in a bug story, plan and implement the fix.

---

## Command Execution Rules

**CRITICAL — Compound commands will block the session:**
- NEVER combine commands with `&&`, `||`, or `;` operators in a single Bash call
- ALWAYS execute each command as a separate Bash tool call

---

## Phase 1: Parse and Classify the Issue

Extract issue details from `$ARGUMENTS`. The input can be:
- **Error message / stack trace**: Parse the error type, message, and file locations
- **Description of broken behavior**: Identify what's broken and where
- **File path with line number** (`file.ts:42`): Start investigation at that location
- **GitHub issue URL**: Fetch issue details with `gh issue view {number}`

Classify the issue:
- **Category**: runtime error | build error | type error | logic bug | UI bug | security issue | performance issue
- **Priority estimate**: P0 | P1 | P2 | P3 (the BUG_TEMPLATE.md `Priority:` line; one clause on who is affected)
- **Affected area**: the surface (files or routes) that goes in the template's `Component:` line

### 1b. Determine Affected Component

Determine which component this bug belongs to. The components are the `component` values of `plan_sync/board.config.json` `plans` (the `GUARD_STOP_COMPONENT` names; `frontend` and `backend`, for example). Decide based on:
- File paths in the error/stack trace (a path under a component's directory, `GUARD_STOP_<name>_DIR`, or matching its `GUARD_STOP_<name>_TOUCH_ERE`, belongs to that component)
- Technology mentioned (for example Next.js/React/TypeScript → frontend, FastAPI/Python/the ORM → backend)
- Route patterns (for example BFF `/api/` proxy routes → frontend, API `/api/v1/` endpoints → backend)
- UI/component bugs → the frontend component, pipeline/webhook/data bugs → the backend component

Set these variables for the rest of the workflow:
- **Component**: one of the configured component names (`frontend` or `backend`, for example)
- **Plan directory**: the directory of that component's plan.json listed in `plan_sync/board.config.json` `plans` (for example `frontend/frontend_plan` or `backend/backend_plan`)
- **Plan JSON**: `{plan_dir}/plan.json`
- **Bugs directory**: `{plan_dir}/bugs/`

Display:
```
ISSUE RECEIVED
══════════════
Input: {$ARGUMENTS summary}
Category: {category}
Estimated Priority: {P0|P1|P2|P3}
Affected Area: {surface}
Component: {component}
Plan Dir: {plan_dir}

Beginning root cause analysis...
```

---

## Phase 2: Root Cause Analysis

### 2a. Spawn Investigation Subagent

Launch an Explore subagent (Agent tool, subagent_type=Explore) with the issue details.

Prompt the subagent with:
```
Investigate this issue: {$ARGUMENTS}
1. Find the relevant source files and read them
2. Trace the call chain backwards from the symptom
3. Check recent git changes to affected files (git log -5 -- {file})
4. Search for similar patterns elsewhere that work correctly
5. Check existing bug reports in every `<plan dir>/bugs/` (one per plan listed in plan_sync/board.config.json)
Report: root cause location (file:line), confidence (High/Medium/Low),
contributing factors, and evidence.
```

### 2b. Review and Synthesize

Review the subagent's findings. If confidence is Low, investigate further manually.

### 2c. Synthesize Root Cause

Determine:
- **Root cause**: The specific code, logic, or configuration error
- **Contributing factors**: Why the bug wasn't caught (missing tests, no validation, etc.)
- **Impact scope**: What else is affected by this root cause
- **Confidence level**: High (confirmed) | Medium (strong evidence) | Low (hypothesis)

Display:
```
ROOT CAUSE ANALYSIS
═══════════════════
Symptom: {what the user observed}
Root Cause: {specific technical explanation}
Location: {file_path}:{line_number}
Confidence: {High|Medium|Low}

Contributing Factors:
  - {factor 1}
  - {factor 2}

Impact Scope:
  - {affected component/feature 1}
  - {affected component/feature 2}

Evidence:
  1. {evidence item 1 with file:line reference}
  2. {evidence item 2}
  3. {evidence item 3}
```

If confidence is Low → inform the user and ask whether to proceed or investigate further.

---

## Phase 3: Document Bug Story

Create the bug doc from the canonical template `${CLAUDE_PLUGIN_ROOT}/skills/plan-templates/BUG_TEMPLATE.md`.

### 3a. Assign Bug ID

Read `{plan_dir}/plan.json` and check the `bugs` array. If no `bugs` array exists, one will be created. Assign the next available bug ID:
- If `bugs` is empty or missing or has `[bug-1, bug-2]` → next is `bug-3`
- Format: `bug-{N}` (lowercase)
- Also check every **other** plan.json listed in `plan_sync/board.config.json` to avoid ID collisions across components

### 3b. Generate Bug Slug

From the issue, create a short slug:
- Lowercase, hyphens, max ~40 chars
- Example: `api-validation-error`, `auth-redirect-loop`, `null-tenant-context`

### 3c. Create Bug Story Markdown (canonical template)

The ONLY format for a new bug doc is `${CLAUDE_PLUGIN_ROOT}/skills/plan-templates/BUG_TEMPLATE.md` (IELTS story-56-1). Do not
use any older inline header (the starter's inline bug template is retired; IELTS story-53-2b).

1. Path: `{plan_dir}/bugs/bug-{N}-{slug}.md`, **not zero-padded** (`bug-7-...`, never `bug-007-...`;
   BUG_TEMPLATE.md section B). Early files that were zero-padded before this convention keep their names.
2. Copy `${CLAUDE_PLUGIN_ROOT}/skills/plan-templates/BUG_TEMPLATE.md` from the line AFTER the `---` ruler down to (not
   including) the second ruler, and fill every placeholder from the Phase 2 analysis. Every heading
   stays; "None" is a valid body.
3. Header: plain `Key: value` lines (no bold, no bullets). `Status: Open` (record before fixing;
   the first word must be a token from BUG_TEMPLATE.md section A). `Priority` P0-P3 with one
   clause; `Effort` a size (XS-L); `Found:` date, who found it, environment; `Related:`. The
   `## Fixture` section (not a header line) names the test path or `none yet`.
4. Keep these sections exactly as the template has them (IELTS security review 2026-11-08):
   - the **"Never paste"** line under Symptom (no secret value, token, DSN key, presigned URL,
     connection string, email address or other personal data; names and redacted shapes only);
   - `## Security Checklist` only when the Fix touches one of the triggers listed in BUG_TEMPLATE.md's Security Checklist (the one list; the four boxes); add it at step 7a if the final diff hits one, otherwise leave it out.
5. Root cause unknown? Keep the heading, write "NOT yet known" and the first diagnostic step.

### 3d. Register Bug in plan.json (compact shape)

Add one entry to the top-level `bugs` array of `{plan_dir}/plan.json` (create the array if it is
missing), in exactly this key order (BUG_TEMPLATE.md section B):

```json
{
  "id": "bug-{N}",
  "title": "{same sentence as the H1}",
  "component": "{component}",
  "status": "Open",
  "priority": "{P0|P1|P2|P3}",
  "effort": "{XS|S|M|L}",
  "created": "{YYYY-MM-DD}",
  "file": "bugs/bug-{N}-{slug}.md"
}
```

Write it with `json.dumps(plan, indent=2, ensure_ascii=True)` and validate with
`python3 -c "import json; json.load(open(...))"`. The `status` token and the file's Status first
word always change in the same commit.

Display:
```
BUG DOCUMENTED
══════════════
Bug ID: bug-{N}
Component: {component}
File: {plan_dir}/bugs/bug-{N}-{slug}.md
Added to: {plan_dir}/plan.json
Priority: {P0|P1|P2|P3}

Proceeding to fix implementation...
```

---

## Phase 4: Create Branch

Ensure we start from a clean staging branch:
```bash
git checkout staging
```
```bash
git pull origin staging
```

Create the fix branch (include component in branch name per repo convention):
```bash
git checkout -b fix/{component}/bug-{N}-{slug}
```

Set the bug doc's Status to `In Progress` (first word; free text after it may name the branch) and
the plan.json entry's `"status"` to `"In Progress"` in the same commit. The compact entry has no
`gitBranch` and no `notes` key (plan.json is an index, IELTS story-56-4); the branch goes in the md Status line if useful.

---

## Phase 5: Implement the Fix

Follow the `## Fix` section of the bug doc (Phase 3c). Anything that needs the user's decision is asked first.

### 5a. Execute Fix Steps

For each step in the plan:
1. Read the target file
2. Apply the change using Edit tool
3. Verify with the component's typecheck gate (`pnpm typecheck`, for example) after significant changes

### 5b. Add or Update Tests

If test infrastructure exists (check for the component's test runner; vitest or pytest, for example):
1. Find or create the test file for the affected module
2. Add a test case that:
   - Reproduces the original bug condition
   - Verifies the fix resolves it
   - Tests edge cases around the fix

### 5c. Verify Against the Bug Doc

Confirm the change matches `## Fix`, removes the behaviour in `## Symptom`, and that the `## Fixture`
test was red before the change and is green after (record the red count).

---

## Phase 6: Quality Gates

Run all quality checks. Follow the retry policy from CLAUDE.md.

Run quality gates for the **affected component**: its gate commands (`GUARD_STOP_<name>_GATES`), from its directory (`GUARD_STOP_<name>_DIR`). The two blocks below are examples for a TypeScript frontend and a Python backend.

### 6a. Frontend Quality Gates (if component = frontend; for example)
```bash
# Run from the frontend component's directory
pnpm lint           # If fails → pnpm lint --fix → retry once → if still fails, STOP
pnpm typecheck      # If fails → fix errors → retry (max 2) → if still fails, STOP
pnpm build          # If fails → fix errors → retry (max 2) → if still fails, STOP
npx secretlint "**/*"  # If fails → STOP immediately. NEVER auto-fix secrets.
```

### 6b. Backend Quality Gates (if component = backend; for example)
```bash
# Run from the backend component's directory
ruff check app/     # If fails → ruff check --fix app/ → retry once → if still fails, STOP
mypy app/           # If fails → fix errors → retry (max 2) → if still fails, STOP
pytest -q           # If fails → fix errors → retry (max 2) → if still fails, STOP
```

### 6c. Security Scan (all components)
```bash
npx secretlint "**/*"
```
(the secret scanner; secretlint, for example). If fails → **STOP immediately**. NEVER auto-fix secrets.

### 6e. Quality Report

```
QUALITY GATES
═════════════
Lint:       {PASS|FAIL}
Typecheck:  {PASS|FAIL}
Build:      {PASS|FAIL}
Secretlint: {PASS|FAIL}

Result: {ALL PASS | BLOCKED}
```

If any gate fails after retries → **STOP** and display what needs manual attention.

---

## Phase 7: Update Documentation

### 7a. Update Bug Story Markdown

1. Fill `## Root cause` (mechanism with file:line; refuted hypotheses kept, marked REFUTED)
2. If the final diff hits a trigger in BUG_TEMPLATE.md's Security Checklist and the section is absent, add it now; tick the boxes that hold
3. Fill `## Affected files` and, if reusable, `## Lesson` (copied to CLAUDE.md, the project's `.claude/rules/`, or proposed for the matching dev-brain skill, in the same PR)
4. Append to `## Change Log`: `- {date}: Fix implemented ({one-line summary})`
5. Fill `## Fixture` (test path, red count, command) and `## Verification`.
6. Status stays `In Progress` until the fix PR merges; Phase 8 sets `Fixed` with the PR number
   (BUG_TEMPLATE.md section C). Never `Done` (legacy token, maps to Fixed).

### 7b. Update plan.json

Update the compact bug entry in `{plan_dir}/plan.json` (same commit as 7a):
1. `"effort"`: correct it if the estimate was wrong
2. `"status"`: set to `"Fixed"` together with the doc in Phase 8, after the merge

The mechanism, the fix and the proof go in the md (`## Root cause`, `## Fix`, `## Verification`,
`## Change Log`), never into plan.json.

**Board refresh (IELTS story-58-6):** only from the main checkout on `staging` (`git -C <main checkout> branch --show-current` prints `staging`, and after `git -C <main checkout> fetch origin staging`, `git -C <main checkout> diff --quiet origin/staging -- plan_sync/board.config.json` exits 0, so the config carries no uncommitted or unpushed edit; IELTS batch-2026-11-21 B1), run `python3 ${CLAUDE_PLUGIN_ROOT}/scripts/plan_board.py` with the main checkout as the working directory (it writes the gitignored `plan_sync/BOARD.html` and `BOARD.md`, the `outputHtml` and `outputMd` of `plan_sync/board.config.json`; without `gh` it folds Testing into Implementation). Never run this refresh in, or publish a board generated by, a feature branch or a worktree (the PostToolUse hook's local regeneration there is never published): their `plan_sync/board.config.json` (the title deny-list and `artifactUrl`) is unreviewed until merged; when either check fails, skip the republish and say so. If the main checkout's `plan_sync/board.config.json` `artifactUrl` is non-empty, republish `plan_sync/BOARD.html` to that URL with the Artifact tool (read it first, then publish with `url` = `artifactUrl`). The board stays private: never a share link, never `pin`, never a new URL; skip this when `artifactUrl` is empty or the Artifact tool is not available. The board is read-only and never edited by hand.

---

## Phase 8: Save and Deliver

Delegate to `/dev-brain:save` for the full commit/push/PR/merge workflow.

Before running `/dev-brain:save`, prepare the commit message context:
- **Commit message format:** `fix({component}/{scope}): {description} (bug-{N})`
- **PR body should include:** Bug ID, root cause summary, verification checklist, link to bug story file

Run `/dev-brain:save` — it handles staging, committing, pushing, PR creation, and merge.

After the merge: set the bug doc's Status to `Fixed (PR #{n}, merged {date})` and the plan.json
`"status"` to `"Fixed"` in one small commit (BUG_TEMPLATE.md section C); append the release number
when it is promoted.

> `/dev-brain:save` includes scope cleanup, quality hints, and all future improvements automatically.

---

## Phase 9: Summary Report

Display the complete troubleshooting report:

```
TROUBLESHOOT COMPLETE
═════════════════════

ISSUE
─────
Input: {original $ARGUMENTS}
Category: {category}

ROOT CAUSE
──────────
Cause: {root cause}
Location: {file:line}
Confidence: {level}

BUG STORY
─────────
ID: bug-{N}
Component: {component}
File: {plan_dir}/bugs/bug-{N}-{slug}.md
Priority: {P0|P1|P2|P3}

FIX
───
Branch: fix/{component}/bug-{N}-{slug}
Commit: {short-hash} {commit-message}
PR: {pr-url}
Status: {Merged to staging | Pending review}
Files changed: {count}

QUALITY
───────
Lint: PASS | Typecheck: PASS | Build: PASS | Secretlint: PASS

DOCUMENTATION
─────────────
  - {plan_dir}/bugs/bug-{N}-{slug}.md — Full bug story with RCA
  - {plan_dir}/plan.json — Bug registered
  - PR description — Root cause and verification steps
```

---

## Safety Rules

1. **Never modify locked core files** without asking:
   - the project's `GUARD_LOCKED_PATHS_ERE` in `.claude/guard.conf` (for example the schema source of truth, `middleware.ts`, `lib/auth.ts`, `lib/auth.config.ts`, the auth route handler)
2. **Never auto-fix secretlint failures** — instant stop
3. **Never use `--no-verify`** to bypass hooks
4. **Never stage `.env` files or secrets**
5. **Ask the user if confidence is Low** — don't implement a fix you're not sure about
6. **Create the `{plan_dir}/bugs/` directory** if it doesn't exist (the `bugs/` directory next to the component's plan.json)
7. **Scope the fix narrowly** — fix the bug, don't refactor surrounding code
8. **If the fix touches High/Critical risk areas** → document everything but STOP before implementing. Present the plan and ask for approval.
