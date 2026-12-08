#!/usr/bin/env bash
# update-plugin.sh [--dry-run] [--allow-other-marketplace]
# update-plugin.sh --check [--allow-other-marketplace]
# update-plugin.sh --prepare [<version>] [--dry-run] [--full] [--allow-downgrade]
#                  [--allow-other-marketplace]
#
# The dev-brain pin bump for an existing consumer, in a plain terminal (not a
# Claude Code session), always run from inside the consumer checkout. It never
# logs in, never commits, never pushes and never opens a PR. Three modes:
#
# DEFAULT (no mode flag): make the local plugin match the committed pin. Run
# it after a pin-bump PR merged (and pulled), or any time the installed plugin
# must match .claude/settings.json. From any dev-brain checkout or from the
# installed plugin root: nothing version-specific is read from this script's
# own checkout, so it need not sit on a release tag.
#   0. Reads HEAD's committed .claude/settings.json and .claude/guard.conf and
#      validates them: the pin as new-app.sh validates it (one marketplace, a
#      github source, a strict <owner/name> repo, a 40 lower-case hex ref,
#      every enabledPlugins entry a plain <plugin>@<marketplace> with a JSON
#      boolean, exactly one enabled from the marketplace; a plugin of a
#      marketplace neither declared nor built in is a WARNING only), autoUpdate
#      false and DEV_BRAIN_VERSION x.y.z (as the consumer CI's plan-lint-ci.sh
#      requires). When this checkout has an origin, the marketplace repo must
#      be it (credentials stripped first), unless --allow-other-marketplace.
#      The working copy of .claude/settings.json must equal HEAD's.
#      Then the USER-LEVEL CHECK (every mode, before any claude command, branch
#      or edit): ${CLAUDE_CONFIG_DIR:-~/.claude}/settings.json and the
#      consumer's untracked .claude/settings.local.json are read, read-only.
#      An extraKnownMarketplaces entry for the same marketplace whose ref is
#      not the target pin (the committed pin here, the new release in
#      --prepare; compared inside jq, so a trailing newline is not the pin), or
#      is not a 40-hex SHA, or a file that is not a regular readable file or
#      cannot be read as JSON (an empty or whitespace-only file has no entry),
#      REFUSES (exit 1) naming the file, with the fix in order: remove that entry by hand (this
#      script never edits that file), claude plugin marketplace update, claude
#      plugin update --scope project, update-plugin.sh --check, restart the
#      session (in --prepare: remove it, run --prepare again, restart). Such an
#      entry can make claude install its ref instead of the pin (from
#      settings.local.json it may: not verified). An entry AT the
#      target pin is a WARNING (it goes stale at the next bump). Only that ref is
#      ever printed from the file.
#   1. claude plugin marketplace update <marketplace>; when it fails (the
#      marketplace is not known here), claude plugin marketplace add
#      <repo>#<pin> --scope project. Then claude plugin update <plugin>
#      --scope project; when that fails (for example the plugin is not
#      installed for this project), the install path new-app.sh uses.
#      Only exit statuses are read, never claude's output.
#   2. .claude/settings.json is restored from HEAD ONLY when the difference is
#      the known CLI rewrite (key order, a dropped "autoUpdate": false under
#      extraKnownMarketplaces); any other difference stops, diff printed. Any
#      other file the claude commands changed (git status against the state
#      before them) is listed and fails the run; nothing is reverted.
#   3. VERIFIES the install record (${CLAUDE_CONFIG_DIR:-~/.claude}/plugins/
#      installed_plugins.json): a scope "project" entry for this project must
#      exist, and EVERY entry for this project path must be at
#      DEV_BRAIN_VERSION and the pin; a user-level entry (no projectPath) of
#      the plugin off the pin is a WARNING naming it and leaves the install
#      not verified (which one Claude Code loads is not verified). Anything
#      else, no entry or an unreadable record is a failure (exit 1); each
#      entry is listed with its scope and short commit. Then: restart the session;
#      SessionStart must read "dev-brain plugin <version> loaded".
#
# --check: only reads (no claude, no fetch, no write), in both modes' terms:
#   the user-level check above (a refusal stops it, exit 1), HEAD's pin and
#   DEV_BRAIN_VERSION against the install record and, when this checkout is clean and exactly on its
#   release tag, whether that release is newer than the pin (the releases in
#   between are listed). Exit 0 when all are in step, 1 otherwise.
#
# --prepare: prepare the bump PR in the working tree on a new branch, with a
# dev-brain clone checked out at the release you want:
#   git -C <dev-brain clone> fetch --tags origin
#   git -C <dev-brain clone> checkout v<version>
#   bash <dev-brain clone>/scripts/update-plugin.sh --prepare
# This checkout is the source of truth for the target (its plugin.json
# version, commit, CHANGELOG.md and scripts); <version>, when given, must
# equal its plugin.json version. Steps, each announced; the first failure
# stops with what was done, what was not and the commands for the rest; a
# file is never left half-edited (written beside it, then moved):
#   0. This checkout is clean, `git fetch --tags origin` succeeds, HEAD is
#      v<version>^{commit}, on origin/main: the facts consumer CI checks. The
#      consumer's integration branch (GUARD_INTEGRATION_BRANCH, else
#      GUARD_DEFAULT_BRANCH, else origin's default branch, else main) is
#      fetched and its committed pin validated as above (DEV_BRAIN_VERSION
#      may be absent there); the marketplace repo must be this checkout's
#      origin; the consumer's working tree must be clean. Then the user-level
#      check above against the TARGET pin (an entry still at the old pin
#      refuses).
#   1. Compare the pin with the target and list the releases between. On the
#      target already: the read-only sync-brain --check, then stop. Older
#      than the pin: stop unless --allow-downgrade.
#   2. git checkout --no-track -b chore/root/dev-brain-v<version> <base>. A
#      branch of that name with no commits of its own is reused: a local one
#      whose tip is <base>'s commit is checked out (then HEAD must be that
#      branch, symbolic-ref, at <base>); one only on origin at that commit gets
#      a local branch made as above. Origin's side is its live tip (git
#      ls-remote), never a stale remote-tracking ref. A branch behind <base>
#      (an ancestor) refuses with "delete it"; one at any other commit, or
#      local and origin at different commits, refuses; nothing is deleted,
#      moved or forced. Then the one ref string of
#      .claude/settings.json replaced in place (checked: jq -S of the result
#      equals jq -S of the original with only that value set); every
#      DEV_BRAIN_VERSION line of .claude/guard.conf rewritten in place with
#      its quoting, or one added after the last GUARD_ line.
#   3. Steps 1 and 2 of the default mode with the new ref, settled against
#      the step-2 file (not HEAD), then step 3's install record check (a
#      mismatch is reported as a failed check). This installs the new version
#      on this machine for the project before the bump PR merges: when the
#      record shows it, the output says so, and (when the old checkout's
#      DEV_BRAIN_VERSION is set and differs) that a session restarted before
#      the merge on the old pin prints the SessionStart version mismatch
#      warning (expected). When the record does not show it, the FAIL line
#      and the closing line call it expected before the merge, cleared by
#      running this script without --prepare after the merge, only when
#      every entry for this project is still at the old pin and no
#      user-level install is off the pin; any other record state is a plain
#      FAIL to fix (the exit code is 1 either way).
#   4. This checkout's scripts/ci/sync-brain.sh --root <consumer> --check
#      (exit 3 or 4 stops; drift, exit 1, is expected and only information:
#      the sync writes it), then the sync. Then one PASS or FAIL line each,
#      all run: sync-brain --check again (drift left after the sync is a
#      failed check), then, each that exists: .github/scripts/lint-shell.sh,
#      .github/scripts/test-detect-changes.sh,
#      .github/scripts/tests/test-plan-lint-ci.sh (DEV_BRAIN_ROOT=<this
#      checkout>), .claude/scripts/tests/test-brain-guard.sh, this checkout's
#      hooks/tests/check-conf.sh <consumer>, and with --full only
#      DEV_BRAIN_ROOT=<this checkout> .github/scripts/plan-lint-ci.sh guards
#      (the whole hook suite: slow). These are the only consumer scripts this
#      tool ever runs, only in --prepare, and only a copy that is
#      byte-identical to this checkout's template/ copy and has no
#      sync-brain keep block: a script with a keep block (today
#      test-detect-changes.sh, project-locked-cases) carries the project's
#      own lines, which the sync keeps, so it is listed as "not run here"
#      and left to CI. Last, when the consumer has plan_sync/board.config.json,
#      the NEW version's whole-repo plan lint, as consumer CI runs it:
#      python3 <this checkout>/scripts/plan_lint.py --root <consumer>
#      (PYTHONDONTWRITEBYTECODE=1, so this checkout stays clean); non-zero is
#      a failed check with its non-zero lines shown: the consumer must be
#      fixed (the docs or config the new version requires) before or with the
#      bump PR, or CI fails on the next PR that touches a plan directory.
#      Without that file: a failed check when a consumer workflow runs
#      plan-lint-ci.sh plans (or all), which fails without it; otherwise one
#      line says it is skipped. The generator checks CI runs when the config
#      enables them (generators.schema, generators.apiDir) are named in one
#      line, not run. A failing check undoes
#      nothing: it is work for the PR.
#   5. git status --short, git diff --stat, the "Upgrading from" block of
#      every CHANGELOG.md entry after the pinned version up to the target,
#      oldest first, verbatim; then what is left for you.
#
# --dry-run prints the commands and edits and runs none of them (the step-0
# reads still run; in --prepare they include the two fetches, which only
# update remote-tracking refs). --help prints this header.
# Exit 0 = done or in step; 1 = a step or check failed, or --check found
# something out of step; 2 = usage or a missing prerequisite.
# Bash 3.2 + jq; BSD or GNU tools.
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd -P)
PLUGIN=$(cd "$HERE/.." && pwd -P)
SYNC="$PLUGIN/scripts/ci/sync-brain.sh"
CHECKCONF="$PLUGIN/hooks/tests/check-conf.sh"
LIB="$HERE/lib/plugin-install.sh"
S=.claude/settings.json
G=.claude/guard.conf

