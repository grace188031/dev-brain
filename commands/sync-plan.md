---
description: Detect schema/plan inconsistencies across all layers and generate a fix plan
allowed-tools: Read, Glob, Grep, Bash(git:*), Agent
---

Project configuration: branch names here are the conventional ones (`staging` integration, `main` default); the project's are `GUARD_INTEGRATION_BRANCH` and `GUARD_DEFAULT_BRANCH` in `.claude/guard.conf`, the review label is `GUARD_REVIEW_LABEL`, the plans are the `plans` of `plan_sync/board.config.json`, and the components and their gate commands are `GUARD_STOP_<name>_*`.

# Sync Plan — Cross-Layer Consistency Audit

Detect inconsistencies across the 4 synchronization layers (schema source of truth → its ORM mirrors → Plan documents → Frontend types) and generate a prioritized fix plan. The schema source of truth and its mirrors are the ones the `schema` skill describes (for example a Prisma schema mirrored by SQLAlchemy models); their locations are the `generators` block of `plan_sync/board.config.json` (schema file, API app dir).

**Root cause this addresses:** When stories are implemented incrementally, updates often reach only 1-2 layers. Fields get added to the schema source but not its mirrors, or to backend request/response schemas but not frontend TypeScript types, or to code but not documentation. This causes runtime errors, 422 responses, missing data, and wasted debugging time.

---

## Step 1: Load All Source-of-Truth Files

Read the following files in parallel (all are needed for every check):

**Schema files:**
- The schema source of truth (the schema file of the `generators` block; for example `prisma/schema.prisma` in the frontend component) — Canonical database schema
- The mirror models in the API app dir (for example `app/models/*.py` in the backend component) — All ORM mirror models
- The mirror enum definitions (for example `app/models/enums.py`) — Backend enum definitions

**Plan documents:**
- `plan_sync/DATABASE.md` — Database field reference
- `plan_sync/API_CONTRACT.md` — API endpoint contract
- `plan_sync/ARCHITECTURE.md` — System architecture (the data-model and API sections; for example sections 5, 6, 10, 11)

**Frontend type files:**
- `<frontend plan dir>/API_TYPES.md` (the directory of the frontend plan.json listed in `plan_sync/board.config.json` `plans`) — TypeScript interface documentation
- Glob under the frontend component's directory (`GUARD_STOP_<name>_DIR`) for the actual TypeScript type files (for example `**/api.types.ts`, `types/enums.ts` or `lib/api.types.ts`)

**Backend API files:**
- The API component's request/response schemas (for example `app/schemas/*.py`, Pydantic)
- The API component's route handlers (for example `app/routes/*.py`; for endpoint verification)

---

## Step 2: Schema Parity Check (Schema Source ↔ Mirrors ↔ Live DB)

Launch a **schema-guard** agent (Agent tool) for this check: when `.claude/agents/schema-guard.md` exists at the repo root, launch the project's own agent (subagent_type=schema-guard), otherwise the plugin's (subagent_type=dev-brain:schema-guard), which reads files only; when the plugin's agent ran, the report says the live-database layer was not checked unless the agent states it was. The schema-guard agent compares the schema source of truth, its ORM mirrors, AND the live database (3-layer check) — strictly better than a generic Explore subagent for schema validation.

**Prompt:**
"Run a full 3-layer schema parity check:
1. Read the schema source of truth (the schema file of `plan_sync/board.config.json` `generators`)
2. Read ALL mirror model files in the API app dir (for example `app/models/`)
3. Query the live database for actual table schemas

For EVERY model in the schema source, verify across all three layers:
- Model/table exists in the mirrors and live DB
- Field parity: names, types, nullability, defaults, foreign keys
- Enum parity: values match across the schema source, the mirror enums, and DB enum types
- Naming convention parity (for example: a Prisma schema uses camelCase columns while SQLAlchemy mirrors use snake_case attributes with camelCase column name aliases)

Report each finding as:
- `CRITICAL`: Missing model, missing field, type mismatch, wrong nullable — will cause runtime errors
- `WARNING`: Missing default, missing index, enum order difference — may cause subtle bugs
- `INFO`: Cosmetic differences

Output the structured table format per your standard output."

---

## Step 3: Enum Consistency Check (3-Way)

Launch an **Explore subagent** for this check (can run in parallel with Step 2).

