"""Tests for scripts/review_class.py: the per-PR review class (A to D) of
`.claude/rules/merge-gates.md` "Per-PR review classes", decided mechanically.

Run from the plugin root: python3 -m unittest discover -s scripts/tests

The project's patterns are the hook tests' fixture guard.conf (a copy of
hooks/guard.conf.example) and the template's locked-core.yml; the allow and deny
lists are the ones commands/autopilot.md Phase 2e builds (the deny list is read
from that file, so these cases follow it; the allow list is the one the fixture
configuration derives, pinned in scripts/ci/tests/autopilot-pins.sh).
"""

from __future__ import annotations

import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
PLUGIN = SCRIPTS.parent
TOOL = SCRIPTS / "review_class.py"
FIXTURE_CONF = PLUGIN / "hooks" / "tests" / "fixtures" / "guard.conf"
LOCKED_CORE = PLUGIN / "template" / ".github" / "workflows" / "locked-core.yml"
AUTOPILOT = PLUGIN / "commands" / "autopilot.md"

# The allow list Phase 2e derives for the fixture's two components and two plans
# (EXPECTED_ALLOW in scripts/ci/tests/autopilot-pins.sh).
ALLOW = ("^((backend/apps/python-api|frontend/app)/tests/[^[:space:]]+|"
         "(backend/backend_plan|frontend/frontend_plan)/(stories|bugs|epics)/[^/[:space:]]+\\.md|"
         "(backend/backend_plan|frontend/frontend_plan)/plan\\.json|plan_sync/reviews/batch-[^/[:space:]]+\\.md)$")


def live_deny() -> str:
    m = re.search(r"^   DENY_RE='(.*)'$", AUTOPILOT.read_text(encoding="utf-8"), re.M)
    assert m, "no DENY_RE line in commands/autopilot.md"
    return m.group(1)


DENY = live_deny()


def numstat(rows) -> str:
    return "".join(f"{a}\t{d}\t{p}\n" for a, d, p in rows)


