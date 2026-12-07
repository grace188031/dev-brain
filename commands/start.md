---
description: Start work on a story — validate, create branch, display context
argument-hint: [component] <story-id> — e.g., "frontend story-1-6" or "story-15-1"
allowed-tools: Read, Edit, Write, Glob, Grep, Bash(git:*), Agent
---

Project configuration: branch names here are the conventional ones (`staging` integration, `main` default); the project's are `GUARD_INTEGRATION_BRANCH` and `GUARD_DEFAULT_BRANCH` in `.claude/guard.conf`, the review label is `GUARD_REVIEW_LABEL`, the plans are the `plans` of `plan_sync/board.config.json`, and the components and their gate commands are `GUARD_STOP_<name>_*`.

# Start Story: $ARGUMENTS

Begin work on the specified story. Validate prerequisites, create a branch, and display full context.

---

## Step 1: Parse Arguments

Parse `$ARGUMENTS` for an optional component prefix and the story ID.

**Format**: `[<component>] story-{epic}-{seq}` or just `story-{epic}-{seq}`, where `<component>` is one of the `component` values of `plan_sync/board.config.json` `plans`.

Examples (a project with `frontend` and `backend` components):
- `/dev-brain:start frontend story-1-6` → component = frontend, story = story-1-6
- `/dev-brain:start backend story-14-2` → component = backend, story = story-14-2
- `/dev-brain:start story-15-1` → component = auto-detect, story = story-15-1
- `/dev-brain:start 14-2` → interpret as `story-14-2`, auto-detect component

## Step 2: Locate Story in Plan

Read every plan file: each plan.json listed in `plan_sync/board.config.json` `plans` (`{"component": ..., "path": ...}`; the plan dir is the directory of that plan.json).

Search for the story by matching `id` field.

**If component was specified**: Only search in that component's plan. If not found there, report error and stop.

**If component was NOT specified**:
- If story exists in **only one** plan → use that component (safe)
- If story exists in **more than one** plan → **STOP** and ask:
  ```
  AMBIGUOUS STORY ID
  ═══════════════════
  story-{id} exists in SEVERAL plans:
    - {component A}: {story title from that plan}
    - {component B}: {story title from that plan}

  Please specify: /dev-brain:start {component A} story-{id}
                   /dev-brain:start {component B} story-{id}
  ```
- If not found in any → report error and stop.

## Step 3: Validate Prerequisites

Check:
1. **Status**: Story must NOT be terminal: `Done`, `Deferred`, `Superseded` or `Removed` (vocabulary: `${CLAUDE_PLUGIN_ROOT}/skills/plan-templates/STORY_TEMPLATE.md` section A; legacy `Killed`, `Cancelled` and `Wontfix` also count as terminal). If terminal, warn and stop.
2. **Dependencies**: ALL stories in the `dependencies` array must have `status: "Done"`; a bug dependency must be `Fixed` or `Documented` (legacy `Done`, `Resolved` accepted). A `<component>/` prefix names another plan. If not, list unmet dependencies and stop.
3. **Current branch**: Warn if already on a story branch (suggest finishing current work first).

## Step 4: Read Story Details

Find and read the story markdown file. Search in `<plan dir>/stories/` of the story's plan (the plan dir is the directory of its plan.json).

Use glob pattern: `**/story-{epic}-{seq}*.md`

If no file matches but the story exists in plan.json, create it now from
`${CLAUDE_PLUGIN_ROOT}/skills/plan-templates/STORY_TEMPLATE.md` at the path the entry's `file` field names (or
`<plan dir>/stories/story-{epic}-{seq}-{slug}.md`), filled from the plan.json `title`, `priority`,
`storyPoints` and `dependencies`; plan.json is an index in every plan (story-56-4), so the Goal,
the ACs and the files come from the user, never from plan.json. Then read it as usual.
Step 7 sets its status.

Also read the parent epic context from the epic md the epic's `file` field names (its `## Goal`).

## Step 5: Create Branch

Determine branch type from the story md's `Type:` header line (the `storyType` enum in
`${CLAUDE_PLUGIN_ROOT}/skills/plan-templates/plan.schema.json`):
- `feature` (or legacy `feat`) → `feat/`
- `bug` or `fix` → `fix/`
- `infra`, `ops`, `decision`, `eval`, `guardrail` (or legacy `chore`) → `chore/`
- `refactor` → `refactor/`
- `docs` → `docs/`
- Default → `feat/`

Generate branch name: `{type}/{component}/story-{id}-{short-slug}`
- Component: the `component` of the plan.json that contains the story, or `root` (for repo-level stories)
- Short slug: take story title, lowercase, replace spaces with hyphens, truncate to ~40 chars
- Example: `feat/frontend/story-1-2-api-client`, `chore/backend/story-14-8-remove-queue`

