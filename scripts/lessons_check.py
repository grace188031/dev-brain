#!/usr/bin/env python3
"""lessons_check.py: the mechanical half of the lesson loop.

A lesson travels from a project to dev-brain's skills/lessons/LESSONS.md through
/dev-brain:promote-lesson, run by hand, by /dev-brain:save after a merge, or for
lines that the weekly sweep finds. This script makes the decisions a model
could get wrong, so none of them depends on the model noticing:

  shape   --text T | --text-file F
          Refuse a line that is not template-grade by shape: a hostname, a
          private URL or an IP address, an account or org id, a connection
          string, an email address, or a secret-looking token. Exit 0 clean,
          1 refused (one line per finding naming its class; a secret, an
          email, an id or a connection string is never echoed in full), 2 usage.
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

A line carrying `<!-- dev-brain:skip <reason> -->` is not a lesson for this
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
    while i < len(s):
        c = s[i]
        if c == "\\" and i + 1 < len(s) and s[i + 1] == "|":
            cur += "\\|"
            i += 2
            continue
        if c == "`":
            tick = not tick
        if c == "|" and not tick:
            cells.append(cur.strip())
            cur = ""
        else:
            cur += c
        i += 1
    cells.append(cur.strip())
    return cells


def row_lesson(line: str) -> tuple[str | None, str] | None:
    """(id, lesson text) of a table row, or None for a header or separator row."""
    cells = split_cells(line)
    if not cells or all(re.fullmatch(r":?-{3,}:?", c) for c in cells if c):
        return None
    first = cells[0]
    if first in ("#", "Id", "ID", "id") or first.lower() in ("lesson", "rule"):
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
    """Every lesson in a Markdown file: table rows of every section, and
    top-level `-`/`*` bullets with their indented continuation lines. Fenced
    code, numbered lists, headings and prose are not lessons."""
    text = read_text(Path(path))
    name = Path(path).name
    entries: list[Entry] = []
    fence = False
    bullet: Entry | None = None

    def flush() -> None:
        nonlocal bullet
        if bullet is not None and not SKIP_MARK.search(bullet.text):
            bullet.text = re.sub(r"\s+", " ", bullet.text).strip()
            if bullet.text:
                entries.append(bullet)
        bullet = None

    for n, raw in enumerate(text.splitlines(), 1):
        line = raw.rstrip()
        if line.lstrip().startswith("```"):
            flush()
            fence = not fence
            continue
        if fence:
            continue
        if line.startswith("|"):
            flush()
            got = row_lesson(line)
            if got is None:
                continue
            rid, lesson = got
            if SKIP_MARK.search(line) or not lesson.strip():
                continue
            entries.append(Entry(rid or f"{name}:{n}", lesson, str(path), n))
            continue
        m = re.match(r"^[-*] +(.*)$", line)
        if m:
            flush()
            bullet = Entry(f"{name}:{n}", m.group(1), str(path), n)
            continue
        if bullet is not None and line.startswith((" ", "\t")) and line.strip():
            bullet.text += " " + line.strip()
            continue
        flush()
    flush()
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
    if path is None:
        return []
    try:
        data = json.loads(read_text(path))
    except ValueError as exc:
        raise ParseError(f"{path}: not JSON ({exc})") from exc
    ok = isinstance(data, list) and all(
        isinstance(p, dict) and isinstance(p.get("number"), int)
        and isinstance(p.get("title", ""), str) and isinstance(p.get("body") or "", str) for p in data)
    if not ok:
        raise ParseError(f"{path}: not a `gh pr list --json number,title,body` array (an error body?)")
    return data


def pr_holding(text: str, prs: list[dict]) -> int | None:
    a = tokens(candidate_text(text))
    for p in prs:
        b = tokens(f"{p.get('title', '')}\n{p.get('body') or ''}")
        if a and len(a & b) / len(a) >= PR_CONTAINS:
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
PUBLIC_DOC_HOSTS = re.compile(
    r"^(docs\.github\.com|code\.claude\.com|docs\.anthropic\.com|docs\.python\.org|developer\.mozilla\.org|"
    r"owasp\.org|www\.rfc-editor\.org|datatracker\.ietf\.org|semver\.org|keepachangelog\.com)$")
EXAMPLE_DOMAIN = re.compile(r"(^|\.)(example\.(com|org|net)|example|invalid|test|localhost)$")
TLDS = ("com|net|org|io|dev|app|cloud|internal|local|lan|corp|co|ai|sh|xyz|tech|site|online|me|us|uk|de|fr|"
        "ca|au|in|jp|cn|eu|info|biz|gov|edu|svc|cluster")


def _redact(v: str) -> str:
    return f"{v[:4]}... ({len(v)} characters)"


def shape_findings(text: str) -> list[tuple[str, str]]:
    found: list[tuple[str, str]] = []
    rest = text
    # connection strings (a scheme with credentials or a database scheme), before URLs
    for m in re.finditer(r"\b[a-z][a-z0-9+.-]*://[^\s/:@`]+:[^\s@`]+@[^\s`]+|"
                         r"\b(postgres(ql)?|mysql|mariadb|mongodb(\+srv)?|rediss?|amqps?|mssql|sqlserver)://[^\s`]+", rest, re.I):
        found.append(("connection string", m.group(0).split("://")[0] + "://..."))
        rest = rest.replace(m.group(0), " ")
    # secret-looking tokens
    secret_res = [
        r"-----BEGIN [A-Z ]*PRIVATE KEY",
        r"\b(gh[pousr]_|github_pat_)[A-Za-z0-9_]{8,}",
        r"\bAKIA[0-9A-Z]{12,}",
        r"\b(sk|rk|pk)[-_](live|test|proj|ant)[-_][A-Za-z0-9_-]{8,}",
        r"\bsk-[A-Za-z0-9_-]{20,}",
        r"\bxox[abprs]-[A-Za-z0-9-]{10,}",
        r"\bAIza[0-9A-Za-z_-]{20,}",
        r"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}",
    ]
    for r in secret_res:
        for m in re.finditer(r, rest):
            found.append(("secret-looking token", _redact(m.group(0))))
            rest = rest.replace(m.group(0), " ")
    for m in re.finditer(r"[A-Za-z0-9+/_=-]{24,}", rest):
        v = m.group(0)
        if re.search(r"[a-z]", v) and re.search(r"[A-Z]", v) and re.search(r"\d", v) and not re.fullmatch(r"[0-9a-f]+", v):
            found.append(("secret-looking token", _redact(v)))
            rest = rest.replace(v, " ")
    # email addresses (an example domain is fine)
    for m in re.finditer(r"[A-Za-z0-9._%+-]+@([A-Za-z0-9-]+\.)+[A-Za-z]{2,}", rest):
        dom = m.group(0).split("@", 1)[1].lower()
        if not EXAMPLE_DOMAIN.search(dom):
            found.append(("email address", _redact(m.group(0))))
        rest = rest.replace(m.group(0), " ")
    # account or org ids
    id_res = [
        r"\borg-[a-z]+-[a-z]+-[0-9]{6,}\b",
        r"\b(acct|cus|sub|pi|price|prod|prj|team|proj|org)_[A-Za-z0-9]{8,}\b",
        r"\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b",
        r"(?<![\w.])\d{12}(?![\w.])",
    ]
    for r in id_res:
        for m in re.finditer(r, rest, re.I):
            found.append(("account or org id", _redact(m.group(0))))
            rest = rest.replace(m.group(0), " ")
    # URLs: only public documentation hosts are fine
    for m in re.finditer(r"https?://([^/\s`)>\]]+)[^\s`)>\]]*", rest):
        host = m.group(1).lower().split(":")[0]
        if not PUBLIC_DOC_HOSTS.match(host) and not EXAMPLE_DOMAIN.search(host):
            found.append(("url", host))
        rest = rest.replace(m.group(0), " ")
    # IP addresses
    for m in re.finditer(r"(?<![\w.])(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})(?![\w.])", rest):
        if all(0 <= int(g) <= 255 for g in m.groups()):
            found.append(("ip address", m.group(0)))
            rest = rest.replace(m.group(0), " ")
    # bare hostnames (a wildcard pattern such as *.vendor.app names a platform, not a host)
    for m in re.finditer(rf"(?<![\w*.@/-])((?:[a-z0-9-]+\.)+(?:{TLDS}))(?![\w-])", rest, re.I):
        host = m.group(1).lower()
        start = m.start(1)
        if start >= 2 and rest[start - 2:start] == "*.":
            continue
        if EXAMPLE_DOMAIN.search(host):
            continue
        found.append(("hostname", host))
    return found


# ── append ───────────────────────────────────────────────────────────────────
def append_row(path: Path, prefix: str, lesson: str, origin: str, prevents: str) -> str:
    for v in (lesson, origin, prevents):
        if "\n" in v or "\r" in v or not v.strip():
            raise ParseError("each field is one non-empty line")
    text = read_text(path)
    lines = text.split("\n")
    last_row = None
    for i, line in enumerate(lines):
        if line.startswith("|"):
            got = row_lesson(line)
            if got and got[0] and re.match(rf"^{re.escape(prefix)}\d", got[0]) and re.fullmatch(rf"{re.escape(prefix)}\d+[a-z]?", got[0]):
                last_row = i
    if last_row is None:
        raise ParseError(f"{path}: no table row with prefix {prefix}")
    used = [int(m.group(1)) for m in re.finditer(rf"(?<![A-Za-z0-9]){re.escape(prefix)}(\d+)(?![0-9])", text)]
    new_id = f"{prefix}{max(used) + 1}"

    def cell(v: str) -> str:
        out, tick = "", False
        for ch in v.strip():
            if ch == "`":
                tick = not tick
            out += "\\|" if ch == "|" and not tick else ch
        return out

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
        pr = next(p for p in prs if p["number"] == held)
        nearest = [{"id": f"PR #{held}", "score": 1.0, "containment": 1.0, "text": pr.get("title", ""),
                    "source": "open dev-brain lesson PR"}] + nearest[:2]
    print(json.dumps({"verdict": verdict, "nearest": nearest}, indent=2))
    return {"new": 0, "duplicate": 1, "near": 3}[verdict]


def cmd_sweep(args: argparse.Namespace) -> int:
    entries = corpus(Path(args.lessons), [])
    prs = load_prs(Path(args.open_prs_json) if args.open_prs_json else None)
    result = {"missing_files": [], "missed": [], "near": [], "in_dev_brain": [], "in_open_pr": []}
    for f in args.project_lessons:
        p = Path(f)
        if not p.exists():
            result["missing_files"].append(str(p))
            continue
        for e in parse_lessons(p):
            verdict, nearest = classify(e.text, entries) if tokens(e.text) else ("duplicate", [{"id": "-"}])
            item = {"path": e.path, "line": e.line, "id": e.id, "text": e.text}
            if verdict == "duplicate":
                result["in_dev_brain"].append({**item, "id": nearest[0]["id"]})
                continue
            held = pr_holding(e.text, prs)
            if held is not None:
                result["in_open_pr"].append({**item, "pr": held})
                continue
            item["verdict"] = verdict
            item["nearest"] = [{"id": n["id"], "score": n["score"]} for n in nearest]
            result["missed"].append(item)
    if args.json:
        Path(args.json).write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    out = ["## Lessons sweep", ""]
    for m in result["missing_files"]:
        out.append(f"- no project lessons file: `{m}` (nothing to sweep there)")
    out.append(f"- already in dev-brain: {len(result['in_dev_brain'])}; in an open dev-brain lesson PR: "
               f"{len(result['in_open_pr'])}; not yet in dev-brain: {len(result['missed'])}")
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


def added_lines(diff: str, only: str | None) -> list[dict]:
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
        if raw.startswith("-"):
            continue
        if raw.startswith("+"):
            line = raw[1:]
            no = new_no
            new_no += 1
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
    print(json.dumps(added_lines(read_text(Path(args.diff_file)), args.path), indent=2))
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
    args = ap.parse_args(argv)
    try:
        return {"shape": cmd_shape, "dedupe": cmd_dedupe, "sweep": cmd_sweep, "append": cmd_append,
                "added-lines": cmd_added}[args.cmd](args)
    except ParseError as exc:
        print(f"lessons_check.py: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
