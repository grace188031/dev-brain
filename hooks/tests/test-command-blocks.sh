#!/usr/bin/env bash
# Every fenced bash command of /dev-brain:promote-lesson and of /dev-brain:save Step 11a,
# with its placeholders filled, passes the plugin's Bash guard hook from the working
# directory the command text names (inside the throwaway clone for a call that tests
# `git rev-parse --show-toplevel` against <D>, else the consumer's feature checkout): each
# line as its own call (backslash continuations joined) and each whole block as one call.
# A command the hook denies would stop the flow in a consumer session (review of #46: a
# `python3 -c` chained with a plugin script is denied as "an interpreter command names the
# dev-brain plugin files"). A placeholder this file does not know fails the case, so a new
# one is filled here before it ships.
# shellcheck disable=SC1091,SC2016  # the lib is sourced by path; command text is literal
. "$(dirname "$0")/lib.sh"
make_gh_stub

R=$(mkrepo)                                   # the consumer's feature checkout
D0=$(mkrepo lesson/app-2026-12-09-quote-globs none)
D="$R/.dev-brain-promote.Ab12Cd"
mv "$D0" "$D"
g -C "$D" remote add origin https://github.com/o/dev-brain.git
HEAD_SHA=$(g -C "$D" rev-parse HEAD)
S="$TMPROOT/promote-lesson.Xy12Zw"
mkdir -p "$S"
printf 'staging lesson/app-2026-12-09-quote-globs %s false\n' "$HEAD_SHA" > "$GH_STUB_DIR/lesson_pr"

CHECK="[[ \"\$(git -C $D remote get-url origin)\" =~ ^(https://github\\.com/|git@github\\.com:|ssh://git@github\\.com/)o/dev-brain(\\.git)?\$ ]] && [[ \"\$(git -C $D branch --show-current)\" == lesson/* ]]"
CHECKD=${CHECK//lesson\/\*/lesson-check/*}

# sub <placeholder> <value>: replace every occurrence in FILLED, literally. No ${t//p/r}:
# bash 5.2 reads `&` in the replacement as the match (patsub_replacement), and `&&` is in <CHECK>.
sub() {
  local rest=$FILLED out=""
  while [[ $rest == *"$1"* ]]; do
    out+=${rest%%"$1"*}$2
    rest=${rest#*"$1"}
  done
  FILLED=$out$rest
}

# fill <command text>: the placeholders, longest first.
fill() {
  FILLED=$1
  sub '${CLAUDE_PLUGIN_ROOT}' "$PLUGIN"
  sub '<CHECKD>' "$CHECKD"
  sub '<CHECK>' "$CHECK"
  sub '<FORBID>' "--forbid 'acme/app' --forbid 'app'"
  sub '<owner>/<repo>' o/dev-brain
  sub '<source repo>' acme/app
  sub '<repo name>' app
  sub '<source slug>' app
  sub '<short>' app
  sub '<head sha>' "$HEAD_SHA"
  sub '<staging sha>' "$HEAD_SHA"
  sub '<main sha>' "$HEAD_SHA"
  sub '<number of kept lessons>' 1
  sub '<P|C|D|O|S|F|B|L>' C
  sub '<path:line>' plan_sync/LESSONS.md:3
  sub '<path>' plan_sync/LESSONS.md
  sub '<confirmed draft paths>' "'checks/drafts/x.sh'"
  sub '<line>' 3
  sub '<id k>' C40
  sub '<branch>' lesson/app-2026-12-09-quote-globs
  sub '<date>' 2026-12-09
  sub '<slug>' quote-globs
  sub '<pr>' 77
  sub '<n>' 12
  sub '<k>' 1
  sub '<D>' "$D"
  sub '<S>' "$S"
  sub '<TOP>' "$R"
  sub '{pr-number}' 41
  printf '%s' "$FILLED"
}

# blocks <file> [<from heading> <to heading>]: each ```bash block, NUL-separated, with
# backslash continuations joined.
blocks() {
  awk -v from="${2:-}" -v to="${3:-}" '
    from != "" && index($0, from) == 1 { on = 1 }
    from != "" && to != "" && on && index($0, to) == 1 { on = 0 }
    from == "" { on = 1 }
    !on { next }
    /^[[:space:]]*```bash[[:space:]]*$/ { inb = 1; buf = ""; next }
    inb && /^[[:space:]]*```[[:space:]]*$/ { inb = 0; printf "%s%c", buf, 0; next }
    inb {
      line = $0; sub(/^   /, "", line)
      if (cont) { sub(/^[[:space:]]+/, "", line); buf = buf " " line } else buf = buf (buf == "" ? "" : "\n") line
      cont = 0
      if (buf ~ /\\$/) { sub(/[[:space:]]*\\$/, "", buf); cont = 1 }
    }' "$1"
}

check_block() { # <label> <block text>
  local label=$1 text cwd line n=0
  text=$(fill "$2")
  if grep -qE '<[A-Za-z][A-Za-z0-9 |:/-]*>|\{[a-z-]+\}' <<< "$text"; then
    _record "$label: every placeholder is filled" 1 "unknown placeholder: $(grep -oE '<[A-Za-z][A-Za-z0-9 |:/-]*>|\{[a-z-]+\}' <<< "$text" | head -3 | tr '\n' ' ')"
    return
  fi
  cwd=$R
  grep -qF "\"\$(git rev-parse --show-toplevel)\" = \"$D\"" <<< "$text" && cwd=$D
  expect_bash allow "$label (whole block)" "$text" "$cwd"
  while IFS= read -r line; do
    n=$((n + 1))
    case $line in ''|'#'*) continue ;; esac
    expect_bash allow "$label line $n" "$line" "$cwd"
  done <<< "$text"
}

echo "## promote-lesson.md: every fenced bash command passes the guard hook"
i=0
while IFS= read -r -d '' b; do
  i=$((i + 1))
  check_block "promote-lesson block $i" "$b"
done < <(blocks "$PLUGIN/commands/promote-lesson.md")
if [ "$i" -ge 10 ]; then _record "promote-lesson: blocks found ($i)" 0 ""; else _record "promote-lesson: blocks found" 1 "only $i"; fi

echo "## promote-lesson.md: the commands written inline in its prose pass the guard hook"
for c in 'mv <S>/kept/*-<k>.* <S>/dropped/' \
         'mv <S>/drafts <S>/check-*.txt <S>/check-body.md <S>/dropped/' \
         '<CHECK> && git -C <D> restore --staged --worktree skills/lessons/LESSONS.md' \
         'mkdir <S>/kept <S>/dropped'; do
  if grep -qF -- "\`$c\`" "$PLUGIN/commands/promote-lesson.md" || grep -qxF -- "   $c" "$PLUGIN/commands/promote-lesson.md"; then
    expect_bash allow "inline: $c" "$(fill "$c")" "$R"
  else
    _record "inline: $c is in promote-lesson.md" 1 "not found (update this list with the text)"
  fi
done

echo "## save.md Step 11a: every fenced bash command passes the guard hook"
i=0
while IFS= read -r -d '' b; do
  i=$((i + 1))
  check_block "save Step 11a block $i" "$b"
done < <(blocks "$PLUGIN/commands/save.md" "## Step 11a" "## Step 11:")
if [ "$i" -ge 1 ]; then _record "save Step 11a: blocks found ($i)" 0 ""; else _record "save Step 11a: blocks found" 1 "none"; fi

summary
