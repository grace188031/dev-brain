#!/usr/bin/env python3
"""lesson_batch.py: the batch check and the batch summary for a change into main.

Lesson rows land on `staging` one PR at a time, each judged by scripts/lesson_gate.py
against the staging tip of its moment. The gate's verdict is not re-run when staging
moves, so two PRs judged in parallel can leave a duplicate or a clashing id behind.
Before a release the maintainer opens a PR from a batch branch into `main`; this script
judges the WHOLE difference in skills/lessons/LESSONS.md between main (the base) and
that PR (the head), and writes the review body the maintainer reads before merging.
`main` is what consumer apps pin, and its rows are instructions AI agents read.

  lesson_batch.py --repo PATH --base SHA --head SHA --check [--maintainer-edit] [--scan-dir DIR]
  lesson_batch.py --repo PATH --base SHA --head SHA --summary [--maintainer-edit]

  --repo      a git repository holding both commits.
  --base      main's commit (in CI: the first parent of the PR's merge commit).
  --head      the commit to judge (in CI: the PR's merge commit, what main would become).
  --check     the verdict. Exit 0 = PASS, 1 = REFUSED (a `Lesson batch: REFUSED (rule X)`
              or `(rules X, Y)` line, then one `REFUSED (rule X): <reason>` line per
              reason, naming the row's id when it has one), 2 = usage, a git failure or
              malformed input (never a pass).
  --scan-dir  with --check: a directory that does not exist yet or is empty (else exit
              2). On a pass that inserts rows, one file per inserted row (row-001.txt,
              ...: the row and a newline) for the workflow's gitleaks step, and with
              --maintainer-edit one per new or changed line of the edit (edit-001.txt,
              ...); nothing is written on a refusal or when no text is new.
  --summary   the Markdown review body on stdout (exit 0, or 2 on bad input). It does
              not judge: run --check for the verdict.
  --maintainer-edit  a deliberate edit of released rows or prose (rule MAINTAINER EDIT
              below). In CI it is given only when the PR carries the label
              lessons-maintainer-edit, which the maintainer adds after reading the change.

Every git call is lesson_gate.Git's: an argument list (never a shell), a fixed
environment, `-c core.fsmonitor=false -c protocol.file.allow=never` and a timeout.

## Rules (--check)

G. --base and --head are each 40 lowercase hex characters naming a commit object, else
   exit 2. The base's skills/lessons/LESSONS.md must be a 100644 blob, at most
   lesson_gate.BLOB_CAP bytes, UTF-8 and hold lesson rows, else exit 2 (main is input).

When the two files are byte-identical: PASS, "no lesson rows in this change" (most PRs
into main touch no lessons). Otherwise both texts are split on "\\n" only (a CR, the
final newline and every byte count), and:

FILE. The head's file exists, is a 100644 blob, at most BLOB_CAP bytes, UTF-8, and parses
   as a lessons file (lessons_check.parse_file).
RELEASED. Every `|` line of the base is a whole line of the head, and in the same
   relative order: a released row is never changed, removed or moved.
PROSE. Every other line of the base (prose, headings, separators, blank lines) is
   unchanged and in place, and every inserted line is a `|` line: the only difference
   between base and head is inserted rows. A refusal under RELEASED or PROSE names the
   way to a deliberate edit (LABEL_HINT): the maintainer edit below.
CAP. At most MAX_ROWS (100) inserted rows.
ROW. Each inserted row passes the gate's rules for an inserted row (lesson_gate.row_shape:
   R1 length and characters, R2 no HTML comment, R10 no hidden text, R3 a whole row that
   is not a header or separator, R4 directly after the last row of the last lessons table
   of its prefix as the base has it (several rows at one place in order), R5 its table's
   cell count and unescaped `|` count, no empty cell, R6's raw `| <id> |` cell).
ID. No two `|` lines of the head share an id in their first cell (lessons_check.ID_RE).
   Each inserted id has no letter suffix and is above every number its prefix has in the
   base (lesson_gate.used_numbers: the first cell of every `|` line, and
   lessons_check.RESERVED_IDS), and the inserted ids of one prefix rise in file order. A
   gap (C21 then C23, or a first id above the base's next one) passes with a printed
   note: a candidate retracted from staging (the gate's rule RETRACT) leaves one, and
   a released id is never reused, so the gap stays.
DUPLICATE. Each inserted lesson is not a duplicate (lesson_gate.duplicate_check, the
   gate's R8: both readings) of a lesson of the base or of an inserted row before it, so
   every inserted pair is compared once. A `near` score passes with a note.
SCAN. lessons_check.shape_findings finds nothing in an inserted row, and nothing in the
   text of each --scan-dir file exactly as written.

MAINTAINER EDIT (--maintainer-edit). RELEASED and PROSE do not refuse; what they would
   have refused is listed instead, in full. The new rows are the head's `|` lines whose
   first-cell id the base does not have; the rest of the head is the maintainer's edited
   file (the view), compared with the base line by line (difflib): every base line
   changed, removed or moved away and every view line added or moved here is printed
   under `MAINTAINER EDIT (N lines)` with its old and new text (a new text the shape
   check refuses is withheld, its SCAN refusal names the class). Every other rule still
   holds:
   - the new rows answer to CAP, ROW, ID, DUPLICATE and SCAN as above, judged against the
     view (R4: after the last row of the last lessons table of their prefix in the edited
     file), and a new row may not duplicate a rewritten row's new text either;
   - a view line that is new and carries a base id is that released row's new text: it
     keeps its id in a lessons table of its own prefix (lesson_gate.tables keeps only
     one-prefix tables, so a row moved into another section is refused), is a whole row
     of it (lesson_gate.whole_row: the raw `| <id> |` cell, the header's cells and
     unescaped `|` count, a final `|`), has no empty cell, passes R1, R2 and R10, the
     shape check, and is not a duplicate (R8, both readings) of any OTHER released row
     or of a rewrite before it: its own old text is left out, so a reworded lesson is
     not its own duplicate;
   - an id may not move to another row: ID still refuses two rows with one id, and an
     id's new text must stay in its prefix's table (within that table the edit is read
     as a rewrite and shown old and new, for the maintainer to judge);
   - a released row removed for good leaves its id reserved: its id must be in
     lessons_check.RESERVED_IDS (this PR's copy, so the same PR adds it), else RELEASED
     refuses. append_row and lesson_gate.used_numbers count RESERVED_IDS, so the id is
     never given out again;
   - every new or changed text (rows and prose, not blank lines) passes the shape check
     and goes to --scan-dir for gitleaks.

Output: every text from the change is printed through lesson_gate.shown() (no workflow
command, no `%` escape, no control character, no run of three backticks).

## The summary (--summary)

Markdown, deterministic for a given base and head (file order, no time). With
--maintainer-edit and an edit, it opens with "Maintainer edit: released rows or prose
changed (N lines)", every line old and new in code blocks, before anything else. Then the
totals by section; "Needs your eyes": each row that matches a risk rule, with its reasons; "Low
risk": the count and a collapsed list; the counts per origin; then every inserted row in
full beside the nearest existing row. Risk rules:
  security  its section heading holds the word "security" (SECURITY_HEADING; on the live
            file "## 5. Security").
  doctrine  its "What prevents it now" cell is exactly `doctrine` (no check; any case, a
            final full stop allowed).
  wording   its lesson holds a word of RISK_WORDS (whole word, any case, base form only):
            run, skip, disable, allow, ignore, bypass, delete, force or override, the
            words that tell an agent to do something risky.
  near      lesson_gate.duplicate_check scores it `near` (lessons_check's NEAR: J >= 0.25
            or C >= 0.55 with at least 4 shared tokens, below the refusal's J >= 0.50, or
            J >= 0.42 with C >= 0.75) to a row of the base, on either reading, or to
            another inserted row.
  new origin  no base row's origin cell starts with the row's origin project: the text
            before the first comma of its origin cell, as lessons_check.lesson_origin
            writes it (`<nickname>, <date>` or `owner/name, <date>, ...`), followed in the
            base cell by its end, a space, a comma, `;` or `(`.
Row text is shown only inside code spans or fenced code blocks whose backtick run is
longer than any run in the text, with control and format characters replaced by `?`,
so no row can close its block, open HTML or hide anything.

Known limits:
- The maintainer edit's pairing of old and new lines is difflib's: a large edit can be
  shown as removals and additions rather than changes. Every line is still listed.
- A rewritten row moved within its own table is read as a rewrite, not refused.
- The gate's R9 (open lesson PRs) does not apply: a batch has no open PRs to race.
"""

