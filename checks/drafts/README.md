# checks/drafts: draft checks proposed with a lesson

`/dev-brain:promote-lesson` proposes a file here, in its own PR into `main` (the Lesson gate refuses
a lesson PR into `staging` that carries one: a draft is code), when the lesson's
preventing rule is mechanically checkable (a pattern a grep, a lint rule or a short script over a
bounded set of files can find; the command's step 7 gives the criteria). Each draft starts with a
header naming its LESSONS id, what it flags, its known false positives and where it would be
wired (a shell-text pattern becomes a rule in `template/.github/scripts/lint-shell.sh`).

A draft is:

- **unreviewed**: the maintainer reads its PR as a proposal, not as a check;
- **unwired**: nothing in this repository runs it. dev-brain's CI (`.github/workflows/ci.yml`), the
  hooks (`hooks/hooks.json`), the Python test discovery (`scripts/tests/`) and shellcheck (its file
  list names directories, and this is not one of them) never reach this directory;
- **never synced**: `template/sync-brain.manifest` lists files under `template/` only, so no
  consumer receives a draft.

Promoting a draft to a real check is a separate PR: move the logic to where its header says it
would be wired, add tests that are seen red first, and wire it into CI there. Delete the draft in
that PR. A draft nobody promotes can be deleted by any PR; the lesson row keeps "doctrine" or the
rule it names.
