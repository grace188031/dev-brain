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

A whole-repo run (no --plan) adds one `plan_lint arch-docs` block (arch_doc_issues): every
`archDocs` doc of board.config.json exists inside the root with a `# ` title outside a code fence
(starters: the plugin's skills/arch-docs/), the generated-block markers of `generators.databaseDoc`
appear once each while `generators.schema` is set, and those of `generators.apiContractDoc` while
`generators.apiDir` is set (a doc with its generator off is hand-written; also only while
`archDocs` lists that doc or a doc of its role, DATABASE.md / API_CONTRACT.md: a project that drops
the role drops the check), a tracked schema.prisma or pinned routes do not sit beside a generator
left off (a failing `git ls-files` in a repository, or one reached through the caller's GIT_DIR,
or an unreadable pins file, is an issue too), and
plan_sync/docs-impact.json has complete rows (as pr-body-check.py --validate-map requires) once a
story is Done or a plan cannot be read. --fix never touches these docs.

Everything under the root is pull-request content. Every consumer file (plan.json, story and bug
files, docs, docs-impact.json, the pins) is read through devbrain_config.read_inside(): inside the
root once symlinks are followed (a stories/ or bugs/ directory too), a regular file, valid UTF-8,
at most READ_CAP bytes (PLAN_READ_CAP for a plan.json); anything else is an `index.unreadable_file`
(or arch) issue with a fixed reason, never its content, and --fix never rewrites a plan.json it
could not decode exactly. Every consumer-derived string reaches stdout or stderr only through
shown(): control, format (bidi) and line-separator characters replaced, `::` and `##[` broken up,
long values cut with a visible marker, so no line can become a workflow command or a forged TOTAL.
git runs with core.fsmonitor off and without the GIT_* variables that point it at another
repository, index or object store (GIT_REDIRECT_VARS; GIT_CONFIG_* is kept, so a runner's
safe.directory still applies). An unexpected error prints its class name only and exits 3.

Only the header block (before the first '## ' heading) is read for Status, and
both sides must spell the token exactly. One block per plan (and the arch-docs block) ends in a
`TOTAL n` line; with more than one block a final `plan_lint all` block adds the grand total. Exit
code 0 when every class of every block reports 0, else 1. plan.json is written with
json.dumps(indent=2, ensure_ascii=True) plus the original trailing newline, so
an unchanged plan round-trips byte-identical.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import unicodedata
from pathlib import Path, PurePosixPath

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(1, str(Path(__file__).resolve().parent / "docs"))
from devbrain_config import (DEFAULTS, PLAN_READ_CAP, READ_CAP, TEMPLATES_DIR, ConfigError,  # noqa: E402
                             add_root_args, inside, plan_dirs, read_inside, resolve)
from openapi_to_table import END as API_END, START as API_START  # noqa: E402
from prisma_to_mermaid import MARKERS as DB_MARKERS  # noqa: E402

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


def statuses(text: str) -> list[str]:
    """Every Status value of a story or bug file's header block."""
    return [m.group(1) for m in STATUS_RE.finditer(header(text))]


def file_statuses(path: Path) -> list[str]:
    """statuses() of one file, read contained in its own directory (ValueError when unreadable)."""
    text, why = read_inside(path.parent, path.name)
    if text is None:
        raise ValueError(f"{path.name} {why}")
    return statuses(text)


def story_key(name: str) -> str | None:
    match = re.match(r"^(story-\d+-\d+[a-z]?)(?:-|\.md$)", name)
    return match.group(1) if match else None


def bug_key(name: str) -> str | None:
    match = re.match(r"^bug-0*(\d+)(?:-|\.md$)", name)
    return f"bug-{int(match.group(1))}" if match else None


def dicts(value: object) -> list[dict]:
    """The object entries of a list (wrong-typed plan content is the schema class's to report)."""
    return [v for v in value if isinstance(v, dict)] if isinstance(value, list) else []


def plan_stories(data: dict) -> list[dict]:
    return [s for e in dicts(data.get("epics")) for s in dicts(e.get("stories"))]


def plan_ids(data: object) -> set[str]:
    """Every story and bug id of one plan.json."""
    if not isinstance(data, dict):
        return set()
    return {e["id"] for e in plan_stories(data) + dicts(data.get("bugs")) if isinstance(e.get("id"), str)}


def plan_json(root: Path, rel_dir: Path, cache: dict | None = None) -> tuple[object, str | None]:
    """(data, None) or (None, why) for `<plan dir>/plan.json`, read once per run (`cache`)."""
    rel = (PurePosixPath(rel_dir.as_posix()) / "plan.json").as_posix()
    if cache is not None and rel in cache:
        return cache[rel]
    result = read_json(root, rel, PLAN_READ_CAP)
    if cache is not None:
        cache[rel] = result
    return result


def dangling_dependencies(plan: str, data: dict, dirs: dict[str, Path], root: Path | None = None,
                          cache: dict | None = None) -> list[str]:
    """`<plan>/<story> -> <dep>` for each dependency that names no story or bug (bug-628).

    `dirs` maps every configured component to its plan dir relative to `root`. Without `root` (the
    v0.1.7 call, which a consumer's own test may still make) each dir is absolute or relative to the
    cwd, and its plan.json is read inside that dir under the same rules."""
    known: dict[str, set[str] | None] = {plan: plan_ids(data)}
    for other, rel_dir in dirs.items():
        if other == plan:
            continue
        if root is None:
            other_data, why = plan_json(Path(rel_dir).resolve(), Path("."), None)
        else:
            other_data, why = plan_json(root, rel_dir, cache)
        # Unreadable or not an object: a qualified reference into it fails closed.
        known[other] = plan_ids(other_data) if why is None and isinstance(other_data, dict) else None
    bad = []
    for epic in dicts(data.get("epics")):
        for story in dicts(epic.get("stories")):
            deps = story.get("dependencies")
            for dep in deps if isinstance(deps, list) else []:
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


def lint(plan: str, fix: bool, dirs: dict[str, Path], repo: Path,
         cache: dict | None = None) -> dict[str, list[str]]:
    """Every issue class of one plan. `dirs`: component -> plan dir relative to `repo`."""
    rel_dir = PurePosixPath(dirs[plan].as_posix())
    data, why = plan_json(repo, dirs[plan], cache)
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
    issues["index.schema_violation"] = []
    issues["index.dangling_dependency"] = []
    issues["index.unreadable_file"] = []
    if why is not None:
        issues["index.unreadable_file"].append(f"{rel_dir / 'plan.json'} {why}")
        return issues
    fixed = 0
    # The index shape, keys and enums (plan_migrate.validate: fullmatch, ASCII); every plan is an index.
    from plan_migrate import validate  # noqa: E402  (plan_migrate imports this module too)

    issues["index.schema_violation"] = validate(data, _SCHEMA, _SCHEMA)
    if not isinstance(data, dict):
        return issues  # the schema class reports the top level
    issues["index.dangling_dependency"] = dangling_dependencies(plan, data, dirs, repo, cache)

    for kind, dirname, keyfn, vocab, entries in (
        ("story", "stories", story_key, STORY_VOCAB, plan_stories(data)),
        ("bug", "bugs", bug_key, BUG_VOCAB, dicts(data.get("bugs"))),
    ):
        sub = rel_dir / dirname
        files: dict[str, list[str]] = {}
        for name in md_names(repo, sub, issues["index.unreadable_file"]):
            key = keyfn(name)
            if key and NAME_RE[kind].match(name):
                files.setdefault(key, []).append(name)
            else:
                issues[f"{kind}.unparsed_file_name"].append(name)

        seen: set[str] = set()
        for entry in entries:
            eid = entry.get("id", "")
            norm = keyfn(eid + ".md") if isinstance(eid, str) else None
            if norm is None:
                issues[f"{kind}.malformed_id"].append(repr(eid))
                continue
            if norm in seen:
                issues[f"{kind}.duplicate_id"].append(eid)
            seen.add(norm)

            raw_status = entry.get("status")
            status = raw_status.strip() if isinstance(raw_status, str) else ""
            if not canonical(status, vocab):
                issues[f"{kind}.status_outside_vocabulary"].append(
                    f"{eid}: plan {status if isinstance(raw_status, str) else raw_status!r}"
                )

            candidates = files.get(norm, [])
            if not candidates:
                issues[f"{kind}.entry_without_file"].append(eid)
                continue

            expected = (
                f"{dirname}/{candidates[0]}" if len(candidates) == 1 else None
            )
            current = entry.get("file")
            named = [n for n in candidates if isinstance(current, str) and current
                     and PurePosixPath(current) == PurePosixPath(dirname, n)]
            if named:
                target = named[0]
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
            text, why = read_inside(repo, (sub / target).as_posix())
            if text is None:
                issues["index.unreadable_file"].append(f"{sub / target} {why}")
                continue
            values = statuses(text)
            if not values:
                issues[f"{kind}.missing_status_line"].append(f"{eid}: {target}")
                continue
            if len(values) > 1:
                issues[f"{kind}.multiple_status_lines"].append(
                    f"{eid}: {target} {values!r}"
                )
            if not canonical(values[0], vocab):
                issues[f"{kind}.status_outside_vocabulary"].append(
                    f"{eid}: file {values[0]!r}"
                )
            fstatus = first_token(values[0], vocab)
            if fstatus != first_token(status, vocab):
                issues[f"{kind}.status_drift"].append(
                    f"{eid}: plan={status!r} file={fstatus!r} ({target})"
                )

        for key, names in files.items():
            if len(names) > 1:
                issues[f"{kind}.duplicate_file"].append(f"{key}: " + ", ".join(names))
            if key not in seen:
                issues[f"{kind}.file_without_entry"].append(", ".join(names))

    if fix and fixed:
        # Only reached for a plan.json read_inside accepted: a regular file inside the root, decoded
        # as strict UTF-8 (a file with an undecodable byte is unreadable and never rewritten).
        plan_path = inside(repo, (rel_dir / "plan.json").as_posix())
        raw, _ = read_inside(repo, (rel_dir / "plan.json").as_posix(), PLAN_READ_CAP)
        if plan_path is not None and raw is not None:
            out = json.dumps(data, indent=2, ensure_ascii=True) + ("\n" if raw.endswith("\n") else "")
            plan_path.write_text(out, encoding="utf-8")
            print(f"--fix: backfilled {fixed} file field(s) in {shown(rel_dir / 'plan.json')}")
    return issues


def md_names(repo: Path, sub: PurePosixPath, unreadable: list[str]) -> list[str]:
    """The `*.md` names of a plan's stories/ or bugs/ directory, sorted; none when it is missing.

    A directory that resolves outside the root (or is not a directory) is not walked: it is an
    unreadable item."""
    if not os.path.lexists(repo / sub):
        return []
    path = inside(repo, sub.as_posix())
    if path is None or not path.is_dir():
        unreadable.append(f"{sub} is not a directory inside the repository; not read")
        return []
    return sorted(p.name for p in path.glob("*.md"))


STARTER_NAMES = {PurePosixPath(d).name for d in DEFAULTS["archDocs"]}
SHOWN_CAP = 1000  # characters of one printed consumer string; the rest is cut with a visible marker


def _unsafe(ch: str) -> bool:
    # Cc: C0, DEL, C1; Cf: bidi and other format characters (U+202E, U+200B, ...); Cs: a lone
    # surrogate (unprintable); Zl/Zp: U+2028, U+2029.
    return unicodedata.category(ch) in ("Cc", "Cf", "Cs", "Zl", "Zp")


def shown(value: object, limit: int = SHOWN_CAP) -> str:
    """A consumer string as printed: one line, no control or format character, no `::` and no
    `##[` (the legacy runner command form, matched anywhere in a line) anywhere.

    The single sanitiser of every consumer-derived string plan_lint prints (report(), main())."""
    text = "".join("?" if _unsafe(ch) else ch for ch in str(value))
    while "::" in text or "##[" in text:  # "a:::b" -> "a: ::b" -> "a: : :b"; "###[" -> "## #["
        text = text.replace("::", ": :").replace("##[", "# #[")
    if len(text) > limit:
        text = f"{text[:limit]}... [{len(text) - limit} more characters]"
    return text


def read_json(root: Path, rel: object, cap: int = READ_CAP) -> tuple[object, str | None]:
    text, why = read_inside(root, rel, cap)
    if text is None:
        return None, why
    try:
        return json.loads(text), None
    except RecursionError:
        return None, "is not valid JSON (nested too deeply)"
    except ValueError:
        return None, "is not valid JSON"


GIT_FAILED = ("git ls-files failed in this repository, so a tracked schema.prisma beside "
              "generators.schema left off cannot be ruled out")
# The variables that make git read another repository, index or object store than the root's own.
# GIT_CONFIG_* stays: a runner's safe.directory (GIT_CONFIG_COUNT/KEY/VALUE, GIT_CONFIG_GLOBAL) must
# still apply, and -c core.fsmonitor=false outranks it.
GIT_REDIRECT_VARS = ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
                     "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_COMMON_DIR", "GIT_NAMESPACE",
                     "GIT_CEILING_DIRECTORIES", "GIT_DISCOVERY_ACROSS_FILESYSTEM")


