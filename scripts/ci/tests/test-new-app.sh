#!/usr/bin/env bash
# Self-test for scripts/new-app.sh, against stubs only: no network, no login,
# no real `gh repo create` and no real `claude plugin` command.
#
# The stubs reproduce the real tools' failure shapes (a stub that fails
# differently from the real tool hides bugs):
#   gh repo view <template> --json isTemplate   {"isTemplate":<GH_IS_TEMPLATE>}; GH_HTTP_ERROR=1
#                                               prints an HTTP error's JSON body on STDOUT, exit 1
#   gh repo view <repo> --json name             GH_REPO_EXISTS=1: {"name":...}, exit 0; else the
#                                               GraphQL "Could not resolve" line on stderr, exit 1
#   gh repo create <repo> --private --template <t> --clone
#                                               a bare "remote" from the fixture template, cloned
#                                               into ./<name>; GH_EMPTY_CLONE=1 clones it empty and
#                                               fills the remote just after (GitHub still copying),
#                                               GH_EMPTY_CLONE=forever never fills it
#   claude plugin install <p>@<m> --scope project
#                                               fails with 'Plugin "<p>" not found in marketplace
#                                               "<m>"' (exit 1) until `marketplace add` ran, unless
#                                               CLAUDE_MKT_KNOWN=1; CLAUDE_INSTALL_REORDER=1 makes a
#                                               successful install reorder settings.json keys
#   claude plugin marketplace add <repo>#<ref> --scope project
#                                               rewrites ./.claude/settings.json as observed with
#                                               Claude Code 2.1.331: enabledPlugins moved above
#                                               extraKnownMarketplaces and "autoUpdate" dropped.
#                                               CLAUDE_ADD_MODE=reorder: reorder only; =extra: also
#                                               an unrelated change (a new permission)
#   claude plugin list                          plain text, exit 0
# The fixture template's bootstrap.sh records its calls; BOOT_FAIL=1 fails the
# write run, BOOT_CHECK_FAIL=1 makes --check exit 1. The script runs from a
# copy inside a fake plugin checkout whose scripts/ci/sync-brain.sh is a stub
# (SYNC_RC = its exit code).
# shellcheck disable=SC2016,SC2034  # check expressions are eval'd later and read the variables
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
PLUGIN=$(cd "$HERE/../../.." && pwd -P)
SRC="$PLUGIN/scripts/new-app.sh"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/new-app-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); echo "PASS  $1"; else FAIL=$((FAIL + 1)); echo "FAIL  $1"; printf '%s\n' "$OUT" | tail -25 | sed 's/^/      | /'; fi; }

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export GIT_CONFIG_NOSYSTEM=1

# ---- the fake plugin checkout: the script under test, a stub sync-brain, a plugin.json
FP="$TMP/plugin"; mkdir -p "$FP/scripts/ci" "$FP/.claude-plugin"
[ -f "$SRC" ] && cp "$SRC" "$FP/scripts/new-app.sh"
printf '{"name":"dev-brain","version":"0.1.5"}\n' > "$FP/.claude-plugin/plugin.json"
cat > "$FP/scripts/ci/sync-brain.sh" <<'EOF'
#!/usr/bin/env bash
echo "sync-brain $*" >> "$NEWAPP_LOG"
case ${SYNC_RC:-0} in
  0) echo "sync-brain: no drift" ;;
  1) echo "sync-brain: drift: .github/workflows/ci.yml"; echo "sync-brain: 1 file(s) differ from the pinned dev-brain template" ;;
  3) echo "sync-brain: CLAUDE.md has no dev-brain core markers" >&2 ;;
esac
exit "${SYNC_RC:-0}"
EOF
git -C "$FP" init -q && git -C "$FP" add -A && git -C "$FP" commit -qm plugin
PIN=$(git -C "$FP" rev-parse HEAD)
OTHER_PIN=0123456789abcdef0123456789abcdef01234567