**Prompt:**
"Perform a 3-way enum consistency check across:
1. The schema source of truth (canonical; the schema file of `plan_sync/board.config.json` `generators`)
2. The mirror enums (for example `app/models/enums.py` in the API app dir)
3. Frontend TypeScript: search for enum/type definitions in the frontend component's directory (for example `lib/api.types.ts`, `types/enums.ts`, or similar files)
4. API Contract documentation: the enum section of `plan_sync/API_CONTRACT.md`

For each enum (every status, type, category and job-state enum the schema source defines, and any others found):
- List all values defined in each source
- Flag any value present in one source but missing in another
- Flag any value with different casing or spelling

Report as:
- `CRITICAL`: Enum value exists in the schema source but missing from the mirrors (will cause DB write failures)
- `CRITICAL`: Enum value exists in backend but missing from frontend types (will cause type errors or silent data loss)
- `WARNING`: Enum value missing from API_CONTRACT.md (documentation gap)
- `INFO`: Enum defined in fewer than all 4 sources but not causing runtime issues (e.g., backend-only enums)"

---

## Step 4: API Contract ↔ Implementation Check

Launch an **Explore subagent** for this check (can run in parallel with Steps 2-3).

**Prompt:**
"Compare the API endpoint contract in `plan_sync/API_CONTRACT.md` against the actual route implementations in the API component (for example `app/routes/`).

For each endpoint documented in the endpoint section of API_CONTRACT.md:

