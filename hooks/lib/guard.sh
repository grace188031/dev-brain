# shellcheck shell=bash
# shellcheck disable=SC2034  # sourced library: the hooks read these variables
# Shared constants and helpers for the dev-brain guard hooks and
# scripts/ci/wait-green.sh. Sourced, never executed. Bash 3.2, no python3
# (MINGW64-safe); jq when present, a sed fallback otherwise.
#
# These guards catch agent MISTAKES. They are not the security boundary: a hook
# can be edited by the process it guards. The boundary is GitHub required
# checks plus the consumer's Locked Core Check and its user-granted label.
#
# Every project-specific value (locked paths, protected branches, CI rows,
# components) comes from the consumer's .claude/guard.conf, read by
# guard_conf_* below; see hooks/guard.conf.example. Nothing project-specific
# is a literal here.

# The plugin's own root: ${CLAUDE_PLUGIN_ROOT} in a hook process, else
# derived from this file's location. Files under it are guards: an agent edits
# them only with approval, like a locked core file.
GUARD_LIB_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
GUARD_PLUGIN_ROOT=${CLAUDE_PLUGIN_ROOT:-$(cd "$GUARD_LIB_DIR/../.." && pwd -P)}
GUARD_PLUGIN_ROOT=$(cd "$GUARD_PLUGIN_ROOT" 2>/dev/null && pwd -P || printf '%s' "$GUARD_PLUGIN_ROOT")
GUARD_WAIT_GREEN="$GUARD_PLUGIN_ROOT/scripts/ci/wait-green.sh"
# How the hints tell the agent to run wait-green (no ${CLAUDE_PLUGIN_ROOT} in
# the Bash tool's environment, so the absolute path).
GUARD_WAIT_GREEN_CMD="bash $GUARD_WAIT_GREEN"

# Approval and GREEN markers: written by the user (approval) or by
# wait-green.sh (GREEN) only. Any agent write is denied.
GUARD_MARKER_TEXT_ERE='\.(approval|green)-[A-Za-z0-9_]'
GUARD_MARKER_BASENAME_ERE='^\.(approval|green)-'
# The consumer-side guard files, repo-relative ERE: the config and the hook
# wiring. Always in the approval set.
GUARD_CONF_PATHS_ERE='\.claude/guard\.conf|\.claude/settings\.json'