say() { printf 'update-plugin: %s\n' "$*"; }
usage() {
  say "$*" >&2
  say "usage: update-plugin.sh [--check | --prepare [<version>] [--full] [--allow-downgrade]] [--dry-run] [--allow-other-marketplace]  (--help for more)" >&2
  say "  run it from inside the consumer checkout" >&2
  exit 2
}
prereq() { say "$*" >&2; exit 2; }

WANT=""; PREP=no; CHECK=no; DRY=no; FULL=no; DOWN=no; OTHER_MKT=no
while [ $# -gt 0 ]; do
  case $1 in
    -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    --prepare) PREP=yes; shift ;;
    --check) CHECK=yes; shift ;;
    --dry-run) DRY=yes; shift ;;
    --full) FULL=yes; shift ;;
    --allow-downgrade) DOWN=yes; shift ;;
    --allow-other-marketplace) OTHER_MKT=yes; shift ;;
    -*) usage "unknown option $1" ;;
    *) [ -z "$WANT" ] || usage "one version only (got $WANT and $1)"; WANT=${1#v}; shift ;;
  esac
done
VER_RE='^[0-9]+\.[0-9]+\.[0-9]+$'
[ -z "$WANT" ] || [[ $WANT =~ $VER_RE ]] || usage "'$WANT' is not a version x.y.z"
if [ "$CHECK" = yes ]; then
  [ "$PREP" = no ] && [ "$DRY" = no ] || usage "--check only reads; it takes neither --prepare nor --dry-run"
fi
if [ "$PREP" = no ]; then
  [ -z "$WANT" ] && [ "$FULL" = no ] && [ "$DOWN" = no ] || usage "<version>, --full and --allow-downgrade go with --prepare"
fi
MODE=sync; [ "$PREP" = yes ] && MODE=prepare; [ "$CHECK" = yes ] && MODE=check

# Tools first.
MISSING=""
TOOLS="git jq"; [ "$MODE" = check ] || TOOLS="$TOOLS claude"
for t in $TOOLS; do command -v "$t" >/dev/null 2>&1 || MISSING="$MISSING $t"; done
[ -z "$MISSING" ] || prereq "missing on PATH:$MISSING (install it, then run again)"
[ -f "$LIB" ] || prereq "$LIB is missing: this dev-brain checkout is incomplete"
# shellcheck source=lib/plugin-install.sh
. "$LIB"

CONS=$(git rev-parse --show-toplevel 2>/dev/null) || prereq "run it from inside the consumer's git checkout"
CONS=$(cd "$CONS" && pwd -P)
[ "$CONS" != "$PLUGIN" ] || prereq "run it from the consumer checkout, not from the dev-brain checkout"
cd "$CONS" || prereq "cannot enter $CONS"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/update-plugin.XXXXXX") || { say "mktemp failed" >&2; exit 1; }
WIP=""   # a temporary file beside an edited file, removed on exit if a move did not happen
trap 'rm -rf "$TMP"; [ -z "$WIP" ] || rm -f "$WIP"' EXIT

# Known once read and validated; placeholders until then.
PLUG="<plugin>@<marketplace>"; MKT="<marketplace>"; MREPO="<repo>"; OLD_REF="<ref>"; OLD_VER=""
TARGET="<target commit>"; VER=${WANT:-<version>}; BR="chore/root/dev-brain-v<version>"
INTEG="<integration branch>"; START_NAME="<base>"; LABEL=security-reviewed
CUR=0; TOTAL=5; [ "$MODE" = prepare ] || TOTAL=3; [ "$MODE" = check ] && TOTAL=2

# q <word>: as typed in a shell; a <placeholder> stays readable.
q() { case $1 in *[!A-Za-z0-9_./:@#=+,%-]*) case $1 in *'<'*'>'*) printf '%s' "$1" ;; *) printf '%q' "$1" ;; esac ;; *) printf '%s' "$1" ;; esac; }
show_cmd() { local a out=""; for a in "$@"; do out="$out $(q "$a")"; done; printf '  $%s\n' "$out"; }
step() { CUR=$1; printf '\n[%s/%s] %s\n' "$1" "$TOTAL" "$2"; }
# scrub <file>: print git's messages with every URL (scheme://... up to whitespace or a quote)
# and every scp-style user@host:path replaced by <url>: a token can sit in a URL's userinfo,
# query or fragment, and git names the URL when a fetch fails.
scrub() {
  sed -E -e "s#[A-Za-z][A-Za-z0-9+.-]*://[^[:space:]'\"]*#<url>#g" \
         -e "s#[^[:space:]'\"@/]+@[^[:space:]'\":/]+:[^[:space:]'\"]*#<url>#g" "$1"
}
# git_remote <what> <git args...>: a git command that talks to a remote; on failure a fixed
# line naming <what> and git's own text, scrubbed. Its stderr never reaches the terminal raw.
git_remote() {
  local what=$1; shift
  git "$@" 2>"$TMP/err" && return 0
  say "$what failed; git said (every URL replaced by <url>):" >&2
  scrub "$TMP/err" | sed 's/^/    /' >&2
  return 1
}
# conf_get <file> <KEY>: the last value of KEY, parsed as hooks/lib/guard.sh guard_conf_all does.
conf_get() {
  sed -nE "s/^[[:space:]]*$2[[:space:]]*=[[:space:]]*//p" "$1" 2>/dev/null \
    | sed -E "s/^'(.*)'[[:space:]]*(#.*)?\$/\1/; s/^\"(.*)\"[[:space:]]*(#.*)?\$/\1/; s/[[:space:]]+\$//" | tail -1
}
vkey() { local a b c; IFS=. read -r a b c <<< "$1"; printf '%06d%06d%06d' "$a" "$b" "$c"; }
vlt() { [[ $(vkey "$1") < $(vkey "$2") ]]; }

# What is done, so a stop prints the recovery from the real state.
BR_MODE=new; BRANCHED=no; EDITED_S=no; EDITED_G=no; PLUGGED=no; SETTLED=no; SYNCED=no; NEED_S=yes; LOCAL_OK=no; LOCAL_EXPECTED=no
state_done() {
  local d=""
  if [ "$BRANCHED" = yes ] && [ "$BR_MODE" = local ]; then d="$d; the existing branch $BR (no commits of its own) checked out"
  elif [ "$BRANCHED" = yes ]; then d="$d; branch $BR created from $START_NAME"; fi
  [ "$EDITED_S" = yes ] && d="$d; $S: source.ref set to $TARGET"
  [ "$EDITED_G" = yes ] && d="$d; $G: DEV_BRAIN_VERSION=$VER"
  [ "$PLUGGED" = yes ] && d="$d; plugin updated locally ($PLUG)"
  if [ "$SETTLED" = yes ] && [ "$MODE" = prepare ]; then d="$d; $S equal to the edited file"
  elif [ "$SETTLED" = yes ]; then d="$d; $S equal to the committed file"; fi
  [ "$SYNCED" = yes ] && d="$d; sync-brain run"
  if [ -n "$d" ]; then printf '%s' "${d#; }"
  elif [ "$MODE" = prepare ]; then printf 'nothing (no branch created, no file changed)'
  else printf 'nothing (no claude command run)'; fi
}
# The consumer checks of --prepare step 4: "<label>|<path that must exist, or ->|<env or ->".
checks_list() {
  printf '%s\n' \
    "bash .github/scripts/lint-shell.sh|.github/scripts/lint-shell.sh|-" \
    "bash .github/scripts/test-detect-changes.sh|.github/scripts/test-detect-changes.sh|-" \
    "bash .github/scripts/tests/test-plan-lint-ci.sh|.github/scripts/tests/test-plan-lint-ci.sh|DEV_BRAIN_ROOT" \
    "bash .claude/scripts/tests/test-brain-guard.sh|.claude/scripts/tests/test-brain-guard.sh|-" \
    "bash $CHECKCONF $CONS|-|-"
  [ "$FULL" = no ] || printf '%s\n' "bash .github/scripts/plan-lint-ci.sh guards|.github/scripts/plan-lint-ci.sh|DEV_BRAIN_ROOT"
}
print_checks() {
  local line label rest envv
  printf '  $ bash %s --root %s --check\n' "$(q "$SYNC")" "$(q "$CONS")"
  printf '    (again, after the sync: drift left is a failed check)\n'
  while IFS= read -r line; do
    label=${line%%|*}; rest=${line#*|}; envv=${rest#*|}
    if [ "$envv" = DEV_BRAIN_ROOT ]; then printf '  $ DEV_BRAIN_ROOT=%s %s\n' "$(q "$PLUGIN")" "$label"; else printf '  $ %s\n' "$label"; fi
  done < <(checks_list)
  printf '    (each that exists in the consumer, byte-identical to this checkout'"'"'s template and without a\n'
  printf '    sync-brain keep block; plan-lint-ci.sh guards only with --full)\n'
  printf '  $ python3 %s --root %s\n' "$(q "$PLUGIN/scripts/plan_lint.py")" "$(q "$CONS")"
  printf '    (only when the consumer has plan_sync/board.config.json: the plan lint of v%s, as CI runs it)\n' "$VER"
}
# plugin_cmds <ref>: the local plugin commands, as run by step 1 (default) or 3 (--prepare).
plugin_cmds() {
  show_cmd claude plugin marketplace update "$MKT"
  printf '    if that fails (the marketplace is not known on this machine):\n'
  show_cmd claude plugin marketplace add "$MREPO#$1" --scope project
  show_cmd claude plugin update "$PLUG" --scope project
  printf '    if the update fails (the plugin is not installed for this project):\n'
  show_cmd claude plugin install "$PLUG" --scope project
  printf '    and if that fails: the marketplace add above, then the install again\n'
}
recovery() {
  if [ "$MODE" = sync ]; then
    [ "$PLUGGED" = yes ] || plugin_cmds "$OLD_REF"
    if [ "$SETTLED" = no ]; then
      printf '    then: git diff -- %s must be empty, or only key order and a dropped "autoUpdate": false (then git restore %s); read any other change first\n' "$S" "$S"
    fi
    printf '    then the install record must show version %s at %s for this project:\n' "${OLD_VER:-<DEV_BRAIN_VERSION>}" "$OLD_REF"
    show_cmd bash "$PLUGIN/scripts/update-plugin.sh" --check
    sync_closing
    return
  fi
  if [ "$BRANCHED" = no ] && [ "$BR_MODE" = local ]; then show_cmd git checkout "$BR"
  elif [ "$BRANCHED" = no ]; then show_cmd git checkout --no-track -b "$BR" "$START_NAME"; fi
  if [ "$EDITED_S" = no ] && [ "$NEED_S" = yes ]; then
    printf '    in %s set extraKnownMarketplaces.%s.source.ref to %s (that one string, nothing else)\n' "$S" "$MKT" "$TARGET"
  fi
  [ "$EDITED_G" = yes ] || printf '    in %s set DEV_BRAIN_VERSION=%s (keep the line'"'"'s quoting)\n' "$G" "$VER"
  [ "$PLUGGED" = yes ] || plugin_cmds "$TARGET"
  if [ "$SETTLED" = no ]; then
    printf '    then make %s the committed file with only source.ref set to %s: git diff -- %s shows that one line\n' "$S" "$TARGET" "$S"
    printf '    (claude may reorder its keys or drop "autoUpdate": false; undo only that, and read any other change first)\n'
  fi
  if [ "$SYNCED" = no ]; then
    show_cmd bash "$SYNC" --root "$CONS" --check
    show_cmd bash "$SYNC" --root "$CONS"
  fi
  print_checks
  prepare_closing
}
sync_closing() {
  printf '  Then restart the Claude Code session; SessionStart must read "dev-brain plugin %s loaded".\n' "${OLD_VER:-<version>}"
}
# mismatch_note: what a session started before the bump PR merges shows, once the plugin on
# this machine is the new version.
# Printed only when the old checkout's DEV_BRAIN_VERSION is set and differs from the new one:
# hooks/on-session-start.sh warns only then.
mismatch_note() {
  [ -n "$OLD_VER" ] && [ "$OLD_VER" != "$VER" ] || return 0
  printf 'A session restarted before the merge in a checkout whose .claude/guard.conf still pins v%s (for example the main checkout on %s) loads v%s and shows the SessionStart warning "dev-brain version mismatch": expected until the PR merges and that checkout has it.' \
    "${OLD_VER:-<the old version>}" "$INTEG" "$VER"
}
prepare_closing() {
  printf '\n  Left for you:\n'
  printf '  - the hand edits the upgrade notes name (keep blocks, settings.json hook entries, locked paths);\n'
  printf '  - review the whole diff (git diff); for the PR body, the plugin change:\n'
  printf '      git -C %s diff %s..%s -- .claude-plugin/ hooks/ agents/ commands/ skills/ scripts/ template/\n' "$(q "$PLUGIN")" "$OLD_REF" "$TARGET"
  printf '  - commit and open the PR into %s with /dev-brain:save, or by hand (git add, git commit, git push -u origin %s, gh pr create --base %s);\n' "$INTEG" "$BR" "$INTEG"
  printf '  - add your review label (%s): the PR touches locked files;\n' "$LABEL"
  if [ "$LOCAL_OK" = yes ]; then
    printf '  - restart the Claude Code session so the new plugin loads; SessionStart must read "dev-brain plugin %s loaded".\n' "$VER"
    printf '    (The local plugin is already v%s; after the PR merges, run update-plugin.sh without --prepare only if a session does not read that.)\n' "$VER"
    [ -z "$(mismatch_note)" ] || printf '    %s\n' "$(mismatch_note)"
  else
    printf '  - the local plugin is not confirmed at v%s: after the PR merges, run bash %s from the consumer,\n' "$VER" "$(q "$PLUGIN/scripts/update-plugin.sh")"
    printf '    then restart the session; SessionStart must read "dev-brain plugin %s loaded".\n' "$VER"
  fi
  printf '  Nothing was committed or pushed.\n'
}
fail() {
  say "FAILED at step $CUR: $1" >&2
  say "Done: $(state_done)."
  say "Not done: the rest. The commands, to run by hand once the cause is fixed:"
  recovery
  exit 1
}
# A refusal of the pin or of a checkout's state before anything ran: the recovery is the
# fix the message names, so no command with a refused value is printed.
refuse() {
  say "FAILED at step $CUR: $1" >&2
  if [ "$MODE" = prepare ]; then say "Done: nothing (no branch created, no file changed)."
  else say "Done: nothing (no claude command run, no file changed)."; fi
  say "Not done: everything. Fix the cause above, then run this script again."
  exit 1
}
checkout_cmds() {
  printf '  Check out the release in this dev-brain checkout, then run again:\n'
  show_cmd git -C "$PLUGIN" fetch --tags origin
  show_cmd git -C "$PLUGIN" status --short
  show_cmd git -C "$PLUGIN" checkout "v$1"
}

# This checkout's origin. The URL is never printed (a token can sit in its userinfo, a
# query, a fragment or an scp user): only ORIGIN_SHOWN, its <owner/name> or "unreadable".
ORIGIN_URL=$(git -C "$PLUGIN" config --get remote.origin.url 2>/dev/null) || ORIGIN_URL=""
ORIGIN=$(origin_slug "$ORIGIN_URL")
ORIGIN_SHOWN=$(pi_origin_shown "$ORIGIN_URL")

# read_pin <settings file> <guard file> <label> <version required: yes|no>: validate and set
# MKT, PLUG, MREPO, OLD_REF, OLD_VER, LABEL; refuses on anything off.
read_pin() {
  local auto desc
  pi_read_pin "$(cat "$1")" "$3" || refuse "$PIN_ERR"
  pi_warn_plugins
  # shellcheck disable=SC2016  # jq variable
  auto=$(jq -c --arg k "$PIN_MKT" '.extraKnownMarketplaces[$k].autoUpdate' "$1" 2>/dev/null) || auto=""
  if [ "$auto" != false ]; then
    case $auto in true) auto="true" ;; null|'') auto="missing" ;; \"*) auto="a string" ;; *) auto="not a boolean" ;; esac
    refuse "marketplace $PIN_MKT: autoUpdate must be false (it is $auto); consumer CI refuses any other value"
  fi
  OLD_VER=$(conf_get "$2" DEV_BRAIN_VERSION)
  if [ -n "$OLD_VER" ] || [ "$4" = yes ]; then
    if ! [[ $OLD_VER =~ $VER_RE ]]; then
      if [ -n "$OLD_VER" ]; then desc="not x.y.z, ${#OLD_VER} characters; the value is not printed"; else desc="unset"; fi
      refuse "DEV_BRAIN_VERSION in $G must be x.y.z (it is $desc); consumer CI requires it"
    fi
  fi
  if [ -z "$ORIGIN" ] && [ -z "$ORIGIN_URL" ] && [ "$MODE" != prepare ]; then
    say "this script's checkout has no origin remote (an installed plugin root?): the marketplace repo is not compared"
  elif [ -z "$ORIGIN" ] || [ "$ORIGIN" != "$(tr '[:upper:]' '[:lower:]' <<< "$PIN_REPO")" ]; then
    say "WARNING: the consumer's marketplace repo $PIN_REPO is not this checkout's origin ($ORIGIN_SHOWN)."
    [ "$OTHER_MKT" = yes ] || refuse "marketplace repo $PIN_REPO is not this checkout's origin ${ORIGIN:-(unreadable)}; run from a clone of $PIN_REPO, or pass --allow-other-marketplace to go on"
    say "going on with $PIN_REPO (--allow-other-marketplace)"
  fi
  MKT=$PIN_MKT; PLUG=$PIN_PLUG; MREPO=$PIN_REPO; OLD_REF=$PIN_REF
  LABEL=$(conf_get "$2" GUARD_REVIEW_LABEL); LABEL=${LABEL:-security-reviewed}
  say "the consumer pins $MREPO at $OLD_REF (plugin $PLUG), DEV_BRAIN_VERSION=${OLD_VER:-<unset>}"
}
# settings_entry <file> <target pin>: what <file> says about extraKnownMarketplaces.$MKT, decided
# inside jq (a ref is compared and shape-checked there, so a trailing newline is not stripped
# into a match). Sets SE to absent (no such path) | none (no entry; an empty or whitespace-only
# file is none) | at (the entry is a github source of the pinned repo $MREPO at <target pin>) | off
# (another ref; SE_REF is it when it is a 40-hex SHA, else empty) | off-source (another source type
# or repository, whatever its ref) | off-shape (the entry or its source is not an object) | unreadable (not a regular readable file, invalid JSON, more than one
# JSON value or a top level that is not an object).
settings_entry() {
  local f=$1 out
  SE=""; SE_REF=""
  if [ ! -e "$f" ] && [ ! -L "$f" ]; then SE=absent; return 0; fi
  if [ ! -f "$f" ] || [ ! -r "$f" ]; then SE=unreadable; return 0; fi
  # shellcheck disable=SC2016  # jq variables and program
  out=$(jq -rs --arg k "$MKT" --arg pin "$2" --arg repo "$MREPO" '
    if length == 0 then "none"
    elif length > 1 then "unreadable"
    else .[0] as $d
      | if ($d | type) == "null" then "none"
        elif ($d | type) != "object" then "unreadable"
        elif ($d.extraKnownMarketplaces | type) == "object" and ($d.extraKnownMarketplaces | has($k)) then
          $d.extraKnownMarketplaces[$k] as $e
          | if ($e | type) != "object" or ($e.source | type) != "object" then "off-shape"
            elif $e.source.source != "github" or ($e.source.repo | type) != "string"
                 or ($e.source.repo | ascii_downcase) != ($repo | ascii_downcase) then "off-source"
            else ($e.source.ref) as $r
              | if ($r | type) == "string" and ($r | test("\\A[0-9a-f]{40}\\z")) then
                  (if $r == $pin then "at" else "off " + $r end)
                else "off" end
            end
        else "none" end
    end' "$f" 2>/dev/null) || { SE=unreadable; return 0; }
  case $out in
    none|at|unreadable|off-shape|off-source) SE=$out ;;
    off) SE=off ;;
    "off "*) SE=off; SE_REF=${out#off }; [[ $SE_REF =~ $PI_HEX_RE ]] || SE_REF="" ;;
    *) SE=unreadable ;;
  esac
}
# user_gate <target pin>: the user-level settings and the consumer's untracked
# .claude/settings.local.json, read-only, before any claude command, branch or edit. An entry for
# this marketplace off <target pin> (or not a 40-hex SHA, or a file that cannot be read: then
# whether it has one is unknown) refuses with the fix in order; an entry at <target pin> is a
# WARNING. Only that ref is ever printed from a file. (Whether Claude Code reads
# extraKnownMarketplaces from settings.local.json is not verified: the message says "may".)
user_gate() {
  local u="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json" l="$CONS/.claude/settings.local.json" f what can bad=""
  for f in "$u" "$l"; do
    if [ "$f" = "$u" ]; then what="the user-level settings $f"; can="it can make claude install"
    else what="the project's local settings $f (untracked)"; can="Claude Code may read it there and install"; fi
    settings_entry "$f" "$1"
    case $SE in
      absent) [ "$f" != "$u" ] || say "user-level settings: no $f" ;;
      none) say "$what: no extraKnownMarketplaces.$MKT entry (good)" ;;
      at) say "WARNING: $what has an extraKnownMarketplaces.$MKT entry (at the target pin today). Remove it by hand: the project's $S is the only pin, and a copy there goes stale at the next bump. (This script never edits that file.)" ;;
      off) say "$what has an extraKnownMarketplaces.$MKT entry at ${SE_REF:-a ref that is not a commit SHA}, not the target pin $1: $can that ref instead of the pin, and the installed plugin is then never verified."
        bad="$bad${bad:+ and from }$f" ;;
      off-source) say "$what has an extraKnownMarketplaces.$MKT entry whose source is not github $MREPO (another source type or repository; not printed), so not the target pin $1: $can from that source instead of the pin, and the installed plugin is then never verified."
        bad="$bad${bad:+ and from }$f" ;;
      off-shape) say "$what has an extraKnownMarketplaces.$MKT entry that is not an object with a source object, so not the target pin $1: what claude makes of it is unknown, and the installed plugin is then never verified."
        bad="$bad${bad:+ and from }$f" ;;
      *) say "$what could not be read as JSON (or is not a regular readable file), so whether it has an extraKnownMarketplaces.$MKT entry (which $can another ref than the pin) is unknown."
        bad="$bad${bad:+ and from }$f" ;;
    esac
  done
  [ -n "$bad" ] || return 0
  say "The fix, in this order (this script never edits that file):"
  printf '  1. remove the extraKnownMarketplaces.%s entry from %s by hand (if a file is not JSON, repair it first)\n' "$MKT" "$bad"
  if [ "$MODE" = prepare ]; then
    printf '  2. $ bash %s --prepare   (run this again: it updates the marketplace and the plugin to v%s itself)\n' "$(q "$PLUGIN/scripts/update-plugin.sh")" "$VER"
    printf '  3. after the bump: restart the Claude Code session; SessionStart must read "dev-brain plugin %s loaded"\n' "$VER"
  else
    printf '  2. $ claude plugin marketplace update %s\n' "$MKT"
    printf '  3. $ claude plugin update %s --scope project\n' "$PLUG"
    printf '  4. $ bash %s --check\n' "$(q "$PLUGIN/scripts/update-plugin.sh")"
    printf '  5. restart the Claude Code session; SessionStart must read "dev-brain plugin %s loaded"\n' "${OLD_VER:-<version>}"
  fi
  refuse "$bad: an extraKnownMarketplaces.$MKT entry off the target pin $1, or a file that cannot be read (above); fix it by hand as listed"
}
# record_check <version> <sha>: every install record entry of this project, and the
# user-level ones; sets REC_OK yes only when pi_verify_record says ok and no user-level entry
# is off the pin.
REC_OK=no
record_check() {
  local rec="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json"
  REC_OK=no
  pi_verify_record "$PLUG" "$CONS" "$1" "$2"
  case $PI_REC in
    unreadable) say "the install record $rec is missing or cannot be read: the installed version and commit are unknown" ;;
    none) say "the install record $rec has no entry for $CONS under $PLUG" ;;
  esac
  if [ -n "$PI_REC_LINES" ]; then
    say "the install record of $PLUG ($rec):"
    printf '%s\n' "$PI_REC_LINES"
  fi
  [ "$PI_REC_USER" != off ] || say "WARNING: a user-level install of $PLUG (scope=user above) is not at $1 / ${2:0:12}: it may shadow this project's install (which one Claude Code loads is not verified); check it by hand (claude plugin list)"
  case $PI_REC in
    ok) if [ "$PI_REC_USER" = off ]; then say "this project's entries are at $1 / $2, but the user-level one is not: not verified"
        else REC_OK=yes; say "the install record shows $PLUG $1 installed at the target $2"; fi ;;
    mismatch) say "not every entry for this project is at $1 / $2 (listed above); wanted $1 at $2" ;;
    noproject) say "no project-scope entry for this project (listed above): there is no project install to verify" ;;
  esac
}
# edit_settings <in> <out>: the one ref string replaced in place.
edit_settings() {
  local n
  n=$(awk -v s="\"$OLD_REF\"" '{ n += gsub(s, "&") } END { print n + 0 }' "$1")
  [ "$n" -eq 1 ] || { EDIT_ERR="the string \"$OLD_REF\" occurs $n times in $S, not once: edit it by hand"; return 1; }
  sed "s/\"$OLD_REF\"/\"$TARGET\"/" "$1" > "$2" || { EDIT_ERR="sed failed on $S"; return 1; }
  # shellcheck disable=SC2016  # jq variables
  if [ "$(jq -S --arg m "$MKT" --arg r "$TARGET" '.extraKnownMarketplaces[$m].source.ref = $r' "$1" 2>/dev/null)" != "$(jq -S . "$2" 2>/dev/null)" ]; then
    EDIT_ERR="the edited $S is not the original with only source.ref changed (the string sits elsewhere?): edit it by hand"; return 1
  fi
}
# edit_conf <in> <out>: every DEV_BRAIN_VERSION line rewritten in place with its quoting,
# or one line added after the last GUARD_ line (at the end when there is none).
edit_conf() {
  local last
  if grep -qE '^[[:space:]]*DEV_BRAIN_VERSION[[:space:]]*=' "$1"; then
    awk -v v="$VER" -v sq="'" '
      /^[[:space:]]*DEV_BRAIN_VERSION[[:space:]]*=/ {
        i = index($0, "="); pre = substr($0, 1, i); rest = substr($0, i + 1)
        match(rest, /^[[:space:]]*/); ws = substr(rest, 1, RLENGTH); rest = substr(rest, RLENGTH + 1)
        c = substr(rest, 1, 1)
        if (c == "\"" || c == sq) {
          j = index(substr(rest, 2), c)
          if (j > 0) { print pre ws c v c substr(rest, j + 2); next }
        }
        match(rest, /^[^[:space:]#]*/); print pre ws v substr(rest, RLENGTH + 1); next
      }
      { print }' "$1" > "$2" || { EDIT_ERR="awk failed on $G"; return 1; }
  else
    last=$(awk '/^[[:space:]]*GUARD_[A-Za-z0-9_]*[[:space:]]*=/ { n = NR } END { print n + 0 }' "$1")
    awk -v n="$last" -v v="$VER" '{ print } NR == n { print "DEV_BRAIN_VERSION=" v } END { if (n == 0) print "DEV_BRAIN_VERSION=" v }' "$1" > "$2" \
      || { EDIT_ERR="awk failed on $G"; return 1; }
  fi
  if [ "$(conf_get "$2" DEV_BRAIN_VERSION)" != "$VER" ]; then
    EDIT_ERR="after the edit $G reads DEV_BRAIN_VERSION as '$(conf_get "$2" DEV_BRAIN_VERSION)', not $VER (a trailing comment on an unquoted line?): edit it by hand"; return 1
  fi
  if [ "$(sed -E '/^[[:space:]]*DEV_BRAIN_VERSION[[:space:]]*=/d' "$1")" != "$(sed -E '/^[[:space:]]*DEV_BRAIN_VERSION[[:space:]]*=/d' "$2")" ]; then
    EDIT_ERR="the edit of $G changed more than the DEV_BRAIN_VERSION line"; return 1
  fi
}
# put <file> <new content file>: replace <file> through a temporary file beside it (mode kept).
put() {
  WIP=$(mktemp "$1.XXXXXX") || return 1
  cp -p "$1" "$WIP" && cat "$2" > "$WIP" && mv -f "$WIP" "$1" || return 1
  WIP=""
}
EDIT_ERR=""
# update_local <ref>: marketplace update (or add at <ref>), plugin update (or the install path).
update_local() {
  show_cmd claude plugin marketplace update "$MKT"
  if ! claude plugin marketplace update "$MKT"; then
    say "claude plugin marketplace update failed (the marketplace may not be known on this machine); adding it at $1"
    show_cmd claude plugin marketplace add "$MREPO#$1" --scope project
    claude plugin marketplace add "$MREPO#$1" --scope project || fail "claude plugin marketplace add failed"
  fi
  show_cmd claude plugin update "$PLUG" --scope project
  if ! claude plugin update "$PLUG" --scope project; then
    say "claude plugin update failed (for example: the plugin is not installed for this project yet); installing it as new-app.sh does"
    pi_install "$PLUG" "$MREPO" "$1"
    case $? in
      0) ;;
      1) fail "claude plugin marketplace add failed" ;;
      *) fail "claude plugin install failed after the marketplace add" ;;
    esac
  fi
  PLUGGED=yes
}
# compare: sets DIR (same | newer | older), REL (release tags in between), OLD_BASE, NEED_S.
compare() {
  local t
  KNOWN=no; git -C "$PLUGIN" cat-file -e "$OLD_REF^{commit}" 2>/dev/null && KNOWN=yes
  OLD_TAGVER=""
  if [ "$KNOWN" = yes ]; then
    while IFS= read -r t; do
      [[ ${t#v} =~ $VER_RE ]] && OLD_TAGVER=${t#v}
    done < <(git -C "$PLUGIN" tag --points-at "$OLD_REF" -l 'v*' 2>/dev/null)
  fi
  OLD_BASE=${OLD_TAGVER:-$OLD_VER}
  [[ $OLD_BASE =~ $VER_RE ]] || OLD_BASE=""
  if [ "$KNOWN" = no ]; then say "the pinned commit $OLD_REF is not in this checkout: compared by version"
  elif [ -z "$OLD_TAGVER" ]; then say "WARNING: the pinned commit $OLD_REF is not a release tag here: compared by DEV_BRAIN_VERSION"
  fi
  say "current: ${OLD_BASE:+v$OLD_BASE = }$OLD_REF, DEV_BRAIN_VERSION=${OLD_VER:-<unset>}"
  say "target:  v$VER = $TARGET"
  NEED_S=yes; [ "$OLD_REF" = "$TARGET" ] && NEED_S=no
  DIR=newer
  if [ "$OLD_REF" = "$TARGET" ]; then
    if [ "$OLD_VER" = "$VER" ]; then DIR=same; fi
  elif [ "$KNOWN" = yes ] && git -C "$PLUGIN" merge-base --is-ancestor "$OLD_REF" "$TARGET" 2>/dev/null; then DIR=newer
  elif [ "$KNOWN" = yes ] && git -C "$PLUGIN" merge-base --is-ancestor "$TARGET" "$OLD_REF" 2>/dev/null; then DIR=older
  elif [ -n "$OLD_BASE" ] && vlt "$VER" "$OLD_BASE"; then DIR=older
  elif [ -n "$OLD_BASE" ] && [ "$OLD_BASE" = "$VER" ]; then
    say "WARNING: the pin is not this release's commit but claims version $VER: the bump repairs it"
  fi
  REL=""
  case $DIR in
    same) say "the pin and DEV_BRAIN_VERSION are already v$VER" ;;
    older) say "v$VER is OLDER than the current pin" ;;
    newer)
      REL=$(releases_between)
      REL=$(tr '\n' ' ' <<< "${REL:-v$VER}"); REL=${REL% }
      say "newer release(s) to take: $REL" ;;
  esac
}
# releases_between: the x.y.z release tags after the pin up to the target, oldest first.
releases_between() {
  local t v c
  git -C "$PLUGIN" tag -l 'v*' | while IFS= read -r t; do
    v=${t#v}; [[ $v =~ $VER_RE ]] || continue
    c=$(git -C "$PLUGIN" rev-parse -q --verify "refs/tags/$t^{commit}" 2>/dev/null) || continue
    git -C "$PLUGIN" merge-base --is-ancestor "$c" "$TARGET" 2>/dev/null || continue
    if [ "$KNOWN" = yes ]; then
      git -C "$PLUGIN" merge-base --is-ancestor "$c" "$OLD_REF" 2>/dev/null && continue
    elif [ -n "$OLD_BASE" ]; then
      vlt "$OLD_BASE" "$v" || continue
    fi
    printf '%s %s\n' "$(vkey "$v")" "$t"
  done | sort | cut -d' ' -f2
}
# read_head_pin: HEAD's committed settings and guard.conf (default mode and --check).
read_head_pin() {
  git show "HEAD:$S" > "$TMP/settings.head" 2>/dev/null || prereq "HEAD has no committed $S"
  git show "HEAD:$G" > "$TMP/guard.head" 2>/dev/null || prereq "HEAD has no committed $G"
  read_pin "$TMP/settings.head" "$TMP/guard.head" "the committed $S" yes
}

# ======================================================================== --check
if [ "$MODE" = check ]; then
  step 0 "Read the committed pin and the user-level settings (read-only: no claude, no fetch, no write)"
  read_head_pin
  user_gate "$OLD_REF"
  OFF=0
  step 1 "The installed plugin against the pin"
  record_check "$OLD_VER" "$OLD_REF"
  [ "$REC_OK" = yes ] || { OFF=$((OFF + 1)); say "OUT OF STEP: the local plugin is not $OLD_VER at the pin; run update-plugin.sh without --check"; }
  step 2 "A newer release in this checkout?"
  PVER=$(jq -r '.version // empty' "$PLUGIN/.claude-plugin/plugin.json" 2>/dev/null) || PVER=""
  HEADC=$(git -C "$PLUGIN" rev-parse -q --verify HEAD 2>/dev/null) || HEADC=""
  TAGC=""
  [[ $PVER =~ $VER_RE ]] && TAGC=$(git -C "$PLUGIN" rev-parse -q --verify "refs/tags/v$PVER^{commit}" 2>/dev/null)
  if [ -z "$HEADC" ] || [ -z "$TAGC" ] || [ "$HEADC" != "$TAGC" ] || [ -n "$(git -C "$PLUGIN" status --porcelain 2>/dev/null)" ]; then
    say "this checkout is not clean and exactly on a release tag: no newer-release check (check out v<version> in a dev-brain clone for it)"
  else
    VER=$PVER; TARGET=$HEADC
    git -C "$PLUGIN" merge-base --is-ancestor "$TARGET" refs/remotes/origin/main 2>/dev/null \
      || say "note: v$VER is not on origin/main as last fetched (git -C $(q "$PLUGIN") fetch --tags origin)"
    compare
    case $DIR in
      newer) OFF=$((OFF + 1)); say "OUT OF STEP: a newer release is checked out; prepare the bump: bash $(q "$PLUGIN/scripts/update-plugin.sh") --prepare" ;;
      older) say "this checkout is older than the pin: nothing to bump" ;;
    esac
  fi
  if [ "$OFF" -eq 0 ]; then say "in step: up to date"; exit 0; fi
  say "$OFF item(s) out of step (above)"
  exit 1
