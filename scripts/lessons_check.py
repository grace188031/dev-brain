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
          number, a person's name, and any private fact in plain words.
  dedupe  --lessons LESSONS.md [--also F ...] [--open-prs-json F] --text T | --text-file F
          Compare one lesson with every row of the files given (table rows of
          every section, and bullet lines) and with the open lesson PRs
          (`gh pr list --json number,title,body` output, read from a file: this
          script never calls the network). Prints JSON {verdict, nearest[3]}.
          Exit 0 new, 1 duplicate, 3 near (a person or the model reads the
          nearest rows and decides), 2 usage or parse error. A file that cannot
          be read or holds no lesson is exit 2, never "new".
  sweep   --project-lessons F [F ...] --lessons LESSONS.md [--open-prs-json F] [--json OUT]
          List the project's lesson lines that are neither duplicates of a
          dev-brain row nor held by an open dev-brain lesson PR. Markdown report
          on stdout, JSON to --json. Exit 0 nothing missed, 1 some missed,
          2 error. A missing project file is "no project lessons file" (exit 0:
          a new app has none).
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
          not a diff.

A table whose header row carries the marker below, or whose header follows a
line holding only that marker, is not a table of lessons. A line carrying
`<!-- dev-brain:skip <reason> -->` is not a lesson for this
script (a project-only rule, or one already covered by a dev-brain row): the
sweep never reports it and dedupe never matches it.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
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

SKIP_MARK = re.compile(r"<!--\s*dev-brain:skip\b[^>]*-->", re.I)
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


def classify(text: str, entries: list[Entry]) -> tuple[str, list[dict]]:
    a = tokens(candidate_text(text))
    if not a:
        raise ParseError("the lesson has no words left after normalisation")
    ranked = []
    for e in entries:
        j, c, inter = scores(a, tokens(e.text))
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
    """Open PRs as `gh pr list --json number,headRefName,isCrossRepository,body` prints them.
    A record without the branch fields is refused (exit 2), never counted."""
    if path is None:
        return []
    try:
        data = json.loads(read_text(path))
    except ValueError as exc:
        raise ParseError(f"{path}: not JSON ({exc})") from exc
    ok = isinstance(data, list) and all(
        isinstance(p, dict) and isinstance(p.get("number"), int) and isinstance(p.get("headRefName"), str)
        and isinstance(p.get("isCrossRepository"), bool) and isinstance(p.get("body") or "", str) for p in data)
    if not ok:
        raise ParseError(f"{path}: not a `gh pr list --json number,headRefName,isCrossRepository,body` array "
                         "(an error body, or a record without its branch fields)")
    return data


def lesson_section(body: str) -> str:
    """The text under a PR body's `## Lesson` heading, up to the next heading."""
    m = re.search(r"^##[ \t]+Lesson[ \t]*$(.*?)(?=^#{1,6}[ \t]|\Z)", body, re.M | re.S)
    return m.group(1) if m else ""


def pr_holding(text: str, prs: list[dict]) -> int | None:
    """The number of an open PR that already carries this lesson, or None.

    Only dev-brain's own lesson branches count (head repo == base repo, head ref
    `lesson/...`): anyone can open a fork PR whose title says docs(lessons), and a
    body stuffed with every word of the corpus would otherwise "hold" any lesson
    (2026-12-03 security review P1-1). The lesson must match the body's `## Lesson`
    section by the same DUPLICATE rule as a row, not merely be contained in it."""
    a = tokens(candidate_text(text))
    if not a:
        return None
    for p in prs:
        if p["isCrossRepository"] or not p["headRefName"].startswith("lesson/"):
            continue
        b = tokens(lesson_section(p.get("body") or ""))
        j, c, _ = scores(a, b)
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
# The only mechanical barrier before a line goes to a PUBLIC PR without anyone
# asking, so it refuses too much rather than too little: a refusal costs one
# manual promotion, a miss publishes private data (security review P1-2).
# It is a best-effort pattern filter, NOT a guarantee. Known passes, left to the
# model's own read in promote-lesson step 2 and to the user, who reviews and
# merges every lesson PR (the full list is in the module docstring): another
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
# One rule for every credential syntax (gate review S1): a credential word anywhere in
# an identifier, flag, quoted key or XML tag (`DB_PASSWORD`, `--api-key`, `"apiKey"`,
# `<password>`, `x-api-key`), then an introducer (any mix of quotes, `=`, `:`, `>` and
# spaces), then the next token: the VALUE. `auth` counts only as a whole name part
# (`auth=`, `x_auth_token`), never inside `author` or `oauth`; `pass` only as the last
# part of a compound or quoted name (`DB_PASS`, `"pass"`), never the word "pass". The
# name may start after a dot (`auth.password=`, `this.credentials.secret =`): a
# lookbehind that excluded the dot let every dotted key through (gate P1-1).
CRED_NAME = re.compile(
    r"(?<![A-Za-z0-9_-])(-{0,2}[A-Za-z0-9_.-]*?(?:password|passwd|pwd|passphrase|secret|token|api[ _-]?key|apikey|"
    r"access[_-]?key|signing[_-]?key|encryption[_-]?key|private[_-]?key|client[_-]?secret|credentials?|bearer|"
    r"(?:(?<![A-Za-z0-9])|(?<=[_-]))auth(?![A-Za-z0-9])|(?<=[_\"'-])pass(?![A-Za-z0-9]))[A-Za-z0-9_-]*)", re.I)
