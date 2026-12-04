#!/usr/bin/env bash
# .github/scripts/lint-shell.sh: two shell mistakes that a lesson alone did not
# prevent, found mechanically in every tracked shell script of the repository.
#
# Shipped by the dev-brain plugin (template/.github/scripts/lint-shell.sh) and
# refreshed by its scripts/ci/sync-brain.sh, byte-identical (no keep blocks).
# Locked Core's Guard self-tests job runs it on EVERY pull request (an
# unconditional step whose failure turns the required Locked Core Check red);
# dev-brain's own CI runs it on the plugin. Run from anywhere inside the
# repository:
#   bash .github/scripts/lint-shell.sh
# Self-test: .github/scripts/tests/test-lint-shell.sh.
#
# Files: `git ls-files` (tracked only), each regular file named *.sh or *.bash,
# plus each extensionless file whose first line is a shebang whose interpreter
# is sh, bash, dash, ksh or zsh, by any path or through env (#!/bin/sh,
# #!/opt/homebrew/bin/bash, #!/usr/bin/env bash, #!/usr/bin/env -S bash -e).
# Symbolic links are skipped. Every listed file must be scanned: a count that
# differs (an unreadable file) is exit 2, never "no findings".
#
# Rules (one `file:line: message` per finding, with the fix to apply):
#   1. In a file that turns on pipefail (a `set ... -o pipefail`,
#      `set -<flags>o pipefail`, `shopt -so pipefail` or `shopt -s -o pipefail`
#      statement, not a comment): a pipe (`|` or `|&`) into grep with a quiet
#      flag (-q, -qE, -Eq, -qxF, -qm1, --quiet, --silent, in any order and with
#      the -e/-- forms). Also caught: egrep/fgrep/zgrep (and zegrep, zfgrep,
#      bzgrep, xzgrep), a path (`/usr/bin/grep`), a backslash or quotes
#      (`\grep`, `"grep"`), a wrapper (`env`, `sudo`, `command`, `nice`,
#      `nohup`, `time`, `exec`, `stdbuf`, `busybox` with option words only,
#      `timeout <duration>`), `VAR=value` prefixes, a group or keyword
#      (`| { grep -q x; }`, `| (grep -q x)`, `| ! grep`, `| if grep`,
#      `| while grep`), `ggrep`, and the abbreviations of --quiet/--silent
#      (`--quie`). `set -o "pipefail"` (quoted) counts. grep exits at the first
#      match, the writer can die of SIGPIPE on input larger than the pipe
#      buffer, and under pipefail the whole pipeline reads as "no match".
#   2. In any shell file: a `$( ... )` whose command is `gh [global flags] api`
#      and whose exit status is thrown away: `$(gh api ... || true)`,
#      `$(gh api ... || :)`, or an assignment followed by `|| true` / `|| :`
#      (`v=$(gh api ...) || true`, `v="$(gh api ...)" || true`, redirects such
#      as `2>/dev/null` before the `||` allowed). A nested `$( )`, quoted or
#      not, inside the gh call is skipped whole. gh prints an
#      HTTP error's JSON body on STDOUT and exits non-zero, so the error body
#      is kept as if it were the answer.
# A trailing CR (a file with CRLF line endings) is stripped from each line
# before anything is matched: the shebang, pipefail, the marker and both rules.
# A line longer than 20,000 characters is not parsed: it is reported as a
# finding of its own ("line too long to lint"), so it never hides a finding
# silently. Split it, or cover it with a `# lint-shell: ok <reason>` marker on
# the line DIRECTLY ABOVE it, alone on that line or trailing it (for a heredoc
# opener, so an embedded blob's data stays unchanged). A marker on the long
# line itself is not read. A long line whose first non-blank character is `#`
# is a comment and is skipped. A long code line that contains `pipefail`
# anywhere (a fixed-string search) turns rule 1 on for its file, covered or not.
# Lines that end in `\` are joined with the next before the rules run (the
# finding names the first line); a line too long to lint is never joined.
# Comment lines are skipped, and so is a
# trailing comment (a `#` at the start of a word, outside quotes). A deliberate
# use is allowed with a marker on the same line (or any joined line):
# `# lint-shell: ok <reason>`; the reason is required, and a marker with no
# reason, or any other `# lint-shell:` comment (`okay`, `ok:`), is itself a
# finding.
#
# Known limits (a mistake guard, not a parser):
#   - a pipeline split across lines WITHOUT a trailing `\` (`cmd |` newline
#     `grep -q`) is not seen, nor a `$(` that spans lines without `\`;
#   - `run:` blocks inside workflow YAML are not scanned (not shell files);
#   - heredoc bodies and quoted strings are read as code, so a heredoc or a
#     string that holds the pattern can give a false positive (use the
#     marker), and `set -o pipefail` inside a string counts as turning it on;
#   - pipefail inherited from a sourced file or the caller is not seen;
#   - on a line too long to lint, the word `pipefail` anywhere (a string or
#     a heredoc blob included) turns rule 1 on for the file, which can give a
#     false positive later in it (use the marker there); a pipe into a quiet
#     grep ON that long line is never seen (the line is a finding, or the
#     marker above it says it was looked at);
#   - grep reached through an alias, a function, `xargs`, `sh -c`, or a wrapper
#     whose option takes a separate value (`sudo -u root grep -q`) is not seen;
#   - backtick substitutions and `|| echo ...` fallbacks for rule 2 are not
#     seen;
#   - files with another extension (.ksh, .zsh, .cgi) are not scanned even
#     with a shell shebang;
#   - a tracked path that contains a newline is skipped.
# Plain bash 3.2 + git + awk; no pipe into `grep -q` in itself.
# Exit 0 = no finding; 1 = findings; 2 = usage error, not a git repository, or
# a listed file that could not be scanned.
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