fi

# ======================================================================== default mode
if [ "$MODE" = sync ]; then
  step 0 "Read and validate the committed pin; the user-level settings"
  read_head_pin
  user_gate "$OLD_REF"
  if ! git diff --quiet HEAD -- "$S" 2>/dev/null; then
    git --no-pager diff HEAD -- "$S"
    refuse "$S has local changes (above): commit or restore them first; this run restores the file from HEAD after claude rewrites it"
  fi
  if [ "$DRY" = yes ]; then
    printf '\n--dry-run: the commands the run would make (nothing below was run):\n'
    recovery
    exit 0
  fi
  step 1 "Update the plugin locally (project scope) to the pin"
  BEFORE=$(git status --porcelain --untracked-files=all; git diff HEAD --binary 2>/dev/null | cksum)
  update_local "$OLD_REF"
  step 2 "Settle $S against HEAD"
  case $(pi_settings_class "$TMP/settings.head" "$S") in
    same) say "$S is unchanged" ;;
    reorder) git restore -- "$S" || fail "git restore $S failed"
      say "claude reordered the keys of $S (same content); restored the committed file" ;;
    autoupdate) git restore -- "$S" || fail "git restore $S failed"
      say "claude rewrote $S (key order and a dropped \"autoUpdate\": false, as observed with Claude Code 2.1.331); restored the committed file" ;;
    *) git --no-pager diff HEAD -- "$S"
      fail "$S differs from the committed file beyond key order and autoUpdate (diff above); nothing was restored. Read it, then 'git restore $S' if the change is not wanted" ;;
  esac
  SETTLED=yes
  AFTER=$(git status --porcelain --untracked-files=all; git diff HEAD --binary 2>/dev/null | cksum)
  if [ "$AFTER" != "$BEFORE" ]; then
    printf '%s\n' "$BEFORE" | sed '$d' | sort > "$TMP/st.before"
    printf '%s\n' "$AFTER" | sed '$d' | sort > "$TMP/st.after"
    NEW=$(comm -13 "$TMP/st.before" "$TMP/st.after")
    if [ -n "$NEW" ]; then printf '%s\n' "$NEW"
    else say "(a file that already had local changes changed again; git status lists the same paths)"; git status --short; fi
    fail "the claude commands changed other files in the consumer (listed above); nothing was reverted. Check them"
  fi
  step 3 "Verify: the install record"
  record_check "$OLD_VER" "$OLD_REF"
  [ "$REC_OK" = yes ] || fail "the installed plugin is not verified at $OLD_VER / $OLD_REF (above): never assume it is"
  sync_closing
  exit 0
