#!/usr/bin/env python3
"""lesson_notice.py: is a batch of lessons on staging ready for review?

Lesson rows land on `staging` one PR at a time (scripts/lesson_gate.py, then a merge
commit GitHub writes). They reach `main` only in a release PR the maintainer reviews with
scripts/lesson_batch.py's summary. This script tells the maintainer when that review is
due; .github/workflows/lesson-batch-notice.yml runs it once a day and opens, updates or
closes one issue from what it writes. It reads both commits through git plumbing only
(lesson_gate.Git): nothing of staging is checked out, imported or executed.

  lesson_notice.py --repo PATH --main SHA --staging SHA --now ISO-8601-UTC --out-dir DIR

  --main, --staging  40 lowercase hex characters, each a commit object.
  --now      the current time, `YYYY-MM-DDTHH:MM:SSZ` (given, so a run is reproducible).
  --out-dir  created when missing; state.txt and body.md are written there.

A candidate is a row of a lessons table (lesson_gate.tables, outside fenced code) in
skills/lessons/LESSONS.md at the staging commit that is not, by id and exact line, at the
main commit. Its landing time is the committer date of the commit on staging's
FIRST-PARENT history (git log --first-parent, newest first) where it arrived: the oldest
commit of the unbroken run, from the staging tip back, whose file holds the row. That is
the merge commit GitHub wrote when the lesson PR merged; the contributor's own commit is a
second parent and its dates (forgeable) are never read. A row retracted and added again
counts from its newest arrival. A commit dated after --now counts as age 0. An older
first-parent commit whose file cannot be read (missing, not a regular file, too large, not
UTF-8) holds no rows.

Due when there are at least DUE_COUNT (15) candidates, or the oldest landed at least
DUE_DAYS (14) whole days before --now.

state.txt, one `key=value` per line, in this order, each value checked before it is
written: count=<digits>, oldest_days=<digits>, due=true|false, staging=<sha>, main=<sha>.

body.md: a short header (the counts, the oldest age, both commits, where the release PR is
described), then lesson_batch.py's summary for base=main, head=staging. When staging lacks
rows main has (staging behind main), the header says so. When the summary cannot be made,
the body says so and why: the state is written anyway, so a waiting batch is never hidden.
The body is at most BODY_CAP (60000) characters; a cut one is closed (an open code block or
<details>) and ends with a line saying it was truncated.

Exit 0 when both files are written (due or not); 2 on bad arguments, a git failure or an
unreadable file at either commit's tip.
"""

from __future__ import annotations

import argparse
import re
import sys
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))   # -I drops the script's directory
import lesson_batch as lb  # noqa: E402
import lesson_gate as lg  # noqa: E402
import lessons_check as lc  # noqa: E402