# ── guard.conf ──
# guard_conf_file <dir>: the config of the checkout <dir> is in (a worktree's
# own copy), or empty.
guard_conf_file() {
  local top
  top=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) || return 1
  [ -f "$top/.claude/guard.conf" ] || return 1
  printf '%s/.claude/guard.conf' "$top"
}
# guard_conf_all <KEY>: every value of KEY, one per line, quotes stripped.
# Reads $GUARD_CONF (set by guard_load_conf); no file, no output.
guard_conf_all() {
  [ -n "${GUARD_CONF:-}" ] && [ -f "$GUARD_CONF" ] || return 0
  sed -nE "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$GUARD_CONF" \
    | sed -E "s/^'(.*)'[[:space:]]*(#.*)?\$/\1/; s/^\"(.*)\"[[:space:]]*(#.*)?\$/\1/; s/[[:space:]]+\$//"
}
# guard_conf_get <KEY> [default]: the last value of KEY, or the default.
guard_conf_get() {
  local v
  v=$(guard_conf_all "$1" | tail -1)
  if [ -n "$v" ]; then printf '%s' "$v"; else printf '%s' "${2:-}"; fi
}
# guard_load_conf <dir>: locate the config for <dir>'s checkout and set every
# GUARD_* value the hooks read. Call once, after the hook knows its cwd.
guard_load_conf() {
  GUARD_CONF=$(guard_conf_file "$1" 2>/dev/null || true)
  GUARD_PROTECTED_BRANCHES=$(guard_conf_get GUARD_PROTECTED_BRANCHES main)
  GUARD_DEFAULT_BRANCH=$(guard_conf_get GUARD_DEFAULT_BRANCH main)
  GUARD_INTEGRATION_BRANCH=$(guard_conf_get GUARD_INTEGRATION_BRANCH '')
  GUARD_RELEASE_TAG_ERE=$(guard_join_ere "$(guard_conf_get GUARD_RELEASE_TAG_ERE '')")
  GUARD_LOCKED_PATHS_ERE=$(guard_conf_get GUARD_LOCKED_PATHS_ERE '')
  GUARD_LOCKED_BASENAMES_ERE=$(guard_conf_get GUARD_LOCKED_BASENAMES_ERE '')
  GUARD_EXTRA_APPROVAL_PATHS_ERE=$(guard_conf_get GUARD_EXTRA_APPROVAL_PATHS_ERE '')
  GUARD_APPROVAL_DIRS=$(guard_conf_get GUARD_APPROVAL_DIRS '')
  GUARD_APPROVAL_DIR_ROOTS=$(guard_conf_get GUARD_APPROVAL_DIR_ROOTS '')
  GUARD_THEIRS_FILES_ERE=$(guard_conf_get GUARD_THEIRS_FILES_ERE 'plan\.json$')
  GUARD_APPROVAL_TTL_HOURS=${GUARD_APPROVAL_TTL_HOURS:-$(guard_conf_get GUARD_APPROVAL_TTL_HOURS 24)}
  GUARD_GREEN_MAX_AGE=$(guard_conf_get GUARD_GREEN_MAX_AGE 1800)
  GUARD_PR_MAX_FILES=$(guard_conf_get GUARD_PR_MAX_FILES 25)
  GUARD_PR_MAX_LINES=$(guard_conf_get GUARD_PR_MAX_LINES 600)
  GUARD_TEST_PATH_ERE=$(guard_conf_get GUARD_TEST_PATH_ERE '(^|/)(tests|__tests__)/|\.(test|spec)\.[A-Za-z]+$')
  GUARD_TEST_FILE_TEXT_ERE=$(guard_conf_get GUARD_TEST_FILE_TEXT_ERE '[A-Za-z0-9_./*-]*\.(test|spec)\.[A-Za-z*]+|test_[A-Za-z0-9_*]*\.py')
  GUARD_REVIEW_LABEL=$(guard_conf_get GUARD_REVIEW_LABEL security-reviewed)
  GUARD_SCOPE_ALWAYS_ERE=$(guard_conf_get GUARD_SCOPE_ALWAYS_ERE '(^|/)\.claude/|(^|/)(\.gitignore|CLAUDE\.md)$')
  GUARD_PLAN_DIRS=$(guard_conf_get GUARD_PLAN_DIRS '')
  for v in GUARD_GREEN_MAX_AGE GUARD_PR_MAX_FILES GUARD_PR_MAX_LINES; do
    case ${!v} in ''|*[!0-9]*) printf '[GUARD] %s in %s is not a number; using the default\n' "$v" "${GUARD_CONF:-guard.conf}" >&2 ;; esac
  done
  case $GUARD_GREEN_MAX_AGE in ''|*[!0-9]*) GUARD_GREEN_MAX_AGE=1800 ;; esac
  case $GUARD_PR_MAX_FILES in ''|*[!0-9]*) GUARD_PR_MAX_FILES=25 ;; esac
  case $GUARD_PR_MAX_LINES in ''|*[!0-9]*) GUARD_PR_MAX_LINES=600 ;; esac

  guard_dir_eres
  # Paths an agent edits only with the user's approval: the locked core files,
  # the consumer's guard files and anything the consumer adds, protected
  # directories included. Anchored at both ends by its users (the edit hook,
  # the patch check). The plugin's own files are checked by absolute path
  # (guard_is_plugin_path).
  GUARD_APPROVAL_PATHS_ERE=$(guard_join_ere "$GUARD_LOCKED_PATHS_ERE" "$GUARD_CONF_PATHS_ERE" "$GUARD_EXTRA_APPROVAL_PATHS_ERE" "$GUARD_DIRS_PATH_ERE")
  # The same files as they appear in a command string: any prefix, the plugin
  # root by absolute path, or a bare locked name (the cwd a command runs in is
  # unknown); a bare name under an absolute path (/tmp/auth.ts) is not one of
  # ours. A protected directory counts by its repo-relative path with any
  # prefix, and by its path relative to the root or to an ancestor of the
  # root only bare or ./-prefixed (typed from there): another component's
  # tests/e2e is not the root's.
  # Matched case-insensitively.
  local gt='(^|[[:space:]'"'"'"=:(<>])' rel bare
  rel=$(guard_join_ere "$GUARD_LOCKED_PATHS_ERE" "$GUARD_CONF_PATHS_ERE" "$GUARD_EXTRA_APPROVAL_PATHS_ERE" "$GUARD_DIRS_TEXT_ERE")
  GUARD_LOCKED_TEXT_ERE="(^|[[:space:]'\"=:(<>/])($rel)|$(guard_ere_escape "$GUARD_PLUGIN_ROOT")/"
  if [ -n "$GUARD_LOCKED_BASENAMES_ERE" ]; then
    bare="${gt}(\./)?([^/[:space:]'\"][^[:space:]'\"]*/)?($GUARD_LOCKED_BASENAMES_ERE)"
    GUARD_LOCKED_TEXT_ERE="$GUARD_LOCKED_TEXT_ERE|$bare"
  fi
  [ -n "$GUARD_DIRS_REL_ERE" ] && GUARD_LOCKED_TEXT_ERE="$GUARD_LOCKED_TEXT_ERE|${gt}(\./)?($GUARD_DIRS_REL_ERE)"
  return 0
}
# guard_norm_dir <dir>: <dir> without leading ./ and trailing /.
guard_norm_dir() {
  local d=$1
  while :; do case $d in ./*) d=${d#./} ;; */) d=${d%/} ;; *) break ;; esac; done
  printf '%s' "$d"
}
# The end of a directory name in a command: anything but a name character, so
# the directory itself, dir/, dir" and dir' count and dir-old, dir_x, dir.bak
# do not. One class for every directory form; what follows the / is not
# matched at all, so a file name with a space or a quote cannot end the match
# early.
GUARD_DIR_END_ERE='([^[:alnum:]_.-]|$)'
# guard_dir_eres: from GUARD_APPROVAL_DIRS (repo-relative directories, every
# file under one needs approval) and GUARD_APPROVAL_DIR_ROOTS (directories
# commands are typed from), set
#   GUARD_DIRS_PATH_ERE  dir(/.*)?  for an anchored edit or patch path;
#   GUARD_DIRS_TEXT_ERE  dir<end>   the repo-relative spelling in a command;
#   GUARD_DIRS_REL_ERE   sub<end>   for each dir under a root, its
#                                   root-relative spelling (sub = dir - root/)
#                                   and the spellings typed from each ancestor
#                                   of the root (root a/b/c: c/sub, b/c/sub).
# The hook matches these bare or ./-prefixed only. A command typed from a
# subdirectory of the root (../sub) is not covered.
# Names are literal (ERE-escaped). Entries that normalise to empty or . are
# skipped; check-conf.sh rejects them.
guard_dir_eres() {
  local d r dn rn e sub tail
  GUARD_DIRS_PATH_ERE='' GUARD_DIRS_TEXT_ERE='' GUARD_DIRS_REL_ERE=''
  set -f
  for d in $GUARD_APPROVAL_DIRS; do
    dn=$(guard_norm_dir "$d")
    case $dn in ''|.) continue ;; esac
    e=$(guard_ere_escape "$dn")
    GUARD_DIRS_PATH_ERE="${GUARD_DIRS_PATH_ERE:+$GUARD_DIRS_PATH_ERE|}$e(/.*)?"
    GUARD_DIRS_TEXT_ERE="${GUARD_DIRS_TEXT_ERE:+$GUARD_DIRS_TEXT_ERE|}$e$GUARD_DIR_END_ERE"
    for r in $GUARD_APPROVAL_DIR_ROOTS; do
      rn=$(guard_norm_dir "$r")
      case $rn in ''|.) continue ;; esac
      case $dn in "$rn"/?*) ;; *) continue ;; esac
      # sub, then each trailing part of the root before it (root a/b/c:
      # sub, c/sub, b/c/sub; a/b/c/sub is the repo-relative form).
      sub=${dn#"$rn"/} tail=$rn
      while :; do
        GUARD_DIRS_REL_ERE="${GUARD_DIRS_REL_ERE:+$GUARD_DIRS_REL_ERE|}$(guard_ere_escape "$sub")$GUARD_DIR_END_ERE"
        case $tail in */*) sub="${tail##*/}/$sub"; tail=${tail%/*} ;; *) break ;; esac
      done
    done
  done
  set +f
}
# guard_path_and_parents <path>: <path>, then each parent directory, one per
# line, so an anchored ERE written for a directory (dir(/...)?<end>) matches
# every file under it whatever characters the file's name has.
guard_path_and_parents() {
  local p=$1
  printf '%s\n' "$p"
  while :; do
    case $p in */*) p=${p%/*} ;; *) break ;; esac
    [ -n "$p" ] && printf '%s\n' "$p"
  done
  return 0
}
# guard_join_ere <ere>...: the non-empty arguments joined with |, or a
# never-matching ERE when all are empty.
guard_join_ere() {
  local out="" a
  for a in "$@"; do [ -n "$a" ] && out="${out:+$out|}$a"; done
  printf '%s' "${out:-GUARD_NEVER_MATCHES_7f3a9c}"
}
# guard_ere_escape <text>: <text> as a literal ERE.
guard_ere_escape() { printf '%s' "$1" | sed -e 's/[][\.*^$+?(){}|/]/\\&/g'; }
# guard_is_protected <branch>
guard_is_protected() {
  local b
  [ -n "$1" ] || return 1
  for b in $GUARD_PROTECTED_BRANCHES; do [ "$1" = "$b" ] && return 0; done
  return 1
}
# guard_is_plugin_path <absolute path>: 0 when the path is under the plugin.
guard_is_plugin_path() {
  case $1 in "$GUARD_PLUGIN_ROOT"/*) return 0 ;; esac
  return 1
}
# guard_conf_warning: one line when the checkout has no guard.conf.
guard_conf_warning() {
  [ -z "${GUARD_CONF:-}" ] && printf 'no .claude/guard.conf in this checkout: the dev-brain guards run with defaults (no locked core files, no required CI rows, no stop gates). Copy %s/hooks/guard.conf.example to .claude/guard.conf.\n' "$GUARD_PLUGIN_ROOT"
  return 0
}

# ── Hook input ──
# guard_json <jq path>: read a field from the hook's stdin JSON ($INPUT).
# jq when present; a sed fallback that understands escaped quotes otherwise.
guard_json() {
  if [ -z "${GUARD_NO_JQ:-}" ] && command -v jq >/dev/null 2>&1; then
    printf '%s' "$INPUT" | jq -r ".$1 // empty" 2>/dev/null
    return 0
  fi
  local key=${1##*.}
  printf '%s' "$INPUT" \
    | sed -nE 's/.*"'"$key"'"[[:space:]]*:[[:space:]]*"(([^"\\]|\\.)*)".*/\1/p' | head -1 \
    | sed -e 's/\\\\/@@GUARD_BS@@/g' -e 's/\\"/"/g' -e 's/\\t/	/g' -e 's/\\n/\
/g' -e 's/@@GUARD_BS@@/\\/g'
}

