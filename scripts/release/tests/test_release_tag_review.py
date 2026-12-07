"""Tests for release_tag.py's review-round fixes (security and code review, 2026-12):

T1  origin's branches are read by full ref name: a tag named `origin/<branch>` on origin never
    stands in for the branch (tip check, --past first-parent check, --pre-merge head check), and
    a short HEAD_SHA in the review record resolves only to a commit it is a prefix of.
T2  the config used is the one committed at the merge commit (--tag) or the PR head
    (--pre-merge); component mode refuses a GitHub template repository.
T3  every gh call names origin's <owner>/<repo> (another remote, `upstream`, is never asked).
T4  --past needs the review record at the merge commit.
T5  closed_section: fences, HTML comments, the leading token, Unreleased, odd characters.
T6  bounded version parts; an unexpected error prints its class name only.
T7  --past skips a component that did not move in that release, tagged or not.
T8  template drift: only this PR's record; template files of their own; a safe review_record.

Run from the plugin root:
    python3 -m unittest discover -s scripts/release/tests
"""

from __future__ import annotations

import contextlib
import io
import json
import os
import subprocess
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))
import release_config  # noqa: E402
import release_tag  # noqa: E402
import test_release_tag as base  # noqa: E402
import test_release_tag_template as tt  # noqa: E402

CONFIG_REL = "scripts/release/release.config.json"


class Helpers:
    def plant(self, name: str, ref: str, annotated: bool) -> None:
        """A tag on origin (only there: the local copy is removed until a fetch brings it)."""
        if annotated:
            self.git("tag", "-a", name, ref, "-m", "planted")
        else:
            self.git("tag", name, ref)
        self.git("push", "-q", "origin", f"refs/tags/{name}")
        self.git("tag", "-d", name)

    def unplant(self, name: str) -> None:
        self.git("push", "-q", "origin", f":refs/tags/{name}")
        subprocess.run(["git", "-C", str(self.repo), "tag", "-d", name], capture_output=True)

    def move_on(self) -> str:
        self.git("checkout", "-q", self.DEFAULT)
        (self.repo / "later.txt").write_text("later\n", encoding="utf-8")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "later")
        self.git("push", "-q", "origin", self.DEFAULT)
        return self.git("rev-parse", "HEAD").strip()

    def calls(self) -> list[str]:
        log = self.stub / "calls.log"
        return [c for c in (log.read_text(encoding="utf-8") if log.exists() else "").splitlines() if c]

    def release_tags(self) -> str:
        return "\n".join(line for line in self.origin_tags().splitlines() if "refs/tags/origin/" not in line)