fi

# ======================================================================== --prepare
step 0 "Prerequisites: this dev-brain checkout, the consumer, its pin"
PVER=$(jq -r '.version // empty' "$PLUGIN/.claude-plugin/plugin.json" 2>/dev/null) || PVER=""
[[ $PVER =~ $VER_RE ]] || prereq "$PLUGIN/.claude-plugin/plugin.json has no x.y.z version: is this a dev-brain checkout?"
say "this dev-brain checkout: $PLUGIN, version $PVER, origin $ORIGIN_SHOWN"
if [ -n "$WANT" ] && [ "$WANT" != "$PVER" ]; then
  say "you asked for $WANT, but this checkout is version $PVER." >&2
  checkout_cmds "$WANT"
  refuse "this checkout is $PVER, not the requested $WANT"
fi
VER=$PVER; BR="chore/root/dev-brain-v$VER"
if [ -n "$(git -C "$PLUGIN" status --porcelain 2>/dev/null)" ]; then
  git -C "$PLUGIN" status --short
  checkout_cmds "$VER"
  refuse "this dev-brain checkout is not clean (listed above): a release is only what its tag names"
fi
if ! git_remote "git fetch --tags origin in $PLUGIN" -C "$PLUGIN" fetch -q --tags origin; then
  refuse "git fetch --tags origin failed in $PLUGIN (message above): the release cannot be checked against origin/main"