# guard_require_json: fail closed when non-empty stdin is not a JSON object;
# otherwise every field reads empty and every rule passes.
guard_require_json() {
  local t
  t=$(printf '%s' "$INPUT" | tr -d '[:space:]')
  [ -z "$t" ] && return 0
  if [ -z "${GUARD_NO_JQ:-}" ] && command -v jq >/dev/null 2>&1; then
    printf '%s' "$INPUT" | jq -e 'type == "object"' >/dev/null 2>&1 && return 0
  else
    case $t in '{'*'}') return 0 ;; esac
  fi
  printf '[GUARD] Blocked: the hook input is not a JSON object, so no rule can be checked.\n  How to proceed: retry the tool call; if it repeats, tell the user the hook input format changed\n' >&2
  exit 2
}

# ── Checkout helpers ──
# guard_existing_dir <path>: nearest existing directory at or above <path>.
guard_existing_dir() {
  local d=$1
  while [ -n "$d" ] && [ ! -d "$d" ]; do d=$(dirname "$d"); done
  printf '%s' "${d:-.}"
}

# guard_marker_dir <dir>: the MAIN checkout's .claude/, shared by every
# worktree, so a marker written from one worktree is read from all of them.
guard_marker_dir() {
  local common
  common=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  printf '%s/.claude' "$(dirname "$common")"
}

