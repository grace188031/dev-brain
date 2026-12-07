---
name: arch-docs
description: Starters for the plan_sync architecture doc set (ARCHITECTURE, FLOWCHART, DATABASE, API_CONTRACT, SECURITY, LOGGING_CONTRACT), what keeps each doc honest, how to switch on the doc generators and map code to docs in docs-impact.json. Load when creating or editing one of those docs.
paths:
  - "plan_sync/ARCHITECTURE.md"
  - "plan_sync/FLOWCHART.md"
  - "plan_sync/DATABASE.md"
  - "plan_sync/API_CONTRACT.md"
  - "plan_sync/SECURITY.md"
  - "plan_sync/LOGGING_CONTRACT.md"
---
A plugin cannot place files in a repository, so each doc has a starter next to this file
(`${CLAUDE_PLUGIN_ROOT}/skills/arch-docs/<DOC>_TEMPLATE.md`). What keeps each doc honest:

- ARCHITECTURE: the `/dev-brain:start` architecture pre-check (every story) and `/dev-brain:sync-plan` (§5, §6, §10, §11).
- FLOWCHART: the `/dev-brain:start` pre-check for stories touching flows, state transitions or payment.
- DATABASE: the `/dev-brain:start` pre-check (models), `prisma_to_mermaid.py --check` in CI, `/dev-brain:sync-plan`.
- API_CONTRACT: the `/dev-brain:start` pre-check (routes), `openapi_to_table.py --offline-check` in CI, `/dev-brain:sync-plan`.
- SECURITY and LOGGING_CONTRACT: their `plan_sync/docs-impact.json` rows and the PR Body Check.

Every doc is also owed through `docs-impact.json`: a PR touching a mapped glob names the doc
under `## Docs updated` or writes `None: <doc path>: <reason>` there. plan-lint enforces the set: the docs listed in `archDocs` of `plan_sync/board.config.json` (default these six), their generated markers (DATABASE's while `generators.schema` is set, API_CONTRACT's while `generators.apiDir` is set), and the map once a story is Done.

**Copy the starters** (each file's text after its `---` ruler; never overwrite an existing doc, and
never write through a symlink), then fill every `{placeholder}`:

    for d in ARCHITECTURE FLOWCHART DATABASE API_CONTRACT SECURITY LOGGING_CONTRACT; do
      if [ -e "plan_sync/$d.md" ] || [ -L "plan_sync/$d.md" ]; then continue; fi
      sed '1,/^---$/d' "${CLAUDE_PLUGIN_ROOT}/skills/arch-docs/${d}_TEMPLATE.md" | sed '1{/^$/d;}' > "plan_sync/$d.md"
    done

**Switch on the generators** with a `generators` block in `plan_sync/board.config.json` (keys and
defaults: `${CLAUDE_PLUGIN_ROOT}/scripts/devbrain_config.py`). CI checks DATABASE when `schema` is
set and API_CONTRACT when `apiDir` is set. An empty generated block fails those checks, so the PR
that sets a key also runs the generator and commits the filled doc
(`python3 ${CLAUDE_PLUGIN_ROOT}/scripts/docs/prisma_to_mermaid.py`; `openapi_to_table.py` with the
API's interpreter). Example, placeholder values only:

    "generators": {
      "schema": "{path to the schema file}",
      "databaseDoc": "plan_sync/DATABASE.md",
      "apiDir": "{API app directory}",
      "apiContractDoc": "plan_sync/API_CONTRACT.md",
      "pythonBin": "{API app directory}/.venv/bin/python",
      "appModule": "app.main:app",
      "authModule": "app.auth",
      "importEnv": {"{SETTING_NAME}": "{mock value}"},
      "authPins": "plan_sync/api-auth-pins.json"
    }

Optional: `authPinsCheck` (compare routes with `authPins`), `inHandlerAuth`
(`{"METHOD /path": "label"}`), `modelsDir` (the ORM mirrors; no generator reads it).

**docs-impact.json rows** (`{"rows": [{"glob", "docs", "note"}]}`; `**` crosses directories, `*`
stays in one segment; every glob must match a tracked file, checked by
`.github/scripts/pr-body-check.py --validate-map plan_sync/docs-impact.json`). A row lists every doc that cites the file:

    {"glob": "{API app directory}/app/routes/**", "docs": ["plan_sync/API_CONTRACT.md", "plan_sync/ARCHITECTURE.md"], "note": "routes and auth"},
    {"glob": "{path to the schema file}", "docs": ["plan_sync/DATABASE.md", "plan_sync/ARCHITECTURE.md"], "note": "schema"}

Rules:
- The doc set exists before the first feature story; a section with nothing yet says "None yet".
- Diagrams are Mermaid text in the doc, never an image.
- Generated blocks are never hand-edited: change the source and re-run the generator.
- One copy of each doc, in `plan_sync/`: no second copy in a component plan folder, and no separate API types doc (the code's type files are read directly).
- A claim about the code names its file (and line); a control with no file is a gap.
