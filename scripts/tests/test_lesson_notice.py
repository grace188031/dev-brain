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
        # The merge's AUTHOR date differs from its committer date: only the committer date counts.
        self.staging = self.repo.at(merged, merged - timedelta(days=100)).commit(
            [self.staging, contrib], {LPATH: text}, "Merge pull request\n")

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
        self.assertEqual(keys, ["count", "oldest_days", "due", "irregular", "staging", "main", "action"])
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
        self.assertEqual(state, {"count": "0", "oldest_days": "0", "due": "false", "irregular": "false",
                                 "staging": self.staging, "main": self.main, "action": "close_released"})
        self.assertEqual(body.split("\n")[0], f"<!-- lesson-batch staging={self.staging} -->")
        self.assertIn(self.staging, body)
        self.assertIn("nothing waits for review", body)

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
        self.assertEqual((state["count"], state["oldest_days"], state["due"], state["action"]), ("15", "1", "true", "notify"))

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

    def test_young_rows_not_due_close(self) -> None:
        self.land(rows(11, 3), NOW - timedelta(days=2))
        state, body = self.ok()
        self.assertEqual((state["count"], state["due"], state["action"]), ("3", "false", "close_not_due"))
        self.assertIn("new lesson row", body)
        self.assertIn('CONTRIBUTING.md, "Releasing a lesson batch"', body)

    def test_squash_style_commit_counts_its_committer_date(self) -> None:
        # One first-parent commit (no merge) authored in 2020, committed now: age 0.
        text = insert_after(BASE, "| L9 ", *rows(11, 1))
        self.staging = self.repo.at(NOW, datetime(2020, 1, 1, tzinfo=timezone.utc)).commit(
            [self.staging], {LPATH: text}, "squash\n")
        state, _ = self.ok()
        self.assertEqual((state["count"], state["oldest_days"], state["due"]), ("1", "0", "false"))

    def test_editing_a_waiting_row_restarts_its_clock(self) -> None:
        self.land(rows(11, 1), NOW - timedelta(days=20))
        edited = [self.added[0].replace("stay apart.", "stay apart, edited.")]
        self.added = []
        self.land(edited, NOW - timedelta(days=3))
        state, _ = self.ok()
        self.assertEqual((state["count"], state["oldest_days"], state["due"]), ("1", "3", "false"))

    def test_future_dated_merge_counts_as_age_zero(self) -> None:
        self.land(rows(11, 1), NOW + timedelta(days=30))
        state, _ = self.ok()
        self.assertEqual((state["count"], state["oldest_days"], state["due"]), ("1", "0", "false"))

    def test_landing_is_the_merge_that_added_the_row_not_a_later_one(self) -> None:
        self.land(rows(11, 1), NOW - timedelta(days=20))
        self.land(rows(12, 1), NOW - timedelta(days=1))   # a later merge still holds L11
        state, _ = self.ok()
        self.assertEqual((state["count"], state["oldest_days"], state["due"]), ("2", "20", "true"))

    def test_staging_behind_main_is_a_note_not_an_action(self) -> None:
        self.land(rows(11, 1), NOW - timedelta(days=2))
        main_text = insert_after(BASE, "| S1 ", row("S2", unique_lesson(99)))
        main2 = self.repo.at(NOW - timedelta(days=1)).commit([self.main], {LPATH: main_text}, "release\n")
        state, body = self.ok(main=main2)
        self.assertEqual((state["count"], state["main"], state["due"], state["irregular"], state["action"]),
                         ("1", main2, "false", "false", "close_not_due"))
        self.assertIn("staging does not contain main's latest commit; sync it before the release PR", body)
        self.assertNotIn("re-run", body)


REWORD = ("the story doc lands before any code.", "the story doc lands first.")


