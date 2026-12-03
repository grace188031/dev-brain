#!/usr/bin/env bash
# Stop hook: an agent cannot end its turn with broken code in a component it touched.
# The components, their directories, lint and gate commands come from the
# consumer's .claude/guard.conf (GUARD_STOP_COMPONENT and GUARD_STOP_<name>_*;
# see hooks/guard.conf.example). For each component:
#   - LINT on the changed files that match LINT_ERE (fatal errors only; skipped
#     on the hook's second pass, stop_hook_active);
#   - when a file matching TOUCH_ERE is touched, its GATES run in DIR in order.
#   "Touched" = uncommitted changes plus commits not yet on origin/<integration
#   branch> (or the default branch). Results are cached per component against
#   a hash of the committed trees plus the uncommitted state of INPUTS, in
#   $(git rev-parse --git-dir)/claude-stop/ (outside the worktree). A red
#   result keeps blocking while the tree is unchanged, whatever
#   stop_hook_active says, for at most 3 blocks; then the stop is allowed with
#   a loud STILL RED message.
#   A skip or a give-up (environment missing, STILL RED, STILL BLOCKED) blocks
#   once per tree so the model reads it, then goes to the Stop-hook systemMessage.
#   An ENV directory (node_modules, .venv) counts as installed only when it
#   holds an installation: an entry whose name does not start with a dot (a
#   package; a venv's bin/, lib/, pyvenv.cfg) or a package manager's own
#   dot-entry (.bin .pnpm .modules.yaml .package-lock.json .yarn-state.yml).
#   One holding only dot-entry caches (a dev server's .vite, .cache) is
#   hollow and is treated as missing.
#   A linked worktree without an installed ENV directory borrows the main
#   checkout's (when that one is installed) per BORROW: `link` (a symlink that
#   lives only while this hook runs) or `uv` (UV_PROJECT_ENVIRONMENT +
#   PYTHONPATH). `link` never touches an existing directory: a hollow one
#   skips the lint and the gate with a notice naming it. A branch that changes
#   a DEPS_ERE file cannot be checked with borrowed dependencies and blocks
#   the stop (same 3-block limit) until the worktree has its own.
#   The lint runs only when its tool resolves: the first word on PATH or in
#   <ENV>/bin, and for a wrapped command (`pnpm exec X`, `pnpm X`, `yarn X`,
#   `npx X`, `uv run [flags] X`, `python -m X`, see lint_tool) the tool X on
#   PATH or in <ENV>/.bin or <ENV>/bin; otherwise a "not found ... lint
#   skipped" notice replaces it. A command whose tool word the hook cannot
#   tell, or a component without ENV, runs as written.
#   Each command has a timeout (GUARD_STOP_CMD_TIMEOUT, default 800 s, below the
#   1800 s hook timeout); a timeout is red. GUARD_STOP_TESTS=0 in the user's own
#   environment switches the gates off (lint still runs).
# Receives JSON on stdin.
# Exit 0 = let Claude stop. Exit 2 = force Claude to continue (errors found).
set -uo pipefail
HOOK_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/guard.sh
. "$HOOK_DIR/lib/guard.sh"

# shellcheck disable=SC2034  # read by guard_json
INPUT=$(cat)
CWD=$(guard_json cwd 2>/dev/null || true)
{ [ -n "$CWD" ] && [ -d "$CWD" ]; } || CWD=$PWD
REPO_ROOT=$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null || printf '%s' "$CWD")
guard_load_conf "$REPO_ROOT"

# stop_hook_active: this hook already forced one continuation. The quick lint
# checks are skipped then; the gates below re-check their cached red result.
STOP_ACTIVE=false   # the key itself must be true, not any later field
# A here-string, never a pipe into grep -q under pipefail: grep exits at the
# first match and the writer's SIGPIPE would read as no-match on a large input.
INPUT_FLAT=$(tr -d '\n\r' <<< "$INPUT")
grep -qE '"stop_hook_active"[[:space:]]*:[[:space:]]*true' <<< "$INPUT_FLAT" && STOP_ACTIVE=true

COMPONENTS=$(guard_components)
[ -z "$COMPONENTS" ] && exit 0

