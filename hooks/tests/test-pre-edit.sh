#!/usr/bin/env bash
# Self-tests for hooks/on-pre-edit.sh against the fixture guard.conf, then
# against edited and missing configurations.
# shellcheck disable=SC2016,SC1091  # check expressions are eval'd later; the lib is sourced by path
. "$(dirname "$0")/lib.sh"

R=$(mkrepo)
mkdir -p "$R/frontend/app/lib" "$R/frontend/app/prisma" "$R/backend/apps/python-api/app/models" "$R/.github/workflows"
W=$(mkworktree "$R")
mkdir -p "$W/frontend/app/lib"

echo "## locked core files, with or without an autoloop scope"
expect_edit deny  "Edit lib/auth.ts"            Edit  "$R/frontend/app/lib/auth.ts"
expect_edit deny  "Edit lib/auth.config.ts"     Edit  "$R/frontend/app/lib/auth.config.ts"
expect_edit deny  "Write middleware.ts"         Write "$R/frontend/app/middleware.ts"
expect_edit deny  "Edit prisma/schema.prisma"   Edit  "$R/frontend/app/prisma/schema.prisma"
expect_edit deny  "Write app/models/user.py"    Write "$R/backend/apps/python-api/app/models/user.py"
expect_edit deny  "Edit locked file in a worktree" Edit "$W/frontend/app/lib/auth.ts"
expect_edit allow "Edit a non-locked file"      Edit  "$R/frontend/app/lib/other.ts"
expect_edit allow "Edit app/models/ README elsewhere" Edit "$R/docs/app/models/notes.md"
approve "$R"
expect_edit allow "Edit lib/auth.ts WITH approval" Edit "$R/frontend/app/lib/auth.ts"
expect_edit allow "Write models/user.py WITH approval" Write "$R/backend/apps/python-api/app/models/user.py"
rm -f "$R/.claude/.approval-story-99-1"
echo frontend > "$R/.claude/.autoloop-scope"
expect_edit deny  "locked file under frontend scope" Edit "$R/frontend/app/middleware.ts"
expect_edit deny  "scope rule still works (backend file, frontend scope)" Edit "$R/backend/apps/python-api/app/main.py"
expect_edit allow "scope rule still allows frontend" Edit "$R/frontend/app/lib/other.ts"
expect_edit allow "scope: .claude/ is always editable" Edit "$R/.claude/notes.md"
expect_edit allow "scope: plan_sync/ is always editable (GUARD_SCOPE_ALWAYS_ERE)" Edit "$R/plan_sync/x.md"
echo nosuch > "$R/.claude/.autoloop-scope"
expect_edit deny  "scope naming no configured component fails closed" Edit "$R/frontend/app/lib/other.ts"
rm -f "$R/.claude/.autoloop-scope"

echo "## path normalisation, case, symlinks, the guards themselves"
expect_edit deny  "double slash and /./"                Edit  "$R/frontend/app//lib/./auth.ts"
expect_edit deny  "dot-dot segment"                     Edit  "$R/frontend/app/x/../lib/auth.ts"
expect_edit deny  "different case"                      Edit  "$R/Frontend/App/lib/Auth.ts"
ln -s "$R/frontend/app/lib" "$R/linkdir"
expect_edit deny  "symlinked parent directory"          Edit  "$R/linkdir/auth.ts"
expect_edit deny  "Edit .claude/guard.conf"             Edit  "$R/.claude/guard.conf"
expect_edit deny  "Write .claude/settings.json"         Write "$R/.claude/settings.json"
expect_edit deny  "Edit a plugin hook"                  Edit  "$HOOKS/on-pre-bash.sh" a b "$R"
expect_edit deny  "Write the plugin's guard lib"        Write "$HOOKS/lib/guard.sh" "" x "$R"
expect_edit deny  "Edit the plugin's wait-green.sh"     Edit  "$WAIT_GREEN" a b "$R"
expect_edit deny  "Edit the plugin's hooks.json"        Edit  "$PLUGIN/hooks/hooks.json" a b "$R"
expect_edit deny  "Edit a plugin file from a worktree session" Edit "$HOOKS/on-stop.sh" a b "$W"
approve "$R"
expect_edit allow "Edit .claude/guard.conf WITH approval" Edit "$R/.claude/guard.conf"
expect_edit allow "Edit a plugin hook WITH approval (approval in the session's checkout)" Edit "$HOOKS/on-pre-bash.sh" a b "$R"
rm -f "$R/.claude/.approval-story-99-1"
expect_edit deny  "a worktree session: the main checkout's approval for ANOTHER story does not count" Edit "$HOOKS/on-stop.sh" a b "$W"
touch "$R/.claude/.approval-story-99-2"   # the worktree's branch is story-99-2; its approval lives in the main checkout
expect_edit allow "Edit a plugin file from a worktree WITH the main checkout's approval for its story" Edit "$HOOKS/on-stop.sh" a b "$W"
rm -f "$R/.claude/.approval-story-99-2"

