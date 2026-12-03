"""Tests for scripts/lessons_check.py: the mechanical half of the lesson loop
(promote-lesson's shape refusal and duplicate check, the automatic promotion in
/dev-brain:save, and the consumer's weekly sweep).

Run from the plugin root: python3 -m unittest discover -s scripts/tests

The similarity thresholds are tuned on the real rows of skills/lessons/LESSONS.md;
the "real rows" cases below read that file, so a threshold change that starts
calling two distinct shipped lessons duplicates fails here.
"""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
PLUGIN = SCRIPTS.parent
LESSONS = PLUGIN / "skills" / "lessons" / "LESSONS.md"
TOOL = SCRIPTS / "lessons_check.py"
sys.path.insert(0, str(SCRIPTS))
import lessons_check as lc  # noqa: E402

CORPUS = """# LESSONS

Intro prose naming L10 as an unused id.

## 1. Process

| # | Lesson | Source | What prevents it now |
|---|---|---|---|
| P1 | Document before implementing: the story doc lands before any code. | origin bug-1 | `/dev-brain:start` |
| P2 | Never pipe into `grep -q` under `set -o pipefail`: grep exits at the first match and the writer gets SIGPIPE. | origin bug-2 | `ci` skill |

## 2. CI and release

| # | Lesson | Source | What prevents it now |
|---|---|---|---|
| C1 | Two jobs can share a check name; classify every `workflow|name` row, never a name-unique set. | origin | `GUARD_EXPECTED_ROW` |

## 8. LLM pipelines

| # | Lesson | Source | What prevents it now |
|---|---|---|---|
| L9 | A broken model deployment can return a constant blob on every input. | origin bug-240 | post-deploy probe |

## How a lesson gets here

Prose.
"""


def run(*args: str, stdin: str | None = None) -> subprocess.CompletedProcess:
    return subprocess.run([sys.executable, "-I", str(TOOL), *args], input=stdin,
                          capture_output=True, text=True, check=False)


class Tmp(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def write(self, name: str, text: str) -> Path:
        p = self.dir / name
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text, encoding="utf-8")
        return p


class ParseTests(Tmp):
    def test_rows_of_every_section_with_ids_and_line_numbers(self) -> None:
        entries = lc.parse_lessons(self.write("L.md", CORPUS))
        self.assertEqual([e.id for e in entries], ["P1", "P2", "C1", "L9"])
        self.assertEqual(entries[0].line, 9)

    def test_a_pipe_inside_backticks_is_not_a_column(self) -> None:
        entries = lc.parse_lessons(self.write("L.md", CORPUS))
        c1 = [e for e in entries if e.id == "C1"][0]
        self.assertIn("`workflow|name`", c1.text)

    def test_bullets_are_lessons_but_fences_and_numbered_lists_are_not(self) -> None:
        text = ("# x\n\n- (2026-11-01) Quote every glob in zsh.\n  continued here.\n"
                "1. a procedure step\n```\n- not a lesson\n```\n* Second bullet.\n")
        entries = lc.parse_lessons(self.write("B.md", text))
        self.assertEqual([e.text for e in entries],
                         ["(2026-11-01) Quote every glob in zsh. continued here.", "Second bullet."])
        self.assertEqual(entries[0].id, "B.md:3")

    def test_skip_marker(self) -> None:
        text = "- Keep me.\n- Project only. <!-- dev-brain:skip project-only -->\n"
        self.assertEqual([e.text for e in lc.parse_lessons(self.write("S.md", text))], ["Keep me."])

    def test_unreadable_or_not_utf8_is_a_parse_error(self) -> None:
        with self.assertRaises(lc.ParseError):
            lc.parse_lessons(self.dir / "missing.md")
        bad = self.dir / "bad.md"
        bad.write_bytes(b"| P1 | \xff\xfe |\n")
        with self.assertRaises(lc.ParseError):
            lc.parse_lessons(bad)

    def test_the_real_lessons_file_parses_every_row(self) -> None:
        entries = lc.parse_lessons(LESSONS)
        table_rows = [ln for ln in LESSONS.read_text(encoding="utf-8").splitlines()
                      if ln.startswith("| ") and not ln.startswith("| # ")]
        self.assertEqual(len([e for e in entries if not e.id.startswith("LESSONS.md:")]), len(table_rows))
        self.assertGreater(len(table_rows), 150)