# Collect all changed/staged/untracked files (repo-relative, whatever the cwd)
CHANGED=$(git -C "$REPO_ROOT" -c core.quotepath=off diff --no-renames --name-only HEAD 2>/dev/null || true)
STAGED=$(git -C "$REPO_ROOT" -c core.quotepath=off diff --no-renames --cached --name-only 2>/dev/null || true)
UNTRACKED=$(git -C "$REPO_ROOT" -c core.quotepath=off ls-files --others --exclude-standard 2>/dev/null || true)
BASE="origin/${GUARD_INTEGRATION_BRANCH:-$GUARD_DEFAULT_BRANCH}"
git -C "$REPO_ROOT" rev-parse -q --verify "$BASE" >/dev/null 2>&1 || BASE=""
COMMITTED=""
[ -n "$BASE" ] && COMMITTED=$(git -C "$REPO_ROOT" -c core.quotepath=off diff --no-renames --name-only "$BASE...HEAD" 2>/dev/null || true)
ALL_FILES=$(printf '%s\n%s\n%s\n%s' "$CHANGED" "$STAGED" "$UNTRACKED" "$COMMITTED" | sort -u | sed '/^$/d')
[ -z "$ALL_FILES" ] && exit 0   # nothing to check (handles read-only subagents)

ERRORS_FOUND=0
CACHE_DIR="$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-dir 2>/dev/null || echo "$REPO_ROOT/.git")/claude-stop"
mkdir -p "$CACHE_DIR" 2>/dev/null
# Every counter lives here (notice markers, the 3-block red and deps limits),
# so an unwritable dir would block every stop forever: fall back to a per-repo
# temp dir, and with none writable, let the stop through with a message.
if ! { : > "$CACHE_DIR/.probe"; } 2>/dev/null; then
  CACHE_DIR="${TMPDIR:-/tmp}/claude-stop-$(printf '%s' "$REPO_ROOT" | cksum | cut -d' ' -f1)"
  mkdir -p "$CACHE_DIR" 2>/dev/null
  if ! { : > "$CACHE_DIR/.probe"; } 2>/dev/null; then
    printf '{"systemMessage": "[STOP HOOK] no writable cache dir, so the gates did not run. Tell the user."}\n'
    exit 0
  fi
fi

# state_hash <path...>: hash of each path's committed tree plus the uncommitted
# state under them, so a commit elsewhere (docs) keeps the cache. Untracked
# files count by name and content, so a rename reruns.
state_hash() {
  local p f
  {
    for p in "$@"; do echo "$p $(git -C "$REPO_ROOT" rev-parse -q --verify "HEAD:$p" 2>/dev/null || echo none)"; done
    git -C "$REPO_ROOT" diff HEAD -- "$@" 2>/dev/null
    git -C "$REPO_ROOT" ls-files --others --exclude-standard -z -- "$@" 2>/dev/null \
      | while IFS= read -r -d '' f; do printf '%s %s\n' "$f" "$(git -C "$REPO_ROOT" hash-object -- "$f" 2>/dev/null)"; done
  } | git hash-object --stdin
}
# gate_hash <component>: over its INPUTS (default its DIR).
gate_hash() {
  local inputs
  inputs=$(guard_component "$1" INPUTS "$(guard_component "$1" DIR)")
  # shellcheck disable=SC2086  # a configured list of repo paths without spaces
  state_hash $inputs
}

# notice <key> <message>: a skip or a give-up must reach the model, and a Stop
# hook's stdout JSON (systemMessage) reaches only the user. So the first time
# per key (component + tree hash) it blocks the stop with the message; after
# that the stop is allowed and the message goes to systemMessage.
NOTICE_BLOCK=0; SYSMSG=""
notice() {
  local f="$CACHE_DIR/notice-$1"
  echo "[STOP HOOK] $2" >&2
  # Block only when the marker was written; the braces make 2>/dev/null cover
  # the failed > as well.
  if [ -f "$f" ]; then SYSMSG="$SYSMSG${SYSMSG:+ | }$2"
  elif { : > "$f"; } 2>/dev/null; then NOTICE_BLOCK=1
  else SYSMSG="$SYSMSG${SYSMSG:+ | }$2 (notice not recorded: cache dir not writable)"; fi
}

# Borrowed environment links exist only while this hook runs: removed on every
# exit path, and only the links this run made.
NM_LINKS=""; CHILD_PID=""
# shellcheck disable=SC2329  # invoked by the EXIT trap
cleanup() {
  local l
  [ -n "$CHILD_PID" ] && kill -KILL -- "-$CHILD_PID" 2>/dev/null
  for l in $NM_LINKS; do [ -L "$l" ] && unlink "$l" 2>/dev/null; done
  NM_LINKS=""
}
trap cleanup EXIT
trap 'exit 143' TERM INT HUP

