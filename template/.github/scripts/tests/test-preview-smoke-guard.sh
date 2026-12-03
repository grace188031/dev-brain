#!/usr/bin/env bash
# story-58-3: self-test for preview-smoke-guard.sh. Every fixture event that
# must NOT get the bypass header asserts run=false and no base_url line, so a
# guard change that lets a foreign host or creator through turns this red.
# Run: bash .github/scripts/tests/test-preview-smoke-guard.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
GUARD="$HERE/../preview-smoke-guard.sh"
TMP="$(mktemp -d)"
trap 'python3 -c "import shutil,sys; shutil.rmtree(sys.argv[1], ignore_errors=True)" "$TMP"' EXIT
fail=0

export VERCEL_PROJECT=example-app VERCEL_TEAM_SLUG=acme-team PREVIEW_CUSTOM_HOST=preview.example.com

# event <state> <environment> <creator> <creator type> <status creator> <environment_url> <target_url>
event() {
  jq -n --arg s "$1" --arg e "$2" --arg c "$3" --arg t "$4" --arg sc "$5" --arg eu "$6" --arg tu "$7" \
    '{deployment_status: {state: $s, creator: {login: $sc}, environment_url: $eu, target_url: $tu},
      deployment: {environment: $e, creator: {login: $c, type: $t}}}' > "$TMP/event.json"
}

# expect <name> <run> <reason> [base_url]
expect() {
  local out
  out=$(bash "$GUARD" "$TMP/event.json")
  local want="run=$2"$'\n'"reason=$3"
  if [ "$2" = "true" ]; then want="$want"$'\n'"base_url=$4"; fi
  if [ "$out" = "$want" ]; then
    echo "ok   $1"
  else
    echo "FAIL $1: got [$out] want [$want]"
    fail=1
  fi
}

GOOD=https://example-app-abc123xyz-acme-team.vercel.app
BOT='vercel[bot]'

event success Preview "$BOT" Bot "$BOT" "$GOOD" "$GOOD"
expect "vercel preview, own host" true ok "$GOOD"

event success "Preview – example-app" "$BOT" Bot "$BOT" "" "$GOOD/some/path?x=1"
expect "monorepo env name, target_url fallback, path dropped" true ok "$GOOD"

event success Preview "$BOT" Bot "$BOT" "https://preview.example.com" ""
expect "custom preview host" true ok "https://preview.example.com"

event success Preview "$BOT" Bot "$BOT" "https://evil.example.net" "$GOOD"
expect "foreign environment_url host (header not sent)" false foreign_host

event success Preview "$BOT" Bot "$BOT" "https://example-app-abc-other-team.vercel.app" ""
expect "same project name, other team (header not sent)" false foreign_host

event success Preview "$BOT" Bot "$BOT" "https://example-app-abc-acme-team.vercel.app.evil.net" ""
expect "suffix-appended host (header not sent)" false foreign_host

event success Preview "$BOT" Bot "$BOT" "https://evil.net@example-app-abc-acme-team.vercel.app" ""
expect "userinfo trick (header not sent)" false bad_url

event success Preview "$BOT" Bot "$BOT" "http://example-app-abc-acme-team.vercel.app" ""
expect "plain http (header not sent)" false bad_url

event success Preview "$BOT" Bot "$BOT" "https://example-app-abc-acme-team.vercel.app:8443/" ""
expect "explicit port (header not sent)" false bad_url

event success Preview "mallory[bot]" Bot "mallory[bot]" "$GOOD" "$GOOD"
expect "foreign creator, own host (header not sent)" false foreign_creator

event success Preview "$BOT" User "$BOT" "$GOOD" "$GOOD"
expect "creator type not Bot (header not sent)" false foreign_creator

event success Preview "$BOT" Bot "someone" "$GOOD" "$GOOD"
expect "status raised by another account (header not sent)" false foreign_creator

event success Production "$BOT" Bot "$BOT" "$GOOD" "$GOOD"
expect "production deployment" false not_preview

event pending Preview "$BOT" Bot "$BOT" "$GOOD" "$GOOD"
expect "pending status" false not_success

event success Preview "$BOT" Bot "$BOT" "$GOOD" "$GOOD"
VERCEL_TEAM_SLUG="" expect "team slug unset" false config
VERCEL_TEAM_SLUG='acme.*' expect "team slug with regex metacharacters" false config

printf '{not json' > "$TMP/event.json"
if bash "$GUARD" "$TMP/event.json" > /dev/null 2>&1; then
  echo "FAIL unreadable event must exit non-zero"; fail=1
else
  echo "ok   unreadable event exits non-zero"
fi

if [ "$fail" -ne 0 ]; then
  echo "preview-smoke-guard self-test FAILED"
  exit 1
fi
echo "preview-smoke-guard self-test passed"
