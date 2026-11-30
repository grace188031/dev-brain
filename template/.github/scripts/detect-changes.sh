#!/usr/bin/env bash
# story-58-9: decides whether a path-scoped CI gate applies to a pull request.
#
#   detect-changes.sh <regex> <base-ref>   diff origin/<base-ref>...HEAD
#   detect-changes.sh <regex>              read the path list from stdin (tests)
#
# Prints `true` when any changed path matches <regex> (ERE), `false` when none
# does. Exits 2 on a diff or grep error: the caller's `changes` job then FAILS
# and every gate runs (the workflows' `if:` fails toward running).
#
# Why each detail is here (story-58-9 security review on PR #1829):
# - No `printf | grep -q` under pipefail: grep -q exits on the first match, the
#   writer gets SIGPIPE (141) on a list over the 64 KB pipe buffer, pipefail
#   turns the match into "no match" and every gate skipped green. The match
#   runs on a here-string and its exit code is read explicitly (0/1/other).
# - `--no-renames`: a move lists BOTH the old and the new path, so moving a
#   file out of backend/ still counts as a backend change.
# - `core.quotepath=off`: git otherwise prints a non-ASCII path quoted and
#   octal-escaped ("backend/\303\251.py"), which no `^backend/` regex matches.
# This file is in both workflows' regexes, so changing it runs every gate.
set -uo pipefail

RE="${1:?usage: detect-changes.sh <regex> [base-ref]}"

if [ "$#" -ge 2 ]; then
  BASE_REF="$2"
  if ! CHANGED=$(git -c core.quotepath=off diff --no-renames --name-only "origin/$BASE_REF...HEAD"); then
    echo "::error::Could not diff against origin/$BASE_REF - the gates will run." >&2
    exit 2
  fi
else
  CHANGED=$(cat)
fi

grep -qE -- "$RE" <<<"$CHANGED"
rc=$?
case "$rc" in
  0) echo true ;;
  1) echo false ;;
  *)
    echo "::error::grep failed (rc=$rc) on the change list - the gates will run." >&2
    exit 2
    ;;
esac
