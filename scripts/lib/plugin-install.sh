# shellcheck shell=bash disable=SC2034  # PIN_* are set here for the sourcing script
# scripts/lib/plugin-install.sh: the plugin pin and install logic shared by
# scripts/new-app.sh and scripts/update-plugin.sh. Sourced, never run; no
# side effect on load. Bash 3.2 + jq; BSD or GNU tools.
#
# The caller defines say <text> and show_cmd <args...> before calling
# pi_install. Nothing here prints a URL's userinfo or a refused value.
#
#   strip_userinfo <url>        the URL without a scheme://user:secret@ userinfo
#   origin_slug <url>           owner/name (lower case) of a GitHub https/ssh URL, or empty
#   pi_origin_shown <url>       its owner/name or "unreadable: ...": the only form ever printed
#   pi_read_pin <json> <label>  validate a settings.json pin; sets PIN_MKT, PIN_REPO,
#                               PIN_REF, PIN_PLUG and PIN_WARN (keys of plugins of an
#                               undeclared, non-built-in marketplace), or PIN_ERR and returns 1
#   pi_warn_plugins             say one WARNING per PIN_WARN key (never a value)
#   pi_install <plugin id> <repo> <ref>
#                               claude plugin install; on failure marketplace add
#                               <repo>#<ref> --scope project, then install again.
#                               Returns 0, 1 (the add failed) or 2 (the second install failed)
#   pi_settings_class <reference file> <file>
#                               how <file> differs from <reference file>: same (bytes),
#                               reorder (equal as JSON), autoupdate (equal once the
#                               autoUpdate keys under extraKnownMarketplaces are removed on
#                               both sides: the rewrite observed with Claude Code 2.1.331),
#                               other
#   pi_verify_record <plugin id> <project dir> <version or ""> <commit>
#                               reads every install record entry of <plugin id> in
#                               ${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json
#                               (format seen on Claude Code 2.1.331: .plugins[<id>] = [{scope,
#                               version, gitCommitSha, projectPath}]) for that project path, and
#                               every user-level one (no projectPath). Sets PI_REC (ok | mismatch
#                               | noproject | none | unreadable), PI_REC_USER (none | ok | off)
#                               and PI_REC_LINES (one line per entry: scope, version, short
#                               commit). ok = a scope "project" entry exists and EVERY entry for
#                               the path is at <commit> (and <version>, when given). Which entry
#                               Claude Code loads when a user-level one is also there is not
#                               verified, so a user-level entry off the pin is PI_REC_USER=off.

PI_SLUG_STRICT_RE='^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_][A-Za-z0-9._-]*$'
PI_NAME_RE='^[A-Za-z0-9][A-Za-z0-9._-]*$'
PI_PLUG_RE='^[A-Za-z0-9][A-Za-z0-9._-]*@[A-Za-z0-9][A-Za-z0-9._-]*$'
PI_HEX_RE='^[0-9a-f]{40}$'
# Marketplaces built into Claude Code: their plugins need no extraKnownMarketplaces entry.
# `anthropic-plugin-directory` is the built-in entry `claude plugin marketplace list` showed
# with a clean config on Claude Code 2.1.331; `claude-plugins-official` is kept as the
# other name in use for Anthropic's own marketplace.
PI_BUILTIN_MKTS='["anthropic-plugin-directory","claude-plugins-official"]'
# pi_warn_plugins: one WARNING line per PIN_WARN key (after pi_read_pin); never a value.
pi_warn_plugins() {
  local w
  while IFS= read -r w; do
    [ -n "$w" ] && say "WARNING: enabledPlugins $w is a plugin of a marketplace that is neither declared under extraKnownMarketplaces nor built in; not checked here, and it does not stop the run"
  done <<< "$PIN_WARN"
}

# strip_userinfo <url>: the URL without the userinfo of a scheme://user:secret@host/path
# form. Only the authority (between `://` and the first `/` after it) is touched, cut at
# its LAST `@` (a secret may hold `@`); an `@` in the path is not userinfo and stays.
# Used to compare only: a caller never prints a remote URL, only origin_slug's result
# or "unreadable".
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
  [[ $u =~ $PI_SLUG_STRICT_RE ]] && printf '%s' "$u" | tr '[:upper:]' '[:lower:]'
}
# pi_origin_shown <url>: what may be printed for a remote URL: its <owner/name>, or
# "unreadable: ..."; never the URL itself (a token can sit in its userinfo, a query, a
# fragment, or an scp user).
pi_origin_shown() {
  local s
  s=$(origin_slug "$1")
  if [ -n "$s" ]; then printf '%s' "$s"
  elif [ -n "$1" ]; then printf 'unreadable: not a plain GitHub https or ssh URL; the URL is not printed'
  else printf 'unreadable: no origin remote'; fi
}

