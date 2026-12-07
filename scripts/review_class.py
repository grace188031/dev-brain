#!/usr/bin/env python3
"""review_class.py: the per-PR review class (A, B, C or D) of a pull request, decided mechanically.

The rule is `.claude/rules/merge-gates.md` "Per-PR review classes" (a synced file; the plugin's
copy is template/.claude/rules/merge-gates.md). The class decides REVIEW DEPTH only: which
`/code-review` level runs beside the per-head security reviewer. It never widens what Claude
or /dev-brain:autopilot may merge unattended (that is the Phase 2e allow-list alone).

  classify    print the class of a PR from its full file list (old and new names of renames).
  merge-only  exit 0 when a new head only merges the integration branch in cleanly.
  round       print the /code-review LEVEL and RANGE of a review round: the whole PR
              (<base>...<head>) on the first round, when the class rose above the last
              review's, or when the last reviewed head is not an ancestor of the head (a rebase
              or force-push); otherwise the delta (<reviewed>..<head>), or `none` for a clean
              merge of the base. The level is the highest class the PR has had: `round` prints it
              as HIGHEST, the class to record for the round, so the next round's --last-class is
              the maximum of every earlier round (a list of classes is also read as its maximum);
              --floor-class (classes read from PR comments, which anyone can write) only raises.
              Any doubt, an unreadable earlier class included, is the whole PR at `high`
              (HIGHEST: D) with exit 2.

Inputs (no path list of this script's own except MANIFEST_ERE, the dependency file names that can
only raise a class; every other pattern comes from the project or from /dev-brain:autopilot Phase
2e, which passes its ALLOW_RE and DENY_RE as arguments):
  --files F        the PR's paths, one per line (stdin when omitted)
  --numstat F      `git -c core.quotePath=false diff --numstat --no-renames <base>...<head>`
  --allow-re ERE   Phase 2e ALLOW_RE (the routine allow-list), matched like `grep -E`
  --deny-re ERE    Phase 2e DENY_RE (the security list), matched like `grep -iE`
  --guard-conf F   default <root>/.claude/guard.conf, parsed with hooks/lib/guard.sh
                   guard_conf_all's rules, never sourced: GUARD_LOCKED_PATHS_ERE,
                   GUARD_EXTRA_APPROVAL_PATHS_ERE, GUARD_APPROVAL_DIRS, GUARD_TEST_PATH_ERE and
                   the GUARD_STOP_<name>_DIR component directories
                   and GUARD_STOP_<name>_DEPS_ERE (the dependency files)
  --locked-core F  default <root>/.github/workflows/locked-core.yml: its LOCKED_RE='...'
                   assignment on a non-comment line (two different values fail closed)
  The commands pass the integration branch's copies (`git show origin/<branch>:<file>`), so a PR
  never supplies the patterns that classify it.
  --dependabot-verdict F --pr N --sha S
                   the stdout of scripts/release/dependabot_check.py <N> --expect-sha <S>;
                   only its `AUTO-MERGE OK for #N at S` line makes a Dependabot PR class B
The pin and guard files (GUARD_CONF_PATHS_ERE) are read from this plugin's hooks/lib/guard.sh.
Every pattern is run through `grep -E` (POSIX ERE, LC_ALL=C), the matcher the hooks and
Phase 2e use, so `[[:space:]]` means what it means there.

Per path, the first rule that holds:
  D  a pin or guard file, a locked path (GUARD_LOCKED_PATHS_ERE, GUARD_EXTRA_APPROVAL_PATHS_ERE,
     GUARD_APPROVAL_DIRS, LOCKED_RE)
  D  a dependency file (GUARD_STOP_<name>_DEPS_ERE: the manifest a gate runs, a lockfile),
     unless a Dependabot AUTO-MERGE OK verdict for this PR and SHA is given (then B)
  D  a case variant of any pattern above (matches it case-insensitively only)
  D  a security word (DENY_RE, case-insensitive)
  D  a well-known dependency manifest or lockfile name at any depth (MANIFEST_ERE below: package.json,
     a lockfile, requirements*.txt, constraints*.txt, setup.py, setup.cfg, pyproject.toml,
     pnpm-workspace.yaml, go.mod, Cargo.toml, Gemfile, composer.json, ...) that no DEPS_ERE
     lists, unless a Dependabot AUTO-MERGE OK verdict for this PR and SHA is given (then B)
  A  an ALLOW_RE path that is not a test path (plan docs, plan.json, batch records)
  B  a test path (GUARD_TEST_PATH_ERE) inside a component directory; with a Dependabot
     AUTO-MERGE OK verdict for this PR and SHA, every path that is not D
  C  any other path inside a component directory (app code)
  D  anything else: the path fits no class
A path with a non-ASCII character that would be C is D (a look-alike name). The PR's class is
the highest of its paths. Line ceilings (the numstat, added plus deleted): a class-B PR (not
Dependabot) with 400 or more changed lines in its non-A paths is D, and a class-C PR with 400 or
more changed lines in all its paths (tests included) is D; a B or C PR without a numstat is D.
Dockerfiles and migrations are D only when the project's locked paths or DENY_RE cover them.

Fail closed: an empty or unreadable list, an unreadable guard.conf or one that names no component
directory (no GUARD_STOP_COMPONENT with a non-empty GUARD_STOP_<name>_DIR: empty, comments only or
other keys only, so the project configuration is missing), an unreadable LOCKED_RE, an invalid
ERE, an unparsable numstat, a numstat row git could not count (binary `-`, a rename), a
numstat whose paths differ from the list, an unreadable Dependabot verdict, or any other error
prints CLASS: D and exits 2. A decided class exits 0. The last line is always `CLASS: <X>`.
"""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
from pathlib import Path

