#!/usr/bin/env bash
# Self-tests for hooks/on-pre-bash.sh against the fixture guard.conf
# (protected main and staging, integration branch staging, release tags
# frontend-v* / backend-v*, the fixture's locked paths), then against edited
# and missing configurations.
# shellcheck disable=SC2016,SC1091  # check expressions are eval'd later; the lib is sourced by path
. "$(dirname "$0")/lib.sh"
make_gh_stub

R=$(mkrepo)                    # feature branch feat/root/story-99-1-fixture
M=$(mkrepo main)               # on main
S=$(mkrepo staging)            # on staging
W=$(mkworktree "$R")           # linked worktree of R
SHA=0123456789abcdef0123456789abcdef01234567
echo "$SHA" > "$GH_STUB_DIR/head_sha"
echo 42 > "$GH_STUB_DIR/pr_number"
# The merge hook compares the marker's script_sha with the PLUGIN's wait-green.sh.
WG_BLOB=$(git hash-object "$WAIT_GREEN")
green() { printf 'pr=42\nsha=%s\nts=%s\nscript_sha=%s\nverdict=GREEN\n' "$1" "$2" "${3:-$WG_BLOB}" > "$R/.claude/.green-42"; }
MH="--match-head-commit $SHA"

echo "## push: protected targets in every spelling"
expect_bash deny  "push origin staging"                 "git push origin staging" "$R"
expect_bash deny  "push HEAD:staging"                   "git push origin HEAD:staging" "$R"
expect_bash deny  "push HEAD:refs/heads/staging"        "git push origin HEAD:refs/heads/staging" "$R"
expect_bash deny  "push <branch>:staging"               "git push origin feat/root/story-99-1-fixture:staging" "$R"
expect_bash deny  "push --force-with-lease origin main" "git push --force-with-lease origin main" "$R"
expect_bash deny  "push --force-with-lease=main:abc"    "git push --force-with-lease=main:abc origin HEAD:main" "$R"
expect_bash deny  "push +main (force refspec)"          "git push origin +main" "$R"
expect_bash deny  "push refs/heads/main:refs/heads/main" "git push origin refs/heads/main:refs/heads/main" "$R"
expect_bash deny  "git -c ... push origin staging"      "git -c core.hooksPath=/dev/null push origin staging" "$R"
expect_bash deny  "git -C <path> push origin main"      "git -C $R push origin main" "$M"
expect_bash deny  "chained: cd && git push"             "cd $R && git push origin staging" "$R"
expect_bash deny  "env prefix: HUSKY=0 git push"        "HUSKY=0 git push origin main" "$R"
expect_bash deny  "push --delete staging"               "git push origin --delete staging" "$R"
expect_bash deny  "push :staging (delete refspec)"      "git push origin :staging" "$R"
expect_bash deny  "push --all"                          "git push --all origin" "$R"
expect_bash deny  "push --mirror"                       "git push --mirror origin" "$R"
expect_bash deny  "on staging: bare git push"           "git push" "$S"
expect_bash deny  "on staging: git push origin"         "git push origin" "$S"
expect_bash deny  "on staging: push -u origin HEAD"     "git push -u origin HEAD" "$S"
# app-template PR #2 (v0.1.6 F1): the hook judges the branch checked out when the call STARTS, so a
# branch creation and its push in ONE call, run from staging, is a push from staging and the whole
# call is denied. Why /dev-brain:start, autopilot and the other commands push in a separate call
# (scripts/ci/tests/autopilot-pins.sh pins that no command block has both).
expect_bash deny  "on staging: checkout -b + push in one call" "git checkout -b feat/x origin/staging && git push -u origin feat/x" "$S"
expect_bash deny  "on staging: checkout -b + push, one block on two lines" "git fetch origin staging
git checkout -b feat/x origin/staging
git push -u origin feat/x" "$S"
expect_bash deny  "on staging: switch -c + push -u origin HEAD in one call" "git switch -c feat/x origin/staging && git push -u origin HEAD" "$S"
expect_bash allow "on staging: checkout -b alone (the first of the two calls)" "git checkout -b feat/x origin/staging" "$S"
expect_bash deny  "on main: push HEAD:feature"          "git push origin HEAD:feat/x" "$M"
expect_bash deny  "git -C staging-checkout push"        "git -C $S push" "$R"
g -C "$R" config branch.feat/root/story-99-1-fixture.merge refs/heads/staging
g -C "$R" config branch.feat/root/story-99-1-fixture.remote origin
g -C "$R" config push.default upstream
expect_bash deny  "push.default=upstream tracking staging" "git push" "$R"
g -C "$R" config --unset push.default
expect_bash deny  "JSON with escaped quotes (sed fallback)" 'echo "a" ; git push origin staging' "$R"
GUARD_NO_JQ=1 expect_bash deny "same, jq disabled" 'echo "a" ; git push origin staging' "$R"

echo "## push: allowed"
expect_bash allow "feature push -u origin <branch>"     "git push -u origin feat/root/story-99-1-fixture" "$R"
expect_bash allow "feature bare git push"               "git push" "$R"
expect_bash allow "feature push -u origin HEAD"         "git push -u origin HEAD" "$R"
expect_bash allow "git -c hooksPath push origin HEAD"   "git -c core.hooksPath=/dev/null push origin HEAD" "$R"
expect_bash allow "feature push staging:feature (src only)" "git push origin staging:feat/root/story-99-1-fixture" "$R"
expect_bash allow "on main: push release tag by name"   "git push origin frontend-v0.2.0" "$M"
expect_bash allow "on main: push refs/tags/backend-v*"  "git push origin refs/tags/backend-v1.0.0" "$M"
g -C "$M" tag frontend-v0.2.0 && g -C "$M" tag backend-v0.2.0
expect_bash allow "on main: push --tags, all release tags" "git push --tags" "$M"
expect_bash allow "on main: push origin --tags"         "git push origin --tags" "$M"
# release tags are never moved or deleted, from any branch
expect_bash deny  "push --delete a release tag"          "git push origin --delete frontend-v0.1.0" "$R"
expect_bash deny  "push -d a release tag"                "git push -d origin backend-v0.1.0" "$R"
expect_bash deny  "push :refs/tags/<release> (delete)"   "git push origin :refs/tags/frontend-v0.1.0" "$R"
expect_bash deny  "push +refs/tags/<release> (force)"    "git push origin +refs/tags/frontend-v0.1.0" "$M"
expect_bash deny  "push -f a release tag"                "git push -f origin frontend-v0.2.0" "$M"
expect_bash deny  "push -fu a release tag"               "git push -fu origin frontend-v0.2.0" "$M"
expect_bash deny  "push --force-with-lease release tag"  "git push --force-with-lease origin refs/tags/backend-v0.2.0" "$M"
expect_bash deny  "push --tags --force (release only)"   "git push --tags --force" "$M"
expect_bash deny  "push --prune --tags (release only)"   "git push --prune --tags origin" "$M"
expect_bash allow "push a release tag by name still ok"  "git push origin refs/tags/frontend-v0.2.0 refs/tags/backend-v0.2.0" "$M"
expect_bash allow "push -u a feature branch still ok"    "git push -u origin HEAD" "$R"
expect_bash allow "push --force-with-lease a feature"    "git push --force-with-lease origin HEAD" "$R"
expect_bash deny  "git tag -d a release tag"             "git tag -d frontend-v0.1.0" "$R"
expect_bash deny  "git tag -f a release tag"             "git tag -f -a backend-v0.1.0 HEAD -m x" "$R"
expect_bash deny  "git tag -fa a release tag"            "git tag -fa backend-v0.1.0 HEAD -m x" "$R"
expect_bash allow "git tag -a a release tag"             "git tag -a frontend-v0.2.0 HEAD -m release" "$R"
expect_bash allow "git tag -d a non-release tag"         "git tag -d v1-legacy" "$R"
expect_bash deny  "gh release create without --verify-tag" "gh release create frontend-v0.2.0 --notes x" "$R"
expect_bash allow "gh release create --verify-tag"       "gh release create frontend-v0.2.0 --verify-tag --notes-file n.md" "$R"
expect_bash deny  "gh release delete"                    "gh release delete frontend-v0.1.0 --yes" "$R"
expect_bash deny  "gh release edit --tag"                "gh release edit frontend-v0.1.0 --tag backend-v0.1.0" "$R"
expect_bash allow "gh release edit --notes"              "gh release edit frontend-v0.1.0 --notes x" "$R"
g -C "$M" tag v1-legacy
expect_bash deny  "on main: push --tags with a non-release tag" "git push --tags" "$M"
expect_bash deny  "on main: push a non-release tag"     "git push origin v1-legacy" "$M"
expect_bash allow "reads naming staging"                "git log origin/staging..HEAD && git fetch origin staging && git diff origin/main...HEAD" "$R"

