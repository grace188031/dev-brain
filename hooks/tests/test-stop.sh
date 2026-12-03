#!/usr/bin/env bash
# Self-tests for hooks/on-stop.sh: the touched component's lint and gates run
# at turn end and block the stop on failure. The components come from the
# fixture guard.conf (frontend: pnpm; backend: uv), then from an edited one.
# pnpm, uv and ruff are stubs that log their calls; no real suite runs.
# shellcheck disable=SC2016,SC1091  # check expressions are eval'd later; the lib is sourced by path
. "$(dirname "$0")/lib.sh"

mkdir -p "$TMPROOT/stopbin"
for tool in pnpm uv ruff cargo; do
  cat > "$TMPROOT/stopbin/$tool" <<EOS
#!/usr/bin/env bash
echo "$tool \$*\${UV_PROJECT_ENVIRONMENT:+ [venv=\$UV_PROJECT_ENVIRONMENT]}\${PYTHONPATH:+ [pp=\$PYTHONPATH]}\$([ -e node_modules ] && echo ' [nm]')" >> "\$STUB_CALLS"
case "$tool \$*" in *\${STUB_CHILD:-no-such-command}*) sleep 30 & echo \$! > "\$STUB_CHILD_PID"; wait ;; esac
case "$tool \$*" in *\${STUB_SLEEP:-no-such-command}*) sleep 5 ;; esac
case "$tool \$*" in
  *\${STUB_FAIL:-no-such-command}*) for i in \$(seq 1 30); do echo "failure line \$i"; done; exit 1 ;;
esac
exit 0
EOS
  chmod +x "$TMPROOT/stopbin/$tool"
done
export PATH="$TMPROOT/stopbin:$PATH" STUB_CALLS="$TMPROOT/calls"
# mkeslint <node_modules>: an installed node_modules with the linter's binary
# (.bin/eslint, a stub that is never run: pnpm is the stub that logs).
mkeslint() { mkdir -p "$1/.bin"; printf '#!/usr/bin/env bash\nexit 0\n' > "$1/.bin/eslint"; chmod +x "$1/.bin/eslint"; }

R=$(mkrepo)
mkdir -p "$R/frontend/app" "$R/backend/apps/python-api/app"
echo '{}' > "$R/frontend/app/package.json"
echo '[project]' > "$R/backend/apps/python-api/pyproject.toml"
# Installed environments: an empty directory holds no installation.
mkeslint "$R/frontend/app/node_modules"; mkdir -p "$R/backend/apps/python-api/.venv/bin"
printf 'node_modules\n.venv\n' > "$R/.gitignore"
g -C "$R" add -A && g -C "$R" commit -q -m scaffold
g -C "$R" update-ref refs/remotes/origin/staging HEAD   # scaffold counts as merged

# run_stop <json> <dir>: RC, ERR (stderr) and OUT (stdout, the Stop-hook JSON).
run_stop() { OUT=$(cd "$2" && printf '%s' "$1" | bash "$HOOKS/on-stop.sh" 2>"$TMPROOT/stop.err"); RC=$?; ERR=$(cat "$TMPROOT/stop.err"); }
stop() { : > "$STUB_CALLS"; run_stop "{\"stop_hook_active\": ${1:-false}}" "$R"; }
sysmsg() { printf '%s' "$OUT" | jq -e --arg s "$1" '.systemMessage | contains($s)' >/dev/null 2>&1; }
called() { grep -q -- "$1" "$STUB_CALLS"; }
check() { # <name> <ok-expression>
  if eval "$2"; then _record "$1" 0 ""; else _record "$1" 1 "rc=$RC calls=$(tr '\n' ';' < "$STUB_CALLS") err=$(printf '%s' "$ERR" | tail -1)"; fi
}

stop
check "nothing touched: no suite runs"           '[ "$RC" -eq 0 ] && ! called "pnpm test" && ! called "uv run"'

