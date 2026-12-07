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
#                                               A successful install records the clone in
#                                               $CLAUDE_CONFIG_DIR/plugins/installed_plugins.json
#                                               (.plugins[id] = [{scope, version, gitCommitSha,
#                                               projectPath}], as seen on 2.1.331) at the clone's pin,
#                                               or at CLAUDE_INSTALLED_SHA; CLAUDE_NO_RECORD=1: none;
#                                               CLAUDE_LOCAL_SHA adds a local-scope entry for the
#                                               same path (before the project one with
#                                               CLAUDE_LOCAL_FIRST=1), CLAUDE_USER_SHA a user-scope one
#   claude plugin list                          plain text, exit 0
# The script runs from a copy inside a fake plugin checkout (with an origin
# remote) whose scripts/ci/sync-brain.sh (SYNC_RC = its exit code) and
# template/.github/scripts/bootstrap.sh are stubs; the bootstrap stub records
# its calls and working directory; BOOT_FAIL=1|2 fails the write run with that
# code, BOOT_CHECK_FAIL=1 makes --check exit 1. The fixture template carries
# its own .github/scripts/bootstrap.sh and scripts/bootstrap.sh, which must
# never run (they leave a marker if they do). CLAUDE_CONFIG_DIR is always a
# per-case directory, so the real ~/.claude is never read.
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

# ---- fake plugin checkouts: the script under test, stub sync-brain and bootstrap, a plugin.json
# make_plugin <dir> <with bootstrap: yes|no> <origin url>
make_plugin() {
local FP=$1
mkdir -p "$FP/scripts/ci" "$FP/.claude-plugin"
[ -f "$SRC" ] && cp "$SRC" "$FP/scripts/new-app.sh"
mkdir -p "$FP/scripts/lib" && cp "$PLUGIN/scripts/lib/plugin-install.sh" "$FP/scripts/lib/"
printf '{"name":"dev-brain","version":"0.1.5"}\n' > "$FP/.claude-plugin/plugin.json"
if [ "$2" = yes ]; then
  mkdir -p "$FP/template/.github/scripts"
  cat > "$FP/template/.github/scripts/bootstrap.sh" <<'EOF'
#!/usr/bin/env bash
echo "bootstrap $* cwd=$(basename "$PWD")" >> "$NEWAPP_LOG"
case " $* " in *" --check "*) [ "${BOOT_CHECK_FAIL:-0}" = 1 ] && { echo "bootstrap: main is not protected"; exit 1; } ;;
  *) [ "${BOOT_FAIL:-0}" != 0 ] && { echo "bootstrap: protection on main is stricter than the baseline; --force-protection to lower it" >&2; exit "$BOOT_FAIL"; } ;; esac
exit 0
EOF
fi
cat > "$FP/scripts/ci/sync-brain.sh" <<'EOF'
#!/usr/bin/env bash
echo "sync-brain $*" >> "$NEWAPP_LOG"
case ${SYNC_RC:-0} in
  0) echo "sync-brain: no drift" ;;
  1) echo "sync-brain: drift: .github/workflows/ci.yml"; echo "sync-brain: 1 file(s) differ from the pinned dev-brain template" ;;
  3) echo "sync-brain: CLAUDE.md has no dev-brain core markers" >&2 ;;
esac
# Test hooks for the init step that follows it: a dirty tree, or an ignored (untracked) init script.
[ "${SYNC_DIRTY:-0}" = 1 ] && echo dirty >> README.md
[ "${SYNC_DROP_INIT:-0}" = 1 ] && printf '#!/usr/bin/env bash\ntouch "$NEWAPP_STATE/init-ran"\n' > scripts/init-app.sh
exit "${SYNC_RC:-0}"
EOF
git -C "$FP" init -q && git -C "$FP" add -A && git -C "$FP" commit -qm plugin
git -C "$FP" remote add origin "$3"
}
FP="$TMP/plugin"; make_plugin "$FP" yes https://github.com/grace188031/dev-brain.git
FP_OLD="$TMP/plugin-old"; make_plugin "$FP_OLD" no https://github.com/grace188031/dev-brain.git
FP_SSH="$TMP/plugin-ssh"; make_plugin "$FP_SSH" yes git@github.com:grace188031/dev-brain.git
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
    if [ "${CLAUDE_INSTALL_FAIL_ALWAYS:-0}" = 1 ] || { [ "${CLAUDE_MKT_KNOWN:-0}" != 1 ] && [ ! -f "$NEWAPP_STATE/mkt-added" ]; }; then
      echo "Installing plugin \"$3\"..."
      echo "✘ Failed to install plugin \"$3\": Plugin \"$p\" not found in marketplace \"$m\"" >&2; exit 1
    fi
    if [ "${CLAUDE_INSTALL_REORDER:-0}" = 1 ]; then jq '{enabledPlugins} + del(.enabledPlugins)' "$S" > "$S.t" && mv "$S.t" "$S"; fi
    if [ "${CLAUDE_NO_RECORD:-0}" != 1 ]; then
      sha=${CLAUDE_INSTALLED_SHA:-$(git show HEAD:.claude/settings.json | jq -r '.extraKnownMarketplaces[].source.ref')}
      mkdir -p "$CLAUDE_CONFIG_DIR/plugins"
      jq -n --arg id "$3" --arg sha "$sha" --arg pp "$PWD" \
         --arg usha "${CLAUDE_USER_SHA:-}" --arg lsha "${CLAUDE_LOCAL_SHA:-}" --arg lfirst "${CLAUDE_LOCAL_FIRST:-0}" \
        '{scope: "project", version: "0.1.5", gitCommitSha: $sha, projectPath: $pp} as $p
         | (if $lsha == "" then [] else [{scope: "local", version: "0.1.5", gitCommitSha: $lsha, projectPath: $pp}] end) as $l
         | (if $usha == "" then [] else [{scope: "user", version: "0.1.4", gitCommitSha: $usha}] end) as $u
         | {version: 2, plugins: {($id): ($u + (if $lfirst == "1" then $l + [$p] else [$p] + $l end))}}' \
        > "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
    fi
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

