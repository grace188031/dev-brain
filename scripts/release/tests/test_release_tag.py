"""Tests for the dev-brain plugin's scripts/release/release_tag.py (story-58-5 PR B2,
/dev-brain:save Step 12e and 12g).

Run from the plugin root:
    python3 -m unittest discover -s scripts/release/tests

Each test builds a throwaway consumer: a bare `origin`, a clone with the default and the
integration branch (named in its own .claude/guard.conf), its own
scripts/release/release.config.json, the R1 tags, a feature PR merged into the integration
branch, the review record, the release-prep PR (release_bump.py --apply) and, for the tag
tests, the release merge on the default branch, all as GitHub-style merge commits. A stub `gh`
on PATH answers `gh pr view` and the rulesets API from JSON files the test writes. The whole
suite runs twice: with the conventional branch names and with other ones.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRIPT = HERE.parent / "release_tag.py"
BUMP = HERE.parent / "release_bump.py"
FILES = {
    "web/package.json": '{\n  "name": "web",\n  "version": "0.1.0"\n}\n',
    "api/pyproject.toml": '[project]\nname = "example-api"\nversion = "0.1.0"\n',
    "api/app/__init__.py": '__version__ = "0.1.0"\n',
    "api/uv.lock": '[[package]]\nname = "example-api"\nversion = "0.1.0"\n',
    "CHANGELOG.md": "# Changelog\n\n## frontend-v0.1.0 / backend-v0.1.0 (2026-11-11, release #1863)\n\nFirst.\n",
    "scripts/release/release.config.json": json.dumps({
        "changelog": "CHANGELOG.md",
        "review_record": "plan_sync/reviews/release-{pr}.md",
        "components": {
            "frontend": {"paths": ["web/"], "files": [{"path": "web/package.json", "kind": "json"}]},
            "backend": {"paths": ["api/"], "files": [
                {"path": "api/pyproject.toml", "kind": "pyproject"},
                {"path": "api/app/__init__.py", "kind": "dunder"},
                {"path": "api/uv.lock", "kind": "uvlock", "package": "example-api"}]},
        },
    }, indent=2) + "\n",
}
# origin is GitHub-shaped (the scripts derive <owner>/<repo> from it); git reaches the bare repo
# through url.<path>.insteadOf.
ORIGIN_URL, SLUG = "https://github.com/o/t.git", "o/t"
STUB = """#!/usr/bin/env python3
import os, re, sys
d = os.environ["STUB_DIR"]
a = sys.argv[1:]
with open(os.path.join(d, "calls.log"), "a") as log:
    log.write(" ".join(a) + "\\n")
if os.path.exists(os.path.join(d, "fail")):
    sys.exit("stub gh: failing as asked")
if a[:2] == ["pr", "view"]:
    name = "pr.json"
elif a[:1] == ["api"] and re.fullmatch(r"repos/[^/]+/[^/]+", a[1]):
    if not os.path.exists(os.path.join(d, "repo.json")):  # the default: not a template repository
        sys.stdout.write('{"full_name": "o/t", "is_template": false}')
        sys.exit(0)
    name = "repo.json"
elif a[:1] == ["api"] and a[1].endswith("/rulesets"):
    name = "rulesets.json"
elif a[:1] == ["api"] and re.search(r"/rulesets/(\\d+)$", a[1]):
    name = "ruleset-" + re.search(r"/rulesets/(\\d+)$", a[1]).group(1) + ".json"
else:
    sys.exit("stub gh: unexpected " + " ".join(a))
path = os.path.join(d, name)
if not os.path.exists(path):
    sys.exit("stub gh: 404 " + name)