PLUGIN = Path(__file__).resolve().parent.parent
GUARD_SH = PLUGIN / "hooks" / "lib" / "guard.sh"
LINE_LIMIT = 400                         # merge-gates.md: "under 400 changed lines outside tests"
DEFAULT_TEST_ERE = r"(^|/)(tests|__tests__)/|\.(test|spec)\.[A-Za-z]+$"   # guard.sh's default
RANK = {"A": 0, "B": 1, "C": 2, "D": 3}
# Gate review N1: well-known dependency manifests and lockfiles, by basename at any depth and in any
# case. A path here is D (B with a Dependabot AUTO-MERGE OK), like a GUARD_STOP_<name>_DEPS_ERE file,
# even when the project's own pattern does not list it (a nested package.json, a requirements.txt).
# It is checked after every rule that already gives D or Dependabot's B, so it can only raise a class.
MANIFEST_ERE = (r"(^|/)(package\.json|package-lock\.json|npm-shrinkwrap\.json|pnpm-lock\.yaml|pnpm-workspace\.yaml|"
                r"yarn\.lock|bun\.lockb?|requirements[^/]*\.txt|constraints[^/]*\.txt|setup\.py|setup\.cfg|"
                r"pyproject\.toml|uv\.lock|poetry\.lock|Pipfile|Pipfile\.lock|go\.mod|go\.sum|Cargo\.toml|"
                r"Cargo\.lock|Gemfile|Gemfile\.lock|composer\.json|composer\.lock)$")
SPACE = " \t\v\f\r"


class Fail(Exception):
    """Any doubt: the caller prints class D and exits non-zero."""


# ── guard.conf, parsed like hooks/lib/guard.sh guard_conf_all (sed, three substitutions in turn) ──
def conf_all(text: str, key: str) -> list:
    out = []
    head = re.compile(rf"^[{SPACE}]*{re.escape(key)}[{SPACE}]*=[{SPACE}]*(.*)$")
    for line in text.split("\n"):
        m = head.match(line)
        if not m:
            continue
        v = m.group(1)
        v = re.sub(rf"^'(.*)'[{SPACE}]*(#.*)?$", r"\1", v, count=1)
        v = re.sub(rf'^"(.*)"[{SPACE}]*(#.*)?$', r"\1", v, count=1)
        v = re.sub(rf"[{SPACE}]+$", "", v, count=1)
        out.append(v)
    return out


