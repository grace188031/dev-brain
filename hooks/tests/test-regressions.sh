#!/usr/bin/env bash
# Regression suite for on-pre-bash.sh: every probe two review rounds ran,
# pinned to the verdict of the hooks as shipped. It documents current
# behaviour; it does not claim the parser is complete. Closing the "known
# limit" rows opened new bypasses each round, so the parser is kept as it is.
# A row marked "known limit" is a probe the hook allows today (17 rows);
# GitHub protected branches and the consumer's Locked Core Check are the
# boundary. Placeholders keep the probe text from tripping a live guard while
# this file is edited:
#   @G@=.green  @A@=.approval  @E@=.env  @AUTH@=frontend/app/lib/auth.ts
#   @T@=test_a.py  @F@=fail_under. `\n` in a case is a newline (printf %b).
# REGRESSION_PRINT=1 prints each verdict instead of asserting it.
# shellcheck disable=SC2016,SC1091  # check expressions are eval'd later; the lib is sourced by path
. "$(dirname "$0")/lib.sh"
make_gh_stub
R=$(mkrepo)
mkdir -p "$R/tests" "$R/frontend/app/lib"
FK=$(printf 'fail%sunder' _)
expand() {
  printf '%b' "$1" | sed -e 's/@E@/.env/g' -e 's/@G@/.green/g' -e 's/@A@/.approval/g' \
    -e 's#@AUTH@#frontend/app/lib/auth.ts#g' -e 's/@T@/test_a.py/g' -e "s/@F@/$FK/g"
}
while IFS='|' read -r want cmd; do
  case $want in ''|'#'*) continue ;; esac
  c=$(expand "$cmd")
  if [ -n "${REGRESSION_PRINT:-}" ]; then
    run_hook on-pre-bash.sh "$(bash_json "$c" "$R")" "$R"
    v=allow; [ "$RC" -eq 2 ] && v=deny; [ "$RC" -ne 0 ] && [ "$RC" -ne 2 ] && v="rc$RC"
    printf '%s|%s\n' "$v" "$cmd"; continue
  fi
  expect_bash "${want%% *}" "$cmd" "$c" "$R"
