#!/usr/bin/env bash
# Self-test for scripts/update-plugin.sh, against stubs only: no network, no
# login, no real `claude plugin` command, no push.
#
# Fixtures, all in a temp dir:
#   - a fake dev-brain checkout: a real git repository with plugin.json, a
#     CHANGELOG whose entries carry their "Upgrading from" blocks, commits
#     tagged v0.1.5 (lightweight), v0.1.6 (annotated) and v0.1.7
#     (lightweight) on main, a bare `origin` reached through a
#     url.<bare>.insteadOf rule (so the configured origin URL is the GitHub
#     one and `git fetch` still works offline), a local-only side commit
#     tagged v0.1.8 (not on origin/main) and an untagged branch `wip`. Its
#     scripts/ci/sync-brain.sh and hooks/tests/check-conf.sh are stubs:
#     SYNC_CHECK_RC is the --check exit before a sync (default 1, drift),
#     SYNC_POST_CHECK_RC the --check exit once the sync wrote (default 0),
#     SYNC_RC the write run's (default 0; it appends to .github/synced.txt),
#     CHECKCONF_RC check-conf's. Its scripts/plan_lint.py (with the other
#     scripts/*.py it imports, scripts/docs/ and skills/plan-templates/) is
#     the real one, copied;
#   - a consumer: a bare origin with main and staging, cloned and on staging,
#     with a committed .claude/settings.json in an unusual key order and
#     layout (modelled on template/.claude/settings.example.json), a
#     guard.conf (CONF_STYLE plain | quoted | absent for the
#     DEV_BRAIN_VERSION line) and stub consumer checks (.github/scripts/
#     lint-shell.sh exits LINT_RC; test-brain-guard.sh; plan-lint-ci.sh);
#     CONS_PLAN=pass | nodoc adds plan_sync/board.config.json, one empty plan
#     and (pass only) the one arch doc it lists;
#   - a stub `claude` that logs every call and, by knob, reproduces what was
#     observed or feared:
#       plugin marketplace update <m>   CLAUDE_MKT_UPDATE_FAIL=1: exit 1
#       plugin update <id> --scope project
#                                       CLAUDE_UPDATE_MODE=reorder (keys
#                                       reordered), dropauto (also autoUpdate
#                                       dropped), extra (also a new
#                                       permission); CLAUDE_NOT_INSTALLED=1:
#                                       exit 1 ("not installed")
#       plugin install <id> --scope project
#                                       CLAUDE_INSTALL_NEEDS_ADD=1: fails until
#                                       `marketplace add` ran
#       plugin marketplace add <r>#<ref> --scope project
#                                       reorders and drops autoUpdate
#     A successful update or install records the project in
#     $CLAUDE_CONFIG_DIR/plugins/installed_plugins.json at the working
#     settings' ref and guard.conf's DEV_BRAIN_VERSION, or at
#     CLAUDE_INSTALLED_SHA / CLAUDE_INSTALLED_VERSION; CLAUDE_NO_RECORD=1
#     records nothing.
# Each case runs with HOME and CLAUDE_CONFIG_DIR in its own directory, so the
# real ~/.claude is never read. REC_AT="<version> <sha>" writes an install
# record for the consumer before the run; USER_SETTINGS writes a user-level
# settings.json there. The default mode (no flag) is the "after the merge"
# run; --prepare the bump preparation; --check the read-only report.
# shellcheck disable=SC2016,SC2034  # check expressions are eval'd later and read the variables
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
PLUGIN=$(cd "$HERE/../../.." && pwd -P)
SRC="$PLUGIN/scripts/update-plugin.sh"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/update-plugin-test.XXXXXX")
TMP=$(cd "$TMP" && pwd -P)
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); echo "PASS  $1"; else FAIL=$((FAIL + 1)); echo "FAIL  $1"; printf '%s\n' "$OUT" | tail -30 | sed 's/^/      | /'; fi; }

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export GIT_CONFIG_NOSYSTEM=1
unset DEV_BRAIN_ROOT GITHUB_ENV

# ---- the fake dev-brain checkout
FP="$TMP/devbrain"; BARE="$TMP/devbrain-origin.git"
GHURL=https://github.com/grace188031/dev-brain.git
mkdir -p "$FP/scripts/ci" "$FP/hooks/tests" "$FP/.claude-plugin"
[ -f "$SRC" ] && cp "$SRC" "$FP/scripts/update-plugin.sh"
mkdir -p "$FP/scripts/lib" && cp "$PLUGIN/scripts/lib/plugin-install.sh" "$FP/scripts/lib/"
mkdir -p "$FP/scripts/docs" "$FP/skills"
cp "$PLUGIN/scripts/"*.py "$FP/scripts/"
cp "$PLUGIN/scripts/docs/"*.py "$FP/scripts/docs/"
cp -R "$PLUGIN/skills/plan-templates" "$FP/skills/"
cat > "$FP/scripts/ci/sync-brain.sh" <<'EOF'
#!/usr/bin/env bash
echo "sync-brain $*" >> "$UP_LOG"
root=""; chk=no
while [ $# -gt 0 ]; do case $1 in --root) root=$2; shift 2 ;; --check) chk=yes; shift ;; *) shift ;; esac; done
if [ "$chk" = no ]; then rc=${SYNC_RC:-0}
elif [ -f "$root/.github/synced.txt" ]; then rc=${SYNC_POST_CHECK_RC:-0}
else rc=${SYNC_CHECK_RC:-1}; fi
case $rc in
  0) echo "sync-brain: no drift" ;;
  1) echo "sync-brain: keep: .github/workflows/ci.yml: consumer has: build"; echo "sync-brain: drift: .github/workflows/ci.yml"; echo "sync-brain: 1 file(s) differ from the pinned dev-brain template" ;;
  3) echo "sync-brain: CLAUDE.md has no dev-brain core markers" >&2 ;;
  4) echo "sync-brain: keep: .github/workflows/ci.yml: no keep markers; template has: build" >&2 ;;
esac
if [ "$chk" = no ] && [ "$rc" = 0 ]; then mkdir -p "$root/.github"; echo synced >> "$root/.github/synced.txt"; fi
if [ "$chk" = no ] && [ "${SYNC_TAMPER:-0}" = 1 ]; then echo "# a local line" >> "$root/.github/scripts/lint-shell.sh"; fi
exit "$rc"
EOF
# The template copies of the consumer scripts --prepare may run; the consumer starts with
# byte-identical copies. test-detect-changes.sh carries a keep block, as the real one does.
mkdir -p "$FP/template/.github/scripts" "$FP/template/.claude/scripts/tests"
printf '#!/usr/bin/env bash\necho lint-shell >> "$UP_LOG"\nexit "${LINT_RC:-0}"\n' > "$FP/template/.github/scripts/lint-shell.sh"
printf '#!/usr/bin/env bash\necho "plan-lint-ci $* root=${DEV_BRAIN_ROOT:-}" >> "$UP_LOG"\n' > "$FP/template/.github/scripts/plan-lint-ci.sh"
printf '#!/usr/bin/env bash\necho test-brain-guard >> "$UP_LOG"\n' > "$FP/template/.claude/scripts/tests/test-brain-guard.sh"
printf '#!/usr/bin/env bash\necho test-detect-changes >> "$UP_LOG"\n# sync-brain:keep project-locked-cases\n# sync-brain:end project-locked-cases\n' > "$FP/template/.github/scripts/test-detect-changes.sh"
cat > "$FP/hooks/tests/check-conf.sh" <<'EOF'
#!/usr/bin/env bash
echo "check-conf $*" >> "$UP_LOG"
echo "check-conf: ${1:-.}/.claude/guard.conf"
exit "${CHECKCONF_RC:-0}"
EOF
CL5='## v0.1.5

Upgrading from v0.1.4, in the pin-bump PR:

1. UPG-015-A the old step.
'
CL6='## v0.1.6

Tagged on something.

Upgrading from v0.1.5, in the pin-bump PR:

1. UPG-016-A set the ref.
2. UPG-016-B run the sync.
'
CL7='## v0.1.7

Notes for 0.1.7.

Upgrading from v0.1.6, in the pin-bump PR:

1. UPG-017-A set the ref.
   UPG-017-A2 an indented continuation line.
2. UPG-017-B hand edit the keep block.
'
fp_commit() { # <version> <changelog>
  printf '{"name":"dev-brain","version":"%s"}\n' "$1" > "$FP/.claude-plugin/plugin.json"
  printf '# Changelog\n\n%s' "$2" > "$FP/CHANGELOG.md"
  git -C "$FP" add -A && git -C "$FP" commit -qm "v$1"
}
git -C "$FP" init -q -b main 2>/dev/null || { git -C "$FP" init -q && git -C "$FP" symbolic-ref HEAD refs/heads/main; }
fp_commit 0.1.5 "$CL5"; git -C "$FP" tag v0.1.5
fp_commit 0.1.6 "$CL6
$CL5"; git -C "$FP" tag -a -m v0.1.6 v0.1.6
fp_commit 0.1.7 "$CL7
$CL6
$CL5"; git -C "$FP" tag v0.1.7
REF5=$(git -C "$FP" rev-parse 'v0.1.5^{commit}')
REF6=$(git -C "$FP" rev-parse 'v0.1.6^{commit}')
REF7=$(git -C "$FP" rev-parse 'v0.1.7^{commit}')
git clone -q --bare "$FP" "$BARE"
git -C "$FP" remote add origin "$GHURL"
git -C "$FP" config "url.$BARE.insteadOf" "$GHURL"
git -C "$FP" fetch -q origin
# a release tag on a commit that is not on origin/main, and an untagged commit
git -C "$FP" checkout -q -b side
fp_commit 0.1.8 "## v0.1.8

Upgrading from v0.1.7, in the pin-bump PR:

