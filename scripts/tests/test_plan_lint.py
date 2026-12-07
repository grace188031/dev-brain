"""Tests for scripts/plan_lint.py's schema and dependency classes (story-56-4 PR 4b, bug-628).

plan_lint reads its status vocabularies from the plugin's skills/plan-templates/plan.schema.json and
validates every configured plan.json against the schema as the `index.schema_violation` class.
Each test builds a throwaway consumer (plan_sync/board.config.json plus plan dirs) under a temp dir.
Run from the plugin root: python3 -m unittest discover -s scripts/tests
"""

from __future__ import annotations

import json
import os
import re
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
PLAN_READ_CAP = 8 << 20  # devbrain_config.PLAN_READ_CAP (test_devbrain_config pins the value)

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

    def test_the_v017_call_with_absolute_dirs_and_no_root_still_works(self) -> None:
        """A consumer's own test calls dangling_dependencies(plan, data, {component: absolute dir})."""
        sys.path.insert(0, str(SCRIPT.parent))
        import plan_lint
        self.frontend()
        self.plan("backend", self.deps("frontend/story-1-1", "frontend/story-9-9"))
        dirs = {c: self.tmp / f"{c}/{c}_plan" for c in ("backend", "frontend")}
        data = json.loads((dirs["backend"] / "plan.json").read_text(encoding="utf-8"))
        self.assertEqual(plan_lint.dangling_dependencies("backend", data, dirs),
                         ["backend/story-1-1 -> frontend/story-9-9"])
        (dirs["frontend"] / "plan.json").unlink()   # unreadable: a qualified reference fails closed
        self.assertEqual(len(plan_lint.dangling_dependencies("backend", data, dirs)), 2)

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

    # --- security review: fail-open paths and containment ---

    def strip_markers(self, name: str) -> None:
        self.write(f"plan_sync/{name}.md", re.sub(r"<!-- generated:[a-z]+:(start|end) -->", "", starter(name)))

    def test_an_oversized_plan_still_owes_the_docs_impact_map(self) -> None:
        (self.tmp / "plan_sync" / "docs-impact.json").unlink()
        plan = self.tmp / "backend" / "backend_plan" / "plan.json"
        os.truncate(plan, PLAN_READ_CAP + 1)  # sparse: past plan.json's own cap without writing 8 MiB
        block = self.assert_issue("docs_impact", "plan_sync/docs-impact.json", "while a plan.json cannot be read")
        self.assertNotIn("while a story is Done", block)

    def test_a_database_doc_alias_path_still_checks_the_markers(self) -> None:
        self.strip_markers("DATABASE")
        for alias in ("plan_sync/./DATABASE.md", "plan_sync//DATABASE.md"):
            self.set_config(generators={"schema": "db/schema.prisma", "apiDir": "api", "databaseDoc": alias})
            self.assert_issue("generated_markers", "<!-- generated:er:start -->")

    def test_a_configured_doc_outside_the_list_is_checked_while_its_role_is_listed(self) -> None:
        self.write("docs/db.md", "# DB\n")
        self.set_config(generators={"schema": "db/schema.prisma", "apiDir": "api", "databaseDoc": "docs/db.md"})
        self.assert_issue("generated_markers", "docs/db.md", "<!-- generated:er:start -->")
        (self.tmp / "docs" / "db.md").unlink()
        self.assert_issue("generated_markers", "docs/db.md", "is missing")

    def test_a_role_removed_from_the_list_is_not_marker_checked(self) -> None:
        self.strip_markers("DATABASE")
        self.set_config(archDocs=[f"plan_sync/{n}.md" for n in DOCS if n != "DATABASE"])
        result, block = self.arch()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertRegex(block, r"arch\.generated_markers\s+0")

    def test_generator_doc_keys_are_validated_like_arch_docs(self) -> None:
        for key in ("databaseDoc", "apiContractDoc", "authPins"):
            for bad in (5, ["x"], {"a": 1}, "../outside.md", "/etc/passwd", "plan_sync/../../x.md"):
                self.set_config(generators={"schema": "db/schema.prisma", "apiDir": "api", key: bad})
                result, _ = self.arch()
                self.assertEqual(result.returncode, 2, f"{key}={bad!r}: " + result.stdout + result.stderr)
                self.assertIn(f"generators.{key}", result.stderr)
                self.assertNotIn("Traceback", result.stderr)

    def test_an_auth_pins_read_problem_is_reported(self) -> None:
        self.set_config(generators={"schema": "db/schema.prisma", "apiDir": None})
        pins = self.tmp / "plan_sync" / "api-auth-pins.json"
        for text in ('{"routes": {"GET /x": "A"}}' + " " * (1 << 20), '{"routes": [["GET /x", "A"]]}',
                     '{"routes": "x"}', "[]", "{not json"):
            pins.write_text(text, encoding="utf-8")
            self.assert_issue("generator_off", "plan_sync/api-auth-pins.json")
        pins.unlink()
        result, block = self.arch()
        self.assertRegex(block, r"arch\.generator_off\s+0", result.stdout)

    def test_docs_impact_rows_must_be_complete_objects(self) -> None:
        for rows in ([None], [0], ["x"], [{"glob": ""}], [{"glob": 5, "docs": ["a"], "note": ""}],
                     [{"glob": "db/schema.prisma"}], [{"glob": "db/x", "docs": [], "note": ""}],
                     [{"glob": "db/x", "docs": ["a", ""], "note": ""}], [{"glob": "db/x", "docs": ["a"]}]):
            self.write("plan_sync/docs-impact.json", json.dumps({"rows": rows}))
            self.assert_issue("docs_impact", "plan_sync/docs-impact.json")

    def test_git_config_cannot_run_a_program(self) -> None:
        mark = self.outside / "pwned"
        hook = self.outside / "fsmonitor.sh"
        hook.write_text(f"#!/bin/sh\ntouch '{mark}'\n", encoding="utf-8")
        hook.chmod(0o755)
        self.git("config", "core.fsmonitor", str(hook))
        self.set_config(generators={"schema": None, "apiDir": "api"})  # the ls-files check runs
        self.assert_issue("generator_off", "generators.schema")
        self.assertFalse(mark.exists(), "git ls-files ran core.fsmonitor from the consumer's .git/config")

    def test_an_inherited_git_environment_is_ignored(self) -> None:
        self.set_config(generators={"schema": None, "apiDir": "api"})
        env = dict(os.environ, GIT_DIR=str(self.outside / "nope"), GIT_WORK_TREE=str(self.outside))
        result = subprocess.run([sys.executable, str(SCRIPT), "--root", str(self.tmp)], cwd=self.tmp,
                                capture_output=True, text=True, timeout=60, env=env)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("generators.schema is not set but db/schema.prisma is tracked", result.stdout)

    def test_a_git_failure_inside_a_repository_is_reported(self) -> None:
        self.set_config(generators={"schema": None, "apiDir": "api"})
        shutil.rmtree(self.tmp / ".git")
        (self.tmp / ".git").write_text(f"gitdir: {self.outside / 'missing'}\n", encoding="utf-8")
        self.assert_issue("generator_off", "git ls-files")

    def test_a_title_inside_a_code_fence_does_not_count(self) -> None:
        self.write("plan_sync/SECURITY.md", "```\n# a shell comment, not a title\n```\n")
        self.assert_issue("doc_missing", "plan_sync/SECURITY.md", "level-1 heading")
        self.write("plan_sync/SECURITY.md", "~~~sh\n# x\n~~~\n\n# Security\n")
        result, block = self.arch()
        self.assertRegex(block, r"arch\.doc_missing\s+0", result.stdout)

    def test_a_title_after_a_byte_order_mark_counts(self) -> None:
        self.write("plan_sync/SECURITY.md", "\ufeff# Security\n\nx\n")
        result, block = self.arch()
        self.assertRegex(block, r"arch\.doc_missing\s+0", result.stdout)

    def test_a_line_starting_with_inline_code_is_not_a_fence(self) -> None:
        self.write("plan_sync/SECURITY.md", "```x``` is inline code, not a fence\n\n# Security\n")
        result, block = self.arch()
        self.assertRegex(block, r"arch\.doc_missing\s+0", result.stdout)
        self.write("plan_sync/SECURITY.md", "``` sh\n# x\n```\n")  # a real fence still hides it
        self.assert_issue("doc_missing", "plan_sync/SECURITY.md", "level-1 heading")

    def test_a_doc_that_is_not_utf8_is_unreadable(self) -> None:
        (self.tmp / "plan_sync" / "SECURITY.md").write_bytes(b"# Security caf\xe9\n")
        self.assert_issue("doc_missing", "plan_sync/SECURITY.md", "is not valid UTF-8")

    def hand_written_docs(self) -> None:
        self.write("plan_sync/DATABASE.md", "# Database\n\nHand-written, no generated block.\n")
        self.write("plan_sync/API_CONTRACT.md", "# API Contract\n\nHand-written, no generated block.\n")

    def test_markers_are_not_checked_while_the_generators_are_off(self) -> None:
        cfg = json.loads((self.tmp / "plan_sync" / "board.config.json").read_text(encoding="utf-8"))
        del cfg["generators"]
        self.config(cfg)
        self.hand_written_docs()
        (self.tmp / "plan_sync" / "api-auth-pins.json").unlink()
        self.git("rm", "-q", "--cached", "db/schema.prisma")
        result, block = self.arch()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertRegex(block, r"arch\.generated_markers\s+0")

    def test_each_docs_markers_follow_its_own_generator(self) -> None:
        self.hand_written_docs()
        self.set_config(generators={"schema": "db/schema.prisma", "apiDir": None})
        (self.tmp / "plan_sync" / "api-auth-pins.json").unlink()
        block = self.assert_issue("generated_markers", "plan_sync/DATABASE.md")
        self.assertNotIn("API_CONTRACT", block)
        self.set_config(generators={"schema": None, "apiDir": "api"})
        self.git("rm", "-q", "--cached", "db/schema.prisma")
        block = self.assert_issue("generated_markers", "plan_sync/API_CONTRACT.md")
        self.assertNotIn("DATABASE", block)

    def test_a_checkout_reached_through_git_dir_is_not_skipped(self) -> None:
        """GIT_DIR names a repository elsewhere and the root has no .git: plan_lint does not follow
        GIT_DIR (it strips the redirecting variables), so ls-files fails and that is GIT_FAILED."""
        self.set_config(generators={"schema": None, "apiDir": "api"})
        shutil.rmtree(self.tmp / ".git")
        gitdir = self.outside / "repo.git"
        env = dict(os.environ, GIT_DIR=str(gitdir), GIT_WORK_TREE=str(self.tmp))
        for args in (("init", "-q"), ("add", "-A")):
            subprocess.run(["git", *args], cwd=self.tmp, env=env, check=True, capture_output=True)
        result = subprocess.run([sys.executable, str(SCRIPT), "--root", str(self.tmp)], cwd=self.tmp,
                                capture_output=True, text=True, timeout=60, env=env)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("git ls-files failed", result.stdout)

    def test_git_keeps_its_config_variables_and_drops_the_redirecting_ones(self) -> None:
        sys.path.insert(0, str(SCRIPT.parent))
        from unittest import mock

        import plan_lint  # noqa: E402

        seen = {}

        def fake_run(cmd, **kw):
            seen.update(cmd=cmd, env=kw.get("env"))
            return subprocess.CompletedProcess(cmd, 0, b"db/schema.prisma\0", b"")

        env = {"PATH": os.environ.get("PATH", ""), "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "safe.directory",
               "GIT_CONFIG_VALUE_0": "*", "GIT_CONFIG_GLOBAL": "/x"}
        for name in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
                     "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_COMMON_DIR", "GIT_NAMESPACE", "GIT_CEILING_DIRECTORIES"):
            env[name] = "/elsewhere"
        with mock.patch.dict(os.environ, env, clear=True), mock.patch.object(plan_lint.subprocess, "run", fake_run):
            self.assertEqual(plan_lint.tracked_schemas(self.tmp), (["db/schema.prisma"], False))
        self.assertIn("core.fsmonitor=false", seen["cmd"])
        self.assertFalse([k for k in seen["env"] if k in env and env[k] == "/elsewhere"], seen["env"])
        for name in ("GIT_CONFIG_COUNT", "GIT_CONFIG_KEY_0", "GIT_CONFIG_VALUE_0", "GIT_CONFIG_GLOBAL"):
            self.assertEqual(seen["env"].get(name), env[name])

    def test_deeply_nested_json_is_an_issue_not_a_traceback(self) -> None:
        self.write("plan_sync/docs-impact.json", "[" * 200000)
        self.assert_issue("docs_impact", "plan_sync/docs-impact.json")
        self.write("plan_sync/board.config.json", "[" * 200000)
        result, _ = self.arch()
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertNotIn("Traceback", result.stderr)


