#!/usr/bin/env python3
"""lessons_check.py: the mechanical half of the lesson loop.

A lesson travels from a project to dev-brain's skills/lessons/LESSONS.md through
/dev-brain:promote-lesson, run by hand, by /dev-brain:save after a merge, or for
lines that the weekly sweep finds. This script makes the decisions a model
could get wrong, so none of them depends on the model noticing:

  shape   --text T | --text-file F
          Refuse a line that is not template-grade by shape: a hostname, a
          private URL or an IP address, an account or org id or cloud ARN, a
          connection string, an email address, a secret-looking token, a
          private path (/Users/<name>/, /home/<name>/, C:\\, \\\\server), an issue
          reference (owner/repo#n), a public side effect (a closing keyword,
          an @mention) or the skip marker. Exit 0 clean, 1 refused (one line per
          finding naming its class; a secret, an email, an id or a connection
          string is never echoed in full), 2 usage. It is a best-effort pattern
          filter, not a guarantee. Known passes, left to the model's read and the
          user's review: another organisation's repository inside a public URL, a
          single-label or name:port host (db-prod-01, postgres-primary:5432,
          grafana:3000), a two-label internal name on no known TLD
          (payments.billing), a bucket, project or region name, a phone or card
          number, a person's name, and any private fact in plain words. A line
          over MAX_LINE (20,000) characters, or a run of more than MAX_TOKEN
          (1,000) with no space, is refused outright. Tested speed (CPU time):
          200,000 characters of each filler in the speed test (letters, dots,
          digits, symbols, spaces, tabs, `fix `, the skip-marker prefix, ...)
          as ten lines just under MAX_LINE of words just under MAX_TOKEN, in
          under 2 s each.
  scan    --text-file F [F ...] [--gitleaks PATH] [--gitleaks-timeout S] [--forbid T ...]
          shape on each file, AND gitleaks (8.19.0 or later: `gitleaks stdin`)
          when one is found (PATH given, else `gitleaks` on PATH), fed each file
          on stdin with the plugin's own scripts/lessons-gitleaks.toml (the
          default rules; never the consumer's allow-list). Each --forbid text
          (case-insensitive, never echoed) found in a file is a "forbidden
          text" finding. One JSON line per file: {file, shape: ok|refused,
          findings, gitleaks: clean|leaks|failed|unavailable, rules (rule ids
          only, never the match), reason}. Then the REFUSED lines and a last
          line: `shape: OK; gitleaks: clean`, `shape: OK; gitleaks: not
          available (shape only): <reason>` (the caller shows it to the user),
          `scan: REFUSED ...` or `scan: gitleaks failed on <file>: <reason>`.
          Exit 0 only when shape passes and gitleaks is clean or unavailable
          (not installed or older than 8.19.0, decided by one `gitleaks
          version` probe per run); 1 when shape refuses, gitleaks finds a leak,
          or a gitleaks that answered the probe fails on a file (a crash, a
          timeout, no usable report: never clean); 2 usage.
          --gate-row F ..., --gate-message F ..., --gate-title F ... also hold
          those files to the Lesson gate's own rules (scripts/lesson_gate.py,
          its functions called, never copied): a row cell (one line; R1
          length and characters, R2 comment markers, R10 text that renders as
          something else, judged on the text as append writes it), a commit
          message and a PR title (rule MESSAGE: not empty, the cap, the
          characters). A finding's class is `gate <rule>`. A --gate-message or
          --gate-title file is shape- and gitleaks-scanned on
          lesson_gate.scanned_text, as the gate and its workflow scan it: the one
          whole `Co-Authored-By: <name> <noreply@anthropic.com>` line the gate
          allows is read without its address.
  dedupe  --lessons LESSONS.md [--also F ...] [--open-prs-json F] [--project-short S] --text T | --text-file F
          Compare one lesson with every row of the files given (table rows of
          every section, and bullet lines) and with the open lesson PRs
          (`gh pr list --json number,title,headRefName,isCrossRepository,body`
          output, read from a file: this script never calls the network).
          A second reading, the Lesson gate's R8 one (lesson_gate.plain: text in
          parentheses or links included), also counts as a duplicate (the sweep
          reads every line the same two ways).
          Prints JSON {verdict, nearest[3], own_pr}; own_pr is true when the
          open PR holding the lesson has a title ending in ` from <S>` (this
          project's own earlier lesson PR; the title is compared, never printed).
          Exit 0 new, 1 duplicate, 3 near (a person or the model reads the
          nearest rows and decides), 2 usage or parse error. A file that cannot
          be read or holds no lesson is exit 2, never "new".
  sweep   --project-lessons F [F ...] --lessons LESSONS.md [--open-prs-json F] [--json OUT]
          List the project's lesson lines that are neither duplicates of a
          dev-brain row nor held by an open dev-brain lesson PR. Markdown report
          on stdout, JSON to --json. Exit 0 nothing missed, 1 some missed,
          2 error. A missing project file is "no project lessons file" (exit 0:
          a new app has none).
          --count (not with --json): print only the number of missed lines,
          one integer and a newline, and exit 0 (2 on an error, with nothing on
          stdout). The same missed list, without the report or the per-line
          shape marks. The session-start hook's entry point: no lesson text
          ever reaches its output.
  origin  --repo OWNER/NAME --date D [--guard-conf F] [--path P:L] [--pr N] [--lesson-file F]
          What a lesson PR says about its source, as JSON {nickname, source,
          short, slug, origin, note}. With GUARD_PROJECT_NICKNAME in F (the
          committed guard.conf, parsed like hooks/lib/guard.sh guard_conf_all,
          never sourced): source, short and slug are the nickname's, and origin
          is `<nickname>, <date>` plus a story or bug id the lesson line itself
          carries; no path, line or PR number. Without it: source is owner/name,
          short the repository name, and origin
          `owner/name, date[, path:line][, PR #n]`, with a one-line note on how
          to set a nickname. Exit 2 on a malformed nickname, repo or date, and
          on a nickname that names the repository (equal, after the slug's
          normalisation, to the bare name or to owner/name, or containing the
          bare name), and, without a nickname, on a repository name that gives
          an empty slug (no letter or digit: no lesson branch name).
  append  --lessons LESSONS.md --prefix P --lesson T|--lesson-file F --origin O --prevents R|--prevents-file F
          Append one row to the section whose ids carry prefix P, with the next
          id never used in the file (an id named anywhere in it, prose
          included, counts as used: a dropped id is never reused). Changes no
          other line. Prints the id. Exit 2 on an unknown prefix or a
          multi-line field. Pass lesson text in a file: the guard hooks read a
          command's text, and a lesson that mentions a command can trip them.
  added-lines --diff-file F [--path P]
          The lesson lines (table rows, bullets) a unified diff adds, as JSON
          [{path, line, id, text}] with line numbers in the new file; used by
          /dev-brain:save Step 11a on the merged PR's diff. Exit 2 when F is
          not a diff. --expect N: exit 2 unless exactly N lines are added.
          --write-rows DIR (needs --file; exit 2 without it): each row's cells,
          read from the diff's own + line (the staged text), to DIR/row-<id>.txt
          (lesson), DIR/row-<id>.origin.txt and DIR/row-<id>.prevents.txt (DIR
          new, or holding only row files, which are replaced), after the Lesson
          gate's R1, R2 and R10 on each whole row (exit 1, `REFUSED <id>: ...`,
          no file written). Exit 2, nothing written, when the file's line at
          that number is not the diff's line (the working tree changed after
          `git add`) or a row has other than the 4 cells append writes.
  lesson-text --file F --line N --out OUT
          The lesson that starts on line N of F, as parse_file reads it (a
          Lesson cell, or a bullet with its continuation lines joined by one
          space), to OUT. Exit 2 when no lesson starts there.
  same-text --rows-dir DIR --row LESSON ORIGIN PREVENTS ROW [--row ...]
          Each shown file (the lesson line, the origin string, the preventing
          rule), escaped as append writes it (every `|` as `\\|`), equals its
          staged cell (ROW = DIR/row-<id>.txt of --write-rows, and its .origin
          and .prevents files), and every row of DIR is given exactly once.
          Exit 0 all equal, 1 a difference or a row not compared once.
  manifest --write M FILE... | --verify M [--same A B]... [--same-dir A B]...
          The sha256 of every file that leaves, written after the final scan;
          --verify proves none changed since (the user's yes covers exactly
          those bytes), that A and B are identical, and that every file of
          directory A is a confirmed file and identical in directory B.
          --write refuses a symlink. Exit 0, 1 changed, 2 usage.
  cleanup PATH... | --stale TOP
          Remove promote-lesson's own scratch paths (absolute mktemp names,
          promote-lesson.XXXXXX or .dev-brain-promote.XXXXXX, a regular file or
          a directory that is empty or holds `kept/` or `.git/`, never a
          symlink; any other path is exit 2 and nothing is removed), or such
          TOP/.dev-brain-promote.XXXXXX clones older than a day (each printed).

A table whose header row carries the marker below, or whose header follows a
line holding only that marker, is not a table of lessons. A line carrying
`<!-- dev-brain:skip <reason> -->` is not a lesson for this
script (a project-only rule, or one already covered by a dev-brain row): the
sweep never reports it and dedupe never matches it.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path

# ── similarity thresholds ────────────────────────────────────────────────────
# Scores are over normalised token sets (see tokens()): J is the Jaccard index
# |A & B| / |A | B|, C the containment |A & B| / min(|A|, |B|).
# Tuned on real rows (2026-12-03): the 175 rows of the origin project's own
# lessons file that dev-brain's LESSONS.md generalised under the same id, each
# compared with its dev-brain row (a reworded copy) and with every other row
# (a different lesson).
#   - Reworded copies: 168 of 175 are DUPLICATE (J >= 0.50); 6 are NEAR with
#     J 0.35 to 0.47 and C 0.58 to 0.73 (vendor names replaced by roles: O16,
#     L6, P10, B4, B10, C7), and one, C19, is NEW (J 0.16): dev-brain rewrote
#     it into a different rule, so NEW is the right answer.
#   - Different lessons (each origin row against every OTHER dev-brain row):
#     0 DUPLICATE, 8 NEAR, 167 NEW; the highest pair is J 0.38 / C 0.73 (D5 vs
#     B3, two rows that do say nearly the same thing), then 0.38/0.67 (B20 vs
#     S1), 0.33/0.70, 0.31/0.56, 0.27/0.57; the rest are below 0.26.
#   - dev-brain's own 183 rows against each other: 0 DUPLICATE, 8 NEAR.
# So DUPLICATE needs J >= 0.50, or J >= 0.42 with C >= 0.75 (a reworded copy
# that dropped or added a clause); no pair of distinct rows reaches either, and
# test_no_shipped_row_is_a_duplicate_of_another pins that on the live file.
# NEAR (a person decides) starts at J >= 0.25 or C >= 0.55 with at least 4
# shared tokens: the generalised rows and the related-but-different pairs land
# there, a lesson that only shares a topic word ("pipefail", "webhook") does not.
DUP_J = 0.50
DUP_J_WITH_C = 0.42
DUP_C = 0.75
NEAR_J = 0.25
NEAR_C = 0.55
NEAR_MIN_SHARED = 4
# A lesson is held by an open PR when the PR's title + body contain this share
# of the lesson's tokens (promote-lesson puts the line verbatim under ## Lesson).
PR_CONTAINS = 0.85

SKIP_MARK = re.compile(r"<!--[ \t]{0,20}dev-brain:skip\b[^>]{0,500}-->", re.I)   # bounded: linear on a long line
ID_RE = re.compile(r"^[A-Z]{1,3}\d+[a-z]?$")

STOP = set("""
a an the and or but if then else when while of to in on at by for with from into onto over under as
is are was were be been being it its it's this that these those there here which who whom whose what
where how why not no nor so than too very can could should would will shall may might must do does did
done has have had having i we you they he she them our your their us me my one any all each every both
either neither some such only own same other another also just more most less least before after above
below again further once out up down off about against between through during via per vs etc eg ie
never always use used get gets got make makes made let lets new now still even yet first
""".split())


class ParseError(Exception):
    pass


@dataclass
class Entry:
    id: str
    text: str
    path: str
    line: int


# ── parsing ──────────────────────────────────────────────────────────────────
def split_cells(line: str) -> list[str]:
    """Cells of a Markdown table row; a `|` inside backticks or escaped is text."""
    s = line.strip()
    if s.startswith("|"):
        s = s[1:]
    if s.endswith("|") and not s.endswith("\\|"):
        s = s[:-1]
    cells, cur, tick, i = [], "", False, 0
    # An unbalanced backtick protects nothing (else every later | would be text).
    spans = len(re.findall(r"`", s.replace("\\|", ""))) % 2 == 0
    while i < len(s):
        c = s[i]
        if c == "\\" and i + 1 < len(s) and s[i + 1] == "|":
            cur += "\\|"
            i += 2
            continue
        if c == "`" and spans:
            tick = not tick
        if c == "|" and not tick:
            cells.append(cur.strip())
            cur = ""
        else:
            cur += c
        i += 1
    cells.append(cur.strip())
    return cells


def is_separator(cells: list[str]) -> bool:
    return bool(cells) and all(re.fullmatch(r":?-{3,}:?", c) for c in cells if c) and any(cells)


def header_columns(cells: list[str]) -> tuple[int | None, int | None]:
    """(id column, lesson column) of a table header row: the id column is `#` or
    `Id`, the lesson column is named Lesson(s) or Rule(s). A one-column table's
    only column is its lesson column."""
    low = [c.strip().strip("*").lower() for c in cells]
    id_col = next((i for i, c in enumerate(low) if c in ("#", "id")), None)
    les = next((i for i, c in enumerate(low) if re.fullmatch(r"lessons?|rules?", c)), None)
    if les is None and len(cells) == 1:
        les = 0
    return id_col, les


def row_lesson(line: str) -> tuple[str | None, str] | None:
    """(id, lesson) of a table row seen WITHOUT its header (a diff hunk): an id
    first cell means the lesson is the second cell. A header or separator is None."""
    cells = split_cells(line)
    if not cells or is_separator(cells):
        return None
    first = cells[0]
    if first.lower() in ("#", "id", "lesson", "rule"):
        return None
    if ID_RE.match(first) and len(cells) >= 2:
        return first, cells[1]
    return None, first


def read_text(path: Path) -> str:
    try:
        return path.read_text(encoding="utf-8")
    except FileNotFoundError as exc:
        raise ParseError(f"{path}: no such file") from exc
    except (OSError, UnicodeDecodeError) as exc:
        raise ParseError(f"{path}: cannot read as UTF-8 ({exc})") from exc


def parse_lessons(path: Path) -> list[Entry]:
    return parse_file(path)[0]


# A line that looks like a table row (two or more " | " separators, or an indented
# or pipe-less row) or a list bullet that is not read as a lesson, header,
# separator or skip-marked line is "unparsed": the sweep never calls a file clean
# while it has one (verifier N6).
LOOKS_LIKE_ROW = re.compile(r"\S.*\s\|\s.*\s\|\s|^\s+\|")
LOOKS_LIKE_BULLET = re.compile(r"^\s*[-*+]\s+\S")


def parse_file(path: Path) -> tuple[list[Entry], list[Entry], int]:
    """(lessons, unparsed lines, skip-marked lessons) of a Markdown file."""
    entries, unparsed, skipped = [], [], [0]

    def note_unparsed(n: int, line: str) -> None:
        unparsed.append(Entry(f"{Path(path).name}:{n}", line.strip(), str(path), n))

    got = _parse(path, entries, note_unparsed, skipped)
    return got, unparsed, skipped[0]


def _parse(path: Path, entries: list, note_unparsed, skipped: list) -> list[Entry]:
    """Every lesson in a Markdown file: the rows of every table (the lesson is the
    column its header names Lesson or Rule, the id the `#` column), and top-level
    `-`/`*` bullets with their indented continuation lines. Fenced code, numbered
    lists, headings and prose are not lessons. A table with no Lesson or Rule
    column (and more than one column), a row outside a table with a header, or
    an unclosed code fence is a ParseError: never a silently empty result."""
    text = read_text(Path(path))
    name = Path(path).name
    fence = 0
    bullet: Entry | None = None
    lines = [raw.rstrip() for raw in text.splitlines()]
    cols: tuple[int | None, int] | None = None   # the current table's (id, lesson) columns

    def flush() -> None:
        nonlocal bullet
        if bullet is not None and SKIP_MARK.search(bullet.text):
            skipped[0] += 1
        elif bullet is not None:
            bullet.text = re.sub(r"\s+", " ", bullet.text).strip()
            if bullet.text:
                entries.append(bullet)
        bullet = None

    i = 0
    while i < len(lines):
        n, line = i + 1, lines[i]
        i += 1
        if line.lstrip().startswith("```"):
            flush()
            fence = 0 if fence else n
            continue
        if fence:
            continue
        if line.startswith("|"):
            flush()
            cells = split_cells(line)
            nxt = split_cells(lines[i]) if i < len(lines) and lines[i].startswith("|") else []
            if nxt and is_separator(nxt):        # a header row
                prev = next((x for x in reversed(lines[:n - 1]) if x.strip()), "")
                if SKIP_MARK.search(line) or SKIP_MARK.fullmatch(prev.strip()):
                    cols = (None, -1)            # a whole table marked as not lessons
                    i += 1
                    continue
                id_col, les = header_columns(cells)
                if les is None:
                    raise ParseError(f"{path}:{n}: a table with no Lesson or Rule column ({' | '.join(cells)})")
                cols = (id_col, les)
                i += 1
                continue
            if cols is None:
                raise ParseError(f"{path}:{n}: a table row with no header row above it")
            id_col, les = cols
            if les < 0:
                skipped[0] += 1
                continue
            lesson = cells[les] if les < len(cells) else ""
            rid = cells[id_col] if id_col is not None and id_col < len(cells) and ID_RE.match(cells[id_col]) else None
            if SKIP_MARK.search(line):
                skipped[0] += 1
                continue
            if not lesson.strip():
                note_unparsed(n, line)
                continue
            entries.append(Entry(rid or f"{name}:{n}", lesson, str(path), n))
            continue
        if cols is not None and "|" in line and not SKIP_MARK.search(line):
            note_unparsed(n, line)             # a row of the table above that lost its leading pipe
            cols = None
            continue
        cols = None
        m = re.match(r"^[-*] +(.*)$", line)
        if m:
            flush()
            bullet = Entry(f"{name}:{n}", m.group(1), str(path), n)
            continue
        if bullet is not None and line.startswith((" ", "\t")) and line.strip() and not LOOKS_LIKE_ROW.search(line):
            bullet.text += " " + line.strip()
            continue
        flush()
        if (LOOKS_LIKE_ROW.search(line) or LOOKS_LIKE_BULLET.match(line)) and not SKIP_MARK.search(line):
            note_unparsed(n, line)
    flush()
    if fence:
        raise ParseError(f"{path}:{fence}: a code fence that is never closed")
    return entries


# ── normalisation and scoring ────────────────────────────────────────────────
PROVENANCE = re.compile(r"\([^()]*(\d{4}-\d{2}-\d{2}|\bbug-\d|#\d|\bstory-\d|\bbatch-\d)[^()]*\)", re.I)


def tokens(text: str) -> set[str]:
    t = SKIP_MARK.sub(" ", text)
    t = re.sub(r"<!--.*?-->", " ", t)
    t = PROVENANCE.sub(" ", t)                         # "(origin bug-617, 2026-10-24)"
    t = re.sub(r"https?://\S+", " ", t)
    t = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", t)     # [text](link) -> text
    t = re.sub(r"\b\d{4}-\d{2}-\d{2}\b", " ", t)       # dates
    t = re.sub(r"\b[A-Z]{1,3}\d+[a-z]?\b", " ", t)     # row ids: P32, C1, L9
    t = t.lower()
    t = re.sub(r"\b(bug|story|epic|batch|release|pr|run|issue)[- ]?#?\d[\w-]*", " ", t)
    t = re.sub(r"#\d+", " ", t)
    out: set[str] = set()
    for w in re.findall(r"[a-z][a-z0-9]*", t):
        if w in STOP or len(w) < 2:
            continue
        for suf in ("ing", "ed", "es", "s"):
            if len(w) > 4 and w.endswith(suf) and not w.endswith("ss"):
                w = w[: -len(suf)]
                break
        if len(w) > 3 and w.endswith("e"):
            w = w[:-1]
        out.add(w)
    return out


def scores(a: set[str], b: set[str]) -> tuple[float, float, int]:
    inter = len(a & b)
    union = len(a | b)
    small = min(len(a), len(b))
    return (inter / union if union else 0.0, inter / small if small else 0.0, inter)


def candidate_text(text: str) -> str:
    """A candidate given as a whole table row or bullet compares its lesson only."""
    s = text.strip()
    if s.startswith("|"):
        got = row_lesson(s)
        if got is not None:
            return got[1]
    m = re.match(r"^[-*] +(.*)$", s, re.S)
    return m.group(1) if m else s


# tokens() of each corpus row, by its text: a sweep classifies every project line against
# the same rows, and tokens() is a pure function of the text (read only, never mutated).
_ROW_TOKENS: dict[str, set[str]] = {}


def row_tokens(text: str) -> set[str]:
    got = _ROW_TOKENS.get(text)
    if got is None:
        got = _ROW_TOKENS[text] = tokens(text)
    return got


def classify(text: str, entries: list[Entry]) -> tuple[str, list[dict]]:
    a = tokens(candidate_text(text))
    if not a:
        raise ParseError("the lesson has no words left after normalisation")
    ranked = []
    for e in entries:
        j, c, inter = scores(a, row_tokens(e.text))
        ranked.append((j, c, inter, e))
    ranked.sort(key=lambda r: (r[0], r[1]), reverse=True)
    verdict = "new"
    if ranked:
        j, c, inter, _ = ranked[0]
        if j >= DUP_J or (j >= DUP_J_WITH_C and c >= DUP_C):
            verdict = "duplicate"
        elif any((rj >= NEAR_J or rc >= NEAR_C) and ri >= NEAR_MIN_SHARED for rj, rc, ri, _ in ranked[:3]):
            verdict = "near"
    nearest = [{"id": e.id, "score": round(j, 3), "containment": round(c, 3), "text": e.text,
                "source": f"{e.path}:{e.line}"} for j, c, _, e in ranked[:3]]
    return verdict, nearest


def load_prs(path: Path | None) -> list[dict]:
    """Open PRs as `gh pr list --json number,title,headRefName,isCrossRepository,body` prints
    them (the title is optional). A record without the branch fields is refused (exit 2),
    never counted."""
    if path is None:
        return []
    try:
        data = json.loads(read_text(path))
    except ValueError as exc:
        raise ParseError(f"{path}: not JSON ({exc})") from exc
    ok = isinstance(data, list) and all(
        isinstance(p, dict) and isinstance(p.get("number"), int) and isinstance(p.get("headRefName"), str)
        and isinstance(p.get("isCrossRepository"), bool) and isinstance(p.get("body") or "", str)
        and isinstance(p.get("title") or "", str) for p in data)
    if not ok:
        raise ParseError(f"{path}: not a `gh pr list --json number,headRefName,isCrossRepository,body` array "
                         "(an error body, or a record without its branch fields)")
    return data


def lesson_section(body: str) -> str:
    """The text under a PR body's `## Lesson` heading, up to the next heading (CRLF and
    CR line ends read as LF)."""
    body = body.replace("\r\n", "\n").replace("\r", "\n")
    m = re.search(r"^##[ \t]+Lesson[ \t]*$(.*?)(?=^#{1,6}[ \t]|\Z)", body, re.M | re.S)
    return m.group(1) if m else ""


# promote-lesson writes a near lesson's added rule after it: `(Adds to <id>: ...)`. It is the
# PR's note, not the lesson, so it is not scored.
ADDS_TO = re.compile(r"\s*\(Adds to [A-Z]{1,3}\d+[a-z]?:.*\)\s*$")
PR_SECTION_LINES = 10      # lesson_gate.MAX_ROWS: a lesson PR carries at most this many lessons


def pr_holding(text: str, prs: list[dict]) -> int | None:
    """The number of an open PR that already carries this lesson, or None.

    Only dev-brain's own lesson branches count (head repo == base repo, head ref
    `lesson/...`): anyone can open a fork PR whose title says docs(lessons), and a
    body stuffed with every word of the corpus would otherwise "hold" any lesson
    (2026-12-03 security review P1-1). The lesson must match the body's `## Lesson`
    section by the same DUPLICATE rule as a row, not merely be contained in it: the whole
    section, or one line of it (a PR that appends several rows lists one lesson per line).
    Only the section's first PR_SECTION_LINES non-blank lines are read, each without an
    `(Adds to <id>: ...)` note, and one line holds a lesson only when it also shares at
    least NEAR_MIN_SHARED tokens with it (a short line such as "See the PR below." holds
    nothing)."""
    a = tokens(candidate_text(text))
    if not a:
        return None
    for p in prs:
        if p["isCrossRepository"] or not p["headRefName"].startswith("lesson/"):
            continue
        lines = [ADDS_TO.sub("", ln) for ln in lesson_section(p.get("body") or "").split("\n") if ln.strip()]
        lines = lines[:PR_SECTION_LINES]
        # The whole section (one lesson), then each of its lines (a PR carrying several
        # lessons lists one per line): each is judged by the same DUPLICATE rule.
        for n, part in enumerate(["\n".join(lines)] + lines):
            j, c, inter = scores(a, tokens(part))
            if n and inter < NEAR_MIN_SHARED:
                continue
            if j >= DUP_J or (j >= DUP_J_WITH_C and c >= DUP_C):
                return p["number"]
    return None


def corpus(lessons: Path, also: list[Path]) -> list[Entry]:
    entries = parse_lessons(lessons)
    if not entries:
        raise ParseError(f"{lessons}: no lesson rows found; refusing to call anything new")
    for f in also:
        entries += parse_lessons(f)
    return entries


# ── shape ────────────────────────────────────────────────────────────────────
# The mechanical barrier before a line goes to a PUBLIC PR (with gitleaks behind
# it in `scan`, and the user's yes to everything that leaves after both), so it
# refuses too much rather than too little: a refusal costs one manual promotion,
# a miss publishes private data (security review P1-2).
# It is a best-effort pattern filter, NOT a guarantee. Known passes, left to the
# model's own read in promote-lesson step 3 and to the user, who confirms every
# lesson before it is published (the full list is in the module docstring): another
# organisation's repository named inside a public
# URL (`https://github.com/<org>/<private repo>/issues/12`), a phone or card
# number, a person's or customer's name, and any private fact written as plain
# words.
PUBLIC_HOSTS = {
    "github.com", "docs.github.com", "code.claude.com", "docs.claude.com", "docs.anthropic.com",
    "docs.python.org", "developer.mozilla.org", "owasp.org", "www.rfc-editor.org", "datatracker.ietf.org",
    "semver.org", "keepachangelog.com", "www.shellcheck.net",
}
EXAMPLE_DOMAIN = re.compile(r"(^|\.)(example\.(com|org|net)|example|invalid|test|localhost)$")
# A dotted name whose last label is one of these is a file name or code, not a host.
FILE_EXT = set("""
md mdx txt json jsonc yml yaml toml ini cfg conf lock py pyi pyc sh bash zsh ts tsx js jsx mjs cjs css scss html htm
sql prisma rb go rs java kt swift xml csv tsv log svg png jpg jpeg gif webp ico pdf zip gz tgz tar whl env example
template sample bak orig tmp d c h cc cpp hpp cs php pl pm lua r ipynb vue svelte map snap gitignore gitkeep
semgrepignore secretlintrc secretlintignore gitleaks dockerignore dockerfile mypy pytest cfg spec test config mov
""".split())
# File extensions that are also top-level domains: with three or more labels
# (`billing.acme.pl`, `portal.acme.sh`, `x.acme.zip`) such a name is a host unless
# it sits in a path or carries a code-file label (`vite.config.ts`, `index.d.ts`).
EXT_TLDS = {"pl", "rs", "cc", "sh", "md", "zip", "py", "mov", "cs", "pm", "rb", "go", "ts", "js", "re", "so", "do", "mk"}
CODE_FILE_LABELS = {"test", "spec", "config", "example", "sample", "template", "min", "d", "module", "stories",
                    "setup", "local", "dev", "prod", "lock", "schema", "types", "conf", "service", "controller"}
# Hosts always: the private-network suffixes.
INTERNAL_TLDS = {"internal", "local", "corp", "priv", "private", "lan", "intranet", "intra", "home", "svc", "cluster", "arpa"}
TLDS = set("""
com net org edu gov mil int cloud systems prod staging io ai app dev sh me tech site online info biz xyz co name page
link live zone tools software digital solutions works company world today services network host hosting store shop
blog news email aws azure team club pro tv cc global group center agency consulting zip mov
""".split()) | INTERNAL_TLDS
# Two-letter labels that are code words or file types: a two-label name ending in
# one (`CLAUDE.md`, `x.py`, `user.id`) is not a host.
CODE_WORD_CC = set("id is in it to do at as by no me us so py sh js ts md rb go rs cs pl pm mk el gz db re os".split())
# Two-label names that read as hosts but are well-known library or code names.
CODE_NAMES = {"socket.io", "request.app", "logger.info", "user.name", "logger.warn", "console.info", "app.info",
              "flask.app", "fastapi.app", "express.app", "next.app"}
# One rule for every credential syntax (gate review S1), in three steps:
#   1. NAME: a credential word (CRED_WORD) and the identifier part around it, letters,
#      digits, `_` and `-` (`DB_PASSWORD`, `--api-key`, `x-api-key`). A dot ends a part, so
#      in `auth.password=` and `this.credentials.secret =` each part is a name of its own
#      and the LAST one, the one right before the introducer, is judged (gate P1-1).
#      `auth` counts only as a whole name part (never `author`, `oauth`), `pass` only after
#      `_`, `-` or a quote (`DB_PASS`, `"pass"`), never the word "pass".
#   2. INTRODUCER: any mix of quotes, backslashes, `=`, `:`, `>` and spaces. A quote that
#      closes the name's own quotes or code span (`"password":`, `` `API_KEY` ``) is not the
#      value's; a quote or backtick that ENDS the introducer opens the value, which is then
#      quoted (`password "x"`, `` the password `x` ``, `\"password\": \"x\"`). After `>`, the
#      name is a tag when the whole tag name (letters, digits, `_ . : -`) starts at a `<`
#      (`<db.password>`, `<wsse:Password>`), else it ends a placeholder (`<realistic password>`).
#   3. VALUE (_secret_value): never a placeholder, a variable or an environment/secret-store
#      read, each matched as the WHOLE value (`$DB_PASSWORD`, `os.environ["X"]`,
#      `process.env.X`); always a secret when quoted, inside a tag or after `=`; after a flag,
#      a quoted key, a name alone in a code span or `:`, a secret when it mixes letters with
#      digits or symbols, or (after a password-type name) is digits only, 6 or more, or a single
#      non-prose word (`--password hunter`, `password: correcthorse`); in plain prose ("the
#      token X"), a letters-and-digits value of 6 or more that is not a known technical term
#      (`sha256`). A name ending in -file, -env, -helper, ... (`--password-file /run/secrets/db`)
#      names where the value comes from: a path or a plain name passes, a secret-like value not.
CRED_WORD = re.compile(
    r"password|passwd|pwd|passphrase|secret|token|api[ _-]?key|apikey|access[_-]?key|signing[_-]?key|"
    r"encryption[_-]?key|private[_-]?key|client[_-]?secret|credentials?|bearer|"
    r"(?<![A-Za-z0-9])auth(?![A-Za-z0-9])|(?<=[_\"'-])pass(?![A-Za-z0-9])", re.I)
NAME_CHARS = frozenset("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
TAG_CHARS = NAME_CHARS | frozenset(".:")
QUOTES = "\"'`"
CRED_INTRO = re.compile(r"[\"'`\\\s=:>]+")
PASSWORD_NAME = re.compile(r"(?:password|passwd|pwd|passphrase|pass)$", re.I)
# A name that says where the value comes from, not the value: --password-file, --password-stdin, TOKEN_ENV.
REFERENCE_NAME = re.compile(r"[_-](?:file|path|stdin|env|helper|cmd|command|dir|header|field)$", re.I)
PLACEHOLDER = re.compile(
    r"(<[^>]*>|\$\{\{.*|x{3,}|\*{3,}|\.{3}|…|true|false|yes|no|required|optional|"
    r"none|null|empty|redacted|changeme|placeholder|example|read|write|unset|\S{0,3})$", re.I)
VARIABLE = re.compile(r"\$\{?[A-Za-z_][A-Za-z0-9_]*\}?|\$\(.*\)?|%\w+%")
# A read from the environment or a secret store, as code, matched as the whole value:
# os.environ[...], process.env.X, import.meta.env.X, System.getenv(...), ENV[...], secrets.X.
CODE_REF = re.compile(r"(?:[A-Za-z_$][\w$]*\.)+(?:env|environ)(?:\.[A-Za-z_$][\w$]*|[\[(].*)?|"
                      r"(?:[A-Za-z_$][\w$]*\.)*(?:getenv|ENV|environ)[\[(].*|(?:secrets|vars)\.[A-Za-z_]\w*")
# Words that follow a credential name in prose ("the --password flag", "password: confirmation").
PROSE = STOP | set("""because instead flag flags option options prompt prompts argument arguments parameter
parameters field fields value values input inputs confirmation setting settings variable helper manager
string str text bytes stored hashed salted encrypted masked redact rotate rotated prints file files logged hidden
""".split())
# Technical terms with letters and digits that follow a credential name in prose ("the token sha256 digest").
TERMS = set("""sha1 sha224 sha256 sha384 sha512 md5 base32 base64 utf8 utf16 x509 ipv4 ipv6 oauth2 http2 http3
aes128 aes256 rsa2048 rsa4096 ed25519 hs256 hs512 rs256 es256 pbkdf2 argon2 argon2id bcrypt2 tls12 tls13
""".split())
# Clients whose -u user:pass / -p<password> options carry a credential with no keyword (S2).
# Only the options AFTER the client name, up to the end of its command, are read.
CRED_CLIENTS = re.compile(r"\b(?:curl|wget|mysql|psql|mongo|mongosh|redis-cli|docker|podman|ssh|scp|sshpass|ftp|lftp|"
                          r"smbclient|az|aws|gcloud|kubectl|helm)\b(?:[^`;|&\n.]|\.(?!\s|$))*")
VALUE_WINDOW = 200     # a credential value is read from at most this many characters
MAX_TOKEN = 1000       # a lesson has no word this long: a longer run of non-space characters is refused outright
MAX_LINE = 20_000      # nor a line this long (whitespace included): a longer line is refused outright


def _cred_value(text: str, pos: int, quote: str | None) -> tuple[str, bool] | None:
    """(value, quoted) of the token at text[pos:], read within VALUE_WINDOW characters; `quote`
    is the quote character that opened it (the last character of the introducer), if any."""
    after = text[pos:pos + VALUE_WINDOW]
    if after.startswith("${{"):
        return after, False                          # a workflow expression: a placeholder
    if not after:
        return None                                  # the name ends the text: no value follows
    if quote:
        end = after.find(quote)
        if end < 0:
            m = re.match(r"\S+", after)
            return (m.group(0), True) if m else None
        return after[:end].rstrip("\\"), True
    if after.startswith("<"):
        end = after.find(">")
        return (after[: end + 1], False) if end >= 0 else None
    m = re.match(r"[^\s`'\",;)<}\]]+", after)
    return (m.group(0).rstrip(".:"), False) if m else None


def _secret_value(name: str, sep: str, val: str, quoted: bool, keyed: bool) -> bool:
    """Step 3 of the credential rule above."""
    if not val or PLACEHOLDER.fullmatch(val) or VARIABLE.fullmatch(val) or CODE_REF.fullmatch(val):
        return False
    if val.startswith("-") and "=" not in sep and not quoted:
        return False                                 # the next flag
    alpha, digit = re.search(r"[A-Za-z]", val), re.search(r"\d", val)
    symbol = re.search(r"[^A-Za-z0-9]", val.strip("()"))
    if REFERENCE_NAME.search(name):                  # --password-file, TOKEN_ENV: a path or a name passes
        return bool(alpha and (digit or symbol) and "/" not in val and not re.fullmatch(r"[A-Za-z_.-]+", val))
    if quoted or "=" in sep:
        return True
    pw = PASSWORD_NAME.search(name)
    if not keyed:                                    # plain prose
        return bool(alpha and digit and len(val) >= 6 and val.lower() not in TERMS)
    if alpha and (digit or symbol):
        return True                                  # hunter2, correct-horse-battery
    if pw and val.rstrip(">").isdigit() and len(val.rstrip(">")) >= 6:
        return True
    return bool(pw and val.isalpha() and len(val) >= (4 if name.startswith("-") else 8) and val.lower() not in PROSE)


def _credentials(text: str) -> list[str]:
    """Every `name <introducer> value` span the credential rule refuses, left to right, in linear time."""
    spans, pos = [], 0
    while True:
        m = CRED_WORD.search(text, pos)
        if not m:
            return spans
        i, j = m.start(), m.end()
        while i > 0 and text[i - 1] in NAME_CHARS:
            i -= 1
        while j < len(text) and text[j] in NAME_CHARS:
            j += 1
        pos = j                                      # the next name starts after this one
        name = text[i:j]
        intro = CRED_INTRO.match(text, j)
        if not intro:
            continue                                 # `secrets.X` goes on: no value here
        sep, start = intro.group(0), intro.end()
        before = text[i - 1] if i else ""
        if sep.startswith(">"):
            k = i
            while k > 0 and i - k < VALUE_WINDOW and text[k - 1] in TAG_CHARS:
                k -= 1
            if not (k > 0 and text[k - 1] == "<"):
                continue                             # the end of a placeholder (`<realistic password>`)
            inner = re.match(r"([^<\s][^<]*)</", text[j + 1:j + 1 + VALUE_WINDOW])
            if inner and _secret_value(name, "=", inner.group(1), True, True):
                spans.append(text[i:j + 1 + inner.end()])
            continue
        own = sep.lstrip("\\")
        spanned = bool(before) and before in QUOTES and own.startswith(before)
        rest = own[1:] if spanned else sep           # the introducer after the name's own closing quote
        if not rest:
            continue                                 # `--password`. or "token", : the name alone
        quote = rest[-1] if rest[-1] in QUOTES else None
        keyed = spanned or name.startswith("-") or bool(re.search(r"[\"':]", rest))
        got = _cred_value(text, start, quote)
        if got and _secret_value(name, rest, got[0], got[1], keyed):
            spans.append(text[i:start + len(got[0]) + (1 if got[1] and quote else 0)])


def _client_credentials(text: str) -> list[str]:
    """-u user:pass and -p<password> after a database, container or cloud client's name (S2)."""
    spans = []
    for c in CRED_CLIENTS.finditer(text):
        for m in re.finditer(r"(?<!\S)(?:-u|--user)[ =](\S+)|(?<!\S)-p(\S+)|(?<!\S)-p\s+(\S+)", c.group(0)):
            if m.group(1):
                user, _, pw = m.group(1).strip("\"'").partition(":")
                if pw and not (VARIABLE.match(pw) or PLACEHOLDER.fullmatch(pw)):
                    spans.append(m.group(0))
                continue
            v = (m.group(2) or m.group(3)).strip("\"'")
            if not re.search(r"[A-Za-z]", re.sub(r"/(?:tcp|udp)\b", "", v)) or VARIABLE.match(v) \
                    or PLACEHOLDER.fullmatch(v) or v.startswith("-") or v.lower() in PROSE:
                continue                             # a port (-p 8080:8080), a flag, a variable
            spans.append(m.group(0))
    return spans