class Shapes(Notice):
    """The fork-point rules: what staging changed since it forked from main."""

    # ── helpers ──────────────────────────────────────────────────────────────
    def main_moves(self, text: str | None = None) -> str:
        """main gains a commit after the fork (a release of something else): main is then
        not an ancestor of staging."""
        text = text if text is not None else insert_after(BASE, "| S1 ", row("S2", unique_lesson(99)))
        self.main = self.repo.at(NOW - timedelta(days=5)).commit([self.main], {LPATH: text}, "main moves\n")
        return self.main

    def staging_commit(self, text: str, when: datetime | None = None) -> None:
        self.staging = self.repo.at(when or NOW - timedelta(hours=1)).commit([self.staging], {LPATH: text}, "edit\n")

    def assert_irregular(self, state: dict[str, str], body: str, *ids: str) -> None:
        self.assertEqual((state["due"], state["irregular"], state["action"]), ("true", "true", "notify"))
        top = "\n".join(body.split("\n")[:6])
        self.assertIn("staging changes the lessons file in a way that is not only new rows", top.lower())
        self.assertIn("needs a person now", top.lower())
        for i in ids:
            self.assertIn(i, top)
        self.assertNotIn("re-run", body)
        self.assertNotIn("lessons-maintainer-edit", body)

    # ── releases ─────────────────────────────────────────────────────────────
    def test_normal_release_by_merge_commit_closes_released(self) -> None:
        self.land(rows(11, 15), NOW - timedelta(days=3))
        main2 = self.repo.at(NOW - timedelta(days=1)).commit(
            [self.main, self.staging], {LPATH: insert_after(BASE, "| L9 ", *self.added)}, "release\n")
        state, _ = self.ok(main=main2)
        self.assertEqual((state["count"], state["due"], state["irregular"], state["action"]),
                         ("0", "false", "false", "close_released"))

    def test_release_then_an_unrelated_commit_on_main_closes_released(self) -> None:
        self.land(rows(11, 15), NOW - timedelta(days=3))
        main2 = self.repo.at(NOW - timedelta(days=1)).commit(
            [self.main, self.staging], {LPATH: insert_after(BASE, "| L9 ", *self.added)}, "release\n")
        main3 = self.repo.at(NOW - timedelta(hours=5)).commit([main2], {"README.md": "changed\n"}, "docs\n")
        state, _ = self.ok(main=main3)
        self.assertEqual((state["count"], state["action"]), ("0", "close_released"))

    def test_rows_landing_after_a_release_without_a_sync_are_counted_and_dated(self) -> None:
        self.land(rows(11, 15), NOW - timedelta(days=30))
        main2 = self.repo.at(NOW - timedelta(days=10)).commit(
            [self.main, self.staging], {LPATH: insert_after(BASE, "| L9 ", *self.added)}, "release\n")
        self.land(rows(26, 2), NOW - timedelta(days=4))
        state, body = self.ok(main=main2)
        self.assertEqual((state["count"], state["oldest_days"], state["irregular"], state["action"]),
                         ("2", "4", "false", "close_not_due"))
        self.assertIn("staging does not contain main's latest commit; sync it before the release PR", body)

    def test_partial_release_by_cherry_pick_counts_the_rest(self) -> None:
        for k in range(11, 16):
            self.land(rows(k, 1), NOW - timedelta(days=16 - k))
        picked = insert_after(BASE, "| L9 ", *self.added[:2])
        main2 = self.repo.at(NOW - timedelta(hours=10)).commit([self.main], {LPATH: picked}, "cherry-pick\n")
        state, _ = self.ok(main=main2)
        self.assertEqual((state["count"], state["oldest_days"], state["irregular"], state["action"]),
                         ("3", "3", "false", "close_not_due"))

    # ── N3: main changes a row after the fork ────────────────────────────────
    def test_row_reworded_on_main_with_nothing_waiting_closes_released(self) -> None:
        # Staging's file is the fork's: it holds nothing of its own (rule 2).
        self.main_moves(BASE.replace(*REWORD))
        state, _ = self.ok()
        self.assertEqual((state["count"], state["irregular"], state["action"]), ("0", "false", "close_released"))

    def test_row_removed_on_main_is_never_counted(self) -> None:
        self.land(rows(11, 1), NOW - timedelta(days=2))
        self.main_moves("\n".join(x for x in BASE.split("\n") if not x.startswith("| P2 ")))
        state, _ = self.ok()
        self.assertEqual((state["count"], state["oldest_days"], state["irregular"], state["action"]),
                         ("1", "2", "false", "close_not_due"))

    def test_row_renumbered_on_main_is_never_counted(self) -> None:
        self.land(rows(11, 1), NOW - timedelta(days=2))
        self.main_moves(BASE.replace("| P2 |", "| P5 |"))
        state, _ = self.ok()
        self.assertEqual((state["count"], state["irregular"], state["action"]), ("1", "false", "close_not_due"))

    def test_row_removed_on_main_then_synced_is_never_counted(self) -> None:
        self.land(rows(11, 1), NOW - timedelta(days=2))
        main_text = "\n".join(x for x in BASE.split("\n") if not x.startswith("| P2 "))
        main2 = self.main_moves(main_text)
        synced = "\n".join(x for x in insert_after(BASE, "| L9 ", *self.added).split("\n") if not x.startswith("| P2 "))
        self.staging = self.repo.at(NOW - timedelta(days=1)).commit([self.staging, main2], {LPATH: synced}, "sync\n")
        state, _ = self.ok()
        self.assertEqual((state["count"], state["oldest_days"], state["irregular"], state["action"]),
                         ("1", "2", "false", "close_not_due"))

    # ── N1: staging changes a released row, or a released table breaks ───────
    def released_reworded(self, behind: bool) -> tuple[dict[str, str], str]:
        if behind:
            self.main_moves()
        self.staging_commit(BASE.replace(*REWORD))
        return self.ok()

    def test_released_row_reworded_on_staging_main_ancestor(self) -> None:
        self.assert_irregular(*self.released_reworded(False), "P1")

    def test_released_row_reworded_on_staging_main_not_ancestor(self) -> None:
        self.assert_irregular(*self.released_reworded(True), "P1")

    def broken_released(self, breaker, behind: bool) -> tuple[dict[str, str], str]:
        self.land(rows(11, 20), NOW - timedelta(days=1))
        if behind:
            self.main_moves()
        self.staging_commit(breaker(insert_after(BASE, "| L9 ", *self.added)))
        return self.ok()

    FOREIGN = staticmethod(lambda t: insert_after(t, "| L30 ", row("X1", unique_lesson(5))))
    SKIP = staticmethod(lambda t: t.replace("## 8. LLM pipelines\n\n", "## 8. LLM pipelines\n\n<!-- dev-brain:skip -->\n"))
    FENCE_TOP = staticmethod(lambda t: t.replace("# LESSONS\n", "# LESSONS\n\n```\n", 1))

    def test_foreign_prefix_in_a_released_table_main_ancestor(self) -> None:
        self.assert_irregular(*self.broken_released(self.FOREIGN, False), "L9")

    def test_foreign_prefix_in_a_released_table_main_not_ancestor(self) -> None:
        self.assert_irregular(*self.broken_released(self.FOREIGN, True), "L9")

    def test_skip_marker_on_a_released_table_main_ancestor(self) -> None:
        self.assert_irregular(*self.broken_released(self.SKIP, False), "L9")

    def test_skip_marker_on_a_released_table_main_not_ancestor(self) -> None:
        self.assert_irregular(*self.broken_released(self.SKIP, True), "L9")

    def test_fence_opened_near_the_top_main_ancestor(self) -> None:
        self.assert_irregular(*self.broken_released(self.FENCE_TOP, False), "P1")

    def test_fence_opened_near_the_top_main_not_ancestor(self) -> None:
        self.assert_irregular(*self.broken_released(self.FENCE_TOP, True), "P1")

    # ── N2: a new table of unreleased rows breaks ────────────────────────────
    NEW_SECTION = ("## 9. Operations\n\n| # | Lesson | Source | What prevents it now |\n|---|---|---|---|\n"
                   + "\n".join(row(f"O{k}", unique_lesson(500 + k)) for k in range(1, 4)) + "\n\n")

    def broken_new_table(self, breaker, behind: bool) -> tuple[dict[str, str], str]:
        with_section = BASE.replace("## How a lesson gets here", self.NEW_SECTION + "## How a lesson gets here")
        self.staging_commit(with_section, NOW - timedelta(days=2))
        if behind:
            self.main_moves()
        self.staging_commit(breaker(with_section))
        return self.ok()

    def test_new_table_foreign_prefix(self) -> None:
        for behind in (False, True):
            with self.subTest(behind=behind):
                self.tearDown(); self.setUp()
                self.assert_irregular(*self.broken_new_table(lambda t: insert_after(t, "| O3 ", row("X1", unique_lesson(6))), behind))

    def test_new_table_skip_marker(self) -> None:
        for behind in (False, True):
            with self.subTest(behind=behind):
                self.tearDown(); self.setUp()
                self.assert_irregular(*self.broken_new_table(
                    lambda t: t.replace("## 9. Operations\n\n", "## 9. Operations\n\n<!-- dev-brain:skip -->\n"), behind))

    def test_new_table_fence_opened_above(self) -> None:
        for behind in (False, True):
            with self.subTest(behind=behind):
                self.tearDown(); self.setUp()
                self.assert_irregular(*self.broken_new_table(
                    lambda t: t.replace("## 9. Operations\n", "```\n## 9. Operations\n"), behind))

    def test_intact_new_table_counts_its_rows_and_is_irregular(self) -> None:
        # A hand-added table (heading, header, separator) is not only new rows: notify at once.
        with_section = BASE.replace("## How a lesson gets here", self.NEW_SECTION + "## How a lesson gets here")
        self.staging_commit(with_section, NOW - timedelta(days=2))
        state, body = self.ok()
        self.assertEqual(state["count"], "3")
        self.assert_irregular(state, body)

    # ── other shapes ─────────────────────────────────────────────────────────
    def test_retract_then_readd_counts_from_the_newest_arrival(self) -> None:
        self.land(rows(11, 1), NOW - timedelta(days=20))
        self.added = []
        self.staging = self.repo.at(NOW - timedelta(days=10)).commit([self.staging], {LPATH: BASE}, "retract\n")
        self.land(rows(11, 1), NOW - timedelta(days=2))
        state, _ = self.ok()
        self.assertEqual((state["count"], state["oldest_days"], state["due"]), ("1", "2", "false"))

    def test_sync_merge_from_main_keeps_the_landing_date(self) -> None:
        self.land(rows(11, 1), NOW - timedelta(days=20))
        s2 = row("S2", unique_lesson(77))
        main2 = self.repo.at(NOW - timedelta(days=3)).commit(
            [self.main], {LPATH: insert_after(BASE, "| S1 ", s2)}, "release\n")
        synced = insert_after(insert_after(BASE, "| L9 ", *self.added), "| S1 ", s2)
        self.staging = self.repo.at(NOW - timedelta(days=1)).commit([self.staging, main2], {LPATH: synced}, "sync\n")
        state, _ = self.ok(main=main2)
        self.assertEqual((state["count"], state["oldest_days"], state["due"], state["irregular"]), ("1", "20", "true", "false"))

    def test_row_inside_a_fence_is_not_counted_and_is_irregular(self) -> None:
        text = BASE + "\n```text\n| L50 | a fenced example row | x | y |\n```\n"
        self.staging_commit(text, NOW - timedelta(days=30))
        state, body = self.ok()
        self.assertEqual(state["count"], "0")
        self.assert_irregular(state, body)

    def test_prose_only_change_is_irregular(self) -> None:
        self.staging_commit(BASE.replace("Prose.", "Prose, edited."))
        self.assert_irregular(*self.ok())