class Classify(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="review-class."))

    def tearDown(self):
        subprocess.run(["rm", "-rf", str(self.tmp)], check=False)

    def run_tool(self, files=None, rows=None, conf=FIXTURE_CONF, locked=LOCKED_CORE, extra=(),
                 allow=ALLOW, deny=DENY, files_text=None):
        args = [sys.executable, "-I", str(TOOL), "classify", "--allow-re", allow, "--deny-re", deny,
                "--guard-conf", str(conf), "--locked-core", str(locked)]
        if files_text is None and files is not None:
            files_text = "".join(p + "\n" for p in files)
        if files_text is not None:
            fl = self.tmp / "files.txt"
            fl.write_bytes(files_text.encode("utf-8"))
            args += ["--files", str(fl)]
        if rows is not None:
            ns = self.tmp / "numstat.txt"
            ns.write_bytes(numstat(rows).encode("utf-8"))
            args += ["--numstat", str(ns)]
        args += list(extra)
        p = subprocess.run(args, capture_output=True, text=True, stdin=subprocess.DEVNULL)
        cls = re.findall(r"^CLASS: ([ABCD])$", p.stdout, re.M)
        return p.returncode, (cls[-1] if cls else None), p.stdout + p.stderr

    def expect(self, want, files, rows=None, ok=True, **kw):
        rc, cls, out = self.run_tool(files, rows, **kw)
        self.assertEqual(cls, want, out)
        if ok:
            self.assertEqual(rc, 0, out)
        else:
            self.assertNotEqual(rc, 0, out)
        return out

    def counted(self, files, n=1):
        return [(n, 0, p) for p in files]

    # --- class A: routine allow-list docs ---
    def test_docs_only_is_a(self):
        f = ["backend/backend_plan/stories/story-1-1-x.md", "frontend/frontend_plan/plan.json",
             "plan_sync/reviews/batch-2026-12-03.md", "frontend/frontend_plan/epics/epic-2-y.md"]
        self.expect("A", f, self.counted(f))

    def test_docs_only_without_numstat_is_a(self):
        self.expect("A", ["backend/backend_plan/bugs/bug-3-z.md"])

    # --- class B: tests only ---
    def test_tests_only_is_b(self):
        f = ["backend/apps/python-api/tests/test_x.py", "frontend/app/components/Card.test.tsx"]
        self.expect("B", f, self.counted(f, 100))

    def test_b_ceiling_400_lines(self):
        # F-3: a class-B PR (not Dependabot) of 400 or more changed lines in non-A paths is D;
        # a test-path ERE can match app code (lib/tests/impl.ts), so volume never hides there.
        f = ["backend/apps/python-api/tests/test_x.py", "frontend/app/lib/tests/impl.ts"]
        self.expect("B", f, [(199, 0, f[0]), (200, 0, f[1])])
        self.expect("D", f, [(200, 0, f[0]), (200, 0, f[1])])
        self.expect("D", [f[1]], [(5000, 0, f[1])])

    def test_b_docs_lines_do_not_count(self):
        f = ["backend/apps/python-api/tests/test_x.py", "backend/backend_plan/stories/story-1-1-x.md"]
        self.expect("B", f, [(399, 0, f[0]), (900, 0, f[1])])

    def test_b_without_numstat_is_d(self):
        self.expect("D", ["backend/apps/python-api/tests/test_x.py"], None, ok=False)

    def test_tests_and_docs_is_b(self):
        f = ["backend/apps/python-api/tests/test_x.py", "backend/backend_plan/stories/story-1-1-x.md"]
        self.expect("B", f, self.counted(f))

    def test_test_path_with_spaces_and_non_ascii_is_b(self):
        f = ["frontend/app/tests/my test.py", "frontend/app/tests/café_test.py"]
        self.expect("B", f, self.counted(f))

    # --- class C: app code under 400 changed lines outside tests ---
    def test_app_code_under_400_is_c(self):
        f = ["frontend/app/lib/format.ts", "frontend/app/tests/format.test.ts"]
        self.expect("C", f, [(100, 20, f[0]), (200, 0, f[1])])

    def test_test_lines_count_toward_c(self):
        # F-3: with non-test code in the PR, test lines count toward the 400.
        f = ["frontend/app/lib/format.ts", "frontend/app/tests/format.test.ts"]
        self.expect("C", f, [(10, 0, f[0]), (389, 0, f[1])])
        self.expect("D", f, [(10, 0, f[0]), (390, 0, f[1])])

    def test_399_lines_is_c(self):
        f = ["backend/apps/python-api/app/scoring/x.py", "frontend/app/lib/y.ts"]
        self.expect("C", f, [(300, 0, f[0]), (50, 49, f[1])])

    def test_400_lines_is_d(self):
        f = ["backend/apps/python-api/app/scoring/x.py", "frontend/app/lib/y.ts"]
        out = self.expect("D", f, [(300, 0, f[0]), (50, 50, f[1])])
        self.assertIn("400", out)

    def test_docs_lines_count_toward_400(self):
        f = ["frontend/app/lib/y.ts", "backend/backend_plan/stories/story-1-1-x.md"]
        self.expect("D", f, [(10, 0, f[0]), (390, 0, f[1])])

    def test_app_code_with_spaces_is_c(self):
        f = ["frontend/app/components/My Card.tsx"]
        self.expect("C", f, self.counted(f))

    def test_non_ascii_app_code_is_d(self):
        # F-5: a non-ASCII path outside docs and tests (a Unicode look-alike) is D.
        for p in ["frontend/app/lib/résumé.ts", "frontend/app/lib/аuth.ts"]:
            with self.subTest(p=p):
                out = self.expect("D", [p], self.counted([p]))
                self.assertIn("non-ASCII", out)

    def test_non_ascii_doc_stays_a(self):
        self.expect("A", ["frontend/frontend_plan/stories/café.md"])

    def test_case_variant_of_a_locked_path_is_d(self):
        # F-5: matches a locked or guard pattern case-insensitively but not case-sensitively.
        for p in ["frontend/app/prisma/Schema.prisma", "backend/apps/python-api/app/Models/user.py",
                  "frontend/app/Package.json", "frontend/app/tests/E2E/a.spec.ts"]:
            with self.subTest(p=p):
                out = self.expect("D", [p], self.counted([p]))
                self.assertIn("case variant", out)

    # --- F-2: dependency files (GUARD_STOP_<name>_DEPS_ERE) are D, except in an accepted Dependabot PR ---
    DEPS = ["frontend/app/package.json", "frontend/app/pnpm-lock.yaml", "pnpm-lock.yaml",
            "backend/apps/python-api/pyproject.toml", "backend/apps/python-api/uv.lock"]

    def test_dependency_files_are_d(self):
        for p in self.DEPS:
            with self.subTest(p=p):
                out = self.expect("D", [p], self.counted([p]))
                self.assertIn("DEPS_ERE", out)

    def test_dependency_files_in_an_accepted_dependabot_pr_are_b(self):
        ok = f"AUTO-MERGE OK for #7 at {'a' * 40}; x\n"
        for p in self.DEPS:
            with self.subTest(p=p):
                self.expect("B", [p], self.counted([p], 900), extra=self.dependabot(ok))

    # --- gate review N1: a well-known dependency manifest or lockfile at any depth is D even when the
    # project's GUARD_STOP_<name>_DEPS_ERE does not list it (a nested package.json, a requirements.txt) ---
    UNLISTED_DEPS = ["frontend/app/packages/ui/package.json", "frontend/app/package-lock.json",
                     "frontend/app/yarn.lock", "frontend/app/x/pnpm-lock.yaml",
                     "backend/apps/python-api/requirements.txt", "backend/apps/python-api/requirements-dev.txt",
                     "backend/apps/python-api/sub/pyproject.toml", "backend/apps/python-api/x/uv.lock",
                     "backend/apps/python-api/poetry.lock", "backend/apps/python-api/Pipfile",
                     "backend/apps/python-api/Pipfile.lock", "frontend/app/tools/go.mod", "frontend/app/tools/go.sum",
                     "frontend/app/native/Cargo.toml", "frontend/app/native/Cargo.lock", "frontend/app/Gemfile",
                     "frontend/app/a/b/c/Gemfile.lock", "frontend/app/tests/fixtures/package.json",
                     "frontend/app/sub/Package.JSON", "requirements.txt", "tools/go.mod"]

    def test_unlisted_dependency_manifests_are_d(self):
        for p in self.UNLISTED_DEPS:
            with self.subTest(p=p):
                out = self.expect("D", [p], self.counted([p]))
                self.assertTrue("dependency" in out, out)

    def test_unlisted_dependency_manifest_among_tests_is_d(self):
        f = ["frontend/app/tests/a.test.ts", "frontend/app/tests/fixtures/package.json"]
        self.expect("D", f, self.counted(f))

    def test_unlisted_dependency_manifests_in_an_accepted_dependabot_pr_are_b(self):
        # The same class a DEPS_ERE file gets with the verdict: never higher, never lower.
        ok = f"AUTO-MERGE OK for #7 at {'a' * 40}; x\n"
        for p in ["frontend/app/packages/ui/package.json", "backend/apps/python-api/requirements.txt"]:
            with self.subTest(p=p):
                self.expect("B", [p], self.counted([p], 900), extra=self.dependabot(ok))

    def test_more_manifest_names_are_d(self):
        # Review round 2: Python setup files and constraints, npm-shrinkwrap, bun, the pnpm
        # workspace and composer.
        for p in ["backend/apps/python-api/setup.py", "backend/apps/python-api/setup.cfg",
                  "frontend/app/npm-shrinkwrap.json", "frontend/app/bun.lock", "frontend/app/x/bun.lockb",
                  "frontend/app/pnpm-workspace.yaml", "backend/apps/python-api/constraints.txt",
                  "backend/apps/python-api/constraints-dev.txt", "frontend/app/php/composer.json",
                  "frontend/app/php/composer.lock", "pnpm-workspace.yaml", "setup.py"]:
            with self.subTest(p=p):
                out = self.expect("D", [p], self.counted([p]))
                self.assertTrue("dependency" in out, out)
        for p in ["backend/apps/python-api/app/setup.py.txt", "backend/apps/python-api/app/constraints.py",
                  "frontend/app/lib/composer.json.ts", "backend/apps/python-api/app/my_setup.py"]:
            with self.subTest(p=p):
                self.expect("C", [p], self.counted([p]))

    def test_names_that_only_contain_a_manifest_name_are_not_dependency_files(self):
        for p in ["frontend/app/lib/package.json.ts", "frontend/app/lib/mypackage.json",
                  "backend/apps/python-api/app/requirements.py", "frontend/app/lib/go.model.ts"]:
            with self.subTest(p=p):
                self.expect("C", [p], self.counted([p]))

    def test_dockerfile_and_migrations_follow_the_project_patterns(self):
        # No new word list: in a component directory they are C unless the project's locked paths
        # or DENY_RE cover them (the fixture covers neither); at the root they fit no class (D).
        for p in ["frontend/app/Dockerfile", "backend/apps/python-api/alembic/versions/0001_init.py",
                  "frontend/app/prisma/migrations/2026_x/migration.sql"]:
            with self.subTest(p=p):
                self.expect("C", [p], self.counted([p]))
                ok = f"AUTO-MERGE OK for #7 at {'a' * 40}; x\n"
                self.expect("B", [p], self.counted([p]), extra=self.dependabot(ok))
        self.expect("D", ["Dockerfile"], self.counted(["Dockerfile"]))

    # --- F-4: LOCKED_RE from assignments on non-comment lines; two distinct values fail closed ---
    def locked_core(self, body):
        wf = self.tmp / "locked-core.yml"
        wf.write_text(body, encoding="utf-8")
        return wf

    def test_commented_locked_re_is_ignored(self):
        wf = self.locked_core("    # LOCKED_RE='^never$'\n          LOCKED_RE='^\\.github/workflows/|^scripts/ci/'\n")
        self.expect("D", ["scripts/ci/x.sh"], self.counted(["scripts/ci/x.sh"]), locked=wf)

    def test_only_a_commented_locked_re_is_d(self):
        wf = self.locked_core("    # LOCKED_RE='^scripts/ci/'\n")
        self.expect("D", ["backend/backend_plan/plan.json"], locked=wf, ok=False)

    def test_two_distinct_locked_re_values_are_d(self):
        wf = self.locked_core("  LOCKED_RE='^a/'\n  LOCKED_RE='^b/'\n")
        self.expect("D", ["backend/backend_plan/plan.json"], locked=wf, ok=False)
        wf = self.locked_core("  LOCKED_RE='^scripts/ci/'\n  LOCKED_RE='^scripts/ci/'\n")
        self.expect("A", ["backend/backend_plan/plan.json"], locked=wf)

    def test_text_after_the_closing_quote_of_locked_re_is_d(self):
        """The same rule as hooks/lib/guard.sh guard_rule_paths_ere: only spaces or a ` #comment` may follow."""
        for line in ("LOCKED_RE='^a$'\"x\"", "LOCKED_RE='^a$'; LOCKED_RE='^b$'", "LOCKED_RE='^a$'#x",
                     "LOCKED_RE='^a$' && true", "LOCKED_RE='^a$' \\"):
            with self.subTest(line=line):
                wf = self.locked_core(f"          {line}\n")
                self.expect("D", ["backend/backend_plan/plan.json"], locked=wf, ok=False)
        wf = self.locked_core("          LOCKED_RE='^scripts/ci/'   # the locked paths\n")
        self.expect("A", ["backend/backend_plan/plan.json"], locked=wf)

    def test_app_code_without_numstat_is_d(self):
        self.expect("D", ["frontend/app/lib/format.ts"], None, ok=False)

    # --- class D: locked, security and guard paths, pin bumps ---
    def test_one_locked_path_among_docs_is_d(self):
        f = ["backend/backend_plan/stories/story-1-1-x.md", "backend/apps/python-api/app/models/item.py"]
        out = self.expect("D", f, self.counted(f))
        self.assertIn("backend/apps/python-api/app/models/item.py", out)

    def test_class_d_paths(self):
        for p in [".github/workflows/ci.yml", ".github/scripts/detect-changes.sh", ".claude/hooks/x.sh",
                  ".husky/pre-commit", "CLAUDE.md", "frontend/CLAUDE.md", "frontend/app/lib/auth.ts",
                  "frontend/app/app/api/checkout/route.ts", "frontend/app/lib/Payment.ts",
                  "frontend/app/prisma/schema.prisma", "scripts/ci/x.sh", "frontend/app/tests/e2e/a.spec.ts",
                  "frontend/app/playwright.config.ts", "scripts/release/release.config.json",
                  "backend/apps/python-api/tests/test_auth.py"]:
            with self.subTest(p=p):
                self.expect("D", [p], self.counted([p]))

    def test_pin_bump_is_d(self):
        for p in [".claude/settings.json", ".claude/guard.conf"]:
            with self.subTest(p=p):
                out = self.expect("D", [p, "backend/backend_plan/plan.json"], self.counted([p, "backend/backend_plan/plan.json"]))
                self.assertIn(p, out)

    def test_unlisted_path_is_d(self):
        for p in ["README.md", "tools/x.txt", "plan_sync/LESSONS.md", "plan_sync/reviews/release-12.md",
                  "frontend/frontend_plan/stories/my story.md", "other/component/tests/x.py"]:
            with self.subTest(p=p):
                out = self.expect("D", [p], self.counted([p]))
                self.assertIn("fits no class", out)

    def test_rename_from_locked_to_unlocked_is_d(self):
        f = ["backend/apps/python-api/app/item.py", "backend/apps/python-api/app/models/item.py"]
        self.expect("D", f, [(0, 0, f[0]), (0, 0, f[1])])

    def test_highest_class_wins(self):
        f = ["backend/backend_plan/plan.json", "backend/apps/python-api/tests/test_x.py",
             "frontend/app/lib/x.ts", ".github/workflows/ci.yml"]
        self.expect("D", f, self.counted(f))

    # --- fail closed: every failure is class D with a non-zero exit ---
    def test_missing_file_list_is_d(self):
        rc, cls, out = self.run_tool(extra=["--files", str(self.tmp / "nope.txt")])
        self.assertEqual(cls, "D", out)
        self.assertNotEqual(rc, 0, out)

    def test_empty_list_is_d(self):
        for text in ["", "\n", "\n\n"]:
            with self.subTest(text=text):
                self.expect("D", None, ok=False, files_text=text)

    def test_empty_stdin_is_d(self):
        p = subprocess.run([sys.executable, "-I", str(TOOL), "classify", "--allow-re", ALLOW, "--deny-re", DENY,
                            "--guard-conf", str(FIXTURE_CONF), "--locked-core", str(LOCKED_CORE)],
                           input="", capture_output=True, text=True)
        self.assertIn("CLASS: D", p.stdout)
        self.assertNotEqual(p.returncode, 0)

    def test_list_on_stdin(self):
        p = subprocess.run([sys.executable, "-I", str(TOOL), "classify", "--allow-re", ALLOW, "--deny-re", DENY,
                            "--guard-conf", str(FIXTURE_CONF), "--locked-core", str(LOCKED_CORE)],
                           input="backend/backend_plan/plan.json\n", capture_output=True, text=True)
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        self.assertIn("CLASS: A", p.stdout)

    def test_invalid_ere_in_guard_conf_is_d(self):
        conf = self.tmp / "guard.conf"
        conf.write_text(FIXTURE_CONF.read_text(encoding="utf-8")
                        + "GUARD_LOCKED_PATHS_ERE='frontend/app/(unclosed'\n", encoding="utf-8")
        self.expect("D", ["backend/backend_plan/plan.json"], conf=conf, ok=False)

    def test_invalid_allow_or_deny_ere_is_d(self):
        self.expect("D", ["backend/backend_plan/plan.json"], allow="^(x", ok=False)
        self.expect("D", ["backend/backend_plan/plan.json"], deny="(x", ok=False)
        self.expect("D", ["backend/backend_plan/plan.json"], deny="", ok=False)

    def test_missing_guard_conf_is_d(self):
        self.expect("D", ["backend/backend_plan/plan.json"], conf=self.tmp / "none.conf", ok=False)

    def test_unusable_guard_conf_is_d(self):
        # Gate review N2: a guard.conf that names no component directory (empty, comments only, a failed
        # `git show` that left an empty file, or only other keys) is no project configuration: every
        # path is D, even an allow-list doc, with a message that says so.
        conf = self.tmp / "guard.conf"
        for text in ["", "\n", "# a comment only\n",
                     "GUARD_LOCKED_PATHS_ERE='^x/'\nGUARD_TEST_PATH_ERE='(^|/)tests/'\n",
                     "GUARD_STOP_COMPONENT=frontend\n",
                     "GUARD_STOP_COMPONENT=frontend\nGUARD_STOP_frontend_DIR=''\n",
                     "GUARD_STOP_frontend_DIR=frontend/app\n"]:
            with self.subTest(text=text):
                conf.write_text(text, encoding="utf-8")
                out = self.expect("D", ["backend/backend_plan/plan.json"], conf=conf, ok=False)
                self.assertIn("configuration is missing", out)

    def test_one_component_is_a_usable_guard_conf(self):
        conf = self.tmp / "guard.conf"
        conf.write_text("GUARD_STOP_COMPONENT=frontend\nGUARD_STOP_frontend_DIR=frontend/app\n", encoding="utf-8")
        self.expect("A", ["backend/backend_plan/plan.json"], conf=conf)
        self.expect("C", ["frontend/app/lib/x.ts"], self.counted(["frontend/app/lib/x.ts"]), conf=conf)

    def test_unreadable_locked_re_is_d(self):
        wf = self.tmp / "locked-core.yml"
        wf.write_text("name: Locked Core\n", encoding="utf-8")
        self.expect("D", ["backend/backend_plan/plan.json"], locked=wf, ok=False)
        self.expect("D", ["backend/backend_plan/plan.json"], locked=self.tmp / "none.yml", ok=False)

    def test_binary_in_numstat_is_d(self):
        f = ["frontend/app/tests/fixtures/a.png"]
        self.expect("D", f, [("-", "-", f[0])], ok=False)

    def test_rename_in_numstat_is_d(self):
        f = ["frontend/app/lib/a.ts", "frontend/app/lib/b.ts"]
        self.expect("D", f, [(1, 1, "frontend/app/lib/{a.ts => b.ts}")], ok=False)

    def test_numstat_not_matching_the_list_is_d(self):
        f = ["frontend/app/lib/a.ts", "frontend/app/lib/b.ts"]
        self.expect("D", f, [(1, 1, f[0])], ok=False)
        self.expect("D", f[:1], [(1, 1, f[0]), (1, 1, f[1])], ok=False)

    def test_unparsable_numstat_is_d(self):
        f = ["frontend/app/lib/a.ts"]
        ns = self.tmp / "ns.txt"
        ns.write_text("garbage line\n", encoding="utf-8")
        self.expect("D", f, ok=False, extra=["--numstat", str(ns)])
        self.expect("D", f, ok=False, extra=["--numstat", str(self.tmp / "missing.txt")])

    def test_quoted_numstat_path_is_read(self):
        f = ["frontend/app/tests/café_test.py"]
        ns = self.tmp / "ns.txt"
        ns.write_text('3\t1\t"frontend/app/tests/caf\\303\\251_test.py"\n', encoding="utf-8")
        self.expect("B", f, extra=["--numstat", str(ns)])

    # --- Dependabot: the verdict of scripts/release/dependabot_check.py, never re-derived ---
    def dependabot(self, text):
        v = self.tmp / "dependabot.txt"
        v.write_text(text, encoding="utf-8")
        return ["--dependabot-verdict", str(v), "--pr", "7", "--sha", "a" * 40]

    def test_dependabot_ok_is_b(self):
        f = ["frontend/app/package.json", "frontend/app/pnpm-lock.yaml"]
        ok = f"AUTO-MERGE OK for #7 at {'a' * 40}; merge only through ...\n"
        self.expect("B", f, [(1, 1, f[0]), (900, 900, f[1])], extra=self.dependabot(ok))

    def test_dependabot_other_pr_or_sha_or_refused_is_not_b(self):
        f = ["frontend/app/package.json", "frontend/app/pnpm-lock.yaml"]
        rows = [(1, 1, f[0]), (900, 900, f[1])]
        for text in [f"AUTO-MERGE OK for #8 at {'a' * 40}; x\n", f"AUTO-MERGE OK for #7 at {'b' * 40}; x\n",
                     "REFUSED (merge #7? for the user): not dependabot\n", ""]:
            with self.subTest(text=text):
                self.expect("D", f, rows, extra=self.dependabot(text))

    def test_dependabot_ok_never_lowers_a_d_path(self):
        f = ["frontend/app/package.json", ".github/workflows/ci.yml"]
        ok = f"AUTO-MERGE OK for #7 at {'a' * 40}; x\n"
        self.expect("D", f, self.counted(f), extra=self.dependabot(ok))

    def test_dependabot_verdict_unreadable_is_d(self):
        self.expect("D", ["frontend/app/package.json"], self.counted(["frontend/app/package.json"]), ok=False,
                    extra=["--dependabot-verdict", str(self.tmp / "none.txt"), "--pr", "7", "--sha", "a" * 40])

    # --- one definition: the script carries no allow or deny list of its own ---
    def test_script_has_no_list_of_its_own(self):
        src = TOOL.read_text(encoding="utf-8")
        for word in ["turnstile", "stripe", "coupon", "presign", "plan\\.json", "batch-"]:
            self.assertNotIn(word, src, f"review_class.py carries a path list ({word}); Phase 2e is the one source")


