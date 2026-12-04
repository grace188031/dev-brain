#!/usr/bin/env bash
# .github/scripts/lint-shell.sh: two shell mistakes that a lesson alone did not
# prevent, found mechanically in every tracked shell script of the repository.
#
# Shipped by the dev-brain plugin (template/.github/scripts/lint-shell.sh) and
# refreshed by its scripts/ci/sync-brain.sh, byte-identical (no keep blocks).
# Run from anywhere inside the repository:
#   bash .github/scripts/lint-shell.sh
# Self-test: .github/scripts/tests/test-lint-shell.sh.
#
# Files: `git ls-files` (tracked only), each regular file named *.sh, plus each
# extensionless file whose first line is a bash or sh shebang (#!/bin/bash,
# #!/bin/sh, #!/usr/bin/env bash, ...). Symbolic links are skipped.
#
# Rules (one `file:line: message` per finding, with the fix to apply):
#   1. In a file that turns on pipefail (a `set ... -o pipefail` or
#      `set -<flags>o pipefail` statement, not a comment): a pipe into grep
#      (also egrep/fgrep) with a quiet flag (-q, -qE, -Eq, -qxF, --quiet,
#      --silent, in any order and with the -e/-- forms). grep exits at the first
#      match, the writer can die of SIGPIPE on input larger than the pipe
#      buffer, and under pipefail the whole pipeline reads as "no match".
#   2. In any shell file: `$(gh api ... || true)` or `$(gh api ... || :)`. gh
#      prints an HTTP error's JSON body on STDOUT and exits non-zero; the
#      substitution throws the exit status away and keeps the error body as if
#      it were the answer.
# Comment lines (first non-blank character `#`) are skipped, and so is the
# text after a ` #` that starts a trailing comment. A deliberate use is allowed
# with a marker on the same line: `# lint-shell: ok <reason>`; the reason is
# required, and a marker with no reason is itself a finding.
#
# Known limits (a mistake guard, not a parser):
#   - a pipeline split across lines (`cmd |` newline `grep -q`) is not seen;
#     a continuation line that starts with `| grep -q` is;
#   - `run:` blocks inside workflow YAML are not scanned (not shell files);
#   - heredoc bodies and quoted strings are read as code, so a heredoc or a
#     string that holds the pattern can give a false positive (use the
#     marker), and `set -o pipefail` inside a string counts as turning it on;
#   - a ` #` inside quotes is taken as the start of a comment, so a finding
#     after it on the same line is missed;
#   - pipefail inherited from a sourced file or the caller is not seen;
#   - grep reached through an alias, a function, `xargs` or `sh -c` is not seen;
#   - backtick substitutions and `|| echo ...` fallbacks for rule 2 are not
#     seen;
#   - a tracked path that contains a newline is skipped.
# Plain bash 3.2 + git + awk; no pipe into `grep -q` in itself.
# Exit 0 = no finding; 1 = findings; 2 = usage error or not a git repository.
set -uo pipefail

case ${1:-} in
  -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
  '') ;;
  *) echo "lint-shell: unknown argument '$1' (usage: lint-shell.sh [-h])" >&2; exit 2 ;;
esac
[ $# -le 1 ] || { echo "lint-shell: too many arguments (usage: lint-shell.sh [-h])" >&2; exit 2; }

ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "lint-shell: not a git repository (run it inside one)" >&2; exit 2; }
cd "$ROOT" || { echo "lint-shell: cannot enter $ROOT" >&2; exit 2; }
TMP=$(mktemp -d "${TMPDIR:-/tmp}/lint-shell.XXXXXX") || { echo "lint-shell: mktemp failed" >&2; exit 2; }
trap 'rm -rf "$TMP"' EXIT
git -c core.quotepath=off ls-files -z > "$TMP/tracked" || { echo "lint-shell: git ls-files failed" >&2; exit 2; }

SHEBANG_RE='^#![[:space:]]*(/usr)?(/local)?/bin/(env[[:space:]]+)?(bash|sh)([[:space:]]|$)'
: > "$TMP/files"
n=0
while IFS= read -r -d '' f; do
  case $f in *$'\n'*) continue ;; esac
  [ -f "$f" ] && [ ! -L "$f" ] || continue
  b=${f##*/}
  case $b in
    *.sh) ;;
    *.*) continue ;;
    *) first=""
       IFS= read -r first < "$f" || [ -n "$first" ] || continue
       [[ $first =~ $SHEBANG_RE ]] || continue ;;
  esac
  printf '%s\n' "$f" >> "$TMP/files"
  n=$((n + 1))
done < "$TMP/tracked"