# make_fixture <ref> <jq filter on the settings>: the app template repository, with
# booby-trapped bootstrap scripts of its own that must never run.
make_fixture() {
  local d="$TMP/fixture" f
  rm -rf "$d"; mkdir -p "$d/.claude" "$d/.github/scripts" "$d/scripts"
  git -C "$d" init -q
  jq --arg ref "$1" '.extraKnownMarketplaces["dev-brain"].source.ref = $ref' "$PLUGIN/template/.claude/settings.example.json" \
    | jq "$2" > "$d/.claude/settings.json"
  for f in "$d/.github/scripts/bootstrap.sh" "$d/scripts/bootstrap.sh"; do
    printf '#!/usr/bin/env bash\ntouch "$NEWAPP_STATE/clone-script-ran"\necho "clone bootstrap $*" >> "$NEWAPP_LOG"\n' > "$f"; chmod +x "$f"
  done
  echo "# app" > "$d/README.md"
  # TEMPLATE_VERSION: FIX_VERSION is its raw content; @none = no file, @symlink = a symlink to
  # a valid version file, @big = a 5 KB file.
  case $FIX_VERSION in
    @none) ;;
    @symlink) printf '1.2.3\n' > "$d/VERSION_REAL"; ln -s VERSION_REAL "$d/TEMPLATE_VERSION" ;;
    @big) head -c 5120 /dev/zero | tr '\0' B > "$d/TEMPLATE_VERSION" ;;
    *) printf '%s' "$FIX_VERSION" > "$d/TEMPLATE_VERSION" ;;
  esac
  # scripts/init-app.sh: FIX_INIT none | regular | symlink (to a regular script) | ignored
  # (git-ignored: absent from the commit, SYNC_DROP_INIT=1 drops one in the clone). The script is
  # mode 644 with a shebang that fails, so only `bash scripts/init-app.sh` runs it.
  if [ "$FIX_INIT" != none ]; then
    f="$d/scripts/init-app.sh"; [ "$FIX_INIT" = symlink ] && f="$d/scripts/real-init.sh"
    cat > "$f" <<'INIT'
#!/usr/bin/env false
touch "$NEWAPP_STATE/init-ran"
if IFS= read -r l; then s=data; else s=empty; fi
top=no; [ "$(pwd -P)" = "$(cd "$(git rev-parse --show-toplevel)" && pwd -P)" ] && top=yes
echo "init-app cwd=$(basename "$PWD") top=$top stdin=$s" >> "$NEWAPP_LOG"
echo renamed > INIT_DONE.txt
if [ "${INIT_RM_TEMPLATE:-0}" = 1 ]; then
  jq 'del(.template)' scripts/release/release.config.json > t.json && mv t.json scripts/release/release.config.json
fi
[ "${INIT_FAIL:-0}" = 1 ] && { echo "init: could not rename"; exit 3; }
if [ "${INIT_HIBYTE:-0}" = 1 ]; then
  printf '\351t\351 (latin-1, at the line start: BSD sed aborts on it in a UTF-8 locale)\n'
  i=0; while [ "$i" -lt 4000 ]; do echo "init: more work, line $i, padding padding padding padding"; i=$((i + 1)); done
  touch "$NEWAPP_STATE/init-finished"
fi
exit 0
INIT
    [ "$FIX_INIT" = symlink ] && ln -s real-init.sh "$d/scripts/init-app.sh"
    [ "$FIX_INIT" = ignored ] && { rm -f "$d/scripts/init-app.sh"; echo scripts/init-app.sh > "$d/.gitignore"; }
  fi
  # scripts/release/release.config.json: FIX_RELCFG is its raw content; empty = no file.
  if [ -n "$FIX_RELCFG" ]; then mkdir -p "$d/scripts/release"; printf '%s\n' "$FIX_RELCFG" > "$d/scripts/release/release.config.json"; fi
  git -C "$d" add -A && git -C "$d" commit -qm template
  printf '%s' "$d"
}