# ---- stubs
SB="$TMP/stubs"; mkdir -p "$SB"
cat > "$SB/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh $*" >> "$NEWAPP_LOG"
case "$1 $2" in
  "repo view")
    if [ "$5" = isTemplate ]; then
      if [ "${GH_HTTP_ERROR:-0}" = 1 ]; then
        printf '{"message":"Bad credentials","documentation_url":"https://docs.github.com/rest","status":"401"}\n'; exit 1
      fi
      printf '{"isTemplate":%s}\n' "${GH_IS_TEMPLATE:-true}"; exit 0
    fi
    if [ "${GH_REPO_EXISTS:-0}" = 1 ]; then printf '{"name":"%s"}\n' "${3#*/}"; exit 0; fi
    echo "GraphQL: Could not resolve to a Repository with the name '$3'. (repository)" >&2; exit 1 ;;
  "repo create")
    repo=$3; name=${repo#*/}
    bare="$NEWAPP_REMOTES/$repo.git"; mkdir -p "$(dirname "$bare")"
    git init -q --bare "$bare"
    if [ "${GH_EMPTY_CLONE:-0}" = 0 ]; then git -C "$NEWAPP_FIXTURE" push -q "$bare" HEAD:refs/heads/main; fi
    git -C "$bare" symbolic-ref HEAD refs/heads/main
    git clone -q "$bare" "$name" 2>/dev/null || exit 1
    if [ "${GH_EMPTY_CLONE:-0}" = 1 ]; then git -C "$NEWAPP_FIXTURE" push -q "$bare" HEAD:refs/heads/main; fi
    echo "https://github.com/$repo"; exit 0 ;;
esac
echo "stub gh: unexpected: $*" >&2; exit 99
EOF
cat > "$SB/claude" <<'EOF'
#!/usr/bin/env bash
echo "claude $*" >> "$NEWAPP_LOG"
S=.claude/settings.json
case "$1 $2" in
  "plugin install")
    p=${3%@*}; m=${3#*@}
    if [ "${CLAUDE_MKT_KNOWN:-0}" != 1 ] && [ ! -f "$NEWAPP_STATE/mkt-added" ]; then
      echo "Installing plugin \"$3\"..."
      echo "✘ Failed to install plugin \"$3\": Plugin \"$p\" not found in marketplace \"$m\"" >&2; exit 1
    fi
    if [ "${CLAUDE_INSTALL_REORDER:-0}" = 1 ]; then jq '{enabledPlugins} + del(.enabledPlugins)' "$S" > "$S.t" && mv "$S.t" "$S"; fi
    echo "✔ Successfully installed plugin: $3 (scope: project)"; exit 0 ;;
  "plugin marketplace")
    [ "$3" = add ] || { echo "stub claude: unexpected: $*" >&2; exit 99; }
    touch "$NEWAPP_STATE/mkt-added"
    case ${CLAUDE_ADD_MODE:-observed} in
      observed) f='{enabledPlugins} + (del(.enabledPlugins) | .extraKnownMarketplaces |= with_entries(.value |= del(.autoUpdate)))' ;;
      reorder) f='{enabledPlugins} + del(.enabledPlugins)' ;;
      extra) f='{enabledPlugins} + (del(.enabledPlugins) | .extraKnownMarketplaces |= with_entries(.value |= del(.autoUpdate))) | .permissions = {"allow":["Bash(curl:*)"]}' ;;
    esac
    jq "$f" "$S" > "$S.t" && mv "$S.t" "$S"
    echo "✔ Successfully added marketplace: dev-brain"; exit 0 ;;
  "plugin list")
    printf 'Installed plugins:\n\n  > dev-brain@dev-brain\n    Version: 0.1.5\n    Scope: project\n    Status: enabled\n'; exit 0 ;;
esac
echo "stub claude: unexpected: $*" >&2; exit 99
EOF
chmod +x "$SB/gh" "$SB/claude"

# make_fixture <layout new|old|none> <ref>: the app template repository.
make_fixture() {
  local d="$TMP/fixture-$1-$2" b
  rm -rf "$d"; mkdir -p "$d/.claude"
  git -C "$d" init -q
  jq --arg ref "$2" '.extraKnownMarketplaces["dev-brain"].source.ref = $ref' "$PLUGIN/template/.claude/settings.example.json" > "$d/.claude/settings.json"
  case $1 in new) b="$d/.github/scripts/bootstrap.sh" ;; old) b="$d/scripts/bootstrap.sh" ;; none) b="" ;; esac
  if [ -n "$b" ]; then
    mkdir -p "$(dirname "$b")"
    cat > "$b" <<'EOS'
