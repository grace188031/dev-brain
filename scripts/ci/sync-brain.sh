#!/usr/bin/env bash
# sync-brain.sh [--check] [--force-defaults] [--root <consumer checkout>] [--template <dir>]
#
# Refreshes, in a consumer repository, the files GitHub cannot load from a
# plugin: the CI workflows and scripts, the Dependabot and CI-tool pins,
# .semgrepignore, the two always-on rules (.claude/rules/merge-gates.md,
# consoles.md) and the dev-brain core of CLAUDE.md. The source is this
# plugin's template/ directory at the pinned dev-brain version; the list of
# files is template/sync-brain.manifest. Nothing else is touched.
#
# Keep blocks: a consumer's copy may own regions between
#   # sync-brain:keep <name>   ...   # sync-brain:end <name>
# (or <!-- sync-brain:keep <name> --> ... <!-- sync-brain:end <name> --> in
# Markdown). When both the template and the consumer's existing file carry a
# block of the same name, the consumer's lines inside it are preserved; a
# block the template no longer has is dropped with a warning.
#
# Keep pre-check (both modes, before any write): a consumer file that EXISTS
# with no keep markers at all, while the template's copy has at least one, is
# a consumer that never synced; a sync would replace its project values with
# the template defaults. The script names each such file and exits 4, unless
# --force-defaults is given (those files then take the template defaults).
# A file absent in the consumer is simply created; it is not a failure.
#
# Keep report (--check only, stdout, only for a file with a difference):
#   sync-brain: keep: <rel>: new file, created from the template
#   sync-brain: keep: <rel>: consumer has: <names, space-separated, or (none)>
#   sync-brain: keep: <rel>: template has: <names or (none)>
#   sync-brain: keep: <rel>: lacks <name>: would take the template default
#   sync-brain: keep: <rel>: extra <name>: would be dropped
# and, on stderr in both modes, for each exit-4 file:
#   sync-brain: keep: <rel>: no keep markers; template has: <names>
#
# CLAUDE.md: the content between <!-- dev-brain:core:start --> and
# <!-- dev-brain:core:end --> is replaced by template/CLAUDE.core.md. Without
# both markers the script exits 3 with the lines to add BEFORE it writes any
# file (in --check mode after printing the drift lines), so a project's own
# sections and files are never overwritten.
#
# Prints a unified diff for every file it changes (for the PR body), then one
# summary line. Running it twice is a no-op ("sync-brain: no changes").
# Exit 0 = done (or nothing to do); 1 = --check found drift; 2 = usage or a
# missing template; 3 = CLAUDE.md markers missing; 4 = keep markers missing.
# --check prints everything (keep report, drift lines, messages), then exits
# 3, else 4, else 1; a write run checks 3, then 4, before writing anything.
# Bash 3.2 + awk; no python. Never run from inside the plugin itself.
set -uo pipefail

PLUGIN=$(cd "$(dirname "$0")/../.." && pwd -P)
TEMPLATE="$PLUGIN/template"
ROOT=""
CHECK=no
FORCE=no
while [ $# -gt 0 ]; do
  case $1 in
    --check) CHECK=yes; shift ;;
    --force-defaults) FORCE=yes; shift ;;
    --root) ROOT=$2; shift 2 ;;
    --template) TEMPLATE=$2; shift 2 ;;
    -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1 { print }' "$0"; exit 0 ;;
    *) echo "sync-brain: unknown option $1" >&2; exit 2 ;;
  esac