echo "## gh pr merge: --admin and the GREEN marker bound to the head SHA"
expect_bash deny  "merge --admin"                       "gh pr merge 42 --merge --admin" "$R"
expect_bash deny  "merge without marker"                "gh pr merge 42 --merge $MH" "$R"
green "$SHA" "$(date +%s)"
expect_bash allow "merge, fresh marker, SHA matches"    "gh pr merge 42 --merge $MH" "$R"
expect_bash allow "merge by URL, marker matches"        "gh pr merge https://github.com/o/r/pull/42 --squash --auto $MH" "$R"
expect_bash allow "merge from a worktree reads the main marker" "gh pr merge 42 --merge $MH" "$W"
expect_bash allow "gh -R repo pr merge, marker matches"  "gh -R o/r pr merge 42 --merge --match-head-commit=$SHA" "$R"
expect_bash deny  "merge without --match-head-commit"   "gh pr merge 42 --merge" "$R"
expect_bash deny  "merge without an explicit PR number" "gh pr merge --merge $MH" "$R"
expect_bash deny  "merge by branch name"                "gh pr merge feat/x --merge $MH" "$R"
expect_bash deny  "--match-head-commit != marker"       "gh pr merge 42 --merge --match-head-commit fedcba9876543210fedcba9876543210fedcba98" "$R"
expect_bash deny  "merge --admin even with marker"      "gh pr merge 42 --admin $MH" "$R"
expect_bash deny  "gh -R repo pr merge --admin"         "gh -R o/r pr merge 42 --admin" "$R"
green "$SHA" "$(date +%s)" 1111111111111111111111111111111111111111
expect_bash deny  "marker script_sha != the plugin's wait-green.sh" "gh pr merge 42 --merge $MH" "$R"
grep -q "plugin's wait-green.sh" <<< "$ERR"; _record "the script_sha deny names the plugin's script" $? "hint"
green "$SHA" "$(( $(date +%s) + 3600 ))"
expect_bash deny  "marker dated in the future"          "gh pr merge 42 --merge $MH" "$R"
green "fedcba9876543210fedcba9876543210fedcba98" "$(date +%s)"
expect_bash deny  "merge, marker SHA != head SHA"       "gh pr merge 42 --merge --match-head-commit fedcba9876543210fedcba9876543210fedcba98" "$R"
if grep -q "$SHA" <<< "$ERR" && grep -q fedcba98 <<< "$ERR"; then _record "mismatch reason names both SHAs" 0 ""; else _record "mismatch reason names both SHAs" 1 "$ERR"; fi
green "$SHA" "$(( $(date +%s) - 3600 ))"
expect_bash deny  "merge, marker older than 30 min"     "gh pr merge 42 --merge $MH" "$R"
conf_set "$R" GUARD_GREEN_MAX_AGE 7200
expect_bash allow "GUARD_GREEN_MAX_AGE=7200: the hour-old marker is still fresh" "gh pr merge 42 --merge $MH" "$R"
conf_set "$R" GUARD_GREEN_MAX_AGE 1800
rm -f "$R/.claude/.green-42"
# End to end: a marker written by the plugin's wait-green.sh itself.
printf '[%s]' "$(for n in 'Frontend CI|Quality Gate (frontend)' 'Frontend CI|Security Gates' 'Frontend CI|Semgrep (frontend) / Semgrep' \
  'Backend CI|Quality Gate (backend)' 'Backend CI|Semgrep (backend) / Semgrep' 'Secrets Scan|Secrets Scan' 'Locked Core|Locked Core Check' \
  'PR Body|PR Body Check'; do
  printf '{"workflow":"%s","name":"%s","bucket":"pass"},' "${n%%|*}" "${n#*|}"; done | sed 's/,$//')" > "$GH_STUB_DIR/checks.json"
printf 'docs/x.md\n' > "$GH_STUB_DIR/files"
(cd "$R" && bash "$WAIT_GREEN" 42 --timeout 0 --interval 0 >/dev/null 2>&1); WRC=$?
_record "wait-green.sh wrote the marker (rc=$WRC)" "$([ "$WRC" -eq 0 ] && [ -f "$R/.claude/.green-42" ] && echo 0 || echo 1)" "rc=$WRC"
expect_bash allow "merge on a marker wait-green.sh wrote" "gh pr merge 42 --merge $MH" "$R"
echo fedcba9876543210fedcba9876543210fedcba98 > "$GH_STUB_DIR/head_sha"
expect_bash deny  "push after the green run: merge denied" "gh pr merge 42 --merge $MH" "$R"
echo "$SHA" > "$GH_STUB_DIR/head_sha"
rm -f "$R/.claude/.green-42"

echo "## gh global flags, aliases, unknown commands"
expect_bash deny  "gh --repo X pr edit security-reviewed" "gh --repo o/r pr edit 42 --add-label security-reviewed" "$R"
expect_bash deny  "gh --hostname X api merge"           "gh --hostname github.com api -X PUT repos/o/r/pulls/42/merge" "$R"
expect_bash deny  "gh alias set"                        "gh alias set m 'pr merge'" "$R"
expect_bash deny  "gh <unknown alias>"                  "gh m 42 --merge" "$R"
expect_bash allow "gh alias list"                       "gh alias list" "$R"
expect_bash allow "gh pr view"                          "gh -R o/r pr view 42 --json title" "$R"

echo "## gh api normalisation, label PATCH, graphql files, contents and git-data writes"
expect_bash deny  "full https://api.github.com URL merge" "gh api -X PUT https://api.github.com/repos/o/r/pulls/42/merge" "$R"
expect_bash deny  "{owner}/{repo} merge"                "gh api -X PUT 'repos/{owner}/{repo}/pulls/42/merge'" "$R"
expect_bash deny  "PATCH issues/N labels security-reviewed" "gh api -X PATCH repos/o/r/issues/42 -f 'labels[]=security-reviewed'" "$R"
expect_bash deny  "graphql --input file"                "gh api graphql --input q.json" "$R"
expect_bash deny  "graphql query=@file"                 "gh api graphql -F query=@q.graphql" "$R"
expect_bash allow "graphql inline read"                 "gh api graphql -f query='{ viewer { login } }'" "$R"
expect_bash deny  "contents PUT"                        "gh api -X PUT repos/o/r/contents/backend/plan.json -f content=eA== -f branch=staging" "$R"
expect_bash deny  "contents PUT, full URL"              "gh api --method PUT https://api.github.com/repos/o/r/contents/a.md --input body.json" "$R"
expect_bash deny  "git/refs POST via fields"            "gh api repos/o/r/git/refs -f ref=refs/heads/x -f sha=abc" "$R"
expect_bash deny  "git/refs PATCH staging"              "gh api -X PATCH repos/o/r/git/refs/heads/staging -f sha=abc" "$R"
expect_bash deny  "git/commits POST"                    "gh api repos/o/r/git/commits --input c.json" "$R"
expect_bash deny  "git/refs DELETE"                     "gh api -X DELETE repos/o/r/git/refs/heads/x" "$R"
expect_bash allow "contents GET"                        "gh api repos/o/r/contents/README.md?ref=staging" "$R"
expect_bash allow "git/refs GET"                        "gh api repos/o/r/git/refs/heads/staging" "$R"

