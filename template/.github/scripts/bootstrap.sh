#!/usr/bin/env bash
# .github/scripts/bootstrap.sh [--check] [--repo OWNER/NAME] [--force-protection]
#
# Shipped by the dev-brain plugin (template/.github/scripts/bootstrap.sh) and
# refreshed by its scripts/ci/sync-brain.sh, byte-identical (no keep blocks):
# a project's own values come from the files named below, never from edits here.
#
# Sets up the GitHub side of a consumer repository: what "Use this template"
# (or a first sync) does not copy (dev-brain README, "New consumer bootstrap").
# The USER runs it from a plain terminal at the repository root with their own
# `gh` session (repository admin):
#   bash .github/scripts/bootstrap.sh --check     # read-back only, no change
#   bash .github/scripts/bootstrap.sh             # apply, then read back
# --repo OWNER/NAME names the repository (exactly OWNER/NAME, no `..`). Without
# it the repository is what `gh repo view` resolves, printed first; in apply
# mode that must equal the `origin` remote's OWNER/NAME (on a fork gh can
# resolve the parent), else the script stops and asks for --repo.
# Claude never runs it in apply mode, and it never logs in.
#
#   1. The default branch is GUARD_DEFAULT_BRANCH (main); the repository allows
#      auto-merge and deletes head branches on merge.
#   2. GUARD_INTEGRATION_BRANCH (staging) exists, created from the default branch
#      when it is missing (an existing one is left as it is).
#   3. Both branches are protected: every GUARD_EXPECTED_ROW name is a required
#      check pinned to GitHub Actions (app_id 15368), strict (up to date with the
#      base), administrators included, a pull request required (0 approvals), no
#      force pushes, no deletions. The PUT replaces the whole protection, so
#      apply first reads each branch's current protection and STOPS (exit 2, no
#      write) when it is stricter than that baseline (more approvals, code-owner
#      or last-push reviews, dismiss-stale, dismissal or push restrictions,
#      required checks not in guard.conf (named in `checks` or in the legacy
#      `contexts` list a GET also returns), signed commits, linear history,
#      conversation resolution, a locked branch, blocked creations), naming
#      each setting. --force-protection replaces it with the baseline anyway.
#      --check reports such settings as `info` lines, not FAIL: the read-back
#      requires at least the baseline.
#   4. The review label GUARD_REVIEW_LABEL (security-reviewed) exists.
#   5. A tag ruleset "release tags" is active with no bypass actors and restricts
#      update, deletion and force push on refs/tags/<pattern> for every
#      `releaseTagPatterns` entry of plan_sync/board.config.json (for example
#      frontend-v*, backend-v*): what the plugin's release_tag.py requires
#      before it tags. Two or more repository tag rulesets of that name are an
#      error (apply stops before any write; --check reports a FAIL line). The
#      PUT replaces an existing ruleset whole, so a STRICTER one (include
#      patterns not in releaseTagPatterns, rules beyond update/deletion/
#      non_fast_forward, other conditions) stops apply like stricter branch
#      protection (--force-protection replaces it; --check reports `info`);
#      a weaker one (bypass actors, a missing rule, evaluate mode) is updated.
#   6. Every item is read back from the API and printed.
#
# Idempotent: a second run changes nothing and prints the same read-backs.
# --check makes no change: it only reads back and compares, exit 1 on a difference.
# The values come from .claude/guard.conf (parsed, never sourced) and
# plan_sync/board.config.json, so a project that changes them changes this too.
# The branch names and the label are validated before any gh call (a
# conservative ref-name charset; a label with no whitespace, no control
# character and no leading `-`), so none can parse as a gh flag or glob.
# Legal GitHub names this script REFUSES (set them up by hand instead): a
# branch with a character outside A-Za-z0-9._/- (for example `+`, `@`, `#`
# or non-ASCII), a leading `.` or `-`, a component starting with `.`, a
# `.lock` suffix, a last segment `protection` (the REST path would read as
# the protection endpoint); a GUARD_EXPECTED_ROW that is not `workflow|name`
# with a non-empty name; an empty release tag pattern; a repository named
# `.` or `..`; a label with a space (for example "security reviewed") or a
# leading `-`; a repository owner that starts with `.`, `_` or `-`; a release
# tag pattern with a character outside A-Za-z0-9._/-*. Label names are
# compared case-insensitively, as GitHub does.
# Needs bash 3.2+, gh (authenticated), jq, git. Exit 0 = all as expected; 1 = a
# read-back differs; 2 = usage, a missing prerequisite, a bad value, a failed
# read other than "absent" (HTTP 404), a failed write, stricter protection
# without --force-protection, or a malformed board config.
# Self-test: .github/scripts/tests/test-bootstrap.sh (a stub gh, no network).
set -euo pipefail