CRED_INTRO = re.compile(r"[\"'`\s=:>]+")
PLACEHOLDER = re.compile(
    r"(<[^>]*>|\$\{\{.*|\$\{?[A-Za-z_][A-Za-z0-9_]*\}?|x{3,}|\*{3,}|\.{3}|…|true|false|yes|no|required|optional|"
    r"none|null|empty|redacted|changeme|placeholder|example|read|write|unset|\S{0,3})$", re.I)
# Clients whose -u user:pass / -p<password> options carry a credential with no keyword (S2).
CRED_CLIENTS = re.compile(r"\b(?:curl|wget|mysql|psql|mongo|mongosh|redis-cli|docker|podman|ssh|scp|sshpass|ftp|lftp|"
                          r"smbclient|az|aws|gcloud|kubectl|helm)\b")


def _cred_value(after: str) -> tuple[str, bool, int] | None:
    """(value, quoted, length consumed) of the token after a credential name's introducer."""
    if after.startswith("${{"):
        end = after.find("}}")
        return after[: end + 2 if end >= 0 else len(after)], False, end + 2 if end >= 0 else len(after)
    if not after:
        return None  # the name ends the text: no value follows
    if after[0] in "\"'`":
        q = after[0]
        end = after.find(q, 1)
        if end < 0:
            return None
        return after[1:end], True, end + 1
    if after.startswith("<"):
        end = after.find(">")
        return (after[: end + 1], False, end + 1) if end >= 0 else None
    m = re.match(r"[^\s`'\",;)<}\]]+", after)
    return (m.group(0).rstrip(".:"), False, m.end()) if m else None


def _value_like(v: str, quoted: bool, strict: bool) -> bool:
    """A credential VALUE, not a placeholder, a flag, a variable or a word of prose."""
    if not v or PLACEHOLDER.fullmatch(v) or v.startswith("-") or re.fullmatch(r"\$\{?\w+\}?|%\w+%", v):
        return False
    if quoted or strict:
        return True
    if re.search(r"\d", v) and re.search(r"[A-Za-z]", v):
        return True                                  # letters and digits: hunter2, 4f9a8b7c6d5e
    if re.search(r"[A-Za-z]", v) and re.search(r"[^A-Za-z0-9]", v.strip("()")):
        return True                                  # letters and symbols: correct-horse-battery
    return False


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


