"""Tests for scripts/plan_lint.py's schema and dependency classes (story-56-4 PR 4b, bug-628).

plan_lint reads its status vocabularies from the plugin's skills/plan-templates/plan.schema.json and
validates every configured plan.json against the schema as the `index.schema_violation` class.
Each test builds a throwaway consumer (plan_sync/board.config.json plus plan dirs) under a temp dir.
Run from the plugin root: python3 -m unittest discover -s scripts/tests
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
# These tests are about the per-plan classes: the arch-docs block is switched off (`archDocs: []`) and
# setUp writes a docs-impact map, so a whole-repo run reports nothing for the doc set.
CONFIG = {"plans": [{"component": "backend", "path": "backend/backend_plan/plan.json"},
                    {"component": "frontend", "path": "frontend/frontend_plan/plan.json"}],
          "archDocs": []}
IMPACT = {"rows": [{"glob": "db/schema.prisma", "docs": ["plan_sync/DATABASE.md"], "note": "schema"}]}


class _PlanFixture(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="plan_lint_"))
        (self.tmp / "plan_sync").mkdir()
        self.config(CONFIG)
        (self.tmp / "plan_sync" / "docs-impact.json").write_text(json.dumps(IMPACT), encoding="utf-8")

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
        other = self.config({"plans": [{"component": "api", "path": "backend/backend_plan/plan.json"}], "archDocs": []},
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
        self.assertIn("plan_lint arch-docs", result.stdout)  # the fixture carries the doc set, not `archDocs: []`


DOCS = ("ARCHITECTURE", "FLOWCHART", "DATABASE", "API_CONTRACT", "SECURITY", "LOGGING_CONTRACT")
STARTERS = PLUGIN / "skills" / "arch-docs"


def starter(name: str) -> str:
    """A starter's text after its `---` ruler, as the arch-docs skill's copy loop writes it."""
    return (STARTERS / f"{name}_TEMPLATE.md").read_text(encoding="utf-8").split("\n---\n", 1)[1].lstrip("\n")


class ArchDocsTest(_PlanFixture):
    """The repo-level `plan_lint arch-docs` block: the doc set, its generated markers, generators left
    off while their source exists, and the docs-impact map once a story is done. It runs once per
    whole-repo run (no --plan) and counts in the grand TOTAL and the exit code."""

    def setUp(self) -> None:
        super().setUp()
        self.config({"plans": CONFIG["plans"][:1], "generators": {"schema": "db/schema.prisma", "apiDir": "api"}})
        self.plan("backend", {"epics": [EPIC], "bugs": [BUG]})  # story-1-1 is Done
        for name in DOCS:
            self.write(f"plan_sync/{name}.md", starter(name))
        self.write("plan_sync/api-auth-pins.json", json.dumps({"routes": {"GET /health": "none"}}))
        self.write("db/schema.prisma", "model A {\n  id Int @id\n}\n")
        self.outside = Path(tempfile.mkdtemp(prefix="plan_lint_outside_"))
        self.addCleanup(shutil.rmtree, self.outside, True)
        self.git("init", "-q")
        self.git("add", "-A")

    def git(self, *args: str) -> None:
        subprocess.run(["git", "-C", str(self.tmp), *args], check=True, capture_output=True)

    def write(self, rel: str, text: str) -> Path:
        path = self.tmp / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        return path

    def set_config(self, **changes) -> None:
        cfg = json.loads((self.tmp / "plan_sync" / "board.config.json").read_text(encoding="utf-8"))
        cfg.update(changes)
        self.config(cfg)

    def arch(self) -> tuple[subprocess.CompletedProcess, str]:
        """(the run, its arch-docs block). A timeout fails the test: a FIFO target was opened."""
        result = subprocess.run([sys.executable, str(SCRIPT), "--root", str(self.tmp)], cwd=self.tmp,
                                capture_output=True, text=True, timeout=60)
        block = result.stdout.split("plan_lint arch-docs\n", 1)[-1].split("plan_lint all", 1)[0]
        return result, block if "plan_lint arch-docs\n" in result.stdout else ""

    def assert_issue(self, cls: str, *needles: str) -> str:
        result, block = self.arch()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertRegex(block, rf"arch\.{cls}\s+[1-9]")
        for needle in needles:
            self.assertIn(needle, block)
        self.assertNotIn("Traceback", result.stderr)
        return block

    def test_a_complete_consumer_passes(self) -> None:
        result, block = self.arch()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertRegex(block, r"TOTAL\s+0\n")
        self.assertRegex(result.stdout, r"plan_lint all\n  TOTAL\s+0\n")

    def test_a_missing_doc_names_its_starter(self) -> None:
        (self.tmp / "plan_sync" / "SECURITY.md").unlink()
        self.assert_issue("doc_missing", "plan_sync/SECURITY.md", "skills/arch-docs/SECURITY_TEMPLATE.md")

    def test_an_extra_doc_has_no_starter_but_is_required(self) -> None:
        self.set_config(archDocs=["plan_sync/ARCHITECTURE.md", "plan_sync/ops/RUNBOOK.md"])
        block = self.assert_issue("doc_missing", "plan_sync/ops/RUNBOOK.md")
        self.assertNotIn("RUNBOOK_TEMPLATE", block)

    def test_a_doc_without_a_level_1_heading(self) -> None:
        self.write("plan_sync/FLOWCHART.md", "## Flows\n\nNo title.\n")
        self.assert_issue("doc_missing", "plan_sync/FLOWCHART.md", "level-1 heading",
                          "skills/arch-docs/FLOWCHART_TEMPLATE.md")

    def test_database_missing_a_marker(self) -> None:
        self.write("plan_sync/DATABASE.md", starter("DATABASE").replace("<!-- generated:er:end -->\n", ""))
        self.assert_issue("generated_markers", "plan_sync/DATABASE.md", "<!-- generated:er:end -->")

    def test_database_with_a_marker_twice(self) -> None:
        self.write("plan_sync/DATABASE.md", starter("DATABASE") + "\n<!-- generated:enums:start -->\n")
        self.assert_issue("generated_markers", "<!-- generated:enums:start -->", "2 times")

    def test_api_contract_missing_a_marker(self) -> None:
        self.write("plan_sync/API_CONTRACT.md",
                   starter("API_CONTRACT").replace("<!-- generated:endpoints:start -->\n", ""))
        self.assert_issue("generated_markers", "plan_sync/API_CONTRACT.md", "<!-- generated:endpoints:start -->")

    def test_a_tracked_schema_with_the_generator_off(self) -> None:
        self.set_config(generators={"schema": None, "apiDir": "api"})
        self.assert_issue("generator_off", "generators.schema", "db/schema.prisma")

    def test_the_schema_check_is_skipped_outside_a_git_repository(self) -> None:
        self.set_config(generators={"schema": None, "apiDir": "api"})
        shutil.rmtree(self.tmp / ".git")
        result, block = self.arch()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertRegex(block, r"arch\.generator_off\s+0")

    def test_pinned_routes_with_the_api_generator_off(self) -> None:
        self.set_config(generators={"schema": "db/schema.prisma", "apiDir": None})
        self.assert_issue("generator_off", "generators.apiDir", "plan_sync/api-auth-pins.json")

    def test_docs_impact_missing_or_empty_once_a_story_is_done(self) -> None:
        impact = self.tmp / "plan_sync" / "docs-impact.json"
        impact.unlink()
        self.assert_issue("docs_impact", "plan_sync/docs-impact.json")
        impact.write_text('{"rows": []}', encoding="utf-8")
        self.assert_issue("docs_impact", "plan_sync/docs-impact.json")

    def test_docs_impact_is_not_owed_before_a_story_is_done(self) -> None:
        self.plan("backend", {"epics": [dict(EPIC, status="In Progress", stories=[dict(STORY, status="Planned")])],
                              "bugs": [BUG]})
        impact = self.tmp / "plan_sync" / "docs-impact.json"
        for text in ('{"rows": []}', None):
            if text is None:
                impact.unlink()
            else:
                impact.write_text(text, encoding="utf-8")
            result, block = self.arch()
            self.assertRegex(block, r"arch\.docs_impact\s+0", result.stdout)

    def test_docs_impact_malformed_is_an_issue_not_a_traceback(self) -> None:
        for text in ("{not json", '{"rows": {}}', "[]"):
            self.write("plan_sync/docs-impact.json", text)
            self.assert_issue("docs_impact", "plan_sync/docs-impact.json")

    def test_an_empty_list_switches_the_existence_check_off_with_a_notice(self) -> None:
        self.set_config(archDocs=[])
        for name in DOCS:
            (self.tmp / "plan_sync" / f"{name}.md").unlink()
        result, block = self.arch()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout.count("NOTICE"), 1, result.stdout)
        self.assertIn("archDocs", result.stdout)
        self.assertRegex(block, r"arch\.doc_missing\s+0")

    def test_a_path_outside_the_root_is_a_config_error(self) -> None:
        fifo = self.outside / "outside.md"
        os.mkfifo(fifo)  # opening it would block: a read fails the test by timeout
        for bad in (f"../{self.outside.name}/outside.md", str(fifo)):
            self.set_config(archDocs=[bad])
            result, _ = self.arch()
            self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
            self.assertIn("archDocs", result.stderr)

    def test_a_symlink_out_of_the_root_is_never_followed(self) -> None:
        fifo = self.outside / "SECURITY.md"
        os.mkfifo(fifo)
        (self.tmp / "plan_sync" / "SECURITY.md").unlink()
        os.symlink(fifo, self.tmp / "plan_sync" / "SECURITY.md")
        real = self.outside / "LOGGING_CONTRACT.md"
        real.write_text(starter("LOGGING_CONTRACT"), encoding="utf-8")  # a valid doc, but outside
        (self.tmp / "plan_sync" / "LOGGING_CONTRACT.md").unlink()
        os.symlink(real, self.tmp / "plan_sync" / "LOGGING_CONTRACT.md")
        block = self.assert_issue("doc_missing", "plan_sync/SECURITY.md", "plan_sync/LOGGING_CONTRACT.md",
                                  "not a regular file inside the repository")
        self.assertRegex(block, r"arch\.doc_missing\s+2")

    def test_a_consumer_string_cannot_forge_a_workflow_command(self) -> None:
        self.set_config(archDocs=["plan_sync/x\n::error::forged.md", "plan_sync/y\r::warning file=a::z.md"])
        result, _ = self.arch()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        for line in (result.stdout + result.stderr).splitlines():
            self.assertFalse(line.lstrip().startswith("::"), line)
        self.assertNotIn("::error::", result.stdout + result.stderr)
        self.assertNotIn("::warning", result.stdout + result.stderr)

    def test_arch_docs_must_be_a_list_of_strings(self) -> None:
        for bad in ("plan_sync/ARCHITECTURE.md", [1], {"a": 1}):
            self.set_config(archDocs=bad)
            result, _ = self.arch()
            self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
            self.assertIn("archDocs", result.stderr)

    def test_a_single_plan_run_does_not_check_the_doc_set(self) -> None:
        (self.tmp / "plan_sync" / "SECURITY.md").unlink()
        result = self.lint("backend")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("plan_lint arch-docs", result.stdout)

    def test_fix_never_touches_the_docs(self) -> None:
        self.write("plan_sync/FLOWCHART.md", "no heading\n")
        before = {p: p.read_bytes() for p in (self.tmp / "plan_sync").glob("*.md")}
        self.run_lint("--root", str(self.tmp), "--fix")
        self.assertEqual(before, {p: p.read_bytes() for p in (self.tmp / "plan_sync").glob("*.md")})


if __name__ == "__main__":
    unittest.main()