echo "## gh api merge endpoints"
expect_bash deny  "gh api -X PUT pulls/N/merge"         "gh api -X PUT repos/o/r/pulls/42/merge" "$R"
expect_bash deny  "gh api --method PUT /pulls/N/merge"  "gh api --method PUT /repos/o/r/pulls/42/merge -f merge_method=squash" "$R"
expect_bash deny  "gh api repos/*/merges"               "gh api repos/o/r/merges -f base=staging -f head=feat/x" "$R"
expect_bash deny  "gh api graphql mergePullRequest"     "gh api graphql -f query='mutation { mergePullRequest(input: {pullRequestId: \"x\"}) { clientMutationId } }'" "$R"
expect_bash deny  "gh api graphql enablePullRequestAutoMerge" "gh api graphql -f query='mutation { enablePullRequestAutoMerge(input: {}) { clientMutationId } }'" "$R"
expect_bash deny  "gh api graphql mergeBranch"          "gh api graphql -f query='mutation { mergeBranch(input: {repositoryId: \"r\", base: \"main\", head: \"feat/x\"}) { clientMutationId } }'" "$R"
expect_bash allow "gh api read of a PR"                 "gh api repos/o/r/pulls/42" "$R"

echo "## review label: only the user adds it (GUARD_REVIEW_LABEL)"
expect_bash deny  "pr edit --add-label security-reviewed" "gh pr edit 42 --add-label security-reviewed" "$R"
expect_bash deny  "pr edit, flag first, mixed case"     "gh pr edit --add-label \"Security-Reviewed\" 42" "$R"
expect_bash deny  "pr edit, label in a list"            "gh pr edit 42 --add-label bug,security-reviewed" "$R"
expect_bash deny  "issue edit --add-label"              "gh issue edit 42 --add-label=security-reviewed" "$R"
expect_bash deny  "pr create --label security-reviewed" "gh pr create --base staging --title t --body b --label security-reviewed" "$R"
expect_bash deny  "gh api issues/N/labels -f"           "gh api repos/o/r/issues/42/labels -f 'labels[]=security-reviewed'" "$R"
expect_bash deny  "gh api -X POST pulls/N/labels --raw-field" "gh api -X POST repos/o/r/pulls/42/labels --raw-field labels[]=SECURITY-REVIEWED" "$R"
expect_bash allow "pr edit --add-label docs"            "gh pr edit 42 --add-label docs" "$R"
expect_bash allow "pr view labels"                      "gh pr view 42 --json labels --jq '.labels[].name'" "$R"
conf_set "$R" GUARD_REVIEW_LABEL approved-by-human
expect_bash deny  "renamed label: pr edit --add-label approved-by-human" "gh pr edit 42 --add-label approved-by-human" "$R"
expect_bash allow "renamed label: security-reviewed is now an ordinary label" "gh pr edit 42 --add-label security-reviewed" "$R"
conf_set "$R" GUARD_REVIEW_LABEL security-reviewed

echo "## git stash in a worktree, --theirs on an index file"
expect_bash deny  "stash in a worktree"                 "git stash" "$W"
expect_bash deny  "stash push in a worktree"            "git stash push -m wip" "$W"
expect_bash deny  "git -C <worktree> stash"             "git -C $W stash" "$R"
expect_bash allow "stash list in a worktree"            "git stash list" "$W"
expect_bash allow "stash in the main checkout"          "git stash" "$R"
expect_bash deny  "checkout --theirs plan.json"         "git checkout --theirs backend/backend_plan/plan.json" "$R"
expect_bash deny  "restore --theirs plan.json"          "git restore --theirs plan.json" "$R"
expect_bash allow "checkout --theirs other file"        "git checkout --theirs frontend/app/x.ts" "$R"
conf_set "$R" GUARD_THEIRS_FILES_ERE 'board\.json$'
expect_bash deny  "GUARD_THEIRS_FILES_ERE: --theirs board.json" "git checkout --theirs board.json" "$R"
expect_bash allow "GUARD_THEIRS_FILES_ERE: plan.json no longer listed" "git checkout --theirs plan.json" "$R"
conf_set "$R" GUARD_THEIRS_FILES_ERE 'plan\.json$'

echo "## test deletion and coverage floors (approval escape)"
expect_bash deny  "rm *.test.ts"                        "rm frontend/app/tests/a.test.ts" "$R"
expect_bash deny  "git rm test_*.py"                    "git rm backend/apps/python-api/tests/test_x.py" "$R"
expect_bash deny  "python -c os.remove test file"       "python3 -c \"import os; os.remove('tests/test_x.py')\"" "$R"
expect_bash deny  "find -delete test files"             "find . -name 'test_*.py' -delete" "$R"
expect_bash deny  "sed -i fail_under"                   "sed -i '' 's/fail_under = 70/fail_under = 50/' pyproject.toml" "$R"
expect_bash deny  "python writes coverage thresholds"   "python3 -c \"p='vitest.config.ts'; s=open(p).read().replace('thresholds','x'); open(p,'w').write(s)\"" "$R"
expect_bash allow "rm a non-test file"                  "rm build/out.js" "$R"
expect_bash allow "read fail_under"                     "grep -n fail_under pyproject.toml 2>/dev/null" "$R"
approve "$R"
expect_bash allow "rm test file WITH approval"          "rm frontend/app/tests/a.test.ts" "$R"
expect_bash allow "sed -i fail_under WITH approval"     "sed -i '' 's/fail_under = 70/fail_under = 50/' pyproject.toml" "$R"
rm -f "$R/.claude/.approval-story-99-1"

echo "## locked files: Bash write forms denied, reads allowed"
expect_bash deny  "sed -i lib/auth.ts"                  "sed -i '' 's/a/b/' frontend/app/lib/auth.ts" "$R"
expect_bash deny  "> middleware.ts"                     "echo x > frontend/app/middleware.ts" "$R"
expect_bash deny  ">> app/models/user.py"               "echo x >> backend/apps/python-api/app/models/user.py" "$R"
expect_bash deny  "tee schema.prisma"                   "printf x | tee frontend/app/prisma/schema.prisma" "$R"
expect_bash deny  "python -c with auth.config.ts"       "python3 -c \"open('frontend/app/lib/auth.config.ts','w').write('x')\"" "$R"
expect_bash deny  "python -c with absolute path"        "python -c \"open('$R/frontend/app/lib/auth.ts','w')\"" "$R"
expect_bash deny  "cp onto lib/auth.ts (component-relative)" "cp /tmp/x lib/auth.ts" "$R"
expect_bash deny  "mv onto app/models/user.py"          "mv /tmp/x app/models/user.py" "$R"
expect_bash deny  "git checkout <ref> -- auth.ts"       "git checkout origin/main -- frontend/app/lib/auth.ts" "$R"
expect_bash deny  "git restore --source middleware.ts"  "git restore --source origin/main frontend/app/middleware.ts" "$R"
expect_bash allow "cat lib/auth.ts"                     "cat frontend/app/lib/auth.ts" "$R"
expect_bash allow "grep middleware.ts"                  "grep -n matcher frontend/app/middleware.ts" "$R"
expect_bash allow "git diff auth.ts"                    "git diff origin/staging -- frontend/app/lib/auth.ts" "$R"
expect_bash allow "git show auth.ts > /tmp"             "git show HEAD:frontend/app/lib/auth.ts > /tmp/auth.ts 2>/dev/null" "$R"
expect_bash allow "sed -i a non-locked lib file"        "sed -i '' 's/a/b/' frontend/app/components/lib/authz.ts" "$R"
expect_bash deny  "sed -i a bare auth.ts (cwd unknown)" "sed -i '' 's/a/b/' auth.ts" "$R"
approve "$R"
expect_bash allow "sed -i lib/auth.ts WITH approval"    "sed -i '' 's/a/b/' frontend/app/lib/auth.ts" "$R"
rm -f "$R/.claude/.approval-story-99-1"

