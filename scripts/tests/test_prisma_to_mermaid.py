"""Tests for scripts/docs/prisma_to_mermaid.py (story-56-6).

Run from the plugin root:
    python3 -m unittest discover -s scripts/tests

The generator rewrites the ER diagram and the enum value tables of the database doc between
marker comments, from the schema file named by `generators.schema` in the consumer's
plan_sync/board.config.json. These tests use the shipped consumer fixture (db/schema.prisma,
plan_sync/DATABASE.md) and read its schema with regexes of their own (not the generator's
parser), so a parser that drops a model, a relation or an enum value fails here.
"""

from __future__ import annotations

import importlib.util
import json
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
PLUGIN = HERE.parents[1]
SCRIPT = PLUGIN / "scripts" / "docs" / "prisma_to_mermaid.py"
CONSUMER = HERE / "fixtures" / "consumer"
SCHEMA = CONSUMER / "db" / "schema.prisma"
DOC = CONSUMER / "plan_sync" / "DATABASE.md"

ER_START = "<!-- generated:er:start -->"
ER_END = "<!-- generated:er:end -->"
ENUMS_START = "<!-- generated:enums:start -->"
ENUMS_END = "<!-- generated:enums:end -->"


def load_generator():
    spec = importlib.util.spec_from_file_location("prisma_to_mermaid", SCRIPT)
    if spec is None or spec.loader is None:
        raise ImportError(f"cannot load {SCRIPT}")
    module = importlib.util.module_from_spec(spec)
    sys.modules["prisma_to_mermaid"] = module
    spec.loader.exec_module(module)
    return module


def run(*args: str, root: Path = CONSUMER, cwd: Path = PLUGIN) -> subprocess.CompletedProcess[str]:
    root_args = ["--root", str(root)] if root is not None else []
    return subprocess.run(
        [sys.executable, str(SCRIPT), *root_args, *args],
        capture_output=True,
        text=True,
        cwd=cwd,
        check=False,
    )


def between(text: str, start: str, end: str) -> str:
    i = text.index(start) + len(start)
    return text[i : text.index(end, i)]


def outside(text: str) -> list[str]:
    """Every part of the doc outside the two generated blocks."""
    parts = []
    rest = text
    for start, end in ((ER_START, ER_END), (ENUMS_START, ENUMS_END)):
        i = rest.index(start)
        parts.append(rest[: i + len(start)])
        rest = rest[rest.index(end, i) :]
    parts.append(rest)
    return parts


def schema_blocks(kind: str) -> dict[str, list[str]]:
    """{name: body lines} for every `model` or `enum` block, read independently."""
    text = SCHEMA.read_text(encoding="utf-8")
    return {
        m.group(1): m.group(2).splitlines()
        for m in re.finditer(rf"^{kind} (\w+) \{{\n(.*?)^\}}", text, re.M | re.S)
    }


def enum_values() -> dict[str, list[str]]:
    out = {}
    for name, lines in schema_blocks("enum").items():
        vals = [ln.split("//")[0].strip() for ln in lines]
        out[name] = [v for v in vals if v]
    return out


