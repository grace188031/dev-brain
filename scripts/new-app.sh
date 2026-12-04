#!/usr/bin/env bash
# new-app.sh <owner/name> --template <owner/name> [--dir <parent dir>] [--dry-run]
#
# The one-script path for a new app made from an app template. Run it in a
# plain terminal, from a clone of dev-brain at the release tag, with your own
# `gh` session: it never logs in, and it never runs inside Claude Code.
# The template is --template, or the environment variable
# DEV_BRAIN_APP_TEMPLATE; there is no default.
#
# Steps, each announced with a numbered line; the first failure stops the run
# and prints what was done, what was not, and the commands for the rest:
#   0. gh, git, jq and claude on PATH; the arguments; the target directory
#      <dir>/<name> does not exist; the repository does not exist yet; the
#      template repository has GitHub's "Template repository" flag (read with
#      `gh repo view <template> --json isTemplate`; the script never sets it).
#   1. gh repo create <owner/name> --private --template <template> --clone,
#      in --dir (default: the current directory). A repository created from a
#      template can be empty for a few seconds: while the clone has no commit,
#      the script fetches again, every NEW_APP_RETRY_SLEEP seconds (default 3),
#      at most 10 times, then stops.
#   2. The clone's bootstrap script, .github/scripts/bootstrap.sh (or
#      scripts/bootstrap.sh on a template of the old layout), with
#      --repo <owner/name>, then with --repo <owner/name> --check; both exit 0.
#   3. The plugin, installed for this clone at project scope before the first
#      Claude Code session. The marketplace, its github repo, its 40-hex ref
#      (the pin) and the plugin come from the clone's COMMITTED
#      .claude/settings.json. `claude plugin install` first; when it fails (a
#      never-trusted clone: Claude Code ignores the repository's
#      extraKnownMarketplaces before the trust dialog), `claude plugin
#      marketplace add <repo>#<ref> --scope project`, then the install again.
#      Both commands may rewrite .claude/settings.json (observed with Claude
#      Code 2.1.331: keys reordered, and the add drops "autoUpdate": false).
#      The file is restored from HEAD when it is equal to HEAD as JSON, or
#      equal once the autoUpdate keys under extraKnownMarketplaces are removed
#      on both sides; any other difference stops the run with the diff and
#      nothing restored. Then any other change in the clone (git status, and
#      .claude/settings.local.json) stops it too. `claude plugin list` is
#      printed as a best-effort confirmation.
#   4. This checkout's scripts/ci/sync-brain.sh --check --root <clone>. A
#      WARNING when this checkout is not at the clone's pin (the check then
#      compares against another template). Drift (exit 1) or an error (2, 3,
#      4) fails the run, naming the code.
#   5. The closing lines: where the clone is, trust the folder in Claude Code,
#      and what is left to do by hand (repository variables and secrets).
#
# --dry-run prints every command without running any write (the step-0 reads
# still run). --help prints this header.
# Exit 0 = done; 1 = a step failed or a difference was found (the target
# directory or the repository already existing included); 2 = usage, or a
# missing tool. A re-run after a failure never destroys anything: it stops at
# step 0 and prints the commands for the remaining steps.
# Bash 3.2 + jq; BSD or GNU tools.
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd -P)
PLUGIN=$(cd "$HERE/.." && pwd -P)
SYNC="$PLUGIN/scripts/ci/sync-brain.sh"
TRIES=10
SLEEP=${NEW_APP_RETRY_SLEEP:-3}

say() { printf 'new-app: %s\n' "$*"; }
usage() { say "$*" >&2; say "usage: new-app.sh <owner/name> --template <owner/name> [--dir <parent dir>] [--dry-run]  (--help for more)" >&2; exit 2; }

REPO=""; TEMPLATE=${DEV_BRAIN_APP_TEMPLATE:-}; PARENT=$PWD; DRY=no
while [ $# -gt 0 ]; do
  case $1 in
    -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    --dry-run) DRY=yes; shift ;;
    --template|--dir)
      [ $# -ge 2 ] || usage "$1 needs a value"
      if [ "$1" = --template ]; then TEMPLATE=$2; else PARENT=$2; fi
      shift 2 ;;
    -*) usage "unknown option $1" ;;
    *) [ -z "$REPO" ] || usage "one repository only (got $REPO and $1)"; REPO=$1; shift ;;
  esac
