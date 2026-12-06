<!-- Starter for plan_sync/ARCHITECTURE.md (dev-brain arch-docs skill). Copy from the line after
     the ruler and replace every {placeholder}. Keep the section numbers: /dev-brain:sync-plan
     reads the data-model and API sections by number (5, 6, 10, 11). A section with nothing yet
     says "None yet" and names the story that adds it. -->

---

# System Architecture

**Version:** 0.1
**Last Updated:** {YYYY-MM-DD} ({story id}: {what changed})
**Source of Truth for:** How the components fit together, which port each vendor sits behind, and
where each concern lives. Data model: §5 (detail in `plan_sync/DATABASE.md`). API: §6 (detail in
`plan_sync/API_CONTRACT.md`). Security: `plan_sync/SECURITY.md`. Logging:
`plan_sync/LOGGING_CONTRACT.md`.

Every "the code does X" line names the file (and line) it was read from; paths are relative to
`{api app directory}/` unless written in full.

## 1. Overview

{Two to four sentences: what runs today, what is planned and not built.}

## 2. Stack

| Layer | Choice | Where pinned |
|---|---|---|
| {layer} | {runtime, framework, version} | `{manifest or lock file}` |

## 3. Components

| Component | Directory | State |
|---|---|---|
| {component} | `{directory}` | {Built / Planned: story id} |

## 4. Ports and adapters

{Each vendor behind a port: the port's protocol, its adapters and the setting that selects one, with files.}

| Port | Protocol | Adapters | Setting |
|---|---|---|---|
| {port} | `{Protocol}` (`{file}`) | `{adapter}` (`{file}`) | `{SETTING_NAME}` |

## 5. Data model

{The schema source of truth and its mirrors, in one paragraph; detail in `plan_sync/DATABASE.md`.}

## 6. API

{The route groups and their auth, with the router files; detail in `plan_sync/API_CONTRACT.md`.}

## 7. Auth

{How a request is authenticated and where the session is verified, with files.}

## 8. Configuration

{Every environment name the app reads: required or default, and which are secrets (names only, never values).}

| Name | Required | Notes |
|---|---|---|
| `{NAME}` | {yes / no, default} | {allowed values; `file:line` that reads it} |

## 9. Logging and monitoring

{Where logs go and what the error tracker receives; rules in `plan_sync/LOGGING_CONTRACT.md`.}

## 10. Deployment

{Hosting per component, the deploy workflow, and the deploy order (`plan_sync/API_CONTRACT.md` §6).}

## 11. System diagram

```mermaid
flowchart LR
    client[Client] --> frontend[Frontend component]
    frontend --> api[API component]
    api --> db[(Database)]
    api --> vendor[(Vendor behind a port)]
```
