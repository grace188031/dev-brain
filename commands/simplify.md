---
description: Review changed code for reuse, quality, and efficiency — fix issues found
allowed-tools: Read, Edit, Write, Glob, Grep, Bash(git diff:*), Agent
---

Project configuration: branch names here are the conventional ones (`staging` integration, `main` default); the project's are `GUARD_INTEGRATION_BRANCH` and `GUARD_DEFAULT_BRANCH` in `.claude/guard.conf`, the review label is `GUARD_REVIEW_LABEL`, the plans are the `plans` of `plan_sync/board.config.json`, and the components and their gate commands are `GUARD_STOP_<name>_*`.

# /dev-brain:simplify

Review all changed code for reuse opportunities, quality issues, and efficiency problems.
Then fix any issues found directly.

## How It Works

1. **Get changed files**: `git diff --name-only staging`
2. **Spawn review agent**: Launch a Plan subagent (Sonnet) that reviews for:
   - Duplicated patterns that could reuse existing utilities
   - Over-engineering (unused abstractions, premature generalization)
   - Pattern violations (wrong architectural layer imports)
   - Dead code introduced by the changes
   - Unnecessarily complex logic that could be simplified
3. **Apply fixes**: Main session implements the subagent's suggestions
4. **Verify**: Re-run stop hook to confirm no new errors

## Step-by-Step

### Step 1: Identify what changed

```bash
git diff --name-only staging
```

Categorize by component (the `GUARD_STOP_COMPONENT` names; frontend/backend, for example) and type (source/test/config).

### Step 2: Spawn review subagent

Use the Agent tool:
- **subagent_type**: `Plan`
- **model**: `sonnet`
- **prompt**: Include ALL changed file paths. Ask the agent to:
  1. Read each changed file
  2. Search for existing utilities in `lib/`, `services/`, `adapters/`, `utils/` that could be reused
  3. Check for duplicated logic across the changed files
  4. Identify over-engineering (abstractions used only once, excessive configurability)
  5. Check for dead code (imports, functions, variables) introduced by changes
  6. Flag pattern violations (e.g., direct vendor SDK imports in `/core`)
  7. Return a prioritized list of actionable improvements

### Step 2b: Security scan (parallel with Step 2)

Launch a **security-reviewer** agent (Agent tool, subagent_type=dev-brain:security-reviewer) in parallel with the Plan subagent from Step 2.

Prompt:
"Review these changed files for security issues: {changed_file_list}. Check OWASP patterns: SQL injection, auth bypass, tenant isolation, secret leakage, XSS, CORS misconfig, missing input validation. Report P0/P1/P2 findings."

Merge findings into the simplification report under a **SECURITY** section.

### Step 3: Display findings

```
SIMPLIFICATION REPORT
═════════════════════
Files reviewed: {count}

[REUSE]     app/routes/items.py:45 — duplicates retry logic from app/services/retry.py
[DEAD CODE] app/services/old_parser.py:120 — import `unused_helper` never used
[SIMPLIFY]  app/pipeline/steps.py:80-95 — nested conditionals could be a dict lookup
[PATTERN]   app/routes/billing.py:30 — imports the payment SDK directly (should use adapter)

Actionable: 3 items | Informational: 1 item
```

### Step 4: Apply fixes

For each actionable finding:
1. Read the relevant file
2. Apply the simplification
3. Verify the change doesn't break functionality

### Step 5: Confirm

Run the quality gate for the affected component to ensure nothing broke: its gate commands (`GUARD_STOP_<name>_GATES`) from its directory (`GUARD_STOP_<name>_DIR`). For example:
- Backend: `ruff check app/ && pytest -q` (from the backend component's directory)
- Frontend: `pnpm lint && pnpm test` (from the frontend component's directory)

## When to Use

- **After /dev-brain:test passes**, before /dev-brain:save — ensures clean, quality code gets committed
- **Optional** — not required in the autoloop critical path
- **Manual trigger only** — run when you want a fresh-eyes review

## What This Catches That Lint Doesn't

| Layer | What it catches |
|-------|----------------|
| Lint (ruff/eslint, for example) | Syntax, style, unused imports |
| Tests (pytest/vitest, for example) | Behavioral regressions |
| **/dev-brain:simplify** | **Architectural quality**: duplication, over-engineering, missed reuse, dead code patterns |

## Notes

- Uses Sonnet model for cost efficiency
- Fresh context provides an unbiased review perspective
- Focuses on the delta (changed files), not the entire codebase
- Will NOT refactor code that wasn't changed — respects the "small diffs" principle