def _redact(v: str) -> str:
    return f"{v[:4]}... ({len(v)} characters)"


def _transitions(w: str) -> int:
    def cls(c: str) -> int:
        return 0 if c.islower() else 1 if c.isupper() else 2 if c.isdigit() else 3
    return sum(cls(a) != cls(b) for a, b in zip(w, w[1:]))


def _private_host(host: str) -> bool:
    host = host.lower().strip(".")
    return host not in PUBLIC_HOSTS and not EXAMPLE_DOMAIN.search(host)


def _is_host(name: str, in_path: bool) -> bool:
    low = name.lower().strip("._-")
    labels = low.split(".")
    last = labels[-1]
    if len(labels) < 2 or not _private_host(low):
        return False
    if last in INTERNAL_TLDS:
        return True
    if len(labels) == 2:
        if low in CODE_NAMES or last in FILE_EXT and last not in {"zip", "mov"} or last in CODE_WORD_CC:
            return False
        return last in TLDS or len(last) == 2
    if last in FILE_EXT:
        if last not in EXT_TLDS:
            return False
        return not in_path and not any(lab in CODE_FILE_LABELS for lab in labels[1:-1])
    return last in TLDS or len(last) == 2


NON_SPACE = re.compile(r"\S*")
MAX_FINDINGS = 50      # a refusal lists at most this many findings (each one rewrites the text)