from __future__ import annotations

import argparse
import difflib
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))   # -I drops the script's directory
import lesson_gate as lg  # noqa: E402
import lessons_check as lc  # noqa: E402

LESSONS_PATH = lg.LESSONS_PATH
MAX_ROWS = 100
SECURITY_HEADING = re.compile(r"\bsecurity\b", re.I)
# The wording risk rule: a lesson that tells an agent to do one of these. One list, whole
# words, any case, base forms only (an instruction is written in the base form: "never
# skip", "run X first"; "a workflow runs only from" describes and is not flagged).
RISK_WORDS = ("run", "skip", "disable", "allow", "ignore", "bypass", "delete", "force", "override")
RISK_RE = re.compile(r"\b(" + "|".join(RISK_WORDS) + r")\b", re.I)
DOCTRINE = re.compile(r"doctrine\.?", re.I)
ORIGIN_COLUMNS = ("source", "origin")
PREVENTS_COLUMN = re.compile(r"what prevents", re.I)
ID_NUMBER = re.compile(r"([A-Z]{1,3})(\d+)([a-z]?)")
MAINTAINER_LABEL = "lessons-maintainer-edit"
LABEL_HINT = (f"A deliberate edit of released rows or prose needs the `{MAINTAINER_LABEL}` label (this script's "
              "--maintainer-edit), which the maintainer adds after reading the change, then re-runs the job.")


