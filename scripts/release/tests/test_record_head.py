"""RECORD_HEAD: the review record's HEAD_SHA, as a list line or as a table row (the first one counts)."""
from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
import release_tag  # noqa: E402

A, B = "62f64a2e10b0ea3992c306cc12cd791eb2e8eac5", "33f761b110e49b25d651433add5bafc4864122a1"


def head(text: str):
    m = release_tag.RECORD_HEAD.search(text)
    return m and (m.group(1) or m.group(2))


class RecordHeadTest(unittest.TestCase):
    def test_the_list_line_is_read(self) -> None:
        self.assertEqual(head(f"# Release review #20\n\n- HEAD_SHA (origin/staging = PR head): `{A}`\n"), A)
        self.assertEqual(head("- HEAD_SHA: `deadbee`\n"), "deadbee")

    def test_a_table_row_is_read_bare_or_backticked_and_the_first_version_counts(self) -> None:
        table = f"## Version 7\n\n| Field | Value |\n|---|---|\n| HEAD_SHA | {A} |\n\n## Version 6\n\n| HEAD_SHA | {B} |\n"
        self.assertEqual(head(table), A)
        self.assertEqual(head(f"| HEAD_SHA | `{A}` (`origin/staging`, after PR #21 merged) |\n"), A)
        self.assertEqual(head(f"|HEAD_SHA|{A}|\n"), A)
        self.assertEqual(head(f"| HEAD_SHA | {B} |\n\n- HEAD_SHA: `{A}`\n"), B)

    def test_other_shapes_name_no_head(self) -> None:
        for text in (f"HEAD_SHA: {A}\n", f"| BASE_SHA | {A} |\n", f"| HEAD_SHA | see {A} |\n", "| HEAD_SHA | main |\n",
                     f"| HEAD_SHA | {A}0 |\n", f"| HEAD_SHA | {A[:39]}G |\n", f"prose | HEAD_SHA | {A} |\n",
                     f"| OLD_HEAD_SHA | {A} |\n", f"- HEAD_SHA: {A}\n"):
            self.assertIsNone(head(text), text)


if __name__ == "__main__":
    unittest.main()