class ComponentReview(Helpers, unittest.TestCase):
    """test_release_tag's fixture (component mode), its helpers borrowed, its tests not rerun."""

    INTEGRATION, DEFAULT = "staging", "main"
    guard_conf = base.ReleaseTagTest.guard_conf
    setUp = base.ReleaseTagTest.setUp
    tearDown = base.ReleaseTagTest.tearDown
    git = base.ReleaseTagTest.git
    add_origin = base.ReleaseTagTest.add_origin
    merge_into = base.ReleaseTagTest.merge_into
    prep = base.ReleaseTagTest.prep
    promote = base.ReleaseTagTest.promote
    pr = base.ReleaseTagTest.pr
    ruleset = base.ReleaseTagTest.ruleset
    run_tag = base.ReleaseTagTest.run_tag
    origin_tags = base.ReleaseTagTest.origin_tags

    # --- T1 ------------------------------------------------------------------------------

    def test_t1_a_tag_named_like_the_default_branch_never_passes_the_tip_check(self) -> None:
        m1 = self.promote()
        self.move_on()
        name = f"origin/{self.DEFAULT}"
        for target, merge in (("an older merge commit", m1), ("a side-branch commit", self.head)):
            for annotated in (False, True):
                self.pr(state="MERGED", merge=merge)
                self.plant(name, merge, annotated)
                result = self.run_tag("--tag", "--release-sha", self.head, "--push")
                label = f"{target}, annotated={annotated}: {result.stdout}{result.stderr}"
                self.assertEqual(result.returncode, 2, label)
                self.assertIn(f"is not origin/{self.DEFAULT}'s tip", result.stdout, label)
                self.assertNotIn("frontend-v0.2.0", self.release_tags(), label)
                self.unplant(name)

    def test_t1_a_tag_named_like_the_default_branch_never_passes_the_past_first_parent_check(self) -> None:
        self.promote()
        self.move_on()
        # (a) a merge commit that is not on the default branch at all
        self.git("checkout", "-q", "-b", "elsewhere", self.head)
        self.merge_into("elsewhere", "fix/root/elsewhere", 500, "fix: elsewhere", {"e.txt": "e\n"})
        elsewhere = self.git("rev-parse", "HEAD").strip()
        self.git("push", "-q", "origin", "elsewhere")
        name = f"origin/{self.DEFAULT}"
        # (b) the release PR's head: reachable from the default branch only through a second parent
        for target, merge in (("a merge commit off the branch", elsewhere), ("a side-branch commit", self.head)):
            for annotated in (False, True):
                self.pr(state="MERGED", merge=merge)
                self.plant(name, merge, annotated)
                result = self.run_tag("--tag", "--release-sha", self.head, "--past", "--push")
                label = f"{target}, annotated={annotated}: {result.stdout}{result.stderr}"
                self.assertEqual(result.returncode, 2, label)
                self.assertIn(f"is not on origin/{self.DEFAULT}'s first-parent history", result.stdout, label)
                self.assertNotIn("frontend-v0.2.0", self.release_tags(), label)
                self.unplant(name)

    def test_t1_the_pre_merge_head_check_reads_the_real_integration_branch(self) -> None:
        name = f"origin/{self.INTEGRATION}"
        for annotated in (False, True):
            self.plant(name, self.reviewed, annotated)  # an older commit
            self.pr(state="OPEN")  # the real head
            ok = self.run_tag("--pre-merge")
            self.assertEqual(ok.returncode, 0, f"annotated={annotated}: {ok.stdout}{ok.stderr}")
            self.assertIn(f"RELEASE_SHA={self.head}", ok.stdout)
            self.pr(state="OPEN", head=self.reviewed)  # the PR claims the tag's commit
            bad = self.run_tag("--pre-merge")
            self.assertEqual(bad.returncode, 2, bad.stdout)
            self.assertIn("is not the release PR's head", bad.stdout, f"annotated={annotated}")
            self.unplant(name)

    def test_t1_a_short_head_sha_that_names_a_tag_does_not_resolve_through_it(self) -> None:
        self.git("checkout", "-q", self.INTEGRATION)
        before = self.git("rev-parse", "HEAD").strip()
        record = self.repo / "plan_sync/reviews/release-200.md"
        record.write_text("# Release review #200\n\n- HEAD_SHA (origin/staging = PR head): `deadbee`\n", encoding="utf-8")
        self.git("commit", "-q", "-am", "record names a short id that is no commit's")
        self.head = self.git("rev-parse", "HEAD").strip()
        self.git("push", "-q", "origin", self.INTEGRATION)
        self.plant("deadbee", before, annotated=False)  # head differs from it only in the record
        self.pr(state="OPEN")
        result = self.run_tag("--pre-merge")
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("deadbee", result.stdout)
        self.assertIn("names no commit", result.stdout)

    # --- T2 ------------------------------------------------------------------------------

    def test_t2_a_working_tree_config_that_is_not_the_committed_one_is_refused(self) -> None:
        path = self.repo / CONFIG_REL
        committed = path.read_text(encoding="utf-8")
        path.write_text(committed.replace('"CHANGELOG.md"', '"CHANGELOG.md" '), encoding="utf-8")  # one byte more
        result = self.run_tag("--pre-merge")
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("is not the one committed at", result.stdout)
        self.assertIn(self.head[:8], result.stdout)
        self.promote()
        result = self.run_tag("--tag", "--release-sha", self.head, "--push")
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("is not the one committed at", result.stdout)
        self.assertNotIn("frontend-v0.2.0", self.origin_tags())

    def test_t2_an_explicit_config_outside_the_repo_is_refused_for_pre_merge_and_push(self) -> None:
        outside = self.tmp / "outside.json"
        outside.write_text((self.repo / CONFIG_REL).read_text(encoding="utf-8"), encoding="utf-8")
        result = self.run_tag("--pre-merge", "--config", str(outside))
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("outside the repository", result.stdout)
        self.promote()
        result = self.run_tag("--tag", "--release-sha", self.head, "--push", "--config", str(outside))
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("outside the repository", result.stdout)
        self.assertNotIn("frontend-v0.2.0", self.origin_tags())
        dry = self.run_tag("--tag", "--release-sha", self.head, "--config", str(outside))
        self.assertEqual(dry.returncode, 0, dry.stdout + dry.stderr)
        self.assertIn("would tag", dry.stdout)

    def test_t2_an_explicit_config_inside_the_repo_must_be_committed_too(self) -> None:
        other = self.repo / "release.other.json"
        other.write_text((self.repo / CONFIG_REL).read_text(encoding="utf-8"), encoding="utf-8")  # untracked
        result = self.run_tag("--pre-merge", "--config", str(other))
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("is not the one committed at", result.stdout)

    def test_f_push_reads_only_the_standard_config_path(self) -> None:
        self.promote()
        other = self.repo / "release.other.json"
        other.write_text((self.repo / CONFIG_REL).read_text(encoding="utf-8"), encoding="utf-8")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "a second, committed config")
        self.git("push", "-q", "origin", self.DEFAULT)
        self.pr(state="MERGED", merge=self.git("rev-parse", "HEAD").strip())
        dry = self.run_tag("--tag", "--release-sha", self.head, "--config", str(other))
        self.assertEqual(dry.returncode, 0, dry.stdout + dry.stderr)
        self.assertIn("would tag", dry.stdout)
        result = self.run_tag("--tag", "--release-sha", self.head, "--push", "--config", str(other))
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn(CONFIG_REL, result.stdout + result.stderr)
        self.assertNotIn("frontend-v0.2.0", self.origin_tags())
        ok = self.run_tag("--tag", "--release-sha", self.head, "--push", "--config", str(self.repo / CONFIG_REL))
        self.assertEqual(ok.returncode, 0, ok.stdout + ok.stderr)

    def test_t2_component_mode_refuses_a_template_repository_and_fails_closed(self) -> None:
        self.promote()
        cases = {"is a template": '{"full_name": "o/t", "is_template": true}', "non-JSON": "<html>",
                 "field missing": "{}", "string": '{"is_template": "false"}', "a list": "[]", "gh fails": None}
        for name, body in cases.items():
            (self.stub / "fail").unlink(missing_ok=True)
            if body is None:
                (self.stub / "fail").write_text("", encoding="utf-8")
            else:
                (self.stub / "repo.json").write_text(body, encoding="utf-8")
            for args in (["--pre-merge"], ["--tag", "--release-sha", self.head, "--push"]):
                result = self.run_tag(*args)
                self.assertEqual(result.returncode, 2, f"{name} {args}: {result.stdout}{result.stderr}")
                self.assertIn("REFUSED", result.stdout, name)
                if name == "is a template":
                    self.assertIn("a template repository must use template mode", result.stdout)
        self.assertNotIn("frontend-v0.2.0", self.origin_tags())

    # --- T3 ------------------------------------------------------------------------------

    def test_t3_every_gh_call_names_origins_repository(self) -> None:
        self.git("remote", "add", "upstream", "https://github.com/up/other.git")
        self.assertEqual(self.run_tag("--pre-merge").returncode, 0)
        self.promote()
        done = self.run_tag("--tag", "--release-sha", self.head, "--push")
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        calls = self.calls()
        self.assertTrue(any(c.startswith("pr view") for c in calls), calls)
        self.assertTrue(any(c.startswith("api repos/") for c in calls), calls)
        for call in calls:
            self.assertNotIn("{owner}", call)
            self.assertNotIn("up/other", call)
            if call.startswith("pr "):
                self.assertIn(f"-R {base.SLUG}", call)
            else:
                self.assertTrue(call.startswith(f"api repos/{base.SLUG}"), call)

    def test_t3_an_origin_that_is_not_github_is_refused_and_never_printed(self) -> None:
        self.git("remote", "set-url", "origin", "https://someone:s3cr3t@git.example.invalid/o/t.git")
        result = self.run_tag("--pre-merge")
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("origin", result.stderr)
        self.assertNotIn("s3cr3t", result.stdout + result.stderr)
        self.assertNotIn("git.example.invalid", result.stdout + result.stderr)
        self.assertEqual(self.calls(), [])


