"""Tests for release_tag.py's template mode (a config with a `template` key: a GitHub template
repository tags only its own `<series>-vX.Y.Z`) and for `--tag --past` (a release that was not
tagged when it merged), in both modes.

Run from the plugin root:
    python3 -m unittest discover -s scripts/release/tests

The fixtures follow test_release_tag.py: a bare `origin`, a clone with the integration and the
default branch named in its own .claude/guard.conf, GitHub-style merge commits, and a stub `gh`
that answers from JSON files the test writes (here also `gh api repos/{owner}/{repo}`, which
template mode reads for `is_template`) and logs every call.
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
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))
import release_tag  # noqa: E402
import test_release_tag as base  # noqa: E402  (a module, not its classes: their tests run once, there)

TEMPLATE = {"series": "template", "version_file": "TEMPLATE_VERSION", "changelog": "TEMPLATE_CHANGELOG.md"}
FILES = dict(base.FILES, **{
    "TEMPLATE_VERSION": "0.1.0\n",
    "TEMPLATE_CHANGELOG.md": "# Template changelog\n\n## 0.1.0 (2026-11-01)\n\nFirst.\n",
    "scripts/release/release.config.json": json.dumps(
        dict(json.loads(base.FILES["scripts/release/release.config.json"]), template=TEMPLATE), indent=2) + "\n",
})
STUB = """#!/usr/bin/env python3
import os, re, sys
d = os.environ["STUB_DIR"]
a = sys.argv[1:]
with open(os.path.join(d, "calls.log"), "a") as log:
    log.write(" ".join(a) + "\\n")
if a[:2] == ["pr", "view"]:
    name = "pr-" + a[2] + ".json"
elif a[:1] == ["api"] and re.fullmatch(r"repos/[^/]+/[^/]+", a[1]):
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
RULESET = dict(base.RULESET, conditions={"ref_name": {"include": [
    "refs/tags/frontend-v*", "refs/tags/backend-v*", "refs/tags/template-v*"], "exclude": []}})


class Fixture(unittest.TestCase):
    """A consumer with the stub gh; the release helpers are test_release_tag's."""

    INTEGRATION, DEFAULT = "staging", "main"
    FILES = base.FILES
    STUB = STUB
    guard_conf = base.ReleaseTagTest.guard_conf
    git = base.ReleaseTagTest.git
    merge_into = base.ReleaseTagTest.merge_into
    ruleset = base.ReleaseTagTest.ruleset
    origin_tags = base.ReleaseTagTest.origin_tags
    tearDown = base.ReleaseTagTest.tearDown
    add_origin = base.ReleaseTagTest.add_origin

    def init(self) -> None:
        I, D = self.INTEGRATION, self.DEFAULT
        self.G = ["-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false",
                  "-c", "tag.gpgsign=false", "-c", f"init.defaultBranch={D}"]
        self.tmp = Path(tempfile.mkdtemp(prefix="release_tag_tpl_"))
        self.origin, self.repo, self.stub = self.tmp / "origin.git", self.tmp / "work", self.tmp / "stub"
        self.stub.mkdir()
        (self.tmp / "bin").mkdir()
        gh = self.tmp / "bin" / "gh"
        gh.write_text(self.STUB, encoding="utf-8")
        gh.chmod(0o755)
        subprocess.run(["git", *self.G, "init", "-q", "--bare", str(self.origin)], check=True)
        self.repo.mkdir()
        for rel, text in dict(self.FILES, **{".claude/guard.conf": self.guard_conf()}).items():
            self.write(rel, text)
        self.git("init", "-q")
        self.add_origin()
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "init")
        self.init_sha = self.git("rev-parse", "HEAD").strip()
        self.git("branch", I)
        self.git("push", "-q", "origin", D, I)
        # A template repository when the config has `template`, else not one (component mode reads it too).
        is_template = "template" in json.loads(self.FILES["scripts/release/release.config.json"])
        (self.stub / "repo.json").write_text(json.dumps({"full_name": "o/t", "is_template": is_template}), encoding="utf-8")

    def write(self, rel: str, text: str) -> None:
        (self.repo / rel).parent.mkdir(parents=True, exist_ok=True)
        (self.repo / rel).write_text(text, encoding="utf-8")

    def tag_on_origin(self, name: str, ref: str) -> None:
        self.git("tag", "-a", name, ref, "-m", "by hand")
        self.git("push", "-q", "origin", f"refs/tags/{name}")

    def pr(self, number: int, state: str, head: str, merge: str | None = None) -> None:
        data = {"number": number, "state": state, "baseRefName": self.DEFAULT, "headRefName": self.INTEGRATION,
                "headRefOid": head, "mergeCommit": {"oid": merge} if merge else None}
        (self.stub / f"pr-{number}.json").write_text(json.dumps(data), encoding="utf-8")

    def promote(self, pr: int, head: str) -> str:
        self.git("checkout", "-q", self.DEFAULT)
        self.git("merge", "-q", "--no-ff", self.INTEGRATION, "-m",
                 f"Merge pull request #{pr} from owner/{self.INTEGRATION}\n\nrelease")
        self.git("push", "-q", "origin", self.DEFAULT)
        sha = self.git("rev-parse", "HEAD").strip()
        self.pr(pr, "MERGED", head, sha)
        return sha

    def run_tag(self, pr: int, *args: str) -> subprocess.CompletedProcess:
        ident = {"GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.invalid",
                 "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.invalid"}
        env = dict(os.environ, **ident, STUB_DIR=str(self.stub), PATH=f"{self.tmp / 'bin'}{os.pathsep}{os.environ['PATH']}")
        return subprocess.run([sys.executable, str(SCRIPT), "--root", str(self.repo), "--release-pr", str(pr), *args],
                              capture_output=True, text=True, env=env)

    def gh_calls(self) -> str:
        log = self.stub / "calls.log"
        return log.read_text(encoding="utf-8") if log.exists() else ""