fi
TARGET=$(git -C "$PLUGIN" rev-parse HEAD)
TAGC=$(git -C "$PLUGIN" rev-parse -q --verify "refs/tags/v$VER^{commit}" 2>/dev/null) || TAGC=""
if [ "$TAGC" != "$TARGET" ]; then
  say "HEAD $TARGET is not the release v$VER (${TAGC:-no such tag here})." >&2
  checkout_cmds "$VER"
  refuse "this checkout is not exactly on the tag v$VER"
fi
if ! git -C "$PLUGIN" merge-base --is-ancestor "$TARGET" refs/remotes/origin/main 2>/dev/null; then
  checkout_cmds "$VER"
  refuse "v$VER ($TARGET) is not on origin/main: the consumer's CI refuses a pin that is not on dev-brain's main"
fi
say "target: v$VER = $TARGET (on origin/main)"

# The consumer: clean first (the integration branch is read from its working guard.conf), then
# that branch, fetched, and the pin committed there.
if [ -n "$(git status --porcelain)" ]; then
  git status --short
  refuse "the consumer's working tree is not clean (listed above): commit or stash it first"
fi
CUR_INTEG=$(conf_get "$G" GUARD_INTEGRATION_BRANCH)
[ -n "$CUR_INTEG" ] || CUR_INTEG=$(conf_get "$G" GUARD_DEFAULT_BRANCH)
if [ -z "$CUR_INTEG" ]; then
  CUR_INTEG=$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null) || CUR_INTEG=""
  CUR_INTEG=${CUR_INTEG#origin/}
fi
INTEG=${CUR_INTEG:-main}
git check-ref-format --branch "$INTEG" >/dev/null 2>&1 || prereq "the integration branch named in $G is not a valid branch name (the name is not printed)"
if git config --get remote.origin.url >/dev/null 2>&1; then
  if ! git_remote "git fetch origin $INTEG in the consumer" fetch -q origin "$INTEG"; then
    refuse "git fetch origin $INTEG failed in the consumer (message above)"
  fi
fi
if git rev-parse -q --verify "refs/remotes/origin/$INTEG^{commit}" >/dev/null 2>&1; then START_NAME="origin/$INTEG"
elif git rev-parse -q --verify "refs/heads/$INTEG^{commit}" >/dev/null 2>&1; then START_NAME=$INTEG
else prereq "the integration branch $INTEG exists neither on origin nor locally"
fi
START=$(git rev-parse "$START_NAME^{commit}")
say "consumer: $CONS, base $START_NAME ($START)"
git show "$START:$S" > "$TMP/settings.start" 2>/dev/null || prereq "$START_NAME has no committed $S"
git show "$START:$G" > "$TMP/guard.start" 2>/dev/null || prereq "$START_NAME has no committed $G"
read_pin "$TMP/settings.start" "$TMP/guard.start" "the committed $S" no
# Against the TARGET pin: an entry still at the old pin is exactly what makes step 3 fail.
user_gate "$TARGET"

step 1 "Compare the pin with the target"
compare
if [ "$DIR" = older ] && [ "$DOWN" = no ]; then
  refuse "v$VER is older than the consumer's pin; check out a newer release, or pass --allow-downgrade"
fi
if [ "$DIR" = same ]; then
  step 5 "Verify only (already on the target): sync-brain --check"
  say "to make the local plugin match the pin, run this script without --prepare"
  show_cmd bash "$SYNC" --root "$CONS" --check
  [ "$DRY" = no ] || { say "--dry-run: nothing run"; exit 0; }
  bash "$SYNC" --root "$CONS" --check; RC=$?
  case $RC in
    0) say "already up to date, and the synced files match the template"; exit 0 ;;
    1) say "already up to date, but the synced files drifted from the template (listed above): run bash $(q "$SYNC") --root $(q "$CONS") on a branch"; exit 1 ;;
    *) say "sync-brain --check exit $RC (see its message above)"; exit 1 ;;
  esac