class ComponentListed(Helpers, unittest.TestCase):
    """Component mode: the release #N section is read from real headings (headings()), and the
    tag is a whole token in it (review round 2)."""

    INTEGRATION, DEFAULT = "staging", "main"
    guard_conf = base.ReleaseTagTest.guard_conf
    setUp = base.ReleaseTagTest.setUp
    tearDown = base.ReleaseTagTest.tearDown
    git = base.ReleaseTagTest.git
    add_origin = base.ReleaseTagTest.add_origin
    merge_into = base.ReleaseTagTest.merge_into
    prep = base.ReleaseTagTest.prep
    pr = base.ReleaseTagTest.pr
    ruleset = base.ReleaseTagTest.ruleset
    run_tag = base.ReleaseTagTest.run_tag
    origin_tags = base.ReleaseTagTest.origin_tags

    def merge_with_changelog(self, edit) -> subprocess.CompletedProcess:
        self.git("checkout", "-q", self.DEFAULT)
        self.git("merge", "-q", "--no-ff", self.INTEGRATION, "-m",
                 f"Merge pull request #200 from owner/{self.INTEGRATION}\n\nrelease")
        path = self.repo / "CHANGELOG.md"
        log = path.read_text(encoding="utf-8")
        real = "## frontend-v0.2.0 (2026-11-20, release #200)"
        self.assertIn(real + "\n", log)
        path.write_text(edit(log, real), encoding="utf-8")
        self.git("commit", "-q", "-am", "changelog edit")
        self.git("push", "-q", "origin", self.DEFAULT)
        self.pr(state="MERGED", merge=self.git("rev-parse", "HEAD").strip())
        return self.run_tag("--tag", "--release-sha", self.head)

    def test_the_section_must_be_a_real_heading_naming_the_whole_tag(self) -> None:
        cases = {
            "in a code fence": lambda log, real: log.replace(real, f"```\n{real}\n```"),
            "in an HTML comment": lambda log, real: log.replace(real, f"<!--\n{real}\n-->"),
            "another component's tag": lambda log, real: log.replace(real, "## admin-frontend-v0.2.0 (2026-11-20, release #200)"),
            "a pre-release tag": lambda log, real: log.replace(real, "## frontend-v0.2.0-rc1 (2026-11-20, release #200)"),
            "a longer version": lambda log, real: log.replace(real, "## frontend-v0.2.0.1 (2026-11-20, release #200)"),
        }
        for label, edit in cases.items():
            self.tearDown()
            self.setUp()
            result = self.merge_with_changelog(edit)
            self.assertEqual(result.returncode, 2, f"{label}: {result.stdout}{result.stderr}")
            self.assertIn("has no section for frontend-v0.2.0 and release #200", result.stdout, label)
        self.tearDown()
        self.setUp()
        ok = self.merge_with_changelog(lambda log, real: log.replace(real, "## frontend-v0.2.0, backend-v9.9.9 (2026-11-20, release #200)"))
        self.assertEqual(ok.returncode, 0, ok.stdout + ok.stderr)
        self.assertIn("would tag (dry run; --push to create): frontend-v0.2.0", ok.stdout)


