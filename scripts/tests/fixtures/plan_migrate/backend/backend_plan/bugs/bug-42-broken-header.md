# Bug 42: Broken header block

> **Cross-Plan ID**: FE-bug-42
> **Status**: Open

**Severity:** P1 (a signed-in user stalls unless they
complete a claim they never see)
**Component:** frontend
Risk Level: High (deletes user data)
Owner: Developer
Business Impact: High - users stall
**Found:** 2026-08-31, beta tester: after finishing a
full test the page still asked for an email.
⚠ Payments path: approval needed before the fix.

Intro prose the header must keep: see the notes below.

> **Findings**:
> - There is NO single signal: each scorer
>   has its own predicate.

**Free config (correct values):**
- one

- **Conflict A**: rows cascade

**HARD RULES: never a band score.**

Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. Padding line that pushes the header region past four thousand characters. 
Target Version: v9

## Symptom

The test sat COMPLETED.