echo 'export const a = 1' > "$R/frontend/app/a.ts"
STUB_FAIL="pnpm test" stop
check "frontend touched, test fails: stop blocked" '[ "$RC" -eq 2 ]'
check "block reason ends with the last 20 lines" 'printf "%s" "$ERR" | grep -q "failure line 30" && ! printf "%s" "$ERR" | grep -q "failure line 10$"'
check "untouched backend skipped"                '! called "uv run"'
check "cache lives under the git dir, not in the worktree" '[ "$(ls -A "$R/.claude")" = guard.conf ] && [ -d "$(git -C "$R" rev-parse --path-format=absolute --git-dir)/claude-stop" ]'
STUB_FAIL="pnpm test" stop true
check "stop_hook_active, still red: blocks again (1)" '[ "$RC" -eq 2 ] && ! called "pnpm test"'
STUB_FAIL="pnpm test" stop true
check "stop_hook_active, still red: blocks again (2)" '[ "$RC" -eq 2 ]'
STUB_FAIL="pnpm test" stop true
check "after 3 blocks the STILL RED give-up blocks once so the model reads it" '[ "$RC" -eq 2 ] && printf "%s" "$ERR" | grep -q "STILL RED"'
STUB_FAIL="pnpm test" stop true
check "then allowed, with the give-up in the Stop-hook systemMessage" '[ "$RC" -eq 0 ] && sysmsg "STILL RED"'
echo 'export const a = 2' > "$R/frontend/app/a.ts"
STUB_FAIL="pnpm typecheck" stop
check "tree changed, typecheck fails: blocked, test not run" '[ "$RC" -eq 2 ] && ! called "pnpm test"'
stop
check "unchanged red tree, stop_hook_active false: replayed, not rerun" '[ "$RC" -eq 2 ] && ! called "pnpm typecheck"'
echo 'export const a = 3' > "$R/frontend/app/a.ts"   # the fix
stop
check "frontend green: stop allowed"             '[ "$RC" -eq 0 ] && called "pnpm typecheck" && called "pnpm test"'
check "the frontend lint ran on the changed file (DIR-relative)" 'called "pnpm exec eslint --quiet --no-warn-ignored a.ts"'
stop
check "same tree again: cached, no rerun"        '[ "$RC" -eq 0 ] && ! called "pnpm test"'

g -C "$R" add -A && g -C "$R" commit -q -m fe
STUB_FAIL="pnpm test" stop
check "committed but unmerged frontend change still counts" '[ "$RC" -eq 2 ] && called "pnpm test"'
echo 'export const b = 1' > "$R/frontend/app/b.ts"
GUARD_STOP_CMD_TIMEOUT=1 STUB_SLEEP="pnpm typecheck" stop
check "a command over the timeout is red"        '[ "$RC" -eq 2 ] && printf "%s" "$ERR" | grep -q "timed out"'
g -C "$R" add -A && g -C "$R" commit -q -m fe2
g -C "$R" update-ref refs/remotes/origin/staging HEAD   # frontend merged

echo 'x = 1' > "$R/backend/apps/python-api/app/a.py"
STUB_FAIL="pytest" stop
check "backend touched, pytest fails: stop blocked" '[ "$RC" -eq 2 ] && called "uv run --no-sync pytest -q"'
check "the backend lint ran on the changed file" 'called "ruff check --select=F --no-fix app/a.py"'
echo 'x = 2' > "$R/backend/apps/python-api/app/a.py"
STUB_FAIL="mypy" stop
check "backend mypy fails: stop blocked"         '[ "$RC" -eq 2 ] && called "uv run --no-sync mypy app/"'
check "untouched (merged) frontend skipped"      '! called "pnpm test"'
echo 'x = 3' > "$R/backend/apps/python-api/app/a.py"
STUB_FAIL="ruff check" stop
check "a lint failure blocks the stop too"       '[ "$RC" -eq 2 ] && printf "%s" "$ERR" | grep -q "backend lint"'
stop true
check "stop_hook_active: lint skipped, gates judged" '! called "ruff check"'
stop
check "backend green: stop allowed"              '[ "$RC" -eq 0 ]'