# A shell shebang: any path to sh/bash/dash/ksh/zsh, or env (with options) and one.
SHEBANG_RE='^#![[:space:]]*([^[:space:]]*/)?(env([[:space:]]+-[^[:space:]]*)*[[:space:]]+([^[:space:]]*/)?)?(sh|bash|dash|ksh|zsh)([[:space:]]|$)'
: > "$TMP/files"
n=0
while IFS= read -r -d '' f; do
  case $f in *$'\n'*) continue ;; esac
  [ -f "$f" ] && [ ! -L "$f" ] || continue
  b=${f##*/}
  case $b in
    *.sh|*.bash) ;;
    *.*) continue ;;
    *) first=""
       IFS= read -r first < "$f" || [ -n "$first" ] || continue
       first=${first%$'\r'}
       [[ $first =~ $SHEBANG_RE ]] || continue ;;
  esac
  # ./ prefix: a file named `-` (or anything awk could take for stdin) is
  # opened as a path; stripped again when a finding is printed.
  printf './%s\n' "$f" >> "$TMP/files"
  n=$((n + 1))
done < "$TMP/tracked"

# The scan: one awk over the file list (read from stdin; each file through
# getline, so no path is ever parsed as an awk option or assignment). Portable
# awk only (BSD awk, mawk, gawk): explicit [ \t], no interval expressions. The
# number of files actually read goes to $TMP/scanned.
awk -v countfile="$TMP/scanned" '
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
# code(s): s without its comment: from the first `#` that starts a word
# (line start or after a blank, ; & | ( )) outside quotes. "" for a comment line.
# An ANSI-C string (dollar, single quote, ...) ends at an unescaped single
# quote; a backslash-escaped one does not end it.
function code(s,   i, c, sq, dq, an, prev) {
  sq = 0; dq = 0; an = 0; prev = " "
  for (i = 1; i <= length(s); i++) {
    c = substr(s, i, 1)
    if (an) { if (c == "\\") i++; else if (c == SQ) an = 0 }
    else if (sq) { if (c == SQ) sq = 0 }
    else if (dq) { if (c == "\\") i++; else if (c == "\"") dq = 0 }
    else if (c == "\\") i++
    else if (c == "$" && substr(s, i + 1, 1) == SQ) { an = 1; i++ }
    else if (c == SQ) sq = 1
    else if (c == "\"") dq = 1
    else if (c == "#" && prev ~ /[ \t;&|()]/) return substr(s, 1, i - 1)
    prev = c
  }
  return s
}
function sets_pipefail(c) {
  return c ~ PIPEFAIL_RE
}
# unquoted_cut(s): s up to the first ; & | ) < > outside quotes.
function unquoted_cut(s,   i, c, sq, dq) {
  sq = 0; dq = 0
  for (i = 1; i <= length(s); i++) {
    c = substr(s, i, 1)
    if (sq) { if (c == SQ) sq = 0; continue }
    if (dq) { if (c == "\\") i++; else if (c == "\"") dq = 0; continue }
    if (c == "\\") { i++; continue }
    if (c == SQ) { sq = 1; continue }
    if (c == "\"") { dq = 1; continue }
    if (index(";&|)<>", c) > 0) return substr(s, 1, i - 1)
  }
  return s
}
# quiet_grep_after(s): s is the text after the grep word; 1 when the grep words
# before the next unquoted ; & | ) < > carry a quiet flag.
function quiet_grep_after(s,   w, n, i, j, c, skip, wd) {
  s = unquoted_cut(s)
  n = split(s, w, /[ \t]+/); skip = 0
  for (i = 1; i <= n; i++) {
    wd = w[i]; gsub(/"/, "", wd); gsub(SQ, "", wd)
    if (wd == "") continue
    if (skip) { skip = 0; continue }
    if (wd == "--") return 0
    # --quiet / --silent and their unambiguous abbreviations (GNU grep accepts them).
    if (wd ~ /^--q(u(i(et?)?)?)?$/ || wd ~ /^--si(l(e(nt?)?)?)?$/) return 1
    if (wd ~ /^--/) { if (wd == "--regexp" || wd == "--file" || wd == "--max-count" || wd == "--context" || wd == "--after-context" || wd == "--before-context") skip = 1; continue }
    if (wd ~ /^-[A-Za-z0-9]+$/) {
      for (j = 2; j <= length(wd); j++) {
        c = substr(wd, j, 1)
        if (c == "q") return 1
        if (index("efmABCdD", c) > 0) { if (j == length(wd)) skip = 1; break }
      }
    }
  }
  return 0
}
# piped_quiet_grep(c): 1 when c holds a pipe (| or |&, not ||) into a quiet grep.
function piped_quiet_grep(c,   rest, p, before) {
  rest = c
  while ((p = match(rest, GREP_AFTER_PIPE)) > 0) {
    before = (p > 1) ? substr(rest, p - 1, 1) : ""
    if (before != "|" && substr(rest, p + 1, 1) != "|") {
      if (quiet_grep_after(substr(rest, p + RLENGTH))) return 1
    }
    rest = substr(rest, p + 1)
  }
  return 0
}
# subst_end(s, i): s has "$(" at i; the index of its matching ")" (quotes and
# nesting respected: a nested $( ), quoted or not, is skipped whole by a
# recursive call, so its own quotes and parentheses never leak out), or 0
# when it does not close on this logical line.
function subst_end(s, i,   j, c, depth, sq, dq, e) {
  depth = 1; sq = 0; dq = 0
  for (j = i + 2; j <= length(s); j++) {
    c = substr(s, j, 1)
    if (sq) { if (c == SQ) sq = 0; continue }
    if (c == "\\") { j++; continue }
    if (c == "$" && substr(s, j + 1, 1) == "(") { e = subst_end(s, j); if (e == 0) return 0; j = e; continue }
    if (dq) { if (c == "\"") dq = 0; continue }
    if (c == SQ) sq = 1
    else if (c == "\"") dq = 1
    else if (c == "(") depth++
    else if (c == ")") { depth--; if (depth == 0) return j }
  }
  return 0
}
# gh_status_dropped(c): 1 when a $( gh ... api ... ) drops gh'"'"'s exit status.
# The `||` after the substitution counts only for an assignment (v=$(...) or
# v="$(...)", redirects allowed before the ||): as an argument (foo "$(...)")
# the status is lost anyway and the || belongs to foo.
function gh_status_dropped(c,   i, e, body, after, pre) {
  for (i = 1; i < length(c); i++) {
    if (substr(c, i, 2) != "$(") continue
    e = subst_end(c, i)
    if (e == 0) continue
    body = substr(c, i + 2, e - i - 2)
    if (body !~ GH_API) continue
    if (body ~ /\|\|[ \t]*(true|:)[ \t]*$/) return 1
    pre = substr(c, 1, i - 1); after = substr(c, e + 1)
    if (pre ~ /[A-Za-z0-9_]=$/ && after ~ DROPPED_AFTER) return 1
    if (pre ~ /[A-Za-z0-9_]="$/ && substr(after, 1, 1) == "\"" && substr(after, 2) ~ DROPPED_AFTER) return 1
  }
  return 0
}
function report(msg) { print F ":" START ": " msg; found++ }
# lead_hash(s): 1 when the first non-blank character of s is `#` (a comment line);
# reads only the leading blanks, never the whole of a long line.
function lead_hash(s,   j, c) {
  for (j = 1; ; j++) {
    c = substr(s, j, 1)
    if (c != " " && c != "\t") return (c == "#")
  }
}
# marked_above(i): 1 when line i-1 (itself short enough to lint) carries a valid
# `# lint-shell: ok <reason>` in its comment part, alone or trailing (a heredoc
# opener); that marker covers a line too long to lint directly below it.
function marked_above(i,   p, c) {
  if (i < 2 || ((i - 1) in LONG)) return 0
  p = L[i - 1]; c = code(p)
  return match(substr(p, length(c) + 1), /#[ \t]*lint-shell:[ \t]*ok[ \t]+[^ \t]/) > 0
}
function scan(f,   line, nr, i, c, pf, raw, ok, why, k, rc, logical, mk, bad, cl) {
  nr = 0; pf = 0
  while ((rc = (getline line < f)) > 0) {
    nr++
    # A CRLF file: the CR is not part of the line (pipefail, the marker, both rules).
    if (substr(line, length(line)) == CR) line = substr(line, 1, length(line) - 1)
    L[nr] = line
    # A line over MAXLEN is never parsed (the parse is quadratic in some awks);
    # it is a finding of its own below, so it cannot hide one silently. A long
    # comment line is skipped like any comment. A long code line that holds
    # `pipefail` anywhere (a fixed-string search, no regex over the line) turns
    # rule 1 on for the file, whether or not a marker covers the line.
    if (length(line) > MAXLEN) {
      LONG[nr] = 1
      if (lead_hash(line)) LONGC[nr] = 1
      else if (index(line, "pipefail") > 0) pf = 1
      continue
    }
    if (sets_pipefail(code(line))) pf = 1
  }
  if (rc < 0) { print "lint-shell: cannot read " f > "/dev/stderr"; return }
  close(f)
  scanned++
  F = substr(f, 3)
  for (i = 1; i <= nr; i++) {
    START = i; raw = L[i]
    if (i in LONG) {
      if (!(i in LONGC) && !marked_above(i))
        report("line too long to lint (over " MAXLEN " characters), so neither rule was checked on it; fix: split it, or put `# lint-shell: ok <reason>` alone on the line directly above it (or at the end of that line, for a heredoc opener)")
      continue
    }
    logical = code(raw); mk = 0; bad = 0
    # Join `\`-continued lines (the code part of each); never a line too long to lint.
    comments = substr(raw, length(logical) + 1)
    k = i
    while (logical ~ /\\$/ && k < nr && !((k + 1) in LONG)) {
      k++; cl = code(L[k]); comments = comments "\n" substr(L[k], length(cl) + 1)
      sub(/\\$/, "", logical); logical = logical " " cl
    }
    if (trim(logical) == "") { i = k; continue }
    # Markers: a `# lint-shell:` in the comment part of the (joined) lines.
    rest = comments
    while (match(rest, /#[ \t]*lint-shell:/)) {
      rest = substr(rest, RSTART + RLENGTH)
      why = rest; sub(/\n.*/, "", why)
      if (match(why, /^[ \t]*ok[ \t]+/) && trim(substr(why, RLENGTH + 1)) != "") mk = 1
      else bad = 1
    }
    if (bad && !mk) report("a `# lint-shell:` comment must read `# lint-shell: ok <reason>` (ok, a blank, then why the use is deliberate); fix: write the reason, or remove the comment")
    if (!mk) {
      if (pf && piped_quiet_grep(logical))
        report("a pipe into a quiet grep (-q/--quiet/--silent) under pipefail: grep exits at the first match, the writer can die of SIGPIPE and the pipeline then reads as no-match; fix: capture first and match a here-string (out=$(cmd); grep -q re <<< \"$out\"), or `case`")
      if (gh_status_dropped(logical))
        report("a gh api call in a command substitution whose exit status is dropped (|| true or || :, inside or right after it) keeps gh'"'"'s stdout (an HTTP error'"'"'s JSON body) as the answer; fix: out=$(gh api ...) || rc=$? and branch on the status (404 = absent, anything else = stop)")
    }
    i = k
  }
  for (i = 1; i <= nr; i++) { delete L[i]; if (i in LONG) delete LONG[i]; if (i in LONGC) delete LONGC[i] }
}
BEGIN {
  SQ = sprintf("%c", 39)
  CR = sprintf("%c", 13)
  MAXLEN = 20000
  # After the pipe: groups, `!`, if/while/until; VAR=value; wrappers (option
  # words only; timeout with its duration); a path, backslash or quotes; the
  # grep family (z, bz, xz, g prefixes; e, f).
  PRE = "([{(!][ \t]*|(if|while|until)[ \t]+)"
  ASSIGN = "([A-Za-z_][A-Za-z0-9_]*=[^ \t]*[ \t]+)"
  WRAP = "((env|sudo|command|nice|nohup|time|exec|stdbuf|busybox)([ \t]+-[^ \t]*)*[ \t]+|timeout([ \t]+-[^ \t]*)*[ \t]+[0-9.]+[smhd]?[ \t]+)"
  GREP_AFTER_PIPE = "\\|&?[ \t]*" PRE "*" ASSIGN "*" WRAP "*" ASSIGN "*" "[\\\\\"" SQ "]?([^ \t|;&()\"" SQ "]*/)?(z|bz|xz|g)?[ef]?grep[\"" SQ "]?([ \t]|$)"
  PIPEFAIL_RE = "(^|[;&|({ \t])(set|shopt)[ \t]+([^;&|#]*[ \t])?-[A-Za-z]*o[A-Za-z]*[ \t]+[\"" SQ "]?pipefail[\"" SQ "]?([ \t;&|)}]|$)"
  DROPPED_AFTER = "^([ \t]*[0-9]*(>>?|<)&?[ \t]*[^ \t;&|<>]+)*[ \t]*\\|\\|[ \t]*(true|:)([ \t;&|)}]|$)"
  GH_API = "(^|[;&|({ \t])gh([ \t]+-[^ \t]*([ \t]+[^- \t][^ \t]*)?)*[ \t]+api([ \t]|$)"
}
{ scan($0) }
END { print scanned + 0 > countfile; exit(found > 0 ? 1 : 0) }
' < "$TMP/files" > "$TMP/findings"
rc=$?
cat "$TMP/findings"
scanned=$(cat "$TMP/scanned" 2>/dev/null || echo 0)
if [ "$rc" -gt 1 ] || [ "$scanned" != "$n" ]; then
  echo "lint-shell: the scan failed (awk exit $rc; $scanned of $n listed shell file(s) read)" >&2
  exit 2
fi
case $rc in
  0) echo "lint-shell: $n shell file(s), no findings"; exit 0 ;;
  *) echo "lint-shell: $(wc -l < "$TMP/findings" | tr -d ' ') finding(s) in $n shell file(s)" >&2; exit 1 ;;
esac