#!/usr/bin/env bash
echo "bootstrap ${0#"$PWD"/} $*" >> "$NEWAPP_LOG"
case " $* " in *" --check "*) [ "${BOOT_CHECK_FAIL:-0}" = 1 ] && { echo "bootstrap: main is not protected"; exit 1; } ;;
  *) [ "${BOOT_FAIL:-0}" = 1 ] && { echo "bootstrap: gh api failed" >&2; exit 1; } ;; esac
exit 0
EOS
    chmod +x "$b"
  fi
  echo "# app" > "$d/README.md"
  git -C "$d" add -A && git -C "$d" commit -qm template
  printf '%s' "$d"
}

# run_case [VAR=value ...] -- <args>: a fresh parent dir, log and state, then the script.
# Sets OUT, RC, LOG (the call log), P (the parent dir), C (the expected clone).
FIX_LAYOUT=new; FIX_REF=$PIN
run_case() {
  local envs=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  local n=$((PASS + FAIL)); P="$TMP/case$n"; rm -rf "$P"; mkdir -p "$P/parent" "$P/state" "$P/remotes"
  : > "$P/log"
  local fx; fx=$(make_fixture "$FIX_LAYOUT" "$FIX_REF")
  OUT=$(cd "$P/parent" && env PATH="$SB:$PATH" NEWAPP_LOG="$P/log" NEWAPP_STATE="$P/state" NEWAPP_REMOTES="$P/remotes" \
        NEWAPP_FIXTURE="$fx" NEW_APP_RETRY_SLEEP=0 ${envs[@]+"${envs[@]}"} "$BASH" "$FP/scripts/new-app.sh" "$@" 2>&1); RC=$?
  LOG=$(cat "$P/log"); C="$P/parent/app-one"
}
# The calls in order, as one line each, prefixed for a compact compare.
calls() { sed -E 's/[0-9a-f]{40}/<sha>/g; s#--root [^ ]*#--root <clone>#' <<< "$LOG"; }
has() { grep -qF -- "$1" <<< "$OUT"; }
logged() { grep -qF -- "$1" <<< "$LOG"; }

# 1. happy path with the fallback (marketplace not yet known on this machine)
run_case -- o/app-one --template o/app-template
WANT='gh repo view o/app-one --json name
gh repo view o/app-template --json isTemplate
gh repo create o/app-one --private --template o/app-template --clone
bootstrap .github/scripts/bootstrap.sh --repo o/app-one
bootstrap .github/scripts/bootstrap.sh --repo o/app-one --check
claude plugin install dev-brain@dev-brain --scope project
claude plugin marketplace add grace188031/dev-brain#<sha> --scope project
claude plugin install dev-brain@dev-brain --scope project
claude plugin list
sync-brain --check --root <clone>'
check "happy path (fallback): exit 0" '[ "$RC" -eq 0 ]'
check "happy path (fallback): the calls in order" '[ "$(calls)" = "$WANT" ]'
check "happy path (fallback): settings.json byte-identical to HEAD" '[ -d "$C" ] && git -C "$C" diff --quiet -- .claude/settings.json && [ -z "$(git -C "$C" status --porcelain)" ]'
check "happy path (fallback): says the autoUpdate drop was restored" 'has "autoUpdate"'
check "happy path (fallback): numbered steps and the closing lines" 'has "[1/5]" && has "[4/5]" && has "trust the folder" && has "New consumer bootstrap"'
check "happy path (fallback): no pin WARNING when the checkout is at the pin" '! has "WARNING"'

# 2. the marketplace is already known: one install, no add; an install that reorders is restored
run_case CLAUDE_MKT_KNOWN=1 CLAUDE_INSTALL_REORDER=1 -- o/app-one --template o/app-template
check "marketplace known: exit 0, one install, no marketplace add" '[ "$RC" -eq 0 ] && [ "$(grep -c "plugin install" <<< "$LOG")" -eq 1 ] && ! logged "marketplace add"'
check "marketplace known: reordered settings.json restored to HEAD" 'git -C "$C" diff --quiet -- .claude/settings.json && has "reordered"'

