---
name: plan-templates
description: The canonical story, bug and epic formats (STORY_TEMPLATE.md, BUG_TEMPLATE.md, EPIC_TEMPLATE.md) and plan.schema.json, the schema every plan.json index validates against. Load when writing or editing a story, bug or epic doc or a plan.json entry.
paths:
  - "**/*_plan/**"
  - "plan_sync/**"
---
The three templates next to this file are the only format for new story, bug and epic docs,
their status vocabulary and their plan.json entry shapes. Copy from the line after the ruler
in each. `plan.schema.json` is read by dev-brain's `plan_lint.py` and `plan_migrate.py`
(`python3 ${CLAUDE_PLUGIN_ROOT}/scripts/plan_lint.py`): plan.json is an index (ids, statuses,
sizes, dependencies, the md path) and every piece of prose lives in the markdown file the
`file` key names.

Which plan.json a doc belongs to is the `plans` list of the project's
`plan_sync/board.config.json` (one entry per component, `path` to its plan.json; the plan
directory is that file's directory, with `stories/`, `bugs/` and `epics/` under it).

`/dev-brain:troubleshoot`, `/dev-brain:start`, `/dev-brain:save`, `/dev-brain:find-next` and
`/dev-brain:progress` follow these templates; the `plan-docs` skill holds the editing rules.