def tracked_schemas(root: Path) -> tuple[list[str], bool]:
    """(tracked files named schema.prisma, git failed). git runs with core.fsmonitor off (the one
    setting that makes ls-files start a program from the repository's own .git/config) and without
    GIT_REDIRECT_VARS, so it reads the root's own repository and nothing else."""
    env = {k: v for k, v in os.environ.items() if k not in GIT_REDIRECT_VARS}
    try:
        run = subprocess.run(["git", "-c", "core.fsmonitor=false", "-C", str(root), "ls-files", "-z"],
                             capture_output=True, timeout=30, stdin=subprocess.DEVNULL, env=env)
    except (OSError, subprocess.SubprocessError):
        return [], True
    if run.returncode:
        return [], True
    names = run.stdout.decode("utf-8", "replace").split("\0")
    return [p for p in names if PurePosixPath(p).name == "schema.prisma"], False


def done_reason(root: Path, cfg: dict, cache: dict | None = None) -> str | None:
    """Why docs-impact.json is owed: a story of any configured plan is Done (first_token over
    STORY_VOCAB), or a plan cannot be read (fail closed: it may hold a Done story); else None.
    Reuses the plan.json lint() already parsed (`cache`)."""
    unreadable = False
    for rel_dir in plan_dirs(cfg).values():
        data, why = plan_json(root, rel_dir, cache)
        if why is not None or not isinstance(data, dict):
            unreadable = True
            continue
        for story in plan_stories(data):
            status = story.get("status")
            if isinstance(status, str) and first_token(status, STORY_VOCAB) == "Done":
                return "while a story is Done"
    return "while a plan.json cannot be read" if unreadable else None


