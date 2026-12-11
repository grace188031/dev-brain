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
# skills/*/*.md: every markdown file beside a skill (SKILL.md, LESSONS.md, the starters and templates,
# WORKTREES.md, any file added later), each once.
for f in commands/*.md agents/*.md skills/*/*.md template/CLAUDE.core.md template/.claude/rules/*.md; do
  [ -f "$f" ] || continue
  h=$(prose_hits "$APP" "$f"); [ -n "$h" ] && H="$H$f: $h"$'\n'
  # A synced rule file or the CLAUDE.md core is not a plugin file: Claude Code does not substitute
  # ${CLAUDE_PLUGIN_ROOT} there, so it writes <plugin root>/ (the absolute root the SessionStart hook prints).
  root='\$\{CLAUDE_PLUGIN_ROOT\}/'; case $f in template/.claude/rules/*|template/CLAUDE.core.md) root='<plugin root>/' ;; esac
  h=$(grep -nE "$MOVED" "$f" | grep -vE "$root|for example|e\\.g\\.|IELTS|dev-brain plugin.s \`scripts/release/" || true)
  [ -n "$h" ] && H="$H$f (moved path without ${root//\\/}): $h"$'\n'
done
report "$H" "commands, agents, skills, templates and the core name app paths only as examples, and moved paths only behind \${CLAUDE_PLUGIN_ROOT} (<plugin root> in the synced rules)" "prose literal"

# 3b. the synced rule files and the CLAUDE.md core: no ${CLAUDE_PLUGIN_ROOT}/ path (never
# substituted outside plugin files), and no .claude/commands/ (the commands live in the plugin,
# so a consumer path there is no trigger and no lock: IELTS #1992 review J4).
H=$(grep -nE '\$\{CLAUDE_PLUGIN_ROOT\}/|\.claude/commands/' template/.claude/rules/*.md template/CLAUDE.core.md || true)
report "$H" "the synced rules and the CLAUDE.md core write <plugin root>/, never \${CLAUDE_PLUGIN_ROOT}/, and never name .claude/commands/" "a synced rule file or the core uses \${CLAUDE_PLUGIN_ROOT}/ or names .claude/commands/"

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

# 8. the template Locked Core workflow's Guard self-tests job: fetch only when a step needs
# it, the hook suite only on a pin change, the project's keep blocks in place.
LC=template/.github/workflows/locked-core.yml
# step_block <id>: the lines of the step whose `id:` is <id> (from its `- name:` to the next step).
step_block() {
  awk -v id="$1" '
    /^      - name:/ { if (hit) exit; buf = "" }
    /^  [a-z-]+:$/ && buf != "" { if (hit) exit; buf = "" }
    { buf = buf $0 "\n" }
    $0 ~ "^        id: " id "$" { hit = 1 }
    END { if (hit) printf "%s", buf }' "$LC"
}
line_no() { grep -nE -- "$1" "$LC" | head -1 | cut -d: -f1; }
DECIDE=$(step_block decide); FETCH=$(step_block fetch); GUARDS=$(step_block guards); REPORT=$(step_block report)
if [ -n "$DECIDE" ] && [ "$(line_no 'id: checkout$')" -lt "$(line_no 'id: decide$')" ] && [ "$(line_no 'id: decide$')" -lt "$(line_no 'id: fetch$')" ] \
   && ! grep -vE '^[[:space:]]*#' <<< "$DECIDE" | grep -qE 'bash |sh |python3? |node |\.sh|\.py'; then
  ok "locked-core.yml: a decide step runs after checkout and before the fetch, as inline shell only (no project script)"
else bad "locked-core.yml: no decide step between checkout and fetch, or it runs a script" "$(grep -nE 'id: (checkout|decide|fetch)$' "$LC")"; fi
if grep -qE "^        if: .*steps\.decide\.outputs\.plans == 'true'.*steps\.decide\.outputs\.guards == 'true'" <<< "$FETCH" && ! grep -E '^        if:' <<< "$FETCH" | grep -qE 'always\(\)|cancelled\(\)|failure\(\)'; then
  ok "locked-core.yml: the fetch step runs only when decide says plans or guards will run (and never after a failed decide)"
else bad "locked-core.yml: the fetch step's if: does not read the decide outputs" "$(grep -n 'if:' <<< "$FETCH")"; fi
H=""
for s in plans guards; do
  B=$(step_block "$s")
  grep -qE "^        if: always\(\) && steps\.fetch\.outcome == 'success' && steps\.decide\.outputs\.$s == 'true'$" <<< "$B" || H="$H$s: $(grep 'if:' <<< "$B")"$'\n'
done
report "$H" "locked-core.yml: Plan lint and Guard self-tests run when wanted AND the fetch succeeded, each despite the other's failure (always())" "locked-core.yml: a plans/guards if: lost always(), the fetch outcome or the decide output"
if grep -qE '^          DEV_BRAIN_HOOK_SUITE: \$\{\{ steps\.decide\.outputs\.pin == '\''true'\'' && '\''run'\'' \|\| '\''skip'\'' \}\}$' <<< "$GUARDS"; then
  ok "locked-core.yml: the guards step sets DEV_BRAIN_HOOK_SUITE (run only when the pin changed)"
else bad "locked-core.yml: the guards step does not set DEV_BRAIN_HOOK_SUITE from the pin output" "$(grep -n 'DEV_BRAIN_HOOK_SUITE' "$LC")"; fi
H=""
for k in pr-branches plan-lint-paths guard-tests guard-extra-steps locked-re; do
  o=$(grep -cE "# sync-brain:keep $k$" "$LC"); e=$(grep -cE "# sync-brain:end $k$" "$LC")
  { [ "$o" -eq 1 ] && [ "$e" -eq 1 ] && [ "$(line_no "# sync-brain:keep $k$")" -lt "$(line_no "# sync-brain:end $k$")" ]; } || H="$H$k: keep=$o end=$e"$'\n'
done
report "$H" "locked-core.yml: every keep block (pr-branches, plan-lint-paths, guard-tests, guard-extra-steps, locked-re) is opened once and closed after" "locked-core.yml: a keep block is missing, doubled or unclosed"
# shellcheck disable=SC2016  # literal workflow text: `$` in single quotes is intended
if grep -q '# sync-brain:keep plan-lint-paths' <<< "$DECIDE" && grep -qE '^          PLAN=\$\(grep -E '\''.*'\'' <<< "\$CHANGED"\) \|\| \[ "\$\?" -eq 1 \] \|\| \{ echo "::error::Decide: the plan path match failed\."; exit 1; \}$' <<< "$DECIDE"; then
  ok "locked-core.yml: the plan-lint-paths block lives in the decide step and keeps its fail-on-error PLAN=\$(grep -E '...' <<< \"\$CHANGED\") || [ \"\$?\" -eq 1 ] || { ...; exit 1; } line"
else bad "locked-core.yml: plan-lint-paths is not in the decide step in its consumer format" "$(grep -n 'PLAN=' "$LC")"; fi
G=$(line_no 'id: guards$'); X=$(line_no '^      # sync-brain:keep guard-extra-steps$'); XE=$(line_no '^      # sync-brain:end guard-extra-steps$'); R=$(line_no 'name: Name the failed step$')
if [ -n "$X" ] && [ -n "$XE" ] && [ "$G" -lt "$X" ] && [ "$XE" -lt "$R" ] && ! sed -n "$((X + 1)),$((XE - 1))p" "$LC" | grep -qvE '^[[:space:]]*(#.*)?$'; then
  ok "locked-core.yml: the guard-extra-steps keep block sits at step level between Guard self-tests and Name the failed step, empty (comments only) by default"
else bad "locked-core.yml: guard-extra-steps is misplaced, not at step level, or not empty" "guards=$G keep=$X end=$XE report=$R"; fi
if grep -q 'steps\.decide\.outcome' <<< "$REPORT" && grep -q '"Decide' <<< "$REPORT" && grep -q 'steps\.decide\.outputs' <<< "$REPORT"; then
  ok "locked-core.yml: Name the failed step tracks the decide step and its outputs"
else bad "locked-core.yml: Name the failed step does not list the decide step" "$(grep -n 'for pair' "$LC")"; fi
# The file parses as YAML (PyYAML, else Ruby's YAML; a note when neither exists) and the job's step ids are in order.
YP=""
if python3 -c 'import yaml' 2>/dev/null; then
  YP=$(python3 -I -c 'import sys, yaml; d = yaml.safe_load(open(sys.argv[1])); print(" ".join(s.get("id", "-") for s in d["jobs"]["guard-self-tests"]["steps"]))' "$LC" 2>&1)
elif command -v ruby >/dev/null 2>&1; then
  YP=$(ruby -ryaml -e 'd = YAML.load_file(ARGV[0]); puts d["jobs"]["guard-self-tests"]["steps"].map { |s| s["id"] || "-" }.join(" ")' "$LC" 2>&1)
fi
if [ -z "$YP" ]; then echo "NOTE  no YAML parser (PyYAML or Ruby) here; the parse check did not run"
elif [ "$YP" = "checkout decide fetch plans guards lint report" ]; then ok "locked-core.yml parses as YAML; Guard self-tests steps: $YP"
else bad "locked-core.yml does not parse, or its Guard self-tests steps are not checkout decide fetch plans guards lint report" "$YP"; fi
# The shell lint runs on EVERY pull request: an unconditional step (only a good
# checkout), after the plugin-only steps, outside every keep block, tracked by the report.
LINT=$(step_block lint)
strip_keep_lc() { awk '/sync-brain:keep/ { inb = 1; next } /sync-brain:end/ { inb = 0; next } !inb' "$LC"; }
# shellcheck disable=SC2016  # literal workflow text: `$` in single quotes is intended
if grep -qxF "        if: always() && steps.checkout.outcome == 'success'" <<< "$LINT" \
   && grep -qxF '        run: bash .github/scripts/lint-shell.sh' <<< "$LINT" \
   && grep -qxF '        run: bash .github/scripts/lint-shell.sh' <<< "$(strip_keep_lc)" \
   && [ "$(line_no 'id: guards$')" -lt "$(line_no 'id: lint$')" ] \
   && grep -q 'LINT: \${{ steps\.lint\.outcome }}' <<< "$REPORT" && grep -q '"Shell lint=\$LINT"' <<< "$REPORT"; then
  ok "locked-core.yml: the shell lint step runs on every PR (if: always() && checkout success), after the guards step, outside keep blocks, tracked by the report"
else bad "locked-core.yml: the shell lint step is missing, conditional, inside a keep block, before the plugin steps or untracked" "$LINT"; fi
# The decide step's own shell, run in a throwaway repository: what each kind of diff decides.
DT=$(mktemp -d "${TMPDIR:-/tmp}/decide-test.XXXXXX")
# run_body: the step's `run: |` lines, de-indented, up to the first less-indented line.
run_body() { awk '/^        run: \|$/ { r = 1; next } r { if ($0 !~ /^          / && $0 !~ /^[[:space:]]*$/) exit; sub(/^          /, ""); print }'; }
printf '%s\n' "$DECIDE" | run_body > "$DT/decide.sh"
dg() { git -C "$DT/repo" -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.email=t@example.invalid -c user.name=t "$@"; }
mkdir -p "$DT/repo/docs" "$DT/repo/plan_sync" "$DT/repo/.claude"
echo a > "$DT/repo/docs/README.md"; echo a > "$DT/repo/plan_sync/BOARD.md"; echo a > "$DT/repo/.claude/guard.conf"; echo '{}' > "$DT/repo/.claude/settings.json"
dg init -q -b base && dg add -A && dg commit -qm base && dg update-ref refs/remotes/origin/base HEAD
# decide_case <file to change> <base ref>: DOUT = the outputs written, DRC = the exit code.
decide_case() {
  dg checkout -q base; dg checkout -q -B "case" base
  [ -z "$1" ] || { echo b >> "$DT/repo/$1"; dg commit -qam "$1"; }
  : > "$DT/out"
  # bash -e: what a workflow `run:` without `shell:` runs under (bash -e {0}).
  (cd "$DT/repo" && env BASE_REF="$2" GITHUB_OUTPUT="$DT/out" bash -e "$DT/decide.sh" >/dev/null 2>&1); DRC=$?
  DOUT=$(tr '\n' ' ' < "$DT/out")
}
H=""
if [ ! -s "$DT/decide.sh" ]; then H="the decide step has no run: | block"
else
  for c in "docs/README.md|plans=false guards=false pin=false " "plan_sync/BOARD.md|plans=true guards=false pin=false " \
           ".claude/guard.conf|plans=false guards=true pin=false " ".claude/settings.json|plans=false guards=true pin=true "; do
    decide_case "${c%%|*}" base
    [ "$DRC" -eq 0 ] && [ "$DOUT" = "${c#*|}" ] || H="$H${c%%|*}: rc=$DRC got '$DOUT' want '${c#*|}'"$'\n'
  done
  decide_case docs/README.md no-such-base
  [ "$DRC" -ne 0 ] && [ -z "$DOUT" ] || H="${H}a bad base ref: rc=$DRC outputs '$DOUT' (must fail with no outputs)"$'\n'
fi
report "$H" "locked-core.yml decide step: docs-only needs nothing, a plan file needs plans, guard.conf needs guards, settings.json needs guards + the hook suite, a bad base ref is RED" "locked-core.yml decide step decided wrong"
# The report step's own shell over every outcome combination: what it names, and its exit code.
printf '%s\n' "$REPORT" | run_body > "$DT/report.sh"
# rcase "<checkout decide fetch plans guards [lint]>" <want> <job status> <rc> <ERE the named failure must match>
# (lint defaults to success)
rcase() {
  local o; read -r -a o <<< "$1"
  : > "$DT/rout"
  ROUT=$(env CHECKOUT="${o[0]}" DECIDE="${o[1]}" FETCH="${o[2]}" PLANS="${o[3]}" GUARDS="${o[4]}" LINT="${o[5]:-success}" WANT="$2" JOB_STATUS="$3" GITHUB_OUTPUT="$DT/rout" bash -e "$DT/report.sh" 2>&1); RRC=$?
  RF=$(sed -n 's/^failed=//p' "$DT/rout")
  { [ "$RRC" -eq "$4" ] && grep -qE -- "$5" <<< "$RF"; } || H="$H$1 | $2 | $3: rc=$RRC failed='$RF' (want rc=$4, /$5/) $ROUT"$'\n'
}
H=""
if [ ! -s "$DT/report.sh" ]; then H="the report step has no run: | block"
else
  rcase "success failure skipped skipped skipped" "//" failure 1 '^Decide what this pull request needs \(failure\)$'
  rcase "success success skipped skipped skipped" "false/false/false" success 0 '^$'
  grep -q 'Every needed step passed' <<< "$ROUT" || H="${H}nothing needed: no 'Every needed step passed' line"$'\n'
  rcase "success success failure skipped skipped" "true/true/false" failure 1 '^Fetch and verify the pinned dev-brain plugin \(failure\)$'
  rcase "success success success failure success" "true/true/false" failure 1 '^Plan lint \(failure\)$'
  rcase "success success success success failure" "false/true/true" failure 1 '^Guard self-tests \(failure\)$'
  rcase "success success cancelled skipped skipped" "true/true/false" cancelled 1 'Fetch and verify the pinned dev-brain plugin \(cancelled\)'
  rcase "success success success success skipped" "false/false/false" cancelled 1 'no tracked step reported the failure \(job status: cancelled\)'
  rcase "success success success success success" "false/true/false" failure 1 'no tracked step reported the failure \(job status: failure\)'
  rcase "success success skipped skipped skipped" "//" success 1 '^Decide what this pull request needs \(no plans/guards/pin outputs'
  rcase "success success success skipped success" "true/true/false" success 1 '^Plan lint \(wanted but skipped\)$'
  rcase "failure skipped skipped skipped skipped" "//" failure 1 '^Checkout repository \(failure\)$'
  rcase "failure skipped skipped skipped skipped skipped" "//" failure 1 '^Checkout repository \(failure\)$'
  rcase "success success skipped skipped skipped failure" "false/false/false" failure 1 '^Shell lint \(failure\)$'
  rcase "success success skipped skipped skipped skipped" "false/false/false" success 1 '^Shell lint \(did not run'
  rcase "success failure skipped skipped skipped failure" "//" failure 1 '^Decide what this pull request needs \(failure\); Shell lint \(failure\)$'
fi
rm -rf "$DT"
report "$H" "locked-core.yml report step: names decide/fetch/plans/guards/lint failures and cancellations, a failure only the job status shows, a decide without outputs, a wanted check that skipped; never 'passed' in a failing job" "locked-core.yml report step misreports a combination"

# 9. what lands in a consumer does not name the origin app as fact (consumer review, v0.1.4):
# every line copied into a new app that names it, its result, its generated output or its
# domain words says "for example" or "e.g." on that same line. A lesson there cites its origin
# as "(origin project bug-617)", never by the app's name (CONTRIBUTING.md rule 8).
# Copied into a new app: template/, guard.conf.example, the plan templates (/dev-brain:start
# writes stories, epics and bugs from them) and the arch-docs starters (not that skill's own
# SKILL.md, which keeps its provenance note).
ORIGIN_WORDS='ielts|band score|transcript|scoring|examiner|scoring_enabled|dead_scoring_jobs|examiner_reference'
COPIED="template/ hooks/guard.conf.example skills/plan-templates/"
COPIED_STARTERS=$(ls skills/arch-docs/*_TEMPLATE.md)
# shellcheck disable=SC2086  # fixed lists of paths
H=$(grep -rniE "$ORIGIN_WORDS" $COPIED $COPIED_STARTERS | grep -viE 'for example|e\.g\.' | cut -c1-160 || true)
report "$H" "template/, guard.conf.example, the plan templates and the arch-docs starters name the origin app or its domain words only in a line marked as an example" "the origin app's name, result, output or domain word as fact in a file copied into a new app"

# 10. a fresh consumer gets each keep block's template default on its first sync, so a default is
# app-neutral: no origin ML library or model, advisory id, domain word, product env name or
# product path (a project's own values arrive in its own copy of the block), and an origin bug id
# there is cited as "origin project bug-N". A line marked "for example" / "e.g." may name one.
ORIGIN='torch|transformers|spacy|en_core_web|\+cpu|PYSEC-[0-9]|GHSA-|scoring|examiner|calibration|webapp|huggingface|sample_sets|SMOKE_RESULTS|\.sprint/|\.autoloop/|frontend/template/'
# A marker is a whole comment line (a header that only mentions the syntax is not one).
keep_lines() { awk '/^[[:space:]]*#[[:space:]]*sync-brain:keep [a-z0-9-]+[[:space:]]*$/ { inb = 1; next } /^[[:space:]]*#[[:space:]]*sync-brain:end [a-z0-9-]+[[:space:]]*$/ { inb = 0; next } inb { print FILENAME ":" FNR ": " $0 }' "$1"; }
H=""
for f in template/.github/workflows/*.yml template/.github/dependabot.yml template/.semgrepignore template/.github/requirements-ci.txt template/.github/scripts/*.sh template/.github/scripts/*.py template/.github/scripts/tests/*.sh; do
  [ -f "$f" ] || continue
  h=$(keep_lines "$f" | grep -iE "$ORIGIN" | grep -viE 'for example|e\.g\.' || true)
  [ -n "$h" ] && H="$H$h"$'\n'
  h=$(keep_lines "$f" | grep -E 'bug-[0-9]' | grep -vE 'origin project (bug|#)' || true)
  [ -n "$h" ] && H="$H$h (bug id without 'origin project')"$'\n'
done
report "$H" "template keep-block defaults are app-neutral (no origin library, model, advisory id, domain word, env name or product path; bug ids cited as origin project)" "an origin-app value in a template keep-block default"
# 10b. (the origin's domain words, the self-tests' data too, are part of check 9's ORIGIN_WORDS.)
# A starter that check 9 reads must exist, or the check reads nothing.
H=""; [ -n "$COPIED_STARTERS" ] || H="no skills/arch-docs/*_TEMPLATE.md found"
report "$H" "check 9 reads the arch-docs starters" "check 9 found no arch-docs starter to read"

# 11. the Lesson gate (.github/workflows/lesson-gate.yml): its trust boundary, pinned. A PR into
# staging must never change or run the code that judges it (the workflow's header comment).
# The whole file is pinned by its sha256: a semantic pin can be dodged (an `if: false`, a
# `continue-on-error`, a second job, `|| true`), a digest cannot. The checks after it say
# what the file must keep, and why.
LG=.github/workflows/lesson-gate.yml
# lg_job <file> <job id>: that job's lines, from its `  <id>:` line to the next job.
lg_job() { awk -v j="  $2:" '$0 == j { s = 1; print; next } s && /^  [^[:space:]#]/ { exit } s' "$1"; }
LG_SHA256=48234b2ad14f4d0c4d78f420b48ff7e4c48634c92dc88602c96984048aeb8001
if [ ! -f "$LG" ]; then
  bad "the Lesson gate workflow exists" "missing: $LG"
else
  if command -v sha256sum >/dev/null 2>&1; then got=$(sha256sum "$LG"); else got=$(shasum -a 256 "$LG"); fi
  got=${got%% *}
  H=""
  [ "$got" = "$LG_SHA256" ] || H="$LG has sha256 $got; the pin is $LG_SHA256.
Any edit to the Lesson gate workflow must change this pin in the same PR, where a reviewer
sees the workflow diff and the new digest together. Recompute with
  sha256sum $LG   (macOS: shasum -a 256 $LG)
and set LG_SHA256 in scripts/ci/tests/test-literals.sh section 11."
  report "$H" "lesson-gate.yml: the whole file matches its sha256 pin" "lesson-gate.yml: the file differs from its sha256 pin"
  # The direct children of the top-level `on:` block (or its inline value).
  TRIG=$(awk '/^on:/ { v = $0; sub(/^on:[[:space:]]*/, "", v); if (v != "") print "inline:" v; inb = 1; next }
              inb && /^[^[:space:]#]/ { inb = 0 }
              inb && /^  [A-Za-z_]+:/ { k = $1; sub(/:.*/, "", k); print k }' "$LG")
  H=""; [ "$TRIG" = "pull_request_target" ] || H="triggers: $(printf '%s' "$TRIG" | tr '\n' ' ')"
  report "$H" "lesson-gate.yml: the only trigger is pull_request_target (pull_request would run the PR's own copy of the judge)" "lesson-gate.yml: a trigger other than pull_request_target"
  H=""; grep -qE '^    branches: \[staging\]$' "$LG" || H="no 'branches: [staging]' under the trigger"
  report "$H" "lesson-gate.yml: runs for PRs into staging only" "lesson-gate.yml: branch filter"
  H=$(grep -nE '^[[:space:]]*(ref|repository):' "$LG" || true)
  report "$H" "lesson-gate.yml: no ref: or repository: anywhere (checkout takes the event's default, main's code)" "lesson-gate.yml: a ref:/repository: override (could check out the PR head)"
  H=""
  CO_PIN=$(grep -m1 -oE 'actions/checkout@[0-9a-f]{40} # v[0-9.]+' .github/workflows/ci.yml || true)
  [ "$(grep -cE 'uses:' "$LG")" -eq 1 ] || H="${H}more or fewer than one uses: (only the checkout)"$'\n'
  if [ -z "$CO_PIN" ]; then
    H="${H}ci.yml has no 'actions/checkout@<sha> # v<version>' line to compare with (an empty pin matches anything)"$'\n'
  else
    grep -qF "uses: $CO_PIN" "$LG" || H="${H}the checkout is not ci.yml's pin ($CO_PIN)"$'\n'
  fi
  grep -qE '^          persist-credentials: false$' "$LG" || H="${H}no persist-credentials: false"$'\n'
  grep -qF 'merge-base --is-ancestor HEAD refs/remotes/origin/main' "$LG" || H="${H}no ancestor-of-main check of the checked-out commit"$'\n'
  report "$H" "lesson-gate.yml: one uses:, ci.yml's checkout pin, persist-credentials false, the checked-out commit verified as main's" "lesson-gate.yml: checkout"
  # The judge's job text (from its `  lesson-gate:` line to the next job). Only the second
  # job, the auto-merge job (section 11e), may hold a write permission.
  GATE_JOB=$(lg_job "$LG" lesson-gate)
  H=""
  [ -n "$GATE_JOB" ] || H="${H}no lesson-gate job"$'\n'
  grep -qxF 'permissions: {}' "$LG" || H="${H}workflow-level permissions is not {}"$'\n'
  PERMS=$(awk '/^    permissions:$/ { p = 1; next } p && /^      [a-z-]+: / { print; next } p { p = 0 }' <<< "$GATE_JOB")
  [ "$PERMS" = "$(printf '      contents: read\n      pull-requests: read')" ] || H="${H}the gate job's permissions are not exactly contents: read, pull-requests: read: $PERMS"$'\n'
  h=$(grep -nE '(:[[:space:]]*write|write-all|read-all)([[:space:]]|$)' <<< "$GATE_JOB" || true); [ -z "$h" ] || H="${H}in the gate job: $h"$'\n'
  h=$(grep -nE '(write-all|read-all)([[:space:]]|$)' "$LG" || true); [ -z "$h" ] || H="$H$h"$'\n'
  h=$(grep -nE ':[[:space:]]*write([[:space:]]|$)' "$LG" | grep -vxE '[0-9]+:      contents: write' || true); [ -z "$h" ] || H="${H}a write permission other than the auto-merge job's contents: write: $h"$'\n'
  [ "$(grep -cE ':[[:space:]]*write([[:space:]]|$)' "$LG")" -le 1 ] || H="${H}more than one write permission line"$'\n'
  h=$(grep -nE 'secrets\.' "$LG" || true); [ -z "$h" ] || H="${H}a secret is used: $h"$'\n'
  h=$(grep -nE '\$\{?GITHUB_(ENV|PATH)\b' "$LG" || true); [ -z "$h" ] || H="${H}an environment-file write (GITHUB_ENV/GITHUB_PATH): $h"$'\n'
  report "$H" "lesson-gate.yml: permissions {} at the top, the gate job reads contents and pull requests only (one write line in the file, the auto-merge job's), no secret, no GITHUB_ENV/GITHUB_PATH write" "lesson-gate.yml: permissions, secrets or an environment-file write"
  # The run: blocks' text (a `run: |` body up to the first less-indented line, or an inline run:).
  RUNS=$(awk '
    r && /^[[:space:]]*$/ { print; next }
    r { match($0, /^ */); if (RLENGTH > ind) { print; next } r = 0 }
    /^[[:space:]]*(- )?run:/ { v = $0; sub(/^[[:space:]]*(- )?run:[[:space:]]*/, "", v)
      if (v ~ /^[|>]/) { match($0, /^ */); ind = RLENGTH; r = 1 } else print v }' "$LG")
  H=""
  [ -n "$RUNS" ] || H="no run: block found (the pin reads nothing)"
  # shellcheck disable=SC2016  # the literal `${{` is the pattern
  h=$(grep -nF '${{' <<< "$RUNS" || true); [ -z "$h" ] || H="$H$h"
  report "$H" "lesson-gate.yml: no \${{ }} expression inside any run: block (every event value arrives through env:)" "lesson-gate.yml: an expression interpolated into run: text"
  # The PR is judged from git objects bound to the event's head SHA, never checked out.
  H=""
  h=$(grep -nE '\b(checkout|switch|worktree|archive)\b' <<< "$RUNS" || true); [ -z "$h" ] || H="${H}a checkout/switch/worktree/archive in a run: block: $h"$'\n'
  h=$(grep -nE '/(contents|compare)/|/pulls/[^/[:space:]]+/files' "$LG" || true); [ -z "$h" ] || H="${H}a REST contents/compare/files read: $h"$'\n'
  [ "$(grep -cF 'fetch --no-tags --no-recurse-submodules' "$LG")" -eq 2 ] || H="${H}not two fetches with --no-tags --no-recurse-submodules (main; staging and the PR head)"$'\n'
  # shellcheck disable=SC2016  # literal workflow text
  grep -qF '"+refs/heads/staging:refs/remotes/origin/staging" "+refs/pull/$PR_NUMBER/head:refs/gate/head"' "$LG" || H="${H}staging and the PR head are not fetched into refs/remotes/origin/staging and refs/gate/head"$'\n'
  # shellcheck disable=SC2016  # literal workflow text
  grep -qF 'if [ "$GOT" != "$HEAD_SHA" ]; then' "$LG" || H="${H}no check that the fetched head is the event's head SHA"$'\n'
  # shellcheck disable=SC2016  # literal workflow text
  grep -qF -- '--repo . --head "$HEAD_SHA" --staging "$STAGING" --main "$MAIN"' "$LG" || H="${H}the judge is not given the event's head SHA and rev-parsed staging and main"$'\n'
  report "$H" "lesson-gate.yml: the PR is fetched as objects (no tags, no submodules), bound to the event's head SHA, never checked out; no REST contents/compare/files read" "lesson-gate.yml: how the PR is read"
  H=""
  [ "$(grep -E '^    name: ' "$LG")" = "$(printf '    name: Lesson gate\n    name: Lesson auto-merge')" ] \
    || H="the jobs are not exactly 'Lesson gate' (the required check) then 'Lesson auto-merge': $(grep -nE '^    name: ' "$LG")"
  grep -qxF '    name: Lesson gate' <<< "$GATE_JOB" || H="${H} the lesson-gate job is not the one named 'Lesson gate'"
  grep -qxF '    timeout-minutes: 5' <<< "$GATE_JOB" || H="${H} no timeout-minutes: 5 on the gate job"
  report "$H" "lesson-gate.yml: two jobs, the judge named exactly 'Lesson gate' (the required check, timeout 5 minutes), then 'Lesson auto-merge'" "lesson-gate.yml: job names or timeout"
  H=""
  for k in GITLEAKS_VERSION GITLEAKS_SHA256; do
    want=$(grep -m1 -E "^          $k: [^[:space:]]+$" .github/workflows/ci.yml || true)
    if [ -z "$want" ]; then
      H="${H}ci.yml has no '$k: <value>' line to compare with (an empty line matches anything)"$'\n'
    else
      grep -qxF -- "$want" "$LG" || H="$H$k differs from ci.yml"$'\n'
    fi
  done
  grep -qF 'python3 -I scripts/lesson_gate.py' "$LG" || H="${H}the gate is not run as python3 -I scripts/lesson_gate.py"$'\n'
  grep -qF '"shape: OK; gitleaks: clean"' "$LG" || H="${H}gitleaks is not required clean (shape-only would pass)"$'\n'
  report "$H" "lesson-gate.yml: gitleaks pinned as in ci.yml and required clean; the gate runs isolated from main's tree" "lesson-gate.yml: gitleaks or gate invocation"
  # No concurrency group on the gate: a PR's own workflow (pull_request runs the PR's files)
  # could name the same group and cancel the gate's run (seen in the live experiment). The one
  # concurrency key in the file is the auto-merge job's (section 11e).
  H=$(grep -nE '^[[:space:]]*concurrency[[:space:]]*:' <<< "$GATE_JOB" || true)
  if [ "$(grep -cE '^[[:space:]]*concurrency[[:space:]]*:' "$LG")" -gt 1 ] || grep -qE '^concurrency' "$LG"; then
    H="${H}a workflow-level concurrency key, or more than one"
  fi
  report "$H" "lesson-gate.yml: no concurrency key on the gate or the workflow (a PR's own workflow could join the group and cancel the gate)" "lesson-gate.yml: a concurrency key"
  # The PR title reaches the gate through env: and a file, never through ${{ }} in run: text.
  H=""
  # shellcheck disable=SC2016  # literal workflow text
  grep -qE '^          PR_TITLE: \$\{\{ github\.event\.pull_request\.title \}\}$' "$LG" || H="${H}the title is not passed as env PR_TITLE"$'\n'
  # shellcheck disable=SC2016  # literal workflow text
  grep -qF "printf '%s' \"\$PR_TITLE\" > \"\$D/title.txt\"" "$LG" || H="${H}the title is not written to \$D/title.txt with printf '%s'"$'\n'
  # shellcheck disable=SC2016  # literal workflow text
  grep -qF -- '--pr-title-file "$D/title.txt"' "$LG" || H="${H}the gate is not given --pr-title-file"$'\n'
  report "$H" "lesson-gate.yml: the PR title is judged (env: to a file to --pr-title-file)" "lesson-gate.yml: the PR title"
  # The secret scan reads the gate's texts one file each (a pattern cannot span two texts).
  H=""
  # shellcheck disable=SC2016  # literal workflow text
  grep -qF -- '--scan-dir "$D/scan"' "$LG" || H="${H}the gate is not given --scan-dir \$D/scan"$'\n'
  # shellcheck disable=SC2016  # literal workflow text
  grep -qF 'scan --text-file "${FILES[@]}"' "$LG" || H="${H}the scan does not read the scan directory's files one by one"$'\n'
  report "$H" "lesson-gate.yml: the secret scan reads each text the gate wrote as its own file" "lesson-gate.yml: the scan files"
fi

# 11b. One judge, as a mistake guard on main's own workflows: no file under .github/workflows/
# or template/.github/workflows/ other than lesson-gate.yml mentions "lesson gate" at all (any
# case; spaces, `_`, `-` or a literal `\x20` between the words), so no key spelling, quoting,
# folded scalar, flow mapping or matrix value can name a second "Lesson gate" job. The required
# check is matched by name. Not caught: a name built from an expression, and a workflow on a PR
# branch (this check runs on main's files).
H=""
for f in .github/workflows/* template/.github/workflows/*; do
  [ -f "$f" ] || continue
  [ "$f" = "$LG" ] && continue
  h=$(grep -niE 'lesson([[:space:]_-]|\\x20)*gate' "$f" || true)
  [ -z "$h" ] || H="$H$f: $h"$'\n'
done
report "$H" "no workflow but lesson-gate.yml mentions 'lesson gate'" "a workflow other than lesson-gate.yml mentions 'lesson gate' (the required check is matched by name)"
# One merger, as the same mistake guard: the auto-merge job of lesson-gate.yml (11e) is the only
# workflow code that merges a PR or turns auto-merge on, and no workflow runs on workflow_run
# (a second, separately triggered place where a write token could meet a PR's verdict).
H=""
for f in .github/workflows/* template/.github/workflows/*; do
  [ -f "$f" ] || continue
  h=$(grep -nE 'workflow_run' "$f" || true)
  [ -z "$h" ] || H="$H$f: $h"$'\n'
  [ "$f" = "$LG" ] && continue
  h=$(grep -nE 'gh[[:space:]]+(.*[[:space:]])?pr[[:space:]]+merge|pulls/[^[:space:]]*/merge|/merges([^[:alnum:]_-]|$)|merge-async|mergePullRequest|enablePullRequestAutoMerge|mergeBranch|--auto([^-[:alnum:]]|$)' "$f" || true)
  [ -z "$h" ] || H="$H$f: $h"$'\n'
done
report "$H" "no workflow but lesson-gate.yml's auto-merge job merges or turns on auto-merge, and none runs on workflow_run" "a second workflow merges, turns on auto-merge or runs on workflow_run"

# 11c. The batch check runs on every PR into main, inside ci.yml's "Python tools" job (a
# required check: its name must not change), and a refusal fails that job. The two batch
# steps (the label step and the check step) are pinned by the sha256 of their text, as
# lesson-gate.yml is: a semantic pin can be dodged (an `exit 0` before the check, `|| rc=0`,
# a variable reassigned, a dropped `set -e`), a digest cannot. The checks after it say what
# the steps and the job must keep, and why.
CI=.github/workflows/ci.yml
BATCH_SHA256=abd76b134ad5b289615de4a0698e603b8001498c675e80936d4c62ccf158b2f7
JOB=$(awk '/^  python-tools:$/ { j = 1; print; next } j && /^  [^[:space:]#]/ { j = 0 } j' "$CI")
# A step: from its `- name:` line to the next step or the end of the job.
step_text() { awk -v n="      - name: $1" '$0 == n { s = 1; print; next } s && /^      - / { s = 0 } s' <<< "$JOB"; }
LSTEP=$(step_text 'Lesson batch maintainer-edit label (PRs into main)')
STEP=$(step_text 'Lesson batch check and summary (PRs into main)')
H=""
[ -n "$JOB" ] || H="${H}ci.yml has no python-tools job"$'\n'
[ -n "$LSTEP" ] || H="${H}no 'Lesson batch maintainer-edit label' step in the Python tools job"$'\n'
[ -n "$STEP" ] || H="${H}no 'Lesson batch check and summary' step in the Python tools job"$'\n'
if command -v sha256sum >/dev/null 2>&1; then got=$(printf '%s\n%s\n' "$LSTEP" "$STEP" | sha256sum); else got=$(printf '%s\n%s\n' "$LSTEP" "$STEP" | shasum -a 256); fi
got=${got%% *}
[ "$got" = "$BATCH_SHA256" ] || H="${H}the two lesson batch steps of ci.yml have sha256 $got; the pin is $BATCH_SHA256.
Any edit to them must change this pin in the same PR, where a reviewer sees the diff and the
new digest together: set BATCH_SHA256 in scripts/ci/tests/test-literals.sh section 11c to the
digest this check prints."
H="${H:+$H$'\n'}"
grep -qxF '    name: Python tools' <<< "$JOB" || H="${H}the python-tools job is not named exactly 'Python tools'"$'\n'
h=$(grep -nE '^    if:' <<< "$JOB" || true); [ -z "$h" ] || H="${H}a job-level if: on Python tools: $h"$'\n'
# Split in two: the whole word would read to lint-shell as this file turning the option on.
want_set="          set -euo pipe""fail"
for s in "$LSTEP" "$STEP"; do
  grep -qxF "        if: github.event_name == 'pull_request' && github.base_ref == 'main'" <<< "$s" \
    || H="${H}a lesson batch step's if: is not exactly pull_request events into main"$'\n'
  grep -qxF -- "$want_set" <<< "$s" || H="${H}a lesson batch step does not start with set -eu and the pipe option"$'\n'
done
# shellcheck disable=SC2016  # literal workflow text
grep -qF 'python3 -I scripts/lesson_batch.py --repo . --base "$BASE_SHA" --head "$HEAD_SHA" --check' <<< "$STEP" \
  || H="${H}the step does not run lesson_batch.py --check on the base and head SHAs"$'\n'
# shellcheck disable=SC2016  # literal workflow text
grep -qF 'if [ "$rc" -ne 0 ]; then' <<< "$STEP" && grep -qF 'The lesson batch check refused this change' <<< "$STEP" \
  || H="${H}a refusal does not end the step with exit 1"$'\n'
grep -qF '"shape: OK; gitleaks: clean"' <<< "$STEP" || H="${H}the inserted rows' gitleaks scan is not required clean"$'\n'
# shellcheck disable=SC2016  # literal workflow text
grep -qF '[ "$SIZE" -gt 921600 ]' <<< "$STEP" || H="${H}an oversized summary does not fail the step"$'\n'
h=$(grep -nE 'continue-on-error|\|\|[[:space:]]*true' <<< "$JOB" || true); [ -z "$h" ] || H="${H}the job can pass a failed step: $h"$'\n'
grep -qxF '          fetch-depth: 2' <<< "$JOB" || H="${H}the checkout does not fetch the merge commit's parents (fetch-depth: 2)"$'\n'
grep -qxF '    types: [opened, synchronize, reopened, edited]' "$CI" \
  || H="${H}pull_request does not fire on edited (a PR retargeted onto main would skip the check)"$'\n'
report "$H" "ci.yml: the Python tools job runs lesson_batch.py --check on PRs into main (steps pinned by sha256), and a refusal fails it" "ci.yml: the lesson batch steps"
# 11d. --maintainer-edit (released rows or prose may change) is given only when the label
# step says true: the PR carries lessons-maintainer-edit, read LIVE from the API (a re-run
# reuses the event's payload, whose labels are stale), and the label's newest `labeled` event
# is strictly later than this run's created_at (a later push starts a new run, created after
# the label). A failed read fails the step (no fallback to either mode). Only the label step
# holds the token; the PR's own Python runs without it. The job's token reads contents and
# pull requests, nothing more.
H=""
[ "$(grep -c -- '--maintainer-edit' "$CI")" -eq 1 ] || H="${H}--maintainer-edit appears other than once in ci.yml"$'\n'
# shellcheck disable=SC2016  # literal workflow text
GATE=$(grep -A1 -xF '          if [ "$MAINTAINER" = true ]; then' <<< "$STEP" || true)
[ "$(sed -n 2p <<< "$GATE")" = "            MODE=(--maintainer-edit)" ] \
  || H="${H}MODE=(--maintainer-edit) is not set only when the label step said true"$'\n'
grep -qxF '          MODE=()' <<< "$STEP" || H="${H}MODE is not reset to () before the test"$'\n'
# shellcheck disable=SC2016  # literal workflow text
grep -qxF '          MAINTAINER: ${{ steps.label.outputs.maintainer }}' <<< "$STEP" \
  || H="${H}MAINTAINER does not come from the label step's output"$'\n'
grep -qxF '        id: label' <<< "$LSTEP" || H="${H}the label step is not id: label"$'\n'
h=$(grep -nE 'GH_TOKEN|github\.token|secrets\.' <<< "$STEP" || true); [ -z "$h" ] || H="${H}the check step holds a token: $h"$'\n'
h=$(grep -nE 'python3|scripts/' <<< "$LSTEP" || true); [ -z "$h" ] || H="${H}the label step runs code of the PR's tree: $h"$'\n'
want="          LABELS=\$(gh api \"repos/\$REPO/pulls/\$PR_NUMBER\" --jq '.labels[].name') \\"
grep -qxF -- "$want" <<< "$LSTEP" || H="${H}the labels are not read live with gh api repos/\$REPO/pulls/\$PR_NUMBER"$'\n'
grep -qxF "            || { echo \"::error::Could not read the PR's labels: no mode is chosen without them.\"; exit 1; }" <<< "$LSTEP" \
  || H="${H}a failed label read does not fail the step"$'\n'
want="          CREATED=\$(gh api \"repos/\$REPO/actions/runs/\$RUN_ID\" --jq '.created_at') \\"
grep -qxF -- "$want" <<< "$LSTEP" || H="${H}this run's created_at is not read"$'\n'
# shellcheck disable=SC2016  # literal workflow text
grep -qF 'gh api --paginate "repos/$REPO/issues/$PR_NUMBER/events"' <<< "$LSTEP" || H="${H}the label events are not read on every page"$'\n'
# shellcheck disable=SC2016  # literal workflow text
grep -qxF '            if [ "$LAST_S" -le "$CREATED_S" ]; then' <<< "$LSTEP" || H="${H}a label not strictly after the run's creation is not refused"$'\n'
h=$(grep -nE 'pull_request\.labels|\.labels\b' "$CI" | grep -vF "'.labels[].name'" || true); [ -z "$h" ] || H="${H}labels read from elsewhere (the event payload?): $h"$'\n'
PERMS=$(awk '/^    permissions:$/ { p = 1; next } p && /^      [a-z-]+: / { sub(/[[:space:]]*#.*/, ""); print; next } p { p = 0 }' <<< "$JOB")
[ "$PERMS" = "$(printf '      contents: read\n      pull-requests: read')" ] || H="${H}the job's permissions are not exactly contents: read, pull-requests: read: $PERMS"$'\n'
report "$H" "ci.yml: --maintainer-edit only under a live label added after this run was created, a failed read fails the step, only the label step holds the token" "ci.yml: the maintainer-edit label"

# 11e. The Lesson auto-merge (ADR 0009): the second job of lesson-gate.yml holds the only write
# token of the Lesson loop's PR workflows (contents: write, the built-in token). It merges a PR
# the judge passed with the LESSON-ONLY rule and nothing else: never a SYNC or a RETRACT, never
# a fork, only a lesson/... branch of this repository opened by a writer, only while staging is
# the commit the judge read, with a merge commit bound to the judged head SHA. It checks out
# nothing and runs no file of any branch. The whole file is pinned by section 11's digest; the
# two run blocks (the gate job's last step, which turns the judge's first line into fixed
# words, and the merge step) are pinned by their own digests too, so a review sees which one
# moved. The semantic pins say what each must keep, and each fails on a broken copy below. The
# blocks' behaviour is tested by scripts/ci/tests/test-lesson-auto-merge.sh.
AM_VERDICT_SHA256=2c9e4163a2b62458665c6f974270122bd4382dc5996cb9a323ee23f790d2189b
AM_MERGE_SHA256=380d99cbd2f56d7dc4b77e3afd45c6b74f98c42506743ca8219a6719331fc17d
AM_SET="set -euo pipe""fail"
# am_run_block <file> <step name>: that step's `run: |` lines as written.
am_run_block() {
  awk -v n="      - name: $2" '$0 == n { s = 1; next } s && /^      - name:/ { exit }
    s && /^        run: \|$/ { r = 1; next }
    r { if ($0 !~ /^          / && $0 !~ /^[[:space:]]*$/) exit; print }' "$1"
}
am_sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -d' ' -f1; }
AM_VERDICT_STEP='Verdict for the auto-merge job (fixed words only)'
AM_MERGE_STEP='Merge the judged commit (merge commit, bound to the head SHA)'
# automerge_findings <file>: one `[tag] reason` line per broken property, nothing when sound.
# shellcheck disable=SC2016,SC1003  # literal workflow text: `$` and a trailing backslash in single quotes are intended
automerge_findings() {
  local f=$1 gate am vb mb code got n want
  gate=$(lg_job "$f" lesson-gate)
  am=$(lg_job "$f" lesson-auto-merge)
  vb=$(am_run_block "$f" "$AM_VERDICT_STEP")
  mb=$(am_run_block "$f" "$AM_MERGE_STEP")
  got=$(printf '%s\n' "$vb" | am_sha)
  [ "$got" = "$AM_VERDICT_SHA256" ] || echo "[digest] the verdict step's run block has sha256 $got; the pin is $AM_VERDICT_SHA256. Any edit to it must change AM_VERDICT_SHA256 in scripts/ci/tests/test-literals.sh section 11e in the same PR."
  got=$(printf '%s\n' "$mb" | am_sha)
  [ "$got" = "$AM_MERGE_SHA256" ] || echo "[digest] the merge step's run block has sha256 $got; the pin is $AM_MERGE_SHA256. Any edit to it must change AM_MERGE_SHA256 in scripts/ci/tests/test-literals.sh section 11e in the same PR."
  [ "$(grep -E '^  [A-Za-z0-9_-]+:$' "$f")" = "$(printf '  lesson-gate:\n  lesson-auto-merge:')" ] \
    || echo "[jobs] the jobs are not exactly lesson-gate then lesson-auto-merge"
  # The job: after the gate, only on its LESSON-ONLY output, a PR from here on a lesson/ branch.
  grep -qxF '    needs: lesson-gate' <<< "$am" || echo "[needs] the auto-merge job does not need the gate job"
  [ "$(grep -cE '^[[:space:]]*if:' "$f")" -eq 1 ] || echo "[needs] not exactly one if: in the file (the auto-merge job's)"
  grep -qxF "    if: needs.lesson-gate.outputs.rule == 'LESSON-ONLY' && github.event.pull_request.head.repo.full_name == github.repository && startsWith(github.event.pull_request.head.ref, 'lesson/') && !github.event.pull_request.draft" <<< "$am" \
    || echo "[needs] the auto-merge job's if: is not the pinned LESSON-ONLY, same-repository, lesson/, not-draft condition"
  grep -qxF '    types: [opened, synchronize, reopened, edited, ready_for_review]' "$f" \
    || echo "[needs] the trigger's types are not exactly opened, synchronize, reopened, edited, ready_for_review (edited re-judges a title or base change, ready_for_review a draft made ready)"
  { [ "$(grep -E '^[[:space:]]*runs-on:' <<< "$am")" = '    runs-on: ubuntu-latest' ] && grep -qxF '    timeout-minutes: 5' <<< "$am"; } \
    || echo "[runner] the auto-merge job is not ubuntu-latest with timeout-minutes: 5"
  n=$(awk '/^    permissions:$/ { p = 1; next } p && /^      [a-z-]+: / { print; next } p { p = 0 }' <<< "$am")
  [ "$n" = "$(printf '      contents: write\n      pull-requests: read')" ] \
    || echo "[permissions] the auto-merge job's permissions are not exactly contents: write, pull-requests: read: $n"
  [ "$(grep -cE '^[[:space:]]*permissions:' "$f")" -eq 3 ] || echo "[permissions] not exactly three permissions: keys (the workflow's {} and one per job)"
  grep -qxF 'permissions: {}' "$f" || echo "[permissions] workflow-level permissions is not {}"
  n=$(grep -nE 'write-all|read-all|secrets\.|uses:|with:|[^a-z]token:|container:|services:|continue-on-error|working-directory|shell:|defaults:|environment:|^    env:|^    outputs:|^    strategy:' <<< "$am" || true)
  [ -z "$n" ] || echo "[checkout] the auto-merge job uses an action, a secret, a container, an environment, a job-level env or another key it must not: $n"
  n=$(grep -nE 'continue-on-error' "$f" || true)
  [ -z "$n" ] || echo "[checkout] a continue-on-error in the file (the Judge step or any other could pass a failure): $n"
  # The run text: no checkout, no script, no git, no interpreter beyond bash, jq and gh.
  code=$(grep -vE '^[[:space:]]*#' <<< "$mb" || true)
  [ "$(grep -cE '^        run: \|$' <<< "$am")" -eq 1 ] && [ "$(grep -cE '^[[:space:]]*(- )?run:' <<< "$am")" -eq 1 ] \
    || echo "[code] the auto-merge job is not exactly one run: | step"
  n=$(grep -nE '(^|[^[:alnum:]_./-])(git|python3?|node|perl|ruby|curl|wget|eval|source|bash|sh|zsh|dash|xargs|env|exec)([[:space:]]|$)|checkout|scripts/|\$\{\{|(^|[;&|])[[:space:]]*\.[[:space:]]' <<< "$code" || true)
  [ -z "$n" ] || echo "[code] the merge step runs something beyond bash, jq and gh, or interpolates an expression: $n"
  [ "$(sed -n 2p <<< "$mb")" = "          $AM_SET" ] || echo "[set] the merge step's second line is not the strict-mode set line"
  [ "$(sed -n 1p <<< "$vb")" = "          $AM_SET" ] || echo "[set] the verdict step's first line is not the strict-mode set line"
  n=$(printf '%s\n%s\n' "$vb" "$mb" | grep -nE '(^|[;&|[:space:]])set[[:space:]]+\+|shopt[[:space:]]+-u|trap[[:space:]]' || true)
  [ -z "$n" ] || echo "[set] a step turns a strict-mode option off or sets a trap: $n"
  # Every value through env:, the token in the merge step only.
  want='GH_TOKEN REPO REPO_ID EVENT_NAME PR_NUMBER PR_TITLE BASE_REF BASE_REPO HEAD_REF HEAD_REPO HEAD_REPO_ID HEAD_SHA RULE JUDGED_HEAD JUDGED_STAGING JUDGED_MAIN '
  got=$(awk -v n="      - name: $AM_MERGE_STEP" '$0 == n { s = 1; next } s && /^        env:$/ { e = 1; next }
    e && /^          [A-Z_]+: / { k = $1; sub(/:$/, "", k); printf "%s ", k; next } e { exit }' "$f")
  [ "$got" = "$want" ] || echo "[env] the merge step's env keys are not exactly: $want(got: $got)"
  for v in 'GH_TOKEN: ${{ github.token }}' 'RULE: ${{ needs.lesson-gate.outputs.rule }}' 'JUDGED_HEAD: ${{ needs.lesson-gate.outputs.head }}' \
           'JUDGED_STAGING: ${{ needs.lesson-gate.outputs.staging }}' 'JUDGED_MAIN: ${{ needs.lesson-gate.outputs.main }}' \
           'HEAD_SHA: ${{ github.event.pull_request.head.sha }}' 'HEAD_REF: ${{ github.event.pull_request.head.ref }}' \
           'HEAD_REPO: ${{ github.event.pull_request.head.repo.full_name }}' 'HEAD_REPO_ID: ${{ github.event.pull_request.head.repo.id }}' \
           'REPO_ID: ${{ github.repository_id }}' 'PR_TITLE: ${{ github.event.pull_request.title }}'; do
    grep -qxF "          $v" <<< "$am" || echo "[env] missing the env line: $v"
  done
  [ "$(grep -c 'GH_TOKEN' <<< "$am")" -eq 1 ] || echo "[env] GH_TOKEN is not on exactly one line of the auto-merge job"
  # The verdict: the gate job's last step, id verdict, fixed words from the judge's first line.
  [ "$(grep -E '^      - name: ' <<< "$gate" | tail -n 1)" = "      - name: $AM_VERDICT_STEP" ] \
    || echo "[verdict] the verdict step is not the gate job's last step"
  [ "$(awk '/^    outputs:$/ { o = 1; next } o && /^      [a-z]+: / { print; next } o { o = 0 }' <<< "$gate")" \
    = "$(printf '      rule: ${{ steps.verdict.outputs.rule }}\n      head: ${{ steps.verdict.outputs.head }}\n      staging: ${{ steps.verdict.outputs.staging }}\n      main: ${{ steps.verdict.outputs.main }}')" ] \
    || echo "[verdict] the gate job's outputs are not exactly rule, head, staging and main from steps.verdict"
  grep -qxF '        id: verdict' <<< "$gate" || echo "[verdict] no step id: verdict"
  [ "$(grep -cE '^        id:' "$f")" -eq 1 ] || echo "[verdict] not exactly one step id in the file"
  n=$(grep -nE 'GH_TOKEN|token|python|scripts/|gh ' <<< "$vb" || true)
  [ -z "$n" ] || echo "[verdict] the verdict step holds a token or runs a script: $n"
  grep -qxF "          RE='^Lesson gate: PASS \\(rule LESSON-ONLY\\): [1-9][0-9]* row\\(s\\) appended: '" <<< "$vb" \
    || echo "[verdict] the LESSON-ONLY pattern is not the pinned line"
  grep -qxF '          if [[ "$FIRST" =~ $RE ]] && [ "$N" = 1 ] && [ -f "$D/scan/row-01.txt" ]; then' <<< "$vb" \
    || echo "[verdict] LESSON-ONLY is not given only for the first line, one verdict line and the scanned rows"
  [ "$(grep -c 'RULE=LESSON-ONLY' <<< "$vb")" -eq 1 ] || echo "[verdict] RULE=LESSON-ONLY is set other than once"
  # Rows scanned (only a LESSON-ONLY pass writes them) but no verdict recognised: red, never a silent skip.
  { grep -qxF '          if [ "$RULE" != LESSON-ONLY ] && [ -f "$D/scan/row-01.txt" ]; then' <<< "$vb" \
    && [ "$(grep -A2 -xF '          if [ "$RULE" != LESSON-ONLY ] && [ -f "$D/scan/row-01.txt" ]; then' <<< "$vb" | sed -n 3p)" = '            exit 1' ]; } \
    || echo "[verdict] scanned rows without a recognised LESSON-ONLY line do not fail the step"
  grep -qxF "          MAIN=\$(\"\${G[@]}\" rev-parse --verify 'refs/remotes/origin/main^{commit}') || MAIN=\"\"" <<< "$vb" \
    || echo "[verdict] main is not the rev-parsed refs/remotes/origin/main the judge read"
  # The conditions of invariant 2, each a line that ends the step.
  for v in '[ "$RULE" = LESSON-ONLY ] || no ' '[ "$JUDGED_HEAD" = "$HEAD_SHA" ] || no ' '[ "$EVENT_NAME" = pull_request_target ] || no ' \
           '[ "$BASE_REF" = staging ] || no ' '[ "$BASE_REPO" = "$REPO" ] || no ' '[ "$HEAD_REPO" = "$REPO" ] || no ' \
           '[ "$HEAD_REPO_ID" = "$REPO_ID" ] || no ' '[[ "$HEAD_REF" =~ $LESSON_RE ]] || no ' \
           "LESSON_RE='^lesson/[a-z0-9]+(-[a-z0-9]+)*-[0-9]{4}-[0-9]{2}-[0-9]{2}(-[a-z0-9]+)+\$'" \
           "pr '.state == \"open\" and .merged == false' \"\" || no " "pr '.draft == false' \"\" || no " \
           "pr '.head.repo.full_name == \$v' \"\$REPO\" || no " "pr '(.head.repo.id | tostring) == \$v' \"\$REPO_ID\" || no " \
           "pr '.head.sha == \$v' \"\$HEAD_SHA\" || no " "pr '.title == \$v' \"\$PR_TITLE\" || no " \
           "pr '.base.ref == \"staging\" and .base.repo.full_name == \$v' \"\$REPO\" || no " \
           "jq -e '.permission == \"admin\" or .permission == \"write\"' \"\$D/permission.json\" > /dev/null || no " \
           "jq -e --arg s \"\$JUDGED_STAGING\" '.ref == \"refs/heads/staging\" and .object.type == \"commit\" and .object.sha == \$s' \"\$D/staging.json\" > /dev/null \\" \
           "jq -e --arg s \"\$JUDGED_MAIN\" '.ref == \"refs/heads/main\" and .object.type == \"commit\" and .object.sha == \$s' \"\$D/main.json\" > /dev/null \\" \
           'gh api "repos/$REPO/git/ref/heads/main" > "$D/main.json" || no ' \
           "pr '.head.ref == \$v' \"\$HEAD_REF\" || no " \
           "pr '.state == \"open\" and .merged == false and .draft == false' \"\" || no " \
           "pr '.base.ref == \"staging\" and .base.repo.full_name == \$v' \"\$REPO\" || no \"the PR was retargeted.\"" \
           "jq -e 'type == \"object\"' \"\$D/pr.json\" > /dev/null || no " \
           '[ "${#HEAD_REF}" -le 200 ] || no ' \
           '[[ "$HEAD_SHA" =~ ^[0-9a-f]{40}$ ]] || no ' '[[ "$JUDGED_STAGING" =~ ^[0-9a-f]{40}$ ]] || no ' \
           '[[ "$JUDGED_MAIN" =~ ^[0-9a-f]{40}$ ]] || no ' '[[ "$PR_NUMBER" =~ ^[1-9][0-9]{0,9}$ ]] || no ' \
           '[[ "$REPO" =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ ]] || no ' '[[ "$REPO_ID" =~ ^[1-9][0-9]*$ ]] || no ' \
           "AUTHOR=\$(jq -r '.user.login // \"\"' \"\$D/pr.json\")" \
           '[[ "$AUTHOR" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,38}$ ]] || no ' \
           'gh api "repos/$REPO/collaborators/$AUTHOR/permission" > "$D/permission.json" || no ' \
           "jq -e '.merged == true and (.sha | type == \"string\" and test(\"^[0-9a-f]{40}\$\"))' \"\$D/merge.json\" > /dev/null || no "; do
    grep -qF -- "          $v" <<< "$mb" || echo "[conditions] the check is missing or changed: $v"
  done
  # The two PR reads before the merge: the first, and once more right before it.
  [ "$(grep -cxF '          gh api "repos/$REPO/pulls/$PR_NUMBER" > "$D/pr.json" || no "could not read the PR again."' <<< "$mb")" -eq 1 ] \
    || echo "[conditions] the PR is not read once more right before the merge"
  [ "$(grep -c 'collaborators/' <<< "$code")" -eq 1 ] || echo "[conditions] the permission is read other than once, for \$AUTHOR"
  grep -qxF '          no() { echo "::error::Not merged: $1"; exit 1; }' <<< "$mb" || echo "[conditions] no() does not end the step with exit 1"
  # The merge: one REST call, merge method, bound to the judged head; no other merge form.
  [ "$(grep -c -- '-X PUT' <<< "$code")" -eq 1 ] \
    && grep -qxF '          if ! gh api -X PUT "repos/$REPO/pulls/$PR_NUMBER/merge" -f merge_method=merge -f sha="$HEAD_SHA" \' <<< "$code" \
    && grep -qxF '            -f commit_title="Merge pull request #$PR_NUMBER from ${REPO%%/*}/$HEAD_REF" -f commit_message="$PR_TITLE" > "$D/merge.json" 2> "$D/merge.err"; then' <<< "$code" \
    || echo "[merge] the merge is not the one pinned PUT pulls/<n>/merge call (merge method, sha bound, -f fields, its stderr kept out of the log)"
  n=$(grep -nE -- '(^|[[:space:]])(-F|--field|--input|--raw-field)([[:space:]=]|$)' <<< "$code" || true)
  [ -z "$n" ] || echo "[merge] a -F, --field, --input or --raw-field (a value could be read as @file): $n"
  # A refusal: the PR re-read (merged at the judged head: nothing to do), only the HTTP code printed.
  { grep -qxF '            if pr '"'"'.merged == true and .head.sha == $v'"'"' "$HEAD_SHA"; then' <<< "$code" \
    && grep -qxF '            ERR=$(cat "$D/merge.err")' <<< "$code" \
    && grep -qxF '            if [[ "$ERR" =~ \(HTTP\ ([0-9]{3})\) ]]; then CODE=${BASH_REMATCH[1]}; fi' <<< "$code"; } \
    || echo "[merge] a refused merge is not re-read, or its code not taken from gh's (HTTP nnn)"
  n=$(grep -nE '(echo|printf|cat)[^|]*(\$ERR|\$\{ERR|merge\.err)' <<< "$code" | grep -vxF '[0-9]*:            ERR=$(cat "$D/merge.err")' | grep -vE '^[0-9]+:            ERR=\$\(cat "\$D/merge\.err"\)$' || true)
  [ -z "$n" ] || echo "[merge] gh's error text is printed (it may echo text the PR controls): $n"
  n=$(grep -nE '[Ss]quash|[Rr]ebase|--auto|gh[[:space:]]+pr[[:space:]]|gh[[:space:]]+(.*[[:space:]])?pr[[:space:]]+merge|merge-async|/merges|[Gg]raph[Qq][Ll]|mutation|-X[[:space:]]+(POST|PATCH|DELETE)|--method' <<< "$code" || true)
  [ -z "$n" ] || echo "[merge] another merge form or write call: $n"
  [ "$(grep -cE '(^|[^[:alnum:]_-])gh[[:space:]]+api' <<< "$code")" -eq 8 ] || echo "[merge] not exactly eight gh api calls (the PR, the permission, staging, main, the PR again, the merge, the PR after a refusal, the merge commit)"
  grep -qF "'[.parents[].sha] == [\$s, \$h]'" <<< "$code" || echo "[merge] the merge commit's parents are not checked against the judged staging and head"
  # One merge at a time, and nothing else may cancel the gate.
  { grep -qxF '    concurrency:' <<< "$am" && grep -qxF '      group: lesson-auto-merge' <<< "$am" && grep -qxF '      cancel-in-progress: false' <<< "$am"; } \
    || echo "[concurrency] the auto-merge job has no concurrency group lesson-auto-merge with cancel-in-progress: false"
}
# shellcheck disable=SC2016,SC1003  # literal workflow text: `$` and a trailing backslash in single quotes are intended
if [ -f "$LG" ]; then
  H=$(automerge_findings "$LG")
  report "$H" "lesson-gate.yml: the auto-merge job and the verdict step match their sha256 pins; needs the gate, LESSON-ONLY / same repository / lesson/ only, contents write + pull-requests read, no action, no script, every value by env:, the token in one step, the verdict as fixed words from the judge's first line, every condition, one bound merge-commit call, the parents checked, one merge at a time" "lesson-gate.yml: the auto-merge job"
  # 11e (broken copies). Each check fails on a broken copy of the file.
  AT=$(mktemp -d "${TMPDIR:-/tmp}/automerge-literals.XXXXXX")
  am_break() {
    # ENVIRON, not -v: awk would read the backslashes of the anchor and the text as escapes.
    A_MODE=$1 A_ANCHOR=$2 A_TEXT=$3 awk 'BEGIN { mode = ENVIRON["A_MODE"]; anchor = ENVIRON["A_ANCHOR"]; text = ENVIRON["A_TEXT"] }
      !done && $0 == anchor { done = 1; if (mode == "after") print; print text; next } { print }
      END { if (!done) exit 1 }' "$LG" > "$AT/broken.yml" || : > "$AT/broken.yml"
  }
  H=""
  # acase <tag> <mode> <anchor> <text>
  acase() {
    local got
    am_break "$2" "$3" "$4"
    if [ ! -s "$AT/broken.yml" ]; then H="${H}$1: the anchor '$3' is not in $LG"$'\n'; return; fi
    got=$(automerge_findings "$AT/broken.yml")
    grep -qF "[$1]" <<< "$got" || H="${H}$1: no finding for: $2 '$3' -> '$4' (got: $got)"$'\n'
  }
  # shellcheck disable=SC2016  # literal workflow text
  AM_IF="    if: needs.lesson-gate.outputs.rule == 'LESSON-ONLY' && github.event.pull_request.head.repo.full_name == github.repository && startsWith(github.event.pull_request.head.ref, 'lesson/') && !github.event.pull_request.draft"
  # shellcheck disable=SC2016  # literal workflow text
  AM_D='          D="$RUNNER_TEMP/automerge"'
  # shellcheck disable=SC2016  # literal workflow text
  AM_PUT='          if ! gh api -X PUT "repos/$REPO/pulls/$PR_NUMBER/merge" -f merge_method=merge -f sha="$HEAD_SHA" \'
  # shellcheck disable=SC2016  # literal workflow text
  AM_PUT2='            -f commit_title="Merge pull request #$PR_NUMBER from ${REPO%%/*}/$HEAD_REF" -f commit_message="$PR_TITLE" > "$D/merge.json" 2> "$D/merge.err"; then'
  acase digest after "$AM_D" '          true'
  # shellcheck disable=SC2016  # literal workflow text
  acase digest replace '          RULE=OTHER' '          RULE=LESSON-ONLY'
  acase jobs after 'jobs:' $'  other:\n    runs-on: ubuntu-latest'
  acase needs replace '    needs: lesson-gate' '    # needs: lesson-gate'
  acase needs replace "$AM_IF" '    if: always()'
  acase needs replace "$AM_IF" "    if: needs.lesson-gate.outputs.rule != 'OTHER'"
  acase runner replace '    name: Lesson auto-merge' $'    name: Lesson auto-merge\n    runs-on: self-hosted'
  acase permissions replace '      contents: write' '      contents: write-all'
  acase permissions after '      contents: write' '      actions: write'
  acase permissions replace '      contents: write' $'      contents: write\n      pull-requests: write'
  acase checkout replace "      - name: $AM_MERGE_STEP" $'      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1\n'"      - name: $AM_MERGE_STEP"
  acase checkout replace '      cancel-in-progress: false' $'      cancel-in-progress: false\n    continue-on-error: true'
  for w in 'git fetch origin staging' 'python3 x.py' 'bash x.sh' 'source x' 'eval "$X"' 'curl -s x' '. ./x.sh' 'scripts/x' \
           'echo "${{ github.event.pull_request.title }}"'; do
    acase code after "$AM_D" "          $w"
  done
  AM_SC="          # shellcheck disable=SC2016  # \$v, \$s and \$h in single quotes are jq's variables"
  acase set replace "$AM_SC" "$AM_SC"$'\n          set -u'
  acase set replace '          RULE=OTHER' $'          set +e\n          RULE=OTHER'
  # shellcheck disable=SC2016  # literal workflow text
  acase env after '          JUDGED_STAGING: ${{ needs.lesson-gate.outputs.staging }}' '          EXTRA: ${{ github.event.pull_request.body }}'
  # shellcheck disable=SC2016  # literal workflow text
  acase env replace '          RULE: ${{ needs.lesson-gate.outputs.rule }}' "          RULE: LESSON-ONLY"
  acase verdict replace '        id: verdict' '        id: other'
  # shellcheck disable=SC2016  # literal workflow text
  acase verdict replace '      rule: ${{ steps.verdict.outputs.rule }}' '      rule: LESSON-ONLY'
  # shellcheck disable=SC2016  # literal workflow text
  acase verdict replace '          if [[ "$FIRST" =~ $RE ]] && [ "$N" = 1 ] && [ -f "$D/scan/row-01.txt" ]; then' '          if [[ "$FIRST" =~ $RE ]]; then'
  acase verdict replace "          RE='^Lesson gate: PASS \\(rule LESSON-ONLY\\): [1-9][0-9]* row\\(s\\) appended: '" "          RE='^Lesson gate: PASS'"
  # shellcheck disable=SC2016  # literal workflow text
  acase conditions replace '          [ "$RULE" = LESSON-ONLY ] || no "the gate'"'"'s verdict is not the lesson-only rule (a sync or a retract is merged by a person)."' '          :'
  # shellcheck disable=SC2016  # literal workflow text
  acase conditions replace '          [ "$HEAD_REPO" = "$REPO" ] || no "the PR comes from another repository (a fork is never merged here)."' '          :'
  # shellcheck disable=SC2016  # literal workflow text
  acase conditions replace "          pr '.draft == false' \"\" || no \"the PR is a draft.\"" '          :'
  # shellcheck disable=SC2016  # literal workflow text
  acase conditions replace "          pr '.title == \$v' \"\$PR_TITLE\" || no \"the PR title changed after the gate judged it; the newer run decides.\"" '          :'
  # shellcheck disable=SC2016  # literal workflow text
  acase conditions replace '          no() { echo "::error::Not merged: $1"; exit 1; }' '          no() { echo "::error::Not merged: $1"; }'
  acase merge replace "$AM_PUT" "${AM_PUT/merge_method=merge/merge_method=squash}"
  # shellcheck disable=SC2016  # literal workflow text
  acase merge replace "$AM_PUT" '          if ! gh api -X PUT "repos/$REPO/pulls/$PR_NUMBER/merge" -f merge_method=merge \'
  acase merge replace "$AM_PUT2" "${AM_PUT2/-f commit_message=/-F commit_message=}"
  acase merge replace "$AM_PUT2" "${AM_PUT2/ 2> \"\$D\/merge.err\"/}"
  acase merge replace '            ERR=$(cat "$D/merge.err")' $'            ERR=$(cat "$D/merge.err")\n            echo "$ERR"'
  acase merge replace "            if pr '.merged == true and .head.sha == \$v' \"\$HEAD_SHA\"; then" '            if false; then'
  # shellcheck disable=SC2016  # literal workflow text
  acase merge after "$AM_D" '          gh pr merge "$PR_NUMBER" --auto --merge'
  acase merge after "$AM_D" '          gh api graphql -f query=x'
  # shellcheck disable=SC2016  # literal workflow text
  acase merge replace "          if ! jq -e --arg s \"\$JUDGED_STAGING\" --arg h \"\$HEAD_SHA\" '[.parents[].sha] == [\$s, \$h]' \"\$D/commit.json\" > /dev/null; then" '          if false; then'
  # shellcheck disable=SC2016  # literal workflow text
  acase concurrency replace '      group: lesson-auto-merge' '      group: ${{ github.run_id }}'
  acase concurrency replace '      cancel-in-progress: false' '      cancel-in-progress: true'
  acase needs replace '    types: [opened, synchronize, reopened, edited, ready_for_review]' '    types: [opened, synchronize, reopened, ready_for_review]'
  acase needs replace "$AM_IF" "${AM_IF% && !github.event.pull_request.draft}"
  acase checkout replace '    name: Lesson auto-merge' $'    name: Lesson auto-merge\n    environment: x'
  acase checkout replace '    needs: lesson-gate' $'    needs: lesson-gate\n    env:\n      X: y'
  acase checkout replace '      - name: Judge' $'      - name: Judge\n        continue-on-error: true'
  acase env replace '          JUDGED_MAIN: ${{ needs.lesson-gate.outputs.main }}' '          JUDGED_MAIN: x'
  acase verdict replace '      main: ${{ steps.verdict.outputs.main }}' '      main: x'
  acase verdict replace '          if [ "$RULE" != LESSON-ONLY ] && [ -f "$D/scan/row-01.txt" ]; then' '          if false; then'
  for w in "          [[ \"\$JUDGED_MAIN\" =~ ^[0-9a-f]{40}\$ ]] || no \"the main commit the gate read is not 40 hex characters.\"" \
           "          jq -e 'type == \"object\"' \"\$D/pr.json\" > /dev/null || no \"the PR read is not a JSON object.\"" \
           "          pr '.head.ref == \$v' \"\$HEAD_REF\" || no \"the PR's head branch is not the one the gate judged.\"" \
           "          [[ \"\$AUTHOR\" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,38}\$ ]] || no \"the PR's author is not a user login.\"" \
           "          [ \"\${#HEAD_REF}\" -le 200 ] || no \"the head branch name is over 200 characters.\"" \
           "          [[ \"\$PR_NUMBER\" =~ ^[1-9][0-9]{0,9}\$ ]] || no \"the PR number is not a number.\"" \
           "          gh api \"repos/\$REPO/git/ref/heads/main\" > \"\$D/main.json\" || no \"could not read main.\"" \
           "          pr '.base.ref == \"staging\" and .base.repo.full_name == \$v' \"\$REPO\" || no \"the PR was retargeted.\"" \
           "          jq -e '.merged == true and (.sha | type == \"string\" and test(\"^[0-9a-f]{40}\$\"))' \"\$D/merge.json\" > /dev/null || no \"the merge answer does not say merged.\""; do
    acase conditions replace "$w" '          :'
  done
  acase conditions replace "          AUTHOR=\$(jq -r '.user.login // \"\"' \"\$D/pr.json\")" "          AUTHOR=\$(jq -r '.user.login' \"\$D/pr.json\")"
  acase conditions replace '          gh api "repos/$REPO/collaborators/$AUTHOR/permission" > "$D/permission.json" || no "could not read the author'"'"'s permission."' \
    '          gh api "repos/$REPO/collaborators/${REPO%%/*}/permission" > "$D/permission.json" || no "could not read the author'"'"'s permission."'
  rm -rf "$AT"
  report "$H" "lesson-gate.yml: every section-11e check fails on a broken copy (digests, jobs, needs/if/types, runner, permissions, actions and forbidden keys, run text, set line, env, verdict, conditions, merge call and its refusal, concurrency)" "lesson-gate.yml: a section-11e check passed a broken copy"
fi

# 12. The lesson batch notice (.github/workflows/lesson-batch-notice.yml): a daily run with a
# write token (issues) that reads staging, a public branch anyone's lesson can reach. It must
# stay a scheduled or manual run of main's code: no pull request trigger, only main's copy
# acts, no checkout or plumbing that materialises staging (staging is fetched as git objects
# and read by main's script), the token in one step only (the step that runs gh, never the
# one that runs Python), expressions only on known lines, no step output or environment
# file, the issue filter and the state checks in place, one run at a time. The three run
# blocks (Fetch, Decide, Notify) are pinned by the sha256 of their text, as 11c pins the
# batch steps: a semantic pin can be dodged (`|| true`, a dropped option), a digest cannot.
# The semantic pins stay, so a digest change in review comes with the reason it is safe,
# and each is shown to fail on a deliberately broken copy of the file (12b). The Notify
# step's behaviour is tested by scripts/ci/tests/test-notice-notify.sh.
NB=.github/workflows/lesson-batch-notice.yml
NB_FETCH_SHA256=ec545a25288ae0fc8bc512c2ed349493cd973ea5580289f9b122bd934d871c99
NB_DECIDE_SHA256=a14a9cec159467756faa124bac1189525720093d06a2bdacbdb6818a60e5c86f
NB_NOTIFY_SHA256=9df0ec01394a1fd1d2775ea13e1f4721eaf54fdeaf5a180e69d29164f14bf666
NB_CO_PIN=$(grep -m1 -oE 'actions/checkout@[0-9a-f]{40} # v[0-9.]+' .github/workflows/ci.yml || true)
# Built from two pieces: the whole word would read to lint-shell as this file turning it on.
NB_SET="set -euo pipe""fail"
# nb_run_block <file> <step name>: that step's `run: |` lines as written, up to the first
# less-indented line.
nb_run_block() {
  awk -v n="      - name: $2" '$0 == n { s = 1; next } s && /^      - name:/ { exit }
    s && /^        run: \|$/ { r = 1; next }
    r { if ($0 !~ /^          / && $0 !~ /^[[:space:]]*$/) exit; print }' "$1"
}
nb_sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -d' ' -f1; }
# notice_findings <file>: one `[tag] reason` line per broken property, nothing when sound.
notice_findings() {
  local f=$1 trig perms runs code n v step want got
  for step in "Fetch staging (objects only):$NB_FETCH_SHA256" "Decide:$NB_DECIDE_SHA256" "Notify:$NB_NOTIFY_SHA256"; do
    want=${step##*:}; step=${step%:*}
    got=$(nb_run_block "$f" "$step" | nb_sha)
    [ "$got" = "$want" ] || echo "[digest] the run block of step '$step' has sha256 $got; the pin is $want. Any edit to it must change NB_*_SHA256 in scripts/ci/tests/test-literals.sh section 12 in the same PR, where a reviewer sees the diff and the new digest together."
  done
  n=$(awk -v want="          $NB_SET" '/^        run: \|$/ { getline nx; if (nx != want) print NR ": " nx; next }
                                         /^[[:space:]]*(- )?run:/ { print NR ": an inline run:" }' "$f")
  [ -z "$n" ] || echo "[set] a run block whose first line is not the strict-mode set line: $n"
  [ "$(grep -cE '^        run: \|$' "$f")" -eq 3 ] || echo "[set] not exactly three run: | blocks (Fetch, Decide, Notify)"
  trig=$(awk '/^on:/ { v = $0; sub(/^on:[[:space:]]*/, "", v); if (v != "") print "inline:" v; inb = 1; next }
              inb && /^[^[:space:]#]/ { inb = 0 }
              inb && /^  [A-Za-z_]+:/ { k = $1; sub(/:.*/, "", k); print k }' "$f" | sort | tr '\n' ' ')
  [ "$trig" = "schedule workflow_dispatch " ] || echo "[triggers] the triggers are not exactly schedule and workflow_dispatch: $trig"
  n=$(grep -nE 'pull_request|workflow_run|repository_dispatch|issue_comment' "$f" || true)
  [ -z "$n" ] || echo "[triggers] an event other than schedule or workflow_dispatch is named: $n"
  n=$(grep -nE '^[[:space:]]*(inputs|container|services|continue-on-error|defaults|shell|working-directory)[[:space:]]*:' "$f" || true)
  [ -z "$n" ] || echo "[keys] a dispatch input, container, service, continue-on-error, default, shell or working-directory: $n"
  { [ "$(grep -cE '^[[:space:]]*if:' "$f")" -eq 1 ] && grep -qxF "    if: github.ref == 'refs/heads/main'" "$f"; } \
    || echo "[guard] the job's only if: is not exactly github.ref == 'refs/heads/main'"
  { [ "$(grep -cE '^[[:space:]]*runs-on:' "$f")" -eq 1 ] && grep -qxF '    runs-on: ubuntu-latest' "$f"; } \
    || echo "[runner] runs-on is not exactly ubuntu-latest"
  grep -qxF '    timeout-minutes: 10' "$f" || echo "[runner] no timeout-minutes: 10 on the job"
  grep -qxF 'permissions: {}' "$f" || echo "[permissions] workflow-level permissions is not {}"
  [ "$(grep -cE '^[[:space:]]*permissions:' "$f")" -eq 2 ] || echo "[permissions] not exactly two permissions: keys (the workflow's {} and the job's)"
  perms=$(awk '/^    permissions:$/ { p = 1; next } p && /^      [a-z-]+: / { print; next } p { p = 0 }' "$f")
  [ "$perms" = "$(printf '      contents: read\n      issues: write')" ] || echo "[permissions] the job's permissions are not exactly contents: read, issues: write: $perms"
  n=$(grep -nE 'write-all|read-all|secrets\.' "$f" || true)
  [ -z "$n" ] || echo "[permissions] a blanket permission or a secret: $n"
  if [ -z "$NB_CO_PIN" ]; then
    echo "[checkout] ci.yml has no 'actions/checkout@<sha> # v<version>' line to compare with"
  else
    { [ "$(grep -cE 'uses:' "$f")" -eq 1 ] && grep -qxF "        uses: $NB_CO_PIN" "$f"; } \
      || echo "[checkout] not exactly one uses:, ci.yml's checkout pin ($NB_CO_PIN)"
  fi
  grep -qxF '          persist-credentials: false' "$f" || echo "[checkout] the checkout does not set persist-credentials: false"
  grep -qxF '          fetch-depth: 0' "$f" || echo "[checkout] the checkout does not fetch full history (fetch-depth: 0)"
  n=$(grep -nE 'github\[|toJSON\(|^[[:space:]]*token:' "$f" || true)
  [ -z "$n" ] || echo "[expr] github[...], toJSON( or a token: key: $n"
  # shellcheck disable=SC2016  # the literal `${{` is the pattern
  n=$(grep -nF '${{' "$f" | grep -vE '^[0-9]+:          (GH_TOKEN: \$\{\{ github\.token \}\}|REPO: \$\{\{ github\.repository \}\})$' || true)
  [ -z "$n" ] || echo "[expr] an expression outside the two known env lines (GH_TOKEN, REPO): $n"
  # shellcheck disable=SC2016  # literal workflow text
  { [ "$(grep -c 'GH_TOKEN' "$f")" -eq 1 ] && [ "$(grep -c 'github\.token' "$f")" -eq 1 ] \
    && grep -qxF '          GH_TOKEN: ${{ github.token }}' "$f"; } \
    || echo "[token] GH_TOKEN / github.token is not on exactly one line, the env of one step"
  # The token step: the one whose env holds GH_TOKEN, from its `- name:` to the next step.
  n=$(awk '/^      - name:/ { if (hit) exit; buf = "" } { buf = buf $0 "\n" } /GH_TOKEN/ { hit = 1 } END { if (hit) printf "%s", buf }' "$f" \
      | grep -nE 'python|scripts/' || true)
  [ -z "$n" ] || echo "[token] the step with the token runs a script: $n"
  runs=$(awk '
    r && /^[[:space:]]*$/ { print; next }
    r { match($0, /^ */); if (RLENGTH > ind) { print; next } r = 0 }
    /^[[:space:]]*(- )?run:/ { v = $0; sub(/^[[:space:]]*(- )?run:[[:space:]]*/, "", v)
      if (v ~ /^[|>]/) { match($0, /^ */); ind = RLENGTH; r = 1 } else print v }' "$f")
  # The run text without its comment lines: every pin below reads code, never a comment.
  code=$(grep -vE '^[[:space:]]*#' <<< "$runs" || true)
  [ -n "$code" ] || echo "[run] no run: block found (the checks read nothing)"
  n=$(grep -nE 'GITHUB_(OUTPUT|ENV|PATH)' "$f" || true)
  [ -z "$n" ] || echo "[run] a step output or environment-file write: $n"
  n=$(grep -nE '(^|[^[:alnum:]_-])(checkout|switch|worktree|archive|restore|reset|read-tree|checkout-index|cat-file|eval|source|merge|pull|rebase|cherry-pick|apply|am)([^[:alnum:]_-]|$)|git[[:space:]]+show|(^|[;&|[:space:](])(ba|da|k|z)?sh[[:space:]]+[^[:space:]]|\|[[:space:]]*(ba|da|k|z)?sh([[:space:]]|$)|python3?[[:space:]]+(-[A-Za-z]+[[:space:]]+)*-[A-Za-z]*c|(^|[;&|])[[:space:]]*\.[[:space:]]+[^[:space:]]' <<< "$code" || true)
  [ -z "$n" ] || echo "[staging] a command that materialises, merges or runs a tree or text (checkout, reset, read-tree, show, cat-file, merge, pull, rebase, cherry-pick, apply, am, eval, source, sh, a pipe into a shell, python -c, ...): $n"
  n=$(grep -nE '^[[:space:]]*(ref|repository):' "$f" || true)
  [ -z "$n" ] || echo "[staging] a ref:/repository: key (the checkout must take the default branch, never staging): $n"
  # shellcheck disable=SC2016  # literal workflow text
  { grep -qxF '          "${G[@]}" fetch --no-tags --no-recurse-submodules --quiet origin +refs/heads/staging:refs/notice/staging' <<< "$code" \
    && [ "$(grep -cE '(^|[^[:alnum:]_-])fetch([^[:alnum:]_-]|$)' <<< "$code")" -eq 1 ]; } \
    || echo "[staging] staging is not fetched by the one exact fetch line (objects into refs/notice/staging, no other refspec)"
  # shellcheck disable=SC2016  # literal workflow text
  grep -qxF '          python3 -I scripts/lesson_notice.py --repo . --main "$MAIN" --staging "$STAGING" --now "$NOW" --out-dir "$D"' <<< "$code" \
    || echo "[run] the decision is not the exact python3 -I scripts/lesson_notice.py line on the rev-parsed commits"
  # The body reaches gh only as a file: the two gh lines that write it, exactly, and no --body.
  # shellcheck disable=SC2016  # literal workflow text
  { grep -qxF '                gh issue edit "$FIRST" --repo "$REPO" --body-file "$D/body.md"' <<< "$code" \
    && grep -qxF '              gh issue create --repo "$REPO" --title "$TITLE" --body-file "$D/body.md"' <<< "$code" \
    && [ "$(grep -c -- '--body-file' <<< "$code")" -eq 2 ]; } \
    || echo "[body] the create and the edit are not the two exact --body-file lines"
  n=$(grep -nE -- '--body([[:space:]=]|$)|-b[[:space:]]' <<< "$code" || true)
  [ -z "$n" ] || echo "[body] a body given on the command line: $n"
  # Only the bot's own issues, by exact title, from lists that are JSON arrays.
  [ "$(grep -cF 'creator=github-actions%5Bbot%5D' <<< "$code")" -eq 2 ] || echo "[filter] the open and closed lists are not both filtered by creator=github-actions[bot]"
  [ "$(grep -cE '(^|[^[:alnum:]_])FILTER=' "$f")" -eq 1 ] || echo "[filter] FILTER is assigned other than once"
  # shellcheck disable=SC2016  # literal workflow text
  grep -qxF "          FILTER='[.[][] | select((.html_url | contains(\"/issues/\")) and .title == \$t and .user.login == \"github-actions[bot]\" and .user.type == \"Bot\")]'" <<< "$code" \
    || echo "[filter] the jq filter (issue, exact title, the bot's login and type) is not the pinned line"
  # shellcheck disable=SC2016  # literal workflow text
  [ "$(grep -cF -- '--arg t "$TITLE" "$FILTER"' <<< "$code")" -eq 3 ] || echo "[filter] the filter is not applied to the open list and the closed list"
  # shellcheck disable=SC2016  # literal workflow text
  [ "$(grep -cF "jq -e 'type == \"array\"' \"\$D/" <<< "$code")" -eq 2 ] || echo "[filter] the open and closed lists are not each required to be a JSON array"
  # shellcheck disable=SC2016  # literal workflow text
  grep -qF "[ -n \"\$CLOSER\" ] && [ \"\$CLOSER\" != \"github-actions[bot]\" ]" <<< "$code" \
    || echo "[filter] a hand-closed notice is not told from the bot's own close by closed_by"
  # state.txt re-checked, every value, before use.
  # shellcheck disable=SC2016  # literal workflow text
  for v in '[ "$(wc -l < "$D/state.txt")" -eq 7 ]' '[[ "$COUNT" =~ ^[0-9]{1,9}$ ]]' '[[ "$OLDEST" =~ ^[0-9]{1,9}$ ]]' \
           '[[ "$DUE" =~ ^(true|false)$ ]]' '[[ "$IRREGULAR" =~ ^(true|false)$ ]]' '[[ "$STAGING" =~ ^[0-9a-f]{40}$ ]]' \
           '[[ "$MAIN" =~ ^[0-9a-f]{40}$ ]]' '[[ "$ACTION" =~ ^(notify|close_released|close_not_due)$ ]]'; do
    grep -qF -- "$v || { echo \"::error::" <<< "$code" || echo "[state] the check '$v' (failing the step) is missing"
  done
  { grep -qE '^concurrency:$' "$f" && grep -qxF '  group: lesson-batch-notice' "$f" && grep -qxF '  cancel-in-progress: false' "$f"; } \
    || echo "[concurrency] no workflow-level concurrency group lesson-batch-notice with cancel-in-progress: false"
}
if [ ! -f "$NB" ]; then
  bad "the lesson batch notice workflow exists" "missing: $NB"
else
  H=$(notice_findings "$NB")
  report "$H" "lesson-batch-notice.yml: the Fetch, Decide and Notify run blocks match their sha256 pins; schedule + workflow_dispatch only, main's copy only, permissions {} then contents read + issues write, ci.yml's checkout pin, the token in one step that runs no script, staging never materialised, expressions only on known lines, the body as a file, the bot filter and state checks, one run at a time" "lesson-batch-notice.yml"
  # 12b. Each check fails on a broken copy. break_copy <mode> <anchor line> <text>: the file
  # with <text> inserted after (mode after) or put in place of (mode replace) the first line
  # equal to <anchor>; nothing is written when the anchor is missing (the case then fails).
  NT=$(mktemp -d "${TMPDIR:-/tmp}/notice-test.XXXXXX")
  break_copy() {
    awk -v mode="$1" -v anchor="$2" -v text="$3" '
      !done && $0 == anchor { done = 1; if (mode == "after") print; print text; next } { print }
      END { if (!done) exit 1 }' "$NB" > "$NT/broken.yml" || : > "$NT/broken.yml"
  }
  H=""
  # bcase <tag> <mode> <anchor> <text>
  bcase() {
    local got
    break_copy "$2" "$3" "$4"
    if [ ! -s "$NT/broken.yml" ]; then H="${H}$1: the anchor '$3' is not in $NB"$'\n'; return; fi
    got=$(notice_findings "$NT/broken.yml")
    grep -qF "[$1]" <<< "$got" || H="${H}$1: no finding for: $2 '$3' -> '$4' (got: $got)"$'\n'
  }
  # shellcheck disable=SC2016  # literal workflow text
  NOTICE_D='          D="$RUNNER_TEMP/notice"'
  # shellcheck disable=SC2016  # literal workflow text
  OPEN_LINE='          gh api --paginate --slurp "repos/$REPO/issues?state=open&creator=github-actions%5Bbot%5D&per_page=100" > "$D/open.json"'
  # shellcheck disable=SC2016  # literal workflow text
  FETCH_LINE='          "${G[@]}" fetch --no-tags --no-recurse-submodules --quiet origin +refs/heads/staging:refs/notice/staging'
  FILTER_LINE="          FILTER='[.[][] | select((.html_url | contains(\"/issues/\")) and .title == \$t and .user.login == \"github-actions[bot]\" and .user.type == \"Bot\")]'"
  bcase digest replace "$OPEN_LINE" "$OPEN_LINE || true"
  bcase digest after "$NOTICE_D" '          true'
  bcase set replace "          $NB_SET" '          set -u'
  bcase triggers after 'on:' '  pull_request:'
  bcase triggers after '  workflow_dispatch:' '  push:'
  bcase keys after '  workflow_dispatch:' '    inputs:'
  bcase keys after '    timeout-minutes: 10' '    container: ubuntu:latest'
  bcase keys after '      - name: Decide' '        continue-on-error: true'
  bcase guard replace "    if: github.ref == 'refs/heads/main'" '    # no guard'
  bcase guard replace "    if: github.ref == 'refs/heads/main'" '    if: always()'
  bcase runner replace '    runs-on: ubuntu-latest' '    runs-on: self-hosted'
  bcase runner replace '    timeout-minutes: 10' '    # no timeout'
  bcase permissions replace 'permissions: {}' 'permissions: write-all'
  bcase permissions after '      issues: write' '      pull-requests: write'
  bcase permissions replace '      contents: read' '      contents: write'
  bcase checkout replace "        uses: $NB_CO_PIN" '        uses: actions/checkout@0000000000000000000000000000000000000000 # v7.0.1'
  bcase checkout replace '          persist-credentials: false' '          persist-credentials: true'
  bcase checkout replace '          fetch-depth: 0' '          fetch-depth: 1'
  # shellcheck disable=SC2016  # literal workflow text
  bcase expr after '          REPO: ${{ github.repository }}' "          EV: \${{ github['event'] }}"
  # shellcheck disable=SC2016  # literal workflow text
  bcase expr after '          REPO: ${{ github.repository }}' '          EV: ${{ toJSON(github.event) }}'
  bcase expr after '          persist-credentials: false' '          token: x'
  # shellcheck disable=SC2016  # literal workflow text
  bcase expr after "$NOTICE_D" '          echo "${{ github.event.inputs.x }}"'
  # shellcheck disable=SC2016  # literal workflow text
  bcase expr after '          REPO: ${{ github.repository }}' '          SHA: ${{ github.sha }}'
  bcase token after '      - name: Decide' '        env: { GH_TOKEN: x }'
  bcase token after "          TITLE='Lesson batch ready for review'" '          python3 scripts/x.py'
  # shellcheck disable=SC2016  # literal workflow text
  bcase run after "$NOTICE_D" '          echo "x=1" >> "$GITHUB_OUTPUT"'
  # shellcheck disable=SC2016  # literal workflow text
  bcase run replace '          python3 -I scripts/lesson_notice.py --repo . --main "$MAIN" --staging "$STAGING" --now "$NOW" --out-dir "$D"' \
    '          # python3 -I scripts/lesson_notice.py --repo . --main "$MAIN" --staging "$STAGING" --now "$NOW" --out-dir "$D"'
  bcase staging after '          persist-credentials: false' '          ref: staging'
  # shellcheck disable=SC2016  # literal workflow text
  for w in 'git checkout refs/notice/staging' 'git switch --detach refs/notice/staging' 'git reset --hard refs/notice/staging' \
           'git read-tree refs/notice/staging' 'git checkout-index -a' 'git show refs/notice/staging:x > y' 'git cat-file -p x' \
           'git worktree add w refs/notice/staging' 'git archive refs/notice/staging' 'git restore --source x .' \
           'git merge refs/notice/staging' 'git pull origin staging' 'git rebase refs/notice/staging' \
           'git cherry-pick refs/notice/staging' 'git diff x y | git apply' 'git format-patch -1 x --stdout | git am' \
           'eval "$X"' 'source x.sh' 'bash x.sh' 'sh x.sh' '. ./x.sh' 'true; . x.sh' 'bash -c "$X"' 'sh -ec "$X"' \
           'curl -s x | bash' 'cat x | sh' 'python3 -c "print(1)"' 'python -I -c "print(1)"'; do
    bcase staging after "$NOTICE_D" "          $w"
  done
  bcase staging replace "$FETCH_LINE" "          # ${FETCH_LINE#          }"
  bcase staging replace "$FETCH_LINE" "$FETCH_LINE +refs/heads/main:refs/notice/x"
  bcase staging after "$FETCH_LINE" '          git fetch origin refs/pull/1/head'
  # shellcheck disable=SC2016  # literal workflow text
  bcase body replace '                gh issue edit "$FIRST" --repo "$REPO" --body-file "$D/body.md"' \
    '                gh issue edit "$FIRST" --repo "$REPO" --body "$(cat "$D/body.md")" # --body-file "$D/body.md"'
  # shellcheck disable=SC2016  # literal workflow text
  bcase body replace '              gh issue create --repo "$REPO" --title "$TITLE" --body-file "$D/body.md"' \
    '              gh issue create --repo "$REPO" --title "$TITLE" -b "$(cat "$D/body.md")"'
  # shellcheck disable=SC2016  # literal workflow text
  bcase filter replace "$OPEN_LINE" '          gh api --paginate --slurp "repos/$REPO/issues?state=open&per_page=100" > "$D/open.json"'
  bcase filter replace "$FILTER_LINE" "          FILTER='[.[][] | select(.title == \$t)]'"
  bcase filter replace "$FILTER_LINE" "          FILTER='[.[][] | select((.html_url | contains(\"/issues/\")) and .title == \$t and .user.login == \"github-actions[bot]\")]'"
  bcase filter after "$FILTER_LINE" "          FILTER='[.[][]]'"
  # shellcheck disable=SC2016  # literal workflow text
  bcase filter replace '          jq -e '\''type == "array"'\'' "$D/open.json" > /dev/null || { echo "::error::The open-issue list is not a JSON array."; exit 1; }' '          :'
  # shellcheck disable=SC2016  # literal workflow text
  bcase filter replace '                if [ -n "$CLOSER" ] && [ "$CLOSER" != "github-actions[bot]" ]; then' '                if true; then'
  # shellcheck disable=SC2016  # literal workflow text
  bcase state replace '          [[ "$ACTION" =~ ^(notify|close_released|close_not_due)$ ]] || { echo "::error::action is not a known action."; exit 1; }' '          :'
  # shellcheck disable=SC2016  # literal workflow text
  bcase state replace '          [ "$(wc -l < "$D/state.txt")" -eq 7 ] || { echo "::error::state.txt is not seven lines."; exit 1; }' '          :'
  # shellcheck disable=SC2016  # literal workflow text
  bcase state replace '          [[ "$IRREGULAR" =~ ^(true|false)$ ]] || { echo "::error::irregular is not true or false."; exit 1; }' '          :'
  # shellcheck disable=SC2016  # literal workflow text
  bcase state replace '          [[ "$COUNT" =~ ^[0-9]{1,9}$ ]] || { echo "::error::count is not a number."; exit 1; }' '          [[ "$COUNT" =~ ^[0-9]{1,9}$ ]] || true'
  bcase concurrency replace '  cancel-in-progress: false' '  cancel-in-progress: true'
  # shellcheck disable=SC2016  # literal workflow text
  bcase concurrency replace '  group: lesson-batch-notice' '  group: ${{ github.run_id }}'
  rm -rf "$NT"
  report "$H" "lesson-batch-notice.yml: every section-12 check fails on a broken copy (digests, set line, triggers, keys, guard, runner, permissions, checkout, expressions, token, run text, staging, body, filter, state, concurrency)" "lesson-batch-notice.yml: a section-12 check passed a broken copy"
fi

# 13. /dev-brain:promote-lesson: the lesson PR goes to dev-brain's staging, and the agent never
# merges or enables auto-merge (review of #46: an exception in the guard hook could not be bound
# to dev-brain). dev-brain merges the PR itself (lesson-gate.yml's auto-merge job, section 11e,
# ADR 0009), so no merge or auto-merge line is printed for anyone to type any more. Each
# publishing call verifies the manifest of what the user confirmed first. Exemptions match whole
# lines, never substrings.
PL=commands/promote-lesson.md
H=""
# fenced_lines <file>: "file:text" for every line inside a fenced code block (any info string).
fenced_lines() { awk -v f="$1" '/^[[:space:]]*```/ { fence = !fence; next } fence { print f ":" $0 }' "$1"; }
h=""
for f in commands/*.md agents/*.md skills/*/*.md; do
  h="$h$(fenced_lines "$f" | grep -E 'gh[[:space:]]+(.*[[:space:]])?pr[[:space:]]+merge.*--auto|--auto.*gh[[:space:]]+pr[[:space:]]+merge|enablePullRequestAutoMerge' || true)"
done
[ -z "$h" ] || H="${H}a fenced block enables auto-merge:"$'\n'"$h"$'\n'
# shellcheck disable=SC2016  # literal command text
h=$(grep -HE -- '--auto([^-[:alnum:]]|$)|enablePullRequestAutoMerge|auto_merge|automerge|pulls/[^[:space:]/]+/merge([^a-z-]|$)' commands/*.md agents/*.md skills/*/*.md \
  | grep -vxF -- 'skills/lessons/LESSONS.md:| C1 | Without protected branches GitHub never blocks a merge, so the merge guard reads every check row itself: classify `fail` and `cancel` as RED, never `gh pr merge --auto`. Protected branches with required checks are the boundary once they are on; the guard stays in front of them. | IELTS bug-535 (PR #1624 merged with a failed Quality Gate), memory project_ci_gates_nonblocking | `wait-green.sh`; `/dev-brain:save` Step 8b/9; `.claude/rules/merge-gates.md` |' || true)
[ -z "$h" ] || H="${H}other text enables auto-merge (or names a merge endpoint):"$'\n'"$h"$'\n'
# shellcheck disable=SC2016  # literal command text
h=$(grep -nE 'gh[[:space:]]+(.*[[:space:]])?pr[[:space:]]+merge' "$PL" | grep -vF '`gh pr merge`' || true)
[ -z "$h" ] || H="${H}$PL names gh pr merge other than as the quoted name of what it never runs:"$'\n'"$h"$'\n'
for s in 'The agent never runs a merge or auto-merge command, for' \
         'this command never merges and never turns auto-merge on, and' \
         'once its Lesson gate passes (the gate'"'"'s "Lesson auto-merge" job, on dev-brain'"'"'s side), so' \
         'nobody types a merge command.'; do
  grep -qF -- "$s" "$PL" || H="${H}missing: $s"$'\n'
done
# shellcheck disable=SC2016  # literal command text
h=$(grep -nE -- '--admin|gh pr edit|[[:space:]]add[[:space:]]+(-A|--all|\.)([[:space:]]|$)' "$PL" || true)
[ -z "$h" ] || H="${H}$PL names --admin, gh pr edit or a whole-tree add:"$'\n'"$h"$'\n'
grep -qxF '   gh repo clone <owner>/<repo> <D> -- --depth 1 --branch staging' "$PL" || H="${H}the clone is not of staging"$'\n'
grep -qF '?ref=staging' "$PL" || H="${H}the sweep does not read staging"$'\n'
grep -qxF '   <CHECK> && git -C <D> add skills/lessons/LESSONS.md' "$PL" || H="${H}the lesson commit does not stage skills/lessons/LESSONS.md alone"$'\n'
# shellcheck disable=SC2016  # literal command text
LPR='   [ "$(git rev-parse --show-toplevel)" = "<D>" ] && python3 ${CLAUDE_PLUGIN_ROOT}/scripts/lessons_check.py manifest --verify <S>/manifest.json && <CHECK> && gh pr create --repo <owner>/<repo> --head <branch> --base staging --title "$(cat <S>/title.txt)" --body-file <S>/body.md'
# shellcheck disable=SC2016  # literal command text
DPR='   [ "$(git rev-parse --show-toplevel)" = "<D>" ] && python3 ${CLAUDE_PLUGIN_ROOT}/scripts/lessons_check.py manifest --verify <S>/manifest.json && <CHECKD> && gh pr create --repo <owner>/<repo> --head lesson-check/<source slug>-<date>-<slug> --base main --title "$(cat <S>/check-title.txt)" --body-file <S>/check-body.md'
# shellcheck disable=SC2016  # literal command text
h=$(grep -nF 'gh pr create' "$PL" | grep -vxF -- "$(grep -nxF -- "$LPR" "$PL" | cut -d: -f1):$LPR" | grep -vxF -- "$(grep -nxF -- "$DPR" "$PL" | cut -d: -f1):$DPR" | grep -vF '`gh pr create`' || true)
[ -z "$h" ] || H="${H}a gh pr create other than the lesson PR (staging) and the draft-check PR (main), exact:"$'\n'"$h"$'\n'
[ "$(grep -cxF -- "$LPR" "$PL")" = 1 ] || H="${H}the lesson PR line (base staging, manifest verified) is not there exactly once"$'\n'
[ "$(grep -cxF -- "$DPR" "$PL")" = 1 ] || H="${H}the draft PR line (base main, manifest verified) is not there exactly once"$'\n'
# Every call that commits, pushes, opens a PR or copies a draft runs manifest --verify first, on the same line.
VER='lessons_check.py manifest --verify <S>/manifest.json'
while IFS= read -r line; do
  act=""
  for a in 'git -C <D> commit ' 'git -C <D> push ' 'gh pr create ' 'cp <S>/drafts/'; do
    case $line in *"$a"*) act=$a ;; esac
  done
  [ -n "$act" ] || continue
  pre=${line%%"$act"*}
  case $pre in *"$VER"*) ;; *) H="${H}not preceded by manifest --verify: $line"$'\n' ;; esac
done < <(fenced_lines "$PL" | cut -d: -f2-)
# The publishing calls that touch the clone each prove the clone first (<CHECK> or <CHECKD>
# before the git action), the push proves the branch is the one the user saw, the draft commit
# compares the copies with the confirmed drafts and refuses any other staged path, the staged
# rows are compared with the lessons, and the final scan holds the message and title to the gate.
# shellcheck disable=SC2016  # literal command text
DCOMMIT='   python3 ${CLAUDE_PLUGIN_ROOT}/scripts/lessons_check.py manifest --verify <S>/manifest.json --same-dir <S>/drafts <D>/checks/drafts && <CHECKD> && git -C <D> add -- <confirmed draft paths> && python3 ${CLAUDE_PLUGIN_ROOT}/scripts/lessons_check.py manifest --verify <S>/manifest.json --same-dir <S>/drafts <D>/checks/drafts --staged <D> && git -C <D> commit -q -F <S>/check-commit.txt'
grep -qxF -- "$DCOMMIT" "$PL" || H="${H}the draft commit line (only the confirmed names staged, --staged checks them exactly) is not there exactly"$'\n'
h=$(grep -nE 'git -C <D> add (--[[:space:]]+)?checks/drafts/?([[:space:]]|$)' "$PL" || true)
[ -z "$h" ] || H="${H}the whole drafts directory is staged:"$'\n'"$h"$'\n'
while IFS= read -r line; do
  for a in 'git -C <D> commit ' 'git -C <D> push '; do
    case $line in *"$a"*)
      pre=${line%%"$a"*}
      case $pre in *'<CHECK> && '*|*'<CHECKD> && '*) ;; *) H="${H}no <CHECK> before: $line"$'\n' ;; esac ;;
    esac
  done
