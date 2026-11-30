#!/usr/bin/env bash
# Notification hook: alert the user when Claude needs attention (permission and idle prompts).
#   macOS (Darwin)         -> a Notification Center banner through osascript
#   Windows (MINGW / MSYS) -> the PowerShell console beep
#   anything else          -> nothing (under WSL `uname -s` reads Linux).
# The banner text is FIXED. The notification payload on stdin is never read into a command:
# building an AppleScript string from it would let a crafted message run `do shell script`.
# Best-effort: a failing notifier never blocks; always exits 0.
# Self-test: bash hooks/tests/test-notify.sh

case "$(uname -s 2>/dev/null)" in
  Darwin)
    osascript -e 'display notification "Claude Code needs your attention" with title "Claude Code"' >/dev/null 2>&1 || true
    ;;
  MINGW*|MSYS*|CYGWIN*)
    powershell.exe -NoProfile -Command "[console]::beep(800,200);[console]::beep(600,200)" >/dev/null 2>&1 || true
    ;;
esac
exit 0
