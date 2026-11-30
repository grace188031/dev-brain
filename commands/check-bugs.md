---
description: Check documented bugs for files related to current work
allowed-tools: Read, Glob, Grep, Bash(git diff:*)
---

Project configuration: branch names here are the conventional ones (`staging` integration, `main` default); the project's are `GUARD_INTEGRATION_BRANCH` and `GUARD_DEFAULT_BRANCH` in `.claude/guard.conf`, and the plans are the `plans` of `plan_sync/board.config.json`.

# Check Bugs

Scan documented bug reports for mentions of currently changed or specified files.

## If arguments provided
Use the arguments as file paths or feature names to search for.

## If no arguments
Detect changed files from `git diff --name-only staging` and search for those.

## Search
1. Extract basenames from file paths
2. Grep `<plan dir>/bugs/*.md` for every plan listed in `plan_sync/board.config.json` `plans`
   (the plan dir is the directory of that plan.json) for each basename
3. Display matches with the bug file name and the matching line

## Output
```
BUG SCAN
════════
[MATCH] bug-7-retry-loop-never-exits.md:14 — mentions retry.py
[MATCH] bug-5-upload-normalization.md:8 — mentions upload_service.py

No matches: "No documented bugs reference these files."
```