echo "## GUARD_EXTRA_APPROVAL_PATHS_ERE (IELTS bug-646): deploy-time test files"
mkdir -p "$R/frontend/app/tests/e2e" "$R/frontend/app/tests/e2e-old"
expect_edit deny  "Edit tests/e2e/bypass.ts"            Edit  "$R/frontend/app/tests/e2e/bypass.ts"
expect_edit deny  "Write playwright.config.mjs"         Write "$R/frontend/app/playwright.config.mjs"
expect_edit allow "Edit a lookalike tests/e2e-old file" Edit  "$R/frontend/app/tests/e2e-old/x.ts"
expect_edit allow "Edit playwright.config.ts.bak"       Edit  "$R/frontend/app/playwright.config.ts.bak"
approve "$R"
expect_edit allow "Edit tests/e2e/bypass.ts WITH approval" Edit "$R/frontend/app/tests/e2e/bypass.ts"
rm -f "$R/.claude/.approval-story-99-1"

echo "## GUARD_APPROVAL_DIRS: every file under a protected directory, whatever its name (IELTS #1990 review)"
expect_edit deny  "Edit tests/e2e/my file.ts (a space)"       Edit  "$R/frontend/app/tests/e2e/my file.ts"
expect_edit deny  "Write tests/e2e/it's.spec.ts (a quote)"    Write "$R/frontend/app/tests/e2e/it's.spec.ts"
expect_edit deny  "Edit tests/e2e/sub dir/a.ts (a spaced subdirectory)" Edit "$R/frontend/app/tests/e2e/sub dir/a.ts"
expect_edit deny  "Edit tests/e2e/a\"b.ts (a double quote)"   Edit  "$R/frontend/app/tests/e2e/a\"b.ts"
run_hook on-pre-edit.sh "$(jq -cn --arg p "$R/frontend/app/tests/e2e/my nb.ipynb" --arg d "$R" '{tool_name:"NotebookEdit",tool_input:{notebook_path:$p,new_source:"x"},cwd:$d}')" "$R"
_check deny "NotebookEdit tests/e2e/my nb.ipynb (notebook_path)"
expect_edit allow "Edit the lookalike sibling tests/e2e-old/a.ts" Edit "$R/frontend/app/tests/e2e-old/a.ts"
expect_edit allow "Edit a spaced file elsewhere"              Edit  "$R/frontend/app/lib/my file.ts"
approve "$R"
expect_edit allow "Edit tests/e2e/my file.ts WITH approval"   Edit  "$R/frontend/app/tests/e2e/my file.ts"
rm -f "$R/.claude/.approval-story-99-1"

