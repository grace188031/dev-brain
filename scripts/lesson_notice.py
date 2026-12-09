#!/usr/bin/env python3
"""lesson_notice.py: is a batch of lessons on staging ready for review?

Lesson rows land on `staging` one PR at a time (scripts/lesson_gate.py, then a merge
commit GitHub writes). They reach `main` only in a release PR the maintainer reviews with
scripts/lesson_batch.py's summary. This script tells the maintainer when that review is
due; .github/workflows/lesson-batch-notice.yml runs it once a day and opens, updates or
closes one issue as state.txt's `action` says. It reads both commits through git plumbing
only (lesson_gate.Git): nothing of staging is checked out, imported or executed.

  lesson_notice.py --repo PATH --main SHA --staging SHA --now ISO-8601-UTC --out-dir DIR

  --main, --staging  40 lowercase hex characters, each a commit object.
  --now      the current time, `YYYY-MM-DDTHH:MM:SSZ` (given, so a run is reproducible).
  --out-dir  created when missing; state.txt and body.md are written there.

Rows are the rows of lessons tables in skills/lessons/LESSONS.md (lesson_gate.tables:
outside fenced code, one id prefix per table, not skip-marked), each read as (id, line).

- A candidate is a staging row whose id is not on main. Candidates are counted by id.
- A staging row whose id is on main with another line, and a main id missing from staging,
  are differences in released rows: listed in the body, never counted, never dated.

Landing time of a candidate: the committer date (never the author date) of the commit on
staging's FIRST-PARENT history (newest first) where its exact line arrived: the oldest
commit of the unbroken run, from the staging tip back, whose file holds that line. That is
the merge commit GitHub wrote when the lesson PR merged; the contributor's own commit is a
second parent and its dates (forgeable) are never read. A row retracted and added again
counts from its newest arrival, and editing a waiting row restarts its clock (the edited
line is a new arrival). A commit dated after --now counts as age 0. An older first-parent
commit whose file cannot be read (missing, not a regular file, too large, not UTF-8) holds
no rows; a git failure is exit 2.

Direction: `git merge-base --is-ancestor main staging`.
- main is an ancestor of staging and released rows differ: staging edits or drops a
  released row (or a table of it stopped parsing). That is due on its own, and the summary
  is made in lesson_batch's maintainer-edit mode, which lists the edit.
- main is not an ancestor: staging is behind main (sync it first). Not due on its own.

Due when there are at least DUE_COUNT (15) candidates, the oldest landed at least DUE_DAYS
(14) whole days before --now, or staging changes released rows (above).

state.txt, one `key=value` per line, in this order, each value checked before it is
written: count=<digits>, oldest_days=<digits>, due=true|false, staging=<sha>, main=<sha>,
action=<one of ACTIONS>:
  notify          due.
  close_released  not due, no candidate, staging's rows equal main's.
  close_not_due   not due, candidates wait.
  refresh         not due, no candidate, the rows differ (staging behind main).

body.md: a marker line `<!-- lesson-batch staging=<sha> -->`, a short header (the counts,
the oldest age, both commits, the differences in released rows, where releasing a batch is
described), then lesson_batch.py's summary for base=main, head=staging, without its advice
about a CI label (an issue is not a PR). Over MAX_SUMMARY_ROWS (300) candidates, or when
the summary cannot be made, the body says so and why instead: the state is written anyway,
so a waiting batch is never hidden. The body is at most BODY_CAP (60000) characters and
UTF-8 bytes; a cut one is closed (an open code block or <details>) and ends with a line
saying it was truncated, or, when even that does not fit, is the header and that line.

Exit 0 when both files are written (any action); 2 on bad arguments, a git failure, an
unreadable file at either tip, or anything unexpected.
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
BODY_CAP = 60000                    # characters and UTF-8 bytes (GitHub's issue body limit is 65536)
MAX_SUMMARY_ROWS = 300
ACTIONS = ("notify", "close_released", "close_not_due", "refresh")
NOW_RE = re.compile(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z")
DIGITS = re.compile(r"[0-9]+")
BOOL = re.compile(r"true|false")
ACTION_RE = re.compile("|".join(ACTIONS))
MARKER = "<!-- lesson-batch staging={sha} -->"
RELEASING = 'How to release a batch: see CONTRIBUTING.md, "Releasing a lesson batch".'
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
    """For each candidate line, the committer time (epoch seconds) of the first-parent
    commit where it arrived: walking back from the tip, the last commit whose file holds it."""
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
    """The rows of the file at one commit (none when it cannot be read), cached by blob."""
    raw = git.out("ls-tree", "-z", "--full-tree", sha, "--", lb.LESSONS_PATH)
    entries = [e for e in raw.split(b"\0") if e]
    oid = entries[0].split(b"\t", 1)[0].decode("ascii", "replace").split()[-1] if entries else ""
    if oid not in cache:
        text, _ = lb.lessons_at(git, sha)
        cache[oid] = set(row_keys(text)) if text is not None else set()
    return cache[oid]


def size(text: str) -> int:
    """What the cap measures: characters and UTF-8 bytes, the larger."""
    return max(len(text), len(text.encode("utf-8")))


def capped(head: str, rest: str, cap: int, tail: str) -> str:
    """head + rest when it fits the cap; else head, rest cut at a line and closed, and
    `tail`; else head and `tail`; else the first line of head and `tail`."""
    if size(head + rest) <= cap:
        return head + rest
    room = cap - size(head) - size(tail) - 200   # the closers and the blank line
    kept: list[str] = []
    used = 0
    for line in rest.split("\n"):
        if used + size(line) + 1 > room:
            break
        kept.append(line)
        used += size(line) + 1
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
    # Close the open block: drop kept lines until the closers fit too.
    closers = ([fence] if fence else []) + ["</details>"] * details
    out = head + "\n".join(kept + closers + ["", tail]) + "\n"
    if size(out) <= cap:
        return out
    out = head + "\n" + tail + "\n"
    if size(out) <= cap:
        return out
    return head.split("\n", 1)[0] + "\n" + tail + "\n"


def ids_text(keys: list[str]) -> str:
    shown = ", ".join(lb.code(i) for i in keys[:20])
    return shown + (f" and {len(keys) - 20} more" if len(keys) > 20 else "")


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
    main_lines: dict[str, set[str]] = {}
    for rid, line in main_keys:
        main_lines.setdefault(rid, set()).add(line)
    staging_ids = {rid for rid, _ in staging_keys}
    new = [k for k in dict.fromkeys(staging_keys) if k[0] not in main_lines]
    new_ids = list(dict.fromkeys(rid for rid, _ in new))
    changed = list(dict.fromkeys(rid for rid, line in staging_keys
                                 if rid in main_lines and line not in main_lines[rid]))
    missing = [rid for rid in main_lines if rid not in staging_ids]
    released_differ = bool(changed or missing)
    ancestor = git.is_ancestor(args.main, args.staging)

    landed = landing_times(git, args.staging, set(new))
    age_of: dict[str, int] = {}
    for key in new:
        age = max(0, now - landed[key]) // 86400
        age_of[key[0]] = max(age_of.get(key[0], 0), age)
    count, oldest = len(new_ids), max(age_of.values(), default=0)
    edits_released = ancestor and released_differ
    due = count >= DUE_COUNT or oldest >= DUE_DAYS or edits_released
    if due:
        action = "notify"
    elif count > 0:
        action = "close_not_due"
    elif set(staging_keys) == set(main_keys):
        action = "close_released"
    else:
        action = "refresh"

    state = [("count", str(count), DIGITS), ("oldest_days", str(oldest), DIGITS),
             ("due", "true" if due else "false", BOOL), ("staging", args.staging, lg.SHA_RE),
             ("main", args.main, lg.SHA_RE), ("action", action, ACTION_RE)]
    for key, value, pat in state:
        if not pat.fullmatch(value):
            raise InputError(f"state {key}: {lg.shown(value, 60)} is not a valid value")

    head = [MARKER.format(sha=args.staging),
            "# Lesson batch ready for review" if due else "# Lesson batch on staging (not due yet)", "",
            f"- **{count}** new lesson id(s) on staging are not on main yet; the oldest landed **{oldest}** "
            "day(s) ago. (This counts new ids; the summary below counts inserted lines and may differ.)",
            f"- Due when at least {DUE_COUNT} new ids wait, the oldest has waited {DUE_DAYS} days, or staging "
            f"changes released rows: {'**due**' if due else 'not due'}.",
            f"- staging {lb.code(args.staging)}, main {lb.code(args.main)}.",
            f"- {RELEASING}", ""]
    if released_differ:
        what = []
        if changed:
            what.append(f"{len(changed)} released row(s) read differently on staging ({ids_text(changed)})")
        if missing:
            what.append(f"{len(missing)} released row(s) of main are not rows on staging ({ids_text(missing)})")
        if edits_released:
            head += ["**Staging changes released rows:** " + "; ".join(what) + ". Staging edits or drops a row "
                     "main has released, or a table of it no longer reads as a lessons table. Read the summary "
                     "below before any release.", ""]
        else:
            head += ["**Staging is behind main:** " + "; ".join(what) + ". It needs a sync first: merge main "
                     "into staging by pull request; until then the summary below cannot read the change as inserted rows.", ""]
    if count > MAX_SUMMARY_ROWS:
        summary = [f"**The batch summary was not generated**: {count} new ids are over {MAX_SUMMARY_ROWS}. "
                   "To read it, run lesson_batch.py --summary locally on the two commits above."]
    else:
        ns = argparse.Namespace(base=args.main, head=args.staging, pr_number=None, maintainer_edit=edits_released)
        try:
            summary = [line.replace(" " + lb.LABEL_HINT, "").replace(lb.LABEL_HINT, "")
                       for line in lb.summary(ns, main_text, staging_text, None)]
        except Exception as exc:   # the notice must still go out
            summary = [f"**The batch summary could not be generated**: "
                       f"{lb.code(exc.__class__.__name__ + ': ' + str(exc))}. "
                       "To read it, run lesson_batch.py --summary locally on the two commits above."]
    tail = TRUNCATED.format(cap=BODY_CAP, main=args.main, staging=args.staging)
    body = capped("\n".join(head) + "\n", "\n".join(summary) + "\n", BODY_CAP, tail)

    out = Path(args.out_dir)
    out.mkdir(parents=True, exist_ok=True)
    (out / "state.txt").write_text("".join(f"{k}={v}\n" for k, v, _ in state), encoding="utf-8")
    (out / "body.md").write_text(body, encoding="utf-8")
    print(" ".join(f"{k}={v}" for k, v, _ in state if k not in ("staging", "main")))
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
