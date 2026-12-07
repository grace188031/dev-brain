#!/usr/bin/env bash
# new-app.sh <owner/name> --template <owner/name> [--dir <parent dir>] [--public]
#            [--dry-run] [--allow-other-marketplace] [--run-init]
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
#      under extraKnownMarketplaces nor built into Claude Code (the names in
#      PI_BUILTIN_MKTS, scripts/lib/plugin-install.sh) gives a one-line
#      WARNING naming the key.
#      The marketplace repo must be this checkout's `origin` (https and ssh
#      forms compared as <owner/name>; userinfo such as
#      x-access-token:<token>@ is stripped from the authority before the
#      compare; the origin URL itself is never printed, only its
#      <owner/name> or "unreadable"): on a mismatch a WARNING names both and
#      the run stops, unless --allow-other-marketplace.
#      Then the template's version: when the commit has a tracked regular file
#      TEMPLATE_VERSION at its root (read from HEAD, never the working tree, at
#      most 64 bytes) whose whole content is X.Y.Z (each part 1-9 ASCII digits,
#      no leading zero unless the part is 0; release_tag.py's "plain" kind) and
#      at most one trailing newline, one line names that version; no such file:
#      one line saying the template declares no version; anything else (another
#      shape, a symlink, a directory, a larger file): one line saying it could
#      not be read as a version, its content never printed. Never a failure;
#      repeated in the closing lines.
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
#      projectPath}, as seen on Claude Code 2.1.331), best effort: every entry
#      for this clone's path and every user-level one is listed (scope, short
#      commit) with a WARNING unless a scope "project" entry exists and all of
#      them are at the pin; a note when there is no entry; never a failure.
#   4. This checkout's scripts/ci/sync-brain.sh --check --root <clone>. A
#      WARNING when this checkout is not at the clone's pin (the check then
#      compares against another template). Drift (exit 1) or an error (2, 3,
#      4) fails the run, naming the code.
#   5. Only with --run-init: the template's init script, scripts/init-app.sh
#      (it renames things and removes template-only content). It is code from
#      the new repository, so it runs only on request, once, as `bash
#      scripts/init-app.sh` (never sourced, never through its shebang or exec
#      bit) from the clone's root with stdin from /dev/null, its output shown
#      with control characters removed. It is not run, and is left for you with
#      the reason, when it is a symlink, not tracked at HEAD (or not a regular
#      file there), or the clone's working tree is not clean at that moment.
#      Its non-zero exit stops the run (exit 1, the usual recovery). After it,
#      the number of `git status --short` lines is printed: its changes are
#      uncommitted and yours to review and commit; the script never commits or
#      pushes them (a WARNING if HEAD moved). No init script: one line saying
#      so. With --run-init the steps are numbered out of 6, Done being 6.
#   5. (6 with --run-init) The closing lines: where the clone is, the
#      template's version, trust the folder in Claude Code, and what is left to
#      do by hand (repository variables and secrets; without --run-init, the
#      template's scripts/init-app.sh when it has a tracked regular one, as the
#      command to run from the clone after reading it). A WARNING when the
#      clone's committed scripts/release/release.config.json (read with jq; a
#      file that is absent or not JSON is skipped) has a top-level `template`
#      key, unless the init script ran and the key is gone from the working
#      tree file afterwards: release_tag.py refuses in an app until the key is
#      removed, so remove it, the series from GUARD_RELEASE_TAG_ERE in
#      .claude/guard.conf and from releaseTagPatterns in
#      plan_sync/board.config.json, in a PR. The script names those places,
#      never a value from them, and never edits them.
#
# --dry-run prints every command without running any write (the step-0 reads
# still run), the init step when --run-init, and what would be reported.
# --allow-other-marketplace goes on (with the WARNING) when the clone's
# marketplace repo is not this checkout's origin. --run-init runs the
# template's init script (step 5). --help prints this header.
# Values read from the clone (file contents, JSON values, file names) are
# never printed raw: a version only in the X.Y.Z shape, the rest not at all.
# Exit 0 = done; 1 = a step failed or a difference was found (the target
# directory or the repository already existing included); 2 = usage, a
# missing tool, or a dev-brain checkout without the bootstrap script.
# A stop prints what is actually done (repository created, clone present and
# with a commit, bootstrap applied, plugin installed, settings.json settled,
# sync check passed)
# and the commands for the rest from that state. A re-run after a failure
# never destroys anything: it stops at step 0 and prints those commands.
# Bash 3.2 + jq; BSD or GNU tools.
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd -P)
PLUGIN=$(cd "$HERE/.." && pwd -P)
SYNC="$PLUGIN/scripts/ci/sync-brain.sh"
BOOT="$PLUGIN/template/.github/scripts/bootstrap.sh"
LIB="$HERE/lib/plugin-install.sh"
TRIES=10
SLEEP=${NEW_APP_RETRY_SLEEP:-3}