class Accounting(Shapes):
    """Line accounting: staging's lines, less the counted new rows and main's own new lines,
    are FORK's lines in order; anything else is irregular, however many intact new ids wait."""

    def cur(self) -> str:
        return insert_after(BASE, "| L9 ", *self.added)

    def both(self, build) -> None:
        for behind in (False, True):
            with self.subTest(behind=behind):
                self.tearDown(); self.setUp()
                self.land(rows(11, 1), NOW - timedelta(days=3))
                if behind:
                    self.main_moves()
                self.staging_commit(build(self.cur()), NOW - timedelta(days=2))
                state, body = self.ok()
                self.assert_irregular(state, body)
                self.assertIn("lines that are not counted new rows", body.split("\n")[3].lower())

    def test_blank_line_then_twenty_rows_in_the_same_table(self) -> None:
        self.both(lambda t: insert_after(t, "| L11 ", "", *rows(12, 20)))

    def test_new_table_broken_by_a_foreign_prefix_beside_an_intact_row(self) -> None:
        sec = ("## 9. Ops\n\n| # | Lesson | Source | What prevents it now |\n|---|---|---|---|\n"
               + "\n".join(row(f"O{k}", unique_lesson(500 + k)) for k in range(1, 21)) + "\n"
               + row("X1", unique_lesson(7)) + "\n\n")
        self.both(lambda t: t.replace("## How a lesson gets here", sec + "## How a lesson gets here"))

    def test_twenty_rows_in_a_balanced_fence_beside_an_intact_row(self) -> None:
        sec = "```\n" + "\n".join(rows(12, 20)) + "\n```\n\n"
        self.both(lambda t: t.replace("## How a lesson gets here", sec + "## How a lesson gets here"))

    def test_twenty_rows_with_a_leading_space_beside_an_intact_row(self) -> None:
        self.both(lambda t: insert_after(t, "| L11 ", *[" " + r for r in rows(12, 20)]))

    def test_twenty_rows_reusing_a_fork_id_plus_one_new_id(self) -> None:
        self.both(lambda t: insert_after(t, "| L9 ", *[row("L9", unique_lesson(900 + k)) for k in range(20)]))

    def test_twenty_rows_reusing_a_main_only_id_plus_one_new_id(self) -> None:
        self.land(rows(11, 1), NOW - timedelta(days=3))
        self.main_moves()                                   # main gains S2 after the fork
        self.staging_commit(insert_after(self.cur(), "| S1 ", *[row("S2", unique_lesson(900 + k)) for k in range(20)]))
        self.assert_irregular(*self.ok())

    def test_prose_added_plus_one_new_id(self) -> None:
        self.both(lambda t: t.replace("## How a lesson gets here", "Twenty lines of new doctrine.\n\n## How a lesson gets here"))

    def test_a_fork_prose_line_removed_beside_one_new_row_is_irregular(self) -> None:
        # A prose line that existed at the fork removed: the next staging line is not
        # FORK's next line, a counted new row or a line main gained, so it is unaccounted
        # (the ordinary path; the closing-lines test below pins "a FORK line never reached").
        self.both(lambda t: t.replace("Intro prose naming L10 and B14 to B18 as unused ids.\n", ""))

    def test_a_fork_blank_line_removed_beside_one_new_row_is_irregular(self) -> None:
        # Caught like the prose line above: "Prose." arrives where FORK expects the blank line.
        self.both(lambda t: t.replace("## How a lesson gets here\n\nProse.", "## How a lesson gets here\nProse."))

    def test_the_forks_closing_lines_removed_beside_one_new_row_are_irregular(self) -> None:
        # Every line staging keeps matches FORK in order; only the FORK lines never
        # reached (the blank line and "Prose." at the end) show the removal.
        self.both(lambda t: t.replace("## How a lesson gets here\n\nProse.\n", "## How a lesson gets here\n"))

    def test_a_second_copy_of_a_counted_new_row_is_irregular(self) -> None:
        # Decided: counts must match. The accounting removes each counted new line once.
        self.both(lambda t: insert_after(t, "| L11 ", self.added[0]))

    def test_a_second_copy_of_a_fork_row_is_irregular(self) -> None:
        self.both(lambda t: insert_after(t, "| L11 ", next(x for x in BASE.split("\n") if x.startswith("| L9 "))))

    def test_a_hand_added_new_table_is_irregular(self) -> None:
        sec = "## 9. Ops\n\n| # | Lesson | Source | What prevents it now |\n|---|---|---|---|\n" + row("O1", unique_lesson(501)) + "\n\n"
        self.both(lambda t: t.replace("## How a lesson gets here", sec + "## How a lesson gets here"))

    def test_the_irregular_lines_are_listed_capped(self) -> None:
        self.land(rows(11, 1), NOW - timedelta(days=3))
        self.staging_commit(insert_after(self.cur(), "| L11 ", "", *rows(12, 60)))
        state, body = self.ok()
        self.assert_irregular(state, body)
        self.assertIn(rows(12, 1)[0][:150], body.split("## Lesson batch")[0])
        self.assertIn("and 21 more", body)              # a blank line and 60 rows, 40 listed

    def test_an_open_due_notice_is_not_closed_by_a_blank_line(self) -> None:
        self.land(rows(11, 15), NOW - timedelta(days=3))
        state, _ = self.ok()
        self.assertEqual(state["action"], "notify")
        self.staging_commit(insert_after(self.cur(), "| L11 ", ""), NOW - timedelta(days=1))
        self.assert_irregular(*self.ok())

    def test_orphaned_rows_are_not_hidden_by_a_relanded_row(self) -> None:
        self.land(rows(11, 1), NOW - timedelta(days=40))
        orphaned = insert_after(self.cur(), "| L11 ", "", *rows(12, 20))
        self.staging_commit(orphaned, NOW - timedelta(days=39))
        relanded = orphaned.replace(self.added[0], row("L11", unique_lesson(777)))
        self.staging_commit(relanded, NOW - timedelta(days=1))
        self.assert_irregular(*self.ok())

    def test_mains_rewording_copied_onto_staging_without_a_sync_is_irregular(self) -> None:
        # The line accounting passes (the new line is main's own); the fork row P1 is gone
        # from staging, which the fork-row rule reports with its id.
        self.land(rows(11, 1), NOW - timedelta(days=3))
        self.main_moves(BASE.replace(*REWORD))
        self.staging_commit(self.cur().replace(*REWORD))
        self.assert_irregular(*self.ok(), "P1")

    # ── F1: new rows sharing one new id ──────────────────────────────────────
    def test_an_open_notice_is_not_closed_by_renumbering_rows_to_one_new_id(self) -> None:
        self.land(rows(11, 15), NOW - timedelta(days=3))
        self.assertEqual(self.ok()[0]["action"], "notify")
        text = self.cur()
        for k in range(12, 26):
            text = text.replace(f"| L{k} |", "| L11 |")
        self.staging_commit(text, NOW - timedelta(days=1))
        state, body = self.ok()
        self.assertEqual(state["count"], "15")
        self.assert_irregular(state, body)
        self.assertIn("14 new row(s) reuse the id of another new row", body.split("\n")[3])

    def test_forty_rows_with_one_new_id(self) -> None:
        self.staging_commit(insert_after(BASE, "| L9 ", *[row("L11", unique_lesson(900 + k)) for k in range(40)]),
                            NOW - timedelta(days=2))
        state, body = self.ok()
        self.assertEqual(state["count"], "40")
        self.assert_irregular(state, body)

    def test_140_rows_over_fourteen_new_ids(self) -> None:
        dup = [row(f"L{11 + k % 14}", unique_lesson(900 + k)) for k in range(140)]
        self.staging_commit(insert_after(BASE, "| L9 ", *dup), NOW - timedelta(days=2))
        state, body = self.ok()
        self.assertEqual(state["count"], "140")
        self.assert_irregular(state, body)

    def test_two_parallel_prs_taking_the_same_new_id(self) -> None:
        self.land(rows(11, 1), NOW - timedelta(days=3))
        self.land([row("L11", unique_lesson(4711))], NOW - timedelta(days=2))
        state, body = self.ok()
        self.assertEqual(state["count"], "2")
        self.assert_irregular(state, body)
        self.assertIn("1 new row(s) reuse the id of another new row", body.split("\n")[3])

    # ── F2: lines main gained that FORK also has, on an unsynced staging ─────
    def test_main_gains_a_blank_line_and_a_paragraph(self) -> None:
        self.land(rows(11, 1), NOW - timedelta(days=3))
        self.main_moves(BASE + "\nA new closing paragraph by the maintainer.\n")
        state, _ = self.ok()
        self.assertEqual((state["count"], state["irregular"], state["action"]), ("1", "false", "close_not_due"))

    def test_synced_staging_after_main_gains_a_blank_line_and_a_paragraph(self) -> None:
        # After a sync by pull request the fork is main's tip, so main's new lines are
        # FORK lines: the one waiting row is counted, dated from its own landing, and
        # nothing is irregular.
        paragraph = "\nA new closing paragraph by the maintainer.\n"
        self.land(rows(11, 1), NOW - timedelta(days=3))
        self.main_moves(BASE + paragraph)
        self.staging = self.repo.at(NOW - timedelta(days=1)).commit(
            [self.staging, self.main], {LPATH: self.cur() + paragraph}, "sync\n")
        state, body = self.ok()
        self.assertEqual((state["count"], state["oldest_days"], state["irregular"], state["action"]),
                         ("1", "3", "false", "close_not_due"))
        self.assertNotIn("staging does not contain main's latest commit", body)

    def test_main_gains_a_section_with_a_table(self) -> None:
        self.land(rows(11, 1), NOW - timedelta(days=3))
        sec = ("## 9. Ops\n\n| # | Lesson | Source | What prevents it now |\n|---|---|---|---|\n"
               + row("O1", unique_lesson(501)) + "\n\n")
        self.main_moves(BASE.replace("## How a lesson gets here", sec + "## How a lesson gets here"))
        state, _ = self.ok()
        self.assertEqual((state["count"], state["irregular"], state["action"]), ("1", "false", "close_not_due"))

    def test_main_gained_fence_lines_cannot_hide_fenced_rows(self) -> None:
        self.main_moves(BASE.replace("## How a lesson gets here", "```\nexample\n```\n\n## How a lesson gets here"))
        self.staging_commit(insert_after(BASE, "| L9 ", *rows(11, 1), "```", *rows(12, 20), "```"))
        self.assert_irregular(*self.ok())

    def test_main_gained_fence_lines_cannot_hide_a_fenced_fork_table(self) -> None:
        self.main_moves(BASE.replace("## How a lesson gets here", "```\nexample\n```\n\n## How a lesson gets here"))
        self.staging_commit(insert_after(BASE, "| L9 ", *rows(11, 1))
                            .replace("## 1. Process", "```\n## 1. Process").replace("## 2. CI", "```\n## 2. CI"))
        self.assert_irregular(*self.ok(), "P1")

    def test_a_main_gained_separator_cannot_turn_a_row_into_a_header(self) -> None:
        sec = ("## 9. Ops\n\n| # | Lesson | Source | What prevents it now |\n|---|---|---|---|\n"
               + row("O1", unique_lesson(501)) + "\n\n")
        self.main_moves(BASE.replace("## How a lesson gets here", sec + "## How a lesson gets here"))
        self.staging_commit(insert_after(BASE, "| L9 ", *rows(11, 1), "|---|---|---|---|", *rows(12, 20)))
        self.assert_irregular(*self.ok())

    def test_a_main_gained_blank_line_cannot_orphan_rows(self) -> None:
        self.main_moves(BASE + "\nPara.\n")
        self.staging_commit(insert_after(BASE, "| L9 ", *rows(11, 1), "", *rows(12, 20)))
        self.assert_irregular(*self.ok())

    def test_a_second_copy_of_a_line_main_gained_is_irregular(self) -> None:
        # Main's lines are allowed once each: a second copy on staging does not account.
        self.land(rows(11, 1), NOW - timedelta(days=3))
        self.main_moves(BASE.replace("Prose.\n", "Prose.\nA line main gained.\n"))
        self.staging_commit(self.cur().replace("Prose.\n", "Prose.\nA line main gained.\nA line main gained.\n"))
        self.assert_irregular(*self.ok())

    # ── F3 ───────────────────────────────────────────────────────────────────
    def test_two_fork_lines_swapped(self) -> None:
        self.land(rows(11, 1), NOW - timedelta(days=3))
        p1 = next(x for x in BASE.split("\n") if x.startswith("| P1 "))
        p2 = next(x for x in BASE.split("\n") if x.startswith("| P2 "))
        self.staging_commit(self.cur().replace(p1, "@@").replace(p2, p1).replace("@@", p2))
        self.assert_irregular(*self.ok())

    def test_staging_holding_only_some_of_mains_lines_and_no_new_id(self) -> None:
        # Only the "no new id" rule fires: the line is main's (accounted), no fork row moved.
        self.main_moves(BASE.replace("Prose.\n", "Prose.\nFirst new line.\n").replace(
            "Intro prose", "Second new line.\n\nIntro prose"))
        self.staging_commit(BASE.replace("Prose.\n", "Prose.\nFirst new line.\n"))
        state, body = self.ok()
        self.assert_irregular(state, body)
        top = body.split("\n")[3]
        self.assertIn("no new lesson row was found", top)
        self.assertNotIn("not counted new rows", top)
        self.assertNotIn("missing or different", top)

    # ── squash releases ──────────────────────────────────────────────────────
    def squash_release(self) -> None:
        self.land(rows(11, 15), NOW - timedelta(days=30))
        self.main = self.repo.at(NOW - timedelta(days=10)).commit([self.main], {LPATH: self.cur()}, "squash release\n")

    def test_squash_release_without_a_sync_closes_released(self) -> None:
        self.squash_release()
        state, _ = self.ok()
        self.assertEqual((state["count"], state["irregular"], state["action"]), ("0", "false", "close_released"))
        self.land(rows(26, 1), NOW - timedelta(days=2))
        state, body = self.ok()
        self.assertEqual((state["count"], state["oldest_days"], state["irregular"], state["action"]),
                         ("1", "2", "false", "close_not_due"))
        self.assertIn("staging does not contain main's latest commit", body)

    def test_squash_release_with_a_sync_closes_released(self) -> None:
        self.squash_release()
        self.staging = self.repo.at(NOW - timedelta(days=9)).commit([self.staging, self.main], {LPATH: self.cur()}, "sync\n")
        state, _ = self.ok()
        self.assertEqual((state["count"], state["irregular"], state["action"]), ("0", "false", "close_released"))
        self.land(rows(26, 1), NOW - timedelta(days=2))
        state, _ = self.ok()
        self.assertEqual((state["count"], state["irregular"], state["action"]), ("1", "false", "close_not_due"))

    def test_squash_release_then_a_released_row_reworded_beside_a_new_id(self) -> None:
        for sync in (False, True):
            with self.subTest(sync=sync):
                self.tearDown(); self.setUp()
                self.squash_release()
                if sync:
                    self.staging = self.repo.at(NOW - timedelta(days=9)).commit(
                        [self.staging, self.main], {LPATH: self.cur()}, "sync\n")
                self.land(rows(26, 1), NOW - timedelta(days=2))
                self.staging_commit(self.cur().replace(unique_lesson(12), unique_lesson(4242)))
                self.assert_irregular(*self.ok())

    # ── normal life is unchanged ─────────────────────────────────────────────
    def test_single_rows_landing_over_days(self) -> None:
        for k in range(11, 25):
            self.land(rows(k, 1), NOW - timedelta(days=13) + timedelta(hours=(k - 11) * 20))
        state, _ = self.ok()
        self.assertEqual((state["count"], state["oldest_days"], state["irregular"], state["action"]),
                         ("14", "13", "false", "close_not_due"))
        state, _ = self.ok(now="2026-12-10T12:00:00Z")
        self.assertEqual((state["oldest_days"], state["irregular"], state["action"]), ("14", "false", "notify"))
        self.land(rows(25, 1), NOW - timedelta(hours=1))
        state, _ = self.ok()
        self.assertEqual((state["count"], state["irregular"], state["action"]), ("15", "false", "notify"))

    def test_a_merge_release_then_sync_then_new_rows(self) -> None:
        self.land(rows(11, 15), NOW - timedelta(days=30))
        self.main = self.repo.at(NOW - timedelta(days=10)).commit([self.main, self.staging], {LPATH: self.cur()}, "release\n")
        self.staging = self.repo.at(NOW - timedelta(days=9)).commit([self.staging, self.main], {LPATH: self.cur()}, "sync\n")
        state, _ = self.ok()
        self.assertEqual(state["action"], "close_released")
        self.land(rows(26, 1), NOW - timedelta(days=2))
        state, _ = self.ok()
        self.assertEqual((state["count"], state["oldest_days"], state["irregular"], state["action"]),
                         ("1", "2", "false", "close_not_due"))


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


    def test_over_300_rows_skips_the_summary(self) -> None:
        self.land(rows(11, 301), NOW - timedelta(days=1))
        state, body = self.ok()
        self.assertEqual((state["count"], state["action"]), ("301", "notify"))
        self.assertIn("summary was not generated", body)
        self.assertIn("run", body)
        self.assertNotIn("## Lesson batch", body)


