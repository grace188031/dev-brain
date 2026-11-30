---
description: Take screenshots of public pages and visually assess layout/styling
argument-hint: [paths | --all [--admin]] [--port N] — e.g., "pricing help", "home --port 3001" or "--all". Use bare names without leading slash to avoid Git Bash path expansion on Windows.
allowed-tools: Read, Bash(pnpm *), Bash(cd *), Bash(npx *), Bash(curl *)
---

Project configuration: branch names here are the conventional ones (`staging` integration, `main` default); the project's are `GUARD_INTEGRATION_BRANCH` and `GUARD_DEFAULT_BRANCH` in `.claude/guard.conf`, the review label is `GUARD_REVIEW_LABEL`, the plans are the `plans` of `plan_sync/board.config.json`, and the components and their gate commands are `GUARD_STOP_<name>_*`.

# /screenshot $ARGUMENTS

Take screenshots of public pages with the frontend component's screenshot script (Playwright, for example) and visually assess layout/styling. Every command below runs from the frontend component's directory (`GUARD_STOP_<name>_DIR`); `pnpm screenshot` is the script's conventional name, for example.

## Step 0: Detect Port (worktree awareness)

Determine the correct dev server port:

1. Check if we are in a git worktree:
   ```bash
   git rev-parse --git-common-dir 2>/dev/null
   ```
   If the result is NOT `.git` (i.e., it's a worktree), the dev server for THIS worktree
   may be running on a different port than 3000.

2. If `--port` was passed as an argument, use that port.

3. Otherwise, try port 3000 first:
   ```bash
   curl -s -o /dev/null -w "%{http_code}" http://localhost:3000/ 2>/dev/null
   ```

4. If in a worktree AND port 3000 responds BUT edits were made in this worktree:
   - **WARN**: "Dev server on :3000 may be serving the main repo, not this worktree.
     Start a worktree dev server: `cd <frontend component dir> && pnpm dev --port 3001`
     Then re-run: `/dev-brain:screenshot --port 3001`"
   - Continue with :3000 but flag that screenshots may not reflect worktree changes.

5. If no server is running → **STOP** with:
   ```
   Dev server not running.
   Start it with: cd <frontend component dir> && pnpm dev
   (In a worktree: pnpm dev --port 3001, then /dev-brain:screenshot --port 3001)
   ```

## Step 1: Capture Screenshots

Parse arguments for URL paths. Default to the project's public pages (`/ /pricing /help`, for example) if none provided.

```bash
cd <frontend component dir> && pnpm screenshot {paths} --port {port}
```

**Whole app (`--all`, IELTS story-56-8):** `pnpm screenshot --all --port {port}` walks every page file of the frontend (`app/**/page.tsx`, for example), skips the admin pages (`app/admin/**`, for example) unless `--admin` is also passed, fills dynamic segments (`[id]`, `[token]`) from the component's fixtures file (`scripts/screenshot.fixtures.json`, for example) and writes one PNG per route plus the project's gallery (**`<frontend component dir>/.screenshots/index.html`**, for example; ignored by the root `.gitignore`; open it in a browser). The fixtures name environment variables (one per dynamic segment, `SCREENSHOT_<SEGMENT>` for example `SCREENSHOT_SESSION_ID`); set them only to seeded local or preview ids, never a production id. A route whose variable is unset, or that needs sign-in (the component's protected-routes list, or a redirect to the sign-in page), is listed under "Not captured" with its reason; the script never signs in. The gallery is the per-page UI documentation (the project's wireframes README, `plan_sync/wireframes/README.md` for example); it is advisory and never diffed pixel by pixel.

If the browser driver is not installed, run (Playwright, for example):
```bash
cd <frontend component dir> && npx playwright install chromium
```
Then retry the screenshot command.

## Step 2: Read Screenshots

Read each output PNG file using the Read tool. The script prints absolute file paths to stdout.

Typical files (the project's screenshot directory; `<frontend component dir>/.screenshots/`, for example):
- `.screenshots/index.html` (the gallery, `--all` only)
- `.screenshots/home.png` (for `/`)
- `.screenshots/pricing.png` (for `/pricing`)
- `.screenshots/help.png` (for `/help`)

## Step 3: Visual Assessment

For each screenshot, assess against this checklist:

1. **Layout**: Page structure intact, no overlapping elements, no invisible text
2. **Typography**: Headings visible and properly sized, body text readable
3. **Colors**: The project's design tokens used as its style guide says (neutrals, one primary, an accent used sparingly; the tokens in the frontend component's style guide, for example a YAML block at the top of `docs/style_design.md`)
4. **Component Styling**: Buttons, cards, inputs have proper borders/shadows/padding
5. **Spacing**: Consistent margins and padding, no cramped or floating elements
6. **Responsiveness**: Content fills viewport width appropriately at 1280px

## Step 4: Report

Output a structured report:

```
VISUAL CHECK
════════════
Port: {port}

/ (home)
  Layout:     PASS | ISSUE: {description}
  Typography: PASS | ISSUE: {description}
  Colors:     PASS | ISSUE: {description}
  Components: PASS | ISSUE: {description}
  Spacing:    PASS | ISSUE: {description}

/pricing
  Layout:     PASS | ISSUE: {description}
  ...

────────────────────────────
Result: {ALL PASS | ISSUES FOUND}
```

## Step 5: Self-Healing (autoloop context only)

If issues are found and this was invoked during a `/dev-brain:autoloop` session:
1. Fix the identified CSS/layout issues in the source files
2. Re-run the screenshot script (`pnpm screenshot`, for example) for the affected pages (same port)
3. Re-read and re-assess the new screenshots
4. Repeat until all checks pass or the issue requires design decisions (flag to user)

If invoked standalone (not in autoloop), report issues and let the user decide.