say() { printf 'new-app: %s\n' "$*"; }
usage() {
  say "$*" >&2
  say "usage: new-app.sh <owner/name> --template <owner/name> [--dir <parent dir>] [--public] [--dry-run] [--allow-other-marketplace] [--run-init]  (--help for more)" >&2
  say "  <owner/name>: letters, digits, '_', '-' and (not first) '.'; a name starting with '.' is refused." >&2
  say "  The repository is private unless --public: on a GitHub Free account a private repository cannot have" >&2
  say "  branch protection, rulesets or auto-merge, so the bootstrap step (2) stops there with exit 2." >&2
  exit 2
}

REPO=""; TEMPLATE=${DEV_BRAIN_APP_TEMPLATE:-}; PARENT=$PWD; DRY=no; OTHER_MKT=no; VIS=--private; RUN_INIT=no
while [ $# -gt 0 ]; do
  case $1 in
    -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    --dry-run) DRY=yes; shift ;;
    --public) VIS=--public; shift ;;
    --allow-other-marketplace) OTHER_MKT=yes; shift ;;
    --run-init) RUN_INIT=yes; shift ;;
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
# The pin, install and restore logic shared with update-plugin.sh.
[ -f "$LIB" ] || { say "$LIB is missing: this dev-brain checkout is incomplete" >&2; exit 2; }
# shellcheck source=lib/plugin-install.sh
. "$LIB"
PARENT=$(cd "$PARENT" && pwd -P)
NAME=${REPO#*/}
CLONE="$PARENT/$NAME"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/new-app.XXXXXX") || { say "mktemp failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT

# Known once step 1 reads the clone's settings.json; placeholders until then.
PLUG="<plugin>@<marketplace>"; MKT="<marketplace>"; MREPO="<repo>"; REF="<ref>"
CUR=0
TOTAL=5; [ "$RUN_INIT" = yes ] && TOTAL=6
INIT=scripts/init-app.sh
# Known once the clone has a commit: the version line, the init script's state at HEAD
# (unknown | none | regular | symlink | untracked | other), and why it is left for you.
TVER_MSG=""; INIT_AT=unknown; INIT_LEFT=""
RISK='UNVERIFIED: when a marketplace of this name is already known on this machine at another ref, the first install may come from that ref, not the pin'

# q <word>: as typed in a shell; a <placeholder> stays readable.
q() { case $1 in *[!A-Za-z0-9_./:@#=+,%-]*) case $1 in *'<'*'>'*) printf '%s' "$1" ;; *) printf '%q' "$1" ;; esac ;; *) printf '%s' "$1" ;; esac; }
# show_cmd <args...>: the command line, quoted as a shell would need it.
show_cmd() { local a out=""; for a in "$@"; do out="$out $(q "$a")"; done; printf '  $%s\n' "$out"; }
# What is actually done, so a stop prints the recovery from the real state, never from a
# step number: the repository created, the clone present, the clone has a commit, the
# bootstrap applied and checked, the plugin installed, settings.json settled against HEAD.
CREATED=no; CLONED=no; COMMITTED=no; BOOTED=no; INSTALLED=no; SETTLED=no; SYNCED=no; INITED=no
# state_done: one line naming what is done.
state_done() {
  local d=""
  [ "$CREATED" = yes ] && d="$d; repository $REPO created"
  [ "$CLONED" = yes ] && d="$d; cloned at $CLONE"
  [ "$CLONED" = yes ] && [ "$COMMITTED" = no ] && d="$d (no commit yet)"
  [ "$BOOTED" = yes ] && d="$d; bootstrap applied and checked"
  [ "$INSTALLED" = yes ] && d="$d; plugin $PLUG installed"
  [ "$SETTLED" = yes ] && d="$d; .claude/settings.json equal to the committed file"
  [ "$SYNCED" = yes ] && d="$d; sync-brain check passed"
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
  [ "$SYNCED" = yes ] || show_cmd bash "$SYNC" --check --root "$CLONE"
  if [ "$RUN_INIT" = yes ] && [ "$INITED" = no ]; then
    case $INIT_AT in
      unknown) printf '    then (--run-init), when the template has a tracked, regular %s and the clone is clean;\n' "$INIT"
               printf '    it comes from the template: read it first:\n'
               show_cmd bash "$INIT" ;;
      regular) if [ "$CUR" = 5 ]; then
                 printf '    then the template'"'"'s init script, which stopped part-way: review its changes (git status,\n'
                 printf '    git diff) and the script itself before running it again:\n'
               else
                 printf '    then the template'"'"'s init script (it comes from the template: read it first):\n'
               fi
               show_cmd bash "$INIT" ;;
      symlink|untracked|other) printf '    (--run-init: %s, so it would not be run)\n' "$(init_reason "$INIT_AT")" ;;
    esac
  fi
  closing_lines
}
closing_lines() {
  printf '  Then open Claude Code in %s and trust the folder.\n' "$CLONE"
  printf '  Left for you (dev-brain README, "New consumer bootstrap", step 4): the repository\n'
  printf '  variables (gh variable set <NAME> --body <value>) and secrets the template workflows read.\n'
  if [ -n "$INIT_LEFT" ]; then
    printf '  Left for you: %s\n' "$INIT_LEFT"
    [ "$INIT_AT" = regular ] && show_cmd bash "$INIT"
  elif [ "$INIT_AT" = unknown ] && [ "$RUN_INIT" = no ]; then
    printf '  Left for you, if the template ships %s: it comes from the template; read it first, then\n' "$INIT"
    if [ "$DRY" = yes ]; then printf '  run it from the clone (--run-init runs it as step 5 instead):\n'; else printf '  run it from the clone:\n'; fi
    show_cmd bash "$INIT"
  fi
  printf '  %s (see the install record line of step 3).\n' "$RISK"
}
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
step() { CUR=$1; printf '\n[%s/%s] %s\n' "$1" "$TOTAL" "$2"; }