class ComponentReviewOtherBranchNames(ComponentReview):
    INTEGRATION, DEFAULT = "develop", "trunk"


class PastReview(Helpers, tt.Fixture):
    """--past in component mode (test_release_tag_template's PastComponentTest fixture)."""

    prep = base.ReleaseTagTest.prep
    setUp = tt.PastComponentTest.setUp

    def drop_record(self, text: str | None) -> None:
        self.git("checkout", "-q", self.INTEGRATION)
        record = self.repo / "plan_sync/reviews/release-200.md"
        if text is None:
            self.git("rm", "-q", str(record.relative_to(self.repo)))
        else:
            record.write_text(text, encoding="utf-8")
        self.git("commit", "-q", "-am", "record changed")
        self.head = self.git("rev-parse", "HEAD").strip()
        self.git("push", "-q", "origin", self.INTEGRATION)

    def test_t4_past_needs_the_review_record_at_the_merge_commit(self) -> None:
        for label, text in (("missing", None), ("no HEAD_SHA", "# Release review #200\n\nno head line\n")):
            self.tearDown()
            self.setUp()
            self.drop_record(text)
            self.promote(200, self.head)
            self.move_on()
            result = self.run_tag(200, "--tag", "--release-sha", self.head, "--past", "--push")
            self.assertEqual(result.returncode, 2, f"{label}: {result.stdout}{result.stderr}")
            self.assertIn("plan_sync/reviews/release-200.md", result.stdout, label)
            self.assertIn("names no HEAD_SHA", result.stdout, label)
            self.assertNotIn("frontend-v0.2.0", self.origin_tags(), label)

    def test_t4_past_still_needs_the_prs_head(self) -> None:
        self.promote(200, self.head)
        self.move_on()
        result = self.run_tag(200, "--tag", "--release-sha", self.reviewed, "--past")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("is not the checked RELEASE_SHA", result.stdout)


    def test_e_past_reads_the_config_committed_at_the_default_branchs_tip(self) -> None:
        sha = self.promote(200, self.head)
        path = self.repo / CONFIG_REL
        path.write_text(path.read_text(encoding="utf-8").replace('"CHANGELOG.md"', '"CHANGELOG.md" '), encoding="utf-8")
        self.git("commit", "-q", "-am", "config edited after the release")
        tip = self.git("rev-parse", "HEAD").strip()
        self.git("push", "-q", "origin", self.DEFAULT)
        dry = self.run_tag(200, "--tag", "--release-sha", self.head, "--past")
        self.assertEqual(dry.returncode, 0, dry.stdout + dry.stderr)
        self.assertIn("would tag (dry run; --push to create): frontend-v0.2.0\n", dry.stdout)
        path.write_text(path.read_text(encoding="utf-8") + " ", encoding="utf-8")  # not committed
        bad = self.run_tag(200, "--tag", "--release-sha", self.head, "--past", "--push")
        self.assertEqual(bad.returncode, 2, bad.stdout + bad.stderr)
        self.assertIn(f"is not the one committed at {tip[:8]}", bad.stdout)
        self.assertIn(f"origin/{self.DEFAULT}", bad.stdout)
        self.assertNotIn(sha[:8], bad.stdout)
        self.assertNotIn("frontend-v0.2.0", self.origin_tags())

    def test_e_past_needs_a_head_sha_that_is_a_commit_before_the_merge(self) -> None:
        for label in ("no commit", "not before the merge"):
            self.tearDown()
            self.setUp()
            named = "deadbee"
            if label == "not before the merge":  # a real commit, on a branch the release never merged
                self.git("checkout", "-q", "-b", "elsewhere", self.reviewed)
                (self.repo / "elsewhere.txt").write_text("e\n", encoding="utf-8")
                self.git("add", "-A")
                self.git("commit", "-q", "-m", "elsewhere")
                named = self.git("rev-parse", "HEAD").strip()
            self.drop_record(f"# Release review #200\n\n- HEAD_SHA (origin/staging = PR head): `{named}`\n")
            self.promote(200, self.head)
            self.move_on()
            result = self.run_tag(200, "--tag", "--release-sha", self.head, "--past", "--push")
            self.assertEqual(result.returncode, 2, f"{label}: {result.stdout}{result.stderr}")
            self.assertIn("HEAD_SHA", result.stdout, label)
            self.assertNotIn("frontend-v0.2.0", self.origin_tags(), label)