echo "## a v0.1.3 guard.conf (hand-written directory EREs, no GUARD_APPROVAL_DIRS) keeps working"
O=$(mkrepo)
conf_del "$O" GUARD_APPROVAL_DIRS; conf_del "$O" GUARD_APPROVAL_DIR_ROOTS
conf_set "$O" GUARD_LOCKED_BASENAMES_ERE 'middleware\.ts|auth(\.config)?\.ts|schema\.prisma|models/[A-Za-z0-9_]+\.py|playwright\.config\.[cm]?[jt]s|tests/e2e(/[^[:space:]]*)?([^[:alnum:]_.-]|$)'
conf_set "$O" GUARD_EXTRA_APPROVAL_PATHS_ERE "frontend/app/tests/e2e(/[^[:space:]']*)?([^[:alnum:]_.-]|$)|frontend/app/playwright\.config\.[cm]?[jt]s|\.claude/scripts(/[^[:space:]']*)?([^[:alnum:]_.-]|$)|\.github/workflows(/[^[:space:]']*)?([^[:alnum:]_.-]|$)|\.github/scripts(/[^[:space:]']*)?([^[:alnum:]_.-]|$)"
mkdir -p "$O/frontend/app/tests/e2e" "$O/frontend/app/tests/e2e-old" "$O/.github/workflows-old"
expect_edit deny  "v0.1.3 conf: Edit tests/e2e/bypass.ts"     Edit  "$O/frontend/app/tests/e2e/bypass.ts"
expect_edit deny  "v0.1.3 conf: Edit tests/e2e/my file.ts"    Edit  "$O/frontend/app/tests/e2e/my file.ts"
expect_edit deny  "v0.1.3 conf: Write tests/e2e/it's.spec.ts" Write "$O/frontend/app/tests/e2e/it's.spec.ts"
expect_edit deny  "v0.1.3 conf: Edit .github/workflows/a b.yml" Edit "$O/.github/workflows/a b.yml"
expect_edit deny  "v0.1.3 conf: Edit .github/workflows/ci.yml" Edit "$O/.github/workflows/ci.yml"
expect_edit deny  "v0.1.3 conf: Write playwright.config.ts"   Write "$O/frontend/app/playwright.config.ts"
expect_edit allow "v0.1.3 conf: Edit tests/e2e-old/a b.ts"    Edit  "$O/frontend/app/tests/e2e-old/a b.ts"
expect_edit allow "v0.1.3 conf: Edit .github/workflows-old/x.yml" Edit "$O/.github/workflows-old/x.yml"

echo "## markers are never agent-writable (approval does not unlock them)"
approve "$R"
expect_edit deny  "Write .claude/.approval-*"   Write "$R/.claude/.approval-story-99-2"
expect_edit deny  "Edit .claude/.approval-*"    Edit  "$R/.claude/.approval-story-99-1"
expect_edit deny  "Write .claude/.green-*"      Write "$R/.claude/.green-42"
expect_edit deny  "Edit .claude/.green-*"       Edit  "$R/.claude/.green-42"
rm -f "$R/.claude/.approval-story-99-1"

echo "## coverage floors may rise, never fall"
printf '[tool.coverage.report]\nfail_under = 70\n' > "$R/pyproject.toml"
expect_edit deny  "Edit fail_under 70 -> 50"    Edit  "$R/pyproject.toml" "fail_under = 70" "fail_under = 50"
expect_edit deny  "Edit removes fail_under"     Edit  "$R/pyproject.toml" "fail_under = 70" ""
expect_edit allow "Edit fail_under 70 -> 80"    Edit  "$R/pyproject.toml" "fail_under = 70" "fail_under = 80"
expect_edit deny  "Write pyproject with a lower floor" Write "$R/pyproject.toml" "" "$(printf '[tool.coverage.report]\nfail_under = 60\n')"
expect_edit allow "Write pyproject, floor kept" Write "$R/pyproject.toml" "" "$(printf '[tool.coverage.report]\nfail_under = 70\nshow_missing = true\n')"
expect_edit deny  "vitest thresholds lines 50 -> 40" Edit "$R/frontend/app/vitest.config.ts" "thresholds: { lines: 50, branches: 50 }" "thresholds: { lines: 40, branches: 50 }"
expect_edit deny  "workflow --cov-fail-under 70 -> 60" Edit "$R/.github/workflows/backend-ci.yml" "pytest --cov-fail-under=70" "pytest --cov-fail-under=60"
expect_edit allow "unrelated pyproject edit"    Edit  "$R/pyproject.toml" "name = \"a\"" "name = \"b\""
approve "$R"
expect_edit allow "Edit fail_under 70 -> 50 WITH approval" Edit "$R/pyproject.toml" "fail_under = 70" "fail_under = 50"
rm -f "$R/.claude/.approval-story-99-1"