# guard_branch <dir>
guard_branch() { git -C "$1" symbolic-ref --short -q HEAD 2>/dev/null || true; }

# guard_approval_id <dir>: story-58-1 / bug-123 from the branch name, else the
# branch with / replaced by -.
guard_approval_id() {
  local b id
  b=$(guard_branch "$1")
  id=$(printf '%s' "$b" | grep -oE 'story-[0-9]+-[0-9]+[a-z]?|bug-[0-9]+' | head -1)
  [ -z "$id" ] && id=$(printf '%s' "$b" | tr '/' '-')
  printf '%s' "$id"
}

# Approvals expire: a file older than GUARD_APPROVAL_TTL_HOURS, or dated in
# the future, is ignored, so the user never has to delete one.
GUARD_APPROVAL_TTL_HOURS_DEFAULT=24

# guard_mtime <file>: modification time in epoch seconds (GNU or BSD stat).
guard_mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }

# guard_fresh_file <file>: 0 when <file> exists, is not dated more than a
# minute in the future, and is younger than the approval TTL.
guard_fresh_file() {
  local m now ttl=${GUARD_APPROVAL_TTL_HOURS:-$GUARD_APPROVAL_TTL_HOURS_DEFAULT}
  [ -f "$1" ] || return 1
  case $ttl in ''|*[!0-9]*) ttl=$GUARD_APPROVAL_TTL_HOURS_DEFAULT ;; esac
  m=$(guard_mtime "$1") || return 1
  case $m in ''|*[!0-9]*) return 1 ;; esac
  now=$(date +%s)
  [ "$m" -le $((now + 60)) ] && [ $((now - m)) -lt $((ttl * 3600)) ]
}