done

# 0a. tools first: nothing else runs without them.
MISSING=""
for t in gh git jq claude; do command -v "$t" >/dev/null 2>&1 || MISSING="$MISSING $t"; done
[ -z "$MISSING" ] || { say "missing on PATH:$MISSING (install it, then run again)" >&2; exit 2; }

# 0b. arguments: owner/name, exactly one slash, a conservative charset, no leading '-' or '.'.
SLUG_RE='^[A-Za-z0-9][A-Za-z0-9_-]*/[A-Za-z0-9_][A-Za-z0-9._-]*$'
[ -n "$REPO" ] || usage "the new repository <owner/name> is required"
[ -n "$TEMPLATE" ] || usage "--template <owner/name> (or DEV_BRAIN_APP_TEMPLATE) is required"
[[ $REPO =~ $SLUG_RE ]] || usage "'$REPO' is not <owner/name> (letters, digits, '.', '_', '-'; one '/')"
[[ $TEMPLATE =~ $SLUG_RE ]] || usage "--template '$TEMPLATE' is not <owner/name> (letters, digits, '.', '_', '-'; one '/')"
[ -d "$PARENT" ] || usage "--dir $PARENT is not a directory"
PARENT=$(cd "$PARENT" && pwd -P)
NAME=${REPO#*/}
CLONE="$PARENT/$NAME"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/new-app.XXXXXX") || { say "mktemp failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT

# Known once step 3 reads the clone's settings.json; placeholders until then.
PLUG="<plugin>@<marketplace>"; MREPO="<repo>"; REF="<ref>"; BOOT=".github/scripts/bootstrap.sh"
CUR=0

# q <word>: as typed in a shell; a <placeholder> stays readable.
q() { case $1 in *[!A-Za-z0-9_./:@#=+,%-]*) case $1 in *'<'*'>'*) printf '%s' "$1" ;; *) printf '%q' "$1" ;; esac ;; *) printf '%s' "$1" ;; esac; }
# show_cmd <args...>: the command line, quoted as a shell would need it.
show_cmd() { local a out=""; for a in "$@"; do out="$out $(q "$a")"; done; printf '  $%s\n' "$out"; }
# commands_from <step>: the commands for that step and every later one.
commands_from() {
  local s=$1
  [ "$s" -le 1 ] && { show_cmd cd "$PARENT"; show_cmd gh repo create "$REPO" --private --template "$TEMPLATE" --clone; }
  [ "$s" -le 4 ] && show_cmd cd "$CLONE"
  if [ "$s" -le 2 ]; then
    show_cmd bash "$BOOT" --repo "$REPO"
    show_cmd bash "$BOOT" --repo "$REPO" --check
    printf '    (scripts/bootstrap.sh on a template of the old layout)\n'
  fi
  if [ "$s" -le 3 ]; then
    show_cmd claude plugin install "$PLUG" --scope project
    printf '    if it says the plugin is not found in the marketplace:\n'
    show_cmd claude plugin marketplace add "$MREPO#$REF" --scope project
    show_cmd claude plugin install "$PLUG" --scope project
    printf '    then, when the diff is only key order or a dropped "autoUpdate": false:\n'
    show_cmd git diff -- .claude/settings.json
    show_cmd git restore .claude/settings.json
    printf '    (the marketplace, repo, ref and plugin are in the committed .claude/settings.json)\n'
  fi
  [ "$s" -le 4 ] && show_cmd bash "$SYNC" --check --root "$CLONE"
  [ "$s" -le 5 ] && closing_lines
}
closing_lines() {
  printf '  Then open Claude Code in %s and trust the folder.\n' "$CLONE"
  printf '  Left for you (dev-brain README, "New consumer bootstrap", step 4): the repository\n'
  printf '  variables (gh variable set <NAME> --body <value>) and secrets the template workflows read.\n'
}
# fail <message> [step to resume from]: what was done, what was not, the commands for the rest.
fail() {
  local from=${2:-$CUR}
  [ "$from" -ge 1 ] || from=1
  say "FAILED at step $CUR: $1" >&2
  if [ "$CUR" -le 1 ]; then say "Done: nothing (no repository created, no clone made by this run)."
  else say "Done: steps 1 to $((CUR - 1))."; fi
  say "Not done: steps $from to 5. The commands, to run by hand once the cause is fixed:"
  commands_from "$from"
  exit 1
}
step() { CUR=$1; printf '\n[%s/5] %s\n' "$1" "$2"; }

step 0 "Prerequisites: tools, arguments, target directory, repository, template flag"
say "new repository: $REPO (private), from template $TEMPLATE, cloned into $CLONE"
if [ -e "$CLONE" ]; then
  say "$CLONE already exists; nothing was changed." >&2
  say "If it is this app's clone from an earlier run, continue by hand from the step that failed:"
  commands_from 2
  exit 1
fi
# Does the repository exist? gh exits non-zero for "not found" AND for any other error,
# so only a "Could not resolve to a Repository" message counts as "does not exist".
OUT=$(gh repo view "$REPO" --json name 2>"$TMP/err"); RC=$?
if [ "$RC" -eq 0 ]; then
  if [ "$(jq -r 'if type == "object" and (.name | type) == "string" then "yes" else "no" end' <<< "$OUT" 2>/dev/null)" = yes ]; then
    say "the repository $REPO already exists; nothing was changed." >&2
    say "Continue by hand from the step that failed (clone it first if there is no local clone):"
    show_cmd gh repo clone "$REPO" "$CLONE"
    commands_from 2
    exit 1
  fi
  fail "gh repo view $REPO exited 0 with an unexpected answer: $OUT"
fi
ERR=$(cat "$TMP/err")
if ! grep -q 'Could not resolve to a Repository' <<< "$ERR"; then
  fail "could not tell whether $REPO exists (gh exit $RC): ${OUT:+$OUT }$ERR" 0
fi
say "the repository $REPO does not exist yet"
# The template flag: decide on the exit status and the answer's shape, never on "non-empty"
# (gh prints an HTTP error's JSON body on stdout).
OUT=$(gh repo view "$TEMPLATE" --json isTemplate 2>"$TMP/err"); RC=$?
FLAG=$(jq -r 'if type == "object" and (.isTemplate | type) == "boolean" then (.isTemplate | tostring) else "bad" end' <<< "$OUT" 2>/dev/null) || FLAG=bad
if [ "$RC" -ne 0 ] || [ "$FLAG" = bad ]; then
  fail "could not read the template flag of $TEMPLATE (gh exit $RC): ${OUT:+$OUT }$(cat "$TMP/err")" 1
fi
if [ "$FLAG" != true ]; then
  say "$TEMPLATE is not flagged as a template repository, so gh repo create --template would fail." >&2
  say "Fix it (the script does not change the flag): on GitHub, $TEMPLATE Settings -> General -> tick \"Template repository\", or:" >&2
  show_cmd gh repo edit "$TEMPLATE" --template >&2
  fail "the template repository flag is off on $TEMPLATE" 1
fi
say "$TEMPLATE is a template repository"

if [ "$DRY" = yes ]; then
  printf '\n--dry-run: the commands the run would make (nothing below was run):\n'
  commands_from 1
  exit 0
fi

step 1 "Create $REPO from $TEMPLATE and clone it"
show_cmd gh repo create "$REPO" --private --template "$TEMPLATE" --clone
(cd "$PARENT" && gh repo create "$REPO" --private --template "$TEMPLATE" --clone) \
  || fail "gh repo create failed; check whether GitHub created the repository anyway: gh repo view $REPO" 1
[ -d "$CLONE/.git" ] || fail "gh repo create exited 0 but there is no clone at $CLONE" 2
cd "$CLONE" || fail "cannot enter $CLONE" 2
i=0
while ! git rev-parse -q --verify HEAD >/dev/null 2>&1; do
  i=$((i + 1))
  [ "$i" -le "$TRIES" ] || fail "the clone still has no commit after $TRIES tries (GitHub may still be copying the template): run 'git -C $CLONE pull' later" 1
  say "the new repository has no commit yet (GitHub is still copying the template); try $i of $TRIES in ${SLEEP}s"
  sleep "$SLEEP"
  git fetch -q origin 2>/dev/null || continue
  B=$(git ls-remote --symref origin HEAD 2>/dev/null | awk '$1 == "ref:" { sub("^refs/heads/", "", $2); print $2; exit }')
  [ -n "$B" ] || continue
  git rev-parse -q --verify "refs/remotes/origin/$B" >/dev/null 2>&1 || continue
  git checkout -q -B "$B" --track "origin/$B" 2>/dev/null || continue
done
say "cloned at $(git rev-parse --short HEAD) on $(git rev-parse --abbrev-ref HEAD)"

step 2 "Bootstrap the repository (branches, protection, label)"
if [ -f .github/scripts/bootstrap.sh ]; then BOOT=.github/scripts/bootstrap.sh
elif [ -f scripts/bootstrap.sh ]; then BOOT=scripts/bootstrap.sh; say "using scripts/bootstrap.sh (a template of the old layout)"
else fail "the template predates the bootstrap script: neither .github/scripts/bootstrap.sh nor scripts/bootstrap.sh is in the clone; follow the manual steps of the dev-brain README, \"New consumer bootstrap\""
fi
show_cmd bash "$BOOT" --repo "$REPO"
bash "$BOOT" --repo "$REPO"; RC=$?
[ "$RC" -eq 0 ] || fail "$BOOT --repo $REPO exited $RC"
show_cmd bash "$BOOT" --repo "$REPO" --check
bash "$BOOT" --repo "$REPO" --check; RC=$?
[ "$RC" -eq 0 ] || fail "$BOOT --check exited $RC: the bootstrap is incomplete"

step 3 "Install the plugin for this clone (project scope)"
S=.claude/settings.json
HEAD_S=$(git show "HEAD:$S" 2>/dev/null) || fail "the clone has no committed $S"
PAIRS=$(jq -r '(.extraKnownMarketplaces // {}) as $m
  | (.enabledPlugins // {}) | to_entries[] | select(.value == true) | .key
  | select(test("^[^@]+@[^@]+$")) | select((split("@")[1]) as $k | ($m | type) == "object" and ($m | has($k)))' <<< "$HEAD_S" 2>/dev/null) \
  || fail "the committed $S is not valid JSON of the expected shape"
N=$(grep -c . <<< "$PAIRS")
[ "$N" -eq 1 ] || fail "the committed $S must enable exactly one plugin from a marketplace it declares (extraKnownMarketplaces + enabledPlugins); found $N: ${PAIRS:-none}"
PLUG=$PAIRS; MKT=${PLUG#*@}
SRC=$(jq -r --arg k "$MKT" '.extraKnownMarketplaces[$k].source
  | if type == "object" then [(.source | tostring), (.repo | tostring), (.ref | tostring)] | join(" ") else "none none none" end' <<< "$HEAD_S")
read -r STYPE SREPO SREF <<< "$SRC"
[ "$STYPE" = github ] || fail "marketplace $MKT: source.source is '$STYPE', not github"
[[ $SREPO =~ $SLUG_RE ]] || fail "marketplace $MKT: source.repo '$SREPO' is not <owner/name>"
HEX_RE='^[0-9a-f]{40}$'
[[ $SREF =~ $HEX_RE ]] || fail "marketplace $MKT: source.ref '$SREF' is not a full 40-character commit SHA (the pin must be a release commit)"
MREPO=$SREPO; REF=$SREF
say "the clone pins $MREPO at $REF; plugin $PLUG"

show_cmd claude plugin install "$PLUG" --scope project
if ! claude plugin install "$PLUG" --scope project; then
  say "the install failed (expected in a clone Claude Code has not trusted yet); adding the marketplace at the pin"
  show_cmd claude plugin marketplace add "$MREPO#$REF" --scope project
  claude plugin marketplace add "$MREPO#$REF" --scope project || fail "claude plugin marketplace add failed"
  show_cmd claude plugin install "$PLUG" --scope project
  claude plugin install "$PLUG" --scope project || fail "claude plugin install failed after the marketplace add"
fi
# Settle settings.json against HEAD: the committed file is the reviewed, locked one.
if git diff --quiet -- "$S" 2>/dev/null && [ -f "$S" ]; then
  say "$S is unchanged"
else
  STRIP='if (.extraKnownMarketplaces | type) == "object" then .extraKnownMarketplaces |= with_entries(if (.value | type) == "object" then .value |= del(.autoUpdate) else . end) else . end'
  H1=$(jq -S . <<< "$HEAD_S"); W1=$(jq -S . "$S" 2>/dev/null) || W1=""
  H2=$(jq -S "$STRIP" <<< "$HEAD_S"); W2=$(jq -S "$STRIP" "$S" 2>/dev/null) || W2=""
  if [ -n "$W1" ] && [ "$W1" = "$H1" ]; then
    git restore -- "$S" || fail "git restore $S failed"
    say "claude reordered the keys of $S (same content); restored the committed file"
  elif [ -n "$W2" ] && [ "$W2" = "$H2" ]; then
    git restore -- "$S" || fail "git restore $S failed"
    say "claude rewrote $S (key order and a dropped \"autoUpdate\": false, as Claude Code 2.1.331 does); restored the committed file"
  else
    git --no-pager diff -- "$S"
    fail "$S differs from the committed file beyond key order and autoUpdate (diff above); nothing was restored. Check it, then 'git restore $S' if the change is not wanted"
  fi
fi
ST=$(git status --porcelain)
LOCAL=""; [ -e .claude/settings.local.json ] && LOCAL=yes
if [ -n "$ST" ] || [ -n "$LOCAL" ]; then
  git status --short
  [ -n "$LOCAL" ] && say ".claude/settings.local.json exists (it may be git-ignored, so git status may not list it)"
  fail "the clone has changes after the install (listed above); check them before going on"
fi
# Best-effort confirmation. UNVERIFIED: whether `claude plugin list` has a machine-readable
# (--json) form is not checked, so the plain output is shown and only a name match is tested.
LIST=$(claude plugin list 2>&1); RC=$?
printf '%s\n' "$LIST" | sed 's/^/  | /'
if [ "$RC" -ne 0 ]; then say "WARNING: claude plugin list exited $RC; confirm the install by hand"
elif ! grep -qF -- "$PLUG" <<< "$LIST" && ! grep -qF -- "${PLUG%@*}" <<< "$LIST"; then
  say "WARNING: claude plugin list does not name ${PLUG%@*}; confirm the install by hand"
fi

step 4 "Check the synced files against the dev-brain template (sync-brain --check)"
PVER=$(jq -r '.version // "unknown"' "$PLUGIN/.claude-plugin/plugin.json" 2>/dev/null) || PVER=unknown
PSHA=$(git -C "$PLUGIN" rev-parse HEAD 2>/dev/null) || PSHA=unknown
DIRTY=""; [ "$PSHA" != unknown ] && [ -n "$(git -C "$PLUGIN" status --porcelain 2>/dev/null)" ] && DIRTY=" (with local changes)"
say "this dev-brain checkout: $PLUGIN, version $PVER, commit $PSHA$DIRTY"
say "the clone's pin:          $REF"
if [ "$PSHA" != "$REF" ] || [ -n "$DIRTY" ]; then
  say "WARNING: this checkout is not the clone's pin, so the check compares against a different template than the pin. For an exact check: git -C $(q "$PLUGIN") checkout $REF, then run step 4 again."
fi
show_cmd bash "$SYNC" --check --root "$CLONE"
bash "$SYNC" --check --root "$CLONE"; RC=$?
case $RC in
  0) ;;
  1) fail "sync-brain --check exit 1: drift, the clone's synced files differ from the template" ;;
  2) fail "sync-brain --check exit 2: usage or a missing template" ;;
  3) fail "sync-brain --check exit 3: CLAUDE.md lacks the dev-brain core markers" ;;
  4) fail "sync-brain --check exit 4: a file has no keep markers while the template has some" ;;
  *) fail "sync-brain --check exit $RC" ;;
esac

step 5 "Done"
say "the new app is at $CLONE"
closing_lines
exit 0