echo "## cache keys, inputs, renames, stop_hook_active parsing, process groups"
echo docs > "$R/NOTES.md" && g -C "$R" add NOTES.md && g -C "$R" commit -q -m docs
stop
check "docs-only commit keeps the backend green cache" '[ "$RC" -eq 0 ] && ! called "uv run"'
for p in .github/workflows/zz.yml backend/docs/x.md plan_sync/exercise-modules/m.json; do
  mkdir -p "$R/$(dirname "$p")" && echo x > "$R/$p"
  stop
  check "a change under $(dirname "$p") re-runs the backend suite (INPUTS)" '[ "$RC" -eq 0 ] && called "uv run --no-sync pytest -q"'
done
echo 'export const f = 1' > "$R/frontend/app/f.ts"
stop
mkdir -p "$R/backend/apps/python-api/tests/fixtures" && echo '{}' > "$R/backend/apps/python-api/tests/fixtures/golden.json"
stop
check "a backend fixture change re-runs the frontend suite (INPUTS)" '[ "$RC" -eq 0 ] && called "pnpm test"'
echo 'it(1)' > "$R/frontend/app/t.test.ts"
stop
mv "$R/frontend/app/t.test.ts" "$R/frontend/app/u.test.ts"
stop
check "renaming an untracked test file re-runs the gate (names are in the cache key)" '[ "$RC" -eq 0 ] && called "pnpm test"'
rm -f "$R/frontend/app/f.ts" "$R/frontend/app/u.test.ts"
: > "$STUB_CALLS"; run_stop '{"stop_hook_active": false, "other": true}' "$R"
check "a later true field is not stop_hook_active: lint runs" 'called "ruff check"'
: > "$STUB_CALLS"; run_stop "$(printf '{"stop_hook_active":\n  true}')" "$R"
check "stop_hook_active split across lines is still read (lint skipped)" '! called "ruff check"'
echo 'export const c = 1' > "$R/frontend/app/c.ts"
export STUB_CHILD_PID="$TMPROOT/child.pid"; : > "$STUB_CHILD_PID"
GUARD_STOP_CMD_TIMEOUT=1 STUB_CHILD="pnpm typecheck" stop
sleep 1
check "timeout kills the command's process group (child sleep gone)" '[ "$RC" -eq 2 ] && [ -s "$STUB_CHILD_PID" ] && ! kill -0 "$(cat "$STUB_CHILD_PID")" 2>/dev/null'
kill "$(cat "$STUB_CHILD_PID")" 2>/dev/null

