"""Pins on the plan.json readers in the plugin's commands/ (story-56-4 PR 4a).

plan.json is an index (skills/plan-templates/plan.schema.json): no command reads a prose key from
plan.json; a reader that needs prose reads the md. The commands are read from
${CLAUDE_PLUGIN_ROOT}/commands/*.md. While commands/ does not exist the whole module is skipped;
once it exists, a missing pinned string FAILS and the message names the exact string, so the
command rewrite and these pins can be reconciled.
Run from the plugin root: python3 -m unittest discover -s scripts/tests
"""

import re
import unittest
from pathlib import Path

PLUGIN = Path(__file__).resolve().parents[2]
CMD = PLUGIN / "commands"


def read(name: str) -> str:
    return (CMD / name).read_text(encoding="utf-8")


def setUpModule() -> None:
    if not CMD.is_dir() or not any(CMD.glob("*.md")):
        raise unittest.SkipTest(f"{CMD.relative_to(PLUGIN)}/ has no commands yet; the reader pins wait for them")


class ReaderPins(unittest.TestCase):
    def pin(self, name: str, needle: str) -> str:
        """The command must contain `needle`; the failure quotes it exactly."""
        if not (CMD / name).is_file():
            self.fail(f"commands/{name} is missing (pinned string {needle!r} expected in it)")
        text = read(name)
        self.assertIn(needle, text, f"pinned string missing from commands/{name}: {needle!r}")
        return text

    def unpin(self, name: str, needle: str) -> None:
        if not (CMD / name).is_file():
            self.fail(f"commands/{name} is missing (forbidden string {needle!r} to check)")
        self.assertNotIn(needle, read(name), f"forbidden string present in commands/{name}: {needle!r}")

    def test_no_command_writes_notes_into_plan_json(self) -> None:
        troubleshoot = self.pin("troubleshoot.md", '"id": "bug-{N}"')
        entry = re.search(r'```json\n\{\n  "id": "bug-\{N\}".*?\n\}\n```', troubleshoot, re.S)
        self.assertIsNotNone(entry, "pinned block missing from commands/troubleshoot.md: "
                                    "the ```json entry block starting '{\\n  \"id\": \"bug-{N}\"'")
        self.assertNotIn('"notes"', entry.group(0), "forbidden string present in commands/troubleshoot.md entry block: '\"notes\"'")
        self.unpin("troubleshoot.md", '1. `"notes"`: append')
        self.unpin("autopilot.md", "with the PR number in `notes`")

    def test_find_next_reads_the_md_only(self) -> None:
        self.pin("find-next.md", '"description": goal[:200]')
        self.pin("find-next.md", '"files": md_touch')
        for gone in ('s.get("filesLikelyTouched"', 's.get("description"', "effortEstimate"):
            self.unpin("find-next.md", gone)

    def test_no_command_keeps_a_frontend_fallback(self) -> None:
        """Every plan is index-shaped; the transition wording is gone."""
        for path in sorted(CMD.glob("*.md")):
            text = path.read_text(encoding="utf-8")
            for gone in ("until frontend/story-56-4", "unmigrated frontend"):
                self.assertNotIn(gone, text, f"forbidden string present in commands/{path.name}: {gone!r}")

    def find_next_block(self) -> str:
        text = self.pin("find-next.md", "```python")
        block = re.search(r"```python\n(.*?)```", text, re.S).group(1)
        for needle in ("# Build done set", "# Check dependencies", "# Sort:"):
            self.assertIn(needle, block, f"pinned string missing from commands/find-next.md python block: {needle!r}")
        return block

    def test_find_next_counts_a_fixed_bug_as_a_met_dependency(self) -> None:
        """A story that depends on `backend/bug-320` is unblocked once that bug is Fixed (#1897 review)."""
        block = self.find_next_block()
        start = block.index("# Build done set")
        end = block.index("# Check dependencies")
        scope = {"all_stories": {("frontend", "story-1-1"): {"status": "Done"}},
                 "plans": {"backend": {"epics": [], "bugs": [{"id": "bug-320", "status": "Fixed"},
                                                             {"id": "bug-321", "status": "Open"}]},
                           "frontend": {"epics": [], "bugs": [{"id": "bug-9", "status": "Documented"}]}}}
        exec(block[start:end], scope)  # one dict for globals and locals (comprehension scope on 3.9)
        self.assertIn(("backend", "bug-320"), scope["done_keys"])
        self.assertIn(("frontend", "bug-9"), scope["done_keys"])
        self.assertNotIn(("backend", "bug-321"), scope["done_keys"])
        self.assertIn("story-1-1", scope["done_sids_any_component"])

    def test_an_unqualified_dependency_resolves_in_its_own_plan_first(self) -> None:
        """bug-56 is Deferred in the frontend plan and Fixed in the backend one: a frontend story naming a
        bare `bug-56` stays blocked; a bare id the story's own plan lacks still falls back (#1897 review)."""
        block = self.find_next_block()
        code = block[block.index("# Build done set"):block.index("# Sort:")]
        story = {"stale": False, "component": "frontend", "deps": ["bug-56", "story-9-9", "bug-7"]}
        scope = {"all_stories": {("backend", "story-9-9"): {"status": "Done"}},
                 "incomplete": [story],
                 "plans": {"backend": {"bugs": [{"id": "bug-56", "status": "Fixed"}, {"id": "bug-7", "status": "Fixed"}]},
                           "frontend": {"bugs": [{"id": "bug-56", "status": "Deferred"}]}},
                 "re": re}
        exec(code, scope)  # one dict for globals and locals (comprehension scope on 3.9)
        self.assertEqual(story["unmet_deps"], ["bug-56"])  # own plan's Deferred wins; story-9-9 and bug-7 fall back

    def test_find_next_keeps_dot_paths(self) -> None:
        """A Files Likely Touched bullet `- `.claude/hooks/on-stop.sh`, .github/x.yml` keeps both dots."""
        block = self.find_next_block()
        lines = [l for l in block.splitlines() if "tok = tok." in l]
        self.assertTrue(lines, "pinned string missing from commands/find-next.md python block: 'tok = tok.'")
        line = lines[0].strip().split("  #")[0]
        out = []
        for tok in ["`.claude/hooks/on-stop.sh`,", ".github/workflows/ci.yml", "(app/x.py)."]:
            scope = {"tok": tok}
            exec(line, {}, scope)
            out.append(scope["tok"])
        self.assertEqual(out, [".claude/hooks/on-stop.sh", ".github/workflows/ci.yml", "app/x.py"])

    def test_start_reads_type_files_and_epic_goal_from_the_md(self) -> None:
        self.unpin("start.md", "Determine branch type from the story's `type` field")
        self.pin("start.md", "Determine branch type from the story md's `Type:` header line")
        self.unpin("start.md", "Risk: {riskLevel}")
        self.unpin("start.md", "Read the story's `filesLikelyTouched` list")
        self.unpin("start.md", "Also read the parent epic context from the plan.json (epic `goal` and `description`)")

    def test_no_files_likely_touched_reader_in_the_pipeline_commands(self) -> None:
        for name in ("autoloop.md", "autopilot.md", "start.md", "find-next.md"):
            if not (CMD / name).is_file():
                self.fail(f"commands/{name} is missing (checked for plan.json filesLikelyTouched readers)")
            text = read(name)
            readers = [l for l in text.splitlines() if "filesLikelyTouched" in l]
            self.assertEqual(readers, [], f"commands/{name} still names plan.json filesLikelyTouched: {readers[:2]}")


if __name__ == "__main__":
    unittest.main()