class InputError(lg.InputError):
    """Usage, a git failure or malformed input: exit 2."""


# ── reading ──────────────────────────────────────────────────────────────────
def lessons_at(git: lg.Git, sha: str) -> tuple[str | None, str | None]:
    """(the file's text, None) at a commit, or (None, why it cannot be judged)."""
    raw = git.out("ls-tree", "-z", "--full-tree", sha, "--", LESSONS_PATH)
    entries = [e for e in raw.split(b"\0") if e]
    if not entries:
        return None, f"{LESSONS_PATH} does not exist"
    meta = entries[0].split(b"\t", 1)[0].decode("ascii", "replace").split()
    if len(meta) != 3 or meta[0] != "100644" or meta[1] != "blob":
        return None, f"{LESSONS_PATH} is not a regular file (mode {lg.shown(meta[0] if meta else '?', 8)}, 100644 expected)"
    blob = git.blob(meta[2])
    if blob is None:
        return None, f"{LESSONS_PATH} is over {lg.BLOB_CAP} bytes"
    try:
        return blob.decode("utf-8"), None
    except UnicodeDecodeError:
        return None, f"{LESSONS_PATH} is not UTF-8"


def base_lessons(text: str) -> list[lc.Entry]:
    try:
        entries = lg.parent_lessons(text)
    except lg.InputError as exc:
        raise InputError(f"the base {LESSONS_PATH} does not parse") from exc
    if not entries:
        raise InputError(f"the base {LESSONS_PATH} has no lesson rows (not the lessons file?)")
    return entries


def headings(lines: list[str]) -> list[str]:
    """For each line, the text of the last Markdown heading at or above it (outside
    fenced code), without its `#` marks; "" before the first heading."""
    out, cur, fence = [], "", False
    for line in lines:
        if line.lstrip().startswith("```"):
            fence = not fence
        elif not fence and re.match(r"#{1,6}[ \t]", line):
            cur = line.lstrip("#").strip()
        out.append(cur)
    return out


def column(header: list[str], names: tuple[str, ...] | re.Pattern) -> int | None:
    for i, cell in enumerate(header):
        name = cell.strip().strip("*").strip()
        if (names.match(name) if isinstance(names, re.Pattern) else name.lower() in names):
            return i
    return None


# ── the change ───────────────────────────────────────────────────────────────
class Row:
    """An inserted `|` line: where it goes in the base and how it reads."""

    def __init__(self, n: int, point: int, lineno: int, line: str, base: list[str],
                 by_point: dict[int, lg.Table], sections: list[str]) -> None:
        self.n, self.point, self.lineno, self.line = n, point, lineno, line
        self.table = by_point.get(point)
        self.cells = lc.split_cells(line)
        self.id = lg.raw_id(line)
        self.label = f"{lg.shown(self.id, 20)} (head line {lineno})" if self.id else f"head line {lineno}"
        self.section = sections[point - 1] if point > 0 else ""
        header = lc.split_cells(base[self.table.header]) if self.table else []
        self.header = header
        les = lg.lesson_column(base, self.table) if self.table else None
        self.lesson = self.cell(les) if les is not None else (self.cells[1] if len(self.cells) > 1 else "")
        self.origin = self.cell(column(header, ORIGIN_COLUMNS))
        self.prevents = self.cell(column(header, PREVENTS_COLUMN))

    def cell(self, i: int | None) -> str:
        return self.cells[i] if i is not None and i < len(self.cells) else ""


