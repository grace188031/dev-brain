"""Tests for scripts/plan_board.py, the generated project board (story-58-6).

The board is a read-only view of every configured plan.json: seven columns derived from stored
statuses, dependencies (the /dev-brain:find-next logic), open PRs (`gh pr list`) and release tags
(`git tag -l`). Each test builds a throwaway consumer under a temp dir.
Run from the plugin root: python3 -m unittest discover -s scripts/tests
"""

from __future__ import annotations

import importlib.util
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from datetime import date
from pathlib import Path

PLUGIN = Path(__file__).resolve().parents[2]
SCRIPT = PLUGIN / "scripts" / "plan_board.py"
FIND_NEXT = PLUGIN / "commands" / "find-next.md"
CONSUMER = PLUGIN / "scripts" / "tests" / "fixtures" / "consumer"
TODAY = date(2026, 11, 21)
GEN = "2026-11-21T10:00:00Z"


def load_module():
    spec = importlib.util.spec_from_file_location("plan_board", SCRIPT)
    mod = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    sys.modules["plan_board"] = mod
    spec.loader.exec_module(mod)
    return mod


pb = load_module() if SCRIPT.exists() else None


def require_script(case: unittest.TestCase) -> None:
    """A missing script FAILS every test: a skip would keep a Plan lint step green."""
    if pb is None:
        case.fail("scripts/plan_board.py is missing")


def story(sid, status, deps=(), priority="P2", component="backend"):
    slug = sid + "-x"
    return {"id": sid, "title": f"Title {sid}", "component": component, "status": status, "priority": priority,
            "storyPoints": "S", "dependencies": list(deps), "file": f"stories/{slug}.md"}


def bug(bid, status, title=None, priority="P2", component="backend"):
    return {"id": bid, "title": title or f"Bug title {bid}", "component": component, "status": status,
            "priority": priority, "effort": "S", "created": "2026-11-01", "file": f"bugs/{bid}-x.md"}


BACKEND = {
    "epics": [
        {"id": "epic-1", "title": "Foundation", "component": "backend", "status": "In Progress", "priority": "P1",
         "file": "epics/epic-1-foundation.md",
         "stories": [
             story("story-1-1", "Done"),
             story("story-1-2", "Done"),
             story("story-1-3", "Draft"),
             story("story-1-4", "Planned", ["story-1-1", "bug-5"]),       # deps met -> Ready
             story("story-1-5", "Planned", ["story-1-3"]),                # unmet -> Backlog
             story("story-1-6", "In Progress"),                           # open PR -> Testing
             story("story-1-7", "In Progress"),                           # no PR -> Implementation
             story("story-1-8", "Blocked"),
             story("story-1-9", "Removed"),
             story("story-1-10", "Deferred"),
             story("story-1-11", "Planned", ["frontend/story-2-1"]),       # qualified, Done -> Ready
             story("story-1-12", "Superseded"),
             story("story-1-13", "Blocked"),                              # Type: security in its md
         ]},
        {"id": "epic-3", "title": "Breach rotation", "component": "backend", "status": "Done", "priority": "P0",
         "file": "epics/epic-3-x.md", "stories": [story("story-3-1", "Done")]},
    ],
    "bugs": [
        bug("bug-5", "Fixed"),
        bug("bug-6", "Open"),
        bug("bug-622", "Open", title="OpenAPI JSON served in production"),
        bug("bug-7", "In Progress"),
        bug("bug-8", "Wontfix"),
        bug("bug-9", "Open", title="Harmless title"),                     # Type: security in its md
        bug("bug-10", "Documented"),
        bug("bug-12", "Fixed"),
    ],
}
FRONTEND = {
    "epics": [
        {"id": "epic-2", "title": "Web", "component": "frontend", "status": "Planned", "priority": "P2",
         "file": "epics/epic-2-web.md",
         "stories": [story("story-2-1", "Done", component="frontend"),
                     story("story-2-2", "Planned", ["bug-5"], component="frontend"),  # bare bug-5: frontend lacks it -> any plan
                     story("story-2-3", "Planned", ["bug-12"], component="frontend")]},  # own plan's Deferred bug-12 wins
    ],
    "bugs": [bug("bug-12", "Deferred", component="frontend")],
}
MD = {
    ("backend", "story-1-1"): "# story-1-1\n\nStatus: Done\n\n## Change Log\n- 2026-11-01: Story created\n"
                              "- 2026-11-03: In Progress (/start)\n- 2026-11-02: noted\n- 2026-11-10: Done. merged #1\n",
    ("backend", "story-1-2"): "# story-1-2\n\nStatus: Done\n\n## Change Log\n- 2026-11-05: Story created\n",
    ("backend", "story-1-7"): "# story-1-7\n\nStatus: In Progress\n\n## Change Log\n- 2026-11-01: Story created\n"
                              "- 2026-11-18: In Progress. PR a opened\n",
    ("backend", "story-1-8"): "# story-1-8\n\nStatus: Blocked\n\n## Blocked Reason\n\nWaiting on the vendor console.\n\n"
                              "## Change Log\n- 2026-11-11: Blocked\n",
    ("backend", "story-1-13"): "# story-1-13\n\nStatus: Blocked\nType: security\n\n## Blocked Reason\n\n"
                               "Waiting on the key audit.\n",
    ("backend", "bug-9"): "# bug-9: Harmless title\n\nStatus: Open\nType: security\n\n## Symptom\n\nx\n",
    ("backend", "bug-622"): "# bug-622: OpenAPI JSON served in production\n\nStatus: Open\n",
}
GH_PRS = [
    {"number": 41, "headRefName": "feat/backend/story-1-6-thing",
     "statusCheckRollup": [{"__typename": "CheckRun", "status": "COMPLETED", "conclusion": "SUCCESS"},
                           {"__typename": "CheckRun", "status": "COMPLETED", "conclusion": "FAILURE"}]},
    {"number": 42, "headRefName": "chore/root/unrelated-branch", "statusCheckRollup": []},
]
CONFIG = {
    "plans": [{"component": "backend", "path": "backend/backend_plan/plan.json"},
              {"component": "frontend", "path": "frontend/frontend_plan/plan.json"}],
    "wipLimit": 3,
    "titleDenyList": "breach|secret|token|exposed|openapi|auth bypass|credential|leak",
    "releaseTagPatterns": ["frontend-v*", "backend-v*"],
    "outputHtml": "plan_sync/BOARD.html",
    "outputMd": "plan_sync/BOARD.md",
    "ghTimeoutSeconds": 5,
    "artifactUrl": "",
}