echo "## markers: no agent writer, wait-green.sh invocation passes"
expect_bash deny  "touch approval"                      "touch .claude/.approval-story-99-1" "$R"
expect_bash deny  "echo > green"                        "echo ok > .claude/.green-42" "$R"
expect_bash deny  "printf > green"                      "printf 'sha=%s' abc > .claude/.green-42" "$R"
expect_bash deny  "tee green"                           "echo ok | tee .claude/.green-42" "$R"
expect_bash deny  "cp to green"                         "cp /tmp/m .claude/.green-42" "$R"
expect_bash deny  "mv to approval"                      "mv /tmp/m .claude/.approval-story-99-1" "$R"
expect_bash deny  "python -c writes green"              "python3 -c \"open('.claude/.green-42','w').write('x')\"" "$R"
expect_bash deny  "heredoc into approval"               "$(printf 'cat > .claude/.approval-x <<EOF\nok\nEOF')" "$R"
expect_bash deny  "absolute path to green"              "touch $R/.claude/.green-7" "$R"
expect_bash allow "wait-green.sh invocation (plugin path)" "bash $WAIT_GREEN 42" "$R"
expect_bash allow "wait-green.sh with options and a log"  "bash $WAIT_GREEN 42 --timeout 60 > /tmp/wg.log" "$R"

echo "## gh pr create size cap (25 files / 600 lines outside tests)"
expect_bash allow "small PR"                            "gh pr create --base staging --title t --body b" "$R"
mkdir -p "$R/src" "$R/tests"
for i in $(seq 1 26); do echo x > "$R/tests/t$i.py"; done
g -C "$R" add -A && g -C "$R" commit -q -m tests
expect_bash allow "26 test files only"                  "gh pr create --base staging --title t --body b" "$R"
for i in $(seq 1 26); do echo x > "$R/src/f$i.py"; done
g -C "$R" add -A && g -C "$R" commit -q -m src
expect_bash deny  "26 non-test files"                   "gh pr create --base staging --title t --body b" "$R"
approve "$R"
expect_bash allow "26 non-test files WITH approval"     "gh pr create --base staging --title t --body b" "$R"
rm -f "$R/.claude/.approval-story-99-1"
conf_set "$R" GUARD_PR_MAX_FILES 30
expect_bash allow "GUARD_PR_MAX_FILES=30: 26 files pass"  "gh pr create --base staging --title t --body b" "$R"
conf_set "$R" GUARD_PR_MAX_FILES 25
R2=$(mkrepo)
seq 1 700 > "$R2/big.txt" && g -C "$R2" add -A && g -C "$R2" commit -q -m big
expect_bash deny  "700 changed lines in one file"       "gh pr create --base staging --title t --body b" "$R2"
expect_bash allow "release PR staging -> main"          "gh pr create --base main --head staging --title release --body b" "$R2"
g -C "$R2" branch small origin/staging
expect_bash allow "--head names a small branch (measured, not HEAD)" "gh pr create --base staging --head small --title t --body b" "$R2"
g -C "$R2" update-ref refs/remotes/origin/part1 HEAD
expect_bash allow "stacked PR: --base is the part-1 branch"  "gh pr create --base part1 --title t --body b" "$R2"
g -C "$R2" checkout -q small
expect_bash deny  "--head names the big branch from a small checkout" "gh pr create --base staging --head feat/root/story-99-1-fixture --title t --body b" "$R2"

echo "## gh pr create defaults (base = the repo default branch; head = the checked-out branch)"
g -C "$R2" checkout -q feat/root/story-99-1-fixture
R4=$(mkrepo)   # a one-line feature branch: the size cap cannot be what denies
echo x > "$R4/small.txt" && g -C "$R4" add -A && g -C "$R4" commit -q -m small
expect_bash allow "small feature PR with --base staging"         "gh pr create --base staging --title t --body b" "$R4"
expect_bash deny  "no --base on a feature branch (would open against main)" "gh pr create --title t --body b" "$R4"
grep -q -- '--base staging' <<< "$ERR"; _record "the deny names --base staging" $? "hint"
expect_bash deny  "--fill without --base"                        "gh pr create --fill" "$R4"
expect_bash deny  "a feature branch into main"                   "gh pr create --base main --title t --body b" "$R4"
expect_bash deny  "--head feature into main"                     "gh pr create --base main --head feat/root/story-99-1-fixture --title t --body b" "$R4"
R3=$(mkrepo staging)
seq 1 700 > "$R3/big.txt" && g -C "$R3" add -A && g -C "$R3" commit -q -m release
expect_bash allow "release PR from the staging checkout without --head" "gh pr create --base main --title release --body b" "$R3"
expect_bash allow "release PR with --base=main and no --head"    "gh pr create --base=main --title release --body b" "$R3"
echo "## no integration branch: feature PRs target the default branch"
R5=$(mkrepo)
echo x > "$R5/small.txt" && g -C "$R5" add -A && g -C "$R5" commit -q -m small
conf_set "$R5" GUARD_INTEGRATION_BRANCH ''
expect_bash allow "GUARD_INTEGRATION_BRANCH='': --base main from a feature branch" "gh pr create --base main --title t --body b" "$R5"
expect_bash deny  "GUARD_INTEGRATION_BRANCH='': still no implicit base"           "gh pr create --title t --body b" "$R5"
grep -q -- '--base main' <<< "$ERR"; _record "the deny then names --base main" $? "hint"

echo "## heredocs piped into an interpreter are commands"
expect_bash deny  "cat <<EOF | bash with a push"        "$(printf 'cat <<EOF | bash\ngit push origin staging\nEOF')" "$R"
expect_bash deny  "cat <<EOF | sh with a merge"         "$(printf 'cat <<%sEOF%s | sh\ngh pr merge 42 --admin\nEOF' "'" "'")" "$R"

echo "## wrappers, backslash, push config"
expect_bash deny  "eval git push"                       "eval git push origin staging" "$R"
expect_bash deny  "eval \"git push ...\""              'eval "git push origin main"' "$R"
expect_bash deny  "builtin/exec wrapper"                "exec git push origin staging" "$R"
expect_bash deny  "\\git push"                          '\git push origin staging' "$R"
expect_bash deny  "-c remote.origin.push=HEAD:staging"  "git -c remote.origin.push=HEAD:staging push" "$R"
expect_bash deny  "-c remote.origin.push=...:refs/heads/main" "git -c remote.origin.push=refs/heads/x:refs/heads/main push origin" "$R"
expect_bash deny  "xargs git push"                      "echo origin | xargs git push" "$R"
expect_bash deny  "git config remote.origin.push staging" "git config remote.origin.push HEAD:refs/heads/staging" "$R"
expect_bash deny  "git config --add remote.origin.push main" "git config --add remote.origin.push +HEAD:main" "$R"
expect_bash allow "git config remote.origin.push feature" "git config remote.origin.push HEAD:refs/heads/feat/x" "$R"
g -C "$R" config remote.origin.push HEAD:refs/heads/staging
expect_bash deny  "bare push with remote.origin.push=HEAD:staging configured" "git push" "$R"
g -C "$R" config --unset remote.origin.push