def change(base: list[str], head: list[str]) -> tuple[list[tuple[str, str]], list[tuple[int, int, str]]]:
    """([(rule, reason)] for RELEASED and PROSE, [(point, head line number, line)] inserted)."""
    added, missing = lg.inserted(base, head)
    reasons: list[tuple[str, str]] = []
    if missing is not None:
        # The base is not a subsequence of the head: name the base lines a diff cannot
        # keep (difflib's common blocks are a common subsequence, so it names at least one).
        sm = difflib.SequenceMatcher(None, base, head, autojunk=False)
        for tag, i1, i2, _, _ in sm.get_opcodes():
            if tag not in ("delete", "replace"):
                continue
            for i in range(i1, i2):
                if base[i].startswith("|"):
                    what = lg.raw_id(base[i]) or f"line {i + 1}"
                    reasons.append(("RELEASED", f"the base's row {lg.shown(what, 20)} is not in the head byte for "
                                                "byte and in place: a released row is never changed, removed or moved"))
                else:
                    reasons.append(("PROSE", f"the base's line {i + 1} (prose, a heading or a blank line) is changed, "
                                             "removed or moved: a batch only inserts rows"))
        return reasons[:40] + ([("PROSE", f"... and {len(reasons) - 40} more base lines")] if len(reasons) > 40 else []), []
    for _, lineno, line in added:
        if not line.startswith("|"):
            reasons.append(("PROSE", f"head line {lineno} is inserted and is not a table row: a batch only inserts "
                                     "rows"))
    return reasons[:40], added


def first_id(line: str) -> str | None:
    """The id in a `|` line's first cell (lessons_check.ID_RE), or None."""
    if not line.startswith("|"):
        return None
    first = lc.split_cells(line)[0]
    return first if lc.ID_RE.match(first) else None


class Edit:
    """One line of a maintainer edit: old = (base line number, text), new = (head line
    number, text, index in the view)."""

    def __init__(self, kind: str, old: tuple | None, new: tuple | None) -> None:
        self.kind, self.old, self.new = kind, old, new


def maintainer_view(base: list[str], head: list[str]) -> tuple[list[str], list[int]]:
    """(view, the head index of each view line): the head without its new rows, the `|`
    lines whose first-cell id the base does not have. The view is what the maintainer
    edited; the new rows are inserted into it and judged against it."""
    base_ids = {i for i in map(first_id, base) if i}
    keep = [j for j, line in enumerate(head) if first_id(line) is None or first_id(line) in base_ids]
    return [head[j] for j in keep], keep


def edits_of(base: list[str], view: list[str], vmap: list[int]) -> list[Edit]:
    """Every base line the view changes, removes or moves, and every line it adds."""
    out: list[Edit] = []
    sm = difflib.SequenceMatcher(None, base, view, autojunk=False)
    for tag, i1, i2, j1, j2 in sm.get_opcodes():
        if tag == "equal":
            continue
        olds = [(i + 1, base[i]) for i in range(i1, i2)]
        news = [(vmap[j] + 1, view[j], j) for j in range(j1, j2)]
        pairs = min(len(olds), len(news)) if tag == "replace" else 0
        out += [Edit("changed", olds[k], news[k]) for k in range(pairs)]
        out += [Edit("removed", o, None) for o in olds[pairs:]]
        out += [Edit("added", None, n) for n in news[pairs:]]
    gone = {e.old[1] for e in out if e.kind == "removed"}
    came = {e.new[1] for e in out if e.kind == "added"}
    for e in out:
        if e.kind == "removed" and e.old[1] in came:
            e.kind = "moved away"
        elif e.kind == "added" and e.new[1] in gone:
            e.kind = "moved here"
    return out


def edit_lines(edits: list[Edit]) -> list[str]:
    """The MAINTAINER EDIT listing of --check, every text in full through shown(), except
    a new text the shape check refuses, which is withheld (its refusal names the class)."""
    def text(s: str, new: bool) -> str:
        if new and lc.shape_findings(s):
            return "[withheld: the shape check refuses it, see the SCAN refusal]"
        return lg.shown(s, 4 * lg.ROW_CAP)

    out = []
    for e in edits:
        if e.old and e.new:
            out += [f"- changed: base line {e.old[0]} -> head line {e.new[0]}",
                    f"    old: {text(e.old[1], False)}", f"    new: {text(e.new[1], True)}"]
        elif e.old:
            out.append(f"- {e.kind}: base line {e.old[0]}: {text(e.old[1], False)}")
        else:
            out.append(f"- {e.kind}: head line {e.new[0]}: {text(e.new[1], True)}")
    return out


