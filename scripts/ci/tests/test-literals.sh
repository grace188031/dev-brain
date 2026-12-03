#!/usr/bin/env bash
# The generalisation contract (CONTRIBUTING.md), enforced: nothing in the
# plugin names one project, one account or one secret.
#   1. Nowhere: an org/account id, a private Artifact URL, a mailbox, a
#      connection string with credentials, a token-shaped string.
#   2. In code (hooks, the guard lib, wait-green, sync-brain, the Python tools):
#      no app path at all; values come from guard.conf / board.config.json.
#   3. In prose (commands, agents, skills, the template rules and core): an app
#      path only on a line that says "for example", "e.g." or carries an IELTS
#      provenance note; a moved consumer path only behind ${CLAUDE_PLUGIN_ROOT}/.
#   4. In the template workflows and CI files: an app path only inside a
#      `sync-brain:keep` block (the project owns those lines).
# Tests and fixtures are exempt (they hold example projects as data).
set -u
PLUGIN=$(cd "$(dirname "$0")/../../.." && pwd -P)
cd "$PLUGIN" || exit 1
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "PASS  $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL  $1"; printf '%s\n' "$2" | sed 's/^/      /'; }
# report <hits> <pass message> <fail message>
report() { if [ -z "$1" ]; then ok "$2"; else bad "$3" "$1"; fi; }

APP='frontend/app|python-api|backend_plan|frontend_plan'
MOVED='scripts/ci/wait-green\.sh|\.claude/hooks/|plan_sync/ops/scripts|scripts/plan_board\.py|scripts/docs/|plan_sync/templates/|\.claude/rules/(ci|tests|backend|frontend|monitoring|plan-docs|schema)\.md|scripts/ci/tests/autopilot-pins\.sh|scripts/release/(release_bump|release_tag|dependabot_check|release_config)\.py'

# 1. identifiers and secrets, everywhere
H=$(grep -rnIE 'org-[a-z]+-[a-z]+-[0-9]{6,}|claude\.ai/artifact|@gmail\.com|postgres(ql)?://[^[:space:]"]+:[^[:space:]"]+@|(ghp|gho|ghu|ghs|github_pat)_[A-Za-z0-9_]{8,}|AKIA[0-9A-Z]{12,}|-----BEGIN [A-Z ]*PRIVATE KEY' . --exclude-dir=.git --exclude-dir=__pycache__ --exclude=test-literals.sh \
  | grep -vE '^\./[^:]*(/tests?/|/test-|/test_)[^:]*:[0-9]+:.*postgres(ql)?://[a-z]+:pw@' || true)
report "$H" "no account id, private URL, mailbox, credentialed connection string or token anywhere" "identifier or secret-shaped string"

# 2. code: config-driven, no app path
CODE="hooks/*.sh hooks/lib/guard.sh scripts/ci/wait-green.sh scripts/ci/sync-brain.sh scripts/*.py scripts/docs/*.py scripts/release/*.py"
# shellcheck disable=SC2086  # a fixed list of globs
H=$(grep -nE "$APP|ielts" $CODE 2>/dev/null || true)
report "$H" "hooks, wait-green, sync-brain and the Python tools name no app path" "app path in code"

# 2b. the release scripts moved in from a consumer: nothing under scripts/release/ (code, tests,
# the example config) names the app; its tests build neutral example consumers.
H=$(grep -rnE "$APP|ielts" scripts/release --exclude-dir=__pycache__ 2>/dev/null || true)
report "$H" "nothing under scripts/release/ (scripts, tests, example config) names the app" "app literal under scripts/release/"

