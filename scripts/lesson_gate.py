#!/usr/bin/env python3
"""lesson_gate.py: the Lesson gate's verdict on a pull request into staging.

The workflow .github/workflows/lesson-gate.yml runs this script from main's
checkout (never the PR's). It judges the PR from git OBJECTS bound to the event's
head SHA: the workflow fetches the PR head and staging as objects (nothing from
the PR is checked out or executed) and passes rev-parsed commit SHAs. The script
reads them with `git -C <repo>` plumbing (argument lists, no shell, a fixed
environment, a timeout); the open-PR list is the only other input.

  lesson_gate.py --repo PATH --head SHA --staging SHA --main SHA
                 [--open-prs-json PRS.json --pr-number N] [--rows-out ROWS.txt]

  --repo        a git repository holding the three commits (the workflow's checkout of main).
  --head        the PR head commit (the event's head SHA, verified by the workflow
                against the fetched refs/pull/<n>/head).
  --staging     the staging tip fetched at judge time.
  --main        main's tip.
  --open-prs-json  optional: every open PR into staging as `gh api --paginate --slurp
                repos/{owner}/{repo}/pulls?state=open&base=staging` returns it (a list of
                pages, each a list of pull objects); needs --pr-number, this PR's.
  --rows-out    on a pass that adds text (LESSON-ONLY, RETRACT), the inserted rows one per
                line, then the head commit's message, are written here (the workflow's
                gitleaks scan reads them). Never written on SYNC or on a refusal.

Exit 0 = PASS, 1 = REFUSED (one `REFUSED: <reason>` line per reason), 2 = usage, a
git failure or malformed input (never a pass).

## Rules (the contract)

G. Inputs. --head, --staging and --main are each 40 lowercase hex characters naming a
   commit object in --repo, else exit 2. Every git call runs with an argument list
   (never a shell), GIT_CONFIG_NOSYSTEM=1, GIT_CONFIG_GLOBAL=/dev/null,
   GIT_TERMINAL_PROMPT=0, GIT_NO_REPLACE_OBJECTS=1, `-c core.fsmonitor=false -c
   protocol.file.allow=never` and a timeout; any git failure (a non-zero exit where
   the rule does not define one, a timeout, a missing object) is exit 2, never a pass.
   A malformed --open-prs-json, or more than OPEN_PRS_CAP same-repository lesson PRs
   in it, is exit 2.

SYNC. `git merge-base --is-ancestor <head> <main>` succeeds (head is main's tip or one
   of its ancestors): PASS, and nothing else is checked. (GitHub then merges main's
   commits into staging.)

ONE-COMMIT. Otherwise the PR is exactly one commit on the staging tip: <head> is not
   already on staging, has exactly one parent, and that parent is <staging>. A merge
   commit (two or more parents), a root commit, a parent that is an older staging
   commit ("staging has moved: rebase this branch onto staging (one commit on its
   tip)"), two or more commits over staging, or a parent not on staging at all is
   REFUSED, each with its own message.

MESSAGE. The head commit's message (the text after the commit header, not the
   author or committer name and email, which are not checked or scanned) is UTF-8,
   at most MESSAGE_CAP characters, and holds no control, format or line-separator
   character other than a newline.

TREE. `git diff-tree -r --no-renames --raw <staging> <head>` lists exactly one entry:
   path skills/lessons/LESSONS.md, status M, old and new mode 100644. Any other path
   is REFUSED (a path under checks/drafts/ as "needs the maintainer's review": draft
   checks are code); a mode change, a symlink (120000), a gitlink (160000), an add, a
   delete or a type change is REFUSED. Both blobs are read with `git cat-file`; a
   blob over BLOB_CAP bytes, or a head blob that is not UTF-8, is REFUSED.

Both texts are then split on "\\n" only, so a CR, the final newline and every byte of
every line count. The head is either:

LESSON-ONLY. The parent text with one to MAX_ROWS lines INSERTED and nothing else
   (every parent line appears in the head, in order and byte-identical). Each
   inserted line:
   R1. holds no control, format or line-separator character (Unicode Cc, Cf, Cs,
       Zl, Zp: a CR, a tab, an ANSI escape, U+2028, a bidi override);
   R2. (reserved);
   R3. starts with `|`, ends with an unescaped `|`, and is not a header or separator
       row;
   R4. sits directly after the last row of an existing lessons table of the parent:
       a table with a header row and a separator row, whose
       header's first column is `#` or `Id` and which has a Lesson or Rule column
       (lessons_check.header_columns), not marked `dev-brain:skip`, and whose rows
       all carry an id of one prefix. That
       table must hold the LAST row, in file order, whose first cell has that prefix
       (where lessons_check.append_row appends). Several inserted rows at one place
       are appended in order; a row mid-table, before the separator, after the blank
       line below a table, in prose or in a new section is refused;
   R5. has as many cells as its table's header (lessons_check.split_cells), none empty;
   R6. its id (first cell) is exactly the table's prefix plus
       one more than the highest number of that prefix in the first cell of ANY `|`
       line of the parent, of the rows inserted before it, or of
       lessons_check.RESERVED_IDS; no letter suffix;
   R7. lessons_check.shape_findings finds nothing in it (hostnames, emails, tokens,
       private paths, ...). A refusal names the finding class and lessons_check's
       redacted form; the row itself is never printed;
   R8. its Lesson cell is not a `duplicate` (lessons_check.classify) of a lesson of the
       parent file or of a row inserted before it. `near` passes and is printed as a
       note; a lesson with no words left after normalisation is refused;
   R9. with --open-prs-json: no OTHER open PR with a lower number, whose head is in the
       same repository as its base and on a `lesson/...` branch, holds the same lesson
       (lessons_check.pr_holding), so of two PRs with one lesson the older one wins.
       Fork PRs and other branches are dropped before anything is counted.
   The head must still parse (lessons_check.parse_file: no ParseError).

RETRACT. The parent text with one to MAX_ROWS whole lines REMOVED and nothing else
   changed. Every removed line is a row of a lessons table of the parent (as R4
   recognises tables) whose id (first cell) is NOT
   the first cell of any `|` line of main's skills/lessons/LESSONS.md: only
   candidates, rows that never reached main, can be retracted. The head must still
   parse. The removed ids are printed.

A change that both inserts and removes lines (an edit is both) is REFUSED: one kind
per PR.

Output. Every text that comes from the PR (paths, ids, cells, notes) is printed
through shown(): control, format and line-separator characters become `?`, `::` and
`##[` are broken up (no line can be a workflow command), `%` becomes `%25` (no `%0A`
command escape), a run of three backticks is broken, and long values are cut. A
refused row is never echoed; a passing row's id and the start of its Lesson cell are.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
import unicodedata
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))   # -I drops the script's directory
import lessons_check as lc  # noqa: E402

LESSONS_PATH = "skills/lessons/LESSONS.md"
DRAFTS = "checks/drafts/"
MAX_ROWS = 10
BLOB_CAP = 2 * 1024 * 1024          # bytes of either LESSONS.md blob
MESSAGE_CAP = 2000                  # characters of the head commit's message
OPEN_PRS_CAP = 500                  # same-repository lesson PRs into staging
GIT_TIMEOUT = 30
SHA_RE = re.compile(r"[0-9a-f]{40}")
ROW_ID = re.compile(r"([A-Z]{1,3})(\d+)")


class InputError(Exception):
    """Usage, a git failure or malformed input: exit 2."""


# ── printing ─────────────────────────────────────────────────────────────────
def _unsafe(ch: str) -> bool:
    # plan_lint.py's rule: Cc (C0, DEL, C1), Cf (bidi and other format characters),
    # Cs (a lone surrogate), Zl/Zp (U+2028, U+2029).
    return unicodedata.category(ch) in ("Cc", "Cf", "Cs", "Zl", "Zp")


def shown(value: object, limit: int = 200) -> str:
    """A PR-derived string as printed: one line, no workflow command, no command escape."""
    text = "".join("?" if _unsafe(ch) else ch for ch in str(value))
    text = text.replace("%", "%25")
    while "::" in text or "##[" in text or "```" in text:
        text = text.replace("::", ": :").replace("##[", "# #[").replace("```", "`` `")
    if len(text) > limit:
        text = f"{text[:limit]}... [{len(text) - limit} more characters]"
    return text


# ── git ──────────────────────────────────────────────────────────────────────
class Git:
    """Plumbing on one repository: argument lists, a fixed environment, a timeout."""

    def __init__(self, repo: str) -> None:
        self.repo = repo
        self.env = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull, "GIT_TERMINAL_PROMPT": "0",
            "GIT_NO_REPLACE_OBJECTS": "1", "LC_ALL": "C",
        }

    def run(self, *args: str, ok: tuple[int, ...] = (0,)) -> tuple[int, bytes]:
        cmd = ["git", "-C", self.repo, "-c", "core.fsmonitor=false", "-c", "protocol.file.allow=never", *args]
        try:
            r = subprocess.run(cmd, capture_output=True, env=self.env, timeout=GIT_TIMEOUT, stdin=subprocess.DEVNULL)
        except (OSError, subprocess.TimeoutExpired) as exc:
            raise InputError(f"git {args[0]}: {exc.__class__.__name__}") from exc
        if r.returncode not in ok:
            raise InputError(f"git {args[0]} exited {r.returncode}: "
                             f"{shown(r.stderr.decode('utf-8', 'replace').strip(), 300)}")
        return r.returncode, r.stdout

    def out(self, *args: str) -> bytes:
        return self.run(*args)[1]

    def is_ancestor(self, a: str, b: str) -> bool:
        return self.run("merge-base", "--is-ancestor", a, b, ok=(0, 1))[0] == 0

    def commit_object(self, sha: str, what: str) -> None:
        kind = self.out("cat-file", "-t", sha).decode().strip()
        if kind != "commit":
            raise InputError(f"{what} {sha} is a {shown(kind, 20)}, not a commit")

    def parents(self, sha: str) -> list[str]:
        return self.out("rev-list", "--parents", "-n", "1", sha, "--").decode().split()[1:]

    def blob(self, oid: str) -> bytes | None:
        """The blob's bytes, or None when it is over BLOB_CAP."""
        if int(self.out("cat-file", "-s", oid).decode().strip()) > BLOB_CAP:
            return None
        return self.out("cat-file", "blob", oid)


