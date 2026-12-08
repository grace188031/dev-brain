"""Tests for scripts/lesson_gate.py: the Lesson gate's decision on a pull request
into staging (the rules are the script's docstring).

Run from the plugin root: python3 -m unittest discover -s scripts/tests

Every case runs the script as the workflow does (`python3 -I`), on files written
to a temporary directory: the PR's changed-files JSON, the base and head copies
of skills/lessons/LESSONS.md and the compare `ahead_by` value.
"""

from __future__ import annotations

import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
PLUGIN = SCRIPTS.parent
LESSONS = PLUGIN / "skills" / "lessons" / "LESSONS.md"
TOOL = SCRIPTS / "lesson_gate.py"
sys.path.insert(0, str(SCRIPTS))
import lessons_check as lc  # noqa: E402

LPATH = "skills/lessons/LESSONS.md"

BASE = """# LESSONS

Intro prose naming L10 and B14 to B18 as unused ids.

## 1. Process

| # | Lesson | Source | What prevents it now |
|---|---|---|---|
| P1 | Document before implementing: the story doc lands before any code. | origin bug-1 | `/dev-brain:start` |
| P2 | Never pipe into `grep -q` under `set -o pipefail`: grep exits at the first match and the writer gets SIGPIPE. | origin bug-2 | `ci` skill |

## 2. CI and release

| # | Lesson | Source | What prevents it now |
|---|---|---|---|
| C1 | Two jobs can share a check name; classify every `workflow|name` row, never a name-unique set. | origin | `GUARD_EXPECTED_ROW` |

## 7. Backend

| # | Lesson | Source | What prevents it now |
|---|---|---|---|
| B12 | A background job that retries forever hides its failure; cap the retries and alert on the last one. | origin bug-12 | job runner config |
| B13 | Idempotency keys belong to the request, not the handler: a retried webhook must not charge twice. | origin bug-13 | webhook handler test |

## 8. LLM pipelines

| # | Lesson | Source | What prevents it now |
|---|---|---|---|
| L9 | A broken model deployment can return a constant blob on every input. | origin bug-240 | post-deploy probe |

## How a lesson gets here

Prose.
"""

# New lessons, unrelated to every base row and to each other.
NEW = [
    "A scheduled workflow runs only from the default branch, so a cron edited on a feature branch never fires until it merges.",
    "Browser caches keep an old service worker alive for a day; ship a kill switch before the first worker goes live.",
    "Feature flags read at import time freeze for the life of the process; read them per request.",
    "Time zones belong at the edges: store UTC, convert for display only, and test the hour a clock changes.",
    "A migration that renames a column breaks the old release still serving traffic; add, backfill, switch, then drop.",
]


def row(rid: str, lesson: str, origin: str = "origin project, 2026-12-08", prevents: str = "doctrine") -> str:
    return f"| {rid} | {lesson} | {origin} | {prevents} |"


def insert_after(text: str, anchor: str, *rows: str) -> str:
    """text with rows inserted after the line that starts with anchor."""
    lines = text.split("\n")
    i = next(n for n, line in enumerate(lines) if line.startswith(anchor))
    return "\n".join(lines[:i + 1] + list(rows) + lines[i + 1:])


def lessons_entry(**over) -> dict:
    e = {"filename": LPATH, "status": "modified", "additions": 1, "deletions": 0, "changes": 1,
         "patch": "@@ untrusted, never read @@"}
    e.update(over)
    return e


