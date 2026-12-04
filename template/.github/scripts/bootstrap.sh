#!/usr/bin/env bash
# .github/scripts/bootstrap.sh [--check] [--repo OWNER/NAME]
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
# Claude never runs it in apply mode, and it never logs in.
#
#   1. The default branch is GUARD_DEFAULT_BRANCH (main); the repository allows
#      auto-merge and deletes head branches on merge.
#   2. GUARD_INTEGRATION_BRANCH (staging) exists, created from the default branch
#      when it is missing (an existing one is left as it is).
#   3. Both branches are protected: every GUARD_EXPECTED_ROW name is a required
#      check pinned to GitHub Actions (app_id 15368), strict (up to date with the
#      base), administrators included, a pull request required (0 approvals), no
#      force pushes, no deletions.
#   4. The review label GUARD_REVIEW_LABEL (security-reviewed) exists.
#   5. A tag ruleset "release tags" is active with no bypass actors and restricts
#      update, deletion and force push on refs/tags/<pattern> for every
#      `releaseTagPatterns` entry of plan_sync/board.config.json (for example
#      frontend-v*, backend-v*): what the plugin's release_tag.py requires
#      before it tags. Two or more repository tag rulesets of that name are an
#      error (apply stops before any write; --check reports a FAIL line).
#   6. Every item is read back from the API and printed.
#
# Idempotent: a second run changes nothing and prints the same read-backs.
# --check makes no change: it only reads back and compares, exit 1 on a difference.
# The values come from .claude/guard.conf (parsed, never sourced) and
# plan_sync/board.config.json, so a project that changes them changes this too.
# The branch names and the label are validated before any gh call (a
# conservative ref-name charset; a label with no whitespace, no control
# character and no leading `-`), so none can parse as a gh flag or glob.
# Needs bash 3.2+, gh (authenticated), jq, git. Exit 0 = all as expected; 1 = a
# read-back differs; 2 = usage, a missing prerequisite, a bad value, a failed
# read other than "absent" (HTTP 404), or a failed write.
# Self-test: .github/scripts/tests/test-bootstrap.sh (a stub gh, no network).
set -euo pipefail

ACTIONS_APP_ID=15368
RULESET_NAME="release tags"
CHECK=no
REPO=""
while [ $# -gt 0 ]; do
  case $1 in
    --check) CHECK=yes; shift ;;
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
conf_values() {
  sed -n "s/^$1=//p" "$CONF" | sed -e "s/^'\(.*\)'[[:space:]]*\$/\1/" -e 's/^"\(.*\)"[[:space:]]*$/\1/'
}
conf_one() { conf_values "$1" | tail -n 1; }

# valid_branch <name>: a conservative ref name (letters, digits, . _ / -), with
# no leading `-` or `/`, no `..`, `//`, `@{`, no trailing `/` or `.`, no `.lock`
# suffix. Anything else (whitespace, glob characters, quotes) is refused.
valid_branch() {
  case $1 in
    ''|-*|/*|*/|*.|*..*|*//*|*.lock|*/.*|.*) return 1 ;;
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
CHECKS_JSON=$(conf_values GUARD_EXPECTED_ROW | sed 's/^[^|]*|//' | jq -R . | jq -sc 'unique')
[ "$(jq length <<< "$CHECKS_JSON")" -gt 0 ] || die "no GUARD_EXPECTED_ROW in $CONF"
TAG_INCLUDE_JSON=$(jq -c '[(.releaseTagPatterns // [])[] | "refs/tags/" + .] | unique' "$BOARD")
# An array, iterated quoted: no word splitting, no globbing.
BRANCHES=("$DEFAULT_BRANCH")
if [ -n "$INTEGRATION_BRANCH" ] && [ "$INTEGRATION_BRANCH" != "$DEFAULT_BRANCH" ]; then
  BRANCHES=("$DEFAULT_BRANCH" "$INTEGRATION_BRANCH")
fi

if [ -z "$REPO" ]; then
  REPO=$(gh repo view --json nameWithOwner --jq .nameWithOwner) || die "cannot resolve the repository; pass --repo OWNER/NAME"
fi
case $REPO in
  -*|*[!A-Za-z0-9._/-]*) die "--repo must be OWNER/NAME" ;;
  ?*/?*) ;;
  *) die "--repo must be OWNER/NAME" ;;
esac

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

# label_exists: 0 when GUARD_REVIEW_LABEL exists. The list is read whole first
# (grep -q on a pipe can kill gh mid-write and pipefail would then call a
# present label missing); a failed listing stops the script.
label_exists() {
  local names
  names=$(gh label list --repo "$REPO" --limit 1000 --json name --jq '.[].name') || die "cannot list the labels of $REPO"
  grep -qxF -- "$LABEL" <<< "$names"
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
  got=$(jq -c '[.required_status_checks.checks[]? | "\(.context)@\(.app_id)"] | sort' <<< "$P")
  want=$(jq -c --argjson app "$ACTIONS_APP_ID" '[.[] | "\(.)@\($app)"] | sort' <<< "$CHECKS_JSON")
  if [ "$got" = "$want" ]; then
    ok "$b required checks (app_id $ACTIONS_APP_ID): $(jq -r 'map(sub("@[0-9]+$"; "")) | join(", ")' <<< "$got")"
  else
    bad "$b required checks: got $got, expected $want"
  fi
  for f in '.required_status_checks.strict|true' '.enforce_admins.enabled|true' \
           '.allow_force_pushes.enabled|false' '.allow_deletions.enabled|false' \
           '.required_pull_request_reviews.required_approving_review_count|0'; do
    path=${f%|*}
    expect "$b $path" "$(jq -r "$path" <<< "$P")" "${f#*|}"
  done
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
    expect "tag ruleset include" "$(jq -c '(.conditions.ref_name.include // []) | sort' <<< "$R")" "$TAG_INCLUDE_JSON"
    expect "tag ruleset exclude count" "$(jq -c '(.conditions.ref_name.exclude // []) | length' <<< "$R")" 0
    expect "tag ruleset has update, deletion, non_fast_forward" \
      "$(jq -c '([.rules[]?.type] | (["deletion","non_fast_forward","update"] - .)) == []' <<< "$R")" true
  fi
fi

if [ "$FAIL" -eq 0 ]; then
  echo "bootstrap: all read-backs as expected"
  exit 0
fi
echo "bootstrap: $FAIL read-back(s) differ" >&2
exit 1
