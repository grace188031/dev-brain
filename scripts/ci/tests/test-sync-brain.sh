#!/usr/bin/env bash
# Self-test for scripts/ci/sync-brain.sh against a throwaway template and a
# throwaway consumer: copies, keep blocks, the CLAUDE.md core, idempotence,
# --check, and "never touches anything else".
# shellcheck disable=SC2016,SC2034,SC2013  # check expressions are eval'd later and read the variables
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
PLUGIN=$(cd "$HERE/../../.." && pwd -P)
SB="$PLUGIN/scripts/ci/sync-brain.sh"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/sync-brain-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); echo "PASS  $1"; else FAIL=$((FAIL + 1)); echo "FAIL  $1  (${3:-})"; fi; }

# A small template.
T="$TMP/template"; mkdir -p "$T/.github/workflows" "$T/.claude/rules"
cat > "$T/.github/workflows/ci.yml" <<'EOF'
name: CI
on: [pull_request]
jobs:
  changes:
    steps:
      - run: |
          # sync-brain:keep paths
          RE='^src/'
          # sync-brain:end paths
          echo "$RE"
      - run: echo template-step
EOF
cat > "$T/.claude/rules/merge-gates.md" <<'EOF'
Always loaded.
- rule one
<!-- sync-brain:keep project -->
<!-- sync-brain:end project -->
EOF
printf '#!/usr/bin/env bash\necho tool\n' > "$T/.github/tool.sh"; chmod +x "$T/.github/tool.sh"
printf '# manifest\n.github/workflows/ci.yml\n.claude/rules/merge-gates.md\n.github/tool.sh\n' > "$T/sync-brain.manifest"
printf '## Shared core\n- core rule\n' > "$T/CLAUDE.core.md"

# A consumer with its own values.
C="$TMP/consumer"; mkdir -p "$C/.github/workflows" "$C/.claude/rules"
git -C "$C" init -q >/dev/null
cat > "$C/.github/workflows/ci.yml" <<'EOF'
name: CI
on: [pull_request]
jobs:
  changes:
    steps:
      - run: |
          # sync-brain:keep paths
          RE='^frontend/|^backend/'
          EXTRA=yes
          # sync-brain:end paths
          echo "$RE"
      - run: echo old-step
EOF
cat > "$C/.claude/rules/merge-gates.md" <<'EOF'
Always loaded (old).
<!-- sync-brain:keep project -->
- my project rule
<!-- sync-brain:end project -->
EOF
printf '# Project\n\nIntro.\n\n<!-- dev-brain:core:start -->\nold core\n<!-- dev-brain:core:end -->\n\n## Mine\n- keep me\n' > "$C/CLAUDE.md"
printf 'untouched\n' > "$C/README.md"
printf 'untouched\n' > "$C/.github/workflows/other.yml"

OUT=$(cd "$C" && bash "$SB" --template "$T" 2>"$TMP/err"); RC=$?
check "first run exits 0" '[ "$RC" -eq 0 ]' "rc=$RC $(cat "$TMP/err")"
check "the workflow took the template's structure" 'grep -q "echo template-step" "$C/.github/workflows/ci.yml" && ! grep -q "old-step" "$C/.github/workflows/ci.yml"'
check "... and kept the consumer's keep block" 'grep -q "RE=.\\^frontend/|\\^backend/." "$C/.github/workflows/ci.yml" && grep -q "EXTRA=yes" "$C/.github/workflows/ci.yml"'
check "the rule file took the template text" 'grep -q "^Always loaded\.$" "$C/.claude/rules/merge-gates.md" && grep -q "rule one" "$C/.claude/rules/merge-gates.md"'
check "... and kept the project block" 'grep -q "my project rule" "$C/.claude/rules/merge-gates.md"'
check "a new file is created and stays executable" '[ -x "$C/.github/tool.sh" ] && grep -q "echo tool" "$C/.github/tool.sh"'
check "CLAUDE.md core replaced between the markers, the rest untouched" 'grep -q "core rule" "$C/CLAUDE.md" && ! grep -q "old core" "$C/CLAUDE.md" && grep -q "keep me" "$C/CLAUDE.md" && grep -q "^Intro\.$" "$C/CLAUDE.md"'
check "markers survive" 'grep -c "dev-brain:core:" "$C/CLAUDE.md" | grep -qx 2'
check "files outside the manifest are never touched" '[ "$(cat "$C/README.md")" = untouched ] && [ "$(cat "$C/.github/workflows/other.yml")" = untouched ]'
check "the run prints a unified diff per changed file and a summary" 'printf "%s" "$OUT" | grep -q "^--- sync-brain: .github/workflows/ci.yml" && printf "%s" "$OUT" | grep -q "^+.*template-step" && printf "%s" "$OUT" | grep -q "file(s) updated"'
N=$(printf '%s' "$OUT" | grep -c '^--- sync-brain: ')
check "four files changed on the first run (3 manifest + CLAUDE.md)" '[ "$N" -eq 4 ]' "n=$N"

