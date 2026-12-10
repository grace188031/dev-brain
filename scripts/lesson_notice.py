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

What staging holds of its own is judged against FORK = `git merge-base main staging` (the
one merge base; none or several is exit 2), so commits on main after the fork (a release,
a row removed, renumbered or reworded there) never count and never date anything.

1. staging's file is the fork's or main's (the same blob): staging holds nothing of its
   own. action close_released, count 0. This is the only way to close_released.
2. Otherwise staging changed the file since the fork:
   - new rows: staging's rows whose id is neither at FORK nor on main. count = the number
     of new ROWS (not of distinct ids), so rows sharing one new id never shrink it.
   - irregular when ANY of:
     - two or more new rows share one new id (two lesson PRs may have taken the same id);
     - line accounting fails. Walking staging's lines in order, each is FORK's next line
       (matched first, in order), else a counted new row line (once each), else a line
       main gained since the fork (once each; that can be ANY line main gained, a blank
       line, prose, a fence or a row's text, not only a table row); anything else, or a
       FORK line never reached (a line removed), does not account. So anything other than new rows in existing tables (a
       new table, prose, a fence, a blank line inside a table, an indented, duplicated or
       moved row) is irregular at once, however many intact new rows wait beside it;
     - a row at FORK is missing or different on staging (named by id; this also catches
       main's own edit copied onto staging without a sync);
     - the file changed but no new row was found (e.g. staging holds only some of the
       lines main gained).
     (A "fewer lessons tables than FORK" rule is not needed: every lessons table holds a
     row, so a table that stops parsing loses FORK rows or changes lines.)
     The body's first lines say so and list the lines that do not account (the first
     ODD_LIST, each cut at ODD_CUT characters); a person must look.
   - due = irregular, or count >= DUE_COUNT (15), or the oldest new row has waited
     DUE_DAYS (14) whole days. due: action notify; else close_not_due.
   Known limits: an unsynced staging may add, once each, a line main gained since the
   fork without being flagged, whatever that line is (a fence line or a row's text
   too). Ids with non-ASCII digits or other odd forms are counted as
   new ids, not flagged (the summary shows them).
main not being an ancestor of staging (staging lacks main's latest commit) is a note in
the body only.

Landing time of a new row: the committer date (never the author date) of the commit on
staging's FIRST-PARENT history (newest first) where its exact line arrived: the oldest
commit of the unbroken run, from the staging tip back, whose file holds that line. That is
the merge commit GitHub wrote when the lesson PR merged; the contributor's own commit is a
second parent and its dates (forgeable) are never read. A row retracted and added again
counts from its newest arrival, and editing a waiting row restarts its clock (the edited
line is a new arrival). A commit dated after --now counts as age 0. An older first-parent
commit whose file cannot be read (missing, not a regular file, too large, not UTF-8) holds
no rows; a git failure is exit 2. A local merge with main as the first parent puts main's
history on that line and resets the dates: sync staging by pull request only.

state.txt, one `key=value` per line, in this order, each value checked before it is
written: count=<digits>, oldest_days=<digits>, due=true|false, irregular=true|false,
staging=<sha>, main=<sha>, action=notify|close_released|close_not_due.

body.md: a marker line `<!-- lesson-batch staging=<sha> -->`, a short header (what is
irregular, the counts, the oldest age, the three commits, where releasing a batch is
described), then lesson_batch.py's summary of what staging changed since the fork
(base=FORK, head=staging; with its maintainer-edit listing when irregular), without its
advice about a CI label (an issue is not a PR). Over MAX_SUMMARY_ROWS (300) new rows, or
when the summary cannot be made, the body says so and why instead: the state is written
anyway, so a waiting batch is never hidden. The body is at most BODY_CAP (60000)
characters and UTF-8 bytes; a cut one is closed (an open code block or <details>) and ends
with a line saying it was truncated, or, when even that does not fit, is the header and
that line.

Exit 0 when both files are written (any action); 2 on bad arguments, a git failure, an
unreadable file at either tip, or anything unexpected.
"""

from __future__ import annotations

import argparse
import difflib
import re
import sys
from collections import Counter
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
ODD_LIST = 40                       # irregular lines listed in the body, each cut at ODD_CUT
ODD_CUT = 200
ACTIONS = ("notify", "close_released", "close_not_due")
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


def blob_id(git: lg.Git, sha: str) -> str:
    """The file's blob id at a commit, or "" when it is not there."""
    raw = git.out("ls-tree", "-z", "--full-tree", sha, "--", lb.LESSONS_PATH)
    entries = [e for e in raw.split(b"\0") if e]
    return entries[0].split(b"\t", 1)[0].decode("ascii", "replace").split()[-1] if entries else ""


def fork_point(git: lg.Git, main: str, staging: str) -> str:
    """The one merge base of main and staging; none or several is exit 2."""
    rc, out = git.run("merge-base", "--all", main, staging, ok=(0, 1))
    bases = out.decode("ascii").split()
    if rc == 1 or not bases:
        raise InputError("main and staging have no common commit (no merge base): the notice cannot tell what "
                         "staging added")
    if len(bases) > 1:
        raise InputError(f"main and staging have {len(bases)} merge bases ("
                         + ", ".join(b[:12] for b in bases[:5]) + "): sync main into staging by pull request")
    if not lg.SHA_RE.fullmatch(bases[0]):
        raise InputError("git merge-base gave no commit id")
    return bases[0]


def unaccounted(staging_text: str, fork_text: str, main_text: str, new_lines: list[str]) -> list[str]:
    """Line accounting. Walking staging's lines in order, each line is, first, FORK's next
    line (FORK's lines are matched in order before anything else is spent); else a counted
    new row line, once each; else a line main gained since the fork, once each (multisets:
    a second copy is not accounted for; any line main gained, a fence or a row's text as
    much as prose, not only a table row); else unaccounted. The lines account when nothing is
    unaccounted and every FORK line was reached. Returns what differs, one entry per line
    ("staging line N: text" or "fork line N, missing on staging: text"); empty when the
    lines account."""
    fork_lines = fork_text.split("\n")
    new_left = Counter(new_lines)
    main_left = Counter(main_text.split("\n")) - Counter(fork_lines)
    kept: list[tuple[int, str]] = []        # FORK-matched and unaccounted lines, for the listing
    at, clean = 0, True
    for n, line in enumerate(staging_text.split("\n"), 1):
        if at < len(fork_lines) and line == fork_lines[at]:
            at += 1
            kept.append((n, line))
        elif new_left[line] > 0:
            new_left[line] -= 1
        elif main_left[line] > 0:
            main_left[line] -= 1
        else:
            clean = False
            kept.append((n, line))
    if clean and at == len(fork_lines):
        return []
    out = []
    sm = difflib.SequenceMatcher(None, fork_lines, [line for _, line in kept], autojunk=False)
    for tag, i1, i2, j1, j2 in sm.get_opcodes():
        if tag == "equal":
            continue
        out += [f"staging line {kept[j][0]}: {kept[j][1]}" for j in range(j1, j2)]
        out += [f"fork line {i + 1}, missing on staging: {fork_lines[i]}" for i in range(i1, i2)]
    return out or ["(the lines do not account; see the summary below)"]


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
    fork = fork_point(git, args.main, args.staging)
    fork_text = lb.lessons_at(git, fork)[0] or ""
    synced = git.is_ancestor(args.main, args.staging)

    count, oldest, irregular, why, odd = 0, 0, False, [], []
    staging_blob = blob_id(git, args.staging)
    if staging_blob in (blob_id(git, fork), blob_id(git, args.main)):
        action = "close_released"           # staging holds nothing of its own (rule 2)
    else:
        staging_keys = row_keys(staging_text)
        on_staging = set(staging_keys)
        known = {rid for rid, _ in row_keys(fork_text)} | {rid for rid, _ in row_keys(main_text)}
        new = [k for k in dict.fromkeys(staging_keys) if k[0] not in known]
        new_ids = list(dict.fromkeys(rid for rid, _ in new))
        landed = landing_times(git, args.staging, set(new))
        # count: new ROWS, so rows sharing one new id never shrink the count.
        count = len(new)
        oldest = max((max(0, now - landed[key]) // 86400 for key in new), default=0)
        if len(new) != len(new_ids):
            why.append(f"{len(new) - len(new_ids)} new row(s) reuse the id of another new row (two lesson PRs "
                       "may have taken the same id)")
        odd = unaccounted(staging_text, fork_text, main_text, [line for _, line in new])
        if odd:
            why.append(f"staging changes lines that are not counted new rows ({len(odd)} line(s), listed below)")
        changed = list(dict.fromkeys(rid for rid, line in row_keys(fork_text) if (rid, line) not in on_staging))
        if changed:
            why.append(f"{len(changed)} row(s) staging started from are missing or different on staging "
                       f"({ids_text(changed)})")
        if not new_ids:
            why.append("the file changed on staging but no new lesson row was found (prose, a fence, or rows "
                       "that no lessons table holds)")
        irregular = bool(why)
        due = irregular or count >= DUE_COUNT or oldest >= DUE_DAYS
        action = "notify" if due else "close_not_due"
    due = action == "notify"

    state = [("count", str(count), DIGITS), ("oldest_days", str(oldest), DIGITS),
             ("due", "true" if due else "false", BOOL), ("irregular", "true" if irregular else "false", BOOL),
             ("staging", args.staging, lg.SHA_RE), ("main", args.main, lg.SHA_RE), ("action", action, ACTION_RE)]
    for key, value, pat in state:
        if not pat.fullmatch(value):
            raise InputError(f"state {key}: {lg.shown(value, 60)} is not a valid value")

    head = [MARKER.format(sha=args.staging),
            "# Lesson batch ready for review" if due else "# Lesson batch on staging (not due yet)", ""]
    if irregular:
        head += ["**Staging changes the lessons file in a way that is not only new rows: "
                 + "; ".join(why) + ". This needs a person now**, before any release.", ""]
        if odd:
            shown = [x if len(x) <= ODD_CUT else x[:ODD_CUT] + " [cut]" for x in odd[:ODD_LIST]]
            head += ["Lines that are not counted new rows:", ""] + lb.block(shown)
            head += ([f"... and {len(odd) - ODD_LIST} more."] if len(odd) > ODD_LIST else []) + [""]
    head += [f"- **{count}** new lesson row(s) on staging are not on main yet (rows whose id is neither at the "
             f"fork nor on main); the oldest landed **{oldest}** day(s) ago. (The summary below counts inserted "
             "lines and may differ.)",
             f"- Due when at least {DUE_COUNT} new rows wait, the oldest has waited {DUE_DAYS} days, or staging "
             f"changes the file in another way: {'**due**' if due else 'not due'}.",
             f"- staging {lb.code(args.staging)}, main {lb.code(args.main)}, forked at {lb.code(fork)}.",
             f"- {RELEASING}"]
    if not synced:
        head += ["- staging does not contain main's latest commit; sync it before the release PR."]
    head += [""]
    if action == "close_released":
        summary = ["Staging holds no lesson change of its own: nothing waits for review."]
    elif count > MAX_SUMMARY_ROWS:
        summary = [f"**The batch summary was not generated**: {count} new rows are over {MAX_SUMMARY_ROWS}. "
                   "To read it, run lesson_batch.py --summary locally on the fork and staging commits above."]
    else:
        # What staging changed since it forked: the fork is the base (main itself when synced).
        ns = argparse.Namespace(base=fork, head=args.staging, pr_number=None, maintainer_edit=irregular)
        try:
            summary = [line.replace(" " + lb.LABEL_HINT, "").replace(lb.LABEL_HINT, "")
                       for line in lb.summary(ns, fork_text, staging_text, None)]
        except Exception as exc:   # the notice must still go out
            summary = [f"**The batch summary could not be generated**: "
                       f"{lb.code(exc.__class__.__name__ + ': ' + str(exc))}. "
                       "To read it, run lesson_batch.py --summary locally on the fork and staging commits above."]
    tail = TRUNCATED.format(cap=BODY_CAP, main=fork, staging=args.staging)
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