# ── the parent file's tables ─────────────────────────────────────────────────
class Table:
    def __init__(self, header: int, ncols: int, lessons: bool) -> None:
        self.header = header          # index of the header line
        self.ncols = ncols
        self.lessons = lessons        # a lessons table with an id first column, not skip-marked
        self.rows: list[int] = []     # indices of its rows
        self.prefix: str | None = None


def tables(lines: list[str]) -> list[Table]:
    """The tables of a file split into lines: a `|` header followed by a separator row,
    then every directly following `|` line as a row (lessons_check._parse's shape)."""
    out: list[Table] = []
    cur: Table | None = None
    i = 0
    while i < len(lines):
        line = lines[i]
        if not line.startswith("|"):
            cur = None
            i += 1
            continue
        nxt = lines[i + 1] if i + 1 < len(lines) else ""
        if nxt.startswith("|") and lc.is_separator(lc.split_cells(nxt)):
            cells = lc.split_cells(line)
            prev = next((x for x in reversed(lines[:i]) if x.strip()), "")
            id_col, les = lc.header_columns(cells)
            skip = bool(lc.SKIP_MARK.search(line) or lc.SKIP_MARK.fullmatch(prev.strip()))
            cur = Table(i, len(cells), id_col == 0 and les is not None and not skip)
            out.append(cur)
            i += 2
            continue
        if cur is not None:
            cur.rows.append(i)
        i += 1
    for t in out:
        prefixes = set()
        for r in t.rows:
            m = ROW_ID.fullmatch(lc.split_cells(lines[r])[0])
            prefixes.add(m.group(1) if m else None)
        if len(prefixes) == 1 and None not in prefixes:
            t.prefix = prefixes.pop()
        else:
            t.lessons = False
    return out


