---
name: schema
description: The schema change protocol when one tool owns the database schema and another runtime mirrors it (for example Prisma owns, SQLAlchemy mirrors): order of changes, parity, no second migration tool, regenerating the generated DATABASE.md blocks.
paths:
  - "**/prisma/**"
  - "**/models/**"
  - "**/schemas/**"
  - "**/migrations/**"
  - "plan_sync/DATABASE.md"
---
When editing the database schema, its runtime mirrors, the request/response schemas or
`plan_sync/DATABASE.md`:

### Ownership

One tool owns every table schema (the schema source of truth, `generators.schema` in
`plan_sync/board.config.json`; Prisma in the IELTS repo) and the API reads and writes the tables
at runtime through mirror models (`generators.modelsDir`). The mirrors are locked core files when
the project lists them in `GUARD_LOCKED_PATHS_ERE`. Enum values are defined by the owner and
mirrored by name.

### Schema Change Protocol

When modifying database tables, always in this order (also when only planning one in a bug or
story doc):
1. **Owner first**: update the schema source of truth.
2. **Generate the migration** with the owner's tool (for example
   `npx prisma migrate dev --name <description>`). Ask before running any migration command
   ("Requires migration. Run <command>?").
3. **Mirror**: update the corresponding mirror model (locked: approval file).
4. **Verify parity**: column names, types, nullability, defaults and constraints match between
   owner and mirror; the `schema-guard` agent does the three-way compare (owner, mirror, live
   database when a read-only database MCP server is configured). The live layer needs the project's
   own `.claude/agents/schema-guard.md`; the plugin's `dev-brain:schema-guard` reads files only.
5. **Never** a second migration tool (no Alembic next to Prisma): the owner owns all migrations.
6. **Regenerate the docs**: `python3 ${CLAUDE_PLUGIN_ROOT}/scripts/docs/prisma_to_mermaid.py`
   and commit `plan_sync/DATABASE.md` (its ER diagram and enum tables are generated between
   `<!-- generated:... -->` markers; never edit inside them). CI runs it with `--check`.
