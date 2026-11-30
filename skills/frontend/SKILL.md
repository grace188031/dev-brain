---
name: frontend
description: Rules for editing a web frontend (Next.js-style app with BFF routes): locked auth files, design tokens, BFF as the single gateway, build-plugin option overrides, lockfile hygiene, local fonts, CSS edits need a build, own-key lookups, when to run the security-reviewer agent.
paths:
  - "**/*.ts"
  - "**/*.tsx"
  - "**/*.js"
  - "**/*.jsx"
  - "**/package.json"
  - "**/pnpm-workspace.yaml"
---
When editing frontend files (the project's locked core files are `GUARD_LOCKED_PATHS_ERE` in
`.claude/guard.conf`; the component's directory and gates are `GUARD_STOP_<name>_*`):
- The auth configuration and the middleware are LOCKED when the project lists them: changing one
  needs the user's approval file.
- Use the project's design tokens (its `docs/style_design.md` or equivalent): never hardcode
  colors, spacing, radius or type; every component implements default, hover, focus, active and
  disabled.
- UI documentation: one token spec pinned to the Tailwind config by a test, and a generated
  screenshot gallery as the per-page documentation. A wireframe is made only for a new flow or a
  money path, as one HTML file named in the story, marked superseded when the story closes. No
  Figma, Storybook, per-page wireframes or pixel-diff regression: wireframes drift, a generated
  gallery cannot.
- Application data goes through BFF proxy routes to the API. Any direct database use in the
  frontend is a documented exception (for example an auth adapter), never a precedent; the
  frontend holds no storage or payment SDK.
- Use the `@/*` path aliases from `tsconfig`.
- Before overriding a build-plugin option (for example `withSentryConfig`, `next.config` plugins),
  read the installed plugin's default for that option in `node_modules` first, and override only
  the field you need. An explicit value replaces the whole default, including internal safety
  flags the public type does not expose (IELTS story-52-2: a custom `setCommits` dropped
  `shouldNotThrowOnFailure`; the fix was to delete the override).
- Removing a pnpm override that matches nothing: delete the line from the workspace file AND the
  same line from the lockfile's `overrides:` block by hand, then prove it with
  `pnpm install --frozen-lockfile --lockfile-only` and `pnpm audit --audit-level=high`.
  `pnpm install --lockfile-only` re-resolves the whole tree instead, pulling in releases younger
  than the Dependabot cooldown.
- Removing a dependency: `pnpm remove <pkg>`; never `pnpm install --lockfile-only`. Before calling
  a lock change "removals only", diff the resolved dependency EDGES (each snapshot's
  `dependencies:` values and the importers' `version:` lines), not only the package keys:
  `pnpm remove` re-resolves peers inside the existing lock. Report each moved edge in the PR.
- A production build must not depend on a third-party fetch the app does not control. Fonts and
  other build-time assets are committed with their licences and loaded locally
  (`next/font/local`), never fetched at build (IELTS bug-620: a font host answering with an
  extension-less URL broke the production deploy and CI).
- `next/font/local` hashes the family name PER CALL and applies ONE `unicode-range` to every file
  of a call, so non-latin subsets cannot join the latin family through it: latin files through
  `next/font/local`, non-latin subsets as plain `@font-face` rules, ONE FILE PER RULE, each range
  read from the woff2's cmap, never copied from a vendor's CSS. Every stack uses only the two
  font variables; a test fails on any direct use of the raw font variables outside the fonts CSS.
- **Tests that grep a CSS file do not parse it; only the build does.** Run the build before
  committing any `.css` edit, and when a script rewrites a file, anchor on structure (the first
  rule, a closing marker), never on a keyword that can also appear in a comment.
- **A lookup table keyed by data from outside the module checks own keys**
  (`Object.prototype.hasOwnProperty.call(table, key)`, or a `Map`), never `table[key] ?? null`: a
  plain object also returns inherited members (`constructor` came back as a function, IELTS
  bug-629). Pin it with an inherited-name case (`constructor`, `toString`, `__proto__`).
- Before writing a `nosemgrep` suppression, read the `ci` skill (the FULL `check_id`, on its own
  comment line directly above the statement).

Agent trigger: modifying the middleware, the auth files or the BFF `app/api/` routes runs the
`security-reviewer` agent.

The component's commands (`pnpm typecheck`, `pnpm lint`, `pnpm test`, `pnpm build`, the full
`pnpm quality` gate, `pnpm screenshot`) are the project's `package.json` scripts; the ones the
stop hook runs are `GUARD_STOP_<name>_GATES`.