echo "## worktrees borrow the main checkout's environment (BORROW=link, BORROW=uv)"
WT=$(mkworktree "$R")
mkdir -p "$WT/backend/apps/python-api/app"; echo 'export const w = 1' > "$WT/frontend/app/w.ts"; echo 'w = 1' > "$WT/backend/apps/python-api/app/w.py"
nm_gone() { [ ! -e "$1/frontend/app/node_modules" ] && [ ! -L "$1/frontend/app/node_modules" ]; }
: > "$STUB_CALLS"; run_stop '{}' "$WT"
check "worktree without node_modules/.venv uses the main checkout's" '[ "$RC" -eq 0 ] && called "pnpm typecheck .*\[nm\]" && called "pnpm test .*\[nm\]" && called "pytest -q \[venv=.*backend/apps/python-api/.venv\]"'
check "fallback venv: PYTHONPATH starts with the worktree's backend/apps/python-api" 'called "pytest -q .*\[pp=[^]:]*$(basename "$WT")/backend/apps/python-api[]:]" && called "mypy app/ .*\[pp=[^]:]*$(basename "$WT")/backend/apps/python-api[]:]"'
check "borrowed node_modules link is gone after a green exit" 'nm_gone "$WT"'
echo 'export const w = 2' > "$WT/frontend/app/w.ts"
: > "$STUB_CALLS"; STUB_FAIL="pnpm test" run_stop '{}' "$WT"
check "... after a red exit" '[ "$RC" -eq 2 ] && called "pnpm test .*\[nm\]" && nm_gone "$WT"'
echo 'export const w = 3' > "$WT/frontend/app/w.ts"
: > "$STUB_CALLS"; GUARD_STOP_CMD_TIMEOUT=1 STUB_SLEEP="pnpm typecheck" run_stop '{}' "$WT"
check "... after a timeout" '[ "$RC" -eq 2 ] && printf "%s" "$ERR" | grep -q "timed out" && nm_gone "$WT"'
echo 'export const w = 4' > "$WT/frontend/app/w.ts"
printf '{}' > "$TMPROOT/in.json"
(cd "$WT" && STUB_SLEEP="pnpm typecheck" exec bash "$HOOKS/on-stop.sh" < "$TMPROOT/in.json" >/dev/null 2>&1) & HP=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -L "$WT/frontend/app/node_modules" ] && break; sleep 0.3; done
sleep 0.5; kill -TERM "$HP" 2>/dev/null; wait "$HP" 2>/dev/null
check "... after the hook itself is killed (SIGTERM)" 'nm_gone "$WT"'
echo 'export const w = 5' > "$WT/frontend/app/w.ts"
WT3=$(mkworktree "$R"); mkdir -p "$WT3/frontend/app/node_modules/keep"; mkeslint "$WT3/frontend/app/node_modules"; echo 'export const k = 1' > "$WT3/frontend/app/k.ts"
run_stop '{}' "$WT3"
check "a worktree's own node_modules directory is never removed" '[ "$RC" -eq 0 ] && [ -d "$WT3/frontend/app/node_modules/keep" ]'
echo '{"x":1}' > "$WT/frontend/app/package.json"
: > "$STUB_CALLS"; run_stop '{}' "$WT"
check "fallback node_modules + package.json changed: stop blocked, not skipped" '[ "$RC" -eq 2 ] && ! called "pnpm typecheck" && printf "%s" "$ERR" | grep -q "dependencies changed on this branch: run pnpm install (or uv sync) in this worktree before stopping"'
check "... after a dependency block (never linked)" 'nm_gone "$WT"'
for _ in 2 3; do run_stop '{"stop_hook_active": true}' "$WT"; done
check "blocks 3 times on the same tree" '[ "$RC" -eq 2 ]'
run_stop '{"stop_hook_active": true}' "$WT"
check "the STILL BLOCKED give-up blocks once so the model reads it" '[ "$RC" -eq 2 ] && printf "%s" "$ERR" | grep -q "STILL BLOCKED"'
run_stop '{"stop_hook_active": true}' "$WT"
check "then allowed, with the give-up in the systemMessage" '[ "$RC" -eq 0 ] && sysmsg "STILL BLOCKED"'
g -C "$WT" checkout -q -- frontend/app/package.json
echo '[project]  # dep' > "$WT/backend/apps/python-api/pyproject.toml"
: > "$STUB_CALLS"; run_stop '{}' "$WT"
check "fallback venv + pyproject.toml changed: stop blocked, pytest not run" '[ "$RC" -eq 2 ] && ! called "pytest" && printf "%s" "$ERR" | grep -q "dependencies changed on this branch"'
WT2=$(mkworktree "$R"); echo '{"y":1}' > "$WT2/frontend/app/package.json"
run_stop '{}' "$WT2"
check "fresh worktree with a dependency change: no symlink to the main checkout is made" '[ "$RC" -eq 2 ] && [ ! -e "$WT2/frontend/app/node_modules" ]'
E=$(mkrepo); mkdir -p "$E/frontend/app" "$E/backend/apps/python-api/app"
echo '{}' > "$E/frontend/app/package.json"; echo '[project]' > "$E/backend/apps/python-api/pyproject.toml"
echo 'export const e = 1' > "$E/frontend/app/e.ts"; echo 'e = 1' > "$E/backend/apps/python-api/app/e.py"
: > "$STUB_CALLS"; STUB_FAIL="pnpm test" run_stop '{}' "$E"
check "no environment anywhere: the skip blocks once so the model reads it" '[ "$RC" -eq 2 ] && ! called "pnpm test" && ! called "uv run" && printf "%s" "$ERR" | grep -q "environment missing"'
: > "$STUB_CALLS"; STUB_FAIL="pnpm test" run_stop '{}' "$E"
check "same tree again: stop allowed, the skip in the systemMessage" '[ "$RC" -eq 0 ] && ! called "pnpm test" && sysmsg "environment missing"'