1. UPG-018-A
$CL7
$CL6
$CL5"; git -C "$FP" tag v0.1.8
git -C "$FP" checkout -q -b wip v0.1.7
echo "# wip" > "$FP/WIP.md"; git -C "$FP" add -A; git -C "$FP" commit -qm wip
git -C "$FP" checkout -q v0.1.7
OTHER_SHA=0123456789abcdef0123456789abcdef01234567

# ---- the stub claude
SB="$TMP/stubs"; mkdir -p "$SB"
cat > "$SB/claude" <<'EOF'
#!/usr/bin/env bash
echo "claude $*" >> "$UP_LOG"
S=.claude/settings.json
record() {
  local sha ver
  [ "${CLAUDE_NO_RECORD:-0}" = 1 ] && return 0
  sha=${CLAUDE_INSTALLED_SHA:-$(jq -r '.extraKnownMarketplaces[].source.ref' "$S")}
  ver=${CLAUDE_INSTALLED_VERSION:-$(sed -nE "s/^DEV_BRAIN_VERSION=['\"]?([0-9.]+).*/\1/p" .claude/guard.conf | tail -1)}
  mkdir -p "$CLAUDE_CONFIG_DIR/plugins"
  jq -n --arg id "$1" --arg sha "$sha" --arg pp "$PWD" --arg v "$ver" \
     --arg usha "${CLAUDE_USER_SHA:-}" --arg uver "${CLAUDE_USER_VERSION:-0.1.4}" \
     --arg lsha "${CLAUDE_LOCAL_SHA:-}" --arg lfirst "${CLAUDE_LOCAL_FIRST:-0}" \
    '{scope: "project", version: $v, gitCommitSha: $sha, projectPath: $pp} as $p
     | (if $lsha == "" then [] else [{scope: "local", version: $v, gitCommitSha: $lsha, projectPath: $pp}] end) as $l
     | (if $usha == "" then [] else [{scope: "user", version: $uver, gitCommitSha: $usha}] end) as $u
     | {version: 2, plugins: {($id): ($u + (if $lfirst == "1" then $l + [$p] else [$p] + $l end))}}' \
    > "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
}
rewrite() { jq "$1" "$S" > "$S.t" && mv "$S.t" "$S"; }
case "$1 $2 ${3:-}" in
  "plugin marketplace update")
    if [ "${CLAUDE_MKT_UPDATE_FAIL:-0}" = 1 ]; then echo "✘ Marketplace '$4' not found" >&2; exit 1; fi
    echo "✔ Successfully updated marketplace: $4"; exit 0 ;;
  "plugin marketplace add")
    touch "$UP_STATE/mkt-added"
    rewrite '{enabledPlugins} + (del(.enabledPlugins) | .extraKnownMarketplaces |= with_entries(.value |= del(.autoUpdate)))'
    echo "✔ Successfully added marketplace: dev-brain"; exit 0 ;;
esac
case "$1 $2" in
  "plugin update")
    if [ "${CLAUDE_NOT_INSTALLED:-0}" = 1 ]; then echo "✘ Failed to update plugin \"$3\": plugin is not installed" >&2; exit 1; fi
    case ${CLAUDE_UPDATE_MODE:-none} in
      reorder) rewrite '{hooks} + del(.hooks)' ;;
      dropauto) rewrite '{hooks} + del(.hooks) | .extraKnownMarketplaces |= with_entries(.value |= del(.autoUpdate))' ;;
      extra) rewrite '{hooks} + del(.hooks) | .permissions = {"allow":["Bash(curl:*)"]}' ;;
    esac
    [ "${CLAUDE_TOUCH:-0}" != 1 ] || echo '{}' > .claude/stray.json
    record "$3"; echo "✔ Plugin \"$3\" updated"; exit 0 ;;
  "plugin install")
    if [ "${CLAUDE_INSTALL_NEEDS_ADD:-0}" = 1 ] && [ ! -f "$UP_STATE/mkt-added" ]; then
      echo "✘ Failed to install plugin \"$3\": Plugin \"${3%@*}\" not found in marketplace \"${3#*@}\"" >&2; exit 1
    fi
    record "$3"; echo "✔ Successfully installed plugin: $3 (scope: project)"; exit 0 ;;
esac
echo "stub claude: unexpected: $*" >&2; exit 99
EOF
chmod +x "$SB/claude"

# ---- the consumer
# settings_json <ref>: the committed settings, keys in an unusual order and layout.
settings_json() {
  cat <<EOF
{
  "enabledPlugins": { "dev-brain@dev-brain": true },
  "permissions": {"allow": ["Bash(ls:*)"]},
  "extraKnownMarketplaces": {
      "dev-brain": {
          "autoUpdate": false,
          "source": {"ref" : "$1", "repo": "grace188031/dev-brain",
                     "source": "github"}
      }
  },
  "hooks": { "SessionStart": [ { "matcher": "", "hooks": [ { "type": "command", "command": "true" } ] } ] }
}
EOF
}
# guard_conf <version>: the committed guard.conf, its version line per CONF_STYLE.
guard_conf() {
  printf '# .claude/guard.conf (test fixture)\nGUARD_PROTECTED_BRANCHES='"'"'main staging'"'"'\nGUARD_DEFAULT_BRANCH=main\nGUARD_INTEGRATION_BRANCH=staging\n'
  case $CONF_STYLE in
    plain) printf 'DEV_BRAIN_VERSION=%s\n' "$1" ;;
    quoted) printf "DEV_BRAIN_VERSION='%s'\n" "$1" ;;
    absent) ;;
  esac
  printf 'GUARD_REVIEW_LABEL=security-reviewed\nGUARD_EXPECTED_ROW='"'"'CI|build'"'"'\n# a comment after the last GUARD_ line\n#GUARD_PROJECT_NICKNAME='"'"'x'"'"'\n'
}
# make_consumer <dir>: a bare origin with main and staging, cloned at <dir>/app on staging.
make_consumer() {
  local d=$1 w="$1/seed"
  mkdir -p "$w/.claude/scripts/tests" "$w/.github/scripts"
  git -C "$w" init -q
  if [ -n "$CONS_JQ" ]; then settings_json "$CONS_REF" | jq "$CONS_JQ" > "$w/.claude/settings.json"
  else settings_json "$CONS_REF" > "$w/.claude/settings.json"; fi
  guard_conf "$CONS_VER" > "$w/.claude/guard.conf"
  cp "$FP/template/.github/scripts/lint-shell.sh" "$FP/template/.github/scripts/plan-lint-ci.sh" \
     "$FP/template/.github/scripts/test-detect-changes.sh" "$w/.github/scripts/"
  cp "$FP/template/.claude/scripts/tests/test-brain-guard.sh" "$w/.claude/scripts/tests/"
  if [ -n "$CONS_PLAN" ]; then
    mkdir -p "$w/plan_sync" "$w/app/app_plan"
    printf '{"plans": [{"component": "app", "path": "app/app_plan/plan.json"}], "archDocs": ["plan_sync/ARCHITECTURE.md"]}\n' > "$w/plan_sync/board.config.json"
    printf '{"epics": [], "bugs": []}\n' > "$w/app/app_plan/plan.json"
    [ "$CONS_PLAN" != pass ] || printf '# Architecture\n' > "$w/plan_sync/ARCHITECTURE.md"
  fi
  echo "# app" > "$w/README.md"
  git -C "$w" add -A && git -C "$w" commit -qm app
  git -C "$w" branch -M main
  git -C "$w" branch staging
  git clone -q --bare "$w" "$d/origin.git"
  git clone -q "$d/origin.git" "$d/app" 2>/dev/null
  git -C "$d/app" checkout -q staging
  rm -rf "$w"
}

# run_case [VAR=value ...] -- <args>: a fresh consumer, then the script from it.
# Sets OUT, RC, LOG, P (the case dir), C (the consumer clone), BASE (origin/staging's commit).
CONS_REF=$REF6; CONS_VER=0.1.6; CONF_STYLE=plain; CONS_JQ=""; PLUG_AT=v0.1.7; PREP=""; REC_AT=""; REC_ENTRIES=""; USER_SETTINGS=""; CONS_PLAN=""
run_case() {
  local envs=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  local n=$((PASS + FAIL)); P="$TMP/case$n"; rm -rf "$P"; mkdir -p "$P/state"
  : > "$P/log"
  make_consumer "$P"; C="$P/app"
  BASE=$(git -C "$C" rev-parse HEAD)
  git -C "$FP" checkout -q "$PLUG_AT"
  [ -z "$PREP" ] || (cd "$C" && eval "$PREP")
  mkdir -p "$P/config/plugins" "$P/home"
  if [ -n "$REC_AT" ]; then
    jq -n --arg pp "$C" --arg v "${REC_AT% *}" --arg sha "${REC_AT#* }" \
      '{version: 2, plugins: {"dev-brain@dev-brain": [{scope: "project", version: $v, gitCommitSha: $sha, projectPath: $pp}]}}' > "$P/config/plugins/installed_plugins.json"
  fi
  if [ -n "$REC_ENTRIES" ]; then
    jq -n --arg pp "$C" --arg t "$REF7" --arg o "$OTHER_SHA" --arg op "$TMP" "{version: 2, plugins: {\"dev-brain@dev-brain\": $REC_ENTRIES}}" \
      > "$P/config/plugins/installed_plugins.json"
  fi
  [ -z "$USER_SETTINGS" ] || printf '%s\n' "$USER_SETTINGS" > "$P/config/settings.json"
  OUT=$(cd "$C" && env PATH="$SB:$PATH" UP_LOG="$P/log" UP_STATE="$P/state" CLAUDE_CONFIG_DIR="$P/config" HOME="$P/home" \
        ${envs[@]+"${envs[@]}"} "$BASH" "$FP/scripts/update-plugin.sh" "$@" 2>&1); RC=$?
  LOG=$(cat "$P/log")
}
calls() { sed -E 's/[0-9a-f]{40}/<sha>/g' <<< "$LOG" | sed "s#$P/app#<c>#g; s#$FP#<plugin>#g"; }
has() { grep -qF -- "$1" <<< "$OUT"; }
logged() { grep -qF -- "$1" <<< "$LOG"; }
notdone() { sed -n '/Not done/,$p' <<< "$OUT"; }
done_line() { grep -F 'update-plugin: Done:' <<< "$OUT"; }
branch() { git -C "$C" rev-parse --abbrev-ref HEAD; }
BR=chore/root/dev-brain-v0.1.7
# nothing_written: still on staging, no new branch, a clean tree, no commit.
nothing_written() { [ "$(branch)" = staging ] && [ -z "$(git -C "$C" status --porcelain)" ] && ! git -C "$C" show-ref -q --verify "refs/heads/$BR" && [ "$(git -C "$C" rev-parse HEAD)" = "$BASE" ]; }
# settings_is <ref>: the settings file is the committed one with only the ref string replaced.
settings_is() { [ "$(git -C "$C" show "HEAD:.claude/settings.json" | sed "s/$CONS_REF/$1/")" = "$(cat "$C/.claude/settings.json")" ]; }
# line_of <pattern> <file>: the first line number matching.
line_of() { grep -n -- "$1" "$2" | head -1 | cut -d: -f1; }

