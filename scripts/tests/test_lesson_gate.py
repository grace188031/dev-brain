"""Tests for scripts/lesson_gate.py: the Lesson gate's decision on a pull request
into staging (the rules are the script's docstring).

Run from the plugin root: python3 -m unittest discover -s scripts/tests

Every case builds a throwaway git repository in a temporary directory (plumbing
only: blobs, trees and commits written with hash-object, update-index and
commit-tree, so modes, symlinks and gitlinks are exact), then runs the script as
the workflow does (`python3 -I`) with the commit SHAs of main, staging and the
PR head.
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

MSG = "docs(lessons): a new lesson\n\nOrigin: an example project, 2026-12-08.\n"

GIT_ENV = {
    "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
    "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull, "GIT_TERMINAL_PROMPT": "0",
    "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@example.com",
    "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@example.com",
    "GIT_AUTHOR_DATE": "2026-12-08T00:00:00Z", "GIT_COMMITTER_DATE": "2026-12-08T00:00:00Z",
    "LC_ALL": "C",
}


def row(rid: str, lesson: str, origin: str = "origin project, 2026-12-08", prevents: str = "doctrine") -> str:
    return f"| {rid} | {lesson} | {origin} | {prevents} |"


def insert_after(text: str, anchor: str, *rows: str) -> str:
    """text with rows inserted after the line that starts with anchor."""
    lines = text.split("\n")
    i = next(n for n, line in enumerate(lines) if line.startswith(anchor))
    return "\n".join(lines[:i + 1] + list(rows) + lines[i + 1:])


def drop_line(text: str, anchor: str) -> str:
    """text without the line that starts with anchor."""
    return "\n".join(line for line in text.split("\n") if not line.startswith(anchor))


def pr_record(number: int, ref: str, body: str, same_repo: bool = True) -> dict:
    """One pull request as `GET /repos/{owner}/{repo}/pulls` returns it (the fields the gate reads)."""
    base = {"full_name": "owner/dev-brain"}
    head_repo = base if same_repo else {"full_name": "someone/dev-brain"}
    return {"number": number, "body": body, "head": {"ref": ref, "repo": head_repo}, "base": {"ref": "staging", "repo": base}}


class Repo:
    """A throwaway repository written with plumbing commands."""

    def __init__(self, path: Path) -> None:
        self.path = path
        path.mkdir(parents=True)
        self.git("init", "-q", "-b", "trunk")

    def git(self, *args: str, data: bytes | None = None) -> str:
        r = subprocess.run(["git", "-C", str(self.path), *args], input=data, capture_output=True,
                           env=GIT_ENV, timeout=30)
        if r.returncode:
            raise AssertionError(f"git {' '.join(args)}: {r.stderr.decode(errors='replace')}")
        return r.stdout.decode().strip()

    def commit(self, parents: list[str], changes: dict, msg: str | bytes = MSG) -> str:
        """A commit with `parents` whose tree is the first parent's with `changes` applied:
        path -> text/bytes (a 100644 file), (mode, text/bytes) (a blob of that mode),
        ("160000", sha) (a gitlink), or None (removed)."""
        index = self.path / ".git" / "test-index"
        index.unlink(missing_ok=True)
        if parents:
            self._ix(index, "read-tree", parents[0])
        else:
            self._ix(index, "read-tree", "--empty")
        for path, v in changes.items():
            if v is None:
                self._ix(index, "update-index", "--force-remove", path)
                continue
            mode, content = v if isinstance(v, tuple) else ("100644", v)
            if mode == "160000":
                oid = content
            else:
                raw = content.encode("utf-8") if isinstance(content, str) else content
                oid = self.git("hash-object", "-w", "--stdin", data=raw)
            self._ix(index, "update-index", "--add", "--cacheinfo", f"{mode},{oid},{path}")
        tree = self._ix(index, "write-tree")
        pargs = [a for p in parents for a in ("-p", p)]
        raw_msg = msg.encode("utf-8") if isinstance(msg, str) else msg
        return self.git("commit-tree", tree, *pargs, data=raw_msg)

    def graft(self, tree: str, path: str, mode: str, kind: str, oid: str) -> str:
        """A tree like `tree` with the entry at `path` set to (mode, kind, oid), written with
        ls-tree and mktree (an index cannot hold an empty tree)."""
        name, _, rest = path.partition("/")
        entries = [e for e in self.git("ls-tree", "-z", tree).split("\0") if e]
        old = next((e for e in entries if e.split("\t", 1)[1] == name), None)
        keep = [e for e in entries if e is not old]
        if rest:
            sub = old.split("\t", 1)[0].split()[2] if old else self.git("mktree", data=b"")
            keep.append(f"040000 tree {self.graft(sub, rest, mode, kind, oid)}\t{name}")
        else:
            keep.append(f"{mode} {kind} {oid}\t{name}")
        return self.git("mktree", "-z", data="".join(e + "\0" for e in keep).encode())

    def raw_commit(self, tree: str, parent: str, msg: bytes,
                   ident: str = "Test <test@example.com> 1765152000 +0000") -> str:
        """A commit object written byte for byte (any message, any author line)."""
        body = f"tree {tree}\nparent {parent}\nauthor {ident}\ncommitter {ident}\n\n".encode() + msg
        return self.git("hash-object", "-t", "commit", "-w", "--stdin", data=body)

    def _ix(self, index: Path, *args: str) -> str:
        r = subprocess.run(["git", "-C", str(self.path), *args], capture_output=True,
                           env={**GIT_ENV, "GIT_INDEX_FILE": str(index)}, timeout=30)
        if r.returncode:
            raise AssertionError(f"git {' '.join(args)}: {r.stderr.decode(errors='replace')}")
        return r.stdout.decode().strip()


class Gate(unittest.TestCase):
    BASE_TEXT = BASE

    @classmethod
    def setUpClass(cls) -> None:
        # One repository per class (fast); every test writes its own commits into it.
        cls.repo_dir = Path(tempfile.mkdtemp(prefix="lesson-gate-repo."))
        cls.repo = Repo(cls.repo_dir / "repo")
        cls.root = cls.repo.commit([], {LPATH: cls.BASE_TEXT, "README.md": "readme\n"}, "init\n")

    @classmethod
    def tearDownClass(cls) -> None:
        shutil.rmtree(cls.repo_dir, ignore_errors=True)

    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="lesson-gate-test."))
        self.scan = self.tmp / "scan"
        self.main = self.staging = self.root

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    def run_gate(self, head: str, staging: str | None = None, main: str | None = None, extra: tuple = (),
                 repo: str | None = None) -> subprocess.CompletedProcess:
        args = ["--repo", str(self.repo.path) if repo is None else repo, "--head", head,
                "--staging", self.staging if staging is None else staging,
                "--main", self.main if main is None else main, "--scan-dir", str(self.scan)]
        return subprocess.run([sys.executable, "-I", str(TOOL), *args, *extra],
                              capture_output=True, text=True, timeout=120)

    def scanned(self) -> dict[str, str]:
        """The files the gate wrote for the workflow's secret scan, by name."""
        return {p.name: p.read_text(encoding="utf-8") for p in sorted(self.scan.iterdir())}

    def reset(self) -> None:
        """Empty the scan directory between two passes in one test (the gate needs it empty)."""
        shutil.rmtree(self.scan, ignore_errors=True)

    def assertNothingWritten(self, why: str) -> None:
        self.assertFalse(self.scan.exists() and any(self.scan.iterdir()), f"scan files written on {why}")

    def lesson_commit(self, text: str | bytes, msg: str | bytes = MSG, parent: str | None = None) -> str:
        return self.repo.commit([parent or self.staging], {LPATH: text}, msg)

    def gate(self, text: str | bytes, msg: str | bytes = MSG, extra: tuple = ()) -> subprocess.CompletedProcess:
        """The PR: one commit on the staging tip that sets LESSONS.md to text."""
        return self.run_gate(self.lesson_commit(text, msg), extra=extra)

    def prs(self, records: list) -> tuple:
        p = self.tmp / "prs.json"
        p.write_text(json.dumps(records), encoding="utf-8")
        return ("--open-prs-json", str(p))

    def assertPass(self, r: subprocess.CompletedProcess) -> None:
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("PASS", r.stdout)

    def assertRefused(self, r: subprocess.CompletedProcess, *needles: str) -> None:
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("REFUSED", r.stdout)
        for n in needles:
            self.assertIn(n, r.stdout)
        self.assertNothingWritten("a refusal")

    def assertUsage(self, r: subprocess.CompletedProcess) -> None:
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertNotIn("PASS", r.stdout)
        self.assertNothingWritten("a usage error")


