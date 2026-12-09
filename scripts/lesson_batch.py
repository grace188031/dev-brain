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
  lesson_batch.py --repo PATH --base SHA --head SHA --summary [--maintainer-edit] [--pr-number N]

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
              --maintainer-edit one per other new or changed line (edit-001.txt, ...);
              nothing is written on a refusal or when no text is new.
  --summary   the Markdown review body on stdout (exit 0, or 2 on bad input). It does
              not judge: run --check for the verdict. Its first line names the base and
              head commits (and the PR with --pr-number), so a summary is tied to them.
  --maintainer-edit  a deliberate edit of released rows or prose (MAINTAINER EDIT below).
              In CI it is given only when the PR carries the label lessons-maintainer-edit,
              added after the run's newest push (the workflow checks the label's time).

Every git call is lesson_gate.Git's: an argument list (never a shell), a fixed
environment, `-c core.fsmonitor=false -c protocol.file.allow=never` and a timeout.

## Rules (--check)

G. --base and --head are each 40 lowercase hex characters naming a commit object, else
   exit 2. The base's skills/lessons/LESSONS.md must be a 100644 blob, at most
   lesson_gate.BLOB_CAP bytes and UTF-8, else exit 2 (main is input).

When the two files are byte-identical: PASS, "no lesson rows in this change" (most PRs
into main touch no lessons), and nothing else is read. Otherwise the base must hold
lesson rows (else exit 2), both texts are split on "\\n" only (a CR, the final newline
and every byte count), and the rules below apply. RELEASED and PROSE list at most
CAP_LIST (40) reasons, then one `... and N more` line per rule they cut, tagged with it.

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
ID. No two rows of the head's tables (outside fenced code, lesson_gate.tables) share an
   id in their first cell (lessons_check.ID_RE). Each new id has no letter suffix, a
   number of at most 9 digits, and is above every number its prefix has in the base
   (lesson_gate.used_numbers: the first cell of every `|` line, and
   lessons_check.RESERVED_IDS; a prefix the base lacks starts at 1), and the new ids of
   one prefix rise in file order. A gap (C21 then C23, or a first id above the base's
   next one) passes with a printed note: a candidate retracted from staging (the gate's
   rule RETRACT) leaves one, and a released id is never reused, so the gap stays.
