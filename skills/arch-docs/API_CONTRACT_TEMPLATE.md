<!-- Starter for plan_sync/API_CONTRACT.md (dev-brain arch-docs skill). Copy from the line after
     the ruler and replace every {placeholder}. The generated block belongs to
     ${CLAUDE_PLUGIN_ROOT}/scripts/docs/openapi_to_table.py: leave the markers exactly as they
     are, one of each. Every route in that block needs one hand-written note row outside it
     (§1a), or the generator's offline check fails. /dev-brain:sync-plan reads §1 (endpoints),
     §3 (enums) and §4 (error and response schemas). -->

---

# API Contract

**Version:** 0.1
**Last Updated:** {YYYY-MM-DD} ({story id}: {what changed})
**Source of Truth for:** The contract between the clients and the API: routes, auth, enums,
response schemas and the breaking-change policy.
**Generated sections:** §1 endpoint table, by the dev-brain generator `openapi_to_table.py` from
the app's OpenAPI operations. Everything else is hand-written.

## 1. Endpoint Table

Written by the generator, never by hand.

<!-- generated:endpoints:start -->
<!-- generated:endpoints:end -->

### 1a. Route notes

{One hand-written row per route in the generated table: the client route that calls it and its purpose.}

Each note row writes the method and the path in backticks exactly as the generated table does (an
uppercase method in one pair of backticks, the path in the next), or the offline check cannot pair
the row with its route. Replace the placeholder row below with one row per route.

| Method | Path | Called by | Purpose |
|---|---|---|---|
| `{METHOD}` | `{/path}` | {client route that calls it} | {purpose} |

## 2. Auth Scheme Matrix

{Each auth alias, what it verifies, and where every route's expected alias is pinned.}

## 3. Enum Source of Truth

{Every enum the API exposes and where its values come from (`plan_sync/DATABASE.md` §5).}

## 4. Error and response schemas

{The error envelope and each response schema, with the schema file that defines it.}

## 5. Breaking Changes Policy

{What counts as breaking, and the order in which the additive half, the client move and the removal ship.}

## 6. Deployment Order

{Which component deploys first when a contract changes, and how each rolls back.}