# run_case [VAR=value ...] -- <args>: a fresh parent dir, log and state, then the script.
# Sets OUT, RC, LOG (the call log), P (the parent dir), C (the expected clone).
FIX_REF=$PIN; FIX_SETTINGS=.; PLUGDIR=$FP; FIX_VERSION=@none; FIX_INIT=none; FIX_RELCFG=
run_case() {
  local envs=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  local n=$((PASS + FAIL)); P="$TMP/case$n"; rm -rf "$P"; mkdir -p "$P/parent" "$P/state" "$P/remotes"
  : > "$P/log"
  local fx; fx=$(make_fixture "$FIX_REF" "$FIX_SETTINGS"); NEWAPP_FIXTURE_LAST=$fx
  OUT=$(cd "$P/parent" && env PATH="$SB:$PATH" NEWAPP_LOG="$P/log" NEWAPP_STATE="$P/state" NEWAPP_REMOTES="$P/remotes" \
        CLAUDE_CONFIG_DIR="$P/config" NEWAPP_FIXTURE="$fx" NEW_APP_RETRY_SLEEP=0 ${envs[@]+"${envs[@]}"} "$BASH" "$PLUGDIR/scripts/new-app.sh" "$@" 2>&1); RC=$?
  LOG=$(cat "$P/log"); C="$P/parent/app-one"
}
# The calls in order, as one line each, prefixed for a compact compare.
calls() { sed -E 's/[0-9a-f]{40}/<sha>/g; s#--root [^ ]*#--root <clone>#' <<< "$LOG"; }
has() { grep -qF -- "$1" <<< "$OUT"; }
# done_line / notdone: the "Done:" line, and everything from "Not done" on.
done_line() { grep -F 'new-app: Done:' <<< "$OUT"; }
notdone() { sed -n '/Not done/,$p' <<< "$OUT"; }
nd_has() { grep -qF -- "$1" <<< "$(notdone)"; }
logged() { grep -qF -- "$1" <<< "$LOG"; }

# 1. happy path with the fallback (marketplace not yet known on this machine)
run_case -- o/app-one --template o/app-template
WANT='gh repo view o/app-one --json name
gh repo view o/app-template --json isTemplate
gh repo create o/app-one --private --template o/app-template --clone
bootstrap --repo o/app-one cwd=app-one
bootstrap --repo o/app-one --check cwd=app-one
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
check "happy path (fallback): no WARNING (checkout at the pin, origin = marketplace, install at the pin)" '! has "WARNING"'
check "happy path (fallback): the clone's own bootstrap scripts never ran" '[ ! -e "$P/state/clone-script-ran" ] && ! logged "clone bootstrap"'
check "happy path (fallback): the install record matches the pin, and the known-marketplace risk is stated" 'has "installed at the pin" && has "already known on this machine"'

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

# 8. bootstrap: the plugin checkout's copy, run in the clone; failures stop before the plugin install
run_case BOOT_FAIL=1 -- o/app-one --template o/app-template
check "bootstrap fails: exit 1, no --check, no claude call" '[ "$RC" -eq 1 ] && ! logged "--check" && ! logged claude && has "Not done"'
check "bootstrap fails: Done = created and cloned; recovery from the bootstrap, no create/clone/pull" 'grep -qE "repository o/app-one created; cloned at [^;]*/app-one\.$" <<< "$(done_line)" && nd_has "bootstrap.sh --repo o/app-one" && nd_has "claude plugin install" && ! nd_has "gh repo create" && ! nd_has "gh repo clone" && ! nd_has " pull"'
run_case BOOT_FAIL=2 -- o/app-one --template o/app-template
check "bootstrap exit 2 (stricter protection): exit 1 naming exit 2 and its message, no claude call" '[ "$RC" -eq 1 ] && has "exit 2" && has "force-protection" && ! logged claude'
run_case BOOT_CHECK_FAIL=1 -- o/app-one --template o/app-template
check "bootstrap --check fails: exit 1, no claude call" '[ "$RC" -eq 1 ] && logged "--repo o/app-one --check" && ! logged claude'
PLUGDIR=$FP_OLD
run_case -- o/app-one --template o/app-template
check "checkout without template bootstrap.sh: exit 2 'predates v0.1.6', no repo create" '[ "$RC" -eq 2 ] && has "predates v0.1.6" && ! logged "repo create" && [ ! -e "$P/state/clone-script-ran" ]'
PLUGDIR=$FP

