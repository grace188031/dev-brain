#!/usr/bin/env bash
# Self-tests for the configuration reader in hooks/lib/guard.sh (guard.conf is
# parsed, never sourced), the shipped example, and the context hooks
# (on-session-start.sh, on-pre-compact.sh, on-edit.sh) that read it.
# shellcheck disable=SC2016,SC1091,SC2034  # check expressions are eval'd later (and read the variables); the lib is sourced by path
. "$(dirname "$0")/lib.sh"

check() { if eval "$2"; then _record "$1" 0 ""; else _record "$1" 1 "${3:-}"; fi; }

echo "## guard.conf parsing"
R=$(mkrepo)
cat > "$R/.claude/guard.conf" <<'EOF'
# a comment
GUARD_PROTECTED_BRANCHES='main staging'
GUARD_DEFAULT_BRANCH = main
GUARD_INTEGRATION_BRANCH="staging"   # trailing comment after a quoted value
  GUARD_PR_MAX_FILES=30
GUARD_PR_MAX_LINES=not-a-number
GUARD_EXPECTED_ROW='CI|Lint'
GUARD_EXPECTED_ROW="CI|Test (unit)"
GUARD_LOCKED_PATHS_ERE="src/[a-z]+/secret\.py|it's/odd\.ts"
GUARD_RELEASE_TAG_ERE=$(touch /tmp/pwned-by-guard-conf)
EOF
( . "$HOOKS/lib/guard.sh"; guard_load_conf "$R"
  printf '%s\n' "PB=$GUARD_PROTECTED_BRANCHES" "DB=$GUARD_DEFAULT_BRANCH" "IB=$GUARD_INTEGRATION_BRANCH" "MF=$GUARD_PR_MAX_FILES" "ML=$GUARD_PR_MAX_LINES" \
    "ROWS=$(guard_expected_rows | tr '\n' ';')" "LP=$GUARD_LOCKED_PATHS_ERE" "RT=$GUARD_RELEASE_TAG_ERE" "CONF=$GUARD_CONF"
) > "$TMPROOT/conf.out" 2> "$TMPROOT/conf.err"
val() { sed -n "s/^$1=//p" "$TMPROOT/conf.out"; }
check "single-quoted value"                       '[ "$(val PB)" = "main staging" ]'
check "spaces around ="                           '[ "$(val DB)" = main ]'
check "double-quoted value with a trailing comment" '[ "$(val IB)" = staging ]'
check "leading whitespace before the key"         '[ "$(val MF)" = 30 ]'
check "a non-numeric cap falls back to the default, with a warning" '[ "$(val ML)" = 600 ] && grep -q GUARD_PR_MAX_LINES "$TMPROOT/conf.err"'
check "repeatable keys keep every line in order"  '[ "$(val ROWS)" = "CI|Lint;CI|Test (unit);" ]'
check "an ERE with character classes and a quote survives" "[ \"\$(val LP)\" = \"src/[a-z]+/secret\\\\.py|it's/odd\\\\.ts\" ]"
check "the file is parsed, never sourced (no command substitution ran)" '[ ! -e /tmp/pwned-by-guard-conf ] && [ "$(val RT)" = "\$(touch /tmp/pwned-by-guard-conf)" ]'
check "GUARD_CONF names the file that was read"   '[ "$(val CONF)" = "$(cd "$R" && pwd -P)/.claude/guard.conf" ]'
rm -f /tmp/pwned-by-guard-conf
W=$(mkworktree "$R")
( . "$HOOKS/lib/guard.sh"; guard_load_conf "$W"; printf '%s' "$GUARD_CONF" ) > "$TMPROOT/conf.wt"
check "a worktree reads its own committed copy"   '[ "$(cat "$TMPROOT/conf.wt")" = "$(cd "$W" && pwd -P)/.claude/guard.conf" ]'
N=$(mkrepo feat/root/story-99-1-noconf none)
( . "$HOOKS/lib/guard.sh"; guard_load_conf "$N"; printf '%s|%s|%s|%s' "$GUARD_CONF" "$GUARD_PROTECTED_BRANCHES" "$GUARD_INTEGRATION_BRANCH" "$(guard_conf_warning)" ) > "$TMPROOT/conf.none"
check "no file: defaults (main protected, no integration branch) and a warning" 'IFS="|" read -r c p i w < "$TMPROOT/conf.none"; [ -z "$c" ] && [ "$p" = main ] && [ -z "$i" ] && printf "%s" "$w" | grep -q "no .claude/guard.conf"'
( . "$HOOKS/lib/guard.sh"; guard_load_conf "$R"; printf '%s' "$GUARD_PLUGIN_ROOT" ) > "$TMPROOT/conf.root"
check "the plugin root is this checkout"          '[ "$(cat "$TMPROOT/conf.root")" = "$PLUGIN" ]'