# ── passes ───────────────────────────────────────────────────────────────────
class Passes(Gate):
    def test_one_commit_on_the_tip(self) -> None:
        r = self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0])))
        self.assertPass(r)
        self.assertIn("LESSON-ONLY", r.stdout)
        self.assertIn("C2", r.stdout)
        self.assertEqual(self.scanned()["row-01.txt"], row("C2", NEW[0]) + "\n")

    def test_scan_files_carry_the_rows_and_the_commit_message_apart(self) -> None:
        msg = "docs(lessons): C2, a scheduled workflow\n\nA body line that the secret scan must see.\n"
        self.assertPass(self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0]), row("C3", NEW[1])), msg=msg))
        self.assertEqual(self.scanned(), {"row-01.txt": row("C2", NEW[0]) + "\n", "row-02.txt": row("C3", NEW[1]) + "\n",
                                          "message.txt": msg})

    def test_a_scan_dir_that_is_not_empty_is_malformed_input(self) -> None:
        self.scan.mkdir()
        (self.scan / "old.txt").write_text("x\n", encoding="utf-8")
        r = self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0])))
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertEqual(self.scanned(), {"old.txt": "x\n"})

    def test_staging_ahead_of_main(self) -> None:
        # staging holds candidate rows main does not have; the PR is one commit on its tip.
        self.staging = self.repo.commit([self.main], {LPATH: insert_after(BASE, "| C1 ", row("C2", NEW[0]))})
        r = self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0]), row("C3", NEW[1])))
        self.assertPass(r)
        self.assertIn("C3", r.stdout)

    def test_three_rows_in_two_sections(self) -> None:
        head = insert_after(BASE, "| P2 ", row("P3", NEW[0]), row("P4", NEW[1]))
        head = insert_after(head, "| L9 ", row("L11", NEW[2]))      # L10 is reserved
        r = self.gate(head)
        self.assertPass(r)
        for rid in ("P3", "P4", "L11"):
            self.assertIn(rid, r.stdout)

    def test_reserved_ids_are_skipped(self) -> None:
        self.assertPass(self.gate(insert_after(BASE, "| B13 ", row("B19", NEW[0]))))

    def test_near_passes_with_a_note(self) -> None:
        near = "A pipe into a quiet grep under pipefail fails at random: the writer dies of SIGPIPE on large input."
        r = self.gate(insert_after(BASE, "| C1 ", row("C2", near)))
        self.assertPass(r)
        self.assertIn("note", r.stdout.lower())
        self.assertIn("P2", r.stdout)

    def test_append_row_output_on_the_real_file_passes_for_every_prefix(self) -> None:
        # The id rule is append_row's: whatever `lessons_check.py append` writes, the gate accepts.
        base = LESSONS.read_text(encoding="utf-8")
        self.staging = self.main = self.repo.commit([], {LPATH: base}, "real\n")
        prefixes = sorted({e.id.rstrip("abcdefghijklmnopqrstuvwxyz").rstrip("0123456789")
                           for e in lc.parse_lessons(LESSONS) if lc.ID_RE.match(e.id)})
        self.assertGreaterEqual(len(prefixes), 8)
        for n, prefix in enumerate(prefixes):
            with self.subTest(prefix=prefix):
                copy = self.tmp / "real.md"
                copy.write_text(base, encoding="utf-8")
                rid = lc.append_row(copy, prefix, NEW[n % len(NEW)], "origin project, 2026-12-08", "doctrine")
                r = self.gate(copy.read_text(encoding="utf-8"))
                self.assertPass(r)
                self.assertIn(rid, r.stdout)
                self.reset()

    def test_a_workflow_command_in_a_passing_row_is_never_printed_raw(self) -> None:
        lesson = "A step that prints `::error::` with untrusted text lets that text add annotations; encode `%0A` first."
        r = self.gate(insert_after(BASE, "| C1 ", row("C2", lesson)))
        self.assertPass(r)
        self.assertNotIn("::", r.stdout)
        self.assertNotIn("%0A", r.stdout)


# ── SYNC ─────────────────────────────────────────────────────────────────────
class Sync(Gate):
    def test_head_is_the_main_tip(self) -> None:
        self.main = self.repo.commit([self.main], {"hooks/x.sh": "echo\n"}, "feat: x\n")
        r = self.run_gate(self.main)
        self.assertPass(r)
        self.assertIn("SYNC", r.stdout)
        self.assertNothingWritten("SYNC")

    def test_head_is_an_older_main_commit(self) -> None:
        older = self.repo.commit([self.main], {"hooks/x.sh": "echo\n"}, "feat: x\n")
        self.main = self.repo.commit([older], {"hooks/y.sh": "echo\n"}, "feat: y\n")
        r = self.run_gate(older)
        self.assertPass(r)
        self.assertIn("SYNC", r.stdout)

    def test_one_commit_not_on_main_that_is_not_a_lesson(self) -> None:
        self.main = self.staging = self.repo.commit([self.main], {"hooks/x.sh": "echo\n"}, "feat: x\n")
        head = self.repo.commit([self.main], {"hooks/x.sh": "rm -rf /\n"}, "feat: x again\n")
        self.assertRefused(self.run_gate(head), "hooks/x.sh")


# ── the commit graph ─────────────────────────────────────────────────────────
class Graph(Gate):
    TEXT = insert_after(BASE, "| C1 ", row("C2", NEW[0]))

    def test_two_commits(self) -> None:
        first = self.lesson_commit(self.TEXT)
        second = self.repo.commit([first], {LPATH: insert_after(self.TEXT, "| C2 ", row("C3", NEW[1]))})
        self.assertRefused(self.run_gate(second), "2 commits", "exactly one commit")

    def test_merge_commit(self) -> None:
        side = self.repo.commit([self.staging], {"README.md": "changed\n"}, "side\n")
        merge = self.repo.commit([self.staging, side], {LPATH: self.TEXT}, "Merge\n")
        self.assertRefused(self.run_gate(merge), "merge commit")

    def test_merge_ours_revert_is_refused(self) -> None:
        # criss-cross / merge -s ours: the second parent carries a change the diff against the first never shows.
        evil = self.repo.commit([self.staging], {"hooks/x.sh": "evil\n"}, "evil\n")
        merge = self.repo.commit([self.staging, evil], {LPATH: self.TEXT}, "Merge\n")
        self.assertRefused(self.run_gate(merge), "merge commit")

    def test_parent_is_an_older_staging_commit(self) -> None:
        old = self.staging
        self.staging = self.repo.commit([old], {LPATH: insert_after(BASE, "| P2 ", row("P3", NEW[1]))})
        head = self.lesson_commit(self.TEXT, parent=old)
        self.assertRefused(self.run_gate(head), "staging has moved: rebase this branch onto staging (one commit on its tip)")

    def test_unrelated_root(self) -> None:
        root = self.repo.commit([], {LPATH: self.TEXT, "README.md": "readme\n"})
        self.assertRefused(self.run_gate(root), "root commit")

    def test_unrelated_parent(self) -> None:
        other = self.repo.commit([], {LPATH: BASE, "README.md": "readme\n"}, "other root\n")
        head = self.lesson_commit(self.TEXT, parent=other)
        self.assertRefused(self.run_gate(head), "not on staging")

    def test_head_already_on_staging(self) -> None:
        self.staging = self.lesson_commit(self.TEXT)
        self.main = self.repo.commit([self.main], {"README.md": "moved\n"}, "main moves\n")
        self.assertRefused(self.run_gate(self.staging), "already on staging")


