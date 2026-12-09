"""Tests for scripts/lesson_notice.py: the daily notice that a batch of lessons on staging
is ready for review (the rules are the script's docstring).

Run from the plugin root: python3 -m unittest discover -s scripts/tests

Each case builds main and staging in a throwaway git repository with plumbing
(test_lesson_gate's Repo, with chosen dates): a lesson lands on staging as GitHub merges a
lesson PR, the contributor's one commit plus a merge commit on staging's first parent.
"""

from __future__ import annotations

import io
import shutil
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest import mock

TESTS = Path(__file__).resolve().parent
SCRIPTS = TESTS.parent
TOOL = SCRIPTS / "lesson_notice.py"
sys.path.insert(0, str(TESTS))
sys.path.insert(0, str(SCRIPTS))
from test_lesson_batch import BASE, row, unique_lesson  # noqa: E402  (no TestCase imported)
from test_lesson_gate import GIT_ENV, LPATH, Repo, insert_after  # noqa: E402

NOW = datetime(2026, 12, 9, 12, 0, 0, tzinfo=timezone.utc)
NOW_ARG = "2026-12-09T12:00:00Z"
OLD = NOW - timedelta(days=200)


def stamp(when: datetime) -> str:
    return when.strftime("%Y-%m-%dT%H:%M:%SZ")


class DatedRepo(Repo):
    """Repo whose next commits carry the author and committer dates set in `dates`."""

    def __init__(self, path: Path) -> None:
        self.dates: dict[str, str] = {}
        super().__init__(path)

    def git(self, *args: str, data: bytes | None = None) -> str:
        r = subprocess.run(["git", "-C", str(self.path), *args], input=data, capture_output=True,
                           env={**GIT_ENV, **self.dates}, timeout=30)
        if r.returncode:
            raise AssertionError(f"git {' '.join(args)}: {r.stderr.decode(errors='replace')}")
        return r.stdout.decode().strip()

    def at(self, committer: datetime, author: datetime | None = None) -> "DatedRepo":
        self.dates = {"GIT_COMMITTER_DATE": stamp(committer), "GIT_AUTHOR_DATE": stamp(author or committer)}
        return self


def rows(first: int, n: int) -> list[str]:
    """n new rows of the LLM table, ids L<first>.. (L10 is reserved), unrelated lessons."""
    return [row(f"L{k}", unique_lesson(k)) for k in range(first, first + n)]


class Notice(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="lesson-notice-test."))
        self.repo = DatedRepo(self.tmp / "repo")
        self.out = self.tmp / "out"
        self.main = self.repo.at(OLD).commit([], {LPATH: BASE, "README.md": "readme\n"}, "init\n")
        self.staging = self.main
        self.added: list[str] = []

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    # ── building staging ─────────────────────────────────────────────────────
    def land(self, new_rows: list[str], merged: datetime, authored: datetime | None = None) -> None:
        """One lesson PR: the contributor's commit (its own dates, forgeable) on the staging
        tip, then GitHub's merge commit on staging, committed at `merged`."""
        self.added += new_rows
        text = insert_after(BASE, "| L9 ", *self.added)
        when = authored or merged
        contrib = self.repo.at(when, when).commit([self.staging], {LPATH: text}, "docs(lessons): rows\n")
        self.staging = self.repo.at(merged).commit([self.staging, contrib], {LPATH: text}, "Merge pull request\n")

    # ── running ──────────────────────────────────────────────────────────────
    def args(self, main: str | None = None, staging: str | None = None, now: str = NOW_ARG) -> list[str]:
        return ["--repo", str(self.repo.path), "--main", main or self.main, "--staging", staging or self.staging,
                "--now", now, "--out-dir", str(self.out)]

    def run_tool(self, *extra: str, **kw) -> subprocess.CompletedProcess:
        return subprocess.run([sys.executable, "-I", str(TOOL), *self.args(**kw), *extra],
                              capture_output=True, text=True, timeout=120)

    def ok(self, **kw) -> tuple[dict[str, str], str]:
        r = self.run_tool(**kw)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        return self.read_out()

    def read_out(self) -> tuple[dict[str, str], str]:
        lines = (self.out / "state.txt").read_text(encoding="utf-8").split("\n")
        self.assertEqual(lines[-1], "", "state.txt ends with a newline")
        keys = [ln.split("=", 1)[0] for ln in lines[:-1]]
        self.assertEqual(keys, ["count", "oldest_days", "due", "staging", "main"])
        state = dict(ln.split("=", 1) for ln in lines[:-1])
        return state, (self.out / "body.md").read_text(encoding="utf-8")

    def in_process(self) -> tuple[int, str]:
        import lesson_notice
        err = io.StringIO()
        with redirect_stdout(io.StringIO()), redirect_stderr(err):
            rc = lesson_notice.main(self.args())
        return rc, err.getvalue()


