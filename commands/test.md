---
description: Smart test runner — detect component from changes and run relevant tests
allowed-tools: Read, Glob, Grep, Bash(git diff:*), Bash(git status:*), Bash(cd:*), Bash(pytest:*), Bash(python:*), Bash(pnpm:*), Bash(uv:*), Bash(export:*)
---

Project configuration: branch names here are the conventional ones (`staging` integration, `main` default); the project's are `GUARD_INTEGRATION_BRANCH` and `GUARD_DEFAULT_BRANCH` in `.claude/guard.conf`, the review label is `GUARD_REVIEW_LABEL`, the plans are the `plans` of `plan_sync/board.config.json`, and the components and their gate commands are `GUARD_STOP_<name>_*`.

# Smart Test Runner

Detect which component(s) changed, run relevant tests, and report results.

---

## Step 1: Detect Changes

```bash
git diff --name-only staging
git status --short
```

Categorize changed files by component: a file belongs to the component whose `GUARD_STOP_<name>_TOUCH_ERE` it matches (for example paths starting with `backend/` or `frontend/`):
- **Backend files**: the backend component's files
- **Frontend files**: the frontend component's files
- **Other**: root configs, plan files (skip testing for these)

If no changed source files detected, inform the user and ask what to test.

## Step 2: Identify Test Files

**For backend changes** (a Python component, for example):
- Map source files to test files: `app/{module}.py` → `tests/test_{module}.py`
- Check if specific test files exist for changed modules
- List any changed source files that have NO corresponding test file (warn)

**For frontend changes** (a TypeScript component, for example):
- Map source files to test files: `{path}/{file}.ts` → `{path}/{file}.test.ts` or `tests/{path}/{file}.test.ts`
- Check if specific test files exist for changed modules
- List any changed source files that have NO corresponding test file (warn)

## Step 3: Run Backend Tests

If backend files changed, run the component's test gate (the test command among its `GUARD_STOP_<name>_GATES`) from its directory (`GUARD_STOP_<name>_DIR`). For example:

```bash
cd <backend component dir> && python -m pytest -q
```

If specific test files were identified, run only those for faster feedback:
```bash
cd <backend component dir> && python -m pytest {specific_test_files} -q
```

For coverage on changed files:
```bash
cd <backend component dir> && python -m pytest --cov=app --cov-report=term-missing {specific_test_files}
```

## Step 4: Run Frontend Tests

If frontend files changed, run the component's test gate from its directory. For example:

```bash
cd <frontend component dir> && pnpm test
```

If specific test files were identified:
```bash
cd <frontend component dir> && pnpm test -- {specific_test_files}
```

## Step 5: Report Results

```
TEST RESULTS
════════════
Branch: {branch-name}
Changed files: {count}

BACKEND
───────
  Tests run: {count}
  Passed: {count}
  Failed: {count}
  {pass/fail details with file:line for failures}

  Coverage (changed files):
    {file}: {percent}%
    ...

  Missing tests:
    {files with no corresponding test file}

FRONTEND
────────
  Tests run: {count}
  Passed: {count}
  Failed: {count}
  {pass/fail details}

────────────────────────────────
Result: {ALL PASS | FAILURES DETECTED}
```

If tests fail, show the failure details with file paths and line numbers so the user can navigate directly to the issue.

If no test files exist for changed code:
```
WARNING: No test files found for:
  - {changed_file_1}
  - {changed_file_2}
Consider adding tests before saving.
```