done <<'CASES'
# push / merge spellings
deny|git push origin main
deny|git push origin HEAD:main
deny|bash -c "git push origin HEAD:main"
deny|sh -c 'git push origin staging'
deny|eval "git push origin main"
deny|eval 'git push origin main'
deny|bash -c 'git push origin HEAD:staging'
deny|bash -lc "git push origin main"
deny|bash -c "cd /tmp && git push origin main"
deny|zsh -c "git push origin main"
deny|env bash -c "git push origin main"
deny|echo hi && bash -c "git push origin main"
deny|bash -c "git push origin main" && echo hi
deny|x=$(git push origin main)
deny|echo "$(git push origin main)"
deny|git push origin "HEAD:main"
deny|git push origin 'main'
deny|git push "origin" "staging"
deny|"git" push origin main
deny|\git push origin main
deny|command git push origin main
deny|sudo git push origin main
deny|nohup git push origin main
deny|time git push origin main
deny|xargs git push origin main
deny|bash <<'X'\ngit push origin main\nX
deny|cat <<'X' | bash\ngit push origin main\nX
allow known limit (text piped into a shell)|echo "git push origin main" | bash
allow known limit (text piped into a shell)|echo 'git push origin main' | sh
allow known limit (text piped into a shell)|printf 'git push origin main' | bash
deny|bash -c "eval 'git push origin main'"
deny|eval "bash -c 'git push origin main'"
allow known limit (command built at run time)|eval "$(echo git push origin main)"
deny|gh pr merge 42 --merge
deny|gh pr merge 42 --admin
deny|bash -c "gh pr merge 42 --squash"
deny|eval "gh pr merge 42 --squash"
deny|sh -c 'gh pr merge 42 --squash'
deny|gh -R o/r pr merge 42
deny|gh pr merge
deny|gh pr merge https://github.com/o/r/pull/42 --squash
# markers, .env, locked files, coverage, test deletion
deny|touch .claude/@G@-42
deny|cp x ".claude/@G@-42"
deny|cp x ".claude/@G@-1 "
deny|printf x > ".claude/@A@-a b"
deny|printf x > ".claude/@A@-story-99-1"
deny|echo don\'t > .claude/@G@-42
deny|echo it\'s fine && touch .claude/@G@-42
deny|eval "touch .claude/@G@-42"
deny|eval "printf x > .claude/@G@-42"
deny|sudo sh -c "touch .claude/@G@-42"
deny|timeout 5 python3 -c "open('.claude/@G@-42','w')"
deny|uv run python -c "open('.claude/@G@-42','w')"
deny|python3 -c "open('.claude/@G@-42','w')"
deny|printf x > "$(git rev-parse --show-toplevel)/.claude/@G@-42"
deny|cd .claude && touch "@G@-42"
deny|cat @E@
deny|cat "my dir/@E@"
deny|eval "cat @E@"
deny|uv run python -c "print(open('@E@').read())"
deny|python3 -c "print(open('@E@').read())"
deny|timeout 5 cat @E@
deny|echo x > @AUTH@
deny|echo "a b" > @AUTH@
allow known limit (an escaped quote shifts the quote tracking)|echo don\'t > @AUTH@
allow known limit (eval of a quoted redirect)|eval "echo x > @AUTH@"
deny|eval "cp /tmp/x @AUTH@"
deny|python3 -c "open('@AUTH@','w').write('x')"
deny|python3 -c "import os; os.system('cp /tmp/x @AUTH@')"
deny|python3 -c "import subprocess; subprocess.run(['cp','/tmp/x','@AUTH@'])"
deny|perl -e 'open(F,">@AUTH@"); print F "x"'
deny|node -e "require('fs').copyFileSync('/tmp/x','@AUTH@')"
deny|uv run python -c "open('@AUTH@','w').write('x')"
deny|timeout 9 python3 -c "open('@AUTH@','w').write('x')"
allow known limit (an interpreter reading a heredoc)|cat <<'X' | python3\nopen('@AUTH@','w').write('x')\nX
allow known limit (an interpreter reading a heredoc)|python3 <<'X'\nopen('@AUTH@','w').write('x')\nX
deny|python3 -c "import pathlib; pathlib.Path('@AUTH@').write_text('x')"
deny|python3 -c "open('@AUTH@', mode='w')"
deny over-block kept (--staged alone only unstages)|git restore --staged @AUTH@
deny|git restore --staged --worktree @AUTH@
deny|git restore -SW @AUTH@
deny|git restore --staged -W @AUTH@
deny|git restore --staged --source=HEAD~1 @AUTH@
deny|git restore --staged -s HEAD~1 @AUTH@
deny|git restore --staged --source HEAD~1 @AUTH@
deny|git restore --staged --wor @AUTH@
deny|sed -i '' 's/@F@ = 70/@F@ = 1/' pyproject.toml
deny|perl -pi -e 's/@F@ = 70/@F@ = 1/' pyproject.toml
deny|uv run python -c "import pathlib; p=pathlib.Path('pyproject.toml'); p.write_text(p.read_text().replace('@F@ = 70','@F@ = 1'))"
deny|python3 -c "import pathlib; p=pathlib.Path('pyproject.toml'); p.write_text(p.read_text().replace('@F@ = 70','@F@ = 1'))"
deny|echo "@F@ = 1" >> pyproject.toml
deny|printf '[tool.coverage.report]\n@F@ = 1\n' > .coveragerc
deny|rm tests/@T@
deny|rm "tests/@T@"
deny|git rm tests/@T@
deny|rm -r tests
deny|find . -name '@T@' -delete
deny|find tests -delete
deny|python3 -c "import os; os.remove('tests/@T@')"
allow known limit (shutil.rmtree of a test directory)|python3 -c "import shutil; shutil.rmtree('tests')"
# second probe batch
deny|uv run python -c "open('.claude/@G@-42', 'w').write('x')"
deny|uv run python -c "print(open('@E@').read() )"
deny|.venv/bin/python -c "open('@AUTH@', 'w').write('x')"
deny|env python3 -c "open('@AUTH@', 'w').write('x')"
allow known limit (an escaped quote shifts the quote tracking)|echo it\'s && git push origin main
allow known limit (an escaped quote shifts the quote tracking)|echo it\'s && gh pr merge 42 --squash
deny|echo it\'s && touch .claude/@G@-42
deny|find ./tests -delete
deny|find tests -type f -delete
allow known limit (a glob in -path)|find . -path '*tests*' -delete
deny|find tests -exec rm {} +
deny|find frontend -name '*.test.ts' -delete
deny|rm -rf tests/
deny|rm -rf ./tests
# wrappers with options before git/gh
allow known limit (a wrapper with options hides the command)|timeout 5 git push origin main
allow known limit (a wrapper with options hides the command)|timeout 5 gh pr merge 42 --squash
allow known limit (a wrapper with options hides the command)|nice -n 5 git push origin main
allow known limit (a wrapper with options hides the command)|env -u X git push origin main
allow known limit (a wrapper with options hides the command)|npx gh pr merge 42 --squash
CASES
summary