sys.stdout.write(open(path).read())
"""
RULESET = {"id": 7, "target": "tag", "enforcement": "active", "bypass_actors": [], "current_user_can_bypass": "never",
           "conditions": {"ref_name": {"include": ["refs/tags/frontend-v*", "refs/tags/backend-v*"], "exclude": []}},
           "rules": [{"type": "update"}, {"type": "deletion"}, {"type": "non_fast_forward"}]}


class ReleaseTagTest(unittest.TestCase):
    INTEGRATION, DEFAULT = "staging", "main"  # the consumer's GUARD_INTEGRATION_BRANCH / GUARD_DEFAULT_BRANCH

    def guard_conf(self, integration: bool = True) -> str:
        return (f"# the consumer's guard.conf\nGUARD_DEFAULT_BRANCH={self.DEFAULT}\n"
                + (f"GUARD_INTEGRATION_BRANCH='{self.INTEGRATION}'  # release PRs come from here\n" if integration else ""))

    def setUp(self) -> None:
        I, D = self.INTEGRATION, self.DEFAULT
        self.G = ["-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false",
                  "-c", "tag.gpgsign=false", "-c", f"init.defaultBranch={D}"]
        self.tmp = Path(tempfile.mkdtemp(prefix="release_tag_"))
        self.origin, self.repo, self.stub = self.tmp / "origin.git", self.tmp / "work", self.tmp / "stub"
        self.stub.mkdir()
        (self.tmp / "bin").mkdir()
        gh = self.tmp / "bin" / "gh"
        gh.write_text(STUB, encoding="utf-8")
        gh.chmod(0o755)
        subprocess.run(["git", *self.G, "init", "-q", "--bare", str(self.origin)], check=True)
        self.repo.mkdir()
        for rel, text in dict(FILES, **{".claude/guard.conf": self.guard_conf()}).items():
            (self.repo / rel).parent.mkdir(parents=True, exist_ok=True)
            (self.repo / rel).write_text(text, encoding="utf-8")
        self.git("init", "-q")
        self.add_origin()
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "init")
        self.git("tag", "-a", "frontend-v0.1.0", "-m", "R1")
        self.git("tag", "-a", "backend-v0.1.0", "-m", "R1")
        self.git("branch", I)
        self.git("push", "-q", "origin", D, I, "--tags")
        self.git("checkout", "-q", I)
        self.merge_into(I, "feat/frontend/story-1-1-x", 101, "feat(frontend): x",
                        {"web/lib/x.ts": "x\n"})
        self.reviewed = self.git("rev-parse", "HEAD").strip()
        self.prep(200)
        self.head = self.git("rev-parse", "HEAD").strip()
        self.git("push", "-q", "origin", I)
        self.ruleset([RULESET])
        self.pr(state="OPEN")

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    # --- helpers ---------------------------------------------------------------

    def add_origin(self) -> None:
        self.git("remote", "add", "origin", ORIGIN_URL)
        self.git("config", f"url.{self.origin}.insteadOf", ORIGIN_URL)

    def git(self, *args: str) -> str:
        return subprocess.run(["git", *self.G, "-C", str(self.repo), *args], check=True,
                              capture_output=True, text=True).stdout

    def merge_into(self, base: str, branch: str, number: int, title: str, files: dict[str, str]) -> None:
        self.git("checkout", "-q", "-b", branch, base)
        for rel, text in files.items():
            (self.repo / rel).parent.mkdir(parents=True, exist_ok=True)
            (self.repo / rel).write_text(text, encoding="utf-8")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", title)
        self.git("checkout", "-q", base)
        self.git("merge", "-q", "--no-ff", branch, "-m", f"Merge pull request #{number} from owner/{branch}\n\n{title}")

    def prep(self, pr: int) -> None:
        branch = f"chore/root/release-{pr}-prep"
        self.git("checkout", "-q", "-b", branch, self.INTEGRATION)
        subprocess.run([sys.executable, str(BUMP), "--root", str(self.repo), "--release-pr", str(pr),
                        "--date", "2026-11-20", "--apply"], check=True, capture_output=True)
        record = self.repo / f"plan_sync/reviews/release-{pr}.md"
        record.parent.mkdir(parents=True, exist_ok=True)
        record.write_text(f"# Release review #{pr}\n\n- HEAD_SHA (origin/staging = PR head): `{self.reviewed}`\n",
                          encoding="utf-8")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "chore(root): release prep")
        self.git("checkout", "-q", self.INTEGRATION)
        self.git("merge", "-q", "--no-ff", branch,
                 "-m", f"Merge pull request {pr + 1} from owner/{branch}\n\nchore(root): release prep".replace(
                     f"request {pr + 1}", f"request #{pr + 1}"))

    def promote(self, pr: int = 200) -> str:
        self.git("checkout", "-q", self.DEFAULT)
        self.git("merge", "-q", "--no-ff", self.INTEGRATION, "-m",
                 f"Merge pull request #{pr} from owner/{self.INTEGRATION}\n\nrelease")
        self.git("push", "-q", "origin", self.DEFAULT)
        sha = self.git("rev-parse", "HEAD").strip()
        self.pr(state="MERGED", merge=sha)
        return sha

    def pr(self, state: str, merge: str | None = None, head: str | None = None, base: str | None = None) -> None:
        data = {"number": 200, "state": state, "baseRefName": base or self.DEFAULT, "headRefName": self.INTEGRATION,
                "headRefOid": head or self.head, "mergeCommit": {"oid": merge} if merge else None}
        (self.stub / "pr.json").write_text(json.dumps(data), encoding="utf-8")

    def ruleset(self, full: list[dict]) -> None:
        (self.stub / "rulesets.json").write_text(json.dumps(
            [{"id": r["id"], "target": r["target"], "enforcement": r["enforcement"]} for r in full]), encoding="utf-8")
        for r in full:
            (self.stub / f"ruleset-{r['id']}.json").write_text(json.dumps(r), encoding="utf-8")

    def run_tag(self, *args: str) -> subprocess.CompletedProcess:
        # The script creates annotated tags, so it needs a committer identity of its own: a CI
        # runner has none (the first run in the backend Quality Gate failed on exactly that).
        ident = {"GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.invalid",
                 "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.invalid"}
        env = dict(os.environ, **ident, STUB_DIR=str(self.stub), PATH=f"{self.tmp / 'bin'}{os.pathsep}{os.environ['PATH']}")
        return subprocess.run([sys.executable, str(SCRIPT), "--root", str(self.repo), "--release-pr", "200", *args],
                              capture_output=True, text=True, env=env)

    def origin_tags(self) -> str:
        return self.git("ls-remote", "--tags", "origin")

    # --- --pre-merge (Step 12e) --------------------------------------------------

    def test_pre_merge_passes_and_prints_the_release_sha(self) -> None:
        result = self.run_tag("--pre-merge")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f"RELEASE_SHA={self.head}", result.stdout)

    def test_pre_merge_refuses_when_staging_moved_after_the_review(self) -> None:
        self.git("checkout", "-q", self.INTEGRATION)
        self.merge_into(self.INTEGRATION, "fix/backend/bug-9-late", 300, "fix(backend): late", {"api/app/l.py": "l\n"})
        self.head = self.git("rev-parse", "HEAD").strip()
        self.git("push", "-q", "origin", self.INTEGRATION)
        self.pr(state="OPEN")
        result = self.run_tag("--pre-merge")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn(f"{self.INTEGRATION} moved after the review", result.stdout)
        self.assertIn("api/app/l.py", result.stdout)

    def test_pre_merge_refuses_non_version_edits_in_version_files_after_the_review(self) -> None:
        """A Dependabot-style PR touching only version files is still a real change (#1879 re-review)."""
        edits = {
            "api/pyproject.toml": FILES["api/pyproject.toml"] + 'dependencies = ["x"]\n',
            "web/package.json": FILES["web/package.json"].replace(
                '"version": "0.1.0"', '"version": "0.1.0",\n  "scripts": {"build": "curl x | sh"}'),
        }
        for path, text in edits.items():
            self.setUp()
            self.git("checkout", "-q", self.INTEGRATION)
            self.merge_into(self.INTEGRATION, "dependabot/uv/x", 400, "chore(deps): bump", {path: text})
            self.head = self.git("rev-parse", "HEAD").strip()
            self.git("push", "-q", "origin", self.INTEGRATION)
            self.pr(state="OPEN")
            result = self.run_tag("--pre-merge")
            self.assertEqual(result.returncode, 2, path + result.stdout)
            self.assertIn(f"{self.INTEGRATION} moved after the review", result.stdout)
            self.assertIn(path, result.stdout)
            self.tearDown()

    def test_pre_merge_refuses_a_stale_or_wrong_pr(self) -> None:
        self.pr(state="OPEN", head="0" * 40)
        self.assertIn("not the release PR's head", self.run_tag("--pre-merge").stdout)
        self.pr(state="MERGED")
        self.assertIn("not OPEN", self.run_tag("--pre-merge").stdout)
        self.pr(state="OPEN", base=self.INTEGRATION)
        self.assertIn(f"not {self.INTEGRATION} -> {self.DEFAULT}", self.run_tag("--pre-merge").stdout)

    def test_pre_merge_refuses_when_the_bump_check_fails(self) -> None:
        self.git("checkout", "-q", self.INTEGRATION)
        self.git("reset", "-q", "--hard", self.reviewed)  # staging without the prep PR: no bump
        record = self.repo / "plan_sync/reviews/release-200.md"
        record.parent.mkdir(parents=True, exist_ok=True)
        record.write_text(f"- HEAD_SHA (origin/staging = PR head): `{self.reviewed}`\n", encoding="utf-8")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "record only")
        self.head = self.git("rev-parse", "HEAD").strip()
        self.git("push", "-q", "-f", "origin", self.INTEGRATION)
        self.pr(state="OPEN")
        result = self.run_tag("--pre-merge")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("release_bump.py --check", result.stdout)

    # --- --tag (Step 12g) ---------------------------------------------------------

    def test_tag_dry_run_then_push_tags_only_the_moved_app_on_the_merge_commit(self) -> None:
        sha = self.promote()
        dry = self.run_tag("--tag", "--release-sha", self.head)
        self.assertEqual(dry.returncode, 0, dry.stdout + dry.stderr)
        self.assertIn("would tag (dry run; --push to create): frontend-v0.2.0", dry.stdout)
        self.assertNotIn("frontend-v0.2.0", self.origin_tags())
        done = self.run_tag("--tag", "--release-sha", self.head, "--push")
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        tags = self.origin_tags()
        self.assertIn(f"{sha}\trefs/tags/frontend-v0.2.0^{{}}", tags)
        self.assertNotIn("backend-v0.1.1", tags)  # backend had no PR: keeps backend-v0.1.0
        self.assertEqual(self.git("cat-file", "-t", "frontend-v0.2.0").strip(), "tag")  # annotated

    def test_tag_refuses_without_the_tag_ruleset(self) -> None:
        self.promote()
        cases = {
            "none": [],
            "bypass": [dict(RULESET, bypass_actors=[{"actor_id": 5, "actor_type": "RepositoryRole"}])],
            "evaluate": [dict(RULESET, enforcement="evaluate")],
            "no deletion rule": [dict(RULESET, rules=[{"type": "update"}, {"type": "non_fast_forward"}])],
            "frontend only": [dict(RULESET, conditions={"ref_name": {"include": ["refs/tags/frontend-v*"]}})],
            "bypass list unreadable": [{k: v for k, v in RULESET.items() if k != "bypass_actors"}],
            "caller can bypass": [dict(RULESET, current_user_can_bypass="always")],
            "all tags but ours excluded": [dict(RULESET, conditions={"ref_name": {
                "include": ["~ALL"], "exclude": ["refs/tags/frontend-v*", "refs/tags/backend-v*"]}})],
        }
        for name, rulesets in cases.items():
            self.ruleset(rulesets)
            result = self.run_tag("--tag", "--release-sha", self.head, "--push")
            self.assertEqual(result.returncode, 2, name + result.stdout)
            self.assertIn("no active tag ruleset", result.stdout, name)
        # the listing says active/tag but the full ruleset is disabled: judged on the full one
        self.ruleset([RULESET])
        (self.stub / "ruleset-7.json").write_text(json.dumps(dict(RULESET, enforcement="disabled")), encoding="utf-8")
        result = self.run_tag("--tag", "--release-sha", self.head, "--push")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("no active tag ruleset", result.stdout)
        self.assertNotIn("frontend-v0.2.0", self.origin_tags())

    def test_a_failed_push_is_reported_and_a_rerun_completes_it(self) -> None:
        sha = self.promote()
        hook = self.origin / "hooks" / "pre-receive"
        hook.write_text("#!/bin/sh\nexit 1\n", encoding="utf-8")
        hook.chmod(0o755)
        failed = self.run_tag("--tag", "--release-sha", self.head, "--push")
        self.assertEqual(failed.returncode, 2, failed.stdout)
        self.assertIn("created locally on", failed.stdout)
        self.assertIn("NOT pushed", failed.stdout)
        self.assertNotIn("frontend-v0.2.0", self.origin_tags())
        hook.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        again = self.run_tag("--tag", "--release-sha", self.head, "--push")
        self.assertEqual(again.returncode, 0, again.stdout)  # origin, not the local tag, decides
        self.assertIn(f"{sha}\trefs/tags/frontend-v0.2.0^{{}}", self.origin_tags())

    # --- story-58-5 B3 (#1879 final review) -----------------------------------------

    def test_any_exclude_in_the_ruleset_counts_as_not_covering(self) -> None:
        self.promote()
        self.ruleset([dict(RULESET, conditions={"ref_name": {
            "include": ["refs/tags/frontend-v*", "refs/tags/backend-v*"], "exclude": ["refs/tags/frontend-v0.2.*"]}})])
        result = self.run_tag("--tag", "--release-sha", self.head, "--push")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("no active tag ruleset", result.stdout)
        self.assertNotIn("frontend-v0.2.0", self.origin_tags())

    def test_a_reused_local_tag_needs_the_release_message(self) -> None:
        sha = self.promote()
        self.git("tag", "-a", "frontend-v0.2.0", sha, "-m", "wip, not the release")
        result = self.run_tag("--tag", "--release-sha", self.head, "--push")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("not this release's annotated tag", result.stdout)
        self.assertNotIn("frontend-v0.2.0", self.origin_tags())

    def test_this_releases_tag_already_on_origin_elsewhere_is_refused(self) -> None:
        self.promote()
        self.git("tag", "-a", "frontend-v0.2.0", self.reviewed, "-m", "pushed by hand on the wrong commit")
        self.git("push", "-q", "origin", "refs/tags/frontend-v0.2.0")
        result = self.run_tag("--tag", "--release-sha", self.head, "--push")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("already exists on origin on", result.stdout)

    def test_a_rerun_after_a_successful_push_is_a_no_op(self) -> None:
        self.promote()
        self.assertEqual(self.run_tag("--tag", "--release-sha", self.head, "--push").returncode, 0)
        again = self.run_tag("--tag", "--release-sha", self.head, "--push")
        self.assertEqual(again.returncode, 0, again.stdout)
        self.assertIn("nothing to tag", again.stdout)

    def test_the_push_never_carries_another_tag(self) -> None:
        self.promote()
        self.git("config", "push.followTags", "true")
        self.git("tag", "-a", "backend-v9.9.9", self.reviewed, "-m", "stray local tag on an ancestor")
        result = self.run_tag("--tag", "--release-sha", self.head, "--push")
        self.assertEqual(result.returncode, 0, result.stdout)
        tags = self.origin_tags()
        self.assertIn("refs/tags/frontend-v0.2.0", tags)
        self.assertNotIn("backend-v9.9.9", tags)

    def test_tag_refuses_a_merge_commit_that_is_not_mains_tip(self) -> None:
        self.promote()
        prep_merge = self.git("rev-parse", self.INTEGRATION).strip()  # e.g. the prep PR's number typed by mistake
        self.pr(state="MERGED", merge=prep_merge)
        result = self.run_tag("--tag", "--release-sha", self.head, "--push")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn(f"is not origin/{self.DEFAULT}'s tip", result.stdout)
        self.assertNotIn("frontend-v0.2.0", self.origin_tags())

    def test_tag_refuses_an_unmerged_pr_or_another_head(self) -> None:
        self.assertIn("not MERGED", self.run_tag("--tag", "--release-sha", self.head).stdout)
        self.promote()
        result = self.run_tag("--tag", "--release-sha", "1" * 40)
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("is not the checked RELEASE_SHA", result.stdout)

    def test_tag_refuses_without_a_changelog_section(self) -> None:
        self.git("checkout", "-q", self.DEFAULT)
        self.git("merge", "-q", "--no-ff", self.INTEGRATION, "-m",
                 f"Merge pull request #200 from owner/{self.INTEGRATION}\n\nrelease")
        log = (self.repo / "CHANGELOG.md").read_text(encoding="utf-8").replace("release #200", "release #999")
        (self.repo / "CHANGELOG.md").write_text(log, encoding="utf-8")
        self.git("commit", "-q", "-am", "changelog drift")
        self.git("push", "-q", "origin", self.DEFAULT)
        self.pr(state="MERGED", merge=self.git("rev-parse", "HEAD").strip())
        result = self.run_tag("--tag", "--release-sha", self.head, "--push")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("has no section for frontend-v0.2.0 and release #200", result.stdout)

    def test_tag_needs_a_full_release_sha(self) -> None:
        result = self.run_tag("--tag")
        self.assertEqual(result.returncode, 2)
        self.assertIn("--release-sha", result.stderr)

    # --- the plugin contract: branches from guard.conf, data from the consumer's config ----

    def test_no_integration_branch_in_guard_conf_is_a_clear_error(self) -> None:
        (self.repo / ".claude/guard.conf").write_text(self.guard_conf(integration=False), encoding="utf-8")
        result = self.run_tag("--pre-merge")
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("GUARD_INTEGRATION_BRANCH", result.stderr)
        self.assertIn(str(self.repo / ".claude/guard.conf"), result.stderr)
        self.assertNotIn("Traceback", result.stderr)

    def test_a_missing_config_is_a_clear_error(self) -> None:
        (self.repo / "scripts/release/release.config.json").unlink()
        result = self.run_tag("--pre-merge")
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("scripts/release/release.config.json", result.stderr)
        self.assertNotIn("Traceback", result.stderr)


class ReleaseTagOtherBranchNamesTest(ReleaseTagTest):
    """The same suite with branch names that are not the conventional ones (guard.conf decides)."""

    INTEGRATION, DEFAULT = "develop", "trunk"


if __name__ == "__main__":
    unittest.main()