class TemplateModeTest(Fixture):
    """A template repository: components are content, the template series is the only tag."""

    FILES = FILES

    def setUp(self) -> None:
        self.init()
        self.tag_on_origin("template-v0.1.0", self.init_sha)
        self.ruleset([RULESET])
        self.release(200, "0.2.0")

    def release(self, pr: int, version: str, heading: str | None = None, extra: dict | None = None) -> None:
        """A feature PR (a component's version file and changelog are content here, so they move
        like any file), then the template's own release prep with the review record."""
        I = self.INTEGRATION
        self.git("checkout", "-q", I)
        self.merge_into(I, f"feat/frontend/story-{pr}", pr + 1, "feat(frontend): x", {
            "web/package.json": base.FILES["web/package.json"].replace("0.1.0", f"0.{pr}.0"),
            "CHANGELOG.md": base.FILES["CHANGELOG.md"] + f"\n## frontend-v0.{pr}.0 (2026-11-20, release #{pr})\n",
            f"web/lib/x{pr}.ts": "x\n"})
        self.reviewed = self.git("rev-parse", "HEAD").strip()
        log = (self.repo / "TEMPLATE_CHANGELOG.md").read_text(encoding="utf-8")
        heading = heading if heading is not None else f"## {version} (2026-11-20)"
        prep = {"TEMPLATE_VERSION": f"{version}\n",
                "TEMPLATE_CHANGELOG.md": log.replace("\n## ", f"\n{heading}\n\nNotes.\n\n## ", 1)}
        prep[f"plan_sync/reviews/release-{pr}.md"] = (
            f"# Release review #{pr}\n\n- HEAD_SHA (origin/staging = PR head): `{self.reviewed}`\n")
        self.merge_into(I, f"chore/root/release-{pr}-prep", pr + 2, "chore(root): release prep", dict(prep, **(extra or {})))
        self.head = self.git("rev-parse", "HEAD").strip()
        self.git("push", "-q", "origin", I)
        self.pr(pr, "OPEN", self.head)

    # --- --pre-merge ------------------------------------------------------------------

    def test_pre_merge_passes_without_release_bump(self) -> None:
        """The frontend moved with no component bump: release_bump --check would fail; it is not run."""
        result = self.run_tag(200, "--pre-merge")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f"RELEASE_SHA={self.head}", result.stdout)
        self.assertNotIn("release_bump", result.stdout + result.stderr)
        self.assertNotIn("worktree", self.git("worktree", "list"))  # no throwaway worktree was made either

    def test_pre_merge_refuses_a_version_not_above_the_newest_series_tag(self) -> None:
        self.tag_on_origin("template-v0.2.0", self.init_sha)
        result = self.run_tag(200, "--pre-merge")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("TEMPLATE_VERSION at", result.stdout)
        self.assertIn("is not above the newest tag template-v0.2.0", result.stdout)

    def test_pre_merge_refuses_an_unreleased_section(self) -> None:
        self.tearDown()
        self.init()
        self.tag_on_origin("template-v0.1.0", self.init_sha)
        self.ruleset([RULESET])
        self.release(200, "0.2.0", heading="## Unreleased: 0.2.0")
        self.assertIn("## Unreleased: 0.2.0\n", (self.repo / "TEMPLATE_CHANGELOG.md").read_text())
        result = self.run_tag(200, "--pre-merge")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("TEMPLATE_CHANGELOG.md at", result.stdout)
        self.assertIn("has no closed section for template-v0.2.0", result.stdout)

    def test_pre_merge_refuses_a_component_file_moved_after_the_review(self) -> None:
        self.git("checkout", "-q", self.INTEGRATION)
        self.merge_into(self.INTEGRATION, "fix/frontend/late", 300, "fix(frontend): late",
                        {"web/package.json": base.FILES["web/package.json"].replace("0.1.0", "9.9.9")})
        self.head = self.git("rev-parse", "HEAD").strip()
        self.git("push", "-q", "origin", self.INTEGRATION)
        self.pr(200, "OPEN", self.head)
        result = self.run_tag(200, "--pre-merge")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn(f"{self.INTEGRATION} moved after the review", result.stdout)
        self.assertIn("web/package.json", result.stdout)

    def test_pre_merge_refuses_a_repository_that_is_not_a_template(self) -> None:
        """An app created from the template inherits its config: the key alone never switches modes."""
        (self.stub / "repo.json").write_text(json.dumps({"full_name": "o/app", "is_template": False}), encoding="utf-8")
        for args in (["--pre-merge"], ["--tag", "--release-sha", self.head]):
            result = self.run_tag(200, *args)
            self.assertEqual(result.returncode, 2, result.stdout)
            self.assertIn("not a GitHub template repository", result.stdout)

    # --- --tag --------------------------------------------------------------------------

    def test_tag_plans_only_the_series_then_pushes_it(self) -> None:
        sha = self.promote(200, self.head)
        dry = self.run_tag(200, "--tag", "--release-sha", self.head)
        self.assertEqual(dry.returncode, 0, dry.stdout + dry.stderr)
        self.assertIn("template mode (series template): component tags are never planned", dry.stdout)
        self.assertIn("would tag (dry run; --push to create): template-v0.2.0\n", dry.stdout)
        self.assertNotIn("frontend-v", dry.stdout)
        self.assertNotIn("template-v0.2.0", self.origin_tags())
        done = self.run_tag(200, "--tag", "--release-sha", self.head, "--push")
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertIn("tagged and pushed: template-v0.2.0\n", done.stdout)
        tags = self.origin_tags()
        self.assertIn(f"{sha}\trefs/tags/template-v0.2.0^{{}}", tags)
        self.assertNotIn("frontend-v", tags)
        self.assertEqual(self.git("cat-file", "-t", "template-v0.2.0").strip(), "tag")
        again = self.run_tag(200, "--tag", "--release-sha", self.head, "--push")
        self.assertEqual(again.returncode, 0, again.stdout)
        self.assertIn("nothing to tag", again.stdout)
        self.assertEqual(self.origin_tags(), tags)

    def test_tag_refuses_without_a_ruleset_for_the_series(self) -> None:
        self.promote(200, self.head)
        self.ruleset([base.RULESET])  # frontend and backend only
        result = self.run_tag(200, "--tag", "--release-sha", self.head, "--push")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("no active tag ruleset", result.stdout)
        self.assertIn("refs/tags/template-v*", result.stdout)
        self.assertNotIn("frontend-v*", result.stdout)
        self.assertNotIn("template-v0.2.0", self.origin_tags())

    def test_tag_refuses_the_tag_on_another_commit(self) -> None:
        self.promote(200, self.head)
        self.tag_on_origin("template-v0.2.0", self.reviewed)
        before = self.origin_tags()
        result = self.run_tag(200, "--tag", "--release-sha", self.head, "--push")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("template-v0.2.0 already exists on origin on", result.stdout)
        self.assertEqual(self.origin_tags(), before)

    def test_tag_refuses_a_merge_commit_that_is_not_the_tip_without_past(self) -> None:
        self.promote(200, self.head)
        self.write("later.txt", "later\n")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "later")
        self.git("push", "-q", "origin", self.DEFAULT)
        result = self.run_tag(200, "--tag", "--release-sha", self.head)
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn(f"is not origin/{self.DEFAULT}'s tip; ask the user", result.stdout)

    def test_hostile_version_file_content_is_no_version_and_never_echoed(self) -> None:
        for text in ("0.2.0\n::error::forged\n", "-0.2.0\n", "0.2.0; touch pwned\n", "$(touch pwned)\n", "v0.2.0\n"):
            self.tearDown()
            self.setUp()
            self.git("checkout", "-q", self.INTEGRATION)
            self.merge_into(self.INTEGRATION, "chore/root/hostile", 250, "chore: hostile", {"TEMPLATE_VERSION": text})
            self.head = self.git("rev-parse", "HEAD").strip()
            self.git("push", "-q", "origin", self.INTEGRATION)
            self.pr(200, "OPEN", self.head)
            for args in (["--pre-merge"], None):
                if args is None:
                    self.promote(200, self.head)
                    args = ["--tag", "--release-sha", self.head, "--push"]
                result = self.run_tag(200, *args)
                self.assertEqual(result.returncode, 2, text + result.stdout)
                if args[0] == "--tag":
                    self.assertIn("holds no X.Y.Z", result.stdout, text)
                self.assertNotIn("::error::", result.stdout + result.stderr, text)
                self.assertNotIn("pwned", result.stdout + result.stderr, text)
            self.assertFalse((self.repo / "pwned").exists())
            self.assertNotIn("template-v0.2.0", self.origin_tags())
            self.tearDown()

    def test_a_hostile_series_never_reaches_gh_or_git(self) -> None:
        for series in ("-template", "template\n::error::x", "t;touch pwned", "$(touch pwned)"):
            config = json.loads(FILES["scripts/release/release.config.json"])
            config["template"]["series"] = series
            self.write("scripts/release/release.config.json", json.dumps(config))
            (self.stub / "calls.log").unlink(missing_ok=True)
            result = self.run_tag(200, "--pre-merge")
            self.assertEqual(result.returncode, 2, series + result.stdout)
            self.assertIn("template.series", result.stderr)
            self.assertNotIn("::error::", result.stdout)
            self.assertEqual(self.gh_calls(), "", series)
            self.assertFalse((self.repo / "pwned").exists())

    # --- --past (template mode) ------------------------------------------------------------

    def move_on(self) -> str:
        """A commit on the default branch after the release merge: the merge is no longer the tip."""
        self.git("checkout", "-q", self.DEFAULT)
        self.write("later.txt", "later\n")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "later")
        self.git("push", "-q", "origin", self.DEFAULT)
        return self.git("rev-parse", "HEAD").strip()

    def two_releases(self) -> tuple[str, str, str]:
        """#200 (0.2.0) merged but never tagged, then #300 (0.3.0) merged and tagged."""
        first, head200 = self.promote(200, self.head), self.head
        self.release(300, "0.3.0")
        second = self.promote(300, self.head)
        self.assertEqual(self.run_tag(300, "--tag", "--release-sha", self.head, "--push").returncode, 0)
        return first, second, head200

    def test_past_backfills_a_lower_version_below_a_later_tag(self) -> None:
        first, second, head200 = self.two_releases()
        before = self.origin_tags()
        self.assertIn(f"{second}\trefs/tags/template-v0.3.0^{{}}", before)
        plain = self.run_tag(200, "--tag", "--release-sha", head200)
        self.assertEqual(plain.returncode, 2, plain.stdout)
        self.assertIn(f"#200's merge commit {first[:8]} is not origin/{self.DEFAULT}'s tip; ask the user", plain.stdout)
        dry = self.run_tag(200, "--tag", "--release-sha", head200, "--past")
        self.assertEqual(dry.returncode, 0, dry.stdout + dry.stderr)
        self.assertIn("would tag (dry run; --push to create): template-v0.2.0\n", dry.stdout)
        done = self.run_tag(200, "--tag", "--release-sha", head200, "--past", "--push")
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertIn("tagged and pushed: template-v0.2.0\n", done.stdout)
        after = self.origin_tags()
        self.assertIn(f"{first}\trefs/tags/template-v0.2.0^{{}}", after)
        self.assertEqual(set(before.splitlines()) - set(after.splitlines()), set())  # nothing moved or removed
        again = self.run_tag(200, "--tag", "--release-sha", head200, "--past", "--push")
        self.assertEqual(again.returncode, 0, again.stdout)
        self.assertIn("nothing to tag", again.stdout)
        self.assertEqual(self.origin_tags(), after)

    def test_past_refuses_a_version_not_older_than_the_next_higher_tag(self) -> None:
        first = self.promote(200, self.head)
        self.move_on()
        for where in (first, self.init_sha):  # 0.3.0 on the release commit itself, then on an older commit
            self.tag_on_origin("template-v0.3.0", where)
            before = self.origin_tags()
            result = self.run_tag(200, "--tag", "--release-sha", self.head, "--past", "--push")
            self.assertEqual(result.returncode, 2, result.stdout)
            self.assertIn(f"template-v0.2.0 on {first[:8]} is not older than template-v0.3.0", result.stdout)
            self.assertEqual(self.origin_tags(), before)
            self.git("tag", "-d", "template-v0.3.0")
            self.git("push", "-q", "origin", ":refs/tags/template-v0.3.0")  # the fixture's own origin, between cases

    def test_past_refuses_a_version_not_newer_than_the_next_lower_tag(self) -> None:
        first = self.promote(200, self.head)
        later = self.move_on()
        self.tag_on_origin("template-v0.1.5", later)
        result = self.run_tag(200, "--tag", "--release-sha", self.head, "--past", "--push")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn(f"template-v0.2.0 on {first[:8]} is not newer than template-v0.1.5", result.stdout)
        self.assertNotIn("template-v0.2.0", self.origin_tags())

    def test_past_refuses_the_tag_on_another_commit(self) -> None:
        _, _, head200 = self.two_releases()
        self.tag_on_origin("template-v0.2.0", self.init_sha)
        before = self.origin_tags()
        result = self.run_tag(200, "--tag", "--release-sha", head200, "--past", "--push")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("template-v0.2.0 already exists on origin on", result.stdout)
        self.assertEqual(self.origin_tags(), before)
        # #300's merge commit holds 0.3.0, already tagged there: --past on it is a no-op
        rerun = self.run_tag(300, "--tag", "--release-sha", self.head, "--past", "--push")
        self.assertEqual(rerun.returncode, 0, rerun.stdout)
        self.assertIn("nothing to tag", rerun.stdout)