def used_numbers(lines: list[str], prefix: str) -> list[int]:
    """lessons_check.append_row's counter: the first cell of every `|` line, and RESERVED_IDS."""
    used = [int(r[len(prefix):]) for r in lc.RESERVED_IDS if re.fullmatch(rf"{prefix}\d+", r)]
    for line in lines:
        if line.startswith("|"):
            m = re.fullmatch(rf"{prefix}(\d+)[a-z]?", lc.split_cells(line)[0])
            if m:
                used.append(int(m.group(1)))
    return used


def last_row_of(lines: list[str], prefix: str) -> int | None:
    """Where append_row appends: the last `|` line whose first cell has the prefix."""
    last = None
    for i, line in enumerate(lines):
        if line.startswith("|") and re.fullmatch(rf"{prefix}\d+[a-z]?", lc.split_cells(line)[0]):
            last = i
    return last


def first_cells(lines: list[str]) -> set[str]:
    return {lc.split_cells(line)[0] for line in lines if line.startswith("|")}


# ── the change ───────────────────────────────────────────────────────────────
def inserted(base: list[str], head: list[str]) -> tuple[list[tuple[int, int, str]], int | None]:
    """([(insertion point in base, head line number, line)], first base line not found).

    Greedy: a head line equal to the next base line is that base line; any other head
    line is inserted before it. When the head is the base plus inserted lines, every
    base line is found."""
    out, i = [], 0
    for j, line in enumerate(head):
        if i < len(base) and line == base[i]:
            i += 1
        else:
            out.append((i, j + 1, line))
    return out, (i if i < len(base) else None)


