<!-- Canonical epic template (story-56-4, filed 2026-11-12). Modelled on
     the first epic file written in this shape (origin project epic-58). Rules: the header is plain `Key: value` lines, one per line, no
     bold, no bullets, no table; the FIRST word of the Status line is a token from section A;
     every heading below stays in the file, "None" is a valid body. The Stories table can be
     regenerated from plan.json (dev-brain's plan_migrate.py writes it when it
     generates a missing epic file), so prose about the stories goes under the table, not in
     it. Copy from the line after the ruler. -->

---

# epic-{n}: {Title in Title Case}

Component: backend | frontend | root
Priority: P0 | P1 | P2 | P3
Status: Draft | Planned | In Progress | Blocked | Done | Deferred | Superseded | Removed
Depends on: epic-{m}, ... | None

## Goal

{One paragraph: what is true when every story in the epic is Done, and the plan doc or PR that
approved the epic.}

## Stories

| Story | Title | Priority | Size | Depends on | Status |
|---|---|---|---|---|---|
| story-{n}-1 | {Title} | P1 | M | None | Planned |

{Optional: one paragraph on order and on related work in other epics or components.}

## Success Metrics

- {A measurable outcome and where it is read: a test, a console read-back, a count.}

## Change Log
- {YYYY-MM-DD}: Epic created ({plan doc or PR})

---

## A. Status vocabulary

The epic uses the story tokens (STORY_TEMPLATE.md section A); the plan.json `status` field is the
same token. Legacy values map as in that section (`To Do` -> Planned, `Active` -> In Progress).
When plan.json has no epic status, plan_migrate.py derives one from the stories and lists it for
the user: every story terminal -> Done; any story In Progress -> In Progress; otherwise Planned.

## B. plan.json entry (exact shape; same key order; ASCII-escaped JSON, two-space indent)

Top-level `epics` array of the component's plan.json; keys and enums are defined in
`plan.schema.json` (next to this template in the dev-brain `plan-templates` skill; `additionalProperties: false`):

```json
{
  "id": "epic-{n}",
  "title": "{Same title as the H1}",
  "component": "backend",
  "status": "Planned",
  "priority": "P1",
  "file": "epics/epic-{n}-{slug}.md",
  "stories": []
}
```

Rules: `stories` holds the story entries (STORY_TEMPLATE.md section B). Goal, description,
success metrics, links and dependencies live in the md only. When neither the JSON nor the md
header has a priority, plan_migrate.py takes the highest among the stories (P0 is highest); an epic whose
stories include a root story is `root`; both are listed for the user.