class Gate(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="lesson-gate-test."))

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    def gate(self, head: str | bytes | None, base: str | bytes = BASE, files: object = None, ahead: object = 3,
             extra: tuple = (), raw_files: str | None = None, omit: tuple = ()) -> subprocess.CompletedProcess:
        def put(name: str, data: str | bytes) -> str:
            p = self.tmp / name
            if isinstance(data, bytes):
                p.write_bytes(data)
            else:
                p.write_bytes(data.encode("utf-8"))
            return str(p)

        args = []
        if "files" not in omit:
            args += ["--files", put("files.json", raw_files if raw_files is not None
                                    else json.dumps([lessons_entry()] if files is None else files))]
        if "base" not in omit:
            args += ["--base", put("base.md", base)]
        if "head" not in omit:
            args += ["--head", put("head.md", head if head is not None else base)]
        if "ahead" not in omit:
            args += ["--ahead-by", put("ahead.txt", str(ahead))]
        args += ["--rows-out", str(self.tmp / "rows.txt")]
        return subprocess.run([sys.executable, "-I", str(TOOL), *args, *extra],
                              capture_output=True, text=True, timeout=60)

    def assertPass(self, r: subprocess.CompletedProcess) -> None:
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("PASS", r.stdout)

    def assertRefused(self, r: subprocess.CompletedProcess, *needles: str) -> None:
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("REFUSED", r.stdout)
        for n in needles:
            self.assertIn(n, r.stdout)
        self.assertFalse((self.tmp / "rows.txt").exists(), "rows file written on a refusal")

    def assertUsage(self, r: subprocess.CompletedProcess) -> None:
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertNotIn("PASS", r.stdout)
        self.assertFalse((self.tmp / "rows.txt").exists(), "rows file written on a usage error")


# ── passes ───────────────────────────────────────────────────────────────────
class Passes(Gate):
    def test_one_row(self) -> None:
        r = self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0])))
        self.assertPass(r)
        self.assertIn("LESSON-ONLY", r.stdout)
        self.assertIn("C2", r.stdout)
        self.assertEqual((self.tmp / "rows.txt").read_text(encoding="utf-8"), row("C2", NEW[0]) + "\n")

    def test_three_rows_in_two_sections(self) -> None:
        head = insert_after(BASE, "| P2 ", row("P3", NEW[0]), row("P4", NEW[1]))
        head = insert_after(head, "| L9 ", row("L11", NEW[2]))      # L10 is reserved
        r = self.gate(head)
        self.assertPass(r)
        for rid in ("P3", "P4", "L11"):
            self.assertIn(rid, r.stdout)
        self.assertEqual(len((self.tmp / "rows.txt").read_text(encoding="utf-8").splitlines()), 3)

    def test_reserved_ids_are_skipped(self) -> None:
        self.assertPass(self.gate(insert_after(BASE, "| B13 ", row("B19", NEW[0]))))

    def test_sync_checks_nothing_else(self) -> None:
        # main -> staging: every head commit is on main. Files and texts are not read.
        r = self.gate("anything", base="else", files=[{"filename": "hooks/x.sh", "status": "modified"}] * 400, ahead=0)
        self.assertPass(r)
        self.assertIn("SYNC", r.stdout)
        self.assertFalse((self.tmp / "rows.txt").exists())

    def test_near_passes_with_a_note(self) -> None:
        near = "A pipe into a quiet grep under pipefail fails at random: the writer dies of SIGPIPE on large input."
        r = self.gate(insert_after(BASE, "| C1 ", row("C2", near)))
        self.assertPass(r)
        self.assertIn("note", r.stdout.lower())
        self.assertIn("P2", r.stdout)

    def test_append_row_output_on_the_real_file_passes_for_every_prefix(self) -> None:
        # The id rule is append_row's: whatever `lessons_check.py append` writes, the gate accepts.
        base = LESSONS.read_text(encoding="utf-8")
        prefixes = sorted({e.id.rstrip("abcdefghijklmnopqrstuvwxyz").rstrip("0123456789")
                           for e in lc.parse_lessons(LESSONS) if lc.ID_RE.match(e.id)})
        self.assertGreaterEqual(len(prefixes), 8)
        for n, prefix in enumerate(prefixes):
            with self.subTest(prefix=prefix):
                copy = self.tmp / "real.md"
                copy.write_text(base, encoding="utf-8")
                rid = lc.append_row(copy, prefix, NEW[n % len(NEW)], "origin project, 2026-12-08", "doctrine")
                r = self.gate(copy.read_text(encoding="utf-8"), base=base)
                self.assertPass(r)
                self.assertIn(rid, r.stdout)
                (self.tmp / "rows.txt").unlink()

    def test_a_workflow_command_in_a_passing_row_is_never_printed_raw(self) -> None:
        lesson = "A step that prints `::error::` with untrusted text lets that text add annotations; encode `%0A` first."
        r = self.gate(insert_after(BASE, "| C1 ", row("C2", lesson)))
        self.assertPass(r)
        self.assertNotIn("::", r.stdout)
        self.assertNotIn("%0A", r.stdout)


