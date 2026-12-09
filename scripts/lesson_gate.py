#!/usr/bin/env python3
"""lesson_gate.py: the Lesson gate's verdict on a pull request into staging.

The workflow .github/workflows/lesson-gate.yml runs this script from main's
checkout (never the PR's). It judges the PR from git OBJECTS bound to the event's
head SHA: the workflow fetches the PR head and staging as objects (nothing from
the PR is checked out or executed) and passes rev-parsed commit SHAs. The script
reads them with `git -C <repo>` plumbing (argument lists, no shell, a fixed
environment, a timeout); the open-PR list is the only other input.

What a pass means (the workflow's header comment has the whole threat model): the
judge's code always comes from main, but GitHub matches the required check "Lesson
gate" by name, so this is a control against mistakes and against people without
write access, not against a malicious writer. main and the apps are protected by the
batch check (scripts/lesson_batch.py, on every PR into main) and the human batch review
before a release. staging is public: a row that lands there is published, and RETRACT does not
unpublish history.

  lesson_gate.py --repo PATH --head SHA --staging SHA --main SHA
                 [--open-prs-json PRS.json --pr-number N] [--scan-dir DIR]
                 [--pr-title-file TITLE.txt]

  --repo        a git repository holding the three commits (the workflow's checkout of main).
  --head        the PR head commit (the event's head SHA, verified by the workflow
                against the fetched refs/pull/<n>/head).
  --staging     the staging tip fetched at judge time.
  --main        main's tip.
  --open-prs-json  optional: every open PR into staging as `gh api --paginate --slurp
                repos/{owner}/{repo}/pulls?state=open&base=staging` returns it (a list of
                pages, each a list of pull objects); needs --pr-number, this PR's.
  --scan-dir    a directory that does not exist yet or is empty (else exit 2). On a pass
                that adds text (LESSON-ONLY, RETRACT) the gate writes the texts the
                workflow's secret scan reads, ONE FILE EACH, so no pattern can run from one
                text into the next: row-01.txt ... (each inserted row and a newline),
                title.txt (with --pr-title-file) and message.txt (the head commit's message),
                each as the scan reads it (MESSAGE: the allowed trailer's address set aside).
                Rule SCAN: before it passes, the gate runs lessons_check.shape_findings on
                each of these texts exactly as written, so its verdict covers them. Nothing
                is written on SYNC or on a refusal.
  --pr-title-file  optional: a file holding the PR title exactly (the workflow writes it from
                env:, never interpolated); rule MESSAGE applies to it.

Exit 0 = PASS, 1 = REFUSED (a `Lesson gate: REFUSED (rule X)` or `(rules X, Y)` line naming
every rule that refused, then one `REFUSED: <reason>` line per reason), 2 = usage, a git
failure or malformed input (never a pass).

## Rules (the contract)

G. Inputs. --head, --staging and --main are each 40 lowercase hex characters naming a
   commit object in --repo, else exit 2. Every git call runs with an argument list
   (never a shell), GIT_CONFIG_NOSYSTEM=1, GIT_CONFIG_GLOBAL=/dev/null,
   GIT_TERMINAL_PROMPT=0, GIT_NO_REPLACE_OBJECTS=1, `-c core.fsmonitor=false -c
   protocol.file.allow=never` and a timeout; any git failure (a non-zero exit where
   the rule does not define one, a timeout, a missing object) is exit 2, never a pass.
   A malformed --open-prs-json, or more than OPEN_PRS_CAP same-repository lesson PRs
   in it, is exit 2, and so are an unreadable --pr-title-file and a --scan-dir that is
   not empty. The staging blob of skills/lessons/LESSONS.md over BLOB_CAP or not UTF-8
   is exit 2 (staging is input, not the PR's change). Past SYNC and TREE, main's
   skills/lessons/LESSONS.md is read too: missing, over BLOB_CAP or not UTF-8 is exit 2.

SYNC. `git merge-base --is-ancestor <head> <main>` succeeds (head is main's tip or one
   of its ancestors): PASS, and nothing else is checked. (GitHub then merges main's
   commits into staging.)

ONE-COMMIT. Otherwise the PR is exactly one commit on the staging tip: <head> is not
   already on staging, has exactly one parent, and that parent is <staging>. A merge
   commit (two or more parents), a root commit, a parent that is an older staging
   commit ("staging has moved: rebase this branch onto staging (one commit on its
   tip)"), two or more commits over staging, or a parent not on staging at all is
   REFUSED, each with its own message.

MESSAGE. The head commit object (`git cat-file commit`) has only the headers tree,
   parent, author, committer and gpgsig (COMMIT_HEADERS; a line starting with a space
   only continues gpgsig): an `encoding` or any other header, which could carry text
   no reviewer sees, is REFUSED. Its message (the text after the headers, not the
   author or committer name and email, which are not checked or scanned) is UTF-8,
   not empty or whitespace only, at most MESSAGE_CAP characters, holds only newlines
   and the characters rule R1 allows in a row, and lessons_check.shape_findings finds
   nothing in it (a refusal names the class and the redacted form). The one exception
   to the scan: a whole line that is exactly `Co-Authored-By: <name> <noreply@anthropic.com>`
   (CO_AUTHOR: that address only, the trailer Claude Code writes) is scanned without
   its address; the same address anywhere else, or any other address, is refused.
   With --pr-title-file the PR title is held to the same rules (UTF-8, not empty or
   whitespace only, the cap, R1's characters with no newline, the scan).

TREE. `git diff-tree -r -t --no-renames --raw <staging> <head>` (-t: tree entries too,
   so an added empty tree is seen) lists path skills/lessons/LESSONS.md, status M, old
   and new mode 100644. A tree entry 040000 -> 040000, status M, whose path is a proper
   parent of another listed path only holds that change and is dropped (skills and
   skills/lessons for the file; a refusal names an offending path, not its parent
   trees). Any other entry is REFUSED: another path (a path under checks/drafts/ as
   "needs the maintainer's review": draft checks are code), an added, deleted or
   type-changed tree (an added empty tree included), a gitlink or a symlink beside the
   file; a mode change, a symlink (120000), a gitlink (160000), an add, a delete or a
   type change of the file. Both blobs are read with `git cat-file`; a head blob over
   BLOB_CAP bytes or not UTF-8 is REFUSED.

Both texts are then split on "\\n" only, so a CR, the final newline and every byte of
every line count. The head is either:

LESSON-ONLY. The parent text with one to MAX_ROWS lines INSERTED and nothing else
   (every parent line appears in the head, in order and byte-identical), and:
   RELEASED. every `|` line of main's skills/lessons/LESSONS.md is a whole line of the
       head, byte for byte (a line of the head that merely contains it does not
       count): a lesson PR never lands on a staging that lacks or changed a released
       row. A staging that is behind main is synced first. (RETRACT has its own,
       narrower rule; SYNC checks nothing.)
   Each inserted line:
   R1. is at most ROW_CAP characters, and holds only printable ASCII (U+0020 to
       U+007E) and the characters of ALLOWED_EXTRA; any other character is refused,
       named by its code point (`U+XXXX`, never the character itself);
   R2. holds no `<!--` and no `-->` (an HTML comment is invisible when rendered);
   R3. starts with `|`, ends with an unescaped `|`, and is not a header or separator
       row;
   R4. sits directly after the last row of an existing lessons table of the parent:
       a table outside fenced code with a header row and a separator row, whose
       header's first column is `#` or `Id` and which has a Lesson or Rule column
       (lessons_check.header_columns), not marked `dev-brain:skip` (on the header line
       or the line above it), and whose rows' ids (lessons_check.ID_RE: a letter
       suffix allowed) share one prefix. That table must hold the LAST row, in file
       order, whose first cell has that prefix (where lessons_check.append_row
       appends). Several inserted rows at one place are appended in order; a row
       mid-table, before the separator, after the blank line below a table, in prose
       or in a new section is refused;
   R5. has as many cells as its table's header (lessons_check.split_cells), none empty,
       and exactly that many plus one unescaped `|` (a `|` with no `\\` before it),
       counting those inside backticks: GitHub splits a row on every unescaped `|`
       before it reads code spans, so `a|b` in backticks is refused and `a\\|b` is not;
   R6. its RAW first cell (the text between the first two `|`) is exactly one space,
       the id, one space, as append_row writes it; the id is the table's prefix plus
       one more than the highest number of that prefix in the first cell of ANY `|`
       line of the parent, of main's file (so an id released to main is never reused,
       even after staging lost it), of the rows inserted before it, or of
       lessons_check.RESERVED_IDS; no letter suffix;
   R7. lessons_check.shape_findings finds nothing in it (hostnames, emails, tokens,
       private paths, ...). A refusal names the finding class and lessons_check's
       redacted form; the row itself is never printed;
   R8. its Lesson cell is not a `duplicate` (lessons_check.classify) of a lesson of the
       parent file or of a row inserted before it, compared twice: as lessons_check
       normalises it, and again with every character other than letters, digits,
       whitespace and `-` turned into a space first (so text hidden in parentheses, a
       link target or a date-carrying aside is compared too). `near` passes and is
       printed as a note; a lesson with no words left after normalisation is refused;
   R9. with --open-prs-json: no OTHER open PR with a lower number, whose head is in the
       same repository as its base and on a `lesson/...` branch, holds the same lesson
       (lessons_check.pr_holding), so of two PRs with one lesson the older one wins.
       Fork PRs and other branches are dropped before anything is counted.
   R10. it holds no text that renders as something other than itself. Each cell (GitHub
       splits cells on unescaped `|` first) is read for code spans as CommonMark does:
       a run of n backticks opens a span the next run of exactly n backticks closes; a
       run with no closer is literal text, so what follows it is checked. Outside code
       spans the gate refuses: a backslash, except in `\\|` (no escape can turn markup
       on or off); `<` followed by a letter, `/`, `!` or `?` (an HTML tag, comment,
       declaration or processing instruction, or an autolink such as `<https://...>`);
       `&#`, and `&` followed by letters or digits and `;` (a character reference);
       `](`, `][`, `![` and `[^` (a link, image, reference or footnote: a link title or
       target is not shown); and `$` (GitHub renders `$...$`, `$$...$$` and a `$` next
       to a code span as math, and `\\phantom{...}` hides text). Inside a code span all
       of these are allowed. On the whole raw line, a whitespace-delimited token that
       contains `://`, or `www.` at its start or after a character that is not a
       letter or digit, holds no backtick and no backslash: GitHub's extended autolink
       takes them into the URL, so a code span written after it never opens. A bare
       URL with a space after it is visible text and allowed.
   The head must still parse (lessons_check.parse_file: no ParseError).

RETRACT. The parent text with one to MAX_ROWS whole lines REMOVED and nothing else
   changed. Every removed line is a WHOLE row of a lessons table of the parent (as R4
   recognises tables): R6's raw id cell (a letter suffix allowed), a final unescaped
   `|`, and its header's number of cells (split_cells and R5's `|` count); and it is
   not, as a whole line, a line of main's skills/lessons/LESSONS.md: only candidates,
   rows that never reached main, can be retracted. RELEASED does not apply and the id
   is not compared with main's: when main took a candidate's id for another row (staging
   `| C2 | A |`, main `| C2 | B |`), the sync conflicts and retracting the candidate is
   the way out. The head must still parse. The removed ids are printed.

A change that both inserts and removes lines (an edit is both) is REFUSED: one kind
per PR.

Output. Every text that comes from the PR (paths, ids, cells, notes) is printed
through shown(): control, format and line-separator characters become `?`, `::` and
`##[` are broken up (no line can be a workflow command), `%` becomes `%25` (no `%0A`
command escape) and a run of three backticks is broken. A refused row is never
echoed. A passing row is printed in full: its id, its sha256, and every cell under
its header's name, so the batch reviewer's summary hides nothing.

Known limits (not judged here):
- A shortcut reference `[foo]` passes R10: it links only to a definition `[foo]: ...`,
  the file has none, and a row cannot add one (a definition is not a `|` line).
- A RETRACT verdict can go stale: a candidate released to main after the gate
  passed its retraction but before the merge. The batch check before a release and
  RELEASED on the next lesson PR catch it afterwards.
- The PR body and the message GitHub's merge box writes are not judged.
"""

