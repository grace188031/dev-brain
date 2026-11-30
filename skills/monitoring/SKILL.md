---
name: monitoring
description: Rules for error-tracker SDK options and logging code in any component (browser-visible env names, release and environment labels, the app_version tag, a vendor logger's own filters). The console, alerting and scanner rules are the consumer's always-on .claude/rules/consoles.md.
paths:
  - "**/sentry*"
  - "**/instrumentation*"
  - "**/next.config.*"
  - "**/*_transport.py"
  - "**/main.py"
  - "plan_sync/*ALERTS*.md"
  - "plan_sync/LOGGING_CONTRACT.md"
---
When wiring or checking error tracking in code (any app, any vendor; the error tracker is
Sentry in the IELTS repo, written here as "the SDK"):
- This skill holds the SDK option and logging code rules and loads with those files. The
  console, alerting, scanner and browser-agent rules are always loaded from the project's
  `.claude/rules/consoles.md`, which sync-brain refreshes.
- **Browser bundles see only public env names.** A Next.js-style bundler inlines `process.env.X`
  into client code only for the public prefix (`NEXT_PUBLIC_*`, or names listed in the config).
  SDK option code shared by browser and server reads the runtime system name first and the public
  twin second (`firstNonEmpty(VERCEL_ENV, NEXT_PUBLIC_VERCEL_ENV)` for example: the browser only
  ever has the twin; the server keeps its runtime truth across a promote), treats an empty export
  as unset, never passes an explicit `release: undefined` (it overrides the SDK's injected
  release), fails the build when the pair diverges, and a test pins the factory slice with the
  browser shape. An SDK whose `environment` is undefined labels every deployment `production`,
  so previews page as production and nothing is symbolicated by release (IELTS bug-616).
- **A vendor SDK's own log line is not in your logs until proven.** Libraries attach handlers and
  filters to their own loggers at import; check `logger.handlers` and `logger.filters` in the
  venv with a live call before writing "the log already shows X" (sentry-sdk's `_DebugFilter`
  drops everything unless `debug` is on).
- **`app_version` tag = package version; `release` stays the git SHA.** Both apps set it at init
  (the frontend from a public env inlined from `package.json`; the backend from the package
  `__version__`). Verify both on the live page via the SDK carrier, comparing `release` by
  equality, never printing it.
- Logs and error events redact secrets, tokens and PII at the transport; the redaction module and
  the scrubber are security paths (the `security-reviewer` agent and the project's
  `docs-impact.json` rows).