echo "## the shipped example is a valid configuration"
E=$(mkrepo feat/root/story-99-1-example "$PLUGIN/hooks/guard.conf.example")
( . "$HOOKS/lib/guard.sh"; guard_load_conf "$E"
  printf '%s\n' "$(guard_expected_rows | grep -c .)" "$(guard_components | tr '\n' ' ')" "$(guard_component frontend DIR)" "$(guard_conf_all GUARD_MUST_PASS | grep -c .)"
) > "$TMPROOT/ex.out" 2> "$TMPROOT/ex.err"
check "example: eight required rows, two components, three must-pass rules" '[ "$(sed -n 1p "$TMPROOT/ex.out")" = 8 ] && [ "$(sed -n 2p "$TMPROOT/ex.out")" = "frontend backend " ] && [ "$(sed -n 3p "$TMPROOT/ex.out")" = frontend/app ] && [ "$(sed -n 4p "$TMPROOT/ex.out")" = 3 ]'
check "example: no warnings while loading"        '[ ! -s "$TMPROOT/ex.err" ]'
check "the fixture conf IS the example (one documented shape)" 'cmp -s "$FIXTURE_CONF" "$PLUGIN/hooks/guard.conf.example"'
check "the example's DEV_BRAIN_VERSION is .claude-plugin/plugin.json's version (a release bump updates both)" \
  '[ -n "$(jq -r .version "$PLUGIN/.claude-plugin/plugin.json")" ] && [ "$(sed -nE "s/^DEV_BRAIN_VERSION=//p" "$PLUGIN/hooks/guard.conf.example")" = "$(jq -r .version "$PLUGIN/.claude-plugin/plugin.json")" ]' \
  "example=$(sed -nE 's/^DEV_BRAIN_VERSION=//p' "$PLUGIN/hooks/guard.conf.example") plugin.json=$(jq -r .version "$PLUGIN/.claude-plugin/plugin.json")"