class PastReviewOtherBranchNames(PastReview):
    INTEGRATION, DEFAULT = "develop", "trunk"


T7_FILES = {k: v.replace("0.1.0", "1.0.0") for k, v in base.FILES.items() if k != "CHANGELOG.md"}
T7_FILES["CHANGELOG.md"] = "# Changelog\n\n## backend-v1.0.0 (2026-11-01, release #100)\n\nFirst.\n"


class PastUnmovedComponent(Helpers, tt.Fixture):
    """T7, the reviewer's scenario: the release moved backend to 1.1.0; frontend stayed 1.0.0
    and has no tag yet."""

    FILES = T7_FILES

    def setUp(self) -> None:
        self.init()
        self.tag_on_origin("backend-v1.0.0", self.init_sha)
        I = self.INTEGRATION
        self.git("checkout", "-q", I)
        self.merge_into(I, "feat/backend/story-1", 101, "feat(backend): y", {"api/app/y.py": "y\n"})
        self.reviewed = self.git("rev-parse", "HEAD").strip()
        prep = {k: v.replace("1.0.0", "1.1.0") for k, v in T7_FILES.items() if k.startswith("api/")}
        prep["CHANGELOG.md"] = T7_FILES["CHANGELOG.md"].replace(
            "\n## ", "\n## backend-v1.1.0 (2026-11-20, release #200)\n\n- y\n\n## ", 1)
        prep["plan_sync/reviews/release-200.md"] = f"- HEAD_SHA (origin/staging = PR head): `{self.reviewed}`\n"
        self.merge_into(I, "chore/root/release-200-prep", 201, "chore(root): release prep", prep)
        self.head = self.git("rev-parse", "HEAD").strip()
        self.git("push", "-q", "origin", I)
        self.ruleset([base.RULESET])

    def test_t7_past_skips_a_component_that_did_not_move_tagged_or_not(self) -> None:
        sha = self.promote(200, self.head)
        self.move_on()
        dry = self.run_tag(200, "--tag", "--release-sha", self.head, "--past")
        self.assertEqual(dry.returncode, 0, dry.stdout + dry.stderr)
        self.assertIn("frontend: 1.0.0 did not move in this release", dry.stdout)
        self.assertIn("would tag (dry run; --push to create): backend-v1.1.0\n", dry.stdout)
        done = self.run_tag(200, "--tag", "--release-sha", self.head, "--past", "--push")
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        tags = self.origin_tags()
        self.assertIn(f"{sha}\trefs/tags/backend-v1.1.0^{{}}", tags)
        self.assertNotIn("frontend-v", tags)