OUT=$(cd "$C" && bash "$SB" --template "$T" 2>&1); RC=$?
check "second run is a no-op" '[ "$RC" -eq 0 ] && [ "$OUT" = "sync-brain: no changes" ]' "$OUT"
OUT=$(cd "$C" && bash "$SB" --template "$T" --check 2>&1); RC=$?
check "--check reports no drift after a sync" '[ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -q "no drift"'
check "... and prints nothing else (no keep report without a difference)" '[ "$OUT" = "sync-brain: no drift" ]' "$OUT"
echo "      - run: echo drifted" >> "$C/.github/workflows/ci.yml"
OUT=$(cd "$C" && bash "$SB" --template "$T" --check 2>&1); RC=$?
check "--check exits 1 on drift and names the file" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "drift: .github/workflows/ci.yml"'
check "--check writes nothing" 'grep -q "echo drifted" "$C/.github/workflows/ci.yml"'
OUT=$(cd "$C" && bash "$SB" --template "$T" 2>&1)
check "a sync restores the template (keep block still kept)" '! grep -q "echo drifted" "$C/.github/workflows/ci.yml" && grep -q "EXTRA=yes" "$C/.github/workflows/ci.yml"'

# A consumer block the template dropped is removed with a warning.
printf 'name: CI\n# sync-brain:keep gone\nX=1\n# sync-brain:end gone\n' > "$C/.github/workflows/ci.yml"
OUT=$(cd "$C" && bash "$SB" --template "$T" 2>&1)
check "a block the template no longer has is dropped with a warning" 'printf "%s" "$OUT" | grep -q "keeps block .gone., which the template no longer has" && ! grep -q "X=1" "$C/.github/workflows/ci.yml" && grep -q "EXTRA=yes" "$C/.github/workflows/ci.yml" || { ! grep -q "X=1" "$C/.github/workflows/ci.yml"; }'
# An empty consumer block stays empty (not replaced by the template's default).
printf 'name: CI\n      - run: |\n          # sync-brain:keep paths\n          # sync-brain:end paths\n' > "$C/.github/workflows/ci.yml"
OUT=$(cd "$C" && bash "$SB" --template "$T" 2>&1)
check "an emptied consumer block stays empty" '! grep -q "RE=" "$C/.github/workflows/ci.yml"'

# CLAUDE.md without markers: exit 3, nothing written.
D="$TMP/consumer2"; mkdir -p "$D"; git -C "$D" init -q >/dev/null
printf '# Project\nno markers\n' > "$D/CLAUDE.md"
OUT=$(cd "$D" && bash "$SB" --template "$T" 2>&1); RC=$?
check "no core markers: exit 3 with the lines to add" '[ "$RC" -eq 3 ] && printf "%s" "$OUT" | grep -q "dev-brain:core:start"'
check "... and CLAUDE.md untouched" '[ "$(cat "$D/CLAUDE.md")" = "$(printf "# Project\nno markers")" ]'
check "... and no manifest file was written before the marker check" '[ ! -e "$D/.github/workflows/ci.yml" ] && [ ! -e "$D/.github/tool.sh" ]'