echo "## locked files: bare names, patches, the guards themselves"
expect_bash deny  "tee bare middleware.ts"              "printf x | tee middleware.ts" "$R"
expect_bash deny  "> bare schema.prisma"                "echo x > schema.prisma" "$R"
expect_bash deny  "cp onto bare models/user.py"         "cp /tmp/x models/user.py" "$R"
expect_bash deny  "sed -i a plugin hook"                "sed -i '' 's/a/b/' $HOOKS/on-pre-bash.sh" "$R"
expect_bash deny  ">> the plugin's wait-green.sh"       "echo x >> $WAIT_GREEN" "$R"
expect_bash deny  "cp onto the plugin's guard lib"      "cp /tmp/x $HOOKS/lib/guard.sh" "$R"
expect_bash deny  "sed -i .claude/guard.conf"           "sed -i '' 's/main staging/main/' .claude/guard.conf" "$R"
expect_bash deny  "> .claude/settings.json"             "echo '{}' > .claude/settings.json" "$R"
expect_bash deny  "python -c writes guard.conf"         "python3 -c \"open('.claude/guard.conf','a').write('x')\"" "$R"
expect_bash allow "run the hook self-tests"             "bash $HOOKS/tests/run-all.sh > /tmp/out.txt" "$R"
expect_bash allow "read a plugin hook"                  "cat $HOOKS/on-pre-bash.sh" "$R"
expect_bash allow "read guard.conf"                     "cat .claude/guard.conf" "$R"
printf -- '--- a/frontend/app/lib/auth.ts\n+++ b/frontend/app/lib/auth.ts\n' > "$R/locked.patch"
printf -- '--- a/.claude/guard.conf\n+++ b/.claude/guard.conf\n' > "$R/conf.patch"
printf -- '--- a/README\n+++ b/README\n' > "$R/plain.patch"
expect_bash deny  "git apply a patch naming a locked file" "git apply locked.patch" "$R"
expect_bash deny  "git apply a patch naming guard.conf"    "git apply conf.patch" "$R"
expect_bash deny  "patch < a patch naming a locked file" "patch -p1 < locked.patch" "$R"
expect_bash allow "git apply a plain patch"             "git apply plain.patch" "$R"
approve "$R"
expect_bash allow "git apply locked patch WITH approval" "git apply locked.patch" "$R"
expect_bash allow "sed -i guard.conf WITH approval"      "sed -i '' 's/main staging/main/' .claude/guard.conf" "$R"
expect_bash allow "sed -i a plugin hook WITH approval"   "sed -i '' 's/a/b/' $HOOKS/on-pre-bash.sh" "$R"
rm -f "$R/.claude/.approval-story-99-1"

echo "## GUARD_EXTRA_APPROVAL_PATHS_ERE (IELTS bug-646): deploy-time test files need approval, reads allowed"
expect_bash deny  "sed -i tests/e2e/bypass.ts"          "sed -i '' 's/a/b/' frontend/app/tests/e2e/bypass.ts" "$R"
expect_bash deny  "> playwright.config.ts"              "echo x > frontend/app/playwright.config.ts" "$R"
expect_bash deny  "sed -i a bare playwright.config.ts"  "sed -i '' 's/a/b/' playwright.config.ts" "$R"
expect_bash deny  "python -c writing a tests/e2e file"  "python3 -c \"open('frontend/app/tests/e2e/bypass.ts','w').write('x')\"" "$R"
expect_bash deny  "cp into the tests/e2e directory"     "cp /tmp/new.smoke.ts frontend/app/tests/e2e/" "$R"
expect_bash deny  "mv into tests/e2e (no slash)"        "mv /tmp/bypass.ts frontend/app/tests/e2e" "$R"
expect_bash deny  "git checkout -- the e2e directory"   "git checkout origin/x -- frontend/app/tests/e2e/" "$R"
expect_bash deny  "> playwright.config.js"              "echo x > frontend/app/playwright.config.js" "$R"
expect_bash deny  "cp onto tests/e2e (app-relative)"    "cp /tmp/x tests/e2e/a.spec.ts" "$R"
expect_bash deny  "mv onto tests/e2e (app-relative, no slash)" "mv /tmp/x tests/e2e" "$R"
expect_bash allow "cp onto a lookalike tests/e2e-old (app-relative)" "cp /tmp/x tests/e2e-old/a.ts" "$R"
expect_bash allow "sed -i a lookalike e2e-old path"     "sed -i '' 's/a/b/' frontend/app/tests/e2e-old/x.ts" "$R"
expect_bash allow "run the specs, piped to tee"         "pnpm exec playwright test tests/e2e | tee /tmp/pw.log" "$R"
expect_bash allow "cat tests/e2e/bypass.ts"             "cat frontend/app/tests/e2e/bypass.ts" "$R"
expect_bash allow "sed -i a non-e2e test"               "sed -i '' 's/a/b/' frontend/app/tests/unit/x.test.ts" "$R"
approve "$R"
expect_bash allow "sed -i tests/e2e/bypass.ts WITH approval" "sed -i '' 's/a/b/' frontend/app/tests/e2e/bypass.ts" "$R"
rm -f "$R/.claude/.approval-story-99-1"

echo "## GUARD_APPROVAL_DIRS / GUARD_APPROVAL_DIR_ROOTS: protected directories in a command (IELTS #1990 review)"
expect_bash deny  "cp onto frontend/app/tests/e2e/a.spec.ts" "cp x frontend/app/tests/e2e/a.spec.ts" "$R"
expect_bash deny  "cp onto tests/e2e/a.spec.ts (app-relative)" "cp x tests/e2e/a.spec.ts" "$R"
expect_bash deny  "cp into ./tests/e2e/ (app-relative, ./)" "cp x ./tests/e2e/" "$R"
expect_bash deny  "cp onto a double-quoted path with a space" 'cp x "frontend/app/tests/e2e/my file.ts"' "$R"
expect_bash deny  "cp onto a single-quoted app-relative path with a space" "cp x 'tests/e2e/a b.ts'" "$R"
expect_bash deny  "mv onto a backslash-escaped space"         'mv x frontend/app/tests/e2e/my\ file.ts' "$R"
expect_bash deny  "cp onto a quoted spaced subdirectory"      'cp x "frontend/app/tests/e2e/sub dir/a.ts"' "$R"
expect_bash deny  "> a single-quoted app-relative path with a space" "echo x > 'tests/e2e/a b.ts'" "$R"
expect_bash deny  "> a double-quoted path with a quote in the name" "echo x > \"frontend/app/tests/e2e/it's.spec.ts\"" "$R"
expect_bash deny  "cp onto the absolute repo path"            "cp x $R/frontend/app/tests/e2e/a.ts" "$R"
expect_bash deny  "cp onto app/tests/e2e (typed from frontend, between repo root and app root)" "cp x app/tests/e2e/a.spec.ts" "$R"
expect_bash deny  "cp into ./app/tests/e2e/ (typed from frontend)" "cp x ./app/tests/e2e/" "$R"
expect_bash deny  "cp onto a quoted app/tests/e2e path with a space" 'cp x "app/tests/e2e/my file.ts"' "$R"
expect_bash allow "cp onto other/app/tests/e2e (not under the root)" "cp x other/app/tests/e2e/a.ts" "$R"
expect_bash allow "cp onto xapp/tests/e2e (a lookalike root name)" "cp x xapp/tests/e2e/a.ts" "$R"
expect_bash allow "cp onto another component's tests/e2e (backend/pkg/tests/e2e)" "cp x backend/pkg/tests/e2e/a.py" "$R"
expect_bash allow "> another component's tests/e2e, quoted with a space" "echo x > 'backend/pkg/tests/e2e/a b.py'" "$R"
expect_bash allow "cp onto the lookalike tests/e2e-old"       "cp x tests/e2e-old/a.ts" "$R"
expect_bash allow "cp onto /tmp/tests/e2e/a.ts (absolute, not ours, like /tmp/auth.ts)" "cp x /tmp/tests/e2e/a.ts" "$R"
expect_bash allow "cp FROM a quoted protected path (a read)"   'cp "frontend/app/tests/e2e/my file.ts" /tmp/x' "$R"
expect_bash allow "cat a quoted protected path"               'cat "tests/e2e/a b.ts"' "$R"

