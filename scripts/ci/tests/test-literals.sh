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
LG_SHA256=eb2da517ddd42a3091d1b1025318059603617fd5ccb35e96842c0cb9fe9aa193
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
  H=""
  grep -qxF 'permissions: {}' "$LG" || H="${H}workflow-level permissions is not {}"$'\n'
  PERMS=$(awk '/^    permissions:$/ { p = 1; next } p && /^      [a-z-]+: / { print; next } p { p = 0 }' "$LG")
  [ "$PERMS" = "$(printf '      contents: read\n      pull-requests: read')" ] || H="${H}job permissions are not exactly contents: read, pull-requests: read: $PERMS"$'\n'
  h=$(grep -nE '(:[[:space:]]*write|write-all|read-all)([[:space:]]|$)' "$LG" || true); [ -z "$h" ] || H="$H$h"$'\n'
  h=$(grep -nE 'secrets\.' "$LG" || true); [ -z "$h" ] || H="${H}a secret is used: $h"$'\n'
  h=$(grep -nE '\$\{?GITHUB_(ENV|PATH)\b' "$LG" || true); [ -z "$h" ] || H="${H}an environment-file write (GITHUB_ENV/GITHUB_PATH): $h"$'\n'
  report "$H" "lesson-gate.yml: permissions {} at the top, the job reads contents and pull requests only, no secret, no GITHUB_ENV/GITHUB_PATH write" "lesson-gate.yml: permissions, secrets or an environment-file write"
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
  [ "$(grep -cE '^    name: ' "$LG")" -eq 1 ] && grep -qxF '    name: Lesson gate' "$LG" || H="the one job is not named exactly 'Lesson gate': $(grep -nE '^    name: ' "$LG")"
  grep -qE '^    timeout-minutes: 5$' "$LG" || H="${H} no timeout-minutes: 5"
  report "$H" "lesson-gate.yml: one job, named exactly 'Lesson gate' (the required check), timeout 5 minutes" "lesson-gate.yml: job name or timeout"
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
  # No concurrency group: a PR's own workflow (pull_request runs the PR's files) could
  # name the same group and cancel the gate's run (seen in the live experiment).
  H=$(grep -nE '^[[:space:]]*concurrency[[:space:]]*:' "$LG" || true)
  report "$H" "lesson-gate.yml: no concurrency key (a PR's own workflow could join the group and cancel the gate)" "lesson-gate.yml: a concurrency key"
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
# to dev-brain). The only auto-merge text is one line printed for the USER to type, outside every
# fenced block, beside the sentence that the agent never runs it. Each publishing call verifies the
# manifest of what the user confirmed first. Exemptions match whole lines, never substrings.
PL=commands/promote-lesson.md
H=""
# shellcheck disable=SC2016  # literal command text
HINT='    ! gh pr merge <pr> --repo <owner>/<repo> --auto --merge --match-head-commit <head sha>'
# fenced_lines <file>: "file:text" for every line inside a fenced code block (any info string).
fenced_lines() { awk -v f="$1" '/^[[:space:]]*```/ { fence = !fence; next } fence { print f ":" $0 }' "$1"; }
h=""
for f in commands/*.md agents/*.md skills/*/*.md; do
  h="$h$(fenced_lines "$f" | grep -E 'gh[[:space:]]+(.*[[:space:]])?pr[[:space:]]+merge.*--auto|--auto.*gh[[:space:]]+pr[[:space:]]+merge|enablePullRequestAutoMerge' || true)"
done
[ -z "$h" ] || H="${H}a fenced block enables auto-merge:"$'\n'"$h"$'\n'
n=$(grep -cxF -- "$HINT" "$PL")
[ "$n" = 1 ] || H="${H}$PL holds the user's auto-merge hint line $n times (want exactly 1)"$'\n'
fenced_lines "$PL" | grep -qF -- 'gh pr merge <pr>' && H="${H}the user's hint line sits inside a fenced block"$'\n'
# shellcheck disable=SC2016  # literal command text
h=$(grep -HE -- '--auto([^-[:alnum:]]|$)|enablePullRequestAutoMerge|auto_merge|automerge|pulls/[^[:space:]/]+/merge([^a-z-]|$)' commands/*.md agents/*.md skills/*/*.md \
  | grep -vxF -- "$PL:$HINT" \
  | grep -vxF -- 'skills/lessons/LESSONS.md:| C1 | Without protected branches GitHub never blocks a merge, so the merge guard reads every check row itself: classify `fail` and `cancel` as RED, never `gh pr merge --auto`. Protected branches with required checks are the boundary once they are on; the guard stays in front of them. | IELTS bug-535 (PR #1624 merged with a failed Quality Gate), memory project_ci_gates_nonblocking | `wait-green.sh`; `/dev-brain:save` Step 8b/9; `.claude/rules/merge-gates.md` |' || true)
