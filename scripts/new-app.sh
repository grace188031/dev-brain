#!/usr/bin/env bash
# new-app.sh <owner/name> --template <owner/name> [--dir <parent dir>] [--public]
#            [--dry-run] [--allow-other-marketplace]
#
# The one-script path for a new app made from an app template. Run it in a
# plain terminal, from a clone of dev-brain at the release tag, with your own
# `gh` session: it never logs in, and it never runs inside Claude Code.
# The template is --template, or the environment variable
# DEV_BRAIN_APP_TEMPLATE; there is no default.
#
# Steps, each announced with a numbered line; the first failure stops the run
# and prints what was done, what was not, and the commands for the rest:
#   0. gh, git, jq and claude on PATH; the arguments; this dev-brain checkout
#      has template/.github/scripts/bootstrap.sh (v0.1.6 or later; else exit
#      2); the target directory <dir>/<name> does not exist; the repository
#      does not exist yet; the template repository has GitHub's "Template
#      repository" flag (read with `gh repo view <template> --json
#      isTemplate`; the script never sets it).
#   1. gh repo create <owner/name> --private --template <template> --clone
#      (--public with --public), in --dir (default: the current directory).
#      On a GitHub Free account a private repository cannot have branch
#      protection, rulesets or auto-merge, so step 2 then stops with exit 2.
#      A repository created from a template can be empty for a few seconds: while the clone has no commit,
#      the script fetches again, every NEW_APP_RETRY_SLEEP seconds (default 3),
#      at most 10 times, then stops. Then the pin is read from the clone's
#      COMMITTED .claude/settings.json, each field with its own jq call: exactly
#      one marketplace (a plain name) under extraKnownMarketplaces, its source
#      `github`, its repo a strict <owner/name>, its ref exactly 40 lower-case
#      hex characters, and exactly one plugin <name>@<that marketplace> enabled
#      (both halves a plain name). Every enabledPlugins entry is checked, not
#      only that one: its key must be a plain <plugin>@<marketplace> and its
#      value the JSON boolean true or false (a string "true" is refused); a
#      refusal names the key, never the value, and the recovery then says to
#      fix .claude/settings.json first instead of printing the refused values
#      in a command. Entries of OTHER marketplaces are not this script's
#      business and never stop it: one whose marketplace is neither declared
#      under extraKnownMarketplaces nor built into Claude Code
#      (claude-plugins-official) gives a one-line WARNING naming the key.
#      The marketplace repo must be this checkout's `origin` (https and ssh
#      forms compared as <owner/name>; userinfo such as
#      x-access-token:<token>@ is stripped from the authority before the
#      compare; the origin URL itself is never printed, only its
#      <owner/name> or "unreadable"): on a mismatch a WARNING names both and
#      the run stops, unless --allow-other-marketplace.
#   2. THIS checkout's template/.github/scripts/bootstrap.sh, run with the
#      clone as working directory (it reads the clone's .claude/guard.conf and
#      plan_sync/board.config.json): --repo <owner/name>, then --repo
#      <owner/name> --check; both must exit 0 (its exit 1 = the read-back
#      differs; 2 = usage, a prerequisite, a failed read or write, or existing
#      protection stricter than its baseline). No script from the clone is
#      ever executed: the bootstrap runs with your admin gh session.
#   3. The plugin, installed for this clone at project scope before the first
#      Claude Code session, with the plugin and marketplace read in step 1.
#      `claude plugin install` first; when it fails (a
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
#      printed as a best-effort confirmation. UNVERIFIED risk: when a
#      marketplace of that name is already known on this machine at another
#      ref, the first install may come from THAT ref, not the pin. So the
#      script reads ${CLAUDE_CONFIG_DIR:-~/.claude}/plugins/installed_plugins.json
#      (.plugins[<plugin id>] entries {scope, version, gitCommitSha,
#      projectPath}, as seen on Claude Code 2.1.331), best effort: a WARNING
#      with both SHAs when this clone's entry is at another commit, a note when
#      there is no entry; never a failure.
#   4. This checkout's scripts/ci/sync-brain.sh --check --root <clone>. A
#      WARNING when this checkout is not at the clone's pin (the check then
#      compares against another template). Drift (exit 1) or an error (2, 3,
#      4) fails the run, naming the code.
#   5. The closing lines: where the clone is, trust the folder in Claude Code,
#      and what is left to do by hand (repository variables and secrets).
#
# --dry-run prints every command without running any write (the step-0 reads
# still run). --allow-other-marketplace goes on (with the WARNING) when the
# clone's marketplace repo is not this checkout's origin. --help prints this
# header.
# Exit 0 = done; 1 = a step failed or a difference was found (the target
# directory or the repository already existing included); 2 = usage, a
# missing tool, or a dev-brain checkout without the bootstrap script.
# A stop prints what is actually done (repository created, clone present and
# with a commit, bootstrap applied, plugin installed, settings.json settled)
# and the commands for the rest from that state. A re-run after a failure
# never destroys anything: it stops at step 0 and prints those commands.
# Bash 3.2 + jq; BSD or GNU tools.
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd -P)
PLUGIN=$(cd "$HERE/.." && pwd -P)
SYNC="$PLUGIN/scripts/ci/sync-brain.sh"
BOOT="$PLUGIN/template/.github/scripts/bootstrap.sh"
TRIES=10
SLEEP=${NEW_APP_RETRY_SLEEP:-3}