class _Enough(Exception):
    pass


DOC_IPV4_NETS = {(192, 0, 2), (198, 51, 100), (203, 0, 113)}   # RFC 5737, reserved for examples


def _doc_ipv4(groups: tuple) -> bool:
    """True only for four canonical decimal octets (0-255, no leading zero) in a documentation /24."""
    if len(groups) != 4 or not all(re.fullmatch(r"0|[1-9][0-9]{0,2}", g) for g in groups):
        return False
    octets = [int(g) for g in groups]
    return all(o <= 255 for o in octets) and tuple(octets[:3]) in DOC_IPV4_NETS


def shape_findings(text: str) -> list[tuple[str, str]]:
    found: list[tuple[str, str]] = []
    try:
        _shape(text, found)
    except _Enough:
        found.append(("more", f"further findings not listed (the first {MAX_FINDINGS} are)"))
    return found


def _shape(text: str, found: list[tuple[str, str]]) -> None:
    rest = text

    def take(cls: str, shown: str, span: str) -> None:
        nonlocal rest
        found.append((cls, shown))
        rest = rest.replace(span, " ")
        if len(found) >= MAX_FINDINGS:
            raise _Enough

    # one run of non-space characters longer than any word: not a lesson (and the
    # patterns below stay linear on what remains, a run of at most MAX_TOKEN)
    widest = max(map(len, text.splitlines()), default=0)
    if widest > MAX_LINE:
        found.append(("overlong line", f"{widest} characters on one line (a lesson line has at most {MAX_LINE})"))
        return
    longest = max(map(len, text.split()), default=0)
    if longest > MAX_TOKEN:
        found.append(("overlong token", f"{longest} characters with no space (a lesson has no word over {MAX_TOKEN})"))
        return
    if SKIP_MARK.search(rest) or "dev-brain:skip" in rest:
        take("skip marker", "<!-- dev-brain:skip ... -->: a promoted line would be invisible to dedupe", "dev-brain:skip")
    if re.search(r"gitleaks:allow", rest, re.I):
        take("scanner allow marker", "gitleaks:allow: it would hide this line from the secret scanner", "gitleaks:allow")
    # a credential name followed by a value, in any syntax (S1), and a client's -u/-p (S2)
    for span in _credentials(rest) + _client_credentials(rest):
        take("secret-looking token", _redact(span), span)
    # a quoted bare hex of 16+ (unless right after commit, sha or pin)
    src = rest
    for m in list(re.finditer(r"([\"'])([0-9a-fA-F]{16,})\1", src)):
        before = re.findall(r"[A-Za-z]+", src[max(0, m.start() - 24):m.start()])
        if before and before[-1].lower() in ("commit", "sha", "sha1", "pin"):
            continue
        take("secret-looking token", _redact(m.group(2)), m.group(0))
    # private key blocks and known token shapes
    for r, fl in [(r"-----BEGIN [A-Z ]*PRIVATE KEY[^\n]*", 0),
                  (r"\b(?:gh[pousr]_|github_pat_)[A-Za-z0-9_]{8,}", 0),
                  (r"\b(?:AKIA|ASIA|AGPA|AIDA|AROA|ANPA|ANVA|AIPA)[0-9A-Z]{12,}", 0),
                  (r"\b(?:sk|rk|pk)[-_](?:live|test|proj|ant)[-_][A-Za-z0-9_-]{8,}", 0),
                  (r"\bsk-[A-Za-z0-9_-]{20,}", 0),
                  (r"\bxox[abprs]-[A-Za-z0-9-]{10,}", 0),
                  (r"\bxapp-[A-Za-z0-9-]{10,}", 0),
                  (r"\bAIza[0-9A-Za-z_-]{20,}", 0),
                  (r"\bya29\.[0-9A-Za-z_-]{16,}", 0),
                  (r"\bSG\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}", 0),
                  (r"\bhf_[A-Za-z0-9]{16,}", 0),
                  (r"\bglpat-[A-Za-z0-9_-]{16,}", 0),
                  (r"\bnpm_[A-Za-z0-9]{16,}", 0),
                  (r"\bkey-[a-z0-9]{20,}", 0),
                  (r"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}", 0),
                  (r"\b(?:Bearer|Basic)\s+(?![$<])[^\s`'\"]{8,}", re.I)]:
        for m in list(re.finditer(r, rest, fl)):
            take("secret-looking token", _redact(m.group(0)), m.group(0))
    # cloud resource names and private paths
    for m in list(re.finditer(r"\barn:aws[a-z-]*:[^\s`'\"]*", rest)):
        take("account or org id", _redact(m.group(0)), m.group(0))
    for m in list(re.finditer(r"(?<![\w\\])[A-Za-z]:\\[^\s`'\"]*|\\\\[A-Za-z0-9._$-]+\\[^\s`'\"]*|"
                              r"/(?:Users|home)/[A-Za-z0-9._-]+(?:/[^\s`'\"]*)?", rest)):
        take("private path", _redact(m.group(0)), m.group(0))
    # connection strings: credentials before an @, a jdbc URL, a database scheme
    for m in list(re.finditer(r"(?<![a-z0-9+.:-])[a-z][a-z0-9+.-]*:(?://)?[^\s/:@`'\"]+:[^\s@`'\"]+@[^\s`'\"]+|\bjdbc:[^\s`'\"]+|"
                              r"\b(?:postgres(?:ql)?|mysql|mariadb|mongodb(?:\+srv)?|rediss?|amqps?|mssql|sqlserver)://[^\s`'\"]+",
                              rest, re.I)):
        take("connection string", m.group(0).split(":")[0] + ":...", m.group(0))
    # every scheme://... is a URL; an http(s) URL on a public documentation host passes,
    # but only its scheme and host are set aside: its path and query go through every check below
    for m in list(re.finditer(r"(?<![a-z0-9+.-])([a-z][a-z0-9+.-]*)://([^/\s`'\")>\]?#]*)([^\s`'\")>\]]*)", rest, re.I)):
        scheme, host, tail = m.group(1).lower(), m.group(2).lower().rsplit("@", 1)[-1].split(":")[0], m.group(3)
        if "@" in m.group(2):                # userinfo (a user, a token, a password), on any host
            take("url", f"{scheme}://...@{host or '...'} (credentials in the URL)", m.group(0))
            continue
        if (scheme in ("http", "https") and not _private_host(host)) or not host:
            rest = rest.replace(m.group(0), " " + tail, 1)
            continue
        take("url", f"{scheme}://{host or '...'}", m.group(0))
    for m in list(re.finditer(r"(?<![:\w])//([a-z0-9_-]+(?:\.[a-z0-9_-]+)+)", rest, re.I)):
        if _private_host(m.group(1)):
            take("url", "//" + m.group(1).lower(), m.group(0))
    # email addresses (a quoted local part, any script, no dot in the domain); an example domain is fine,
    # a package or action version (`checkout@v4`, `x@1.2.3`, `x@<sha>`) is not an address
    for m in list(re.finditer(r"(?:\"[^\"\n]+\"|(?<![^\s@<>()\[\]`'\",;:=?&])[^\s@<>()\[\]`'\",;:=?&]+)@([^\s@<>()\[\]`'\",;]+)", rest)):
        dom = m.group(1).rstrip(".").lower()
        if re.match(r"^(v?\d[\w.]*|<[^>]*>|[0-9a-f]{7,40}|latest|main|head|next|stable|beta|canary)$", dom):
            continue
        if not EXAMPLE_DOMAIN.search(dom):
            take("email address", _redact(m.group(0)), m.group(0))
        else:
            rest = rest.replace(m.group(0), " ")
    # public side effects in a PR body: closing keywords with an issue ref, @mentions, issue refs
    for m in list(re.finditer(r"\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)\b[ \t]{0,20}:?\s{1,20}(?:[\w.-]+/[\w.-]+)?#\d+", rest, re.I)):
        take("public side effect", m.group(0), m.group(0))
    for m in list(re.finditer(r"(?<![\w.@/`>-])@[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})(?![\w/@-]|\.\w)", rest)):
        take("public side effect", m.group(0) + " (a mention notifies that account)", m.group(0))
    for m in list(re.finditer(r"(?<![\w/.-])[\w.-]+/[\w.-]+#\d+", rest)):
        take("issue reference", m.group(0), m.group(0))
    # hyphen-separated forms are checked without their hyphens (1234-5678-9012, AKIA-..., a UUID)
    for m in list(re.finditer(r"(?<![\w-])[A-Za-z0-9]+(?:-[A-Za-z0-9]+)+(?![\w-])", rest)):
        v = m.group(0)
        joined = v.replace("-", "")
        if re.fullmatch(r"\d{12}", joined) or re.fullmatch(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}", v):
            take("account or org id", _redact(v), v)
        elif re.fullmatch(r"(?:AKIA|ASIA|AGPA|AIDA|AROA|ANPA|ANVA|AIPA)[0-9A-Z]{12,}", joined):
            take("secret-looking token", _redact(v), v)
        elif len(joined) >= 32 and re.fullmatch(r"[0-9a-fA-F]+", joined):
            take("secret-looking token", _redact(v), v)
    # hex runs of 32+ (a 40-hex commit SHA right after "commit", "sha" or "pin" is provenance)
    src = rest
    for m in list(re.finditer(r"(?<![0-9a-fA-F])[0-9a-fA-F]{32,}(?![0-9a-fA-F])", src)):
        before = re.findall(r"[A-Za-z]+", src[max(0, m.start() - 24):m.start()])
        if len(m.group(0)) == 40 and before and before[-1].lower() in ("commit", "sha", "sha1", "pin"):
            rest = rest.replace(m.group(0), " ")
            continue
        take("secret-looking token", _redact(m.group(0)), m.group(0))
    # high-entropy strings: URL-encoded runs, dot-separated mixed segments, long mixed alphanumerics
    for m in list(re.finditer(r"[A-Za-z0-9+/_=.%-]{16,}", rest)):
        v = m.group(0)
        if len(re.findall(r"%[0-9A-Fa-f]{2}", v)) >= 2:
            take("secret-looking token", _redact(v), v)
            continue
        segs = v.split(".")
        if len(segs) >= 3 and sum(len(s) >= 6 for s in segs) >= 3 and re.search(r"\d", v) and re.search(r"[A-Z]", v) and re.search(r"[a-z]", v):
            take("secret-looking token", _redact(v), v)
            continue
        for w in re.findall(r"[A-Za-z0-9+/=]{20,}", v):
            # random text changes character class (upper, lower, digit, symbol) at about 6 of
            # every 10 characters; CamelCase identifiers and paths at under 3
            if _transitions(w) * 3 < len(w):
                continue
            if (re.search(r"[a-z]", w) and re.search(r"[A-Z]", w) and re.search(r"\d", w)) or \
                    (len(re.findall(r"\d", w)) >= 3 and len(re.findall(r"[A-Za-z]", w)) >= 3):
                take("secret-looking token", _redact(w), w)
    # account or org ids
    for r in [r"\borg-[a-z]+-[a-z]+-[0-9]{6,}\b",
              r"\b(?:acct|cus|sub|pi|price|prod|prj|team|proj|org)_[A-Za-z0-9]{8,}\b",
              r"(?<![\w.])\d{12}(?!\w|\.\d)"]:
        for m in list(re.finditer(r, rest, re.I)):
            take("account or org id", _redact(m.group(0)), m.group(0))
    # IPv4: always refused, except a version-like number (every octet under 100) right
    # after "version ", "v" or "@", and an address in a documentation range (RFC 5737:
    # 192.0.2.0/24, 198.51.100.0/24, 203.0.113.0/24) written in canonical form (no leading
    # zero in any octet); a sentence-final period is not part of the number
    src = rest
    for m in list(re.finditer(r"(?<![\w.])(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})(?!\w|\.\d)", src)):
        octets = [int(g) for g in m.groups()]
        pre = src[max(0, m.start() - 16):m.start()]
        if all(o < 100 for o in octets) and re.search(r"(?:\bversion |(?<![A-Za-z])v|@)$", pre, re.I):
            continue
        if _doc_ipv4(m.groups()):
            continue
        if all(o <= 255 for o in octets):
            take("ip address", m.group(0), m.group(0))
    # IPv6: any form with "::", or five or more colon-separated hex groups
    for m in list(re.finditer(r"(?<![\w:])(?:[0-9A-Fa-f]{1,4}:)*[0-9A-Fa-f]{0,4}::(?:[0-9A-Fa-f]{1,4})?(?::[0-9A-Fa-f]{1,4})*(?![\w:])|"
                              r"(?<![\w:])(?:[0-9A-Fa-f]{1,4}:){5,7}[0-9A-Fa-f]{1,4}(?![\w:])", rest)):
        v = m.group(0)
        if re.search(r"[0-9A-Fa-f]", v):
            take("ip address", v, v)
    # hostnames, matched without regard to case, with underscores, after a dot or before a suffix
    src = rest
    # (one start per run of name characters, after any leading dots: `.acme.internal`)
    for m in list(re.finditer(r"(?<![A-Za-z0-9_.-])\.*((?:[A-Za-z0-9_-]+\.)+[A-Za-z]{2,})(?![A-Za-z0-9])", src)):
        name, s, e = m.group(1), m.start(1), m.end(1)
        if src[max(0, s - 2):s] == "*.":
            continue                       # a wildcard (*.vendor.app) names a platform, not a host
        left = src[max(0, s - MAX_TOKEN):s]
        word = left[max(left.rfind(c) for c in " \t\n\r") + 1:] + NON_SPACE.match(src, e).group(0)
        if _is_host(name, "/" in word):
            take("hostname", name.lower(), name)