done < <(fenced_lines "$PL" | cut -d: -f2-)
# shellcheck disable=SC2016  # literal command text
grep -qF '<CHECK> && [ "$(git -C <D> branch --show-current)" = "$(cat <S>/branch.txt)" ] && [ "$(git -C <D> rev-parse HEAD)" = "<head sha>" ]' "$PL" \
  || H="${H}the push does not prove the branch is <S>/branch.txt"$'\n'
# shellcheck disable=SC2016  # literal command text
grep -qxF '   python3 ${CLAUDE_PLUGIN_ROOT}/scripts/lessons_check.py same-text --rows-dir <S>/rows --row <S>/kept/lesson-<k>.txt <S>/kept/origin-<k>.txt <S>/kept/prevents-<k>.txt <S>/rows/row-<id k>.txt' "$PL" \
  || H="${H}the staged rows' lesson, origin and preventing-rule cells are not compared with the shown files (same-text --row)"$'\n'
# shellcheck disable=SC2016  # literal command text
grep -qF -- '--file <D>/skills/lessons/LESSONS.md --expect <number of kept lessons> --write-rows <S>/rows' "$PL" \
  || H="${H}the staged rows are not read whole from the merged file (added-lines --file ... --write-rows)"$'\n'
grep -qF 'rewrite that file exactly from its step 8 template and run this call once' "$PL" \
  || H="${H}a refused body.md or commit.txt is not rewritten from the template and scanned once more"$'\n'