say() { printf 'new-app: %s\n' "$*"; }
usage() {
  say "$*" >&2
  say "usage: new-app.sh <owner/name> --template <owner/name> [--dir <parent dir>] [--public] [--dry-run] [--allow-other-marketplace]  (--help for more)" >&2
  say "  <owner/name>: letters, digits, '_', '-' and (not first) '.'; a name starting with '.' is refused." >&2
  say "  The repository is private unless --public: on a GitHub Free account a private repository cannot have" >&2
  say "  branch protection, rulesets or auto-merge, so the bootstrap step (2) stops there with exit 2." >&2
  exit 2
}

REPO=""; TEMPLATE=${DEV_BRAIN_APP_TEMPLATE:-}; PARENT=$PWD; DRY=no; OTHER_MKT=no; VIS=--private
while [ $# -gt 0 ]; do
  case $1 in
    -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    --dry-run) DRY=yes; shift ;;
    --public) VIS=--public; shift ;;
    --allow-other-marketplace) OTHER_MKT=yes; shift ;;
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
# 0c. the bootstrap is this checkout's own copy, never the clone's.
[ -f "$BOOT" ] || { say "$BOOT is missing: this dev-brain checkout predates v0.1.6 (check out a release that has it)" >&2; exit 2; }
PARENT=$(cd "$PARENT" && pwd -P)
NAME=${REPO#*/}
CLONE="$PARENT/$NAME"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/new-app.XXXXXX") || { say "mktemp failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT

# Known once step 1 reads the clone's settings.json; placeholders until then.
PLUG="<plugin>@<marketplace>"; MKT="<marketplace>"; MREPO="<repo>"; REF="<ref>"
CUR=0
SLUG_STRICT_RE='^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_][A-Za-z0-9._-]*$'
NAME_RE='^[A-Za-z0-9][A-Za-z0-9._-]*$'
PLUG_RE='^[A-Za-z0-9][A-Za-z0-9._-]*@[A-Za-z0-9][A-Za-z0-9._-]*$'
HEX_RE='^[0-9a-f]{40}$'
RISK='UNVERIFIED: when a marketplace of this name is already known on this machine at another ref, the first install may come from that ref, not the pin'

# q <word>: as typed in a shell; a <placeholder> stays readable.
q() { case $1 in *[!A-Za-z0-9_./:@#=+,%-]*) case $1 in *'<'*'>'*) printf '%s' "$1" ;; *) printf '%q' "$1" ;; esac ;; *) printf '%s' "$1" ;; esac; }
# show_cmd <args...>: the command line, quoted as a shell would need it.
show_cmd() { local a out=""; for a in "$@"; do out="$out $(q "$a")"; done; printf '  $%s\n' "$out"; }
# What is actually done, so a stop prints the recovery from the real state, never from a
# step number: the repository created, the clone present, the clone has a commit, the
# bootstrap applied and checked, the plugin installed, settings.json settled against HEAD.
CREATED=no; CLONED=no; COMMITTED=no; BOOTED=no; INSTALLED=no; SETTLED=no
# state_done: one line naming what is done.
state_done() {
  local d=""
  [ "$CREATED" = yes ] && d="$d; repository $REPO created"
  [ "$CLONED" = yes ] && d="$d; cloned at $CLONE"
  [ "$CLONED" = yes ] && [ "$COMMITTED" = no ] && d="$d (no commit yet)"
  [ "$BOOTED" = yes ] && d="$d; bootstrap applied and checked"
  [ "$INSTALLED" = yes ] && d="$d; plugin $PLUG installed"
  [ "$SETTLED" = yes ] && d="$d; .claude/settings.json equal to the committed file"
  if [ -n "$d" ]; then printf '%s' "${d#; }"; else printf 'nothing (no repository created, no clone made)'; fi
}
# recovery: the commands for everything not done yet, from the real state.
recovery() {
  if [ "$CREATED" = no ]; then
    show_cmd cd "$PARENT"
    show_cmd gh repo create "$REPO" "$VIS" --template "$TEMPLATE" --clone
  elif [ "$CLONED" = no ]; then
    show_cmd gh repo clone "$REPO" "$CLONE"
  elif [ "$COMMITTED" = no ]; then
    printf '    once GitHub has finished copying the template (gh repo view %s shows its files):\n' "$REPO"
    show_cmd git -C "$CLONE" pull
  fi
  show_cmd cd "$CLONE"
  if [ "$BOOTED" = no ]; then
    show_cmd bash "$BOOT" --repo "$REPO"
    show_cmd bash "$BOOT" --repo "$REPO" --check
  fi
  if [ "$INSTALLED" = no ] && [ "$PIN_REFUSED" = yes ]; then
    printf '    fix .claude/settings.json first (its pin was refused: see the message above), then install the\n'
    printf '    plugin it pins (claude plugin install <plugin>@<marketplace> --scope project; if the plugin is not\n'
    printf '    found in the marketplace: claude plugin marketplace add <repo>#<ref> --scope project, then the install again)\n'
  elif [ "$INSTALLED" = no ]; then
    show_cmd claude plugin install "$PLUG" --scope project
    printf '    if it says the plugin is not found in the marketplace:\n'
    show_cmd claude plugin marketplace add "$MREPO#$REF" --scope project
    show_cmd claude plugin install "$PLUG" --scope project
    printf '    (the marketplace, repo, ref and plugin are in the committed .claude/settings.json)\n'
  fi
  if [ "$SETTLED" = no ]; then
    printf '    then, when the diff is only key order or a dropped "autoUpdate": false:\n'
    show_cmd git diff -- .claude/settings.json
    show_cmd git restore .claude/settings.json
  fi
  show_cmd bash "$SYNC" --check --root "$CLONE"
  closing_lines
}
closing_lines() {
  printf '  Then open Claude Code in %s and trust the folder.\n' "$CLONE"
  printf '  Left for you (dev-brain README, "New consumer bootstrap", step 4): the repository\n'
  printf '  variables (gh variable set <NAME> --body <value>) and secrets the template workflows read.\n'
  printf '  %s (see the install record line of step 3).\n' "$RISK"
}
# strip_userinfo <url>: the URL without the userinfo of a scheme://user:secret@host/path
# form. Only the authority (between `://` and the first `/` after it) is touched, cut at
# its LAST `@` (a secret may hold `@`); an `@` in the path is not userinfo and stays.
# Used only to compare: a remote URL is never printed (see the origin check below).
strip_userinfo() {
  local u=$1 rest auth
  case $u in
    *://*)
      rest=${u#*://}; auth=${rest%%/*}
      case $auth in *@*) printf '%s://%s%s' "${u%%://*}" "${auth##*@}" "${rest#"$auth"}" ;; *) printf '%s' "$u" ;; esac ;;
    *) printf '%s' "$u" ;;
  esac
}
# origin_slug <url>: owner/name of a GitHub https or ssh remote URL, lower case; empty otherwise.
# The userinfo (an x-access-token:<token>@ or a git@) is stripped first.
origin_slug() {
  local u
  u=$(strip_userinfo "$1")
  u=${u%/}; u=${u%.git}
  case $u in
    https://github.com/*) u=${u#https://github.com/} ;;
    ssh://github.com/*) u=${u#ssh://github.com/} ;;
    git@github.com:*) u=${u#git@github.com:} ;;
    *) u="" ;;
  esac
  [[ $u =~ $SLUG_STRICT_RE ]] && printf '%s' "$u" | tr '[:upper:]' '[:lower:]'
}
# settings_field <jq path> [jq options]: one string field of the committed settings, or empty.
settings_field() { local f=$1; shift; jq -r "$@" "$f | if type == \"string\" then . else \"\" end" <<< "$HEAD_S" 2>/dev/null; }
# fail <message>: what is done, what is not, the commands for the rest (from the real state).
fail() {
  say "FAILED at step $CUR: $1" >&2
  say "Done: $(state_done)."
  say "Not done: the rest. The commands, to run by hand once the cause is fixed:"
  recovery
  exit 1
}
# pin_fail <message>: a refusal of the committed pin (marketplace, ref, enabledPlugins, origin).
# The recovery then names the manual plugin step without the refused values.
PIN_REFUSED=no
pin_fail() { PIN_REFUSED=yes; fail "$1"; }
step() { CUR=$1; printf '\n[%s/5] %s\n' "$1" "$2"; }