class GuardConfParsing(unittest.TestCase):
    """guard.conf is read with hooks/lib/guard.sh guard_conf_all's rules, never sourced."""

    def bash_all(self, conf: Path, key: str) -> list:
        p = subprocess.run(["bash", "-c", '. "$1/hooks/lib/guard.sh"; GUARD_CONF=$2; guard_conf_all "$3"',
                            "_", str(PLUGIN), str(conf), key], capture_output=True, text=True, check=True)
        return p.stdout.split("\n")[:-1] if p.stdout else []

    def test_same_values_as_guard_conf_all(self):
        sys.path.insert(0, str(SCRIPTS))
        import review_class as rc  # noqa: E402
        tmp = Path(tempfile.mkdtemp(prefix="review-class-conf."))
        conf = tmp / "guard.conf"
        conf.write_text(FIXTURE_CONF.read_text(encoding="utf-8") + "\n".join([
            "  GUARD_X = 'quoted' # comment",
            'GUARD_X="dq"',
            "GUARD_X=bare value   ",
            "GUARD_X='\"both\"'",
            "#GUARD_X=commented",
            "GUARD_XY=other",
            "GUARD_X='it''s'",
        ]) + "\n", encoding="utf-8")
        text = conf.read_text(encoding="utf-8")
        for key in ["GUARD_X", "GUARD_LOCKED_PATHS_ERE", "GUARD_STOP_COMPONENT", "GUARD_APPROVAL_DIRS",
                    "GUARD_TEST_PATH_ERE", "GUARD_EXPECTED_ROW", "GUARD_MISSING"]:
            with self.subTest(key=key):
                self.assertEqual(rc.conf_all(text, key), self.bash_all(conf, key))
        subprocess.run(["rm", "-rf", str(tmp)], check=False)

    def test_conf_paths_come_from_guard_sh(self):
        sys.path.insert(0, str(SCRIPTS))
        import review_class as rc  # noqa: E402
        m = re.search(r"^GUARD_CONF_PATHS_ERE='([^']*)'$", (PLUGIN / "hooks" / "lib" / "guard.sh").read_text(), re.M)
        self.assertEqual(rc.guard_conf_paths_ere(), m.group(1))


