#!/usr/bin/env python3
"""PR body check (story-58-7): `## Docs updated` and `## Lessons recorded`.

Every PR body to `staging` or `main` must carry both headings, each followed by
at least one non-empty line (a file list or `None: <reason>`). When the PR
touches a path mapped in `plan_sync/docs-impact.json`, `## Docs updated` must
name the mapped doc (a file line, or `None: <doc>: <reason>`; a bare
`None: <reason>` passes only when no doc is owed). The check judges the
presence of a line only, never its content.

Exit codes: 0 pass, 1 a heading or a doc is missing, 2 tooling error (bad map,
unreadable event, failed git diff). 2 also fails the job: the gate fails closed.

The PR body is read from the event payload file ($GITHUB_EVENT_PATH), never
from a workflow expression expanded into a shell script (script injection: the
body is attacker-controlled text). Nothing here passes the body to a shell.
Every body excerpt printed goes inside a `::error::` command with GitHub's
command escaping, so a body line cannot start a workflow command of its own.

Release PRs (head `staging` of this same repository, base `main`) are exempt:
every PR they carry was already checked on its way into staging, and a
release body is the `/dev-brain:release-review` record, not a per-change list.

Dependabot PRs are exempt when BOTH hold (user ruling 2026-11-09): the PR author
GitHub records is `dependabot[bot]` with type `Bot` (a user login cannot carry
`[bot]`), and every changed file is a dependency manifest, a lock file or a
top-level workflow file (`.github/workflows/*.yml`). The file test is what keeps
it narrow: anyone with push access can add commits to Dependabot's branch, and
one non-dependency file puts the PR back under the check.

Usage (CI):    python3 .github/scripts/pr-body-check.py
Usage (tests): pr-body-check.py --event E.json --files F.txt --map M.json
               pr-body-check.py --validate-map plan_sync/docs-impact.json
Self-test:     bash .github/scripts/test-pr-body-check.sh
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_MAP = REPO_ROOT / "plan_sync" / "docs-impact.json"
REQUIRED = ("Docs updated", "Lessons recorded")
# Only the opening hashes are matched by regex; the title is cut in Python. The
# old single regex `(.*?)[ \t]*#*[ \t]*$` was cubic on a run of spaces.
HEADING_RE = re.compile(r"^#{1,6}(?=[ \t]|$)")
# GitHub (CommonMark) ends a line only at \n, \r\n or \r; str.splitlines()
# also splits on U+2028, U+0085, \x0b, \x0c and \x1c-\x1e.
NEWLINE_RE = re.compile(r"\r\n|\r|\n")
# A link reference definition (`[x]: /url`) renders nothing.
LINK_REF_RE = re.compile(r"^ {0,3}\[[^\]]+\]:[ \t]*\S")
# CommonMark fences: up to 3 spaces of indent; a fence closes only on a bare run
# of the SAME character at least as long as the opener (a `~~~` line inside a
# backtick fence, or a 4-space-indented one, is code, not a closer).
FENCE_OPEN_RE = re.compile(r"^ {0,3}(`{3,}|~{3,})(.*)$")
FENCE_CLOSE_RE = re.compile(r"^ {0,3}(`{3,}|~{3,})[ \t]*$")
# Lines that render as decoration, not content: thematic breaks (`---`, `***`,
# `___`) and table delimiter rows (`| :--- | --- |`, a `|` required).
RULE_RE = re.compile(r"^[ \t]*(?:(?:-[ \t]*){3,}|(?:\*[ \t]*){3,}|(?:_[ \t]*){3,})$")
# Matched against the line stripped of blanks at both ends: the old form's
# leading and trailing `[ \t]*` overlapped and were quadratic on 64 KB of spaces.
TABLE_DELIM_RE = re.compile(r"^\|?[ \t]*:?-+:?(?:[ \t]*\|[ \t]*:?-+:?)*(?:[ \t]*\|)?$")
BACKTICKS_RE = re.compile(r"`+")
NONE_RE = re.compile(r"^[\s>*+\-]*`?None:`?\s*(\S.*)?$", re.IGNORECASE)
# `None: <doc path>: <reason>` waives that doc (security review of #1844).
# The `/`-or-`.` test is done in Python (`none_doc`): inside the regex it
# overlapped the classes around it and was quadratic on a 64 KB path-like reason.
NONE_DOC_RE = re.compile(r"^`?([^\s:`]+)`?:\s*(.*)$")
WORD_RE = re.compile(r"\w")
# Dependabot exemption: the author, and the only files such a PR may change.
DEPENDABOT_LOGIN = "dependabot[bot]"
DEP_FILE_NAMES = frozenset({
    "package.json", "package-lock.json", "pnpm-lock.yaml", "yarn.lock",
    "pyproject.toml", "uv.lock", "poetry.lock",
})
DEP_REQUIREMENTS_RE = re.compile(r"^requirements(?:-[A-Za-z0-9_.]+)?\.txt$")
DEP_WORKFLOW_RE = re.compile(r"^\.github/workflows/[^/]+\.ya?ml$")


def names_doc(doc: str, text: str) -> bool:
    """The doc path appears on path boundaries (not `x/<doc>`, `<doc>.bak`, `<doc>~`).

    A period that ends the sentence (`<doc>.` then a space or the line end) is a
    boundary; any other period (`<doc>.bak`, `<doc>./other`) is not.
    """
    pattern = r"(?<![\w./-])" + re.escape(doc) + r"(?![\w~-]|\.(?!\s|$))"
    return re.search(pattern, text) is not None


def fence_marker(line: str) -> str | None:
    """The opening fence run of `line`, or None when it opens no fence."""
    m = FENCE_OPEN_RE.match(line)
    if not m or (m.group(1)[0] == "`" and "`" in m.group(2)):
        return None
    return m.group(1)


def fence_closes(line: str, marker: str) -> bool:
    m = FENCE_CLOSE_RE.match(line)
    return bool(m) and m.group(1)[0] == marker[0] and len(m.group(1)) >= len(marker)


def fenced(lines: list[str]):
    """Yield (kind, line): kind is 'fence' (a delimiter), 'code' or 'text'."""
    marker: str | None = None
    for line in lines:
        if marker is None:
            marker = fence_marker(line)
            yield ("fence" if marker else "text"), line
        elif fence_closes(line, marker):
            marker = None
            yield "fence", line
        else:
            yield "code", line


def strip_inline_comments(line: str) -> tuple[str, bool]:
    """Drop `<!-- ... -->` outside inline code spans; True when one stays open.

    Code spans pair backtick runs of equal length (CommonMark); an unmatched run
    is literal text and shields nothing. Linear: each run's partner is found by
    one right-to-left pass, and each `<!--` / `-->` search starts past the last.
    """
    runs = [(m.start(), m.end()) for m in BACKTICKS_RE.finditer(line)]
    partner: list[int | None] = [None] * len(runs)
    last: dict[int, int] = {}
    for r in range(len(runs) - 1, -1, -1):
        width = runs[r][1] - runs[r][0]
        partner[r] = last.get(width)
        last[width] = r
    out: list[str] = []
    i = r = 0
    c = line.find("<!--")
    while True:
        while r < len(runs) and runs[r][0] < i:
            r += 1
        if c != -1 and c < i:
            c = line.find("<!--", i)
        b = runs[r][0] if r < len(runs) else -1
        if c == -1 and b == -1:
            out.append(line[i:])
            return "".join(out), False
        if b != -1 and (c == -1 or b < c):
            p = partner[r]
            end = runs[p][1] if p is not None else runs[r][1]
            out.append(line[i:end])
            i = end
            continue
        out.append(line[i:c])
        e = line.find("-->", c + 4)
        if e == -1:
            return "".join(out), True
        i = e + 3


def strip_comments(body: str) -> list[str]:
    """Body lines with HTML comments removed, except inside code (fence or span).

    Comments are invisible on the rendered PR page, so they are not content; a
    `<!--` inside code is visible text and hides nothing. An unclosed comment
    hides the rest of the body.
    """
    out: list[str] = []
    marker: str | None = None
    in_comment = False
    for line in NEWLINE_RE.split(body):
        if in_comment:
            end = line.find("-->")
            if end == -1:
                continue
            line = line[end + 3:]
            in_comment = False
        elif marker is not None:
            out.append(line)
            if fence_closes(line, marker):
                marker = None
            continue
        else:
            marker = fence_marker(line)
            if marker:
                out.append(line)
                continue
        text, in_comment = strip_inline_comments(line)
        out.append(text)
    return out


def is_decoration(line: str) -> bool:
    cells = line.strip(" \t")
    return (
        bool(RULE_RE.match(line))
        or ("|" in cells and bool(TABLE_DELIM_RE.match(cells)))
        or bool(LINK_REF_RE.match(line))
    )


def none_doc(reason: str) -> re.Match[str] | None:
    """`<doc path>: <reason>` inside a `None:` line, the path holding a / or a ."""
    m = NONE_DOC_RE.match(reason)
    return m if m and ("/" in m.group(1) or "." in m.group(1)) else None


def heading_title(line: str) -> str | None:
    """The ATX heading title of `line` (closing hashes dropped), or None."""
    m = HEADING_RE.match(line)
    if not m:
        return None
    return line[m.end():].strip(" \t").rstrip("#").rstrip(" \t")


class ToolError(Exception):
    """A failure of the check itself; exits 2."""


def escape_data(text: str) -> str:
    """GitHub workflow-command escaping for the message part."""
    return text.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")


def error(msg: str) -> None:
    print(f"::error::{escape_data(msg)}")


def glob_to_regex(glob: str) -> re.Pattern[str]:
    """`**` crosses directories, `*` and `?` stay inside one path segment."""
    out = []
    i = 0
    while i < len(glob):
        c = glob[i]
        if glob.startswith("**/", i):
            out.append("(?:.*/)?")
            i += 3
        elif glob.startswith("**", i):
            out.append(".*")
            i += 2
        elif c == "*":
            out.append("[^/]*")
            i += 1
        elif c == "?":
            out.append("[^/]")
            i += 1
        else:
            out.append(re.escape(c))
            i += 1
    return re.compile("^" + "".join(out) + "$")


def tracked_files() -> list[str]:
    """`git ls-files` of this checkout: tracked paths only, never a walk that reaches `.env*`."""
    try:
        out = subprocess.run(
            ["git", "-C", str(REPO_ROOT), "-c", "core.quotepath=off", "ls-files", "-z"],
            capture_output=True,
            check=True,
        ).stdout
    except (OSError, subprocess.CalledProcessError) as exc:
        raise ToolError(f"git ls-files failed: {exc}") from exc
    files = [p for p in out.decode("utf-8", "surrogateescape").split("\0") if p]
    if not files:
        raise ToolError("git ls-files listed nothing")
    return files


def dead_globs(rows: list[dict], files: list[str]) -> list[str]:
    """Globs that match no tracked file (bug-628): such a row owes nothing on any PR."""
    dead = []
    for row in rows:
        pattern = glob_to_regex(row["glob"])
        if not any(pattern.match(f) for f in files):
            dead.append(row["glob"])
    return dead


def load_map(path: Path) -> list[dict]:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise ToolError(f"cannot read docs-impact map {path}: {exc}") from exc
    rows = data.get("rows") if isinstance(data, dict) else None
    if not isinstance(rows, list):
        raise ToolError(f"{path}: expected an object with a 'rows' list")
    for n, row in enumerate(rows):
        ok = (
            isinstance(row, dict)
            and isinstance(row.get("glob"), str)
            and row["glob"]
            and isinstance(row.get("docs"), list)
            and row["docs"]
            and all(isinstance(d, str) and d for d in row["docs"])
            and isinstance(row.get("note"), str)
        )
        if not ok:
            raise ToolError(f"{path}: row {n} needs a glob, a non-empty docs list and a note")
    return rows


def sections(lines: list[str]) -> dict[str, list[str]]:
    """Map each heading (lower-cased) to the lines under it.

    A heading inside a fence does not count; fence delimiter lines are not
    content (an empty fence renders nothing), the lines inside a fence are.
    """
    found: dict[str, list[str]] = {}
    current: list[str] | None = None
    for kind, line in fenced(lines):
        if kind == "fence":
            continue
        title = heading_title(line) if kind == "text" else None
        if title is not None:
            title = " ".join(title.split()).lower()
            current = found.setdefault(title, [])
            continue
        if current is not None:
            current.append(line)
    return found


def headings_seen(lines: list[str]) -> list[str]:
    return [ln.strip() for kind, ln in fenced(lines) if kind == "text" and HEADING_RE.match(ln)]


def line_problem(line: str) -> str | None:
    """Why a content line does not count, or None when it does."""
    if not WORD_RE.search(line):
        return "has a line with no word in it"
    m = NONE_RE.match(line)
    if m:
        reason = m.group(1) or ""
        doc = none_doc(reason)
        if doc:
            reason = doc.group(2)
        if not WORD_RE.search(reason):
            return "says 'None:' without a reason"
    return None


def changed_files(repo: str, base: str) -> list[str]:
    cmd = [
        "git", "-C", repo, "-c", "core.quotepath=off",
        "diff", "--no-renames", "--name-only", "-z", f"origin/{base}...HEAD",
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True)  # noqa: S603 - fixed argv, no shell
    if proc.returncode != 0:
        raise ToolError(f"git diff against origin/{base} failed: {proc.stderr.strip()}")
    # -z: NUL-separated raw paths. splitlines() also split a name holding U+2028
    # or U+0085, which git does not quote (#1855 security review, finding 1).
    return [p for p in proc.stdout.split("\0") if p]


def docs_owed(files: list[str], rows: list[dict]) -> dict[str, list[str]]:
    """Each doc the changed paths owe, with the sorted paths that owe it."""
    compiled = [(glob_to_regex(r["glob"]), r["docs"]) for r in rows]
    owed: dict[str, set[str]] = {}
    for path in files:
        for rx, docs in compiled:
            if rx.match(path):
                for doc in docs:
                    owed.setdefault(doc, set()).add(path)
    return {doc: sorted(paths) for doc, paths in sorted(owed.items())}


def is_dependency_file(path: str) -> bool:
    # A control character or line separator in a path is never a dependency
    # file, whatever its last segment says.
    if not path.isprintable():
        return False
    name = path.rsplit("/", 1)[-1]
    return name in DEP_FILE_NAMES or bool(DEP_REQUIREMENTS_RE.match(name)) or bool(DEP_WORKFLOW_RE.match(path))


def dependabot_exempt(pr: dict, files: list[str]) -> bool:
    user = pr.get("user") or {}
    if user.get("login") != DEPENDABOT_LOGIN or user.get("type") != "Bot":
        return False
    return bool(files) and all(is_dependency_file(f) for f in files)


def check(event: dict, files: list[str] | None, rows: list[dict], repo: str) -> int:
    pr = event.get("pull_request")
    if not isinstance(pr, dict):
        raise ToolError("event payload has no pull_request object")
    base = (pr.get("base") or {})
    head = (pr.get("head") or {})
    base_repo = ((base.get("repo") or {}).get("full_name")) or ""
    head_repo = ((head.get("repo") or {}).get("full_name")) or ""
    if base.get("ref") == "main" and head.get("ref") == "staging" and head_repo and head_repo == base_repo:
        print("staging -> main release PR: exempt from pr-body-check (its PRs were checked into staging).")
        return 0

    if ((pr.get("user") or {}).get("login")) == DEPENDABOT_LOGIN:
        if files is None:
            files = changed_files(repo, os.environ.get("BASE_REF") or base.get("ref") or "")
        if dependabot_exempt(pr, files):
            print(f"Dependabot PR changing only dependency files ({len(files)}): exempt from pr-body-check.")
            return 0

    body = strip_comments(pr.get("body") or "")
    secs = sections(body)
    failed = False
    for name in REQUIRED:
        lines = secs.get(name.lower())
        if lines is None:
            seen = ", ".join(headings_seen(body)) or "none"
            error(f"PR body has no '## {name}' heading. Add it with a file list or 'None: <reason>'. Headings found: {seen}")
            failed = True
            continue
        content = [ln for ln in lines if ln.strip() and not is_decoration(ln)]
        if not content:
            error(f"'## {name}' has no line beneath it. List the files or write 'None: <reason>'.")
            failed = True
        else:
            for ln in content:
                why = line_problem(ln)
                if why:
                    error(f"'## {name}' {why}: '{ln.strip()}'. List the files or write 'None: <reason>'.")
                    failed = True

    if files is None:
        files = changed_files(repo, os.environ.get("BASE_REF") or base.get("ref") or "")
    docs_lines = [ln for ln in secs.get("docs updated", []) if ln.strip() and not is_decoration(ln)]
    docs_text = "\n".join(docs_lines)
    # A `None:` line waives only the doc it names (`None: <doc>: <reason>`);
    # a bare `None: <reason>` passes only when no doc is owed.
    if docs_lines:
        for doc, paths in docs_owed(files, rows).items():
            if names_doc(doc, docs_text):
                continue
            shown = ", ".join(paths[:5])
            if len(paths) > 5:
                shown += f" and {len(paths) - 5} more"
            error(f"{shown} is mapped to {doc} in plan_sync/docs-impact.json: name {doc} under '## Docs updated', or write 'None: {doc}: <reason>' there.")
            failed = True

    if failed:
        return 1
    print("pr-body-check: both headings present; every mapped doc is named or reasoned.")
    return 0


def main(argv: list[str]) -> int:
    # A lone surrogate in the body must print escaped, never crash the job.
    sys.stdout.reconfigure(errors="backslashreplace")
    sys.stderr.reconfigure(errors="backslashreplace")
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--event", default=os.environ.get("GITHUB_EVENT_PATH"))
    ap.add_argument("--files", help="newline-separated changed paths (tests); default: git diff")
    ap.add_argument("--map", default=str(DEFAULT_MAP))
    ap.add_argument("--repo", default=".", help="git checkout to diff (default: cwd)")
    ap.add_argument("--validate-map", metavar="MAP", help="validate a map: every doc exists, every glob is live")
    ap.add_argument("--owed", action="store_true", help="print the docs --files owe (/dev-brain:save Step 4d)")
    args = ap.parse_args(argv)
    try:
        if args.owed:
            if not args.files:
                raise ToolError("--owed needs --files")
            paths = [p for p in NEWLINE_RE.split(Path(args.files).read_text(encoding="utf-8")) if p]
            owed = docs_owed(paths, load_map(Path(args.map)))
            for doc, owing in owed.items():
                print(f"{doc} <- {', '.join(owing)}")
            if not owed:
                print("No doc owed by plan_sync/docs-impact.json")
            return 0
        if args.validate_map:
            rows = load_map(Path(args.validate_map))
            files = tracked_files()
            tracked = set(files)
            missing = sorted({d for r in rows for d in r["docs"] if d not in tracked})
            for d in missing:
                error(f"docs-impact.json names {d}, which is not a tracked file")
            dead = dead_globs(rows, files)
            for g in dead:
                error(f"docs-impact.json glob {g} matches no tracked file")
            print(f"docs-impact map: {len(rows)} rows, {len(missing)} missing docs, {len(dead)} dead globs")
            return 1 if missing or dead else 0
        if not args.event:
            raise ToolError("no event payload: set GITHUB_EVENT_PATH or pass --event")
        try:
            event = json.loads(Path(args.event).read_text(encoding="utf-8"))
        except (OSError, ValueError) as exc:
            raise ToolError(f"cannot read event payload: {exc}") from exc
        rows = load_map(Path(args.map))
        files = None
        if args.files:
            files = [p for p in NEWLINE_RE.split(Path(args.files).read_text(encoding="utf-8")) if p]
        return check(event, files, rows, args.repo)
    except ToolError as exc:
        error(f"pr-body-check could not run: {exc}")
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