def conf_get(text: str, key: str, default: str = "") -> str:
    values = conf_all(text, key)
    return values[-1] if values and values[-1] else default


def guard_conf_paths_ere() -> str:
    """The pin and guard files, from the plugin's own guard.sh (one definition)."""
    try:
        m = re.search(r"^GUARD_CONF_PATHS_ERE='([^']+)'$", GUARD_SH.read_text(encoding="utf-8"), re.M)
    except OSError as err:
        raise Fail(f"cannot read {GUARD_SH}: {err}")
    if not m:
        raise Fail(f"no GUARD_CONF_PATHS_ERE in {GUARD_SH}")
    return m.group(1)


def locked_re(path: Path) -> str:
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as err:
        raise Fail(f"cannot read LOCKED_RE from {path}: {err}")
    # Assignments on non-comment lines only (a `# LOCKED_RE='^never$'` above the real line must not
    # win); more than one distinct value is a doubt, so fail closed.
    # The rule of hooks/lib/guard.sh guard_rule_paths_ere: every line that starts the assignment must
    # be exactly it, followed only by spaces or a spaced `#` comment (`'...'"x"` or `'...'; LOCKED_RE=`
    # would change the value in the shell), and the value sits on one line.
    starts = [line for line in text.split("\n") if re.match(r"[ \t]*(?:export[ \t]+)?LOCKED_RE='", line)]
    whole = [re.fullmatch(r"[ \t]*(?:export[ \t]+)?LOCKED_RE='([^'\r]*)'(?:[ \t]*|[ \t]+#.*)\r?", line) for line in starts]
    if not all(whole):
        raise Fail(f"a LOCKED_RE='...' line in {path} has text after the closing quote or spans lines")
    values = {m.group(1) for m in whole}
    values.discard("")
    if not values:
        raise Fail(f"no LOCKED_RE='...' assignment on a non-comment line in {path}")
    if len(values) > 1:
        raise Fail(f"{len(values)} different LOCKED_RE='...' values in {path}")
    return values.pop()


def norm_dir(d: str) -> str:
    d = d.strip()
    while d.startswith("./"):
        d = d[2:]
    return d.rstrip("/")


# ── matching: grep -E, the hooks' and Phase 2e's matcher ──
def grep(pattern: str, paths: list, icase: bool = False, what: str = "") -> set:
    """The paths that match the ERE. An invalid ERE or a grep failure raises Fail."""
    if not paths:
        return set()
    cmd = ["grep", "-a", "-E"] + (["-i"] if icase else []) + ["-e", pattern]
    try:
        p = subprocess.run(cmd, input="".join(x + "\n" for x in paths).encode("utf-8"),
                           capture_output=True, env={"LC_ALL": "C", "PATH": "/usr/bin:/bin:/usr/local/bin"})
    except OSError as err:
        raise Fail(f"cannot run grep: {err}")
    if p.returncode not in (0, 1):
        raise Fail(f"invalid ERE in {what or 'a pattern'}: {pattern!r} ({p.stderr.decode('utf-8', 'replace').strip()})")
    return set(p.stdout.decode("utf-8", "surrogateescape").split("\n")[:-1])


# ── inputs ──
def read_list(src) -> list:
    try:
        text = Path(src).read_bytes().decode("utf-8") if src else sys.stdin.buffer.read().decode("utf-8")
    except (OSError, UnicodeDecodeError) as err:
        raise Fail(f"cannot read the file list: {err}")
    paths = sorted({line for line in text.split("\n") if line.strip()})
    if not paths:
        raise Fail("the file list is empty (a failed listing)")
    return paths


ESC = {"a": 7, "b": 8, "t": 9, "n": 10, "v": 11, "f": 12, "r": 13, '"': 34, "\\": 92}