class TemplateReview(Helpers, tt.Fixture):
    """Template mode: T1 on the template fixture, T2's working-tree series, T6's origin tags."""

    FILES = tt.FILES
    release = tt.TemplateModeTest.release

    def setUp(self) -> None:
        self.init()
        self.tag_on_origin("template-v0.1.0", self.init_sha)
        self.ruleset([tt.RULESET])
        self.release(200, "0.2.0")

    def test_t2_a_working_tree_series_or_mode_edit_is_refused(self) -> None:
        self.promote(200, self.head)
        path = self.repo / CONFIG_REL
        committed = json.loads(path.read_text(encoding="utf-8"))
        self.ruleset([dict(tt.RULESET, conditions={"ref_name": {"include": ["~ALL"], "exclude": []}})])
        edits = {"series zzz": dict(committed, template=dict(committed["template"], series="zzz")),
                 "no template": {k: v for k, v in committed.items() if k != "template"}}
        for label, config in edits.items():
            path.write_text(json.dumps(config), encoding="utf-8")
            result = self.run_tag(200, "--tag", "--release-sha", self.head, "--push")
            self.assertEqual(result.returncode, 2, f"{label}: {result.stdout}{result.stderr}")
            # without `template` the mode check (a template repository) may refuse first
            self.assertTrue("is not the one committed at" in result.stdout
                            or (label == "no template" and "must use template mode" in result.stdout), label + result.stdout)
        self.assertNotIn("zzz-v", self.origin_tags())
        self.assertNotIn("template-v0.2.0", self.origin_tags())
        self.assertNotIn("frontend-v", self.origin_tags())

    def test_t6_an_over_long_or_non_ascii_tag_on_origin_is_ignored(self) -> None:
        for name in ("template-v" + "9" * 200 + ".0.0", "template-v1234567890.0.0", "template-v٩.٩.٩"):
            self.tag_on_origin(name, self.init_sha)
        result = self.run_tag(200, "--pre-merge")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f"RELEASE_SHA={self.head}", result.stdout)

    def test_t8_a_record_of_another_pr_is_a_change_after_the_review(self) -> None:
        self.git("checkout", "-q", self.INTEGRATION)
        self.merge_into(self.INTEGRATION, "chore/root/other", 290, "chore: other record",
                        {"plan_sync/reviews/release-999.md": "anything\n"})
        self.head = self.git("rev-parse", "HEAD").strip()
        self.git("push", "-q", "origin", self.INTEGRATION)
        self.pr(200, "OPEN", self.head)
        result = self.run_tag(200, "--pre-merge")
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("plan_sync/reviews/release-999.md", result.stdout)


class TemplateReviewOtherBranchNames(TemplateReview):
    INTEGRATION, DEFAULT = "develop", "trunk"