# guard_approval_files <dir>: the approval file paths that count for <dir>'s
# branch (main checkout first, then this worktree).
guard_approval_files() {
  local id md top
  id=$(guard_approval_id "$1")
  [ -z "$id" ] && return 0
  md=$(guard_marker_dir "$1") && printf '%s\n' "$md/.approval-$id"
  top=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null || true)
  [ -n "$top" ] && printf '%s\n' "$top/.claude/.approval-$id"
  return 0
}

# guard_has_approval <dir>: 0 when the user created .claude/.approval-<id> in
# the main checkout or in this worktree within the TTL.
guard_has_approval() {
  local f
  while IFS= read -r f; do
    [ -n "$f" ] && guard_fresh_file "$f" && return 0
  done < <(guard_approval_files "$1")
  return 1
}

guard_approval_hint() {
  local f id
  id=$(guard_approval_id "$1")
  while IFS= read -r f; do
    if [ -n "$f" ] && [ -f "$f" ]; then
      printf 'the approval .claude/.approval-%s has expired (older than %s h, or dated in the future); ask the user to touch it again in the main checkout (agents cannot write it)' \
        "$id" "${GUARD_APPROVAL_TTL_HOURS:-$GUARD_APPROVAL_TTL_HOURS_DEFAULT}"
      return 0
    fi
  done < <(guard_approval_files "$1")
  printf 'ask the user to create .claude/.approval-%s by hand in the main checkout (agents cannot write it)' "$id"
}

# guard_is_test_path <repo-relative path>
guard_is_test_path() { grep -qE "$GUARD_TEST_PATH_ERE" <<< "$1"; }

# ── wait-green rows (from guard.conf) ──
# guard_expected_rows: the `workflow|name` rows every PR must show
# (GUARD_EXPECTED_ROW, repeatable).
guard_expected_rows() { guard_conf_all GUARD_EXPECTED_ROW; }

