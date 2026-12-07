"""Tests for the dev-brain plugin's scripts/release/release_config.py: the contract between the
plugin's release scripts and a consumer's scripts/release/release.config.json and
.claude/guard.conf.

Run from the plugin root:
    python3 -m unittest discover -s scripts/release/tests

Each test builds a throwaway consumer repository under a temp dir; nothing reads the plugin's
own layout except the shipped example config.
"""

from __future__ import annotations

import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRIPT = HERE.parent / "release_config.py"
EXAMPLE = HERE.parent / "release.config.example.json"
CONFIG_REL = "scripts/release/release.config.json"
G = ["-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false"]

CONFIG = {
    "changelog": "CHANGELOG.md",
    "review_record": "plan_sync/reviews/release-{pr}.md",
    "components": {
        "frontend": {"paths": ["web/"], "files": [{"path": "web/package.json", "kind": "json"}]},
        "backend": {"paths": ["api/"], "files": [{"path": "api/uv.lock", "kind": "uvlock", "package": "example-api"}]},
    },
    "dependabot_files": ["web/package.json", "web/pnpm-lock.yaml", "api/uv.lock"],
}


class ReleaseConfigTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="release_config_"))
        self.write("web/package.json", '{\n  "version": "0.1.0"\n}\n')
        self.write("api/uv.lock", '[[package]]\nname = "example-api"\nversion = "0.1.0"\n')
        self.write(".claude/guard.conf", "GUARD_INTEGRATION_BRANCH=staging\n")
        self.write(CONFIG_REL, json.dumps(CONFIG))
        subprocess.run(["git", *G, "init", "-q", str(self.tmp)], check=True)
        subprocess.run(["git", *G, "-C", str(self.tmp), "add", "-A"], check=True)
        subprocess.run(["git", *G, "-C", str(self.tmp), "commit", "-q", "-m", "init"], check=True)
        sys.path.insert(0, str(SCRIPT.parent))
        import release_config  # noqa: E402

        self.rc = release_config

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    def write(self, rel: str, text: str) -> None:
        (self.tmp / rel).parent.mkdir(parents=True, exist_ok=True)
        (self.tmp / rel).write_text(text, encoding="utf-8")

    def check(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run([sys.executable, str(SCRIPT), "--check", "--root", str(self.tmp), *args],
                              capture_output=True, text=True)

    def test_guard_conf_is_read_like_the_hooks_read_it(self) -> None:
        self.write(".claude/guard.conf", "# c\nGUARD_INTEGRATION_BRANCH=first\n  GUARD_INTEGRATION_BRANCH = 'develop'  # note\n"
                                         'GUARD_DEFAULT_BRANCH="trunk"\n')
        self.assertEqual(self.rc.branches(self.tmp), ("develop", "trunk"))
        self.write(".claude/guard.conf", "GUARD_INTEGRATION_BRANCH=staging\nGUARD_DEFAULT_BRANCH=\n")
        self.assertEqual(self.rc.branches(self.tmp), ("staging", "main"))  # empty = the hooks' default

    def test_an_unsafe_branch_name_is_refused(self) -> None:
        self.write(".claude/guard.conf", "GUARD_INTEGRATION_BRANCH=--upload-pack=x\n")
        with self.assertRaises(self.rc.ConfigError) as err:
            self.rc.branches(self.tmp)
        self.assertIn("GUARD_INTEGRATION_BRANCH", str(err.exception))

    def test_check_passes_on_a_complete_consumer(self) -> None:
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("CONFIG OK", result.stdout)

    def test_check_names_every_missing_or_bad_key_and_the_file(self) -> None:
        cases = {
            "dependabot_files": {k: v for k, v in CONFIG.items() if k != "dependabot_files"},
            "components": dict(CONFIG, components={}),
            "review_record": dict(CONFIG, review_record="plan_sync/reviews/release.md"),
            "kind": dict(CONFIG, components={"web": {"paths": ["web/"], "files": [{"path": "web/package.json", "kind": "yaml"}]}}),
            "package": dict(CONFIG, components={"api": {"paths": ["api/"], "files": [{"path": "api/uv.lock", "kind": "uvlock"}]}}),
        }
        for needle, config in cases.items():
            self.write(CONFIG_REL, json.dumps(config))
            result = self.check()
            self.assertEqual(result.returncode, 2, needle + result.stdout + result.stderr)
            self.assertIn(needle, result.stderr)
            self.assertIn(CONFIG_REL, result.stderr)
            self.assertNotIn("Traceback", result.stderr)

    def test_check_refuses_untracked_or_escaping_paths(self) -> None:
        for path in ("web/untracked.json", "../outside.json", ".git/config"):
            config = json.loads(json.dumps(CONFIG))
            config["components"]["frontend"]["files"].append({"path": path, "kind": "json"})
            self.write(CONFIG_REL, json.dumps(config))
            result = self.check()
            self.assertEqual(result.returncode, 2, path + result.stdout + result.stderr)
            self.assertIn(path, result.stderr)

    def test_check_needs_the_integration_branch(self) -> None:
        (self.tmp / ".claude/guard.conf").unlink()
        result = self.check()
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("GUARD_INTEGRATION_BRANCH", result.stderr)

    def test_invalid_json_is_a_clear_error(self) -> None:
        self.write(CONFIG_REL, "{not json")
        result = self.check()
        self.assertEqual(result.returncode, 2)
        self.assertIn("not valid JSON", result.stderr)
        self.assertNotIn("Traceback", result.stderr)

    def test_the_example_documents_every_key_it_uses(self) -> None:
        example = json.loads(EXAMPLE.read_text(encoding="utf-8"))
        doc = SCRIPT.read_text(encoding="utf-8")
        for key in [k for k in example if not k.startswith("_")] + ["paths", "files", "kind", "package"]:
            self.assertIn(f"  {key}", doc, key)

    # --- the optional `template` key (a GitHub template repository's own series) ----------

    TEMPLATE = {"series": "template", "version_file": "TEMPLATE_VERSION", "changelog": "TEMPLATE_CHANGELOG.md"}

    def with_template(self, **template: object) -> None:
        self.write("TEMPLATE_VERSION", "0.1.0\n")
        subprocess.run(["git", *G, "-C", str(self.tmp), "add", "TEMPLATE_VERSION"], check=True)
        subprocess.run(["git", *G, "-C", str(self.tmp), "commit", "-q", "-m", "template version"], check=True)
        self.write(CONFIG_REL, json.dumps(dict(CONFIG, template=dict(self.TEMPLATE, **template))))

    def test_template_is_valid_and_its_changelog_may_be_new(self) -> None:
        self.with_template()  # TEMPLATE_CHANGELOG.md does not exist yet, like `changelog`
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("CONFIG OK", result.stdout)
        self.assertIn("template series template-v* (TEMPLATE_VERSION, TEMPLATE_CHANGELOG.md)", result.stdout)

    def test_without_template_the_check_line_is_unchanged(self) -> None:
        result = self.check()
        self.assertEqual(result.stdout, "CONFIG OK: 2 component(s) (frontend, backend), 3 Dependabot file(s), "
                                        "release PRs staging -> main\n")

    def test_a_bad_template_is_refused_at_validation(self) -> None:
        cases = {
            "a component's name": {"series": "frontend"},
            "a component's tag prefix": {"series": "frontend-v1"},
            "leading dash": {"series": "-template"},
            "newline": {"series": "template\nx"},
            "workflow command": {"series": "::error::x"},
            "shell": {"series": "t$(touch pwned)"},
            "space": {"series": "tem plate"},
            "empty": {"series": ""},
            "not a string": {"series": 3},
            "dotdot": {"version_file": "../TEMPLATE_VERSION"},
            "absolute": {"version_file": "/etc/hosts"},
            "under .git": {"version_file": ".git/config"},
            "untracked": {"version_file": "UNTRACKED_VERSION"},
            "changelog dotdot": {"changelog": "../TEMPLATE_CHANGELOG.md"},
            "same changelog": {"changelog": "CHANGELOG.md"},
            "a component version file": {"version_file": "web/package.json"},
            "unknown key": {"kind": "json"},
        }
        for name, template in cases.items():
            self.setUp()
            self.with_template(**template)
            result = self.check()
            self.assertEqual(result.returncode, 2, name + result.stdout + result.stderr)
            value = str(next(iter(template.values())))  # a path error names the path, a key error the key
            self.assertTrue("template." in result.stderr or value in result.stderr, name + result.stderr)
            self.assertNotIn("Traceback", result.stderr, name)
            self.assertNotIn("CONFIG OK", result.stdout, name)
            self.assertFalse((self.tmp / "pwned").exists(), name)
            self.tearDown()
        for name, template in {"not an object": "template", "a list": ["template"]}.items():
            self.write(CONFIG_REL, json.dumps(dict(CONFIG, template=template)))
            result = self.check()
            self.assertEqual(result.returncode, 2, name + result.stdout + result.stderr)
            self.assertIn("`template`", result.stderr, name)

    def test_a_symlinked_template_version_file_is_refused(self) -> None:
        self.with_template()
        (self.tmp / "LINKED_VERSION").symlink_to(self.tmp / "TEMPLATE_VERSION")
        subprocess.run(["git", *G, "-C", str(self.tmp), "add", "LINKED_VERSION"], check=True)
        subprocess.run(["git", *G, "-C", str(self.tmp), "commit", "-q", "-m", "link"], check=True)
        self.write(CONFIG_REL, json.dumps(dict(CONFIG, template=dict(self.TEMPLATE, version_file="LINKED_VERSION"))))
        result = self.check()
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("LINKED_VERSION", result.stderr)

    def test_the_example_documents_template_only_as_a_comment(self) -> None:
        """An app copying the example must not get template mode."""
        example = json.loads(EXAMPLE.read_text(encoding="utf-8"))
        self.assertNotIn("template", example)
        self.assertIn("_template", example)
        doc = SCRIPT.read_text(encoding="utf-8")
        for key in ("template", "series", "version_file"):
            self.assertIn(f"  {key}", doc, key)


if __name__ == "__main__":
    unittest.main()