step 0 "Prerequisites: tools, arguments, target directory, repository, template flag"
say "new repository: $REPO (${VIS#--}), from template $TEMPLATE, cloned into $CLONE"
if [ -e "$CLONE" ]; then
  say "$CLONE already exists; nothing was changed." >&2
  say "If it is this app's clone from an earlier run, continue by hand from the step that failed:"
  CREATED=yes; CLONED=yes; COMMITTED=yes
  recovery
  exit 1
fi
# Does the repository exist? gh exits non-zero for "not found" AND for any other error,
# so only a "Could not resolve to a Repository" message counts as "does not exist".
OUT=$(gh repo view "$REPO" --json name 2>"$TMP/err"); RC=$?
if [ "$RC" -eq 0 ]; then
  if [ "$(jq -r 'if type == "object" and (.name | type) == "string" then "yes" else "no" end' <<< "$OUT" 2>/dev/null)" = yes ]; then
    say "the repository $REPO already exists; nothing was changed." >&2
    say "Continue by hand from the step that failed:"
    CREATED=yes
    recovery
    exit 1
  fi
  fail "gh repo view $REPO exited 0 with an unexpected answer: $OUT"
fi
ERR=$(cat "$TMP/err")
if ! grep -q 'Could not resolve to a Repository' <<< "$ERR"; then
  fail "could not tell whether $REPO exists (gh exit $RC): ${OUT:+$OUT }$ERR"