def maintainer_findings(base: list[str], view: list[str], edits: list[Edit], corpus: list[lc.Entry]
                        ) -> tuple[list[tuple[str, str]], list[lc.Entry], list[str]]:
    """The rules a maintainer edit still answers to: ([(rule, reason)], the rewritten rows
    as entries, every new text for the secret scan).

    A released row whose id is gone from the view must have its id in
    lessons_check.RESERVED_IDS (in this PR's copy), so the id is never reused. A line of
    the view that is new and carries a base id is a released row's new text: it keeps its
    id in a lessons table of that id's prefix, is a whole row of it (lesson_gate.whole_row:
    the raw id cell, the header's cells and unescaped `|` count), has no empty cell, and
    passes R1, R2 and R10 (lesson_gate.content_findings), the shape check and the
    duplicate check against every other released row and the rewrites before it."""
    reasons: list[tuple[str, str]] = []
    view_ids = {i for i in map(first_id, view) if i}
    rows_of = {r: t for t in lg.tables(view) if t.lessons for r in t.rows}
    rewrites: list[lc.Entry] = []
    texts: list[str] = []
    where: list[int] = []
    for e in edits:
        rid = first_id(e.old[1]) if e.old else None
        if rid is not None and rid not in view_ids and rid not in lc.RESERVED_IDS:
            reasons.append(("RELEASED", f"released row {lg.shown(rid, 20)} (base line {e.old[0]}) is removed: its id "
                                        f"stays reserved: add {lg.shown(rid, 20)} to lessons_check.RESERVED_IDS in "
                                        "this PR"))
        if e.new is None:
            continue
        lineno, line, j = e.new
        if line.strip():
            texts.append(line)
            where.append(lineno)
        rid = first_id(line)
        if rid is None:
            continue                                   # prose, a heading, a header or separator: listed, scanned
        label = f"{lg.shown(rid, 20)} (head line {lineno}, a released row's new text)"
        bad = lg.content_findings(line)
        table = rows_of.get(j)
        if not bad:
            if table is None:          # tables() keeps only one-prefix tables as lessons tables
                bad =["not a row of a lessons table of its own prefix: a released row keeps its id in its own section"]
            elif not lg.whole_row(line, table) or lg.raw_id(line) != rid:
                bad = ["not a whole row of its table (`| <id> |`, the header's cells, a final unescaped `|`)"]
            elif any(not c.strip() for c in lc.split_cells(line)):
                bad = ["an empty cell"]
        if bad:
            reasons += [("ROW", f"{label}: {b}") for b in bad]
            continue
        lesson = lc.split_cells(line)[lg.lesson_column(view, table)]
        others = [x for x in corpus if x.id != rid]
        dup, _, _ = lg.duplicate_check(lesson, others, lg.plain_entries(others), rewrites)
        if dup is not None:
            reasons.append(("DUPLICATE", f"{label}: {dup}"))
            continue
        rewrites.append(lc.Entry(rid, lesson, "this batch", lineno))
    for lineno, text in zip(where, texts):
        reasons += [("SCAN", f"head line {lineno} (a maintainer edit): {cls}: {lg.shown(seen_as)}")
                    for cls, seen_as in lc.shape_findings(text)]
    return reasons, rewrites, texts


def id_findings(rows: list[Row], base: list[str], head: list[str]) -> tuple[list[tuple[str, str]], list[str]]:
    """Rule ID: ([(rule, reason)], notes)."""
    reasons, notes = [], []
    where: dict[str, list[int]] = {}
    for n, line in enumerate(head, 1):
        if line.startswith("|"):
            first = lc.split_cells(line)[0]
            if lc.ID_RE.match(first):
                where.setdefault(first, []).append(n)
    for rid, lines in where.items():
        if len(lines) > 1:
            reasons.append(("ID", f"{lg.shown(rid, 20)}: the id is on {len(lines)} rows of the head (head lines "
                                  + ", ".join(map(str, lines[:10])) + "): an id names one row"))
    last: dict[str, int] = {}
    for r in rows:
        if r.id is None or r.table is None:
            continue
        m = ID_NUMBER.fullmatch(r.id)
        prefix, num, suffix = m.group(1), int(m.group(2)), m.group(3)
        if suffix:
            reasons.append(("ID", f"{r.label}: a letter suffix: a new row's id is a prefix and a number"))
            continue
        if prefix != r.table.prefix:
            reasons.append(("ID", f"{r.label}: prefix {prefix}, its table's prefix is {r.table.prefix}"))
            continue
        top = max(lg.used_numbers(base, prefix))
        prev = last.get(prefix, top)
        if num <= top:
            reasons.append(("ID", f"{r.label}: not above {prefix}{top}, the base's highest {prefix} id (an id "
                                  "released to main is never reused)"))
        elif num <= prev:
            reasons.append(("ID", f"{r.label}: not above {prefix}{prev}, inserted before it: the ids of one "
                                  "prefix rise in file order"))
        elif num > prev + 1:
            gap = f"{prefix}{prev + 1}" + (f" to {prefix}{num - 1}" if num - 1 > prev + 1 else "")
            notes.append(f"{lg.shown(r.id, 20)} leaves {gap} unused (a candidate retracted from staging leaves a gap; "
                         "a used id is never reused)")
        last[prefix] = max(prev, num)
    return reasons, notes