class GeneratedDocTest(unittest.TestCase):
    """The committed fixture DATABASE.md against the fixture schema."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.doc = DOC.read_text(encoding="utf-8")
        cls.er = between(cls.doc, ER_START, ER_END)
        cls.enums = between(cls.doc, ENUMS_START, ENUMS_END)

    def test_every_model_is_an_entity(self) -> None:
        models = schema_blocks("model")
        self.assertEqual(len(models), len(re.findall(r"^model ", SCHEMA.read_text(), re.M)))
        entities = re.findall(r"^    (\w+) \{$", self.er, re.M)
        self.assertEqual(len(entities), len(models), "entity count != `^model ` count")
        self.assertEqual(sorted(entities), sorted(models))
        self.assertIn("erDiagram", self.er)

    def test_every_relation_is_a_relationship_line(self) -> None:
        expected = []
        for child, lines in schema_blocks("model").items():
            for ln in lines:
                m = re.match(r"\s*\w+\s+(\w+)\??\s+@relation\(.*fields:\s*\[([^\]]+)\]", ln)
                if m:
                    expected.append((m.group(1), child, m.group(2).replace(" ", "")))
        self.assertEqual(len(expected), 3)
        lines = re.findall(r'^    (\w+) [|}][|o]--[o|][|{] (\w+) : "([^"]+)"$', self.er, re.M)
        self.assertEqual(sorted(lines), sorted(expected))

    def test_every_enum_has_a_table_with_its_values(self) -> None:
        for name, values in enum_values().items():
            m = re.search(rf"^\*\*`{name}`\*\*.*?\n\n((?:\|.*\n)+)", self.enums, re.M)
            self.assertIsNotNone(m, f"no table for enum {name}")
            assert m is not None
            rows = re.findall(r"^\| `(\w+)` \|", m.group(1), re.M)
            self.assertEqual(rows, values, name)

    def test_hand_enum_notes_name_only_schema_values(self) -> None:
        notes = self.doc.split(ENUMS_END, 1)[1].split("\n## 4.", 1)[0]
        schema = enum_values()
        seen = 0
        for m in re.finditer(r"^### (\w+)\n(.*?)(?=^### |\Z)", notes, re.M | re.S):
            name = m.group(1)
            self.assertIn(name, schema, f"notes heading {name} is not a schema enum")
            for v in re.findall(r"^\| (?:~~)?`(\w+)`", m.group(2), re.M):
                self.assertIn(v, schema[name], f"{name}.{v} in the notes is not in the schema")
                seen += 1
        self.assertGreater(seen, 1)

    def test_committed_doc_is_current(self) -> None:
        res = run("--check")
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertIn("4 models, 2 enums", res.stdout)

    def test_no_connection_details_in_generated_blocks(self) -> None:
        for block in (self.er, self.enums):
            for token in ("env(", "DATABASE_URL", "postgres", "://"):
                self.assertNotIn(token, block)

    def test_generated_note_names_the_plugin_tool_not_a_repo_path(self) -> None:
        self.assertIn("Generated by dev-brain prisma_to_mermaid.py from db/schema.prisma", self.er)
        self.assertNotIn("scripts/docs/", self.er)


class GeneratorBehaviourTest(unittest.TestCase):
    def setUp(self) -> None:
        self.gen = load_generator()
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp)

    def copy_doc(self) -> Path:
        dst = self.tmp / "DATABASE.md"
        shutil.copyfile(DOC, dst)
        return dst

    def test_check_fails_when_a_generated_block_is_stale(self) -> None:
        doc = self.copy_doc()
        text = doc.read_text(encoding="utf-8")
        doc.write_text(text.replace("    Account {", "    AccountOld {", 1), encoding="utf-8")
        res = run("--check", "--doc", str(doc))
        self.assertEqual(res.returncode, 1, res.stdout + res.stderr)
        self.assertIn("stale", res.stdout + res.stderr)
        self.assertIn("${CLAUDE_PLUGIN_ROOT}/scripts/docs/prisma_to_mermaid.py", res.stdout)
        # --check never writes
        self.assertIn("AccountOld", doc.read_text(encoding="utf-8"))

    def test_check_fails_when_an_enum_value_is_hand_removed(self) -> None:
        doc = self.copy_doc()
        text = doc.read_text(encoding="utf-8")
        stale = re.sub(r"^\| `PAID` \|.*\n", "", text, count=1, flags=re.M)
        self.assertNotEqual(stale, text)
        doc.write_text(stale, encoding="utf-8")
        self.assertEqual(run("--check", "--doc", str(doc)).returncode, 1)

    def test_write_keeps_everything_outside_the_markers(self) -> None:
        doc = self.copy_doc()
        original = doc.read_text(encoding="utf-8")
        stale = original.replace("    Account {", "    Junk {", 1)
        doc.write_text(stale, encoding="utf-8")
        res = run("--doc", str(doc))
        self.assertEqual(res.returncode, 0, res.stderr)
        after = doc.read_text(encoding="utf-8")
        self.assertEqual(after, original)
        self.assertEqual(outside(after), outside(stale))
        # The hand-written ownership and erasure prose remain.
        self.assertIn("## 2. Data Ownership Matrix", after)
        self.assertIn("### Schema Ownership", after)
        self.assertIn("## 4. Erasure", after)
        erasure = original.split("## 4. Erasure", 1)[1]
        self.assertIn(erasure, after)

    def test_running_twice_changes_nothing(self) -> None:
        doc = self.copy_doc()
        self.assertEqual(run("--doc", str(doc)).returncode, 0)
        once = doc.read_text(encoding="utf-8")
        self.assertEqual(run("--doc", str(doc)).returncode, 0)
        self.assertEqual(doc.read_text(encoding="utf-8"), once)

    def test_prose_around_markers_is_untouched_on_a_small_doc(self) -> None:
        doc = self.tmp / "small.md"
        head = "# Title\n\nHand prose before.\n\n"
        mid = "\n\nHand prose between | with a pipe.\n\n"
        tail = "\n\nHand prose after.\n"
        doc.write_text(
            head + ER_START + "\nold\n" + ER_END + mid + ENUMS_START + "\nold\n" + ENUMS_END + tail,
            encoding="utf-8",
        )
        self.assertEqual(run("--doc", str(doc)).returncode, 0)
        after = doc.read_text(encoding="utf-8")
        self.assertTrue(after.startswith(head + ER_START + "\n"))
        self.assertIn(ER_END + mid + ENUMS_START + "\n", after)
        self.assertTrue(after.endswith(ENUMS_END + tail))
        self.assertNotIn("\nold\n", after)

    def test_missing_markers_is_an_error(self) -> None:
        doc = self.tmp / "nomarkers.md"
        doc.write_text("# no markers\n", encoding="utf-8")
        res = run("--doc", str(doc))
        self.assertEqual(res.returncode, 2)
        self.assertIn("marker", res.stderr)
        self.assertEqual(doc.read_text(encoding="utf-8"), "# no markers\n")

    def test_unsupported_schema_syntax_stops_the_generator(self) -> None:
        base = "model A {\n  id String @id\n%s}\n"
        for extra in ('  @@map("a")\n', "  @@id([id, x])\n", '  name String @map("n")\n', "  @@ignore\n"):
            with self.subTest(extra=extra):
                with self.assertRaises(self.gen.UnsupportedSyntax):
                    self.gen.parse_schema(base % extra)
        for block in ("view V {\n  id String @unique\n}\n", "type T {\n  a String\n}\n"):
            with self.subTest(block=block):
                with self.assertRaises(self.gen.UnsupportedSyntax):
                    self.gen.parse_schema(block)
        bad = self.tmp / "bad.prisma"
        bad.write_text(base % '  @@map("a")\n', encoding="utf-8")
        res = run("--schema", str(bad), "--doc", str(self.copy_doc()))
        self.assertEqual(res.returncode, 2, res.stdout + res.stderr)
        self.assertIn("unsupported", res.stderr)

    def test_cardinality_marks(self) -> None:
        schema = self.gen.parse_schema(
            "model P {\n  id String @id\n  kids K[]\n  one O?\n}\n"
            "model K {\n  id String @id\n  pId String?\n  p P? @relation(fields: [pId], references: [id])\n}\n"
            "model O {\n  id String @id\n  pId String @unique\n  p P @relation(fields: [pId], references: [id])\n}\n"
        )
        er = self.gen.render_er(schema)
        self.assertIn('    P |o--o{ K : "pId"', er)
        self.assertIn('    P ||--o| O : "pId"', er)
        self.assertIn("        string pId FK, UK", er)
        self.assertIn('        string pId FK "nullable"', er)


class StarterTest(unittest.TestCase):
    """The arch-docs skill's DATABASE starter carries markers this generator accepts."""

    STARTER = PLUGIN / "skills" / "arch-docs" / "DATABASE_TEMPLATE.md"

    def test_generator_fills_the_starter_and_keeps_the_rest(self) -> None:
        tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, tmp)
        doc = tmp / "DATABASE.md"
        starter = self.STARTER.read_text(encoding="utf-8")
        doc.write_text(starter, encoding="utf-8")
        self.assertEqual(run("--check", "--doc", str(doc)).returncode, 1)  # empty blocks are stale
        res = run("--doc", str(doc))
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        after = doc.read_text(encoding="utf-8")
        self.assertIn("erDiagram", between(after, ER_START, ER_END))
        self.assertEqual(outside(after), outside(starter))
        self.assertEqual(run("--check", "--doc", str(doc)).returncode, 0)