fi

# branch_state: BR_MODE new | local (reuse the local branch) | origin (make it from $START) | taken,
# with BR_WHY for taken. A branch with no commits of its own is one whose tip is $START. Origin's
# side is its LIVE tip (git ls-remote through git_remote), never a remote-tracking ref this run
# did not refresh; a consumer without an origin remote has none.
branch_state() {
  local l o t
  l=$(git rev-parse -q --verify "refs/heads/$BR^{commit}" 2>/dev/null) || l=""
  o=""
  if git config --get remote.origin.url >/dev/null 2>&1; then
    git_remote "git ls-remote origin $BR in the consumer" ls-remote --heads origin "refs/heads/$BR" > "$TMP/ls-remote" \
      || refuse "git ls-remote origin failed in the consumer (message above): whether $BR exists on origin is unknown"
    o=$(awk -v r="refs/heads/$BR" '$2 == r { print $1 }' "$TMP/ls-remote")
    [ -z "$o" ] || [[ $o =~ $PI_HEX_RE ]] || refuse "git ls-remote origin printed an unexpected line for $BR"
  fi
  BR_WHY=""; t=${l:-$o}
  if [ -z "$l" ] && [ -z "$o" ]; then BR_MODE=new
  elif [ -n "$l" ] && [ -n "$o" ] && [ "$l" != "$o" ]; then
    BR_MODE=taken; BR_WHY="the branch $BR already exists locally and on origin at different commits: reconcile or delete it, or finish the bump there"
  elif [ "$t" = "$START" ]; then
    if [ -n "$l" ]; then BR_MODE=local; else BR_MODE=origin; fi
  elif git cat-file -e "$t^{commit}" 2>/dev/null && git merge-base --is-ancestor "$t" "$START" 2>/dev/null; then
    BR_MODE=taken; BR_WHY="the branch $BR already exists (locally or on origin) behind $START_NAME (an older commit of it, no commits of its own): delete it (git branch -D $BR, and git push origin --delete $BR if it is on origin), then run this again; this script deletes and moves nothing"
  else
    BR_MODE=taken; BR_WHY="the branch $BR already exists (locally or on origin) and has commits of its own (it is not at $START_NAME's commit, nor behind it): delete it, or finish the bump there"
  fi
}
branch_state
case $BR_MODE in
  local) BR_SAY="the branch $BR exists locally at $START_NAME's commit (no commits of its own)" ;;
  origin) BR_SAY="the branch $BR exists only on origin, at $START_NAME's commit (no commits of its own)" ;;
  *) BR_SAY="" ;;