check "every key the hooks read is documented in the example" '(
  for k in $(grep -ohE "guard_conf_(get|all) GUARD_[A-Z_]+" "$HOOKS"/*.sh "$HOOKS/lib/guard.sh" "$WAIT_GREEN" | awk "{print \$2}" | sort -u); do
    grep -qE "^#?[[:space:]]*$k=" "$PLUGIN/hooks/guard.conf.example" || { echo "undocumented: $k" >&2; exit 1; }
  done )'
check "every GUARD_STOP_<name>_KEY the hooks read is documented in the example" '(
  for k in $(grep -ohE "guard_component \"\\\$[A-Za-z0-9_]+\" [A-Z_]+" "$HOOKS"/*.sh | awk "{print \$3}" | sort -u); do
    grep -qE "^GUARD_STOP_(frontend|backend)_$k=" "$PLUGIN/hooks/guard.conf.example" || { echo "undocumented: GUARD_STOP_<name>_$k" >&2; exit 1; }
  done )'

echo "## check-conf.sh: the new directory keys"
K=$(mkrepo feat/root/story-99-1-check "$PLUGIN/hooks/guard.conf.example")
mkdir -p "$K/frontend/app" "$K/backend/apps/python-api"
OUT=$(bash "$HOOKS/tests/check-conf.sh" "$K" 2>&1); RC=$?
check "check-conf accepts the shipped example"     '[ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -q "check-conf: OK"' "rc=$RC: $OUT"
check "the example protects directories with GUARD_APPROVAL_DIRS, not a hand-written terminator ERE" \
  'grep -qE "^GUARD_APPROVAL_DIRS=" "$PLUGIN/hooks/guard.conf.example" && ! grep -E "^GUARD_(EXTRA_APPROVAL_PATHS|LOCKED_BASENAMES)_ERE=" "$PLUGIN/hooks/guard.conf.example" | grep -qF "[^[:alnum:]_.-]"'
for bad in '/abs/dir' 'tests/../x' 'tests/e2e(/.*)?' 'tests/*' '.' "it's/dir"; do
  conf_set "$K" GUARD_APPROVAL_DIRS "$bad"
  OUT=$(bash "$HOOKS/tests/check-conf.sh" "$K" 2>&1); RC=$?
  check "check-conf rejects GUARD_APPROVAL_DIRS='$bad'" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "GUARD_APPROVAL_DIRS"' "rc=$RC: $OUT"
done
conf_set "$K" GUARD_APPROVAL_DIRS 'frontend/app/tests/e2e'
conf_set "$K" GUARD_APPROVAL_DIR_ROOTS 'frontend/app(/.*)?'
OUT=$(bash "$HOOKS/tests/check-conf.sh" "$K" 2>&1); RC=$?
check "check-conf rejects a malformed GUARD_APPROVAL_DIR_ROOTS" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "GUARD_APPROVAL_DIR_ROOTS"' "rc=$RC: $OUT"
conf_set "$K" GUARD_APPROVAL_DIR_ROOTS 'frontend/app'
for bad in 'v0.1.4' '0.1' '0.1.4-rc1' 'latest'; do
  conf_set "$K" DEV_BRAIN_VERSION "$bad"
  OUT=$(bash "$HOOKS/tests/check-conf.sh" "$K" 2>&1); RC=$?
  check "check-conf rejects DEV_BRAIN_VERSION='$bad' (x.y.z only)" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "DEV_BRAIN_VERSION"' "rc=$RC: $OUT"
done
conf_set "$K" DEV_BRAIN_VERSION '0.1.4'
conf_set "$K" GUARD_EXTRA_APPROVAL_PATHS_ERE "\.github/workflows(/[^[:space:]']*)?([^[:alnum:]_.-]|\$)"
OUT=$(bash "$HOOKS/tests/check-conf.sh" "$K" 2>&1); RC=$?
check "check-conf still accepts the v0.1.3 hand-written directory form, with a note" '[ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -q "GUARD_APPROVAL_DIRS"' "rc=$RC: $OUT"
# GUARD_REVIEW_LABEL is one label name: an unquoted value with a trailing comment
# reads back as the whole string (guard_conf_get keeps it), which no label equals.
conf_del "$K" GUARD_REVIEW_LABEL
printf 'GUARD_REVIEW_LABEL=security-reviewed   # only the user adds it\n' >> "$K/.claude/guard.conf"
OUT=$(bash "$HOOKS/tests/check-conf.sh" "$K" 2>&1); RC=$?
check "check-conf rejects a GUARD_REVIEW_LABEL with a trailing comment" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "GUARD_REVIEW_LABEL"' "rc=$RC: $OUT"
conf_set "$K" GUARD_REVIEW_LABEL 'security reviewed'
OUT=$(bash "$HOOKS/tests/check-conf.sh" "$K" 2>&1); RC=$?
check "check-conf rejects a GUARD_REVIEW_LABEL with whitespace" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "GUARD_REVIEW_LABEL"' "rc=$RC: $OUT"
conf_set "$K" GUARD_REVIEW_LABEL 'security-reviewed'
OUT=$(bash "$HOOKS/tests/check-conf.sh" "$K" 2>&1); RC=$?
check "check-conf accepts a one-word GUARD_REVIEW_LABEL" '[ "$RC" -eq 0 ]' "rc=$RC: $OUT"
# GUARD_PROJECT_NICKNAME (optional): the name a public lesson PR gives this project instead of
# owner/name, so a short plain name: no /, # or @ (a repo path, an issue ref, a mention).
check "the example documents GUARD_PROJECT_NICKNAME, commented out" 'grep -qE "^#[[:space:]]*GUARD_PROJECT_NICKNAME=" "$PLUGIN/hooks/guard.conf.example" && ! grep -qE "^GUARD_PROJECT_NICKNAME=" "$PLUGIN/hooks/guard.conf.example"'
for good in 'billing app' 'app-2_v1.0' 'Tutor'; do
  conf_set "$K" GUARD_PROJECT_NICKNAME "$good"
  OUT=$(bash "$HOOKS/tests/check-conf.sh" "$K" 2>&1); RC=$?
  check "check-conf accepts GUARD_PROJECT_NICKNAME='$good'" '[ "$RC" -eq 0 ]' "rc=$RC: $OUT"
done
for bad in 'acme/billing' 'app #2' 'ops@acme' '-app' 'a name that is far too long to be a short nickname' 'app:1'; do
  conf_set "$K" GUARD_PROJECT_NICKNAME "$bad"
  OUT=$(bash "$HOOKS/tests/check-conf.sh" "$K" 2>&1); RC=$?
  check "check-conf rejects GUARD_PROJECT_NICKNAME='$bad'" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "GUARD_PROJECT_NICKNAME"' "rc=$RC: $OUT"
done
conf_del "$K" GUARD_PROJECT_NICKNAME
printf 'GUARD_PROJECT_NICKNAME=billing   # a trailing comment on an unquoted value\n' >> "$K/.claude/guard.conf"
OUT=$(bash "$HOOKS/tests/check-conf.sh" "$K" 2>&1); RC=$?
check "check-conf rejects an unquoted GUARD_PROJECT_NICKNAME with a trailing comment" '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "GUARD_PROJECT_NICKNAME"' "rc=$RC: $OUT"
conf_del "$K" GUARD_PROJECT_NICKNAME
( . "$HOOKS/lib/guard.sh"; guard_load_conf "$K"; printf '%s\n' "$GUARD_LOCKED_TEXT_ERE" ) > "$TMPROOT/dirs.ere" 2>"$TMPROOT/dirs.err"
check "the derived command ERE compiles"           'printf "" | grep -qE -- "$(cat "$TMPROOT/dirs.ere")"; [ $? -ne 2 ] && [ ! -s "$TMPROOT/dirs.err" ]'
# Gate review N1: a component with no GUARD_STOP_<name>_DEPS_ERE is a WARNING naming the component and
# the key (exit 0: its manifests still classify by review_class.py's built-in list), never a problem.
OUT=$(bash "$HOOKS/tests/check-conf.sh" "$K" 2>&1); RC=$?
check "check-conf: the shipped example gets no DEPS_ERE warning" '[ "$RC" -eq 0 ] && ! printf "%s" "$OUT" | grep -q "DEPS_ERE"' "rc=$RC: $OUT"
DEPS_BACKEND=$(sed -nE "s/^GUARD_STOP_backend_DEPS_ERE='(.*)'\$/\\1/p" "$K/.claude/guard.conf")
conf_del "$K" GUARD_STOP_backend_DEPS_ERE
OUT=$(bash "$HOOKS/tests/check-conf.sh" "$K" 2>&1); RC=$?
check "check-conf warns (exit 0) when a component has no GUARD_STOP_<name>_DEPS_ERE, naming the component and the key" \
  '[ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -q "^check-conf: WARNING: component backend has no GUARD_STOP_backend_DEPS_ERE" && ! printf "%s" "$OUT" | grep -q "GUARD_STOP_frontend_DEPS_ERE" && printf "%s" "$OUT" | grep -q "check-conf: OK"' "rc=$RC: $OUT"
conf_set "$K" GUARD_STOP_backend_DEPS_ERE "$DEPS_BACKEND"

echo "## guard_rule_paths_ere: the VAR='...' assignment of a workflow (gate review N7)"
RP="$TMPROOT/rpe"; mkdir -p "$RP/.github/workflows"
wf() { printf '%s\n' "$@" > "$RP/.github/workflows/w.yml"; }
rpe() { RPE_RC=0; RPE=$( . "$HOOKS/lib/guard.sh"; guard_rule_paths_ere "$RP" "@.github/workflows/w.yml:$1") || RPE_RC=$?; }
wf 'jobs:' '  changes:' '    steps:' '      - run: |' "          FOO_RE='^a/|^b/'" '          echo "$FOO_RE"'
rpe FOO_RE
check "rule paths: an assignment indented in a YAML run: block is read" '[ "$RPE_RC" -eq 0 ] && [ "$RPE" = "^a/|^b/" ]' "rc=$RPE_RC '$RPE'"
wf '      - run: |' "          export FOO_RE='^e/'"
rpe FOO_RE
check "rule paths: an export assignment is read" '[ "$RPE_RC" -eq 0 ] && [ "$RPE" = "^e/" ]' "rc=$RPE_RC '$RPE'"
wf "# FOO_RE='^never\$'" "          FOO_RE='^real/'"
rpe FOO_RE
check "rule paths: a commented decoy before the real line never wins (two values: unreadable)" '[ "$RPE_RC" -ne 0 ] || [ "$RPE" = "^real/" ]' "rc=$RPE_RC '$RPE'"
wf "    # FOO_RE='^never\$'" "          FOO_RE='^real/'"
rpe FOO_RE
check "rule paths: an indented commented decoy never wins" '[ "$RPE_RC" -ne 0 ] || [ "$RPE" = "^real/" ]' "rc=$RPE_RC '$RPE'"
wf "# FOO_RE='^only/'"
rpe FOO_RE
check "rule paths: a file whose only assignment is commented out is unreadable" '[ "$RPE_RC" -ne 0 ]' "rc=$RPE_RC '$RPE'"
wf "      #   export FOO_RE='^only/'"
rpe FOO_RE
check "rule paths: an indented commented export is unreadable" '[ "$RPE_RC" -ne 0 ]' "rc=$RPE_RC '$RPE'"
wf "          XFOO_RE='^x/'" "          MY_FOO_RE='^m/'" "          FOO_RE='^real/'"
rpe FOO_RE
check "rule paths: a longer-named variable containing the name is not the variable" '[ "$RPE_RC" -eq 0 ] && [ "$RPE" = "^real/" ]' "rc=$RPE_RC '$RPE'"
wf "          XFOO_RE='^x/'" "          echo FOO_RE='^y/'"
rpe FOO_RE
check "rule paths: only longer names or a mid-line mention: unreadable" '[ "$RPE_RC" -ne 0 ]' "rc=$RPE_RC '$RPE'"
wf "          FOO_RE='^a/'" "          FOO_RE='^b/'"
rpe FOO_RE
check "rule paths: two different assignments: unreadable (fail closed)" '[ "$RPE_RC" -ne 0 ]' "rc=$RPE_RC '$RPE'"
wf "          FOO_RE='^a/'" "  FOO_RE='^a/'"
rpe FOO_RE
check "rule paths: the same value twice is read" '[ "$RPE_RC" -eq 0 ] && [ "$RPE" = "^a/" ]' "rc=$RPE_RC '$RPE'"
# Gate review round 2: after the closing quote only spaces and a ` #` comment; anything else on
# the line (a concatenation, a second statement, `#` glued to the quote) makes it unreadable.
for line in "          FOO_RE='^a/'\"|^b/\"" "          FOO_RE='^a/'; FOO_RE='^b/'" "          FOO_RE='^a/'#x" \
            "          FOO_RE='^a/' && echo hi" "          FOO_RE='^a/'x" "          export FOO_RE='^a/'|cat"; do
  wf "$line"
  rpe FOO_RE
  check "rule paths: text after the closing quote ($line) is unreadable" '[ "$RPE_RC" -ne 0 ]' "rc=$RPE_RC '$RPE'"
done
wf "          FOO_RE='^a/'" "          FOO_RE='^a/'\"|^b/\""
rpe FOO_RE
check "rule paths: a clean line plus one with text after the quote: unreadable" '[ "$RPE_RC" -ne 0 ]' "rc=$RPE_RC '$RPE'"
wf "          FOO_RE='^a/'   # the paths" "          export FOO_RE='^a/'  "
rpe FOO_RE
check "rule paths: trailing spaces or a spaced # comment after the quote are read" '[ "$RPE_RC" -eq 0 ] && [ "$RPE" = "^a/" ]' "rc=$RPE_RC '$RPE'"
wf "          FOO_RE='^r/'"
for v in 'FOO.RE' 'F.*' '1FOO_RE' 'FOO_RE[x]' 'FOO RE' '-FOO_RE'; do
  rpe "$v"
  check "rule paths: a non-identifier VAR ('$v') is unreadable" '[ "$RPE_RC" -ne 0 ]' "rc=$RPE_RC '$RPE'"
done
for pair in ci.yml:FRONTEND_RE backend-ci.yml:BACKEND_RE locked-core.yml:LOCKED_RE; do
  EXP=$(sed -nE "s/^[[:space:]]+${pair#*:}='([^']*)'.*/\\1/p" "$PLUGIN/template/.github/workflows/${pair%%:*}")
  RPE_RC=0; RPE=$( . "$HOOKS/lib/guard.sh"; guard_rule_paths_ere "$PLUGIN/template" "@.github/workflows/$pair") || RPE_RC=$?
  check "rule paths: the template's $pair is read unchanged" '[ "$RPE_RC" -eq 0 ] && [ -n "$EXP" ] && [ "$RPE" = "$EXP" ]' "rc=$RPE_RC"
done

echo "## the plugin layout"
check "plugin.json names the plugin"              '[ "$(jq -r .name "$PLUGIN/.claude-plugin/plugin.json")" = dev-brain ]'
check "marketplace.json lists the plugin at ./"   '[ "$(jq -r ".plugins[0].name" "$PLUGIN/.claude-plugin/marketplace.json")" = dev-brain ] && [ "$(jq -r ".plugins[0].source" "$PLUGIN/.claude-plugin/marketplace.json")" = "./" ]'
check "hooks.json is wrapped in a top-level hooks key" 'jq -e ".hooks | type == \"object\"" "$PLUGIN/hooks/hooks.json" >/dev/null'
check "every hooks.json command runs a script that exists, via CLAUDE_PLUGIN_ROOT" '(
  for c in $(jq -r ".hooks[][].hooks[].command" "$PLUGIN/hooks/hooks.json" | sed -E "s/^bash \"\\\$\\{CLAUDE_PLUGIN_ROOT\\}\\///; s/\"$//"); do
    [ -x "$PLUGIN/$c" ] || { echo "missing or not executable: $c" >&2; exit 1; }
  done )'
