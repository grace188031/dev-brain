<!-- Canonical story template (story-56-1, filed 2026-11-08; cut to the 7-line header by
     story-56-4, 2026-11-12). Derived from the origin project's early story files. Rules: the header is plain `Key: value` lines, one per line, no
     bold, no bullets, no table; the FIRST word of the Status line is one of the vocabulary tokens
     in section A; Effort is a size (XS | S | M | L | XL), not hours, and equals the plan.json
     `storyPoints`; every heading below stays in the file and "None" is a valid body, except the
     Security Checklist, which is required only when Files Likely Touched, or the final diff,
     touches one of the triggers in BUG_TEMPLATE.md's Security Checklist (add it then if the
     scope grew). Lines the old header carried (Owner, Lane, Risk Level, User Role, Git Branch,
     Target Version, Epic, Story Points) are not written; dev-brain's plan_migrate.py
     (story-56-4 PR 1b) drops a one-word value and moves a longer one, and any other old header
     line, to `## Notes (from header)`. Copy from the line after the ruler. -->

---

# story-{epic}-{seq}: {Title in Title Case}

Type: feature | infra | refactor | docs | ops | decision | eval | guardrail
Component: backend | frontend | root
Priority: P0 | P1 | P2 | P3
Effort: XS | S | M | L | XL
Status: Draft | Planned | In Progress | Blocked | Done | Deferred | Superseded | Removed
Depends on: story-{e}-{s}, frontend/story-{e}-{s}, ... | None
Related: story-{e}-{s} (why), bug-{n} (why), {plan_sync doc path} | None

## Goal

{One paragraph. What is true when this story is Done, stated so that a reviewer can
check it without reading the Notes.}

## Acceptance Criteria
- [ ] {Checkable, one fact per line; name the file, test, command or console read-back that proves it}
- [ ] {A test that was red before the change and green after, with the test path}
- [ ] {Docs that must change in the same PR, by path}

## Non-goals / Stop Conditions
- {What this story deliberately does not do, and where that work lives instead}
- {A condition that stops the work and sends it back to the user}

## Files Likely Touched
- {repo-relative path}

## Security Checklist
- [ ] {Only when Files Likely Touched or the final diff touches one of the triggers listed in BUG_TEMPLATE.md's Security Checklist (the one list): secrets, tenant or auth boundary, input validation, PII in logs. Otherwise delete this section.}

## Notes

{Context and the current state with file paths and line numbers for every "the code does X"
claim; research with the URLs read and their date; constraints; the Plan (numbered steps, each
with its verification), written by /start or /autoloop; dated Progress notes with PR numbers and
who decided what; the Blocked Reason (what is awaited, from whom, since when) while Status is
Blocked; the rollback when it is more than "revert the PR". Mark anything not verified as
UNVERIFIED with who verifies it.}

## Change Log
- {YYYY-MM-DD}: Story created
- {YYYY-MM-DD}: {what changed in this file and why}

---

## A. Status vocabulary (first word of the Status line; the plan.json `status` field is the same token)

| Token | Meaning | Counted by `/progress` as | Terminal for `/find-next` |
|---|---|---|---|
| Draft | filed, not scheduled | not started | no |
| Planned | scheduled, dependencies known | not started | no |
| In Progress | branch exists, work under way | active | no |
| Blocked | waiting on a named party; the blocked reason is written under Notes | active | no |
| Done | merged to staging with ACs ticked | done | yes |
| Deferred | parked with a dated reason | done (excluded) | yes |
| Superseded | replaced by a named story | done | yes |
| Removed | will not be done; reason in Change Log | excluded | yes |

Legacy synonyms met in old files and what they map to during migration (story-56-2): `Active`
-> In Progress; `To Do` and `Ready` -> Planned; `Review` -> In Progress; `Killed` and `Cancelled`
-> Removed. Anything after the first token (a date, a PR number, a parenthesis) is free text.
`/dev-brain:find-next` treats `Done, Removed, Superseded, Killed, Deferred, Cancelled, Wontfix`
as terminal and `/dev-brain:progress` counts by this table (both updated by story-56-1).

## B. plan.json entry (exact shape; same key order; ASCII-escaped JSON, two-space indent)

The story lives inside its epic's `stories` array in the component's plan.json (the file
`plan_sync/board.config.json` lists for that component; root stories go in the first plan listed).
Keys and enums are defined in `plan.schema.json` (next to this template in the dev-brain `plan-templates` skill)
(`additionalProperties: false`): plan.json is an index, and all prose lives in the md.

```json
{
  "id": "story-{epic}-{seq}",
  "title": "{Same title as the H1, sentence case}",
  "component": "backend",
  "status": "Draft",
  "priority": "P2",
  "storyPoints": "S",
  "dependencies": ["story-{e}-{s}", "frontend/story-{e}-{s}"],
  "file": "stories/story-{epic}-{seq}-{slug}.md"
}
```

Rules: `file` is required; `component` equals the md Component; `storyPoints` equals the md
Effort; a cross-component dependency is written `frontend/story-...` or `backend/story-...`; the
`status` token and the file's Status first word are changed in the same commit. The commands
still read `description` and `filesLikelyTouched` from plan.json until story-56-4 PR 4 moves
them to the md, so until then a new entry may carry those two keys as well; plan_migrate.py
moves them into the md before it drops them. A new epic entry follows EPIC_TEMPLATE.md section B.

## C. Lifecycle

1. File: this template, Status `Draft`, plan.json entry in the same PR (`/save`).
2. Schedule: `Planned` once dependencies are known.
3. `/start story-{e}-{s}`: Status `In Progress`, the Plan written under Notes.
4. `/autoloop`, `/test`, `/verify`: ACs ticked as proven; dated Progress lines under Notes.
5. `/save`: Status `Done` in the file and in plan.json in the same commit; Change Log line with the PR number.
6. A story touching a locked file, auth, payments or schema gets `/code-review high` on its PR (CLAUDE.md Review Tiers).