esac
if [ "$DRY" = yes ]; then
  printf '\n--dry-run: what the run would do (nothing below was run or written):\n'
  [ "$BR_MODE" != taken ] || fail "$BR_WHY"
  case $BR_MODE in
    local) say "$BR_SAY: it would be checked out and reused" ;;
    origin) say "$BR_SAY: a local branch would be created from $START_NAME (no tracking)" ;;
  esac
  if [ "$NEED_S" = yes ]; then
    edit_settings "$TMP/settings.start" "$TMP/settings.new" || fail "$EDIT_ERR"
    diff -u --label "a/$S" --label "b/$S" "$TMP/settings.start" "$TMP/settings.new"
  fi
  edit_conf "$TMP/guard.start" "$TMP/guard.new" || fail "$EDIT_ERR"
  diff -u --label "a/$G" --label "b/$G" "$TMP/guard.start" "$TMP/guard.new"
  recovery
  exit 0
fi

step 2 "Branch $BR from $START_NAME; edit the pin and DEV_BRAIN_VERSION"
[ "$BR_MODE" != taken ] || refuse "$BR_WHY"
if [ "$BR_MODE" = local ]; then
  say "$BR_SAY: reused"
  show_cmd git checkout "$BR"
  git checkout -q "$BR" || fail "git checkout $BR failed"
  [ "$(git symbolic-ref -q HEAD)" = "refs/heads/$BR" ] || fail "after the checkout HEAD is not on the branch $BR (detached, or another branch: a hook?)"
  [ "$(git rev-parse HEAD)" = "$START" ] || fail "after the checkout $BR is not at $START (changed meanwhile?)"
else
  [ "$BR_MODE" = new ] || say "$BR_SAY: a local branch is created from $START_NAME"
  show_cmd git checkout --no-track -b "$BR" "$START_NAME"
  git checkout -q --no-track -b "$BR" "$START" || fail "git checkout -b $BR failed"
fi
BRANCHED=yes
{ cmp -s "$S" "$TMP/settings.start" && cmp -s "$G" "$TMP/guard.start"; } || fail "the checked-out $S or $G differs from $START_NAME's committed copy (a git filter?)"
if [ "$NEED_S" = yes ]; then
  edit_settings "$S" "$TMP/settings.new" || fail "$EDIT_ERR"
  put "$S" "$TMP/settings.new" || fail "could not write $S"
  EDITED_S=yes
  say "$S: source.ref $OLD_REF -> $TARGET (only that string)"
else
  say "$S already pins $TARGET"
fi
cp "$S" "$TMP/settings.step2"
edit_conf "$G" "$TMP/guard.new" || fail "$EDIT_ERR"
put "$G" "$TMP/guard.new" || fail "could not write $G"
EDITED_G=yes
say "$G: DEV_BRAIN_VERSION=$VER"
git --no-pager diff -- "$S" "$G"

step 3 "Update the plugin locally (project scope); settle $S; verify the install"
update_local "$TARGET"
# Settle settings.json against the step-2 file (the reviewed edit), never against HEAD.
case $(pi_settings_class "$TMP/settings.step2" "$S") in
  same) say "$S is unchanged since the edit" ;;
  reorder) put "$S" "$TMP/settings.step2" || fail "could not write $S back"
    say "claude reordered the keys of $S (same content); wrote back the edited file" ;;
  autoupdate) put "$S" "$TMP/settings.step2" || fail "could not write $S back"
    say "claude rewrote $S (key order and a dropped \"autoUpdate\": false, as observed with Claude Code 2.1.331); wrote back the edited file" ;;
  *) diff -u --label "edited/$S" --label "now/$S" "$TMP/settings.step2" "$S"
    fail "$S differs from the edited file beyond key order and autoUpdate (diff above); nothing was restored. Check it; the edited file is the one with only the ref changed" ;;
esac
SETTLED=yes
OTHER=$(git status --porcelain | awk '{ p = substr($0, 4) } p != ".claude/settings.json" && p != ".claude/guard.conf"')
if [ -n "$OTHER" ]; then
  printf '%s\n' "$OTHER"
  fail "the consumer has other changes after the plugin update (listed above); check them before going on"
fi
CHECKS_FAILED=0
record_check "$VER" "$TARGET"
LOCAL_OK=$REC_OK
# LOCAL_EXPECTED=yes only for the state the post-merge default run clears: no user-level
# entry off the target, and every entry for this project still at the old pin (the default
# run's `claude plugin update --scope project` moves those). A user-level install off the pin,
# a missing or unreadable record, no entry, or an entry at an unrelated commit is not cleared
# by that run, so it stays a plain FAIL.
LOCAL_EXPECTED=no
if [ "$LOCAL_OK" = no ] && [ "$PI_REC" = mismatch ] && [ "$PI_REC_USER" != off ] && [ "$OLD_REF" != "$TARGET" ]; then
  pi_verify_record "$PLUG" "$CONS" "$OLD_VER" "$OLD_REF"
  [ "$PI_REC" != ok ] || LOCAL_EXPECTED=yes
fi
if [ "$LOCAL_OK" = no ]; then
  CHECKS_FAILED=$((CHECKS_FAILED + 1))
  if [ "$LOCAL_EXPECTED" = yes ]; then
    say "FAIL  the local plugin is not verified at v$VER / $TARGET (above); the bump itself goes on. The install record still shows the old pin v$OLD_VER / $OLD_REF for this project: before the bump PR merges this is expected, and it clears when you run bash $(q "$PLUGIN/scripts/update-plugin.sh") (without --prepare) from the consumer after the merge"
  else
    say "FAIL  the local plugin is not verified at v$VER / $TARGET (above); the bump itself goes on. This is not the old pin waiting for the merge (a user-level install off the pin, a missing or unreadable install record, no entry, or an entry at another commit), so running update-plugin.sh after the merge is not known to clear it: fix it before relying on the plugin on this machine"
  fi
else
  say "the dev-brain plugin on this machine is now v$VER for this project, before the bump PR merges"
  [ -z "$(mismatch_note)" ] || say "$(mismatch_note)"
fi

step 4 "Sync the consumer files with this checkout's sync-brain.sh; run the consumer checks"
show_cmd bash "$SYNC" --root "$CONS" --check
bash "$SYNC" --root "$CONS" --check; RC=$?
case $RC in
  0) say "sync-brain --check: no drift" ;;
  1) say "sync-brain --check: drift before the sync (listed above; its last line counts the files), as expected for a new release: the sync below writes it. Information, not a failed check; the check after the sync counts" ;;
  3) fail "sync-brain --check exit 3: CLAUDE.md lacks the dev-brain core markers (its message above)" ;;
  4) fail "sync-brain --check exit 4: a file has no keep markers while the template has some (its message above; --force-defaults accepts the template defaults)" ;;
  *) fail "sync-brain --check exit $RC (its message above)" ;;
esac
show_cmd bash "$SYNC" --root "$CONS"
bash "$SYNC" --root "$CONS"; RC=$?
case $RC in
  0) ;;
  3) fail "sync-brain exit 3: CLAUDE.md lacks the dev-brain core markers (its message above)" ;;
  4) fail "sync-brain exit 4: a file has no keep markers while the template has some (its message above)" ;;
  *) fail "sync-brain exit $RC (its message above)" ;;