echo "## a hollow environment (only a tool cache) and a linter that resolves nowhere"
# stopbin/pnpm stands in for a pnpm whose `exec eslint` fails because eslint
# is not installed (STUB_FAIL); the hook must not report that as a lint error.
fe_repo() { # <repo>: a committed frontend component with node_modules ignored
  mkdir -p "$1/frontend/app"; echo '{}' > "$1/frontend/app/package.json"; printf 'node_modules\n.venv\n' > "$1/.gitignore"
  g -C "$1" add -A && g -C "$1" commit -q -m fe && g -C "$1" update-ref refs/remotes/origin/staging HEAD
}
nofatal() { ! printf '%s' "$ERR" | grep -q "Fatal errors detected"; }
errhas() { printf '%s' "$ERR" | grep -q -- "$1"; }
H=$(mkrepo); fe_repo "$H"; mkdir -p "$H/frontend/app/node_modules/.vite/deps"
echo 'export const h = 1' > "$H/frontend/app/h.ts"
: > "$STUB_CALLS"; STUB_FAIL="exec eslint" run_stop '{}' "$H"
check "node_modules holding only .vite: no false lint failure, a skip notice that blocks once" '[ "$RC" -eq 2 ] && nofatal && ! called "exec eslint" && errhas "frontend/app/node_modules holds no installation" && errhas "Tell the user"'
check "... the hollow directory is left as it was" '[ "$(ls -A "$H/frontend/app/node_modules")" = .vite ] && [ ! -L "$H/frontend/app/node_modules" ]'
: > "$STUB_CALLS"; STUB_FAIL="exec eslint" run_stop '{}' "$H"
check "... same tree again: allowed, the skip in the systemMessage" '[ "$RC" -eq 0 ] && nofatal && sysmsg "lint and gate skipped"'
M=$(mkrepo); fe_repo "$M"; mkeslint "$M/frontend/app/node_modules"
WTH=$(mkworktree "$M"); mkdir -p "$WTH/frontend/app/node_modules/.vite"
echo 'export const v = 1' > "$WTH/frontend/app/v.ts"
: > "$STUB_CALLS"; STUB_FAIL="exec eslint" run_stop '{}' "$WTH"
check "worktree with a hollow node_modules, main checkout installed (BORROW=link): lint and gate skipped, the notice names the directory" '[ "$RC" -eq 2 ] && nofatal && ! called pnpm && errhas "frontend/app/node_modules holds no installation" && errhas "cannot be linked in its place" && errhas "Tell the user"'
check "... the hollow directory is not removed, replaced or linked into" '[ ! -L "$WTH/frontend/app/node_modules" ] && [ "$(ls -A "$WTH/frontend/app/node_modules")" = .vite ]'
WTU=$(mkworktree "$R"); mkdir -p "$WTU/backend/apps/python-api/app" "$WTU/backend/apps/python-api/.venv/.cache"
echo 'u = 1' > "$WTU/backend/apps/python-api/app/u.py"
: > "$STUB_CALLS"; run_stop '{}' "$WTU"
check "worktree with a hollow .venv (BORROW=uv): the main checkout's venv is used, the directory untouched" '[ "$RC" -eq 0 ] && called "pytest -q \[venv=.*/backend/apps/python-api/.venv\]" && [ "$(ls -A "$WTU/backend/apps/python-api/.venv")" = .cache ]'
I=$(mkrepo); fe_repo "$I"; mkdir -p "$I/frontend/app/node_modules/somepkg"
echo 'export const i = 1' > "$I/frontend/app/i.ts"
: > "$STUB_CALLS"; STUB_FAIL="exec eslint" run_stop '{}' "$I"
check "installed node_modules without the linter (pnpm exec eslint): eslint not found, lint skipped, gates run" '[ "$RC" -eq 2 ] && nofatal && ! called "exec eslint" && errhas "eslint not found" && errhas "frontend lint skipped. Tell the user" && called "pnpm typecheck"'
mkeslint "$I/frontend/app/node_modules"
echo 'export const i = 2' > "$I/frontend/app/i.ts"
: > "$STUB_CALLS"; STUB_FAIL="exec eslint" run_stop '{}' "$I"
check "a resolvable linter (.bin/eslint) that reports an error is still fatal" '[ "$RC" -eq 2 ] && called "pnpm exec eslint --quiet --no-warn-ignored i.ts" && errhas "Fatal errors detected (frontend lint"'
echo 'export const i = 3' > "$I/frontend/app/i.ts"
: > "$STUB_CALLS"; run_stop '{}' "$I"
check "a resolvable linter that passes: lint runs, stop allowed" '[ "$RC" -eq 0 ] && called "pnpm exec eslint --quiet --no-warn-ignored i.ts" && ! errhas "not found"'
conf_set "$I" GUARD_STOP_frontend_LINT 'pnpm lint'
printf '{"scripts": {"lint": "eslint"}}\n' > "$I/frontend/app/package.json"; rm -rf "$I/frontend/app/node_modules/.bin"
: > "$STUB_CALLS"; run_stop '{}' "$I"
check "a package.json script (pnpm lint) is not taken for a binary: it runs as before" '[ "$RC" -eq 0 ] && called "pnpm lint i.ts"'
conf_set "$I" GUARD_STOP_frontend_LINT 'uv run --no-sync --frozen ruff-lint-x check'
echo 'export const i = 4' > "$I/frontend/app/i.ts"
: > "$STUB_CALLS"; run_stop '{}' "$I"
check "uv run [flags] <tool>: the tool word is looked up" '[ "$RC" -eq 2 ] && nofatal && ! called "ruff-lint-x" && errhas "ruff-lint-x not found"'
conf_set "$I" GUARD_STOP_frontend_LINT 'uv run --with-requirements r.txt ruff-lint-x check'
echo 'export const i = 5' > "$I/frontend/app/i.ts"
: > "$STUB_CALLS"; run_stop '{}' "$I"
check "an option the hook cannot read: behaves as before (the command runs)" '[ "$RC" -eq 0 ] && called "uv run --with-requirements r.txt ruff-lint-x check i.ts"'