# The scan: one awk over the file list (read from stdin; each file through
# getline, so no path is ever parsed as an awk option or assignment). Portable
# awk only (BSD awk, mawk, gawk): explicit [ \t], no interval expressions.
awk '
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
# code(s): the line without a trailing comment (from the first " #" or a
# leading "#"); "" for a comment line.
function code(s,   i) {
  if (s ~ /^[ \t]*#/) return ""
  i = index(s, " #"); if (i == 0) i = index(s, "\t#")
  if (i > 0) s = substr(s, 1, i - 1)
  return s
}
function sets_pipefail(c) {
  return c ~ /(^|[;&|({ \t])set[ \t]+([^;&|#]*[ \t])?-[A-Za-z]*o[ \t]+pipefail([ \t;&|)}]|$)/
}
# quiet_grep_after(s): s is the text after a pipe and the grep word; 1 when the
# grep words before the next ; & | ) < > carry a quiet flag.
function quiet_grep_after(s,   cut, w, n, i, j, c, skip, wd) {
  cut = match(s, /[;&|)<>]/); if (cut > 0) s = substr(s, 1, cut - 1)
  n = split(s, w, /[ \t]+/); skip = 0
  for (i = 1; i <= n; i++) {
    wd = w[i]; gsub(/"/, "", wd); gsub(SQ, "", wd)
    if (wd == "") continue
    if (skip) { skip = 0; continue }
    if (wd == "--") return 0
    if (wd == "--quiet" || wd == "--silent") return 1
    if (wd ~ /^--/) { if (wd == "--regexp" || wd == "--file" || wd == "--max-count" || wd == "--context" || wd == "--after-context" || wd == "--before-context") skip = 1; continue }
    if (wd ~ /^-[A-Za-z]+$/) {
      for (j = 2; j <= length(wd); j++) {
        c = substr(wd, j, 1)
        if (c == "q") return 1
        if (index("efmABCdD", c) > 0) { if (j == length(wd)) skip = 1; break }
      }
    }
  }
  return 0
}
# piped_quiet_grep(c): 1 when c holds "| grep" (not "||") with a quiet flag.
function piped_quiet_grep(c,   rest, p, before) {
  rest = c
  while ((p = match(rest, /\|[ \t]*([A-Za-z_][A-Za-z0-9_]*=[^ \t]*[ \t]+)*(command[ \t]+)?[ef]?grep([ \t]|$)/)) > 0) {
    before = (p > 1) ? substr(rest, p - 1, 1) : ""
    if (before != "|" && substr(rest, p + 1, 1) != "|") {
      if (quiet_grep_after(substr(rest, p + RLENGTH))) return 1
    }
    rest = substr(rest, p + 1)
  }
  return 0
}
function gh_or_true(c) {
  return c ~ /\$\([^#]*gh[ \t]+api([ \t].*)?\|\|[ \t]*(true|:)[ \t]*\)/
}
function scan(f,   line, nr, i, c, pf, raw, mk, why) {
  nr = 0; pf = 0
  while ((getline line < f) > 0) { nr++; L[nr] = line; if (sets_pipefail(code(line))) pf = 1 }
  close(f)
  for (i = 1; i <= nr; i++) {
    raw = L[i]; c = code(raw)
    if (c == "") continue
    mk = 0
    if (match(raw, /#[ \t]*lint-shell:[ \t]*ok/)) {
      why = trim(substr(raw, RSTART + RLENGTH))
      if (why == "") { print f ":" i ": a `# lint-shell: ok` marker needs a reason; fix: write why the use is deliberate after `ok`"; found++ }
      else mk = 1
    }
    if (mk) continue
    if (pf && piped_quiet_grep(c)) {
      print f ":" i ": a pipe into a quiet grep (-q/--quiet/--silent) under pipefail: grep exits at the first match, the writer can die of SIGPIPE and the pipeline then reads as no-match; fix: capture first and match a here-string (out=$(cmd); grep -q re <<< \"$out\"), or `case`"
      found++
    }
    if (gh_or_true(c)) {
      print f ":" i ": a gh api call in a command substitution with an || true (or || :) fallback keeps gh'"'"'s stdout (an HTTP error'"'"'s JSON body) and drops its exit status; fix: out=$(gh api ...) || rc=$? and branch on the status (404 = absent, anything else = stop)"
      found++
    }
  }
  for (i = 1; i <= nr; i++) delete L[i]
}
BEGIN { SQ = sprintf("%c", 39) }
{ scan($0) }
END { exit(found > 0 ? 1 : 0) }
' < "$TMP/files" > "$TMP/findings"
rc=$?
cat "$TMP/findings"
case $rc in
  0) echo "lint-shell: $n shell file(s), no findings"; exit 0 ;;
  1) echo "lint-shell: $(wc -l < "$TMP/findings" | tr -d ' ') finding(s) in $n shell file(s)" >&2; exit 1 ;;
  *) echo "lint-shell: the scan failed (awk exit $rc)" >&2; exit 2 ;;
esac
