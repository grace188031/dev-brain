<!-- Canonical bug template (story-56-1, filed 2026-11-08; cut to the 6-line header by
     story-56-4, 2026-11-12). Derived from the newest complete bug docs in both components
     (backend bug-610, bug-607), with the Fixture section from the origin project's report-quality rule
     and the Lesson section CLAUDE.md "Lessons That Bind" asks for. Rules: plain `Key: value`
     header lines, no bold, no bullets; the FIRST word of Status is a vocabulary token (section
     A); Priority replaces the old Severity line; Effort is a size and equals the plan.json
     `effort`; `# bug-N: ...` (no zero padding, no component tag) is the only H1; every "the code
     does X" names a file and line; a hypothesis is labelled as one until a run proves it.
     dev-brain's plan_migrate.py (story-56-4 PR 1b) moves any other old header line to
     `## Notes (from header)`. Copy from the line after the ruler. -->

---

# bug-{n}: {One sentence that states the defect as observed, not the suspected cause}

Status: Open | In Progress | Fixed | Documented | Deferred | Superseded | Wontfix
Priority: P0 | P1 | P2 | P3 ({one clause: who is affected and how badly})
Effort: XS | S | M | L ({what the size assumes; "unknown until {step}" is valid})
Component: backend | frontend | root ({the surface: files or routes})
Found: {YYYY-MM-DD} by {operator | learner | /code-review on PR #n | /sync-plan | Sentry issue short id | test}, on {production | staging | preview | local}
Related: story-{e}-{s} ({why}), bug-{m} ({why}), {plan_sync doc path} | None

## Symptom

{What was seen, verbatim where possible: the UI text, the log line, the Sentry title, the
Stats numbers, the session id shape (never PII). Include the reproduction steps if there are
any, and the environment. Then the evidence gathered before any diagnosis: file paths with line
numbers, the installed library version and the lines read in it, a console or API read-back,
the git commit. Dated.}

**Never paste** a secret value, token, DSN key, presigned URL, connection string, email address
or other personal data into this doc (bug docs are committed). Record names and redacted shapes
only; a console dialog can print values in clear (`.claude/rules/consoles.md`, bug-617 lesson).

## Root cause

{The mechanism, named precisely, with the file:line that proves it. If not yet known, the
heading stays and the body says "NOT yet known" plus the first diagnostic step and who runs
it. A refuted hypothesis is kept here, struck through or marked REFUTED with the date, so it
is not re-tried.}

## Fix

{The chosen change and why the alternatives were not taken. Scope: flags, migrations, console
settings. Anything that needs the user's decision is listed as a question first.}

## Affected files

{One line per file: `- {repo-relative path}: {what changed}`. `/check-bugs`, the `/start` bug scan
and the `/autopilot` bug preflight grep this section; dev-brain's plan_migrate.py (story-56-4 PR 1b) moves a
bug's old plan.json `filesLikelyTouched` here.}

## Security Checklist

{Required when the Fix touches a locked or guard path (CLAUDE.md "Locked Core Files" plus `LOCKED_RE` in `.github/workflows/locked-core.yml`: workflows, CI scripts, `.claude/guard.conf`, `.claude/settings.json`, secret-scan config), auth, tenant isolation, webhooks, payments, the schema, secrets or env handling, CORS/CSP, presigned URLs, rate limits, logging or PII
(the one trigger list; STORY_TEMPLATE.md and /troubleshoot point here). Add it when the final
diff hits a trigger; otherwise delete this section. One line each:}
- [ ] The fix does not weaken auth, tenant isolation, webhook signature checks or rate limits
- [ ] No secret, presigned URL, token or PII added to logs, Sentry events or this doc
- [ ] Input from users or external services is still validated at the boundary
- [ ] Locked core files untouched, or the `security-reviewed` label is requested

## Fixture

{Required when the fix touches a surface a project rule protects with a golden (for example
the origin project's report-quality rule): the test or render golden that fails before the fix and passes after, with the red
count and the command. Otherwise optional; the seen-red count then goes under Verification.}

## Verification

{The test that was red before the fix and green after (path, command, red count), then how it
was proven on staging or production: the log line, the Sentry event, the console read. Dated.
For a measured close criterion (for example "30 days of zero X"), the end date and where the
measurement is read.}

## Change Log
- {YYYY-MM-DD}: Filed ({how it was found})
- {YYYY-MM-DD}: {status change, PR #n, release #n}

## Lesson

{Optional. One reusable line; it is copied into CLAUDE.md "Lessons That Bind" or the matching
.claude/rules/*.md in the same PR, and into dev-brain's LESSONS.md through `/dev-brain:promote-lesson` if it is template-grade.}

---

## A. Status vocabulary (first word of the Status line = plan.json `status`)

| Token | Meaning | Terminal |
|---|---|---|
| Open | filed; cause may be unknown | no |
| In Progress | branch exists or a diagnostic is running | no |
| Fixed | merged to staging; Verification filled; the release number goes in the free text after the token | yes |
| Documented | no code change owed; the record is the fix (a decision, an accepted risk, a runbook line) | yes |
| Deferred | parked with a dated reason and an owner | yes |
| Superseded | folded into a named bug or story | yes |
| Wontfix | will not be done; reason in Change Log | yes |

Legacy values met in old files and plan.json entries, and what they map to during migration
(story-56-2): `Done` -> Fixed; `Active` -> In Progress; `To Do` and `Draft` -> Open; `Resolved`
and `Released` -> Fixed; `Parked` -> Deferred; `Reverted` -> Open with a Change Log line;
`Reclassified` -> Superseded; `Triaged` -> Documented. Measured 2026-11-08: the two plan.json
files use 13 (backend) and 8 (frontend) distinct bug status strings; the files use three header
styles (plain, bullet-bold, bold-colon).

## B. plan.json entry (exact shape; same key order; ASCII-escaped JSON, two-space indent)

Top-level `bugs` array of the component's plan.json. Keys and enums are defined in
`plan.schema.json` (next to this template in the dev-brain `plan-templates` skill; `additionalProperties: false`): plan.json is an index,
and all prose (the old `notes`, `description`, `severity`, `filesLikelyTouched`) lives in the md.

```json
{
  "id": "bug-{n}",
  "title": "{Same sentence as the H1}",
  "component": "backend",
  "status": "Open",
  "priority": "P2",
  "effort": "S",
  "created": "{YYYY-MM-DD}",
  "file": "bugs/bug-{n}-{slug}.md"
}
```

`created` is the Found date; plan_migrate.py fills a missing one from the md `Found:`,
`Reported:` or `Date:` line, else from the first git commit of the md, and sizes an unsized bug
`S` (both listed for the user). The entry has no `notes` (`/troubleshoot` writes the mechanism
into the md since story-56-4 PR 4a); plan_migrate.py moves an old entry's `notes` into the md
before it drops the key.

Rules: ids are not zero-padded in plan.json (`bug-7`, not `bug-007`); new file names are not
zero-padded either (the early files `bug-001` to `bug-051` keep their names; story-56-2 maps
them). Measured 2026-11-08: 44 frontend and 73 backend bug files have no plan.json entry, of
which 35 and 31 are the zero-padding mismatch and 9 and 42 are entries that were never written
(frontend bug-329 to 337 and 517 to 522; backend bug-100 to 153, 241, 328 to 335, 518 to 523).
One id, one file: the duplicates `bug-025` (frontend, two files) and `bug-084` (backend, two
files) are resolved by story-56-2. A bug that
needs work in both components gets one file per component with the same number and a
`Related:` line pointing at the sibling.

## C. Lifecycle

1. Record before fixing: this file plus the plan.json entry in the same PR, Status `Open`, even when the fix is one line (memory rule "record before fixing").
2. Diagnosis writes the evidence under Symptom and the Root cause; a refuted hypothesis stays in the file marked REFUTED.
3. Fixture before fix for any surface a project rule protects with a golden; seen red, count recorded.
4. `/save`: Status `Fixed` with the PR number in the md; plan.json `status` updated in the same commit; the release number appended to the md Status free text when promoted.
5. Lesson line copied to CLAUDE.md or `.claude/rules/*.md` in the same PR when it is reusable.