First, detect if we're in a worktree (e.g., started via `claude --worktree`):

```bash
IS_WORKTREE=$(git rev-parse --git-common-dir 2>/dev/null)
```

**If in a worktree** (`$IS_WORKTREE` is NOT `.git`): The worktree already has a branch (auto-created by `claude --worktree`). Rename it to the standard naming convention and rebase onto latest staging:

```bash
git fetch origin staging
git rebase origin/staging
git branch -m {branch-name}
```

Push in a separate Bash call, after the rename:

```bash
git push -u origin {branch-name}
```

Display: `"Worktree detected — renamed branch to: {branch-name}"`

**If in the main repo** (`$IS_WORKTREE` is `.git`): Create the branch normally:

```bash
git fetch origin staging
git checkout -b {branch-name} origin/staging
```

Push in a separate Bash call, never in the same one:

```bash
git push -u origin {branch-name}
```

Two calls because the guard hook judges the branch checked out when a call starts: in one call
with the checkout, the push still runs from `staging` and the hook denies the whole call, so
nothing runs; after the checkout the next call is on the feature branch.

This creates the branch from `origin/staging` without checking out staging locally. The feature branch is immediately visible on GitHub, even before any code changes are made.

## Step 6: Display Story Context

Present the story information clearly:

```
STARTING STORY
══════════════

Story: story-{id} — {title}
Component: {component}
Epic: {epic-id} — {epic-title}
Branch: {branch-name}
Priority: {priority} | Effort: {storyPoints}

GOAL
────
{story goal}

ACCEPTANCE CRITERIA
───────────────────
{acceptance criteria list}

CONSTRAINTS
───────────
{constraints}

NON-GOALS
─────────
{non-goals}

FILES LIKELY TOUCHED
────────────────────
{the story md's ## Files Likely Touched}

EPIC CONTEXT
────────────
{epic goal/description summary}
```

## Step 6b+c: Pre-Checks (Parallel)

Launch these checks in parallel since both are read-only and independent:

### Architecture Pre-Check (Explore or schema-guard subagent)

From the story md's `## Files Likely Touched`, determine the appropriate subagent:

**If Files Likely Touched includes any `models/` paths** (the schema mirrors; `GUARD_LOCKED_PATHS_ERE` in `.claude/guard.conf` names the locked ones) → launch a **schema-guard** agent (Agent tool) to verify current schema consistency before making changes to model files: when `.claude/agents/schema-guard.md` exists at the repo root, launch the project's own agent (subagent_type=schema-guard), otherwise the plugin's (subagent_type=dev-brain:schema-guard), which reads files only; when the plugin's agent ran, the report says the live-database layer was not checked unless the agent states it was.

Prompt:
"Verify schema parity for tables related to these model files: {model_files_from_files_likely_touched}. Compare the schema source of truth, its ORM mirrors, and the live database. Report any existing mismatches that could affect this story's implementation."

**For all other architecture checks** (regardless of whether schema-guard was used) → use the Agent tool (subagent_type=Explore) to cross-reference the story plan against architecture docs.

1. From the story md's `## Files Likely Touched`, determine relevant architecture docs:
   - Files matching `routes/` or `api/` → read `plan_sync/API_CONTRACT.md`
   - Files matching `models/` → read `plan_sync/DATABASE.md`
   - Files matching a domain-logic module (for example `scorers/`, `metrics/`) → read that domain's doc in the project (for example a `scoring.md`)
   - Always read relevant sections of `plan_sync/ARCHITECTURE.md`
   - Files matching user flows, state transitions, or payment → read `plan_sync/FLOWCHART.md`

   Before launching the Explore subagent, check each selected doc: run `git ls-files --error-unmatch -- "<path>" >/dev/null 2>&1` once per doc, the path passed quoted (exit 0 = tracked). When that fails, run `[ -f "<path>" ]`, the path quoted: a doc that exists on disk but is not tracked yet (a new app before its first commit of the doc) is still passed to the subagent, and the display block shows the line `[NOTE]     <path> is not committed yet — used as it is on disk`. Only a doc absent from disk is missing: it is not passed to the subagent; it is shown in the display block (step 3) as its own line, `[WARNING]  plan_sync/<DOC>.md is missing — this story's <routes|models|flows|architecture> cannot be checked against it` (a domain doc shows its own path). The next line, `Create plan_sync/<DOC>.md before the first feature story, from ${CLAUDE_PLUGIN_ROOT}/skills/arch-docs/<DOC>_TEMPLATE.md.`, is printed only for the six docs that have a starter (ARCHITECTURE, FLOWCHART, DATABASE, API_CONTRACT, SECURITY, LOGGING_CONTRACT); any other doc (a domain doc) gets the warning without a starter line. When NONE of the selected docs exists on disk, do not launch the Explore subagent: the block shows the warnings and the line `Architecture pre-check skipped: no architecture doc exists yet`. A missing doc is a WARNING, never a CONFLICT, so the story continues (step 4).