grep -qF 'with no attribution line or link of any kind added' "$PL" \
  || H="${H}the PR body is not held to the template (no attribution line: the scan refuses its URL)"$'\n'
# /dev-brain:save says dev-brain merges the lesson PR itself (ADR 0009), and records no hint line.
grep -qF "your one yes; dev-brain merges it there itself once its Lesson gate passes), so do not" commands/save.md \
  || H="${H}commands/save.md Step 4d does not say dev-brain merges the lesson PR itself"$'\n'
grep -qF 'the PR itself once its Lesson gate passes (the gate'"'"'s "Lesson auto-merge" job), and nobody types' commands/save.md \
  || H="${H}commands/save.md Step 11a does not say dev-brain merges the lesson PR itself"$'\n'
h=$(grep -nE 'hint line|--auto([^-[:alnum:]]|$)' commands/save.md || true)
[ -z "$h" ] || H="${H}commands/save.md still names an auto-merge hint line:"$'\n'"$h"$'\n'
grep -qF -- '--gate-row <S>/rows/* --gate-message <S>/commit.txt --gate-title <S>/title.txt' "$PL" \
  || H="${H}the final scan does not hold the rows, message and title to the gate"$'\n'
# The final scan and the manifest cover the draft PR's body too.
grep -qF '<S>/check-title.txt <S>/check-body.md --gate-row <S>/rows/*' "$PL" || H="${H}the final scan does not read <S>/check-body.md"$'\n'
grep -qF 'manifest --write <S>/manifest.json <S>/rows/* <S>/kept/*.txt <S>/commit.txt <S>/body.md <S>/branch.txt <S>/title.txt <S>/row.diff <S>/drafts/* <S>/check-commit.txt <S>/check-title.txt <S>/check-body.md' "$PL" \
  || H="${H}the manifest does not cover every file the scan read"$'\n'
