#!/usr/bin/env python3
"""lesson_gate.py: the Lesson gate's verdict on a pull request into staging.

The workflow .github/workflows/lesson-gate.yml runs this script from main's
checkout (never the PR's) on files it fetched from the GitHub API as data. The
script reads only those files: no network, no git, nothing from the PR is run.

  lesson_gate.py --files FILES.json --base BASE.md --head HEAD.md --ahead-by AHEAD.txt
                 [--open-prs-json PRS.json --pr-number N] [--rows-out ROWS.txt]

  --files       the PR's changed files as `GET /repos/{owner}/{repo}/pulls/{n}/files`
                returns them, every page concatenated into one JSON array (`gh api
                --paginate --slurp ... | add`): objects with `filename`, `status` and,
                for a rename, `previous_filename`.
  --base        skills/lessons/LESSONS.md at the PR's base commit (raw bytes).
  --head        skills/lessons/LESSONS.md at the PR's head commit (raw bytes).
  --ahead-by    a file holding `ahead_by` of `GET /repos/{owner}/{repo}/compare/main...<head sha>`:
                how many commits of the PR head are NOT on main.
  --open-prs-json  optional: the open lesson PRs (`gh pr list --json
                number,headRefName,isCrossRepository,body`); needs --pr-number, this PR's.
  --rows-out    on a LESSON-ONLY pass, the inserted rows are written here, one per line
                (the workflow's gitleaks scan reads them). Never written otherwise.

Exit 0 = PASS, 1 = REFUSED (one `REFUSED: <reason>` line per reason), 2 = usage, an
unreadable file or malformed input (never a pass).

## Rules (the contract)

R0. Inputs. --ahead-by must hold one non-negative decimal integer (surrounding
    whitespace allowed), else exit 2. It is read first; the other files are read only
    when rule R1 does not apply, and then a missing or unreadable file, a files JSON
    that is not an array of objects each with a string `filename` and `status`, a
    base or head that is not UTF-8, or a malformed --open-prs-json is exit 2.

R1. SYNC. ahead_by == 0 means every commit of the PR head is already on main (a
    main -> staging sync PR): PASS, and nothing else is checked.

R2. LESSON-ONLY, the changed files (when ahead_by > 0). The list has fewer than 300
    entries (300 is the API's cap: a longer change cannot be listed completely). It
    has exactly one entry: `filename` skills/lessons/LESSONS.md, `status` modified, no
    `previous_filename` key. Any file under checks/drafts/ is refused as "needs the
    maintainer's review" (draft checks are code; this first version never auto-merges
    one). The `patch` field is never read: the change is computed from --base and --head.

R3. LESSON-ONLY, the change. Both texts are split on "\\n" only, so a CR, the final
    newline and every byte of every line count. The head must be the base with one or
    more lines INSERTED and nothing else: every base line appears in the head, in order
    and byte-identical, and the final-newline state is unchanged. At most 10 lines are
    inserted.

R4. LESSON-ONLY, each inserted line is a lessons table row:
    a. no control, format or line-separator character (Unicode Cc, Cf, Cs, Zl, Zp: a
       CR, a tab, an ANSI escape, U+2028, a bidi override);
    b. it starts with `|` and ends with an unescaped `|`, and is not a header or
       separator row;
    c. it sits directly after the last row of an existing lessons table: a table with a
       header row and a separator row, whose header's first column is `#` or `Id` and
       which has a Lesson or Rule column (lessons_check.header_columns), not marked
       `dev-brain:skip`, and whose rows all carry an id of one prefix. That table must
       hold the LAST row, in file order, whose first cell has that prefix (where
       lessons_check.append_row appends). Several inserted rows at one place are
       appended in order; a row mid-table, before the separator, after the blank line
       below a table, in prose, or in a new section is refused;
    d. it has the same number of cells as its table's header (lessons_check.split_cells)
       and no cell is empty;
    e. its id (first cell) is exactly the table's prefix plus the next number
       lessons_check.append_row would give: one more than the highest number of that
       prefix in the first cell of ANY `|` line of the base, of the inserted rows before
       it, or of lessons_check.RESERVED_IDS (dropped ids, e.g. B14 to B18, are never
       reused). So rows added in one PR number consecutively; no letter suffix;
    f. lessons_check.shape_findings finds nothing in the row text (hostnames, emails,
       tokens, private paths, the skip marker, ...). A refusal names the finding class
       and lessons_check's redacted form; the row itself is never printed;
    g. lessons_check.classify of its Lesson cell against the BASE file's lessons
       (lessons_check.parse_lessons) and against the rows inserted before it is not
       `duplicate`; `near` passes and is printed as a note for the batch review. A
       lesson with no words left after normalisation is refused;
    h. with --open-prs-json: no OTHER open lesson PR with a lower number holds the same
       lesson (lessons_check.pr_holding: dev-brain's own `lesson/...` branches only), so
       of two PRs with one lesson the older one wins.
    The head must also still parse (lessons_check.parse_file: no ParseError).

R5. Output. Every text that comes from the PR (file names, ids, lesson text, notes)
    is printed through shown(): control, format and line-separator characters become
    `?`, `::` and `##[` are broken up (no line can be a workflow command), `%` becomes
    `%25` (no `%0A` command escape), a run of three backticks is broken, and long values
    are cut. A refused row is never echoed; a passing row's id and the start of its
    Lesson cell are.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import unicodedata
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))   # -I drops the script's directory
import lessons_check as lc  # noqa: E402

LESSONS_PATH = "skills/lessons/LESSONS.md"
DRAFTS = "checks/drafts/"
FILES_CAP = 300
MAX_ROWS = 10
SHOWN_CAP = 200
ROW_ID = re.compile(r"([A-Z]{1,3})(\d+)")


class InputError(Exception):
    """Usage, an unreadable file or malformed input: exit 2."""


# ── printing ─────────────────────────────────────────────────────────────────
def _unsafe(ch: str) -> bool:
    # plan_lint.py's rule: Cc (C0, DEL, C1), Cf (bidi and other format characters),
    # Cs (a lone surrogate), Zl/Zp (U+2028, U+2029).
    return unicodedata.category(ch) in ("Cc", "Cf", "Cs", "Zl", "Zp")


def shown(value: object, limit: int = SHOWN_CAP) -> str:
    """A PR-derived string as printed: one line, no workflow command, no command escape."""
    text = "".join("?" if _unsafe(ch) else ch for ch in str(value))
    text = text.replace("%", "%25")
    while "::" in text or "##[" in text or "```" in text:
        text = text.replace("::", ": :").replace("##[", "# #[").replace("```", "`` `")
    if len(text) > limit:
        text = f"{text[:limit]}... [{len(text) - limit} more characters]"
    return text


# ── inputs ───────────────────────────────────────────────────────────────────
def read_bytes(path: str, what: str) -> bytes:
    try:
        return Path(path).read_bytes()
    except OSError as exc:
        raise InputError(f"{what}: cannot read {shown(path)} ({exc.__class__.__name__})") from exc


def read_utf8(path: str, what: str) -> str:
    try:
        return read_bytes(path, what).decode("utf-8")      # bytes as they are: no newline translation
    except UnicodeDecodeError as exc:
        raise InputError(f"{what}: not UTF-8") from exc


def read_ahead_by(path: str) -> int:
    raw = read_utf8(path, "--ahead-by").strip()
    if not re.fullmatch(r"[0-9]+", raw):
        raise InputError(f"--ahead-by: not a non-negative integer ({shown(raw, 40)!r})")
    return int(raw)


def read_files(path: str) -> list[dict]:
    try:
        data = json.loads(read_utf8(path, "--files"))
    except ValueError as exc:
        raise InputError("--files: not JSON") from exc
    if not isinstance(data, list) or not all(
            isinstance(f, dict) and isinstance(f.get("filename"), str) and isinstance(f.get("status"), str)
            for f in data):
        raise InputError("--files: not an array of changed-file objects with filename and status (an error body?)")
    return data


# ── the base file's tables ───────────────────────────────────────────────────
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


# ── the decision ─────────────────────────────────────────────────────────────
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


def check_files(files: list[dict]) -> list[str]:
    reasons = []
    if len(files) >= FILES_CAP:
        reasons.append(f"{len(files)} changed files: {FILES_CAP} or more cannot be listed completely by the API")
    for f in files:
        if f["filename"].startswith(DRAFTS):
            reasons.append(f"{shown(f['filename'])}: a draft check is code and needs the maintainer's review "
                           "(open it as a normal PR into main)")
    others = [f for f in files if f["filename"] != LESSONS_PATH and not f["filename"].startswith(DRAFTS)]
    for f in others[:20]:
        reasons.append(f"{shown(f['filename'])} changed: a lesson PR changes {LESSONS_PATH} only")
    if len(others) > 20:
        reasons.append(f"... and {len(others) - 20} more files outside {LESSONS_PATH}")
    mine = [f for f in files if f["filename"] == LESSONS_PATH]
    if not mine:
        reasons.append(f"{LESSONS_PATH} is not changed")
    for f in mine:
        if f["status"] != "modified":
            reasons.append(f"{LESSONS_PATH} has status {shown(f['status'])}, not modified")
        if "previous_filename" in f:
            reasons.append(f"{LESSONS_PATH} is renamed (from {shown(f['previous_filename'])})")
    if len(mine) > 1:
        reasons.append(f"{LESSONS_PATH} is listed {len(mine)} times")
    return reasons


def check_change(base_text: str, head_text: str, base_path: str, head_path: str,
                 prs: list[dict], pr_number: int | None) -> tuple[list[str], list[str], list[tuple[str, str]]]:
    """(refusal reasons, notes, [(id, row)] accepted) for the LESSONS.md change."""
    base, head = base_text.split("\n"), head_text.split("\n")
    added, missing = inserted(base, head)
    if missing is not None:
        return [f"base line {missing + 1} is changed or removed (or a line ending or the final newline "
                "changed): a lesson PR only inserts rows"], [], []
    if not added:
        return ["no line is inserted in LESSONS.md"], [], []
    if len(added) > MAX_ROWS:
        return [f"{len(added)} lines inserted: at most {MAX_ROWS} rows per PR"], [], []
    try:
        lc.parse_file(Path(head_path))
    except lc.ParseError:
        return ["the head LESSONS.md does not parse as a lessons file"], [], []
    corpus = lc.parse_lessons(Path(base_path))
    if not corpus:
        raise InputError("--base: no lesson rows (not the lessons file?)")
    by_point = {t.rows[-1] + 1: t for t in tables(base) if t.lessons and t.rows}
    reasons: list[str] = []
    notes: list[str] = []
    accepted: list[tuple[str, str]] = []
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
        accepted.append((rid, s))
    return reasons, notes, accepted


def decide(args: argparse.Namespace) -> int:
    ahead = read_ahead_by(args.ahead_by)
    if ahead == 0:
        print("Lesson gate: PASS (rule SYNC)")
        print("Every commit of the PR head is already on main (compare main...head: ahead_by 0); nothing else is checked.")
        return 0
    files = read_files(args.files)
    base_text = read_utf8(args.base, "--base")
    head_text = read_utf8(args.head, "--head")
    prs: list[dict] = []
    if args.open_prs_json is not None:
        if args.pr_number is None:
            raise InputError("--open-prs-json needs --pr-number")
        try:
            prs = lc.load_prs(Path(args.open_prs_json))
        except lc.ParseError as exc:
            raise InputError("--open-prs-json: not a `gh pr list --json number,headRefName,isCrossRepository,body` "
                             "array") from exc
    reasons = check_files(files)
    notes: list[str] = []
    accepted: list[tuple[str, str]] = []
    if not reasons:
        reasons, notes, accepted = check_change(base_text, head_text, args.base, args.head, prs, args.pr_number)
    if reasons:
        print(f"Lesson gate: REFUSED (rule LESSON-ONLY; the PR head has {ahead} commit(s) not on main)")
        for r in reasons:
            print(f"REFUSED: {r}")
        return 1
    print(f"Lesson gate: PASS (rule LESSON-ONLY): {len(accepted)} row(s) appended: "
          + ", ".join(shown(rid, 20) for rid, _ in accepted))
    for rid, s in accepted:
        lesson = lc.row_lesson(s)
        print(f"- {shown(rid, 20)}: {shown(lesson[1] if lesson else '', 160)}")
    for note in notes:
        print(f"note: {note}")
    if args.rows_out:
        Path(args.rows_out).write_text("".join(s + "\n" for _, s in accepted), encoding="utf-8")
    return 0


class Parser(argparse.ArgumentParser):
    def error(self, message: str) -> None:  # usage errors are exit 2
        self.print_usage(sys.stderr)
        print(f"lesson_gate.py: {shown(message)}", file=sys.stderr)
        sys.exit(2)


def main(argv: list[str] | None = None) -> int:
    ap = Parser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--files", required=True)
    ap.add_argument("--base", required=True)
    ap.add_argument("--head", required=True)
    ap.add_argument("--ahead-by", required=True)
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