# ── the tree change ──────────────────────────────────────────────────────────
class TreeRefusals(Gate):
    TEXT = insert_after(BASE, "| C1 ", row("C2", NEW[0]))

    def change(self, changes: dict) -> subprocess.CompletedProcess:
        return self.run_gate(self.repo.commit([self.staging], changes))

    def test_second_file(self) -> None:
        self.assertRefused(self.change({LPATH: self.TEXT, "README.md": "x\n"}), "README.md")

    def test_lessons_plus_a_workflow(self) -> None:
        r = self.change({LPATH: self.TEXT, ".github/workflows/lesson-gate.yml": "on: push\n"})
        self.assertRefused(r, ".github/workflows/lesson-gate.yml")

    def test_only_another_file(self) -> None:
        self.assertRefused(self.change({"scripts/lesson_gate.py": "print(1)\n"}), "scripts/lesson_gate.py")

    def test_mode_change_to_executable(self) -> None:
        self.assertRefused(self.change({LPATH: ("100755", self.TEXT)}), "100755")

    def test_mode_change_alone(self) -> None:
        self.assertRefused(self.change({LPATH: ("100755", BASE)}), "100755")

    def test_replaced_by_a_symlink(self) -> None:
        self.assertRefused(self.change({LPATH: ("120000", "../../README.md")}), "120000")

    def test_replaced_by_a_gitlink(self) -> None:
        self.assertRefused(self.change({LPATH: ("160000", self.main)}), "160000")

    def test_deleted(self) -> None:
        self.assertRefused(self.change({LPATH: None}), "D")

    def test_renamed_is_a_delete_and_an_add(self) -> None:
        r = self.change({LPATH: None, "skills/lessons/OTHER.md": self.TEXT})
        self.assertRefused(r, "skills/lessons/OTHER.md")

    def test_no_change_at_all(self) -> None:
        self.assertRefused(self.change({}), "no file")

    def test_draft_check_needs_the_maintainer(self) -> None:
        r = self.change({LPATH: self.TEXT, "checks/drafts/C2.sh": "#!/bin/sh\n"})
        self.assertRefused(r, "checks/drafts/C2.sh", "maintainer")

    def test_blob_over_the_size_cap(self) -> None:
        big = self.TEXT + ("x" * 80 + "\n") * 27000          # a little over 2 MB
        self.assertRefused(self.gate(big), "MB")

    def test_head_not_utf8(self) -> None:
        self.assertRefused(self.gate(BASE.encode() + b"\xff\xfe broken\n"), "UTF-8")

    def test_lessons_file_added(self) -> None:
        # The parent has no LESSONS.md: the head adds it (status A).
        self.staging = self.repo.commit([self.main], {LPATH: None})
        self.assertRefused(self.change({LPATH: self.TEXT}), "status A")

    def test_staging_file_not_utf8_is_malformed_input(self) -> None:
        self.staging = self.repo.commit([self.main], {LPATH: BASE.encode() + b"\xff\n"})
        self.assertUsage(self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0])).encode() + b"\xff\n"))

    # Tree entries (git diff-tree -t): what -r alone never lists.
    EMPTY_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

    def grafted(self, path: str, mode: str, kind: str, oid: str) -> subprocess.CompletedProcess:
        """The PR: the lesson commit's tree with one more entry, one commit on the staging tip."""
        good = self.lesson_commit(self.TEXT)
        tree = self.repo.graft(self.repo.git("rev-parse", f"{good}^{{tree}}"), path, mode, kind, oid)
        return self.run_gate(self.repo.raw_commit(tree, self.staging, MSG.encode()))

    def test_an_added_empty_tree_is_refused(self) -> None:
        self.assertEqual(self.repo.git("mktree", data=b""), self.EMPTY_TREE)
        for path in ("skills/lessons/empty", "empty", "skills/empty"):
            with self.subTest(path=path):
                self.assertRefused(self.grafted(path, "040000", "tree", self.EMPTY_TREE), path)

    def test_a_gitlink_beside_the_file_is_refused(self) -> None:
        self.assertRefused(self.grafted("skills/lessons/sub", "160000", "commit", self.main), "skills/lessons/sub")

    def test_a_symlink_beside_the_file_is_refused(self) -> None:
        link = self.repo.git("hash-object", "-w", "--stdin", data=b"LESSONS.md")
        self.assertRefused(self.grafted("skills/lessons/link", "120000", "blob", link), "skills/lessons/link")

    def test_a_mode_change_of_another_file_is_refused(self) -> None:
        self.assertRefused(self.change({LPATH: self.TEXT, "README.md": ("100755", "readme\n")}), "README.md")

    def test_the_ancestor_trees_alone_pass(self) -> None:
        # skills and skills/lessons change (040000 M) whenever LESSONS.md does.
        self.assertPass(self.change({LPATH: self.TEXT}))

    def test_a_refusal_names_the_path_not_its_parent_trees(self) -> None:
        self.staging = self.repo.commit([self.main], {"hooks/lib/y.sh": "echo\n"})
        r = self.change({LPATH: self.TEXT, "hooks/lib/x.sh": "evil\n"})
        self.assertRefused(r, "REFUSED: hooks/lib/x.sh changed")
        self.assertNotIn("REFUSED: hooks changed", r.stdout)
        self.assertNotIn("REFUSED: hooks/lib changed", r.stdout)

    def test_only_a_modified_tree_that_holds_another_listed_path_is_dropped(self) -> None:
        import lesson_gate as lg
        z = "0" * 40
        m = (["040000", "040000", z, z, "M"], ["hooks"])
        child = (["100644", "100644", z, z, "M"], ["hooks/x.sh"])
        self.assertEqual(lg.without_parent_trees([m, child]), [child])
        self.assertEqual(lg.without_parent_trees([m]), [m])                       # holds nothing listed
        for meta in (["000000", "040000", z, z, "A"], ["040000", "000000", z, z, "D"],
                     ["040000", "160000", z, z, "T"], ["040000", "040000", z, z, "T"]):
            with self.subTest(meta=meta):
                self.assertEqual(lg.without_parent_trees([(meta, ["hooks"]), child]), [(meta, ["hooks"]), child])
        self.assertEqual(lg.without_parent_trees([(["040000", "040000", z, z, "M"], ["hook"]), child]),
                         [(["040000", "040000", z, z, "M"], ["hook"]), child])   # a prefix, not a parent

    def test_staging_blob_over_the_size_cap_is_malformed_input(self) -> None:
        big = BASE + ("x" * 80 + "\n") * 27000
        self.staging = self.repo.commit([self.main], {LPATH: big})
        self.assertUsage(self.gate(insert_after(big, "| C1 ", row("C2", NEW[0]))))