def unquote(path: str) -> str:
    """git's C-style quoting (core.quotePath): "...\\303\\251..." -> the UTF-8 path."""
    if not (len(path) >= 2 and path.startswith('"') and path.endswith('"')):
        return path
    body, out, i = path[1:-1], bytearray(), 0
    while i < len(body):
        c = body[i]
        if c != "\\":
            out += c.encode("utf-8")
            i += 1
            continue
        nxt = body[i + 1:i + 2]
        if re.fullmatch(r"[0-7]", nxt or "x") and re.fullmatch(r"[0-7]{3}", body[i + 1:i + 4]):
            out.append(int(body[i + 1:i + 4], 8))
            i += 4
        elif nxt in ESC:
            out.append(ESC[nxt])
            i += 2
        else:
            raise Fail(f"numstat: bad escape in {path!r}")
    try:
        return out.decode("utf-8")
    except UnicodeDecodeError:
        raise Fail(f"numstat: path is not UTF-8: {path!r}")


def read_numstat(src: str) -> dict:
    try:
        text = Path(src).read_bytes().decode("utf-8")
    except (OSError, UnicodeDecodeError) as err:
        raise Fail(f"cannot read the numstat: {err}")
    rows = {}
    for line in text.split("\n"):
        if not line:
            continue
        m = re.fullmatch(r"(\d+|-)\t(\d+|-)\t(.+)", line)
        if not m:
            raise Fail(f"numstat: unparsable line {line!r}")
        added, deleted, path = m.groups()
        if added == "-" or deleted == "-":
            raise Fail(f"numstat: git cannot count a binary file: {path}")
        if " => " in path:
            raise Fail(f"numstat: a rename git cannot count per name (run it with --no-renames): {path}")
        path = unquote(path)
        rows[path] = rows.get(path, 0) + int(added) + int(deleted)
    if not rows:
        raise Fail("numstat: empty")
    return rows


def dependabot_ok(src: str, pr: str, sha: str) -> bool:
    if not (pr and re.fullmatch(r"[0-9]+", pr) and sha and re.fullmatch(r"[0-9a-f]{40}", sha)):
        raise Fail("--dependabot-verdict needs --pr <number> and --sha <40-hex head>")
    try:
        text = Path(src).read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as err:
        raise Fail(f"cannot read the Dependabot verdict: {err}")
    lines = [x for x in text.split("\n") if x.strip()]
    return bool(lines) and lines[-1].startswith(f"AUTO-MERGE OK for #{pr} at {sha};")