# tree_entry <path>: "<mode> <type>" of <path> at HEAD, or empty when HEAD has no such entry.
# The name is compared whole (-z; never printed).
tree_entry() {
  local e
  e=$(git ls-tree -z HEAD -- "$1" 2>/dev/null | tr '\0' '\n' | awk -F '\t' -v p="$1" '$2 == p { print $1; exit }')
  [ -n "$e" ] && printf '%s %s' "${e%% *}" "$(awk '{ print $2 }' <<< "$e")"
}
# template_version: TVER_MSG, from HEAD's TEMPLATE_VERSION (the "plain" kind of
# release_tag.py). The content is printed only once it has the X.Y.Z shape.
template_version() {
  local e oid size c re='^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$'
  local bad="the template's TEMPLATE_VERSION could not be read as a version (not X.Y.Z with at most one trailing newline, a symlink, not a regular file, or over 64 bytes; its content is not printed)"
  e=$(tree_entry TEMPLATE_VERSION)
  if [ -z "$e" ]; then TVER_MSG="the template declares no version (no TEMPLATE_VERSION file at the root of its commit)"; return 0; fi
  TVER_MSG=$bad
  case $e in "100644 blob"|"100755 blob") ;; *) return 0 ;; esac
  oid=$(git rev-parse -q --verify "HEAD:TEMPLATE_VERSION" 2>/dev/null) || return 0
  size=$(git cat-file -s "$oid" 2>/dev/null) || return 0
  case $size in ''|*[!0-9]*) return 0 ;; esac
  [ "$size" -le 64 ] || return 0
  c=$(git cat-file blob "$oid" 2>/dev/null; printf x) || return 0
  c=${c%x}
  case $c in *[!0123456789.$'\n']*) return 0 ;; esac
  # Only ASCII digits, dots and newlines are left, so the length is the byte count: a NUL
  # byte (dropped by the shell) makes it differ from the size.
  [ "${#c}" -eq "$size" ] || return 0
  c=${c%$'\n'}
  case $c in *$'\n'*) return 0 ;; esac
  [[ $c =~ $re ]] || return 0
  TVER_MSG="the new app was created from the template at version $c (TEMPLATE_VERSION)"
}
# init_at: the init script's state at HEAD: none | regular | symlink | untracked | other.
init_at() {
  local e
  e=$(tree_entry "$INIT")
  case $e in
    "100644 blob"|"100755 blob") printf regular ;;
    "120000 blob") printf symlink ;;
    '') if [ -e "$INIT" ] || [ -L "$INIT" ]; then printf untracked; else printf none; fi ;;
    *) printf other ;;
  esac
}
# init_reason <state>: why the init script is not offered or not run.
init_reason() {
  case $1 in
    symlink) printf '%s is a symlink in the template' "$INIT" ;;
    untracked) printf '%s in the clone is not tracked at HEAD (not from the template'"'"'s commit)' "$INIT" ;;
    other) printf '%s is not a regular file at HEAD' "$INIT" ;;
  esac
}
# template_block <committed|worktree>: 0 when the release config has a top-level `template`
# key. Absent or not JSON: 1, silently. jq decides; no value is ever read out.
template_block() {
  local f=scripts/release/release.config.json
  if [ "$1" = committed ]; then
    git show "HEAD:$f" 2>/dev/null | jq -e 'type == "object" and has("template")' >/dev/null 2>&1
  else
    [ -f "$f" ] && [ ! -L "$f" ] || return 1
    jq -e 'type == "object" and has("template")' "$f" >/dev/null 2>&1
  fi
}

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
  printf '  Would be reported once the clone has a commit: the template'"'"'s version (its TEMPLATE_VERSION\n'
  # shellcheck disable=SC2016  # the backticks are literal text
  printf '  file), and a WARNING if it carries a release `template` block in scripts/release/release.config.json.\n'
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
template_version
say "$TVER_MSG"
INIT_AT=$(init_at)
TPL_BLOCK=no; template_block committed && TPL_BLOCK=yes
case $INIT_AT:$RUN_INIT in
  regular:no) INIT_LEFT="the template ships $INIT (it renames things and removes template-only content). It comes from the template: read it first, then run it from the clone:" ;;
  symlink:no|untracked:no|other:no) INIT_LEFT="$(init_reason "$INIT_AT"); it is not offered to run." ;;