fi
say "the repository $REPO does not exist yet"
# The template flag: decide on the exit status and the answer's shape, never on "non-empty"
# (gh prints an HTTP error's JSON body on stdout).
OUT=$(gh repo view "$TEMPLATE" --json isTemplate 2>"$TMP/err"); RC=$?
FLAG=$(jq -r 'if type == "object" and (.isTemplate | type) == "boolean" then (.isTemplate | tostring) else "bad" end' <<< "$OUT" 2>/dev/null) || FLAG=bad
if [ "$RC" -ne 0 ] || [ "$FLAG" = bad ]; then
  fail "could not read the template flag of $TEMPLATE (gh exit $RC): ${OUT:+$OUT }$(cat "$TMP/err")"
fi
if [ "$FLAG" != true ]; then
  say "$TEMPLATE is not flagged as a template repository, so gh repo create --template would fail." >&2
  say "Fix it (the script does not change the flag): on GitHub, $TEMPLATE Settings -> General -> tick \"Template repository\", or:" >&2
  show_cmd gh repo edit "$TEMPLATE" --template >&2
  fail "the template repository flag is off on $TEMPLATE"
fi
say "$TEMPLATE is a template repository"

if [ "$DRY" = yes ]; then
  printf '\n--dry-run: the commands the run would make (nothing below was run):\n'
  recovery
  exit 0