# ── the decision ──
def classify(args) -> tuple:
    paths = read_list(args.files)
    root = Path(args.root) if args.root else None
    if root is None and not (args.guard_conf and args.locked_core):
        top = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True)
        if top.returncode != 0:
            raise Fail("not in a git checkout and no --root, --guard-conf and --locked-core")
        root = Path(top.stdout.strip())
    conf_path = Path(args.guard_conf) if args.guard_conf else root / ".claude" / "guard.conf"
    try:
        conf = conf_path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as err:
        raise Fail(f"cannot read guard.conf {conf_path}: {err}")
    lre = locked_re(Path(args.locked_core) if args.locked_core else root / ".github" / "workflows" / "locked-core.yml")
    if not args.allow_re or not args.deny_re:
        raise Fail("--allow-re and --deny-re must be the non-empty Phase 2e ALLOW_RE and DENY_RE")
    test_ere = conf_get(conf, "GUARD_TEST_PATH_ERE", DEFAULT_TEST_ERE)
    components = [norm_dir(conf_get(conf, f"GUARD_STOP_{c}_DIR")) for c in conf_all(conf, "GUARD_STOP_COMPONENT")]
    components = [c for c in components if c]
    if not components:
        # Gate review N2: without a component directory no path can be B or C, and an allow-list doc
        # would be the only path below D: an empty file (a failed `git show`), comments only or other
        # keys only is no project configuration, so nothing is class A either.
        raise Fail(f"{conf_path} names no component directory (GUARD_STOP_COMPONENT with a non-empty "
                   "GUARD_STOP_<name>_DIR): the project configuration is missing, so every path is class D")
    approval_dirs = [norm_dir(d) for d in conf_get(conf, "GUARD_APPROVAL_DIRS").split()]
    approval_dirs = [d for d in approval_dirs if d]

    d_rules = [("a pin or guard file (GUARD_CONF_PATHS_ERE)", guard_conf_paths_ere(), False)]
    for key in ("GUARD_LOCKED_PATHS_ERE", "GUARD_EXTRA_APPROVAL_PATHS_ERE"):
        v = conf_get(conf, key)
        if v:
            d_rules.append((f"a locked path ({key})", v, False))
    d_rules.append(("a locked path (locked-core.yml LOCKED_RE)", lre, False))
    deps_rules = [(f"a dependency file (GUARD_STOP_{c}_DEPS_ERE)", conf_get(conf, f"GUARD_STOP_{c}_DEPS_ERE"))
                  for c in conf_all(conf, "GUARD_STOP_COMPONENT")]
    deps_rules = [(w, e) for w, e in deps_rules if e]
    matched = [(why, grep(ere, paths, False, why)) for why, ere, _ in d_rules]
    deps = [(why, grep(ere, paths, False, why)) for why, ere in deps_rules]
    # A case-only variant of a locked, guard or dependency path is suspicious enough to be D.
    variant = set()
    for why, ere in [(w, e) for w, e, _ in d_rules] + deps_rules:
        variant |= grep(ere, paths, True, why)
    variant |= {p for p in paths for d in approval_dirs if p.lower() == d.lower() or p.lower().startswith(d.lower() + "/")}
    denied = grep(args.deny_re, paths, True, "a security word (Phase 2e DENY_RE)")
    allow = grep(args.allow_re, paths, what="Phase 2e ALLOW_RE")
    tests = grep(test_ere, paths, what="GUARD_TEST_PATH_ERE")
    manifests = grep(MANIFEST_ERE, paths, True, "the built-in dependency manifest names")
    dep = dependabot_ok(args.dependabot_verdict, args.pr, args.sha) if args.dependabot_verdict else False
    rows = read_numstat(args.numstat) if args.numstat else None
    if rows is not None and set(rows) != set(paths):
        only_list = sorted(set(paths) - set(rows))[:3]
        only_ns = sorted(set(rows) - set(paths))[:3]
        raise Fail(f"the numstat and the file list differ (list only: {only_list}; numstat only: {only_ns})")

    def in_component(p):
        return any(p == c or p.startswith(c + "/") for c in components)

    per = []
    for p in paths:
        why = next((w for w, hits in matched if p in hits), None)
        if why is None:
            d = next((d for d in approval_dirs if p == d or p.startswith(d + "/")), None)
            why = f"a locked path (GUARD_APPROVAL_DIRS {d})" if d else None
        dwhy = next((w for w, hits in deps if p in hits), None)
        if why:
            per.append(("D", p, why))
        elif dwhy and not dep:
            per.append(("D", p, dwhy))
        elif p in variant and not dwhy:
            per.append(("D", p, "a case variant of a locked, guard or dependency path"))
        elif p in denied:
            per.append(("D", p, "a security word (Phase 2e DENY_RE)"))
        elif dep:
            per.append(("B", p, "Dependabot minor/patch (dependabot_check.py AUTO-MERGE OK for this PR and SHA)"))
        elif p in manifests:
            per.append(("D", p, "a dependency file (a well-known manifest or lockfile name, not in a DEPS_ERE)"))
        elif p in allow and p not in tests:
            per.append(("A", p, "a routine allow-list doc (Phase 2e ALLOW_RE)"))
        elif p in tests and in_component(p):
            per.append(("B", p, "a test path (GUARD_TEST_PATH_ERE) in a component directory"))
        elif in_component(p) and not p.isascii():
            per.append(("D", p, "a non-ASCII path outside docs and tests"))
        elif in_component(p):
            per.append(("C", p, "app code in a component directory (GUARD_STOP_<name>_DIR)"))
        else:
            per.append(("D", p, "fits no class"))
    top = max(per, key=lambda r: RANK[r[0]])
    cls, reason = top[0], f"{top[1]}: {top[2]}"
    if cls in ("B", "C") and not dep:
        if rows is None:
            raise Fail(f"class {cls} needs the changed-line count (--numstat); without it the PR is class D")
        a_paths = {p for k, p, _ in per if k == "A"}
        counted = rows.items() if cls == "C" else [(p, n) for p, n in rows.items() if p not in a_paths]
        lines = sum(n for _, n in counted)
        what = "in all paths, tests included" if cls == "C" else "outside the class-A docs"
        if lines >= LINE_LIMIT:
            reason = f"{lines} changed lines {what} (class {cls} stops below {LINE_LIMIT})"
            cls = "D"
        else:
            reason = f"{reason}; {lines} changed lines {what} (below {LINE_LIMIT})"
    return cls, reason, per