class PastComponentTest(Fixture):
    """--past in component mode (no `template` key): test_release_tag's fixture and rules."""

    prep = base.ReleaseTagTest.prep

    def setUp(self) -> None:
        self.init()
        self.git("tag", "-a", "frontend-v0.1.0", "-m", "R1")
        self.git("tag", "-a", "backend-v0.1.0", "-m", "R1")
        self.git("push", "-q", "origin", "--tags")
        self.git("checkout", "-q", self.INTEGRATION)
        self.merge_into(self.INTEGRATION, "feat/frontend/story-1-1-x", 101, "feat(frontend): x", {"web/lib/x.ts": "x\n"})
        self.reviewed = self.git("rev-parse", "HEAD").strip()
        self.prep(200)
        self.head = self.git("rev-parse", "HEAD").strip()
        self.git("push", "-q", "origin", self.INTEGRATION)
        self.ruleset([base.RULESET])
        self.pr(200, "OPEN", self.head)

    def move_on(self) -> None:
        self.write("later.txt", "later\n")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "later")
        self.git("push", "-q", "origin", self.DEFAULT)

    def test_past_tags_an_ancestor_on_the_first_parent_chain(self) -> None:
        sha = self.promote(200, self.head)
        self.move_on()
        plain = self.run_tag(200, "--tag", "--release-sha", self.head)
        self.assertEqual(plain.returncode, 2, plain.stdout)
        self.assertEqual(plain.stdout, f"REFUSED: #200's merge commit {sha[:8]} is not origin/{self.DEFAULT}'s tip; ask the user\n")
        dry = self.run_tag(200, "--tag", "--release-sha", self.head, "--past")
        self.assertEqual(dry.returncode, 0, dry.stdout + dry.stderr)
        self.assertIn("would tag (dry run; --push to create): frontend-v0.2.0\n", dry.stdout)
        done = self.run_tag(200, "--tag", "--release-sha", self.head, "--past", "--push")
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        tags = self.origin_tags()
        self.assertIn(f"{sha}\trefs/tags/frontend-v0.2.0^{{}}", tags)
        self.assertNotIn("backend-v0.1.1", tags)  # backend did not move in #200: it keeps backend-v0.1.0
        again = self.run_tag(200, "--tag", "--release-sha", self.head, "--past", "--push")
        self.assertIn("nothing to tag", again.stdout)
        self.assertEqual(self.origin_tags(), tags)

    def test_past_refuses_a_commit_reachable_only_through_a_side_branch(self) -> None:
        self.promote(200, self.head)
        self.git("checkout", "-q", "-b", "side", self.DEFAULT)
        self.write("side.txt", "side\n")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "side")
        side = self.git("rev-parse", "HEAD").strip()
        self.git("checkout", "-q", self.DEFAULT)
        self.write("main.txt", "main\n")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "main moves")
        self.git("merge", "-q", "--no-ff", "side", "-m", "Merge side")
        self.git("push", "-q", "origin", self.DEFAULT)
        self.assertEqual(subprocess.run(["git", "-C", str(self.repo), "merge-base", "--is-ancestor", side,
                                         self.DEFAULT]).returncode, 0)  # reachable, but not first-parent
        self.pr(200, "MERGED", self.head, side)
        result = self.run_tag(200, "--tag", "--release-sha", self.head, "--past", "--push")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn(f"#200's merge commit {side[:8]} is not on origin/{self.DEFAULT}'s first-parent history", result.stdout)
        self.assertNotIn("frontend-v0.2.0", self.origin_tags())
        self.pr(200, "MERGED", self.head, "f" * 40)  # not even an object here
        result = self.run_tag(200, "--tag", "--release-sha", self.head, "--past")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("first-parent history", result.stdout)

    def test_past_keeps_the_changelog_rule(self) -> None:
        # The drift is inside the release merge itself: its first parent is the old default
        # branch, so frontend moved in this release (a component that did not move is skipped).
        self.git("checkout", "-q", self.DEFAULT)
        self.git("merge", "-q", "--no-ff", "--no-commit", self.INTEGRATION)
        log = (self.repo / "CHANGELOG.md").read_text(encoding="utf-8").replace("release #200", "release #999")
        self.write("CHANGELOG.md", log)
        self.git("commit", "-q", "-am", f"Merge pull request #200 from owner/{self.INTEGRATION}\n\nrelease")
        sha = self.git("rev-parse", "HEAD").strip()
        self.move_on()
        self.pr(200, "MERGED", self.head, sha)
        result = self.run_tag(200, "--tag", "--release-sha", self.head, "--past")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("has no section for frontend-v0.2.0 and release #200", result.stdout)

    def test_past_is_only_for_tag(self) -> None:
        result = self.run_tag(200, "--pre-merge", "--past")
        self.assertEqual(result.returncode, 2)
        self.assertIn("--past", result.stderr)
        self.assertEqual(self.gh_calls(), "")


