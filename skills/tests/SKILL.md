---
name: tests
description: Rules for writing and running tests in any component: seen-red before green, CI-config reproduction, fake credentials that still trip the secrets scan, pins on the options slice, git identity in subprocesses, and where a cross-tree test must live.
paths:
  - "**/tests/**"
  - "**/__tests__/**"
  - "**/test_*.py"
  - "**/*.test.*"
  - "**/*.spec.*"
  - "**/conftest.py"
---
When editing tests:
- A local SKIP is not a pass. A guard that skips any test reaching the database under a local
  configuration can hide a CI failure (IELTS bug-607: an "auth admitted" test reached the DB and
  got 404 on CI). Before pushing route or auth tests, run them once under CI's configuration (for
  example `DATABASE_URL=sqlite+aiosqlite:///./x.db pytest ...`) and expect 0 skips.
- `{}` is a VALID body for partial-update schemas (every field optional). To prove "auth admitted
  the request" without touching the DB, send a body that fails validation (for example
  `{"title": ""}` against `min_length=1`) and assert 422.
- Seen-red before green: run the new fixture against the pre-fix code (copy the fixed files to the
  scratchpad, `git show <integration branch>:<path> > <path>`, run, restore) and record the
  failing count in the bug doc. A test that was never red proves nothing.
- A fake credential in a test fixture still trips the Secrets Scan (secretlint's
  `database-connection-string` flags a `postgresql://role:<realistic password>@host` literal). Use
  an obviously fake password (`pw`) or assemble the string at runtime, never a suppression
  comment, and run the secrets linter over the changed files before pushing.
- A fix to a parser or bulk rewriter is checked by diffing its output against the previous
  version over the WHOLE real corpus (not only the reviewed examples) and explaining every changed
  file before pushing. The reviewed examples found 18 docs; the full old-vs-new diff of 843 found
  four more defects the fixtures missed (IELTS #1877).
- A test that runs a script which creates commits or annotated tags must give that script a git
  identity (`GIT_AUTHOR_*` / `GIT_COMMITTER_*` in its env): `-c user.name=...` on the test's own
  git calls does not reach the subprocess, the dev machine's global identity hides the gap, and a
  CI runner has none. Reproduce CI with `HOME=$(mktemp -d) GIT_CONFIG_NOSYSTEM=1`.
- **Pin tests to the options slice with comments stripped, never to the whole file.** A
  source-scan pin that matches a comment passes after the code is reverted.
- Before adding a test that guards files outside its own component (a plan, a shared map, the
  other app), read the `ci` skill: it belongs in a gate that runs on the PRs that can break it.
- **A security control that a generator or pin shows as a fixed label is proven by a request,
  never by the label.** A webhook signature pin was a constant and every webhook test patched the
  verifier, so deleting the verification failed no test; the fix sends a forged and a correctly
  signed event to the real verifier (400 / 200). A test that patches the control it is named
  after does not test that control (IELTS batch-2026-11-25 B3).
- Each async test gets a new event loop: dispose of a shared engine before reusing it; run a
  coroutine from sync code with `asyncio.run(...)`, never
  `asyncio.get_event_loop().run_until_complete(...)` (pytest-asyncio 1.x leaves no current loop
  after an async test, so the call raises only in the full suite).
- Database tests that need engine-specific SQL (`ON CONFLICT`, `FOR UPDATE SKIP LOCKED`) skip on
  the lightweight engine CI uses and say so; FK parents are created with
  `INSERT ... ON CONFLICT DO NOTHING`.
- Lazy imports inside functions are patched at the SOURCE module in tests.

### Running a single test

The component's gate commands are `GUARD_STOP_<name>_GATES` in `.claude/guard.conf`; one test is
the same runner with a path, for example `pnpm test -- tests/x.test.ts` or
`pytest tests/test_api.py -k "test_health"`.