# shellcheck disable=SC2016  # literal command text
grep -qF 'A non-zero `rc` stops the run before the push: print the gate' "$PL" || H="${H}a local gate refusal no longer stops the run before the push"$'\n'
# The branch is one dev-brain's auto-merge job merges: step 6 states the job's exact pattern,
# and the scan call, which writes the manifest the push needs, refuses any other name first.
LRE=$(sed -n "s/^          LESSON_RE='\(.*\)'\$/\1/p" .github/workflows/lesson-gate.yml)
if [ -z "$LRE" ]; then
  H="${H}lesson-gate.yml has no LESSON_RE line to compare with"$'\n'
else
  grep -qF -- "\`$LRE\`" "$PL" || H="${H}step 6 does not state the auto-merge job's branch pattern exactly: $LRE"$'\n'
  # shellcheck disable=SC2016  # literal command text
  grep -qF -- "   git -C <D> branch --show-current > <S>/branch.txt && grep -qxE '$LRE' <S>/branch.txt && [ \"\$(wc -c < <S>/branch.txt)\" -le 201 ] && python3 \${CLAUDE_PLUGIN_ROOT}/scripts/lessons_check.py scan " "$PL" \
    || H="${H}the scan call does not first hold <S>/branch.txt to the job's pattern and 200 characters"$'\n'
  for b in lesson/app-2026-12-09-quote-globs lesson/my-app-2-2026-12-10-pin-every-sha-and-2-more-9; do
    grep -qxE -- "$LRE" <<< "$b" || H="${H}the pattern refuses a name step 6 gives: $b"$'\n'
  done
  for b in lesson/my-app-2-2026-12-10-a--b lesson/app-2026-12-10-pin- lesson/-app-2026-12-10-x lesson/app-2026-12-10; do
    ! grep -qxE -- "$LRE" <<< "$b" || H="${H}the pattern takes a name step 6 rules out: $b"$'\n'
  done
fi
c=$(grep -nF 'git -C <D> commit -q -F <S>/commit.txt' "$PL" | head -1 | cut -d: -f1)
gt=$(grep -nF 'scripts/lesson_gate.py --repo <D> --head <head sha>' "$PL" | head -1 | cut -d: -f1)
pu=$(grep -nF -- '--same <S>/row.diff <S>/commit.diff && git -C <D> push -u origin HEAD' "$PL" | head -1 | cut -d: -f1)
pr=$(grep -nxF -- "$LPR" "$PL" | head -1 | cut -d: -f1)
{ [ -n "$c" ] && [ -n "$gt" ] && [ -n "$pu" ] && [ -n "$pr" ] && [ "$c" -lt "$gt" ] && [ "$gt" -lt "$pu" ] && [ "$pu" -lt "$pr" ]; } \
  || H="${H}the order is not commit, local gate, push (after the diff check), PR (lines ${c:-?}, ${gt:-?}, ${pu:-?}, ${pr:-?})"$'\n'
report "$H" "promote-lesson: staging target, manifest before every publishing call, local gate before the push, no merge or auto-merge by the agent and no merge line for the user (dev-brain merges)" "promote-lesson: the lesson PR flow"

echo "SUMMARY $(basename "$0") pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
