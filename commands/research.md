---
description: Research architecture and data flows — investigate how features work across backend and frontend
argument-hint: <question, e.g. "how are items stored" or "auth flow" or "the processing pipeline">
allowed-tools: Read, Glob, Grep, Bash(git log:*), Bash(git branch:*), Agent
---

Project configuration: branch names here are the conventional ones (`staging` integration, `main` default); the project's are `GUARD_INTEGRATION_BRANCH` and `GUARD_DEFAULT_BRANCH` in `.claude/guard.conf`, the review label is `GUARD_REVIEW_LABEL`, the plans are the `plans` of `plan_sync/board.config.json`, and the components and their gate commands are `GUARD_STOP_<name>_*`.

# Research: $ARGUMENTS

Investigate the architecture, data flow, or feature implementation described. This is a **read-only** investigation — no code changes, no bug stories, no branches.

---

## Step 1: Parse the Question

Classify `$ARGUMENTS` into one or more categories:
- **data flow**: How data moves from source to consumer (DB → backend → API → BFF → UI)
- **architecture**: How components are structured, what patterns are used
- **feature trace**: How a specific feature works end-to-end
- **integration**: How two systems connect (e.g., backend ↔ frontend, the payment provider, object storage, the error tracker or the hosting console — for example Stripe, S3, Sentry)
- **schema**: Database tables, types, models and their relationships

Display:
```
RESEARCH STARTED
════════════════
Question: {$ARGUMENTS}
Category: {category}
Scope: {backend | frontend | both | infra}

Investigating...
```

---

## Step 2: Investigate (Subagents)

Launch up to 2 Explore subagents (Agent tool, subagent_type=Explore) in parallel, one per component (the `component` values of `plan_sync/board.config.json` `plans`; a backend and a frontend, for example):

**Agent 1 — Backend investigation:**
Prompt: "Research '{$ARGUMENTS}' in the backend component (its directory is `GUARD_STOP_<name>_DIR`).
- Search backend routes, services, models and schemas (for example `app/routes/`, `app/services/`, `app/models/`, `app/schemas/`) for related code
- Trace data flow from DB → service → route → API response
- Note file paths and line numbers for each relevant finding
- Check `<plan dir>/bugs/` and `<plan dir>/stories/` of the backend plan for related work"

**Agent 2 — Frontend investigation:**
Prompt: "Research '{$ARGUMENTS}' in the frontend component (its directory is `GUARD_STOP_<name>_DIR`).
- Search frontend BFF routes, the API client, hooks and components (for example `app/api/`, `lib/api.ts`, `hooks/`, `components/`) for related code
- Trace data flow from API → BFF → hook → component
- Note file paths and line numbers for each relevant finding
- Check `<plan dir>/bugs/` and `<plan dir>/stories/` of the frontend plan for related work"

If the research is clearly single-component, use only 1 agent.

---

## Step 3: Cross-reference with Docs

Read relevant architecture docs to supplement agent findings:

1. **plan_sync/ARCHITECTURE.md** — System architecture overview
2. **plan_sync/API_CONTRACT.md** — API endpoints, auth matrix, schemas
3. **plan_sync/DATABASE.md** — Database schema and field mappings
4. **plan_sync/FLOWCHART.md** — Flow diagrams

---

## Step 4: Trace the Full Chain

Connect the dots from Steps 2-3. Trace the complete data flow:

```
Database (schema source of truth / ORM mirror model)
  ↓
Backend service (business logic)
  ↓
Backend route (API endpoint)
  ↓
API response (response schema → JSON)
  ↓
Frontend BFF route (proxy + optional transform)
  ↓
Frontend hook / fetch call
  ↓
Frontend component (renders to user)
```

Note any transformations, shape mismatches, or gaps at each boundary.

---

## Step 5: Present Findings

Display the complete research report:

```
RESEARCH FINDINGS
═════════════════
Topic: {topic}
Category: {data flow | architecture | feature trace | integration | schema}
```

### Diagram

**ALWAYS include a Mermaid diagram.** Choose the most appropriate type:

- **flowchart TD** — for data flows and request chains (most common)
- **sequenceDiagram** — for request/response flows between systems
- **erDiagram** — for database schema and table relationships
- **classDiagram** — for type/interface relationships
- **graph LR** — for simple architecture overviews

Diagram rules:
- Label nodes with **file paths or component names** for traceability
- Keep focused — max ~15 nodes per diagram
- Split into multiple diagrams if the topic is complex
- Include the direction of data flow with arrows

Example (a project with a Prisma schema, a Python API and a Next.js frontend, for example):
```mermaid
flowchart TD
    A[Schema source<br/>prisma/schema.prisma] --> B[ORM mirror<br/>app/models/item.py]
    B --> C[API Route<br/>app/routes/items.py]
    C --> D[GET /api/v1/items/packages]
    D --> E[BFF Route<br/>app/api/items/packages/route.ts]
    E --> F[ItemSelectionPage<br/>app/items/page.tsx]
```

### Data Flow

```
DATA FLOW
─────────
  1. Database: {table/model} → {file:line}
  2. Backend: {route/service} → {file:line}
  3. API Contract: {endpoint, method, request/response shape}
  4. Frontend BFF: {route} → {file:line}
  5. Frontend UI: {component/hook} → {file:line}
```

### Key Files

```
KEY FILES
─────────
  - {file_path} — {what it does / its role}
  - {file_path} — {what it does / its role}
```

### Schema / Types

Show the data shape at each boundary:

```
SCHEMA / TYPES
──────────────
  Database:  {schema model or ORM mirror columns}
  Backend:   {response schema shape}
  API:       {JSON response shape}
  Frontend:  {TypeScript type shape}
  Match:     {yes | no — describe mismatches and where transformation happens}
```

### Findings

```
FINDINGS
────────
{Clear summary of how it works}
{Any gaps, inconsistencies, or potential issues found}
{Recommendations if applicable}
```

### Related Stories / Bugs

```
RELATED STORIES / BUGS
───────────────────────
  - {story/bug ID}: {title} — {relevance}
```

---

## Rules

1. **Read-only** — NEVER create, edit, or delete files
2. **No branches** — NEVER create git branches
3. **No bug stories** — This is research, not troubleshooting
4. **Always include a Mermaid diagram** — Visual representation is required
5. **Show file paths** — Every claim must reference a specific file:line
6. **Cover both components** — Check backend AND frontend unless the question is clearly single-component
7. **Note gaps** — If something is missing (no DB table, no test coverage, shape mismatch), call it out