class PastComponentOtherBranchNamesTest(PastComponentTest):
    INTEGRATION, DEFAULT = "develop", "trunk"


class TemplateModeOtherBranchNamesTest(TemplateModeTest):
    INTEGRATION, DEFAULT = "develop", "trunk"


class PlainVersionTest(unittest.TestCase):
    """The "plain" kind: the whole file is X.Y.Z and at most one trailing newline."""

    def test_plain_version(self) -> None:
        self.assertEqual(release_tag.plain_version(b"0.1.0\n"), "0.1.0")
        self.assertEqual(release_tag.plain_version(b"12.0.3"), "12.0.3")
        for text in (b"v0.1.0", b"0.1.0\n\n", b"0.1", b"0.1.0 x", b"0.1.0\nx", b"", b"\n", b" 0.1.0", b"0.1.0\r\n",
                     b"-0.1.0", b"01.1.0", b"0.1.0\n::error::x", "١.٢.٣".encode(), b"\xff0.1.0"):
            self.assertIsNone(release_tag.plain_version(text), text)

    def test_closed_section(self) -> None:
        ok = ["## 0.2.0 (2026-11-20)", "## 0.2.0", "## 0.2.0 - notes", "## template-v0.2.0 (2026-11-20)"]
        # the tag name counts only as the heading's first token (review round T5)
        bad = ["## Release template-v0.2.0", "## Unreleased: 0.2.0", "## Unreleased template-v0.2.0", "## 0.2.0 (unreleased)", "## 0.2.00",
               "## 0.2.0.1", "## template-v0.2.0.1", "## xtemplate-v0.2.0", "### 0.2.0", "## 10.2.0", "# 0.2.0",
               "## 0.2.0-rc1", "## v0.2.0"]
        for line in ok:
            self.assertTrue(release_tag.closed_section(f"# C\n\n{line}\n\nx\n", "template", "0.2.0"), line)
        for line in bad:
            self.assertFalse(release_tag.closed_section(f"# C\n\n{line}\n\nx\n", "template", "0.2.0"), line)


if __name__ == "__main__":
    unittest.main()
