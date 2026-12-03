---
name: backend
description: Rules for editing a Python API service: locked schema mirrors, enum columns, N+1 and transactions, timezone-naive timestamps, route contracts and auth pins, admin auth dependencies, the schema route, typed statement builders, venv drift, when to run the schema-guard and security-reviewer agents.
paths:
  - "**/*.py"
---
When editing backend Python files (the project's locked core files are `GUARD_LOCKED_PATHS_ERE`
in `.claude/guard.conf`; the component's directory and gates are `GUARD_STOP_<name>_*`):
- The schema mirror models (for example `app/models/*.py`) are LOCKED when the project lists them:
  changing one needs the user's approval file. Always check whether a model change needs the
  schema source of truth updated first (the `schema` skill: the schema owner migrates, the mirror
  follows, never two migration tools).
- Enum columns mirror the database enum by name and never create the type from the mirror (for
  example SQLAlchemy `SAEnum(PythonEnum, name="PGEnumName", create_type=False)`).
- Queries and writes: no N+1 queries (eager-load or batch the related rows), paginate list
  endpoints, and make a multi-row change one transaction or one atomic update (optimistic locking
  where two writers can race).
- Lazy imports inside functions are patched at the SOURCE module in tests.
- A `TIMESTAMP WITHOUT TIME ZONE` column takes naive UTC (`datetime.utcnow()`): asyncpg rejects a
  tz-aware value.
- When adding routes, regenerate the API contract table
  (`python3 ${CLAUDE_PLUGIN_ROOT}/scripts/docs/openapi_to_table.py`, with the interpreter that
  can import the app, `generators.pythonBin` in `plan_sync/board.config.json`), add the route's
  hand-written note row, add its expected auth to the auth-pins file (`generators.authPins`): a
  pin change is the user's merge (a security-reviewer P1 and a Locked Core path that needs the
  review label), and update the auth matrix if a new scheme appears; the contract tests fail
  until then.
- Every admin handler takes the internal-key dependency (FULL scope), never a dependency that
  also accepts lower-scope keys (IELTS bug-607). Never add an inline scope check; use the
  dependency.
- Route tests that mock service functions also override the DB dependency.
- Disabling the interactive docs does not disable the schema route: set the OpenAPI URL off
  outside development explicitly, or `/openapi.json` stays public (IELTS bug-622).
- Annotate a statement builder with its real columns, never `-> Any`, and give a statement
  widened by `add_columns()` or a long `select(...)` an explicit `Select[...]` annotation:
  SQLAlchemy 2.1 types `Select` per column, and an untyped builder made every downstream row
  unpack as `object` (17 mypy errors at once, IELTS bug-625).
- The main checkout's venv can drift from the lock (an older ruff or mypy than CI installs), so a
  local lint or type check can disagree with CI. Before trusting a local result on a
  lint-sensitive change, compare the venv's tool version with the lock; CI's Quality Gate, which
  installs from the lock, is the truth. Refreshing the venv is the user's call.
- Before writing a `nosemgrep` suppression, read the `ci` skill (the FULL `check_id`, on its own
  comment line directly above the statement).

Agent triggers:
- Modifying a schema mirror or the schema source of truth: run the `schema-guard` agent (the project's
  `.claude/agents/schema-guard.md` when it exists, otherwise `dev-brain:schema-guard`, which has no database access).
- Modifying auth routes, payment routes or the auth module: run the `security-reviewer` agent.

Provider selection: a vendor SDK lives behind an adapter selected by a `*_PROVIDER` setting, with
`mock` for local development and tests; the settings validator rejects `mock` in production.