class NormaliseTests(unittest.TestCase):
    def test_drops_markdown_dates_ids_and_stop_words(self) -> None:
        toks = lc.tokens("**Never** pipe into `grep -q` (IELTS bug-617, 2026-10-24, PR #1742, P32): the [doc](https://x.y/z).")
        self.assertEqual(toks, {"pip", "grep", "doc"})

    def test_light_stemming_joins_inflections(self) -> None:
        self.assertEqual(lc.tokens("pipes piped piping"), lc.tokens("pipe"))


class DedupeTests(Tmp):
    def setUp(self) -> None:
        super().setUp()
        self.lessons = self.write("L.md", CORPUS)

    def verdict(self, text: str, *extra: str) -> tuple[int, dict]:
        r = run("dedupe", "--lessons", str(self.lessons), "--text", text, *extra)
        self.assertIn(r.returncode, (0, 1, 3), r.stderr)
        return r.returncode, json.loads(r.stdout)

    def test_exact_copy_is_duplicate(self) -> None:
        rc, out = self.verdict("Document before implementing: the story doc lands before any code.")
        self.assertEqual((rc, out["verdict"], out["nearest"][0]["id"]), (1, "duplicate", "P1"))

    def test_reworded_copy_of_a_row_is_duplicate(self) -> None:
        rc, out = self.verdict("Under `set -o pipefail` never pipe output into `grep -q`; grep exits at its "
                               "first match and the writer receives SIGPIPE (2026-12-01, bug-9).")
        self.assertEqual((rc, out["verdict"], out["nearest"][0]["id"]), (1, "duplicate", "P2"))

    def test_a_table_row_candidate_compares_its_lesson_column(self) -> None:
        rc, out = self.verdict("| P7 | Document before implementing: the story doc lands before any code. | app, 2026-12-01 | doctrine |")
        self.assertEqual((rc, out["verdict"]), (1, "duplicate"))

    def test_same_topic_word_different_lesson_is_not_duplicate(self) -> None:
        rc, out = self.verdict("Set `set -o pipefail` at the top of every CI step script so a failed "
                               "curl in a pipeline turns the job red.")
        self.assertNotEqual(out["verdict"], "duplicate")
        self.assertIn(rc, (0, 3))

    def test_unrelated_lesson_is_new_with_three_nearest(self) -> None:
        rc, out = self.verdict("Rotate every secret a breached hosting platform held, on every platform that shares it.")
        self.assertEqual((rc, out["verdict"]), (0, "new"))
        self.assertEqual(len(out["nearest"]), 3)
        self.assertEqual(set(out["nearest"][0]), {"id", "score", "containment", "text", "source"})

    def test_near_is_exit_3(self) -> None:
        rc, out = self.verdict("After every model redeploy, send several different inputs and check the outputs differ: "
                               "a broken deployment may answer one constant blob.")
        self.assertEqual((rc, out["verdict"]), (3, "near"))

    def test_open_pr_holding_the_lesson_is_a_duplicate(self) -> None:
        prs = self.write("prs.json", json.dumps([{"number": 31, "title": "docs(lessons): zsh globs",
                                                   "body": "## Lesson\nQuote every glob in zsh scripts and iterate with while read.\n"}]))
        rc, out = self.verdict("Quote every glob in zsh scripts and iterate with while read.", "--open-prs-json", str(prs))
        self.assertEqual((rc, out["verdict"], out["nearest"][0]["id"]), (1, "duplicate", "PR #31"))

    def test_also_file_is_searched(self) -> None:
        also = self.write("also.md", "- Quote every glob in zsh scripts.\n")
        rc, out = self.verdict("Quote every glob in zsh scripts.", "--also", str(also))
        self.assertEqual((rc, out["verdict"]), (1, "duplicate"))

    def test_text_file_input(self) -> None:
        f = self.write("t.txt", "Document before implementing: the story doc lands before any code.\n")
        r = run("dedupe", "--lessons", str(self.lessons), "--text-file", str(f))
        self.assertEqual(r.returncode, 1)

    def test_fail_closed(self) -> None:
        self.assertEqual(run("dedupe", "--lessons", str(self.dir / "nope.md"), "--text", "x y z").returncode, 2)
        empty = self.write("empty.md", "# nothing here\n")
        self.assertEqual(run("dedupe", "--lessons", str(empty), "--text", "a real lesson text").returncode, 2)
        self.assertEqual(run("dedupe", "--lessons", str(self.lessons), "--text", "the a of").returncode, 2)
        self.assertEqual(run("dedupe", "--lessons", str(self.lessons)).returncode, 2)
        bad = self.write("prs.json", '{"message": "Bad credentials"}')
        self.assertEqual(run("dedupe", "--lessons", str(self.lessons), "--text", "quote globs",
                             "--open-prs-json", str(bad)).returncode, 2)