class ConfigTest(unittest.TestCase):
    """--schema and --doc default to generators.schema / generators.databaseDoc of the consumer."""

    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp)
        shutil.copytree(CONSUMER, self.tmp, dirs_exist_ok=True)

    def config(self, generators: dict | None, rel: str = "plan_sync/board.config.json") -> Path:
        path = self.tmp / rel
        data = json.loads((CONSUMER / "plan_sync" / "board.config.json").read_text(encoding="utf-8"))
        if generators is None:
            data.pop("generators", None)
        else:
            data["generators"] = generators
        path.write_text(json.dumps(data), encoding="utf-8")
        return path

    def test_no_configured_schema_exits_2_with_the_config_hint(self) -> None:
        self.config(None)
        res = run("--check", root=self.tmp)
        self.assertEqual(res.returncode, 2, res.stdout + res.stderr)
        self.assertIn("configure generators.schema in plan_sync/board.config.json", res.stderr)
        # --schema on the command line still works without the key
        res = run("--check", "--schema", str(self.tmp / "db" / "schema.prisma"), root=self.tmp)
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)

    def test_defaults_come_from_the_config_relative_to_the_root(self) -> None:
        (self.tmp / "schema").mkdir()
        shutil.move(str(self.tmp / "db" / "schema.prisma"), str(self.tmp / "schema" / "main.prisma"))
        shutil.move(str(self.tmp / "plan_sync" / "DATABASE.md"), str(self.tmp / "docs.md"))
        self.config({"schema": "schema/main.prisma", "databaseDoc": "docs.md"})
        res = run("--check", root=self.tmp)
        self.assertEqual(res.returncode, 1, res.stdout + res.stderr)  # the source path in the note changed
        res = run(root=self.tmp)
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertIn("from schema/main.prisma;", (self.tmp / "docs.md").read_text(encoding="utf-8"))
        self.assertEqual(run("--check", root=self.tmp).returncode, 0)

    def test_root_defaults_to_the_git_top_level_and_config_can_be_named(self) -> None:
        subprocess.run(["git", "-C", str(self.tmp), "init", "-q"], check=True, capture_output=True)
        res = run("--check", root=None, cwd=self.tmp / "db")
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        other = self.config({"schema": "db/schema.prisma", "databaseDoc": "plan_sync/DATABASE.md"}, rel="cfg.json")
        (self.tmp / "plan_sync" / "board.config.json").unlink()
        res = run("--check", root=self.tmp)
        self.assertEqual(res.returncode, 2, res.stdout + res.stderr)
        self.assertIn("board.config.json", res.stderr)
        res = run("--check", "--config", str(other), root=self.tmp)
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)


if __name__ == "__main__":
    unittest.main()
