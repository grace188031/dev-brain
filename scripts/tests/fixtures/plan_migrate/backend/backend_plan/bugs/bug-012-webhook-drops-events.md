# bug-012-webhook-drops-events

- **Status**: Done
- **Priority**: P1
- **Effort**: 1h
- **Component**: backend
- **Related Stories**: story-1-2
- **Reported**: 2026-02-03 (prod tester, payment never scored)

## Problem

The webhook dropped events under load.

## Fix

Share one session per request.
