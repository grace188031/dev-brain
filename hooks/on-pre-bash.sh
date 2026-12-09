#!/usr/bin/env bash
# PreToolUse hook for Bash and Monitor (both carry tool_input.command). Exit 0 = allow, exit 2 = deny (reason on stderr).
# - .env reads (catches bypasses around the Read(.env*) deny rules).
# - autopilot guards: pushes to or from a protected branch (release tags
#   excepted), gh pr merge --admin or without a GREEN marker bound to the PR
#   head SHA (one exception: the auto-merge /dev-brain:promote-lesson turns on for the
#   lesson PR it just opened into dev-brain's staging, lesson_auto_merge), gh api merge calls, review-label writes, git stash in a worktree,
#   --theirs on an index file, and, without the user's .claude/.approval-<story>:
#   test deletion, coverage-floor writes, an oversized gh pr create, Bash writes
#   to locked files and to the guards (this plugin, .claude/guard.conf,
#   .claude/settings.json). Marker writes are denied always.
# Every project-specific value comes from the consumer's .claude/guard.conf
# (hooks/guard.conf.example); nothing here names an app path.
# These catch agent MISTAKES. GitHub required checks and the consumer's Locked
# Core Check are the boundary. Rules test the command string, so text that only
# mentions a command can trip one: pass such text in a file
# (git commit -F <file>, gh pr create --body-file <file>).
set -o pipefail
HOOK_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/guard.sh
. "$HOOK_DIR/lib/guard.sh"

# shellcheck disable=SC2034  # read by guard_json
INPUT=$(cat)
guard_require_json
COMMAND=$(guard_json tool_input.command)
[ -z "$COMMAND" ] && exit 0
CWD=$(guard_json cwd)
{ [ -n "$CWD" ] && [ -d "$CWD" ]; } || CWD=$PWD
guard_load_conf "$CWD"

deny() {
  printf '[GUARD] Blocked: %s\n  How to proceed: %s\n' "$1" "$2" >&2
  exit 2
}
has() { grep -qE -- "$2" <<< "$1"; }
has_i() { grep -qiE -- "$2" <<< "$1"; }   # locked paths: macOS paths are case-insensitive
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
PR_TARGET=${GUARD_INTEGRATION_BRANCH:-$GUARD_DEFAULT_BRANCH}
PROTECTED_LIST=$(printf '%s' "$GUARD_PROTECTED_BRANCHES" | tr ' ' '/')
PR_FLOW="push your feature branch (git push -u origin HEAD) and open a PR into $PR_TARGET; $PROTECTED_LIST move only through merged PRs"
REVIEW_LABEL_LC=$(lower "$GUARD_REVIEW_LABEL")
GUARDS_DESC="a locked core file or a guard (CLAUDE.md \"Locked Core Files\", .claude/guard.conf, .claude/settings.json, the dev-brain plugin files)"

# ── .env reads ──
if has "$COMMAND" '(cat|head|tail|less|more|vim|nano|cp|mv|source|\.)\s+.*\.env' && ! has "$COMMAND" '\.env\.(example|template)'; then
  deny "[SECURITY] command accesses a .env file." "use .env.example for the shape; never read .env files"
fi
if has "$COMMAND" 'open\(['"'"'"]\.env' && ! has "$COMMAND" '\.env\.(example|template)'; then
  deny "[SECURITY] command accesses a .env file via Python." "use .env.example for the shape; never read .env files"
fi

# ── markers: only the user (approval) and wait-green.sh (GREEN) write them ──
if has "$COMMAND" "$GUARD_MARKER_TEXT_ERE"; then
  deny "the command names an approval or GREEN marker (.claude/.approval-*, .claude/.green-*); agents never write or remove them." \
    "approvals are created by the user by hand; GREEN markers only by $GUARD_WAIT_GREEN_CMD <pr>. Inspect one with the Read tool"
fi

# Redirects to /dev/null and fd duplications are not file writes.
SAN=$(printf '%s' "$COMMAND" | sed -E 's/[0-9]*>>?[[:space:]]*\/dev\/null//g; s/[0-9]*>&[0-9-]//g')
INTERP_ERE='python3?[[:space:]]+(-c|-[[:space:]]|-$)|node[[:space:]]+-e|perl[[:space:]]+-|ruby[[:space:]]+-e'
WRITE_ERE="(^|[[:space:]/])sed[[:space:]](.*[[:space:]])?(-[A-Za-z]*i|--in-place)|>|(^|[[:space:]/])tee([[:space:]]|\$)|write_text|\\.write\\(|$INTERP_ERE"
APPROVED=unknown
approved() {
  [ "$APPROVED" = unknown ] && { if guard_has_approval "$CWD"; then APPROVED=yes; else APPROVED=no; fi; }
  [ "$APPROVED" = yes ]
}