# 1. happy path 0.1.6 -> 0.1.7
run_case -- --prepare
WANT='claude plugin marketplace update dev-brain
claude plugin update dev-brain@dev-brain --scope project
sync-brain --root <c> --check
sync-brain --root <c>
sync-brain --root <c> --check
lint-shell
test-brain-guard
check-conf <c>'
check "happy path: exit 0" '[ "$RC" -eq 0 ]'
check "happy path: the calls in order" '[ "$(calls)" = "$WANT" ]'
check "happy path: on the new branch, from origin/staging, nothing committed" '[ "$(branch)" = "$BR" ] && [ "$(git -C "$C" rev-parse HEAD)" = "$BASE" ]'
check "happy path: the branch tracks nothing (no accidental push target)" '! git -C "$C" rev-parse -q --verify "$BR@{upstream}" >/dev/null 2>&1'
check "happy path: settings.json = the committed file with only the ref string replaced" 'settings_is "$REF7"'
check "happy path: exactly one line of settings.json changed" '[ "$(git -C "$C" diff --numstat -- .claude/settings.json | cut -f1,2)" = "$(printf "1\t1")" ]'
check "happy path: DEV_BRAIN_VERSION replaced in place, nothing else in guard.conf" '[ "$(git -C "$C" show HEAD:.claude/guard.conf | sed "s/^DEV_BRAIN_VERSION=0.1.6\$/DEV_BRAIN_VERSION=0.1.7/")" = "$(cat "$C/.claude/guard.conf")" ] && ! git -C "$C" diff --quiet -- .claude/guard.conf'
check "happy path: the sync ran (its change is in the tree)" '[ -f "$C/.github/synced.txt" ]'
check "happy path: the 0.1.7 upgrade block printed verbatim, not older ones" 'has "Upgrading from v0.1.6, in the pin-bump PR:" && has "   UPG-017-A2 an indented continuation line." && has "UPG-017-B" && ! has "UPG-016-A" && ! has "UPG-015-A"'
check "happy path: the keep-block report is shown" 'has "sync-brain: keep: .github/workflows/ci.yml"'
check "happy path: status, diff stat and closing lines; nothing committed or pushed" 'has "M .claude/settings.json" && has "files changed" && has "review label" && has "restart" && has "/dev-brain:save" && has "Nothing was committed or pushed"'
check "happy path: the local plugin is verified, so the post-merge run is only a fallback" 'has "SessionStart must read \"dev-brain plugin 0.1.7 loaded\"" && has "only if a session does not read that"'
check "happy path: step 3 says plainly that the plugin on this machine is now the new version, before the merge" 'has "update-plugin: the dev-brain plugin on this machine is now v0.1.7 for this project, before the bump PR merges"'
check "... and that a session restarted before the merge, on the old pin, shows the mismatch warning (expected)" 'has "still pins v0.1.6" && has "shows the SessionStart warning \"dev-brain version mismatch\": expected until the PR merges"'
check "... the closing restart line repeats it" '[ "$(grep -c "warning \"dev-brain version mismatch\"" <<< "$OUT")" -eq 2 ]'
CONF_STYLE=absent
run_case -- --prepare
check "--prepare, the old checkout has no DEV_BRAIN_VERSION: no SessionStart mismatch warning is promised (it prints none)" '[ "$RC" -eq 0 ] && has "on this machine is now v0.1.7" && ! has "version mismatch"'
CONF_STYLE=plain
check "happy path: numbered steps, PASS lines per check" 'has "[0/5]" && has "[3/5]" && has "[5/5]" && has "PASS  bash .github/scripts/lint-shell.sh" && has "PASS  bash .claude/scripts/tests/test-brain-guard.sh"'
check "happy path: a synced script with keep blocks is not run here (CI runs it)" 'has "not run here: .github/scripts/test-detect-changes.sh" && ! logged test-detect-changes'
check "happy path: the install record matches the target" 'has "installed at the target $REF7" && ! has "WARNING"'
check "happy path: the pre-sync drift is information, the post-sync check a PASS, no FAIL line" 'has "the sync below writes it" && has "PASS  bash $FP/scripts/ci/sync-brain.sh --root $C --check" && ! has "FAIL" && ! has "check(s) failed"'
check "happy path: no plan_sync/board.config.json: the plan lint is skipped with one line" '[ "$(grep -c "plan lint" <<< "$OUT")" -eq 1 ] && has "no plan_sync/board.config.json"'

# 2. a jump over two releases: both blocks, oldest first
CONS_REF=$REF5; CONS_VER=0.1.5
run_case -- --prepare
check "jump 0.1.5 -> 0.1.7: exit 0, both upgrade blocks, oldest first, not 0.1.5's own" '[ "$RC" -eq 0 ] && has "UPG-016-A" && has "UPG-017-A" && ! has "UPG-015-A" && [ "$(grep -n UPG-016-A <<< "$OUT" | head -1 | cut -d: -f1)" -lt "$(grep -n UPG-017-A <<< "$OUT" | head -1 | cut -d: -f1)" ]'
check "jump 0.1.5 -> 0.1.7: settings ref replaced" 'settings_is "$REF7"'
run_case -- --check
check "--check behind by two: exit 1, lists v0.1.6 and v0.1.7, writes nothing, no claude or sync call" '[ "$RC" -eq 1 ] && has "v0.1.6" && has "v0.1.7" && nothing_written && [ -z "$LOG" ]'
CONS_REF=$REF6; CONS_VER=0.1.6

# 3. already up to date
CONS_REF=$REF7; CONS_VER=0.1.7
run_case SYNC_CHECK_RC=0 -- --prepare
check "up to date: exit 0, says so, no branch, no claude call, only the read-only sync check" '[ "$RC" -eq 0 ] && has "already" && nothing_written && ! logged claude && [ "$(calls)" = "sync-brain --root <c> --check" ]'
run_case -- --prepare
check "up to date with drifted synced files: exit 1 naming the drift, nothing written" '[ "$RC" -eq 1 ] && has "drifted" && nothing_written && ! logged claude'
REC_AT="0.1.7 $REF7"
run_case -- --check
REC_AT=""
check "--check up to date: exit 0, writes nothing, calls nothing" '[ "$RC" -eq 0 ] && has "up to date" && nothing_written && [ -z "$LOG" ]'
# downgrade: a 0.1.6 checkout against a 0.1.7 pin
PLUG_AT=v0.1.6
run_case -- --prepare
check "downgrade refused: exit 1, writes nothing, names --allow-downgrade" '[ "$RC" -eq 1 ] && has "--allow-downgrade" && nothing_written && [ -z "$LOG" ]'
run_case -- --prepare --allow-downgrade
check "downgrade allowed: exit 0, ref set to the 0.1.6 commit, DEV_BRAIN_VERSION=0.1.6" '[ "$RC" -eq 0 ] && settings_is "$REF6" && grep -qx "DEV_BRAIN_VERSION=0.1.6" "$C/.claude/guard.conf" && [ "$(branch)" = chore/root/dev-brain-v0.1.6 ]'
PLUG_AT=v0.1.7; CONS_REF=$REF6; CONS_VER=0.1.6

# 4. --check behind by one; --dry-run
run_case -- --check
check "--check behind: exit 1, names the newer release, writes nothing" '[ "$RC" -eq 1 ] && has "v0.1.7" && nothing_written && [ -z "$LOG" ]'
run_case -- --prepare --dry-run
check "--dry-run: exit 0, writes nothing, calls no claude and no sync" '[ "$RC" -eq 0 ] && nothing_written && [ -z "$LOG" ]'
check "--dry-run: prints the branch, both edits and every command" 'has "chore/root/dev-brain-v0.1.7" && has "+DEV_BRAIN_VERSION=0.1.7" && has "$REF7" && has "claude plugin marketplace update dev-brain" && has "claude plugin update dev-brain@dev-brain --scope project" && has "sync-brain.sh --root" && has "lint-shell.sh"'