ACTIONS_APP_ID=15368
RULESET_NAME="release tags"
CHECK=no
REPO=""
FORCE_PROTECTION=no
while [ $# -gt 0 ]; do
  case $1 in
    --check) CHECK=yes; shift ;;
    --force-protection) FORCE_PROTECTION=yes; shift ;;
    --repo) [ $# -ge 2 ] || { echo "bootstrap: --repo needs OWNER/NAME" >&2; exit 2; }; REPO=$2; shift 2 ;;
    -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    *) echo "bootstrap: unknown option $1" >&2; exit 2 ;;
  esac
done

die() { echo "bootstrap: $*" >&2; exit 2; }

for t in gh jq git; do
  command -v "$t" >/dev/null 2>&1 || die "$t is required"
done
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || die "run inside the repository"
CONF="$ROOT/.claude/guard.conf"
BOARD="$ROOT/plan_sync/board.config.json"
[ -f "$CONF" ] || die "no $CONF"
[ -f "$BOARD" ] || die "no $BOARD"

# conf_values KEY: every value of KEY in guard.conf, one per line, quotes removed.
# The SAME parse as the hooks' guard_conf_all (dev-brain hooks/lib/guard.sh) and
# plan-lint-ci.sh: leading blanks, blanks around `=`, a `# comment` after a
# quoted value, trailing blanks and a CR all go. Keep the three in step: a value
# the hooks read differently from this script means protection for other names.
conf_values() {
  sed -nE "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$CONF" \
    | sed -E "s/^'(.*)'[[:space:]]*(#.*)?\$/\1/; s/^\"(.*)\"[[:space:]]*(#.*)?\$/\1/; s/[[:space:]]+\$//"
}
conf_one() { conf_values "$1" | tail -n 1; }

# valid_branch <name>: a conservative ref name (letters, digits, . _ / -), with
# no leading `-` or `/`, no `..`, `//`, `@{`, no trailing `/` or `.`, no `.lock`
# suffix. Anything else (whitespace, glob characters, quotes) is refused.
valid_branch() {
  case $1 in
    ''|-*|/*|*/|*.|*..*|*//*|*.lock|*/.*|.*) return 1 ;;
    # The REST path branches/<name>/protection would read <a>/protection as the
    # protection endpoint of <a>, so a last segment `protection` is refused.
    protection|*/protection) return 1 ;;
    *[!A-Za-z0-9._/-]*) return 1 ;;
  esac
  return 0
}

DEFAULT_BRANCH=$(conf_one GUARD_DEFAULT_BRANCH); DEFAULT_BRANCH=${DEFAULT_BRANCH:-main}
INTEGRATION_BRANCH=$(conf_one GUARD_INTEGRATION_BRANCH)
LABEL=$(conf_one GUARD_REVIEW_LABEL); LABEL=${LABEL:-security-reviewed}
valid_branch "$DEFAULT_BRANCH" || die "GUARD_DEFAULT_BRANCH in $CONF is not a plain branch name: '$DEFAULT_BRANCH'"
if [ -n "$INTEGRATION_BRANCH" ]; then
  valid_branch "$INTEGRATION_BRANCH" || die "GUARD_INTEGRATION_BRANCH in $CONF is not a plain branch name: '$INTEGRATION_BRANCH'"