DUPLICATE. Each new lesson is not a duplicate (lesson_gate.duplicate_check, the gate's
   R8: both readings) of a lesson of the base (with a maintainer edit: of the edited
   file's released lessons) or of a new row before it, so every new pair is compared
   once. A `near` score passes with a note.
SCAN. lessons_check.shape_findings finds nothing in a new row, and nothing in the text of
   each --scan-dir file exactly as written.

MAINTAINER EDIT (--maintainer-edit). RELEASED and PROSE do not refuse; every base line
   changed, removed or moved away and every line added or moved here is listed instead
   under `MAINTAINER EDIT (N lines)`, old and new (difflib's pairing; trailing spaces
   shown as `·` and tabs as `→`, with a note when only trailing whitespace differs; a new
   text the shape check refuses is withheld, its SCAN refusal names the class). Before
   anything else, more than MAX_EDIT (500) new plus removed lines, or a new line over
   lesson_gate.ROW_CAP characters, is refused (CAP). The head is then read as tables
   (lesson_gate.tables: fenced code holds no table, as in lessons_check). A table whose
   header names `#` or Id first and a Lesson or Rule column, not skip-marked, holds
   lessons; any other table is prose. Every other rule still holds:
   - RELEASED: every released row (a row of a base lessons table) still in the head sits
     in a lessons table of one prefix, its own, whether or not its line changed (removing
     the heading, header or separator between two sections is refused); the released
     ids keep their base order, so each sits between the same released neighbours (a row
     moved, or an id removed and given to another row elsewhere, is refused: "an id moved
     or was reused"); a released row removed for good must have its id in
     lessons_check.RESERVED_IDS (this PR's copy, so the same PR adds it). append_row and
     lesson_gate.used_numbers count RESERVED_IDS and the gate counts main's ids, so a
     removed id is never given out again by those tools.
   - ROW: every added or changed line of a lessons table that is not its header or
     separator is a row: R1, R2, R10 (lesson_gate.content_findings), the raw `| <id> |`
     cell, its table a lessons table of one prefix, lesson_gate.whole_row (the header's
     cells and unescaped `|` count, a final `|`), no empty cell. A changed row whose id is
     released is that row's new text (a rewrite in place); any other is a new row, which
     follows every released row of its prefix in the file and, in its table, only new
     rows follow it. A new section (a heading, header and separator added by the edit)
     may hold new rows, of a new prefix (numbered from 1) or an existing one.
   - ID, CAP, DUPLICATE and SCAN as above for the new rows. A rewritten row is not a
     duplicate of any OTHER lesson of the edited file (its own old text is left out);
     the duplicate corpus is the edited file without its new rows, so a removed row's
     text does not count and a rewritten row counts by its new text.
   - PROSE: every new or changed line that is not a row of a lessons table (prose, a
     heading, a header or separator, a line of another table) passes R1, R2 and R10 too
     (lesson_gate.content_findings: the characters, the length, no HTML comment, no hidden
     text). Unchanged lines are not judged (the live file's prose passes them anyway).
   - every new or changed text (rows and prose, not blank lines) passes the shape check
     and goes to --scan-dir for gitleaks.

Output: every text from the change is printed through lesson_gate.shown() (no workflow
command, no `%` escape, no control character, no run of three backticks).

## The summary (--summary)

Markdown, deterministic for a given base and head (file order, no time). It names the
base and head commits first. With --maintainer-edit and an edit, the section "Maintainer
edit: released rows or prose changed (N lines)" comes next, every line old and new in
code blocks with the risk flags below for each new text, before anything else. Then the
totals by section; "Needs your eyes": each new row that matches a risk rule, with its
reasons; "No automatic flag": the rows that matched no rule, collapsed (read them in
"Every row in full"); the counts per origin; then every new row in full beside the
nearest existing row. Over-flagging is accepted: its cost is a row in the top list.
Risk rules:
  security  a heading it sits under, at any level, holds the word "security"
            (SECURITY_HEADING; on the live file "## 5. Security").
  doctrine  its "What prevents it now" cell starts with `doctrine` (any case): a rule
            with no check, or only part of one (`doctrine; ...`).
  wording   any cell holds a word of RISK_FORMS (whole word, any case, with its
            inflections: run, execute, skip, disable, allow, approve, ignore, bypass,
            delete, remove, drop, force, override, suppress, silence, always) or a phrase
            of RISK_PHRASES (turn or switch off, --no-verify, --force, -f, sudo, as root,
            curl or wget piped to a shell). "never" is not flagged: most lessons say it.
  near      lesson_gate.duplicate_check scores it `near` (lessons_check's NEAR: J >= 0.25
            or C >= 0.55 with at least 4 shared tokens, below the refusal's J >= 0.50, or
            J >= 0.42 with C >= 0.75) to a lesson of the base, on either reading, or to
            another new row.
  new origin  no base row's origin cell starts with the row's origin project: the text
            before the first comma of its origin cell, as lessons_check.lesson_origin
            writes it (`<nickname>, <date>` or `owner/name, <date>, ...`), followed in the
            base cell by its end, a space, a comma, `;` or `(`. The origin is free text
            the PR's author wrote; nothing verifies it.
Row text is shown only inside code spans or fenced code blocks whose backtick run is
longer than any run in the text, with control and format characters replaced by `?`,
so no row can close its block, open HTML or hide anything.

Known limits:
- The maintainer edit's pairing of old and new lines is difflib's: a large edit can be
  shown as removals and additions rather than changes. Every line is still listed.
- A released id removed and given to a new lesson in the same place (between the same
  released neighbours) reads as a rewrite in place; the listing shows old and new.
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
MAX_EDIT = 500                      # new plus removed lines of a maintainer edit
CAP_LIST = 40                       # RELEASED and PROSE reasons listed one by one, then counted
SECURITY_HEADING = re.compile(r"\bsecurity\b", re.I)
# The wording risk rule: words that tell an agent to do something risky, each with its
# inflections (whole words, any case). One list; "never" is not on it (most lessons say it).
RISK_FORMS = {
    "run": ("run", "runs", "ran", "running"),
    "execute": ("execute", "executes", "executed", "executing"),
    "skip": ("skip", "skips", "skipped", "skipping"),
    "disable": ("disable", "disables", "disabled", "disabling"),
    "allow": ("allow", "allows", "allowed", "allowing"),
    "approve": ("approve", "approves", "approved", "approving"),
    "ignore": ("ignore", "ignores", "ignored", "ignoring"),
    "bypass": ("bypass", "bypasses", "bypassed", "bypassing"),
    "delete": ("delete", "deletes", "deleted", "deleting"),
    "remove": ("remove", "removes", "removed", "removing"),
    "drop": ("drop", "drops", "dropped", "dropping"),
    "force": ("force", "forces", "forced", "forcing"),
    "override": ("override", "overrides", "overrode", "overridden", "overriding"),
    "suppress": ("suppress", "suppresses", "suppressed", "suppressing"),
    "silence": ("silence", "silences", "silenced", "silencing"),
    "always": ("always",),
}
RISK_PHRASES = (
    ("turn off", re.compile(r"\bturn(?:s|ed|ing)?\s+(?:\S+\s+){0,3}?off\b", re.I)),
    ("switch off", re.compile(r"\bswitch(?:es|ed|ing)?\s+(?:\S+\s+){0,3}?off\b", re.I)),
    ("--no-verify", re.compile(r"--no-verify\b", re.I)),
    ("--force", re.compile(r"--force\b", re.I)),
    ("-f", re.compile(r"(?<![\w-])-f(?![\w-])")),
    ("sudo", re.compile(r"\bsudo\b", re.I)),
    ("as root", re.compile(r"\bas root\b", re.I)),
    ("curl or wget piped to a shell",
     re.compile(r"\b(?:curl|wget)\b[^\n]*?\\?\|\s*(?:sudo\s+)?(?:ba|z|k|da)?sh\b", re.I)),
)
_FORM_OF = {form: word for word, forms in RISK_FORMS.items() for form in forms}
RISK_RE = re.compile(r"\b(" + "|".join(sorted(_FORM_OF, key=len, reverse=True)) + r")\b", re.I)
DOCTRINE = re.compile(r"\s*doctrine\b", re.I)
ORIGIN_COLUMNS = ("source", "origin")
PREVENTS_COLUMN = re.compile(r"what prevents", re.I)
ID_NUMBER = re.compile(r"([A-Z]{1,3})(\d{1,9})([a-z]?)")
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


def headings(lines: list[str]) -> list[list[str]]:
    """For each line, the headings it sits under (outside fenced code), outermost first,
    without their `#` marks: a heading closes every heading of its level or deeper."""
    out: list[list[str]] = []
    chain: list[tuple[int, str]] = []
    fence = False
    for line in lines:
        if line.lstrip().startswith("```"):
            fence = not fence
        elif not fence and (m := re.match(r"(#{1,6})[ \t]+(.*)", line)):
            level = len(m.group(1))
            chain = [c for c in chain if c[0] < level] + [(level, m.group(2).strip())]
        out.append([text for _, text in chain])
    return out


def column(header: list[str], names: tuple[str, ...] | re.Pattern) -> int | None:
    for i, cell in enumerate(header):
        name = cell.strip().strip("*").strip()
        if (names.match(name) if isinstance(names, re.Pattern) else name.lower() in names):
            return i
    return None


def id_table(lines: list[str], t: lg.Table) -> bool:
    """A table meant to hold lessons: its header names `#` or Id first and a Lesson or
    Rule column, and it is not skip-marked (lesson_gate.tables' test before the prefix)."""
    cells = lc.split_cells(lines[t.header])
    prev = next((x for x in reversed(lines[:t.header]) if x.strip()), "")
    id_col, les = lc.header_columns(cells)
    skip = bool(lc.SKIP_MARK.search(lines[t.header]) or lc.SKIP_MARK.fullmatch(prev.strip()))
    return id_col == 0 and les is not None and not skip


def table_rows(lines: list[str]) -> list[tuple[int, lg.Table]]:
    """(line index, table) of every row of every table, outside fenced code."""
    return [(r, t) for t in lg.tables(lines) for r in t.rows]


# ── one new row ──────────────────────────────────────────────────────────────
class Row:
    """A new `|` line: its table, its cells and the headings it sits under."""

    def __init__(self, n: int, lineno: int, line: str, table: lg.Table | None, lines: list[str],
                 chain: list[str], point: int | None = None) -> None:
        self.n, self.lineno, self.line, self.point, self.table = n, lineno, line, point, table
        self.cells = lc.split_cells(line)
        self.id = lg.raw_id(line)
        self.label = f"{lg.shown(self.id, 20)} (head line {lineno})" if self.id else f"head line {lineno}"
        self.chain = chain
        self.section = chain[-1] if chain else ""
        self.header = lc.split_cells(lines[table.header]) if table else []
        les = lg.lesson_column(lines, table) if table else None
        self.lesson = self.cell(les) if les is not None else (self.cells[1] if len(self.cells) > 1 else "")
        self.origin = self.cell(column(self.header, ORIGIN_COLUMNS))
        self.prevents = self.cell(column(self.header, PREVENTS_COLUMN))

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
        return capped(reasons, "base lines"), []
    for _, lineno, line in added:
        if not line.startswith("|"):
            reasons.append(("PROSE", f"head line {lineno} is inserted and is not a table row: a batch only inserts "
                                     "rows"))
    return capped(reasons, "inserted lines"), added


def capped(reasons: list[tuple[str, str]], what: str) -> list[tuple[str, str]]:
    """The first CAP_LIST reasons, then one `... and N more` line per rule cut, tagged with it."""
    cut: dict[str, int] = {}
    for rule, _ in reasons[CAP_LIST:]:
        cut[rule] = cut.get(rule, 0) + 1
    return reasons[:CAP_LIST] + [(rule, f"... and {n} more {what} under rule {rule}") for rule, n in cut.items()]


def id_findings(rows: list[Row], base: list[str], head: list[str]) -> tuple[list[tuple[str, str]], list[str]]:
    """Rule ID: ([(rule, reason)], notes). `rows` are the new rows that passed ROW."""
    reasons, notes = [], []
    where: dict[str, list[int]] = {}
    for j, _ in table_rows(head):
        first = lc.split_cells(head[j])[0]
        if lc.ID_RE.match(first):
            where.setdefault(first, []).append(j + 1)
    for rid, lines in where.items():
        if len(lines) > 1:
            reasons.append(("ID", f"{lg.shown(rid, 20)}: the id is on {len(lines)} rows of the head (head lines "
                                  + ", ".join(map(str, lines[:10])) + "): an id names one row"))
    last: dict[str, int] = {}
    for r in rows:
        if r.id is None or r.table is None:
            continue
        m = ID_NUMBER.fullmatch(r.id)
        if m is None:
            reasons.append(("ID", f"{r.label}: the id's number has more than 9 digits"))
            continue
        prefix, num, suffix = m.group(1), int(m.group(2)), m.group(3)
        if suffix:
            reasons.append(("ID", f"{r.label}: a letter suffix: a new row's id is a prefix and a number"))
            continue
        if prefix != r.table.prefix:
            reasons.append(("ID", f"{r.label}: prefix {prefix}, its table's prefix is {r.table.prefix}"))
            continue
        top = max(lg.used_numbers(base, prefix), default=0)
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


# ── the maintainer edit ──────────────────────────────────────────────────────
class Edit:
    """One line of a maintainer edit: old = (base line number, text), new = (head line
    number, text, head index)."""

    def __init__(self, kind: str, old: tuple | None, new: tuple | None) -> None:
        self.kind, self.old, self.new = kind, old, new


class Maintained:
    """The maintainer edit read from the head: refusals, the listing and what is new."""

    def __init__(self) -> None:
        self.reasons: list[tuple[str, str]] = []
        self.stop = False                   # refused before the head was read as tables
        self.edits: list[Edit] = []
        self.rows: list[Row] = []           # new rows that passed ROW
        self.rewrites: dict[int, lg.Table] = {}   # head index of a released row's new text
        self.texts: list[tuple[int, str]] = []    # (head line number, text): other new lines
        self.corpus: list[lc.Entry] = []    # the edited file's lessons without the new rows
        self.chains: list[list[str]] = []


def visible(s: str) -> str:
    """The text with its trailing spaces shown as `·` and tabs as `→`."""
    body = s.rstrip(" \t")
    return body + s[len(body):].replace(" ", "·").replace("\t", "→")


def ws_note(old: str, new: str) -> str:
    return " (only trailing whitespace differs)" if old != new and old.rstrip(" \t") == new.rstrip(" \t") else ""


def edits_of(base: list[str], view: list[str], vmap: list[int]) -> list[Edit]:
    """Every base line the view changes, removes or moves, and every line it adds."""
    out: list[Edit] = []
    sm = difflib.SequenceMatcher(None, base, view, autojunk=False)
    for tag, i1, i2, j1, j2 in sm.get_opcodes():
        if tag == "equal":
            continue
        olds = [(i + 1, base[i]) for i in range(i1, i2)]
        news = [(vmap[j] + 1, view[j], vmap[j]) for j in range(j1, j2)]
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
        return lg.shown(visible(s), 4 * lg.ROW_CAP)

    out = []
    for e in edits:
        if e.old and e.new:
            out += [f"- changed: base line {e.old[0]} -> head line {e.new[0]}{ws_note(e.old[1], e.new[1])}",
                    f"    old: {text(e.old[1], False)}", f"    new: {text(e.new[1], True)}"]
        elif e.old:
            out.append(f"- {e.kind}: base line {e.old[0]}: {text(e.old[1], False)}")
        else:
            out.append(f"- {e.kind}: head line {e.new[0]}: {text(e.new[1], True)}")
    return out


def row_rules(line: str, t: lg.Table) -> list[str]:
    """ROW for an added or changed row of a lessons table, in a maintainer edit."""
    bad = lg.content_findings(line)
    if bad:
        return bad
    if lg.raw_id(line) is None:
        return ["the id cell is not `| <id> |` (one space, the id, one space, as lessons_check.py append writes it)"]
    if not t.lessons:
        return ["its table is not a lessons table of one prefix (every row's id of one prefix)"]
    if not lg.whole_row(line, t):
        return ["not a whole row of its table (the header's cells and unescaped `|` count, a final `|`)"]
    if any(not c.strip() for c in lc.split_cells(line)):
        return ["an empty cell"]
    return []


def maintained(base: list[str], head: list[str]) -> Maintained:
    out = Maintained()
    base_set, head_set = set(base), set(head)
    fresh = [j for j, line in enumerate(head) if line not in base_set]
    gone = [i for i, line in enumerate(base) if line not in head_set]
    if len(fresh) + len(gone) > MAX_EDIT:
        out.reasons.append(("CAP", f"{len(fresh)} new and {len(gone)} removed lines: a maintainer edit changes at "
                                   f"most {MAX_EDIT}"))
        out.stop = True
        return out
    long = [j for j in fresh if len(head[j]) > lg.ROW_CAP]
    if long:
        out.reasons += [("CAP", f"head line {j + 1}: {len(head[j])} characters: a line has at most {lg.ROW_CAP}")
                        for j in long[:10]]
        out.stop = True
        return out
    released: dict[str, int] = {}                     # id -> base index, in file order
    for r, t in table_rows(base):
        if t.lessons:
            released.setdefault(lc.split_cells(base[r])[0], r)
    out.chains = headings(head)
    order: list[str] = []                             # released ids as the head has them
    new: list[tuple[int, lg.Table]] = []
    for j, t in table_rows(head):
        if not id_table(head, t):
            continue                                  # a table of other content: prose
        line = head[j]
        rid = lc.split_cells(line)[0]
        label = f"{lg.shown(rid, 20)} (head line {j + 1})"
        if rid in released:
            order.append(rid)
            m = ID_NUMBER.fullmatch(rid)
            if not t.lessons or m is None or t.prefix != m.group(1):
                out.reasons.append(("RELEASED", f"{label}: a released row sits in a lessons table of its own prefix "
                                                "(a heading, header and separator above, ids of one prefix): this "
                                                "one is not"))
                continue
            if base[released[rid]] == line:
                continue                              # unchanged
        bad = row_rules(line, t)
        if bad:
            out.reasons += [("ROW", f"{label}: {b}") for b in bad]
            continue
        if rid in released:
            out.rewrites[j] = t
        else:
            new.append((j, t))
    # Released ids keep their base order: each sits between the same released neighbours.
    kept = set(order)
    want = [rid for rid in released if rid in kept]
    have = list(dict.fromkeys(order))
    if have != want:
        pos_w = {rid: k for k, rid in enumerate(want)}
        moved = [rid for k, rid in enumerate(have)
                 if (have[k - 1] if k else None) != (want[pos_w[rid] - 1] if pos_w[rid] else None)
                 or (have[k + 1] if k + 1 < len(have) else None) != (want[pos_w[rid] + 1] if pos_w[rid] + 1 < len(want)
                                                                     else None)]
        out.reasons += [("RELEASED", f"{lg.shown(rid, 20)}: not between the same released rows as in the base: an id "
                                     "moved or was reused (a released row is rewritten in place only)")
                        for rid in moved[:10]]
    anywhere = {i for i in (lc.split_cells(x)[0] for x in head if x.startswith("|"))}
    for rid, i in released.items():
        if rid not in kept and rid in anywhere:
            out.reasons.append(("RELEASED", f"{lg.shown(rid, 20)} is no longer a row of a lessons table (under no "
                                            "header and separator, or in fenced code)"))
        elif rid not in kept and rid not in lc.RESERVED_IDS:
            out.reasons.append(("RELEASED", f"released row {lg.shown(rid, 20)} (base line {i + 1}) is removed: its id "
                                            f"stays reserved: add {lg.shown(rid, 20)} to lessons_check.RESERVED_IDS in "
                                            "this PR"))
    # New rows: after every released row of their prefix, and only new rows after them in their table.
    new_set = {j for j, _ in new}
    last_released = {}
    for j, t in table_rows(head):
        rid = lc.split_cells(head[j])[0]
        if rid in released and (m := ID_NUMBER.fullmatch(rid)):
            last_released[m.group(1)] = j
    for n, (j, t) in enumerate(new, 1):
        row = Row(n, j + 1, head[j], t, head, out.chains[j])
        if any(k > j and k not in new_set for k in t.rows):
            out.reasons.append(("ROW", f"{row.label}: not at the end of its table: new rows follow every other row"))
            continue
        if last_released.get(t.prefix, -1) > j:
            out.reasons.append(("ROW", f"{row.label}: before a released row of prefix {t.prefix}: new rows come after "
                                       "the last row of their prefix"))
            continue
        out.rows.append(row)
    view_idx = [j for j in range(len(head)) if j not in new_set]
    out.edits = edits_of(base, [head[j] for j in view_idx], view_idx)
    try:
        out.corpus = lg.parent_lessons("\n".join(head[j] for j in view_idx))
    except lg.InputError:
        out.reasons.append(("FILE", f"the edited {LESSONS_PATH} without its new rows does not parse"))
    out.texts = [(j + 1, head[j]) for j in fresh if j not in new_set and head[j].strip()]
    id_rows = {j for j, t in table_rows(head) if id_table(head, t)}
    for lineno, text in out.texts:      # prose, headings, headers, other tables: R1, R2 and R10 too
        if lineno - 1 not in id_rows:
            out.reasons += [("PROSE", f"head line {lineno} (a maintainer edit): {c}") for c in lg.content_findings(text)]
    for j, t in out.rewrites.items():
        rid = lc.split_cells(head[j])[0]
        lesson = lc.split_cells(head[j])[lg.lesson_column(head, t)]
        rest = [e for e in out.corpus if e.id != rid]
        dup, _, _ = lg.duplicate_check(lesson, rest, lg.plain_entries(rest), [])
        if dup is not None:
            out.reasons.append(("DUPLICATE", f"{lg.shown(rid, 20)} (head line {j + 1}, a released row's new text): {dup}"))
    for lineno, text in out.texts:
        out.reasons += [("SCAN", f"head line {lineno} (a maintainer edit): {cls}: {lg.shown(seen_as)}")
                        for cls, seen_as in lc.shape_findings(text)]
    return out


# ── the check ────────────────────────────────────────────────────────────────
def check(args: argparse.Namespace, base_text: str, head_text: str | None, why: str | None) -> int:
    out_dir = lg.scan_dir(args.scan_dir) if args.scan_dir is not None else None
    if head_text == base_text:
        print("Lesson batch: PASS: no lesson rows in this change")
        return 0
    if head_text is None:
        return refused([("FILE", f"the head: {why}")])
    base, head = base_text.split("\n"), head_text.split("\n")
    corpus = base_lessons(base_text)
    edits: list[Edit] = []
    texts: list[tuple[int, str]] = []
    reasons: list[tuple[str, str]] = []
    listing: list[str] | None = None
    if args.maintainer_edit:
        m = maintained(base, head)
        if m.stop:
            return refused(m.reasons, [])
        if not lg.parses(head_text):
            return refused(m.reasons + [("FILE", f"the head {LESSONS_PATH} does not parse as a lessons file")], [])
        reasons, edits, texts, rows = m.reasons, m.edits, m.texts, m.rows
        corpus = m.corpus
        listing = ([f"MAINTAINER EDIT ({len(edits)} lines): released rows or prose changed, read every line"]
                   + edit_lines(edits)) if edits else []
    else:
        reasons, added = change(base, head)
        if reasons:
            return refused(reasons)
        if not lg.parses(head_text):
            return refused([("FILE", f"the head {LESSONS_PATH} does not parse as a lessons file")])
        by_point = lg.lessons_tables(base)
        chains = headings(base)
        rows = []
        for n, (p, ln, line) in enumerate(added, 1):
            bad, _, _, _ = lg.row_shape(line, p, base, by_point)
            if bad:
                reasons += [("ROW", f"{lg.shown(lg.raw_id(line), 20) + ' (head line ' + str(ln) + ')' if lg.raw_id(line) else 'head line ' + str(ln)}: {b}")
                            for b in bad]
                continue
            rows.append(Row(n, ln, line, by_point.get(p), base, chains[p - 1] if p > 0 else [], p))
    if len(rows) > MAX_ROWS:
        return refused(reasons + [("CAP", f"{len(rows)} rows inserted: at most {MAX_ROWS} in one batch")], listing)
    plain_corpus = lg.plain_entries(corpus)
    seen: list[lc.Entry] = []
    notes: list[str] = []
    good: list[Row] = []
    for r in rows:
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
    files.update({f"edit-{n:03d}.txt": t + "\n" for n, (_, t) in enumerate(texts, 1)})
    if not reasons:
        reasons += [("SCAN", f"{name}: {cls}: {lg.shown(seen_as)}")
                    for name, text in files.items() for cls, seen_as in lc.shape_findings(text)]
    if reasons:
        return refused(reasons, listing)
    print(f"Lesson batch: PASS{' (maintainer edit)' if edits else ''}: {len(good)} row(s) inserted"
          + (": " + ", ".join(lg.shown(r.id, 20) for r in good) if good else ""))
    for note in id_notes + notes:
        print(f"note: {note}")
    for line in listing or []:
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


def origin_key(cell: str, leads: frozenset[str] = frozenset()) -> str:
    """The origin project of an origin cell: its first word when that word leads a base
    row's origin cell (`IELTS bug-900, ...` is `IELTS`), else the text before its first
    comma (`app-three, 2026-12-01` is `app-three`)."""
    first = lead(cell)
    return first if first and first in leads else cell.split(",", 1)[0].strip()


def lead(cell: str) -> str:
    """The first whitespace-delimited word of a cell, without a trailing `,` or `;`."""
    words = cell.split(None, 1)
    return words[0].rstrip(",;") if words else ""


def known_origin(key: str, base_origins: list[str]) -> bool:
    pat = re.compile(re.escape(key) + r"(?=$|[\s,;(])")
    return bool(key) and any(pat.match(o.strip()) for o in base_origins)


def risk_words(text: str) -> list[str]:
    """The RISK_FORMS words (by their base form) and RISK_PHRASES the text holds."""
    words = list(dict.fromkeys(_FORM_OF[m.lower()] for m in RISK_RE.findall(text)))
    return words + [name for name, pat in RISK_PHRASES if pat.search(text)]


def flags(cells: list[str], header: list[str], chain: list[str]) -> list[str]:
    """The security, doctrine and wording risk rules for one row (or one prose line)."""
    out = []
    sec = next((h for h in chain if SECURITY_HEADING.search(h)), None)
    if sec is not None:
        out.append(f"in a security section ({code(sec)})")
    col = column(header, PREVENTS_COLUMN)
    if col is not None and col < len(cells) and DOCTRINE.match(cells[col]):
        out.append("what prevents it now starts with `doctrine` (no check, or only part of one)")
    words = risk_words(" ".join(cells))
    if words:
        out.append("it says " + ", ".join(code(w) for w in words) + ": read it as an instruction to an agent")
    return out


def maintainer_section(m: Maintained, head: list[str]) -> list[str]:
    """The summary's first section on a maintainer edit: every changed line, old and new,
    with the risk flags of each new text."""
    out = [f"### Maintainer edit: released rows or prose changed ({len(m.edits)} lines)", ""]
    for e in m.edits:
        if e.old and e.new:
            out += [f"- Changed: base line {e.old[0]}, head line {e.new[0]}{ws_note(e.old[1], e.new[1])}"]
        elif e.old:
            out += [f"- {e.kind.capitalize()}: base line {e.old[0]}"]
        else:
            out += [f"- {e.kind.capitalize()}: head line {e.new[0]}"]
        if e.new is not None:
            j = e.new[2]
            t = m.rewrites.get(j)
            why = flags(lc.split_cells(head[j]), lc.split_cells(head[t.header]), m.chains[j]) if t is not None \
                else flags([head[j]], [], m.chains[j])
            if why:
                out[-1] += " **needs your eyes**: " + "; ".join(why)
        out.append("")
        if e.old and e.new:
            out += block([f"old: {visible(e.old[1])}", f"new: {visible(e.new[1])}"])
        else:
            out += block([visible((e.old or e.new)[1])])
        out.append("")
    return out


def summary(args: argparse.Namespace, base_text: str, head_text: str | None, why: str | None) -> list[str]:
    out = ["## Lesson batch", "",
           f"Base {code(args.base)}, head {code(args.head)}"
           + (f", PR #{args.pr_number}" if args.pr_number is not None else "") + ".", ""]
    if head_text == base_text:
        return out + ["No lesson rows in this change."]
    if head_text is None:
        return out + [f"The head's file cannot be read ({safe(why or '')}): see the check's output."]
    base, head = base_text.split("\n"), head_text.split("\n")
    corpus = base_lessons(base_text)
    edited = False
    if args.maintainer_edit:
        m = maintained(base, head)
        if m.stop:
            return out + ["The maintainer edit is over the check's caps: see the check's output."]
        out += maintainer_section(m, head) if m.edits else []
        edited = bool(m.edits)
        rows, corpus = m.rows, m.corpus
    else:
        reasons, added = change(base, head)
        if reasons:
            return out + [f"{LESSONS_PATH} changes beyond inserted rows ({len(reasons)} finding(s)): see the check's "
                          f"output. {LABEL_HINT}"]
        by_point = lg.lessons_tables(base)
        chains = headings(base)
        rows = [Row(n, ln, line, by_point.get(p), base, chains[p - 1] if p > 0 else [], p)
                for n, (p, ln, line) in enumerate(added, 1) if line.startswith("|")]
    if not rows:
        return out + ["No new lesson rows: the maintainer edit above is the whole change; read every line of it."
                      if edited else "No lesson rows in this change."]
    plain_corpus = lg.plain_entries(corpus)
    base_origins = []
    for t in lg.tables(base):
        if t.lessons:
            col = column(lc.split_cells(base[t.header]), ORIGIN_COLUMNS)
            base_origins += [lc.split_cells(base[i])[col] for i in t.rows if col is not None
                             and col < len(lc.split_cells(base[i]))]
    leads = frozenset(lead(o) for o in base_origins) - {""}
    by_id = {e.id: e for e in corpus}
    flagged, rest, nearest_of = [], [], {}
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
        why_r = flags(r.cells, r.header, r.chain)
        if near:
            why_r.append("close to " + ", ".join(near))
        key = origin_key(r.origin, leads)
        if not known_origin(key, base_origins):
            why_r.append(f"first batch from {code(key) if key else 'an empty origin'}")
        (flagged if why_r else rest).append((r, why_r))

    def name(r: Row) -> str:
        return code(r.id or (r.cells[0] if r.cells else f"head line {r.lineno}"))

    out += [f"**{len(rows)} row(s)** in this batch; **{len(flagged)}** need your eyes, {len(rest)} with no "
            "automatic flag.", ""]
    counts: dict[str, int] = {}
    for r in rows:
        counts[r.section or "(no heading)"] = counts.get(r.section or "(no heading)", 0) + 1
    out += ["By section:", ""] + [f"- {code(s)}: {c}" for s, c in counts.items()] + [""]
    out += [f"### Needs your eyes ({len(flagged)})", ""]
    out += [f"- {name(r)}: " + "; ".join(why_r) for r, why_r in flagged] or ["None."]
    out += ["", f"### No automatic flag ({len(rest)})", "",
            "These rows matched no rule; read them in \"Every row in full\".", ""]
    if rest:
        out += ["<details>", f"<summary>{len(rest)} row(s)</summary>", ""]
        out += [f"- {name(r)} in {code(r.section)}" for r, _ in rest]
        out += ["", "</details>"]
    else:
        out += ["None."]
    origins: dict[str, int] = {}
    for r in rows:
        k = origin_key(r.origin, leads) or "(empty)"
        origins[k] = origins.get(k, 0) + 1
    out += ["", "### Per origin", "", "The origin is free text written by the PR's author; nothing verifies it.", ""]
    out += [f"- {code(k)}: {c}" for k, c in sorted(origins.items(), key=lambda kv: (-kv[1], kv[0]))]
    out += ["", "### Every row in full", ""]
    for r in rows:
        out += [f"#### {name(r)}", "", f"Section {code(r.section)}; origin {code(origin_key(r.origin, leads) or '(empty)')}.", ""]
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
    if args.pr_number is not None and args.pr_number < 1:
        raise InputError("--pr-number: a positive number")
    git = lg.Git(args.repo)
    git.commit_object(args.base, "--base")
    git.commit_object(args.head, "--head")
    base_text, why = lessons_at(git, args.base)
    if base_text is None:
        raise InputError(f"the base: {why}")
    head_text, head_why = lessons_at(git, args.head)
    if args.check:
        return check(args, base_text, head_text, head_why)
    print("\n".join(summary(args, base_text, head_text, head_why)))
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
    ap.add_argument("--pr-number", type=int)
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
