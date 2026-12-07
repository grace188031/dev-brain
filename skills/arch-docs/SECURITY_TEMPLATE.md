<!-- Starter for plan_sync/SECURITY.md (dev-brain arch-docs skill). Copy from the line after the
     ruler and replace every {placeholder}. A control names the file (and line) that enforces
     it; anything with no file is a gap (§3), never a control. -->

---

# Security

**Version:** 0.1
**Last Updated:** {YYYY-MM-DD} ({story id}: {what changed})
**Source of Truth for:** The threat model, the controls in the code, the known gaps, PII and
sub-processors. Paths are relative to `{api app directory}/` unless written in full.

## 1. Threat model

{Each surface the app exposes, the threat to it, and the control in §2 that handles it.}

| Surface | Threat | Where it is handled |
|---|---|---|
| {surface} | {threat} | §2.{n} |

## 2. Controls

### 2.1 {Control name}

{What the code enforces, with the file and line; one subsection per control.}

## 3. Gaps (not controls)

{What is not enforced yet, and the story or issue that owns it.}

## 4. PII and retention

{Each kind of personal data, where it is stored, and how long it is kept.}

| Data | Where | Retention |
|---|---|---|
| {data} | {store} | {period or setting} |

## 5. Sub-processors

{Each vendor that receives data, when, and what it receives.}

| Vendor | When | Data sent |
|---|---|---|
| {vendor} | {condition} | {data} |
