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


if __name__ == "__main__":
    unittest.main()
