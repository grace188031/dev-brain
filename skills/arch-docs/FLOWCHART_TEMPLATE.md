<!-- Starter for plan_sync/FLOWCHART.md (dev-brain arch-docs skill). Copy from the line after the
     ruler and replace every {placeholder}. /dev-brain:start reads this doc for a story that
     touches user flows, state transitions or payment. One Mermaid diagram per flow; each step
     names the file (and line) it was read from. -->

---

# System Flowcharts

**Version:** 0.1
**Last Updated:** {YYYY-MM-DD} ({story id}: {what changed})
**Source of Truth for:** User journeys and cross-component flows. Paths are relative to
`{api app directory}/`; every step names the file and line it was read from.

## Part A: User journeys

### 1. {Journey name}

{What the user does, from entry to result; one diagram per journey.}

```mermaid
flowchart TD
    entry([User opens the page]) --> action[User action]
    action --> check{Allowed?}
    check -->|yes| done([Result shown])
    check -->|no| refused([Refusal shown])
```

## Part B: System flows

### 1. Boot and settings validation

{How the app starts, what stops it, and what it logs.}

```mermaid
flowchart TD
    start([Process start]) --> settings[Load settings]
    settings -->|invalid| stop([Exit, logged])
    settings --> serve([Serving])
```

### 2. {Request or job flow}

{One request or background job through the components, as a sequence.}

```mermaid
sequenceDiagram
    participant C as Client
    participant A as API
    participant D as Database
    C->>A: request
    A->>D: query
    D-->>A: rows
    A-->>C: response
```