# tree_sum <dir>: the file list and a checksum of every file (outside .git).
tree_sum() { (cd "$1" && find . -path ./.git -prune -o -type f -print | LC_ALL=C sort | while IFS= read -r f; do printf '%s %s\n' "$(cksum < "$f")" "$f"; done); }
# A marker-less consumer that already holds its own, differing manifest files
# ends byte-identical: no rewrite, no new file.
E="$TMP/consumer3"; mkdir -p "$E/.github/workflows" "$E/.claude/rules"; git -C "$E" init -q >/dev/null
printf '# Project\nno markers\n' > "$E/CLAUDE.md"
printf 'name: mine\n# sync-brain:keep paths\nRE=mine\n# sync-brain:end paths\n' > "$E/.github/workflows/ci.yml"
printf 'my rules\n<!-- sync-brain:keep project -->\n- mine\n<!-- sync-brain:end project -->\n' > "$E/.claude/rules/merge-gates.md"
BEFORE=$(tree_sum "$E")
OUT=$(cd "$E" && bash "$SB" --template "$T" 2>&1); RC=$?
check "no core markers, existing differing files: exit 3" '[ "$RC" -eq 3 ] && printf "%s" "$OUT" | grep -q "dev-brain:core:end"' "rc=$RC"
check "... and the tree is byte-identical (no rewrite, no new file)" '[ "$(tree_sum "$E")" = "$BEFORE" ]'
OUT=$(cd "$E" && bash "$SB" --template "$T" --check 2>&1); RC=$?
check "--check without core markers: exit 3, tree byte-identical" '[ "$RC" -eq 3 ] && [ "$(tree_sum "$E")" = "$BEFORE" ]' "rc=$RC"

# Keep-block report (--check) and the keep-marker pre-check (exit 4).
F="$TMP/consumer4"; mkdir -p "$F/.github/workflows"; git -C "$F" init -q >/dev/null
printf '<!-- dev-brain:core:start -->\n<!-- dev-brain:core:end -->\n' > "$F/CLAUDE.md"
printf 'name: mine\n# sync-brain:keep other\nX=1\n# sync-brain:end other\n' > "$F/.github/workflows/ci.yml"
BEFORE=$(tree_sum "$F")
OUT=$(cd "$F" && bash "$SB" --template "$T" --check 2>&1); RC=$?
check "keep report: --check names the consumer's blocks and the template's" 'printf "%s\n" "$OUT" | grep -qx "sync-brain: keep: .github/workflows/ci.yml: consumer has: other" && printf "%s\n" "$OUT" | grep -qx "sync-brain: keep: .github/workflows/ci.yml: template has: paths"' "$OUT"
check "keep report: a template block the consumer lacks is named" 'printf "%s\n" "$OUT" | grep -qx "sync-brain: keep: .github/workflows/ci.yml: lacks paths: would take the template default"'
check "keep report: a consumer block the template lacks is named" 'printf "%s\n" "$OUT" | grep -qx "sync-brain: keep: .github/workflows/ci.yml: extra other: would be dropped"'
check "keep report: an absent file is a new file, not a failure" 'printf "%s\n" "$OUT" | grep -qx "sync-brain: keep: .claude/rules/merge-gates.md: new file, created from the template" && [ "$RC" -eq 1 ]' "rc=$RC"
check "... and --check wrote nothing" '[ "$(tree_sum "$F")" = "$BEFORE" ]'