class MergeOnly(unittest.TestCase):
    """`merge-only`: a head that only merges the integration branch in cleanly needs no new /code-review."""

    def git(self, *args, check=True):
        return subprocess.run(["git", "-C", str(self.repo), *args], capture_output=True, text=True, check=check,
                              env={**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.invalid",
                                   "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.invalid"}).stdout.strip()

    def commit(self, name, text, msg):
        (self.repo / name).write_text(text, encoding="utf-8")
        self.git("add", name)
        self.git("commit", "-q", "-m", msg)
        return self.git("rev-parse", "HEAD")

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="review-class-git."))
        self.repo = self.tmp / "r"
        self.repo.mkdir()
        self.git("init", "-q", "-b", "staging")
        self.commit("a.txt", "a\n", "base")
        self.git("switch", "-q", "-c", "feat")
        self.reviewed = self.commit("f.txt", "feature\n", "feature")
        self.git("switch", "-q", "staging")
        self.staging = self.commit("s.txt", "staging\n", "staging moves")
        self.git("switch", "-q", "feat")

    def tearDown(self):
        subprocess.run(["rm", "-rf", str(self.tmp)], check=False)

    def run_tool(self, head, reviewed=None, base="staging"):
        p = subprocess.run([sys.executable, "-I", str(TOOL), "merge-only", "--repo", str(self.repo),
                            "--reviewed", reviewed or self.reviewed, "--head", head, "--base", base],
                           capture_output=True, text=True)
        return p.returncode, p.stdout + p.stderr

    def test_clean_merge_of_staging_is_merge_only(self):
        self.git("merge", "-q", "--no-ff", "--no-edit", "staging")
        rc, out = self.run_tool(self.git("rev-parse", "HEAD"))
        self.assertEqual(rc, 0, out)
        self.assertIn("MERGE-ONLY: yes", out)

    def test_merge_with_an_edit_is_not(self):
        self.git("merge", "-q", "--no-ff", "--no-commit", "staging")
        (self.repo / "f.txt").write_text("feature, edited in the merge\n", encoding="utf-8")
        self.git("add", "f.txt")
        self.git("commit", "-q", "--no-edit")
        rc, out = self.run_tool(self.git("rev-parse", "HEAD"))
        self.assertNotEqual(rc, 0, out)
        self.assertIn("MERGE-ONLY: no", out)

    def test_conflict_resolved_by_hand_is_not(self):
        self.git("switch", "-q", "staging")
        self.commit("f.txt", "staging side\n", "staging edits f")
        self.git("switch", "-q", "feat")
        self.git("merge", "-q", "--no-edit", "staging", check=False)
        (self.repo / "f.txt").write_text("resolved\n", encoding="utf-8")
        self.git("add", "f.txt")
        self.git("commit", "-q", "--no-edit")
        rc, out = self.run_tool(self.git("rev-parse", "HEAD"))
        self.assertNotEqual(rc, 0, out)

    def test_plain_commit_is_not(self):
        head = self.commit("g.txt", "more\n", "fix")
        rc, out = self.run_tool(head)
        self.assertNotEqual(rc, 0, out)

    def test_first_parent_not_the_reviewed_head_is_not(self):
        self.commit("g.txt", "more\n", "unreviewed")
        self.git("merge", "-q", "--no-ff", "--no-edit", "staging")
        rc, out = self.run_tool(self.git("rev-parse", "HEAD"))
        self.assertNotEqual(rc, 0, out)

    def test_second_parent_not_on_the_base_is_not(self):
        self.git("switch", "-q", "-c", "other", "staging")
        self.commit("o.txt", "other\n", "other branch")
        self.git("switch", "-q", "feat")
        self.git("merge", "-q", "--no-ff", "--no-edit", "other")
        rc, out = self.run_tool(self.git("rev-parse", "HEAD"))
        self.assertNotEqual(rc, 0, out)

    def test_bad_sha_is_not(self):
        rc, out = self.run_tool("0" * 40)
        self.assertNotEqual(rc, 0, out)
        self.assertIn("MERGE-ONLY: no", out)