fi

step 1 "Create $REPO from $TEMPLATE and clone it; read the pin"
show_cmd gh repo create "$REPO" "$VIS" --template "$TEMPLATE" --clone
if ! (cd "$PARENT" && gh repo create "$REPO" "$VIS" --template "$TEMPLATE" --clone); then
  # gh may have created the repository and failed on the clone: ask GitHub.
  if gh repo view "$REPO" --json name >/dev/null 2>&1; then CREATED=yes; fi
  [ -d "$CLONE/.git" ] && CLONED=yes
  fail "gh repo create failed (repository created: $CREATED; clone present: $CLONED)"
fi
CREATED=yes
[ -d "$CLONE/.git" ] || fail "gh repo create exited 0 but there is no clone at $CLONE"
CLONED=yes
cd "$CLONE" || fail "cannot enter $CLONE"
i=0
while ! git rev-parse -q --verify HEAD >/dev/null 2>&1; do
  i=$((i + 1))
  [ "$i" -le "$TRIES" ] || fail "the clone still has no commit after $TRIES tries, $SLEEP seconds apart (GitHub may still be copying the template)"
  say "the new repository has no commit yet (GitHub is still copying the template); try $i of $TRIES in ${SLEEP}s"
  sleep "$SLEEP"
  git fetch -q origin 2>/dev/null || continue
  B=$(git ls-remote --symref origin HEAD 2>/dev/null | awk '$1 == "ref:" { sub("^refs/heads/", "", $2); print $2; exit }')
  [ -n "$B" ] || continue
  git rev-parse -q --verify "refs/remotes/origin/$B" >/dev/null 2>&1 || continue
  git checkout -q -B "$B" --track "origin/$B" 2>/dev/null || continue
done
COMMITTED=yes
say "cloned at $(git rev-parse --short HEAD) on $(git rev-parse --abbrev-ref HEAD)"