def merge_only(args) -> tuple:
    """(ok, reason): head = a merge commit whose first parent is the reviewed head, whose second
    parent is on the base, and whose tree is git's own conflict-free merge of the two."""
    def git(*a):
        p = subprocess.run(["git", "-C", args.repo, *a], capture_output=True, text=True)
        return p.returncode, p.stdout.strip()

    rc, head = git("rev-parse", "--verify", "-q", f"{args.head}^{{commit}}")
    rc2, reviewed = git("rev-parse", "--verify", "-q", f"{args.reviewed}^{{commit}}")
    if rc or rc2 or not head or not reviewed:
        return False, "head or reviewed SHA is not a commit here (fetch them first)"
    rc, parents = git("rev-list", "--parents", "-n", "1", head)
    parts = parents.split()
    if rc or len(parts) != 3:
        return False, "the head is not a merge commit with exactly two parents"
    p1, p2 = parts[1], parts[2]
    if p1 != reviewed:
        return False, "the merge's first parent is not the last reviewed head"
    rc, _ = git("merge-base", "--is-ancestor", p2, args.base)
    if rc:
        return False, f"the merge's second parent is not on {args.base}"
    rc, tree = git("merge-tree", "--write-tree", p1, p2)
    if rc:
        return False, "the two parents do not merge without a conflict"
    rc, head_tree = git("rev-parse", f"{head}^{{tree}}")
    if rc or tree.split("\n")[0] != head_tree:
        return False, "the head's tree differs from git's merge of its parents (an edit in the merge)"
    return True, f"a clean merge of {args.base} into the reviewed head"


LEVEL = {"A": "none", "B": "low", "C": "medium", "D": "high"}


def classes(value: str, what: str) -> str:
    """The highest of a list of classes ("D", "C B", "B,D"), or "none" for exactly `none`.
    Anything else (empty, a lower-case or unknown letter, `none` beside a class) raises Fail."""
    words = [w for w in re.split(r"[\s,]+", value or "") if w]
    if words == ["none"]:
        return "none"
    if not words or any(w not in RANK for w in words):
        raise Fail(f"{what} must be `none` or one or more of A B C D (got {value!r})")
    return max(words, key=lambda c: RANK[c])