DUE_COUNT = 15
DUE_DAYS = 14
BODY_CAP = 60000
NOW_RE = re.compile(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z")
DIGITS = re.compile(r"[0-9]+")
BOOL = re.compile(r"true|false")
TRUNCATED = ("**The summary was truncated** at {cap} characters: run the summary locally "
             "(`python3 scripts/lesson_batch.py --repo . --base {main} --head {staging} --summary`).")
FENCE_OPEN = re.compile(r"(`{3,})text")


class InputError(lg.InputError):
    """Usage, a git failure or an unreadable file: exit 2."""


Key = tuple[str, str]   # (id, the exact line)


def row_keys(text: str) -> list[Key]:
    """The rows of the file's lessons tables, in file order, as (id, line)."""
    lines = text.split("\n")
    return [(lc.split_cells(lines[r])[0], lines[r]) for t in lg.tables(lines) if t.lessons for r in t.rows]


def read_tip(git: lg.Git, sha: str, what: str) -> str:
    text, why = lb.lessons_at(git, sha)
    if text is None:
        raise InputError(f"{what}: {why}")
    return text


def landing_times(git: lg.Git, staging: str, candidates: set[Key]) -> dict[Key, int]:
    """For each candidate, the committer time (epoch seconds) of the first-parent commit
    where it arrived: walking back from the tip, the last commit whose file holds it."""
    log = git.out("log", "--first-parent", "--format=%H %ct", staging, "--").decode("ascii").split("\n")
    found: dict[Key, int] = {}
    open_ = set(candidates)                 # still held by every commit walked so far
    cache: dict[str, set[Key]] = {}
    for entry in log:
        if not open_:
            break
        if not entry:
            continue
        sha, ct = entry.split(" ")
        rows = rows_at(git, sha, cache)
        for key in list(open_):
            if key in rows:
                found[key] = int(ct)
            else:
                open_.discard(key)
    return found


def rows_at(git: lg.Git, sha: str, cache: dict[str, set[Key]]) -> set[Key]:
    raw = git.out("ls-tree", "-z", "--full-tree", sha, "--", lb.LESSONS_PATH)
    entries = [e for e in raw.split(b"\0") if e]
    oid = entries[0].split(b"\t", 1)[0].decode("ascii", "replace").split()[-1] if entries else ""
    if oid not in cache:
        text, _ = lb.lessons_at(git, sha)
        try:
            cache[oid] = set(row_keys(text)) if text is not None else set()
        except Exception:   # an old file that does not parse holds no rows
            cache[oid] = set()
    return cache[oid]


def capped(body: str, cap: int, tail: str) -> str:
    """The body as is when it fits, else cut at a line, closed, and ended with `tail`."""
    if len(body) <= cap:
        return body
    lines = body.split("\n")
    kept: list[str] = []
    size = 0
    room = cap - len(tail) - 200            # space for the closers and the last line
    for line in lines:
        if size + len(line) + 1 > room:
            break
        kept.append(line)
        size += len(line) + 1
    fence, details = None, 0
    for line in kept:
        if fence is None and (m := FENCE_OPEN.fullmatch(line)):
            fence = m.group(1)
        elif fence is not None and line == fence:
            fence = None
        elif fence is None and line == "<details>":
            details += 1
        elif fence is None and line == "</details>":
            details = max(0, details - 1)
    closers = ([fence] if fence else []) + ["</details>"] * details
    return "\n".join(kept + closers + ["", tail]) + "\n"


def notice(args: argparse.Namespace) -> int:
    for name in ("main", "staging"):
        if not lg.SHA_RE.fullmatch(getattr(args, name)):
            raise InputError(f"--{name}: not 40 lowercase hex characters")
    if not NOW_RE.fullmatch(args.now):
        raise InputError("--now: not YYYY-MM-DDTHH:MM:SSZ (UTC)")
    try:
        now = int(datetime.strptime(args.now, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc).timestamp())
    except ValueError as exc:
        raise InputError("--now: not a valid time") from exc
    git = lg.Git(args.repo)
    git.commit_object(args.main, "--main")
    git.commit_object(args.staging, "--staging")
    main_text = read_tip(git, args.main, "main")
    staging_text = read_tip(git, args.staging, "staging")
    main_keys, staging_keys = row_keys(main_text), row_keys(staging_text)
    on_main, on_staging = set(main_keys), set(staging_keys)
    candidates = [k for k in dict.fromkeys(staging_keys) if k not in on_main]
    behind = [k for k in dict.fromkeys(main_keys) if k not in on_staging]
    landed = landing_times(git, args.staging, set(candidates))
    ages = [max(0, now - landed[k]) // 86400 for k in candidates]
    count, oldest = len(candidates), max(ages, default=0)
    due = count >= DUE_COUNT or oldest >= DUE_DAYS

    state = [("count", str(count), DIGITS), ("oldest_days", str(oldest), DIGITS),
             ("due", "true" if due else "false", BOOL), ("staging", args.staging, lg.SHA_RE),
             ("main", args.main, lg.SHA_RE)]
    for key, value, pat in state:
        if not pat.fullmatch(value):
            raise InputError(f"state {key}: {lg.shown(value, 60)} is not a valid value")

    head = ["# Lesson batch ready for review" if due else "# Lesson batch on staging (not due yet)", "",
            f"- **{count}** lesson row(s) on staging are not on main yet; the oldest landed "
            f"**{oldest}** day(s) ago.",
            f"- Due when at least {DUE_COUNT} rows wait or the oldest has waited {DUE_DAYS} days: "
            f"{'**due**' if due else 'not due'}.",
            f"- staging {lb.code(args.staging)}, main {lb.code(args.main)}.",
            "- How to cut the release PR from staging into main: see CONTRIBUTING.md.", ""]
    if behind:
        ids = ", ".join(lb.code(i) for i, _ in behind[:20]) + (f" and {len(behind) - 20} more" if len(behind) > 20 else "")
        head += [f"**Staging is behind main:** {len(behind)} row(s) of main are not on staging byte for byte "
                 f"({ids}). Bring main into staging before the release PR; the summary below cannot read the "
                 "change as inserted rows until then.", ""]
    ns = argparse.Namespace(base=args.main, head=args.staging, pr_number=None, maintainer_edit=False)
    try:
        summary = lb.summary(ns, main_text, staging_text, None)
    except Exception as exc:   # the notice must still go out
        summary = [f"**The batch summary could not be generated**: {lb.code(exc.__class__.__name__ + ': ' + str(exc))}. "
                   "Run lesson_batch.py --summary locally on the two commits above."]
    tail = TRUNCATED.format(cap=BODY_CAP, main=args.main, staging=args.staging)
    body = capped("\n".join(head + summary) + "\n", BODY_CAP, tail)

    out = Path(args.out_dir)
    out.mkdir(parents=True, exist_ok=True)
    (out / "state.txt").write_text("".join(f"{k}={v}\n" for k, v, _ in state), encoding="utf-8")
    (out / "body.md").write_text(body, encoding="utf-8")
    print(" ".join(f"{k}={v}" for k, v, _ in state[:3]))
    return 0


class Parser(argparse.ArgumentParser):
    def error(self, message: str) -> None:  # usage errors are exit 2
        self.print_usage(sys.stderr)
        print(f"lesson_notice.py: {lg.shown(message)}", file=sys.stderr)
        sys.exit(2)


def main(argv: list[str] | None = None) -> int:
    ap = Parser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--repo", required=True)
    ap.add_argument("--main", required=True)
    ap.add_argument("--staging", required=True)
    ap.add_argument("--now", required=True)
    ap.add_argument("--out-dir", required=True)
    args = ap.parse_args(argv)
    try:
        return notice(args)
    except lg.InputError as exc:
        print(f"lesson_notice.py: {exc}", file=sys.stderr)
        return 2
    except Exception as exc:   # anything unexpected is an error, never a quiet "not due"
        print(f"lesson_notice.py: unexpected {exc.__class__.__name__}: {lg.shown(exc)}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
