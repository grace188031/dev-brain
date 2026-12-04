#!/usr/bin/env bash
# story-58-3: judges one response from the API's readiness route (GET
# $HEALTH_PATH in backend-ci.yml, /health/ready by default).
#
#   check-health-ready.sh <http status> <body file>
#
# Env: HEALTH_CHECK_KEYS, the comma-separated `checks` keys the route may
# report; backend-ci.yml sets it inside its `readiness-health` keep block
# (for example `database` for an app with one). Any other key fails the shape
# check. Empty or unset (the default since v0.1.6) means no keys: the route
# still has to answer HTTP 200 with `status == "ready"`, and its `checks`
# object, if any, must be empty. There is no fallback key list.
#
# Exit 0 = ready: HTTP 200, JSON, `status == "ready"`, and the body carries
#          only the known keys with boolean/number values, so it cannot hold a
#          hostname, connection string, version string or stack trace.
# Exit 1 = not ready / wrong shape (the readiness job fails).
# The body is printed only after it passed the shape check.
# Self-test: .github/scripts/tests/test-check-health-ready.sh
set -uo pipefail

CODE="${1:?usage: check-health-ready.sh <http status> <body file>}"
BODY="${2:?usage: check-health-ready.sh <http status> <body file>}"
KEYS="${HEALTH_CHECK_KEYS-}"

if [ "$CODE" != "200" ]; then
  echo "::error::readiness route returned HTTP $CODE (want 200)."
  exit 1
fi

# One jq program: `shape` is "ok" only when every top-level key is status or
# checks, status is "ready" or "not_ready", every checks key is one of
# HEALTH_CHECK_KEYS, and every checks value is a boolean or number.
SHAPE=$(jq -r --arg keys "$KEYS" '
  ($keys | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(. != ""))) as $allowed |
  if type != "object" then "not an object"
  elif ((keys - ["status", "checks"]) | length) > 0 then "unexpected top-level key"
  elif (.status | IN("ready", "not_ready") | not) then "unexpected status value"
  elif (.checks // {} | type) != "object" then "checks is not an object"
  elif ((.checks // {} | keys) - $allowed | length) > 0 then "unexpected checks key"
  elif ([.checks // {} | .[] | type] - ["boolean", "number"] | length) > 0 then "checks value is not boolean/number"
  else "ok" end' "$BODY" 2>/dev/null) || SHAPE="not JSON"

if [ "$SHAPE" != "ok" ]; then
  echo "::error::readiness body failed the shape check: $SHAPE (body not printed)."
  exit 1
fi

STATUS=$(jq -r '.status' "$BODY")
echo "readiness: $(jq -c . "$BODY")"
if [ "$STATUS" != "ready" ]; then
  echo "::error::readiness status is \"$STATUS\" (want \"ready\")."
  exit 1
fi
echo "Backend is ready."