def shape_findings(text: str) -> list[tuple[str, str]]:
    found: list[tuple[str, str]] = []
    rest = text

    def take(cls: str, shown: str, span: str) -> None:
        nonlocal rest
        found.append((cls, shown))
        rest = rest.replace(span, " ")

    if SKIP_MARK.search(rest) or "dev-brain:skip" in rest:
        take("skip marker", "<!-- dev-brain:skip ... -->: a promoted line would be invisible to dedupe", "dev-brain:skip")
    # a credential name followed by a value, in any syntax (S1); see CRED_NAME
    src = rest
    for m in list(CRED_NAME.finditer(src)):
        intro = CRED_INTRO.match(src, m.end())
        if not intro:
            continue                                 # the identifier goes on (`secrets.X`): no value here
        got = _cred_value(src[intro.end():])
        if got is None:
            continue
        val, quoted, used = got
        sep = intro.group(0)
        if sep.startswith(">") and src[max(0, m.start() - 1):m.start()] != "<":
            continue                                 # the end of a placeholder (`<realistic password>`), not a tag
        # `=` assigns: any value but a placeholder is a secret. A flag, a quoted key, a
        # `:` or a tag takes the value test. Plain prose ("the token is checked",
        # "no credentials (401)") only refuses a letters-and-digits or quoted value.
        strict = "=" in sep
        flag = m.group(1).startswith("-")
        # a password-type name: a flag takes any value, `:` a letters-only one of 8 or more
        if re.search(r"(?:password|passwd|pwd|passphrase)$", m.group(1), re.I) and not PLACEHOLDER.fullmatch(val) \
                and not val.startswith(("-", "$")) and (flag and not quoted and len(val) >= 4 and "=" not in sep
                                                         or ":" in sep and re.fullmatch(r"[A-Za-z]{8,}", val)):
            strict = True
        if not (strict or quoted or flag or re.search(r"[\"':>]", sep)):
            if not (quoted or (re.search(r"\d", val) and re.search(r"[A-Za-z]", val) and len(val) >= 6)):
                continue
        if _value_like(val, quoted, strict):
            span = src[m.start(): intro.end() + used]
            take("secret-looking token", _redact(span), span)
    # -u user:pass and -p<password> on a database, container or cloud client's command line (S2)
    if CRED_CLIENTS.search(rest):
        for m in list(re.finditer(r"(?<!\S)(?:-u|--user)[ =]\S+:\S+|(?<!\S)-p(\S+)|(?<!\S)(?:-p|--password)\s+(\S+)", rest)):
            v = m.group(1) or m.group(2) or ""
            if m.group(0).startswith(("-u", "--user")) or (v and not v.isdigit() and not v.startswith("-")):
                take("secret-looking token", _redact(m.group(0)), m.group(0))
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
                  (r"\b(?:Bearer|Basic)\s+[^\s`'\"]{8,}", re.I)]:
        for m in list(re.finditer(r, rest, fl)):
            take("secret-looking token", _redact(m.group(0)), m.group(0))
    # cloud resource names and private paths
    for m in list(re.finditer(r"\barn:aws[a-z-]*:[^\s`'\"]*", rest)):
        take("account or org id", _redact(m.group(0)), m.group(0))
    for m in list(re.finditer(r"(?<![\w\\])[A-Za-z]:\\[^\s`'\"]*|\\\\[A-Za-z0-9._$-]+\\[^\s`'\"]*|"
                              r"/(?:Users|home)/[A-Za-z0-9._-]+(?:/[^\s`'\"]*)?", rest)):
        take("private path", _redact(m.group(0)), m.group(0))
    # connection strings: credentials before an @, a jdbc URL, a database scheme
    for m in list(re.finditer(r"\b[a-z][a-z0-9+.-]*:(?://)?[^\s/:@`'\"]+:[^\s@`'\"]+@[^\s`'\"]+|\bjdbc:[^\s`'\"]+|"
                              r"\b(?:postgres(?:ql)?|mysql|mariadb|mongodb(?:\+srv)?|rediss?|amqps?|mssql|sqlserver)://[^\s`'\"]+",
                              rest, re.I)):
        take("connection string", m.group(0).split(":")[0] + ":...", m.group(0))
    # every scheme://... is a URL; an http(s) URL on a public documentation host passes,
    # but only its scheme and host are set aside: its path and query go through every check below
    for m in list(re.finditer(r"\b([a-z][a-z0-9+.-]*)://([^/\s`'\")>\]?#]*)([^\s`'\")>\]]*)", rest, re.I)):
        scheme, host, tail = m.group(1).lower(), m.group(2).lower().rsplit("@", 1)[-1].split(":")[0], m.group(3)
        if (scheme in ("http", "https") and not _private_host(host)) or not host:
            rest = rest.replace(m.group(0), " " + tail, 1)
            continue
        take("url", f"{scheme}://{host or '...'}", m.group(0))
    for m in list(re.finditer(r"(?<![:\w])//([a-z0-9_-]+(?:\.[a-z0-9_-]+)+)", rest, re.I)):
        if _private_host(m.group(1)):
            take("url", "//" + m.group(1).lower(), m.group(0))
    # email addresses (a quoted local part, any script, no dot in the domain); an example domain is fine,
    # a package or action version (`checkout@v4`, `x@1.2.3`, `x@<sha>`) is not an address
    for m in list(re.finditer(r"(?:\"[^\"\n]+\"|[^\s@<>()\[\]`'\",;:=?&]+)@([^\s@<>()\[\]`'\",;]+)", rest)):
        dom = m.group(1).rstrip(".").lower()
        if re.match(r"^(v?\d[\w.]*|<[^>]*>|[0-9a-f]{7,40}|latest|main|head|next|stable|beta|canary)$", dom):
            continue
        if not EXAMPLE_DOMAIN.search(dom):
            take("email address", _redact(m.group(0)), m.group(0))
        else:
            rest = rest.replace(m.group(0), " ")
    # public side effects in a PR body: closing keywords with an issue ref, @mentions, issue refs
    for m in list(re.finditer(r"\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)\b\s*:?\s+(?:[\w.-]+/[\w.-]+)?#\d+", rest, re.I)):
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
    # after "version ", "v" or "@"; a sentence-final period is not part of the number
    src = rest
    for m in list(re.finditer(r"(?<![\w.])(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})(?!\w|\.\d)", src)):
        octets = [int(g) for g in m.groups()]
        pre = src[:m.start()]
        if all(o < 100 for o in octets) and re.search(r"(?:\bversion |(?<![A-Za-z])v|@)$", pre, re.I):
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
    for m in list(re.finditer(r"(?<![A-Za-z0-9])((?:[A-Za-z0-9_-]+\.)+[A-Za-z]{2,})(?![A-Za-z0-9])", src)):
        name = m.group(1)
        if src[max(0, m.start() - 2):m.start()] == "*.":
            continue                       # a wildcard (*.vendor.app) names a platform, not a host
        word = re.search(r"\S*$", src[:m.start()]).group(0) + re.match(r"\S*", src[m.end():]).group(0)
        if _is_host(name, "/" in word):
            take("hostname", name.lower(), name)
    return found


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