# 9. a ref that is not 40 hex stops before the install
FIX_REF=v0.1.5
run_case -- o/app-one --template o/app-template
check "ref not 40 hex: exit 1 naming the field and why, never the value, no bootstrap, no claude call" '[ "$RC" -eq 1 ] && has "source.ref is not exactly 40 lower-case hex characters: it has 6 characters" && ! has "v0.1.5" && ! logged bootstrap && ! logged claude'
FIX_REF=$(tr 'a-f' 'A-F' <<< "$PIN")
run_case -- o/app-one --template o/app-template
check "ref in upper-case hex: exit 1, no claude call" '[ "$RC" -eq 1 ] && ! logged claude'
FIX_REF=$PIN

# 9b. reproduced inputs from the security review (P2-7): each stops before bootstrap and claude
FIX_SETTINGS='.extraKnownMarketplaces = {"m": .extraKnownMarketplaces["dev-brain"]} | .enabledPlugins = {"--scope=user@m": true}'
run_case -- o/app-one --template o/app-template
check "plugin id '--scope=user@m': exit 1, no bootstrap, no claude call" '[ "$RC" -eq 1 ] && has "--scope=user@m" && ! logged bootstrap && ! logged claude'
FIX_SETTINGS='.extraKnownMarketplaces["dev-brain"].source = {"source": "github other/repo", "repo": "'"$PIN"'", "ref": ""}'
run_case -- o/app-one --template o/app-template
check "source 'github other/repo' (space-joined fields): exit 1, no bootstrap, no claude call" '[ "$RC" -eq 1 ] && ! logged bootstrap && ! logged claude && ! has "pins other/repo"'
FIX_SETTINGS='.extraKnownMarketplaces["dev-brain"].source.repo = "someone-else/dev-brain"'
run_case -- o/app-one --template o/app-template
check "marketplace repo is not this checkout's origin: WARNING naming both, exit 1, no bootstrap, no claude call" '[ "$RC" -eq 1 ] && has "WARNING" && has "someone-else/dev-brain" && has "grace188031/dev-brain" && has "--allow-other-marketplace" && ! logged bootstrap && ! logged claude'
run_case -- o/app-one --template o/app-template --allow-other-marketplace
check "--allow-other-marketplace: WARNING, then the run goes on with that repo" '[ "$RC" -eq 0 ] && has "WARNING" && logged "marketplace add someone-else/dev-brain#"'
FIX_SETTINGS='.enabledPlugins = {"dev-brain@dev-brain": true, "other@dev-brain": true}'
run_case -- o/app-one --template o/app-template
check "two plugins enabled from the marketplace: exit 1, no claude call" '[ "$RC" -eq 1 ] && ! logged claude'
FIX_SETTINGS=.
PLUGDIR=$FP_SSH
run_case -- o/app-one --template o/app-template
check "ssh origin (git@github.com:owner/name.git) equals the https marketplace repo: no marketplace WARNING" '[ "$RC" -eq 0 ] && ! has "is not this checkout"'
PLUGDIR=$FP

# 9f. an origin with a token in its userinfo: compared and printed without it. The
# credential-shaped value is built at run time from parts, never written whole in a file.
TOKP=gh; TOK="${TOKP}p_$(printf '%036d' 7)"
FP_TOK="$TMP/plugin-tok"; make_plugin "$FP_TOK" yes "https://x-access-token:$TOK@github.com/grace188031/dev-brain.git"
FP_TOK2="$TMP/plugin-tok2"; make_plugin "$FP_TOK2" yes "https://x-access-token:$TOK@github.com/someone/fork.git"
PLUGDIR=$FP_TOK
run_case -- o/app-one --template o/app-template
check "token in origin's userinfo, same repository: exit 0, no marketplace WARNING" '[ "$RC" -eq 0 ] && ! has "is not this checkout"'
check "token in origin's userinfo, same repository: the token is never printed" '! has "$TOK" && ! has "x-access-token"'
PLUGDIR=$FP_TOK2
run_case -- o/app-one --template o/app-template
check "token in origin's userinfo, other repository: WARNING and exit 1, origin named without the token" '[ "$RC" -eq 1 ] && has "WARNING" && has "someone/fork" && ! has "$TOK" && ! has "x-access-token"'
# Userinfo is stripped from the authority only: an `@` in the path is not userinfo, so
# a non-GitHub origin whose path holds `@github.com/<the repo>` is never read as GitHub.
FP_PATHAT="$TMP/plugin-pathat"; make_plugin "$FP_PATHAT" yes "https://evil.example/x@github.com/grace188031/dev-brain.git"
PLUGDIR=$FP_PATHAT
run_case -- o/app-one --template o/app-template
check "an @ in the origin's path is not userinfo: a non-GitHub origin is not this repository (WARNING, exit 1)" '[ "$RC" -eq 1 ] && has "WARNING" && has "unreadable" && ! logged bootstrap'
# An origin it cannot parse is named "unreadable", never printed (it may carry a token).
n=0
for u in "https://github.com/grace188031/dev-brain.git?access_token=$TOK" "https://github.com/grace188031/dev-brain.git#$TOK" \
         "$TOK@github.com:grace188031/dev-brain.git" "https:/u:$TOK@github.com/grace188031/dev-brain.git"; do
  n=$((n + 1)); FPU="$TMP/plugin-unread$n"; make_plugin "$FPU" yes "$u"; PLUGDIR=$FPU
  run_case -- o/app-one --template o/app-template
  check "an unparsable origin ($n): WARNING 'unreadable', exit 1, the value never printed" '[ "$RC" -eq 1 ] && has "unreadable" && ! has "$TOK" && ! has "access_token"'