# ── refusals: which files changed ────────────────────────────────────────────
class FileRefusals(Gate):
    HEAD = insert_after(BASE, "| C1 ", row("C2", NEW[0]))

    def test_second_file(self) -> None:
        r = self.gate(self.HEAD, files=[lessons_entry(), {"filename": "README.md", "status": "modified"}])
        self.assertRefused(r, "README.md")

    def test_lessons_plus_a_workflow(self) -> None:
        r = self.gate(self.HEAD, files=[lessons_entry(), {"filename": ".github/workflows/lesson-gate.yml", "status": "modified"}])
        self.assertRefused(r, ".github/workflows/lesson-gate.yml")

    def test_only_another_file(self) -> None:
        self.assertRefused(self.gate(self.HEAD, files=[{"filename": "scripts/lesson_gate.py", "status": "modified"}]))

    def test_renamed(self) -> None:
        r = self.gate(self.HEAD, files=[lessons_entry(status="renamed", previous_filename="skills/lessons/OLD.md")])
        self.assertRefused(r, "renamed")

    def test_previous_filename_alone_is_a_rename(self) -> None:
        self.assertRefused(self.gate(self.HEAD, files=[lessons_entry(previous_filename=LPATH)]))

    def test_added_or_removed(self) -> None:
        for status in ("added", "removed", "copied", "changed"):
            with self.subTest(status=status):
                self.assertRefused(self.gate(self.HEAD, files=[lessons_entry(status=status)]))

    def test_no_files(self) -> None:
        self.assertRefused(self.gate(self.HEAD, files=[]))

    def test_draft_check_needs_the_maintainer(self) -> None:
        r = self.gate(self.HEAD, files=[lessons_entry(), {"filename": "checks/drafts/C2.sh", "status": "added"}])
        self.assertRefused(r, "checks/drafts/C2.sh", "maintainer")

    def test_three_hundred_files(self) -> None:
        files = [lessons_entry()] + [{"filename": f"docs/f{n}.md", "status": "modified"} for n in range(299)]
        self.assertRefused(self.gate(self.HEAD, files=files), "300")


