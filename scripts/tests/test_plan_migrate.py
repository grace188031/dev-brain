"""Tests for scripts/plan_migrate.py (story-56-4 PR 1).

Run from the plugin root:
    python3 -m unittest discover -s scripts/tests

Each test copies the fixture plan (tests/fixtures/plan_migrate/backend/backend_plan) into a
throwaway consumer git repository with its own plan_sync/board.config.json, runs the migrator
there with --root, and reads the result. plan.json output is checked against the plugin's
skills/plan-templates/plan.schema.json with plan_migrate.validate (type, required, enum, pattern,
properties, additionalProperties, items, $ref), the subset the schema uses.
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
SCRIPTS = HERE.parent
PLUGIN = SCRIPTS.parent
SCRIPT = SCRIPTS / "plan_migrate.py"
SCHEMA = PLUGIN / "skills" / "plan-templates" / "plan.schema.json"
FIXTURE = HERE / "fixtures" / "plan_migrate"
PLAN = Path("backend/backend_plan")
CONFIG = {"plans": [{"component": "backend", "path": "backend/backend_plan/plan.json"},
                    {"component": "frontend", "path": "frontend/frontend_plan/plan.json"}]}

sys.path.insert(0, str(SCRIPTS))
import plan_migrate  # noqa: E402

validate = plan_migrate.validate  # fullmatch with ASCII classes (#1876 review)


def git(repo: Path, *args: str) -> str:
    return subprocess.run(
        ["git", "-C", str(repo), *args], check=True, capture_output=True, text=True
    ).stdout


class PlanMigrateTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="plan_migrate_"))
        shutil.copytree(FIXTURE, self.tmp, dirs_exist_ok=True)
        (self.tmp / "plan_sync").mkdir()
        (self.tmp / "plan_sync" / "board.config.json").write_text(json.dumps(CONFIG, indent=2) + "\n",
                                                                  encoding="utf-8")
        git(self.tmp, "init", "-q")
        git(self.tmp, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "add", "-A")
        git(
            self.tmp,
            "-c", "user.name=t", "-c", "user.email=t@example.invalid",
            "commit", "-q", "-m", "fixture",
        )
        self.plan = self.tmp / PLAN

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    def run_migrate(self, *args: str, root_flag: str = "--root") -> subprocess.CompletedProcess:
        return subprocess.run(
            [sys.executable, str(SCRIPT), "--plan", "backend", root_flag, str(self.tmp), *args],
            capture_output=True,
            text=True,
        )

    def snapshot(self) -> dict[str, bytes]:
        return {
            str(p.relative_to(self.tmp)): p.read_bytes()
            for p in sorted(self.plan.rglob("*"))
            if p.is_file()
        }

    def apply(self) -> subprocess.CompletedProcess:
        """A reviewed dry run writes the record; the apply must match it."""
        record = str(self.tmp / "record.json")
        dry = self.run_migrate("--dry-run", "--record", record)
        self.assertEqual(dry.returncode, 0, dry.stdout + dry.stderr)
        result = self.run_migrate("--record", record)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result

    def commit(self) -> None:
        git(self.tmp, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "add", "-A")
        git(
            self.tmp,
            "-c", "user.name=t", "-c", "user.email=t@example.invalid",
            "commit", "-q", "-m", "run",
        )

    def md(self, rel: str) -> str:
        return (self.plan / rel).read_text(encoding="utf-8")

    def data(self) -> dict:
        return json.loads((self.plan / "plan.json").read_text(encoding="utf-8"))

    # --- the five properties the plan asks for -------------------------------

    def test_dry_run_writes_nothing_and_reports(self) -> None:
        before = self.snapshot()
        result = self.run_migrate("--dry-run")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.snapshot(), before)
        self.assertIn("USER DECISIONS", result.stdout)
        self.assertRegex(result.stdout, r"story\.storyPoints: \d+ changed")
        self.assertNotRegex(result.stdout, r"TOTAL changes: 0\b")

    def test_second_run_changes_nothing(self) -> None:
        self.apply()
        self.commit()
        first = self.snapshot()
        second = self.apply()
        self.assertIn("TOTAL changes: 0", second.stdout)
        self.assertEqual(self.snapshot(), first)

    def test_output_validates_against_schema(self) -> None:
        self.apply()
        schema = json.loads(SCHEMA.read_text(encoding="utf-8"))
        self.assertEqual(validate(self.data(), schema, schema), [])
        raw = (self.plan / "plan.json").read_text(encoding="utf-8")
        self.assertEqual(raw, json.dumps(json.loads(raw), indent=2, ensure_ascii=True) + "\n")

    def test_schema_rejects_extra_keys_and_bad_values(self) -> None:
        schema = json.loads(SCHEMA.read_text(encoding="utf-8"))
        data = json.loads((self.plan / "plan.json").read_text(encoding="utf-8"))
        errors = "\n".join(validate(data, schema, schema))
        self.assertIn("extra key description", errors)
        self.assertIn("'Removed' not in", errors)
        self.assertIn("missing component", errors)

    def test_prose_is_appended_before_the_key_is_dropped(self) -> None:
        self.apply()
        story = self.md("stories/story-1-2-wire-api.md")
        self.assertIn("## Goal", story)
        self.assertIn("every request persists its session row", story)
        notes = self.md("stories/story-2-1-score-fluency.md")
        self.assertIn("## Notes (from plan.json)", notes)
        self.assertIn("feature flag before launch", notes)
        bug = self.md("bugs/bug-41-no-size.md")
        self.assertIn("## Affected files", bug)
        self.assertIn("app/routes/score.py", bug)
        entries = [s for e in self.data()["epics"] for s in e["stories"]]
        self.assertTrue(all("description" not in s and "notes" not in s for s in entries))

    def test_json_part_refuses_to_drop_unrescued_prose(self) -> None:
        before = self.snapshot()
        result = self.run_migrate("--dry-run", "--part", "json")
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("story-1-2", result.stdout)
        self.assertIn("description", result.stdout)
        self.assertEqual(self.snapshot(), before)

    def test_unmappable_status_exits_2(self) -> None:
        path = self.plan / "plan.json"
        path.write_text(
            path.read_text(encoding="utf-8").replace('"Reverted"', '"Wobbly"'),
            encoding="utf-8",
        )
        self.commit()
        before = self.snapshot()
        result = self.run_migrate("--dry-run", "--record", str(self.tmp / "record.json"))
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("Wobbly", result.stdout)
        self.assertFalse((self.tmp / "record.json").exists())  # no record for a run that cannot migrate
        self.assertEqual(self.snapshot(), before)

    def test_apply_needs_a_clean_plan_dir(self) -> None:
        record = str(self.tmp / "record.json")
        self.run_migrate("--dry-run", "--record", record)
        bug = self.plan / "bugs" / "bug-41-no-size.md"
        cases = {
            "unstaged": lambda: bug.write_text("# dirty\n", encoding="utf-8"),
            "staged": lambda: (bug.write_text("# dirty\n", encoding="utf-8"), git(self.tmp, "add", str(bug))),
            "untracked": lambda: (self.plan / "bugs" / "bug-43-new.md").write_text("# new\n", encoding="utf-8"),
        }
        for name, dirty in cases.items():
            git(self.tmp, "reset", "-q", "--hard")
            git(self.tmp, "clean", "-qfd", "--", str(PLAN))
            before = self.snapshot()
            dirty()
            dirtied = self.snapshot()
            result = self.run_migrate("--record", record)
            self.assertEqual(result.returncode, 1, name + result.stdout)
            self.assertIn("clean", result.stdout, name)
            self.assertEqual(self.snapshot(), dirtied, name)
            self.assertNotEqual(dirtied, before, name)

    def test_apply_needs_a_record(self) -> None:
        before = self.snapshot()
        result = self.run_migrate()
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("--record", result.stdout)
        self.assertEqual(self.snapshot(), before)

    def test_apply_refuses_when_the_plan_moved_after_the_dry_run(self) -> None:
        record = str(self.tmp / "record.json")
        self.run_migrate("--dry-run", "--record", record)
        bug = self.plan / "bugs" / "bug-41-no-size.md"
        bug.write_text(bug.read_text(encoding="utf-8").replace("Nobody sized it.", "Sized later."), encoding="utf-8")
        self.commit()
        before = self.snapshot()
        result = self.run_migrate("--record", record)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("REFUSED", result.stdout)
        self.assertIn("bug-41-no-size.md: changed since the dry run", result.stdout)
        self.assertEqual(self.snapshot(), before)

    # --- mapping rules --------------------------------------------------------

    def test_index_values(self) -> None:
        result = self.apply()
        data = self.data()
        epics = {e["id"]: e for e in data["epics"]}
        stories = {s["id"]: s for e in data["epics"] for s in e["stories"]}
        bugs = {b["id"]: b for b in data["bugs"]}
        self.assertEqual(list(bugs), ["bug-12", "bug-40", "bug-41", "bug-42"])
        self.assertEqual(bugs["bug-12"]["status"], "Fixed")
        self.assertEqual(bugs["bug-12"]["effort"], "XS")
        self.assertEqual(bugs["bug-12"]["created"], "2026-02-03")
        self.assertEqual(bugs["bug-12"]["file"], "bugs/bug-012-webhook-drops-events.md")
        self.assertEqual(bugs["bug-40"]["status"], "Open")
        self.assertEqual(bugs["bug-40"]["effort"], "L")
        self.assertEqual(bugs["bug-40"]["component"], "frontend")
        self.assertEqual(bugs["bug-41"]["effort"], "S")
        self.assertEqual(bugs["bug-41"]["component"], "backend")
        self.assertRegex(bugs["bug-41"]["created"], r"^\d{4}-\d{2}-\d{2}$")
        self.assertEqual(
            list(bugs["bug-41"]),
            ["id", "title", "component", "status", "priority", "effort", "created", "file"],
        )
        self.assertEqual(stories["story-1-2"]["storyPoints"], "S")
        self.assertEqual(stories["story-1-2"]["priority"], "P2")
        self.assertEqual(
            stories["story-1-2"]["dependencies"], ["story-1-1", "frontend/story-50-2"]
        )
        self.assertEqual(stories["story-2-1"]["storyPoints"], "M")
        self.assertEqual(stories["story-3-1"]["component"], "root")
        self.assertEqual(
            list(stories["story-1-1"]),
            ["id", "title", "component", "status", "priority", "storyPoints", "dependencies", "file"],
        )
        self.assertEqual(epics["epic-2"]["status"], "Planned")
        self.assertEqual(epics["epic-3"]["status"], "Done")
        self.assertEqual(epics["epic-3"]["priority"], "P3")
        self.assertEqual(epics["epic-3"]["component"], "root")
        self.assertEqual(epics["epic-1"]["file"], "epics/epic-1-foundation.md")
        self.assertEqual(epics["epic-4"]["status"], "In Progress")  # Done + Draft: started, not Planned
        self.assertEqual(epics["epic-5"]["stories"], [])  # an epic with no `stories` key
        for needle in ("story-9-9", "bug-40", "story-1-2", "epic-3", "bug-41"):
            self.assertIn(needle, result.stdout.split("USER DECISIONS", 1)[1])

    def test_epic_file_generated_with_stories_table(self) -> None:
        self.apply()
        epic = self.md(self.data()["epics"][1]["file"])
        self.assertTrue(epic.startswith("# epic-2: Scoring Engine\n\nComponent: backend\n"))
        self.assertIn("Depends on: epic-1", epic)
        self.assertIn("| story-2-1 | Score fluency | P1 | M | story-1-2, story-9-9 | In Progress |", epic)
        self.assertIn("Score spoken answers on four criteria.", epic)
        self.assertIn("Generated from plan.json by dev-brain plan_migrate.py", epic)
        self.assertNotIn("plan_sync/ops/scripts", epic)

    def test_headers_rewritten_and_odd_keys_kept(self) -> None:
        self.apply()
        bug = self.md("bugs/bug-012-webhook-drops-events.md")
        self.assertTrue(
            bug.startswith(
                "# bug-12: Webhook drops events\n\nStatus: Fixed\nPriority: P1\nEffort: XS\n"
                "Component: backend\nFound: 2026-02-03 (prod tester, payment never scored)\n"
                "Related: story-1-2\n\n"
            ),
            bug[:400],
        )
        self.assertIn("## Problem", bug)
        bug40 = self.md("bugs/bug-40-reverted-fix.md")
        self.assertIn("Status: Open (2026-01-09)", bug40)
        self.assertIn("## Notes (from header)", bug40)
        self.assertIn("- Severity: P2 (wrong card on the results page)", bug40)
        self.assertIn("- Execution Phase: 3", bug40)
        story = self.md("stories/story-2-1-score-fluency.md")
        self.assertTrue(
            story.startswith(
                "# story-2-1: Score Fluency\n\nType: feature\nComponent: backend\nPriority: P1\n"
                "Effort: M\nStatus: In Progress (PR #12 open)\nDepends on: story-1-2 (Done)\n"
                "Related: None\n\n"
            ),
            story[:400],
        )
        self.assertIn("- Program doc: plan_sync/SCORING.md", story)
        for heading in ("## Acceptance Criteria", "## Non-goals / Stop Conditions", "## Change Log"):
            self.assertIn(heading, story)
        done = self.md("stories/story-1-1-set-up-database.md")
        self.assertNotIn("## Acceptance Criteria", done)
        self.assertNotIn("Owner:", done)
        self.assertIn("- Business Value: Critical - central data store", done)

    # --- #1877 review ----------------------------------------------------------

    def test_whole_header_region_is_read(self) -> None:
        self.apply()
        bug = self.md("bugs/bug-42-broken-header.md")
        head = bug.split("\n## ", 1)[0]
        self.assertTrue(head.startswith("# bug-42: Broken header block\n\nStatus: Open\nPriority: P1\n"), head)
        self.assertEqual(len(plan_migrate.plan_lint.file_statuses(self.plan / "bugs/bug-42-broken-header.md")), 1)
        self.assertNotIn("**Component:**", head)
        self.assertNotIn("\ncomplete a claim", bug)  # the wrapped line joined its value, no orphan
        self.assertIn("Found: 2026-08-31, beta tester: after finishing a full test the page still asked", head)
        self.assertIn("Intro prose the header must keep", head)
        self.assertIn("\n⚠ Payments path: approval needed before the fix.\n", head)  # a symbol line is no wrap
        self.assertIn("- Severity: P1 (a signed-in user stalls unless they complete a claim they never see)", bug)
        self.assertIn("- Cross-Plan ID: FE-bug-42", bug)
        self.assertIn("\n> - There is NO single signal: each scorer\n>   has its own predicate.\n", head)  # a quoted bullet stays
        self.assertIn("- Business Impact: High - users stall", bug)  # a pair next to a header line, not a wrap
        self.assertIn("\n**Free config (correct values):**\n- one\n", head)  # a label with no value is body
        self.assertIn("\n- **Conflict A**: rows cascade\n\n**HARD RULES: never a band score.**\n", head)
        self.assertNotIn("Target Version", bug)  # read past plan_lint.header()'s 4000-character cap, then dropped
        self.assertEqual(plan_migrate.token("Fixed A — **B.2 IMPLEMENTED.**", "bug"), ("Fixed", " A — **B.2 IMPLEMENTED.**"))

    def test_missing_md_is_generated_not_blocking(self) -> None:
        result = self.run_migrate("--dry-run")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("story-4-1: no story md file; generated stories/story-4-1-shipped-part.md", result.stdout)
        self.apply()
        story = self.md("stories/story-4-1-shipped-part.md")
        self.assertTrue(story.startswith("# story-4-1: Shipped part\n\nType: feature\n"), story)
        self.assertIn("The shipped half has no md file at all.", story)
        self.assertIn("by dev-brain plan_migrate.py", story)
        stories = {s["id"]: s for e in self.data()["epics"] for s in e["stories"]}
        self.assertEqual(stories["story-4-1"]["file"], "stories/story-4-1-shipped-part.md")

    def test_empty_section_does_not_carry_json_prose(self) -> None:
        self.apply()
        story = self.md("stories/story-4-2-unshipped-part.md")
        self.assertIn("Plan.json prose that the empty Context section does not carry.", story)
        self.assertEqual(story.count("## Acceptance Criteria"), 1)

    def test_md_only_dependencies_are_listed(self) -> None:
        result = self.run_migrate("--dry-run")
        self.assertIn("story-4-2: md Depends on names story-4-1; the index does not", result.stdout)

    def test_h1_titles_lose_the_old_prefix(self) -> None:
        self.assertEqual(plan_migrate.h1_title("epic", "# Epic 17: UX Polish", "x"), "UX Polish")
        self.assertEqual(plan_migrate.h1_title("story", "# Story 3-1: Thing", "x"), "Thing")
        self.assertEqual(plan_migrate.h1_title("story", "# story-1-2 (backend): Wire it", "x"), "Wire it")
        self.apply()
        self.assertTrue(self.md("epics/epic-4-half-shipped.md").startswith("# epic-4: Half Shipped\n"))

    def test_validator_matches_whole_ascii_values(self) -> None:
        schema = {"type": "string", "pattern": "^bug-\\d+$"}
        self.assertEqual(validate("bug-12", schema, {}), [])
        self.assertNotEqual(validate("bug-12\n", schema, {}), [])
        self.assertNotEqual(validate("bug-١٢", schema, {}), [])  # Arabic-Indic digits
        self.assertNotEqual(validate("", {"type": "string", "minLength": 1}, {}), [])  # an empty title
        self.assertEqual(validate("x", {"type": "string", "minLength": 1}, {}), [])

    # --- #1877 security review --------------------------------------------------

    def edit_plan(self, fn) -> None:
        data = json.loads((self.plan / "plan.json").read_text(encoding="utf-8"))
        fn(data)
        (self.plan / "plan.json").write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
        self.commit()

    def test_a_file_value_never_points_outside_the_plan_dir(self) -> None:
        def bad_file(data):
            data["bugs"][2]["file"] = "../../../outside.md"
            data["epics"][0]["stories"][1]["file"] = "stories/../../src/victim.md"
        self.edit_plan(bad_file)
        for part in ("bugs", "stories", "all"):
            record = self.tmp / f"r-{part}.json"
            result = self.run_migrate("--dry-run", "--part", part, "--record", str(record))
            self.assertEqual(result.returncode, 0, part + result.stdout)
            self.assertIn("ignored, found by id", result.stdout)
            paths = [i["path"] for i in json.loads(record.read_text())["items"]]
            self.assertTrue(paths and all(p.startswith(str(PLAN) + "/") and ".." not in p for p in paths), paths)

    def test_a_bad_id_blocks_every_part(self) -> None:
        self.edit_plan(lambda data: data["epics"].append(
            {"id": "epic-9/../../../../escape", "title": "t", "status": "Planned", "priority": "P2", "stories": []}))
        for part in ("bugs", "epics", "all"):
            result = self.run_migrate("--dry-run", "--part", part)
            self.assertEqual(result.returncode, 2, part + result.stdout)
            self.assertIn("not a epic id", result.stdout)

    def test_a_file_value_must_name_its_own_doc(self) -> None:
        self.edit_plan(lambda data: data["bugs"][2].__setitem__("file", "bugs/bug-012-webhook-drops-events.md"))
        result = self.run_migrate("--dry-run")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("bug-41: file 'bugs/bug-012-webhook-drops-events.md' is not bugs/bug-41-<slug>.md", result.stdout)
        self.apply()
        self.assertEqual({b["id"]: b["file"] for b in self.data()["bugs"]}["bug-41"], "bugs/bug-41-no-size.md")

    def test_a_non_string_id_is_refused_not_a_traceback(self) -> None:
        self.edit_plan(lambda data: data["bugs"][2].__setitem__("id", 7))
        result = self.run_migrate("--dry-run")
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertNotIn("Traceback", result.stderr)

    def test_a_symlinked_doc_is_refused(self) -> None:
        doc = self.plan / "bugs" / "bug-41-no-size.md"
        target = self.tmp / "outside.md"
        target.write_text(doc.read_text(encoding="utf-8"), encoding="utf-8")
        tmp_link = self.tmp / "link-tmp"
        tmp_link.symlink_to(target)
        os.replace(tmp_link, doc)  # the doc becomes a link to a file outside the plan dir
        self.commit()
        result = self.run_migrate("--dry-run", "--part", "bugs")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("is a symlink", result.stdout)

    def test_duplicate_ids_block_even_when_the_doc_would_be_generated(self) -> None:
        def dup(data):
            twin = dict(data["epics"][3]["stories"][0], description="the second entry's own prose")
            data["epics"][3]["stories"].append(twin)  # story-4-1 twice, no md for either
            data["bugs"].append({"id": "bug-041", "title": "padded twin", "status": "Open", "priority": "P3"})
        self.edit_plan(dup)
        result = self.run_migrate("--dry-run")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("story-4-1: duplicate story id", result.stdout)
        self.assertIn("bug-41: duplicate bug id", result.stdout)

    def test_a_text_dependency_reaches_an_existing_md_depends_on_line(self) -> None:
        self.edit_plan(lambda data: data["epics"][3]["stories"][1].__setitem__(
            "dependencies", ["story-4-1", "the auth refactor lands first"]))
        self.apply()
        story = self.md("stories/story-4-2-unshipped-part.md")
        self.assertIn("Depends on: story-4-1; the auth refactor lands first\n", story)
        stories = {s["id"]: s for e in self.data()["epics"] for s in e["stories"]}
        self.assertEqual(stories["story-4-2"]["dependencies"], ["story-4-1"])  # text stays out of the index

    def test_a_variant_heading_counts_as_the_required_section(self) -> None:
        """`## Fix (proposed)`, `## Report` and `## Acceptance criteria (sketch)` are the section; no
        empty duplicate is added next to them (#1895/#1896 review). A truly missing one still is."""
        bug = self.plan / "bugs/bug-41-no-size.md"
        bug.write_text("# bug-41: Nobody sized this one\n\nStatus: Open\nPriority: P3\nComponent: backend\n\n"
                       "## Report\n\nIt broke.\n\n## Fix (proposed)\n\nGuard it.\n", encoding="utf-8")
        story = self.plan / "stories/story-4-2-unshipped-part.md"
        story.write_text(story.read_text(encoding="utf-8").replace(
            "## Context\n", "## Acceptance criteria (sketch)\n\n- it works\n\n## Context\n"), encoding="utf-8")
        self.commit()
        self.apply()
        bug_md, story_md = self.md("bugs/bug-41-no-size.md"), self.md("stories/story-4-2-unshipped-part.md")
        self.assertNotIn("## Fix\n\nNone", bug_md)
        self.assertNotIn("## Symptom\n\nNone", bug_md)
        self.assertIn("## Root cause\n\nNone", bug_md)  # really absent: the placeholder stays
        self.assertNotIn("## Acceptance Criteria\n\nNone", story_md)
        self.assertIn("## Non-goals / Stop Conditions\n\nNone", story_md)

    # --- status overrides (user ruling for epic drift) -------------------------------

    def test_a_status_override_sets_the_doc_and_the_index(self) -> None:
        record = str(self.tmp / "record.json")
        dry = self.run_migrate("--dry-run", "--record", record, "--status-override", "epic-1=Done")
        self.assertEqual(dry.returncode, 0, dry.stdout)
        self.assertIn("epic-1: status override (user ruling): Done (md said Draft)", dry.stdout)
        self.assertNotIn("epic-1: status drift", dry.stdout)
        result = self.run_migrate("--record", record, "--status-override", "epic-1=Done")
        self.assertEqual(result.returncode, 0, result.stdout)
        epic = self.md("epics/epic-1-foundation.md")
        self.assertIn("\nStatus: Done\n", epic)
        self.assertIn("- Status (before the override): Draft", epic)
        self.assertEqual({e["id"]: e["status"] for e in self.data()["epics"]}["epic-1"], "Done")
        self.commit()
        again = self.run_migrate("--dry-run", "--status-override", "epic-1=Done")
        self.assertIn("TOTAL changes: 0", again.stdout)  # the override is applied once, not appended per run

    def test_a_status_override_must_be_named_again_at_apply(self) -> None:
        record = str(self.tmp / "record.json")
        self.run_migrate("--dry-run", "--record", record, "--status-override", "epic-1=Done")
        result = self.run_migrate("--record", record)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("USER DECISIONS differ", result.stdout)

    def test_a_bad_status_override_is_refused(self) -> None:
        for value, needle in (("epic-1=Shipped", "not a epic status"), ("epic-99=Done", "epic-99 is not in the"),
                              ("epic-1", "id=Status")):
            result = self.run_migrate("--dry-run", "--status-override", value)
            self.assertEqual(result.returncode, 2, value + result.stdout + result.stderr)
            self.assertIn(needle, result.stdout + result.stderr)

    def test_placeholder_keys_keep_long_values(self) -> None:
        self.apply()
        bug = self.md("bugs/bug-42-broken-header.md")
        self.assertIn("- Risk Level: High (deletes user data)", bug)
        self.assertNotIn("Owner", bug)
        self.assertIn("- Effort: 1h", self.md("bugs/bug-012-webhook-drops-events.md"))  # the estimate is kept

    def test_sizes(self) -> None:
        cases = {
            "~45 min": "XS", "1h": "XS", "~2-3 hours": "S", "4h": "S", "4-6h": "M",
            "8 hours": "M", "1 day": "M", "2 days": "L", "~1.5 hours": "S",
        }
        for text, size in cases.items():
            self.assertEqual(plan_migrate.hours_size(text), size, text)
        self.assertEqual(plan_migrate.size("S-M", allow_xl=True), "M")
        self.assertEqual(plan_migrate.size("XL", allow_xl=False), "L")
        self.assertEqual(plan_migrate.size("XL", allow_xl=True), "XL")
        self.assertIsNone(plan_migrate.size("?", allow_xl=False))

    # --- configuration ------------------------------------------------------------

    def test_repo_is_a_hidden_alias_of_root(self) -> None:
        result = self.run_migrate("--dry-run", root_flag="--repo")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("USER DECISIONS", result.stdout)
        self.assertNotIn("--repo", subprocess.run([sys.executable, str(SCRIPT), "--help"],
                                                  capture_output=True, text=True).stdout)

    def test_root_defaults_to_the_git_top_level_of_the_cwd(self) -> None:
        result = subprocess.run([sys.executable, str(SCRIPT), "--plan", "backend", "--dry-run"],
                                cwd=self.plan / "stories", capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("USER DECISIONS", result.stdout)

    def test_plan_names_come_from_the_config(self) -> None:
        result = self.run_migrate("--dry-run", "--plan", "nope")
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("not a configured plan", result.stdout)
        # Plan names are config values, but a plan's component must be one of the schema's component
        # enum (the index validates against it): a one-plan config whose only plan is `backend`.
        other = self.tmp / "other.json"
        other.write_text(json.dumps({"plans": [{"component": "backend", "path": "backend/backend_plan/plan.json"}]}),
                         encoding="utf-8")
        result = subprocess.run([sys.executable, str(SCRIPT), "--plan", "backend", "--root", str(self.tmp),
                                 "--config", str(other), "--dry-run"], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("plan_migrate --plan backend", result.stdout)
        # `story-50-2 (frontend)` names no configured plan under this config: not an id, md only
        self.assertIn("story-1-2: dependency 'story-50-2 (frontend)' is not an id", result.stdout)
        # ... while under the two-plan config it is the qualified dependency frontend/story-50-2
        result = self.run_migrate("--dry-run")
        self.assertNotIn("'story-50-2 (frontend)' is not an id", result.stdout)

    def test_a_missing_config_exits_2(self) -> None:
        (self.tmp / "plan_sync" / "board.config.json").unlink()
        result = self.run_migrate("--dry-run")
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("board.config.json", result.stdout)

    def test_components_come_from_the_schema(self) -> None:
        schema = json.loads(SCHEMA.read_text(encoding="utf-8"))
        self.assertEqual(list(plan_migrate.COMPONENTS), schema["$defs"]["component"]["enum"])
        self.assertEqual(plan_migrate.SCHEMA, SCHEMA)


if __name__ == "__main__":
    unittest.main()