# The pin, from the COMMITTED settings, each field read on its own (never joined and re-split).
S=.claude/settings.json
HEAD_S=$(git show "HEAD:$S" 2>/dev/null) || pin_fail "the clone has no committed $S"
jq -e 'type == "object"' >/dev/null 2>&1 <<< "$HEAD_S" || pin_fail "the committed $S is not a JSON object"
MKTS=$(jq -r '.extraKnownMarketplaces | if type == "object" then keys[] else empty end' <<< "$HEAD_S")
N=$(grep -c . <<< "$MKTS")
[ "$N" -eq 1 ] || pin_fail "the committed $S must declare exactly one marketplace under extraKnownMarketplaces; found $N: $(tr '\n' ' ' <<< "$MKTS")"
[[ $MKTS =~ $NAME_RE ]] || pin_fail "the marketplace name '$MKTS' in the committed $S is not a plain name"
MKT=$MKTS
# shellcheck disable=SC2016  # $k is a jq variable (--arg), not a shell one
STYPE=$(settings_field '.extraKnownMarketplaces[$k].source.source' --arg k "$MKT")
# shellcheck disable=SC2016
SREPO=$(settings_field '.extraKnownMarketplaces[$k].source.repo' --arg k "$MKT")
# shellcheck disable=SC2016
SREF=$(settings_field '.extraKnownMarketplaces[$k].source.ref' --arg k "$MKT")
[ "$STYPE" = github ] || pin_fail "marketplace $MKT: source.source is '$STYPE', not github"
[[ $SREPO =~ $SLUG_STRICT_RE ]] || pin_fail "marketplace $MKT: source.repo '$SREPO' is not a plain <owner/name>"
[[ $SREF =~ $HEX_RE ]] || pin_fail "marketplace $MKT: source.ref '$SREF' is not exactly 40 lower-case hex characters (the pin must be a release commit SHA)"
# Every enabledPlugins entry, not only the one installed: its key a plain <plugin>@<marketplace>
# and its value the JSON boolean true or false (never the string "true"), else a refusal
# (R). An entry of another marketplace is not this script's business: one that is neither
# declared under extraKnownMarketplaces nor built into Claude Code (BUILTIN_MKTS) is a
# WARNING (W), never a stop. Each line names the key (JSON-quoted), never the value.
# (\A and \z: jq's `$` also matches before a final newline.)
BUILTIN_MKTS='["claude-plugins-official"]'
PCHECK=$(jq -r --arg re '\A[A-Za-z0-9][A-Za-z0-9._-]*@[A-Za-z0-9][A-Za-z0-9._-]*\z' --argjson builtin "$BUILTIN_MKTS" '
  ((.extraKnownMarketplaces | keys) + $builtin) as $mk | .enabledPlugins
  | if type == "object" then to_entries[] | (.key | tojson) as $k | (.key | split("@") | .[1] // "") as $m
      | if (.key | test($re) | not) then "R \($k) is not <plugin>@<marketplace> with plain names"
        elif (.value | type) != "boolean" then "R \($k) has a value that is not the JSON boolean true or false"
        elif ([$mk[] | select(. == $m)] | length) == 0 then "W \($k)"
        else empty end
    elif type == "null" then empty
    else "R enabledPlugins is not an object" end' <<< "$HEAD_S" 2>/dev/null) || PCHECK="R enabledPlugins could not be read"
BADP=$(sed -n 's/^R //p' <<< "$PCHECK")
[ -z "$BADP" ] || pin_fail "the committed $S has enabledPlugins entries it refuses: $(printf '%s' "$BADP" | tr '\n' ';' | sed 's/;/; /g')"
while IFS= read -r w; do
  [ -n "$w" ] && say "WARNING: enabledPlugins $w is a plugin of a marketplace that is neither declared under extraKnownMarketplaces nor built in; not checked here, and it does not stop the run"
done < <(sed -n 's/^W //p' <<< "$PCHECK")
PLUGS=$(jq -r --arg m "@$MKT" '.enabledPlugins | if type == "object" then to_entries[] | select(.value == true) | .key | select(endswith($m)) else empty end' <<< "$HEAD_S")
N=$(grep -c . <<< "$PLUGS")
[ "$N" -eq 1 ] || pin_fail "the committed $S must enable exactly one plugin from marketplace $MKT; found $N: $(tr '\n' ' ' <<< "$PLUGS")"
if ! [[ $PLUGS =~ $PLUG_RE ]] || [ "${PLUGS#*@}" != "$MKT" ]; then
  pin_fail "the plugin id '$PLUGS' in the committed $S is not <name>@$MKT with plain names"
fi
PLUG=$PLUGS; MREPO=$SREPO; REF=$SREF
say "the clone pins $MREPO at $REF; plugin $PLUG"
# The marketplace must be the repository this checkout is a clone of.
# The origin URL is never printed: it can carry a token in its userinfo, a query or a
# fragment. Only the <owner/name> parsed from it is shown, or "unreadable".
ORIGIN_URL=$(git -C "$PLUGIN" remote get-url origin 2>/dev/null) || ORIGIN_URL=""
ORIGIN=$(origin_slug "$ORIGIN_URL")
if [ -n "$ORIGIN" ]; then ORIGIN_SHOWN=$ORIGIN
elif [ -n "$ORIGIN_URL" ]; then ORIGIN_SHOWN="unreadable: not a plain GitHub https or ssh URL; the URL is not printed"
else ORIGIN_SHOWN="unreadable: no origin remote"; fi
if [ -z "$ORIGIN" ] || [ "$ORIGIN" != "$(tr '[:upper:]' '[:lower:]' <<< "$MREPO")" ]; then
  say "WARNING: the clone's marketplace repo $MREPO is not this checkout's origin ($ORIGIN_SHOWN): the plugin would be installed from a repository this script was not run from."
  [ "$OTHER_MKT" = yes ] || pin_fail "marketplace repo $MREPO is not this checkout's origin ${ORIGIN:-(unreadable)}; check the template's .claude/settings.json, or pass --allow-other-marketplace to go on"
  say "going on with $MREPO (--allow-other-marketplace)"
fi

step 2 "Bootstrap the repository (branches, protection, label) with this checkout's bootstrap.sh"
show_cmd bash "$BOOT" --repo "$REPO"
bash "$BOOT" --repo "$REPO"; RC=$?
case $RC in
  0) ;;
  2) fail "bootstrap.sh --repo $REPO exit 2 (usage, a prerequisite, a failed read or write, or existing protection stricter than its baseline: see its message above; on GitHub Free, a private repository cannot have branch protection, rulesets or auto-merge)" ;;
  *) fail "bootstrap.sh --repo $REPO exit $RC (see its message above)" ;;