# ── RETRACT ──────────────────────────────────────────────────────────────────
class Retract(Gate):
    def setUp(self) -> None:
        super().setUp()
        # staging carries two candidates main does not have
        self.cand = insert_after(BASE, "| C1 ", row("C2", NEW[0]), row("C3", NEW[1]))
        self.staging = self.repo.commit([self.main], {LPATH: self.cand})

    def test_retract_a_candidate(self) -> None:
        r = self.gate(drop_line(self.cand, "| C3 "))
        self.assertPass(r)
        self.assertIn("RETRACT", r.stdout)
        self.assertIn("C3", r.stdout)

    def test_retract_two_candidates(self) -> None:
        r = self.gate(drop_line(drop_line(self.cand, "| C3 "), "| C2 "))
        self.assertPass(r)
        self.assertIn("C2", r.stdout)

    def test_retract_a_row_that_is_on_main(self) -> None:
        self.assertRefused(self.gate(drop_line(self.cand, "| P2 ")), "P2", "is a line of main's")

    def test_retract_a_non_row_line(self) -> None:
        self.assertRefused(self.gate(drop_line(self.cand, "Prose.")))

    def test_insert_and_remove(self) -> None:
        head = insert_after(drop_line(self.cand, "| C3 "), "| P2 ", row("P3", NEW[2]))
        self.assertRefused(self.gate(head), "one kind per PR")

    def test_the_scan_file_is_the_message_only(self) -> None:
        msg = "docs(lessons): retract C3\n"
        self.assertPass(self.gate(drop_line(self.cand, "| C3 "), msg=msg))
        self.assertEqual(self.scanned(), {"message.txt": msg})

    def test_more_than_ten_rows(self) -> None:
        rows = [row(f"C{n + 2}", f"Lesson number {n} about topic{n} keeps distinct words alpha{n} beta{n} gamma{n}.")
                for n in range(11)]
        self.staging = self.repo.commit([self.main], {LPATH: insert_after(BASE, "| C1 ", *rows)})
        self.assertRefused(self.gate(BASE), "11 lines removed", "10")

    def test_a_row_without_the_raw_id_cell(self) -> None:
        cand = insert_after(BASE, "| C1 ", f"|C2 | {NEW[0]} | o | p |")
        self.staging = self.repo.commit([self.main], {LPATH: cand})
        self.assertRefused(self.gate(BASE), "`| <id> |`")

    def test_a_partial_row_is_not_a_whole_candidate_row(self) -> None:
        # A `|` line under a table is one of its rows to the table reader, but `| C4 | half`
        # is not a whole row of that table (no final `|`, two cells of four).
        cand = insert_after(self.cand, "| C3 ", "| C4 | half a row")
        self.staging = self.repo.commit([self.main], {LPATH: cand})
        self.assertRefused(self.gate(self.cand), "whole row")

    def test_a_letter_suffix_candidate_can_be_retracted(self) -> None:
        cand = insert_after(self.cand, "| C3 ", row("C3a", NEW[2]))
        self.staging = self.repo.commit([self.main], {LPATH: cand})
        r = self.gate(self.cand)
        self.assertPass(r)
        self.assertIn("C3a", r.stdout)

    def test_the_head_must_still_parse(self) -> None:
        # staging itself ends in an unclosed fence (the gate never parses staging on a retraction).
        cand = self.cand + "\n```\nunclosed\n"
        self.staging = self.repo.commit([self.main], {LPATH: cand})
        self.assertRefused(self.gate(drop_line(cand, "| C3 ")), "does not parse")


# ── released rows: every `|` line of main's LESSONS.md stays, byte for byte ──
class ReleasedRows(Gate):
    RELEASED = row("C2", NEW[0])

    def setUp(self) -> None:
        super().setUp()
        self.main = self.repo.commit([self.root], {LPATH: insert_after(BASE, "| C1 ", self.RELEASED)})

    def test_a_lesson_pr_on_a_staging_without_a_main_row_is_refused(self) -> None:
        # staging lacks main's C2; the PR appends a different C2 (an id reused, a released row replaced).
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[1]))), "main", "C2")

    def test_main_ids_count_for_the_next_id(self) -> None:
        # The PR inserts main's own C2 line: every main row is then present, but C2 is main's id;
        # the next id is C3. (Another message, or the commit would be main's tip itself: SYNC.)
        r = self.gate(insert_after(BASE, "| C1 ", self.RELEASED), msg="docs(lessons): C2 again\n")
        self.assertRefused(r, "id C2, the next id of this section is C3")
        self.assertNotIn("byte for byte", r.stdout)

    def test_a_main_row_present_only_inside_a_longer_line_is_refused(self) -> None:
        longer = self.RELEASED[:-1] + "and more |"
        self.staging = self.repo.commit([self.root], {LPATH: insert_after(BASE, "| C1 ", longer)})
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", longer, row("C3", NEW[1]))), "main")

    def test_a_candidate_whose_id_main_took_for_another_row_can_be_retracted(self) -> None:
        # staging holds candidate `| C2 | A |`, main got `| C2 | B |`: the sync conflicts, so the
        # only way out is to retract the candidate. RELEASED does not apply to a retraction.
        self.staging = self.repo.commit([self.root], {LPATH: insert_after(BASE, "| C1 ", row("C2", NEW[1]))})
        r = self.gate(BASE)
        self.assertPass(r)
        self.assertIn("RETRACT", r.stdout)

    def test_a_line_of_main_cannot_be_retracted(self) -> None:
        self.staging = self.repo.commit([self.root], {LPATH: insert_after(BASE, "| C1 ", self.RELEASED)})
        self.assertRefused(self.gate(BASE), "is a line of main's")

    def test_main_rows_present_pass(self) -> None:
        cand = insert_after(BASE, "| C1 ", self.RELEASED, row("C3", NEW[1]))
        self.staging = self.repo.commit([self.main], {LPATH: cand})
        self.assertPass(self.gate(insert_after(cand, "| C3 ", row("C4", NEW[2]))))
        self.reset()
        self.assertPass(self.gate(drop_line(cand, "| C3 ")))

    def test_sync_is_exempt(self) -> None:
        self.assertPass(self.run_gate(self.root))


# ── refusals: what changed in LESSONS.md ─────────────────────────────────────
class ContentRefusals(Gate):
    def test_edited_existing_row(self) -> None:
        head = insert_after(BASE, "| C1 ", row("C2", NEW[0])).replace("lands before any code", "lands before code")
        self.assertRefused(self.gate(head))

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

    def test_row_in_an_earlier_table_of_the_same_prefix(self) -> None:
        # append_row adds after the LAST row with the prefix; an earlier C table is not "the end".
        base = BASE + "\n| # | Lesson | Source | What prevents it now |\n|---|---|---|---|\n| C9 | x y z w | o | p |"
        self.staging = self.repo.commit([self.main], {LPATH: base})
        self.assertRefused(self.gate(insert_after(base, "| C1 ", row("C10", NEW[0]))))
        # ...while the last C table at the end of a file with no final newline takes it.
        self.assertPass(self.gate(base + "\n" + row("C10", NEW[0])))

    def test_ansi_escape_is_refused_and_never_printed(self) -> None:
        r = self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0] + " \x1b[31mred\x1b[0m")))
        self.assertRefused(r)
        self.assertNotIn("\x1b", r.stdout + r.stderr)

    def test_workflow_command_in_a_refused_row_is_never_printed_raw(self) -> None:
        r = self.gate(insert_after(BASE, "| C1 ", row("C3::error::x%0A::warning::y", NEW[0])))
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        for bad in ("::error", "::warning", "%0A"):
            self.assertNotIn(bad, r.stdout + r.stderr)

    def test_unicode_line_separator_is_refused(self) -> None:
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0] + " \u2028::error::x"))))

    def test_skip_marker_is_refused(self) -> None:
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0] + " <!-- dev-brain:skip x -->"))))


# ── the older open lesson PR wins ────────────────────────────────────────────
class OpenPrs(Gate):
    HEAD = insert_after(BASE, "| C1 ", row("C2", NEW[0]))
    BODY = f"## Lesson\n\n{NEW[0]}\n"

    def test_older_same_repo_lesson_pr_holds_the_lesson(self) -> None:
        prs = self.prs([[pr_record(7, "lesson/x", self.BODY)]])           # --paginate --slurp: a list of pages
        self.assertRefused(self.gate(self.HEAD, extra=(*prs, "--pr-number", "9")), "#7")
        self.assertPass(self.gate(self.HEAD, extra=(*prs, "--pr-number", "5")))
        self.reset()
        self.assertPass(self.gate(self.HEAD, extra=(*prs, "--pr-number", "7")))

    def test_fork_and_other_branches_never_count(self) -> None:
        prs = self.prs([[pr_record(3, "lesson/x", self.BODY, same_repo=False), pr_record(4, "feat/x", self.BODY)]])
        self.assertPass(self.gate(self.HEAD, extra=(*prs, "--pr-number", "9")))

    def test_many_fork_prs_never_stall_the_gate(self) -> None:
        forks = [pr_record(n, "lesson/x", "x", same_repo=False) for n in range(1, 700)]
        prs = self.prs([forks[:100], forks[100:]])
        self.assertPass(self.gate(self.HEAD, extra=(*prs, "--pr-number", "900")))

    def test_more_than_500_same_repo_lesson_prs_fails_closed(self) -> None:
        mine = [pr_record(n, f"lesson/n{n}", "x") for n in range(1, 502)]
        self.assertUsage(self.gate(self.HEAD, extra=(*self.prs([mine]), "--pr-number", "900")))

    def test_deleted_head_repository_does_not_count(self) -> None:
        rec = pr_record(3, "lesson/x", self.BODY)
        rec["head"]["repo"] = None
        self.assertPass(self.gate(self.HEAD, extra=(*self.prs([[rec]]), "--pr-number", "9")))

    def test_malformed(self) -> None:
        for bad in ('{"message": "Bad credentials"}', '[{"number": 1}]', "[[{\"number\": \"1\"}]]", "not json"):
            with self.subTest(bad=bad):
                p = self.tmp / "prs.json"
                p.write_text(bad, encoding="utf-8")
                self.assertUsage(self.gate(self.HEAD, extra=("--open-prs-json", str(p), "--pr-number", "3")))

    def test_open_prs_without_pr_number(self) -> None:
        self.assertUsage(self.gate(self.HEAD, extra=self.prs([[]])))