def removed(base: list[str], head: list[str]) -> list[int] | None:
    """The base line indices removed, when the head is the base with whole lines removed
    (a subsequence, greedy); None otherwise."""
    out, i = [], 0
    for j, line in enumerate(base):
        if i < len(head) and line == head[i]:
            i += 1
        else:
            out.append(j)
    return out if i == len(head) else None


def parses(text: str) -> bool:
    with tempfile.TemporaryDirectory(prefix="lesson-gate.") as d:
        p = Path(d) / "LESSONS.md"
        p.write_text(text, encoding="utf-8")
        try:
            lc.parse_file(p)
        except lc.ParseError:
            return False
    return True


def parent_lessons(text: str) -> list[lc.Entry]:
    with tempfile.TemporaryDirectory(prefix="lesson-gate.") as d:
        p = Path(d) / "LESSONS.md"
        p.write_text(text, encoding="utf-8")
        try:
            return lc.parse_lessons(p)
        except lc.ParseError as exc:
            raise InputError("the staging LESSONS.md does not parse") from exc


def check_tree(git: Git, parent: str, head: str) -> tuple[list[str], tuple[str, str] | None]:
    """(refusal reasons, (old blob, new blob)) of the one-file change."""
    raw = git.out("diff-tree", "-r", "--no-renames", "--raw", "-z", "--no-abbrev", "--no-ext-diff",
                  "--no-textconv", parent, head)
    parts = raw.split(b"\0")
    if parts and parts[-1] == b"":
        parts.pop()
    entries = []
    k = 0
    while k < len(parts):
        meta = parts[k].decode("ascii", "replace").lstrip(":").split()
        if len(meta) != 5 or k + 1 >= len(parts):
            raise InputError("git diff-tree: unexpected output")
        npaths = 2 if meta[4][:1] in ("R", "C") else 1
        paths = [p.decode("utf-8", "replace") for p in parts[k + 1:k + 1 + npaths]]
        entries.append((meta, paths))
        k += 1 + npaths
    reasons = []
    if not entries:
        return ["no file is changed"], None
    for meta, paths in entries:
        for p in paths:
            if p.startswith(DRAFTS):
                reasons.append(f"{shown(p)}: a draft check is code and needs the maintainer's review "
                               "(open it as a normal PR into main)")
    others = [paths for meta, paths in entries if paths != [LESSONS_PATH]
              and not any(p.startswith(DRAFTS) for p in paths)]
    for paths in others[:20]:
        reasons.append(f"{shown(' -> '.join(paths))} changed: a lesson PR changes {LESSONS_PATH} only")
    if len(others) > 20:
        reasons.append(f"... and {len(others) - 20} more paths outside {LESSONS_PATH}")
    mine = [meta for meta, paths in entries if paths == [LESSONS_PATH]]
    if not mine:
        reasons.append(f"{LESSONS_PATH} is not changed")
    for old_mode, new_mode, _, _, status in mine:
        if status != "M":
            reasons.append(f"{LESSONS_PATH} has status {shown(status, 8)}, not M (modified)")
        if old_mode != "100644" or new_mode != "100644":
            reasons.append(f"{LESSONS_PATH} mode {shown(old_mode, 8)} -> {shown(new_mode, 8)}: "
                           "both must be 100644 (a regular, non-executable file)")
    if reasons:
        return reasons, None
    _, _, old, new, _ = mine[0]
    return [], (old, new)