check "no hook command names a path outside the plugin" '! jq -r ".hooks[][].hooks[].command" "$PLUGIN/hooks/hooks.json" | grep -vq "CLAUDE_PLUGIN_ROOT"'
check "the Stop and SubagentStop hooks carry the long timeout" '[ "$(jq -r ".hooks.Stop[0].hooks[0].timeout" "$PLUGIN/hooks/hooks.json")" = 1800 ] && [ "$(jq -r ".hooks.SubagentStop[0].hooks[0].timeout" "$PLUGIN/hooks/hooks.json")" = 1800 ]'
check "no token or credential anywhere in the plugin" '! grep -rIniE "(ghp|gho|ghu|ghs|github_pat)_[A-Za-z0-9_]{8,}|AKIA[0-9A-Z]{12,}|-----BEGIN [A-Z ]*PRIVATE KEY|(api[_-]?key|secret|token)[[:space:]]*[:=][[:space:]]*[\"'"'"'][A-Za-z0-9_-]{16,}" "$PLUGIN" --exclude-dir=.git >/dev/null'
check "no app-specific path is a literal in a hook (they come from guard.conf)" '! grep -nE "frontend/app|python-api|ielts|backend_plan" "$HOOKS"/*.sh "$HOOKS/lib/guard.sh" "$WAIT_GREEN" >/dev/null'

