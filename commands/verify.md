---
description: Verify acceptance criteria — fresh-context review of implementation
argument-hint: [component] <story-id>
allowed-tools: Read, Glob, Grep, Bash(git diff:*), Agent
---

Project configuration: branch names here are the conventional ones (`staging` integration, `main` default); the project's are `GUARD_INTEGRATION_BRANCH` and `GUARD_DEFAULT_BRANCH` in `.claude/guard.conf`, the review label is `GUARD_REVIEW_LABEL`, the plans are the `plans` of `plan_sync/board.config.json`, and the components and their gate commands are `GUARD_STOP_<name>_*`.

# /verify $ARGUMENTS

Verify that ALL acceptance criteria from a story are implemented in the current code changes.
Uses a fresh-context subagent to avoid bias from the implementation session.

## How It Works

1. **Parse arguments**: Extract component and story ID
2. **Read story file**: Find and read the full story from the component's plan directory
3. **Extract criteria**: Parse ALL acceptance criteria from the story
4. **Get changed files**: Run `git diff --name-only staging` to find what changed
5. **Spawn verification agent**: Launch a read-only Explore subagent that:
   - Reads each changed file
   - Maps each acceptance criterion to code evidence (file:line)
   - Returns VERIFIED or MISSING per criterion
6. **Report results**: Display criterion-level verification report

## Argument Parsing

The component is one of the `component` values of `plan_sync/board.config.json` `plans` (`backend` and `frontend`, for example):

```
/dev-brain:verify backend story-15-6     → component=backend, story=story-15-6
/dev-brain:verify frontend story-1-6     → component=frontend, story=story-1-6
/dev-brain:verify story-15-6             → auto-detect from plan directories
```

## Step-by-Step

### Step 1: Find the story file

Look in `<plan dir>/stories/story-{id}*.md` for each plan listed in `plan_sync/board.config.json` `plans`, where the plan dir is the directory of that plan.json (for example):
- `backend/<plan dir>/stories/story-{id}*.md`
- `frontend/<plan dir>/stories/story-{id}*.md`

If component specified, only look in that plan's directory. If not, check all of them — if found in more than one, STOP and ask.

### Step 2: Extract acceptance criteria

Read the story file. Find the "Acceptance Criteria" section (or "Definition of Done", "AC", "Criteria").
Extract every criterion — these are usually bullet points or numbered items.

### Step 3: Get changed files

```bash
git diff --name-only staging
```

Filter to the relevant component's directory (`GUARD_STOP_<name>_DIR`, or the files matching its `GUARD_STOP_<name>_TOUCH_ERE`).

### Step 4: Spawn verification subagent

Use the Agent tool with these parameters:
- **subagent_type**: `Explore`
- **prompt**: Include ALL acceptance criteria and ALL changed file paths. Ask the agent to:
  1. Read each changed file
  2. For each criterion, find concrete code evidence (file path + line number + what it does)
  3. Return a structured report: VERIFIED (with evidence) or MISSING (with explanation)

### Step 5: Display report

Format the subagent's response as:

```
VERIFICATION REPORT
═══════════════════
Story: {story-id} — {title}
Component: {component}
Changed files: {count}

Criteria:
  [VERIFIED] Criterion 1 — evidence: app/routes/items.py:45 (handles retry logic)
  [VERIFIED] Criterion 2 — evidence: tests/test_items.py:120 (tests retry)
  [MISSING]  Criterion 3 — No error handling for timeout case found
  [VERIFIED] Criterion 4 — evidence: app/models/job.py:30 (DEAD status)

Result: 3/4 VERIFIED — 1 criterion needs implementation
```

### Step 6: Next action

- If ALL criteria VERIFIED → output "All acceptance criteria verified. Safe to complete."
- If any MISSING → list what needs to be done and continue implementing

## Integration with /dev-brain:autoloop

When used in an autoloop session, `/dev-brain:verify` should be run before declaring `<promise>TASK_COMPLETE</promise>`.
If any criteria are MISSING, continue implementing — do NOT declare completion.

## Notes

- This is a **read-only** verification — it does NOT modify code
- Uses the configured model via Agent tool — appropriate for review tasks
- Fresh context avoids the bias of "I just wrote this, so it must be right"
- Criterion evidence must cite specific file:line, not just "it's implemented"