# ── coverage floors (whole command; Bash cannot tell up from down, Edit can) ──
if has "$SAN" 'fail_under|cov-fail-under|thresholds' && has "$SAN" "$WRITE_ERE" && ! approved; then
  deny "a Bash write next to a coverage floor (fail_under / cov-fail-under / thresholds); lowering one needs approval." \
    "use the Edit tool (it allows raising a floor), or $(guard_approval_hint "$CWD")"
fi
# ── test deletion via an interpreter (python -c \"os.remove(...)\") ──
if has "$COMMAND" 'os\.(remove|unlink)|shutil\.rmtree|\.unlink\(|unlinkSync|rmSync' && has "$COMMAND" "$GUARD_TEST_FILE_TEXT_ERE" && ! approved; then
  deny "deleting a test file needs approval." "keep the test (fix or update it), or $(guard_approval_hint "$CWD")"
fi
# ── test deletion fed through xargs (the file names come from another segment) ──
if has "$COMMAND" 'xargs([[:space:]]+-[^[:space:]]+)*[[:space:]]+(git[[:space:]]+)?rm([[:space:]]|$)' \
   && { has "$COMMAND" "$GUARD_TEST_FILE_TEXT_ERE" || has "$COMMAND" '(^|[[:space:]/])(tests|__tests__)/'; } && ! approved; then
  deny "xargs rm on test files needs approval." "keep the test (fix or update it), or $(guard_approval_hint "$CWD")"
fi
# ── locked files via an interpreter ──
if has_i "$COMMAND" "$GUARD_LOCKED_TEXT_ERE" && has "$COMMAND" "$INTERP_ERE" && ! approved; then
  deny "an interpreter command names $GUARDS_DESC." \
    "read it with the Read tool; changing it needs $(guard_approval_hint "$CWD")"
fi

