---
description: Capture session state for clean handoff to next session
allowed-tools: Read, Glob, Grep, Bash(git *)
---

Project configuration: branch names here are the conventional ones (`staging` integration, `main` default); the project's are `GUARD_INTEGRATION_BRANCH` and `GUARD_DEFAULT_BRANCH` in `.claude/guard.conf`.

# /dev-brain:compact-checkpoint

Captures the current session state in a structured format for easy handoff to the next Claude Code session. Use this before `/compact` or when approaching context limits.

## When to Use

- Context window is getting large (200+ messages)
- Before running `/compact`
- Before ending a long session
- When you see signs of context degradation (repeating work, forgetting earlier decisions)

## Output Format

Generate and display the following checkpoint:

```
SESSION CHECKPOINT
══════════════════
Date: {YYYY-MM-DD}
Branch: {current branch}
Base: {staging|main}

## What Changed
{list of files changed vs base, from git diff --name-only}

## What Was Done
- {Summary of completed work — 2-3 bullet points}
- {Include story IDs if applicable}

## Key Decisions Made
- {Important architectural or implementation decisions}
- {Trade-offs chosen and why}

## Current State
- Status: {in-progress | blocked | ready-for-review}
- Quality gate: {passing | failing — which checks}
- Tests: {passing | failing — which tests}

## What's Left
- {Remaining work items — bullet list}
- {Known issues or blockers}

## Important Context
- {Any non-obvious context the next session needs}
- {File paths, function names, or patterns to remember}
- {Gotchas or things that didn't work}
```

## Steps

1. Run `git branch --show-current` to get current branch
2. Run `git diff --name-only staging` to get changed files
3. Run `git log --oneline staging..HEAD` to get commits in this session
4. Summarize the work done based on commits and changed files
5. Check if quality gate passes (quick check, don't run full suite)
6. Output the checkpoint in the format above

## Tips

- Copy the checkpoint output and paste it as the first message in your next session
- The next session can immediately understand where you left off
- Include file:line references for anything the next session needs to find
