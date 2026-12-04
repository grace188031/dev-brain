#!/usr/bin/env bash
# .github/scripts/tests/test-lint-shell.sh: self-test of .github/scripts/lint-shell.sh.
# Builds throwaway git repositories with positive and negative cases for each
# rule, the `# lint-shell: ok <reason>` marker, comments, a file without
# pipefail, shebang detection and a path with spaces. No network.
# Shipped by the dev-brain plugin and synced byte-identical.
# Needs bash 3.2+, git, awk. Exit 0 = every case passed. LINT_SHELL=<path>
# tests another copy.
# The fixtures are literal shell text in single quotes, never expanded here:
# shellcheck disable=SC2016
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
LINT=${LINT_SHELL:-$HERE/../lint-shell.sh}
case $LINT in /*) ;; *) LINT="$PWD/$LINT" ;; esac
WORK=$(mktemp -d "${TMPDIR:-/tmp}/test-lint-shell.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
PASS=0; FAILS=0
check() {  # check <name> <expected> <got>
  if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); printf 'PASS  %s\n' "$1"
  else FAILS=$((FAILS + 1)); printf 'FAIL  %s: expected [%s] got [%s]\n' "$1" "$2" "$3"; fi
}
g() { git -C "$R" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
new_repo() {  # new_repo <name>: sets R, an empty git repository
  R="$WORK/$1"; mkdir -p "$R"; git init -q "$R"
}
# put <path> <content>: writes a file in R and stages it. The content is printf
# %b text with `@` for every `|`, so this file's own source never holds the
# patterns it feeds the lint (the lint runs on this file in every consumer).
put() {
  mkdir -p "$(dirname "$R/$1")"
  printf '%b' "$2" | tr '@' '|' > "$R/$1"
  g add -- "$1"
}
lint() {  # lint [args...]: runs the lint inside R; sets OUT and RC
  OUT=$(cd "$R" && bash "$LINT" "$@" 2>&1); RC=$?
}
# hits <file:line>: 1 when OUT has a finding at exactly that place, else 0.
hits() { M=$(grep -cF -- "$1: " <<< "$OUT"); echo "${M:-0}"; }
PF='#!/usr/bin/env bash\nset -euo pipefail\n'

# ---- Rule 1: a pipe into a quiet grep, in a file that turns on pipefail -------
new_repo r1
put pos.sh "$PF"'printf x @ grep -q x\n'"printf x @ grep -qE 'x'\n"'printf x @ grep -Eq x\n'"printf x @ grep -qxF -- x\n"'printf x @ grep --quiet x\n'"printf x @ grep --silent x\n"'printf x @ egrep -q x\n'"printf x @ fgrep -q x\n"'printf x@grep -q x\n'"printf x @ grep -E -q 'x'\n"'printf x @ grep -e x -q\n'"printf x @ LC_ALL=C grep -q x\n"'printf x @ command grep -sq x\n'"printf x @ grep -i -- -q\n"
lint
check "rule 1: the lint exits 1 on findings" 1 "$RC"
for n in 3 4 5 6 7 8 9 10 11 12 13 14 15; do
  check "rule 1: positive at pos.sh:$n" 1 "$(hits "pos.sh:$n")"
done
check "rule 1: the -- form stops option parsing (pos.sh:16, pattern '-q')" 0 "$(hits "pos.sh:16")"
check "rule 1: the finding names the fix" yes "$(grep -qF 'fix: capture first' <<< "$OUT" && echo yes || echo no)"

new_repo r1neg
put neg.sh "$PF"'v=$(printf x)\ngrep -q x <<< "$v"\n'"printf x @ grep -E x\n"'printf x @ grep -c x\n'"false @@ grep -q x file\n"'printf x @ grep -e -q\n'"printf x @ grep -E 'a@b'\n"'grep -q x file @ cat\n'"printf x @ grepx -q\n"
lint
check "rule 1 negatives: exit 0" 0 "$RC"
check "rule 1 negatives: no finding" 0 "$(grep -c '^neg.sh:' <<< "$OUT")"

# ---- Rule 1: other spellings of the same pipe ------------------------------------
new_repo r1b
put more.sh "$PF"'printf x @ /usr/bin/grep -q x\nprintf x @ \\grep -q x\nprintf x @ "grep" -q x\nprintf x @ env grep -q x\nprintf x @ sudo grep -q foo\nprintf x @ grep -qm1 x\nprintf x @ grep -E "a@b" -q\nprintf x @& grep -q x\nprintf x @ { grep -q x; }\nprintf x @ (grep -q x)\nprintf x @ zgrep -q x\nprintf x @ grep -E "a #b" -q\nprintf x @\\\ngrep -q x\n'
lint
n=3
for what in "a path (/usr/bin/grep)" "a backslash (\\grep)" "quotes (\"grep\")" "env grep" "sudo grep" \
            "digits in bundled flags (-qm1)" "a quoted pipe before -q" "a pipe-and (&) into grep" "a { } group" "a ( ) subshell" \
            "zgrep" "a quoted # before -q" "a pipe continued with a trailing backslash"; do
  check "rule 1: $what (more.sh:$n)" 1 "$(hits "more.sh:$n")"
  n=$((n + 1))
done

# pipefail variants and a file that never turns it on
new_repo pf
put a.sh '#!/bin/bash\nset -o errexit -o pipefail\nprintf x @ grep -q x\n'
put b.sh '#!/bin/bash\nset -eu\nprintf x @ grep -q x\n'
put c.sh '#!/bin/bash\n# set -o pipefail is not used here\nprintf x @ grep -q x\n'
put d.sh '#!/bin/bash\nf() { set -o pipefail; }\nprintf x @ grep -q x\n'
put e.sh '#!/bin/bash\nshopt -so pipefail\nprintf x @ grep -q x\n'
put f.sh '#!/bin/bash\nshopt -s -o pipefail\nprintf x @ grep -q x\n'
lint
check "pipefail via set -o errexit -o pipefail: finding" 1 "$(hits a.sh:3)"
check "a file without pipefail: no rule-1 finding" 0 "$(hits b.sh:3)"
check "pipefail only in a comment: no rule-1 finding" 0 "$(hits c.sh:3)"
check "pipefail inside a { } function body: finding" 1 "$(hits d.sh:3)"
check "pipefail via shopt -so pipefail: finding" 1 "$(hits e.sh:3)"
check "pipefail via shopt -s -o pipefail: finding" 1 "$(hits f.sh:3)"

# ---- Rule 2: $(gh api ... || true) / || : in any shell file --------------------
new_repo r2
put pos.sh '#!/bin/bash\nout=$(gh api repos/o/r @@ true)\nout=$(gh api repos/o/r 2>/dev/null @@ :)\nout=$(gh api repos/o/r --jq '"'"'.[] @ select(.a)'"'"' @@ true)\nx="$(cd d && gh api repos/o/r@@true)"\nv=$(gh api repos/o/r) @@ true\nv=$(gh --hostname h api repos/o/r @@ true)\nout=$(gh api repos/o/r \\\n  --jq .a @@ true)\nv=$(gh api r) @@ :\n'
put neg.sh '#!/bin/bash\nout=$(gh api repos/o/r) @@ rc=$?\nout=$(gh pr view 1 @@ true)\nx=$(gh api a); y=$(other @@ true)\nout=$(gh pr list --search api @@ true)\n'
lint
check "rule 2 (no pipefail needed): exit 1" 1 "$RC"
for n in 2 3 4 5 6 7 8 10; do
  check "rule 2: positive at pos.sh:$n" 1 "$(hits "pos.sh:$n")"
done
check "rule 2: the continuation line is reported once, at its first line" 0 "$(hits "pos.sh:9")"
check "rule 2 negatives (incl. x=\$(gh api a); y=\$(other || true)): no finding in neg.sh" 0 "$(grep -c '^neg.sh:' <<< "$OUT")"

# ---- Comments and the marker ---------------------------------------------------
new_repo mk
put m.sh "$PF"'# printf x @ grep -q x\n  # out=$(gh api repos/o/r @@ true)\nprintf x @ grep -q x # lint-shell: ok the pipe is the thing under test\nprintf x @ grep -q x # lint-shell: ok\nprintf x @ grep -q x #lint-shell:ok   \nout=$(gh api r @@ true) # lint-shell: ok a seen-red replay\nprintf x @ grep -q x # other comment\nprintf x @ grep -q x # lint-shell: okay\nprintf x @ \\\n  grep -q x # lint-shell: ok a continued line\n'
lint
check "a comment line is skipped (rule 1)" 0 "$(hits m.sh:3)"
check "an indented comment line is skipped (rule 2)" 0 "$(hits m.sh:4)"
check "a marker with a reason allows the line" 0 "$(hits m.sh:5)"
check "a marker with no reason is a finding" 1 "$(grep -c '^m.sh:6: a `# lint-shell:` comment must read' <<< "$OUT")"
check "... and does not allow the line" 1 "$(grep -c '^m.sh:6: a pipe into a quiet grep' <<< "$OUT")"
check "a marker of blanks only is a finding" 1 "$(grep -c '^m.sh:7: a `# lint-shell:` comment must read' <<< "$OUT")"
check "a marker with a reason allows a rule-2 line" 0 "$(hits m.sh:8)"
check "another trailing comment does not allow the line" 1 "$(hits m.sh:9)"
check "'# lint-shell: okay' is a finding (no blank after ok)" 1 "$(grep -c '^m.sh:10: a `# lint-shell:` comment must read' <<< "$OUT")"
check "... and does not allow the line" 1 "$(grep -c '^m.sh:10: a pipe into a quiet grep' <<< "$OUT")"
check "a marker on a continued line allows the joined line" 0 "$(hits m.sh:11)"

# ---- Which files: *.sh, extensionless bash/sh shebangs, tracked only -----------
new_repo files
put tool "$PF"'printf x @ grep -q x\n'
put tool-sh '#!/bin/sh\nset -o pipefail\nprintf x @ grep -q x\n'
put tool-env-sh '#!/usr/bin/env sh\nset -o pipefail\nprintf x @ grep -q x\n'
put py '#!/usr/bin/env python3\n# set -o pipefail\nx = "printf x @ grep -q x"\n'
put notes.txt "$PF"'printf x @ grep -q x\n'
put ci.yml "$PF"'printf x @ grep -q x\n'
put "dir with space/a b.sh" "$PF"'printf x @ grep -q x\n'
put x.bash "$PF"'printf x @ grep -q x\n'
put brew '#!/opt/homebrew/bin/bash\nset -o pipefail\nprintf x @ grep -q x\n'
put envs '#!/usr/bin/env -S bash -e\nset -o pipefail\nprintf x @ grep -q x\n'
put zz '#!/bin/zsh\nset -o pipefail\nprintf x @ grep -q x\n'
printf '%b' "$PF"'printf x @ grep -q x\n' | tr '@' '|' > "$R/untracked.sh"
lint
check "an extensionless bash-shebang file is scanned" 1 "$(hits tool:3)"
check "an extensionless #!/bin/sh file is scanned" 1 "$(hits tool-sh:3)"
check "an extensionless #!/usr/bin/env sh file is scanned" 1 "$(hits tool-env-sh:3)"
check "a python-shebang file is not scanned" 0 "$(grep -c '^py:' <<< "$OUT")"
check "a .txt file is not scanned" 0 "$(grep -c '^notes.txt:' <<< "$OUT")"
check "a .yml file is not scanned" 0 "$(grep -c '^ci.yml:' <<< "$OUT")"
check "a path with spaces is scanned and named whole" 1 "$(hits 'dir with space/a b.sh:3')"
check "an untracked file is not scanned" 0 "$(grep -c '^untracked.sh:' <<< "$OUT")"
check "a *.bash file is scanned" 1 "$(hits x.bash:3)"
check "a #!/opt/homebrew/bin/bash file is scanned" 1 "$(hits brew:3)"
check "a #!/usr/bin/env -S bash -e file is scanned" 1 "$(hits envs:3)"
check "a #!/bin/zsh file is scanned" 1 "$(hits zz:3)"
check "the summary counts the shell files" 1 "$(grep -c 'in 8 shell file(s)' <<< "$OUT")"
# run from a subdirectory: paths are still repository-relative
OUT=$(cd "$R/dir with space" && bash "$LINT" 2>&1); RC=$?
check "from a subdirectory: same findings, repository-relative paths" 1 "$(hits 'dir with space/a b.sh:3')"

# ---- Verifier round: rule 2 assignment forms, nesting; rule 1 wrappers -----
new_repo v2
put pos.sh '#!/bin/bash\nv="$(gh api x)" @@ true\nv=$(gh api x) 2>/dev/null @@ true\nv=$(gh api "repos/$(basename "$PWD")/pulls" @@ true)\nlocal v="$(gh api x)" 2>&1 @@ :\n'
put neg.sh '#!/bin/bash\nfoo "$(gh api a)" @@ true\nv="$(gh api x)" @@ rc=$?\nv=$(gh api "repos/$(basename "$PWD")/pulls") @@ rc=$?\n'
lint
for n in 2 3 4 5; do
  check "rule 2 (verifier): positive at pos.sh:$n" 1 "$(hits "pos.sh:$n")"
done
check "rule 2 (verifier) negatives: an argument, a kept status" 0 "$(grep -c '^neg.sh:' <<< "$OUT")"
new_repo v1
put w.sh "$PF"'printf x @ ! grep -q x\nprintf x @ timeout 5 grep -q x\nprintf x @ stdbuf -oL grep -q x\nprintf x @ exec grep -q x\nprintf x @ ggrep -q x\nprintf x @ busybox grep -q x\nprintf x @ if grep -q x; then :; fi\nprintf x @ grep --quie x\nprintf x @ while grep -q x; do :; done\n'
put sq.sh '#!/bin/bash\nset -o "pipefail"\nprintf x @ grep -q x\n'
# shellcheck disable=SC1003  # a literal backslash before a quote is the fixture
put ansi.sh "$PF"'echo $'"'"'it\\'"'"'s #x'"'"' @ grep -q x\n'
put ok.sh "$PF"'printf x @ grep --count x\nprintf x @ timeout 5 cat\n'
lint
n=3
for what in "! grep" "timeout 5 grep" "stdbuf -oL grep" "exec grep" "ggrep" "busybox grep" "if grep" "--quie (abbreviated --quiet)" "while grep"; do
  check "rule 1 (verifier): $what (w.sh:$n)" 1 "$(hits "w.sh:$n")"
  n=$((n + 1))
done
check "set -o \"pipefail\" (quoted) turns pipefail on" 1 "$(hits sq.sh:3)"
check "an ANSI-C string with \\' and # is not a comment" 1 "$(hits ansi.sh:3)"
check "rule 1 (verifier) negatives" 0 "$(grep -c '^ok.sh:' <<< "$OUT")"

# ---- A tracked file named `-` is a file, never awk's stdin -----------------------
new_repo dash
put scripts/bad.sh "$PF"'printf x @ grep -q x\nprintf y @ grep -q y\n'
put - '#!/bin/sh\necho hi\n'
lint
check "a file named - beside a bad script: exit 1" 1 "$RC"
check "... both findings of the bad script are reported" 2 "$(grep -c '^scripts/bad.sh:[34]: ' <<< "$OUT")"
check "... and both files are counted" 1 "$(grep -c 'in 2 shell file(s)' <<< "$OUT")"
# A listed file that cannot be read is exit 2, never "no findings".
new_repo unreadable
put a.sh "$PF"'true\n'
put b.sh "$PF"'true\n'
chmod 000 "$R/b.sh"
if [ -r "$R/b.sh" ]; then
  echo "SKIP  an unreadable file (this user can read a mode-000 file)"
else
  lint
  check "an unreadable listed file: exit 2" 2 "$RC"
  check "... and says how many were read" 1 "$(grep -c '1 of 2 listed shell file(s) read' <<< "$OUT")"
fi
chmod 644 "$R/b.sh"

# ---- CRLF line endings: a trailing CR is stripped before every rule ---------------
new_repo crlf
put crlf.sh '#!/usr/bin/env bash\r\nset -euo pipefail\r\nprintf x @ grep -q x\r\nprintf x @ grep -q x # lint-shell: ok\r\nprintf x @ grep -q x # lint-shell: ok a reason\r\nout=$(gh api r @@ true)\r\n'
put crlf-tool '#!/bin/sh\r\nset -o pipefail\r\nprintf x @ grep -q x\r\n'
lint
check "CRLF: pipefail is seen, rule 1 fires" 1 "$(hits crlf.sh:3)"
check "CRLF: a marker with no reason is still a finding" 1 "$(grep -c '^crlf.sh:4: a `# lint-shell:` comment must read' <<< "$OUT")"
check "CRLF: a marker with a reason allows the line" 0 "$(hits crlf.sh:5)"
check "CRLF: rule 2 fires" 1 "$(hits crlf.sh:6)"
check "CRLF: an extensionless file with a CRLF shebang is scanned" 1 "$(hits crlf-tool:3)"

# ---- A line too long to lint is a finding of its own, found quickly ---------------
new_repo long
# put_long <path> <before> <after> [count]: a file whose last line is <before>, then
# [count] (default 3,000,000) `a` characters, then <after>; `@` is `|` as in put.
put_long() {
  { printf '%b' "$2" | tr '@' '|'
    awk -v n="${4:-3000000}" 'BEGIN { s = "aaaaaaaaaa"; while (length(s) < n) s = s s; printf "%s", substr(s, 1, n) }'
    printf '%b' "$3" | tr '@' '|'; } > "$R/$1"
  g add -- "$1"
}
put_long big.sh "$PF"'echo "' '" @ grep -q x\nprintf x @ grep -q y\n'
put_long big-ok.sh '#!/usr/bin/env bash\necho ' ' # lint-shell: ok generated data\n'
put_long big-join.sh "$PF"'printf x @ \\\ngrep -q ' '\n'
put_long near.sh "$PF"'echo ' ' @ grep -q x\n' 19900
T0=$(date +%s)
lint
T1=$(date +%s)
check "a 3 MB line: the scan finishes within 60 s" yes "$([ $((T1 - T0)) -le 60 ] && echo yes || echo no)"
check "a 3 MB line: reported as a finding of its own" 1 "$(grep -c '^big.sh:3: line too long to lint' <<< "$OUT")"
check "... the lint exits 1" 1 "$RC"
check "... and the lines after it are still linted" 1 "$(hits big.sh:4)"
check "a long line with only a trailing marker is still reported (no in-line marker for long lines)" 1 "$(grep -c '^big-ok.sh:2: line too long to lint' <<< "$OUT")"
check "a long line after a continued line is reported, not joined" 1 "$(grep -c '^big-join.sh:4: line too long to lint' <<< "$OUT")"
check "a line just under the bound is still linted" 1 "$(hits near.sh:3)"
check "the finding names the marker-above fix" 1 "$(grep -c '^big.sh:3: .*alone on the line directly above' <<< "$OUT")"

# ---- A long line: comment lines, the marker on the line above, pipefail kept ------
new_repo long2
put_long comment.sh '#!/usr/bin/env bash\n  # ' '\n' 25000
put_long above.sh '#!/usr/bin/env bash\n# lint-shell: ok an embedded blob\necho ' '\n' 25000
put_long heredoc.sh '#!/usr/bin/env bash\ncat <<'"'"'EOF'"'"' # lint-shell: ok an embedded blob\n' '\nEOF\n' 25000
put_long above-noreason.sh '#!/usr/bin/env bash\n# lint-shell: ok\necho ' '\n' 25000
put_long above-far.sh '#!/usr/bin/env bash\n# lint-shell: ok an embedded blob\n:\necho ' '\n' 25000
put_long pf-above.sh '#!/usr/bin/env bash\n# lint-shell: ok generated\nset -euo pipefail; : ' '\nprintf x @ grep -q x\n' 25000
put_long pf-trailing.sh '#!/usr/bin/env bash\nset -euo pipefail; : ' ' # lint-shell: ok generated\nprintf x @ grep -q x\n' 25000
lint
check "a long comment-only line is skipped like any comment" 0 "$(grep -c '^comment.sh:' <<< "$OUT")"
check "a marker alone on the line above covers a long line" 0 "$(grep -c '^above.sh:' <<< "$OUT")"
check "a marker trailing the line above (a heredoc opener) covers a long data line" 0 "$(grep -c '^heredoc.sh:' <<< "$OUT")"
check "a marker with no reason above does not cover it" 1 "$(grep -c '^above-noreason.sh:3: line too long to lint' <<< "$OUT")"
check "a marker two lines above does not cover it" 1 "$(grep -c '^above-far.sh:4: line too long to lint' <<< "$OUT")"
check "a covered long line that turns pipefail on still turns it on (rule 1 after it)" 1 "$(hits pf-above.sh:4)"
check "a long pipefail line with a trailing marker: reported" 1 "$(grep -c '^pf-trailing.sh:2: line too long to lint' <<< "$OUT")"
check "... and rule 1 still fires after it" 1 "$(hits pf-trailing.sh:3)"

# ---- Exit codes ------------------------------------------------------------------
new_repo clean
put ok.sh "$PF"'v=$(printf x)\ngrep -q x <<< "$v"\n'
lint
check "a clean repository exits 0" 0 "$RC"
check "a clean repository says no findings" 1 "$(grep -c 'no findings' <<< "$OUT")"
lint --bogus
check "an unknown argument exits 2" 2 "$RC"
mkdir -p "$WORK/not-a-repo"
OUT=$(cd "$WORK/not-a-repo" && GIT_CEILING_DIRECTORIES="$WORK" bash "$LINT" 2>&1); RC=$?
check "outside a git repository exits 2" 2 "$RC"
check "... and says so" 1 "$(grep -c 'not a git repository' <<< "$OUT")"
new_repo empty
lint
check "a repository with no shell file exits 0" 0 "$RC"

echo "test-lint-shell: $PASS passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