def commit_message(git: Git, head: str) -> tuple[str | None, list[str]]:
    raw = git.out("cat-file", "commit", head)
    _, sep, body = raw.partition(b"\n\n")
    try:
        msg = body.decode("utf-8") if sep else ""
    except UnicodeDecodeError:
        return None, ["the commit message is not UTF-8"]
    reasons = []
    if len(msg) > MESSAGE_CAP:
        reasons.append(f"the commit message has {len(msg)} characters: at most {MESSAGE_CAP}")
    bad = sorted({ch for ch in msg if ch != "\n" and _unsafe(ch)})
    if bad:
        reasons.append("the commit message holds a character a row may not hold: "
                       + ", ".join(f"U+{ord(c):04X}" for c in bad[:8]))
    return msg, reasons


# ── the decision ─────────────────────────────────────────────────────────────
def lesson_only(parent_text: str, head_text: str, added: list[tuple[int, int, str]],
                prs: list[dict], pr_number: int | None) -> tuple[list[str], list[str], list[tuple[str, str, Table]]]:
    """(refusal reasons, notes, [(id, row, table)] accepted) for inserted rows."""
    base = parent_text.split("\n")
    if len(added) > MAX_ROWS:
        return [f"{len(added)} lines inserted: at most {MAX_ROWS} rows per PR"], [], []
    if not parses(head_text):
        return ["the head LESSONS.md does not parse as a lessons file"], [], []
    corpus = parent_lessons(parent_text)
    if not corpus:
        raise InputError("the staging LESSONS.md has no lesson rows (not the lessons file?)")
    by_point = {t.rows[-1] + 1: t for t in tables(base) if t.lessons and t.rows}
    reasons: list[str] = []
    notes: list[str] = []
    accepted: list[tuple[str, str, Table]] = []
    seen: list[lc.Entry] = []
    extra_lines: list[str] = []          # inserted rows so far, for the id counter
    for n, (point, lineno, line) in enumerate(added, 1):
        where = f"inserted line {n} (head line {lineno})"
        if any(_unsafe(ch) for ch in line):
            reasons.append(f"{where}: a control, format or line-separator character (a CR, tab or escape)")
            continue
        s = line
        if not (s.startswith("|") and s.endswith("|") and not s.endswith("\\|")):
            reasons.append(f"{where}: not a table row (`| ... |`)")
            continue
        cells = lc.split_cells(s)
        if lc.is_separator(cells) or cells[0].lower() in ("#", "id"):
            reasons.append(f"{where}: a header or separator row")
            continue
        table = by_point.get(point)
        if table is None or last_row_of(base, table.prefix) != point - 1:
            reasons.append(f"{where}: not at the end of the last table of its section (a row is appended "
                           "after the last row of an existing lessons table, nowhere else)")
            continue
        rid = cells[0]
        if len(cells) != table.ncols:
            reasons.append(f"{where}: {len(cells)} columns, its table has {table.ncols}")
            continue
        if any(not c.strip() for c in cells):
            reasons.append(f"{where}: an empty cell")
            continue
        want = f"{table.prefix}{max(used_numbers(base + extra_lines, table.prefix)) + 1}"
        if rid != want:
            reasons.append(f"{where}: id {shown(rid, 20)}, the next id of this section is {want}")
            continue
        findings = lc.shape_findings(s)
        if findings:
            reasons += [f"{rid}: {cls}: {shown(seen_as)}" for cls, seen_as in findings]
            continue
        les = lc.header_columns(lc.split_cells(base[table.header]))[1]
        lesson = cells[les]
        try:
            verdict, nearest = lc.classify(lesson, corpus)
            mine = lc.classify(lesson, seen)[0] if seen else "new"
        except lc.ParseError:
            reasons.append(f"{rid}: the lesson has no words left after normalisation")
            continue
        if verdict == "duplicate":
            reasons.append(f"{rid}: duplicate of {shown(nearest[0]['id'], 20)} (score {nearest[0]['score']})")
            continue
        if mine == "duplicate":
            other = lc.classify(lesson, seen)[1][0]["id"]
            reasons.append(f"{rid}: duplicate of {shown(other, 20)}, inserted in this PR")
            continue
        if prs:
            held = lc.pr_holding(lesson, [p for p in prs if p["number"] < pr_number])
            if held is not None:
                reasons.append(f"{rid}: the same lesson is in the older open lesson PR #{held}")
                continue
        if verdict == "near":
            notes.append(f"{rid} is near " + ", ".join(f"{shown(x['id'], 20)} ({x['score']})" for x in nearest)
                         + ": read them together in the batch review")
        seen.append(lc.Entry(rid, lesson, "this PR", lineno))
        extra_lines.append(s)
        accepted.append((rid, s, table))
    return reasons, notes, accepted