# pi_plain_names <names, one per line>: ": a b" for the plain names, plus "and N not
# shown" for any that is not plain (a key can hold anything); empty for none.
pi_plain_names() {
  local n out="" hidden=0
  while IFS= read -r n; do
    [ -n "$n" ] || continue
    if [[ $n =~ $PI_NAME_RE ]]; then out="$out $n"; else hidden=$((hidden + 1)); fi
  done <<< "$1"
  [ "$hidden" -eq 0 ] || out="$out (and $hidden not shown: not a plain name)"
  [ -z "$out" ] || printf ':%s' "$out"
}

# pi_read_pin <settings json text> <label, e.g. "the committed .claude/settings.json">:
# each field read on its own (never joined and re-split): exactly one marketplace (a plain
# name), its source `github`, its repo a strict <owner/name>, its ref exactly 40 lower-case
# hex characters; every enabledPlugins entry a plain <plugin>@<marketplace> with a JSON
# boolean value (a string "true" is refused; a refusal names the key, never the value);
# exactly one plugin of that marketplace enabled. Entries of OTHER marketplaces are not
# this script's business and never refuse the pin: one whose marketplace is neither
# declared under extraKnownMarketplaces nor built into Claude Code (PI_BUILTIN_MKTS) is
# listed in PIN_WARN (its JSON-quoted key, one per line) for the caller to warn about.
pi_read_pin() {
  local j=$1 l=$2 mkts n stype srepo sref pcheck badp plugs hex
  PIN_MKT=""; PIN_REPO=""; PIN_REF=""; PIN_PLUG=""; PIN_ERR=""; PIN_WARN=""
  jq -e 'type == "object"' >/dev/null 2>&1 <<< "$j" || { PIN_ERR="$l is not a JSON object"; return 1; }
  mkts=$(jq -r '.extraKnownMarketplaces | if type == "object" then keys[] else empty end' <<< "$j")
  n=$(grep -c . <<< "$mkts")
  [ "$n" -eq 1 ] || { PIN_ERR="$l must declare exactly one marketplace under extraKnownMarketplaces; found $n$(pi_plain_names "$mkts")"; return 1; }
  [[ $mkts =~ $PI_NAME_RE ]] || { PIN_ERR="the marketplace name in $l is not a plain name (letters, digits, '.', '_', '-'; the name is not printed)"; return 1; }
  # shellcheck disable=SC2016  # $k is a jq variable (--arg), not a shell one
  stype=$(jq -r --arg k "$mkts" '.extraKnownMarketplaces[$k].source.source | if type == "string" then . else "" end' <<< "$j" 2>/dev/null)
  # shellcheck disable=SC2016
  srepo=$(jq -r --arg k "$mkts" '.extraKnownMarketplaces[$k].source.repo | if type == "string" then . else "" end' <<< "$j" 2>/dev/null)
  # shellcheck disable=SC2016
  sref=$(jq -r --arg k "$mkts" '.extraKnownMarketplaces[$k].source.ref | if type == "string" then . else "" end' <<< "$j" 2>/dev/null)
  [ "$stype" = github ] || { PIN_ERR="marketplace $mkts: source.source is not github (the value is not printed)"; return 1; }
  [[ $srepo =~ $PI_SLUG_STRICT_RE ]] || { PIN_ERR="marketplace $mkts: source.repo is not a plain <owner/name> (the value is not printed)"; return 1; }
  if ! [[ $sref =~ $PI_HEX_RE ]]; then
    case $sref in *[!0-9a-f]*) hex="not all lower-case hex" ;; '') hex="empty" ;; *) hex="lower-case hex" ;; esac
    PIN_ERR="marketplace $mkts: source.ref is not exactly 40 lower-case hex characters: it has ${#sref} characters, $hex (the pin must be a release commit SHA; the value is not printed)"; return 1
  fi
  # (\A and \z: jq's `$` also matches before a final newline.)
  # One line per entry: "R <reason>" refuses the pin, "W <key>" is a warning.
  pcheck=$(jq -r --arg re '\A[A-Za-z0-9][A-Za-z0-9._-]*@[A-Za-z0-9][A-Za-z0-9._-]*\z' --argjson builtin "$PI_BUILTIN_MKTS" '
    ((.extraKnownMarketplaces | keys) + $builtin) as $mk | .enabledPlugins
    | if type == "object" then to_entries[] | (.key | tojson) as $k | (.key | split("@") | .[1] // "") as $m
        | if (.key | test($re) | not) then "R \($k) is not <plugin>@<marketplace> with plain names"
          elif (.value | type) != "boolean" then "R \($k) has a value that is not the JSON boolean true or false"
          elif ([$mk[] | select(. == $m)] | length) == 0 then "W \($k)"
          else empty end
      elif type == "null" then empty
      else "R enabledPlugins is not an object" end' <<< "$j" 2>/dev/null) || pcheck="R enabledPlugins could not be read"
  badp=$(sed -n 's/^R //p' <<< "$pcheck")
  [ -z "$badp" ] || { PIN_ERR="$l has enabledPlugins entries it refuses: $(printf '%s' "$badp" | tr '\n' ';' | sed 's/;/; /g')"; return 1; }
  PIN_WARN=$(sed -n 's/^W //p' <<< "$pcheck")
  plugs=$(jq -r --arg m "@$mkts" '.enabledPlugins | if type == "object" then to_entries[] | select(.value == true) | .key | select(endswith($m)) else empty end' <<< "$j")
  n=$(grep -c . <<< "$plugs")
  [ "$n" -eq 1 ] || { PIN_ERR="$l must enable exactly one plugin from marketplace $mkts; found $n: $(tr '\n' ' ' <<< "$plugs")"; return 1; }
  if ! [[ $plugs =~ $PI_PLUG_RE ]] || [ "${plugs#*@}" != "$mkts" ]; then
    PIN_ERR="the plugin id '$plugs' in $l is not <name>@$mkts with plain names"; return 1
  fi
  PIN_MKT=$mkts; PIN_REPO=$srepo; PIN_REF=$sref; PIN_PLUG=$plugs
}

# pi_install <plugin id> <repo> <ref>: the ids are checked by pi_read_pin; whether the claude
# CLI accepts '--' before a positional argument is not verified, so none is passed. Exit
# statuses only: claude's output is never parsed.
pi_install() {
  show_cmd claude plugin install "$1" --scope project
  claude plugin install "$1" --scope project && return 0
  say "the install failed (expected in a clone Claude Code has not trusted yet); adding the marketplace at the pin"
  show_cmd claude plugin marketplace add "$2#$3" --scope project
  claude plugin marketplace add "$2#$3" --scope project || return 1
  show_cmd claude plugin install "$1" --scope project
  claude plugin install "$1" --scope project || return 2
}

pi_settings_class() {
  local strip r1 w1 r2 w2
  if cmp -s "$1" "$2"; then printf same; return 0; fi
  strip='if (.extraKnownMarketplaces | type) == "object" then .extraKnownMarketplaces |= with_entries(if (.value | type) == "object" then .value |= del(.autoUpdate) else . end) else . end'
  r1=$(jq -S . "$1" 2>/dev/null) || r1=""; w1=$(jq -S . "$2" 2>/dev/null) || w1=""
  r2=$(jq -S "$strip" "$1" 2>/dev/null) || r2=""; w2=$(jq -S "$strip" "$2" 2>/dev/null) || w2=""
  if [ -n "$w1" ] && [ "$w1" = "$r1" ]; then printf reorder
  elif [ -n "$w2" ] && [ "$w2" = "$r2" ]; then printf autoupdate
  else printf other; fi
}

# pi_entry_line <scope> <version> <sha> <where>: one entry, each field shown only in its
# expected shape (the record is a file other tools write).
pi_entry_line() {
  local sc=$1 v=$2 c=$3
  [[ $sc =~ ^[a-z]+$ ]] || sc="?"
  [[ $v =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || v="?"
  if [[ $c =~ $PI_HEX_RE ]]; then c=${c:0:12}; else c="?"; fi
  printf '  scope=%s version=%s commit=%s (%s)\n' "$sc" "$v" "$c" "$4"
}
pi_verify_record() {
  local rec="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json" rows dir sc pp v c n=0 proj=no bad=no
  PI_REC=unreadable; PI_REC_USER=none; PI_REC_LINES=""
  [ -f "$rec" ] || return 0
  # Fields joined by \037 (unit separator), not a tab: tab is IFS whitespace, so `read`
  # would fold an empty projectPath (a user-level entry) into the next field.
  rows=$(jq -r --arg id "$1" '.plugins[$id] | if type == "array" then .[] elif type == "object" then . elif type == "null" then empty else error("bad") end
    | if type == "object" then . else error("bad") end
    | [.scope, .projectPath, .version, .gitCommitSha] | map(. // "" | tostring | gsub("[\n\r\u001f]"; " ")) | join("\u001f")' "$rec" 2>/dev/null) || return 0
  PI_REC=none
  dir=$(cd "$2" 2>/dev/null && pwd -P) || return 0
  while IFS=$'\037' read -r sc pp v c; do
    [ -n "$sc$pp$v$c" ] || continue
    if [ -z "$pp" ]; then
      PI_REC_LINES="$PI_REC_LINES$(pi_entry_line "$sc" "$v" "$c" "user level")
"
      if [ "$c" = "$4" ] && { [ -z "$3" ] || [ "$v" = "$3" ]; }; then
        [ "$PI_REC_USER" = off ] || PI_REC_USER=ok
      else PI_REC_USER=off; fi
      continue
    fi
    [ -d "$pp" ] && [ "$(cd "$pp" && pwd -P)" = "$dir" ] || continue
    n=$((n + 1))
    PI_REC_LINES="$PI_REC_LINES$(pi_entry_line "$sc" "$v" "$c" "this project")
"
    [ "$sc" = project ] && proj=yes
    if [ "$c" != "$4" ] || { [ -n "$3" ] && [ "$v" != "$3" ]; }; then bad=yes; fi
  done <<< "$rows"
  PI_REC_LINES=${PI_REC_LINES%
}
  if [ "$n" -eq 0 ]; then PI_REC=none
  elif [ "$bad" = yes ]; then PI_REC=mismatch
  elif [ "$proj" = no ]; then PI_REC=noproject
  else PI_REC=ok; fi
}