esac
SYNCED=yes
NCHECK=0
# The sync is done: any drift left now is a failed check (sync-brain is a no-op when run twice).
NCHECK=$((NCHECK + 1)); log="$TMP/check-$NCHECK.log"
bash "$SYNC" --root "$CONS" --check > "$log" 2>&1; RC=$?
if [ "$RC" -eq 0 ]; then printf 'PASS  bash %s --root %s --check\n' "$SYNC" "$CONS"
else
  CHECKS_FAILED=$((CHECKS_FAILED + 1))
  printf 'FAIL  bash %s --root %s --check (exit %s): drift left after the sync; its last lines:\n' "$SYNC" "$CONS" "$RC"
  tail -20 "$log" | sed 's/^/      | /'
fi
while IFS= read -r line; do
  label=${line%%|*}; rest=${line#*|}; path=${rest%%|*}; envv=${rest#*|}
  [ "$path" = - ] || [ -f "$path" ] || continue
  if [ "$path" != - ]; then
    if grep -q 'sync-brain:keep' "$path"; then
      say "not run here: $path carries the project's own lines (sync-brain keep blocks), which this tool does not run; CI runs it"; continue
    fi
    if ! cmp -s "$path" "$PLUGIN/template/$path"; then
      say "not run here: $path differs from this checkout's template copy, so it is not what the sync wrote; CI runs it"; continue
    fi
  fi
  NCHECK=$((NCHECK + 1)); log="$TMP/check-$NCHECK.log"
  case $label in
    "bash $CHECKCONF "*) bash "$CHECKCONF" "$CONS" > "$log" 2>&1; RC=$? ;;
    *) # shellcheck disable=SC2086  # the fixed relative paths above, no spaces: split on purpose
       set -- ${label#bash }
       if [ "$envv" = DEV_BRAIN_ROOT ]; then env DEV_BRAIN_ROOT="$PLUGIN" bash "$@" > "$log" 2>&1; RC=$?
       else env -u DEV_BRAIN_ROOT bash "$@" > "$log" 2>&1; RC=$?; fi ;;
  esac
  if [ "$RC" -eq 0 ]; then printf 'PASS  %s\n' "$label"
  else
    CHECKS_FAILED=$((CHECKS_FAILED + 1))
    printf 'FAIL  %s (exit %s); its last lines:\n' "$label" "$RC"
    tail -20 "$log" | sed 's/^/      | /'
  fi
done < <(checks_list)
[ "$FULL" = yes ] || say "plan-lint-ci.sh guards (the whole hook suite) not run: pass --full to run it"
# The new version's whole-repo plan lint, as consumer CI runs it on a PR that touches a plan
# directory. Its output is already sanitised for consumer-derived text (plan_lint.py shown());
# only the zero-count class lines are left out.
LINT_FAILED=no
LINT="$PLUGIN/scripts/plan_lint.py"
# Consumer CI's plan-lint-ci.sh fails (exit 1) without the board config whenever it runs in
# `plans` or `all` mode; a consumer workflow that runs it that way (the template's
# locked-core.yml, on a PR that touches a plan path) makes a missing file a failed check here.
# A line whose first non-space character is `#` is a YAML comment and runs nothing.
CI_PLANS=$(grep -lE '^[[:space:]]*([^#[:space:]].*)?plan-lint-ci\.sh"?[[:space:]]+(plans|all)([[:space:]]|$)' .github/workflows/*.yml .github/workflows/*.yaml 2>/dev/null | head -1)
if [ ! -f plan_sync/board.config.json ] && [ -n "$CI_PLANS" ]; then
  CHECKS_FAILED=$((CHECKS_FAILED + 1)); LINT_FAILED=yes
  printf 'FAIL  plan_sync/board.config.json is missing: %s runs plan-lint-ci.sh plans, which fails without it (every dev-brain consumer needs the file)\n' "$CI_PLANS"
elif [ ! -f plan_sync/board.config.json ]; then
  say "no plan_sync/board.config.json in the consumer (and no workflow here runs plan-lint-ci.sh plans): the plan lint of v$VER is skipped"
elif ! command -v python3 >/dev/null 2>&1; then
  CHECKS_FAILED=$((CHECKS_FAILED + 1)); LINT_FAILED=yes
  printf 'FAIL  python3 %s --root %s: python3 is not on PATH, the plan lint did not run\n' "$LINT" "$CONS"
elif [ ! -f "$LINT" ]; then
  CHECKS_FAILED=$((CHECKS_FAILED + 1)); LINT_FAILED=yes
  printf 'FAIL  python3 %s --root %s: this checkout has no scripts/plan_lint.py\n' "$LINT" "$CONS"
else
  NCHECK=$((NCHECK + 1)); log="$TMP/check-$NCHECK.log"
  env -u DEV_BRAIN_ROOT PYTHONDONTWRITEBYTECODE=1 python3 "$LINT" --root "$CONS" > "$log" 2>&1; RC=$?
  if [ "$RC" -eq 0 ]; then printf 'PASS  python3 %s --root %s\n' "$LINT" "$CONS"
  else
    CHECKS_FAILED=$((CHECKS_FAILED + 1)); LINT_FAILED=yes
    printf 'FAIL  python3 %s --root %s (exit %s); the plan lint of v%s, its non-zero lines:\n' "$LINT" "$CONS" "$RC" "$VER"
    grep -vE '^[[:space:]]+[A-Za-z_.]+[[:space:]]+0$' "$log" | sed 's/^/      | /'
  fi
fi
# The generator checks consumer CI runs after the plan lint (plan-lint-ci.sh, `generators.schema`
# and `generators.apiDir` of the board config): named, not run (they need the project's schema or
# its API interpreter).
if [ -f plan_sync/board.config.json ]; then
  # shellcheck disable=SC2016  # jq program
  GENS=$(jq -r 'def on: . != null and . != false and . != "" and . != 0 and . != [] and . != {};
    (.generators // null) | if type == "object" then [(if (.schema | on) then "schema" else empty end), (if (.apiDir | on) then "api" else empty end)] | join(" ") else "" end' \
    plan_sync/board.config.json 2>/dev/null) || GENS=""
  GEN_CMDS=""
  case " $GENS " in *" schema "*) GEN_CMDS="python3 $PLUGIN/scripts/docs/prisma_to_mermaid.py --root $CONS --check" ;; esac
  case " $GENS " in *" api "*) GEN_CMDS="${GEN_CMDS:+$GEN_CMDS; }python3 $PLUGIN/scripts/docs/openapi_to_table.py --root $CONS --offline-check" ;; esac
  [ -z "$GEN_CMDS" ] || say "consumer CI also runs the generator checks the board config enables (not run here: they need the project's schema or API interpreter): $GEN_CMDS"
fi

step 5 "Report"
git status --short
git --no-pager diff --stat
# The "Upgrading from" block of every CHANGELOG entry after the pin up to the target, oldest first.
CL="$PLUGIN/CHANGELOG.md"
if [ "$DIR" = older ]; then
  say "a downgrade: no upgrade notes apply; read CHANGELOG.md between v$VER and ${OLD_BASE:+v}${OLD_BASE:-the pin} for what goes away"
else
  VERS=$(sed -nE 's/^## v([0-9]+\.[0-9]+\.[0-9]+)[[:space:]]*$/\1/p' "$CL" 2>/dev/null | while IFS= read -r v; do
    vlt "$VER" "$v" && continue
    [ -z "$OLD_BASE" ] || vlt "$OLD_BASE" "$v" || continue
    [ -n "$OLD_BASE" ] || [ "$v" = "$VER" ] || continue
    printf '%s %s\n' "$(vkey "$v")" "$v"
  done | sort | cut -d' ' -f2)
  [ -n "$OLD_BASE" ] || say "the pinned version is unknown: only v$VER's notes are shown; read CHANGELOG.md for the releases in between"
  for v in $VERS; do
    BLOCK=$(awk -v h="## v$v" '
      /^## / { inv = ($0 == h || index($0, h " ") == 1); inb = 0 }
      inv && /^Upgrading from v/ { inb = 1 }
      inb { print }' "$CL")
    printf '\n----- CHANGELOG.md v%s -----\n' "$v"
    if [ -n "$BLOCK" ]; then printf '%s\n' "$BLOCK" | awk '{ a[NR] = $0 } END { n = NR; while (n > 0 && a[n] ~ /^[[:space:]]*$/) n--; for (i = 1; i <= n; i++) print a[i] }'
    else printf '(v%s has no "Upgrading from" block)\n' "$v"; fi
  done
fi
prepare_closing
if [ "$LINT_FAILED" = yes ]; then
  say "the plan lint of v$VER fails on this consumer (FAIL above): this must be fixed in the consumer (the docs or config v$VER requires) before or with the bump PR; CI fails on the next PR that touches a plan directory"
fi
if [ "$CHECKS_FAILED" -gt 0 ]; then
  if [ "$LOCAL_EXPECTED" = yes ]; then
    say "$CHECKS_FAILED check(s) failed (FAIL lines above): of these, \"the local plugin is not verified\" is expected before the merge (run update-plugin.sh without --prepare after it); fix the others in this branch before the PR; the edits are kept"
  else
    say "$CHECKS_FAILED check(s) failed (FAIL lines above): fix them in this branch before the PR; the edits are kept"
  fi
  exit 1
fi
say "done: the bump to v$VER is ready for review on $BR"
exit 0