# ── per-segment rules ──
# tokens <segment>: TOK = words with quotes stripped (no glob expansion).
tokens() {
  local IFS=$' \t' i t
  set -f; read -r -a TOK <<< "$1"; set +f
  for i in "${!TOK[@]}"; do t=${TOK[i]}; t=${t//\"/}; t=${t//\'/}; t=${t#\\}; TOK[i]=$t; done
  # W = index of the command word: skip VAR=value, shell keywords and wrappers
  # (and a wrapper's own -options), so `HUSKY=0 git push` and `then rm x` count
  # while a quoted argument (grep "git push ...", git commit -m "...") does not.
  W=0; XARGS=no; local wrapped=no
  while [ "$W" -lt "${#TOK[@]}" ]; do
    t=${TOK[$W]}
    if [[ $t =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then W=$((W + 1)); continue; fi
    case $t in
      command|builtin|exec|eval|sudo|env|time|nohup|nice|xargs|then|do|else|'!'|'{')
        wrapped=yes; [ "$t" = xargs ] && XARGS=yes; W=$((W + 1)); continue ;;
      -*) [ "$wrapped" = yes ] && { W=$((W + 1)); continue; } ;;
    esac
    break
  done
}
# last_word <segment>: the segment's last shell word, quotes removed and
# backslash escapes resolved ('a b', "a b" and a\ b are one word). A quote left
# open runs to the end of the segment.
last_word() {
  printf '%s\n' "$1" | awk '
    { n = length($0)
      for (i = 1; i <= n; i++) {
        c = substr($0, i, 1)
        if (q == "\047") { if (c == "\047") q = ""; else w = w c; continue }
        if (q == "\"") {
          if (c == "\\" && i < n && index("$`\"\\", substr($0, i + 1, 1))) { i++; w = w substr($0, i, 1); continue }
          if (c == "\"") q = ""; else w = w c
          continue
        }
        if (c == "\047" || c == "\"") { q = c; inw = 1; continue }
        if (c == "\\" && i < n) { i++; w = w substr($0, i, 1); inw = 1; continue }
        if (c == " " || c == "\t") { if (inw) { last = w; w = ""; inw = 0 } continue }
        w = w c; inw = 1
      }
      if (q != "") w = w " "
    }
    END { if (inw) last = w; printf "%s", last }'
}
# find_cmd <name>: the segment's command word is <name> (or */<name>); CI = index after it.
find_cmd() {
  case ${TOK[$W]:-} in "$1"|*/"$1") CI=$((W + 1)); return 0 ;; esac
  return 1
}
# parse_git: GSUB, GARGS and GDIR (from -C) for the git call in TOK.
parse_git() {
  local i n=${#TOK[@]} d
  find_cmd git || return 1
  i=$CI; GDIR=$CWD; GCPUSH=()
  while [ "$i" -lt "$n" ]; do
    case ${TOK[$i]} in
      -C) d=${TOK[$((i + 1))]}; case $d in /*) GDIR=$d ;; *) GDIR=$GDIR/$d ;; esac; i=$((i + 2)) ;;
      -c) d=${TOK[$((i + 1))]:-}; case $d in remote.*.push=*) GCPUSH+=("${d#*=}") ;; esac; i=$((i + 2)) ;;
      --git-dir|--work-tree|--namespace) i=$((i + 2)) ;;
      -*) i=$((i + 1)) ;;
      *) break ;;
    esac
  done
  GSUB=${TOK[$i]:-}
  GARGS=("${TOK[@]:$((i + 1))}")
}

# check_dst <refspec> <current branch> <what>: deny a protected destination.
check_dst() {
  local r=${1#+} dst d
  if [[ $r == *:* ]]; then dst=${r#*:}; else dst=$r; fi
  case $dst in HEAD|@) dst=$2 ;; esac
  d=${dst#refs/heads/}
  guard_is_protected "$d" && deny "git push targets '$d' ($3 '$1')." "$PR_FLOW"
  return 0
}

check_push() {
  local cur pos=() tags=no all=no skip=no del=no force=no prune=no a r raw dst bad pd up v
  cur=$(guard_branch "$GDIR")
  [ "$XARGS" = yes ] && deny "xargs git push: the refspec comes from stdin, so it cannot be checked." "put the refspec on the command line: git push -u origin HEAD"
  for v in "${GCPUSH[@]}"; do check_dst "$v" "$cur" "-c remote.*.push refspec"; done
  for a in "${GARGS[@]}"; do
    if [ "$skip" = yes ]; then skip=no; continue; fi
    case $a in
      --tags) tags=yes ;;
      --all|--mirror|--branches) all=yes ;;
      -o|--push-option|--repo|--receive-pack|--exec) skip=yes ;;
      --delete) del=yes ;;
      --force|--force-with-lease|--force-with-lease=*|--force-if-includes) force=yes ;;
      --prune) prune=yes ;;
      --*) ;;
      -*) [[ $a == *d* ]] && del=yes; [[ $a == *f* ]] && force=yes ;;   # -d, -f, -fu, ...
      *) pos+=("$a") ;;
    esac
  done
  [ "$all" = yes ] && deny "git push --all/--mirror also pushes $PROTECTED_LIST." "$PR_FLOW"
  # A release tag is never moved or deleted (the tag ruleset is the boundary on GitHub).
  if [ "$tags" = yes ] && { [ "$force" = yes ] || [ "$prune" = yes ] || [ "$del" = yes ]; }; then
    deny "git push --tags with --force, --prune or --delete can move or delete release tags." "release tags are never moved or deleted; a wrong tag is answered by the next patch release"
  fi
  if [ "$tags" = yes ]; then
    bad=$(git -C "$GDIR" tag -l 2>/dev/null | grep -vE "$GUARD_RELEASE_TAG_ERE" | head -3 | tr '\n' ' ')
    [ -n "$bad" ] && deny "git push --tags would also push non-release tags: $bad" "push the release tag by name: git push origin <tag>"
  fi
  if [ "${#pos[@]}" -le 1 ]; then
    [ "$tags" = yes ] && return 0
    while IFS= read -r v; do
      [ -n "$v" ] && check_dst "$v" "$cur" "configured remote.${pos[0]:-origin}.push refspec"
    done < <(git -C "$GDIR" config --get-all "remote.${pos[0]:-origin}.push" 2>/dev/null)
    guard_is_protected "$cur" && deny "git push on '$cur' with no refspec pushes '$cur'." "switch to a feature branch; $PR_FLOW"
    pd=$(git -C "$GDIR" config push.default 2>/dev/null)
    case $pd in upstream|tracking)
      up=$(git -C "$GDIR" config "branch.$cur.merge" 2>/dev/null); up=${up#refs/heads/}
      guard_is_protected "$up" && deny "push.default=$pd sends '$cur' to its upstream '$up'." "git push -u origin HEAD (a branch of the same name)" ;;
    esac
    return 0
  fi
  for r in "${pos[@]:1}"; do
    check_dst "$r" "$cur" "refspec"
    raw=$r
    r=${r#+}
    if [[ $r == *:* ]]; then dst=${r#*:}; else dst=$r; fi
    case $dst in HEAD|@) dst=$cur ;; esac
    if has "$dst" "$GUARD_RELEASE_TAG_ERE"; then
      case $raw in +*|:*) deny "git push '$raw' force-updates or deletes the release tag '$dst'." "release tags are never moved or deleted; a wrong tag is answered by the next patch release" ;; esac
      { [ "$del" = yes ] || [ "$force" = yes ]; } && deny "git push --delete/--force on the release tag '$dst'." "release tags are never moved or deleted; a wrong tag is answered by the next patch release"
    fi
    if guard_is_protected "$cur"; then
      has "$dst" "$GUARD_RELEASE_TAG_ERE" || deny "git push from '$cur' (refspec '$r'); from a protected branch only release tags are pushed." "switch to a feature branch; $PR_FLOW"
    fi
  done
}

# lesson_auto_merge: /dev-brain:promote-lesson turns on auto-merge for the lesson PR it
# just opened into dev-brain's staging, and nothing else passes here. GitHub's required
# "Lesson gate" check on staging decides the merge; auto-merge only waits for it. ALL must
# hold, else the ordinary merge rules below apply (a GREEN marker): exactly
# `gh pr merge <n> --repo <slug> --auto --merge --match-head-commit <sha>` (no other flag,
# no global -R); the call's cwd is the top level of the throwaway clone (a directory named
# .dev-brain-promote.*, with no .claude/guard.conf) on a lesson/... branch whose HEAD is
# <sha>; its origin is <slug> on github.com; and the live PR reads base staging, head that
# branch at <sha>, not cross-repository.
lesson_auto_merge() {
  local a next="" auto=no how="" repo="" pr="" mhc="" top branch url got
  for a in "${HARGS[@]:2}"; do
    case $next in repo) repo=$a; next=""; continue ;; mhc) mhc=$a; next=""; continue ;; esac
    case $a in
      --auto) auto=yes ;;
      --merge) how=merge ;;
      --repo) next=repo ;;
      --repo=*) repo=${a#--repo=} ;;
      --match-head-commit) next=mhc ;;
      --match-head-commit=*) mhc=${a#--match-head-commit=} ;;
      -*) return 1 ;;
      *) [ -z "$pr" ] || return 1; pr=$a ;;
    esac
  done
  { [ "$auto" = yes ] && [ "$how" = merge ] && [[ $pr =~ ^[0-9]+$ ]] && [[ $mhc =~ ^[0-9a-f]{40}$ ]] \
    && [[ $repo =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ ]]; } || return 1
  top=$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null) || return 1
  { [ "$(cd "$CWD" && pwd -P)" = "$(cd "$top" && pwd -P)" ] && [[ ${top##*/} =~ ^\.dev-brain-promote\.[A-Za-z0-9]+$ ]] \
    && [ ! -e "$top/.claude/guard.conf" ]; } || return 1
  branch=$(guard_branch "$top")
  [[ $branch == lesson/* ]] || return 1
  url=$(git -C "$top" remote get-url origin 2>/dev/null)
  [[ $url =~ ^(https://github\.com/|git@github\.com:|ssh://git@github\.com/)([A-Za-z0-9-]+/[A-Za-z0-9._-]+)$ ]] || return 1
  [ "${BASH_REMATCH[2]%.git}" = "$repo" ] || return 1
  [ "$(git -C "$top" rev-parse HEAD 2>/dev/null)" = "$mhc" ] || return 1
  got=$(cd "$CWD" && gh pr view "$pr" --repo "$repo" --json baseRefName,headRefName,headRefOid,isCrossRepository \
    --jq '[.baseRefName, .headRefName, .headRefOid, (.isCrossRepository | tostring)] | join(" ")' 2>/dev/null)
  [ "$got" = "staging $branch $mhc false" ]
}

check_merge() {
  local a pr="" skip=no next="" mhc="" md f msha mts mscript head now blob
  lesson_auto_merge && return 0
  for a in "${HARGS[@]:2}"; do
    if [ "$next" = mhc ]; then mhc=$a; next=""; continue; fi
    if [ "$skip" = yes ]; then skip=no; continue; fi
    case $a in
      --admin) deny "gh pr merge --admin skips the checks." "run $GUARD_WAIT_GREEN_CMD <pr>, then merge without --admin" ;;
      --match-head-commit) next=mhc ;;
      --match-head-commit=*) mhc=${a#*=} ;;
      -t|--subject|-b|--body|-F|--body-file|-A|--author-email|-R|--repo) skip=yes ;;
      -*) ;;
      *) [ -z "$pr" ] && pr=$a ;;
    esac
  done
  case $pr in *'/pull/'*) pr=${pr##*/pull/}; pr=${pr%%[!0-9]*} ;; esac
  [[ $pr =~ ^[0-9]+$ ]] || deny "gh pr merge needs an explicit PR number or .../pull/N URL (got '${pr:-none}')." \
    "gh pr merge <pr> --merge --match-head-commit <sha>, the line $GUARD_WAIT_GREEN_CMD <pr> prints"
  [ -n "$mhc" ] || deny "gh pr merge $pr without --match-head-commit <sha>; GitHub would merge whatever head the PR has by then." \
    "append the --match-head-commit line $GUARD_WAIT_GREEN_CMD $pr printed"
  md=$(guard_marker_dir "$CWD"); f="$md/.green-$pr"
  [ -f "$f" ] || deny "gh pr merge $pr without a GREEN marker." "run $GUARD_WAIT_GREEN_CMD $pr; it writes the marker only when every expected check is green"
  msha=$(sed -n 's/^sha=//p' "$f" | head -1); mts=$(sed -n 's/^ts=//p' "$f" | head -1)
  mscript=$(sed -n 's/^script_sha=//p' "$f" | head -1)
  [[ $mts =~ ^[0-9]+$ ]] || mts=0
  now=$(date +%s)
  [ "$mts" -le $((now + 60)) ] || deny "the GREEN marker for PR $pr is dated in the future." "re-run $GUARD_WAIT_GREEN_CMD $pr"
  [ $((now - mts)) -le "$GUARD_GREEN_MAX_AGE" ] || deny "the GREEN marker for PR $pr is older than $((GUARD_GREEN_MAX_AGE / 60)) minutes." "re-run $GUARD_WAIT_GREEN_CMD $pr"
  # The marker must come from THIS plugin's wait-green.sh (its blob hash), not
  # from an edited copy or an older plugin version.
  blob=$(git hash-object "$GUARD_WAIT_GREEN" 2>/dev/null)
  { [ -n "$blob" ] && [ "$mscript" = "$blob" ]; } || deny "the GREEN marker for PR $pr was not written by the plugin's wait-green.sh (script_sha ${mscript:-missing}, plugin ${blob:-missing})." \
    "run the plugin's script: $GUARD_WAIT_GREEN_CMD $pr"
  [ "$mhc" = "$msha" ] || deny "--match-head-commit $mhc is not the head the GREEN marker was written for ($msha)." "use the line $GUARD_WAIT_GREEN_CMD $pr printed"
  head=$(cd "$CWD" && gh pr view "$pr" --json headRefOid --jq .headRefOid 2>/dev/null)
  [ -n "$head" ] || deny "could not read PR $pr's head SHA from GitHub." "check gh access, then retry"
  [ "$head" = "$msha" ] || deny "PR $pr head is $head but the GREEN marker is for $msha (a push after the green run)." "re-run $GUARD_WAIT_GREEN_CMD $pr"
}