echo "## the floor is judged on the whole file, not only the edit fragments"
printf '[tool.coverage.report]\nfail_under = 70\n' > "$R/pyproject.toml"
expect_edit deny  "Edit of the number alone (70 -> 10)"        Edit "$R/pyproject.toml" "70" "10"
expect_edit deny  "Edit of '= 70' alone (-> '= 10')"           Edit "$R/pyproject.toml" "= 70" "= 10"
expect_edit allow "Edit of the number alone, raising (70 -> 80)" Edit "$R/pyproject.toml" "70" "80"
J=$(jq -cn --arg p "$R/pyproject.toml" --arg d "$R" '{tool_name:"Edit",tool_input:{file_path:$p,old_string:"7",new_string:"1",replace_all:true},cwd:$d}')
run_hook on-pre-edit.sh "$J" "$R"; _check deny "Edit replace_all of a digit (70 -> 10)"
J=$(jq -cn --arg p "$R/pyproject.toml" --arg d "$R" '{tool_name:"MultiEdit",tool_input:{file_path:$p,edits:[{old_string:"[tool",new_string:"[tool"},{old_string:"70",new_string:"20"}]},cwd:$d}')
run_hook on-pre-edit.sh "$J" "$R"; _check deny "MultiEdit, second edit changes the number alone"
printf 'export default { test: { coverage: { thresholds: { lines: 50 } } } }\n' > "$R/vitest.config.ts"
expect_edit deny  "vitest lines threshold, number alone (50 -> 5)" Edit "$R/vitest.config.ts" "50" "5"
mkdir -p "$R/.github/workflows"
printf 'a: pytest --cov-fail-under=80\nb: pytest --cov-fail-under=70\n' > "$R/.github/workflows/two.yml"
expect_edit deny  "the second of two floors, number alone (=70 -> =10)" Edit "$R/.github/workflows/two.yml" "=70" "=10"
expect_edit allow "raising the second of two floors (=70 -> =75)"   Edit "$R/.github/workflows/two.yml" "=70" "=75"
printf 'name: ci\non: push\n' > "$R/.github/workflows/plain.yml"
J=$(jq -cn --arg p "$R/.github/workflows/plain.yml" --arg d "$R" '{tool_name:"Edit",tool_input:{file_path:$p,old_string:"push",new_string:"pull_request"},cwd:$d}')
GUARD_NO_JQ=1 run_hook on-pre-edit.sh "$J" "$R"; _check allow "without jq, a workflow with no floor is still editable"
J=$(jq -cn --arg p "$R/.github/workflows/two.yml" --arg d "$R" '{tool_name:"Edit",tool_input:{file_path:$p,old_string:"a:",new_string:"x:"},cwd:$d}')
GUARD_NO_JQ=1 run_hook on-pre-edit.sh "$J" "$R"; _check deny "without jq, a file with a floor fails closed"