class Capped(unittest.TestCase):
    TAIL = "**truncated**: run the summary locally"

    def cap(self, rest: str, cap: int) -> str:
        import lesson_notice
        out = lesson_notice.capped("<!-- m -->\n# head\n", rest, cap, self.TAIL)
        self.assertLessEqual(len(out), cap)
        self.assertLessEqual(len(out.encode("utf-8")), min(cap, 64999))
        return out

    def test_cut_inside_a_fence_is_closed(self) -> None:
        out = self.cap("intro\n````text\n" + "row line\n" * 2000 + "````\nafter\n", 3000)
        lines = out.rstrip("\n").split("\n")
        self.assertIn("````", lines[-3:])
        self.assertEqual(sum(1 for x in lines if x.startswith("````")), 2)
        self.assertIn("truncated", lines[-1])

    def test_cut_inside_details_is_closed(self) -> None:
        out = self.cap("<details>\n<summary>x</summary>\n\n" + "- item\n" * 2000 + "</details>\n", 3000)
        self.assertEqual(out.count("<details>"), out.count("</details>"))

    def test_four_byte_characters_hold_the_byte_cap(self) -> None:
        import lesson_notice
        out = self.cap(("\U0001D11E" * 50 + "\n") * 5000, lesson_notice.BODY_CAP)
        self.assertLess(len(out.encode("utf-8")), 65000)
        self.assertIn("truncated", out)

    def test_long_backtick_fence_falls_back_to_header_and_tail(self) -> None:
        fence = "`" * 2500
        out = self.cap("x\n" + fence + "text\n" + "row\n" * 400 + fence + "\n", 3000)
        self.assertNotIn(fence, out)
        self.assertTrue(out.startswith("<!-- m -->\n# head\n"))
        self.assertIn("truncated", out)

    def test_short_body_is_unchanged(self) -> None:
        self.assertEqual(self.cap("short\n", 3000), "<!-- m -->\n# head\nshort\n")


class Errors(Notice):
    def test_no_common_commit_is_exit_2(self) -> None:
        orphan = self.repo.at(NOW).commit([], {LPATH: BASE}, "orphan\n")
        r = self.run_tool(main=orphan)
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("no common commit", r.stderr)
        self.assertFalse((self.out / "state.txt").exists())

    def test_unexpected_error_in_the_walk_is_exit_2(self) -> None:
        import lesson_notice
        self.land(rows(11, 1), NOW - timedelta(days=1))
        with mock.patch.object(lesson_notice, "rows_at", side_effect=RuntimeError("x")):
            rc, _ = self.in_process()
        self.assertEqual(rc, 2)
        self.assertFalse((self.out / "state.txt").exists())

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