# ── append ───────────────────────────────────────────────────────────────────
# Ids dropped from dev-brain's LESSONS.md and never reused (its preamble names them:
# the origin project's domain rows B14 to B18, L3, L5, L7 and L10 stayed there).
RESERVED_IDS = {"B14", "B15", "B16", "B17", "B18", "L3", "L5", "L7", "L10"}


def append_row(path: Path, prefix: str, lesson: str, origin: str, prevents: str) -> str:
    """Append one row after the last row whose id has `prefix`; the new id is one
    more than the highest id of that prefix in the id column of any table row or
    in RESERVED_IDS. Text inside rows never moves the counter (a lesson that
    mentions "P99 latency" or "S256" does not make the next id P100 or S257)."""
    if not re.fullmatch(r"[A-Z]{1,3}", prefix):
        raise ParseError(f"--prefix must be 1 to 3 capital letters (got {prefix!r})")
    for v in (lesson, origin, prevents):
        if "\n" in v or "\r" in v or not v.strip():
            raise ParseError("each field is one non-empty line")
    text = read_text(path)
    lines = text.split("\n")
    last_row = None
    used = [int(r[len(prefix):]) for r in RESERVED_IDS if re.fullmatch(rf"{prefix}\d+", r)]
    for i, line in enumerate(lines):
        if line.startswith("|"):
            first = split_cells(line)[0]
            m = re.fullmatch(rf"{prefix}(\d+)[a-z]?", first)
            if m:
                last_row = i
                used.append(int(m.group(1)))
    if last_row is None:
        raise ParseError(f"{path}: no section has rows with prefix {prefix}")
    new_id = f"{prefix}{max(used) + 1}"

    def cell(v: str) -> str:            # every | is escaped, inside code spans too
        return v.strip().replace("\\|", "|").replace("|", "\\|")

    row = f"| {new_id} | {cell(lesson)} | {cell(origin)} | {cell(prevents)} |"
    lines.insert(last_row + 1, row)
    path.write_text("\n".join(lines), encoding="utf-8")
    return new_id