def output_lines(result: subprocess.CompletedProcess) -> list[str]:
    return (result.stdout + result.stderr).splitlines()


class PlanLintHostileInputTest(_PlanFixture):
    """Everything under --root is pull-request content: it is read contained and capped, printed sanitised."""

    HOSTILE_COMPONENT = "backend\n::error file=app.py,line=1::forged\n  TOTAL                                  0"

    def setUp(self) -> None:
        super().setUp()
        self.outside = Path(tempfile.mkdtemp(prefix="plan_lint_outside_"))
        self.addCleanup(shutil.rmtree, self.outside, True)
        self.plans = self.tmp / "backend" / "backend_plan"

    def assert_no_command(self, result: subprocess.CompletedProcess, blocks: int | None = None) -> None:
        lines = output_lines(result)
        for line in lines:
            self.assertFalse(line.lstrip().startswith("::"), line)
            self.assertNotIn("::", line)
        self.assertNotIn("Traceback", result.stderr)
        if blocks is not None:  # one TOTAL line per block, and none forged
            totals = [ln for ln in lines if ln.lstrip().startswith("TOTAL")]
            self.assertEqual(len(totals), blocks, "\n".join(lines))

    def test_a_component_name_cannot_forge_a_command_or_a_total(self) -> None:
        self.config({"plans": [{"component": self.HOSTILE_COMPONENT, "path": "backend/backend_plan/plan.json"}],
                     "archDocs": []})
        self.plan("backend", {"epics": [EPIC], "bugs": [BUG]})
        result = self.run_lint("--root", str(self.tmp))
        self.assert_no_command(result, blocks=3)  # the plan, arch-docs, all
        result = self.run_lint("--root", str(self.tmp), "--plan", "nope")
        self.assertEqual(result.returncode, 2)
        self.assert_no_command(result)

    def test_ids_dependencies_and_file_names_cannot_forge_a_command(self) -> None:
        story = dict(STORY, dependencies=["x\n::add-mask::Done", "a:::b"])
        hostile = {"id": "story-9-9-\n::warning::forged-from-id", "title": "t", "status": "Planned\n::error::s"}
        self.plan("backend", {"epics": [dict(EPIC, stories=[story, hostile])], "bugs": [BUG]})
        (self.plans / "stories" / "zz\n::stop-commands::tok\n.md").write_text("x", encoding="utf-8")
        (self.plans / "stories" / "‮evil.md").write_text("x", encoding="utf-8")
        result = self.run_lint("--root", str(self.tmp), "--plan", "backend")
        self.assertEqual(result.returncode, 1)
        self.assert_no_command(result, blocks=1)
        self.assertNotIn("‮", result.stdout)

    def test_a_config_error_cannot_forge_a_command(self) -> None:
        self.config({"plans": [{"component": "x\n::error::c", "path": "x\n::error::p/../../plan.json"}]})
        result = self.run_lint("--root", str(self.tmp))
        self.assertEqual(result.returncode, 2)
        self.assert_no_command(result)

    def test_a_story_file_symlinked_out_is_not_read(self) -> None:
        self.plan("backend", {"epics": [EPIC], "bugs": [BUG]})
        secret = self.outside / "s.md"
        secret.write_text("# t\nStatus: LEAKED-OUTSIDE-CONTENT-12345\n", encoding="utf-8")
        target = self.plans / "stories" / "story-1-1-set-up.md"
        target.unlink()
        os.symlink(secret, target)
        result = self.lint("backend")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertNotIn("LEAKED", result.stdout + result.stderr)
        self.assertRegex(result.stdout, r"index\.unreadable_file\s+1")
        self.assertIn("stories/story-1-1-set-up.md is not a regular file inside the repository", result.stdout)

    def test_a_stories_directory_symlinked_out_is_not_walked(self) -> None:
        self.plan("backend", {"epics": [EPIC], "bugs": [BUG]})
        (self.outside / "story-1-1-set-up.md").write_text("# t\nStatus: LEAKED-DIR-12345\n", encoding="utf-8")
        shutil.rmtree(self.plans / "stories")
        os.symlink(self.outside, self.plans / "stories")
        result = self.lint("backend")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertNotIn("LEAKED", result.stdout + result.stderr)
        self.assertRegex(result.stdout, r"index\.unreadable_file\s+1")

    def test_a_fifo_story_file_does_not_hang(self) -> None:
        self.plan("backend", {"epics": [EPIC], "bugs": [BUG]})
        target = self.plans / "stories" / "story-1-1-set-up.md"
        target.unlink()
        os.mkfifo(target)
        result = subprocess.run([sys.executable, str(SCRIPT), "--root", str(self.tmp), "--plan", "backend"],
                                capture_output=True, text=True, timeout=60)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertRegex(result.stdout, r"index\.unreadable_file\s+1")

    def test_an_unreadable_plan_json_is_an_issue_not_a_traceback(self) -> None:
        self.plan("backend", {"epics": [EPIC], "bugs": [BUG]})
        plan = self.plans / "plan.json"
        cases = {"oversized": lambda: os.truncate(plan, PLAN_READ_CAP + 1),  # sparse, past the 8 MiB cap
                 "symlink out": lambda: (plan.unlink(), (self.outside / "p.json").write_text("{}"),
                                         os.symlink(self.outside / "p.json", plan)),
                 "fifo": lambda: (plan.unlink(), os.mkfifo(plan)),
                 "deeply nested": lambda: (plan.unlink(), plan.write_text("[" * 200000)),
                 "missing": lambda: plan.unlink()}
        for name, make in cases.items():
            if plan.is_symlink() or plan.exists():
                plan.unlink()
            self.plan("backend", {"epics": [EPIC], "bugs": [BUG]})
            make()
            result = subprocess.run([sys.executable, str(SCRIPT), "--root", str(self.tmp), "--plan", "backend"],
                                    capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 1, name + ": " + result.stdout + result.stderr)
            self.assertRegex(result.stdout, r"index\.unreadable_file\s+1", name)
            self.assertNotIn("Traceback", result.stderr, name)

    def test_fix_never_rewrites_a_plan_it_cannot_decode(self) -> None:
        """A Latin-1 plan.json with a story missing its `file` field: --fix would write the lossy
        text back. It is an unreadable file instead, and its bytes stay as they were."""
        story = {k: v for k, v in STORY.items() if k != "file"}
        data = {"epics": [dict(EPIC, title="Caf\u00e9", stories=[story])], "bugs": [BUG]}
        plan = self.plans / "plan.json"
        self.plan("backend", data)
        plan.write_bytes((json.dumps(data, indent=2, ensure_ascii=False) + "\n").encode("latin-1"))
        before = plan.read_bytes()
        result = self.run_lint("--root", str(self.tmp), "--plan", "backend", "--fix", "--details")
        self.assertEqual(plan.read_bytes(), before)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertNotIn("--fix: backfilled", result.stdout)
        self.assertRegex(result.stdout, r"index\.unreadable_file\s+1")
        self.assertIn("plan.json is not valid UTF-8", result.stdout)

    def test_a_story_file_that_is_not_utf8_is_unreadable(self) -> None:
        self.plan("backend", {"epics": [EPIC], "bugs": [BUG]})
        (self.plans / "stories" / "story-1-1-set-up.md").write_bytes(b"# x\n\nStatus: Done \xff\n\n## Goal\n")
        result = self.lint("backend")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertRegex(result.stdout, r"index\.unreadable_file\s+1")
        self.assertIn("story-1-1-set-up.md is not valid UTF-8", result.stdout)

    def test_a_plan_over_one_mib_is_read(self) -> None:
        """plan.json has its own cap (PLAN_READ_CAP, 8 MiB): real indexes pass 300 KB and grow."""
        self.plan("backend", {"epics": [EPIC], "bugs": [BUG]})
        plan = self.plans / "plan.json"
        plan.write_text(plan.read_text(encoding="utf-8").rstrip() + " " * (2 << 20) + "\n", encoding="utf-8")
        result = self.lint("backend")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertRegex(result.stdout, r"index\.unreadable_file\s+0")

    def test_a_legacy_runner_command_cannot_survive(self) -> None:
        self.plan("backend", {"epics": [EPIC], "bugs": [BUG]})
        for name in ("x ##[error]forged.md", "y ###[[warning]z.md", "z #####[[[group]q.md"):
            (self.plans / "bugs" / name).write_text("x", encoding="utf-8")
        result = self.run_lint("--root", str(self.tmp), "--plan", "backend")
        self.assertEqual(result.returncode, 1)
        self.assert_no_command(result, blocks=1)
        for line in output_lines(result):
            self.assertNotIn("##[", line)
        self.assertIn("forged", result.stdout)  # reported, not dropped

    def test_wrong_typed_plan_content_is_an_issue_not_a_traceback(self) -> None:
        for data in ({"epics": 5, "bugs": []}, {"epics": [dict(EPIC, stories=["x"])], "bugs": [BUG]},
                     {"epics": [dict(EPIC, stories=[dict(STORY, id=5, status=7, file=3, dependencies=9)])]},
                     {"epics": [], "bugs": [None, "x", dict(BUG, id=["l"])]}, [1, 2], "x"):
            self.plan("backend", data)
            result = self.lint("backend")
            self.assertEqual(result.returncode, 1, repr(data) + result.stdout + result.stderr)
            self.assertNotIn("Traceback", result.stderr, repr(data))
            self.assertRegex(result.stdout, r"index\.schema_violation\s+[1-9]", repr(data))

    def test_an_unexpected_error_prints_the_class_only_and_fails(self) -> None:
        sys.path.insert(0, str(SCRIPT.parent))
        import contextlib
        import io

        import plan_lint  # noqa: E402

        self.plan("backend", {"epics": [EPIC], "bugs": [BUG]})
        original = plan_lint.lint

        def boom(*_a, **_k):
            raise RuntimeError("::error::secret consumer text")

        plan_lint.lint = boom
        out, err = io.StringIO(), io.StringIO()
        try:
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                rc = plan_lint.main(["--root", str(self.tmp), "--plan", "backend"])
        finally:
            plan_lint.lint = original
        self.assertNotEqual(rc, 0)
        self.assertIn("RuntimeError", err.getvalue())
        self.assertNotIn("secret", out.getvalue() + err.getvalue())

    def test_shown_neutralises_every_command_and_format_character(self) -> None:
        sys.path.insert(0, str(SCRIPT.parent))
        import plan_lint  # noqa: E402

        for raw in ("a:::b", "::::", "x ::y", "‮evil", "a\x85b", "a​b", "\ud800", "a\r\nb"):
            text = plan_lint.shown(raw)
            self.assertNotIn("::", text, repr(raw))
            for ch in text:
                self.assertNotIn(__import__("unicodedata").category(ch), ("Cc", "Cf", "Cs", "Zl", "Zp"), repr(raw))
        for raw in ("##[error]x", "a ##[warning]b", "###[[x", "##[##[", "#" * 7 + "[" * 3, "::##[::"):
            text = plan_lint.shown(raw)
            self.assertNotIn("##[", text, repr(raw))
            self.assertNotIn("::", text, repr(raw))
        long = "x" * 900
        self.assertEqual(plan_lint.shown(long, limit=2000), long)  # a long legitimate item is kept whole
        cut = plan_lint.shown("y" * 5000)
        self.assertLess(len(cut), 5000)
        self.assertIn("more characters", cut)  # a visible truncation marker