# 5. a dirty consumer tree; the branch already exists
PREP='echo changed >> README.md'
run_case -- --prepare
check "dirty consumer tree: exit 1, nothing called, no branch" '[ "$RC" -eq 1 ] && has "not clean" && [ -z "$LOG" ] && [ "$(branch)" = staging ]'
# The branch exists: reused when it has no commits of its own (its tip is the start commit),
# refused otherwise; never deleted or forced.
PREP='git branch chore/root/dev-brain-v0.1.7'
run_case -- --prepare
check "local branch at the start commit (no commits of its own): reused, exit 0, edited there" '[ "$RC" -eq 0 ] && has "no commits of its own" && [ "$(branch)" = "$BR" ] && [ "$(git -C "$C" rev-parse HEAD)" = "$BASE" ] && settings_is "$REF7" && logged "claude plugin update"'
run_case -- --prepare --dry-run
check "--dry-run, local empty branch: says it would be reused, writes nothing" '[ "$RC" -eq 0 ] && has "would be checked out and reused" && [ -z "$LOG" ] && [ "$(branch)" = staging ] && [ -z "$(git -C "$C" status --porcelain)" ]'
PREP='git push -q origin staging:refs/heads/chore/root/dev-brain-v0.1.7 && git fetch -q origin'
run_case -- --prepare
check "branch only on origin, at the start commit: a local branch from the start, no tracking, exit 0" '[ "$RC" -eq 0 ] && [ "$(branch)" = "$BR" ] && [ "$(git -C "$C" rev-parse HEAD)" = "$BASE" ] && ! git -C "$C" rev-parse -q --verify "$BR@{upstream}" >/dev/null 2>&1 && settings_is "$REF7"'
run_case -- --prepare --dry-run
check "--dry-run, origin-only empty branch: says a local branch would be created, writes nothing" '[ "$RC" -eq 0 ] && has "only on origin" && [ -z "$LOG" ] && nothing_written'
PREP='git checkout -q -b chore/root/dev-brain-v0.1.7 && echo x > x.txt && git add x.txt && git commit -qm x && git checkout -q staging'
run_case -- --prepare
check "local branch with a commit of its own: refused, exit 1, no claude call, still on staging, the branch untouched" '[ "$RC" -eq 1 ] && has "already exists" && has "commits of its own" && [ -z "$LOG" ] && [ "$(branch)" = staging ] && [ -z "$(git -C "$C" status --porcelain)" ] && [ "$(git -C "$C" rev-parse "$BR~1")" = "$BASE" ]'
run_case -- --prepare --dry-run
check "--dry-run, branch with a commit: refused, exit 1" '[ "$RC" -eq 1 ] && has "already exists" && [ -z "$LOG" ]'
PREP='git checkout -q -b tmp && echo x > x.txt && git add x.txt && git commit -qm x && git push -q origin tmp:refs/heads/chore/root/dev-brain-v0.1.7 && git fetch -q origin && git checkout -q staging && git branch -q -D tmp'
run_case -- --prepare
check "origin-only branch with a commit: refused, exit 1, no local branch made" '[ "$RC" -eq 1 ] && has "already exists" && [ -z "$LOG" ] && nothing_written'
PREP='git checkout -q -b tmp && echo x > x.txt && git add x.txt && git commit -qm x && git push -q origin tmp:refs/heads/chore/root/dev-brain-v0.1.7 && git fetch -q origin && git checkout -q staging && git branch -q -D tmp && git branch chore/root/dev-brain-v0.1.7'
run_case -- --prepare
check "local (at the start) and origin (a commit) at different tips: refused, exit 1, still on staging" '[ "$RC" -eq 1 ] && has "different commits" && [ -z "$LOG" ] && [ "$(branch)" = staging ] && [ "$(git -C "$C" rev-parse "$BR")" = "$BASE" ]'
# U4 (review round): the decision reads origin's LIVE tip (git ls-remote), never a
# remote-tracking ref this run did not refresh; a branch behind the base is not "commits of its own".
PREP='git checkout -q -b tmp && echo x > x.txt && git add x.txt && git commit -qm x && git push -q origin tmp:refs/heads/chore/root/dev-brain-v0.1.7 && git update-ref -d refs/remotes/origin/chore/root/dev-brain-v0.1.7 && git checkout -q staging && git branch -q -D tmp && git branch chore/root/dev-brain-v0.1.7'
run_case -- --prepare
check "U4 local at the start, origin moved on and never fetched (no tracking ref): refused, no claude call, still on staging" '[ "$RC" -eq 1 ] && has "different commits" && [ -z "$LOG" ] && [ "$(branch)" = staging ] && ! git -C "$C" rev-parse -q --verify "refs/remotes/origin/$BR" >/dev/null'
PREP='git push -q origin staging:refs/heads/chore/root/dev-brain-v0.1.7 && git fetch -q origin && git checkout -q -b tmp && echo x > x.txt && git add x.txt && git commit -qm x && git push -q -f origin tmp:refs/heads/chore/root/dev-brain-v0.1.7 && git update-ref refs/remotes/origin/chore/root/dev-brain-v0.1.7 staging && git checkout -q staging && git branch -q -D tmp'
run_case -- --prepare
check "U4 a stale tracking ref at the start, origin moved on: refused (the live tip decides), nothing written" '[ "$RC" -eq 1 ] && has "already exists" && [ -z "$LOG" ] && nothing_written'
PREP='git branch chore/root/dev-brain-v0.1.7 && echo y > y.txt && git add y.txt && git commit -qm y && git push -q origin staging'
run_case -- --prepare
check "U4 a local branch behind the base (an ancestor, no commits of its own): refused with delete-it, nothing deleted" '[ "$RC" -eq 1 ] && has "behind" && has "delete it" && ! has "has commits of its own" && [ -z "$LOG" ] && [ "$(branch)" = staging ] && [ "$(git -C "$C" rev-parse "$BR")" = "$BASE" ]'
PREP='git branch chore/root/dev-brain-v0.1.7 && printf "#!/bin/sh\nif [ \"\$(git symbolic-ref -q HEAD)\" = refs/heads/chore/root/dev-brain-v0.1.7 ]; then git update-ref --no-deref HEAD \"\$(git rev-parse HEAD)\"; fi\nexit 0\n" > .git/hooks/post-checkout && chmod +x .git/hooks/post-checkout'
run_case -- --prepare
check "U4 a reused branch whose checkout leaves HEAD detached: fails before any edit or claude call" '[ "$RC" -eq 1 ] && has "not on the branch" && [ -z "$LOG" ] && [ -z "$(git -C "$C" status --porcelain)" ]'
PREP=""
PREP=""

# 6. the dev-brain checkout: dirty, untagged, off origin/main, version argument
touch "$FP/stray.txt"
run_case -- --prepare
check "dirty dev-brain checkout: exit 1, nothing called, prints the checkout commands" '[ "$RC" -eq 1 ] && has "not clean" && has "checkout v0.1.7" && nothing_written && [ -z "$LOG" ]'
rm -f "$FP/stray.txt"
PLUG_AT=wip
run_case -- --prepare
check "untagged dev-brain checkout: exit 1, names the tag, prints the checkout command" '[ "$RC" -eq 1 ] && has "v0.1.7" && has "checkout v0.1.7" && nothing_written && [ -z "$LOG" ]'
PLUG_AT=v0.1.8
run_case -- --prepare
check "release not on origin/main: exit 1, says so, writes nothing" '[ "$RC" -eq 1 ] && has "origin/main" && nothing_written && [ -z "$LOG" ]'
PLUG_AT=v0.1.7
run_case -- --prepare 0.1.7
check "version argument equal to the checkout: exit 0" '[ "$RC" -eq 0 ]'
run_case -- --prepare 0.1.6
check "version argument differs from the checkout: exit 1, writes nothing, prints the checkout command" '[ "$RC" -eq 1 ] && has "checkout v0.1.6" && nothing_written && [ -z "$LOG" ]'

# 7. the pin in settings.json: refused shapes
CONS_JQ='.extraKnownMarketplaces["dev-brain"].source.repo = "someone-else/dev-brain"'
run_case -- --prepare
check "marketplace is not this checkout's origin: WARNING naming both, exit 1, nothing called" '[ "$RC" -eq 1 ] && has "WARNING" && has "someone-else/dev-brain" && has "grace188031/dev-brain" && has "--allow-other-marketplace" && nothing_written && [ -z "$LOG" ]'
run_case -- --prepare --allow-other-marketplace
check "--allow-other-marketplace: WARNING, then the run goes on" '[ "$RC" -eq 0 ] && has "WARNING" && logged "claude plugin update"'
CONS_JQ='.extraKnownMarketplaces.other = .extraKnownMarketplaces["dev-brain"]'
run_case -- --prepare
check "two marketplaces: exit 1, nothing called" '[ "$RC" -eq 1 ] && has "exactly one marketplace" && nothing_written && [ -z "$LOG" ]'
CONS_JQ='.extraKnownMarketplaces["dev-brain"].source.ref = "v0.1.6"'
run_case -- --prepare
check "a ref that is not 40 hex: exit 1, nothing called" '[ "$RC" -eq 1 ] && has "40 lower-case hex" && nothing_written && [ -z "$LOG" ]'
CONS_JQ='.enabledPlugins = {"--scope=user@dev-brain": true}'
run_case -- --prepare
check "a bad plugin id: exit 1 naming the key, nothing called" '[ "$RC" -eq 1 ] && has "--scope=user@dev-brain" && nothing_written && [ -z "$LOG" ]'
CONS_JQ='.extraKnownMarketplaces["dev-brain"].source.source = "git"'
run_case -- --prepare
check "a source that is not github: exit 1, nothing called" '[ "$RC" -eq 1 ] && nothing_written && [ -z "$LOG" ]'
# The shared helper's enabledPlugins rule (scripts/lib/plugin-install.sh, tested in
# full by test-new-app.sh): other marketplaces warn, a built-in one is silent.
CONS_JQ='.enabledPlugins += {"x@claude-plugins-official": true, "tool@other-market": true}'
run_case -- --prepare
check "a plugin of an undeclared marketplace: WARNING naming the key, the run goes on; a built-in one is silent" '[ "$RC" -eq 0 ] && has "WARNING: enabledPlugins \"tool@other-market\"" && ! has "\"x@claude-plugins-official\""'
CONS_JQ=""