class UnitReview(unittest.TestCase):
    def test_t3_origin_slug_forms(self) -> None:
        ok = {"https://github.com/O/T.git": "o/t", "https://github.com/o/t": "o/t", "https://github.com/o/t/": "o/t",
              "https://x-access-token:abc@github.com/o/t.git": "o/t", "ssh://git@github.com/o/t.git": "o/t",
              "git@github.com:o/t.git": "o/t", "https://github.com/o/t.x": "o/t.x"}
        bad = ["", "/tmp/origin.git", "file:///tmp/o.git", "https://gitlab.com/o/t.git", "https://github.com/o",
               "https://github.com/o/t/extra", "https://github.com.evil/o/t", "git@github.com:o/t;x", "https://github.com/-o/t",
               "https://github.com/o/t?x=1", "github.com:o/t"]
        for url, slug in ok.items():
            self.assertEqual(release_config.origin_slug(url), slug, url)
        for url in bad:
            self.assertIsNone(release_config.origin_slug(url), url)

    def test_g_origin_slug_ssh_port_forms(self) -> None:
        ok = {"ssh://git@github.com:22/o/r.git": "o/r", "ssh://git@github.com:22/O/R": "o/r",
              "ssh://git@ssh.github.com:443/o/r.git": "o/r", "ssh://git@ssh.github.com:443/o/r": "o/r",
              "git@ssh.github.com:o/r.git": "o/r", "git@ssh.github.com:o/r": "o/r"}
        bad = ["ssh://git@github.com:2222/o/r.git", "ssh://git@github.com:443/o/r", "ssh://git@ssh.github.com:22/o/r",
               "ssh://git@ssh.github.com/o/r", "ssh://git@github.com:/o/r", "ssh://git@github.com:22o/r",
               "ssh://github.com@evil.com/o/r", "ssh://git@github.com@evil.com:22/o/r", "ssh://git@evil.com:22/o/r",
               "git@ssh.github.com:443/o/r", "git@ssh.github.com:o/r/x", "git@ssh.github.com.evil:o/r",
               "ssh://git@github.com:22/-o/r", "ssh://git@github.com:22/o/..", "ssh://git@github.com:22/o/r\n",
               "git@ssh.github.com:o/r\n", "git@gh-alias:o/r", "ssh://git@ssh.github.com:443/o"]
        for url, slug in ok.items():
            self.assertEqual(release_config.origin_slug(url), slug, url)
        for url in bad:
            self.assertIsNone(release_config.origin_slug(url), repr(url))
        tmp = Path(__import__("tempfile").mkdtemp(prefix="g_"))
        try:
            subprocess.run(["git", "-C", str(tmp), "init", "-q"], check=True)
            subprocess.run(["git", "-C", str(tmp), "remote", "add", "origin", "https://gitlab.com/o/r.git"], check=True)
            with self.assertRaises(release_config.ConfigError) as ctx:
                release_config.origin_repo(tmp)
            for form in ("https://github.com/<owner>/<repo>", "ssh://git@github.com:22/<owner>/<repo>",
                         "ssh://git@ssh.github.com:443/<owner>/<repo>", "git@ssh.github.com:<owner>/<repo>"):
                self.assertIn(form, str(ctx.exception))
            self.assertNotIn("gitlab", str(ctx.exception))
        finally:
            __import__("shutil").rmtree(tmp, ignore_errors=True)

    def test_t5_closed_section_reads_only_real_headings(self) -> None:
        cs = release_tag.closed_section
        closed = ["## 0.2.0 (2026-12-01): fixes the unreleased-notes bug", "## [0.2.0] - 2026-12-01", "## [template-v0.2.0]",
                  "## template-v0.2.0 (2026-11-20)", "## 0.2.0"]
        not_closed = ["## 0.3.0 (2026-12-02, after template-v0.2.0)", "## Release template-v0.2.0", "## Unreleased",
                      "## Unreleased: 0.2.0", "## [Unreleased] 0.2.0", "## UNRELEASED template-v0.2.0", "## 0.2.0 (unreleased)",
                      "## 0.2.0 (Unre​leased)", "## 0.2.0 (2026 12)", "## 0.2.0 ‮(x)", "## 0.2.0 (x)\x07"]
        for line in closed:
            self.assertTrue(cs(f"# C\n\n{line}\n\nx\n", "template", "0.2.0"), line)
        for line in not_closed:
            self.assertFalse(cs(f"# C\n\n{line}\n\nx\n", "template", "0.2.0"), repr(line))
        hidden = ["```\n## 0.2.0 (x)\n```\n", "~~~md\n## 0.2.0 (x)\n~~~\n", "<!--\n## 0.2.0 (2026)\n-->\n",
                  "<!-- ## 0.2.0 -->\n", "<!-- a\nb -->\n<!--\n## 0.2.0\n", "````\n```\n## 0.2.0\n````x\n"]
        for text in hidden:
            self.assertFalse(cs(text, "template", "0.2.0"), repr(text))
        shown = ["```\nx\n```\n## 0.2.0 (x)\n", "<!-- note -->\n## 0.2.0 (x)\n", "<!--\nx\n-->\n## 0.2.0\n"]
        for text in shown:
            self.assertTrue(cs(text, "template", "0.2.0"), repr(text))

    def test_t6_version_parts_are_bounded(self) -> None:
        self.assertEqual(release_tag.plain_version(b"123456789.0.0\n"), "123456789.0.0")
        for text in (b"1234567890.0.0\n", b"9" * 5000 + b".0.0\n", b"0.0." + b"1" * 10):
            self.assertIsNone(release_tag.plain_version(text), text[:20])
        self.assertTrue(release_tag.VERSION.fullmatch("10.20.30"))
        for text in ("1234567890.0.0", "٩.٩.٩", "1.2", "1.2.3.4"):
            self.assertIsNone(release_tag.VERSION.fullmatch(text), text)

    def test_t6_an_unexpected_error_prints_its_class_name_only(self) -> None:
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(release_tag.release_config, "resolve_root", side_effect=RuntimeError("secret detail")), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = release_tag.main(["--release-pr", "1", "--pre-merge"])
        self.assertEqual(rc, 2)
        self.assertIn("RuntimeError", err.getvalue())
        self.assertNotIn("secret detail", out.getvalue() + err.getvalue())

    def test_t8_template_drift_allows_only_this_prs_record(self) -> None:
        config = json.loads(tt.FILES[CONFIG_REL])
        files = ["TEMPLATE_VERSION", "TEMPLATE_CHANGELOG.md", "plan_sync/reviews/release-200.md",
                 "plan_sync/reviews/release-201.md", "plan_sync/reviews/release-2000.md"]
        self.assertEqual(release_tag.template_changes(config, files, 200),
                         ["plan_sync/reviews/release-201.md", "plan_sync/reviews/release-2000.md"])

    def test_t8_template_files_are_files_of_their_own_and_the_record_path_is_safe(self) -> None:
        tmp = Path(__import__("tempfile").mkdtemp(prefix="t8_"))
        try:
            config = json.loads(tt.FILES[CONFIG_REL])
            for key, value in (("changelog", "web/package.json"), ("version_file", "api/uv.lock"),
                               ("changelog", "TEMPLATE_VERSION")):
                bad = dict(config, template=dict(config["template"], **{key: value}))
                (tmp / "c.json").write_text(json.dumps(bad), encoding="utf-8")
                with self.assertRaises(release_config.ConfigError, msg=f"{key}={value}"):
                    release_config.load(tmp, str(tmp / "c.json"))
            subprocess.run(["git", "-C", str(tmp), "init", "-q"], check=True)
            for record in ("../x-{pr}.md", "/abs/release-{pr}.md", ".git/release-{pr}.md"):
                self.assertIn(record, release_config.unsafe_paths(tmp, dict(config, review_record=record)), record)
        finally:
            __import__("shutil").rmtree(tmp, ignore_errors=True)