class ArchDocsCopyLoopTest(unittest.TestCase):
    """The arch-docs skill's copy loop never overwrites an existing doc and never writes through a symlink."""

    def loop(self) -> str:
        text = (STARTERS / "SKILL.md").read_text(encoding="utf-8")
        match = re.search(r"^ {4}for d in .*?^ {4}done$", text, re.MULTILINE | re.DOTALL)
        self.assertIsNotNone(match, "the copy loop is missing from skills/arch-docs/SKILL.md")
        return "\n".join(line[4:] for line in match.group(0).splitlines())

    def test_the_loop_skips_existing_docs_and_symlinks(self) -> None:
        self.assertIn("never overwrite an existing doc", (STARTERS / "SKILL.md").read_text(encoding="utf-8"))
        for shell in ("bash", "zsh"):
            if shutil.which(shell) is None:
                continue
            with self.subTest(shell=shell), tempfile.TemporaryDirectory() as tmp:
                work, outside = Path(tmp) / "repo", Path(tmp) / "outside"
                (work / "plan_sync").mkdir(parents=True)
                outside.mkdir()
                (work / "plan_sync" / "SECURITY.md").write_text("PRECIOUS\n", encoding="utf-8")
                victim = outside / "victim.txt"
                victim.write_text("victim original\n", encoding="utf-8")
                os.symlink(victim, work / "plan_sync" / "FLOWCHART.md")
                os.symlink(outside / "absent.md", work / "plan_sync" / "DATABASE.md")  # dangling
                run = subprocess.run([shell, "-e", "-c", self.loop()], cwd=work, capture_output=True, text=True,
                                     env=dict(os.environ, CLAUDE_PLUGIN_ROOT=str(PLUGIN)), timeout=60)
                self.assertEqual(run.returncode, 0, run.stderr)
                self.assertEqual((work / "plan_sync" / "SECURITY.md").read_text(encoding="utf-8"), "PRECIOUS\n")
                self.assertEqual(victim.read_text(encoding="utf-8"), "victim original\n")
                self.assertFalse((outside / "absent.md").exists())
                for name in ("ARCHITECTURE", "API_CONTRACT", "LOGGING_CONTRACT"):
                    self.assertEqual((work / "plan_sync" / f"{name}.md").read_text(encoding="utf-8"), starter(name))


if __name__ == "__main__":
    unittest.main()