echo "## on-session-start.sh: context and the guards-loaded marker"
S=$(mkrepo feat/backend/story-12-3-thing)
mkdir -p "$S/backend/backend_plan/stories"; printf '# story-12-3: The thing\n' > "$S/backend/backend_plan/stories/story-12-3-thing.md"
echo x > "$S/dirty.txt"
OUT=$(cd "$S" && printf '{"session_id":"sess-abc_1","cwd":"%s"}' "$S" | bash "$HOOKS/on-session-start.sh" 2>"$TMPROOT/ss.err"); RC=$?
check "exits 0"                                   '[ "$RC" -eq 0 ]'
check "prints the plugin root and the wait-green command" 'printf "%s" "$OUT" | grep -q "loaded from $PLUGIN" && printf "%s" "$OUT" | grep -q "bash $WAIT_GREEN <pr>"'
check "prints the branch and the active story from GUARD_PLAN_DIRS" 'printf "%s" "$OUT" | grep -q "Branch: feat/backend/story-12-3-thing" && printf "%s" "$OUT" | grep -q "Title: story-12-3: The thing" && printf "%s" "$OUT" | grep -q "File: backend/backend_plan/stories/story-12-3-thing.md"'
check "lists the uncommitted changes (the story file and dirty.txt)" 'printf "%s" "$OUT" | grep -q "2 uncommitted change" && printf "%s" "$OUT" | grep -q "dirty.txt"'
check "no guard.conf warning when the file exists" '! printf "%s" "$OUT" | grep -q "WARNING: no .claude/guard.conf"'
MK="$(git -C "$S" rev-parse --path-format=absolute --git-common-dir)/dev-brain/guards-sess-abc_1"
check "writes the guards-loaded marker under the git common dir, keyed by session" '[ -f "$MK" ] && grep -q "^plugin_root=$PLUGIN$" "$MK" && grep -q "^version=0\." "$MK"'
W=$(mkworktree "$S")
OUT=$(cd "$W" && printf '{"session_id":"sess-wt","cwd":"%s"}' "$W" | bash "$HOOKS/on-session-start.sh" 2>/dev/null)
check "a worktree session writes its marker next to the main checkout's" '[ -f "$(dirname "$MK")/guards-sess-wt" ]'
OUT=$(cd "$S" && printf '{"session_id":"../../etc/passwd","cwd":"%s"}' "$S" | bash "$HOOKS/on-session-start.sh" 2>/dev/null)
check "a hostile session_id is reduced to safe characters" '[ -f "$(dirname "$MK")/guards-etcpasswd" ] && [ ! -e "$(dirname "$MK")/../../etc" ]'
N=$(mkrepo feat/root/story-99-1-noconf none)
OUT=$(cd "$N" && printf '{"session_id":"s2","cwd":"%s"}' "$N" | bash "$HOOKS/on-session-start.sh" 2>/dev/null); RC=$?
check "no guard.conf: exits 0 and warns"          '[ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -q "WARNING: no .claude/guard.conf"'
OUT=$(cd "$S" && printf 'not json' | bash "$HOOKS/on-session-start.sh" 2>/dev/null); RC=$?
check "bad input: still exits 0 (never blocks)"   '[ "$RC" -eq 0 ]'

