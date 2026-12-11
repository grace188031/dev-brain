# Architecture Decision Records

An Architecture Decision Record (ADR) is a short note that records one decision about how
dev-brain is built or consumed: what was decided, why, and what it costs. It is written for a
later reader who asks "why is it like this?" and would otherwise have to guess or undo it.

## Format

One file per decision: `docs/adr/NNNN-short-title.md`, numbered from 0001, never renumbered.

Each record starts with four header lines:

- **Status**: Accepted; Accepted, amended by NNNN; or Superseded by NNNN.
- **Date**: the date the decision was made, YYYY-MM-DD.
- **Decided**: who made it.
- **Replaces**: the record it supersedes, or none.

Then three sections:

- **Context**: the forces at play and the options considered.
- **Decision**: what was chosen, stated as a rule.
- **Consequences**: what gets easier, what gets harder, and what is now ruled out.

Each record names the file that implements or states the decision. Plain prose, short
sentences.

## Rules

- An ADR records a decision already in force. It is never a proposal.
- An accepted ADR's Decision is never rewritten. A changed decision gets a new ADR that names
  the one it replaces in **Replaces**. The old record's Status becomes "Superseded by NNNN", and
  its body is left as it was.
- A decision that changes one part of an accepted record gets a new ADR that names that part in
  **Replaces**. The old record's Status becomes "Accepted, amended by NNNN" (naming the part),
  and its body is left as it was; the rest of it stays in force.
- Typos and broken links may be fixed in place.
- Write one for a choice that is expensive to reverse, or that a later reader would otherwise
  question.

## Index

| Number | Title | Status | Date |
|---|---|---|---|
| [0001](0001-consumers-pin-a-release-commit.md) | Consumers pin a release commit; no auto-update | Accepted | 2026-12-03 |
| [0002](0002-no-stored-credential-no-login.md) | No stored credential, no login by a script | Accepted | 2026-12-01 |
| [0003](0003-plugin-plus-synced-template.md) | Loaded as a plugin, with a synced template only for what a plugin cannot supply | Accepted | 2026-11-30 |
| [0004](0004-lesson-publishing-needs-confirmation.md) | A lesson is published only after its author's confirmation, and reaches consumers only through a reviewed release | Superseded by 0007 | 2026-12-03 |
| [0005](0005-one-planning-workflow.md) | One planning workflow: epics and stories with a linted index | Accepted | 2026-12-05 |
| [0006](0006-one-supported-stack.md) | One supported kind of stack | Accepted | 2026-12-06 |
| [0007](0007-lessons-land-on-staging-and-release-in-reviewed-batches.md) | Lessons land on public staging after automatic checks, and reach main only in a batch the maintainer reviews | Accepted, amended by 0009 | 2026-12-09 |
| [0008](0008-lesson-gate-and-batch-check.md) | The Lesson gate, the batch check and the batch notice | Accepted, amended by 0009 | 2026-12-09 |
| [0009](0009-dev-brain-merges-lesson-prs-itself.md) | dev-brain merges a lesson PR itself once the Lesson gate passes | Accepted | 2026-12-10 |