echo "## a v0.1.3 guard.conf (hand-written directory EREs, no GUARD_APPROVAL_DIRS) keeps working"
O=$(mkrepo)
conf_del "$O" GUARD_APPROVAL_DIRS; conf_del "$O" GUARD_APPROVAL_DIR_ROOTS
conf_set "$O" GUARD_LOCKED_BASENAMES_ERE 'middleware\.ts|auth(\.config)?\.ts|schema\.prisma|models/[A-Za-z0-9_]+\.py|playwright\.config\.[cm]?[jt]s|tests/e2e(/[^[:space:]]*)?([^[:alnum:]_.-]|$)'
conf_set "$O" GUARD_EXTRA_APPROVAL_PATHS_ERE "frontend/app/tests/e2e(/[^[:space:]']*)?([^[:alnum:]_.-]|$)|frontend/app/playwright\.config\.[cm]?[jt]s|\.claude/scripts(/[^[:space:]']*)?([^[:alnum:]_.-]|$)|\.github/workflows(/[^[:space:]']*)?([^[:alnum:]_.-]|$)|\.github/scripts(/[^[:space:]']*)?([^[:alnum:]_.-]|$)"
expect_bash deny  "v0.1.3 conf: sed -i tests/e2e/bypass.ts"   "sed -i '' 's/a/b/' frontend/app/tests/e2e/bypass.ts" "$O"
expect_bash deny  "v0.1.3 conf: cp into frontend/app/tests/e2e/" "cp x frontend/app/tests/e2e/" "$O"
expect_bash deny  "v0.1.3 conf: cp onto tests/e2e/a.spec.ts"  "cp x tests/e2e/a.spec.ts" "$O"
expect_bash deny  "v0.1.3 conf: the old basename still locks backend/pkg/tests/e2e (the key keeps its meaning)" "cp x backend/pkg/tests/e2e/a.py" "$O"
expect_bash deny  "v0.1.3 conf: > .github/workflows/ci.yml"   "echo x > .github/workflows/ci.yml" "$O"
expect_bash deny  "v0.1.3 conf: cp onto a quoted spaced workflow" 'cp x ".github/workflows/a b.yml"' "$O"
expect_bash deny  "v0.1.3 conf: > playwright.config.ts"       "echo x > frontend/app/playwright.config.ts" "$O"
expect_bash allow "v0.1.3 conf: cp onto tests/e2e-old"        "cp x tests/e2e-old/a.ts" "$O"
expect_bash allow "v0.1.3 conf: cat a workflow"               "cat .github/workflows/ci.yml" "$O"

echo "## recursive test deletion, find -exec, xargs rm"
expect_bash deny  "rm -rf a tests/ subdirectory"        "rm -rf backend/apps/python-api/tests/fixtures" "$R"
expect_bash deny  "git rm -r __tests__/"                "git rm -r frontend/app/__tests__/x" "$R"
expect_bash deny  "find -exec rm test files"            "find . -name '*.test.ts' -exec rm {} +" "$R"
expect_bash deny  "xargs rm test files"                 "ls tests/test_a.py | xargs rm" "$R"
expect_bash allow "rm -rf build/"                       "rm -rf build/" "$R"

echo "## theirs: wide pathspecs and strategy options"
mkdir -p "$R/backend"
expect_bash deny  "checkout --theirs ."                 "git checkout --theirs ." "$R"
expect_bash deny  "checkout --theirs -- dir/"           "git checkout --theirs -- backend/" "$R"
expect_bash deny  "checkout --theirs existing dir"      "git checkout --theirs backend" "$R"
expect_bash deny  "checkout --theirs glob"              "git checkout --theirs '*.json'" "$R"
expect_bash deny  "merge -X theirs"                     "git merge -X theirs origin/staging" "$R"
expect_bash deny  "rebase --strategy-option=theirs"     "git rebase --strategy-option=theirs origin/staging" "$R"
expect_bash deny  "pull -Xtheirs"                       "git pull -Xtheirs origin staging" "$R"
expect_bash deny  "cherry-pick --strategy-option theirs" "git cherry-pick --strategy-option theirs abc123" "$R"
expect_bash allow "plain merge of staging"              "git merge origin/staging" "$R"

echo "## existing rules and routine commands"
expect_bash deny  "cat .env"                            "cat frontend/app/.env.local" "$R"
expect_bash allow "cat .env.example"                    "cat frontend/app/.env.example" "$R"
expect_bash allow "git commit"                          "git commit -m 'feat: x'" "$R"
expect_bash allow "git status"                          "git status --short" "$R"

echo "## quoted text is not a command; nested commands are"
expect_bash allow "grep for the denied spellings"       'grep -rnE "git push origin (staging|main)|gh pr merge" .claude/commands' "$R"
expect_bash allow "commit -m naming a denied command"   'git commit -m "docs: never git push origin staging; gh pr merge needs a marker"' "$R"
expect_bash allow "commit body in a cat heredoc"        "$(printf 'git commit -m "$(cat <<%sEOF%s\ngit push origin staging\ngh pr merge 1 --admin\nEOF\n)"' "'" "'")" "$R"
expect_bash deny  "push chained after a heredoc commit" "$(printf 'git commit -m "$(cat <<%sEOF%s\nmsg\nEOF\n)" && git push origin staging' "'" "'")" "$R"
expect_bash allow "quoted > is not a redirect"          'echo "x > frontend/app/middleware.ts"' "$R"
expect_bash allow "grep \"sed -i\" in a locked file"    'grep -n "sed -i" frontend/app/lib/auth.ts' "$R"
expect_bash deny  "push inside \$( ) in double quotes"  'echo "x $(git push origin main) y"' "$R"
expect_bash deny  "bash -c with a push"                 'bash -c "git push origin staging"' "$R"
expect_bash deny  "sh -c with a locked redirect"        "sh -c 'echo x > frontend/app/middleware.ts'" "$R"
expect_bash deny  "if/then push"                        'if true; then git push origin staging; fi' "$R"
BIG=$(head -c 200000 /dev/zero | tr '\0' 'a')
expect_bash deny  "early match in a 200 KB command (no SIGPIPE under pipefail)" "touch .claude/.green-1; echo $BIG" "$R"

echo "## fail closed on bad input; Monitor runs commands too"
run_hook on-pre-bash.sh 'not json {' "$R"; _check deny "unparseable stdin fails closed"
GUARD_NO_JQ=1 run_hook on-pre-bash.sh 'not json {' "$R"; _check deny "unparseable stdin fails closed (jq disabled)"
run_hook on-pre-bash.sh '' "$R"; _check allow "empty stdin still allowed"
mon_json() { jq -cn --arg c "$1" --arg d "$2" '{tool_name:"Monitor",tool_input:{command:$c,description:"x",timeout_ms:60000},cwd:$d}'; }
run_hook on-pre-bash.sh "$(mon_json 'git push origin staging' "$R")" "$R"; _check deny "Monitor: git push origin staging"
run_hook on-pre-bash.sh "$(mon_json 'while true; do gh pr checks 1; sleep 30; done' "$R")" "$R"; _check allow "Monitor: a gh pr checks loop"
grep -q '"matcher": "Bash|Monitor"' "$PLUGIN/hooks/hooks.json"; _record "hooks.json routes Monitor through on-pre-bash.sh" $? "matcher"