1. **Route exists**: The HTTP method + path exists in the corresponding route file
2. **Auth matches**: The documented auth requirement (JWT, API key, None, Optional JWT) matches the actual dependency injection of the API framework (for example FastAPI's `Depends(require_jwt)`, `Depends(require_api_key)`, `Depends(optional_jwt)`, or no auth dependency)
3. **Request schema**: If the contract documents required request fields, verify the request schema (for example in `app/schemas/`) includes them with matching types and optionality
4. **Response schema**: If the contract documents response fields (especially the response-schema section), verify the route handler returns data matching that shape

Also check the reverse direction:
- Any routes in the API component NOT documented in API_CONTRACT.md

Report as:
- `CRITICAL`: Route missing, auth mismatch, required field missing from schema
- `WARNING`: Response shape differences, undocumented routes
- `INFO`: Minor differences (extra optional fields, different field ordering)"

---

## Step 5: Frontend Types ↔ API Contract Check

Launch an **Explore subagent** for this check (can run in parallel with Steps 2-4).

**Prompt:**
"Compare the frontend TypeScript type definitions against the API contract.

Sources:
- `<frontend plan dir>/API_TYPES.md` — Documented TypeScript interfaces
- The frontend component's runtime type file (for example `lib/api.types.ts`, or the equivalent actual .ts file) — Runtime type definitions
- `plan_sync/API_CONTRACT.md` (the endpoint, error and response-schema sections) — API response schemas

For each API response type documented in API_CONTRACT.md:

1. **Type exists**: A corresponding TypeScript interface exists
2. **Field parity**: All fields in the API contract response have matching TypeScript properties with correct types
3. **Optionality match**: Required vs optional fields match between contract and TypeScript (look for `?` suffix)
4. **Nested types**: Nested objects (e.g., nested feedback objects, arrays of sub-records) have proper sub-types

Also check:
- Fields in TypeScript types that DON'T exist in the API contract (phantom fields — see the IELTS bug-026 pattern)
- API contract response fields missing from TypeScript types (will cause data not being rendered)

Report as:
- `CRITICAL`: TypeScript type missing required API response fields (data won't be displayed)
- `CRITICAL`: TypeScript type has phantom fields not in backend (will always be undefined)
- `WARNING`: TypeScript type optionality doesn't match contract
- `INFO`: TypeScript has extra helper types not in contract (acceptable)"

---

## Step 6: DATABASE.md ↔ Schema Freshness Check

Launch an **Explore subagent** for this check (can run in parallel with Steps 2-5).

**Prompt:**
"Compare `plan_sync/DATABASE.md` documentation against the actual schema source of truth (the schema file of `plan_sync/board.config.json` `generators`).

Check:
1. **All models documented**: Every model in the schema source has a section in DATABASE.md
2. **Field completeness**: For each documented model, all schema fields are listed in DATABASE.md's field reference tables
3. **New fields not documented**: Schema fields added after DATABASE.md was last updated (check DATABASE.md version/date header vs recent git changes to the schema file if possible)
4. **Removed fields still documented**: DATABASE.md documents fields that no longer exist in the schema source
5. **Type accuracy**: DATABASE.md field types match the schema source's types
6. **Mapping section accuracy**: If DATABASE.md has a model→API response mapping section, it matches the actual model fields

Also check DATABASE.md cross-references:
- References to API_CONTRACT.md sections — do those sections still exist?
- References to frontend epic stories — are the story IDs valid?

Report as:
- `WARNING`: Model or field missing from documentation (won't cause runtime errors but causes implementation confusion)
- `WARNING`: Stale documentation (documents fields that no longer exist)
- `INFO`: Cross-reference targets that may have moved"

---

## Step 7: Story Field Reference Spot-Check

This is a lighter check — only run if the other checks complete quickly.

Search story files for references to database fields, API endpoints, or type names that may be stale:

```
Grep <plan dir>/stories/ of every plan listed in plan_sync/board.config.json `plans` for:
- References to removed or renamed fields
- References to endpoints with changed paths
- References to enum values that changed
```

Focus on stories with status `Draft`, `Planned`, or `In Progress` (not `Done`) since those will be implemented next.

Report as `INFO` — these are advisory for upcoming work.

---

## Step 8: Compile Report

Aggregate all findings from Steps 2-7. Present in this format:

```
SYNC-PLAN CONSISTENCY REPORT
═════════════════════════════
Date: {today}
Schema source version: {last modified date or migration name}
DATABASE.md version: {version from header}
API_CONTRACT.md version: {version from header}

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

CHECK 1: Schema Parity (Schema Source ↔ Mirrors)
─────────────────────────────────────────────────
  Models checked: {count}
  Fields checked: {count}
  {PASS | FAIL}

  {list of CRITICAL/WARNING/INFO findings}

CHECK 2: Enum Consistency (3-Way)
─────────────────────────────────
  Enums checked: {count}
  {PASS | FAIL}

  {list of findings}

CHECK 3: API Contract ↔ Implementation
───────────────────────────────────────
  Endpoints checked: {count}
  {PASS | FAIL}

  {list of findings}

CHECK 4: Frontend Types ↔ API Contract
───────────────────────────────────────
  Types checked: {count}
  {PASS | FAIL}

  {list of findings}

CHECK 5: DATABASE.md Freshness
──────────────────────────────
  Models documented: {count}/{total}
  {PASS | FAIL}

  {list of findings}

CHECK 6: Story Field References
───────────────────────────────
  Stories scanned: {count}
  {findings or "No stale references found"}

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

SUMMARY
───────
  CRITICAL: {count} (must fix — will cause runtime errors)
  WARNING:  {count} (should fix — causes confusion or subtle bugs)
  INFO:     {count} (advisory)

  Overall: {PASS | FAIL}
```

---

## Step 9: Generate Fix Plan

If any CRITICAL or WARNING issues were found, generate a prioritized fix plan:

```
FIX PLAN
════════

Priority 1: CRITICAL Issues (Runtime Error Risk)
─────────────────────────────────────────────────

  1. {Issue title}
     Layer: {Schema source → Mirrors | API Contract → Frontend Types | etc.}
     Files to update:
       - {file1}: {what to change}
       - {file2}: {what to change}
     Suggested fix: {brief description}

  2. ...

Priority 2: WARNING Issues (Documentation & Consistency)
─────────────────────────────────────────────────────────

  1. {Issue title}
     Files to update:
       - {file1}: {what to change}
     Suggested fix: {brief description}

  2. ...

RECOMMENDED WORKFLOW
────────────────────
  1. Fix all CRITICAL issues first (schema mismatches, missing fields)
  2. Update documentation (DATABASE.md, API_CONTRACT.md, API_TYPES.md)
  3. Update frontend types to match backend
  4. Run `/dev-brain:audit` to verify no broken references
  5. Run `/dev-brain:save` to commit fixes

  Estimated effort: {rough count of files to touch}
```

---

## Step 10: Save Report (Optional)

If the user wants to persist the report, save it to:
`plan_sync/SYNC_REPORT_{date}.md`

Ask the user:
```
Report complete. Save to plan_sync/SYNC_REPORT_{date}.md? (y/n)
```

If yes, write the report file. If no, the report is displayed only.