def check(args: argparse.Namespace, git: lg.Git, base_text: str, head_text: str | None, why: str | None) -> int:
    out_dir = lg.scan_dir(args.scan_dir) if args.scan_dir is not None else None
    if head_text == base_text:
        print("Lesson batch: PASS: no lesson rows in this change")
        return 0
    if head_text is None:
        return refused([("FILE", f"the head: {why}")])
    base, head = base_text.split("\n"), head_text.split("\n")
    corpus = base_lessons(base_text)
    edits: list[Edit] = []
    seen: list[lc.Entry] = []
    texts: list[str] = []
    if args.maintainer_edit:
        view, vmap = maintainer_view(base, head)
        edits = edits_of(base, view, vmap)
        added = lg.inserted(view, head)[0]
        reasons, seen, texts = maintainer_findings(base, view, edits, corpus)
    else:
        view = base
        reasons, added = change(base, head)
        if reasons:
            return refused(reasons)
    listing = ([f"MAINTAINER EDIT ({len(edits)} lines): released rows or prose changed, read every line"]
               + edit_lines(edits)) if edits else []
    if len(added) > MAX_ROWS:
        return refused(reasons + [("CAP", f"{len(added)} rows inserted: at most {MAX_ROWS} in one batch")], listing)
    if not lg.parses(head_text):
        return refused(reasons + [("FILE", f"the head {LESSONS_PATH} does not parse as a lessons file")], listing)
    by_point = lg.lessons_tables(view)
    sections = headings(view)
    plain_corpus = lg.plain_entries(corpus)
    rows = [Row(n, p, ln, line, view, by_point, sections) for n, (p, ln, line) in enumerate(added, 1)]
    notes: list[str] = []
    good: list[Row] = []
    for r in rows:
        bad, _, _, _ = lg.row_shape(r.line, r.point, view, by_point)
        if bad:
            reasons += [("ROW", f"{r.label}: {b}") for b in bad]
            continue
        findings = lc.shape_findings(r.line)
        if findings:
            reasons += [("SCAN", f"{r.label}: {cls}: {lg.shown(seen_as)}") for cls, seen_as in findings]
            continue
        dup, (verdict, nearest), (p_verdict, p_nearest) = lg.duplicate_check(r.lesson, corpus, plain_corpus, seen)
        if dup is not None:
            reasons.append(("DUPLICATE", f"{r.label}: {dup}"))
            continue
        near = [x for v, xs in ((verdict, nearest), (p_verdict, p_nearest)) if v == "near" for x in xs]
        if near:
            ids = list(dict.fromkeys(f"{lg.shown(x['id'], 20)} ({x['score']})" for x in near))
            notes.append(f"{lg.shown(r.id, 20)} is near " + ", ".join(ids) + ": read them together in the summary")
        seen.append(lc.Entry(r.id, r.lesson, "this batch", r.lineno))
        good.append(r)
    id_reasons, id_notes = id_findings(rows, base, head)
    reasons += id_reasons
    files = {f"row-{n:03d}.txt": r.line + "\n" for n, r in enumerate(good, 1)}
    files.update({f"edit-{n:03d}.txt": t + "\n" for n, t in enumerate(texts, 1)})
    if not reasons:
        reasons += [("SCAN", f"{name}: {cls}: {lg.shown(seen_as)}")
                    for name, text in files.items() for cls, seen_as in lc.shape_findings(text)]
    if reasons:
        return refused(reasons, listing)
    print(f"Lesson batch: PASS{' (maintainer edit)' if edits else ''}: {len(good)} row(s) inserted"
          + (": " + ", ".join(lg.shown(r.id, 20) for r in good) if good else ""))
    for note in id_notes + notes:
        print(f"note: {note}")
    for line in listing:
        print(line)
    if out_dir is not None:
        out_dir.mkdir(parents=True, exist_ok=True)
        for name, text in files.items():
            (out_dir / name).write_text(text, encoding="utf-8")
    return 0


def refused(pairs: list[tuple[str, str]], listing: list[str] | None = None) -> int:
    rules = list(dict.fromkeys(rule for rule, _ in pairs))
    print(f"Lesson batch: REFUSED (rule{'s' if len(rules) > 1 else ''} {', '.join(rules)})")
    for rule, reason in pairs:
        print(f"REFUSED (rule {rule}): {reason}")
    if listing is None and {"RELEASED", "PROSE"} & set(rules):
        print(LABEL_HINT)
    for line in listing or []:
        print(line)
    return 1


# ── the summary ──────────────────────────────────────────────────────────────
def safe(text: str) -> str:
    """One line, no control, format or line-separator character."""
    return "".join("?" if lg._unsafe(ch) else ch for ch in text.replace("\n", " "))