echo "## the configuration drives the rules: edited and missing guard.conf"
C=$(mkrepo)
conf_set "$C" GUARD_PROTECTED_BRANCHES 'main'
expect_bash allow "only main protected: push origin staging"        "git push origin staging" "$C"
expect_bash deny  "only main protected: push origin main"           "git push origin main" "$C"
conf_set "$C" GUARD_PROTECTED_BRANCHES 'main staging release'
expect_bash deny  "three protected: push HEAD:release"              "git push origin HEAD:release" "$C"
conf_set "$C" GUARD_RELEASE_TAG_ERE '^(refs/tags/)?v[0-9]+\.[0-9]+\.[0-9]+$'
CM=$(mkrepo main); conf_set "$CM" GUARD_RELEASE_TAG_ERE '^(refs/tags/)?v[0-9]+\.[0-9]+\.[0-9]+$'
expect_bash allow "custom release tags: on main push v1.2.3"        "git push origin v1.2.3" "$CM"
expect_bash deny  "custom release tags: on main push frontend-v0.2.0" "git push origin frontend-v0.2.0" "$CM"
expect_bash deny  "custom release tags: git tag -d v1.2.3"          "git tag -d v1.2.3" "$C"
# A template repository's own series is one more alternative (release_tag.py template mode).
conf_set "$CM" GUARD_RELEASE_TAG_ERE '^(refs/tags/)?(frontend|backend|template)-v[0-9A-Za-z._-]*$'
expect_bash allow "third series: on main push template-v0.2.0"      "git push origin template-v0.2.0" "$CM"
expect_bash deny  "third series: git tag -d template-v0.1.0"        "git tag -d template-v0.1.0" "$CM"
expect_bash deny  "third series: push -f template-v0.2.0"           "git push -f origin template-v0.2.0" "$CM"
conf_set "$C" GUARD_LOCKED_PATHS_ERE 'src/core/secrets\.py'
conf_set "$C" GUARD_LOCKED_BASENAMES_ERE 'secrets\.py'
expect_bash deny  "custom locked path: > src/core/secrets.py"       "echo x > src/core/secrets.py" "$C"
expect_bash deny  "custom locked bare name: sed -i secrets.py"      "sed -i '' s/a/b/ secrets.py" "$C"
expect_bash allow "custom locked list: auth.ts is now ordinary"     "sed -i '' 's/a/b/' frontend/app/lib/auth.ts" "$C"
expect_bash deny  "custom locked list: guard.conf is still a guard" "echo x >> .claude/guard.conf" "$C"
conf_del "$C" GUARD_LOCKED_BASENAMES_ERE
expect_bash allow "no bare names configured: sed -i secrets.py (unknown cwd) passes" "sed -i '' s/a/b/ secrets.py" "$C"
expect_bash deny  "no bare names configured: the repo-relative path still denies"    "sed -i '' s/a/b/ src/core/secrets.py" "$C"
conf_set "$C" GUARD_EXTRA_APPROVAL_PATHS_ERE 'scripts/release/[A-Za-z_]+\.py'
expect_bash deny  "GUARD_EXTRA_APPROVAL_PATHS_ERE: > scripts/release/tag.py" "echo x > scripts/release/tag.py" "$C"
conf_set "$C" GUARD_APPROVAL_DIRS './.claude/scripts/ services/web/e2e ops/deploy+keys'
conf_set "$C" GUARD_APPROVAL_DIR_ROOTS 'services/web/'
expect_bash deny  "GUARD_APPROVAL_DIRS: > .claude/scripts/x.sh"         "echo x > .claude/scripts/x.sh" "$C"
expect_bash deny  "GUARD_APPROVAL_DIRS: cp onto the directory itself"    "cp x .claude/scripts" "$C"
expect_bash deny  "GUARD_APPROVAL_DIRS: a dir with ERE characters, literal" "cp x ops/deploy+keys/a" "$C"
expect_bash allow "GUARD_APPROVAL_DIRS: ops/deployykeys is not ops/deploy+keys" "cp x ops/deployykeys/a" "$C"
expect_bash allow "GUARD_APPROVAL_DIRS: the sibling .claude/scripts_old" "cp x .claude/scripts_old/x.sh" "$C"
expect_bash deny  "GUARD_APPROVAL_DIR_ROOTS: e2e/a.ts typed inside services/web" "cp x e2e/a.ts" "$C"
expect_bash deny  "GUARD_APPROVAL_DIR_ROOTS: ./e2e quoted with a space"  "cp x './e2e/a b.ts'" "$C"
expect_bash allow "GUARD_APPROVAL_DIR_ROOTS: another dir's e2e (lib/e2e/a.ts)" "cp x lib/e2e/a.ts" "$C"
expect_bash deny  "GUARD_APPROVAL_DIR_ROOTS: web/e2e/a.ts typed inside services (two-level root)" "cp x web/e2e/a.ts" "$C"
expect_bash allow "GUARD_APPROVAL_DIR_ROOTS: x/web/e2e/a.ts is not under the root" "cp x x/web/e2e/a.ts" "$C"
expect_bash allow "GUARD_APPROVAL_DIR_ROOTS: no root-relative form for a dir outside every root" "cp x scripts/x.sh" "$C"
N=$(mkrepo feat/root/story-99-1-noconf none)
expect_bash deny  "no guard.conf: push origin main (default protected)"   "git push origin main" "$N"
expect_bash allow "no guard.conf: push origin staging (not protected)"    "git push origin staging" "$N"
expect_bash allow "no guard.conf: no locked core files"                   "sed -i '' 's/a/b/' frontend/app/lib/auth.ts" "$N"
expect_bash deny  "no guard.conf: guard.conf itself is still a guard"     "echo x > .claude/guard.conf" "$N"
expect_bash deny  "no guard.conf: settings.json is still a guard"         "echo x > .claude/settings.json" "$N"
expect_bash deny  "no guard.conf: the plugin files are still guards"      "echo x >> $HOOKS/on-stop.sh" "$N"
expect_bash deny  "no guard.conf: markers still denied"                   "touch .claude/.green-1" "$N"
expect_bash deny  "no guard.conf: merge still needs a marker"             "gh pr merge 42 --merge $MH" "$N"
NM=$(mkrepo main none)
expect_bash deny  "no guard.conf: no release tag pattern, so no push from main at all" "git push origin v1.0.0" "$NM"
expect_bash allow "no guard.conf: feature PR against main (no integration branch)"    "gh pr create --base main --title t --body b" "$N"

echo "## /dev-brain:promote-lesson: a throwaway dev-brain clone nested in the consumer checkout"
# The lesson PR (/dev-brain:save Step 11a or by hand, after the user's yes) clones dev-brain under the consumer's
# top level, pushes a lesson/... branch with git -C, and opens the PR with the Bash call's
# working directory INSIDE the clone: the hook judges that cwd, and the clone has no guard.conf.
LC=$(mkrepo lesson/app-2026-12-03-quote-globs none)
LN="$R/.dev-brain-promote.test"
mv "$LC" "$LN"
expect_bash allow "lesson clone: push -u origin HEAD with -C from the consumer's feature checkout" "git -C $LN push -u origin HEAD" "$R"
expect_bash allow "lesson clone: push -u origin HEAD with -C from the consumer's staging checkout" "git -C $LN push -u origin HEAD" "$S"
expect_bash deny  "lesson clone: a push to main is still a protected target"          "git -C $LN push origin HEAD:main" "$R"
expect_bash allow "lesson clone: gh pr create --repo <slug> --head lesson/... --base main with the cwd inside the clone" "gh pr create --repo o/dev-brain --head lesson/app-2026-12-03-quote-globs --base main --title t --body-file b.md" "$LN"
expect_bash deny  "lesson clone: the same gh pr create typed from the consumer checkout (cd in the command does not move the cwd)" "cd $LN && gh pr create --base main --title t --body-file b.md" "$R"
expect_bash deny  "lesson clone: --repo does not lift the consumer's base rule (the cwd decides)" "gh pr create --repo o/dev-brain --head lesson/x --base main --title t --body-file b.md" "$R"
expect_bash allow "lesson clone: gh pr create --base staging (lesson PRs go to dev-brain's staging) with the cwd inside the clone" "gh pr create --repo o/dev-brain --head lesson/app-2026-12-03-quote-globs --base staging --title t --body-file b.md" "$LN"