echo "## an unwritable cache dir cannot block every stop"
U=$(mkrepo); mkdir -p "$U/frontend/app"; echo '{}' > "$U/frontend/app/package.json"
echo 'export const u = 1' > "$U/frontend/app/u.ts"
UC="$(g -C "$U" rev-parse --path-format=absolute --git-dir)/claude-stop"; mkdir -p "$UC"; chmod 555 "$UC"
mkdir -p "$TMPROOT/tmpok"
: > "$STUB_CALLS"; TMPDIR="$TMPROOT/tmpok" run_stop '{}' "$U"
check "unwritable cache dir: falls back to a temp dir, the notice blocks once" '[ "$RC" -eq 2 ] && ! printf "%s" "$ERR" | grep -q "Permission denied"'
: > "$STUB_CALLS"; TMPDIR="$TMPROOT/tmpok" run_stop '{}' "$U"
check "unwritable cache dir: the next stop is allowed (the counter advanced in the fallback)" '[ "$RC" -eq 0 ]'
mkdir -p "$TMPROOT/tmpro"; chmod 555 "$TMPROOT/tmpro"
: > "$STUB_CALLS"; TMPDIR="$TMPROOT/tmpro" run_stop '{}' "$U"
check "no writable cache dir anywhere: the stop is let through with a message" '[ "$RC" -eq 0 ] && sysmsg "no writable cache dir"'
chmod 755 "$UC" "$TMPROOT/tmpro"