class RealRowsTests(unittest.TestCase):
    """Thresholds against the shipped LESSONS.md: no two distinct rows are duplicates,
    and reworded real rows are."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.entries = lc.parse_lessons(LESSONS)

    def test_no_shipped_row_is_a_duplicate_of_another(self) -> None:
        dups = []
        for e in self.entries:
            others = [o for o in self.entries if o is not e]
            v, near = lc.classify(e.text, others)
            if v == "duplicate":
                dups.append((e.id, near[0]["id"], near[0]["score"]))
        self.assertEqual(dups, [])

    def test_reworded_real_rows_are_duplicates(self) -> None:
        rewordings = {
            "P25": "zsh does not word-split an unquoted variable and expands unquoted globs: quote each glob and loop with `while IFS= read -r`.",
            "P26": "When a later step must not run after a failure, chain the commands with `&&`, and check what landed with `git show --stat` before you describe it.",
            "C1": "GitHub never blocks a merge without protected branches, so the merge guard itself reads every check row and classifies `fail` and `cancel` as RED; never `gh pr merge --auto`. Once protected branches with required checks are on they are the boundary, and the guard stays in front.",
        }
        for rid, text in rewordings.items():
            v, near = lc.classify(text, self.entries)
            self.assertEqual((v, near[0]["id"]), ("duplicate", rid), text)

    def test_two_real_rows_sharing_topic_words_are_not_duplicates(self) -> None:
        by_id = {e.id: e for e in self.entries}
        # B3 and D5 both say "run the route tests under CI's database config with zero skips".
        v, _ = lc.classify(by_id["D5"].text, [by_id["B3"]])
        self.assertNotEqual(v, "duplicate")


class ShapeTests(unittest.TestCase):
    def shape(self, text: str) -> tuple[int, str]:
        r = run("shape", "--text", text)
        return r.returncode, r.stdout + r.stderr

    def test_clean_lines_pass(self) -> None:
        for text in ["Pin every `uses:` to a 40-character commit SHA with a `# vX` comment.",
                     "Read `plan_sync/LESSONS.md` and `.github/workflows/ci.yml`; `next.config.ts` runs on every build.",
                     "A tag filter's 'does not equal' may pass when the tag is absent (for example on `*.vendor.app` hosts).",
                     "Use `t@example.invalid` as the fixture identity; see https://docs.github.com/en/actions for the rule.",
                     "Set GUARD_PR_MAX_FILES and enablePullRequestAutoMerge stays denied; sha 0123456789abcdef0123456789abcdef01234567."]:
            rc, out = self.shape(text)
            self.assertEqual(rc, 0, f"{text}: {out}")

    def test_every_shipped_row_passes(self) -> None:
        bad = []
        for e in lc.parse_lessons(LESSONS):
            hits = lc.shape_findings(e.text)
            if hits:
                bad.append((e.id, hits))
        self.assertEqual(bad, [])

    def test_hostname_and_private_url(self) -> None:
        for text, cls in [("The API lives at api.internal-corp.net behind the VPN.", "hostname"),
                          ("See https://dashboard.vendor.com/org/acme/settings for the toggle.", "url"),
                          ("The database answers on 10.0.3.7 only.", "ip address")]:
            rc, out = self.shape(text)
            self.assertEqual(rc, 1, text)
            self.assertIn(cls, out)

    def test_account_and_org_ids(self) -> None:
        for text in ["The org " + "org-" + "calm-river-" + "12345678" + " owns the project.",
                     "AWS account 123456789012 holds the bucket.",
                     "Project id 3f2b8c1e-9a4d-4c6b-8e2f-0a1b2c3d4e5f is the one.",
                     "The connected account " + "acct_" + "1AbCdEfGhIjK" + " pays out."]:
            rc, out = self.shape(text)
            self.assertEqual(rc, 1, text)
            self.assertIn("account or org id", out)

    def test_connection_string_never_echoes_the_password(self) -> None:
        secret_pw = "Sup3rS" + "ecretPw"
        rc, out = self.shape("Use postgres" + "ql://app:" + secret_pw + "@db.host.example/app for the probe.")
        self.assertEqual(rc, 1)
        self.assertIn("connection string", out)
        self.assertNotIn(secret_pw, out)

    def test_email_address(self) -> None:
        rc, out = self.shape("Alerts go to ops-team" + "@" + "acme-corp.io now.")
        self.assertEqual(rc, 1)
        self.assertIn("email address", out)
        self.assertNotIn("ops-team" + "@", out)

    def test_secret_tokens_are_named_never_echoed(self) -> None:
        tokens = ["gh" + "p_" + "A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8",
                  "AK" + "IA" + "ABCDEFGHIJKLMNOP",
                  "sk-" + "live-" + "Zx9Yw8Vu7Ts6Rq5Po4Nm3Lk2",
                  "eyJ" + "hbGciOiJIUzI1NiJ9" + ".eyJ" + "zdWIiOiIxMjM0NTY3ODkwIn0" + ".Sfl" + "KxwRJSMeKKF2QT4fwpMeJf36POk6yJV",
                  "Q2x" + "hdWRlIGlzIGEgc2VjcmV0IHZhbHVl" + "X9z8Y7"]
        for tok in tokens:
            rc, out = self.shape(f"The key {tok} leaked once.")
            self.assertEqual(rc, 1, tok)
            self.assertIn("secret-looking token", out)
            self.assertNotIn(tok, out)

    def test_private_key_block(self) -> None:
        rc, out = self.shape("-----BEGIN " + "RSA PRIVATE" + " KEY----- was pasted.")
        self.assertEqual(rc, 1)
        self.assertIn("secret-looking token", out)

    def test_usage(self) -> None:
        self.assertEqual(run("shape").returncode, 2)


class SweepTests(Tmp):
    def setUp(self) -> None:
        super().setUp()
        self.lessons = self.write("devbrain/LESSONS.md", CORPUS)

    def sweep(self, *args: str) -> tuple[int, str, dict]:
        out_json = self.dir / "out.json"
        r = run("sweep", "--lessons", str(self.lessons), "--json", str(out_json), *args)
        data = json.loads(out_json.read_text(encoding="utf-8")) if out_json.exists() else {}
        return r.returncode, r.stdout + r.stderr, data

    def test_missing_project_file_is_clean(self) -> None:
        rc, out, data = self.sweep("--project-lessons", str(self.dir / "plan_sync" / "LESSONS.md"))
        self.assertEqual(rc, 0, out)
        self.assertIn("no project lessons file", out)
        self.assertEqual(data["missed"], [])

    def test_reports_only_the_lessons_neither_in_dev_brain_nor_in_an_open_pr(self) -> None:
        proj = self.write("plan_sync/LESSONS.md",
                          "| # | Lesson | Source | What prevents it now |\n|---|---|---|---|\n"
                          "| P1 | Document before implementing: the story doc lands before any code. | app | x |\n"
                          "| P2 | Quote every glob in zsh scripts and iterate with while read. | app | x |\n"
                          "| P3 | Rotate every secret a breached hosting platform held, on every platform that shares it. | app | x |\n"
                          "| P4 | Project-only rule about our tutor. <!-- dev-brain:skip project-only --> | app | x |\n")
        prs = self.write("prs.json", json.dumps([{"number": 40, "title": "docs(lessons): zsh",
                                                   "body": "## Lesson\nQuote every glob in zsh scripts and iterate with while read.\n"}]))
        rc, out, data = self.sweep("--project-lessons", str(proj), "--open-prs-json", str(prs))
        self.assertEqual(rc, 1, out)
        self.assertEqual([m["line"] for m in data["missed"]], [5])
        self.assertEqual(data["missed"][0]["path"], str(proj))
        self.assertEqual([p["id"] for p in data["in_dev_brain"]], ["P1"])
        self.assertEqual([p["pr"] for p in data["in_open_pr"]], [40])
        self.assertIn(f"{proj}:5", out)
        self.assertIn("/dev-brain:promote-lesson", out)

    def test_nothing_missed_is_exit_0(self) -> None:
        proj = self.write("plan_sync/LESSONS.md", "- Document before implementing: the story doc lands before any code.\n")
        rc, out, data = self.sweep("--project-lessons", str(proj))
        self.assertEqual(rc, 0, out)
        self.assertEqual(data["missed"], [])

    def test_errors_fail_closed(self) -> None:
        proj = self.write("plan_sync/LESSONS.md", "- A lesson line here.\n")
        bad = self.write("prs.json", '{"message": "API rate limit exceeded"}')
        self.assertEqual(self.sweep("--project-lessons", str(proj), "--open-prs-json", str(bad))[0], 2)
        self.lessons.write_text("# no rows\n", encoding="utf-8")
        self.assertEqual(self.sweep("--project-lessons", str(proj))[0], 2)


class AppendTests(Tmp):
    def test_appends_one_row_to_the_section_with_the_next_unused_id(self) -> None:
        p = self.write("L.md", CORPUS)
        before = p.read_text(encoding="utf-8").splitlines()
        r = run("append", "--lessons", str(p), "--prefix", "L", "--lesson", "Pin the model and seed.",
                "--origin", "app, 2026-12-03, plan_sync/LESSONS.md:12", "--prevents", "doctrine")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip(), "L11")   # L10 is named in the prose: never reused
        after = p.read_text(encoding="utf-8").splitlines()
        self.assertEqual(len(after), len(before) + 1)
        i = after.index("| L11 | Pin the model and seed. | app, 2026-12-03, plan_sync/LESSONS.md:12 | doctrine |")
        self.assertEqual(after[i - 1].split(" | ")[0], "| L9")
        self.assertEqual(after[:i] + after[i + 1:], before)

    def test_bare_pipe_is_escaped_and_unknown_prefix_refused(self) -> None:
        p = self.write("L.md", CORPUS)
        r = run("append", "--lessons", str(p), "--prefix", "C", "--lesson", "a|b and `x|y`",
                "--origin", "o", "--prevents", "doctrine")
        self.assertEqual(r.stdout.strip(), "C2")
        self.assertIn("| C2 | a\\|b and `x|y` | o | doctrine |", p.read_text(encoding="utf-8"))
        self.assertEqual(run("append", "--lessons", str(p), "--prefix", "Z", "--lesson", "x",
                             "--origin", "o", "--prevents", "d").returncode, 2)
        self.assertEqual(run("append", "--lessons", str(p), "--prefix", "C", "--lesson", "two\nlines",
                             "--origin", "o", "--prevents", "d").returncode, 2)


class AppendFromFilesTests(Tmp):
    def test_lesson_and_prevents_from_files(self) -> None:
        p = self.write("L.md", CORPUS)
        lf = self.write("lesson.txt", "Never `cat .env`; `gh pr merge` text stays in a file.\n")
        pf = self.write("prevents.txt", "doctrine\n")
        r = run("append", "--lessons", str(p), "--prefix", "P", "--lesson-file", str(lf),
                "--origin", "app, 2026-12-03", "--prevents-file", str(pf))
        self.assertEqual((r.returncode, r.stdout.strip()), (0, "P3"), r.stderr)
        self.assertIn("| P3 | Never `cat .env`; `gh pr merge` text stays in a file. | app, 2026-12-03 | doctrine |",
                      p.read_text(encoding="utf-8"))


DIFF = """diff --git a/plan_sync/LESSONS.md b/plan_sync/LESSONS.md
index 1111111..2222222 100644
--- a/plan_sync/LESSONS.md
+++ b/plan_sync/LESSONS.md
@@ -3,0 +4,2 @@ | # | Lesson |
+| P7 | Quote every glob in zsh scripts. | app, 2026-12-01 | doctrine |
+
@@ -10 +12,3 @@
-- old bullet
+- (2026-12-02, #41) Rotate every shared secret on every platform.
+  continued line.
+- Project rule. <!-- dev-brain:skip project-only -->
@@ -20,0 +25 @@
+|---|---|---|---|
"""


class AddedLinesTests(Tmp):
    def test_added_lesson_lines_with_their_new_line_numbers(self) -> None:
        d = self.write("pr.diff", DIFF)
        r = run("added-lines", "--diff-file", str(d))
        self.assertEqual(r.returncode, 0, r.stderr)
        got = json.loads(r.stdout)
        self.assertEqual([(g["path"], g["line"]) for g in got], [("plan_sync/LESSONS.md", 4), ("plan_sync/LESSONS.md", 12)])
        self.assertEqual(got[1]["text"], "(2026-12-02, #41) Rotate every shared secret on every platform. continued line.")

    def test_only_the_named_path(self) -> None:
        d = self.write("pr.diff", DIFF.replace("plan_sync/LESSONS.md", "CLAUDE.md"))
        r = run("added-lines", "--diff-file", str(d), "--path", "plan_sync/LESSONS.md")
        self.assertEqual((r.returncode, json.loads(r.stdout)), (0, []))

    def test_not_a_diff_fails_closed(self) -> None:
        d = self.write("pr.diff", '{"message": "Not Found"}')
        self.assertEqual(run("added-lines", "--diff-file", str(d)).returncode, 2)
        self.assertEqual(run("added-lines", "--diff-file", str(self.dir / "none")).returncode, 2)


if __name__ == "__main__":
    unittest.main()