def retract(git: Git, main: str, parent_text: str, head_text: str, gone: list[int]) -> tuple[list[str], list[str]]:
    """(refusal reasons, removed ids)."""
    base = parent_text.split("\n")
    if len(gone) > MAX_ROWS:
        return [f"{len(gone)} lines removed: at most {MAX_ROWS} rows per PR"], []
    rows = {r for t in tables(base) if t.lessons for r in t.rows}
    main_blob = git.out("rev-parse", "--verify", "--end-of-options", f"{main}:{LESSONS_PATH}").decode().strip()
    main_raw = git.blob(main_blob)
    if main_raw is None:
        raise InputError(f"main's {LESSONS_PATH} is over {BLOB_CAP} bytes")
    try:
        on_main = first_cells(main_raw.decode("utf-8").split("\n"))
    except UnicodeDecodeError as exc:
        raise InputError(f"main's {LESSONS_PATH} is not UTF-8") from exc
    reasons, ids = [], []
    for j in gone:
        if j not in rows:
            reasons.append(f"removed line {j + 1} is not a row of a lessons table: a retraction removes rows only")
            continue
        rid = lc.split_cells(base[j])[0]
        if rid in on_main:
            reasons.append(f"removed row {shown(rid, 20)} is on main: only a candidate (a row that never "
                           "reached main) can be retracted")
            continue
        ids.append(rid)
    if not reasons and not parses(head_text):
        reasons.append("the head LESSONS.md does not parse as a lessons file")
    return reasons, ids


def load_open_prs(path: str) -> list[dict]:
    """Same-repository `lesson/...` PRs, in lessons_check.pr_holding's record shape."""
    try:
        data = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise InputError("--open-prs-json: unreadable or not JSON") from exc
    if not isinstance(data, list) or not all(isinstance(page, list) for page in data):
        raise InputError("--open-prs-json: not a list of pages (gh api --paginate --slurp)")
    out = []
    for p in (p for page in data for p in page):
        ok = (isinstance(p, dict) and type(p.get("number")) is int and isinstance(p.get("body") or "", str)
              and isinstance(p.get("head"), dict) and isinstance(p["head"].get("ref"), str)
              and (p["head"].get("repo") is None or isinstance(p["head"]["repo"], dict))
              and isinstance(p.get("base"), dict) and isinstance(p["base"].get("repo"), dict)
              and isinstance(p["base"]["repo"].get("full_name"), str))
        if not ok:
            raise InputError("--open-prs-json: a record without number, head.ref, head.repo or base.repo.full_name")
        head_repo = p["head"]["repo"]
        if head_repo is None or head_repo.get("full_name") != p["base"]["repo"]["full_name"]:
            continue                       # a fork (or a deleted head repository) never counts
        if not p["head"]["ref"].startswith("lesson/"):
            continue
        out.append({"number": p["number"], "headRefName": p["head"]["ref"], "isCrossRepository": False,
                    "body": p.get("body") or ""})
    if len(out) > OPEN_PRS_CAP:
        raise InputError(f"--open-prs-json: {len(out)} same-repository lesson PRs, more than {OPEN_PRS_CAP}")
    return out


def refused(reasons: list[str], rule: str) -> int:
    print(f"Lesson gate: REFUSED (rule {rule})")
    for r in reasons:
        print(f"REFUSED: {r}")
    return 1