# 3. prose: app paths only as examples or provenance; moved paths only behind the plugin root
# A hit is allowed when its own line, one of the eight lines above it, or (inside a
# fenced code block) one of the eight lines above the fence says "for example",
# "e.g." or carries an IELTS provenance note.
prose_hits() {
  awk -v re="$1" '
    function example(s) { return tolower(s) ~ /for example|e\.g\./ || s ~ /IELTS|\(ielts/ }
    { hist[NR] = $0 }
    /^[[:space:]]*```/ { if (!fence) { fence = 1; fex = 0; for (i = NR - 8; i < NR; i++) if (i > 0 && example(hist[i])) fex = 1 } else fence = 0; next }
    $0 ~ re {
      ok = example($0); for (i = NR - 8; i < NR; i++) if (i > 0 && example(hist[i])) ok = 1
      if (fence && fex) ok = 1
      if (!ok) print NR ":" $0
    }' "$2"
}
H=""
for f in commands/*.md agents/*.md skills/*/SKILL.md skills/lessons/LESSONS.md skills/plan-templates/*.md template/CLAUDE.core.md template/.claude/rules/*.md; do
  [ -f "$f" ] || continue
  h=$(prose_hits "$APP" "$f"); [ -n "$h" ] && H="$H$f: $h"$'\n'
  h=$(grep -nE "$MOVED" "$f" | grep -vE '\$\{CLAUDE_PLUGIN_ROOT\}/|for example|e\.g\.|IELTS|dev-brain plugin.s `scripts/release/' || true)
  [ -n "$h" ] && H="$H$f (moved path without \${CLAUDE_PLUGIN_ROOT}): $h"$'\n'
done
report "$H" "commands, agents, skills, templates and the core name app paths only as examples, and moved paths only behind \${CLAUDE_PLUGIN_ROOT}" "prose literal"

# 4. template CI files: app paths only inside keep blocks
strip_keep() { awk '/sync-brain:keep/ { inb = 1; next } /sync-brain:end/ { inb = 0; next } !inb' "$1"; }
H=""
for f in template/.github/workflows/*.yml template/.github/dependabot.yml template/.semgrepignore template/.github/requirements-ci.txt template/.github/scripts/*.sh template/.github/scripts/*.py; do
  [ -f "$f" ] || continue
  case $f in *test-*|*/tests/*) continue ;; esac   # self-tests hold example projects as data
  h=$(strip_keep "$f" | grep -nE "$APP|ielts" | grep -vE 'for example|IELTS' || true)
  [ -n "$h" ] && H="$H$f: $h"$'\n'
done
report "$H" "template workflows and CI files keep app paths inside sync-brain:keep blocks" "template literal outside a keep block"

# 4b. nothing sync-brain copies into a consumer's .claude/ names a hook file: the consumer
# acceptance test `git grep -l on-pre-bash .claude/` must return nothing.
H=$(grep -rnE 'on-(pre-bash|pre-edit|stop|board|edit|notify|pre-compact|session-start)(\.sh)?' template/.claude template/CLAUDE.core.md 2>/dev/null || true)
report "$H" "no synced consumer file names a hook script (git grep -l on-pre-bash .claude/ stays empty)" "a hook file name in a synced consumer file"

# 5. the agents: the per-user ownership check is unconditional (story-53-4 Security Checklist)
if grep -q 'ALWAYS' agents/security-reviewer.md && grep -qiE 'never skip \(a\) because \(b\) does not apply' agents/security-reviewer.md && grep -qiE 'tenant module' agents/security-reviewer.md; then
  ok "security-reviewer: ownership (userId from the verified session) is an unconditional P0; only the tenant half is conditional"
else
  bad "security-reviewer lost the unconditional ownership check" "$(grep -n 'Ownership' agents/security-reviewer.md | head -3)"
fi
H=$(grep -nE '^hooks:|^mcpServers:' agents/*.md || true)
report "$H" "agents declare no hooks or mcpServers (ignored in plugin agents)" "agent frontmatter key that plugin agents ignore"

# 6. commands and skills reference each other by their namespaced names
# shellcheck disable=SC2016  # the $ARGUMENTS literal is a grep pattern
H=$(grep -nE '(^|[^/:[:alnum:]])/(save|start|autoloop|autopilot|audit|verify|sync-plan|release-review|troubleshoot|find-next|progress|check-bugs|screenshot|fix|research|simplify|test|promote-lesson|compact-checkpoint)([^[:alnum:]_-]|$)' commands/*.md agents/*.md skills/*/SKILL.md skills/lessons/LESSONS.md template/CLAUDE.core.md template/.claude/rules/*.md | grep -vE 'dev-brain:|for example|IELTS|\$ARGUMENTS|/code-review|retired|mktemp|the app has a `/test`' || true)
report "$H" "commands are referenced as /dev-brain:<name>" "a bare /<command> reference (should be /dev-brain:<name>)"

# 7. CI pins are dev-brain's (user ruling 2026-12-03): action SHAs and CI-tool pins reach a
# consumer by sync, so this repository's Dependabot keeps them fresh and the consumer's
# dependabot.yml names neither the github-actions ecosystem nor a pip block for /.github.
DEP=template/.github/dependabot.yml
H=$(grep -nE '^[[:space:]]*-?[[:space:]]*package-ecosystem:[[:space:]]*"?github-actions"?' "$DEP" || true)
report "$H" "template dependabot.yml has no github-actions ecosystem (action pins arrive by sync)" "github-actions ecosystem in the consumer's dependabot.yml"
H=$(grep -nE '^[[:space:]]*-?[[:space:]]*directory:[[:space:]]*"?/\.github/?"?[[:space:]]*$' "$DEP" || true)
report "$H" "template dependabot.yml has no pip block for /.github (CI-tool pins arrive by sync)" "a /.github block in the consumer's dependabot.yml"
OWN=.github/dependabot.yml
if [ ! -f "$OWN" ]; then
  bad "this repository's .github/dependabot.yml exists" "missing: $OWN"
else
  # One block per ecosystem: print each block's lines prefixed with its ecosystem.
  blocks() { awk '/^[[:space:]]*-[[:space:]]*package-ecosystem:/ { eco = $0; gsub(/.*package-ecosystem:[[:space:]]*|"/, "", eco) } eco != "" { print eco "\t" $0 }' "$OWN"; }
  GA=$(blocks | awk -F'\t' '$1 == "github-actions" { print $2 }')
  PIP=$(blocks | awk -F'\t' '$1 == "pip" { print $2 }')
  H=""
  printf '%s\n' "$GA" | grep -qE '"/"' || H="${H}github-actions does not cover \"/\" (.github/workflows)"$'\n'
  printf '%s\n' "$GA" | grep -qE '"/template/\.github/workflows"' || H="${H}github-actions does not cover \"/template/.github/workflows\""$'\n'
  printf '%s\n' "$PIP" | grep -qE 'directory:[[:space:]]*"/template/\.github"' || H="${H}no pip block for \"/template/.github\""$'\n'
  common() {   # <name> <block lines>
    printf '%s\n' "$2" | grep -qE 'default-days:[[:space:]]*7$' || printf '%s block has no 7-day cooldown\n' "$1"
    printf '%s\n' "$2" | grep -qE 'target-branch:[[:space:]]*"main"' || printf '%s block does not target main\n' "$1"
  }
  H="$H$(common github-actions "$GA")$(common pip "$PIP")"
  printf '%s\n' "$PIP" | grep -qE 'version-update:semver-major' || H="${H}pip block does not ignore semver-major"$'\n'
  printf '%s\n' "$GA" | grep -qE 'version-update:semver-major' && H="${H}github-actions block ignores majors (it must not)"$'\n'
  report "$H" "this repository's dependabot.yml: github-actions for .github/workflows and template/.github/workflows, pip for /template/.github, 7-day cooldown, main" "this repository's dependabot.yml"
fi
# Every remote `uses:` is a full commit SHA with a `# vX` comment; local reusable workflows (./...) are exempt.
H=$(grep -nE '^[[:space:]]*(-[[:space:]]*)?uses:' template/.github/workflows/*.yml .github/workflows/*.yml \
  | grep -vE 'uses:[[:space:]]*\./' | grep -vE 'uses:[[:space:]]*[^[:space:]@]+@[0-9a-f]{40}[[:space:]]+#[[:space:]]*v[0-9]' || true)
report "$H" "every uses: in template/.github/workflows and .github/workflows is a 40-hex SHA with a # vX comment" "uses: not pinned to a SHA with a version comment"

echo "SUMMARY $(basename "$0") pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