fi
# The label is passed to gh after `--` where gh allows it, and validated so it
# can never read as a flag: not empty, no leading `-`, no whitespace, no
# control character.
case $LABEL in
  ''|-*|*[[:space:]]*|*[[:cntrl:]]*) die "GUARD_REVIEW_LABEL in $CONF must be one word with no leading '-' or control character: '$LABEL'" ;;
esac
# The required check is the name half of each `workflow|name` row.
# Every row is `workflow|name` with a non-empty name; an empty or name-less row
# would send an empty required check.
# (Read line by line from the parse itself: a command substitution would drop a
# trailing empty row.)
while IFS= read -r row; do
  name=${row#*|}
  case $row in *'|'*) ;; *) die "GUARD_EXPECTED_ROW in $CONF must be 'workflow|check name' (got '$row')" ;; esac
  [ -n "$(printf '%s' "$name" | tr -d '[:space:]')" ] || die "GUARD_EXPECTED_ROW in $CONF has no check name after '|' (got '$row')"
done < <(conf_values GUARD_EXPECTED_ROW)
CHECKS_JSON=$(conf_values GUARD_EXPECTED_ROW | sed 's/^[^|]*|//' | jq -R . | jq -sc 'unique')
[ "$(jq length <<< "$CHECKS_JSON")" -gt 0 ] || die "no GUARD_EXPECTED_ROW in $CONF"
# releaseTagPatterns: an array of strings, each a plain tag pattern (letters,
# digits, . _ - / and the `*` wildcard; no leading `-` or `/`, no `..`).
TAG_PATTERNS=$(jq -er '(.releaseTagPatterns // []) as $p
  | if ($p | type) == "array" and all($p[]; type == "string" and length > 0) then $p[] else error("not an array of non-empty strings") end' "$BOARD" 2>&1) \
  || case $? in 4) TAG_PATTERNS="" ;; *) die "releaseTagPatterns in $BOARD must be an array of non-empty strings (or $BOARD is not valid JSON): $TAG_PATTERNS" ;; esac
if [ -n "$TAG_PATTERNS" ]; then
  while IFS= read -r t; do
    case $t in
      ''|-*|/*|*..*|*[!A-Za-z0-9._/*-]*) die "releaseTagPatterns in $BOARD: '$t' is not a plain tag pattern (letters, digits, . _ - / and *)" ;;
    esac
  done <<< "$TAG_PATTERNS"
fi
TAG_INCLUDE_JSON=$(jq -c '[(.releaseTagPatterns // [])[] | "refs/tags/" + .] | unique' "$BOARD") \
  || die "cannot read releaseTagPatterns from $BOARD"
# An array, iterated quoted: no word splitting, no globbing.
BRANCHES=("$DEFAULT_BRANCH")
if [ -n "$INTEGRATION_BRANCH" ] && [ "$INTEGRATION_BRANCH" != "$DEFAULT_BRANCH" ]; then
  BRANCHES=("$DEFAULT_BRANCH" "$INTEGRATION_BRANCH")
fi

# valid_repo <owner/name>: exactly OWNER/NAME, nothing that walks the API path.
REPO_RE='^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9._-]+$'
valid_repo() {
  [[ $1 =~ $REPO_RE ]] || return 1
  case $1 in *..*) return 1 ;; esac
  case ${1#*/} in .|..) return 1 ;; esac
}
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
# origin_repo: OWNER/NAME of the origin remote (https, ssh or scp form), or nothing.
origin_repo() {
  local u name rest
  u=$(git -C "$ROOT" remote get-url origin 2>/dev/null) || return 0
  u=${u%/}; u=${u%.git}
  name=${u##*/}; rest=${u%/*}; rest=${rest##*[/:]}
  if [ -n "$rest" ] && [ -n "$name" ]; then printf '%s/%s\n' "$rest" "$name"; fi
}
if [ -n "$REPO" ]; then
  valid_repo "$REPO" || die "--repo must be exactly OWNER/NAME (got '$REPO')"
else
  REPO=$(gh repo view --json nameWithOwner --jq .nameWithOwner) || die "cannot resolve the repository; pass --repo OWNER/NAME"
  valid_repo "$REPO" || die "gh resolved an unexpected repository name '$REPO'; pass --repo OWNER/NAME"
  echo "bootstrap: no --repo; gh resolved $REPO"
  if [ "$CHECK" = no ]; then
    ORIGIN=$(origin_repo)
    [ -n "$ORIGIN" ] || die "no origin remote to compare $REPO with; pass --repo OWNER/NAME"
    [ "$(lower "$ORIGIN")" = "$(lower "$REPO")" ] \
      || die "gh resolved $REPO but origin is $ORIGIN (a fork resolves its parent); pass --repo OWNER/NAME. Nothing was changed"
  fi
fi

echo "bootstrap: repository $REPO ($([ "$CHECK" = yes ] && echo 'check only' || echo apply))"
echo "bootstrap: branches: ${BRANCHES[*]}; label: $LABEL"
echo "bootstrap: required checks: $(jq -r 'join(", ")' <<< "$CHECKS_JSON")"
echo "bootstrap: release tags: $(jq -r 'if length == 0 then "(none)" else join(", ") end' <<< "$TAG_INCLUDE_JSON")"

# gh_read <path> [gh api args...]: a read through `gh api`. Prints the response
# and returns 0; returns 1 on HTTP 404 only; on any other failure (auth, rate
# limit, 5xx, network) prints gh's error and returns 2, so the caller stops
# instead of taking an unknown state for "absent". gh prints an HTTP error's
# JSON body on STDOUT and exits non-zero, so the exit status decides, never
# "the output is non-empty" (app-template PR #1). The answer is matched from
# a variable, never through a pipe into `grep -q` (under pipefail an early
# match can kill the writer and turn a 404 into "failed").
gh_read() {
  local out err all rc=0
  err=$(mktemp "${TMPDIR:-/tmp}/bootstrap-gh.XXXXXX")
  out=$(gh api "$@" 2>"$err") || rc=$?
  if [ "$rc" -eq 0 ]; then
    rm -f "$err"; printf '%s\n' "$out"; return 0
  fi
  all=$(printf '%s\n' "$out"; cat "$err")
  rm -f "$err"
  if grep -Eq '"status": *"404"|HTTP 404' <<< "$all"; then
    return 1
  fi
  echo "bootstrap: gh api $1 failed (exit $rc): $(printf '%s' "$all" | head -c 800 | tr '\n' ' ')" >&2
  return 2
}

# gh_write <what> <gh args...>: a write; any failure stops the script with exit
# 2 (exit 1 means "a read-back differs", never "a write failed"). stdin is
# passed through (for `--input -`).
gh_write() {
  local what=$1; shift
  gh "$@" >/dev/null || die "$what failed; stopped (later steps were not run). Fix the cause and run again: the script is idempotent"
}

# branch_sha <branch>: prints the branch's commit SHA and returns 0; returns 1
# when the branch does not exist (404); 2 on any other failure or an answer
# that is not exactly one 40-hex SHA.
branch_sha() {
  local sha rc=0
  sha=$(gh_read "repos/$REPO/branches/$1" --jq .commit.sha) || rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  case $sha in
    *[!0-9a-f]*|'') echo "bootstrap: branch $1: unexpected SHA from gh: $sha" >&2; return 2 ;;
  esac
  [ "${#sha}" -eq 40 ] || { echo "bootstrap: branch $1: unexpected SHA from gh: $sha" >&2; return 2; }
  printf '%s\n' "$sha"
}