class Round(MergeOnly):
    """`round` (F-1): the scope and level of a fix round's /code-review. The level never drops
    within a PR; a higher class, a first round or a rewritten history reviews the whole PR."""

    def round(self, cls, last, reviewed=None, head=None):
        head = head or self.git("rev-parse", "HEAD")
        p = subprocess.run([sys.executable, "-I", str(TOOL), "round", "--repo", str(self.repo), "--class", cls,
                            "--last-class", last, "--reviewed", reviewed or self.reviewed, "--head", head,
                            "--base", "staging"], capture_output=True, text=True)
        out = p.stdout + p.stderr
        get = lambda k: (re.findall(rf"^{k}: (\S+)", p.stdout, re.M) or [None])[-1]  # noqa: E731
        return p.returncode, get("LEVEL"), get("RANGE"), out

    def test_first_round_is_the_whole_pr(self):
        rc, level, rng, out = self.round("C", "none", reviewed="none", head=self.reviewed)
        self.assertEqual((rc, level, rng), (0, "medium", f"staging...{self.reviewed}"), out)

    def test_same_class_reviews_the_delta(self):
        head = self.commit("g.txt", "fix\n", "fix")
        rc, level, rng, out = self.round("C", "C", head=head)
        self.assertEqual((rc, level, rng), (0, "medium", f"{self.reviewed}..{head}"), out)

    def test_higher_class_reviews_the_whole_pr_at_the_new_level(self):
        head = self.commit("g.txt", "fix\n", "fix")
        rc, level, rng, out = self.round("D", "C", head=head)
        self.assertEqual((rc, level, rng), (0, "high", f"staging...{head}"), out)

    def test_lower_class_keeps_the_highest_level(self):
        head = self.commit("g.txt", "fix\n", "fix")
        rc, level, rng, out = self.round("B", "D", head=head)
        self.assertEqual((rc, level, rng), (0, "high", f"{self.reviewed}..{head}"), out)

    def test_rewritten_history_reviews_the_whole_pr(self):
        self.git("reset", "-q", "--hard", "HEAD~1")
        head = self.commit("h.txt", "rewritten\n", "rewritten")
        rc, level, rng, out = self.round("C", "C", head=head)
        self.assertEqual((rc, level, rng), (0, "medium", f"staging...{head}"), out)

    def test_clean_staging_merge_needs_no_code_review(self):
        self.git("merge", "-q", "--no-ff", "--no-edit", "staging")
        rc, level, rng, out = self.round("C", "C")
        self.assertEqual((rc, rng), (0, "none"), out)
        rc, level, rng, out = self.round("D", "C")
        self.assertEqual((rc, level), (0, "high"), out)
        self.assertNotEqual(rng, "none", out)

    def test_class_a_needs_no_code_review(self):
        rc, level, rng, out = self.round("A", "none", reviewed="none", head=self.reviewed)
        self.assertEqual((rc, level), (0, "none"), out)

    # --- gate review N5 and N6: the level is the maximum of every earlier round's class, by default ---
    def round_out(self, *extra, head=None):
        head = head or self.git("rev-parse", "HEAD")
        p = subprocess.run([sys.executable, "-I", str(TOOL), "round", "--repo", str(self.repo), "--head", head,
                            "--base", "staging", *extra], capture_output=True, text=True)
        get = lambda k: (re.findall(rf"^{k}: (\S+)", p.stdout, re.M) or [None])[-1]  # noqa: E731
        return p.returncode, get("LEVEL"), get("RANGE"), get("HIGHEST"), p.stdout + p.stderr

    def test_round_prints_the_highest_class_to_record(self):
        head = self.commit("g.txt", "fix\n", "fix")
        rc, level, rng, top, out = self.round_out("--class", "B", "--last-class", "D", "--reviewed", self.reviewed, head=head)
        self.assertEqual((rc, level, top), (0, "high", "D"), out)
        rc, level, rng, top, out = self.round_out("--class", "C", "--last-class", "none", "--reviewed", "none",
                                                  head=self.reviewed)
        self.assertEqual((rc, level, top), (0, "medium", "C"), out)

    def test_recording_highest_keeps_the_maximum_across_three_rounds(self):
        # Round 1 at D, round 2 at B (recorded HIGHEST D), round 3 at C: still high, still the delta.
        h2 = self.commit("g.txt", "fix\n", "fix 2")
        rc, level, rng, top2, out = self.round_out("--class", "B", "--last-class", "D", "--reviewed", self.reviewed, head=h2)
        self.assertEqual((rc, top2), (0, "D"), out)
        h3 = self.commit("h.txt", "fix\n", "fix 3")
        rc, level, rng, top3, out = self.round_out("--class", "C", "--last-class", top2, "--reviewed", h2, head=h3)
        self.assertEqual((rc, level, rng, top3), (0, "high", f"{h2}..{h3}", "D"), out)

    def test_last_class_may_list_every_earlier_round(self):
        head = self.commit("g.txt", "fix\n", "fix")
        for earlier in ["D B", "B,D", "B D C", " D "]:
            with self.subTest(earlier=earlier):
                rc, level, rng, top, out = self.round_out("--class", "C", "--last-class", earlier,
                                                          "--reviewed", self.reviewed, head=head)
                self.assertEqual((rc, level, rng, top), (0, "high", f"{self.reviewed}..{head}", "D"), out)

    def test_unreadable_earlier_class_fails_toward_the_whole_pr_at_high(self):
        head = self.commit("g.txt", "fix\n", "fix")
        for earlier in ["", "D X", "none D", "d", ",", "DD", "E"]:
            with self.subTest(earlier=earlier):
                rc, level, rng, top, out = self.round_out("--class", "C", "--last-class", earlier,
                                                          "--reviewed", self.reviewed, head=head)
                self.assertNotEqual(rc, 0, out)
                self.assertEqual((level, rng, top), ("high", f"staging...{head}", "D"), out)

    def test_floor_class_only_raises(self):
        # A class read from a PR comment (attacker-writable) is passed as --floor-class: it can raise the
        # level and widen the range, never lower either.
        head = self.commit("g.txt", "fix\n", "fix")
        rc, level, rng, top, out = self.round_out("--class", "B", "--last-class", "none", "--reviewed", "none",
                                                  "--floor-class", "D C", head=head)
        self.assertEqual((rc, level, rng, top), (0, "high", f"staging...{head}", "D"), out)
        rc, level, rng, top, out = self.round_out("--class", "C", "--last-class", "C", "--reviewed", self.reviewed,
                                                  "--floor-class", "D", head=head)
        self.assertEqual((rc, level, rng, top), (0, "high", f"staging...{head}", "D"), out)
        for floor in ["A", "none", "A B"]:
            with self.subTest(floor=floor):
                rc, level, rng, top, out = self.round_out("--class", "D", "--last-class", "D", "--reviewed",
                                                          self.reviewed, "--floor-class", floor, head=head)
                self.assertEqual((rc, level, rng, top), (0, "high", f"{self.reviewed}..{head}", "D"), out)
        rc, level, rng, top, out = self.round_out("--class", "C", "--last-class", "none", "--reviewed", "none",
                                                  "--floor-class", "Q", head=head)
        self.assertNotEqual(rc, 0, out)
        self.assertEqual((level, top), ("high", "D"), out)

    def test_bad_input_fails_toward_the_whole_pr_at_high(self):
        rc, level, rng, out = self.round("X", "C")
        self.assertNotEqual(rc, 0, out)
        self.assertEqual(level, "high", out)
        rc, level, rng, out = self.round("C", "C", head="0" * 40)
        self.assertNotEqual(rc, 0, out)
        self.assertEqual(level, "high", out)


if __name__ == "__main__":
    unittest.main()