check_gh_api() {
  local a path="" method="" fields=no input=no next="" seg_lc=$1 m write=no
  local merge_re='^repos/[^/]+/[^/]+/(pulls/[0-9]+/merge|merges)$'
  local label_re='^repos/[^/]+/[^/]+/(issues|pulls)/[0-9]+(/labels.*)?$'
  local data_re='^repos/[^/]+/[^/]+/(contents(/|$)|git/(refs|commits|trees|blobs|tags))'
  for a in "${HARGS[@]:1}"; do
    if [ -n "$next" ]; then method=$a; next=""; continue; fi
    case $a in
      -X|--method) next=m ;;
      -X*) method=${a#-X} ;;
      --method=*) method=${a#--method=} ;;
      --input|--input=*) input=yes; fields=yes ;;
      -f|-F|--field|--raw-field|-f*|-F*|--field=*|--raw-field=*) fields=yes ;;
      graphql) [ -z "$path" ] && path=graphql ;;
      http*://*/repos/*) path=repos/${a#*/repos/} ;;
      repos/*|/repos/*) path=${a#/} ;;
    esac
  done
  path=${path%%\?*}
  m=$(lower "$method")
  case $m in post|put|patch|delete) write=yes ;; '') [ "$fields" = yes ] && write=yes ;; esac
  [[ $path =~ $merge_re ]] && deny "gh api $path merges outside gh pr merge and its GREEN-marker check." "run $GUARD_WAIT_GREEN_CMD <pr>, then gh pr merge <pr> --match-head-commit <sha>"
  if [ "$path" = graphql ]; then
    if [ "$input" = yes ] || has "$seg_lc" 'query=@'; then
      deny "gh api graphql with the query in a file; a merge or label mutation in it cannot be checked." "inline the query: gh api graphql -f query='...'"
    fi
    return 0
  fi
  if [[ $path =~ $label_re ]] && [ "$write" = yes ] && [ "$m" != delete ] && { has "$seg_lc" "$REVIEW_LABEL_LC" || [ "$input" = yes ]; }; then
    deny "a label write that adds (or may add) $GUARD_REVIEW_LABEL; only the user adds that label." "ask the user to review the PR and add the label themselves"
  fi
  if [[ $path =~ $data_re ]] && [ "$write" = yes ]; then
    deny "gh api ${m:-post} $path writes repository content or refs directly, outside a PR." "commit on a feature branch and open a PR"
  fi
  return 0
}

check_pr_size() {
  local a base="" head="" next="" files=0 lines=0 add del path def=$GUARD_DEFAULT_BRANCH integ=$GUARD_INTEGRATION_BRANCH
  for a in "${HARGS[@]:2}"; do
    case $next in base) base=$a; next=""; continue ;; head) head=$a; next=""; continue ;; esac
    case $a in
      -B|--base) next=base ;; --base=*) base=${a#--base=} ;;
      -H|--head) next="head" ;; --head=*) head=${a#--head=} ;;
    esac
  done
  # gh's defaults: no --head is the checked-out branch, and no --base is the
  # repository's default branch.
  [ -z "$head" ] && head=$(guard_branch "$CWD")
  if [ -z "$base" ]; then
    if [ -n "$integ" ]; then
      deny "gh pr create without --base opens the PR against the default branch, $def." \
        "pass --base $integ (feature, fix, chore and docs PRs), or --base $def --head $integ for a release PR"
    fi
    deny "gh pr create without --base; the base is always explicit." "pass --base $def"
  fi
  if [ -n "$integ" ]; then
    [ "$base" = "$def" ] && [ "${head#*:}" = "$integ" ] && return 0   # release PR: union of reviewed PRs
    if [ "$base" = "$def" ]; then
      deny "a PR from ${head:-this branch} into $def; only $integ is promoted to $def (feature -> $integ -> $def)." \
        "open it with --base $integ; the release PR (--base $def --head $integ) carries it to $def"
    fi
  fi
  git -C "$CWD" rev-parse -q --verify "origin/$base" >/dev/null 2>&1 || return 0
  # --head <branch> (or owner:branch) is measured, not whatever is checked out.
  local ref=HEAD
  if [ -n "$head" ]; then
    head=${head#*:}
    if git -C "$CWD" rev-parse -q --verify "refs/heads/$head" >/dev/null 2>&1; then ref="refs/heads/$head"
    elif git -C "$CWD" rev-parse -q --verify "origin/$head" >/dev/null 2>&1; then ref="origin/$head"
    else return 0; fi
  fi
  while IFS=$'\t' read -r add del path; do
    [ -z "$path" ] && continue
    guard_is_test_path "$path" && continue
    files=$((files + 1))
    [ "$add" = - ] || lines=$((lines + add + del))
  done < <(git -C "$CWD" -c core.quotepath=off diff --numstat --no-renames "origin/$base...$ref" 2>/dev/null)
  if { [ "$files" -gt "$GUARD_PR_MAX_FILES" ] || [ "$lines" -gt "$GUARD_PR_MAX_LINES" ]; } && ! approved; then
    deny "the PR diff is $files files / $lines changed lines outside tests (cap $GUARD_PR_MAX_FILES files / $GUARD_PR_MAX_LINES lines)." \
      "split it into smaller PRs, or $(guard_approval_hint "$CWD")"
  fi
}

check_segment() {
  local seg=$1 seg_lc rest t last why prev k pf pfiles=() rec=no
  tokens "$seg"
  [ "${#TOK[@]}" -eq 0 ] && return 0
  seg_lc=$(lower "$seg")
  last=${TOK[$((${#TOK[@]} - 1))]}

  if parse_git; then
    case $GSUB in
      push) check_push ;;
      stash)
        case ${GARGS[0]:-} in list|show) ;; *)
          if [ "$(git -C "$GDIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" != "$(git -C "$GDIR" rev-parse --path-format=absolute --git-dir 2>/dev/null)" ]; then
            deny "git stash inside a worktree (stashes are shared by every worktree and get popped into the wrong one)." "commit the work in progress instead: git add -u && git commit -m 'wip: ...'"
          fi ;;
        esac ;;
      checkout|restore)
        if has "$seg" '(^|[[:space:]])--theirs'; then
          for t in "${GARGS[@]}"; do
            case $t in -*) continue ;; esac
            why=""
            case $t in .|*[*?[]*|*/) why=wide ;; *) [ -d "$GDIR/$t" ] && why=wide ;; esac
            has "$t" "$GUARD_THEIRS_FILES_ERE" && why=wide
            [ -n "$why" ] && deny "--theirs on '$t' takes one side for an index file or a whole tree, dropping the other side's entries." "resolve each conflicted file by hand, one path at a time"
          done
        fi ;;
      merge|rebase|pull|cherry-pick|revert)
        prev=""
        for t in "${GARGS[@]}"; do
          case "$prev $t" in "-X theirs"|"--strategy-option theirs") t=-Xtheirs ;; esac
          case $t in -Xtheirs|--strategy-option=theirs) deny "git $GSUB with the 'theirs' strategy option silently drops one side of every conflict." "resolve conflicts by hand" ;; esac
          prev=$t
        done ;;
      tag)   # no local delete or move of a release tag either
        why=""
        for t in "${GARGS[@]}"; do case $t in --delete|--force) why=yes ;; --*) ;; -*) [[ $t == *[df]* ]] && why=yes ;; esac; done
        if [ -n "$why" ]; then
          for t in "${GARGS[@]}"; do
            case $t in -*) continue ;; esac
            has "$t" "$GUARD_RELEASE_TAG_ERE" && deny "git tag -d/-f on the release tag '$t' deletes or moves it." "release tags are never moved or deleted; a wrong tag is answered by the next patch release"
          done
        fi ;;
      config)
        k=0
        while [ "$k" -lt "${#GARGS[@]}" ]; do
          case ${GARGS[$k]} in remote.*.push) check_dst "${GARGS[$((k + 1))]:-}" "" "git config ${GARGS[$k]}" ;; esac
          k=$((k + 1))
        done ;;
    esac
  fi

  if find_cmd gh; then
    HARGS=("${TOK[@]:$CI}")
    while :; do   # global flags before the subcommand
      case ${HARGS[0]:-} in
        -R|--repo|--hostname) HARGS=("${HARGS[@]:2}") ;;
        --repo=*|--hostname=*|-R?*) HARGS=("${HARGS[@]:1}") ;;
        *) break ;;
      esac
    done
    case ${HARGS[0]:-} in
      alias) [ "${HARGS[1]:-}" = list ] || deny "gh alias ${HARGS[1]:-} can rename a merge or label command past these rules." "use the full gh command" ;;
      auth) case ${HARGS[1]:-} in status|token) ;; *) deny "gh auth ${HARGS[1]:-} can start a device login." "ask the user to run it in their own terminal" ;; esac ;;
      ''|api|attestation|browse|cache|codespace|completion|config|extension|gist|gpg-key|help|issue|label|org|pr|project|release|repo|ruleset|run|search|secret|ssh-key|status|variable|workflow|version|--version|--help|-h) ;;
      *) deny "gh ${HARGS[0]} is not a built-in gh command (an alias or extension could expand to pr merge or pr edit)." "use the full built-in command, e.g. gh pr view <pr>" ;;
    esac
    case "${HARGS[0]:-} ${HARGS[1]:-}" in
      "pr merge") check_merge ;;
      "release create")   # without --verify-tag gh creates a missing tag from the default branch
        has "$seg" '(^|[[:space:]])--verify-tag([[:space:]=]|$)' || deny "gh release create without --verify-tag creates the tag itself when it is missing." "push the tag first, then gh release create <tag> --verify-tag --notes-file <file>" ;;
      "release delete") deny "gh release delete removes a release (and its tag with --cleanup-tag)." "releases and their tags stay; ask the user" ;;
      "release edit")
        has "$seg_lc" '(^|[[:space:]])--tag([[:space:]=]|$)' && deny "gh release edit --tag points the release at another tag." "ask the user" ;;
      "pr edit"|"issue edit"|"pr create"|"issue create")
        if has "$seg_lc" "$REVIEW_LABEL_LC" && has "$seg_lc" '(--add-label|--label|(^|[[:space:]])-l)'; then
          deny "a gh command adding the $GUARD_REVIEW_LABEL label; only the user adds it." "ask the user to review the PR and add the label themselves"
        fi ;;
    esac
    [ "${HARGS[0]:-}" = api ] && check_gh_api "$seg_lc"
    [ "${HARGS[0]:-} ${HARGS[1]:-}" = "pr create" ] && check_pr_size
  fi

  # Test deletion: rm / git rm / unlink / find -delete naming a test file or tests dir.
  for t in "${TOK[@]}"; do [[ $t =~ ^-[A-Za-z]*[rR][A-Za-z]*$ || $t = --recursive ]] && rec=yes; done
  if { find_cmd rm || find_cmd unlink || { parse_git && [ "$GSUB" = rm ]; } || { find_cmd find && has "$seg" '[[:space:]](-delete|-exec[[:space:]]+rm)'; }; } \
     && { has "$seg" "$GUARD_TEST_FILE_TEXT_ERE" || has "$seg" '(^|[[:space:]/])(tests|__tests__)/?([[:space:]]|$)' \
          || { [ "$rec" = yes ] && has "$seg" '(^|[[:space:]/])(tests|__tests__)/'; }; } && ! approved; then
    deny "deleting test files needs approval." "keep the test (fix or update it), or $(guard_approval_hint "$CWD")"
  fi

  # Locked files: write forms only; cat/grep/git diff/git show stay allowed.
  # Patches: read the patch files named and refuse one that touches a locked path.
  if parse_git && { [ "$GSUB" = apply ] || [ "$GSUB" = am ]; }; then pfiles=("${GARGS[@]}")
  elif find_cmd patch; then pfiles=("${TOK[@]:$CI}"); fi
  for pf in "${pfiles[@]}"; do
    case $pf in -*|'<') continue ;; /*) ;; *) pf="$CWD/$pf" ;; esac
    if [ -f "$pf" ] && grep -qiE "(^|[[:space:]/])($GUARD_APPROVAL_PATHS_ERE)([[:space:]]|\$)" "$pf" && ! approved; then
      deny "the patch $pf changes a locked core file or a guard." "a change there needs $(guard_approval_hint "$CWD")"
    fi
  done

  if has_i "$seg" "$GUARD_LOCKED_TEXT_ERE" && ! approved; then
    why=""
    if find_cmd sed && has "$seg" '[[:space:]](-[A-Za-z]*i|--in-place)'; then why="sed -i"; fi
    case $seg in *'>'*) rest=${seg#*>}; has_i "$rest" "$GUARD_LOCKED_TEXT_ERE" && why="a > redirect" ;; esac
    if find_cmd tee; then why="tee"; fi
    # The destination is the last word: TOK's last token, and the last shell
    # word with its quotes and escapes resolved ("dir/my file.ts").
    for t in cp mv install rsync ln truncate; do
      if find_cmd "$t" && { has_i "$last" "$GUARD_LOCKED_TEXT_ERE" || has_i "$(last_word "$seg")" "$GUARD_LOCKED_TEXT_ERE"; }; then why="$t onto the file"; fi
    done
    has "$seg" '(^|[[:space:]])of=' && why="dd of="
    if parse_git && { [ "$GSUB" = checkout ] || [ "$GSUB" = restore ]; }; then why="git $GSUB"; fi
    [ -n "$why" ] && deny "$why writes $GUARDS_DESC." \
      "reads (cat, grep, git diff, git show) are fine; a change needs $(guard_approval_hint "$CWD"), and the PR gets /code-review high plus the user's $GUARD_REVIEW_LABEL label"
  fi
  # sh -c / bash -c "<command>": check the inner command too (last: it reuses TOK).
  if { find_cmd bash || find_cmd sh || find_cmd zsh; } && [ "${DEPTH:-0}" -lt 2 ] && has "$seg" '[[:space:]]-[a-z]*c[[:space:]]'; then
    rest=$(printf '%s' "$seg" | sed -E 's/^.*[[:space:]]-[a-z]*c[[:space:]]+//; s/^["'"'"']//; s/["'"'"'][[:space:]]*$//' | tr '\001' '>')
    DEPTH=$(( ${DEPTH:-0} + 1 )) check_string "$rest"
  fi
  return 0
}

# Bodies of `cat <<WORD` heredocs (the commit-message and PR-body idiom) are
# text, not commands: blank them before splitting, unless the heredoc is piped
# into a shell or interpreter, where the body runs.
strip_cat_heredocs() {
  awk '
    term != "" { t = $0; sub(/^\t+/, "", t); if (t == term) term = ""; print ""; next }
    {
      if (match($0, /(^|[^A-Za-z0-9_])cat[ \t]+<<-?[ \t]*["\047]?[A-Za-z_][A-Za-z0-9_]*/)) {
        w = substr($0, RSTART, RLENGTH); sub(/.*<<-?[ \t]*["\047]?/, "", w)
        rest = substr($0, RSTART + RLENGTH)
        # Piped into an interpreter, the body runs: leave it to be checked.
        if (rest !~ /\|[ \t]*(sudo[ \t]+)?(sh|bash|zsh|dash|ksh|xargs|python3?|node|perl|ruby|eval|source)([ \t]|$)/) term = w
      }
      print
    }'
}
split_segments() {
  awk '
  {
    n = length($0)
    for (i = 1; i <= n; i++) {
      c = substr($0, i, 1); c2 = substr($0, i, 2)
      if (q == "\047") { if (c == "\047") q = ""; else if (c == ">") c = "\001"; out = out c; continue }
      if (q == "\"") {
        if (c == "\\") { out = out substr($0, i, 2); i++; continue }
        if (c2 == "$(") { print out; out = ""; q = ""; resume = 1; depth = 0; i++; continue }
        if (c == "\"") q = ""; else if (c == ">") c = "\001"
        out = out c; continue
      }
      if (c == "\047" || c == "\"") { q = c; out = out c; continue }
      if (resume && c == "(") depth++
      if (resume && c == ")") { if (depth == 0) { print out; out = ""; q = "\""; resume = 0; continue } depth-- }
      if (c2 == "&&" || c2 == "||" || c2 == "$(") { print out; out = ""; i++; continue }
      if (c == ";" || c == "|" || c == "`" || c == "(" || c == ")" || c == "&") { print out; out = ""; continue }
      out = out c
    }
    if (q == "") { print out; out = "" } else out = out " "
  }
  END { if (out != "") print out }'
}
# Split on unquoted && || ; | & ( ) ` and newlines, and on $( even inside
# double quotes; a `>` inside quotes is masked so it is not read as a redirect.
check_string() {
  local seg
  while IFS= read -r seg; do
    check_segment "$seg"
  done < <(printf '%s\n' "$1" | strip_cat_heredocs | split_segments)
}
check_string "$SAN"

# GraphQL merge and label mutations (the query spans segments, so whole command).
if has "$COMMAND" 'gh[[:space:]]+api[[:space:]]+graphql'; then
  has "$COMMAND" 'mergePullRequest|enablePullRequestAutoMerge|mergeBranch' && deny "a GraphQL merge mutation bypasses the GREEN-marker check." "run $GUARD_WAIT_GREEN_CMD <pr>, then gh pr merge <pr>"
  has "$COMMAND" 'addLabelsToLabelable' && deny "a GraphQL label mutation; only the user adds $GUARD_REVIEW_LABEL." "add ordinary labels with gh pr edit --add-label <name>"
fi

exit 0