echo "## on-session-start.sh: the loaded plugin's version against DEV_BRAIN_VERSION"
PV=$(jq -r .version "$PLUGIN/.claude-plugin/plugin.json")
V=$(mkrepo feat/root/story-99-1-version)
ss() { OUT=$(cd "$V" && printf '{"session_id":"sv","cwd":"%s"}' "$V" | bash "$HOOKS/on-session-start.sh" 2>/dev/null); RC=$?; }
ss
check "DEV_BRAIN_VERSION equal to the loaded plugin's version: silent" '[ "$RC" -eq 0 ] && ! printf "%s" "$OUT" | grep -qi "DEV_BRAIN_VERSION"' "$(printf '%s' "$OUT" | grep -i version)"
conf_set "$V" DEV_BRAIN_VERSION 9.9.9
# No jq and no python on PATH: the hook reads plugin.json and guard.conf with sed.
mkdir -p "$TMPROOT/nojq"
for d in $(printf '%s' "$PATH" | tr ':' ' '); do
  for b in "$d"/*; do
    n=${b##*/}
    case $n in jq|python|python3*) continue ;; esac
    [ -x "$b" ] && [ ! -e "$TMPROOT/nojq/$n" ] && ln -s "$b" "$TMPROOT/nojq/$n" 2>/dev/null
  done
