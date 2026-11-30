#!/usr/bin/env python3
"""plan_lint.py: reconcile a component's plan.json with its story and bug files.

(story-56-2, plan hygiene.) Python 3 standard library only. Read-only
unless --fix is passed; --fix touches ONLY mechanical classes (it backfills or
corrects the plan.json `file` field when exactly one file matches the id).
Every judgement call (status drift, missing entries, duplicate ids or files,
legacy or miscased status tokens, a second Status line, a file name the linter
cannot key) is reported, never auto-resolved: a human or an agent decides it
from the file's Change Log and PR history (STORY_TEMPLATE.md / BUG_TEMPLATE.md).

The plans come from the consumer's plan_sync/board.config.json `plans` (devbrain_config.py);
the schema is the plugin's skills/plan-templates/plan.schema.json.

Usage (from anywhere inside the consumer repository):
    python3 ${CLAUDE_PLUGIN_ROOT}/scripts/plan_lint.py                      # every configured plan
    python3 ${CLAUDE_PLUGIN_ROOT}/scripts/plan_lint.py --plan backend --details
    python3 ${CLAUDE_PLUGIN_ROOT}/scripts/plan_lint.py --plan backend --fix
    python3 ${CLAUDE_PLUGIN_ROOT}/scripts/plan_lint.py --root /path/to/consumer

`index.dangling_dependency` (bug-628) resolves every `dependencies[]` entry the way
/dev-brain:find-next does: `<component>/` names that configured plan, a bare id may name a
story or bug of any plan (an existence check, so the lookup order does not matter). The other
plans are read from the same root, and a qualified reference into a plan that cannot be
read is dangling (fail closed). It lives here, not in a component test suite, because
the Plan lint step runs on every PR that touches a plan directory.

Only the header block (before the first '## ' heading) is read for Status, and
both sides must spell the token exactly. One block per plan ends in a `TOTAL n` line;
with more than one plan a final `plan_lint all` block adds the grand total. Exit code 0
when every class of every plan reports 0, else 1. plan.json is written with
json.dumps(indent=2, ensure_ascii=True) plus the original trailing newline, so
an unchanged plan round-trips byte-identical.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from devbrain_config import TEMPLATES_DIR, ConfigError, add_root_args, plan_dirs, resolve  # noqa: E402

# The one source for keys and enums: the plugin's plan.schema.json.
SCHEMA = TEMPLATES_DIR / "plan.schema.json"
_SCHEMA = json.loads(SCHEMA.read_text(encoding="utf-8"))
STORY_VOCAB = set(_SCHEMA["$defs"]["storyStatus"]["enum"])
BUG_VOCAB = set(_SCHEMA["$defs"]["bugStatus"]["enum"])

# Header styles met in the files: "Status: X", "- **Status**: X", "**Status:** X".
# [ \t], never \s: a match must not start on, or run into, a neighbouring line.
STATUS_RE = re.compile(
    r"^[ \t]*(?:-[ \t]*)?\**[ \t]*Status[ \t]*\**[ \t]*:[ \t]*\**[ \t]*(.+?)[ \t]*$",
    re.MULTILINE,
)
# A doc file the linter must be able to key: anything else in stories/ or bugs/ is reported.
NAME_RE = {
    "story": re.compile(r"^story-\d+-\d+[a-z]?(?:-|\.md$)"),
    "bug": re.compile(r"^bug-\d+(?:-|\.md$)"),
}


def first_token(value: str, vocab: set[str]) -> str:
    """The status token at the start of a Status value ('In Progress' is two words)."""
    value = value.strip().strip("*").strip()
    for token in sorted(vocab, key=len, reverse=True):
        if value.lower().startswith(token.lower()):
            rest = value[len(token) :]
            if not rest or not rest[0].isalnum():
                return token
    match = re.match(r"[A-Za-z][A-Za-z-]*(?:\s+Progress)?", value)
    return match.group(0) if match else value


def canonical(value: str, vocab: set[str]) -> bool:
    """True when the value starts with a vocabulary token spelled exactly (case included)."""
    value = value.strip().strip("*").strip()
    token = first_token(value, vocab)
    return token in vocab and value.startswith(token)


def header_block(text: str) -> str:
    """Everything before the first '## ' section (plan_migrate.py rewrites this region)."""
    return re.split(r"^## ", text, maxsplit=1, flags=re.MULTILINE)[0]


def header(text: str) -> str:
    """The header block, at most 4000 characters.
    A footer such as '*Status: Done*' or a body line 'Status: 200' is never read as the status."""
    return header_block(text)[:4000]


def file_statuses(path: Path) -> list[str]:
    text = path.read_text(encoding="utf-8", errors="replace")
    return [m.group(1) for m in STATUS_RE.finditer(header(text))]


def story_key(name: str) -> str | None:
    match = re.match(r"^(story-\d+-\d+[a-z]?)(?:-|\.md$)", name)
    return match.group(1) if match else None


def bug_key(name: str) -> str | None:
    match = re.match(r"^bug-0*(\d+)(?:-|\.md$)", name)
    return f"bug-{int(match.group(1))}" if match else None


def plan_ids(data: dict) -> set[str]:
    """Every story and bug id of one plan.json."""
    ids = {s["id"] for e in data.get("epics", []) for s in e.get("stories", []) if "id" in s}
    return ids | {b["id"] for b in data.get("bugs", []) if "id" in b}


def dangling_dependencies(plan: str, data: dict, dirs: dict[str, Path]) -> list[str]:
    """`<plan>/<story> -> <dep>` for each dependency that names no story or bug (bug-628).

    `dirs` maps every configured component to its plan dir (absolute, or relative to the cwd)."""
    known: dict[str, set[str] | None] = {plan: plan_ids(data)}
    for other, root in dirs.items():
        if other == plan:
            continue
        try:
            known[other] = plan_ids(json.loads((root / "plan.json").read_text(encoding="utf-8")))
        except (OSError, ValueError):
            known[other] = None  # unreadable: a qualified reference into it fails closed
    bad = []
    for epic in data.get("epics", []):
        for story in epic.get("stories", []):
            for dep in story.get("dependencies", []) or []:
                if not isinstance(dep, str):
                    continue  # the schema class reports a non-string entry
                if "/" in dep:
                    comp, dep_id = dep.split("/", 1)
                    ok = dep_id in (known.get(comp) or set())
                else:
                    ok = any(dep in ids for ids in known.values() if ids)
                if not ok:
                    bad.append(f"{plan}/{story.get('id')} -> {dep}")
    return bad


def lint(plan: str, fix: bool, dirs: dict[str, Path]) -> dict[str, list[str]]:
    """Every issue class of one plan. `dirs`: component -> plan dir (see dangling_dependencies)."""
    root = dirs[plan]
    plan_path = root / "plan.json"
    raw = plan_path.read_text(encoding="utf-8")
    data = json.loads(raw)
    issues: dict[str, list[str]] = {
        f"{kind}.{name}": []
        for kind in ("story", "bug")
        for name in (
            "malformed_id",
            "duplicate_id",
            "unparsed_file_name",
            "entry_without_file",
            "file_without_entry",
            "duplicate_file",
            "file_field_missing_or_wrong",
            "missing_status_line",
            "multiple_status_lines",
            "status_outside_vocabulary",
            "status_drift",
        )
    }
    fixed = 0
    # The index shape, keys and enums (plan_migrate.validate: fullmatch, ASCII); every plan is an index.
    from plan_migrate import validate  # noqa: E402  (plan_migrate imports this module too)

    issues["index.schema_violation"] = validate(data, _SCHEMA, _SCHEMA)
    issues["index.dangling_dependency"] = dangling_dependencies(plan, data, dirs)

    for kind, dirname, keyfn, vocab, entries in (
        (
            "story",
            "stories",
            story_key,
            STORY_VOCAB,
            [s for e in data.get("epics", []) for s in e.get("stories", [])],
        ),
        ("bug", "bugs", bug_key, BUG_VOCAB, data.get("bugs", [])),
    ):
        files: dict[str, list[Path]] = {}
        for path in sorted((root / dirname).glob("*.md")):
            key = keyfn(path.name)
            if key and NAME_RE[kind].match(path.name):
                files.setdefault(key, []).append(path)
            else:
                issues[f"{kind}.unparsed_file_name"].append(path.name)

        seen: set[str] = set()
        for entry in entries:
            eid = entry.get("id", "")
            norm = keyfn(eid + ".md")
            if norm is None:
                issues[f"{kind}.malformed_id"].append(repr(eid))
                continue
            if norm in seen:
                issues[f"{kind}.duplicate_id"].append(eid)
            seen.add(norm)

            status = (entry.get("status") or "").strip()
            if not canonical(status, vocab):
                issues[f"{kind}.status_outside_vocabulary"].append(
                    f"{eid}: plan {status!r}"
                )

            candidates = files.get(norm, [])
            if not candidates:
                issues[f"{kind}.entry_without_file"].append(eid)
                continue

            expected = (
                f"{dirname}/{candidates[0].name}" if len(candidates) == 1 else None
            )
            current = entry.get("file")
            if (
                current
                and (root / current).is_file()
                and (root / current) in candidates
            ):
                target = root / current
            else:
                target = candidates[0] if len(candidates) == 1 else None
                if expected and fix:
                    entry["file"] = expected
                    fixed += 1
                else:
                    issues[f"{kind}.file_field_missing_or_wrong"].append(
                        f"{eid}: file={current!r} expected={expected!r}"
                    )

            if target is None:
                continue
            values = file_statuses(target)
            if not values:
                issues[f"{kind}.missing_status_line"].append(f"{eid}: {target.name}")
                continue
            if len(values) > 1:
                issues[f"{kind}.multiple_status_lines"].append(
                    f"{eid}: {target.name} {values!r}"
                )
            if not canonical(values[0], vocab):
                issues[f"{kind}.status_outside_vocabulary"].append(
                    f"{eid}: file {values[0]!r}"
                )
            fstatus = first_token(values[0], vocab)
            if fstatus != first_token(status, vocab):
                issues[f"{kind}.status_drift"].append(
                    f"{eid}: plan={status!r} file={fstatus!r} ({target.name})"
                )

        for key, paths in files.items():
            if len(paths) > 1:
                issues[f"{kind}.duplicate_file"].append(
                    f"{key}: " + ", ".join(p.name for p in paths)
                )
            if key not in seen:
                issues[f"{kind}.file_without_entry"].append(
                    ", ".join(p.name for p in paths)
                )

    if fix and fixed:
        out = json.dumps(data, indent=2, ensure_ascii=True) + (
            "\n" if raw.endswith("\n") else ""
        )
        plan_path.write_text(out, encoding="utf-8")
        print(f"--fix: backfilled {fixed} file field(s) in {plan_path}")
    return issues


def report(plan: str, issues: dict[str, list[str]], details: bool) -> int:
    """Print one plan's block; return its total."""
    total = 0
    print(f"plan_lint {plan}")
    for name, items in issues.items():
        total += len(items)
        print(f"  {name:38s} {len(items)}")
        # A nonzero class always lists its items, so a CI log names what is wrong (bug-628).
        if details or items:
            for item in items:
                print(f"      - {item}")
    print(f"  {'TOTAL':38s} {total}")
    return total


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--plan", default=None,
                        help="a component of plan_sync/board.config.json `plans` (default: every plan, in order)")
    parser.add_argument(
        "--fix", action="store_true", help="backfill/correct the file field only"
    )
    parser.add_argument(
        "--details", action="store_true", help="list every item, not only counts"
    )
    add_root_args(parser)
    args = parser.parse_args(argv)
    try:
        root, cfg = resolve(args)
    except ConfigError as exc:
        print(f"plan_lint: {exc}", file=sys.stderr)
        return 2
    rel_dirs = plan_dirs(cfg)
    if args.plan is not None and args.plan not in rel_dirs:
        print(f"plan_lint: --plan {args.plan!r} is not a configured plan ({', '.join(rel_dirs)})",
              file=sys.stderr)
        return 2
    dirs = {comp: root / rel for comp, rel in rel_dirs.items()}
    plans = [args.plan] if args.plan is not None else list(dirs)
    grand = 0
    for plan in plans:
        grand += report(plan, lint(plan, args.fix, dirs), args.details)
    if len(plans) > 1:
        print("plan_lint all")
        print(f"  {'TOTAL':38s} {grand}")
    return 0 if grand == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