def has_title(text: str) -> bool:
    """A `# ` line in the first 40 lines, outside a ``` or ~~~ code fence. A leading byte order mark
    is not part of the first line; a backtick run followed by another backtick on its line is
    inline code, not a fence opener (CommonMark)."""
    if text.startswith("\ufeff"):
        text = text[1:]
    fence = None
    for line in text.splitlines()[:40]:
        mark = re.match(r" {0,3}(`{3,}|~{3,})", line)
        if mark and fence is None and not (mark.group(1)[0] == "`" and "`" in line[mark.end():]):
            fence = mark.group(1)  # an opener; a backtick run with a backtick after it is inline code
            continue
        if mark and fence is not None:
            if mark.group(1).startswith(fence) and not line.strip()[len(mark.group(1)):]:
                fence = None
            continue
        if fence is None and line.startswith("# "):
            return True
    return False


def row_ok(row: object) -> bool:
    """One docs-impact row as pr-body-check.py's load_map requires it (no stricter)."""
    return (isinstance(row, dict) and isinstance(row.get("glob"), str) and bool(row["glob"])
            and isinstance(row.get("docs"), list) and bool(row["docs"])
            and all(isinstance(d, str) and d for d in row["docs"]) and isinstance(row.get("note"), str))


def arch_doc_issues(root: Path, cfg: dict, cache: dict | None = None) -> dict[str, list[str]]:
    """The repo-level arch-docs classes (module docstring). Reads only; prints nothing."""
    issues: dict[str, list[str]] = {f"arch.{n}": [] for n in
                                    ("doc_missing", "generated_markers", "generator_off", "docs_impact")}
    gens, texts, missing = cfg["generators"], {}, set()
    for rel in cfg["archDocs"]:
        text, why = read_inside(root, rel)
        if text is not None and not has_title(text):
            why = "has no level-1 heading ('# ') outside a code fence in its first 40 lines"
        key = inside(root, rel) or rel
        if why is None:
            texts[key] = text
            continue
        missing.add(key)
        name = PurePosixPath(rel).name
        hint = f"; start from the plugin's skills/arch-docs/{name[:-3]}_TEMPLATE.md" if name in STARTER_NAMES else ""
        issues["arch.doc_missing"].append(f"{rel} {why}{hint}")
    listed = {inside(root, d) for d in cfg["archDocs"]} - {None}
    roles = {PurePosixPath(d).name for d in cfg["archDocs"]}
    for key, switch, role, markers, tool in (
            ("databaseDoc", "schema", "DATABASE.md", [m for pair in DB_MARKERS.values() for m in pair],
             "prisma_to_mermaid.py"),
            ("apiContractDoc", "apiDir", "API_CONTRACT.md", [API_START, API_END], "openapi_to_table.py")):
        if not gens.get(switch):
            continue  # the generator is off: the doc is hand-written (arch.generator_off covers a source left unwired)
        doc = gens.get(key)  # a relative path (devbrain_config validates it)
        target = inside(root, doc)
        if target not in listed and role not in roles:
            continue  # the project dropped this doc's role from archDocs: no marker check
        if target is not None and target in missing:
            continue  # already an arch.doc_missing item
        text = texts.get(target) if target is not None else None
        if text is None:
            text, why = read_inside(root, doc)
            if text is None:
                issues["arch.generated_markers"].append(f"{doc} {why} (generators.{key})")
                continue
        for marker in markers:
            n = text.count(marker)
            if n != 1:
                issues["arch.generated_markers"].append(
                    f"{doc}: {marker} appears {n} times, exactly once expected (generators.{key}; "
                    f"copy the block from the starter and run {tool})")
    if not gens.get("schema"):
        schemas, failed = tracked_schemas(root)
        if schemas:
            issues["arch.generator_off"].append(
                f"generators.schema is not set but {schemas[0]} is tracked: set it so "
                "prisma_to_mermaid.py keeps the database doc current")
        elif failed and (os.path.lexists(root / ".git") or os.environ.get("GIT_DIR")):
            # A checkout reached through the caller's GIT_DIR is not followed (GIT_REDIRECT_VARS),
            # so it fails closed; only "no .git and no GIT_DIR" (not a checkout) passes silently.
            issues["arch.generator_off"].append(GIT_FAILED)
    if not gens.get("apiDir"):
        pins_rel = gens.get("authPins")
        pins, why = read_json(root, pins_rel)
        routes = pins.get("routes") if isinstance(pins, dict) else None
        if why is None and not isinstance(routes, dict):
            why = 'is not an object with a "routes" object'
        if why is None and routes:
            issues["arch.generator_off"].append(
                f"generators.apiDir is not set but {pins_rel} pins routes: set it so "
                "openapi_to_table.py keeps the API contract current")
        elif why is not None and why != "is missing":
            issues["arch.generator_off"].append(
                f"generators.apiDir is not set and {pins_rel} {why}: fix the pins file "
                '({"routes": {"METHOD /path": "Alias"}}) or remove it')
    impact = "plan_sync/docs-impact.json"
    data, why = read_json(root, impact)
    rows = data.get("rows") if isinstance(data, dict) else None
    if why is None and not isinstance(rows, list):
        why = 'is not an object with a "rows" list'
    if why is None and not all(row_ok(r) for r in rows):
        why = "has a row without a glob, a non-empty docs list and a note"
    if why == "is missing" or (why is None and not rows):
        owed = done_reason(root, cfg, cache)
        if owed:
            issues["arch.docs_impact"].append(f"{impact} {why or 'has no rows'} {owed}: map each "
                                              "code glob to the docs that cite it (arch-docs skill)")
    elif why is not None:
        issues["arch.docs_impact"].append(f"{impact} {why}")
    return issues


