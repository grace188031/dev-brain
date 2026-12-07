<!-- Starter for plan_sync/DATABASE.md (dev-brain arch-docs skill). Copy from the line after the
     ruler and replace every {placeholder}. The two generated blocks belong to
     ${CLAUDE_PLUGIN_ROOT}/scripts/docs/prisma_to_mermaid.py: leave the markers exactly as they
     are, one of each. /dev-brain:sync-plan checks §6 against the schema and the header's
     Version and Last Updated against the schema's git history. -->

---

# Database Design

**Version:** 0.1
**Last Updated:** {YYYY-MM-DD} ({story id}: {what changed})
**Source of Truth for:** The schema, data ownership and the schema-change workflow.
**Generated sections:** §1 ER diagram and §5 enum tables, by the dev-brain generator
`prisma_to_mermaid.py` from `{schema file}`. Everything else is hand-written.

## 1. Entity Relationship Diagram

Written by the generator, never by hand.

<!-- generated:er:start -->
<!-- generated:er:end -->

## 2. Data Ownership Matrix

{Per table: the owner column taken from the verified session, who writes it, who reads it, and its isolation test.}

| Table | Owner column | Written by | Read by | Isolation test |
|---|---|---|---|---|
| `{table}` | `{owner_id}` | `{file}` | `{file}` | `{test file}` |

## 3. Naming conventions

{Table and column case, primary key type, timestamp columns and their timezone, enum spelling.}

## 4. Schema change workflow

{The steps of the `schema` skill as this project runs them: owner first, one migration tool, mirror, parity, regenerate this file.}

## 5. Enum Reference

Written by the generator, never by hand.

<!-- generated:enums:start -->
<!-- generated:enums:end -->

## 6. Field reference

{One table per model: every field, its type, nullability and meaning; the API field it maps to, if any (`plan_sync/API_CONTRACT.md` §4).}

### {Model}

| Field | Type | Null | Meaning | API field |
|---|---|---|---|---|
| `{field}` | `{type}` | {yes / no} | {meaning} | `{response field}` |