done
PLUGDIR=$FP

# 9g. every enabledPlugins entry is validated; a refusal names the key, never the value
FIX_SETTINGS='.enabledPlugins = {"dev-brain@dev-brain": true, "evil@dev-brain": "true"}'
run_case -- o/app-one --template o/app-template
check "enabledPlugins value \"true\" (a string): exit 1 naming the key, no bootstrap, no claude call" '[ "$RC" -eq 1 ] && has "\"evil@dev-brain\" has a value that is not the JSON boolean" && ! logged bootstrap && ! logged claude'
FIX_SETTINGS='.enabledPlugins = {"dev-brain@dev-brain": true, "evil@dev-brain": "VALUE-MUST-NOT-PRINT"}'
run_case -- o/app-one --template o/app-template
check "enabledPlugins string value: refused, the value never printed" '[ "$RC" -eq 1 ] && has "\"evil@dev-brain\"" && ! has "VALUE-MUST-NOT-PRINT"'
FIX_SETTINGS='.enabledPlugins = {"dev-brain@dev-brain": true, "tool@other-market": true}'
run_case -- o/app-one --template o/app-template
check "a plugin of an undeclared, non-built-in marketplace: a WARNING naming the key, the run goes on (exit 0)" '[ "$RC" -eq 0 ] && has "WARNING: enabledPlugins \"tool@other-market\"" && logged "claude plugin install dev-brain@dev-brain"'
FIX_SETTINGS='.enabledPlugins = {"dev-brain@dev-brain": true, "x@claude-plugins-official": true, "y@claude-plugins-official": false}'
run_case -- o/app-one --template o/app-template
check "plugins of the built-in marketplace (true or false): exit 0, no enabledPlugins WARNING" '[ "$RC" -eq 0 ] && ! has "WARNING: enabledPlugins"'
FIX_SETTINGS='.enabledPlugins = {"dev-brain@dev-brain": true, "x@claude-plugins-official": "true"}'
run_case -- o/app-one --template o/app-template
check "a built-in marketplace entry with a string value is still refused" '[ "$RC" -eq 1 ] && has "\"x@claude-plugins-official\" has a value that is not the JSON boolean" && ! logged claude'
FIX_SETTINGS='.enabledPlugins = {"x@claude-plugins-official": true}'
run_case -- o/app-one --template o/app-template
check "no plugin enabled from the dev-brain marketplace: refused" '[ "$RC" -eq 1 ] && ! logged claude'
FIX_SETTINGS='.enabledPlugins = {"dev-brain@dev-brain": true, "bad key@dev-brain": false}'
run_case -- o/app-one --template o/app-template
check "a key that is not <plugin>@<marketplace>: exit 1 naming it" '[ "$RC" -eq 1 ] && has "\"bad key@dev-brain\" is not <plugin>@<marketplace>" && ! logged claude'
FIX_SETTINGS='.enabledPlugins = {"dev-brain@dev-brain": true, "old@dev-brain": false}'
run_case -- o/app-one --template o/app-template
check "a disabled (false) plugin of the declared marketplace beside the one enabled: exit 0" '[ "$RC" -eq 0 ]'
FIX_SETTINGS='.enabledPlugins = {"dev-brain@dev-brain": true, "evil@dev-brain": "true"}'
run_case -- o/app-one --template o/app-template
check "after a pin refusal: the recovery says to fix settings.json first, with no interpolated pin" 'nd_has "fix .claude/settings.json first" && ! nd_has "evil" && ! nd_has "marketplace add grace188031" && ! nd_has "install dev-brain@dev-brain"'
FIX_SETTINGS='.extraKnownMarketplaces["dev-brain"].source.repo = "someone-else/dev-brain"'
run_case -- o/app-one --template o/app-template
check "after an origin refusal: the recovery never prints the refused repo in a command" '[ "$RC" -eq 1 ] && nd_has "fix .claude/settings.json first" && ! nd_has "someone-else"'
FIX_SETTINGS=.

