---
description: Initialize and run autonomous development loop for stories
argument-hint: <component> <story-id> — e.g., "frontend story-1-6"
allowed-tools: Read, Glob, Grep, Bash(*), Agent
tier: 3
automation: none
---

Project configuration: branch names here are the conventional ones (`staging` integration, `main` default); the project's are `GUARD_INTEGRATION_BRANCH` and `GUARD_DEFAULT_BRANCH` in `.claude/guard.conf`, the review label is `GUARD_REVIEW_LABEL`, the plans are the `plans` of `plan_sync/board.config.json`, and the components and their gate commands are `GUARD_STOP_<name>_*`.

# /autoloop $ARGUMENTS

Initializes an autonomous development loop. Reads FULL story content including
acceptance criteria, non-goals, dependencies, and scope limitations.

**Component-scoped**: Plans can share story IDs (the source project had 43+ overlapping ones
between its two components). You MUST specify which component to prevent cross-contamination.
A component is one of the `component` values of `plan_sync/board.config.json` `plans`, with the
matching `GUARD_STOP_<name>_*` keys in `.claude/guard.conf`.

## How It Works

1. **Init**: Detects component, reads story file(s), reads component docs, extracts all context
2. **Scope Lock**: Writes `.claude/.autoloop-scope` file → PreToolUse hook enforces scope
3. **Run**: Claude works autonomously on the task within the locked scope
4. **Verify**: Stop hook catches fatal lint errors → /dev-brain:verify checks acceptance criteria
5. **Loop**: If verification fails, Claude continues. If passes, exits.

## Usage

### Single Story (Most Common)
```bash
/dev-brain:autoloop frontend story-1-6      # for example, the web component
/dev-brain:autoloop backend story-1-6       # for example, the API component
```
- **First argument**: the component name (required when story ID exists in more than one plan)
- Reads story file from the specified component's plan directory
- Locks all edits to that component's scope (`GUARD_STOP_<name>_SCOPE_ERE`)
- Includes all acceptance criteria in prompt
- Includes non-goals as constraints
- Sets iteration limit based on story points

### Without Component Prefix (only if unambiguous)
```bash
/dev-brain:autoloop story-15-1              # Only exists in one plan → auto-detects
```
- If story exists in **only one** plan → auto-detects component (safe)
- If story exists in **more than one** plan → **STOP** and ask:
  ```
  AMBIGUOUS STORY ID
  ═══════════════════
  story-1-6 exists in SEVERAL plans:
    - {plan dir A}/stories/story-1-6-global-error-handler.md
    - {plan dir B}/stories/story-1-6-configure-auth.md

  Please specify: /dev-brain:autoloop {component A} story-1-6
                   /dev-brain:autoloop {component B} story-1-6
  ```

### Sequential Stories (For Related Work)
```bash
/dev-brain:autoloop frontend story-1-6 story-1-7
```
- All stories must be from the **same component**
- Reads ALL story files in order
- Combined iteration limit
- Single completion promise for all

### Custom Task (No Story File)
```bash
/dev-brain:autoloop frontend "Add toast provider using the design tokens"
/dev-brain:autoloop backend "Add health check endpoint"
```
- Component prefix is **required** for custom tasks
- Uses provided description as task
- Default iteration limit (50)
- Must still pass quality checks

## Init Step: Setup

After detecting the component:

### 1. Write scope file (enables PreToolUse enforcement)
```bash
echo "{component}" > .claude/.autoloop-scope
```

### 2. Read component docs for context

**Component docs (per component, as the project provides them):**
- root `CLAUDE.md` (always loaded) — non-negotiables and security rules (one policy lineage since story-53-2d)
- the component's own docs, for example a `docs/tech_stack.md` (stack configuration), a design-token guide (if UI work), an `API_TYPES.md` in the plan dir (typed interfaces for API calls), a component `README.md` (API docs, endpoints) or a domain doc (known gaps of the domain logic)