def make_repo(tmp: Path, backend=None, frontend=None, config=None) -> Path:
    for comp, plan in (("backend", backend or BACKEND), ("frontend", frontend or FRONTEND)):
        d = tmp / comp / f"{comp}_plan"
        (d / "stories").mkdir(parents=True, exist_ok=True)
        (d / "bugs").mkdir(parents=True, exist_ok=True)
        (d / "plan.json").write_text(json.dumps(plan, indent=2) + "\n", encoding="utf-8")
    for (comp, item_id), text in MD.items():
        sub = "bugs" if item_id.startswith("bug-") else "stories"
        (tmp / comp / f"{comp}_plan" / sub / f"{item_id}-x.md").write_text(text, encoding="utf-8")
    (tmp / "plan_sync").mkdir(exist_ok=True)
    (tmp / "plan_sync" / "board.config.json").write_text(json.dumps(config or CONFIG), encoding="utf-8")
    return tmp


class BoardTests(unittest.TestCase):
    def setUp(self) -> None:
        require_script(self)
        self._tmp = tempfile.TemporaryDirectory()
        self.root = make_repo(Path(self._tmp.name))
        self.cfg = pb.load_config(self.root / "plan_sync" / "board.config.json")
        self.plans = pb.load_plans(self.root, self.cfg)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def board(self, prs=GH_PRS, released=frozenset({("backend", "story-1-2")}), cfg=None):
        return pb.build_board(self.plans, prs, released, cfg or self.cfg, TODAY)

    def column_of(self, board, item_id):
        hits = [name for name, cards in board["columns"].items() for c in cards if c["id"] == item_id]
        return hits[0] if len(hits) == 1 else hits

    def test_columns_follow_status_dependencies_prs_and_tags(self) -> None:
        b = self.board()
        expect = {
            "story-1-3": "Backlog", "story-1-5": "Backlog", "story-2-3": "Backlog",
            "story-1-4": "Ready", "story-1-11": "Ready", "story-2-2": "Ready", "bug-6": "Ready",
            "story-1-7": "Implementation", "bug-7": "Implementation",
            "story-1-6": "Testing",
            "story-1-8": "Blocked", "story-1-13": "Blocked",
            "story-1-1": "Awaiting exam", "story-2-1": "Awaiting exam", "bug-5": "Awaiting exam", "bug-10": "Awaiting exam",
            "story-1-2": "Released",
        }
        for item_id, col in expect.items():
            self.assertEqual(self.column_of(b, item_id), col, item_id)
        for off in ("story-1-9", "story-1-10", "story-1-12", "bug-8"):
            self.assertEqual(self.column_of(b, off), [], off)
        self.assertEqual(list(b["columns"]), list(pb.COLUMNS))
        self.assertEqual(len(pb.COLUMNS), 7)

    def test_testing_card_carries_the_worst_ci_colour_and_pr_number(self) -> None:
        card = next(c for c in self.board()["columns"]["Testing"] if c["id"] == "story-1-6")
        self.assertEqual(card["ci"], "red")
        self.assertEqual(card["prs"], [41])

    def test_ci_colour(self) -> None:
        self.assertEqual(pb.ci_colour([{"status": "COMPLETED", "conclusion": "SUCCESS"},
                                       {"state": "SUCCESS"}, {"status": "COMPLETED", "conclusion": "SKIPPED"}]), "green")
        self.assertEqual(pb.ci_colour([{"status": "IN_PROGRESS", "conclusion": ""}]), "pending")
        self.assertEqual(pb.ci_colour([{"state": "PENDING"}]), "pending")
        self.assertEqual(pb.ci_colour([]), "pending")
        self.assertEqual(pb.ci_colour([{"state": "ERROR"}, {"status": "IN_PROGRESS"}]), "red")
        self.assertEqual(pb.ci_colour([{"status": "COMPLETED", "conclusion": "CANCELLED"}]), "red")

    def test_column_counts_equal_plan_status_counts(self) -> None:
        b = self.board()
        n = {k: len(v) for k, v in b["columns"].items()}
        stories = [s for p in (BACKEND, FRONTEND) for e in p["epics"] for s in e["stories"]]
        bugs = [x for p in (BACKEND, FRONTEND) for x in p["bugs"]]

        def count(items, *statuses):
            return sum(1 for i in items if i["status"] in statuses)

        self.assertEqual(n["Backlog"] + n["Ready"], count(stories, "Draft", "Planned") + count(bugs, "Open"))
        self.assertEqual(n["Implementation"] + n["Testing"], count(stories, "In Progress") + count(bugs, "In Progress"))
        self.assertEqual(n["Blocked"], count(stories, "Blocked"))
        self.assertEqual(n["Awaiting exam"] + n["Released"], count(stories, "Done") + count(bugs, "Fixed", "Documented"))

    def test_cycle_time_and_days_in_column_from_change_log(self) -> None:
        b = self.board()
        done = next(c for c in b["columns"]["Awaiting exam"] if c["id"] == "story-1-1")
        self.assertEqual(done["cycle_days"], 7)      # first In Progress 11-03 to Done 11-10
        self.assertEqual(done["days"], 11)          # Done since 11-10
        self.assertIsNone(next(c for c in b["columns"]["Released"] if c["id"] == "story-1-2")["cycle_days"])
        impl = next(c for c in b["columns"]["Implementation"] if c["id"] == "story-1-7")
        self.assertEqual(impl["days"], 3)
        self.assertIsNone(next(c for c in b["columns"]["Ready"] if c["id"] == "bug-6")["days"])

    def test_blocked_card_has_its_reason(self) -> None:
        card = self.board()["columns"]["Blocked"][0]
        self.assertEqual(card["blocked_reason"], "Waiting on the vendor console.")

    def test_wip_banner_when_in_progress_exceeds_the_limit(self) -> None:
        b = self.board()  # three In Progress (story-1-6, story-1-7, bug-7): at the limit, no banner
        self.assertFalse(b["wip_exceeded"])
        self.assertNotIn('class="wip"', pb.render_html(b, GEN))
        b2 = self.board(cfg=dict(self.cfg, wipLimit=2))
        self.assertTrue(b2["wip_exceeded"])
        html = pb.render_html(b2, GEN)
        self.assertIn('class="wip"', html)
        self.assertIn("WIP limit 2 exceeded: 3 in progress", html)
        self.assertIn("WIP limit 2 exceeded: 3 in progress", pb.render_md(b2, GEN))

    def test_without_gh_testing_folds_into_implementation(self) -> None:
        b = self.board(prs=None)
        self.assertEqual(b["columns"]["Testing"], [])
        self.assertEqual(self.column_of(b, "story-1-6"), "Implementation")
        self.assertTrue(any("gh" in note for note in b["notes"]))
        for out in (pb.render_html(b, GEN), pb.render_md(b, GEN)):
            self.assertIn("Testing folded into Implementation", out)

    def test_without_tags_released_is_empty(self) -> None:
        b = self.board(released=None)
        self.assertEqual(b["columns"]["Released"], [])
        self.assertEqual(self.column_of(b, "story-1-2"), "Awaiting exam")
        self.assertTrue(any("tag" in note for note in b["notes"]))

    def test_html_is_self_contained(self) -> None:
        html = pb.render_html(self.board(), GEN)
        self.assertTrue(html.startswith("<!doctype html>"))
        for banned in ("<script src", "<link", "@import", "url(", "http://", "https://"):
            self.assertNotIn(banned, html)
        self.assertIn("generated at 2026-11-21T10:00:00Z", html)
        for col in pb.COLUMNS:
            self.assertIn(col, html)
        self.assertIn('id="f-component"', html)
        self.assertIn('id="f-epic"', html)
        self.assertIn('class="bar"', html)  # epic progress bar
        self.assertIn('data-epic="backend/epic-1"', html)  # epic ids repeat across plans: the key carries the plan
        self.assertIn('<option value="frontend/epic-2">', html)

    def test_titles_are_escaped(self) -> None:
        plan = json.loads(json.dumps(BACKEND))
        plan["epics"][0]["stories"].append(story("story-1-20", "Draft") | {"title": "<img onerror=x> | pipe"})
        self.plans = pb.load_plans(make_repo(Path(self._tmp.name), backend=plan), self.cfg)
        b = self.board()
        self.assertNotIn("<img onerror", pb.render_html(b, GEN))
        self.assertIn("&lt;img onerror=x&gt;", pb.render_html(b, GEN))
        md = pb.render_md(b, GEN)
        self.assertIn("\\| pipe", md)
        self.assertNotIn("<img", md)                       # #1950 review F5: < and > escaped in the md too
        self.assertIn("&lt;img", md)

    def test_md_has_one_table_per_column(self) -> None:
        b = self.board(released=None)  # Released empty: no table, a "None" line
        md = pb.render_md(b, GEN)
        for col in pb.COLUMNS:
            self.assertIn(f"## {col} (", md)
        self.assertEqual(md.count("| id | title |"), sum(1 for cards in b["columns"].values() if cards))
        self.assertEqual(md.count("| id | title |"), len(pb.COLUMNS) - 1)
        self.assertIn("generated at 2026-11-21T10:00:00Z", md)
        self.assertIn("generated by dev-brain plan_board.py", md)

    def test_security_bugs_are_redacted_in_every_rendering(self) -> None:
        b = self.board()
        html, md = pb.render_html(b, GEN), pb.render_md(b, GEN)
        artifact = html  # the published page is BOARD.html, byte for byte
        for out in (html, md, artifact):
            self.assertNotIn("OpenAPI", out)
            self.assertNotIn("served in production", out)
            self.assertIn("security bug bug-622", out)
            self.assertIn("security bug bug-9", out)       # Type: security in the md header
            self.assertNotIn("Harmless title", out)
            self.assertIn("bug bug-6", out)                # an unreleased bug's title is withheld (fail closed)
            self.assertNotIn("Bug title bug-6", out)
            self.assertNotIn("Bug title bug-5", out)       # fixed on staging, not released: still withheld
            self.assertIn("security story story-1-13", out)  # an open security story, and its reason
            self.assertNotIn("Title story-1-13", out)
            self.assertNotIn("key audit", out)
            self.assertIn("(reason withheld)", out)
            self.assertNotIn("Breach rotation", out)       # an epic title on the deny-list
            self.assertIn("Title story-3-1", out)          # a Done story keeps its title
        self.assertIn("epic epic-3", html)                 # the epic select and the card meta

    def test_an_empty_deny_list_matches_nothing(self) -> None:
        """The default titleDenyList is ""; Type: security in the md still redacts."""
        b = self.board(cfg=dict(self.cfg, titleDenyList=""))
        t = {c["id"]: c["title"] for cards in b["columns"].values() for c in cards}
        self.assertEqual(t["story-3-1"], "Title story-3-1")
        self.assertEqual(t["story-1-13"], "security story story-1-13")
        self.assertEqual(t["bug-622"], "bug bug-622")       # an open bug: withheld, not "security"
        self.assertIn("Breach rotation", pb.render_html(b, GEN))  # the epic title shows (card meta, epic select)
        self.assertNotIn("epic epic-3", pb.render_html(b, GEN))

    def small_board(self, stories=(), bugs=(), md=None, released=frozenset()):
        """A one-epic backend plan plus its md files, for the FU-1 redaction cases."""
        plan = {"epics": [{"id": "epic-4", "title": "Ops", "component": "backend", "status": "In Progress",
                           "priority": "P2", "file": "epics/epic-4-x.md", "stories": list(stories)}],
                "bugs": list(bugs)}
        root = make_repo(Path(self._tmp.name) / "small", backend=plan, frontend={"epics": [], "bugs": []})
        for item_id, text in (md or {}).items():
            sub = "bugs" if item_id.startswith("bug-") else "stories"
            (root / "backend" / "backend_plan" / sub / f"{item_id}-x.md").write_text(text, encoding="utf-8")
        plans = pb.load_plans(root, self.cfg)
        return pb.build_board(plans, [], released, self.cfg, TODAY)

    def titles(self, board):
        return {c["id"]: c["title"] for cards in board["columns"].values() for c in cards}

    def test_security_story_stays_redacted_until_released(self) -> None:
        """The same fail-closed rule bugs got; Done is not Released."""
        stories = [story("story-4-1", "Done"), dict(story("story-4-2", "Done"), title="Rotate the leaked token"),
                   story("story-4-3", "Done"), story("story-4-4", "Done")]
        md = {"story-4-1": "# story-4-1\n\nStatus: Done\nType: security\n",
              "story-4-3": "# story-4-3\n\nStatus: Done\nType: security\n"}
        b = self.small_board(stories, md=md, released=frozenset({("backend", "story-4-3")}))
        t = self.titles(b)
        self.assertEqual(t["story-4-1"], "security story story-4-1")   # Done, Type: security, not released
        self.assertEqual(t["story-4-2"], "security story story-4-2")   # Done, deny-list title, not released
        self.assertEqual(t["story-4-3"], "Title story-4-3")            # released: the title shows
        self.assertEqual(t["story-4-4"], "Title story-4-4")            # an ordinary Done story keeps its title
        for out in (pb.render_html(b, GEN), pb.render_md(b, GEN)):
            self.assertNotIn("leaked token", out)
            self.assertNotIn("Title story-4-1", out)

    def test_blocked_reason_withheld_for_an_unreleased_bug(self) -> None:
        """#1950 known limit (a): a blocked bug's reason can describe the hole as well as its title."""
        bugs = [bug("bug-20", "Blocked"), bug("bug-21", "Blocked")]
        md = {"bug-20": "# bug-20\n\nStatus: Blocked\n\n## Blocked Reason\n\nWaiting on the vendor patch.\n",
              "bug-21": "# bug-21\n\nStatus: Blocked\n\n## Blocked Reason\n\nNone\n"}
        b = self.small_board(bugs=bugs, md=md)
        reasons = {c["id"]: c["blocked_reason"] for c in b["columns"]["Blocked"]}
        self.assertEqual(reasons, {"bug-20": "(reason withheld)", "bug-21": ""})
        for out in (pb.render_html(b, GEN), pb.render_md(b, GEN)):
            self.assertNotIn("vendor patch", out)

    def test_write_refuses_a_symlinked_output_or_parent(self) -> None:
        """#1950 known limit (b): a symlink planted at the output must not redirect the write, including
        one that resolves INSIDE the repo (a guard file), which the relative_to check alone lets through."""
        base = Path(self._tmp.name)
        root = base / "r1"
        guard = root / ".claude" / "settings.json"
        guard.parent.mkdir(parents=True)
        guard.write_text("keep", encoding="utf-8")
        (root / "plan_sync").mkdir()
        os.symlink(Path("..") / ".claude" / "settings.json", root / "plan_sync" / "BOARD.md")
        with self.assertRaises(ValueError):
            pb._write(root, "plan_sync/BOARD.md", "x")
        self.assertEqual(guard.read_text(encoding="utf-8"), "keep")
        self.assertTrue(os.path.islink(root / "plan_sync" / "BOARD.md"))
        root2 = base / "r2"
        (root2 / ".claude").mkdir(parents=True)
        os.symlink(".claude", root2 / "plan_sync")                       # the parent dir is a link
        with self.assertRaises(ValueError):
            pb._write(root2, "plan_sync/BOARD.html", "x")
        self.assertEqual(list((root2 / ".claude").iterdir()), [])
        out = pb._write(base / "r3", "plan_sync/BOARD.md", "y")             # a plain path still writes
        self.assertEqual(out.read_text(encoding="utf-8"), "y")
        self.assertFalse(os.path.islink(out))

    def test_epic_progress(self) -> None:
        epics = {e["id"]: e for e in self.board()["epics"]}
        self.assertEqual((epics["epic-1"]["done"], epics["epic-1"]["total"]), (2, 11))  # Removed, Superseded excluded
        self.assertEqual((epics["epic-2"]["done"], epics["epic-2"]["total"]), (1, 3))

    def test_dependency_logic_matches_find_next(self) -> None:
        """The board reuses /dev-brain:find-next's resolver: the same unmet set on the fixture and on the
        shipped consumer fixture. Skipped while the plugin has no commands/ yet; FAILS once find-next.md
        exists without the pinned `# Build done set` .. `# Sort:` python block."""
        if not FIND_NEXT.exists():
            self.skipTest(f"{FIND_NEXT.relative_to(PLUGIN)} is not in the plugin yet")
        m = re.search(r"```python\n(.*?)```", FIND_NEXT.read_text(encoding="utf-8"), re.S)
        block = m.group(1) if m else ""
        for needle in ("# Build done set", "# Sort:"):
            self.assertIn(needle, block, f"pinned string missing from commands/find-next.md python block: {needle!r}")
        code = block[block.index("# Build done set"):block.index("# Sort:")]
        for plans_dir in (self.root, CONSUMER):
            cfg = pb.load_config(plans_dir / "plan_sync" / "board.config.json")
            plans = pb.load_plans(plans_dir, cfg)
            all_stories, incomplete = {}, []
            for comp, plan, _ in plans:
                for e in plan["epics"]:
                    for s in e["stories"]:
                        info = {"id": s["id"], "status": s["status"], "deps": s.get("dependencies", []),
                                "component": comp, "stale": False}
                        all_stories[(comp, s["id"])] = info
                        if s["status"] not in ("Done", "Removed", "Superseded", "Deferred"):
                            incomplete.append(info)
            scope = {"all_stories": all_stories, "incomplete": incomplete, "plans": {c: p for c, p, _ in plans}, "re": re}
            exec(code, scope)  # one dict for globals and locals: comprehensions see the loop variables on 3.9
            resolver = pb.DependencyResolver(plans)
            for info in incomplete:
                self.assertEqual(resolver.unmet(info["component"], info["deps"]), info["unmet_deps"], info["id"])

    def test_outputs_are_only_the_two_board_files(self) -> None:
        root = Path(self._tmp.name)
        for bad in (".claude/settings.json", ".claude/hooks/lib/guard.sh", "plan_sync/other.md"):
            with self.assertRaises(ValueError, msg=bad):
                pb._write(root, bad, "x")
        self.assertTrue(pb._write(root, "plan_sync/BOARD.md", "x").is_file())

    def test_configured_outputs_must_stay_under_plan_sync(self) -> None:
        self.assertEqual(pb.allowed_outputs(self.cfg), pb.ALLOWED_OUTPUTS)
        cfg = dict(self.cfg, outputHtml="plan_sync/board/index.html", outputMd="plan_sync/KANBAN.md")
        self.assertEqual(pb.allowed_outputs(cfg), pb.ALLOWED_OUTPUTS + ("plan_sync/board/index.html", "plan_sync/KANBAN.md"))
        root = Path(self._tmp.name)
        self.assertTrue(pb._write(root, "plan_sync/KANBAN.md", "x", pb.allowed_outputs(cfg)).is_file())
        with self.assertRaises(ValueError):
            pb._write(root, "plan_sync/KANBAN.md", "x")  # not configured: the default list refuses it
        for bad in (".claude/settings.json", "plan_sync/../x.md", "/tmp/x.md", "docs/BOARD.md", "plan_sync/guard.sh"):
            with self.assertRaises(ValueError, msg=bad):
                pb.allowed_outputs(dict(self.cfg, outputMd=bad))

    def test_plan_file_path_cannot_leave_the_plan_dir(self) -> None:
        root = Path(self._tmp.name)
        (root / "secret.md").write_text("Type: security\n", encoding="utf-8")
        plan_dir = root / "backend" / "backend_plan"
        plan_dir.mkdir(parents=True, exist_ok=True)
        self.assertEqual(pb.read_md(plan_dir, "../../secret.md")["type"], "")

    def test_hook_path_filter(self) -> None:
        r = str(self.root)
        for path in (f"{r}/backend/backend_plan/plan.json", "frontend/frontend_plan/stories/story-1-1-x.md",
                     f"{r}/backend/backend_plan/bugs/bug-9-x.md"):
            self.assertTrue(pb.hook_path_matches(path, self.root, self.cfg), path)
        for path in (f"{r}/plan_sync/BOARD.md", f"{r}/backend/backend_plan/epics/epic-1-x.md", f"{r}/app/plan.json",
                     f"{r}/backend/backend_plan/stories/sub/story-1-1.md", "/elsewhere/backend/backend_plan/plan.json",
                     "other/other_plan/plan.json", ""):
            self.assertFalse(pb.hook_path_matches(path, self.root, self.cfg), path)
        cfg = dict(self.cfg, plans=[{"component": "api", "path": "services/api/plan/plan.json"}])
        self.assertTrue(pb.hook_path_matches("services/api/plan/stories/story-2-2-x.md", self.root, cfg))
        self.assertFalse(pb.hook_path_matches("backend/backend_plan/plan.json", self.root, cfg))