# ── refusals: what changed in LESSONS.md ─────────────────────────────────────
class ContentRefusals(Gate):
    def test_no_row_added(self) -> None:
        self.assertRefused(self.gate(BASE))

    def test_deleted_line(self) -> None:
        head = insert_after(BASE, "| C1 ", row("C2", NEW[0])).replace("Prose.\n", "")
        self.assertRefused(self.gate(head), "changed or removed")

    def test_edited_existing_row(self) -> None:
        head = insert_after(BASE, "| C1 ", row("C2", NEW[0])).replace("lands before any code", "lands before code")
        self.assertRefused(self.gate(head), "changed or removed")

    def test_row_inserted_mid_table(self) -> None:
        self.assertRefused(self.gate(insert_after(BASE, "| B12 ", row("B19", NEW[0]))), "end of")

    def test_row_inserted_before_the_header_separator(self) -> None:
        self.assertRefused(self.gate(insert_after(BASE, "| # | Lesson", row("P3", NEW[0]))))

    def test_row_outside_a_table(self) -> None:
        self.assertRefused(self.gate(insert_after(BASE, "Prose.", row("C2", NEW[0]))))
        self.assertRefused(self.gate(insert_after(BASE, "Intro prose", row("C2", NEW[0]))))

    def test_row_after_the_blank_line_below_a_table(self) -> None:
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", "", row("C2", NEW[0]))))

    def test_new_section(self) -> None:
        head = insert_after(BASE, "| L9 ", "", "## 9. Mobile", "", "| # | Lesson | Source | What prevents it now |",
                            "|---|---|---|---|", row("M1", NEW[0]))
        self.assertRefused(self.gate(head))

    def test_wrong_id_skips_a_number(self) -> None:
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", row("C3", NEW[0]))), "C2")

    def test_wrong_id_reuses_one(self) -> None:
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", row("C1", NEW[0]))), "C2")

    def test_wrong_id_reserved(self) -> None:
        self.assertRefused(self.gate(insert_after(BASE, "| B13 ", row("B14", NEW[0]))), "B19")

    def test_wrong_prefix(self) -> None:
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", row("P3", NEW[0]))), "C2")

    def test_id_with_a_suffix(self) -> None:
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", row("C2a", NEW[0]))))

    def test_two_rows_not_consecutive(self) -> None:
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0]), row("C4", NEW[1]))), "C3")

    def test_wrong_column_count(self) -> None:
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", f"| C2 | {NEW[0]} | origin |")), "column")
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", f"| C2 | {NEW[0]} | origin | doctrine | extra |")), "column")

    def test_empty_cell(self) -> None:
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", f"| C2 | {NEW[0]} |  | doctrine |")), "empty")

    def test_not_a_row_shape(self) -> None:
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", f"| C2 | {NEW[0]} | origin | doctrine")))

    def test_duplicate_of_a_base_row(self) -> None:
        dup = "Never pipe into `grep -q` under `set -o pipefail`: grep exits at the first match and the writer gets SIGPIPE."
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", row("C2", dup))), "duplicate", "P2")

    def test_two_identical_inserted_rows(self) -> None:
        r = self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0]), row("C3", NEW[0])))
        self.assertRefused(r, "duplicate", "C2")

    def test_email_is_refused_and_not_echoed(self) -> None:
        r = self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0] + " Ask jane.doe@acme-corp.co.uk first.")))
        self.assertRefused(r, "email address")
        self.assertNotIn("jane.doe@acme-corp.co.uk", r.stdout + r.stderr)

    def test_token_is_refused_and_not_echoed(self) -> None:
        tok = "ghp_" + "Ab3dE5fG7hJ9kL1mN3pQ5rS7tU9vW1xY3z"
        r = self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0] + f" The old key was {tok} there.")))
        self.assertRefused(r, "secret-looking token")
        self.assertNotIn(tok, r.stdout + r.stderr)
        self.assertNotIn(NEW[0], r.stdout + r.stderr)

    def test_more_than_ten_rows(self) -> None:
        rows = [row(f"C{n + 2}", f"Lesson number {n} about topic{n} keeps distinct words alpha{n} beta{n} gamma{n}.")
                for n in range(11)]
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", *rows)), "10")

    def test_crlf_on_the_inserted_row(self) -> None:
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0]) + "\r")))

    def test_base_line_endings_changed(self) -> None:
        head = insert_after(BASE, "| C1 ", row("C2", NEW[0])).replace("\n", "\r\n")
        self.assertRefused(self.gate(head))

    def test_final_newline_removed(self) -> None:
        head = insert_after(BASE, "| C1 ", row("C2", NEW[0]))
        self.assertRefused(self.gate(head.rstrip("\n")))

    def test_final_newline_added(self) -> None:
        base = BASE.rstrip("\n")
        self.assertRefused(self.gate(insert_after(base, "| C1 ", row("C2", NEW[0])) + "\n", base=base))

    def test_row_in_an_earlier_table_of_the_same_prefix(self) -> None:
        # append_row adds after the LAST row with the prefix; an earlier C table is not "the end".
        base = BASE + "\n| # | Lesson | Source | What prevents it now |\n|---|---|---|---|\n| C9 | x y z w | o | p |"
        self.assertRefused(self.gate(insert_after(base, "| C1 ", row("C10", NEW[0])), base=base))
        # ...while the last C table at the end of a file with no final newline takes it.
        self.assertPass(self.gate(base + "\n" + row("C10", NEW[0]), base=base))

    def test_ansi_escape_is_refused_and_never_printed(self) -> None:
        r = self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0] + " \x1b[31mred\x1b[0m")))
        self.assertRefused(r, "control")
        self.assertNotIn("\x1b", r.stdout + r.stderr)

    def test_workflow_command_in_a_refused_row_is_never_printed_raw(self) -> None:
        r = self.gate(insert_after(BASE, "| C1 ", row("C3::error::x%0A::warning::y", NEW[0])))
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        for bad in ("::error", "::warning", "%0A"):
            self.assertNotIn(bad, r.stdout + r.stderr)

    def test_unicode_line_separator_is_refused(self) -> None:
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0] + " ::error::x"))), "control")

    def test_skip_marker_is_refused(self) -> None:
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0] + " <!-- dev-brain:skip x -->"))))

    def test_open_pr_older_holds_the_lesson(self) -> None:
        prs = [{"number": 7, "headRefName": "lesson/x", "isCrossRepository": False,
                "title": "docs(lessons)", "body": f"## Lesson\n\n{NEW[0]}\n"}]
        p = self.tmp / "prs.json"
        p.write_text(json.dumps(prs), encoding="utf-8")
        head = insert_after(BASE, "| C1 ", row("C2", NEW[0]))
        self.assertRefused(self.gate(head, extra=("--open-prs-json", str(p), "--pr-number", "9")), "#7")
        self.assertPass(self.gate(head, extra=("--open-prs-json", str(p), "--pr-number", "5")))
        self.assertPass(self.gate(head, extra=("--open-prs-json", str(p), "--pr-number", "7")))


