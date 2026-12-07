<!-- Starter for plan_sync/LOGGING_CONTRACT.md (dev-brain arch-docs skill). Copy from the line
     after the ruler and replace every {placeholder}. Every rule names the file (and line) that
     enforces it; a rule nothing enforces is written as a convention. -->

---

# Logging Contract

**Version:** 0.1
**Last Updated:** {YYYY-MM-DD} ({story id}: {what changed})
**Source of Truth for:** What each component logs, how, and what it may never log. Paths are
relative to `{api app directory}/` unless written in full.

## 1. The rules the code enforces

{Format, destination, redaction, size caps and failure behaviour, one row per rule.}

| # | Rule | Where |
|---|---|---|
| 1 | {rule} | `{file}:{line}` |

## 2. What may never be logged

{Secrets, request bodies, PII, credentialed URLs and raw client exception text; and what is allowed instead.}

## 3. Changing the scrubber

{The redaction module's path and the review it needs before a change.}

## 4. Per-app parameters

{Each logging setting, its default, and who sets it.}

| Parameter | Default | Set by |
|---|---|---|
| `{NAME}` | {default} | {environment / operator / code} |