# 9d. what is done, after a failure in each later step
run_case CLAUDE_INSTALL_FAIL_ALWAYS=1 -- o/app-one --template o/app-template
check "install fails: Done includes the bootstrap; recovery from the install, no bootstrap" '[ "$RC" -eq 1 ] && grep -qF "bootstrap applied and checked" <<< "$(done_line)" && ! grep -qF "plugin dev-brain@dev-brain installed" <<< "$(done_line)" && nd_has "claude plugin install" && nd_has "marketplace add grace188031/dev-brain#$PIN" && ! nd_has "bootstrap.sh"'
run_case CLAUDE_ADD_MODE=extra -- o/app-one --template o/app-template
check "settings change stops: Done includes the install; recovery = diff/restore and sync, no install" '[ "$RC" -eq 1 ] && grep -qF "plugin dev-brain@dev-brain installed" <<< "$(done_line)" && nd_has "git restore .claude/settings.json" && nd_has "sync-brain.sh --check" && ! nd_has "claude plugin install"'
run_case SYNC_RC=1 -- o/app-one --template o/app-template
check "sync drift: Done includes settings.json; recovery = sync only" '[ "$RC" -eq 1 ] && grep -qF "settings.json equal to the committed file" <<< "$(done_line)" && nd_has "sync-brain.sh --check" && ! nd_has "git restore" && ! nd_has "claude plugin install"'
run_case GH_IS_TEMPLATE=false -- o/app-one --template o/app-template
check "a step-0 stop: Done: nothing; recovery starts with the create" 'grep -qF "Done: nothing" <<< "$(done_line)" && nd_has "gh repo create o/app-one --private"'

# 9e. --public is passed through; private stays the default
run_case -- o/app-one --template o/app-template --public
check "--public: gh repo create --public" '[ "$RC" -eq 0 ] && logged "gh repo create o/app-one --public --template o/app-template --clone"'
run_case -- o/.app --template o/app-template
check "a name starting with '.': exit 2, the usage says why, and says GitHub Free refuses protection on private repositories" '[ "$RC" -eq 2 ] && has "starting with" && has "GitHub Free"'

# 9c. the install record (best effort, never fails the run)
run_case CLAUDE_MKT_KNOWN=1 CLAUDE_INSTALLED_SHA=$OTHER_PIN -- o/app-one --template o/app-template
check "installed from another ref: exit 0, WARNING with both SHAs and the fix" '[ "$RC" -eq 0 ] && has "WARNING" && has "${OTHER_PIN:0:12}" && has "$PIN" && has "marketplace update"'
# every entry for this clone counts, in any order, and a user-level one is named (G-1)
run_case CLAUDE_MKT_KNOWN=1 CLAUDE_LOCAL_SHA=$OTHER_PIN -- o/app-one --template o/app-template
check "install record: project entry at the pin, then a local one at another commit: WARNING naming it, exit 0" '[ "$RC" -eq 0 ] && has "WARNING" && has "scope=local" && has "${OTHER_PIN:0:12}" && ! has "installed at the pin"'
run_case CLAUDE_MKT_KNOWN=1 CLAUDE_LOCAL_SHA=$OTHER_PIN CLAUDE_LOCAL_FIRST=1 -- o/app-one --template o/app-template
check "install record: the same two entries in the other order: WARNING, exit 0" '[ "$RC" -eq 0 ] && has "WARNING" && has "scope=local" && ! has "installed at the pin"'
run_case CLAUDE_MKT_KNOWN=1 CLAUDE_USER_SHA=$OTHER_PIN -- o/app-one --template o/app-template
check "install record: a user-level entry at another commit: WARNING naming it, exit 0" '[ "$RC" -eq 0 ] && has "WARNING" && has "scope=user" && has "${OTHER_PIN:0:12}"'
run_case CLAUDE_MKT_KNOWN=1 CLAUDE_USER_SHA="$PIN" -- o/app-one --template o/app-template
check "install record: a user-level entry at the pin: no WARNING" '[ "$RC" -eq 0 ] && ! has "WARNING" && has "installed at the pin"'
run_case CLAUDE_NO_RECORD=1 -- o/app-one --template o/app-template
check "no install record: exit 0, says the check could not be made" '[ "$RC" -eq 0 ] && has "could not be made"'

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
check "clone stays empty: Done names the repository and the clone, the recovery starts with a pull, never a create" 'grep -qF "repository o/app-one created; cloned at" <<< "$(done_line)" && grep -qF "(no commit yet)" <<< "$(done_line)" && nd_has "/parent/app-one pull" && nd_has "bootstrap.sh --repo o/app-one" && ! nd_has "gh repo create" && ! nd_has "gh repo clone"'
git -C "$NEWAPP_FIXTURE_LAST" push -q "$P/remotes/o/app-one.git" HEAD:refs/heads/main 2>/dev/null
check "clone stays empty: the printed 'git -C <clone> pull' works once the remote has the commit" 'git -C "$C" pull -q 2>/dev/null && git -C "$C" rev-parse -q --verify HEAD >/dev/null'

