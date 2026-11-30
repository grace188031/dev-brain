"""Tests for scripts/plan_lint.py's schema and dependency classes (story-56-4 PR 4b, bug-628).

plan_lint reads its status vocabularies from the plugin's skills/plan-templates/plan.schema.json and
validates every configured plan.json against the schema as the `index.schema_violation` class.
Each test builds a throwaway consumer (plan_sync/board.config.json plus plan dirs) under a temp dir.
Run from the plugin root: python3 -m unittest discover -s scripts/tests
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
PLUGIN = HERE.parents[1]
SCRIPT = PLUGIN / "scripts" / "plan_lint.py"
SCHEMA = PLUGIN / "skills" / "plan-templates" / "plan.schema.json"
CONSUMER = HERE / "fixtures" / "consumer"

STORY = {"id": "story-1-1", "title": "Set up", "component": "backend", "status": "Done", "priority": "P1",
         "storyPoints": "S", "dependencies": [], "file": "stories/story-1-1-set-up.md"}
EPIC = {"id": "epic-1", "title": "Foundation", "component": "backend", "status": "Done", "priority": "P1",
        "file": "epics/epic-1-foundation.md", "stories": [STORY]}
BUG = {"id": "bug-7", "title": "A bug", "component": "backend", "status": "Fixed", "priority": "P2",
       "effort": "S", "created": "2026-01-02", "file": "bugs/bug-7-a-bug.md"}
CONFIG = {"plans": [{"component": "backend", "path": "backend/backend_plan/plan.json"},
                    {"component": "frontend", "path": "frontend/frontend_plan/plan.json"}]}


class _PlanFixture(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="plan_lint_"))
        (self.tmp / "plan_sync").mkdir()
        self.config(CONFIG)

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    def config(self, data: dict, rel: str = "plan_sync/board.config.json") -> Path:
        path = self.tmp / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
        return path

    def plan(self, comp: str, data: dict) -> None:
        root = self.tmp / f"{comp}/{comp}_plan"
        for rel, status in (("stories/story-1-1-set-up.md", "Done"), ("bugs/bug-7-a-bug.md", "Fixed"),
                            ("epics/epic-1-foundation.md", "Done")):
            (root / rel).parent.mkdir(parents=True, exist_ok=True)
            (root / rel).write_text(f"# x\n\nStatus: {status}\n\n## Goal\n\nx\n", encoding="utf-8")
        (root / "plan.json").write_text(json.dumps(data, indent=2, ensure_ascii=True) + "\n", encoding="utf-8")

    def run_lint(self, *args: str, cwd: Path | None = None) -> subprocess.CompletedProcess:
        return subprocess.run([sys.executable, str(SCRIPT), *args], cwd=cwd or self.tmp,
                              capture_output=True, text=True)

    def lint(self, comp: str) -> subprocess.CompletedProcess:
        return self.run_lint("--root", str(self.tmp), "--plan", comp, "--details")


class PlanLintSchemaTest(_PlanFixture):
    def test_vocabularies_come_from_the_schema(self) -> None:
        sys.path.insert(0, str(SCRIPT.parent))
        import plan_lint  # noqa: E402

        schema = json.loads(SCHEMA.read_text(encoding="utf-8"))
        self.assertEqual(plan_lint.STORY_VOCAB, set(schema["$defs"]["storyStatus"]["enum"]))
        self.assertEqual(plan_lint.BUG_VOCAB, set(schema["$defs"]["bugStatus"]["enum"]))
        self.assertEqual(plan_lint.SCHEMA, SCHEMA)

    def test_a_clean_index_passes(self) -> None:
        self.plan("backend", {"epics": [EPIC], "bugs": [BUG]})
        result = self.lint("backend")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertRegex(result.stdout, r"index\.schema_violation\s+0")
        self.assertRegex(result.stdout, r"TOTAL\s+0\n")

    def test_a_prose_key_or_bad_value_fails_the_backend_index(self) -> None:
        bad_story = dict(STORY, description="prose that belongs in the md", storyPoints="huge")
        self.plan("backend", {"epics": [dict(EPIC, stories=[bad_story])], "bugs": [dict(BUG, created="2026-1-2")]})
        result = self.lint("backend")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("extra key description", result.stdout)
        self.assertIn("'huge' not in", result.stdout)
        self.assertIn("2026-1-2", result.stdout)

    def test_the_frontend_index_is_schema_checked_too(self) -> None:
        fe_story = dict(STORY, component="frontend", description="legacy prose")
        self.plan("frontend", {"epics": [dict(EPIC, component="frontend", stories=[fe_story])],
                               "bugs": [dict(BUG, component="frontend")]})
        result = self.lint("frontend")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("extra key description", result.stdout)


class PlanLintDependencyTest(_PlanFixture):
    """bug-628: `index.dangling_dependency` resolves every dependency the way /dev-brain:find-next does.

    A qualified `<component>/` dependency names that configured plan; a bare id may be a story or a bug
    of any plan. The other plan is read from the same root; a qualified reference into a missing plan is
    dangling (fail closed).
    """

    def deps(self, *deps: str) -> dict:
        return {"epics": [dict(EPIC, stories=[dict(STORY, dependencies=list(deps))])], "bugs": [BUG]}

    def frontend(self) -> None:
        fe_story = dict(STORY, component="frontend")
        self.plan("frontend", {"epics": [dict(EPIC, component="frontend", stories=[fe_story])],
                               "bugs": [dict(BUG, component="frontend")]})

    def test_resolved_dependencies_pass(self) -> None:
        self.frontend()
        self.plan("backend", self.deps("bug-7", "backend/bug-7", "frontend/story-1-1"))
        result = self.lint("backend")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertRegex(result.stdout, r"index\.dangling_dependency\s+0")

    def test_an_unfiled_story_is_dangling(self) -> None:
        self.plan("backend", self.deps("story-9-9"))
        result = self.lint("backend")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertRegex(result.stdout, r"index\.dangling_dependency\s+1")
        self.assertIn("backend/story-1-1 -> story-9-9", result.stdout)

    def test_a_qualified_id_must_exist_in_the_named_plan(self) -> None:
        self.frontend()
        self.plan("backend", self.deps("frontend/story-9-9", "frontend/bug-8"))
        result = self.lint("backend")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertRegex(result.stdout, r"index\.dangling_dependency\s+2")

    def test_a_failure_names_the_dependency_without_details(self) -> None:
        self.plan("backend", self.deps("story-9-9"))
        result = self.run_lint("--root", str(self.tmp), "--plan", "backend")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("backend/story-1-1 -> story-9-9", result.stdout)

    def test_a_qualified_reference_into_a_missing_plan_is_dangling(self) -> None:
        self.plan("backend", self.deps("frontend/story-1-1"))
        result = self.lint("backend")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("backend/story-1-1 -> frontend/story-1-1", result.stdout)

    def test_a_bare_id_resolves_through_the_other_plan(self) -> None:
        fe_story = dict(STORY, component="frontend", dependencies=["bug-7"])
        self.plan("frontend", {"epics": [dict(EPIC, component="frontend", stories=[fe_story])], "bugs": []})
        self.plan("backend", {"epics": [EPIC], "bugs": [BUG]})
        result = self.lint("frontend")
        self.assertRegex(result.stdout, r"index\.dangling_dependency\s+0")
        # The fixture writes bug-7's md into a plan with no bugs; that is the only other issue.
        self.assertRegex(result.stdout, r"bug\.file_without_entry\s+1")
        self.assertRegex(result.stdout, r"TOTAL\s+1\n")

    def test_the_frontend_plan_is_checked_too(self) -> None:
        fe_story = dict(STORY, component="frontend", dependencies=["backend/story-56-14"])
        self.plan("frontend", {"epics": [dict(EPIC, component="frontend", stories=[fe_story])],
                               "bugs": [dict(BUG, component="frontend")]})
        self.plan("backend", {"epics": [EPIC], "bugs": [BUG]})
        result = self.lint("frontend")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("frontend/story-1-1 -> backend/story-56-14", result.stdout)

    def test_a_plan_name_that_is_not_a_configured_component_is_dangling(self) -> None:
        self.plan("backend", self.deps("other/story-1-1"))
        result = self.lint("backend")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("backend/story-1-1 -> other/story-1-1", result.stdout)


class PlanLintConfigTest(_PlanFixture):
    """--root, --config and --plan come from the consumer's configuration, never from the script's location."""

    def test_default_lints_every_configured_plan_in_order(self) -> None:
        self.plan("backend", {"epics": [EPIC], "bugs": [BUG]})
        fe_story = dict(STORY, component="frontend", dependencies=["story-9-9"])
        self.plan("frontend", {"epics": [dict(EPIC, component="frontend", stories=[fe_story])],
                               "bugs": [dict(BUG, component="frontend")]})
        result = self.run_lint("--root", str(self.tmp))
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertLess(result.stdout.index("plan_lint backend"), result.stdout.index("plan_lint frontend"))
        self.assertIn("plan_lint all", result.stdout)
        self.assertRegex(result.stdout, r"plan_lint all\n  TOTAL\s+1\n")

    def test_root_defaults_to_the_cwd_when_it_is_not_a_git_checkout(self) -> None:
        self.plan("backend", {"epics": [EPIC], "bugs": [BUG]})
        self.config({"plans": CONFIG["plans"][:1]})
        result = self.run_lint("--plan", "backend", cwd=self.tmp)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        result = self.run_lint("--plan", "backend", cwd=PLUGIN)  # the plugin is not a consumer
        self.assertNotEqual(result.returncode, 0)

    def test_root_defaults_to_the_git_top_level(self) -> None:
        self.plan("backend", {"epics": [EPIC], "bugs": [BUG]})
        self.config({"plans": CONFIG["plans"][:1]})
        subprocess.run(["git", "-C", str(self.tmp), "init", "-q"], check=True, capture_output=True)
        result = self.run_lint("--plan", "backend", cwd=self.tmp / "backend" / "backend_plan" / "stories")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_config_option_names_another_file(self) -> None:
        self.plan("backend", {"epics": [EPIC], "bugs": [BUG]})
        other = self.config({"plans": [{"component": "api", "path": "backend/backend_plan/plan.json"}]},
                            rel="elsewhere/board.json")
        result = self.run_lint("--root", str(self.tmp), "--config", str(other))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("plan_lint api", result.stdout)
        self.assertNotIn("plan_lint backend", result.stdout)

    def test_an_unknown_plan_or_a_missing_config_exits_2(self) -> None:
        self.plan("backend", {"epics": [EPIC], "bugs": [BUG]})
        result = self.lint("nope")
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("not a configured plan", result.stderr)
        (self.tmp / "plan_sync" / "board.config.json").unlink()
        result = self.lint("backend")
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("board.config.json", result.stderr)

    def test_the_shipped_consumer_fixture_is_clean(self) -> None:
        """CI runs exactly this: the fixture consumer lints to TOTAL 0."""
        result = self.run_lint("--root", str(CONSUMER), cwd=PLUGIN)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertRegex(result.stdout, r"plan_lint all\n  TOTAL\s+0\n")


if __name__ == "__main__":
    unittest.main()