**All components (always):**
- Root `CLAUDE.md` — monorepo overview, shared rules
- The plugin's path-scoped skills (`${CLAUDE_PLUGIN_ROOT}/skills/*/SKILL.md`, each with a `paths:` frontmatter) and the project's `.claude/rules/*.md` whose `paths:` match the files the story touches (component architecture, build commands, schema protocol: moved out of CLAUDE.md by story-58-15c)

### 3. Architecture Pre-Check + Bug Scan

**Skip if `/dev-brain:start` was already run for this story** (check: does the current branch name contain the story ID being started? If yes, display "Pre-checks already completed during /dev-brain:start" and skip).

Otherwise, run the same pre-checks as `/dev-brain:start` Step 6b+c:
- **Schema Pre-Check** (if the story md's `## Files Likely Touched` includes `models/` paths): Launch **schema-guard** agent to verify current schema parity before making model changes: when `.claude/agents/schema-guard.md` exists at the repo root, launch the project's own agent (subagent_type=schema-guard), otherwise the plugin's (subagent_type=dev-brain:schema-guard), which reads files only; when the plugin's agent ran, the report says the live-database layer was not checked unless the agent states it was
- **Architecture Pre-Check**: Use Explore subagent to verify story plan against architecture docs (API_CONTRACT.md, DATABASE.md, ARCHITECTURE.md, FLOWCHART.md, the project's domain doc as relevant)
- **Bug Scan**: Grep bug reports for filenames in the story md's `## Files Likely Touched`

Display results in the AUTOLOOP SCOPE output.

## What Claude Sees

For story-based tasks, Claude's prompt includes:

1. **Component scope** - Which component is locked
2. **Full story objective** - What to build
3. **All acceptance criteria** - Definition of done
4. **All non-goals** - What NOT to do (scope limits)
5. **Dependencies** - What must exist first
6. **Story points** - Complexity hint → iteration limit
7. **Component docs** - Relevant CLAUDE.md, tech stack, design system

## Component Detection & Scope Boundaries

The autoloop detects which component a story belongs to based on which plan directory contains it.
**Once detected, the scope is LOCKED for the entire session.**

| Story location | Component | Quality command |
|----------------|-----------|-----------------|
| `<plan dir>/stories/` of a configured plan | that plan's `component` | `cd <GUARD_STOP_<name>_DIR> && <GUARD_STOP_<name>_GATES>` (for example `cd frontend/app && pnpm quality`, or `cd backend/apps/python-api && ruff check app/ && ruff format --check app/ && pytest -q`) |
| Custom task (no story) | auto-detect from changed files | Run every component's gates if unclear |

### Scope Enforcement Rules (CRITICAL)

**When component = `<name>`:**
- ONLY create/edit files matching the component's scope, `GUARD_STOP_<name>_SCOPE_ERE` (by default `(^|/)<name>(/|$)`; the plan dir of that component is inside it)
- NEVER create/edit files in another component's scope
- NEVER modify another component's code, tests, or configs
- Reading another component's files is OK (to understand API contracts, types, BFF routes, etc.)
- Quality gate: the component's `GUARD_STOP_<name>_GATES`, run in `GUARD_STOP_<name>_DIR`

**Shared/root files (allowed for every component; `GUARD_SCOPE_ALWAYS_ERE`):**
- `.claude/` — project settings, guard configuration (itself approval-guarded), runtime markers
- `plan_sync/` — shared architecture docs (read-only unless explicitly requested)
- Root configs (`.gitignore`, `CLAUDE.md`, etc.)

**If a story requires changes in MORE THAN ONE component:**
→ **STOP** and inform the user. Suggest splitting into two stories or two `/dev-brain:autoloop` runs, one per component. Do NOT implement cross-component changes in a single autoloop session.

### Pre-flight Check

Before starting any implementation, display:
```
AUTOLOOP SCOPE
══════════════
Component: {component}
Story: {story-id} — {title}
Allowed edits: {GUARD_STOP_<name>_SCOPE_ERE}
Blocked edits: {the other components' scopes}
Quality gate: {command}
Docs loaded: {list of docs read}
Hooks active: PreToolUse (guards + scope), PostToolUse (auto-format), Stop (fatal errors, tests, typecheck)
```

## Completion Rules

Claude can only exit when ALL of the following are met:

1. Component quality gate passes (see table above)
2. [UI stories of a web component only] Run `/dev-brain:screenshot` for affected pages — fix any visual issues
3. Run `/dev-brain:verify` — ALL acceptance criteria must be VERIFIED
4. No files were created/modified outside the allowed component scope
5. Completion promise is output: `<promise>TASK_COMPLETE</promise>`

### Step 2 — Visual Screenshot Check (UI stories of a web component only)

**Skip this step entirely if:**
- The component has no browser UI (for example an API component)
- No UI source files (for example `.tsx`) were created or modified during implementation

**If UI files were changed**, determine which pages to screenshot from the project's page-to-route mapping; for example, a project whose public pages are `/`, `/pricing` and `/help`:

| Changed files matching | Screenshot paths |
|------------------------|-----------------|
| `components/landing/*` | `/` |
| `components/pricing/*` | `/pricing` |
| `components/help/*` | `/help` |
| `components/layout/*` (Navbar, Footer) | `/ /pricing /help` |
| `app/page.tsx` | `/` |
| `app/pricing/page.tsx` | `/pricing` |
| `app/help/page.tsx` | `/help` |
| `globals.css` or `tailwind.config.*` | `/ /pricing /help` |

Auth-protected pages are skipped — they require session state.

Run: `/dev-brain:screenshot {affected_paths}`
(In a worktree, pass `--port {port}` if the dev server runs on a non-default port.)

If visual issues found → fix the CSS/layout, re-screenshot, and verify before proceeding to step 3.

## Cleanup

On completion or abort, remove the scope file:
```bash
python -c "import os; os.path.exists('.claude/.autoloop-scope') and os.remove('.claude/.autoloop-scope')"
```

## Iteration Limits by Story Points

| Story Points | Iterations | Use Case |
|--------------|------------|----------|
| S (1-2) | 25 | Bug fix, small tweak |
| M (3-5) | 50 | Single feature |
| L (8) | 100 | Complex feature |
| XL (13+) | 150 | Multi-component feature |
| Multiple stories | Sum of individual | Sequential work |

## Active Hooks During Autoloop

The plugin's hooks, wired in `${CLAUDE_PLUGIN_ROOT}/hooks/hooks.json` and configured by the project's `.claude/guard.conf` (each script's header comment is the full list):

| Hook | Type | What it does |
|------|------|-------------|
| `${CLAUDE_PLUGIN_ROOT}/hooks/on-pre-bash.sh` | PreToolUse (Bash, Monitor) | Denies `.env` reads, pushes to or from the protected branches (`GUARD_PROTECTED_BRANCHES`: `main`/`staging`), `gh pr merge` without a fresh GREEN marker or with `--admin`, `gh api` merges, `security-reviewed` (`GUARD_REVIEW_LABEL`) label writes, `git stash` in a worktree, `--theirs` on index files (`GUARD_THEIRS_FILES_ERE`) and marker writes; test deletion, coverage-floor writes, an oversized `gh pr create` and Bash writes to locked files (`GUARD_LOCKED_PATHS_ERE`) need the user's `.claude/.approval-<story>` (story-58-1) |
| `${CLAUDE_PLUGIN_ROOT}/hooks/on-pre-edit.sh` | PreToolUse (Edit, Write, MultiEdit, NotebookEdit) | Denies marker writes, locked-file and guard-file edits and a lowered coverage floor without that approval; then the component scope from `.claude/.autoloop-scope` (`GUARD_STOP_<name>_SCOPE_ERE`, `GUARD_SCOPE_ALWAYS_ERE`) |
| `${CLAUDE_PLUGIN_ROOT}/hooks/on-edit.sh` | PostToolUse | Runs the component's formatter (`GUARD_STOP_<name>_FORMAT`, for example `ruff format` on Python files) after every edit (best-effort, never blocks) |
| `${CLAUDE_PLUGIN_ROOT}/hooks/on-stop.sh` | Stop, SubagentStop | Blocks ending a turn with fatal lint errors (`GUARD_STOP_<name>_LINT`) or with the touched component's gates (`GUARD_STOP_<name>_GATES`: tests, typecheck) failing (story-58-1) |
| `${CLAUDE_PLUGIN_ROOT}/hooks/on-session-start.sh` | SessionStart | Prints branch and recent commits into the context |
| `${CLAUDE_PLUGIN_ROOT}/hooks/on-pre-compact.sh` | PreCompact | Prints git state so it survives compaction |
| `${CLAUDE_PLUGIN_ROOT}/hooks/on-notify.sh` | Notification | Alerts the user on a permission or idle prompt: a fixed macOS banner (osascript), the Windows beep, nothing elsewhere (story-58-15; self-test `test-notify.sh`) |

## Safety Features

1. **Component scope lock** - A component's stories CANNOT touch another component's code
2. **Story ID collision detection** - Ambiguous IDs require explicit component prefix
3. **Iteration limits** - Prevents infinite loops
4. **Stuck detection** - Aborts after 5 consecutive failures
5. **Quality gate** - Must pass component-specific tests to complete
6. **Acceptance criteria verification** - `/dev-brain:verify` must pass before completion
7. **Auto-format** - The component's formatter runs on every edit (prevents downstream failures)
8. **Fatal error detection** - Fatal lint errors (for example undefined names and syntax errors in Python, eslint errors in TypeScript) caught immediately

## Guardrails Still Apply

The autoloop does NOT bypass security guardrails:
- **Component scope boundary** — edits blocked outside detected component (enforced by hook)
- **Collision detection** — overlapping story IDs must be disambiguated
- PreToolUse hooks still block dangerous operations
- Locked core files still require approval
- The repository's own git hooks still run on commits
- Story non-goals displayed prominently

## Example Session

For example, a project with `frontend` and `backend` components:

```bash
# Web developer working on error handler
/dev-brain:autoloop frontend story-1-6

# Claude outputs:
# AUTOLOOP SCOPE
# ══════════════
# Component: frontend
# Story: story-1-6 — Global API Error Handler & Toast Provider
# Allowed edits: frontend/**
# Blocked edits: backend/**
# Quality gate: cd frontend/app && pnpm quality
# Docs loaded: CLAUDE.md, tech_stack.md, style_design.md
# Hooks active: PreToolUse (guards + scope), PostToolUse (auto-format), Stop (fatal errors, tests, typecheck)
#
# Then works autonomously:
# - Implements acceptance criteria
# - Respects non-goals
# - ONLY edits files under frontend/
# - Edits auto-formatted (PostToolUse)
# - Fatal errors caught immediately (Stop hook)
# - Runs the quality gate
# - Runs /dev-brain:verify to check all criteria
# - When all criteria met → outputs promise

# API developer working on the same story number
/dev-brain:autoloop backend story-1-6

# Claude locks to backend scope — no frontend files touched
```

## Troubleshooting

### "Quality check failed"
- Review the error output
- Fix failing tests or build issues
- Claude will automatically retry

### "Maximum iterations reached"
- Consider breaking task into smaller stories
- Review what's blocking completion

### "Story file not found"
- Verify story exists in the `<plan dir>/stories/` of one of the plans in `plan_sync/board.config.json`
- Check story ID format (e.g., `story-1-6`, `story-14-2`)

### "Scope violation blocked"
- The PreToolUse hook blocked an edit outside the locked component
- Check `.claude/.autoloop-scope` for the active scope
- If cross-component work is needed, split into separate autoloop sessions