# label_exists: 0 when GUARD_REVIEW_LABEL exists. GitHub label names are
# case-insensitive, so both sides are compared in lower case (an existing
# `Security-Reviewed` is the label; creating `security-reviewed` would fail).
# The list is read whole first (grep -q on a pipe can kill gh mid-write and
# pipefail would then call a present label missing); a failed listing stops
# the script.
label_exists() {
  local names
  names=$(gh label list --repo "$REPO" --limit 1000 --json name --jq '.[].name') || die "cannot list the labels of $REPO"
  grep -qxF -- "$(lower "$LABEL")" <<< "$(lower "$names")"
}

protection_body() {
  jq -n --argjson checks "$CHECKS_JSON" --argjson app "$ACTIONS_APP_ID" '{
    required_status_checks: {strict: true, checks: [$checks[] | {context: ., app_id: $app}]},
    enforce_admins: true,
    required_pull_request_reviews: {required_approving_review_count: 0},
    restrictions: null,
    allow_force_pushes: false,
    allow_deletions: false
  }'
}

# stricter_settings <protection JSON>: one line per setting of an existing
# protection that is stricter than protection_body (which the PUT would put in
# its place); nothing when it is equal or looser.
stricter_settings() {
  jq -r --argjson want "$CHECKS_JSON" '
    (.required_pull_request_reviews // {}) as $r |
    (if ($r.required_approving_review_count // 0) > 0 then "required approving reviews: \($r.required_approving_review_count) (baseline 0)" else empty end),
    (if $r.require_code_owner_reviews == true then "code-owner reviews required" else empty end),
    (if $r.dismiss_stale_reviews == true then "stale reviews dismissed on push" else empty end),
    (if $r.require_last_push_approval == true then "approval of the last push required" else empty end),
    (if ((($r.dismissal_restrictions // {}) | ((.users // []) + (.teams // []) + (.apps // []))) | length) > 0 then "review dismissal restricted" else empty end),
    (if (.restrictions // null) != null then "push restricted to named users, teams or apps" else empty end),
    (([.required_status_checks.checks[]?.context] + (.required_status_checks.contexts // []) | unique) - $want
      | if length > 0 then "required checks not in guard.conf: \(join(", "))" else empty end),
    (if .required_signatures.enabled == true then "signed commits required" else empty end),
    (if .required_linear_history.enabled == true then "linear history required" else empty end),
    (if .required_conversation_resolution.enabled == true then "conversation resolution required" else empty end),
    (if .lock_branch.enabled == true then "branch locked (read-only)" else empty end),
    (if .block_creations.enabled == true then "branch creation blocked" else empty end)
  ' <<< "$1"
}

# ruleset_stricter <ruleset JSON>: one line per part of an existing tag ruleset
# beyond the baseline ruleset_body would put in its place (include patterns not
# in releaseTagPatterns, rules other than update/deletion/non_fast_forward,
# conditions other than ref_name); nothing when it is equal or weaker (bypass
# actors, a missing rule, evaluate mode: replacing those is tightening).
ruleset_stricter() {
  jq -r --argjson want "$TAG_INCLUDE_JSON" '
    (((.conditions.ref_name.include // []) | unique) - $want | if length > 0 then "include patterns not in releaseTagPatterns: \(join(", "))" else empty end),
    (([.rules[]?.type] | unique) - ["deletion", "non_fast_forward", "update"] | if length > 0 then "rules beyond the baseline: \(join(", "))" else empty end),
    ((.conditions // {}) | to_entries | map(select(.key != "ref_name" and .value != null and .value != {} and .value != [])) | map(.key)
      | if length > 0 then "conditions beyond ref_name: \(join(", "))" else empty end)
  ' <<< "$1"
}

ruleset_body() {
  jq -n --arg name "$RULESET_NAME" --argjson include "$TAG_INCLUDE_JSON" '{
    name: $name, target: "tag", enforcement: "active", bypass_actors: [],
    conditions: {ref_name: {include: $include, exclude: []}},
    rules: [{type: "update"}, {type: "deletion"}, {type: "non_fast_forward"}]
  }'
}

# ruleset_ids: the ids of this repository's own tag rulesets named
# RULESET_NAME, one per line, or nothing. Every page is read, and parent (org)
# rulesets are left out: an org ruleset of the same name cannot be updated
# through the repo path and must not pass the read-back for the repo. Returns
# 2 when the listing fails. More than one id is the caller's error to report.
ruleset_ids() {
  local listed id
  listed=$(gh_read "repos/$REPO/rulesets?includes_parents=false" --paginate \
    --jq ".[] | select(.target == \"tag\" and .name == \"$RULESET_NAME\" and (.source_type // \"Repository\") == \"Repository\") | .id") || return 2
  while IFS= read -r id; do
    case $id in ''|*[!0-9]*) ;; *) printf '%s\n' "$id" ;; esac
  done <<< "$listed"
}
count_lines() { if [ -z "$1" ]; then echo 0; else printf '%s\n' "$1" | wc -l | tr -d ' '; fi; }
join_ids() { printf '%s' "$1" | tr '\n' ',' | sed 's/,/, /g'; }

# ── Apply ────────────────────────────────────────────────────────────────────
if [ "$CHECK" = no ]; then
  rc=0; MAIN_SHA=$(branch_sha "$DEFAULT_BRANCH") || rc=$?
  case $rc in
    0) ;;
    1) die "$REPO has no branch $DEFAULT_BRANCH; push it first (git push -u origin $DEFAULT_BRANCH)" ;;
    *) die "cannot read branch $DEFAULT_BRANCH of $REPO; nothing was changed" ;;
  esac
  # The tag rulesets are read before the first write, so an ambiguous state
  # (two rulesets of the name) stops the script with nothing changed.
  RIDS=""
  if [ "$(jq length <<< "$TAG_INCLUDE_JSON")" -gt 0 ]; then
    RIDS=$(ruleset_ids) || die "cannot list the rulesets of $REPO; nothing was changed"
    if [ "$(count_lines "$RIDS")" -gt 1 ]; then
      die "$REPO has $(count_lines "$RIDS") repository tag rulesets named \"$RULESET_NAME\" (ids $(join_ids "$RIDS")); delete all but one in the console, then run again. Nothing was changed"
    fi
  fi

  # Each branch's current protection, read before the first write: a stricter
  # one is never lowered silently (the PUT replaces the whole object). The same
  # holds for the existing tag ruleset (the PUT replaces it too).
  STRICTER=""
  if [ -n "$RIDS" ]; then
    R=$(gh_read "repos/$REPO/rulesets/$RIDS") || die "cannot read ruleset $RIDS; nothing was changed"
    S=$(ruleset_stricter "$R") || die "cannot parse ruleset $RIDS; nothing was changed"
    if [ -n "$S" ]; then
      while IFS= read -r line; do STRICTER="$STRICTER  tag ruleset $RIDS: $line"$'\n'; done <<< "$S"
    fi
  fi
  for b in "${BRANCHES[@]}"; do
    rc=0; P=$(gh_read "repos/$REPO/branches/$b/protection") || rc=$?
    case $rc in
      0) ;;
      1) continue ;;
      *) die "cannot read the protection of $b; nothing was changed" ;;
    esac
    S=$(stricter_settings "$P") || die "cannot parse the protection of $b; nothing was changed"
    [ -n "$S" ] || continue
    while IFS= read -r line; do STRICTER="$STRICTER  $b: $line"$'\n'; done <<< "$S"
  done
  if [ -n "$STRICTER" ]; then
    if [ "$FORCE_PROTECTION" = yes ]; then
      for b in "${BRANCHES[@]}"; do
        case $STRICTER in *"  $b: "*) echo "bootstrap: --force-protection: replacing stricter protection on $b" ;; esac
      done
      case $STRICTER in *"  tag ruleset $RIDS: "*) echo "bootstrap: --force-protection: replacing the stricter tag ruleset $RIDS" ;; esac
      printf '%s' "$STRICTER"
    else
      printf 'bootstrap: the current protection or tag ruleset is STRICTER than the baseline this script writes:\n%s' "$STRICTER" >&2
      die "the PUT would lower it. Keep it (nothing was changed), or run again with --force-protection to replace it with the baseline"
    fi
  fi

  echo "bootstrap: [1] default branch $DEFAULT_BRANCH, auto-merge on, delete head branches on merge"
  gh_write "PATCH repos/$REPO" api -X PATCH "repos/$REPO" -f default_branch="$DEFAULT_BRANCH" \
    -F allow_auto_merge=true -F delete_branch_on_merge=true

  if [ -n "$INTEGRATION_BRANCH" ] && [ "$INTEGRATION_BRANCH" != "$DEFAULT_BRANCH" ]; then
    rc=0; branch_sha "$INTEGRATION_BRANCH" >/dev/null || rc=$?
    case $rc in
      0) echo "bootstrap: [2] $INTEGRATION_BRANCH exists; left as it is" ;;
      1) echo "bootstrap: [2] creating $INTEGRATION_BRANCH at $DEFAULT_BRANCH ($MAIN_SHA)"
         gh_write "creating branch $INTEGRATION_BRANCH" api -X POST "repos/$REPO/git/refs" \
           -f ref="refs/heads/$INTEGRATION_BRANCH" -f sha="$MAIN_SHA" ;;
      *) die "cannot read branch $INTEGRATION_BRANCH of $REPO" ;;
    esac
  fi

  for b in "${BRANCHES[@]}"; do
    echo "bootstrap: [3] protecting $b"
    protection_body | gh_write "protecting $b" api -X PUT "repos/$REPO/branches/$b/protection" --input -
  done

  if label_exists; then
    echo "bootstrap: [4] label $LABEL exists"
  else
    echo "bootstrap: [4] creating label $LABEL"
    gh_write "creating label $LABEL" label create --repo "$REPO" --color B60205 \
      --description "Security review done by the user (only the user adds it)" -- "$LABEL"
  fi

  if [ "$(jq length <<< "$TAG_INCLUDE_JSON")" -gt 0 ]; then
    if [ -n "$RIDS" ]; then
      echo "bootstrap: [5] updating tag ruleset \"$RULESET_NAME\" ($RIDS)"
      ruleset_body | gh_write "updating ruleset $RIDS" api -X PUT "repos/$REPO/rulesets/$RIDS" --input -
    else
      echo "bootstrap: [5] creating tag ruleset \"$RULESET_NAME\""
      ruleset_body | gh_write "creating the tag ruleset" api -X POST "repos/$REPO/rulesets" --input -
    fi
  else
    echo "bootstrap: [5] no releaseTagPatterns in $BOARD; no tag ruleset"
  fi
fi

# ── Read back ────────────────────────────────────────────────────────────────
FAIL=0
ok() { echo "  ok    $1"; }
bad() { echo "  FAIL  $1"; FAIL=$((FAIL + 1)); }
# expect <what> <got> <want>
expect() { if [ "$2" = "$3" ]; then ok "$1: $2"; else bad "$1: $2 (expected $3)"; fi; }

echo "bootstrap: read-back"
REPO_JSON=$(gh_read "repos/$REPO") || die "cannot read $REPO"
expect "default branch" "$(jq -r .default_branch <<< "$REPO_JSON")" "$DEFAULT_BRANCH"
expect "allow_auto_merge" "$(jq -r .allow_auto_merge <<< "$REPO_JSON")" true
expect "delete_branch_on_merge" "$(jq -r .delete_branch_on_merge <<< "$REPO_JSON")" true

for b in "${BRANCHES[@]}"; do
  rc=0; sha=$(branch_sha "$b") || rc=$?
  case $rc in
    0) ok "branch $b: $sha" ;;
    1) bad "branch $b: missing"; continue ;;
    *) die "cannot read branch $b of $REPO" ;;
  esac
  rc=0; P=$(gh_read "repos/$REPO/branches/$b/protection") || rc=$?
  case $rc in
    0) ;;
    1) bad "$b protection: none"; continue ;;
    *) die "cannot read the protection of $b" ;;
  esac
  # At least the baseline: every conf check required and pinned to the Actions
  # app; extra required checks are stricter and reported as info below. The
  # required names are the union of checks[].context and the legacy contexts[]
  # list (a protection set through the old API or the web UI may name a check
  # in contexts only); the app pin exists only in checks[], so a baseline name
  # in contexts only, or pinned to another app, is a FAIL naming the pin.
  # An empty answer, a non-object, or no required_status_checks object is a FAIL
  # (a diff computed from no input would be empty and read as ok).
  if ! jq -e 'type == "object" and (.required_status_checks | type) == "object"' >/dev/null 2>&1 <<< "$P"; then
    diff="no required status checks in the protection read back"
  else
  diff=$(jq -r --argjson want "$CHECKS_JSON" --argjson app "$ACTIONS_APP_ID" '
    ([.required_status_checks.checks[]?.context] + (.required_status_checks.contexts // [])) as $names |
    [.required_status_checks.checks[]? | select(.app_id == $app) | .context] as $pinned |
    ($want - $names) as $missing |
    (($want - $missing) - $pinned) as $unpinned |
    [(if ($missing | length) > 0 then "missing: \($missing | join(", "))" else empty end),
     (if ($unpinned | length) > 0 then "not pinned to app_id \($app): \($unpinned | join(", "))" else empty end)]
    | join("; ")' <<< "$P") || die "cannot parse the protection of $b"
  fi
  if [ -z "$diff" ]; then
    ok "$b required checks (app_id $ACTIONS_APP_ID): $(jq -r 'join(", ")' <<< "$CHECKS_JSON")"
  else
    bad "$b required checks: $diff"
  fi
  for f in '.required_status_checks.strict|true' '.enforce_admins.enabled|true' \
           '.allow_force_pushes.enabled|false' '.allow_deletions.enabled|false' \
           '.required_pull_request_reviews|present'; do
    path=${f%|*}
    if [ "${f#*|}" = present ]; then
      expect "$b pull request required" "$(jq -r "if $path == null then \"no\" else \"yes\" end" <<< "$P")" yes
    else
      expect "$b $path" "$(jq -r "$path" <<< "$P")" "${f#*|}"
    fi
  done
  S=$(stricter_settings "$P") || die "cannot parse the protection of $b"
  if [ -n "$S" ]; then
    while IFS= read -r line; do echo "  info  $b stricter than the baseline: $line"; done <<< "$S"
  fi
done

if label_exists; then
  ok "label $LABEL exists"
else
  bad "label $LABEL: missing"
fi

if [ "$(jq length <<< "$TAG_INCLUDE_JSON")" -gt 0 ]; then
  RIDS=$(ruleset_ids) || die "cannot list the rulesets of $REPO"
  n=$(count_lines "$RIDS")
  if [ "$n" -eq 0 ]; then
    bad "tag ruleset \"$RULESET_NAME\": missing"
  elif [ "$n" -gt 1 ]; then
    bad "tag ruleset \"$RULESET_NAME\": $n repository rulesets of that name (ids $(join_ids "$RIDS")); expected one"
  else
    RID=$RIDS
    R=$(gh_read "repos/$REPO/rulesets/$RID") || die "cannot read ruleset $RID"
    expect "tag ruleset $RID enforcement" "$(jq -r .enforcement <<< "$R")" active
    # A field the token cannot read (bypass_actors needs admin) is not [] and fails, as in release_tag.py.
    expect "tag ruleset bypass_actors" "$(jq -c '.bypass_actors' <<< "$R")" "[]"
    # At least the baseline patterns; extra ones are stricter (info below).
    missing=$(jq -c --argjson want "$TAG_INCLUDE_JSON" '$want - (.conditions.ref_name.include // [])' <<< "$R")
    if [ "$missing" = "[]" ]; then ok "tag ruleset include: $(jq -r 'join(", ")' <<< "$TAG_INCLUDE_JSON")"
    else bad "tag ruleset include: missing $missing"; fi
    expect "tag ruleset exclude count" "$(jq -c '(.conditions.ref_name.exclude // []) | length' <<< "$R")" 0
    expect "tag ruleset has update, deletion, non_fast_forward" \
      "$(jq -c '([.rules[]?.type] | (["deletion","non_fast_forward","update"] - .)) == []' <<< "$R")" true
    S=$(ruleset_stricter "$R") || die "cannot parse ruleset $RID"
    if [ -n "$S" ]; then
      while IFS= read -r line; do echo "  info  tag ruleset $RID stricter than the baseline: $line"; done <<< "$S"
    fi
  fi
fi

if [ "$FAIL" -eq 0 ]; then
  echo "bootstrap: all read-backs as expected"
  exit 0
fi
echo "bootstrap: $FAIL read-back(s) differ" >&2
exit 1