echo "## /dev-brain:promote-lesson: auto-merge of the lesson PR it just opened, and nothing else"
# After the lesson PR into dev-brain's staging opens, the command re-reads it and turns on
# auto-merge (a merge commit) bound to the pushed head; GitHub's required "Lesson gate" check
# merges it. Allowed without a GREEN marker only from the throwaway clone (.dev-brain-promote.*,
# no guard.conf, on the lesson/... branch, origin on github.com equal to --repo), with exactly
# --auto --merge --repo <slug> --match-head-commit <the clone's HEAD>, and the live PR reads base
# staging, head that branch at that SHA, not cross-repository.
LA0=$(mkrepo lesson/app-2026-12-09-quote-globs none)
LA="$R/.dev-brain-promote.auto1"
mv "$LA0" "$LA"
g -C "$LA" remote add origin https://github.com/o/dev-brain.git
LSHA=$(g -C "$LA" rev-parse HEAD)
AM="gh pr merge 77 --repo o/dev-brain --auto --merge --match-head-commit $LSHA"
lesson_pr() { printf '%s\n' "$1" > "$GH_STUB_DIR/lesson_pr"; }
lesson_pr "staging lesson/app-2026-12-09-quote-globs $LSHA false"
expect_bash allow "lesson auto-merge: the exact form, cwd in the clone, the live PR matches" "$AM" "$LA"
expect_bash allow "lesson auto-merge: behind the command's own re-read (the line in promote-lesson.md)" \
  "[ \"\$(git rev-parse --show-toplevel)\" = \"$LA\" ] && [[ \"\$(git -C $LA remote get-url origin)\" =~ ^(https://github\\.com/|git@github\\.com:|ssh://git@github\\.com/)o/dev-brain(\\.git)?\$ ]] && [[ \"\$(git -C $LA branch --show-current)\" == lesson/* ]] && [ \"\$(git rev-parse HEAD)\" = \"$LSHA\" ] && [ \"\$(gh pr view 77 --repo o/dev-brain --json baseRefName,headRefName,headRefOid,isCrossRepository --jq '[.baseRefName, .headRefName, .headRefOid, (.isCrossRepository | tostring)] | join(\" \")')\" = \"staging lesson/app-2026-12-09-quote-globs $LSHA false\" ] && $AM" "$LA"
expect_bash allow "lesson auto-merge: flags in another order, --repo= and --match-head-commit=" "gh pr merge 77 --merge --match-head-commit=$LSHA --auto --repo=o/dev-brain" "$LA"
expect_bash deny  "lesson auto-merge: typed from the consumer checkout"          "$AM" "$R"
expect_bash deny  "lesson auto-merge: cd into the clone inside the command"       "cd $LA && $AM" "$R"
expect_bash deny  "lesson auto-merge: without --auto (a direct merge)"           "gh pr merge 77 --repo o/dev-brain --merge --match-head-commit $LSHA" "$LA"
expect_bash deny  "lesson auto-merge: --squash"                                  "gh pr merge 77 --repo o/dev-brain --auto --squash --match-head-commit $LSHA" "$LA"
expect_bash deny  "lesson auto-merge: --rebase instead of --merge"               "gh pr merge 77 --repo o/dev-brain --auto --rebase --match-head-commit $LSHA" "$LA"
expect_bash deny  "lesson auto-merge: --admin"                                   "$AM --admin" "$LA"
expect_bash deny  "lesson auto-merge: an extra flag (--delete-branch)"           "$AM --delete-branch" "$LA"
expect_bash deny  "lesson auto-merge: an extra flag (--body)"                    "$AM --body x" "$LA"
expect_bash deny  "lesson auto-merge: without --match-head-commit"               "gh pr merge 77 --repo o/dev-brain --auto --merge" "$LA"
expect_bash deny  "lesson auto-merge: --match-head-commit is not the clone's HEAD" "gh pr merge 77 --repo o/dev-brain --auto --merge --match-head-commit $SHA" "$LA"
expect_bash deny  "lesson auto-merge: no --repo (gh would pick the repository itself)" "gh pr merge 77 --auto --merge --match-head-commit $LSHA" "$LA"
expect_bash deny  "lesson auto-merge: global -R instead of --repo"               "gh -R o/dev-brain pr merge 77 --auto --merge --match-head-commit $LSHA" "$LA"
expect_bash deny  "lesson auto-merge: --repo is not the clone's origin"          "gh pr merge 77 --repo o/other --auto --merge --match-head-commit $LSHA" "$LA"
expect_bash deny  "lesson auto-merge: by branch name, not number"                "gh pr merge lesson/app-2026-12-09-quote-globs --repo o/dev-brain --auto --merge --match-head-commit $LSHA" "$LA"
expect_bash deny  "lesson auto-merge: two PR arguments"                          "gh pr merge 77 78 --repo o/dev-brain --auto --merge --match-head-commit $LSHA" "$LA"
lesson_pr "main lesson/app-2026-12-09-quote-globs $LSHA false"
expect_bash deny  "lesson auto-merge: the live PR's base is main"                "$AM" "$LA"
lesson_pr "staging lesson/other $LSHA false"
expect_bash deny  "lesson auto-merge: the live PR's head is another branch"      "$AM" "$LA"
lesson_pr "staging lesson/app-2026-12-09-quote-globs $SHA false"
expect_bash deny  "lesson auto-merge: the live PR's head moved"                  "$AM" "$LA"
lesson_pr "staging lesson/app-2026-12-09-quote-globs $LSHA true"
expect_bash deny  "lesson auto-merge: the live PR comes from a fork"             "$AM" "$LA"
rm -f "$GH_STUB_DIR/lesson_pr"
expect_bash deny  "lesson auto-merge: the PR could not be read"                  "$AM" "$LA"
lesson_pr "staging lesson/app-2026-12-09-quote-globs $LSHA false"
expect_bash deny  "lesson auto-merge: a GraphQL enablePullRequestAutoMerge from the clone" \
  "gh api graphql -f query='mutation { enablePullRequestAutoMerge(input: {pullRequestId: \"x\"}) { clientMutationId } }'" "$LA"
# The same form anywhere else is an ordinary merge: a GREEN marker is required.
LB0=$(mkrepo lesson/app-2026-12-09-quote-globs none)
LB="$R/not-a-promote-clone"
mv "$LB0" "$LB"
g -C "$LB" remote add origin https://github.com/o/dev-brain.git
LBSHA=$(g -C "$LB" rev-parse HEAD)
lesson_pr "staging lesson/app-2026-12-09-quote-globs $LBSHA false"
expect_bash deny  "lesson auto-merge: a lesson/... checkout not named .dev-brain-promote.*" "gh pr merge 77 --repo o/dev-brain --auto --merge --match-head-commit $LBSHA" "$LB"
LG0=$(mkrepo lesson/app-2026-12-09-quote-globs)
LG="$R/.dev-brain-promote.auto2"
mv "$LG0" "$LG"
g -C "$LG" remote add origin https://github.com/o/dev-brain.git
LGSHA=$(g -C "$LG" rev-parse HEAD)
lesson_pr "staging lesson/app-2026-12-09-quote-globs $LGSHA false"
expect_bash deny  "lesson auto-merge: the checkout has a guard.conf (a consumer, not the clone)" "gh pr merge 77 --repo o/dev-brain --auto --merge --match-head-commit $LGSHA" "$LG"
lesson_pr "staging lesson/app-2026-12-09-quote-globs $LSHA false"
g -C "$LA" remote set-url origin https://evilgithub.com/o/dev-brain.git
expect_bash deny  "lesson auto-merge: origin is not on github.com"               "$AM" "$LA"
g -C "$LA" remote set-url origin https://github.com/o/dev-brain.git
g -C "$LA" checkout -q -b feat/not-a-lesson
lesson_pr "staging feat/not-a-lesson $LSHA false"
expect_bash deny  "lesson auto-merge: the clone is not on a lesson/... branch"   "gh pr merge 77 --repo o/dev-brain --auto --merge --match-head-commit $LSHA" "$LA"
g -C "$LA" checkout -q lesson/app-2026-12-09-quote-globs
lesson_pr "staging lesson/app-2026-12-09-quote-globs $LSHA false"
expect_bash allow "lesson auto-merge: back on the lesson branch, allowed again (the cases above changed one thing each)" "$AM" "$LA"
rm -f "$GH_STUB_DIR/lesson_pr"

summary