# guard_rule_paths_ere <root> <lhs>: the ERE of a GUARD_MUST_PASS left side:
# a literal, or `@<workflow file>:<VAR>` read from the workflow under <root>
# (the VAR='...' line) so the two cannot drift. Returns 1 when the reference
# cannot be read; the caller fails closed.
# VAR is a plain identifier. Only an assignment line counts: optional leading
# whitespace, optional `export `, then exactly VAR='...' (a longer name that
# ends in VAR, or VAR mid-line, is not it), then nothing but spaces or a
# spaced `#` comment; a line that starts the assignment and has anything else
# after the closing quote makes the reference unreadable. A line whose first non-space
# character is `#` never counts, so a commented line is neither a decoy nor a
# value. More than one distinct value among the lines that count: return 1.
guard_rule_paths_ere() {
  local lhs=$2 f var v n
  case $lhs in
    @*)
      lhs=${lhs#@}; f=${lhs%%:*}; var=${lhs#*:}
      [ -n "$f" ] && [ -n "$var" ] && [ "$f" != "$lhs" ] || return 1
      case $var in [A-Za-z_]*) ;; *) return 1 ;; esac
      case $var in *[!A-Za-z0-9_]*) return 1 ;; esac
      [ -r "$1/$f" ] || return 1
      # Every line that starts the assignment must be exactly that assignment: after the closing
      # quote only spaces, or spaces and a `#` comment (`'...'"x"`, `'...'; VAR=...`, `'...'#x`
      # would change or add to the value in the shell).
      n=$(LC_ALL=C grep -cE "^[[:space:]]*(export[[:space:]]+)?${var}='" "$1/$f" 2>/dev/null) || return 1
      [ "$n" -eq "$(LC_ALL=C grep -cE "^[[:space:]]*(export[[:space:]]+)?${var}='[^']*'([[:space:]]*|[[:space:]]+#.*)\$" "$1/$f" 2>/dev/null)" ] || return 1
      v=$(LC_ALL=C sed -nE "s/^[[:space:]]*(export[[:space:]]+)?${var}='([^']*)'([[:space:]]*|[[:space:]]+#.*)\$/\\2/p" "$1/$f" 2>/dev/null | LC_ALL=C sort -u) || return 1
      n=$(printf '%s\n' "$v" | grep -c '')
      [ -n "$v" ] && [ "$n" -eq 1 ] || return 1
      printf '%s' "$v" ;;
    *) [ -n "$lhs" ] || return 1; printf '%s' "$lhs" ;;
  esac
}

# guard_must_pass_rows [root]: read the PR's changed paths on stdin and print
# the required rows that must report `pass`, not `skipping`: for each
# GUARD_MUST_PASS rule (`<paths> => <row> ; <row>`) whose paths match any
# changed file (case-insensitive), its rows. A rule whose paths cannot be read
# prints `!unreadable <lhs>`; wait-green treats that as PENDING (fail closed).
# One grep per rule over the whole list, not per path.
guard_must_pass_rows() {
  local all root=${1:-} rule lhs rows re row
  all=$(cat)
  while IFS= read -r rule; do
    [ -n "$rule" ] || continue
    case $rule in *'=>'*) ;; *) printf '!unreadable %s\n' "$rule"; continue ;; esac
    lhs=${rule%%=>*}; rows=${rule#*=>}
    lhs=$(printf '%s' "$lhs" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
    if ! re=$(guard_rule_paths_ere "$root" "$lhs"); then printf '!unreadable %s\n' "$lhs"; continue; fi
    grep -qiE "$re" <<< "$all" || continue
    printf '%s\n' "$rows" | tr ';' '\n' | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' | while IFS= read -r row; do
      [ -n "$row" ] && printf '%s\n' "$row"
    done
  done < <(guard_conf_all GUARD_MUST_PASS)
  return 0
}

# ── Stop-hook components (from guard.conf) ──
# guard_components: the GUARD_STOP_COMPONENT names, one per line.
guard_components() { guard_conf_all GUARD_STOP_COMPONENT; }
# guard_component <name> <KEY> [default]: GUARD_STOP_<name>_<KEY>.
guard_component() { guard_conf_get "GUARD_STOP_${1}_$2" "${3:-}"; }