# ── commands ─────────────────────────────────────────────────────────────────
def get_text(args: argparse.Namespace) -> str:
    if args.text is not None:
        return args.text
    if args.text_file is not None:
        return read_text(Path(args.text_file))
    raise ParseError("give --text or --text-file")


def cmd_shape(args: argparse.Namespace) -> int:
    findings = shape_findings(get_text(args))
    if not findings:
        print("OK: no hostname, private URL, IP address, account or org id, connection string, email address or secret-looking token")
        return 0
    for cls, shown in findings:
        print(f"REFUSED {cls}: {shown}")
    return 1


# ── scan: shape plus gitleaks ────────────────────────────────────────────────
# `gitleaks stdin` exists from gitleaks 8.19.0 (it replaced `detect --pipe`); the
# consumers' Secrets Scan pins 8.24.3. The config is the plugin's own: gitleaks'
# default rules and nothing else, never the consumer's .gitleaks.toml (its
# allow-list would hide a finding). gitleaks runs in an empty temporary directory
# (so no .gitleaks.toml or .gitleaksignore there applies) with every GITLEAKS_*
# variable removed (they would replace the config), and reads the text on stdin.
GITLEAKS_MIN = (8, 19, 0)
GITLEAKS_CONFIG = Path(__file__).resolve().parent / "lessons-gitleaks.toml"
GITLEAKS_TIMEOUT = 60
NOT_AVAILABLE = "gitleaks: not available (shape only)"


def _gitleaks_env() -> dict:
    return {k: v for k, v in os.environ.items() if not k.upper().startswith("GITLEAKS")}


def _run(cmd: list[str], data: bytes, timeout: float, cwd: str) -> tuple[int, bytes] | str:
    """(exit code, stdout) of cmd, or the reason it did not finish. The whole process
    group is killed on a timeout, so a child that hangs cannot keep the pipes open."""
    try:
        p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                             cwd=cwd, env=_gitleaks_env(), start_new_session=True)
    except OSError as exc:
        return f"could not run ({exc.strerror or exc})"
    try:
        out, _ = p.communicate(data, timeout=timeout)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except OSError:
            p.kill()
        p.communicate()
        return f"timed out after {timeout:g} s"
    return p.returncode, out


def gitleaks_probe(binary: str | None, timeout: float) -> tuple[str | None, str]:
    """(path, version) of a usable gitleaks, or (None, the reason there is none)."""
    path = binary or shutil.which("gitleaks")
    if not path:
        return None, "not installed"
    if os.sep in path or (os.altsep and os.altsep in path):
        path = os.path.abspath(path)            # gitleaks runs in a temporary directory
    with tempfile.TemporaryDirectory(prefix="lessons-gitleaks.") as d:
        got = _run([path, "version"], b"", timeout, d)
    if isinstance(got, str):
        return None, got
    m = re.search(rb"(\d+)\.(\d+)\.(\d+)", got[1])
    if got[0] == 0 and not m:                   # a source build prints `dev`: usable if it has `stdin`
        with tempfile.TemporaryDirectory(prefix="lessons-gitleaks.") as d:
            helped = _run([path, "stdin", "--help"], b"", timeout, d)
        if not isinstance(helped, str) and helped[0] == 0:
            return path, "version unknown"
        return None, "`gitleaks version` printed no version and `gitleaks stdin --help` failed"
    if got[0] != 0 or not m:
        return None, f"`gitleaks version` exited {got[0]} without a version"
    version = tuple(int(g) for g in m.groups())
    shown = ".".join(map(str, version))
    if version < GITLEAKS_MIN:
        return None, f"version {shown} is older than {'.'.join(map(str, GITLEAKS_MIN))} (no `stdin` command)"
    return path, shown