[ -z "$h" ] || H="${H}other text enables auto-merge (or names a merge endpoint):"$'\n'"$h"$'\n'
# shellcheck disable=SC2016  # literal command text
h=$(grep -nE 'gh pr merge' "$PL" | grep -vE '^[0-9]+:'"$(printf '%s' "$HINT" | sed 's/[][\.*^$+?(){}|/]/\\&/g')"'$|`gh pr merge`' || true)
[ -z "$h" ] || H="${H}$PL names gh pr merge outside the hint line:"$'\n'"$h"$'\n'
for s in 'The agent never runs a merge or auto-merge command, for' \
         'the user to type at the prompt themselves (the agent never runs it, never puts it in a Bash'; do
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
# /dev-brain:save Step 11a says the lesson PR merges only if auto-merge is on (batch review v0.1.10, F).
grep -qF "it merges there once dev-brain's checks pass if auto-merge is on for it)" commands/save.md \
  || H="${H}commands/save.md Step 11a does not say the lesson PR merges only if auto-merge is on"$'\n'
grep -qF -- '--gate-row <S>/rows/* --gate-message <S>/commit.txt --gate-title <S>/title.txt' "$PL" \
  || H="${H}the final scan does not hold the rows, message and title to the gate"$'\n'
# The final scan and the manifest cover the draft PR's body too.
grep -qF '<S>/check-title.txt <S>/check-body.md --gate-row <S>/rows/*' "$PL" || H="${H}the final scan does not read <S>/check-body.md"$'\n'
grep -qF 'manifest --write <S>/manifest.json <S>/rows/* <S>/kept/*.txt <S>/commit.txt <S>/body.md <S>/branch.txt <S>/title.txt <S>/row.diff <S>/drafts/* <S>/check-commit.txt <S>/check-title.txt <S>/check-body.md' "$PL" \
  || H="${H}the manifest does not cover every file the scan read"$'\n'
# shellcheck disable=SC2016  # literal command text
grep -qF 'A non-zero `rc` stops the run before the push: print the gate' "$PL" || H="${H}a local gate refusal no longer stops the run before the push"$'\n'
c=$(grep -nF 'git -C <D> commit -q -F <S>/commit.txt' "$PL" | head -1 | cut -d: -f1)
gt=$(grep -nF 'scripts/lesson_gate.py --repo <D> --head <head sha>' "$PL" | head -1 | cut -d: -f1)
pu=$(grep -nF -- '--same <S>/row.diff <S>/commit.diff && git -C <D> push -u origin HEAD' "$PL" | head -1 | cut -d: -f1)
pr=$(grep -nxF -- "$LPR" "$PL" | head -1 | cut -d: -f1)
hi=$(grep -nxF -- "$HINT" "$PL" | head -1 | cut -d: -f1)
{ [ -n "$c" ] && [ -n "$gt" ] && [ -n "$pu" ] && [ -n "$pr" ] && [ -n "$hi" ] && [ "$c" -lt "$gt" ] && [ "$gt" -lt "$pu" ] && [ "$pu" -lt "$pr" ] && [ "$pr" -lt "$hi" ]; } \
  || H="${H}the order is not commit, local gate, push (after the diff check), PR, the user's hint (lines ${c:-?}, ${gt:-?}, ${pu:-?}, ${pr:-?}, ${hi:-?})"$'\n'
report "$H" "promote-lesson: staging target, manifest before every publishing call, local gate before the push, no agent auto-merge (one user-typed hint)" "promote-lesson: the lesson PR flow"

echo "SUMMARY $(basename "$0") pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
