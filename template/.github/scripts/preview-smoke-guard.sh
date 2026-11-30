#!/usr/bin/env bash
# story-58-3: decides whether preview-smoke.yml may send the Vercel bypass
# header to the URL in a `deployment_status` event.
#
#   preview-smoke-guard.sh <event.json>
#
# Env: VERCEL_PROJECT (literal in the workflow), VERCEL_TEAM_SLUG (repo
# variable, operator-set), PREVIEW_CUSTOM_HOST (optional repo variable).
#
# Prints three `key=value` lines for $GITHUB_OUTPUT:
#   run=true|false
#   reason=ok|not_success|not_preview|foreign_creator|foreign_host|bad_url|config
#   base_url=https://<host>        (only when run=true; rebuilt from the
#                                   validated host, never the raw event URL)
# Exit 0 for every decision; exit 2 only when the event file cannot be read.
#
# Why: a `deployment_status` event can be raised by any app with deployment
# permission on this repo, and target_url / environment_url are data in that
# event. The secret goes only to a host that matches this project's own
# Vercel preview pattern, and only for an event created by vercel[bot].
# Scope: this filters foreign events while the checked-out code is trusted.
# It is NOT a boundary against an untrusted commit: the workflow runs this
# file from the deployed commit, which could rewrite it. That boundary is
# Vercel Git Fork Protection (see preview-smoke.yml, "Trust").
# Self-test: .github/scripts/tests/test-preview-smoke-guard.sh
set -uo pipefail

EVENT="${1:?usage: preview-smoke-guard.sh <event.json>}"

decide() {
  echo "run=$1"
  echo "reason=$2"
  if [ "$1" = "true" ]; then echo "base_url=$3"; fi
  exit 0
}

if ! FIELDS=$(jq -r '[
    (.deployment_status.state // ""),
    (.deployment.environment // ""),
    (.deployment.creator.login // ""),
    (.deployment.creator.type // ""),
    (.deployment_status.creator.login // ""),
    (.deployment_status.environment_url // ""),
    (.deployment_status.target_url // "")
  ] | map(gsub("[\u001f\n\r]"; " ")) | join("\u001f")' "$EVENT"); then
  echo "::error::Could not read the deployment_status event." >&2
  exit 2
fi
# \x1f (unit separator), not a tab: IFS whitespace would collapse empty fields.
IFS=$'\x1f' read -r STATE ENVIRONMENT CREATOR CREATOR_TYPE STATUS_CREATOR ENV_URL TARGET_URL <<<"$FIELDS"

PROJECT="${VERCEL_PROJECT:-}"
TEAM="${VERCEL_TEAM_SLUG:-}"
CUSTOM="${PREVIEW_CUSTOM_HOST:-}"
SLUG_RE='^[a-z0-9]([a-z0-9-]*[a-z0-9])?$'
if ! [[ "$PROJECT" =~ $SLUG_RE ]] || ! [[ "$TEAM" =~ $SLUG_RE ]]; then
  decide false config
fi
if [ -n "$CUSTOM" ] && ! [[ "$CUSTOM" =~ ^[a-z0-9.-]+$ ]]; then
  decide false config
fi

[ "$STATE" = "success" ] || decide false not_success
# Vercel names the environment "Preview" (or "Preview – <project>" when one
# repo feeds several projects); Production deployments are never smoked here.
[[ "$ENVIRONMENT" == Preview* ]] || decide false not_preview
if [ "$CREATOR" != "vercel[bot]" ] || [ "$CREATOR_TYPE" != "Bot" ] || [ "$STATUS_CREATOR" != "vercel[bot]" ]; then
  decide false foreign_creator
fi

URL="${ENV_URL:-$TARGET_URL}"
# Host = lowercase letters, digits, dots and hyphens only, then end or `/`.
# That rejects userinfo (`a@b`), ports, query tricks and uppercase variants.
if ! [[ "$URL" =~ ^https://([a-z0-9.-]+)(/[^[:space:]]*)?$ ]]; then
  decide false bad_url
fi
HOST="${BASH_REMATCH[1]}"

# THE preview host pattern (named in the ci skill):
#   ^<project>-[a-z0-9-]+-<team>\.vercel\.app$   or the exact custom preview host.
PREVIEW_HOST_RE="^${PROJECT}-[a-z0-9-]+-${TEAM}\\.vercel\\.app\$"
if [[ "$HOST" =~ $PREVIEW_HOST_RE ]] || { [ -n "$CUSTOM" ] && [ "$HOST" = "$CUSTOM" ]; }; then
  decide true ok "https://$HOST"
fi
decide false foreign_host
