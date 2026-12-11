---
name: lessons
description: Template-grade lessons every project starts with (process, security, backend, frontend, ops, CI). Load when planning, reviewing, writing a story or bug doc, or when a review finding looks like a process failure; /dev-brain:promote-lesson adds to it.
---

# Lessons

`LESSONS.md` in this directory is the checklist every consumer of dev-brain starts with. Read it as rules, not as history.

## How to read LESSONS.md

- One lesson per table row, in numbered sections: `P` process, `C` CI and release, `D` data and schema, `O` observability, `S` security, `F` frontend, `B` backend, `L` LLM pipelines. The ids are stable; a new row takes the next number of its section.
- Each row has three columns: the **rule** (what to do), its **origin** (the project, by its nickname or repository name, and the bug, PR, story or review that taught it, as provenance only: "IELTS bug-617"), and **what prevents it now** (the pin, gate, skill or command that enforces it; "doctrine" when nothing mechanical does yet). Vocabulary: a "pin" is a test or fixture that fails if the rule is broken; a "gate" is a CI job or `/dev-brain:save` step that refuses a merge.
- Vendor and product names in a row are examples of a role (the hosting console, the error tracker, the managed database); the rule holds for any vendor.
- Cite a row by id in a story, bug doc, PR body or review finding ("LESSONS S29") so the rule is traceable.

## Where a lesson lives

- Template-grade (applies to any project): here, in `LESSONS.md`.
- Project-specific: the consumer's `CLAUDE.md` "Lessons That Bind" dated blocks (outside the dev-brain core markers) or its own `.claude/rules/*.md`, recorded in the same PR as the fix. The always-on rules `merge-gates.md` and `consoles.md` take project lines inside their `sync-brain:keep` block.

## How a lesson gets here

A lesson travels from a project into this file only through `/dev-brain:promote-lesson`, and nobody has to remember to run it: after a PR that added lines to the project's template-grade `plan_sync/LESSONS.md` merges, `/dev-brain:save` Step 11a runs it once for all such lines (at most ten per save, the Lesson gate's limit per PR; it asks once, before the public PR is opened, and never publishes unattended), and the consumer's weekly `Lessons Sweep` workflow lists in one issue every line that is still neither here nor in an open lesson PR. Each run refuses a line that is not template-grade by shape and a line already here (`${CLAUDE_PLUGIN_ROOT}/scripts/lessons_check.py` `scan`, which is `shape` plus gitleaks when it is installed, and `dedupe`), appends each row to the right section with the next never-used id, the source and date in the origin column (the project's `GUARD_PROJECT_NICKNAME` from its committed `.claude/guard.conf` when set, else its repository `owner/name`), and the preventing rule, proposes an unwired draft under `checks/drafts/` in a separate PR into `main` when the rule is mechanically checkable, and opens ONE lesson PR (one commit) into dev-brain's public `staging` branch, which dev-brain merges itself once its Lesson gate passes (the gate's "Lesson auto-merge" job; the command never merges and never turns auto-merge on, and nobody types a merge command for it). The maintainer reviews the lessons on `staging` in a batch before releasing `staging` into `main`. A project-only line carries `<!-- dev-brain:skip project-only -->`. The file is append-only; a superseded rule is rewritten in place with its origin kept, never deleted. Consumers receive it when they bump their dev-brain pin to a release that carries it.