# 2b. add that only reorders is restored too
run_case CLAUDE_ADD_MODE=reorder -- o/app-one --template o/app-template
check "add reorders only: exit 0, settings.json identical to HEAD" '[ "$RC" -eq 0 ] && git -C "$C" diff --quiet -- .claude/settings.json'

# 3. an unrelated settings change: stop, show the diff, restore nothing, no sync
run_case CLAUDE_ADD_MODE=extra -- o/app-one --template o/app-template
check "unrelated settings change: exit 1 with the diff" '[ "$RC" -eq 1 ] && has "Bash(curl:*)" && has "diff --git"'
check "unrelated settings change: nothing restored, no sync-brain" '! git -C "$C" diff --quiet -- .claude/settings.json && ! logged sync-brain'

# 4. the template is not flagged as a template: stop before repo create, print the fix
run_case GH_IS_TEMPLATE=false -- o/app-one --template o/app-template
check "isTemplate false: exit 1 before repo create" '[ "$RC" -eq 1 ] && ! logged "repo create" && [ ! -e "$C" ]'
check "isTemplate false: prints both fixes" 'has "Template repository" && has "gh repo edit o/app-template --template"'

# 4b. gh HTTP error (JSON body on stdout, exit 1) is not read as an answer
run_case GH_HTTP_ERROR=1 -- o/app-one --template o/app-template
check "gh HTTP error on isTemplate: exit 1, no repo create, names the failure" '[ "$RC" -eq 1 ] && ! logged "repo create" && has "Bad credentials"'

# 5. missing prerequisites: a PATH with everything but the one tool
UTILS="bash env cat dirname basename mkdir rm mv cp sed awk grep tr sleep mktemp cmp head tail sort uniq wc date ls chmod touch"
for missing in gh git jq claude; do
  B="$TMP/path-$missing"; rm -rf "$B"; mkdir -p "$B"
  for u in $UTILS git jq; do [ "$u" = "$missing" ] && continue; p=$(command -v "$u") && ln -s "$p" "$B/$u"; done
  for s in gh claude; do [ "$s" = "$missing" ] || ln -s "$SB/$s" "$B/$s"; done
  : > "$TMP/mlog"
  OUT=$(cd "$TMP" && env PATH="$B" NEWAPP_LOG="$TMP/mlog" "$BASH" "$FP/scripts/new-app.sh" o/app-one --template o/app-template 2>&1); RC=$?
  LOG=$(cat "$TMP/mlog")
  check "missing $missing: exit 2 naming it, nothing called" '[ "$RC" -eq 2 ] && grep -qE "(^|[^a-z])$missing([^a-z]|$)" <<< "$OUT" && [ -z "$LOG" ]'
done

# 6. bad arguments
for args in "" "o/app-one" "app-one --template o/t" "o/a/b --template o/t" "-o/app --template o/t" "o/-app --template o/t" \
            "o/app-one --template t" "o/app-one --template o/t --dir" "o/app\$x --template o/t" "o/app-one --template o/t --bogus" \
            "o/app-one --template o/t --dir /no/such/dir" "o/.. --template o/t"; do
  # shellcheck disable=SC2086  # word splitting on purpose: each string is an argument list
  run_case -- $args
  check "bad arguments '$args': exit 2, nothing called" '[ "$RC" -eq 2 ] && [ -z "$LOG" ]'
done
run_case DEV_BRAIN_APP_TEMPLATE=o/app-template -- o/app-one
check "template from DEV_BRAIN_APP_TEMPLATE: exit 0" '[ "$RC" -eq 0 ] && logged "--template o/app-template"'
run_case -- --help
check "--help prints the header, exit 0" '[ "$RC" -eq 0 ] && has "--dry-run" && [ -z "$LOG" ]'

# 7. the target directory exists: stop, no write
n=$((PASS + FAIL)); mkdir -p "$TMP/case$n/parent/app-one"
P="$TMP/case$n"; : > "$P/log"
OUT=$(cd "$P/parent" && env PATH="$SB:$PATH" NEWAPP_LOG="$P/log" "$BASH" "$FP/scripts/new-app.sh" o/app-one --template o/app-template 2>&1); RC=$?
LOG=$(cat "$P/log")
check "target directory exists: exit 1, no repo create, prints the remaining steps" '[ "$RC" -eq 1 ] && ! logged "repo create" && has "already exists" && has "bootstrap.sh"'