# ── exit 2: usage, unreadable or malformed input (never a pass) ──────────────
class Usage(Gate):
    HEAD = insert_after(BASE, "| C1 ", row("C2", NEW[0]))

    def test_malformed_files_json(self) -> None:
        self.assertUsage(self.gate(self.HEAD, raw_files="[{not json"))

    def test_files_json_not_a_list(self) -> None:
        self.assertUsage(self.gate(self.HEAD, raw_files='{"message": "Not Found"}'))

    def test_files_json_entry_without_filename(self) -> None:
        self.assertUsage(self.gate(self.HEAD, raw_files='[{"status": "modified"}]'))

    def test_missing_files(self) -> None:
        for name in ("files", "base", "head", "ahead"):
            with self.subTest(missing=name):
                self.assertUsage(self.gate(self.HEAD, omit=(name,)))

    def test_nonexistent_path(self) -> None:
        r = subprocess.run([sys.executable, "-I", str(TOOL), "--files", str(self.tmp / "nope.json"), "--base",
                            str(self.tmp / "nope.md"), "--head", str(self.tmp / "nope2.md"), "--ahead-by",
                            str(self.tmp / "nope.txt")], capture_output=True, text=True, timeout=60)
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)

    def test_bad_ahead_by(self) -> None:
        for value in ("", "x", "-1", "1.5", "null", " 0x1"):
            with self.subTest(ahead=value):
                self.assertUsage(self.gate(self.HEAD, ahead=value))

    def test_base_not_utf8(self) -> None:
        self.assertUsage(self.gate(self.HEAD, base=b"\xff\xfe broken"))

    def test_head_not_utf8(self) -> None:
        self.assertUsage(self.gate(b"\xff\xfe broken"))

    def test_open_prs_without_pr_number(self) -> None:
        p = self.tmp / "prs.json"
        p.write_text("[]", encoding="utf-8")
        self.assertUsage(self.gate(self.HEAD, extra=("--open-prs-json", str(p))))

    def test_open_prs_malformed(self) -> None:
        p = self.tmp / "prs.json"
        p.write_text('{"message": "Bad credentials"}', encoding="utf-8")
        self.assertUsage(self.gate(self.HEAD, extra=("--open-prs-json", str(p), "--pr-number", "3")))


if __name__ == "__main__":
    unittest.main()