done
[ -n "$ROOT" ] || ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "sync-brain: run inside the consumer repository or pass --root" >&2; exit 2; }
ROOT=$(cd "$ROOT" && pwd -P)
[ "$ROOT" = "$PLUGIN" ] && { echo "sync-brain: refusing to sync the plugin into itself" >&2; exit 2; }
[ -f "$TEMPLATE/sync-brain.manifest" ] || { echo "sync-brain: no manifest at $TEMPLATE/sync-brain.manifest" >&2; exit 2; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/sync-brain.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
CHANGED=0; DRIFT=0; WARN=0

# keep_names <file>: the block names in order.
keep_names() {
  awk 'match($0, /sync-brain:keep[ \t]+[a-z0-9-]+/) { s = substr($0, RSTART, RLENGTH); sub(/sync-brain:keep[ \t]+/, "", s); print s }' "$1" 2>/dev/null
}
# keep_body <file> <name>: the lines strictly between the block's markers.
keep_body() {
  awk -v n="$2" '
    inb && $0 ~ ("sync-brain:end[ \t]+" n "([^a-z0-9-]|$)") { inb = 0; next }
    inb { print; next }
    $0 ~ ("sync-brain:keep[ \t]+" n "([^a-z0-9-]|$)") { inb = 1 }
  ' "$1"
}
# merge <template file> <consumer file> > merged: the template with the
# consumer's keep-block bodies.
merge() {
  local t=$1 c=$2 n bodies="$TMP/bodies"
  rm -rf "$bodies"; mkdir -p "$bodies"
  if [ -f "$c" ]; then
    while IFS= read -r n; do
      [ -n "$n" ] || continue
      if grep -qE "sync-brain:keep[ \t]+$n([^a-z0-9-]|\$)" "$t"; then
        keep_body "$c" "$n" > "$bodies/$n"
      else
        echo "sync-brain: warning: $c keeps block '$n', which the template no longer has; its lines are dropped" >&2
        WARN=$((WARN + 1))
      fi
    done < <(keep_names "$c")
  fi
  awk -v bodies="$bodies" '
    function bodyfile(n) { return bodies "/" n }
    inb && $0 ~ ("sync-brain:end[ \t]+" cur "([^a-z0-9-]|$)") { print; inb = 0; next }
    inb { if (!use) print; next }
    match($0, /sync-brain:keep[ \t]+[a-z0-9-]+/) {
      cur = substr($0, RSTART, RLENGTH); sub(/sync-brain:keep[ \t]+/, "", cur)
      print; inb = 1; use = 0
      f = bodyfile(cur)
      if ((getline line < f) >= 0) {
        use = 1; close(f)
        while ((getline line < f) > 0) print line
        close(f)
      }
      next
    }
    { print }
  ' "$t"
}
# A body file exists for every consumer block we extracted, even when empty;
# awk's getline on a missing file returns -1, on an empty file 0.

# apply <relative path> <merged content file>
apply() {
  local rel=$1 new=$2 dst="$ROOT/$1"
  if [ -f "$dst" ] && cmp -s "$dst" "$new"; then return 0; fi
  if [ "$CHECK" = yes ]; then
    echo "sync-brain: drift: $rel"; DRIFT=$((DRIFT + 1)); return 0
  fi
  echo "--- sync-brain: $rel"
  diff -u --label "a/$rel" --label "b/$rel" "${dst:-/dev/null}" "$new" 2>/dev/null || true
  mkdir -p "$(dirname "$dst")"
  cp "$new" "$dst"
  [ -x "$TEMPLATE/$rel" ] && chmod +x "$dst"
  CHANGED=$((CHANGED + 1))
}

# ── pre-check: the CLAUDE.md core markers, before anything is written ──
CORE="$TEMPLATE/CLAUDE.core.md"
CM="$ROOT/CLAUDE.md"
START='<!-- dev-brain:core:start -->'; END='<!-- dev-brain:core:end -->'
MARKERS=ok
if [ -f "$CORE" ]; then
  if [ ! -f "$CM" ] || ! grep -qF "$START" "$CM" || ! grep -qF "$END" "$CM"; then MARKERS=missing; fi
fi
markers_msg() {
  echo "sync-brain: CLAUDE.md has no dev-brain core markers; add these two lines where the shared core should go and run again:" >&2
  printf '  %s\n  %s\n' "$START" "$END" >&2
}

# ── pre-flight over the manifest, before anything is written: validate every
# path and compare keep-block names per file (see "Keep pre-check" above) ──
# uniq_names <file>: keep_names without repeats, one per line.
uniq_names() { keep_names "$1" | awk '!seen[$0]++'; }
# words <list>: a newline list on one line, or (none).
words() { if [ -n "$1" ]; then printf '%s' "$1" | tr '\n' ' ' | sed 's/ $//'; else printf '(none)'; fi; }
# missing_from <list a> <list b>: the names of a that b lacks.
missing_from() { printf '%s\n' "$1" | while IFS= read -r n; do [ -n "$n" ] && ! printf '%s\n' "$2" | grep -qxF "$n" && echo "$n"; done; }
KEEPFAIL=0
: > "$TMP/paths"
while IFS= read -r rel; do
  rel=${rel%%#*}; rel=$(printf '%s' "$rel" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
  [ -n "$rel" ] || continue
  case $rel in /*|*..*) echo "sync-brain: manifest path '$rel' must be relative without .." >&2; exit 2 ;; esac
  if [ ! -f "$TEMPLATE/$rel" ]; then echo "sync-brain: manifest names $rel but template/$rel is missing" >&2; exit 2; fi
  printf '%s\n' "$rel" >> "$TMP/paths"
  tn=$(uniq_names "$TEMPLATE/$rel"); cn=""
  if [ ! -f "$ROOT/$rel" ]; then
    [ -n "$tn" ] && [ "$CHECK" = yes ] && echo "sync-brain: keep: $rel: new file, created from the template"
    continue
  fi
  cn=$(uniq_names "$ROOT/$rel")
  [ -n "$tn$cn" ] || continue
  if [ -z "$cn" ]; then
    echo "sync-brain: keep: $rel: no keep markers; template has: $(words "$tn")" >&2
    KEEPFAIL=$((KEEPFAIL + 1))
  fi
  lacks=$(missing_from "$tn" "$cn"); extra=$(missing_from "$cn" "$tn")
  if [ "$CHECK" = yes ] && [ -n "$lacks$extra" ]; then
    echo "sync-brain: keep: $rel: consumer has: $(words "$cn")"
    echo "sync-brain: keep: $rel: template has: $(words "$tn")"
    printf '%s\n' "$lacks" | while IFS= read -r n; do [ -n "$n" ] && echo "sync-brain: keep: $rel: lacks $n: would take the template default"; done
    printf '%s\n' "$extra" | while IFS= read -r n; do [ -n "$n" ] && echo "sync-brain: keep: $rel: extra $n: would be dropped"; done
  fi
done < "$TEMPLATE/sync-brain.manifest"
[ "$FORCE" = yes ] && KEEPFAIL=0
keep_msg() {
  echo "sync-brain: $KEEPFAIL file(s) exist without any sync-brain:keep markers while the template has some; a sync would replace their project values with the template defaults. Wrap those values in the template's keep blocks and run again, or pass --force-defaults to take the defaults." >&2
}
if [ "$CHECK" = no ]; then
  [ "$MARKERS" = missing ] && { markers_msg; exit 3; }
  [ "$KEEPFAIL" -gt 0 ] && { keep_msg; exit 4; }
fi

# ── the manifest ──
while IFS= read -r rel; do
  merge "$TEMPLATE/$rel" "$ROOT/$rel" > "$TMP/merged"
  apply "$rel" "$TMP/merged"
done < "$TMP/paths"

# ── CLAUDE.md core (only with both markers; --check reports their absence below) ──
if [ -f "$CORE" ] && [ "$MARKERS" = ok ]; then
  awk -v start="$START" -v end="$END" -v core="$CORE" '
    $0 == start { print; while ((getline line < core) > 0) print line; close(core); skip = 1; next }
    $0 == end { skip = 0 }
    !skip { print }
  ' "$CM" > "$TMP/claude.md"
  apply CLAUDE.md "$TMP/claude.md"
fi

if [ "$CHECK" = yes ]; then
  [ "$DRIFT" -gt 0 ] && echo "sync-brain: $DRIFT file(s) differ from the pinned dev-brain template"
  [ "$MARKERS" = missing ] && markers_msg
  [ "$KEEPFAIL" -gt 0 ] && keep_msg
  [ "$MARKERS" = missing ] && exit 3
  [ "$KEEPFAIL" -gt 0 ] && exit 4
  [ "$DRIFT" -gt 0 ] && exit 1
  echo "sync-brain: no drift"; exit 0
fi
if [ "$CHANGED" -eq 0 ]; then echo "sync-brain: no changes"; else echo "sync-brain: $CHANGED file(s) updated; review the diff above and open a PR"; fi
[ "$WARN" -gt 0 ] && echo "sync-brain: $WARN warning(s) above" >&2
exit 0