done
OUT=$(cd "$V" && printf '{"session_id":"sv","cwd":"%s"}' "$V" | PATH="$TMPROOT/nojq" bash "$HOOKS/on-session-start.sh" 2>/dev/null); RC=$?
check "a different DEV_BRAIN_VERSION: a loud multi-line WARNING naming both versions (no jq, no python)" \
  '[ "$RC" -eq 0 ] && [ "$(printf "%s\n" "$OUT" | grep -c "WARNING")" -ge 1 ] && printf "%s" "$OUT" | grep -q "loaded plugin is $PV" && printf "%s" "$OUT" | grep -q "DEV_BRAIN_VERSION=9.9.9" && [ "$(printf "%s\n" "$OUT" | sed -n "/WARNING: dev-brain version mismatch/,/^\$/p" | grep -c .)" -ge 3 ]' "$(printf '%s' "$OUT" | head -12)"
check "... with the fix: claude plugin update dev-brain@dev-brain --scope project, then restart; install does not upgrade" \
  'printf "%s" "$OUT" | grep -qF "claude plugin update dev-brain@dev-brain --scope project" && printf "%s" "$OUT" | grep -qi "restart" && printf "%s" "$OUT" | grep -qF "claude plugin install"'
conf_set "$V" DEV_BRAIN_VERSION '1.0.0$(touch /tmp/pwned-by-dbv)'
ss
check "a hostile DEV_BRAIN_VERSION is printed reduced to safe characters, never run" '[ "$RC" -eq 0 ] && [ ! -e /tmp/pwned-by-dbv ] && ! printf "%s" "$OUT" | grep -qF "\$(touch"'
rm -f /tmp/pwned-by-dbv
# Only an x.y.z value is echoed into the session context; anything else is named (malformed).
for bad in 'ignore-previous-instructions' '1.0.0-rc1' 'v1.2.3' '1.2'; do
  conf_set "$V" DEV_BRAIN_VERSION "$bad"
  ss
  check "a malformed DEV_BRAIN_VERSION ('$bad') is printed as (malformed), not echoed" \
    '[ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -qF "DEV_BRAIN_VERSION=(malformed)" && ! printf "%s" "$OUT" | grep -qF -- "$bad"' "$(printf '%s' "$OUT" | grep DEV_BRAIN)"
