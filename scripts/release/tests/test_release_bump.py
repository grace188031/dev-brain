"""Tests for the dev-brain plugin's scripts/release/release_bump.py (story-58-5 PR B1).

Run from the plugin root:
    python3 -m unittest discover -s scripts/release/tests

Each test builds a throwaway consumer repository with its own
scripts/release/release.config.json (two components, `frontend` in web/ and `backend` in api/,
with their version files), a CHANGELOG.md, the R1 tags, then GitHub-style merge commits
(`Merge pull request #n from owner/<type>/<component>/<slug>`, body = the PR title) on top,
and runs the script there with --root. Nothing depends on the plugin's own layout.
"""

from __future__ import annotations

import copy
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRIPT = HERE.parent / "release_bump.py"
EXAMPLE = HERE.parent / "release.config.example.json"
CONFIG_REL = "scripts/release/release.config.json"

GIT_ENV = ["-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false",
           "-c", "tag.gpgsign=false", "-c", "init.defaultBranch=main"]

FILES = {
    "web/package.json": '{\n  "name": "web",\n  "version": "0.1.0",\n  "private": true\n}\n',
    "api/pyproject.toml": (
        '[build-system]\nrequires = ["setuptools"]\n\n[project]\nname = "example-api"\n'
        'version = "0.1.0"\n\n[tool.ruff]\ntarget-version = "py313"\n'
    ),
    "api/app/__init__.py": '"""API."""\n\n__version__ = "0.1.0"\n',
    "api/uv.lock": (
        'version = 1\n\n[[package]]\nname = "anyio"\nversion = "4.0.0"\n\n'
        '[[package]]\nname = "example-api"\nversion = "0.1.0"\nsource = { editable = "." }\n'
    ),
    "CHANGELOG.md": (
        "# Changelog\n\nOne section per staging -> main release.\n\n"
        "## frontend-v0.1.0 / backend-v0.1.0 (2026-11-11, release #1863)\n\nFirst tagged release.\n"
    ),
    "docs/README.md": "docs\n",
}
# The consumer's own release.config.json (the same shape a real consumer keeps).
CONFIG = {
    "changelog": "CHANGELOG.md",
    "review_record": "plan_sync/reviews/release-{pr}.md",
    "components": {
        "frontend": {"paths": ["web/"], "files": [{"path": "web/package.json", "kind": "json"}]},
        "backend": {"paths": ["api/"], "files": [
            {"path": "api/pyproject.toml", "kind": "pyproject"},
            {"path": "api/app/__init__.py", "kind": "dunder"},
            {"path": "api/uv.lock", "kind": "uvlock", "package": "example-api"},
        ]},
    },
}


class ReleaseBumpTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="release_bump_"))
        for rel, text in FILES.items():
            path = self.tmp / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding="utf-8")
        self.write_config(CONFIG)
        self.git("init", "-q")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "init")
        self.git("tag", "-a", "frontend-v0.1.0", "-m", "R1")
        self.git("tag", "-a", "backend-v0.1.0", "-m", "R1")
        self.pr = 100

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    def git(self, *args: str) -> str:
        return subprocess.run(["git", *GIT_ENV, "-C", str(self.tmp), *args],
                              check=True, capture_output=True, text=True).stdout

    def merge(self, branch: str, title: str, files: dict[str, str]) -> int:
        """A PR merged the way GitHub merges one: a --no-ff merge commit on main."""
        self.pr += 1
        self.git("checkout", "-q", "-b", branch)
        for rel, text in files.items():
            path = self.tmp / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding="utf-8")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", title)
        self.git("checkout", "-q", "main")
        self.git("merge", "-q", "--no-ff", branch, "-m",
                 f"Merge pull request #{self.pr} from owner/{branch}\n\n{title}")
        return self.pr

    def write_config(self, config: dict) -> None:
        path = self.tmp / CONFIG_REL
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(config, indent=2) + "\n", encoding="utf-8")

    def run_bump(self, *args: str, cwd: Path | None = None, root: bool = True) -> subprocess.CompletedProcess:
        return subprocess.run([sys.executable, str(SCRIPT), *(["--root", str(self.tmp)] if root else []), *args],
                              capture_output=True, text=True, cwd=cwd)

    def read(self, rel: str) -> str:
        return (self.tmp / rel).read_text(encoding="utf-8")

    def snapshot(self) -> dict[str, str]:
        return {rel: self.read(rel) for rel in FILES}

    def commit_all(self, message: str = "bump") -> None:
        self.git("add", "-A")
        self.git("commit", "-q", "-m", message)

    def typical(self) -> None:
        self.merge("feat/frontend/story-3-1-session-proxy", "feat(frontend): session proxy",
                   {"web/lib/a.ts": "a\n"})
        self.merge("fix/backend/bug-12-webhook", "fix(backend): webhook retries",
                   {"api/app/w.py": "w\n"})
        self.merge("docs/root/readme", "docs(root): readme", {"docs/README.md": "more\n"})

    # --- the contract --------------------------------------------------------

    def test_apply_refuses_a_config_with_template(self) -> None:
        """T9 (review round): a template repository bumps its template version file and changelog by hand."""
        (self.tmp / "TEMPLATE_VERSION").write_text("0.1.0\n", encoding="utf-8")
        self.write_config(dict(CONFIG, template={"series": "template", "version_file": "TEMPLATE_VERSION",
                                                 "changelog": "TEMPLATE_CHANGELOG.md"}))
        self.commit_all("template config")
        self.typical()
        before = self.snapshot()
        result = self.run_bump("--release-pr", "200", "--apply")
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("template", result.stdout + result.stderr)
        self.assertIn("by hand", result.stdout + result.stderr)
        self.assertIn("remove the `template` block", result.stdout + result.stderr)
        self.assertEqual(self.snapshot(), before)


    def test_the_shipped_example_config_is_valid(self) -> None:
        sys.path.insert(0, str(SCRIPT.parent))
        import release_config  # noqa: E402

        config = release_config.load(self.tmp, EXAMPLE, need=("release", "dependabot"))
        self.assertTrue(config["components"])
        self.assertTrue(config["dependabot_files"])

    # --- the plugin contract: the script is the plugin's, the data the consumer's ------

    def test_root_and_config_default_to_the_cwd_checkout(self) -> None:
        self.typical()
        result = self.run_bump("--release-pr", "200", cwd=self.tmp / "web", root=False)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("frontend: 0.1.0 -> 0.2.0", result.stdout)

    def test_a_missing_config_is_a_clear_error(self) -> None:
        self.typical()
        self.git("rm", "-q", CONFIG_REL)
        self.commit_all("no config")
        result = self.run_bump("--release-pr", "200")
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn(str(self.tmp / CONFIG_REL), result.stderr)
        self.assertIn("release.config.example.json", result.stderr)
        self.assertNotIn("Traceback", result.stderr)

    def test_a_missing_required_key_names_the_key_and_the_file(self) -> None:
        for key in ("components", "changelog", "review_record"):
            config = {k: v for k, v in CONFIG.items() if k != key}
            self.write_config(config)
            result = self.run_bump("--release-pr", "200")
            self.assertEqual(result.returncode, 2, key + result.stdout + result.stderr)
            self.assertIn(f"`{key}`", result.stderr)
            self.assertIn(CONFIG_REL, result.stderr)
            self.assertNotIn("Traceback", result.stderr)

    def test_help_and_a_run_outside_a_git_repository(self) -> None:
        bare = Path(tempfile.mkdtemp(prefix="release_bump_nogit_"))
        try:
            env = dict(os.environ, GIT_CEILING_DIRECTORIES=str(bare.parent))
            helped = subprocess.run([sys.executable, str(SCRIPT), "--help"], capture_output=True, text=True,
                                    cwd=bare, env=env)
            self.assertEqual(helped.returncode, 0, helped.stderr)
            self.assertIn("release.config.json", helped.stdout)
            result = subprocess.run([sys.executable, str(SCRIPT), "--release-pr", "1"], capture_output=True,
                                    text=True, cwd=bare, env=env)
            self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
            self.assertIn("not inside a git repository", result.stderr)
            self.assertNotIn("Traceback", result.stderr)
        finally:
            shutil.rmtree(bare, ignore_errors=True)

    def test_dry_run_reports_the_bumps_and_writes_nothing(self) -> None:
        self.typical()
        before = self.snapshot()
        result = self.run_bump("--release-pr", "200")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("frontend: 0.1.0 -> 0.2.0", result.stdout)
        self.assertIn("backend: 0.1.0 -> 0.1.1", result.stdout)
        self.assertEqual(self.snapshot(), before)

    def test_apply_writes_every_version_file_and_the_changelog_section(self) -> None:
        self.typical()
        result = self.run_bump("--release-pr", "200", "--date", "2026-11-20", "--apply")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('"version": "0.2.0"', self.read("web/package.json"))
        self.assertIn('version = "0.1.1"', self.read("api/pyproject.toml"))
        self.assertIn('__version__ = "0.1.1"', self.read("api/app/__init__.py"))
        lock = self.read("api/uv.lock")
        self.assertIn('name = "example-api"\nversion = "0.1.1"', lock)
        self.assertIn('name = "anyio"\nversion = "4.0.0"', lock)  # only the project's own entry
        self.assertIn('target-version = "py313"', self.read("api/pyproject.toml"))
        log = self.read("CHANGELOG.md")
        head = "## frontend-v0.2.0 / backend-v0.1.1 (2026-11-20, release #200)"
        self.assertIn(head, log)
        self.assertLess(log.index(head), log.index("## frontend-v0.1.0"))  # newest first
        section = log[log.index(head):log.index("## frontend-v0.1.0")]
        self.assertIn("plan_sync/reviews/release-200.md", section)
        self.assertIn("feat(frontend): session proxy (#101)", section)
        self.assertIn("fix(backend): webhook retries (#102)", section)
        self.assertNotIn("readme", section)  # a root-only PR deploys nothing

    def test_a_second_apply_is_a_no_op(self) -> None:
        self.typical()
        self.run_bump("--release-pr", "200", "--apply")
        self.commit_all()
        first = self.snapshot()
        again = self.run_bump("--release-pr", "200", "--apply")
        self.assertEqual(again.returncode, 0, again.stdout + again.stderr)
        self.assertIn("already", again.stdout)
        self.assertEqual(self.snapshot(), first)

    def test_an_untouched_component_keeps_its_version(self) -> None:
        self.merge("fix/frontend/bug-7-copy", "fix(frontend): copy", {"web/b.ts": "b\n"})
        result = self.run_bump("--release-pr", "200", "--date", "2026-11-20", "--apply")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("backend: 0.1.0 (unchanged)", result.stdout)
        self.assertIn('version = "0.1.0"', self.read("api/pyproject.toml"))
        self.assertIn("## frontend-v0.1.1 (2026-11-20, release #200)", self.read("CHANGELOG.md"))

    def test_nothing_deployable_means_nothing_to_bump(self) -> None:
        self.merge("docs/root/readme", "docs(root): readme", {"docs/README.md": "more\n"})
        before = self.snapshot()
        result = self.run_bump("--release-pr", "200", "--apply")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("nothing to bump", result.stdout)
        self.assertEqual(self.snapshot(), before)

    def test_breaking_and_dependency_prs(self) -> None:
        self.merge("feat/backend/story-9-1-new-api", "feat(backend)!: new scores API",
                   {"api/app/s.py": "s\n"})
        self.merge("dependabot/npm_and_yarn/web/next-16", "chore(deps): bump next",
                   {"web/package-lock.txt": "x\n"})
        result = self.run_bump("--release-pr", "200")
        self.assertIn("backend: 0.1.0 -> 0.2.0", result.stdout)  # 0.x: breaking bumps the minor
        self.assertIn("frontend: 0.1.0 -> 0.1.1", result.stdout)

    def test_check_passes_only_after_the_bump(self) -> None:
        self.typical()
        self.assertEqual(self.run_bump("--release-pr", "200", "--check").returncode, 1)
        self.git("checkout", "-q", "-b", "chore/root/release-200-prep")
        self.run_bump("--release-pr", "200", "--apply")
        self.commit_all()
        self.git("checkout", "-q", "main")
        self.git("merge", "-q", "--no-ff", "chore/root/release-200-prep", "-m",
                 "Merge pull request #201 from owner/chore/root/release-200-prep\n\nchore(root): release prep")
        result = self.run_bump("--release-pr", "200", "--check")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    # --- refusals -------------------------------------------------------------

    def test_refuses_a_dirty_tree(self) -> None:
        self.typical()
        (self.tmp / "web/lib/a.ts").write_text("dirty\n", encoding="utf-8")
        result = self.run_bump("--release-pr", "200", "--apply")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("clean", result.stdout)

    def test_refuses_a_version_file_that_drifted(self) -> None:
        self.typical()
        path = self.tmp / "api/app/__init__.py"
        path.write_text('__version__ = "0.3.0"\n', encoding="utf-8")
        self.commit_all("drift")
        before = self.snapshot()
        result = self.run_bump("--release-pr", "200", "--apply")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("app/__init__.py", result.stdout)
        self.assertEqual(self.snapshot(), before)

    def test_refuses_when_a_tag_is_ahead_of_the_version_files(self) -> None:
        self.typical()
        self.git("tag", "-a", "frontend-v0.2.0", "-m", "pushed by hand, never bumped")
        before = self.snapshot()
        result = self.run_bump("--release-pr", "200", "--apply")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("not at 0.2.0 (the frontend-v0.2.0 version)", result.stdout)
        self.assertEqual(self.snapshot(), before)

    def test_refuses_without_a_tag_unless_first_release(self) -> None:
        self.git("tag", "-d", "frontend-v0.1.0")
        self.typical()
        result = self.run_bump("--release-pr", "200")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("--first-release", result.stdout)
        first = self.run_bump("--release-pr", "200", "--first-release")
        self.assertEqual(first.returncode, 0, first.stdout + first.stderr)
        self.assertIn("frontend: 0.1.0 (first release)", first.stdout)

    def test_bump_rules(self) -> None:
        sys.path.insert(0, str(SCRIPT.parent))
        import release_bump  # noqa: E402  (red until the script exists)

        self.assertEqual(release_bump.bump("0.1.0", "minor"), "0.2.0")
        self.assertEqual(release_bump.bump("0.2.3", "patch"), "0.2.4")
        self.assertEqual(release_bump.bump("0.2.3", "major"), "0.3.0")  # 0.x: breaking is a minor
        self.assertEqual(release_bump.bump("1.2.3", "major"), "2.0.0")
        self.assertEqual(release_bump.level("feat", "feat(x): y"), "minor")
        self.assertEqual(release_bump.level("fix", "fix(x)!: y"), "major")
        self.assertEqual(release_bump.level("chore", "chore: y", "chore: y\n\nBREAKING CHANGE: z"), "major")
        self.assertEqual(release_bump.level("docs", "docs: there is no BREAKING CHANGE in this",
                                            "docs: there is no BREAKING CHANGE in this"), "patch")
        self.assertEqual(release_bump.level("dependabot", "chore(deps): bump"), "patch")

    # --- security review of #1878 ----------------------------------------------

    def test_a_prep_named_branch_with_real_changes_still_counts(self) -> None:
        self.merge("feat/frontend/release-7-prep", "feat(frontend): a feature on an odd branch",
                   {"web/lib/f.ts": "f\n"})
        result = self.run_bump("--release-pr", "200")
        self.assertIn("frontend: 0.1.0 -> 0.2.0", result.stdout)
        self.assertIn("a feature on an odd branch (#101)", result.stdout)

    def test_a_merge_that_is_not_a_pr_merge_is_refused(self) -> None:
        self.git("checkout", "-q", "-b", "side")
        (self.tmp / "web/s.ts").write_text("s\n", encoding="utf-8")
        self.commit_all("side work")
        self.git("checkout", "-q", "main")
        self.git("merge", "-q", "--no-ff", "side", "-m", "Merge branch 'side'")
        result = self.run_bump("--release-pr", "200")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("not a GitHub PR merge", result.stdout)

    def test_a_config_path_outside_the_repo_is_refused(self) -> None:
        self.typical()
        outside = self.tmp.parent / f"{self.tmp.name}-outside.json"
        outside.write_text('{"version": "0.1.0"}\n', encoding="utf-8")
        config = copy.deepcopy(CONFIG)
        config["components"]["frontend"]["files"].append({"path": f"../{outside.name}", "kind": "json"})
        bad = self.tmp.parent / f"{self.tmp.name}-config.json"
        bad.write_text(json.dumps(config), encoding="utf-8")
        try:
            result = self.run_bump("--release-pr", "200", "--apply", "--config", str(bad))
            self.assertEqual(result.returncode, 2, result.stdout)
            self.assertIn("outside the repo", result.stdout)
            self.assertEqual(outside.read_text(encoding="utf-8"), '{"version": "0.1.0"}\n')
        finally:
            for path in (outside, bad):
                path.unlink(missing_ok=True)

    def test_a_prep_branch_that_adds_a_dependency_counts(self) -> None:
        pkg = FILES["web/package.json"].replace('"private": true', '"private": true,\n  "dependencies": {"x": "1"}')
        self.merge("chore/root/release-200-prep", "chore(root): release prep", {"web/package.json": pkg})
        result = self.run_bump("--release-pr", "200")
        self.assertIn("frontend: 0.1.0 -> 0.1.1", result.stdout)

    def test_a_prep_branch_that_only_moves_versions_is_skipped(self) -> None:
        pkg = FILES["web/package.json"].replace('"0.1.0"', '"0.1.1"')
        self.merge("chore/root/release-200-prep", "chore(root): release prep",
                   {"web/package.json": pkg, "CHANGELOG.md": FILES["CHANGELOG.md"] + "\nmore\n"})
        result = self.run_bump("--release-pr", "200")
        self.assertIn("frontend: 0.1.0 (unchanged)", result.stdout)  # the bump itself is not a change

    def test_a_config_path_under_git_or_untracked_is_refused(self) -> None:
        self.typical()
        for path in (".git/hooks/post-commit", "web/untracked.json"):
            (self.tmp / path).write_text('{\n  "version": "0.1.0"\n}\n', encoding="utf-8")
            config = copy.deepcopy(CONFIG)
            config["components"]["frontend"]["files"].append({"path": path, "kind": "json"})
            bad = self.tmp.parent / f"{self.tmp.name}-config.json"
            bad.write_text(json.dumps(config), encoding="utf-8")
            try:
                result = self.run_bump("--release-pr", "200", "--apply", "--config", str(bad))
                self.assertEqual(result.returncode, 2, path + result.stdout)
                self.assertIn(path, result.stdout)
                self.assertEqual((self.tmp / path).read_text(encoding="utf-8"), '{\n  "version": "0.1.0"\n}\n')
            finally:
                bad.unlink(missing_ok=True)

    def test_a_quoted_file_name_is_matched_to_its_app(self) -> None:
        self.merge("feat/frontend/story-5-1-odd-name", "feat(frontend): odd file name",
                   {'web/a"b\tc.ts': "x\n"})
        result = self.run_bump("--release-pr", "200")
        self.assertIn("frontend: 0.1.0 -> 0.2.0", result.stdout)

    def test_check_fails_when_a_pr_merged_after_the_bump_is_missing(self) -> None:
        self.typical()
        self.git("checkout", "-q", "-b", "chore/root/release-200-prep")
        self.run_bump("--release-pr", "200", "--apply")
        self.commit_all()
        self.git("checkout", "-q", "main")
        self.git("merge", "-q", "--no-ff", "chore/root/release-200-prep", "-m",
                 "Merge pull request #201 from owner/chore/root/release-200-prep\n\nchore(root): release prep")
        self.merge("fix/frontend/bug-8-late", "fix(frontend): late fix", {"web/l.ts": "l\n"})
        result = self.run_bump("--release-pr", "200", "--check")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("missing from the release #200 section", result.stdout)


if __name__ == "__main__":
    unittest.main()