def decide(args: argparse.Namespace) -> int:
    for name in ("head", "staging", "main"):
        if not SHA_RE.fullmatch(getattr(args, name)):
            raise InputError(f"--{name}: not 40 lowercase hex characters")
    if args.open_prs_json is not None and args.pr_number is None:
        raise InputError("--open-prs-json needs --pr-number")
    git = Git(args.repo)
    head, staging, main = args.head, args.staging, args.main
    for sha, what in ((head, "--head"), (staging, "--staging"), (main, "--main")):
        git.commit_object(sha, what)
    if git.is_ancestor(head, main):
        print("Lesson gate: PASS (rule SYNC)")
        print("The PR head is main's tip or one of its ancestors; nothing else is checked.")
        return 0
    prs = load_open_prs(args.open_prs_json) if args.open_prs_json is not None else []

    # ONE-COMMIT
    if git.is_ancestor(head, staging):
        return refused(["the PR head is already on staging: nothing to add"], "ONE-COMMIT")
    parents = git.parents(head)
    if not parents:
        return refused(["the PR head is a root commit (an unrelated history): a lesson PR is exactly one commit "
                        "on the staging tip"], "ONE-COMMIT")
    if len(parents) > 1:
        return refused([f"the PR head is a merge commit ({len(parents)} parents): a lesson PR is exactly one "
                        "commit on the staging tip, never a merge"], "ONE-COMMIT")
    parent = parents[0]
    if parent != staging:
        if git.is_ancestor(parent, staging):
            why = "staging has moved: rebase this branch onto staging (one commit on its tip)"
        elif git.is_ancestor(staging, parent):
            n = int(git.out("rev-list", "--count", f"{staging}..{head}").decode().strip())
            why = f"{n} commits over staging: a lesson PR is exactly one commit on the staging tip (squash them)"
        else:
            why = ("the commit's parent is not on staging (an unrelated history, or commits over an older "
                   "staging): a lesson PR is exactly one commit on the staging tip")
        return refused([why], "ONE-COMMIT")

    # MESSAGE and TREE
    msg, reasons = commit_message(git, head)
    tree_reasons, blobs = check_tree(git, parent, head)
    reasons += tree_reasons
    if blobs is None:
        return refused(reasons, "TREE")
    old_raw, new_raw = git.blob(blobs[0]), git.blob(blobs[1])
    if old_raw is None or new_raw is None:
        return refused(reasons + [f"{LESSONS_PATH} is over {BLOB_CAP // (1024 * 1024)} MB"], "TREE")
    try:
        parent_text = old_raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise InputError(f"the staging {LESSONS_PATH} is not UTF-8") from exc
    try:
        head_text = new_raw.decode("utf-8")
    except UnicodeDecodeError:
        return refused(reasons + [f"the head {LESSONS_PATH} is not UTF-8"], "TREE")

    base, new = parent_text.split("\n"), head_text.split("\n")
    added, missing = inserted(base, new)
    if missing is None:
        r2, notes, accepted = lesson_only(parent_text, head_text, added, prs, args.pr_number)
        reasons += r2
        if reasons:
            return refused(reasons, "LESSON-ONLY")
        print(f"Lesson gate: PASS (rule LESSON-ONLY): {len(accepted)} row(s) appended: "
              + ", ".join(shown(rid, 20) for rid, _, _ in accepted))
        for rid, s, _ in accepted:
            lesson = lc.row_lesson(s)
            print(f"- {shown(rid, 20)}: {shown(lesson[1] if lesson else '', 160)}")
        for note in notes:
            print(f"note: {note}")
        rows_text = "".join(s + "\n" for _, s, _ in accepted)
    else:
        gone = removed(base, new)
        if gone is None:
            return refused(reasons + [f"{LESSONS_PATH} both removes or changes lines and inserts others (an edit "
                                      "is both): a PR either appends rows or retracts candidate rows, one kind "
                                      "per PR"], "LESSON-ONLY")
        r2, ids = retract(git, main, parent_text, head_text, gone)
        reasons += r2
        if reasons:
            return refused(reasons, "RETRACT")
        print(f"Lesson gate: PASS (rule RETRACT): {len(ids)} candidate row(s) removed: "
              + ", ".join(shown(i, 20) for i in ids))
        rows_text = ""
    if args.rows_out:
        Path(args.rows_out).write_text(rows_text + (msg or ""), encoding="utf-8")
    return 0


class Parser(argparse.ArgumentParser):
    def error(self, message: str) -> None:  # usage errors are exit 2
        self.print_usage(sys.stderr)
        print(f"lesson_gate.py: {shown(message)}", file=sys.stderr)
        sys.exit(2)


def main(argv: list[str] | None = None) -> int:
    ap = Parser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--repo", required=True)
    ap.add_argument("--head", required=True)
    ap.add_argument("--staging", required=True)
    ap.add_argument("--main", required=True)
    ap.add_argument("--open-prs-json")
    ap.add_argument("--pr-number", type=int)
    ap.add_argument("--rows-out")
    args = ap.parse_args(argv)
    try:
        return decide(args)
    except InputError as exc:
        print(f"lesson_gate.py: {exc}", file=sys.stderr)
        return 2
    except Exception as exc:   # anything unexpected is never a pass
        print(f"lesson_gate.py: unexpected {exc.__class__.__name__}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