2. Prompt the Explore subagent (with the docs that exist):
   "Verify this story's plan is consistent with the architecture docs provided. For each relevant constraint (endpoint auth, DB schema, domain weights, deployment order), report: CONFLICT (direct contradiction), WARNING (potential inconsistency), or ALIGNED. Report only against the docs you were given, and never infer the content of a doc you were not given. Be concise."

3. Display results:
   ```
   ARCHITECTURE PRE-CHECK
   ══════════════════════
   [ALIGNED]  POST /api/v1/checkout — auth matches API_CONTRACT.md
   [WARNING]  New field not documented in DATABASE.md — update needed
   [WARNING]  plan_sync/FLOWCHART.md is missing — this story's flows cannot be checked against it
              Create plan_sync/FLOWCHART.md before the first feature story, from ${CLAUDE_PLUGIN_ROOT}/skills/arch-docs/FLOWCHART_TEMPLATE.md.
   [NOTE]     plan_sync/DATABASE.md is not committed yet — used as it is on disk
   ```

4. If any CONFLICT found → ask user whether to proceed or stop.
   If only WARNING/ALIGNED → note warnings and continue.

### Bug Scan (inline grep)

Check for documented bugs that mention files this story will touch.

1. Read the story md's `## Files Likely Touched` list
2. For each file path, search for mentions in bug reports:
   - Grep `<plan dir>/bugs/*.md` of every plan for the filename (basename only)
3. If matches found → display:
   ```
   BUG SCAN
   ════════
   [MATCH] bug-007-{slug}.md — mentions {basename}
   ```
   "Review these bugs before implementing to avoid regressions."
4. If no matches → proceed silently (do not display anything).

## Step 7: Update Story Status

Set the story to `In Progress` in BOTH places, in the same commit (`${CLAUDE_PLUGIN_ROOT}/skills/plan-templates/STORY_TEMPLATE.md` sections A and C):

1. The story's markdown file: first word of the `Status:` line becomes `In Progress` (legacy `Active`
   and `To Do` are migrated, not reused).
2. The story's plan.json entry: `"status": "In Progress"` (every index entry carries its `file`).

Edit plan.json with a targeted script, never by rewriting it by hand:

```bash
python3 - <<'PY'
import json
p = "{plan_dir}/plan.json"; raw = open(p).read(); d = json.loads(raw)
for e in d["epics"]:
    for st in e["stories"]:
        if st["id"] == "story-{id}":
            st["status"] = "In Progress"
            st.setdefault("file", "stories/{story file name}")
open(p, "w").write(json.dumps(d, indent=2, ensure_ascii=True) + ("\n" if raw.endswith("\n") else ""))
PY
```

If the story has no markdown file yet, create it first from `${CLAUDE_PLUGIN_ROOT}/skills/plan-templates/STORY_TEMPLATE.md` at the path the entry's `file` names.

**Board refresh (story-58-6):** only from the main checkout on `staging` (`git -C <main checkout> branch --show-current` prints `staging`, and after `git -C <main checkout> fetch origin staging`, `git -C <main checkout> diff --quiet origin/staging -- plan_sync/board.config.json` exits 0, so the configuration carries no uncommitted or unpushed edit; batch-2026-11-21 B1), run `python3 ${CLAUDE_PLUGIN_ROOT}/scripts/plan_board.py` with the main checkout as the working directory (it writes the gitignored board files named by `outputHtml` and `outputMd`, by default `plan_sync/BOARD.html` and `BOARD.md`; without `gh` it folds Testing into Implementation). The generator itself is the plugin's pinned copy, so only the configuration can drift. Never run this refresh in, or publish a board generated by, a feature branch or a worktree (the PostToolUse hook's local regeneration there is never published): their `plan_sync/board.config.json` (the title deny-list and `artifactUrl`) is unreviewed until merged; when either check fails, skip the republish and say so. If the main checkout's `plan_sync/board.config.json` `artifactUrl` is non-empty, republish the HTML board to that URL with the Artifact tool (read it first, then publish with `url` = `artifactUrl`). The board stays private: never a share link, never `pin`, never a new URL; skip this when `artifactUrl` is empty or the Artifact tool is not available. The board is read-only and never edited by hand.

## Step 8: Summary

```
Ready to work on story-{id}. Branch '{branch-name}' created from staging.

When done, run `/dev-brain:save` to commit, push, create PR, and merge to staging.
Run `/dev-brain:audit` at any time to check for issues.
Run `/dev-brain:test` to run relevant tests.
```