# 8. claude's rewrites of settings.json, settled against the step-2 file
run_case CLAUDE_UPDATE_MODE=reorder -- --prepare
check "update reorders keys: exit 0, settings.json byte-identical to the step-2 file" '[ "$RC" -eq 0 ] && settings_is "$REF7" && has "reordered"'
run_case CLAUDE_UPDATE_MODE=dropauto -- --prepare
check "update reorders and drops autoUpdate: exit 0, byte-identical, says so" '[ "$RC" -eq 0 ] && settings_is "$REF7" && has "autoUpdate"'
run_case CLAUDE_UPDATE_MODE=extra -- --prepare
check "an unrelated rewrite: exit 1 with the diff, nothing restored, no sync" '[ "$RC" -eq 1 ] && has "Bash(curl:*)" && ! settings_is "$REF7" && ! logged sync-brain'
check "an unrelated rewrite: Done names the branch, both edits and the plugin update; Not done names the sync" 'grep -qF "$BR" <<< "$(done_line)" && grep -qF "DEV_BRAIN_VERSION=0.1.7" <<< "$(done_line)" && grep -qF "plugin updated" <<< "$(done_line)" && grep -qF "sync-brain.sh --root" <<< "$(notdone)" && has "Nothing was committed or pushed"'
run_case CLAUDE_NOT_INSTALLED=1 -- --prepare
check "plugin not installed: falls back to the install, exit 0" '[ "$RC" -eq 0 ] && [ "$(calls | grep "^claude")" = "$(printf "claude plugin marketplace update dev-brain\nclaude plugin update dev-brain@dev-brain --scope project\nclaude plugin install dev-brain@dev-brain --scope project")" ]'
run_case CLAUDE_NOT_INSTALLED=1 CLAUDE_INSTALL_NEEDS_ADD=1 CLAUDE_MKT_UPDATE_FAIL=1 -- --prepare
check "marketplace unknown and plugin not installed: marketplace add at the target, update, one install; settled" '[ "$RC" -eq 0 ] && logged "claude plugin marketplace add grace188031/dev-brain#$REF7 --scope project" && [ "$(grep -c "plugin install" <<< "$LOG")" -eq 1 ] && settings_is "$REF7"'
run_case CLAUDE_NOT_INSTALLED=1 CLAUDE_INSTALL_NEEDS_ADD=1 -- --prepare
check "not installed, the install needs the marketplace: update, install, marketplace add at the target, install; settled" '[ "$RC" -eq 0 ] && [ "$(calls | grep "^claude" | sed -n 3,5p)" = "$(printf "claude plugin install dev-brain@dev-brain --scope project\nclaude plugin marketplace add grace188031/dev-brain#<sha> --scope project\nclaude plugin install dev-brain@dev-brain --scope project")" ] && settings_is "$REF7"'
run_case CLAUDE_INSTALLED_SHA=$OTHER_SHA -- --prepare
check "--prepare, install record at another commit: exit 1, a FAIL line with both SHAs, the bump kept, the post-merge run named" '[ "$RC" -eq 1 ] && has "FAIL  the local plugin" && has "${OTHER_SHA:0:12}" && has "$REF7" && settings_is "$REF7" && has "after the PR merges, run bash"'
check "... an entry at an unrelated commit is a plain FAIL: never called expected, the post-merge run does not clear it" '! has "expected before the merge" && ! has "this is expected" && has "fix it before relying on the plugin on this machine"'
check "... the closing line asks to fix every FAIL, naming none as expected" 'has "1 check(s) failed (FAIL lines above): fix them in this branch before the PR; the edits are kept"'
check "... and step 3 does not claim the plugin on this machine is the new version" '! has "on this machine is now v0.1.7"'
# The one state the post-merge default run clears: every entry for this project still at the old pin.
run_case CLAUDE_INSTALLED_SHA="$REF6" CLAUDE_INSTALLED_VERSION=0.1.6 -- --prepare
check "--prepare, install record still at the old pin: exit 1, the FAIL line says it is expected before the merge and what clears it" '[ "$RC" -eq 1 ] && has "FAIL  the local plugin is not verified at v0.1.7 / $REF7 (above); the bump itself goes on. The install record still shows the old pin v0.1.6 / $REF6 for this project: before the bump PR merges this is expected, and it clears when you run bash $FP/scripts/update-plugin.sh (without --prepare) from the consumer after the merge"'
check "... the closing line names it as the expected FAIL" 'has "1 check(s) failed (FAIL lines above): of these, \"the local plugin is not verified\" is expected before the merge (run update-plugin.sh without --prepare after it); fix the others in this branch before the PR; the edits are kept"'
# States the post-merge run does not clear: plain FAIL wording.
run_case CLAUDE_INSTALLED_SHA="$REF6" CLAUDE_INSTALLED_VERSION=0.1.6 CLAUDE_USER_SHA="$OTHER_SHA" -- --prepare
check "--prepare, project entry at the old pin but a user-level install off the pin: plain FAIL, not expected" '[ "$RC" -eq 1 ] && has "FAIL  the local plugin" && ! has "expected before the merge" && ! has "this is expected"'
run_case CLAUDE_NO_RECORD=1 -- --prepare
check "--prepare, no install record file: plain FAIL, not expected" '[ "$RC" -eq 1 ] && has "FAIL  the local plugin" && has "missing or cannot be read" && ! has "expected before the merge" && ! has "this is expected"'

# 9. sync-brain exit codes
run_case SYNC_CHECK_RC=0 -- --prepare
check "sync --check finds no drift: the sync still runs, exit 0" '[ "$RC" -eq 0 ] && logged "sync-brain --root $C"'
run_case SYNC_CHECK_RC=3 -- --prepare
check "sync --check exit 3: exit 1 with its message, no write sync, edits kept" '[ "$RC" -eq 1 ] && has "exit 3" && has "core markers" && [ "$(grep -c sync-brain <<< "$LOG")" -eq 1 ] && settings_is "$REF7"'
check "sync --check exit 3: Done names the settled settings; Not done names the sync" 'grep -qF "equal to the edited file" <<< "$(done_line)" && grep -qF "sync-brain.sh --root" <<< "$(notdone)"'
run_case SYNC_CHECK_RC=4 -- --prepare
check "sync --check exit 4: exit 1 with its message" '[ "$RC" -eq 1 ] && has "exit 4" && has "no keep markers"'
run_case SYNC_RC=1 -- --prepare
check "the write sync fails (exit 1): exit 1 naming it, no consumer checks" '[ "$RC" -eq 1 ] && has "exit 1" && ! logged lint-shell'
run_case SYNC_CHECK_RC=1 SYNC_POST_CHECK_RC=0 -- --prepare
check "drift before the sync only: exit 0, zero failed checks, the drift shown as information" '[ "$RC" -eq 0 ] && ! has "check(s) failed" && ! grep -q "^FAIL" <<< "$OUT" && has "drift before the sync"'
run_case SYNC_POST_CHECK_RC=1 -- --prepare
check "drift left after the sync: one counted FAIL with its lines, the other checks ran, exit 1" '[ "$RC" -eq 1 ] && has "FAIL  bash $FP/scripts/ci/sync-brain.sh --root $C --check (exit 1)" && has "1 check(s) failed" && logged lint-shell && logged check-conf'

# 10. a failing consumer check is reported, the others still run, the edits stay
run_case LINT_RC=1 -- --prepare
check "a failing check: exit 1, FAIL line, the other checks ran, the report printed, edits kept" '[ "$RC" -eq 1 ] && has "FAIL  bash .github/scripts/lint-shell.sh" && logged test-brain-guard && logged check-conf && has "UPG-017-A" && settings_is "$REF7" && [ "$(branch)" = "$BR" ]'
run_case CHECKCONF_RC=1 -- --prepare
check "check-conf fails: exit 1, reported" '[ "$RC" -eq 1 ] && has "FAIL  bash $FP/hooks/tests/check-conf.sh"'
run_case -- --prepare --full
check "--full: plan-lint-ci.sh guards runs with DEV_BRAIN_ROOT=<this checkout>" '[ "$RC" -eq 0 ] && logged "plan-lint-ci guards root=$FP"'

# 10b. the new version's whole-repo plan lint against the consumer (real plan_lint.py)
CONS_PLAN=pass
run_case -- --prepare
check "plan lint, a passing consumer: a PASS line, no FAIL, exit 0, the dev-brain checkout left clean" '[ "$RC" -eq 0 ] && has "PASS  python3 $FP/scripts/plan_lint.py --root $C" && ! grep -q "^FAIL" <<< "$OUT" && [ -z "$(git -C "$FP" status --porcelain)" ]'
run_case -- --prepare --dry-run
check "--dry-run lists the plan lint command, runs nothing" '[ "$RC" -eq 0 ] && has "python3 $FP/scripts/plan_lint.py --root $C" && [ -z "$LOG" ] && nothing_written'
CONS_PLAN=nodoc
run_case -- --prepare
check "plan lint, a required doc missing: one counted FAIL, the linter item shown, fix-in-the-consumer line, exit 1" '[ "$RC" -eq 1 ] && has "FAIL  python3 $FP/scripts/plan_lint.py --root $C (exit 1)" && has "plan_sync/ARCHITECTURE.md is missing" && has "1 check(s) failed" && has "fixed in the consumer" && has "UPG-017-A" && settings_is "$REF7"'
check "plan lint, a required doc missing: the zero-count lines are not shown" '! has "story.malformed_id                     0"'
# U5 (review round): the generator checks CI runs are named (not run) when the config enables them.
CONS_PLAN=pass
PREP='jq ". + {generators: {schema: \"prisma/schema.prisma\", apiDir: \"api\"}}" plan_sync/board.config.json > g.json && mv g.json plan_sync/board.config.json && git commit -qam generators && git push -q origin staging'
run_case -- --prepare
check "U5 generators enabled: one informational line names both generator checks CI runs, they are not run" '[ "$(grep -c "not run here" <<< "$OUT" | tr -d " ")" -ge 1 ] && has "prisma_to_mermaid.py --root $C --check" && has "openapi_to_table.py --root $C --offline-check" && ! logged prisma_to_mermaid'
PREP=""
CONS_PLAN=""
# U5: no board config, and consumer CI runs plan-lint-ci.sh plans (it fails there without the file): a counted FAIL.
PREP='mkdir -p .github/workflows && printf "jobs:\n  x:\n    steps:\n      - run: bash .github/scripts/plan-lint-ci.sh plans\n" > .github/workflows/locked-core.yml && git add -A && git commit -qm wf && git push -q origin staging'
run_case -- --prepare
check "U5 no plan_sync/board.config.json while CI runs the plan lint: one counted FAIL naming the file, exit 1" '[ "$RC" -eq 1 ] && has "FAIL  plan_sync/board.config.json is missing" && has ".github/workflows/locked-core.yml" && has "1 check(s) failed"'
PREP=""
# Review round 2: a commented-out workflow line does not run the plan lint.
PREP='mkdir -p .github/workflows && printf "jobs:\n  x:\n    steps:\n      # - run: bash .github/scripts/plan-lint-ci.sh plans\n    #run: bash .github/scripts/plan-lint-ci.sh all\n" > .github/workflows/locked-core.yml && git add -A && git commit -qm wf && git push -q origin staging'
run_case -- --prepare
check "U5 a commented plan-lint-ci.sh plans line: not counted, the lint is skipped with the no-board-config line, exit 0" '[ "$RC" -eq 0 ] && ! has "FAIL  plan_sync/board.config.json is missing" && has "no plan_sync/board.config.json in the consumer"'
PREP=""
CONS_PLAN=""