MAIN_TOP=$(dirname "$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || echo "$REPO_ROOT/.git")")
CMD_TIMEOUT=${GUARD_STOP_CMD_TIMEOUT:-800}

# run_timed <dir> <command>: output in $OUT; returns 124 on timeout.
run_timed() {
  local log flag pid wd rc
  log=$(mktemp "${TMPDIR:-/tmp}/stop-gate.XXXXXX"); flag="$log.timeout"
  # set -m: the command gets its own process group (pgid = pid), so a timeout
  # kills its children too, not only the shell.
  set -m
  (cd "$1" && exec bash -c "$2") > "$log" 2>&1 &
  pid=$!; CHILD_PID=$pid   # cleanup() kills the group if the hook itself is killed
  set +m
  # Polls once a second and exits with the command, so no sleeper outlives it.
  ( i=0
    while kill -0 "$pid" 2>/dev/null; do
      if [ "$i" -ge "$CMD_TIMEOUT" ]; then touch "$flag"; kill -TERM -- "-$pid" 2>/dev/null; break; fi
      sleep 1; i=$((i + 1))
    done ) >/dev/null 2>&1 &
  wd=$!
  wait "$pid" 2>/dev/null; rc=$?
  kill "$wd" 2>/dev/null; wait "$wd" 2>/dev/null
  [ -f "$flag" ] && kill -KILL -- "-$pid" 2>/dev/null
  CHILD_PID=""
  OUT=$(cat "$log"); [ -f "$flag" ] && rc=124
  rm -f "$log" "$flag"
  return "$rc"
}
# run_gate <name> <dir> <command...>: run each command in <dir>; on failure print
# its last 20 lines and stop at the first failing command.
run_gate() {
  local name=$1 dir=$2 green red hash cmd rc count=0
  shift 2
  mkdir -p "$CACHE_DIR"
  green="$CACHE_DIR/green-$name"; red="$CACHE_DIR/red-$name"
  hash=$(gate_hash "$name")
  [ -f "$green" ] && [ "$(cat "$green")" = "$hash" ] && return 0
  if [ -f "$red" ] && [ "$(head -1 "$red")" = "$hash" ]; then
    count=$(sed -n 2p "$red")
    if [ "${count:-0}" -ge 3 ]; then
      sed -n '3,$p' "$red" >&2
      notice "stillred-$name-$hash" "STILL RED: the $name gate has failed on this tree for 3 blocked stops ($(sed -n 3p "$red")); the turn ends with it red. Tell the user."
      return 0
    fi
    # Replayed whatever stop_hook_active says.
    printf '%s\n%s\n' "$hash" "$((count + 1))" > "$red.new"; sed -n '3,$p' "$red" >> "$red.new"; mv "$red.new" "$red"
    echo "[STOP HOOK] $name is still red on an unchanged tree (block $((count + 1)) of 3):" >&2
    sed -n '3,$p' "$red" >&2
    ERRORS_FOUND=1
    return 0
  fi
  for cmd in "$@"; do
    run_timed "$dir" "$cmd"; rc=$?
    if [ "$rc" -ne 0 ]; then
      { printf '%s\n%s\n' "$hash" "$((count + 1))"
        if [ "$rc" -eq 124 ]; then echo "'$cmd' timed out after ${CMD_TIMEOUT}s (last 20 lines):"
        else echo "'$cmd' failed (last 20 lines):"; fi
        printf '%s\n' "$OUT" | tail -20; } > "$red"
      echo "[STOP HOOK] $name:" >&2
      sed -n '3,$p' "$red" >&2
      ERRORS_FOUND=1
      return 0
    fi
  done
  rm -f "$red"
  printf '%s' "$hash" > "$green"
}
# deps_block <component>: borrowed dependencies cannot check a branch that
# changes them. Blocks at most 3 times per tree.
deps_block() {
  local f="$CACHE_DIR/deps-$1" key n=0
  key=$(gate_hash "$1")
  [ -f "$f" ] && [ "$(head -1 "$f")" = "$key" ] && n=$(sed -n 2p "$f")
  if [ "${n:-0}" -ge 3 ]; then
    notice "stillblocked-$1-$key" "STILL BLOCKED: $1 dependencies changed and this worktree still borrows the main checkout's; the $1 gate did not run. Tell the user."
    return 0
  fi
  printf '%s\n%s\n' "$key" "$((n + 1))" > "$f"
  echo "[STOP HOOK] dependencies changed on this branch: run pnpm install (or uv sync) in this worktree before stopping ($1 gate; block $((n + 1)) of 3)." >&2
  [ -L "$REPO_ROOT/$2/$3" ] && echo "  First remove the $2/$3 symlink to the main checkout, or the install writes into the main checkout's environment." >&2
  ERRORS_FOUND=1
}
# resolve_cmd <command> <env dir>: a command word missing from PATH is looked
# up in <env dir>/bin (ruff and uv live in a venv); the rest is unchanged.
resolve_cmd() {
  local w=${1%% *} rest=""
  case $1 in *' '*) rest=" ${1#* }" ;; esac
  if [ -n "$w" ] && ! command -v "$w" >/dev/null 2>&1 && [ -n "$2" ] && [ -x "$2/bin/$w" ]; then
    printf "'%s'%s" "$2/bin/$w" "$rest"
  else
    printf '%s' "$1"
  fi
}
# env_installed <dir>: <dir> holds an installation (see the header), not only
# a tool's cache. Reads names only; never changes the directory.
env_installed() {
  local e
  [ -d "$1" ] || return 1
  for e in "$1"/* "$1/.bin" "$1/.pnpm" "$1/.modules.yaml" "$1/.package-lock.json" "$1/.yarn-state.yml"; do
    { [ -e "$e" ] || [ -L "$e" ]; } && return 0
  done
  return 1
}
# lint_tool <command> <component dir>: sets LINT_TOOL to the tool a wrapped
# command runs and LINT_TOOL_MOD=1 when it is a `python -m` module; LINT_TOOL
# stays empty when the command is not wrapped or the tool word is unclear
# (quotes or shell syntax, an option the hook does not know, `pnpm <script>`
# naming a package.json key, `npm run`, `dlx`).
lint_tool() {
  local i=1 t re='^[A-Za-z0-9][A-Za-z0-9._+-]*$'
  local -a LW
  LINT_TOOL=""; LINT_TOOL_MOD=0
  case $1 in *[\'\"\`\$\\\;\|\&\<\>\(\)\*\?]*) return 0 ;; esac
  read -r -a LW <<< "$1"
  case ${LW[0]:-} in
    pnpm|yarn|bun)
      case ${LW[1]:-} in
        exec|x) i=2 ;;
        ''|-*|run|run-script|test|t|start|dlx|create|install|i|add) return 0 ;;
        *) [[ ${LW[1]} =~ $re ]] || return 0
           # `pnpm X` runs a script X when one exists: a tool only when DIR
           # has a package.json that does not name X at all.
           [ -f "$2/package.json" ] || return 0
           grep -qE "\"${LW[1]}\"[[:space:]]*:" "$2/package.json" && return 0 ;;
      esac ;;
    npm) [ "${LW[1]:-}" = exec ] || return 0; i=2 ;;
    npx|pnpx|bunx) i=1 ;;
    poetry|pipenv|pdm) [ "${LW[1]:-}" = run ] || return 0; i=2 ;;
    uv)
      [ "${LW[1]:-}" = run ] || return 0; i=2
      while :; do
        case ${LW[$i]:-} in
          --no-sync|--frozen|--locked|--offline|--isolated|--no-project|--no-dev|--all-extras|--active|--exact|--no-config|--no-cache|-q|--quiet|-v|--verbose) i=$((i + 1)) ;;
          *) break ;;
        esac
      done ;;
    python|python3|python3.[0-9]*) i=0 ;;
    *) return 0 ;;
  esac
  [ "${LW[$i]:-}" = -- ] && i=$((i + 1))
  t=${LW[$i]:-}
  case $t in
    python|python3|python3.[0-9]*)
      [ "${LW[$((i + 1))]:-}" = -m ] || return 0
      t=${LW[$((i + 2))]:-}; LINT_TOOL_MOD=1 ;;
  esac
  [[ $t =~ $re ]] || { LINT_TOOL_MOD=0; return 0; }
  LINT_TOOL=$t
}
# tool_found <tool> <env dir> <module 0/1>: on PATH, in <env>/.bin or
# <env>/bin, or (a module) in <env>'s site-packages.
tool_found() {
  local p
  command -v "$1" >/dev/null 2>&1 && return 0
  { [ -x "$2/.bin/$1" ] || [ -x "$2/bin/$1" ]; } && return 0
  if [ "$3" = 1 ]; then
    for p in "$2"/lib/python*/site-packages/"$1" "$2"/lib/python*/site-packages/"$1".py; do
      [ -e "$p" ] && return 0
    done
  fi
  return 1
}
# split_cmds <list>: ` ; `-separated commands, one per line, trimmed.
split_cmds() { printf '%s\n' "$1" | tr ';' '\n' | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' | sed '/^$/d'; }

for C in $COMPONENTS; do
  DIR=$(guard_component "$C" DIR)
  if [ -z "$DIR" ]; then notice "nodir-$C" "component $C has no GUARD_STOP_${C}_DIR in .claude/guard.conf; its gate did not run. Tell the user."; continue; fi
  CDIR="$REPO_ROOT/$DIR"
  TOUCH_ERE=$(guard_component "$C" TOUCH_ERE "^$(guard_ere_escape "$DIR")/")
  LINT=$(guard_component "$C" LINT); LINT_ERE=$(guard_component "$C" LINT_ERE)
  GATES=$(guard_component "$C" GATES)
  ENV=$(guard_component "$C" ENV); BORROW=$(guard_component "$C" BORROW none)
  DEPS_ERE=$(guard_component "$C" DEPS_ERE)
  TOUCHED=$(grep -m1 -E "$TOUCH_ERE" <<< "$ALL_FILES" || true)
  LINT_FILES=""
  if [ -n "$LINT" ] && [ -n "$LINT_ERE" ]; then
    LINT_FILES=$(grep -E "$LINT_ERE" <<< "$ALL_FILES" | grep -E "^$(guard_ere_escape "$DIR")/" | sed "s|^$DIR/||" || true)
  fi
  [ -z "$TOUCHED" ] && [ -z "$LINT_FILES" ] && continue
  [ -d "$CDIR" ] || continue

  # ── Environment: own, borrowed from the main checkout, or missing ──
  ENV_DIR=""; PREFIX=""; ENV_STATE=own; HOLLOW=""
  if [ -n "$ENV" ]; then
    MAIN_ENV="$MAIN_TOP/$DIR/$ENV"
    if [ -L "$CDIR/$ENV" ] && [ "$(readlink "$CDIR/$ENV")" = "$MAIN_ENV" ]; then ENV_STATE=borrowed; ENV_DIR=$MAIN_ENV
    elif env_installed "$CDIR/$ENV"; then ENV_STATE=own; ENV_DIR="$CDIR/$ENV"
    else
      # Present but hollow (only a tool's cache, such as .vite): not installed.
      { [ -e "$CDIR/$ENV" ] || [ -L "$CDIR/$ENV" ]; } && HOLLOW="$DIR/$ENV holds no installation, only dot-entries such as a tool cache"
      if [ "$MAIN_TOP" != "$REPO_ROOT" ] && env_installed "$MAIN_ENV" && [ "$BORROW" != none ]; then ENV_STATE=borrow; ENV_DIR=$MAIN_ENV
      else ENV_STATE=none; fi
    fi
    if [ "$ENV_STATE" = none ]; then
      if [ -n "$HOLLOW" ]; then
        notice "env-$C-$(gate_hash "$C")" "$C environment missing ($HOLLOW; none to borrow from the main checkout), lint and gate skipped. Tell the user to install the $C dependencies in $DIR; the $C gate did not run."
      else
        notice "env-$C-$(gate_hash "$C")" "$C environment missing (no $DIR/$ENV here or in the main checkout), lint and gate skipped. Tell the user the $C gate did not run."
      fi
      continue
    fi
    if [ "$ENV_STATE" != own ] && [ -n "$DEPS_ERE" ] && grep -qE "$DEPS_ERE" <<< "$ALL_FILES"; then
      deps_block "$C" "$DIR" "$ENV"
      continue
    fi
    if [ "$ENV_STATE" = borrow ]; then
      case $BORROW in
        link)
          # ln -s onto an existing directory would link INSIDE it; the hook
          # never removes or replaces a directory of the consumer's.
          if [ -n "$HOLLOW" ]; then
            notice "env-$C-$(gate_hash "$C")" "$C environment missing ($HOLLOW, so the main checkout's $ENV cannot be linked in its place), lint and gate skipped. Tell the user: install the $C dependencies in $DIR, or delete that directory (the hook never does) so the main checkout's is borrowed; the $C gate did not run."
            continue
          fi
          if ln -s "$MAIN_ENV" "$CDIR/$ENV" 2>/dev/null; then NM_LINKS="$NM_LINKS $CDIR/$ENV"
          else notice "env-$C-$(gate_hash "$C")" "$C environment missing (could not link $DIR/$ENV to the main checkout's), gate skipped. Tell the user the $C gate did not run."; continue; fi
          echo "[STOP HOOK] note: $C gate uses the main checkout's $ENV." >&2 ;;
        uv)
          # The borrowed venv holds an editable install of the MAIN checkout's
          # package; PYTHONPATH puts this worktree's copy first, so the gate
          # tests the code under review.
          PREFIX="UV_PROJECT_ENVIRONMENT='$MAIN_ENV' PYTHONPATH='$CDIR'\${PYTHONPATH:+:\$PYTHONPATH} "
          echo "[STOP HOOK] note: $C gate uses the main checkout's $ENV." >&2 ;;
        *) notice "env-$C-$(gate_hash "$C")" "$C environment missing (no $DIR/$ENV here; BORROW=$BORROW is not link or uv), gate skipped. Tell the user the $C gate did not run."; continue ;;
      esac
    fi
  fi

  # ── Quick lint of the changed files (fatal errors only) ──
  if [ -n "$LINT_FILES" ] && [ "$STOP_ACTIVE" = false ]; then
    FILES=""
    while IFS= read -r f; do
      [ -n "$f" ] && [ -f "$CDIR/$f" ] && FILES="$FILES $f"
    done <<< "$LINT_FILES"
    LINT_CMD=$(resolve_cmd "$LINT" "$ENV_DIR")
    if [ -n "$FILES" ]; then
      W=${LINT%% *}
      if ! command -v "$W" >/dev/null 2>&1 && ! { [ -n "$ENV_DIR" ] && [ -x "$ENV_DIR/bin/$W" ]; }; then
        notice "lint-$C-$(gate_hash "$C")" "$W not found (PATH or $DIR/${ENV:-bin}), $C lint skipped. Tell the user."
      elif [ -n "$ENV_DIR" ] && lint_tool "$LINT" "$CDIR" && [ -n "$LINT_TOOL" ] && ! tool_found "$LINT_TOOL" "$ENV_DIR" "$LINT_TOOL_MOD"; then
        # A wrapper (pnpm exec, uv run) that cannot find the linter fails like
        # a lint error; a missing tool is a skip, not a red lint.
        notice "lint-$C-$(gate_hash "$C")" "$LINT_TOOL not found (PATH, $DIR/$ENV/.bin or $DIR/$ENV/bin), $C lint skipped. Tell the user."
      else
        # shellcheck disable=SC2086  # the file list is word-split on purpose
        LINT_OUT=$(cd "$CDIR" && bash -c "$PREFIX$LINT_CMD$FILES" 2>&1) || {
          echo "[STOP HOOK] Fatal errors detected ($C lint, $LINT):" >&2
          echo "$LINT_OUT" >&2
          ERRORS_FOUND=1
        }
      fi
    fi
  fi

  # ── The touched component's gates ──
  if [ -n "$TOUCHED" ] && [ -n "$GATES" ] && [ "${GUARD_STOP_TESTS:-1}" != 0 ]; then
    CMDS=()
    while IFS= read -r cmd; do
      [ -n "$cmd" ] && CMDS+=("$PREFIX$(resolve_cmd "$cmd" "$ENV_DIR")")
    done < <(split_cmds "$GATES")
    [ "${#CMDS[@]}" -gt 0 ] && run_gate "$C" "$CDIR" "${CMDS[@]}"
  fi
done

if [ "$ERRORS_FOUND" -eq 1 ]; then
  echo "Fix these errors before continuing." >&2
  exit 2
fi
if [ "$NOTICE_BLOCK" -eq 1 ]; then
  echo "Report the [STOP HOOK] lines above to the user, then end the turn again; the next stop on this tree is allowed." >&2
  exit 2
fi
if [ -n "$SYSMSG" ]; then
  # Stop-hook JSON on exit 0: systemMessage is shown to the user.
  printf '{"systemMessage": "%s"}\n' "$(printf '[STOP HOOK] %s' "$SYSMSG" | tr -d '\000-\037' | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"
fi
exit 0