echo "## approval files expire after GUARD_APPROVAL_TTL_HOURS (default 24)"
ts_ago() { local e=$(( $(date +%s) - $1 )); date -r "$e" +%Y%m%d%H%M 2>/dev/null || date -d "@$e" +%Y%m%d%H%M; }
APPROVAL_FILE="$R/.claude/.approval-story-99-1"
approve "$R"
expect_edit allow "TTL fresh approval allows a locked edit"        Edit "$R/frontend/app/lib/auth.ts"
touch -t "$(ts_ago 90000)" "$APPROVAL_FILE"
expect_edit deny  "TTL 25-hour-old approval denies"               Edit "$R/frontend/app/lib/auth.ts"
printf '%s' "$ERR" | grep -q 'expired'; _record "TTL deny says the approval expired" $? "hint"
touch -t "$(ts_ago -7200)" "$APPROVAL_FILE"
expect_edit deny  "TTL approval dated 2 hours in the future denies" Edit "$R/frontend/app/lib/auth.ts"
touch -t "$(ts_ago 7200)" "$APPROVAL_FILE"
GUARD_APPROVAL_TTL_HOURS=1 expect_edit deny "TTL honours the GUARD_APPROVAL_TTL_HOURS environment (2 h old, TTL 1 h)" Edit "$R/frontend/app/lib/auth.ts"
conf_set "$R" GUARD_APPROVAL_TTL_HOURS 1
expect_edit deny  "TTL honours GUARD_APPROVAL_TTL_HOURS=1 in guard.conf (2 h old)" Edit "$R/frontend/app/lib/auth.ts"
conf_set "$R" GUARD_APPROVAL_TTL_HOURS 24
expect_edit allow "TTL back to 24 h: the 2 h old approval counts"  Edit "$R/frontend/app/lib/auth.ts"
rm -f "$APPROVAL_FILE"

echo "## fail closed on bad input; MultiEdit and NotebookEdit routed here"
run_hook on-pre-edit.sh 'not json {' "$R"; _check deny "unparseable stdin fails closed"
GUARD_NO_JQ=1 run_hook on-pre-edit.sh 'not json {' "$R"; _check deny "unparseable stdin fails closed (jq disabled)"
J=$(jq -cn --arg p "$R/frontend/app/lib/auth.ts" --arg d "$R" '{tool_name:"MultiEdit",tool_input:{file_path:$p,edits:[{old_string:"a",new_string:"b"}]},cwd:$d}')
run_hook on-pre-edit.sh "$J" "$R"; _check deny "MultiEdit on a locked file (file_path)"
J=$(jq -cn --arg p "$HOOKS/x.ipynb" --arg d "$R" '{tool_name:"NotebookEdit",tool_input:{notebook_path:$p,new_source:"x"},cwd:$d}')
run_hook on-pre-edit.sh "$J" "$R"; _check deny "NotebookEdit under the plugin root (notebook_path)"
GUARD_NO_JQ=1 run_hook on-pre-edit.sh "$J" "$R"; _check deny "NotebookEdit under the plugin root (notebook_path, jq disabled)"
J=$(jq -cn --arg p "$R/docs/n.ipynb" --arg d "$R" '{tool_name:"NotebookEdit",tool_input:{notebook_path:$p,new_source:"x"},cwd:$d}')
run_hook on-pre-edit.sh "$J" "$R"; _check allow "NotebookEdit on a plain notebook"
me_json() { jq -cn --arg p "$1" --argjson e "$2" --arg d "$R" '{tool_name:"MultiEdit",tool_input:{file_path:$p,edits:$e},cwd:$d}'; }
J=$(me_json "$R/pyproject.toml" '[{"old_string":"x","new_string":"y"},{"old_string":"fail_under = 80","new_string":"fail_under = 10"}]')
GUARD_NO_JQ='' run_hook on-pre-edit.sh "$J" "$R"; _check deny "MultiEdit lowering fail_under 80 -> 10 in its second edit"
J=$(me_json "$R/pyproject.toml" '[{"old_string":"fail_under = 80","new_string":"fail_under = 80"},{"old_string":"fail_under = 80","new_string":"fail_under = 10"}]')
GUARD_NO_JQ='' run_hook on-pre-edit.sh "$J" "$R"; _check deny "MultiEdit: each edit is judged on its own (80 -> 80, then 80 -> 10)"
J=$(me_json "$R/pyproject.toml" '[{"old_string":"fail_under = 80","new_string":"fail_under = 90"}]')
GUARD_NO_JQ='' run_hook on-pre-edit.sh "$J" "$R"; _check allow "MultiEdit raising fail_under"
J=$(me_json "$R/pyproject.toml" '[{"old_string":"name = \"a\"","new_string":"name = \"b\""}]')
GUARD_NO_JQ=1 run_hook on-pre-edit.sh "$J" "$R"; _check deny "MultiEdit on a coverage config without jq fails closed"
J=$(me_json "$R/README.md" '[{"old_string":"a","new_string":"b"}]')
GUARD_NO_JQ=1 run_hook on-pre-edit.sh "$J" "$R"; _check allow "MultiEdit on a plain file without jq"
grep -q '"matcher": "Edit|Write|MultiEdit|NotebookEdit"' "$PLUGIN/hooks/hooks.json"; _record "hooks.json routes MultiEdit and NotebookEdit through on-pre-edit.sh" $? "matcher"