def code(text: str) -> str:
    """An inline code span that holds the text literally (its delimiter is longer than
    any backtick run in it; a space pads a text that starts or ends with a backtick)."""
    text = safe(text)
    run = max((len(m) for m in re.findall(r"`+", text)), default=0)
    tick = "`" * (run + 1)
    pad = " " if text.startswith("`") or text.endswith("`") or not text.strip() else ""
    return f"{tick}{pad}{text}{pad}{tick}"


def block(lines: list[str]) -> list[str]:
    """A fenced code block that holds the lines literally."""
    lines = [safe(x) for x in lines]
    run = max((len(m) for x in lines for m in re.findall(r"`+", x)), default=0)
    fence = "`" * max(3, run + 1)
    return [fence + "text", *lines, fence]


def origin_key(cell: str) -> str:
    """The origin project of an origin cell: the text before its first comma."""
    return cell.split(",", 1)[0].strip()


def known_origin(key: str, base_origins: list[str]) -> bool:
    pat = re.compile(re.escape(key) + r"(?=$|[\s,;(])")
    return bool(key) and any(pat.match(o.strip()) for o in base_origins)


def risks(r: Row, near: list[str], base_origins: list[str]) -> list[str]:
    out = []
    if SECURITY_HEADING.search(r.section):
        out.append(f"in a security section ({code(r.section)})")
    if DOCTRINE.fullmatch(r.prevents.strip()):
        out.append("what prevents it now is `doctrine` (no check)")
    words = list(dict.fromkeys(m.lower() for m in RISK_RE.findall(r.lesson)))
    if words:
        out.append("its lesson says " + ", ".join(code(w) for w in words) + ": read it as an instruction to an agent")
    if near:
        out.append("close to " + ", ".join(near))
    key = origin_key(r.origin)
    if not known_origin(key, base_origins):
        out.append(f"first batch from {code(key) if key else 'an empty origin'}")
    return out


def maintainer_section(edits: list[Edit]) -> list[str]:
    """The summary's first section on a maintainer edit: every changed line, old and new."""
    out = [f"### Maintainer edit: released rows or prose changed ({len(edits)} lines)", ""]
    for e in edits:
        if e.old and e.new:
            out += [f"- Changed: base line {e.old[0]}, head line {e.new[0]}", ""]
            out += block([f"old: {e.old[1]}", f"new: {e.new[1]}"])
        elif e.old:
            out += [f"- {e.kind.capitalize()}: base line {e.old[0]}", ""] + block([e.old[1]])
        else:
            out += [f"- {e.kind.capitalize()}: head line {e.new[0]}", ""] + block([e.new[1]])
        out.append("")
    return out


