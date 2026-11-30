---
name: lessons
description: Template-grade lessons every project starts with (process, security, backend, frontend, ops, CI). Load when planning, reviewing, writing a story or bug doc, or when a review finding looks like a process failure; /dev-brain:promote-lesson adds to it.
---

# Lessons

`LESSONS.md` in this directory is the checklist every consumer of dev-brain starts with. Read it as rules, not as history.

## How to read LESSONS.md

- One lesson per table row, in numbered sections: `P` process, `C` CI and release, `D` data and schema, `O` observability, `S` security, `F` frontend, `B` backend, `L` LLM pipelines. The ids are stable; a new row takes the next number of its section.
- Each row has three columns: the **rule** (what to do), its **origin** (the repo and the bug, PR, story or review that taught it, as provenance only: "IELTS bug-617"), and **what prevents it now** (the pin, gate, skill or command that enforces it; "doctrine" when nothing mechanical does yet). Vocabulary: a "pin" is a test or fixture that fails if the rule is broken; a "gate" is a CI job or `/dev-brain:save` step that refuses a merge.
- Vendor and product names in a row are examples of a role (the hosting console, the error tracker, the managed database); the rule holds for any vendor.
- Cite a row by id in a story, bug doc, PR body or review finding ("LESSONS S29") so the rule is traceable.

## Where a lesson lives

- Template-grade (applies to any project): here, in `LESSONS.md`.
- Project-specific: the consumer's `CLAUDE.md` "Lessons That Bind" dated blocks (outside the dev-brain core markers) or its own `.claude/rules/*.md`, recorded in the same PR as the fix. The always-on rules `merge-gates.md` and `consoles.md` take project lines inside their `sync-brain:keep` block.

## How a lesson gets here

A lesson travels from a project into this file only through `/dev-brain:promote-lesson`: it appends one row to the right section with the next free id, the source repo and date in the origin column, and the preventing rule, then opens the dev-brain PR. The file is append-only; a superseded rule is rewritten in place with its origin kept, never deleted. Consumers receive it when they bump their dev-brain pin.