esac

# The pin, from the COMMITTED settings, each field read on its own (never joined and re-split).
S=.claude/settings.json
HEAD_S=$(git show "HEAD:$S" 2>/dev/null) || pin_fail "the clone has no committed $S"
pi_read_pin "$HEAD_S" "the committed $S" || pin_fail "$PIN_ERR"
pi_warn_plugins
MKT=$PIN_MKT; SREPO=$PIN_REPO; SREF=$PIN_REF; PLUGS=$PIN_PLUG
PLUG=$PLUGS; MREPO=$SREPO; REF=$SREF
say "the clone pins $MREPO at $REF; plugin $PLUG"
# The marketplace must be the repository this checkout is a clone of.
# The origin URL is never printed: it can carry a token in its userinfo, a query or a
# fragment. Only the <owner/name> parsed from it is shown, or "unreadable".
ORIGIN_URL=$(git -C "$PLUGIN" remote get-url origin 2>/dev/null) || ORIGIN_URL=""
ORIGIN=$(origin_slug "$ORIGIN_URL")
ORIGIN_SHOWN=$(pi_origin_shown "$ORIGIN_URL")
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
pi_install "$PLUG" "$MREPO" "$REF"
case $? in
  0) ;;
  1) fail "claude plugin marketplace add failed" ;;
  *) fail "claude plugin install failed after the marketplace add" ;;
esac
INSTALLED=yes
# Settle settings.json against HEAD: the committed file is the reviewed, locked one.
if git diff --quiet -- "$S" 2>/dev/null && [ -f "$S" ]; then
  say "$S is unchanged"
else
  printf '%s\n' "$HEAD_S" > "$TMP/head-settings.json"
  case $(pi_settings_class "$TMP/head-settings.json" "$S") in
    same|reorder)
      git restore -- "$S" || fail "git restore $S failed"
      say "claude reordered the keys of $S (same content); restored the committed file" ;;
    autoupdate)
      git restore -- "$S" || fail "git restore $S failed"
      say "claude rewrote $S (key order and a dropped \"autoUpdate\": false, as Claude Code 2.1.331 does); restored the committed file" ;;
    *)
      git --no-pager diff -- "$S"
      fail "$S differs from the committed file beyond key order and autoUpdate (diff above); nothing was restored. Check it, then 'git restore $S' if the change is not wanted" ;;
  esac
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
printf '%s\n' "$LIST" | LC_ALL=C sed 's/^/  | /'
if [ "$RC" -ne 0 ]; then say "WARNING: claude plugin list exited $RC; confirm the install by hand"
elif ! grep -qF -- "$PLUG" <<< "$LIST" && ! grep -qF -- "${PLUG%@*}" <<< "$LIST"; then
  say "WARNING: claude plugin list does not name ${PLUG%@*}; confirm the install by hand"