def cmd_dedupe(args: argparse.Namespace) -> int:
    text = get_text(args)
    entries = corpus(Path(args.lessons), [Path(f) for f in args.also])
    prs = load_prs(Path(args.open_prs_json) if args.open_prs_json else None)
    verdict, nearest = classify(text, entries)
    held = pr_holding(text, prs)
    if held is not None:
        verdict = "duplicate"
        # Only the number: a PR's title and body are outsiders' text (security review P1-1).
        nearest = [{"id": f"PR #{held}", "score": 1.0, "containment": 1.0, "text": "",
                    "source": "open dev-brain lesson PR"}] + nearest[:2]
    print(json.dumps({"verdict": verdict, "nearest": nearest}, indent=2))
    return {"new": 0, "duplicate": 1, "near": 3}[verdict]


def cmd_sweep(args: argparse.Namespace) -> int:
    entries = corpus(Path(args.lessons), [])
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
            if verdict == "duplicate":
                result["in_dev_brain"].append({**item, "id": nearest[0]["id"]})
                continue
            held = pr_holding(e.text, prs)
            if held is not None:
                result["in_open_pr"].append({**item, "pr": held})
                continue
            item["verdict"] = verdict
            item["nearest"] = [{"id": n["id"], "score": n["score"]} for n in nearest]
            item["refused"] = sorted({c for c, _ in shape_findings(e.text)})
            result["missed"].append(item)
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
                "Promote each with the command shown (one lesson per run), or mark a project-only line with "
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
                    out.append({"path": path, "line": no, "id": got[0], "text": got[1]})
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
    if args.file:
        # The lesson text comes from the merged file, read with its table headers;
        # the diff only says which lines are new.
        new_lines = {g["line"] for g in got}
        path = args.path or (got[0]["path"] if got else args.file)
        got = [{"path": path, "line": e.line, "id": None if ":" in e.id else e.id, "text": e.text}
               for e in parse_lessons(Path(args.file)) if e.line in new_lines]
    print(json.dumps(got, indent=2))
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
    d = sub.add_parser("dedupe")
    d.add_argument("--lessons", required=True)
    d.add_argument("--also", nargs="*", default=[])
    d.add_argument("--open-prs-json")
    d.add_argument("--text")
    d.add_argument("--text-file")
    w = sub.add_parser("sweep")
    w.add_argument("--project-lessons", nargs="+", required=True)
    w.add_argument("--lessons", required=True)
    w.add_argument("--open-prs-json")
    w.add_argument("--json")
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
    args = ap.parse_args(argv)
    try:
        return {"shape": cmd_shape, "dedupe": cmd_dedupe, "sweep": cmd_sweep, "append": cmd_append,
                "added-lines": cmd_added}[args.cmd](args)
    except ParseError as exc:
        print(f"lessons_check.py: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