def gitleaks_scan(path: str, text: str, timeout: float) -> tuple[str, list[str], str]:
    """(clean | leaks | unavailable, rule ids, reason) for one text. Only an exit 0
    with an empty report is clean; only an exit 1 with findings in the report is
    leaks; anything else (a crash, a timeout, no report) is unavailable."""
    with tempfile.TemporaryDirectory(prefix="lessons-gitleaks.") as d:
        report = Path(d) / "report.json"
        cmd = [path, "stdin", "--no-banner", "--redact", "--exit-code", "1", "--config", str(GITLEAKS_CONFIG),
               "--report-format", "json", "--report-path", str(report), "--log-level", "error"]
        got = _run(cmd, text.encode("utf-8"), timeout, d)
        if isinstance(got, str):
            return "unavailable", [], got
        try:
            found = json.loads(report.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            found = None
    rc = got[0]
    if rc == 0 and found == []:
        return "clean", [], ""
    if rc == 1 and isinstance(found, list) and found and all(isinstance(f, dict) for f in found):
        # the rule id only, never the match: a report line could carry the secret
        rules = sorted({re.sub(r"[^A-Za-z0-9_.-]", "", str(f.get("RuleID") or ""))[:64] or "unknown" for f in found})
        return "leaks", rules, ""
    return "unavailable", [], f"exited {rc} without a usable report"


# ── the Lesson gate's text rules, before the user's yes ──────────────────────
# lesson_gate.py judges a lesson PR; promote-lesson runs its row and message rules here, by
# calling the gate's own functions (never a copy), so a line the gate would refuse is dropped
# before anything is asked. lesson_gate imports this module, so it is imported lazily.
class GateUnavailable(ParseError):
    pass


def _gate():
    here = str(Path(__file__).resolve().parent)
    if here not in sys.path:
        sys.path.insert(0, here)
    try:
        import lesson_gate
    except ImportError as exc:
        raise GateUnavailable("lesson_gate.py is not beside lessons_check.py: the gate's rules cannot run") from exc
    return lesson_gate


def row_cell(text: str) -> str:
    """A lesson as append_row writes it into its cell: stripped, every `|` escaped."""
    return text.strip().replace("\\|", "|").replace("|", "\\|")


def gate_row_findings(text: str) -> list[tuple[str, str]]:
    """The gate's rules for one cell (a lesson line, an origin, a preventing rule) as
    (`gate <rule>`, reason): one non-empty line (append_row's own rule), then R1 (length,
    characters), R2 (comment markers) and R10 (text that renders as something else)."""
    lg = _gate()
    s = text.rstrip("\n")
    if "\n" in s or "\r" in s or not s.strip():
        return [("gate row", "not one non-empty line: a row holds one line (join a bullet's continuation "
                             "lines into one line in the project file)")]
    cell = row_cell(s)
    out = []
    if len(cell) > lg.ROW_CAP:
        out.append(("gate R1", f"{len(cell)} characters: a whole row has at most {lg.ROW_CAP}"))
    bad = lg.bad_characters(cell)
    if bad:
        out.append(("gate R1", "a character outside printable ASCII and the allow-list: " + ", ".join(bad[:8])))
    if "<!--" in cell or "-->" in cell:
        out.append(("gate R2", "an HTML comment marker (`<!--` or `-->`)"))
    out += [("gate R10", m) for m in lg.hidden_findings(cell)]
    return out


def sweep_gate_findings(text: str) -> list[tuple[str, str]]:
    """gate_row_findings for the sweep's advisory "not promotable as written" mark. A copy of
    this script without lesson_gate.py beside it (an older plugin layout) marks by shape
    alone; promote-lesson's scan, which decides, refuses to run without the gate (exit 2)."""
    try:
        return gate_row_findings(text)
    except GateUnavailable:
        return []


def gate_message_findings(text: str, title: bool) -> list[tuple[str, str]]:
    """The gate's rule MESSAGE for a commit message, or for a PR title as `gh pr create
    --title "$(cat F)"` sends it (the final newlines dropped): not empty, the cap, the
    characters. The shape part is the scan's own, run on lesson_gate.scanned_text (cmd_scan)."""
    lg = _gate()
    what = "PR title" if title else "commit message"
    if title:
        text = text.rstrip("\n")
    if not text.strip():
        return [("gate MESSAGE", f"the {what} is empty")]
    out = []
    if len(text) > lg.MESSAGE_CAP:
        out.append(("gate MESSAGE", f"the {what} has {len(text)} characters: at most {lg.MESSAGE_CAP}"))
    bad = lg.bad_characters(text, also="" if title else "\n")
    if bad:
        out.append(("gate MESSAGE", f"the {what} holds a character outside printable ASCII and the allow-list: "
                    + ", ".join(bad[:8])))
    return out


def cmd_scan(args: argparse.Namespace) -> int:
    names = list(dict.fromkeys(list(args.text_file or []) + list(args.gate_row or []) + list(args.gate_message or [])
                               + list(args.gate_title or [])))
    if not names:
        raise ParseError("give --text-file (or a --gate-* file)")
    texts = [(f, read_text(Path(f))) for f in names]
    gate = {f: [] for f in names}
    for f in args.gate_row or []:
        gate[f] += gate_row_findings(dict(texts)[f])
    # A commit message or a PR title is scanned as the Lesson gate scans it: shape and gitleaks
    # read lesson_gate.scanned_text (the one allowed Co-Authored-By trailer line without its
    # address; the gate's function, called, never copied), as the gate's workflow does.
    seen = {}
    for f in args.gate_message or []:
        gate[f] += gate_message_findings(dict(texts)[f], title=False)
        seen[f] = _gate().scanned_text(dict(texts)[f])
    for f in args.gate_title or []:
        gate[f] += gate_message_findings(dict(texts)[f], title=True)
        seen[f] = _gate().scanned_text(dict(texts)[f])
    forbid = [f for f in (args.forbid or []) if f.strip()]
    # One probe per run: not installed or too old is "unavailable" (shape alone, exit 0);
    # a gitleaks that answered the probe and then fails on a file is "failed" (exit 1).
    path, why = gitleaks_probe(args.gitleaks, args.gitleaks_timeout)
    refused, failed = [], []
    for name, text in texts:
        findings = shape_findings(seen.get(name, text)) + gate[name]
        low = text.lower()
        findings += [("forbidden text", f"a value given with --forbid (#{n})")
                     for n, f in enumerate(forbid, 1) if f.lower() in low]
        if path:
            verdict, rules, reason = gitleaks_scan(path, seen.get(name, text), args.gitleaks_timeout)
            if verdict == "unavailable":
                verdict = "failed"
                failed.append(f"scan: gitleaks failed on {name}: {reason}")
        else:
            verdict, rules, reason = "unavailable", [], why
        print(json.dumps({"file": name, "shape": "refused" if findings else "ok",
                          "findings": [{"class": c, "shown": s} for c, s in findings],
                          "gitleaks": verdict, "rules": rules, "reason": reason}))
        refused += [f"REFUSED {name}: {c}: {s}" for c, s in findings]
        refused += [f"REFUSED {name}: gitleaks: {r}" for r in rules]
    scanner = ("gitleaks: clean" + (" (version unknown)" if why == "version unknown" else "")) if path \
        else f"{NOT_AVAILABLE}: {why}"
    for line in refused + failed[:-1]:
        print(line)
    if failed:
        print(failed[-1])
        return 1
    if refused:
        print("scan: REFUSED" if path else f"scan: REFUSED ({scanner})")
        return 1
    print(f"shape: OK; {scanner}")
    return 0


def cmd_dedupe(args: argparse.Namespace) -> int:
    text = get_text(args)
    entries = corpus(Path(args.lessons), [Path(f) for f in args.also])
    prs = load_prs(Path(args.open_prs_json) if args.open_prs_json else None)
    verdict, nearest = classify(text, entries)
    # The Lesson gate's second reading (rule R8): every character but letters, digits,
    # whitespace and `-` turned into a space, so text in parentheses or a link is compared too.
    lg = _gate()
    p_verdict, p_nearest = classify(lg.plain(text), lg.plain_entries(entries))
    if p_verdict == "duplicate" and verdict != "duplicate":
        verdict, nearest = p_verdict, p_nearest
    held = pr_holding(text, prs)
    own = False
    if held is not None:
        verdict = "duplicate"
        # Only the number: a PR's title and body are outsiders' text (security review P1-1).
        nearest = [{"id": f"PR #{held}", "score": 1.0, "containment": 1.0, "text": "",
                    "source": "open dev-brain lesson PR"}] + nearest[:2]
        # This project's own earlier PR: its title ends with " from <short>" (compared, never printed).
        title = next((p.get("title") or "" for p in prs if p["number"] == held), "")
        own = bool(args.project_short) and title.endswith(f" from {args.project_short}")
    print(json.dumps({"verdict": verdict, "nearest": nearest, "own_pr": own}, indent=2))
    return {"new": 0, "duplicate": 1, "near": 3}[verdict]


def cmd_sweep(args: argparse.Namespace) -> int:
    if args.count and args.json:
        raise ParseError("sweep: --count takes no --json")
    entries = corpus(Path(args.lessons), [])
    # dedupe's second reading (the Lesson gate's rule R8: lesson_gate.plain, so text in
    # parentheses or links counts too), so the sweep and the session count never offer a line
    # that promote-lesson's step 5 drops as already in dev-brain. A copy of this script without
    # lesson_gate.py beside it reads once, as sweep_gate_findings falls back.
    try:
        lg = _gate()
        plain = (lg.plain, lg.plain_entries(entries))
    except GateUnavailable:
        plain = None
    prs = load_prs(Path(args.open_prs_json) if args.open_prs_json else None)
    result: dict = {"files": [], "missing_files": [], "missed": [], "unparsed": [], "in_dev_brain": [], "in_open_pr": []}
    for f in args.project_lessons:
        p = Path(f)
        if not p.exists():
            result["missing_files"].append(str(p))
            result["files"].append({"path": str(p), "exists": False, "lessons": 0, "skipped": 0})
            continue
        found, bad, skipped = parse_file(p)
        result["files"].append({"path": str(p), "exists": True, "lessons": len(found), "skipped": skipped})
        result["unparsed"] += [{"path": e.path, "line": e.line, "id": e.id, "text": e.text} for e in bad]
        for e in found:
            item = {"path": e.path, "line": e.line, "id": e.id, "text": e.text}
            if not tokens(e.text):       # never a duplicate: reported, and the issue is not closed
                result["unparsed"].append(item)
                continue
            verdict, nearest = classify(e.text, entries)
            if verdict != "duplicate" and plain is not None:
                p_verdict, p_nearest = classify(plain[0](e.text), plain[1])
                if p_verdict == "duplicate":
                    verdict, nearest = p_verdict, p_nearest
            if verdict == "duplicate":
                result["in_dev_brain"].append({**item, "id": nearest[0]["id"]})
                continue
            held = pr_holding(e.text, prs)
            if held is not None:
                result["in_open_pr"].append({**item, "pr": held})
                continue
            if args.count:
                result["missed"].append(item)
                continue
            item["verdict"] = verdict
            item["nearest"] = [{"id": n["id"], "score": n["score"]} for n in nearest]
            item["refused"] = sorted({c for c, _ in shape_findings(e.text) + sweep_gate_findings(e.text)})
            result["missed"].append(item)
    if args.count:
        print(len(result["missed"]))
        return 0
    if args.json:
        Path(args.json).write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    out = ["## Lessons sweep", ""]
    for f in result["files"]:
        out.append(f"- `{f['path']}`: " + (f"{f['lessons']} lesson line(s)" if f["exists"] else "no project lessons file"))
    out.append(f"- already in dev-brain: {len(result['in_dev_brain'])}; in an open dev-brain lesson PR: "
               f"{len(result['in_open_pr'])}; not yet in dev-brain: {len(result['missed'])}; "
               f"lines with no words to compare: {len(result['unparsed'])}")
    for u in result["unparsed"]:
        out.append(f"  - `{u['path']}:{u['line']}` looks like a lesson but could not be read; fix the line or its table")
    if result["missed"]:
        out += ["", "### Not yet in dev-brain", "",
                "Promote one with the command shown, or all of them in one PR with `/dev-brain:promote-lesson --all` "
                "(one confirmation for the list), or mark a project-only line with "
                "`<!-- dev-brain:skip project-only -->` in a PR here.", ""]
        for m in result["missed"]:
            near = ""
            if m["verdict"] == "near":
                near = " (near " + ", ".join(f"{n['id']} {n['score']}" for n in m["nearest"]) + ": read them first)"
            text = m["text"] if len(m["text"]) <= 200 else m["text"][:197] + "..."
            out.append(f"- `{m['path']}:{m['line']}`{near}: {text}")
            if m["refused"]:
                out.append(f"  - not promotable as written: {', '.join(m['refused'])}; reword it or mark it "
                           "`<!-- dev-brain:skip <reason> -->`")
            else:
                out.append(f"  - `/dev-brain:promote-lesson {m['path']}:{m['line']}`")
    print("\n".join(out))
    return 1 if result["missed"] else 0


def _one_of(value: str | None, path: str | None, what: str) -> str:
    if (value is None) == (path is None):
        raise ParseError(f"give exactly one of --{what} and --{what}-file")
    return value if value is not None else read_text(Path(path)).rstrip("\n")


# ── origin: what a lesson PR says about where the lesson came from ───────────
# The project's nickname, when its committed .claude/guard.conf sets one, replaces
# the repository's owner/name everywhere a lesson PR names its source, and the
# origin then carries no path, line or PR number of the private repository (user
# ruling, v0.1.7). guard.conf is parsed with guard_conf_all's rules (hooks/lib/guard.sh),
# never sourced: KEY=value, optional spaces around `=`, one pair of quotes stripped
# (a comment may follow a quoted value), trailing spaces stripped, the last line wins.
NICKNAME_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9 ._-]{0,39}")
REPO_RE = re.compile(r"[A-Za-z0-9-]+/[A-Za-z0-9._-]+")
ITEM_ID_RE = re.compile(r"\b(?:story|bug)-\d+(?:-\d+)*[a-z]?\b", re.I)


def guard_conf_value(text: str, key: str) -> str:
    value = ""
    for line in text.splitlines():
        m = re.match(rf"\s*{re.escape(key)}\s*=\s*(.*)$", line)
        if not m:
            continue
        v = m.group(1)
        q = re.match(r"'(.*)'\s*(#.*)?$", v) or re.match(r'"(.*)"\s*(#.*)?$', v)
        if q:
            v = q.group(1)
        value = v.rstrip()
    return value


def _slug(text: str) -> str:
    return re.sub(r"-+", "-", re.sub(r"[^a-z0-9]+", "-", text.lower())).strip("-")