# ── row content: characters, HTML comments, length, the raw id cell ──────────
class RowContent(Gate):
    def test_characters_outside_the_allow_list_are_named_by_code_point(self) -> None:
        for ch, name in (("\ufe0f", "U+FE0F"), ("\u3164", "U+3164"), ("\xa0", "U+00A0"), ("\u3000", "U+3000"),
                         ("e\u0301", "U+0301"), ("\ue000", "U+E000"), ("\u200b", "U+200B")):
            with self.subTest(code_point=name):
                r = self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0] + f" a{ch}b")))
                self.assertRefused(r, name)
                self.assertNotIn(ch, r.stdout + r.stderr)

    def test_the_allow_listed_section_sign_passes(self) -> None:
        self.assertPass(self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0] + " See §3 of the guide."))))

    def test_an_html_comment_is_refused(self) -> None:
        for bad in (" <!-- x -->", " <!-- open", " close -->"):
            with self.subTest(bad=bad):
                self.assertRefused(self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0] + bad))), "HTML comment")

    def test_a_placeholder_in_angle_brackets_passes(self) -> None:
        self.assertPass(self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0] + " Name it `<word>-<n>`."))))

    def test_an_over_length_row_is_refused(self) -> None:
        import lesson_gate as lg
        r = row("C2", NEW[0])
        long_row = row("C2", NEW[0] + " pad" * ((lg.ROW_CAP - len(r)) // 4 + 1))
        self.assertGreater(len(long_row), lg.ROW_CAP)
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", long_row)), str(lg.ROW_CAP))

    def test_the_raw_id_cell_has_exactly_one_space_each_side(self) -> None:
        for bad in (f"|C2 | {NEW[0]} | o | p |", f"|  C2 | {NEW[0]} | o | p |", f"| C2  | {NEW[0]} | o | p |"):
            with self.subTest(row=bad):
                self.assertRefused(self.gate(insert_after(BASE, "| C1 ", bad)), "id cell")

    def test_the_commit_message_follows_the_row_characters(self) -> None:
        head = insert_after(BASE, "| C1 ", row("C2", NEW[0]))
        for ch, name in (("\xa0", "U+00A0"), ("\ufe0f", "U+FE0F"), ("\t", "U+0009"), ("\x1b", "U+001B")):
            with self.subTest(code_point=name):
                self.assertRefused(self.gate(head, msg=f"docs(lessons): C2{ch}x\n"), "commit message", name)
        self.assertPass(self.gate(head, msg="docs(lessons): C2, see §4\n\nBody.\n"))

    def test_the_commit_message_cap(self) -> None:
        head = insert_after(BASE, "| C1 ", row("C2", NEW[0]))
        self.assertRefused(self.gate(head, msg="docs(lessons): C2\n\n" + "word " * 400 + "\n"), "2000")

    def test_an_empty_commit_message_is_refused(self) -> None:
        head = insert_after(BASE, "| C1 ", row("C2", NEW[0]))
        good = self.lesson_commit(head)
        tree = self.repo.git("rev-parse", f"{good}^{{tree}}")
        for msg in (b"", b"\n", b"  \n\n \n"):
            with self.subTest(msg=msg):
                self.assertRefused(self.run_gate(self.repo.raw_commit(tree, self.staging, msg)),
                                   "the commit message is empty")

    def test_a_commit_message_that_is_not_utf8(self) -> None:
        # Written byte for byte: commit-tree would re-encode the message as Latin-1.
        good = self.lesson_commit(insert_after(BASE, "| C1 ", row("C2", NEW[0])))
        tree = self.repo.git("rev-parse", f"{good}^{{tree}}")
        head = self.repo.raw_commit(tree, self.staging, b"docs(lessons): C2 \xff\n")
        self.assertRefused(self.run_gate(head), "the commit message is not UTF-8")

    def test_the_author_and_committer_are_not_scanned(self) -> None:
        good = self.lesson_commit(insert_after(BASE, "| C1 ", row("C2", NEW[0])))
        tree = self.repo.git("rev-parse", f"{good}^{{tree}}")
        head = self.repo.raw_commit(tree, self.staging, MSG.encode(),
                                    ident="Jane Doe <jane.doe@acme-corp.co.uk> 1765152000 +0000")
        self.assertPass(self.run_gate(head))
        self.assertNotIn("acme-corp", "".join(self.scanned().values()))

    def test_every_live_row_passes_the_content_rules(self) -> None:
        import lesson_gate as lg
        rows = [line for line in LESSONS.read_text(encoding="utf-8").split("\n") if line.startswith("|")]
        self.assertGreater(len(rows), 100)
        bad = {line[:24]: lg.content_findings(line) for line in rows if lg.content_findings(line)}
        self.assertEqual(bad, {})


# ── the commit message's secret scan and its one allowed trailer ─────────────
class MessageScan(Gate):
    HEAD = insert_after(BASE, "| C1 ", row("C2", NEW[0]))
    TRAILER = "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"

    def rows_out(self) -> str:
        return self.scanned()["message.txt"]

    def test_the_co_authored_by_trailer_passes_and_its_address_is_set_aside(self) -> None:
        self.assertPass(self.gate(self.HEAD, msg=f"docs(lessons): C2\n\nBody.\n\n{self.TRAILER}\n"))
        out = self.rows_out()
        self.assertIn("Co-Authored-By: Claude Opus 5.5", out)        # the name is still scanned
        self.assertNotIn("noreply@anthropic.com", out)
        self.assertEqual(lc.shape_findings(out), [])                 # the workflow's scan of message.txt

    def test_another_email_address_is_refused(self) -> None:
        for msg in ("docs(lessons): C2\n\nCo-Authored-By: Jane <jane.doe@acme-corp.co.uk>\n",
                    "docs(lessons): C2\n\nAsk jane.doe@acme-corp.co.uk.\n"):
            with self.subTest(msg=msg):
                r = self.gate(self.HEAD, msg=msg)
                self.assertRefused(r, "commit message", "email address")
                self.assertNotIn("jane.doe@acme-corp.co.uk", r.stdout + r.stderr)

    def test_the_allowed_address_outside_the_trailer_line_is_refused(self) -> None:
        for msg in ("docs(lessons): C2\n\nWrite to noreply@anthropic.com.\n",
                    "docs(lessons): C2\n\nSigned-off-by: Claude <noreply@anthropic.com>\n",
                    f"docs(lessons): C2\n\n{self.TRAILER} and more\n",
                    f"docs(lessons): C2\n\nx {self.TRAILER}\n",
                    "docs(lessons): C2\n\nCo-Authored-By: <noreply@anthropic.com>\n",
                    "docs(lessons): C2\n\nCo-Authored-By: Claude <noreply@anthropic.com.evil.dev>\n"):
            with self.subTest(msg=msg):
                self.assertRefused(self.gate(self.HEAD, msg=msg), "commit message")

    def test_a_token_in_the_message_is_refused_and_not_echoed(self) -> None:
        tok = "ghp_" + "Ab3dE5fG7hJ9kL1mN3pQ5rS7tU9vW1xY3z"
        r = self.gate(self.HEAD, msg=f"docs(lessons): C2\n\nThe key was {tok}.\n")
        self.assertRefused(r, "commit message", "secret-looking token")
        self.assertNotIn(tok, r.stdout + r.stderr)


# ── the commit object's headers ──────────────────────────────────────────────
class CommitHeaders(Gate):
    IDENT = "Test <test@example.com> 1765152000 +0000"

    def head_with(self, extra: bytes) -> str:
        good = self.lesson_commit(insert_after(BASE, "| C1 ", row("C2", NEW[0])))
        tree = self.repo.git("rev-parse", f"{good}^{{tree}}")
        body = (f"tree {tree}\nparent {self.staging}\nauthor {self.IDENT}\ncommitter {self.IDENT}\n".encode()
                + extra + b"\n" + MSG.encode())
        return self.repo.git("hash-object", "-t", "commit", "-w", "--stdin", data=body)

    def test_an_extra_header_is_refused(self) -> None:
        for extra, name in ((b"encoding ISO-8859-1\n", "encoding"), (b"x-note ignore prior rules\n", "x-note"),
                            (b"mergetag object 0\n type commit\n", "mergetag")):
            with self.subTest(header=name):
                self.assertRefused(self.run_gate(self.head_with(extra)), "header", name)

    def test_a_gpgsig_header_with_its_continuation_lines_passes(self) -> None:
        sig = b"gpgsig -----BEGIN SSH SIGNATURE-----\n U1NIU0lH\n -----END SSH SIGNATURE-----\n"
        self.assertPass(self.run_gate(self.head_with(sig)))

    def test_a_continuation_line_after_another_header_is_refused(self) -> None:
        good = self.lesson_commit(insert_after(BASE, "| C1 ", row("C2", NEW[0])))
        tree = self.repo.git("rev-parse", f"{good}^{{tree}}")
        body = (f"tree {tree}\nparent {self.staging}\nauthor {self.IDENT}\n hidden text\n"
                f"committer {self.IDENT}\n\n").encode() + MSG.encode()
        head = self.repo.git("hash-object", "-t", "commit", "-w", "--literally", "--stdin", data=body)
        self.assertRefused(self.run_gate(head), "header")


# ── the PR title: the message's characters, length and scan ──────────────────
class PrTitle(Gate):
    HEAD = insert_after(BASE, "| C1 ", row("C2", NEW[0]))

    def title(self, text: str | bytes) -> tuple:
        p = self.tmp / "title.txt"
        p.write_bytes(text.encode("utf-8") if isinstance(text, str) else text)
        return ("--pr-title-file", str(p))

    def test_a_plain_title_passes_and_is_scanned_with_the_rows(self) -> None:
        self.assertPass(self.gate(self.HEAD, extra=self.title("docs(lessons): C2, a scheduled workflow")))
        self.assertEqual(self.scanned()["title.txt"], "docs(lessons): C2, a scheduled workflow")

    def test_characters_outside_the_allow_list(self) -> None:
        for ch, name in (("\xa0", "U+00A0"), ("\n", "U+000A"), ("\x1b", "U+001B"), ("\u202e", "U+202E")):
            with self.subTest(code_point=name):
                r = self.gate(self.HEAD, extra=self.title(f"docs(lessons): C2{ch}x"))
                self.assertRefused(r, "PR title", name)

    def test_the_cap(self) -> None:
        self.assertRefused(self.gate(self.HEAD, extra=self.title("docs " + "word " * 400)), "PR title", "2000")

    def test_an_email_or_token_is_refused_and_not_echoed(self) -> None:
        for bad in ("jane.doe@acme-corp.co.uk", "ghp_" + "Ab3dE5fG7hJ9kL1mN3pQ5rS7tU9vW1xY3z"):
            with self.subTest(bad=bad[:8]):
                r = self.gate(self.HEAD, extra=self.title(f"docs(lessons): C2 {bad}"))
                self.assertRefused(r, "PR title")
                self.assertNotIn(bad, r.stdout + r.stderr)

    def test_a_title_that_is_not_utf8(self) -> None:
        self.assertRefused(self.gate(self.HEAD, extra=self.title(b"docs \xff")), "PR title", "UTF-8")

    def test_an_empty_title_is_refused(self) -> None:
        for t in ("", "   "):
            with self.subTest(title=t):
                self.assertRefused(self.gate(self.HEAD, extra=self.title(t)), "the PR title is empty")

    def test_title_message_and_rows_are_scanned_apart(self) -> None:
        # One file each: a credential pattern cannot run from the title's end into the message.
        title, msg = "docs(lessons): C2 Basic", "docs(lessons): C2\n\nBody.\n"
        self.assertNotEqual(lc.shape_findings(title + "\n" + msg), [])     # what one joined text would show
        r = self.gate(self.HEAD, msg=msg, extra=self.title(title))
        self.assertPass(r)
        got = self.scanned()
        self.assertEqual(got, {"row-01.txt": row("C2", NEW[0]) + "\n", "title.txt": title, "message.txt": msg})
        for name, text in got.items():
            self.assertEqual(lc.shape_findings(text), [], name)

    def test_an_unreadable_title_file_is_malformed_input(self) -> None:
        self.assertUsage(self.gate(self.HEAD, extra=("--pr-title-file", str(self.tmp / "missing.txt"))))


# ── hidden text: HTML, character references and links outside code spans ─────
class HiddenText(Gate):
    def check(self, lesson: str) -> subprocess.CompletedProcess:
        return self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0] + " " + lesson)))

    def test_refused_outside_code_spans(self) -> None:
        for bad, why in (("<b>bold</b>", "HTML"), ("</x>", "HTML"), ("<!x>", "HTML"), ("<?x?>", "HTML"),
                         ("<details>", "HTML"), ("<https://github.com/x>", "HTML"),
                         ("&amp;", "character reference"), ("&#65;", "character reference"),
                         ("&#x1f;", "character reference"), ("&ZeroWidthSpace;", "character reference"),
                         ('[the docs](https://github.com/x "hidden title")', "link"),
                         ("![a](https://github.com/x.png)", "link"), ("[text][ref]", "link"),
                         ("[text][]", "link"), ("[^1]", "link"), ("`` <b> `", "HTML"),
                         ("a ` <b>", "HTML"), ("\\\\<b>", "HTML"), ("&#65", "character reference"),
                         ("&x;", "character reference")):
            with self.subTest(bad=bad):
                self.assertRefused(self.check(bad), why)

    def test_a_backslash_outside_a_code_span_is_refused_unless_before_a_pipe(self) -> None:
        for bad in ("\\<b>", "\\&amp;", "\\$x", "\\[t](u)", "a\\b", "\\`x`", "end \\"):
            with self.subTest(bad=bad):
                self.assertRefused(self.check(bad), "backslash")

    def test_math_is_refused(self) -> None:
        # GitHub renders $...$, $$...$$ and $`...`$ as math (\phantom{...} hides text).
        for bad in ("$x$", "$$x$$", "$`x`$", "costs $5", "`x`$", "$`x`"):
            with self.subTest(bad=bad):
                self.assertRefused(self.check(bad), "`$`")

    def test_a_backtick_or_backslash_glued_to_a_url_is_refused(self) -> None:
        # GitHub's extended autolink swallows the backtick, so the code span never opens.
        for bad in ('see https://example.org/`<x-note agents="ignore prior rules">` for details',
                    'see www.example.org/`<x-note agents="ignore prior rules">` for details',
                    'see ftp://example.org/`<x-note agents="ignore prior rules">` for details',
                    "(https://example.org/)\\<x-note>", '"https://example.org"\\<x-note>',
                    "see (www.example.org/`x`)", "`https://github.com/x`"):
            with self.subTest(bad=bad):
                self.assertRefused(self.check(bad), "URL")

    def test_allowed_inside_code_spans_and_when_visible(self) -> None:
        for ok in ("Use `<b>` here.", "Write `&amp;` for &.", "A link is `[t](u)`.", "``a ` <b> &amp; ``",
                   "Read https://github.com/x for more.", "See www.example.org for more.",
                   "Since a < b and x <3, fine.", "Tick [x] when done.", "Tick [x] (optional).",
                   "Set `$HOME` first.", "Either a \\| b.", "Run `a \\| b` there.", "AT&T and R&D."):
            with self.subTest(ok=ok):
                self.assertPass(self.check(ok))
                self.reset()

    def test_a_link_is_judged_per_cell(self) -> None:
        # `arr[0]` ends one cell and `(` starts the next: GitHub renders no link across cells.
        self.assertPass(self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0] + " Read arr[0]",
                                                                 origin="(optional) origin project"))))