echo "## the configuration drives the rules: edited and missing guard.conf"
C=$(mkrepo); mkdir -p "$C/src/core" "$C/frontend/app/lib"
conf_set "$C" GUARD_LOCKED_PATHS_ERE 'src/core/secrets\.py'
expect_edit deny  "custom locked path: Edit src/core/secrets.py"   Edit "$C/src/core/secrets.py"
expect_edit allow "custom locked list: auth.ts is now ordinary"    Edit "$C/frontend/app/lib/auth.ts"
conf_set "$C" GUARD_EXTRA_APPROVAL_PATHS_ERE 'scripts/release/[A-Za-z_]+\.py'
mkdir -p "$C/scripts/release"
expect_edit deny  "GUARD_EXTRA_APPROVAL_PATHS_ERE: Edit scripts/release/tag.py" Edit "$C/scripts/release/tag.py"
conf_set "$C" GUARD_APPROVAL_DIRS './.claude/scripts/ ops/deploy+keys'
mkdir -p "$C/.claude/scripts-old" "$C/ops"
expect_edit deny  "GUARD_APPROVAL_DIRS: Edit .claude/scripts/my tool.sh" Edit "$C/.claude/scripts/my tool.sh"
expect_edit deny  "GUARD_APPROVAL_DIRS: a dir name with ERE characters is literal" Edit "$C/ops/deploy+keys/a.sh"
expect_edit allow "GUARD_APPROVAL_DIRS: ops/deployykeys is not ops/deploy+keys" Edit "$C/ops/deployykeys/a.sh"
expect_edit allow "GUARD_APPROVAL_DIRS: the sibling .claude/scripts-old"  Edit "$C/.claude/scripts-old/x.sh"
conf_set "$C" GUARD_STOP_COMPONENT api
conf_set "$C" GUARD_STOP_api_DIR services/api
conf_set "$C" GUARD_STOP_api_SCOPE_ERE '(^|/)services/api/'
echo api > "$C/.claude/.autoloop-scope"
mkdir -p "$C/services/api" "$C/services/web"
expect_edit allow "custom scope: a file in services/api"           Edit "$C/services/api/main.py"
expect_edit deny  "custom scope: a file in services/web"           Edit "$C/services/web/page.tsx"
rm -f "$C/.claude/.autoloop-scope"
N=$(mkrepo feat/root/story-99-1-noconf none); mkdir -p "$N/frontend/app/lib"
expect_edit allow "no guard.conf: no locked core files"            Edit "$N/frontend/app/lib/auth.ts"
expect_edit deny  "no guard.conf: guard.conf itself is still a guard" Write "$N/.claude/guard.conf"
expect_edit deny  "no guard.conf: settings.json is still a guard"  Edit "$N/.claude/settings.json"
expect_edit deny  "no guard.conf: the plugin files are still guards" Edit "$HOOKS/on-stop.sh" a b "$N"
expect_edit deny  "no guard.conf: markers still denied"            Write "$N/.claude/.green-1"
printf '[tool.coverage.report]\nfail_under = 70\n' > "$N/pyproject.toml"
expect_edit deny  "no guard.conf: coverage floors still guarded"   Edit "$N/pyproject.toml" "fail_under = 70" "fail_under = 50"

summary