from __future__ import annotations

import argparse
import hashlib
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
ROW_ID = re.compile(r"([A-Z]{1,3})(\d+)[a-z]?")      # lessons_check.ID_RE, with the prefix captured
RAW_ID_CELL = re.compile(r"\| ([A-Z]{1,3}\d+[a-z]?) \|")   # append_row's `| <id> |`, nothing else
# R1. A row (and the commit message) holds printable ASCII and these characters only:
# the live skills/lessons/LESSONS.md on main (2026-12-08, 217 `|` lines) uses ASCII
# plus U+00A7 (the section sign, 9 times) and nothing else.
ALLOWED_EXTRA = frozenset("§")
# R1. The longest `|` line of that file is 783 characters; 1,500 leaves room and bounds
# the shape check's time (ten rows of 19,900 characters took 29 s).
ROW_CAP = 1500
# MESSAGE. The one email address a commit message may carry, and only as this whole line
# (the trailer Claude Code writes): the scan sees the line with the address set aside.
COMMIT_HEADERS = frozenset((b"tree", b"parent", b"author", b"committer", b"gpgsig"))
CO_AUTHOR = re.compile(r"(Co-Authored-By: [^\s<>@](?:[^<>@\n]{0,98}[^\s<>@])?) <noreply@anthropic\.com>")
# R10. Outside code spans: an HTML tag, comment, declaration or processing instruction
# (also an autolink), anything that may be a character reference, a link, image,
# reference or footnote, and math. URL_TOKEN: a whitespace-delimited token GitHub's
# extended autolink may read as a URL.
HTML_START = re.compile(r"<[A-Za-z/!?]")
CHAR_REF = re.compile(r"&(?:#|[A-Za-z0-9]+;)")
LINK = re.compile(r"\][(\[]|!\[|\[\^")
URL_TOKEN = re.compile(r"://|(?:^|[^A-Za-z0-9])www\.", re.I)
UNESCAPED_PIPE = re.compile(r"(?<!\\)\|")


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
    then every directly following `|` line as a row (lessons_check._parse's shape).
    Lines inside fenced code (lessons_check._parse's fence rule) hold no table."""
    out: list[Table] = []
    cur: Table | None = None
    fence = False
    i = 0
    while i < len(lines):
        line = lines[i]
        if line.lstrip().startswith("```"):
            fence = not fence
            cur = None
            i += 1
            continue
        if fence or not line.startswith("|"):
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


def bad_characters(text: str, also: str = "") -> list[str]:
    """The code points outside printable ASCII, ALLOWED_EXTRA and `also`, as `U+XXXX`."""
    bad = sorted({ord(ch) for ch in text if not ("\x20" <= ch <= "\x7e" or ch in ALLOWED_EXTRA or ch in also)})
    return [f"U+{cp:04X}" for cp in bad]


def content_findings(line: str) -> list[str]:
    """R1, R2 and R10 for one inserted line: length, characters, HTML comment markers,
    hidden text."""
    if len(line) > ROW_CAP:
        return [f"{len(line)} characters: a row has at most {ROW_CAP}"]
    out = []
    bad = bad_characters(line)
    if bad:
        out.append("a character outside printable ASCII and the allow-list: " + ", ".join(bad[:8])
                   + (f" and {len(bad) - 8} more" if len(bad) > 8 else ""))
    if "<!--" in line or "-->" in line:
        out.append("an HTML comment marker (`<!--` or `-->`): a comment is invisible when rendered")
    return out + hidden_findings(line)


def outside_code(cell: str) -> str:
    """The text of one table cell outside its code spans, as CommonMark reads them: a
    run of n backticks opens a span that the next run of exactly n backticks closes
    (backslashes inside are literal); a run with no such closer is literal text. A code
    span becomes a space, and so does `\\|` (the table's escaped pipe); every other
    character outside a span, a backslash included, is kept as it is for R10 to judge."""
    out, i, n = [], 0, len(cell)
    while i < n:
        c = cell[i]
        if c == "\\" and i + 1 < n and cell[i + 1] == "|":
            out.append(" ")
            i += 2
            continue
        if c == "`":
            j = i
            while j < n and cell[j] == "`":
                j += 1
            width = j - i
            k = j
            while k < n:                         # the next run of exactly `width` backticks
                if cell[k] != "`":
                    k += 1
                    continue
                m = k
                while m < n and cell[m] == "`":
                    m += 1
                if m - k == width:
                    break
                k = m
            if k < n:
                out.append(" ")
                i = k + width
            else:
                out.append(" " * width)          # no closer: the run is literal backticks
                i = j
            continue
        out.append(c)
        i += 1
    return "".join(out)


def hidden_findings(line: str) -> list[str]:
    """R10 for one inserted line: markup that renders as something other than its text.
    GitHub splits a row into cells on every unescaped `|` before it reads code spans,
    so each cell is read on its own."""
    cells = [outside_code(cell) for cell in UNESCAPED_PIPE.split(line)]
    found = set()
    for text in cells:
        if "\\" in text:
            found.add("backslash")
        if HTML_START.search(text):
            found.add("html")
        if CHAR_REF.search(text):
            found.add("ref")
        if LINK.search(text):
            found.add("link")
        if "$" in text:
            found.add("math")
    # The extended autolink reads a URL up to the next whitespace before any code span
    # opens, so a backtick or backslash in such a token is refused wherever it stands.
    if any(URL_TOKEN.search(t) and ("`" in t or "\\" in t) for t in line.split()):
        found.add("url")
    messages = {
        "backslash": "a backslash outside a code span other than `\\|` (an escape can turn markup on or off)",
        "html": "HTML outside a code span (`<` then a letter, `/`, `!` or `?`: a tag or an autolink can "
                "hide text); write it inside backticks",
        "ref": "a character reference outside a code span (`&#`, or `&name;`: it renders as another "
               "character); write it inside backticks",
        "link": "a Markdown link, image, reference or footnote outside a code span (a link title or target "
                "is not shown); write the URL as plain text",
        "math": "a `$` outside a code span (GitHub renders `$...$`, `$$...$$` and `$` next to a code span "
                "as math, which can hide text); write it inside backticks",
        "url": "a backtick or backslash in a URL token (GitHub's autolink takes it into the URL, so a code "
               "span after it never opens); put a space after the URL",
    }
    return [messages[k] for k in ("backslash", "html", "ref", "link", "math", "url") if k in found]


def raw_id(line: str) -> str | None:
    """The id of a row whose RAW first cell is one space, the id, one space."""
    m = RAW_ID_CELL.match(line)
    return m.group(1) if m else None


def plain(text: str) -> str:
    """R8's second reading: every character but letters, digits, whitespace and `-`
    becomes a space, so lessons_check.tokens strips no parenthesis, link or comment."""
    return re.sub(r"[^A-Za-z0-9\s-]", " ", text)


def duplicate_of(results: tuple) -> str | None:
    """`<id> (score s)` of the first `duplicate` among (lessons_check's reading, plain()
    reading) classify results, or None."""
    for (verdict, nearest), how in zip(results, ("", ", text in parentheses or links included")):
        if verdict == "duplicate":
            return f"{shown(nearest[0]['id'], 20)} (score {nearest[0]['score']}{how})"
    return None


def without_parent_trees(entries: list[tuple[list[str], list[str]]]) -> list[tuple[list[str], list[str]]]:
    """diff-tree -t entries without each tree that only holds a listed change: a
    040000 -> 040000, M entry whose path is a proper parent of another listed path
    (skills and skills/lessons for the file itself). An added, deleted or type-changed
    tree, or a modified one that holds nothing listed, stays."""
    listed = [p for _, paths in entries for p in paths]
    return [(meta, paths) for meta, paths in entries
            if not (len(paths) == 1 and meta[0] == meta[1] == "040000" and meta[4] == "M"
                    and any(q.startswith(paths[0] + "/") for q in listed))]


# ── one inserted row (shared with scripts/lesson_batch.py) ───────────────────
def lessons_tables(lines: list[str]) -> dict[int, Table]:
    """R4's places: the index of the line after each lessons table's last row, mapped to
    that table."""
    return {t.rows[-1] + 1: t for t in tables(lines) if t.lessons and t.rows}


def lesson_column(lines: list[str], table: Table) -> int:
    """The index of the table's Lesson (or Rule) column."""
    return lc.header_columns(lc.split_cells(lines[table.header]))[1]


def row_shape(line: str, point: int, base: list[str], by_point: dict[int, Table]
              ) -> tuple[list[str], Table | None, str | None, list[str]]:
    """R1 to R5 and R6's raw id cell for one inserted line: (refusal reasons, its table,
    its id, its cells). `point` is its insertion point in base (the index of the base
    line it goes before); by_point is lessons_tables(base). The id's number (the rest of
    R6) is the caller's rule."""
    content = content_findings(line)
    if content:
        return content, None, None, []
    if not (line.startswith("|") and line.endswith("|") and not line.endswith("\\|")):
        return ["not a table row (`| ... |`)"], None, None, []
    cells = lc.split_cells(line)
    if lc.is_separator(cells) or cells[0].lower() in ("#", "id"):
        return ["a header or separator row"], None, None, []
    table = by_point.get(point)
    if table is None or last_row_of(base, table.prefix) != point - 1:
        return ["not at the end of the last table of its section (a row is appended "
                "after the last row of an existing lessons table, nowhere else)"], None, None, []
    if len(cells) != table.ncols:
        return [f"{len(cells)} columns, its table has {table.ncols}"], None, None, []
    pipes = len(UNESCAPED_PIPE.findall(line))
    if pipes != table.ncols + 1:
        return [f"{pipes} unescaped `|`, its table's rows have {table.ncols + 1} (GitHub "
                "splits a row on every unescaped `|`, inside backticks too: write `\\|`)"], None, None, []
    if any(not c.strip() for c in cells):
        return ["an empty cell"], None, None, []
    rid = raw_id(line)
    if rid is None:
        return ["the id cell is not `| <id> |` (one space, the id, one space, as "
                "lessons_check.py append writes it)"], None, None, []
    return [], table, rid, cells


def plain_entries(entries: list[lc.Entry]) -> list[lc.Entry]:
    """The entries with plain() text (R8's second reading)."""
    return [lc.Entry(e.id, plain(e.text), e.path, e.line) for e in entries]


def duplicate_check(lesson: str, corpus: list[lc.Entry], plain_corpus: list[lc.Entry], seen: list[lc.Entry]
                    ) -> tuple[str | None, tuple[str, list[dict]], tuple[str, list[dict]]]:
    """R8 for one lesson: (refusal or None, (verdict, nearest) against the corpus as
    lessons_check reads it, the same on plain() text). `seen` are the rows inserted
    before this one in the same change; plain_corpus is plain_entries(corpus)."""
    try:
        verdict, nearest = lc.classify(lesson, corpus)
        mine = lc.classify(lesson, seen) if seen else ("new", [])
        p_verdict, p_nearest = lc.classify(plain(lesson), plain_corpus)
        p_mine = lc.classify(plain(lesson), plain_entries(seen)) if seen else ("new", [])
    except lc.ParseError:
        return "the lesson has no words left after normalisation", ("new", []), ("new", [])
    found = ((verdict, nearest), (p_verdict, p_nearest))
    dup = duplicate_of(found)
    if dup is not None:
        return f"duplicate of {dup}", *found
    dup = duplicate_of((mine, p_mine))
    if dup is not None:
        return f"duplicate of {dup}, inserted in this PR", *found
    return None, *found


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
    """(refusal reasons, (old blob, new blob)) of the one-file change. -t lists tree
    entries too (an added empty tree holds no blob, so -r alone never lists it)."""
    raw = git.out("diff-tree", "-r", "-t", "--no-renames", "--raw", "-z", "--no-abbrev", "--no-ext-diff",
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
    entries = without_parent_trees(entries)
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


def scanned_text(text: str) -> str:
    """The text the secret scan reads: each whole line that is exactly the allowed
    Co-Authored-By trailer loses its address (the name is still scanned)."""
    return "\n".join(m.group(1) if (m := CO_AUTHOR.fullmatch(line)) else line for line in text.split("\n"))


def text_findings(what: str, text: str, newline: bool) -> list[str]:
    """MESSAGE's rules for a commit message (newline allowed) or the PR title: the cap,
    the characters, and lessons_check.shape_findings on scanned_text()."""
    if len(text) > MESSAGE_CAP:
        return [f"the {what} has {len(text)} characters: at most {MESSAGE_CAP}"]
    reasons = []
    bad = bad_characters(text, also="\n" if newline else "")
    if bad:
        reasons.append(f"the {what} holds a character outside printable ASCII, "
                       + ("newline " if newline else "") + "and the allow-list: " + ", ".join(bad[:8]))
    reasons += [f"the {what}: {cls}: {shown(seen_as)}" for cls, seen_as in lc.shape_findings(scanned_text(text))]
    return reasons


def header_findings(header: bytes) -> list[str]:
    """MESSAGE: the commit object's headers are tree, parent, author, committer and
    gpgsig (whose signature continues on lines that start with a space), nothing else:
    an `encoding` or any other header could carry text no reviewer sees."""
    out, prev = [], None
    for line in header.split(b"\n"):
        if line.startswith(b" "):
            if prev != b"gpgsig":
                out.append("a header continuation line outside gpgsig in the commit object")
            continue
        prev = line.split(b" ", 1)[0]
        if prev not in COMMIT_HEADERS:
            out.append(f"the commit object has a `{shown(prev.decode('ascii', 'replace'), 40)}` header: only "
                       "tree, parent, author, committer and gpgsig are allowed")
    return out[:5]


def commit_message(git: Git, head: str) -> tuple[str | None, list[str]]:
    """(the message as the secret scan reads it, refusal reasons)."""
    raw = git.out("cat-file", "commit", head)
    header, sep, body = raw.partition(b"\n\n")
    bad = header_findings(header)
    if bad:
        return None, bad
    try:
        msg = body.decode("utf-8") if sep else ""
    except UnicodeDecodeError:
        return None, ["the commit message is not UTF-8"]
    if not msg.strip():
        return None, ["the commit message is empty: say what the PR adds or retracts"]
    return scanned_text(msg), text_findings("commit message", msg, newline=True)


def pr_title(path: str | None) -> tuple[str | None, list[str]]:
    """(the title as the secret scan reads it, refusal reasons); (None, []) without --pr-title-file."""
    if path is None:
        return None, []
    try:
        with open(path, "rb") as f:
            raw = f.read(4 * MESSAGE_CAP + 1)
    except OSError as exc:
        raise InputError("--pr-title-file: unreadable") from exc
    try:
        title = raw.decode("utf-8")
    except UnicodeDecodeError:
        return None, ["the PR title is not UTF-8"]
    if not title.strip():
        return None, ["the PR title is empty"]
    return scanned_text(title), text_findings("PR title", title, newline=False)


# ── the decision ─────────────────────────────────────────────────────────────
def lesson_only(parent_text: str, head_text: str, added: list[tuple[int, int, str]], main_lines: list[str],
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
    plain_corpus = plain_entries(corpus)
    by_point = lessons_tables(base)
    reasons: list[str] = []
    notes: list[str] = []
    accepted: list[tuple[str, str, Table]] = []
    seen: list[lc.Entry] = []
    extra_lines: list[str] = []          # inserted rows so far, for the id counter
    for n, (point, lineno, line) in enumerate(added, 1):
        where = f"inserted line {n} (head line {lineno})"
        bad, table, rid, cells = row_shape(line, point, base, by_point)
        if bad:
            reasons += [f"{where}: {b}" for b in bad]
            continue
        s = line
        want = f"{table.prefix}{max(used_numbers(base + main_lines + extra_lines, table.prefix)) + 1}"
        if rid != want:
            reasons.append(f"{where}: id {shown(rid, 20)}, the next id of this section is {want}")
            continue
        findings = lc.shape_findings(s)
        if findings:
            reasons += [f"{rid}: {cls}: {shown(seen_as)}" for cls, seen_as in findings]
            continue
        lesson = cells[lesson_column(base, table)]
        why, (verdict, nearest), _ = duplicate_check(lesson, corpus, plain_corpus, seen)
        if why is not None:
            reasons.append(f"{rid}: {why}")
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


def main_text_lines(git: Git, main: str) -> list[str]:
    """main's LESSONS.md split on "\\n"; any failure to read it is exit 2."""
    main_blob = git.out("rev-parse", "--verify", "--end-of-options", f"{main}:{LESSONS_PATH}").decode().strip()
    main_raw = git.blob(main_blob)
    if main_raw is None:
        raise InputError(f"main's {LESSONS_PATH} is over {BLOB_CAP} bytes")
    try:
        return main_raw.decode("utf-8").split("\n")
    except UnicodeDecodeError as exc:
        raise InputError(f"main's {LESSONS_PATH} is not UTF-8") from exc


def released_missing(main_lines: list[str], head_lines: list[str]) -> list[str]:
    """RELEASED: each `|` line of main's file that is not a whole line of the head, as a
    refusal (its id when it has one, else its line number on main)."""
    have = set(head_lines)
    out = []
    for n, line in enumerate(main_lines, 1):
        if line.startswith("|") and line not in have:
            what = raw_id(line) or f"line {n}"
            out.append(f"main's row {shown(what, 20)} is not in the head byte for byte: a released row is never "
                       "changed or removed (if staging is behind main, sync it first)")
    return out[:20] + ([f"... and {len(out) - 20} more of main's rows"] if len(out) > 20 else [])


def whole_row(line: str, table: Table) -> bool:
    """A whole row of its table: the raw id cell, a final unescaped `|`, the header's cells."""
    return (raw_id(line) is not None and line.endswith("|") and not line.endswith("\\|")
            and len(UNESCAPED_PIPE.findall(line)) == table.ncols + 1 and len(lc.split_cells(line)) == table.ncols)


def retract(parent_text: str, head_text: str, gone: list[int], main_lines: list[str]) -> tuple[list[str], list[str]]:
    """(refusal reasons, removed ids)."""
    base = parent_text.split("\n")
    if len(gone) > MAX_ROWS:
        return [f"{len(gone)} lines removed: at most {MAX_ROWS} rows per PR"], []
    rows = {r: t for t in tables(base) if t.lessons for r in t.rows}
    main_set = set(main_lines)
    reasons, ids = [], []
    for j in gone:
        if j not in rows:
            reasons.append(f"removed line {j + 1} is not a row of a lessons table: a retraction removes rows only")
            continue
        rid = raw_id(base[j])
        if rid is None:
            reasons.append(f"removed line {j + 1} has no `| <id> |` id cell: only an appended row can be retracted")
            continue
        if not whole_row(base[j], rows[j]):
            reasons.append(f"removed line {j + 1} ({shown(rid, 20)}) is not a whole row of its table (a final `|` "
                           "and the header's cells): a retraction removes whole candidate rows only")
            continue
        if base[j] in main_set:
            reasons.append(f"removed row {shown(rid, 20)} is a line of main's {LESSONS_PATH}: a released row "
                           "is never retracted, only a candidate (a row that never reached main)")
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


def refused(reasons: list[str] | list[tuple[str, str]], rule: str | None = None) -> int:
    """Print the refusal: reasons as (rule, reason) pairs, or plain reasons of one rule.
    The header names every rule that refused, in the order they were checked."""
    pairs = [(rule, r) for r in reasons] if rule is not None else reasons
    rules = list(dict.fromkeys(name for name, _ in pairs))
    print(f"Lesson gate: REFUSED (rule{'s' if len(rules) > 1 else ''} {', '.join(rules)})")
    for _, r in pairs:
        print(f"REFUSED: {r}")
    return 1


def scan_dir(path: str) -> Path:
    """--scan-dir: a directory that does not exist yet or is empty (exit 2 otherwise),
    so every file in it after a pass is one the gate wrote and checked."""
    d = Path(path)
    try:
        if d.exists() and (not d.is_dir() or any(d.iterdir())):
            raise InputError("--scan-dir: exists and is not an empty directory")
    except OSError as exc:
        raise InputError("--scan-dir: unreadable") from exc
    return d


def scan_files(rows: list[str], title: str | None, msg: str | None) -> dict[str, str]:
    """The texts the workflow's secret scan reads, one file each (lessons_check.py scan
    reads every file on its own), so no pattern can run from one text into the next."""
    files = {f"row-{n:02d}.txt": s + "\n" for n, s in enumerate(rows, 1)}
    if title is not None:
        files["title.txt"] = title
    if msg is not None:
        files["message.txt"] = msg
    return files


def decide(args: argparse.Namespace) -> int:
    for name in ("head", "staging", "main"):
        if not SHA_RE.fullmatch(getattr(args, name)):
            raise InputError(f"--{name}: not 40 lowercase hex characters")
    if args.open_prs_json is not None and args.pr_number is None:
        raise InputError("--open-prs-json needs --pr-number")
    out_dir = scan_dir(args.scan_dir) if args.scan_dir is not None else None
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

    # MESSAGE (the commit object, its message and the PR title) and TREE
    reasons: list[tuple[str, str]] = []
    msg, why = commit_message(git, head)
    title, title_why = pr_title(args.pr_title_file)
    reasons += [("MESSAGE", r) for r in why + title_why]
    tree_reasons, blobs = check_tree(git, parent, head)
    reasons += [("TREE", r) for r in tree_reasons]
    if blobs is None:
        return refused(reasons)
    old_raw, new_raw = git.blob(blobs[0]), git.blob(blobs[1])
    if old_raw is None:
        raise InputError(f"the staging {LESSONS_PATH} is over {BLOB_CAP} bytes")
    if new_raw is None:
        return refused(reasons + [("TREE", f"{LESSONS_PATH} is over {BLOB_CAP // (1024 * 1024)} MB")])
    try:
        parent_text = old_raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise InputError(f"the staging {LESSONS_PATH} is not UTF-8") from exc
    try:
        head_text = new_raw.decode("utf-8")
    except UnicodeDecodeError:
        return refused(reasons + [("TREE", f"the head {LESSONS_PATH} is not UTF-8")])

    base, new = parent_text.split("\n"), head_text.split("\n")
    main_lines = main_text_lines(git, main)
    added, missing = inserted(base, new)
    if missing is None:
        reasons += [("RELEASED", r) for r in released_missing(main_lines, new)]
        r2, notes, accepted = lesson_only(parent_text, head_text, added, main_lines, prs, args.pr_number)
        reasons += [("LESSON-ONLY", r) for r in r2]
        rows = [s for _, s, _ in accepted]
    else:
        gone = removed(base, new)
        if gone is None:
            return refused(reasons + [("LESSON-ONLY", f"{LESSONS_PATH} both removes or changes lines and inserts "
                                       "others (an edit is both): a PR either appends rows or retracts candidate "
                                       "rows, one kind per PR")])
        r2, ids = retract(parent_text, head_text, gone, main_lines)
        reasons += [("RETRACT", r) for r in r2]
        rows = []
    files = scan_files(rows, title, msg)
    if not reasons:                 # the scan's texts exactly as written: the verdict covers them
        reasons += [("SCAN", f"{name}: {cls}: {shown(seen_as)}")
                    for name, text in files.items() for cls, seen_as in lc.shape_findings(text)]
    if reasons:
        return refused(reasons)
    if missing is None:
        print(f"Lesson gate: PASS (rule LESSON-ONLY): {len(accepted)} row(s) appended: "
              + ", ".join(shown(rid, 20) for rid, _, _ in accepted))
        for rid, s, table in accepted:      # in full: ROW_CAP bounds it, the batch review reads it all
            print(f"- {shown(rid, 20)}  sha256 {hashlib.sha256(s.encode('utf-8')).hexdigest()}")
            for name, cell in zip(lc.split_cells(base[table.header]), lc.split_cells(s)):
                print(f"    {shown(name, 60)}: {shown(cell, 4 * ROW_CAP)}")
        for note in notes:
            print(f"note: {note}")
    else:
        print(f"Lesson gate: PASS (rule RETRACT): {len(ids)} candidate row(s) removed: "
              + ", ".join(shown(i, 20) for i in ids))
    if out_dir is not None:
        out_dir.mkdir(parents=True, exist_ok=True)
        for name, text in files.items():
            (out_dir / name).write_text(text, encoding="utf-8")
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
    ap.add_argument("--scan-dir")
    ap.add_argument("--pr-title-file")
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