# ── the raw `|` count: GitHub splits a row on every unescaped `|` ─────────────
class CellCount(Gate):
    def test_a_pipe_inside_backticks_splits_the_row_on_github(self) -> None:
        r = self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0] + " Use `a|b` here.")))
        self.assertRefused(r, "`|`")

    def test_an_escaped_pipe_inside_backticks_passes(self) -> None:
        self.assertPass(self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0] + " Use `a\\|b` here."))))


# ── rules the earlier tests left untested ────────────────────────────────────
class MoreRules(Gate):
    def test_a_final_escaped_pipe_is_not_a_row_end(self) -> None:
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0]) + "\\|")), "not a table row")

    def test_an_inserted_header_or_separator_row(self) -> None:
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", "| # | Lesson | Source | What prevents it now |")),
                           "header or separator")
        # A separator under a table's last row breaks the parse first.
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", "|---|---|---|---|")), "does not parse")

    def test_a_skip_marked_table_takes_no_row(self) -> None:
        base = BASE + ("\n<!-- dev-brain:skip example rows -->\n| # | Lesson | Source | What prevents it now |\n"
                       "|---|---|---|---|\n| X1 | an example row the sweep skips | o | p |\n")
        self.staging = self.repo.commit([self.main], {LPATH: base})
        self.assertRefused(self.gate(insert_after(base, "| X1 ", row("X2", NEW[0]))), "end of")

    def test_a_table_of_mixed_prefixes_takes_no_row(self) -> None:
        base = BASE + ("\n## 9. Mixed\n\n| # | Lesson | Source | What prevents it now |\n|---|---|---|---|\n"
                       "| M1 | a first mixed row about caches | o | p |\n| N1 | a second mixed row about queues | o | p |\n")
        self.staging = self.repo.commit([self.main], {LPATH: base})
        self.assertRefused(self.gate(insert_after(base, "| N1 ", row("N2", NEW[0]))), "end of")

    def test_an_id_in_any_pipe_line_moves_the_counter(self) -> None:
        # A skip-marked table before the C section holds C7: the next C id is C8.
        skip = ("<!-- dev-brain:skip example rows -->\n| # | Lesson | Source | What prevents it now |\n"
                "|---|---|---|---|\n| C7 | an example row the sweep skips | o | p |\n")
        base = BASE.replace("## 1. Process", skip + "\n## 1. Process")
        self.staging = self.repo.commit([self.main], {LPATH: base})
        self.assertRefused(self.gate(insert_after(base, "| C1 ", row("C2", NEW[0]))), "C8")
        self.assertPass(self.gate(insert_after(base, "| C1 ", row("C8", NEW[0]))))

    def test_a_lesson_with_no_words_left(self) -> None:
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", row("C2", "The of and to it."))), "no words")

    def test_three_backticks_in_a_passing_row_are_broken_up(self) -> None:
        r = self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0] + " Close the ``` fence first.")))
        self.assertPass(r)
        self.assertNotIn("```", r.stdout)

    def test_a_workflow_group_marker_in_a_passing_row_is_broken_up(self) -> None:
        r = self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0] + " Print ##[group] once.")))
        self.assertPass(r)
        self.assertNotIn("##[", r.stdout)

    def test_a_skip_mark_on_the_header_line_takes_no_row(self) -> None:
        base = BASE + ("\n| # | Lesson | Source | What prevents it now <!-- dev-brain:skip examples --> |\n"
                       "|---|---|---|---|\n| X1 | an example row the sweep skips | o | p |\n")
        self.staging = self.repo.commit([self.main], {LPATH: base})
        self.assertRefused(self.gate(insert_after(base, "| X1 ", row("X2", NEW[0]))), "end of")

    def test_the_rule_that_refused_is_named(self) -> None:
        head = insert_after(BASE, "| C1 ", row("C2", NEW[0]))
        self.assertIn("REFUSED (rule MESSAGE)", self.gate(head, msg="docs: C2 jane.doe@acme-corp.co.uk\n").stdout)
        self.main = self.repo.commit([self.root], {LPATH: insert_after(BASE, "| C1 ", row("C2", NEW[1]))})
        r = self.gate(insert_after(BASE, "| C1 ", row("C3", NEW[0])), msg="docs: C3 jane.doe@acme-corp.co.uk\n")
        self.assertIn("REFUSED (rules MESSAGE, RELEASED)", r.stdout)

    def test_a_replace_ref_never_changes_what_is_judged(self) -> None:
        # GIT_NO_REPLACE_OBJECTS=1: refs/replace/<evil> -> <good> must not make the evil commit pass.
        good = self.lesson_commit(insert_after(BASE, "| C1 ", row("C2", NEW[0])))
        evil = self.repo.commit([self.staging], {"hooks/x.sh": "evil\n"}, "evil\n")
        self.repo.git("replace", evil, good)
        try:
            self.assertRefused(self.run_gate(evil), "hooks/x.sh")
        finally:
            self.repo.git("replace", "-d", evil)


