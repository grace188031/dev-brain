"""Tests for scripts/devbrain_config.py: the one reader of a consumer's plan_sync/board.config.json.

Run from the plugin root: python3 -m unittest discover -s scripts/tests
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import devbrain_config as dc  # noqa: E402

PLANS = [{"component": "backend", "path": "backend/backend_plan/plan.json"},
         {"component": "frontend", "path": "frontend/frontend_plan/plan.json"}]


class ConfigTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        (self.root / "plan_sync").mkdir()

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def write(self, data, rel="plan_sync/board.config.json") -> Path:
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(data) if not isinstance(data, str) else data, encoding="utf-8")
        return path

    def test_defaults_are_filled_in(self) -> None:
        self.write({"plans": PLANS})
        cfg = dc.load_config(self.root)
        self.assertEqual(cfg["plans"], PLANS)
        self.assertEqual(cfg["wipLimit"], 3)
        self.assertEqual(cfg["titleDenyList"], "")
        self.assertEqual(cfg["releaseTagPatterns"], [])
        self.assertEqual(cfg["outputHtml"], "plan_sync/BOARD.html")
        self.assertEqual(cfg["outputMd"], "plan_sync/BOARD.md")
        self.assertEqual(cfg["ghTimeoutSeconds"], 8)
        self.assertEqual(cfg["artifactUrl"], "")
        self.assertEqual(cfg["generators"], {
            "schema": None, "modelsDir": None, "databaseDoc": "plan_sync/DATABASE.md", "apiDir": None,
            "apiContractDoc": "plan_sync/API_CONTRACT.md", "pythonBin": None,
            "authPins": "plan_sync/api-auth-pins.json", "authPinsCheck": False, "appModule": "app.main:app", "authModule": "app.auth",
            "importEnv": {}, "inHandlerAuth": {}})

    def test_arch_docs_default_to_the_six_docs(self) -> None:
        self.write({"plans": PLANS})
        self.assertEqual(dc.load_config(self.root)["archDocs"], [
            "plan_sync/ARCHITECTURE.md", "plan_sync/FLOWCHART.md", "plan_sync/DATABASE.md",
            "plan_sync/API_CONTRACT.md", "plan_sync/SECURITY.md", "plan_sync/LOGGING_CONTRACT.md"])

    def test_arch_docs_may_be_extended_or_emptied(self) -> None:
        for docs in (["plan_sync/ARCHITECTURE.md", "plan_sync/ops/RUNBOOK.md"], []):
            self.write({"plans": PLANS, "archDocs": docs})
            self.assertEqual(dc.load_config(self.root)["archDocs"], docs)

    def test_arch_docs_must_be_a_list_of_relative_paths(self) -> None:
        for bad in ("plan_sync/ARCHITECTURE.md", None, {"a": "b"}, [1], [""], ["/etc/passwd"],
                    ["../outside.md"], ["plan_sync/../../x.md"]):
            self.write({"plans": PLANS, "archDocs": bad})
            with self.assertRaises(dc.ConfigError, msg=repr(bad)) as ctx:
                dc.load_config(self.root)
            self.assertIn("archDocs", str(ctx.exception))

    def test_inside_keeps_a_path_in_the_root(self) -> None:
        (self.root / "plan_sync" / "A.md").write_text("# A\n", encoding="utf-8")
        self.assertEqual(dc.inside(self.root, "plan_sync/A.md"), (self.root / "plan_sync" / "A.md").resolve())
        self.assertEqual(dc.inside(self.root, "plan_sync/missing.md"),
                         (self.root / "plan_sync" / "missing.md").resolve())
        with tempfile.TemporaryDirectory() as other:
            os.symlink(other, self.root / "plan_sync" / "out")
            for bad in ("/etc/passwd", "../x", "plan_sync/out/x.md", "", ".", "a\0b"):
                self.assertIsNone(dc.inside(self.root, bad), bad)

    def test_every_documented_key_is_in_the_docstring(self) -> None:
        doc = dc.__doc__
        for key in list(dc.DEFAULTS) + ["plans", "generators"] + list(dc.GENERATOR_DEFAULTS):
            self.assertIn(key, doc, key)

    def test_file_values_win_and_unknown_keys_pass_through(self) -> None:
        self.write({"plans": PLANS[:1], "wipLimit": 5, "releaseTagPatterns": ["v*"], "_comment": "x"})
        cfg = dc.load_config(self.root)
        self.assertEqual(cfg["wipLimit"], 5)
        self.assertEqual(cfg["releaseTagPatterns"], ["v*"])
        self.assertEqual(cfg["_comment"], "x")

    def test_generators_merge_over_the_defaults(self) -> None:
        self.write({"plans": PLANS, "generators": {"schema": "db/schema.prisma", "pythonBin": ".venv/bin/python",
                                                   "importEnv": {"X_PROVIDER": "mock"}}})
        gens = dc.load_config(self.root)["generators"]
        self.assertEqual(gens["schema"], "db/schema.prisma")
        self.assertEqual(gens["pythonBin"], ".venv/bin/python")
        self.assertEqual(gens["importEnv"], {"X_PROVIDER": "mock"})
        self.assertEqual(gens["databaseDoc"], "plan_sync/DATABASE.md")   # untouched default
        self.assertEqual(gens["apiContractDoc"], "plan_sync/API_CONTRACT.md")
        self.assertEqual(dc.GENERATOR_DEFAULTS["importEnv"], {})       # the defaults were not mutated

    def test_missing_plans_is_a_clear_error(self) -> None:
        for data in ({}, {"plans": []}, {"plans": "backend"}, {"plans": [{"component": "backend"}]},
                     {"plans": [{"path": "x/plan.json"}]}):
            self.write(data)
            with self.assertRaises(dc.ConfigError, msg=str(data)) as ctx:
                dc.load_config(self.root)
            self.assertIn("plans", str(ctx.exception))
            self.assertIn("board.config.json", str(ctx.exception))

    def test_missing_file_and_bad_json_are_config_errors(self) -> None:
        with self.assertRaises(dc.ConfigError) as ctx:
            dc.load_config(self.root)
        self.assertIn("plan_sync/board.config.json", str(ctx.exception))
        self.write("{not json")
        with self.assertRaises(dc.ConfigError):
            dc.load_config(self.root)

    def test_a_plan_path_stays_inside_the_root(self) -> None:
        for bad in ("../other/plan.json", "/abs/plan.json", "a/../../plan.json"):
            self.write({"plans": [{"component": "x", "path": bad}]})
            with self.assertRaises(dc.ConfigError, msg=bad):
                dc.load_config(self.root)
        self.write({"plans": [{"component": "x", "path": "a/plan.json"}, {"component": "x", "path": "b/plan.json"}]})
        with self.assertRaises(dc.ConfigError):
            dc.load_config(self.root)

    def test_generator_doc_keys_must_be_relative_paths(self) -> None:
        for key in ("databaseDoc", "apiContractDoc", "authPins"):
            for bad in (5, ["x"], {"a": 1}, True, "../outside.md", "/etc/passwd", "a/../../x.md"):
                self.write({"plans": PLANS, "generators": {key: bad}})
                with self.assertRaises(dc.ConfigError, msg=f"{key}={bad!r}") as ctx:
                    dc.load_config(self.root)
                self.assertIn(f"generators.{key}", str(ctx.exception))
            for unset in (None, ""):  # the generators read an unset key as its default
                self.write({"plans": PLANS, "generators": {key: unset}})
                self.assertEqual(dc.load_config(self.root)["generators"][key], dc.GENERATOR_DEFAULTS[key])

    def load_in_child(self, timeout: int = 30) -> subprocess.CompletedProcess:
        code = ("import sys; sys.path.insert(0, sys.argv[1]); import devbrain_config as dc\n"
                "try:\n    dc.load_config(sys.argv[2])\nexcept dc.ConfigError as e:\n    print('CONFIGERROR', e); sys.exit(2)\n")
        return subprocess.run([sys.executable, "-c", code, str(SCRIPTS), str(self.root)], capture_output=True,
                              text=True, timeout=timeout)

    def test_an_unsafe_config_file_is_a_config_error(self) -> None:
        cfg = self.root / "plan_sync" / "board.config.json"
        with tempfile.TemporaryDirectory() as other:
            secret = Path(other) / "cfg.json"
            secret.write_text(json.dumps({"plans": PLANS}), encoding="utf-8")
            os.symlink(secret, cfg)
            with self.assertRaises(dc.ConfigError) as ctx:
                dc.load_config(self.root)
            self.assertIn("not a regular file inside the repository", str(ctx.exception))
        cfg.unlink()
        self.write(json.dumps({"plans": PLANS}) + " " * (1 << 20))
        with self.assertRaises(dc.ConfigError) as ctx:
            dc.load_config(self.root)
        self.assertIn("larger than", str(ctx.exception))
        self.write("[" * 200000)
        with self.assertRaises(dc.ConfigError):
            dc.load_config(self.root)
        cfg.unlink()
        os.mkfifo(cfg)  # opening it for reading would block: the child would time out
        result = self.load_in_child()
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("CONFIGERROR", result.stdout)
        cfg.unlink()
        os.symlink("/dev/zero", cfg)
        result = self.load_in_child()
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)

    def test_read_inside_opens_then_checks_the_descriptor(self) -> None:
        (self.root / "plan_sync" / "A.md").write_text("# A\n", encoding="utf-8")
        self.assertEqual(dc.read_inside(self.root, "plan_sync/A.md"), ("# A\n", None))
        self.assertEqual(dc.read_inside(self.root, "plan_sync/none.md"), (None, "is missing"))
        self.assertEqual(dc.read_inside(self.root, "plan_sync")[0], None)
        self.assertEqual(dc.read_inside(self.root, "../x")[1], dc.NOT_INSIDE)

    def test_a_file_that_is_not_utf8_is_not_read(self) -> None:
        (self.root / "plan_sync" / "B.md").write_bytes(b"# B caf\xe9\n")
        self.assertEqual(dc.read_inside(self.root, "plan_sync/B.md"), (None, dc.NOT_UTF8))
        (self.root / "plan_sync" / "board.config.json").write_bytes(
            b'{"plans": [{"component": "caf\xe9", "path": "a/plan.json"}]}')
        with self.assertRaises(dc.ConfigError) as ctx:
            dc.load_config(self.root)
        self.assertIn("not valid UTF-8", str(ctx.exception))

    def test_the_read_cap_is_per_call(self) -> None:
        self.assertEqual(dc.READ_CAP, 1 << 20)
        self.assertEqual(dc.PLAN_READ_CAP, 8 << 20)
        big = self.root / "plan_sync" / "big.json"
        big.write_text("{}" + " " * (2 << 20), encoding="utf-8")
        self.assertEqual(dc.read_inside(self.root, "plan_sync/big.json")[0], None)
        self.assertEqual(dc.read_inside(self.root, "plan_sync/big.json", cap=dc.PLAN_READ_CAP)[1], None)
        os.truncate(big, dc.PLAN_READ_CAP + 1)  # sparse: no 8 MiB write
        self.assertIn(str(dc.PLAN_READ_CAP), dc.read_inside(self.root, "plan_sync/big.json", cap=dc.PLAN_READ_CAP)[1])

    def test_explicit_path_overrides_the_default_location(self) -> None:
        other = self.write({"plans": PLANS[:1], "wipLimit": 9}, rel="elsewhere/cfg.json")
        self.assertEqual(dc.load_config(self.root, other)["wipLimit"], 9)

    def test_plan_dirs(self) -> None:
        self.write({"plans": PLANS})
        self.assertEqual(dc.plan_dirs(dc.load_config(self.root)),
                         {"backend": Path("backend/backend_plan"), "frontend": Path("frontend/frontend_plan")})

    def test_templates_dir_is_the_plugins(self) -> None:
        self.assertEqual(dc.TEMPLATES_DIR, SCRIPTS.parent / "skills" / "plan-templates")
        self.assertTrue((dc.TEMPLATES_DIR / "plan.schema.json").is_file())


class FindRootTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.base = Path(self._tmp.name).resolve()

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_git_top_level_from_a_subdirectory(self) -> None:
        repo = self.base / "repo"
        (repo / "a" / "b").mkdir(parents=True)
        subprocess.run(["git", "-C", str(repo), "init", "-q"], check=True, capture_output=True)
        self.assertEqual(dc.find_root(repo / "a" / "b"), repo)
        self.assertEqual(dc.find_root(repo / "a" / "b" / "file.txt"), repo)  # a file: its directory

    def test_a_plain_directory_is_its_own_root(self) -> None:
        plain = self.base / "plain" / "sub"
        plain.mkdir(parents=True)
        self.assertEqual(dc.find_root(plain), plain)
        cwd = os.getcwd()
        os.chdir(plain)
        try:
            self.assertEqual(dc.find_root(), plain)
        finally:
            os.chdir(cwd)


if __name__ == "__main__":
    unittest.main()