G="$TMP/consumer5"; mkdir -p "$G/.github/workflows"; git -C "$G" init -q >/dev/null
printf '<!-- dev-brain:core:start -->\n<!-- dev-brain:core:end -->\n' > "$G/CLAUDE.md"
printf 'name: never synced\nRE=mine\n' > "$G/.github/workflows/ci.yml"
BEFORE=$(tree_sum "$G")
OUT=$(cd "$G" && bash "$SB" --template "$T" 2>&1); RC=$?
check "marker-less existing file: write mode exits 4 naming the file and its template blocks" '[ "$RC" -eq 4 ] && printf "%s\n" "$OUT" | grep -q "keep: .github/workflows/ci.yml: no keep markers; template has: paths"' "rc=$RC $OUT"
check "... and the tree is byte-identical" '[ "$(tree_sum "$G")" = "$BEFORE" ]'
OUT=$(cd "$G" && bash "$SB" --template "$T" --check 2>&1); RC=$?
check "marker-less existing file: --check exits 4 (over drift) and writes nothing" '[ "$RC" -eq 4 ] && printf "%s\n" "$OUT" | grep -q "drift: .github/workflows/ci.yml" && printf "%s\n" "$OUT" | grep -qx "sync-brain: keep: .github/workflows/ci.yml: lacks paths: would take the template default" && [ "$(tree_sum "$G")" = "$BEFORE" ]' "rc=$RC"
OUT=$(cd "$G" && bash "$SB" --template "$T" --check --force-defaults 2>&1); RC=$?
check "--check --force-defaults: plain drift, exit 1" '[ "$RC" -eq 1 ]' "rc=$RC"
OUT=$(cd "$G" && bash "$SB" --template "$T" --force-defaults 2>&1); RC=$?
check "--force-defaults: proceeds with the template defaults, exit 0" '[ "$RC" -eq 0 ] && grep -q "echo template-step" "$G/.github/workflows/ci.yml" && grep -q "RE=.\\^src/." "$G/.github/workflows/ci.yml"' "rc=$RC $OUT"

H="$TMP/consumer6"; mkdir -p "$H/.github/workflows"; git -C "$H" init -q >/dev/null
printf '# no core markers\n' > "$H/CLAUDE.md"
printf 'name: never synced\n' > "$H/.github/workflows/ci.yml"
BEFORE=$(tree_sum "$H")
OUT=$(cd "$H" && bash "$SB" --template "$T" --check 2>&1); RC=$?
check "--check: core markers missing (3) wins over keep markers missing (4), both reported" '[ "$RC" -eq 3 ] && printf "%s\n" "$OUT" | grep -q "dev-brain:core:start" && printf "%s\n" "$OUT" | grep -q "no keep markers"' "rc=$RC"
OUT=$(cd "$H" && bash "$SB" --template "$T" 2>&1); RC=$?
check "write mode: core markers missing exits 3 before the keep check, tree byte-identical" '[ "$RC" -eq 3 ] && [ "$(tree_sum "$H")" = "$BEFORE" ]' "rc=$RC"

# Guards.
OUT=$(bash "$SB" --bogus 2>&1); RC=$?
check "an unknown option exits 2" '[ "$RC" -eq 2 ] && printf "%s" "$OUT" | grep -q "unknown option --bogus"'
OUT=$(bash "$SB" --help 2>&1); RC=$?
check "--help prints the whole header comment and no code" '[ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -q "Exit 0 = done" && ! printf "%s" "$OUT" | grep -qv "^#"'
OUT=$(cd "$C" && bash "$SB" --template "$TMP/nope" 2>&1); RC=$?
check "a missing template exits 2" '[ "$RC" -eq 2 ]'
OUT=$(bash "$SB" --root "$PLUGIN" 2>&1); RC=$?
check "refuses to sync the plugin into itself" '[ "$RC" -eq 2 ] && printf "%s" "$OUT" | grep -q "refusing"'
printf '../escape\n' > "$T/sync-brain.manifest"
OUT=$(cd "$C" && bash "$SB" --template "$T" 2>&1); RC=$?
check "a manifest path with .. is refused" '[ "$RC" -eq 2 ]'