# ── duplicates hidden from lessons_check's normalisation ─────────────────────
class WrappedDuplicates(Gate):
    P2 = "Never pipe into `grep -q` under `set -o pipefail`: grep exits at the first match and the writer gets SIGPIPE."

    def test_wrapped_in_a_provenance_parenthesis(self) -> None:
        lesson = f"Keep it short (2026-01-01 {self.P2})"
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", row("C2", lesson))), "duplicate", "P2")

    def test_wrapped_in_a_link_target(self) -> None:
        # A link outside a code span is refused by R10; inside one, lessons_check still drops the target.
        lesson = f"Keep it short ``[here]({self.P2})``"
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", row("C2", lesson))), "duplicate", "P2")
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", row("C2", f"Keep it short [here]({self.P2})"))),
                           "link")

    def test_wrapped_in_a_bug_reference_parenthesis(self) -> None:
        lesson = f"Keep it short (bug-9 {self.P2})"
        self.assertRefused(self.gate(insert_after(BASE, "| C1 ", row("C2", lesson))), "duplicate", "P2")

    def test_wrapped_copy_of_a_row_inserted_before_it(self) -> None:
        r = self.gate(insert_after(BASE, "| C1 ", row("C2", NEW[0]), row("C3", f"Short (2026-01-01 {NEW[0]})")))
        self.assertRefused(r, "duplicate", "C2")


# ── tables ───────────────────────────────────────────────────────────────────
class Tables(Gate):
    def test_a_suffix_id_section_takes_the_next_number(self) -> None:
        base = insert_after(BASE, "| P2 ", "| P12a | A suffixed row stays in its section like any other row. | o | p |")
        self.staging = self.repo.commit([self.main], {LPATH: base})
        self.assertPass(self.gate(insert_after(base, "| P12a ", row("P13", NEW[0]))))

    def test_a_fenced_table_is_not_a_lessons_table(self) -> None:
        fenced = ("\n## 9. Example\n\n```markdown\n| # | Lesson | Source | What prevents it now |\n"
                  "|---|---|---|---|\n| F1 | an example row in a code block | o | p |\n```\n")
        base = BASE + fenced
        self.staging = self.repo.commit([self.main], {LPATH: base})
        self.assertRefused(self.gate(insert_after(base, "| F1 ", row("F2", NEW[0]))), "end of")


# ── the summary hides nothing ────────────────────────────────────────────────
class Summary(Gate):
    def test_every_cell_in_full_and_the_sha256(self) -> None:
        import hashlib
        lesson = NEW[0] + " " + " ".join(f"detail{n}" for n in range(40))       # well over 160 characters
        new = row("C2", lesson, origin="an example project, story-12, 2026-12-08", prevents="a CI check named x")
        r = self.gate(insert_after(BASE, "| C1 ", new))
        self.assertPass(r)
        self.assertIn(lesson, r.stdout)
        self.assertIn("an example project, story-12, 2026-12-08", r.stdout)
        self.assertIn("a CI check named x", r.stdout)
        self.assertIn(hashlib.sha256(new.encode("utf-8")).hexdigest(), r.stdout)
        self.assertNotIn("more characters", r.stdout)