fi
# Which commit was installed for this clone? Best effort, never a failure (observed format,
# Claude Code 2.1.331: .plugins[<id>] = [{scope, version, gitCommitSha, projectPath}]).
say "$RISK."
REC="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json"
pi_verify_record "$PLUG" "$CLONE" "" "$REF"
if [ "$PI_REC" = none ] || [ "$PI_REC" = unreadable ]; then
  say "the install record check could not be made: no entry for $CLONE under $PLUG in $REC"
  [ -z "$PI_REC_LINES" ] || printf '%s\n' "$PI_REC_LINES"
elif [ "$PI_REC" = ok ] && [ "$PI_REC_USER" != off ]; then
  say "the install record shows $PLUG installed at the pin $REF"
else
  say "the install record of $PLUG ($REC):"
  printf '%s\n' "$PI_REC_LINES"
  say "WARNING: not every install of $PLUG for this clone (listed above, user level included: which one Claude Code loads is not verified) is a project-scope install at the pin $REF (a $MKT marketplace already known on this machine at another ref?). Fix: claude plugin marketplace update $MKT, or claude plugin marketplace remove $MKT then claude plugin marketplace add $MREPO#$REF --scope project, then claude plugin update $PLUG --scope project (dev-brain README, \"Bumping the pin\")."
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
SYNCED=yes

INIT_CHANGES=""
if [ "$RUN_INIT" = yes ]; then
  step 5 "Run the template's init script ($INIT, --run-init)"
  INIT_AT=$(init_at)
  REASON=""
  case $INIT_AT in
    none) say "the template has no $INIT; nothing to run" ;;
    regular)
      if [ -L "$INIT" ] || [ ! -f "$INIT" ]; then REASON="$INIT in the working tree is not the regular file committed at HEAD"
      elif [ -n "$(git status --porcelain 2>/dev/null)" ]; then REASON="the clone's working tree is not clean at this point, so the init script's changes could not be told apart"
      fi ;;
    *) REASON=$(init_reason "$INIT_AT") ;;
  esac
  if [ -n "$REASON" ]; then
    say "not run: $REASON"
    INIT_LEFT="$INIT was not run: $REASON."
    [ "$INIT_AT" = regular ] && INIT_LEFT="$INIT_LEFT Check the tree, read the script (it comes from the template), then run it from the clone yourself if it is wanted:"
    INITED=refused
  elif [ "$INIT_AT" = regular ]; then
    HEAD0=$(git rev-parse HEAD)
    show_cmd bash "$INIT"
    # Run by bash (never sourced, never through its shebang or exec bit), from the clone's root,
    # stdin from /dev/null; its output with control characters other than tab and newline removed.
    bash "$INIT" < /dev/null 2>&1 | LC_ALL=C tr -d '\000-\010\013-\037\177' | LC_ALL=C sed 's/^/  | /'
    RC=${PIPESTATUS[0]}
    [ "$RC" -eq 0 ] || fail "the template's init script ($INIT) exit $RC (see its output above); its changes so far are uncommitted in the clone"
    INITED=yes
    N=$(git status --short 2>/dev/null | wc -l | tr -d ' ')
    INIT_CHANGES="the init script's changes: $N line(s) in git status --short. They are uncommitted: review and commit them yourself (this script never commits or pushes them)."
    [ "$(git rev-parse HEAD)" = "$HEAD0" ] || say "WARNING: HEAD moved while the init script ran (it made a commit); check git log before pushing"
  fi
fi

step "$TOTAL" "Done"
say "the new app is at $CLONE"
say "$TVER_MSG"
[ -z "$INIT_CHANGES" ] || say "$INIT_CHANGES"
if [ "$TPL_BLOCK" = yes ]; then
  if [ "$INITED" = yes ] && ! template_block worktree; then
    say "the init script removed the release \`template\` key from scripts/release/release.config.json (uncommitted)"
  else
    say "WARNING: the new app inherited the template's release \`template\` block (scripts/release/release.config.json); the release tagger (release_tag.py) refuses in an app until it is removed. In a PR, remove: the \`template\` key from scripts/release/release.config.json; the series name from GUARD_RELEASE_TAG_ERE in .claude/guard.conf; its <series>-v* pattern from releaseTagPatterns in plan_sync/board.config.json. This script does not edit those files."
  fi
fi
closing_lines
exit 0