echo "## the configuration drives the components"
K=$(mkrepo); mkdir -p "$K/services/api/src" "$K/frontend/app"
echo '{}' > "$K/frontend/app/package.json"; mkdir -p "$K/frontend/app/node_modules"
conf_del "$K" GUARD_STOP_COMPONENT
conf_set "$K" GUARD_STOP_COMPONENT api
conf_set "$K" GUARD_STOP_api_DIR services/api
conf_set "$K" GUARD_STOP_api_GATES 'cargo test ; cargo clippy'
echo 'fn main() {}' > "$K/services/api/src/main.rs"
echo 'export const z = 1' > "$K/frontend/app/z.ts"
: > "$STUB_CALLS"; run_stop '{}' "$K"
check "a configured component with no ENV: its gates run in DIR" '[ "$RC" -eq 0 ] && called "cargo test" && called "cargo clippy"'
check "an unconfigured directory (frontend/app) runs nothing" '! called "pnpm"'
echo 'fn main() { x }' > "$K/services/api/src/main.rs"
: > "$STUB_CALLS"; STUB_FAIL="cargo clippy" run_stop '{}' "$K"
check "its second gate failing blocks the stop" '[ "$RC" -eq 2 ] && called "cargo test" && printf "%s" "$ERR" | grep -q "cargo clippy"'
conf_set "$K" GUARD_STOP_api_TOUCH_ERE '^services/api/src/'
echo x > "$K/services/api/README.md"; echo 'fn main() {}' > "$K/services/api/src/main.rs"
: > "$STUB_CALLS"; run_stop '{}' "$K"
check "TOUCH_ERE narrows what counts as touched (src/ change: gates run)" '[ "$RC" -eq 0 ] && called "cargo test"'
g -C "$K" add -A && g -C "$K" commit -q -m k && g -C "$K" update-ref refs/remotes/origin/staging HEAD
echo y > "$K/services/api/README.md"
: > "$STUB_CALLS"; run_stop '{}' "$K"
check "TOUCH_ERE narrows what counts as touched (README change: nothing runs)" '[ "$RC" -eq 0 ] && ! called "cargo"'
conf_set "$K" GUARD_STOP_api_DIR ''
echo 'fn main() { y }' > "$K/services/api/src/main.rs"
: > "$STUB_CALLS"; run_stop '{}' "$K"
check "a component without DIR: a notice blocks once, nothing runs" '[ "$RC" -eq 2 ] && ! called "cargo" && printf "%s" "$ERR" | grep -q "no GUARD_STOP_api_DIR"'
N=$(mkrepo feat/root/story-99-1-noconf none); mkdir -p "$N/frontend/app"; echo 'export const n = 1' > "$N/frontend/app/n.ts"
: > "$STUB_CALLS"; run_stop '{}' "$N"
check "no guard.conf: no components, the stop is allowed and nothing runs" '[ "$RC" -eq 0 ] && [ ! -s "$STUB_CALLS" ]'
: > "$STUB_CALLS"; GUARD_STOP_TESTS=0 run_stop '{}' "$R"
check "GUARD_STOP_TESTS=0: gates off" '[ "$RC" -eq 0 ] && ! called "pnpm test" && ! called "pytest"'

summary