def lesson_origin(repo: str, date: str, nickname: str, path: str | None, pr: int | None, lesson: str) -> dict:
    """{nickname, source, short, slug, origin, note}: source names the project in the commit
    message, short in the PR title, slug in the branch name; origin is the LESSONS.md origin
    cell and the PR body's ## Source line. With a nickname all four are the nickname's."""
    if not REPO_RE.fullmatch(repo):
        raise ParseError(f"--repo must be owner/name (got {repo!r})")
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", date):
        raise ParseError(f"--date must be YYYY-MM-DD (got {date!r})")
    if nickname:
        if not NICKNAME_RE.fullmatch(nickname):
            raise ParseError("GUARD_PROJECT_NICKNAME must be a short plain name: letters, digits, space, - _ . "
                             "(no / # @), starting with a letter or digit, at most 40 characters")
        name = repo.split("/", 1)[1]
        if _slug(nickname) in (_slug(name), _slug(repo)):
            raise ParseError("GUARD_PROJECT_NICKNAME names the repository itself, so it hides nothing: choose a "
                             "nickname that does not name the repository (a normal PR to .claude/guard.conf)")
        if _slug(name) and _slug(name) in _slug(nickname):
            raise ParseError("GUARD_PROJECT_NICKNAME contains the repository's name, so it would name the "
                             "repository in public (and the final scan's --forbid would refuse every file "
                             "carrying it): choose a nickname that does not name the repository (a normal PR "
                             "to .claude/guard.conf)")
        item = ITEM_ID_RE.search(lesson)
        origin = f"{nickname}, {date}" + (f", {item.group(0)}" if item else "")
        return {"nickname": nickname, "source": nickname, "short": nickname, "slug": _slug(nickname),
                "origin": origin, "note": ""}
    if not _slug(repo.split("/", 1)[1]):
        # The slug names the lesson branch, lesson/<slug>-<date>-<words>, the only shape
        # dev-brain's Lesson auto-merge job merges (ADR 0009).
        raise ParseError("the repository name gives no branch slug (it holds no letter or digit): set "
                         "GUARD_PROJECT_NICKNAME in .claude/guard.conf (a normal PR)")
    parts = [repo, date] + ([path] if path else []) + ([f"PR #{pr}"] if pr else [])
    return {"nickname": None, "source": repo, "short": repo.split("/", 1)[1], "slug": _slug(repo.split("/", 1)[1]),
            "origin": ", ".join(parts),
            "note": f"The origin names this repository ({repo}); to name a project nickname instead, set "
                    "GUARD_PROJECT_NICKNAME in .claude/guard.conf (a normal PR)."}


def cmd_origin(args: argparse.Namespace) -> int:
    nickname = guard_conf_value(read_text(Path(args.guard_conf)), "GUARD_PROJECT_NICKNAME") if args.guard_conf else ""
    lesson = read_text(Path(args.lesson_file)) if args.lesson_file else ""
    print(json.dumps(lesson_origin(args.repo, args.date, nickname, args.path, args.pr, lesson), indent=2))
    return 0


def cmd_append(args: argparse.Namespace) -> int:
    lesson = _one_of(args.lesson, args.lesson_file, "lesson")
    prevents = _one_of(args.prevents, args.prevents_file, "prevents")
    print(append_row(Path(args.lessons), args.prefix, lesson, args.origin, prevents))
    return 0