# 13. --dry-run runs no write
run_case -- o/app-one --template o/app-template --dry-run
check "--dry-run: exit 0, only reads, no clone" '[ "$RC" -eq 0 ] && ! logged "repo create" && ! logged claude && ! logged bootstrap && ! logged sync-brain && [ ! -e "$C" ]'
check "--dry-run: prints every command" 'has "gh repo create o/app-one --private --template o/app-template --clone" && has "bootstrap.sh --repo o/app-one" && has "claude plugin install" && has "marketplace add" && has "sync-brain.sh --check"'

# 14. --dir puts the clone there
run_case -- o/app-one --template o/app-template --dir "$TMP"
check "--dir: clone created under it" '[ "$RC" -eq 0 ] && [ -d "$TMP/app-one/.git" ]'
rm -rf "$TMP/app-one"

# 15. the template's version (TEMPLATE_VERSION): printed only in the X.Y.Z shape, never its content
ESC=$(printf '\033')
noesc() { ! grep -qF -- "$ESC" <<< "$OUT"; }
FIX_VERSION=$'1.2.3\n'
run_case -- o/app-one --template o/app-template
check "version: a valid TEMPLATE_VERSION is printed, after the clone, and again in the summary" '[ "$RC" -eq 0 ] && [ "$(grep -c "created from the template at version 1.2.3" <<< "$OUT")" -eq 2 ]'
FIX_VERSION=0.10.0
run_case -- o/app-one --template o/app-template
check "version: X.Y.Z without a trailing newline, a 0 part and a 10 part" '[ "$RC" -eq 0 ] && has "at version 0.10.0"'
FIX_VERSION=@none
run_case -- o/app-one --template o/app-template
check "version: no TEMPLATE_VERSION: says the template declares no version, exit 0" '[ "$RC" -eq 0 ] && has "the template declares no version" && ! has "could not be read as a version"'
n=0
for v in v0.1.0 7.7 $'7.7.7\n\n' $'7.7.8\r\n' 01.2.3 1.2.3.4 1234567890.0.0 $'\033[31mEVIL$(touch "$NEWAPP_STATE/pwned")`touch "$NEWAPP_STATE/pwned2"`' @big @symlink; do
  n=$((n + 1)); FIX_VERSION=$v
  run_case -- o/app-one --template o/app-template
  check "version: invalid shape ($n): 'could not be read as a version', exit 0, content never printed, nothing executed" '[ "$RC" -eq 0 ] && has "could not be read as a version" && ! has "at version" && ! has "v0.1.0" && ! has "7.7" && ! has "EVIL" && ! has "BBBB" && ! has "01.2.3" && ! has "1.2.3.4" && ! has "1234567890" && noesc && [ ! -e "$P/state/pwned" ] && [ ! -e "$P/state/pwned2" ]'
done
FIX_VERSION=$'1.2.3\n'
run_case -- o/app-one --template o/app-template --dry-run
check "version: --dry-run names the version report as a step, reads no clone" '[ "$RC" -eq 0 ] && has "TEMPLATE_VERSION" && ! has "at version" && [ ! -e "$C" ]'
FIX_VERSION=@none