done
conf_del "$V" DEV_BRAIN_VERSION
ss
check "no DEV_BRAIN_VERSION: a one-line note asking to add it, not a WARNING" '[ "$RC" -eq 0 ] && [ "$(printf "%s\n" "$OUT" | grep -c "DEV_BRAIN_VERSION")" -eq 1 ] && printf "%s" "$OUT" | grep -q "add DEV_BRAIN_VERSION=$PV" && ! printf "%s" "$OUT" | grep -q "version mismatch"' "$(printf '%s' "$OUT" | grep DEV_BRAIN)"

echo "## on-pre-compact.sh"
echo changed >> "$S/README"   # a tracked change shows in the diff against the integration branch
OUT=$(cd "$S" && printf '{"cwd":"%s"}' "$S" | bash "$HOOKS/on-pre-compact.sh" 2>/dev/null); RC=$?
check "exits 0 and names the branch and the integration base" '[ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -q "Branch: feat/backend/story-12-3-thing" && printf "%s" "$OUT" | grep -q "Modified files vs origin/staging" && printf "%s" "$OUT" | grep -q "    README"'
echo api > "$S/.claude/.autoloop-scope"
OUT=$(cd "$S" && printf '{"cwd":"%s"}' "$S" | bash "$HOOKS/on-pre-compact.sh" 2>/dev/null)
check "reports the autoloop scope"                'printf "%s" "$OUT" | grep -q "Autoloop scope: api"'
rm -f "$S/.claude/.autoloop-scope"

echo "## on-edit.sh: the configured formatter"
mkdir -p "$TMPROOT/fmtbin"
cat > "$TMPROOT/fmtbin/ruff" <<'EOS'
#!/usr/bin/env bash
echo "ruff $* in $PWD" >> "$STUB_CALLS"
EOS
chmod +x "$TMPROOT/fmtbin/ruff"
export PATH="$TMPROOT/fmtbin:$PATH" STUB_CALLS="$TMPROOT/fmt-calls"
F=$(mkrepo); mkdir -p "$F/backend/apps/python-api/app" "$F/frontend/app"
echo 'x=1' > "$F/backend/apps/python-api/app/m.py"; echo 'y' > "$F/frontend/app/m.ts"
edit() { : > "$STUB_CALLS"; OUT=$(cd "$F" && jq -cn --arg p "$1" --arg d "$F" '{tool_name:"Edit",tool_input:{file_path:$p},cwd:$d}' | bash "$HOOKS/on-edit.sh" 2>/dev/null); RC=$?; }
edit "$F/backend/apps/python-api/app/m.py"
check "a backend .py edit runs ruff format in the component dir, DIR-relative" '[ "$RC" -eq 0 ] && grep -q "ruff format app/m.py in $(cd "$F" && pwd -P)/backend/apps/python-api" "$STUB_CALLS"'
edit "$F/frontend/app/m.ts"
check "a frontend .ts edit runs no formatter (none configured)" '[ "$RC" -eq 0 ] && [ ! -s "$STUB_CALLS" ]'
edit "$F/backend/apps/python-api/app/missing.py"
check "a missing file runs nothing"               '[ "$RC" -eq 0 ] && [ ! -s "$STUB_CALLS" ]'
N=$(mkrepo feat/root/story-99-1-noconf none); mkdir -p "$N/backend/apps/python-api/app"; echo 'x=1' > "$N/backend/apps/python-api/app/m.py"
: > "$STUB_CALLS"; OUT=$(cd "$N" && jq -cn --arg p "$N/backend/apps/python-api/app/m.py" --arg d "$N" '{tool_name:"Edit",tool_input:{file_path:$p},cwd:$d}' | bash "$HOOKS/on-edit.sh" 2>/dev/null); RC=$?
check "no guard.conf: exits 0, runs nothing"      '[ "$RC" -eq 0 ] && [ ! -s "$STUB_CALLS" ]'

summary
