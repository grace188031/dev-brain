#!/usr/bin/env bash
# Self-tests for hooks/on-notify.sh: a macOS banner through osascript, the
# Windows beep through powershell.exe, nothing elsewhere; never blocks and never puts the
# notification payload into a command (AppleScript string injection). uname, osascript and
# powershell.exe are stubs that log their arguments; nothing is shown on screen.
# shellcheck disable=SC2016,SC1091  # check expressions are eval'd later; the lib is sourced by path
. "$(dirname "$0")/lib.sh"

mkdir -p "$TMPROOT/notifybin"
for tool in osascript powershell.exe; do
  cat > "$TMPROOT/notifybin/$tool" <<EOS
#!/usr/bin/env bash
printf '%s' "$tool" >> "\$STUB_CALLS"; for a in "\$@"; do printf ' <%s>' "\$a" >> "\$STUB_CALLS"; done; echo >> "\$STUB_CALLS"
exit \${STUB_EXIT:-0}
EOS
  chmod +x "$TMPROOT/notifybin/$tool"
done
cat > "$TMPROOT/notifybin/uname" <<'EOS'
#!/usr/bin/env bash
echo "${STUB_OS:-Linux}"
EOS
chmod +x "$TMPROOT/notifybin/uname"
export PATH="$TMPROOT/notifybin:$PATH" STUB_CALLS="$TMPROOT/notify-calls"

RC=0
notify() { # <os> [payload]
  : > "$STUB_CALLS"
  RC=0
  printf '%s' "${2:-{\"message\":\"Claude needs your permission\"}}" | STUB_OS="$1" bash "$HOOKS/on-notify.sh" >/dev/null 2>&1 || RC=$?
}
called() { grep -q -- "$1" "$STUB_CALLS"; }
check() { # <name> <ok-expression>
  if eval "$2"; then _record "$1" 0 ""; else _record "$1" 1 "rc=$RC calls=$(tr '\n' ';' < "$STUB_CALLS")"; fi
}

notify Darwin
check "macOS: one osascript call"                          '[ "$RC" -eq 0 ] && [ "$(grep -c "^osascript" "$STUB_CALLS")" -eq 1 ]'
check "macOS: a display notification, not a dialog"        'called "display notification" && ! called "display dialog"'
check "macOS: no PowerShell"                               '! called powershell.exe'

notify Darwin '{"message":"x\" & do shell script \"touch /tmp/pwned\" & \""}'
check "macOS: the payload never reaches osascript"         '[ "$RC" -eq 0 ] && ! called "pwned" && ! called "do shell script"'

STUB_EXIT=1 notify Darwin
check "macOS: a failing osascript still exits 0"           '[ "$RC" -eq 0 ]'

notify MINGW64_NT-10.0
check "Windows (MINGW64): the PowerShell beep"             '[ "$RC" -eq 0 ] && called powershell.exe && ! called osascript'

notify MSYS_NT-10.0
check "Windows (MSYS): the PowerShell beep"                '[ "$RC" -eq 0 ] && called powershell.exe && ! called osascript'

notify CYGWIN_NT-10.0
check "Windows (Cygwin): the PowerShell beep"              '[ "$RC" -eq 0 ] && called powershell.exe && ! called osascript'

notify Linux
check "Linux: nothing is called, exit 0"                   '[ "$RC" -eq 0 ] && [ ! -s "$STUB_CALLS" ]'

summary
