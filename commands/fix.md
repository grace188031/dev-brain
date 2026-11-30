---
description: Fix issues found by audit — systematically resolve CRITICAL and REQUIRED issues
allowed-tools: Read, Edit, Write, Glob, Grep, Bash(git diff:*), Bash(git status:*), Bash(ruff:*), Bash(pnpm:*), Bash(npx:*), Bash(secretlint:*), Bash(cd:*)
---

Project configuration: branch names here are the conventional ones (`staging` integration, `main` default); the project's are `GUARD_INTEGRATION_BRANCH` and `GUARD_DEFAULT_BRANCH` in `.claude/guard.conf`, the review label is `GUARD_REVIEW_LABEL`, the plans are the `plans` of `plan_sync/board.config.json`, and the components and their gate commands are `GUARD_STOP_<name>_*`.

# Fix Audit Issues

Systematically fix issues found by `/dev-brain:audit`. Addresses CRITICAL issues first, then REQUIRED.

---

## Step 1: Run Audit

First, run the full audit to discover current issues. Follow the same steps as `/dev-brain:audit`:

1. Identify changed files (`git diff --name-only staging`)
2. Run all audit checks: dead references, import integrity, lint, format, security, schema consistency

Collect all issues categorized as CRITICAL, REQUIRED, or SUGGESTED.

## Step 2: Triage

Display the issue summary:

```
ISSUES FOUND
═════════════
CRITICAL: {count}
REQUIRED: {count}
SUGGESTED: {count} (will not auto-fix)

Fixing CRITICAL issues first...
```

If no CRITICAL or REQUIRED issues → report "No issues to fix" and stop.

IMPORTANT: Never auto-fix SUGGESTED issues. Only fix CRITICAL and REQUIRED.

## Step 3: Fix CRITICAL Issues (One at a Time)

For each CRITICAL issue, in order:

### 3a. Dead References
- If a symbol was removed but still referenced: either restore the symbol, update the references, or remove the dead references
- Prefer updating references over restoring removed code

### 3b. Broken Imports
- Fix import paths to point to correct locations
- If a module was moved, update all import statements
- If a symbol was renamed, update all references

### 3c. Security Issues
- Remove any hardcoded secrets — replace with environment variable references
- Fix any `eval()` usage — replace with safe alternatives
- Fix unparameterized SQL — use parameterized queries

### 3d. Schema Mismatches
- If an ORM mirror diverges from the schema source of truth, update the mirror to match
- NOTE: Modifying the mirror models (for example `app/models/*.py` in the backend component) requires explicit approval (locked core file, `GUARD_LOCKED_PATHS_ERE`). Ask the user before making changes.

### 3e. After Each Fix
Re-run the specific check that found the issue to verify it's resolved:
```
  Fixed: {issue description}
  Verified: {check name} now passes
```

If the fix introduces new issues, address those before moving on.

## Step 4: Fix REQUIRED Issues

After all CRITICAL issues are resolved, move to REQUIRED issues:

### 4a. Lint Errors
Run each touched component's lint with auto-fix from its directory (`GUARD_STOP_<name>_DIR`). For example:

**Backend**:
```bash
cd <backend component dir> && ruff check --fix {files}
```

**Frontend**:
```bash
cd <frontend component dir> && pnpm lint
```
Then manually fix any issues that auto-fix didn't resolve.

### 4b. Format Issues
Run the component's formatter (`GUARD_STOP_<name>_FORMAT`). For example:

**Backend**:
```bash
cd <backend component dir> && ruff format {files}
```

### 4c. After Each Fix
Re-run the specific check to verify.

## Step 5: Final Audit

Run the complete audit one more time to confirm all CRITICAL and REQUIRED issues are resolved:

```
FINAL AUDIT
═══════════
CRITICAL: 0
REQUIRED: 0
SUGGESTED: {count} (not auto-fixed)

Result: PASS

Ready to save. Run `/dev-brain:save` to commit and merge.
```

## Safety Rules

1. **Never modify files outside the story's scope** — only fix files that are already changed or that reference changed code
2. **Never auto-fix SUGGESTED issues** — these are informational only
3. **Never modify locked core files** without asking the user first — the project's `GUARD_LOCKED_PATHS_ERE` in `.claude/guard.conf`, for example:
   - the ORM mirror models (`app/models/*.py` in the backend component)
   - `middleware.ts` in the frontend component
   - `lib/auth.ts`, `lib/auth.config.ts` in the frontend component
4. **One fix at a time** — verify each fix before moving to the next
5. **If a fix is unclear or risky** — ask the user rather than guessing