class EndToEndTests(unittest.TestCase):
    """The script as the hook and the user run it: a git repo with a release tag, no gh."""

    def setUp(self) -> None:
        require_script(self)
        self._tmp = tempfile.TemporaryDirectory()
        self.root = make_repo(Path(self._tmp.name))
        home = Path(self._tmp.name) / "home"
        home.mkdir()
        self.env = dict(os.environ, HOME=str(home), GIT_CONFIG_NOSYSTEM="1",
                        GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@example.invalid",
                        GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@example.invalid",
                        PATH=os.environ.get("PATH", ""))

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def git(self, *args: str) -> None:
        subprocess.run(["git", "-C", str(self.root), *args], check=True, capture_output=True, env=self.env)

    def run_script(self, *args: str, stdin: str = "", root: bool = True, cwd: Path | None = None) -> subprocess.CompletedProcess:
        root_args = ["--root", str(self.root)] if root else []
        return subprocess.run([sys.executable, str(SCRIPT), *root_args, "--no-gh", *args], cwd=cwd,
                              input=stdin, capture_output=True, text=True, env=self.env, timeout=60)

    def test_released_comes_from_the_newest_release_tag(self) -> None:
        self.git("init", "-q")
        self.git("add", "-A")
        self.git("commit", "-qm", "init")
        self.git("tag", "-a", "backend-v0.1.0", "-m", "release")
        plan = json.loads(json.dumps(BACKEND))
        plan["epics"][0]["stories"][6]["status"] = "Done"   # story-1-7 done after the tag
        (self.root / "backend" / "backend_plan" / "plan.json").write_text(json.dumps(plan, indent=2) + "\n")
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stderr)
        md = (self.root / "plan_sync" / "BOARD.md").read_text()
        released = md.split("## Released (")[1]
        awaiting = md.split("## Awaiting exam (")[1].split("## Released (")[0]
        self.assertIn("| story-1-1 |", released)   # Done at the tag
        self.assertIn("| story-1-7 |", awaiting)   # Done after it
        self.assertIn("Testing folded into Implementation", r.stdout)

    def test_legacy_done_bug_at_the_tag_is_released(self) -> None:
        # An older tag can hold bugs as legacy "Done", migrated to "Fixed" after the tag (story-56-4);
        # the tag snapshot is read with the legacy words, the live plan without them.
        tagged = json.loads(json.dumps(BACKEND))
        tagged["bugs"] += [bug("bug-40", "Done"), bug("bug-41", "Resolved"), bug("bug-042", "Fixed"),
                           bug("bug-043", "Fixed"), bug("bug-43", "Open")]   # ambiguous pair: fail closed
        plan_path = self.root / "backend" / "backend_plan" / "plan.json"
        plan_path.write_text(json.dumps(tagged, indent=2) + "\n")
        self.git("init", "-q")
        self.git("add", "-A")
        self.git("commit", "-qm", "init")
        self.git("tag", "-a", "backend-v0.1.0", "-m", "release")
        live = json.loads(json.dumps(BACKEND))
        live["bugs"] += [bug("bug-40", "Fixed"), bug("bug-41", "Fixed"), bug("bug-42", "Fixed"), bug("bug-43", "Fixed")]
        plan_path.write_text(json.dumps(live, indent=2) + "\n")
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stderr)
        md = (self.root / "plan_sync" / "BOARD.md").read_text()
        released = md.split("## Released (")[1]
        awaiting = md.split("## Awaiting exam (")[1].split("## Released (")[0]
        self.assertIn("| bug-40 |", released)
        self.assertIn("| bug-41 |", released)
        self.assertIn("| bug-42 |", released)       # padded bug-042 at the tag, unpadded in the index
        self.assertNotIn("| bug-40 |", awaiting)
        self.assertIn("| bug-43 |", awaiting)       # bug-043 and bug-43 both at the tag: not released
        self.assertIn("| bug-5 |", released)       # Fixed at the tag, unchanged

    def test_no_git_no_tags_still_writes_both_files_and_reruns_are_stable(self) -> None:
        r1 = self.run_script()
        self.assertEqual(r1.returncode, 0, r1.stderr)
        html1 = (self.root / "plan_sync" / "BOARD.html").read_text()
        md1 = (self.root / "plan_sync" / "BOARD.md").read_text()
        self.assertIn("Released is empty", r1.stdout)
        r2 = self.run_script()
        self.assertEqual(r2.returncode, 0, r2.stderr)
        strip = lambda s: re.sub(r"generated at \S+", "", s)  # noqa: E731
        self.assertEqual(strip(html1), strip((self.root / "plan_sync" / "BOARD.html").read_text()))
        self.assertEqual(strip(md1), strip((self.root / "plan_sync" / "BOARD.md").read_text()))

    def test_root_defaults_to_the_git_top_level_and_config_can_be_named(self) -> None:
        self.git("init", "-q")
        r = self.run_script(root=False, cwd=self.root / "backend" / "backend_plan")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertTrue((self.root / "plan_sync" / "BOARD.md").exists())
        other = self.root / "other.json"
        other.write_text(json.dumps(dict(CONFIG, outputMd="plan_sync/KANBAN.md")), encoding="utf-8")
        r = self.run_script("--config", str(other))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertTrue((self.root / "plan_sync" / "KANBAN.md").exists())
        self.assertIn("wrote plan_sync/BOARD.html and plan_sync/KANBAN.md", r.stdout)

    def test_a_missing_config_exits_2_without_a_traceback(self) -> None:
        (self.root / "plan_sync" / "board.config.json").unlink()
        r = self.run_script()
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("board.config.json", r.stderr)
        self.assertNotIn("Traceback", r.stderr)

    def test_hook_mode_regenerates_only_for_plan_paths_and_never_fails(self) -> None:
        out = self.root / "plan_sync" / "BOARD.md"
        r = self.run_script("--hook", stdin=json.dumps({"tool_input": {"file_path": str(self.root / "README.md")}}))
        self.assertEqual(r.returncode, 0)
        self.assertFalse(out.exists())
        story_md = self.root / "backend" / "backend_plan" / "stories" / "story-1-1-x.md"
        r = self.run_script("--hook", stdin=json.dumps({"tool_input": {"file_path": str(story_md)}}))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertTrue(out.exists())
        r = self.run_script("--hook", stdin="not json")
        self.assertEqual(r.returncode, 0)
        r = self.run_script("--hook", stdin=json.dumps({"tool_input": {"file_path": "/nowhere/x_plan/plan.json"}}))
        self.assertEqual(r.returncode, 0, r.stderr)

    def test_hook_mode_takes_the_root_from_the_tool_calls_cwd(self) -> None:
        """Without --root the hook resolves the consumer from the PostToolUse `cwd`, never from the plugin."""
        self.git("init", "-q")
        out = self.root / "plan_sync" / "BOARD.md"
        story_md = self.root / "backend" / "backend_plan" / "stories" / "story-1-1-x.md"
        payload = {"cwd": str(self.root / "backend"), "tool_name": "Edit", "tool_input": {"file_path": str(story_md)}}
        r = self.run_script("--hook", stdin=json.dumps(payload), root=False, cwd=PLUGIN)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertTrue(out.exists())
        self.assertEqual(r.stderr, "")
        out.unlink()
        # A cwd with no board.config.json: nothing written, exit 0, no traceback
        payload["cwd"] = str(PLUGIN)
        r = self.run_script("--hook", stdin=json.dumps(payload), root=False, cwd=PLUGIN)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(out.exists())
        self.assertFalse((PLUGIN / "plan_sync").exists())

    def test_consumer_fixture_column_counts_and_speed(self) -> None:
        """The shipped consumer fixture: the invariant holds and one offline run stays under 2 seconds."""
        import time
        cfg = pb.load_config(CONSUMER / "plan_sync" / "board.config.json")
        t0 = time.monotonic()
        plans = pb.load_plans(CONSUMER, cfg)
        b = pb.build_board(plans, None, frozenset(), cfg, TODAY)
        pb.render_html(b, GEN)
        pb.render_md(b, GEN)
        self.assertLess(time.monotonic() - t0, 2.0)
        n = {k: len(v) for k, v in b["columns"].items()}
        stories = [s for _, p, _ in plans for e in p["epics"] for s in e["stories"]]
        bugs = [x for _, p, _ in plans for x in p["bugs"]]
        self.assertEqual(n["Backlog"] + n["Ready"],
                         sum(s["status"] in ("Draft", "Planned") for s in stories) + sum(x["status"] == "Open" for x in bugs))
        self.assertEqual(n["Implementation"] + n["Testing"],
                         sum(s["status"] == "In Progress" for s in stories) + sum(x["status"] == "In Progress" for x in bugs))
        self.assertEqual(n["Awaiting exam"] + n["Released"],
                         sum(s["status"] == "Done" for s in stories) + sum(x["status"] in ("Fixed", "Documented") for x in bugs))


class ScriptExists(unittest.TestCase):
    def test_script_and_fixture_config_exist(self) -> None:
        self.assertTrue(SCRIPT.exists(), "scripts/plan_board.py is missing")
        self.assertTrue((CONSUMER / "plan_sync" / "board.config.json").exists(),
                        "scripts/tests/fixtures/consumer/plan_sync/board.config.json is missing")


if __name__ == "__main__":
    unittest.main()