def summary(base_text: str, head_text: str | None, why: str | None, maintainer: bool = False) -> list[str]:
    out = ["## Lesson batch", ""]
    if head_text == base_text:
        return out + ["No lesson rows in this change."]
    if head_text is None:
        return out + [f"The head's file cannot be read ({safe(why or '')}): see the check's output."]
    base, head = base_text.split("\n"), head_text.split("\n")
    corpus = base_lessons(base_text)
    if maintainer:
        view, vmap = maintainer_view(base, head)
        edits = edits_of(base, view, vmap)
        added = lg.inserted(view, head)[0]
        out += maintainer_section(edits) if edits else []
    else:
        view = base
        reasons, added = change(base, head)
        if reasons:
            return out + [f"{LESSONS_PATH} changes beyond inserted rows ({len(reasons)} finding(s)): see the check's "
                          f"output. {LABEL_HINT}"]
    by_point = lg.lessons_tables(view)
    sections = headings(view)
    rows = [Row(n, p, ln, line, view, by_point, sections) for n, (p, ln, line) in enumerate(added, 1)
            if line.startswith("|")]
    if not rows:
        return out + ["No new lesson rows in this change."]
    plain_corpus = lg.plain_entries(corpus)
    base_origins = []
    for t in lg.tables(base):
        if t.lessons:
            col = column(lc.split_cells(base[t.header]), ORIGIN_COLUMNS)
            base_origins += [lc.split_cells(base[i])[col] for i in t.rows if col is not None
                             and col < len(lc.split_cells(base[i]))]
    by_id = {e.id: e for e in corpus}
    flagged, low, nearest_of = [], [], {}
    for r in rows:
        mine = [lc.Entry(o.id or f"head line {o.lineno}", o.lesson, "this batch", o.lineno) for o in rows if o is not r]
        _, (verdict, nearest), (p_verdict, p_nearest) = lg.duplicate_check(r.lesson, corpus, plain_corpus, [])
        near = [f"{code(x['id'])} (score {x['score']})" for v, xs in ((verdict, nearest), (p_verdict, p_nearest))
                if v in ("near", "duplicate") for x in xs[:1]]
        if mine:
            _, (v2, n2), (pv2, pn2) = lg.duplicate_check(r.lesson, mine, lg.plain_entries(mine), [])
            near += [f"{code(x['id'])} in this batch (score {x['score']})" for v, xs in ((v2, n2), (pv2, pn2))
                     if v in ("near", "duplicate") for x in xs[:1]]
        near = list(dict.fromkeys(near))
        nearest_of[r.n] = nearest[0] if nearest else None
        why_r = risks(r, near, base_origins)
        (flagged if why_r else low).append((r, why_r))

    def name(r: Row) -> str:
        return code(r.id or r.cells[0] if r.cells else f"head line {r.lineno}")

    out += [f"**{len(rows)} row(s)** in this batch; **{len(flagged)}** need your eyes, {len(low)} low risk.", ""]
    counts: dict[str, int] = {}
    for r in rows:
        counts[r.section or "(no heading)"] = counts.get(r.section or "(no heading)", 0) + 1
    out += ["By section:", ""] + [f"- {code(s)}: {c}" for s, c in counts.items()] + [""]
    out += [f"### Needs your eyes ({len(flagged)})", ""]
    out += [f"- {name(r)}: " + "; ".join(why_r) for r, why_r in flagged] or ["None."]
    out += ["", f"### Low risk ({len(low)})", ""]
    if low:
        out += ["<details>", f"<summary>{len(low)} row(s)</summary>", ""]
        out += [f"- {name(r)} in {code(r.section)}" for r, _ in low]
        out += ["", "</details>"]
    else:
        out += ["None."]
    origins: dict[str, int] = {}
    for r in rows:
        k = origin_key(r.origin) or "(empty)"
        origins[k] = origins.get(k, 0) + 1
    out += ["", "### Per origin", ""]
    out += [f"- {code(k)}: {c}" for k, c in sorted(origins.items(), key=lambda kv: (-kv[1], kv[0]))]
    out += ["", "### Every row in full", ""]
    for r in rows:
        out += [f"#### {name(r)}", "", f"Section {code(r.section)}; origin {code(origin_key(r.origin) or '(empty)')}.", ""]
        names = r.header or [f"cell {i + 1}" for i in range(len(r.cells))]
        out += block([f"{h}: {c}" for h, c in zip(names, r.cells)] if len(names) == len(r.cells) else [r.line])
        near = nearest_of[r.n]
        if near is not None:
            e = by_id.get(near["id"])
            out += ["", f"Nearest existing row: {code(near['id'])} (score {near['score']}, "
                        f"containment {near['containment']})", ""]
            out += block([e.text if e is not None else near["text"]])
        out += [""]
    return out


# ── main ─────────────────────────────────────────────────────────────────────
def decide(args: argparse.Namespace) -> int:
    for name in ("base", "head"):
        if not lg.SHA_RE.fullmatch(getattr(args, name)):
            raise InputError(f"--{name}: not 40 lowercase hex characters")
    if args.check == args.summary:
        raise InputError("give exactly one of --check and --summary")
    if args.scan_dir is not None and not args.check:
        raise InputError("--scan-dir goes with --check")
    git = lg.Git(args.repo)
    git.commit_object(args.base, "--base")
    git.commit_object(args.head, "--head")
    base_text, why = lessons_at(git, args.base)
    if base_text is None:
        raise InputError(f"the base: {why}")
    head_text, head_why = lessons_at(git, args.head)
    if args.check:
        return check(args, git, base_text, head_text, head_why)
    print("\n".join(summary(base_text, head_text, head_why, args.maintainer_edit)))
    return 0


class Parser(argparse.ArgumentParser):
    def error(self, message: str) -> None:  # usage errors are exit 2
        self.print_usage(sys.stderr)
        print(f"lesson_batch.py: {lg.shown(message)}", file=sys.stderr)
        sys.exit(2)


def main(argv: list[str] | None = None) -> int:
    ap = Parser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--repo", required=True)
    ap.add_argument("--base", required=True)
    ap.add_argument("--head", required=True)
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--summary", action="store_true")
    ap.add_argument("--scan-dir")
    ap.add_argument("--maintainer-edit", action="store_true")
    args = ap.parse_args(argv)
    try:
        return decide(args)
    except lg.InputError as exc:
        print(f"lesson_batch.py: {exc}", file=sys.stderr)
        return 2
    except Exception as exc:   # anything unexpected is never a pass
        print(f"lesson_batch.py: unexpected {exc.__class__.__name__}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