def report(plan: str, issues: dict[str, list[str]], details: bool) -> int:
    """Print one plan's block; return its total. Every consumer string goes through shown() here."""
    total = 0
    print(f"plan_lint {shown(plan)}")
    for name, items in issues.items():
        total += len(items)
        print(f"  {name:38s} {len(items)}")
        # A nonzero class always lists its items, so a CI log names what is wrong (bug-628).
        if details or items:
            for item in items:
                print(f"      - {shown(item)}")
    print(f"  {'TOTAL':38s} {total}")
    return total


def run(argv: list[str] | None = None) -> int:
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
        print(f"plan_lint: {shown(exc)}", file=sys.stderr)
        return 2
    dirs = plan_dirs(cfg)
    if args.plan is not None and args.plan not in dirs:
        print(f"plan_lint: --plan {shown(repr(args.plan))} is not a configured plan "
              f"({shown(', '.join(dirs))})", file=sys.stderr)
        return 2
    plans = [args.plan] if args.plan is not None else list(dirs)
    cache: dict = {}
    grand = 0
    for plan in plans:
        grand += report(plan, lint(plan, args.fix, dirs, root, cache), args.details)
    blocks = len(plans)
    if args.plan is None:  # the doc set is the repository's, checked once per whole-repo run
        if not cfg["archDocs"]:
            print("plan_lint: NOTICE: archDocs is [] in board.config.json: the architecture doc set is not checked")
        grand += report("arch-docs", arch_doc_issues(root, cfg, cache), args.details)
        blocks += 1
    if blocks > 1:
        print("plan_lint all")
        print(f"  {'TOTAL':38s} {grand}")
    return 0 if grand == 0 else 1


def main(argv: list[str] | None = None) -> int:
    """run(), with a last resort: an unexpected error prints its class name only (never its
    message, which may carry consumer text) and exits 3, never 0."""
    try:
        return run(argv)
    except Exception as exc:  # noqa: BLE001
        sys.stdout.flush()
        print(f"plan_lint: internal error ({type(exc).__name__}); no detail is printed", file=sys.stderr)
        return 3


if __name__ == "__main__":
    sys.exit(main())