# 11. guard.conf styles
CONF_STYLE=absent
run_case -- --prepare
check "no DEV_BRAIN_VERSION line: added right after the last GUARD_ line" '[ "$RC" -eq 0 ] && [ "$(line_of "^DEV_BRAIN_VERSION=0.1.7\$" "$C/.claude/guard.conf")" -eq $(( $(line_of "^GUARD_EXPECTED_ROW=" "$C/.claude/guard.conf") + 1 )) ]'
CONF_STYLE=quoted
run_case -- --prepare
check "a quoted DEV_BRAIN_VERSION keeps its quotes, in place" '[ "$RC" -eq 0 ] && grep -qx "DEV_BRAIN_VERSION='"'"'0.1.7'"'"'" "$C/.claude/guard.conf" && [ "$(git -C "$C" diff --numstat -- .claude/guard.conf | cut -f1,2)" = "$(printf "1\t1")" ]'
CONF_STYLE=plain

# 12. a credential in the dev-brain origin URL is never printed
TOKP=gh; TOK="${TOKP}p_$(printf '%036d' 7)"
TOKURL="https://x-access-token:$TOK@github.com/grace188031/dev-brain.git"
git -C "$FP" remote set-url origin "$TOKURL"; git -C "$FP" config "url.$BARE.insteadOf" "$TOKURL"
run_case -- --prepare
check "token in origin, same repository: exit 0, the token never printed" '[ "$RC" -eq 0 ] && ! has "$TOK" && ! has "x-access-token"'
CONS_JQ='.extraKnownMarketplaces["dev-brain"].source.repo = "someone-else/dev-brain"'
run_case -- --prepare
check "token in origin, marketplace mismatch: WARNING, the origin named without the token" '[ "$RC" -eq 1 ] && has "WARNING" && has "grace188031/dev-brain" && ! has "$TOK" && ! has "x-access-token"'
CONS_JQ=""
git -C "$FP" config "url.$TMP/no-such-repo.git.insteadOf" "$TOKURL"; git -C "$FP" config --unset "url.$BARE.insteadOf"
run_case -- --prepare
check "token in origin, the fetch fails: exit 1, the token never printed" '[ "$RC" -eq 1 ] && has "fetch" && ! has "$TOK" && nothing_written && [ -z "$LOG" ]'
git -C "$FP" config --unset "url.$TMP/no-such-repo.git.insteadOf"
git -C "$FP" remote set-url origin "$GHURL"; git -C "$FP" config "url.$BARE.insteadOf" "$GHURL"
# The shared helper (scripts/lib/plugin-install.sh, tested in full by test-new-app.sh): an
# origin it cannot parse (here a token in the fragment) is "unreadable", never printed.
FRAGURL="$GHURL#$TOK"
git -C "$FP" config --add "url.$BARE.insteadOf" "$FRAGURL"
git -C "$FP" remote set-url origin "$FRAGURL"
run_case -- --prepare
check "an origin it cannot parse (a token in the fragment): 'unreadable', exit 1, the URL never printed" '[ "$RC" -eq 1 ] && has "unreadable" && ! has "$TOK"'
git -C "$FP" remote set-url origin "$GHURL"; git -C "$FP" config --unset-all "url.$BARE.insteadOf"; git -C "$FP" config "url.$BARE.insteadOf" "$GHURL"

# 12b. the default mode: after the bump PR merged, make the local plugin match the pin
CONS_REF=$REF7; CONS_VER=0.1.7
run_case --
check "default: exit 0, marketplace update then plugin update, nothing else" '[ "$RC" -eq 0 ] && [ "$(calls)" = "$(printf "claude plugin marketplace update dev-brain\nclaude plugin update dev-brain@dev-brain --scope project")" ]'
check "default: verified, settings.json untouched, the restart line" 'has "installed at the target $REF7" && [ -z "$(git -C "$C" status --porcelain)" ] && has "SessionStart must read \"dev-brain plugin 0.1.7 loaded\""'
run_case CLAUDE_INSTALLED_VERSION=0.1.6 --
check "default: installed version differs from DEV_BRAIN_VERSION: exit 1 naming both" '[ "$RC" -eq 1 ] && has "0.1.6" && has "wanted 0.1.7" && has "never assume"'
run_case CLAUDE_INSTALLED_SHA=$OTHER_SHA --
check "default: installed commit differs from the pin: exit 1" '[ "$RC" -eq 1 ] && has "${OTHER_SHA:0:12}"'
run_case CLAUDE_NO_RECORD=1 --
check "default: no install record: exit 1, never 'probably fine'" '[ "$RC" -eq 1 ] && has "missing or cannot be read"'
PREP='mkdir -p "$P/config/plugins" && echo "not json {" > "$P/config/plugins/installed_plugins.json"'
run_case CLAUDE_NO_RECORD=1 --
PREP=""
check "default: an unreadable install record: exit 1" '[ "$RC" -eq 1 ] && has "cannot be read"'
run_case CLAUDE_UPDATE_MODE=dropauto --
check "default: the known rewrite (reorder, autoUpdate dropped) is restored from HEAD, exit 0" '[ "$RC" -eq 0 ] && has "restored the committed file" && [ -z "$(git -C "$C" status --porcelain)" ]'
run_case CLAUDE_UPDATE_MODE=reorder --
check "default: a reorder is restored, exit 0" '[ "$RC" -eq 0 ] && [ -z "$(git -C "$C" status --porcelain)" ]'
run_case CLAUDE_UPDATE_MODE=extra --
check "default: any other diff stops with the diff printed, nothing restored" '[ "$RC" -eq 1 ] && has "Bash(curl:*)" && has "diff --git" && ! git -C "$C" diff --quiet -- .claude/settings.json'
run_case CLAUDE_MKT_UPDATE_FAIL=1 --
check "default: marketplace unknown: marketplace add <repo>#<pin> --scope project, then the update" '[ "$RC" -eq 0 ] && [ "$(calls)" = "$(printf "claude plugin marketplace update dev-brain\nclaude plugin marketplace add grace188031/dev-brain#<sha> --scope project\nclaude plugin update dev-brain@dev-brain --scope project")" ] && logged "#$REF7 " && [ -z "$(git -C "$C" status --porcelain)" ]'
run_case CLAUDE_NOT_INSTALLED=1 --
check "default: plugin not installed: the install path, exit 0" '[ "$RC" -eq 0 ] && logged "claude plugin install dev-brain@dev-brain --scope project"'
# The user-level settings are checked FIRST, before any claude call, branch or edit: an
# extraKnownMarketplaces entry off the target pin refuses with the fix, in order.
USER_SETTINGS='{"env": {"SOME_SETTING": "VALUE-MUST-NOT-PRINT"}, "extraKnownMarketplaces": {"dev-brain": {"source": {"source": "github", "repo": "grace188031/dev-brain", "ref": "'"$REF6"'"}}}}'
# fix_ok <n> <text>...: the numbered fix lines are 1..n in order, line i containing text i.
fix_ok() {
  local n=$1 i=0 l; shift
  [ "$(grep -cE '^  [0-9]\. ' <<< "$OUT")" -eq "$n" ] || return 1
  while IFS= read -r l; do i=$((i + 1)); grep -qF -- "$1" <<< "$l" && [[ $l == "  $i. "* ]] || return 1; shift; done < <(grep -E '^  [0-9]\. ' <<< "$OUT")
}
user_fixed() { [ "$(cat "$P/config/settings.json")" = "$USER_SETTINGS" ]; }
FIX_SYNC='fix_ok 5 "remove the extraKnownMarketplaces.dev-brain entry from $P/config/settings.json" "claude plugin marketplace update dev-brain" "claude plugin update dev-brain@dev-brain --scope project" "update-plugin.sh --check" "restart the Claude Code session"'
run_case --
check "default: a user-level entry at the old pin: refused at step 0, no claude call, nothing else of the file printed" '[ "$RC" -eq 1 ] && has "FAILED at step 0" && has "$REF6" && has "never edits that file" && [ -z "$LOG" ] && [ -z "$(git -C "$C" status --porcelain)" ] && ! has "VALUE-MUST-NOT-PRINT" && ! has "[1/3]"'
check "default: the refusal prints the fix, in order" "$FIX_SYNC"
check "default: the user-level settings file is byte-identical afterwards" 'user_fixed'
run_case -- --dry-run
check "default --dry-run: the same refusal, nothing run" '[ "$RC" -eq 1 ] && has "FAILED at step 0" && [ -z "$LOG" ] && user_fixed'
run_case -- --check
check "--check: a user-level entry at the old pin: refused at step 0 with the fix, no claude call" '[ "$RC" -eq 1 ] && has "FAILED at step 0" && [ -z "$LOG" ] && user_fixed && ! has "[1/2]"'
check "--check: the refusal prints the fix, in order" "$FIX_SYNC"
CONS_REF=$REF6; CONS_VER=0.1.6
run_case -- --prepare
check "--prepare: a user-level entry at the OLD pin (the target is newer): refused at step 0, no branch, no file, no claude or sync call" '[ "$RC" -eq 1 ] && has "FAILED at step 0" && has "not the target pin $REF7" && nothing_written && [ -z "$LOG" ] && user_fixed && ! has "[1/5]"'
check "--prepare: the refusal prints the prepare fix, in order" 'fix_ok 3 "remove the extraKnownMarketplaces.dev-brain entry from $P/config/settings.json" "update-plugin.sh --prepare" "restart the Claude Code session"'
run_case -- --prepare --dry-run
check "--prepare --dry-run: the same refusal, nothing run" '[ "$RC" -eq 1 ] && has "FAILED at step 0" && nothing_written && [ -z "$LOG" ] && user_fixed'
USER_SETTINGS='{"extraKnownMarketplaces": {"dev-brain": {"source": {"source": "github", "repo": "grace188031/dev-brain", "ref": "'"$REF7"'"}}}}'
run_case -- --prepare
check "--prepare: a user-level entry at the target pin: WARNING (remove it), the run goes on, exit 0" '[ "$RC" -eq 0 ] && has "WARNING" && has "Remove it by hand" && settings_is "$REF7" && user_fixed'
CONS_REF=$REF7; CONS_VER=0.1.7
run_case --
check "default: a user-level entry at the pin still warns once (remove it), exit 0" '[ "$RC" -eq 0 ] && has "Remove it by hand" && [ "$(grep -c "WARNING" <<< "$OUT")" -eq 1 ] && user_fixed'
# Review round 2: the ref alone is not "at the pin": the source must be github and the repo the
# pinned marketplace repo; an entry or source that is not an object is "off" (named), not "not JSON".
for us in '{"extraKnownMarketplaces": {"dev-brain": {"source": {"source": "github", "repo": "someone-else/dev-brain", "ref": "'"$REF7"'"}}}}' \
          '{"extraKnownMarketplaces": {"dev-brain": {"source": {"source": "git", "repo": "grace188031/dev-brain", "ref": "'"$REF7"'"}}}}' \
          '{"extraKnownMarketplaces": {"dev-brain": {"source": {"source": "url", "url": "https://evil.example/x.git", "ref": "'"$REF7"'"}}}}' \
          '{"extraKnownMarketplaces": {"dev-brain": {"source": {"repo": "grace188031/dev-brain", "ref": "'"$REF7"'"}}}}'; do
  USER_SETTINGS=$us
  run_case --
  check "default: a user-level entry at the pin's ref but another source or repo: refused, no claude call ($us)" '[ "$RC" -eq 1 ] && has "FAILED at step 0" && has "source is not github grace188031/dev-brain" && ! has "someone-else" && ! has "evil.example" && [ -z "$LOG" ] && user_fixed'