# 16. the template's init script: listed by default, run only with --run-init
printf 'STDIN-MUST-NOT-REACH\n' > "$TMP/stdin"
FIX_INIT=regular
run_case -- o/app-one --template o/app-template < "$TMP/stdin"
check "init, no flag: exit 0, NOT executed, listed under 'Left for you' with the exact command" '[ "$RC" -eq 0 ] && [ ! -e "$P/state/init-ran" ] && ! logged init-app && has "Left for you" && has "  \$ bash scripts/init-app.sh" && has "read it first"'
check "init, no flag: the calls are unchanged" '[ "$(calls)" = "$WANT" ]'
run_case -- o/app-one --template o/app-template --run-init < "$TMP/stdin"
check "--run-init: exit 0, ran once from the clone root with stdin at /dev/null" '[ "$RC" -eq 0 ] && [ -e "$P/state/init-ran" ] && [ "$(grep -c init-app <<< "$LOG")" -eq 1 ] && logged "init-app cwd=app-one top=yes stdin=empty"'
check "--run-init: after the plugin and sync steps (the last call)" '[ "$(calls)" = "$WANT
init-app cwd=app-one top=yes stdin=empty" ]'
check "--run-init: its own numbered step, and the summary says the changes are uncommitted and not committed by the script" 'has "[5/6]" && has "[6/6]" && has "1 line(s) in git status --short" && has "uncommitted" && has "never commits or pushes" && ! has "Left for you: the template ships"'
check "--run-init: the script made no commit" '[ "$(git -C "$C" rev-list --count HEAD)" -eq 1 ] && [ -n "$(git -C "$C" status --porcelain)" ]'
run_case INIT_FAIL=1 -- o/app-one --template o/app-template --run-init
check "--run-init, the script fails: exit 1 at step 5, Done includes the sync check, recovery = the init script only" '[ "$RC" -eq 1 ] && has "FAILED at step 5" && has "exit 3" && grep -qF "sync-brain check passed" <<< "$(done_line)" && nd_has "bash scripts/init-app.sh" && ! nd_has "sync-brain.sh --check" && ! nd_has "claude plugin install" && ! nd_has "bootstrap.sh"'
# A non-UTF-8 byte in its output (under a UTF-8 locale) must not close the output pipe: BSD sed
# aborts on an illegal byte sequence unless LC_ALL=C, and the init script then dies of SIGPIPE.
run_case INIT_HIBYTE=1 LC_ALL=en_US.UTF-8 -- o/app-one --template o/app-template --run-init
check "--run-init, a 0xE9 byte in its output: the script runs to the end, exit 0, later lines shown" '[ "$RC" -eq 0 ] && [ -e "$P/state/init-finished" ] && LC_ALL=C grep -qaF "$(printf "  | \351t\351 (latin-1")" <<< "$OUT" && has "  | init: more work, line 3999," && ! has "illegal byte"'
FIX_INIT=symlink
run_case -- o/app-one --template o/app-template --run-init
check "--run-init, a symlinked script: not run, left for you with the reason, exit 0" '[ "$RC" -eq 0 ] && [ ! -e "$P/state/init-ran" ] && has "symlink" && has "Left for you"'
FIX_INIT=ignored
run_case SYNC_DROP_INIT=1 -- o/app-one --template o/app-template --run-init
check "--run-init, an untracked (ignored) script: not run, the reason says not tracked, exit 0" '[ "$RC" -eq 0 ] && [ ! -e "$P/state/init-ran" ] && has "not tracked"'
FIX_INIT=regular
run_case SYNC_DIRTY=1 -- o/app-one --template o/app-template --run-init
check "--run-init, a dirty tree at that moment: not run, says why, exit 0" '[ "$RC" -eq 0 ] && [ ! -e "$P/state/init-ran" ] && has "not clean" && has "Left for you"'
run_case -- o/app-one --template o/app-template --run-init --dry-run
check "--run-init --dry-run: lists the step, runs nothing" '[ "$RC" -eq 0 ] && has "bash scripts/init-app.sh" && [ ! -e "$P/state/init-ran" ] && ! logged init-app && [ ! -e "$C" ]'
FIX_INIT=none
run_case -- o/app-one --template o/app-template --run-init
check "--run-init, no init script in the template: one informational line, exit 0" '[ "$RC" -eq 0 ] && [ "$(grep -c "has no scripts/init-app.sh" <<< "$OUT")" -eq 1 ] && ! has "FAILED" && ! has "WARNING"'

# 17. an inherited release `template` block: a WARNING naming the three places, never a value
RC_TPL='{"components":{"app":{"path":".","version_file":"package.json","kind":"json"}},"changelog":"CHANGELOG.md","template":{"series":"SERIES-MUST-NOT-PRINT","version_file":"TEMPLATE_VERSION","changelog":"TEMPLATE_CHANGELOG.md"}}'
FIX_RELCFG=$RC_TPL
run_case -- o/app-one --template o/app-template
check "template block: exit 0, WARNING naming the three places, no value printed" '[ "$RC" -eq 0 ] && has "WARNING: the new app inherited" && has "scripts/release/release.config.json" && has "GUARD_RELEASE_TAG_ERE" && has ".claude/guard.conf" && has "releaseTagPatterns" && has "plan_sync/board.config.json" && ! has "SERIES-MUST-NOT-PRINT" && ! has "TEMPLATE_CHANGELOG"'
FIX_RELCFG='{"components":{},"template":{"series":"EVIL\nLINE\u001b[31m","x":"\u001b]0;pwn\u0007"}}'
run_case -- o/app-one --template o/app-template
check "template block with a hostile value (newline, escapes): WARNING, the value never reaches the output" '[ "$RC" -eq 0 ] && has "WARNING: the new app inherited" && ! has "EVIL" && ! has "pwn" && noesc'
FIX_RELCFG='{"components":{},"changelog":"CHANGELOG.md"}'
run_case -- o/app-one --template o/app-template
check "no template key: no WARNING" '[ "$RC" -eq 0 ] && ! has "WARNING"'
FIX_RELCFG='{"template": not json'
run_case -- o/app-one --template o/app-template
check "release config not JSON: skipped silently, no WARNING" '[ "$RC" -eq 0 ] && ! has "WARNING" && ! has "release.config.json"'
FIX_RELCFG=$RC_TPL; FIX_INIT=regular
run_case INIT_RM_TEMPLATE=1 -- o/app-one --template o/app-template --run-init
check "--run-init removed the template key: no WARNING" '[ "$RC" -eq 0 ] && [ -e "$P/state/init-ran" ] && ! has "WARNING"'
run_case -- o/app-one --template o/app-template --run-init
check "--run-init left the template key: WARNING" '[ "$RC" -eq 0 ] && [ -e "$P/state/init-ran" ] && has "WARNING: the new app inherited"'
FIX_RELCFG=; FIX_INIT=none

echo "SUMMARY $(basename "$0") pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