class ClosedSectionRound2(unittest.TestCase):
    """Review round 2 of closed_section and headings(): every `unreleased` marker after the
    version, line separators other than newline, inline code, HTML blocks."""

    def test_unreleased_anywhere_after_the_version_is_not_closed(self) -> None:
        cs = release_tag.closed_section
        not_closed = ["## 0.2.0 [Unreleased]", "## [0.2.0] - [Unreleased]", "## 0.2.0 (2026-12-01, unreleased)",
                      "## 0.2.0 *unreleased*", "## 0.2.0 / unreleased", "## 0.2.0 - UNRELEASED", "## 0.2.0 (WIP)",
                      "## template-v0.2.0 (not yet; Unreleased)"]
        for line in not_closed:
            self.assertFalse(cs(f"# C\n\n{line}\n\nx\n", "template", "0.2.0"), repr(line))
        closed = ["## 0.2.0 (2026-12-01): fixes the unreleased-notes bug", "## 0.2.0 (2026-12-01): wipes the cache"]
        for line in closed:
            self.assertTrue(cs(f"# C\n\n{line}\n\nx\n", "template", "0.2.0"), repr(line))


    def test_only_a_newline_ends_a_line(self) -> None:
        cs = release_tag.closed_section
        for sep in ("\f", "\v", "\x1c", "\x1d", "\x1e", "\x85", "\u2028", "\u2029"):
            text = f"# C\n\nsome prose{sep}## 0.2.0 (2026-12-01)\n\nx\n"
            self.assertFalse(cs(text, "template", "0.2.0"), repr(sep))
        for text in ("# C\r\n\r\n## 0.2.0 (2026-12-01)\r\n\r\nx\r\n", "# C\n\n## 0.2.0 (2026-12-01)"):
            self.assertTrue(cs(text, "template", "0.2.0"), repr(text))

    def test_a_comment_opener_inside_inline_code_hides_nothing(self) -> None:
        cs = release_tag.closed_section
        shown = ["# C\n\nWrite `<!--` to start a comment.\n\n## 0.2.0 (2026-12-01)\n",
                 "# C\n\nUse ``a ` <!-- b`` here.\n\n## 0.2.0 (2026-12-01)\n"]
        for text in shown:
            self.assertTrue(cs(text, "template", "0.2.0"), repr(text))
        hidden = ["# C\n\nan unclosed ` <!--\n\n## 0.2.0 (2026-12-01)\n",
                  "# C\n\n`a` <!--\n## 0.2.0\n-->\n"]
        for text in hidden:
            self.assertFalse(cs(text, "template", "0.2.0"), repr(text))

    def test_a_heading_inside_an_html_block_is_not_a_heading(self) -> None:
        cs = release_tag.closed_section
        hidden = ["# C\n\n<pre>\n\n## 0.2.0 (2026-12-01)\n\n</pre>\n",
                  "# C\n\n<PRE class=x>\n## 0.2.0 (2026-12-01)\n</PRE>\n",
                  "# C\n\n<div>\n## 0.2.0 (2026-12-01)\n</div>\n",
                  "# C\n\n<details><summary>old</summary>\n## 0.2.0\n",
                  "# C\n\n<script>\n\n## 0.2.0\n"]
        for text in hidden:
            self.assertFalse(cs(text, "template", "0.2.0"), repr(text))
        shown = ["# C\n\n<pre>\nx\n</pre>\n## 0.2.0 (2026-12-01)\n",
                 "# C\n\n<div>\nx\n</div>\n\n## 0.2.0 (2026-12-01)\n",
                 "# C\n\n<pre>x</pre>\n## 0.2.0 (2026-12-01)\n"]
        for text in shown:
            self.assertTrue(cs(text, "template", "0.2.0"), repr(text))


if __name__ == "__main__":
    unittest.main()