class Decisions(Notice):
    def test_no_candidates(self) -> None:
        state, body = self.ok()
        self.assertEqual(state, {"count": "0", "oldest_days": "0", "due": "false",
                                 "staging": self.staging, "main": self.main})
        self.assertIn(self.staging, body)
        self.assertIn("No lesson rows in this change.", body)

    def test_fourteen_rows_thirteen_days_old_are_not_due(self) -> None:
        self.land(rows(11, 7), NOW - timedelta(days=13, hours=1))
        self.land(rows(18, 7), NOW - timedelta(days=2))
        state, body = self.ok()
        self.assertEqual((state["count"], state["oldest_days"], state["due"]), ("14", "13", "false"))
        self.assertIn("14", body)
        self.assertIn("## Lesson batch", body)            # lesson_batch's summary follows the header
        self.assertIn("L24", body)

    def test_fifteen_rows_are_due(self) -> None:
        self.land(rows(11, 8), NOW - timedelta(days=1))
        self.land(rows(19, 7), NOW - timedelta(hours=3))
        state, _ = self.ok()
        self.assertEqual((state["count"], state["oldest_days"], state["due"]), ("15", "1", "true"))

    def test_one_row_fourteen_days_old_is_due(self) -> None:
        self.land(rows(11, 1), NOW - timedelta(days=14))
        state, body = self.ok()
        self.assertEqual((state["count"], state["oldest_days"], state["due"]), ("1", "14", "true"))
        self.assertIn("CONTRIBUTING.md", body)
        self.assertIn(self.main, body)

    def test_forged_contributor_dates_are_ignored(self) -> None:
        # The contributor's commit claims to be 100 days old; GitHub merged it yesterday.
        self.land(rows(11, 1), NOW - timedelta(days=1), authored=NOW - timedelta(days=100))
        state, _ = self.ok()
        self.assertEqual((state["count"], state["oldest_days"], state["due"]), ("1", "1", "false"))

    def test_future_dated_merge_counts_as_age_zero(self) -> None:
        self.land(rows(11, 1), NOW + timedelta(days=30))
        state, _ = self.ok()
        self.assertEqual((state["count"], state["oldest_days"], state["due"]), ("1", "0", "false"))

    def test_landing_is_the_merge_that_added_the_row_not_a_later_one(self) -> None:
        self.land(rows(11, 1), NOW - timedelta(days=20))
        self.land(rows(12, 1), NOW - timedelta(days=1))   # a later merge still holds L11
        state, _ = self.ok()
        self.assertEqual((state["count"], state["oldest_days"], state["due"]), ("2", "20", "true"))

    def test_staging_behind_main_is_reported_not_a_crash(self) -> None:
        self.land(rows(11, 1), NOW - timedelta(days=2))
        main_text = insert_after(BASE, "| S1 ", row("S2", unique_lesson(99)))
        main2 = self.repo.at(NOW - timedelta(days=1)).commit([self.main], {LPATH: main_text}, "release\n")
        state, body = self.ok(main=main2)
        self.assertEqual((state["count"], state["main"]), ("1", main2))
        self.assertIn("behind main", body)
        self.assertIn("S2", body)


class Body(Notice):
    def test_truncated_body_says_so(self) -> None:
        import lesson_notice
        self.land(rows(11, 15), NOW - timedelta(days=1))
        with mock.patch.object(lesson_notice, "BODY_CAP", 3000):
            rc, err = self.in_process()
        self.assertEqual(rc, 0, err)
        state, body = self.read_out()
        self.assertEqual(state["due"], "true")
        self.assertLessEqual(len(body), 3000)
        self.assertIn("truncated", body.strip().split("\n")[-1])
        self.assertIn("run the summary locally", body.strip().split("\n")[-1])
        fences = [ln for ln in body.split("\n") if ln.startswith("```")]
        self.assertEqual(len(fences) % 2, 0, "a cut inside a code block is closed")

    def test_full_body_is_not_marked_truncated(self) -> None:
        self.land(rows(11, 2), NOW - timedelta(days=1))
        _, body = self.ok()
        self.assertNotIn("truncated", body)

    def test_summary_failure_still_writes_the_state(self) -> None:
        import lesson_notice
        self.land(rows(11, 15), NOW - timedelta(days=1))
        with mock.patch.object(lesson_notice.lb, "summary", side_effect=lesson_notice.lb.InputError("boom here")):
            rc, err = self.in_process()
        self.assertEqual(rc, 0, err)
        state, body = self.read_out()
        self.assertEqual((state["count"], state["due"]), ("15", "true"))
        self.assertIn("could not be generated", body)
        self.assertIn("boom here", body)


class Errors(Notice):
    def test_bad_sha_is_exit_2(self) -> None:
        r = self.run_tool(main="not-a-sha")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertFalse((self.out / "state.txt").exists())

    def test_unknown_commit_is_exit_2(self) -> None:
        r = self.run_tool(staging="0" * 40)
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)

    def test_bad_now_is_exit_2(self) -> None:
        for bad in ("2026-12-09", "2026-12-09T12:00:00+02:00", "yesterday"):
            r = self.run_tool(now=bad)
            self.assertEqual(r.returncode, 2, bad + r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main()