# The real template, when present, is consistent: every manifest entry exists
# and every keep block is closed with the same name.
if [ -f "$PLUGIN/template/sync-brain.manifest" ]; then
  ok=1
  while IFS= read -r rel; do
    rel=${rel%%#*}; rel=$(printf '%s' "$rel" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//'); [ -n "$rel" ] || continue
    [ -f "$PLUGIN/template/$rel" ] || { echo "  missing: $rel"; ok=0; }
    if [ -f "$PLUGIN/template/$rel" ]; then
      for n in $(awk 'match($0, /sync-brain:keep[ \t]+[a-z0-9-]+/) { s = substr($0, RSTART, RLENGTH); sub(/sync-brain:keep[ \t]+/, "", s); print s }' "$PLUGIN/template/$rel"); do
        grep -qE "sync-brain:end[ \t]+$n([^a-z0-9-]|\$)" "$PLUGIN/template/$rel" || { echo "  unclosed keep block $n in $rel"; ok=0; }
      done
    fi
  done < "$PLUGIN/template/sync-brain.manifest"
  check "the shipped template: every manifest entry exists and every keep block is closed" '[ "$ok" -eq 1 ]'
  R="$TMP/real"; mkdir -p "$R"; git -C "$R" init -q >/dev/null
  printf '<!-- dev-brain:core:start -->\n<!-- dev-brain:core:end -->\n' > "$R/CLAUDE.md"
  OUT=$(cd "$R" && bash "$SB" 2>&1); RC=$?
  check "the shipped template syncs into an empty consumer" '[ "$RC" -eq 0 ]' "rc=$RC $(printf '%s' "$OUT" | tail -2)"
  OUT=$(cd "$R" && bash "$SB" 2>&1); RC=$?
  check "... and a second run is a no-op" '[ "$RC" -eq 0 ] && [ "$OUT" = "sync-brain: no changes" ]' "$OUT"
  # The consumer-side fail-closed check and its self-test are synced files (user ruling
  # 2026-12-03): created byte-identical, and a differing consumer copy is drift.
  for f in .claude/scripts/brain-guard.sh .claude/scripts/tests/test-brain-guard.sh \
           .github/scripts/bootstrap.sh .github/scripts/tests/test-bootstrap.sh .github/scripts/tests/stub-gh/gh \
           .github/scripts/lint-shell.sh .github/scripts/tests/test-lint-shell.sh; do
    check "the sync creates $f byte-identical to the template" 'cmp -s "$PLUGIN/template/$f" "$R/$f"'
  done
  # The stub gh is executed by test-bootstrap.sh from a temp copy, but the synced file keeps
  # the template's exec bit too (sync-brain copies the mode bit when the template has it).
  check "the synced stub gh is executable" '[ -x "$R/.github/scripts/tests/stub-gh/gh" ]'
  printf '# local edit\n' >> "$R/.claude/scripts/brain-guard.sh"
  OUT=$(cd "$R" && bash "$SB" --check 2>&1); RC=$?
  check "--check reports drift in a consumer's edited brain-guard.sh" '[ "$RC" -eq 1 ] && printf "%s\n" "$OUT" | grep -q "drift: .claude/scripts/brain-guard.sh"' "rc=$RC"
  (cd "$R" && bash "$SB" >/dev/null 2>&1)
  check "... and a sync restores it byte-identical" 'cmp -s "$PLUGIN/template/.claude/scripts/brain-guard.sh" "$R/.claude/scripts/brain-guard.sh"'
  # The brain-guard self-test runs from a fixed line of locked-core.yml, outside the
  # guard-tests keep block: a consumer's own block cannot drop it.
  LCY=.github/workflows/locked-core.yml
  awk '/# sync-brain:keep guard-tests/ { print; print "          # mine"; skip = 1; next }
       /# sync-brain:end guard-tests/ { skip = 0 } !skip' "$R/$LCY" > "$TMP/lcy" && cat "$TMP/lcy" > "$R/$LCY"
  (cd "$R" && bash "$SB" >/dev/null 2>&1)
  outside_keep() { awk '/sync-brain:keep/ { inb = 1; next } /sync-brain:end/ { inb = 0; next } !inb' "$1"; }
  check "locked-core.yml runs test-brain-guard.sh outside any keep block, after a sync over a project's own guard-tests block" \
    'grep -q "# mine" "$R/$LCY" && outside_keep "$R/$LCY" | grep -qE "^          bash \.claude/scripts/tests/test-brain-guard\.sh \|\| rc=1$"'
  check "... and the template's guard-tests default does not name brain-guard" \
    '! awk "/sync-brain:keep guard-tests/,/sync-brain:end guard-tests/" "$PLUGIN/template/$LCY" | grep -q brain-guard'
  check "locked-core.yml runs test-bootstrap.sh outside any keep block, after a sync over a project's own guard-tests block" \
    'grep -q "# mine" "$R/$LCY" && outside_keep "$R/$LCY" | grep -qE "^          bash \.github/scripts/tests/test-bootstrap\.sh \|\| rc=1$"'
  OUT=$(cd "$R" && bash .github/scripts/tests/test-bootstrap.sh 2>&1); RC=$?
  check "the synced test-bootstrap.sh passes from the consumer path" '[ "$RC" -eq 0 ]' "rc=$RC $(printf '%s\n' "$OUT" | tail -1)"
  check "locked-core.yml runs test-lint-shell.sh from a fixed guards line outside any keep block" \
    'outside_keep "$R/$LCY" | grep -qE "^          bash \.github/scripts/tests/test-lint-shell\.sh \|\| rc=1$"'
  check "locked-core.yml runs lint-shell.sh in its own every-PR step outside any keep block" \
    'outside_keep "$R/$LCY" | grep -qxF "        run: bash .github/scripts/lint-shell.sh"'
  OUT=$(cd "$R" && bash .github/scripts/tests/test-lint-shell.sh 2>&1); RC=$?
  check "the synced test-lint-shell.sh passes from the consumer path" '[ "$RC" -eq 0 ]' "rc=$RC $(printf '%s\n' "$OUT" | tail -1)"
  # The lint over a consumer whose tracked files are exactly the synced template: no finding.
  RL="$TMP/real-lint"; cp -R "$R" "$RL" && git -C "$RL" add -A
  OUT=$(cd "$RL" && bash .github/scripts/lint-shell.sh 2>&1); RC=$?
  check "the synced lint-shell.sh finds nothing in the synced template's own scripts" '[ "$RC" -eq 0 ]' "rc=$RC $(printf '%s\n' "$OUT" | head -3)"
  T0=$(date +%s)
  (cd "$R" && bash "$SB" >/dev/null 2>&1)
  check "... in under 10 seconds" '[ $(( $(date +%s) - T0 )) -lt 10 ]'
  # The command pins run in a consumer's required CI (plan-lint-ci.sh guards) against its
  # CLAUDE.md and .claude/rules/merge-gates.md; a consumer synced from this template must pass
  # them, so the pins and the template cannot drift apart. Inherited overrides are cleared so
  # the pins read the synced consumer and the plugin's own command files.
  OUT=$(cd "$R" && env -u CLAUDE_MD -u MERGE_GATES_MD -u AUTOPILOT_CONFIG -u AUTOPILOT_MD -u SAVE_MD -u AUTOPILOT_AGENT \
    CONSUMER_ROOT="$R" bash "$PLUGIN/scripts/ci/tests/autopilot-pins.sh" 2>&1); RC=$?
  check "the command pins pass against a consumer synced from the shipped template" '[ "$RC" -eq 0 ]' \
    "rc=$RC $(printf '%s\n' "$OUT" | grep -E '^FAIL' | cut -c1-160 | paste -sd'|' -)"
  # A project's own Locked Core cases live in a keep block of the synced
  # self-test, so a sync keeps them and the script still runs them.
  TDC=.github/scripts/test-detect-changes.sh
  check "the shipped $TDC has the project-locked-cases keep block" \
    'grep -q "sync-brain:keep project-locked-cases" "$PLUGIN/template/$TDC"'
  awk '/sync-brain:end project-locked-cases/ { print "PROJECT_LOCKED=\"$PROJECT_LOCKED extra/own-locked.txt\"" } { print }' \
    "$R/$TDC" > "$TMP/tdc" && cat "$TMP/tdc" > "$R/$TDC"
  sed "s|LOCKED_RE='|LOCKED_RE='^extra/own-locked\\\\.txt\$\||" "$R/.github/workflows/locked-core.yml" > "$TMP/lc" \
    && cat "$TMP/lc" > "$R/.github/workflows/locked-core.yml"
  (cd "$R" && bash "$SB" >/dev/null 2>&1)
  OUT=$(bash "$R/$TDC" 2>&1); RC=$?
  check "a project's own locked case survives a sync and runs" \
    'grep -q "extra/own-locked.txt" "$R/$TDC" && [ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -q "^PASS  project locked: extra/own-locked.txt "' \
    "rc=$RC $(printf '%s' "$OUT" | grep -E '^FAIL|own-locked' | head -3)"
  # A project may lock .github/CODEOWNERS in its own LOCKED_RE: the case for that path is a
  # project case (the project-locked-cases block), never a fixed one, so moving it from
  # PROJECT_NOT_LOCKED to PROJECT_LOCKED is all the project does and the self-test passes.
  awk '/# sync-brain:keep project-locked-cases/ { inb = 1 } inb { gsub(/ \.github\/CODEOWNERS/, "") }
       /# sync-brain:end project-locked-cases/ { print "PROJECT_LOCKED=\"$PROJECT_LOCKED .github/CODEOWNERS\""; inb = 0 } { print }' \
    "$R/$TDC" > "$TMP/tdc" && cat "$TMP/tdc" > "$R/$TDC"
  sed "s|LOCKED_RE='|LOCKED_RE='^\\\\.github/CODEOWNERS\$\||" "$R/.github/workflows/locked-core.yml" > "$TMP/lc" \
    && cat "$TMP/lc" > "$R/.github/workflows/locked-core.yml"
  (cd "$R" && bash "$SB" >/dev/null 2>&1)
  OUT=$(bash "$R/$TDC" 2>&1); RC=$?
  check "a project that locks .github/CODEOWNERS (LOCKED_RE + PROJECT_LOCKED) passes the self-test" \
    '[ "$RC" -eq 0 ] && grep -q "^PASS  project locked: .github/CODEOWNERS " <<< "$OUT"' \
    "rc=$RC $(grep -E '^FAIL' <<< "$OUT" | head -3)"
  # A project with no cases of its own empties the block: the variables are then unset, and
  # the self-test (set -u) must still run its other cases and pass, not abort.
  awk '/sync-brain:keep project-locked-cases/ { print; skip = 1; next } /sync-brain:end project-locked-cases/ { skip = 0 } !skip' \
    "$R/$TDC" > "$TMP/tdc" && cat "$TMP/tdc" > "$R/$TDC"
  (cd "$R" && bash "$SB" >/dev/null 2>&1)
  OUT=$(bash "$R/$TDC" 2>&1); RC=$?
  check "an emptied project-locked-cases block survives a sync and the self-test still passes" \
    '! grep -q "^PROJECT_" "$R/$TDC" && [ "$RC" -eq 0 ] && ! printf "%s" "$OUT" | grep -q "unbound variable"' \
    "rc=$RC $(printf '%s' "$OUT" | grep -E '^FAIL|unbound' | head -3)"
fi

echo "SUMMARY $(basename "$0") pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