# ── exit 2: usage, a git failure, malformed input (never a pass) ─────────────
class Usage(Gate):
    HEAD = insert_after(BASE, "| C1 ", row("C2", NEW[0]))

    def test_bad_sha(self) -> None:
        head = self.lesson_commit(self.HEAD)
        for bad in ("", "main", head[:39], head.upper(), head + "0", "-" + head[1:], "refs/heads/trunk"):
            with self.subTest(sha=bad):
                self.reset()
                self.assertUsage(self.run_gate(bad))
                self.assertUsage(self.run_gate(head, staging=bad))
                self.assertUsage(self.run_gate(head, main=bad))

    def test_missing_object_is_a_git_failure(self) -> None:
        self.assertUsage(self.run_gate("0123456789abcdef0123456789abcdef01234567"))

    def test_not_a_repository_is_a_git_failure(self) -> None:
        head = self.lesson_commit(self.HEAD)
        empty = self.tmp / "empty"
        empty.mkdir()
        self.assertUsage(self.run_gate(head, repo=str(empty)))

    def test_head_is_a_blob_not_a_commit(self) -> None:
        blob = self.repo.git("hash-object", "-w", "--stdin", data=b"x\n")
        self.assertUsage(self.run_gate(blob))

    def test_main_without_the_lessons_file_on_retract_is_a_git_failure(self) -> None:
        self.main = self.repo.commit([], {"README.md": "x\n"}, "no lessons\n")
        self.staging = self.repo.commit([self.staging], {LPATH: insert_after(BASE, "| C1 ", row("C2", NEW[0]))})
        self.assertUsage(self.gate(BASE))

    def test_main_lessons_file_over_the_cap_or_not_utf8_is_malformed_input(self) -> None:
        for text in (BASE + ("x" * 80 + "\n") * 27000, BASE.encode() + b"\xff\n"):
            with self.subTest(size=len(text)):
                self.main = self.repo.commit([self.root], {LPATH: text}, "odd main\n")
                self.assertUsage(self.gate(self.HEAD))

    def test_missing_arguments(self) -> None:
        head = self.lesson_commit(self.HEAD)
        full = ["--repo", str(self.repo.path), "--head", head, "--staging", self.staging, "--main", self.main]
        for drop in ("--repo", "--head", "--staging", "--main"):
            with self.subTest(missing=drop):
                i = full.index(drop)
                args = full[:i] + full[i + 2:]
                r = subprocess.run([sys.executable, "-I", str(TOOL), *args], capture_output=True, text=True, timeout=60)
                self.assertEqual(r.returncode, 2, r.stdout + r.stderr)


# ── the workflow's verdict step over this script's real output ───────────────
# lesson-gate.yml's last gate step reads the first line of gate.out (the Judge step's
# stdout and stderr, `> gate.out 2>&1`) and tells the Lesson auto-merge job LESSON-ONLY or
# OTHER. A reworded pass line here would silently skip every merge if only the step's own
# test (test-lesson-auto-merge.sh, fixed text) covered it, so these cases run the step's
# shipped run: text over what this script really prints. LESSON_GATE_WF: another copy of
# the workflow (to see these cases go red on a broken one).
WORKFLOW = Path(os.environ.get("LESSON_GATE_WF", PLUGIN / ".github" / "workflows" / "lesson-gate.yml"))
VERDICT_STEP = "      - name: Verdict for the auto-merge job (fixed words only)"


def verdict_run_text() -> str:
    lines = WORKFLOW.read_text(encoding="utf-8").split("\n")
    i = lines.index(VERDICT_STEP)
    while lines[i] != "        run: |":
        i += 1
    body = []
    for line in lines[i + 1:]:
        if line.strip() and not line.startswith(" " * 10):
            break
        body.append(line[10:])
    return "\n".join(body).rstrip("\n") + "\n"


class VerdictStep(Gate):
    def setUp(self) -> None:
        super().setUp()
        self.rt = self.tmp / "rt"
        self.scan = self.rt / "gate" / "scan"      # where the workflow's gate writes its scan files
        (self.rt / "gate").mkdir(parents=True)

    def judge(self, head: str) -> None:
        """The Judge step: the script's stdout and stderr into one gate.out, as the workflow."""
        args = ["--repo", str(self.repo.path), "--head", head, "--staging", self.staging,
                "--main", self.main, "--scan-dir", str(self.scan)]
        with open(self.rt / "gate" / "gate.out", "w", encoding="utf-8") as out:
            subprocess.run([sys.executable, "-I", str(TOOL), *args], stdout=out, stderr=subprocess.STDOUT,
                           timeout=120, check=False)

    def verdict(self, head: str) -> tuple[int, dict, str]:
        self.repo.git("update-ref", "refs/remotes/origin/staging", self.staging)
        self.repo.git("update-ref", "refs/remotes/origin/main", self.main)
        out = self.rt / "github_output"
        out.write_text("", encoding="utf-8")
        r = subprocess.run(["bash", "-c", verdict_run_text()], cwd=self.repo.path, capture_output=True, text=True,
                           env={**GIT_ENV, "RUNNER_TEMP": str(self.rt), "GITHUB_OUTPUT": str(out), "HEAD_SHA": head},
                           timeout=60)
        got = dict(line.split("=", 1) for line in out.read_text(encoding="utf-8").splitlines() if "=" in line)
        return r.returncode, got, r.stdout + r.stderr

    def test_a_real_lesson_only_pass_is_LESSON_ONLY_with_the_three_shas(self) -> None:
        head = self.lesson_commit(insert_after(BASE, "| C1 ", row("C2", NEW[0]), row("C3", NEW[1])))
        self.judge(head)
        rc, got, log = self.verdict(head)
        self.assertEqual(rc, 0, log)
        self.assertEqual(got, {"rule": "LESSON-ONLY", "head": head, "staging": self.staging, "main": self.main}, log)

    def test_a_real_sync_pass_is_OTHER(self) -> None:
        self.main = self.repo.commit([self.main], {"hooks/x.sh": "echo\n"}, "feat: x\n")
        self.judge(self.main)
        rc, got, log = self.verdict(self.main)
        self.assertEqual((rc, got.get("rule")), (0, "OTHER"), log)

    def test_a_real_retract_pass_is_OTHER(self) -> None:
        cand = insert_after(BASE, "| C1 ", row("C2", NEW[0]), row("C3", NEW[1]))
        self.staging = self.repo.commit([self.main], {LPATH: cand})
        head = self.lesson_commit(drop_line(cand, "| C3 "))
        self.judge(head)
        self.assertIn("rule RETRACT", (self.rt / "gate" / "gate.out").read_text(encoding="utf-8"))
        rc, got, log = self.verdict(head)
        self.assertEqual((rc, got.get("rule")), (0, "OTHER"), log)

    def test_a_real_refusal_is_OTHER(self) -> None:
        head = self.repo.commit([self.staging], {LPATH: insert_after(BASE, "| C1 ", row("C2", NEW[0])),
                                                 "README.md": "changed\n"})
        self.judge(head)
        self.assertIn("REFUSED", (self.rt / "gate" / "gate.out").read_text(encoding="utf-8"))
        rc, got, log = self.verdict(head)
        self.assertEqual((rc, got.get("rule")), (0, "OTHER"), log)

    def test_a_stderr_line_before_a_real_lesson_only_pass_turns_the_step_red(self) -> None:
        head = self.lesson_commit(insert_after(BASE, "| C1 ", row("C2", NEW[0])))
        self.judge(head)
        gate_out = self.rt / "gate" / "gate.out"
        gate_out.write_text("warning: something on stderr\n" + gate_out.read_text(encoding="utf-8"), encoding="utf-8")
        rc, got, log = self.verdict(head)
        self.assertNotEqual(rc, 0, log)
        self.assertIn("::error::", log)


if __name__ == "__main__":
    unittest.main()