# 7b. the repository already exists: stop, print the commands for the remaining steps
run_case GH_REPO_EXISTS=1 -- o/app-one --template o/app-template
check "repository exists: exit 1, no repo create, prints the remaining commands" '[ "$RC" -eq 1 ] && ! logged "repo create" && has "gh repo clone o/app-one" && has "sync-brain.sh --check"'

# 8. bootstrap failures stop before the plugin install
run_case BOOT_FAIL=1 -- o/app-one --template o/app-template
check "bootstrap fails: exit 1, no --check, no claude call" '[ "$RC" -eq 1 ] && ! logged "--check" && ! logged claude && has "Not done"'
run_case BOOT_CHECK_FAIL=1 -- o/app-one --template o/app-template
check "bootstrap --check fails: exit 1, no claude call" '[ "$RC" -eq 1 ] && logged "--repo o/app-one --check" && ! logged claude'
FIX_LAYOUT=old
run_case -- o/app-one --template o/app-template
check "old layout: scripts/bootstrap.sh is used, exit 0" '[ "$RC" -eq 0 ] && logged "bootstrap scripts/bootstrap.sh --repo o/app-one" && has "old layout"'
FIX_LAYOUT=none
run_case -- o/app-one --template o/app-template
check "no bootstrap script: exit 1 saying the template predates it, no claude call" '[ "$RC" -eq 1 ] && has "predates" && ! logged claude'
FIX_LAYOUT=new

# 9. a ref that is not 40 hex stops before the install
FIX_REF=v0.1.5
run_case -- o/app-one --template o/app-template
check "ref not 40 hex: exit 1 naming it, no claude call" '[ "$RC" -eq 1 ] && has "v0.1.5" && ! logged claude'
FIX_REF=$PIN

# 10. sync-brain drift and errors give a non-zero exit naming the code
run_case SYNC_RC=1 -- o/app-one --template o/app-template
check "sync-brain drift: exit 1 naming exit 1 and drift" '[ "$RC" -eq 1 ] && has "exit 1" && has "drift"'
run_case SYNC_RC=3 -- o/app-one --template o/app-template
check "sync-brain exit 3: exit 1 naming it" '[ "$RC" -eq 1 ] && has "exit 3"'

# 11. the checkout is not at the clone's pin: WARNING, result still shown
FIX_REF=$OTHER_PIN
run_case -- o/app-one --template o/app-template
check "checkout differs from the pin: WARNING and the sync result" '[ "$RC" -eq 0 ] && has "WARNING" && has "$OTHER_PIN" && has "$PIN" && has "sync-brain: no drift"'
FIX_REF=$PIN

# 12. the new repository is empty for a moment: bounded wait, then the pull
run_case GH_EMPTY_CLONE=1 -- o/app-one --template o/app-template
check "empty clone at first: waits, pulls, exit 0" '[ "$RC" -eq 0 ] && has "no commit yet" && git -C "$C" rev-parse -q --verify HEAD >/dev/null'
run_case GH_EMPTY_CLONE=forever -- o/app-one --template o/app-template
check "clone stays empty: exit 1 after the bound, no bootstrap" '[ "$RC" -eq 1 ] && has "still has no commit" && ! logged bootstrap'

# 13. --dry-run runs no write
run_case -- o/app-one --template o/app-template --dry-run
check "--dry-run: exit 0, only reads, no clone" '[ "$RC" -eq 0 ] && ! logged "repo create" && ! logged claude && ! logged bootstrap && ! logged sync-brain && [ ! -e "$C" ]'
check "--dry-run: prints every command" 'has "gh repo create o/app-one --private --template o/app-template --clone" && has "bootstrap.sh --repo o/app-one" && has "claude plugin install" && has "marketplace add" && has "sync-brain.sh --check"'

# 14. --dir puts the clone there
run_case -- o/app-one --template o/app-template --dir "$TMP"
check "--dir: clone created under it" '[ "$RC" -eq 0 ] && [ -d "$TMP/app-one/.git" ]'
rm -rf "$TMP/app-one"

echo "SUMMARY $(basename "$0") pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