esac
show_cmd bash "$BOOT" --repo "$REPO" --check
bash "$BOOT" --repo "$REPO" --check; RC=$?
[ "$RC" -eq 0 ] || fail "bootstrap.sh --repo $REPO --check exit $RC: the read-back differs or could not be made (see its message above)"
BOOTED=yes

step 3 "Install the plugin for this clone (project scope)"
# The ids passed below are checked by the regexes above; whether the claude CLI accepts '--'
# before a positional argument is not verified, so none is passed.
show_cmd claude plugin install "$PLUG" --scope project
if ! claude plugin install "$PLUG" --scope project; then
  say "the install failed (expected in a clone Claude Code has not trusted yet); adding the marketplace at the pin"
  show_cmd claude plugin marketplace add "$MREPO#$REF" --scope project
  claude plugin marketplace add "$MREPO#$REF" --scope project || fail "claude plugin marketplace add failed"
  show_cmd claude plugin install "$PLUG" --scope project
  claude plugin install "$PLUG" --scope project || fail "claude plugin install failed after the marketplace add"
fi
INSTALLED=yes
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
SETTLED=yes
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
# Which commit was installed for this clone? Best effort, never a failure (observed format,
# Claude Code 2.1.331: .plugins[<id>] = [{scope, version, gitCommitSha, projectPath}]).
say "$RISK."
REC="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json"
FOUND=""
if [ -f "$REC" ]; then
  while IFS="$(printf '\t')" read -r pp sha; do
    [ -n "$pp" ] && [ -d "$pp" ] || continue
    [ "$(cd "$pp" && pwd -P)" = "$CLONE" ] && FOUND=$sha
  done < <(jq -r --arg id "$PLUG" '.plugins[$id] | if type == "array" then .[] elif type == "object" then . else empty end
    | select(type == "object") | [(.projectPath // "" | tostring), (.gitCommitSha // "" | tostring)] | @tsv' "$REC" 2>/dev/null)
fi
if [ -z "$FOUND" ]; then
  say "the install record check could not be made: no entry for $CLONE under $PLUG in $REC"
elif [ "$FOUND" = "$REF" ]; then
  say "the install record shows $PLUG installed at the pin $REF"
else
  say "WARNING: $PLUG was installed for this clone at $FOUND, not at the pin $REF (a $MKT marketplace already known on this machine at another ref). Fix: claude plugin marketplace update $MKT, or claude plugin marketplace remove $MKT then claude plugin marketplace add $MREPO#$REF --scope project, then claude plugin update $PLUG --scope project (dev-brain README, \"Bumping the pin\")."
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