def review_round(args) -> tuple:
    """(level, range, why, highest) of this round's /code-review; raises Fail on any doubt.

    `highest` is the class to record for this round: the highest of this head's class, every
    earlier round's class (--last-class, one recorded value or the list of them) and --floor-class.
    Recording it makes the next round's --last-class the maximum without the caller computing it."""
    if args.cls not in RANK:
        raise Fail("--class must be A-D")
    last = classes(args.last_class, "--last-class")
    floor = classes(args.floor_class, "--floor-class")
    if (last == "none") != (args.reviewed == "none"):
        raise Fail("--last-class none and --reviewed none go together (a first round)")
    # The floor (classes read from attacker-writable PR comments) only ever raises this head's class.
    cur = args.cls if floor == "none" else max(args.cls, floor, key=lambda c: RANK[c])

    def git(*a):
        return subprocess.run(["git", "-C", args.repo, *a], capture_output=True, text=True)

    head = git("rev-parse", "--verify", "-q", f"{args.head}^{{commit}}")
    if head.returncode or git("rev-parse", "--verify", "-q", f"{args.base}^{{commit}}").returncode:
        raise Fail("the head or the base is not a commit here (fetch them first)")
    head = head.stdout.strip()
    whole = f"{args.base}...{head}"
    if last == "none":
        return LEVEL[cur], whole, "first review round: the whole PR", cur
    top = max(cur, last, key=lambda c: RANK[c])
    if RANK[cur] > RANK[last]:
        return LEVEL[top], whole, f"the class rose from {last} to {cur}: the whole PR at the new level", top
    rv = git("rev-parse", "--verify", "-q", f"{args.reviewed}^{{commit}}")
    if rv.returncode:
        return LEVEL[top], whole, "the last reviewed head is not here (rewritten history): the whole PR", top
    reviewed = rv.stdout.strip()
    if git("merge-base", "--is-ancestor", reviewed, head).returncode:
        return LEVEL[top], whole, "the last reviewed head is not an ancestor (a rebase or force-push): the whole PR", top
    ok, _ = merge_only(argparse.Namespace(repo=args.repo, reviewed=reviewed, head=head, base=args.base))
    if ok:
        return LEVEL[top], "none", "a clean merge of the base into the reviewed head: no new /code-review", top
    return LEVEL[top], f"{reviewed}..{head}", f"class {cur}, not above {last}: the delta at the PR's highest level", top


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("classify", help="print the PR's review class")
    c.add_argument("--files")
    c.add_argument("--numstat")
    c.add_argument("--allow-re", required=True)
    c.add_argument("--deny-re", required=True)
    c.add_argument("--guard-conf")
    c.add_argument("--locked-core")
    c.add_argument("--root")
    c.add_argument("--dependabot-verdict")
    c.add_argument("--pr")
    c.add_argument("--sha")
    m = sub.add_parser("merge-only", help="exit 0 when the head only merges the base in cleanly")
    m.add_argument("--reviewed", required=True, help="the head the last /code-review covered")
    m.add_argument("--head", required=True)
    m.add_argument("--base", required=True, help="for example origin/staging")
    m.add_argument("--repo", default=".")
    r = sub.add_parser("round", help="print the LEVEL and RANGE of this review round's /code-review")
    r.add_argument("--class", dest="cls", required=True, help="this head's class (classify)")
    r.add_argument("--last-class", required=True,
                   help="the HIGHEST the last round printed (or every earlier round's class, space- or "
                        "comma-separated; the highest counts), or none on a first round")
    r.add_argument("--floor-class", default="none",
                   help="classes read from untrusted records (PR comments): they only raise this round")
    r.add_argument("--reviewed", required=True, help="the head the last /code-review covered, or none")
    r.add_argument("--head", required=True)
    r.add_argument("--base", required=True, help="for example origin/staging")
    r.add_argument("--repo", default=".")
    try:
        args = ap.parse_args(argv)
    except SystemExit as err:
        if err.code == 0:      # --help
            return 0
        print("LEVEL: high")
        print("CLASS: D")
        return 2
    if args.cmd == "round":
        try:
            level, rng, why, highest = review_round(args)
        except Exception as err:  # noqa: BLE001  any doubt: the whole PR at high
            print(f"REASON: error: {err}")
            print("LEVEL: high")
            print(f"RANGE: {args.base}...{args.head}")
            print("HIGHEST: D")
            return 2
        print(f"REASON: {why}")
        print(f"LEVEL: {level}")
        print(f"RANGE: {rng}")
        print(f"HIGHEST: {highest}")
        return 0
    if args.cmd == "merge-only":
        try:
            ok, why = merge_only(args)
        except Exception as err:  # noqa: BLE001  any doubt is a new review
            ok, why = False, f"error: {err}"
        print(f"MERGE-ONLY: {'yes' if ok else 'no'} ({why})")
        return 0 if ok else 1
    try:
        cls, reason, per = classify(args)
    except Fail as err:
        print(f"REASON: error: {err}")
        print("CLASS: D")
        return 2
    except Exception as err:  # noqa: BLE001  fail closed on anything unexpected
        print(f"REASON: error: {type(err).__name__}: {err}")
        print("CLASS: D")
        return 2
    for k, p, why in per:
        print(f"PATH {k} {p} ({why})")
    print(f"REASON: {reason}")
    print(f"CLASS: {cls}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