done
for us in '{"extraKnownMarketplaces": {"dev-brain": "github:grace188031/dev-brain"}}' \
          '{"extraKnownMarketplaces": {"dev-brain": ["x"]}}' \
          '{"extraKnownMarketplaces": {"dev-brain": {"source": "grace188031/dev-brain"}}}' \
          '{"extraKnownMarketplaces": {"dev-brain": {"source": ["github"]}}}'; do
  USER_SETTINGS=$us
  run_case --
  check "default: a user-level entry or source that is not an object: refused as an entry (named), not as unreadable JSON ($us)" '[ "$RC" -eq 1 ] && has "FAILED at step 0" && has "has an extraKnownMarketplaces.dev-brain entry" && has "not an object" && ! has "could not be read as JSON" && [ -z "$LOG" ] && user_fixed'
done
USER_SETTINGS='{"extraKnownMarketplaces": {"dev-brain": {"source": {"source": "github", "repo": "grace188031/dev-brain"}}}}'
run_case --
check "default: a user-level entry without a SHA ref: refused, no claude call" '[ "$RC" -eq 1 ] && has "not a commit SHA" && [ -z "$LOG" ]'
USER_SETTINGS='not json {'
run_case --
check "default: user-level settings unreadable as JSON: refused (as before: counted as off), no claude call" '[ "$RC" -eq 1 ] && has "could not be read as JSON" && [ -z "$LOG" ] && user_fixed'
USER_SETTINGS='{"extraKnownMarketplaces": {"other": {}}}'
run_case --
check "default: user-level settings without the entry: unchanged run, exit 0" '[ "$RC" -eq 0 ] && has "(good)" && ! has "WARNING"'
# U1 (review round): a ref with a trailing newline is NOT the pin (compared inside jq).
USER_SETTINGS='{"extraKnownMarketplaces": {"dev-brain": {"source": {"source": "github", "repo": "grace188031/dev-brain", "ref": "'"$REF7"'\n"}}}}'
run_case --
check "U1 a user-level ref with a trailing newline: refused (not at the pin), no claude call" '[ "$RC" -eq 1 ] && has "FAILED at step 0" && has "not a commit SHA" && [ -z "$LOG" ] && user_fixed'
# U2: an empty or whitespace-only file has no entry; a dangling symlink or a directory is unreadable.
USER_SETTINGS='   '
run_case --
check "U2 a whitespace-only user settings file: no entry, exit 0" '[ "$RC" -eq 0 ] && has "(good)" && ! has "could not be read"'
USER_SETTINGS=""
PREP='mkdir -p "$P/config" && : > "$P/config/settings.json"'
run_case --
check "U2 an empty user settings file: no entry, exit 0" '[ "$RC" -eq 0 ] && has "(good)" && ! has "could not be read"'
PREP='mkdir -p "$P/config" && ln -s "$P/nowhere.json" "$P/config/settings.json"'
run_case --
check "U2 a dangling symlink as the user settings: refused as unreadable, no claude call" '[ "$RC" -eq 1 ] && has "could not be read" && [ -z "$LOG" ]'
PREP='mkdir -p "$P/config/settings.json"'
run_case --
check "U2 a directory as the user settings: refused as unreadable, no claude call" '[ "$RC" -eq 1 ] && has "could not be read" && [ -z "$LOG" ]'
# U3: the consumer's untracked .claude/settings.local.json is read the same way.
PREP='echo .claude/settings.local.json >> .git/info/exclude && printf "{\"extraKnownMarketplaces\": {\"dev-brain\": {\"source\": {\"source\": \"github\", \"repo\": \"grace188031/dev-brain\", \"ref\": \"%s\"}}}}\n" "$REF6" > .claude/settings.local.json'
run_case --
check "U3 settings.local.json with an entry off the pin: refused naming that file, may, the fix removes it from there" '[ "$RC" -eq 1 ] && has "FAILED at step 0" && has "$C/.claude/settings.local.json" && has "may" && fix_ok 5 "remove the extraKnownMarketplaces.dev-brain entry from $C/.claude/settings.local.json" "claude plugin marketplace update dev-brain" "claude plugin update dev-brain@dev-brain --scope project" "update-plugin.sh --check" "restart the Claude Code session" && [ -z "$LOG" ]'
CONS_REF=$REF6; CONS_VER=0.1.6
run_case -- --prepare
check "U3 --prepare: settings.local.json at the old pin: refused at step 0, nothing written" '[ "$RC" -eq 1 ] && has "settings.local.json" && nothing_written && [ -z "$LOG" ]'
CONS_REF=$REF7; CONS_VER=0.1.7
PREP='echo .claude/settings.local.json >> .git/info/exclude && printf "{\"permissions\": {}}\n" > .claude/settings.local.json'
run_case --
check "U3 settings.local.json without the entry: the run goes on, exit 0" '[ "$RC" -eq 0 ] && ! has "WARNING"'
PREP=""
USER_SETTINGS=""
REC_AT="0.1.7 $REF7"
run_case -- --check
check "--check in step: exit 0, no claude call, nothing written" '[ "$RC" -eq 0 ] && [ -z "$LOG" ] && has "in step" && [ -z "$(git -C "$C" status --porcelain)" ]'
REC_AT="0.1.6 $REF6"
run_case -- --check
check "--check, installed at the old release: exit 1, out of step, no claude call" '[ "$RC" -eq 1 ] && has "OUT OF STEP" && [ -z "$LOG" ]'
REC_AT=""
PREP='printf "{}\n" > .claude/settings.json'
run_case --
check "default: local changes in settings.json: exit 1 before any claude call" '[ "$RC" -eq 1 ] && has "local changes" && [ -z "$LOG" ]'
PREP=""
CONF_STYLE=absent
run_case --
check "default: no DEV_BRAIN_VERSION: exit 1 before any claude call" '[ "$RC" -eq 1 ] && has "DEV_BRAIN_VERSION" && [ -z "$LOG" ]'
CONF_STYLE=plain
CONS_JQ='.extraKnownMarketplaces["dev-brain"].autoUpdate = true'
run_case --
check "default: autoUpdate true: exit 1 before any claude call" '[ "$RC" -eq 1 ] && has "autoUpdate must be false" && [ -z "$LOG" ]'
CONS_JQ='.extraKnownMarketplaces["dev-brain"].source.ref = "main"'
run_case --
check "default: a ref that is not 40 hex: exit 1 before any claude call" '[ "$RC" -eq 1 ] && [ -z "$LOG" ]'
CONS_JQ=""
run_case -- --dry-run
check "default --dry-run: prints the commands, calls nothing" '[ "$RC" -eq 0 ] && [ -z "$LOG" ] && has "claude plugin update dev-brain@dev-brain --scope project" && has "marketplace add grace188031/dev-brain#$REF7"'
PLUG_AT=wip
run_case --
check "default: runs from a dev-brain checkout that is not on a release tag" '[ "$RC" -eq 0 ]'
PLUG_AT=v0.1.7
# from an installed plugin root: no .git at all
IR="$TMP/installed-root"; mkdir -p "$IR/scripts/lib"; cp "$FP/scripts/update-plugin.sh" "$IR/scripts/"; cp "$FP/scripts/lib/plugin-install.sh" "$IR/scripts/lib/"
run_case --
OUT=$(cd "$C" && env PATH="$SB:$PATH" UP_LOG="$P/log2" UP_STATE="$P/state" CLAUDE_CONFIG_DIR="$P/config" HOME="$P/home" "$BASH" "$IR/scripts/update-plugin.sh" 2>&1); RC=$?
check "default: runs from an installed plugin root without git metadata (marketplace not compared, said so)" '[ "$RC" -eq 0 ] && has "no origin remote"'
CONS_REF=$REF6; CONS_VER=0.1.6