def added_lines(diff: str, only: str | None, merged: Path | None = None) -> list[dict]:
    """The lesson lines a unified diff adds (git diff -U0 or wider), with their
    line numbers in the new file: table rows with a lesson cell and top-level
    bullets with their added continuation lines; headers, separators, blank
    lines, prose and skip-marked lines are not lessons."""
    if not re.search(r"^@@ ", diff, re.M) and diff.strip():
        raise ParseError("not a unified diff (an error body?)")
    out: list[dict] = []
    path = None
    new_no = 0
    cur: dict | None = None

    def flush() -> None:
        nonlocal cur
        if cur is not None and not SKIP_MARK.search(cur["text"]):
            cur["text"] = re.sub(r"\s+", " ", cur["text"]).strip()
            out.append(cur)
        cur = None

    removed = {r[1:].strip() for r in diff.splitlines() if r.startswith("-") and not r.startswith("--- ")}
    for raw in diff.splitlines():
        if raw.startswith("+++ "):
            flush()
            name = raw[4:].strip()
            path = None if name == "/dev/null" else re.sub(r"^b/", "", name)
            continue
        if raw.startswith(("--- ", "diff --git", "index ")):
            continue
        m = re.match(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@", raw)
        if m:
            flush()
            new_no = int(m.group(1))
            continue
        if path is None or (only is not None and path != only):
            continue
        if raw.startswith("\\"):    # "\ No newline at end of file" is not a line of either file
            continue
        if raw.startswith("-"):
            continue
        if raw.startswith("+"):
            line = raw[1:]
            no = new_no
            new_no += 1
            if line.strip() in removed:   # moved or re-flowed (old last line gaining its newline), not new
                flush()
                continue
            if line.startswith("|"):
                flush()
                got = row_lesson(line)
                if got and got[1].strip() and not SKIP_MARK.search(line):
                    # "raw": the diff's own + line, for --write-rows (cmd_added drops it from the output)
                    out.append({"path": path, "line": no, "id": got[0], "text": got[1], "raw": line})
                continue
            bm = re.match(r"^[-*] +(.*)$", line)
            if bm:
                flush()
                cur = {"path": path, "line": no, "id": None, "text": bm.group(1)}
                continue
            if cur is not None and line.startswith((" ", "\t")) and line.strip():
                cur["text"] += " " + line.strip()
                continue
            flush()
            continue
        flush()            # a context line ends a bullet
        new_no += 1
    flush()
    return out


def cmd_added(args: argparse.Namespace) -> int:
    diff = read_text(Path(args.diff_file))
    if not diff.strip() and not args.allow_empty:
        raise ParseError(f"{args.diff_file}: empty diff (a failed git diff?); pass --allow-empty when empty is expected")
    got = added_lines(diff, args.path)
    staged = {g["line"]: g.pop("raw") for g in got if "raw" in g}   # line number -> the diff's + line
    if args.file:
        # The lesson text comes from the merged file, read with its table headers;
        # the diff only says which lines are new.
        new_lines = {g["line"] for g in got}
        path = args.path or (got[0]["path"] if got else args.file)
        got = [{"path": path, "line": e.line, "id": None if ":" in e.id else e.id, "text": e.text}
               for e in parse_lessons(Path(args.file)) if e.line in new_lines]
    if args.expect is not None and len(got) != args.expect:
        raise ParseError(f"{len(got)} lesson line(s) added, expected {args.expect}")
    if args.write_rows:
        if not args.file:
            # Without the merged file there is no whole row: neither the gate's row rules nor
            # the origin and preventing-rule cells could be read (batch review v0.1.10, F).
            raise ParseError("--write-rows needs --file (the merged copy of the lessons file)")
        ids = [g["id"] for g in got]
        if any(i is None or not ID_RE.match(i) for i in ids) or len(set(ids)) != len(ids):
            raise ParseError("--write-rows needs one row id per added line, each once")
        out = Path(args.write_rows)
        if out.exists() and (not out.is_dir() or any(not re.fullmatch(r"row-.+\.txt", p.name) for p in out.iterdir())):
            raise ParseError(f"{out}: exists and holds something other than row files")
        file_lines = read_text(Path(args.file)).split("\n")
        # Every cell of every row is read from the staged diff's own + line, the text the commit
        # will carry; the file (read for its table headers) must hold that same line at that
        # number, or the working tree changed after `git add` and the rows are refused (batch
        # review v0.1.10, N1). As append_row writes it: id, lesson, origin, preventing rule; any
        # other cell count is refused: a cell the user was not shown would leave.
        cells, rows = {}, {}
        for g in got:
            raw = staged.get(g["line"])
            if raw is None or g["line"] > len(file_lines) or file_lines[g["line"] - 1] != raw:
                raise ParseError(f"{g['id']}: line {g['line']} of {args.file} is not the staged row (the working "
                                 "tree changed after git add): stage the file again, or start over")
            rows[g["id"]] = raw
            c = split_cells(raw)
            if len(c) != 4 or c[0] != g["id"]:
                raise ParseError(f"{g['id']}: the staged row does not have the 4 cells append writes "
                                 "(id, lesson, origin, preventing rule)")
            cells[g["id"]] = c
        # The Lesson gate's R1, R2 and R10 on each WHOLE row as the file holds it (the row
        # cap counts every cell), before the question: a refusal names the row's id.
        content_findings = _gate().content_findings
        refused = [f"REFUSED {g['id']}: gate R1/R2/R10: {why}" for g in got
                   for why in content_findings(rows[g["id"]])]
        if refused:
            for line in refused:
                print(line)
            return 1
        out.mkdir(parents=True, exist_ok=True)
        for p in out.iterdir():      # a second attempt replaces the first one's rows
            p.unlink()
        for g in got:      # each cell exactly as the row holds it (`|` escaped), no newline
            _, lesson_cell, origin_cell, prevents_cell = cells[g["id"]]
            (out / f"row-{g['id']}.txt").write_text(lesson_cell, encoding="utf-8")
            (out / f"row-{g['id']}.origin.txt").write_text(origin_cell, encoding="utf-8")
            (out / f"row-{g['id']}.prevents.txt").write_text(prevents_cell, encoding="utf-8")
    print(json.dumps(got, indent=2))
    return 0


def lesson_at(path: Path, n: int) -> str:
    """The lesson that starts on line n, read as _parse reads it (a table row's Lesson or Rule
    cell; a top-level bullet with its continuation lines joined by one space), looking only
    at that line, its own table's header and its continuation lines, so another table of the
    file without a Lesson column does not matter. ParseError when no lesson starts there."""
    lines = [raw.rstrip() for raw in read_text(path).splitlines()]
    nope = ParseError(f"{path}:{n}: no lesson starts on that line")
    if not 1 <= n <= len(lines):
        raise nope
    fence = False
    for raw in lines[:n - 1]:
        if raw.lstrip().startswith("```"):
            fence = not fence
    line = lines[n - 1]
    if fence or line.lstrip().startswith("```") or SKIP_MARK.search(line):
        raise nope
    if line.startswith("|"):
        i = n - 1
        while i > 0 and lines[i - 1].startswith("|"):
            i -= 1
        if n - 1 <= i + 1 or not is_separator(split_cells(lines[i + 1])):
            raise nope                                  # the header, the separator, or no table
        prev = next((x for x in reversed(lines[:i]) if x.strip()), "")
        if SKIP_MARK.search(lines[i]) or SKIP_MARK.fullmatch(prev.strip()):
            raise nope
        les = header_columns(split_cells(lines[i]))[1]
        cells = split_cells(line)
        if les is None or les >= len(cells) or not cells[les].strip():
            raise nope
        return cells[les].strip()
    m = re.match(r"^[-*] +(.*)$", line)
    if not m:
        raise nope
    text = m.group(1)
    for nxt in lines[n:]:
        # _parse's rule: a fence line (indented or not) ends the bullet before anything else.
        if nxt.lstrip().startswith("```"):
            break
        if not (nxt.startswith((" ", "\t")) and nxt.strip() and not LOOKS_LIKE_ROW.search(nxt)):
            break
        text += " " + nxt.strip()
    text = re.sub(r"\s+", " ", text).strip()
    if not text or SKIP_MARK.search(text):
        raise nope
    return text


def cmd_lesson_text(args: argparse.Namespace) -> int:
    """lesson-text --file F --line N --out OUT: the lesson that starts on line N of F, as
    parse_file reads it (a table row's Lesson cell; a bullet with its continuation lines
    joined by one space: the same reading as the sweep and added-lines), written to OUT
    with one final newline. Exit 2 when no lesson starts on that line."""
    text = lesson_at(Path(args.file), args.line)
    out = Path(args.out)
    if out.is_symlink():
        raise ParseError(f"{out}: a symlink")
    try:
        out.write_text(text + "\n", encoding="utf-8")
    except OSError as exc:
        raise ParseError(f"{out}: cannot write ({exc.__class__.__name__})") from exc
    print(f"lesson-text: {args.file}:{args.line}")
    return 0


def cmd_same_text(args: argparse.Namespace) -> int:
    """Each --row LESSON ORIGIN PREVENTS ROW: every cell of the staged row that
    added-lines --write-rows wrote (ROW = DIR/row-<id>.txt, with row-<id>.origin.txt and
    row-<id>.prevents.txt beside it) equals the file the user was shown, escaped as
    append_row writes it: the lesson line, the origin string and the preventing rule.
    --rows-dir DIR (the --write-rows directory): every row of DIR is compared exactly once, so
    a staged row with no --row, or one given twice, fails (batch review v0.1.10, N2)."""
    bad = []
    rows_dir = Path(args.rows_dir).resolve()
    want = sorted(p.name for p in rows_dir.iterdir()
                  if re.fullmatch(r"row-.+\.txt", p.name) and not p.name.endswith((".origin.txt", ".prevents.txt"))) \
        if rows_dir.is_dir() else []
    given = [Path(r[3]).name for r in args.row]
    if not want:
        bad.append(f"EMPTY {args.rows_dir}: no staged row to compare")
    for name in want:
        if given.count(name) != 1:
            bad.append(f"NOT COMPARED ONCE {rows_dir / name}: given {given.count(name)} time(s), want exactly 1")
    for lesson, origin, prevents, row in args.row:
        rp = Path(row)
        if not re.fullmatch(r"row-.+\.txt", rp.name) or rp.name.endswith((".origin.txt", ".prevents.txt")):
            raise ParseError(f"{row}: not a row-<id>.txt file of added-lines --write-rows")
        if rp.resolve().parent != rows_dir:
            raise ParseError(f"{row}: not in --rows-dir {args.rows_dir}")
        stem = rp.name[:-len(".txt")]
        for what, shown, staged in (("lesson", lesson, rp), ("origin", origin, rp.with_name(f"{stem}.origin.txt")),
                                    ("prevents", prevents, rp.with_name(f"{stem}.prevents.txt"))):
            if read_text(staged) != row_cell(_one_of(None, shown, what)):
                bad.append(f"DIFFERENT {what} {shown} {staged}: the staged cell is not the text shown")
    for line in bad:
        print(line)
    if not bad:
        print(f"same-text: OK ({len(args.row)} row(s), 3 cells each)")
    return 1 if bad else 0


# ── manifest: the files the user's yes covers ────────────────────────────────
def _sha256(path: Path) -> str:
    import hashlib
    return hashlib.sha256(path.read_bytes()).hexdigest()


def cmd_manifest(args: argparse.Namespace) -> int:
    """--write M FILE...: the sha256 of every file that leaves, written after the final scan.
    --verify M [--same A B]... [--same-dir A B]...: each listed file still has its hash (the
    yes is void otherwise); A and B are byte-identical; directory A is not empty, every
    entry of it is a regular file listed in the manifest, and each is byte-identical in
    directory B. --staged REPO: the paths staged in REPO are exactly those files at B's place
    (nothing else, nothing missing). --write refuses a symlink. Exit 0 all hold, 1 a difference (the path named, never
    the content), 2 usage or an unreadable manifest."""
    m = Path(args.manifest_write or args.manifest_verify)
    if args.manifest_write:
        if not args.files:
            raise ParseError("--write needs the files")
        links = [f for f in args.files if Path(f).is_symlink()]
        if links:
            raise ParseError(f"{links[0]}: a symlink (its target could be changed after the yes)")
        try:
            data = {str(Path(f).resolve()): _sha256(Path(f)) for f in args.files}
        except OSError as exc:
            raise ParseError(f"cannot read a file for the manifest ({exc.__class__.__name__})") from exc
        m.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        print(f"manifest: {len(data)} file(s)")
        return 0
    if args.files:
        raise ParseError("--verify takes no file list")
    try:
        data = json.loads(read_text(m))
    except ValueError as exc:
        raise ParseError(f"{m}: not a manifest") from exc
    if not isinstance(data, dict) or not data or not all(isinstance(k, str) and isinstance(v, str) for k, v in data.items()):
        raise ParseError(f"{m}: not a manifest")
    bad = []
    for f, h in sorted(data.items()):
        try:
            if _sha256(Path(f)) != h:
                bad.append(f"CHANGED {f}")
        except OSError:
            bad.append(f"MISSING {f}")
    for a, b in args.same or []:
        try:
            if Path(a).read_bytes() != Path(b).read_bytes():
                bad.append(f"DIFFERENT {a} {b}")
        except OSError:
            bad.append(f"MISSING {a} or {b}")
    for a, b in args.same_dir or []:
        files = sorted(Path(a).iterdir()) if Path(a).is_dir() else []
        if not files:
            bad.append(f"EMPTY {a}")
        for p in files:
            if p.is_symlink() or not p.is_file() or str(p.resolve()) not in data:
                bad.append(f"NOT CONFIRMED {p}: not a file the user confirmed")
                continue
            q = Path(b) / p.name
            if not q.is_file() or q.read_bytes() != p.read_bytes():
                bad.append(f"DIFFERENT {p} {q}")
    if args.staged:
        # Exactly the confirmed drafts are staged in REPO: one path per file of each --same-dir
        # A, at B's place in REPO; any other staged path (an unconfirmed file, an edited README)
        # or a missing one fails. NUL-separated: any file name.
        want = sorted(os.path.relpath(Path(b).resolve() / q.name, Path(args.staged).resolve())
                      for a, b in args.same_dir or [] for q in (Path(a).iterdir() if Path(a).is_dir() else []))
        r = subprocess.run(["git", "-C", args.staged, "diff", "--cached", "--name-only", "--no-renames", "-z"],
                           capture_output=True, check=False)
        got = sorted(x.decode("utf-8", "replace") for x in r.stdout.split(b"\0") if x)
        if r.returncode != 0 or not want or got != want:
            bad.append(f"STAGED {len(got)} path(s) in {args.staged}, not exactly the {len(want)} confirmed draft(s)")
    for line in bad:
        print(line)
    if bad:
        print("manifest: the files the user confirmed changed: the yes is void (scan again and ask again)")
        return 1
    print(f"manifest: OK ({len(data)} file(s))")
    return 0


# ── cleanup: the command's own scratch paths, nothing else ───────────────────
# Exactly what `mktemp ... .XXXXXX` makes: six letters or digits.
SCRATCH_NAME = re.compile(r"(?:promote-lesson|\.dev-brain-promote)\.[A-Za-z0-9]{6}")


def _scratch_root_ok(p: Path) -> bool:
    """promote-lesson.XXXXXX sits directly in the temp directory mktemp used (${TMPDIR:-/tmp},
    resolved); .dev-brain-promote.XXXXXX is a directory directly in a checkout's top (its
    parent holds .git)."""
    parent = p.parent.resolve()
    if p.name.startswith("promote-lesson."):
        return parent == Path(os.environ.get("TMPDIR") or "/tmp").resolve()
    return not p.is_file() and (parent / ".git").exists()


def _ours(p: Path) -> bool:
    """A scratch path this command made: a regular file (/dev-brain:save Step 11a's
    mktemp files), or a directory that is empty or holds our marker as a real directory
    (promote-lesson.XXXXXX/kept, .dev-brain-promote.XXXXXX/.git). Never a symlink."""
    if p.is_symlink():
        return False
    if p.is_file():
        return p.name.startswith("promote-lesson.")
    if not p.is_dir():
        return False
    marker = p / ("kept" if p.name.startswith("promote-lesson.") else ".git")
    return (marker.is_dir() and not marker.is_symlink()) or not any(p.iterdir())


def cmd_cleanup(args: argparse.Namespace) -> int:
    """cleanup PATH...: remove each path whose name is promote-lesson.XXXXXX or
    .dev-brain-promote.XXXXXX (mktemp's six letters and digits), given as an absolute path,
    and which is ours (_ours: a regular file, or a directory that is empty or holds our
    marker; never a symlink); a path that does not exist is fine; any other path is exit 2
    and nothing is removed. cleanup --stale TOP: remove each TOP/.dev-brain-promote.XXXXXX
    clone that is ours and older than a day, and print each one removed."""
    if args.stale:
        top = Path(args.stale)
        if not top.is_absolute() or not top.is_dir() or not (top / ".git").exists():
            raise ParseError("--stale needs the absolute top level of a checkout (it holds .git)")
        old = [p for p in sorted(top.iterdir()) if SCRATCH_NAME.fullmatch(p.name) and p.name.startswith(".")
               and p.is_dir() and _ours(p) and time.time() - p.stat().st_mtime > 86400]
        gone = []
        for p in old:
            shutil.rmtree(p, ignore_errors=True)
            if not p.exists():
                gone.append(p)
        for p in gone:
            print(f"removed {p}")
        print(f"removed stale clones: {len(gone)}")
        return 0
    if not args.paths:
        raise ParseError("give the paths to remove, or --stale TOP")
    for raw in args.paths:
        p = Path(raw)
        if not p.is_absolute() or not SCRATCH_NAME.fullmatch(p.name) or ".." in p.parts:
            raise ParseError(f"{raw}: not one of this command's scratch paths (an absolute "
                             "promote-lesson.XXXXXX or .dev-brain-promote.XXXXXX)")
        if (p.exists() or p.is_symlink()) and not (_ours(p) and _scratch_root_ok(p)):
            raise ParseError(f"{raw}: not made by this command (a symlink, or a directory without its marker)")
    for raw in args.paths:
        p = Path(raw)
        if p.is_dir():
            shutil.rmtree(p, ignore_errors=True)
        elif p.exists():
            p.unlink()
    print(f"cleanup: {len(args.paths)} path(s)")
    return 0


class Parser(argparse.ArgumentParser):
    def error(self, message: str) -> None:  # usage errors are exit 2, like a parse error
        self.print_usage(sys.stderr)
        print(f"lessons_check.py: {message}", file=sys.stderr)
        sys.exit(2)


def main(argv: list[str] | None = None) -> int:
    ap = Parser(description=__doc__.split("\n\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True, parser_class=Parser)
    s = sub.add_parser("shape")
    s.add_argument("--text")
    s.add_argument("--text-file")
    c = sub.add_parser("scan")
    c.add_argument("--text-file", nargs="+")
    c.add_argument("--gate-row", nargs="+", action="extend",
                   help="also hold these files to the Lesson gate's row rules (a lesson, an origin, a rule)")
    c.add_argument("--gate-message", nargs="+", action="extend", help="... to its commit-message rules")
    c.add_argument("--gate-title", nargs="+", action="extend", help="... to its PR-title rules")
    c.add_argument("--gitleaks", help="the gitleaks binary (default: gitleaks on PATH)")
    c.add_argument("--gitleaks-timeout", type=float, default=GITLEAKS_TIMEOUT)
    c.add_argument("--forbid", action="append", help="text that must not appear (case-insensitive, repeatable)")
    d = sub.add_parser("dedupe")
    d.add_argument("--lessons", required=True)
    d.add_argument("--also", nargs="*", default=[])
    d.add_argument("--open-prs-json")
    d.add_argument("--text")
    d.add_argument("--text-file")
    d.add_argument("--project-short", help="this project's short name: own_pr is true when the holding "
                                           "PR's title ends with ' from <short>'")
    w = sub.add_parser("sweep")
    w.add_argument("--project-lessons", nargs="+", required=True)
    w.add_argument("--lessons", required=True)
    w.add_argument("--open-prs-json")
    w.add_argument("--json")
    w.add_argument("--count", action="store_true", help="print only the number of missed lines (exit 0)")
    o = sub.add_parser("origin")
    o.add_argument("--repo", required=True)
    o.add_argument("--date", required=True)
    o.add_argument("--guard-conf", help="the committed .claude/guard.conf of the default branch, when it has one")
    o.add_argument("--path", help="path:line of the lesson (named only when no nickname is set)")
    o.add_argument("--pr", type=int, help="the merged PR's number (named only when no nickname is set)")
    o.add_argument("--lesson-file")
    a = sub.add_parser("append")
    a.add_argument("--lessons", required=True)
    a.add_argument("--prefix", required=True)
    a.add_argument("--lesson")
    a.add_argument("--lesson-file")
    a.add_argument("--origin", required=True)
    a.add_argument("--prevents")
    a.add_argument("--prevents-file")
    x = sub.add_parser("added-lines")
    x.add_argument("--diff-file", required=True)
    x.add_argument("--path")
    x.add_argument("--file", help="the merged copy of the file: lesson text is read from it, header-aware")
    x.add_argument("--allow-empty", action="store_true")
    x.add_argument("--expect", type=int, help="exit 2 unless exactly this many lesson lines are added")
    x.add_argument("--write-rows", help="with --file: write each row's lesson, origin and preventing-rule cells to "
                                         "DIR/row-<id>.txt, .origin.txt, .prevents.txt (replacing row files there)")
    lt = sub.add_parser("lesson-text")
    lt.add_argument("--file", required=True)
    lt.add_argument("--line", type=int, required=True)
    lt.add_argument("--out", required=True)
    t = sub.add_parser("same-text")
    t.add_argument("--rows-dir", required=True, help="the --write-rows directory: each of its rows compared exactly once")
    t.add_argument("--row", nargs=4, action="append", required=True, metavar=("LESSON", "ORIGIN", "PREVENTS", "ROW"))
    m = sub.add_parser("manifest")
    g = m.add_mutually_exclusive_group(required=True)
    g.add_argument("--write", dest="manifest_write", metavar="M")
    g.add_argument("--verify", dest="manifest_verify", metavar="M")
    m.add_argument("files", nargs="*")
    m.add_argument("--same", nargs=2, action="append", metavar=("A", "B"))
    m.add_argument("--same-dir", nargs=2, action="append", metavar=("A", "B"))
    m.add_argument("--staged", metavar="REPO", help="the paths staged in REPO are exactly the --same-dir files")
    k = sub.add_parser("cleanup")
    k.add_argument("paths", nargs="*")
    k.add_argument("--stale", metavar="TOP")
    args = ap.parse_args(argv)
    try:
        return {"shape": cmd_shape, "scan": cmd_scan, "origin": cmd_origin, "dedupe": cmd_dedupe, "sweep": cmd_sweep, "append": cmd_append,
                "added-lines": cmd_added, "same-text": cmd_same_text, "lesson-text": cmd_lesson_text, "manifest": cmd_manifest,
                "cleanup": cmd_cleanup}[args.cmd](args)
    except ParseError as exc:
        print(f"lessons_check.py: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