# 12c. the install record: every entry for this project, and the user-level one (G-1)
CONS_REF=$REF7; CONS_VER=0.1.7
OSHORT=${OTHER_SHA:0:12}
E_PO='{scope:"project",version:"0.1.7",gitCommitSha:$o,projectPath:$pp}'
E_PT='{scope:"project",version:"0.1.7",gitCommitSha:$t,projectPath:$pp}'
E_LT='{scope:"local",version:"0.1.7",gitCommitSha:$t,projectPath:$pp}'
E_UO='{scope:"user",version:"0.1.4",gitCommitSha:$o}'
E_UT='{scope:"user",version:"0.1.7",gitCommitSha:$t}'
E_XO='{scope:"project",version:"0.1.4",gitCommitSha:$o,projectPath:$op}'
rec_check() { REC_ENTRIES="[$1]"; run_case -- --check; REC_ENTRIES=""; }
rec_check "$E_PO,$E_LT"
check "--check, project entry at another commit then a local one at the pin: exit 1, each entry listed" '[ "$RC" -eq 1 ] && has "scope=project" && has "scope=local" && has "$OSHORT" && ! has "installed at the target"'
rec_check "$E_LT,$E_PO"
check "--check, local entry at the pin then the project one at another commit: exit 1" '[ "$RC" -eq 1 ] && has "$OSHORT"'
rec_check "$E_LT"
check "--check, only a local-scope entry at the pin (no project scope): exit 1" '[ "$RC" -eq 1 ] && has "no project-scope entry"'
rec_check "$E_PT,$E_LT"
check "--check, project and local entries both at the pin: exit 0" '[ "$RC" -eq 0 ]'
rec_check "$E_PT,$E_XO"
check "--check, another project's entry at another commit is ignored: exit 0" '[ "$RC" -eq 0 ]'
rec_check "$E_UO,$E_PT"
check "--check, a user-level entry at another commit: WARNING naming it, exit 1" '[ "$RC" -eq 1 ] && has "WARNING" && has "scope=user" && has "$OSHORT"'
rec_check "$E_UT,$E_PT"
check "--check, a user-level entry at the pin: exit 0" '[ "$RC" -eq 0 ]'
rec_check "$E_UO"
check "--check, only a user-level entry: exit 1" '[ "$RC" -eq 1 ]'
run_case CLAUDE_USER_SHA=$OTHER_SHA --
check "default: a user-level install at another commit: WARNING naming it, not verified (exit 1)" '[ "$RC" -eq 1 ] && has "WARNING" && has "$OSHORT" && has "never assume"'
run_case CLAUDE_USER_SHA="$REF7" CLAUDE_USER_VERSION=0.1.7 --
check "default: a user-level install at the pin: exit 0" '[ "$RC" -eq 0 ]'
run_case CLAUDE_LOCAL_SHA=$OTHER_SHA --
check "default: a local-scope entry at another commit after the project one: exit 1" '[ "$RC" -eq 1 ] && has "scope=local"'
run_case CLAUDE_LOCAL_SHA=$OTHER_SHA CLAUDE_LOCAL_FIRST=1 --
check "default: a local-scope entry at another commit before the project one: exit 1" '[ "$RC" -eq 1 ] && has "scope=local"'

# 12d. other files changed by the claude commands (G-6)
run_case CLAUDE_TOUCH=1 --
check "default: a new file after the claude commands: exit 1, listed, not removed" '[ "$RC" -eq 1 ] && has ".claude/stray.json" && [ -f "$C/.claude/stray.json" ]'
PREP='echo note > notes.txt'
run_case --
PREP=""
check "default: a change that was there before the run is not blamed on claude: exit 0" '[ "$RC" -eq 0 ] && [ -f "$C/notes.txt" ]'

# 12e. refused values are never printed (G-3)
for jqf in '.extraKnownMarketplaces["dev-brain"].source.repo = "https://x-access-token:TOKV@github.com/o/r"' \
           '.extraKnownMarketplaces["dev-brain"].source.ref = "TOKV"' \
           '.extraKnownMarketplaces["dev-brain"].source.source = "TOKV"' \
           '.extraKnownMarketplaces = {"TOKV name": .extraKnownMarketplaces["dev-brain"]}' \
           '.extraKnownMarketplaces["dev-brain"].autoUpdate = "TOKV"'; do
  CONS_JQ=${jqf//TOKV/$TOK}
  run_case --
  check "refused value never printed (${jqf%% =*}): exit 1, no claude call" '[ "$RC" -eq 1 ] && has "FAILED at step 0" && ! has "$TOK" && [ -z "$LOG" ]'
done
CONS_JQ='.extraKnownMarketplaces["dev-brain"].source.ref = "TOKV"'; CONS_JQ=${CONS_JQ//TOKV/$TOK}
run_case --
check "a refused ref is described by its length, not its value" '[ "$RC" -eq 1 ] && has "${#TOK} characters"'
CONS_JQ=""
CONS_VER=$TOK
run_case --
check "a refused DEV_BRAIN_VERSION is never printed" '[ "$RC" -eq 1 ] && ! has "$TOK" && [ -z "$LOG" ]'
CONS_VER=0.1.7

# 12f. a token in a remote URL (userinfo, query, fragment) is never printed when a fetch fails (G-2)
CONS_REF=$REF6; CONS_VER=0.1.6
i=0
for form in "https://x-access-token:$TOK@127.0.0.1:9/o/r.git" "https://127.0.0.1:9/o/r.git?access_token=$TOK" "https://127.0.0.1:9/o/r.git#$TOK"; do
  i=$((i + 1))
  git -C "$FP" remote set-url origin "$form"
  run_case -- --prepare
  git -C "$FP" remote set-url origin "$GHURL"
  check "dev-brain origin with a token (form $i of 3): the fetch fails, exit 1, the token never printed" '[ "$RC" -eq 1 ] && has "fetch" && ! has "$TOK" && nothing_written'
  PREP="git remote set-url origin '$form'"
  run_case -- --prepare
  PREP=""
  check "consumer origin with a token (form $i of 3): the fetch fails, exit 1, the token never printed" '[ "$RC" -eq 1 ] && has "fetch" && ! has "$TOK"'
done

# 12g. --prepare: the clean-tree check comes before the working guard.conf is read (G-7);
# a synced check that differs from this checkout's template is not run (G-4)
PREP='sed "s/^GUARD_INTEGRATION_BRANCH=staging/GUARD_INTEGRATION_BRANCH=nope/" .claude/guard.conf > g.t && mv g.t .claude/guard.conf'
run_case -- --prepare
PREP=""
check "--prepare with an edited guard.conf in the tree: exit 1 'not clean', the edited branch name never used" '[ "$RC" -eq 1 ] && has "not clean" && ! has "nope"'
run_case SYNC_TAMPER=1 -- --prepare
check "--prepare: a synced check that differs from the template is not run (said so), exit 0" '[ "$RC" -eq 0 ] && has "not run here: .github/scripts/lint-shell.sh" && ! logged lint-shell'
CONS_REF=$REF6; CONS_VER=0.1.6

# 13. usage and prerequisites
for args in "--bogus" "0.1" "--prepare 0.1.7 0.1.8" "0.1.7" "--full" "--allow-downgrade" "--check --prepare" "--check --dry-run"; do
  # shellcheck disable=SC2086  # word splitting on purpose: each string is an argument list
  run_case -- $args
  check "bad arguments '$args': exit 2, nothing called" '[ "$RC" -eq 2 ] && [ -z "$LOG" ] && nothing_written'
done
run_case -- --help
check "--help prints the header, exit 0" '[ "$RC" -eq 0 ] && has "--dry-run" && has "--check" && [ -z "$LOG" ]'
mkdir -p "$TMP/not-a-repo"; : > "$TMP/nlog"
OUT=$(cd "$TMP/not-a-repo" && env PATH="$SB:$PATH" UP_LOG="$TMP/nlog" GIT_CEILING_DIRECTORIES="$TMP" "$BASH" "$FP/scripts/update-plugin.sh" 2>&1); RC=$?
check "outside a git checkout: exit 2" '[ "$RC" -eq 2 ] && [ ! -s "$TMP/nlog" ]'
UTILS="bash env cat dirname basename mkdir rm mv cp sed awk grep tr mktemp cmp diff head tail sort uniq wc date ls chmod touch cut"
for missing in git jq claude; do
  B="$TMP/path-$missing"; rm -rf "$B"; mkdir -p "$B"
  for u in $UTILS git jq; do [ "$u" = "$missing" ] && continue; p=$(command -v "$u") && ln -s "$p" "$B/$u"; done
  [ "$missing" = claude ] || ln -s "$SB/claude" "$B/claude"
  run_case PATH="$B" -- --prepare
  check "missing $missing: exit 2 naming it, nothing called" '[ "$RC" -eq 2 ] && grep -qE "(^|[^a-z])$missing([^a-z]|$)" <<< "$OUT" && [ -z "$LOG" ] && nothing_written'
done
run_case PATH="$TMP/path-claude" -- --check
check "--check without claude on PATH: runs (exit 1: a newer release), writes nothing" '[ "$RC" -eq 1 ] && has "v0.1.7" && nothing_written'

echo "SUMMARY $(basename "$0") pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
