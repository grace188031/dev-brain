#!/usr/bin/env python3
"""plan_migrate.py: move a component's plan.json to the index shape and its docs to the templates.

story-56-4 (epic-56, one plan format). Python 3 standard library only.
Target shapes: the plugin's skills/plan-templates/plan.schema.json (index keys),
STORY_TEMPLATE.md, BUG_TEMPLATE.md and EPIC_TEMPLATE.md (headers, sections). The plans and
their directories come from the consumer's plan_sync/board.config.json `plans`
(devbrain_config.py); `--plan` names one of its components.

Usage (from anywhere inside the consumer; the record goes outside the plan dir, e.g. the session scratchpad):
    python3 ${CLAUDE_PLUGIN_ROOT}/scripts/plan_migrate.py --plan backend --dry-run --record /tmp/be.json
    python3 ${CLAUDE_PLUGIN_ROOT}/scripts/plan_migrate.py --plan backend --record /tmp/be.json
    python3 ${CLAUDE_PLUGIN_ROOT}/scripts/plan_migrate.py --plan backend --root /path/to/consumer --dry-run

Parts run in the order bugs, stories, epics, json (default: all). The md parts rewrite the
header and H1, move odd header lines to `## Notes (from header)`, append JSON prose the md
lacks, and append missing required sections (body None) to non-terminal docs only; existing
sections are never restructured. The epics part generates a missing epic file. The json
part writes the index and REFUSES (exit 2) to drop a prose key the md does not carry yet, or
to write an index that does not validate against plan.schema.json. A story or bug entry with no
md file gets one generated from plan.json (listed under USER DECISIONS).

The header region is what plan_lint.header() reads (H1 to the first `## `), so both tools
judge the same lines; after rendering, every doc must show exactly one Status line there.
A JSON prose key counts as carried when the md has a NON-EMPTY section under a matching
heading; different wording under that heading is treated as carried on purpose (the md is
the source of truth, the JSON prose is an older summary, git history keeps it).

The apply follows the bulk-migration rule (the `plan-docs` skill): `--dry-run --record F`
writes every item it would write (path, sha256 before and after) and the USER DECISIONS to F;
the apply (`--record F`, no --dry-run) recomputes and refuses (exit 1) unless the plan dir is
clean (git status --porcelain) and every item, hash and decision is the one recorded.
Nothing is written on --dry-run or on exit 1/2; a file is written only when its text
changes, so a second run reports TOTAL changes: 0.
"""

from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import re
import subprocess
import sys
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import plan_lint  # noqa: E402  (one copy of the vocabularies, first_token and header)
from devbrain_config import TEMPLATES_DIR, ConfigError, add_root_args, plan_dirs, resolve  # noqa: E402

SCHEMA = TEMPLATES_DIR / "plan.schema.json"
# The component vocabulary is the schema's; the plan names are the consumer's (Migration.plans).
COMPONENTS = tuple(json.loads(SCHEMA.read_text(encoding="utf-8"))["$defs"]["component"]["enum"])
STATUS = {"story": plan_lint.STORY_VOCAB, "bug": plan_lint.BUG_VOCAB}
STATUS["epic"] = STATUS["story"]
# STORY_TEMPLATE.md / BUG_TEMPLATE.md section A.
LEGACY = {
    "story": {"Active": "In Progress", "To Do": "Planned", "Ready": "Planned",
              "Review": "In Progress", "Killed": "Removed", "Cancelled": "Removed",
              "Deprecated": "Superseded"},
    "bug": {"Done": "Fixed", "Active": "In Progress", "To Do": "Open", "Draft": "Open",
            "Resolved": "Fixed", "Released": "Fixed", "Parked": "Deferred",
            "Reclassified": "Superseded", "Triaged": "Documented", "Reverted": "Open"},
}
LEGACY["epic"] = LEGACY["story"]
TERMINAL = {"story": {"Done", "Deferred", "Superseded", "Removed"},
            "bug": {"Fixed", "Documented", "Deferred", "Superseded", "Wontfix"}}
INDEX = {
    "story": ["id", "title", "component", "status", "priority", "storyPoints", "dependencies", "file"],
    "epic": ["id", "title", "component", "status", "priority", "file", "stories"],
    "bug": ["id", "title", "component", "status", "priority", "effort", "created", "file"],
}
HEADER = {
    "story": ["Type", "Component", "Priority", "Effort", "Status", "Depends on", "Related"],
    "bug": ["Status", "Priority", "Effort", "Component", "Found", "Related"],
    "epic": ["Component", "Priority", "Status", "Depends on"],
}
REQUIRED = {  # heading -> ALIASES key that proves it is there
    "story": {"Goal": "goal", "Acceptance Criteria": "acceptanceCriteria", "Non-goals / Stop Conditions": "nonGoals",
              "Files Likely Touched": "filesLikelyTouched", "Notes": "notes", "Change Log": "changeLog"},
    "bug": {"Symptom": "symptom", "Root cause": "rootcause", "Fix": "fix", "Verification": "verification",
            "Change Log": "changeLog"},
}
DIRS = {"story": "stories", "bug": "bugs", "epic": "epics"}
ID_RE = {"story": r"story-\d+-\d+[a-z]?", "bug": r"bug-\d+", "epic": r"epic-\d+"}
# Placeholder or near-constant keys: a one-word value (`Owner: Developer`, `Risk: Low`) is dropped
# (git history keeps it); a longer value (`Risk Level: High (deletes user data)`) is kept in Notes.
DROP_HEADER = {"owner", "lane", "userrole", "gitbranch", "branch", "targetversion", "epic",
               "storypoints", "color", "releasedate", "risklevel", "risk"}
SOFT_DROP_JSON = {"owner", "lane", "userRole", "gitBranch", "targetVersion", "color", "releaseDate", "riskLevel"}
DROP_JSON = {"storyPoints", "effort", "effortEstimate", "dependsOn", "created", "component", "file"}
ID_KEYS = {"relatedStories", "relatedBugs", "relatedBug", "supersededBy", "epic", "dependencies"}
FOUND = ("found", "reported", "date", "discovered", "filed")
# A `Key: value` line after the header's first run is still a header line when its key is one of these.
KNOWN = {"status", "priority", "component", "effort", "type", "dependson", "dependencies", "related",
         "relatedstories", "relatedbugs", "severity"} | DROP_HEADER | set(FOUND)
# `**Key:** value` or `**Key**: value` (not a list item, not a bold sentence such as `**RULES: x.**`).
BOLD_KEY = re.compile(r"^[ \t]*\*\*[A-Z][^*\n]{0,40}?(?::\*\*|\*\*:)")
# A line that starts a Markdown block never continues a wrapped header value.
BLOCK = re.compile(r"^[ \t]*(?:#|>|\||[-*+][ \t]|\d+[.)][ \t]|```|~~~|<)")
GOAL = {"goal", "goals", "objective", "summary", "overview", "description", "problem", "problemstatement",
        "context", "background"}
# A JSON prose key is carried by the md when a heading, header key or moved header line
# normalises to one of its aliases.
ALIASES = {
    "goal": GOAL, "description": GOAL,
    "symptom": {"symptom", "symptoms", "description", "summary", "problem", "overview", "context", "issue"},
    "acceptanceCriteria": {"acceptancecriteria", "definitionofdone", "successcriteria"},
    "nonGoals": {"nongoals", "nongoalsstopconditions", "outofscope", "stopconditions"},
    "filesLikelyTouched": {"fileslikelytouched", "files", "affectedfiles", "filestouched", "fileschanged"},
    "changeLog": {"changelog", "history"},
    "successMetrics": {"successmetrics", "successcriteria"},
    "notes": {"notes", "notesfromplanjson"},
    "externalLinks": {"externallinks", "links", "references", "relateddocuments"},
    "verificationPlan": {"verificationplan", "verification", "testplan", "testing"},
    "rollbackPlan": {"rollbackplan", "rollback"},
    "plan": {"plan", "implementationplan"},
    "rootcause": {"rootcause", "cause", "rootcauseanalysis"},
    "fix": {"fix", "solution", "proposedfix", "fixapplied", "resolution", "fixplan"},
    "verification": {"verification", "fixture", "testing", "verificationplan"},
}
# A required heading is also present under these variant headings: no empty placeholder is added
# next to `## Fix (proposed)`, `## Report` or `## Acceptance criteria (sketch ...)` (#1895/#1896 review).
# Used only for the placeholder check, so what counts as carried JSON prose is unchanged.
VARIANTS = {"fix": {"fixproposed", "fixspecced", "suggestedfix"}, "symptom": {"report", "whathappened"}}
VARIANT_PREFIX = {"acceptanceCriteria": "acceptancecriteria"}


def has_section(alias: str, keys: set[str]) -> bool:
    if ALIASES[alias] & keys or VARIANTS.get(alias, set()) & keys:
        return True
    if alias == "notes":
        return any(k.startswith("notes") for k in keys)
    prefix = VARIANT_PREFIX.get(alias)
    return bool(prefix) and any(k.startswith(prefix) for k in keys)


SECTION = {  # JSON key -> heading appended when the md lacks it; others go to Notes (from plan.json)
    "story": {"goal": "Goal", "description": "Goal", "acceptanceCriteria": "Acceptance Criteria",
              "nonGoals": "Non-goals / Stop Conditions", "filesLikelyTouched": "Files Likely Touched",
              "changeLog": "Change Log"},
    "bug": {"description": "Symptom", "filesLikelyTouched": "Affected files", "changeLog": "Change Log"},
    "epic": {"goal": "Goal", "description": "Goal", "successMetrics": "Success Metrics"},
}
KV = re.compile(r"^[ \t]*(?:-[ \t]*)?\*{0,2}([A-Z][A-Za-z /()&-]{0,40}?)[ \t]*(?::\*\*|\*\*:|:)[ \t]*(.*?)[ \t]*$")
HOURS = re.compile(r"(\d+(?:\.\d+)?)(?:\s*-\s*(\d+(?:\.\d+)?))?\s*(h|hrs?|hours?|m|mins?|minutes?|d|days?)\b", re.I)
IDS = re.compile(r"\b(story-\d+-\d+[a-z]?|bug-\d+|epic-\d+)\b")
DATE = re.compile(r"\b(\d{4}-\d{2}-\d{2})\b")


def norm(text: str) -> str:
    return re.sub(r"[^a-z0-9]", "", str(text).lower())

def one_word(value: object) -> bool:
    return isinstance(value, str) and bool(re.fullmatch(r"\S*", value.strip().strip("*")))

def empty(value: object) -> bool:
    return value in (None, "", [], {}) or (isinstance(value, str) and norm(value) in ("none", "na", "tbd"))

def hours_size(text: object) -> str | None:
    """Hours to a size: <=1h XS, <=4h S, <=8h M, else L; a range takes its upper bound."""
    m = HOURS.search(str(text))
    if not m:
        return None
    n, unit = float(m.group(2) or m.group(1)), m.group(3).lower()
    hours = n / 60 if unit.startswith("m") else n * 8 if unit.startswith("d") else n
    return "XS" if hours <= 1 else "S" if hours <= 4 else "M" if hours <= 8 else "L"

def size(value: object, allow_xl: bool) -> str | None:
    m = re.fullmatch(r"(XS|S|M|L|XL)(?:\s*-\s*(XS|S|M|L|XL))?", str(value or "").strip().upper())
    found = (m.group(2) or m.group(1)) if m else hours_size(value) if value else None
    return "L" if found == "XL" and not allow_xl else found

def token(raw: str, kind: str) -> tuple[str | None, str]:
    """(canonical status token or None, free text after it); legacy tokens are mapped."""
    vocab = set(STATUS[kind]) | set(LEGACY[kind])
    value = raw.strip().lstrip("*").lstrip()  # keep a closing `**` that belongs to the free text
    word = plan_lint.first_token(value, vocab)
    return (LEGACY[kind].get(word, word), value[len(word):]) if word in vocab else (None, raw)

def unpad(ident: object) -> str:
    return re.sub(r"^bug-0*(?=\d)", "bug-", str(ident))  # str(): a plan.json id may be a number

def as_list(value: object) -> list:
    return [] if value is None else value if isinstance(value, list) else [value]

def prio(value: object) -> str | None:
    m = re.match(r"\s*(P[0-3])\b", str(value or "").upper())
    return m.group(1) if m else None

def first_word(value: object) -> str | None:
    m = re.match(r"\W*([a-z]+)", str(value or "").lower())
    return m.group(1) if m and m.group(1) in COMPONENTS else None

def render_value(value: object) -> str:
    if isinstance(value, list):
        return "\n".join("- " + (x if isinstance(x, str) else json.dumps(x)) for x in value)
    if isinstance(value, dict):
        return "\n".join(f"- {k}: {v}" for k, v in value.items())
    return str(value).strip()

def parse(text: str) -> tuple[list[str], int, list[tuple[str, str]], list[int], int]:
    """(lines, H1 index or -1, header pairs, indexes of the header lines, index of the first `## `).
    The region is plan_lint.header_block(): H1 to the first `## ` (plan_lint reads its first 4000
    characters for Status; the rewritten header sits at the top, inside them). Its first run of
    `Key: value` lines (plain, `**Key:**`, `- **Key**:`, `> **Key**:`) is the header; after that
    run a `**Key:**` or blockquoted pair, a pair whose key is in KNOWN, or any pair right after
    a header line is a header line too (never one with an empty value: that is a label). A line right after a header line that is no pair, starts
    no Markdown block and is indented or starts lowercase continues its value (a wrap); a line
    such as `⚠ Payments path ...` stays body text. `A: x | B: y` gives two pairs. Other lines stay as body text."""
    lines = text.split("\n")
    h1 = next((i for i, line in enumerate(lines) if line.startswith("# ")), -1)
    end = max(plan_lint.header_block(text).count("\n"), h1 + 1)
    pairs: list[tuple[str, str]] = []
    used: list[int] = []
    run: bool | None = None  # None before the first pair, True in the first run, False after it
    prev = fence = False
    for k in range(h1 + 1, end):
        line = lines[k]
        bare = re.sub(r"^[ \t]*>[ \t]?", "", line)
        if re.match(r"[ \t]*(?:```|~~~)", line) or fence:  # never read a pair inside a fence
            fence = fence != bool(re.match(r"[ \t]*(?:```|~~~)", line))
            prev, run = False, False
            continue
        if not line.strip():
            prev, run = False, (False if run else run)
            continue
        m = KV.match(bare)
        quoted_pair = bare != line and not re.match(r"[-*+][ \t]", bare.lstrip())  # `> - x: y` is a body bullet
        later = m and m.group(2).strip() and (prev or quoted_pair or BOLD_KEY.match(bare) or norm(m.group(1)) in KNOWN)
        if m and (run is not False or later):  # after the first run a label with no value is body text
            value = re.sub(r"^\*\*(.+?)\*\*", r"\1", m.group(2))  # `**Fixed** (date)` -> `Fixed (date)`
            parts = value.split(" | ")
            pairs.append((m.group(1).strip(), parts[0]))
            for part in parts[1:]:
                sub = re.match(r"^([A-Z][A-Za-z ]{0,30}):\s*(.*)$", part)
                if sub:
                    pairs.append((sub.group(1), sub.group(2)))
                else:
                    pairs[-1] = (pairs[-1][0], pairs[-1][1] + " | " + part)
            used.append(k)
            prev, run = True, (True if run is None else run)
        elif prev and (line[:1] in " \t" or re.match(r"[a-z(\"'`]", bare.lstrip())) and not BLOCK.match(bare):
            pairs[-1] = (pairs[-1][0], (pairs[-1][1] + " " + bare.strip()).strip())
            used.append(k)
        else:
            prev, run = False, False
    return lines, h1, pairs, used, end

def sections(text: str) -> dict[str, str]:
    """Normalised ## / ### heading -> its body (up to the next heading of the same or a higher level)."""
    lines = text.split("\n")
    heads = [(i, len(m.group(1)), norm(m.group(2))) for i, line in enumerate(lines)
             if (m := re.match(r"^(#{1,6})[ \t]+(.+?)[ \t]*$", line))]
    out: dict[str, str] = {}
    for n, (i, level, name) in enumerate(heads):
        if level not in (2, 3):
            continue
        j = next((h for h, lv, _ in heads[n + 1:] if lv <= level), len(lines))
        out[name] = (out.get(name, "") + "\n" + "\n".join(lines[i + 1:j])).strip()
    return out

def present(text: str, filled: bool = True) -> set[str]:
    """Normalised names the md already carries: ## and ### headings, header keys, moved lines.
    filled=True counts a heading or header key only when its body or value is not empty or None."""
    keys = {k for k, body in sections(text).items() if not (filled and empty(body))}
    keys |= {norm(k) for k, v in parse(text)[2] if not (filled and empty(v))}
    m = re.search(r"^## Notes \(from header\)\n(.*?)(?=^## |\Z)", text, re.M | re.S)
    if m:
        keys |= {norm(k) for k in re.findall(r"^- ([^:\n]{1,40}):", m.group(1), re.M)}
    return keys

def carried(kind: str, key: str, value: object, text: str, keys: set[str]) -> bool:
    """True when dropping this JSON key loses nothing the md does not already hold."""
    if key in DROP_JSON or key in INDEX[kind] or empty(value) or (key in SOFT_DROP_JSON and one_word(value)):
        return True
    if key == "type":
        return kind == "bug" or "type" in keys
    if key in ID_KEYS:  # every item is in the md verbatim or by all of its ids
        have = {unpad(i) for i in IDS.findall(text)}
        return all(str(x) in text or (IDS.findall(str(x)) and {unpad(i) for i in IDS.findall(str(x))} <= have)
                   for x in as_list(value) if not empty(x))
    if ALIASES.get("symptom" if (kind, key) == ("bug", "description") else key, {norm(key)}) & keys:
        return True
    body = render_value(value)
    return len(body) >= 20 and body[:80] in text

def add(text: str, heading: str, body: str) -> str:
    marker = f"\n## {heading}\n"
    if heading == "Notes (from header)" and marker in text:
        i = text.index(marker) + len(marker) + 1
        return text[:i] + body.rstrip("\n") + "\n" + text[i:]
    return text.rstrip("\n") + f"\n\n## {heading}\n\n{body.rstrip()}\n"

def h1_title(kind: str, line: str, title: str) -> str:
    pat = {"story": r"#\s+story[- ]\d+[-.]\d+[a-z]?\b", "bug": r"#\s+bug[- ]0*\d+\b", "epic": r"#\s+epic[- ]\d+\b"}
    m = re.match(pat[kind], line, re.I)
    if not m:
        return line[2:].strip() or title
    rest = line[m.end():]
    if re.fullmatch(r"-[a-z0-9-]*", rest.strip()):
        return title  # `# bug-001-slug`: no title in the H1
    rest = re.sub(r"^\s*\((?:" + "|".join(map(re.escape, COMPONENTS)) + r")\)", "", rest)
    return rest.strip().lstrip(":—–-").strip() or title


def validate(value: object, schema: dict, root: dict, path: str = "$") -> list[str]:
    """Violations of the JSON Schema subset plan.schema.json uses (type, required, enum, pattern,
    properties, additionalProperties, items, $ref, minLength). A pattern must match the WHOLE value with
    ASCII classes: re.search would let `$` match before a trailing newline and \\d match any
    Unicode digit (#1876 review)."""
    if "$ref" in schema:
        return validate(value, root["$defs"][schema["$ref"].split("/")[-1]], root, path)
    kind = {"object": dict, "array": list, "string": str}.get(schema.get("type", ""))
    if kind and not isinstance(value, kind):
        return [f"{path}: expected {schema['type']}, got {type(value).__name__}"]
    errors = []
    if "enum" in schema and value not in schema["enum"]:
        errors.append(f"{path}: {value!r} not in {schema['enum']}")
    if "minLength" in schema and len(value) < schema["minLength"]:
        errors.append(f"{path}: {value!r} is shorter than {schema['minLength']}")
    if "pattern" in schema and not re.fullmatch(schema["pattern"], value, re.ASCII):
        errors.append(f"{path}: {value!r} does not match {schema['pattern']}")
    if isinstance(value, dict):
        errors += [f"{path}: missing {key}" for key in schema.get("required", []) if key not in value]
        props = schema.get("properties", {})
        for key, item in value.items():
            if key in props:
                errors += validate(item, props[key], root, f"{path}.{key}")
            elif schema.get("additionalProperties") is False:
                errors.append(f"{path}: extra key {key}")
    if isinstance(value, list) and "items" in schema:
        for i, item in enumerate(value):
            errors += validate(item, schema["items"], root, f"{path}[{i}]")
    return errors

def digest(text: str | None) -> str | None:
    return None if text is None else hashlib.sha256(text.encode("utf-8")).hexdigest()


class Migration:
    def __init__(self, repo: Path, plan: str, data: dict, overrides: dict[str, str] | None = None,
                 dirs: dict[str, Path] | None = None) -> None:
        """`dirs`: component -> plan dir relative to `repo` (devbrain_config.plan_dirs); `plan` is one of them."""
        self.repo, self.plan, self.data = repo, plan, data
        self.dirs = dict(dirs) if dirs else {plan: Path(plan)}
        self.plans = tuple(self.dirs)  # the names a qualified dependency `<plan>/<id>` may carry
        self.rel = self.dirs[plan]
        self.root = repo / self.rel
        self.changed: Counter[str] = Counter()
        self.decisions: list[str] = []  # listed for the user; never block
        self.bad: list[str] = []  # block the whole run (exit 2)
        self.writes: dict[Path, str] = {}
        self.overrides = overrides or {}  # id -> status, from --status-override (a user ruling)
        self.norm: dict[int, dict] = {}
        self.files = {kind: self.index_files(kind) for kind in DIRS}
        run = subprocess.run(["git", "-C", str(repo), "-c", "core.quotepath=off", "log", "--no-renames",
                              "--format=%x00%as", "--name-only", "--", str(self.rel / "bugs")], capture_output=True, text=True)
        if run.returncode:
            self.bad.append(f"git log failed ({run.returncode}); bug dates cannot be read")
        log = run.stdout
        self.dates: dict[str, str] = {}
        current = ""
        for line in log.splitlines():  # newest first: the oldest commit touching a path wins (not
            # --diff-filter=A: history simplification hides bug-054's add)
            if line.startswith("\0"):
                current = line[1:]
            elif line.strip():
                self.dates[line.strip()] = current

    def index_files(self, kind: str) -> dict[str, list[Path]]:
        out: dict[str, list[Path]] = {}
        folder = self.root / DIRS[kind]
        for path in sorted(folder.glob("*.md")) if folder.is_dir() else []:
            m = re.match(rf"^({ID_RE[kind]})(?:-|\.md$)", path.name)
            if m and path.is_symlink():  # never read or write through a link (#1877 re-review)
                self.bad.append(f"{path.relative_to(self.root)}: is a symlink")
            elif m:
                out.setdefault(unpad(m.group(1)), []).append(path)
        return out

    def text(self, path: Path | None) -> str:
        if path in self.writes:
            return self.writes[path]
        return path.read_text(encoding="utf-8") if path and path.is_file() else ""

    def path(self, kind: str, raw: dict, ident: str) -> Path | None:
        """The entry's md. Its id and `file` must have the plan's shapes, so no value can point outside
        the plan dir (#1877 security review: `../` in a file or an id)."""
        if not re.fullmatch(r"bug-\d+" if kind == "bug" else ID_RE[kind], str(raw.get("id", "")), re.ASCII):
            self.bad.append(f"{raw.get('id')!r}: not a {kind} id")
            return None
        own = re.fullmatch(rf"{DIRS[kind]}/({ID_RE[kind]})(?:-[a-z0-9.-]+)?\.md", str(raw.get("file", "")), re.ASCII)
        good = own and ".." not in str(raw["file"]) and unpad(own.group(1)) == ident
        if raw.get("file") and not good:  # never joined to the plan dir; the id lookup decides
            self.decisions.append(f"{ident}: file {raw['file']!r} is not {DIRS[kind]}/{ident}-<slug>.md; "
                                  "ignored, found by id")
        elif raw.get("file") and (self.root / raw["file"]).is_file():
            return self.root / raw["file"]
        found = self.files[kind].get(ident, [])
        if len(found) > 1:
            self.bad.append(f"{ident}: {len(found)} {kind} files match; keep one (plan_lint duplicate_file)")
        return found[0] if len(found) == 1 else None

    def gen_file(self, kind: str, raw: dict, ident: str) -> str:
        """The file a missing doc is generated at: the entry's own `file` when it has the right shape."""
        if re.fullmatch(rf"{DIRS[kind]}/{re.escape(ident)}-[a-z0-9-]+\.md", str(raw.get("file", "")), re.ASCII):
            return raw["file"]
        slug = "-".join(re.findall(r"[a-z0-9]+", str(raw.get("title", "")).lower()))[:60].strip("-")
        return f"{DIRS[kind]}/{ident}-{slug or kind}.md"

    def file_of(self, kind: str, raw: dict, ident: str, path: Path | None) -> str:
        if path:
            return path.relative_to(self.root).as_posix()
        gen = self.gen_file(kind, raw, ident)
        self.decisions.append(f"{ident}: no {kind} md file; generated {gen} from plan.json")
        return gen

    def header(self, path: Path | None) -> dict[str, str]:
        """Old header lines by normalised key; the first of a repeated key wins."""
        return {norm(k): v for k, v in reversed(parse(self.text(path))[2])} if path else {}

    def status(self, kind: str, ident: str, raw: str) -> str | None:
        if ident in self.overrides:  # a user ruling decides; the doc and the index both get it
            want = self.overrides[ident]
            if want not in STATUS[kind]:
                self.bad.append(f"--status-override {ident}={want}: not a {kind} status ({', '.join(sorted(STATUS[kind]))})")
            return want
        tok, _ = token(raw.strip(), kind)
        if tok is None:
            self.bad.append(f"{ident}: {kind} status {raw!r} has no mapping")
        elif kind == "bug" and raw.strip().lower().startswith("reverted"):
            self.decisions.append(f"{ident}: status Reverted -> Open; add a Change Log line")
        return tok

    def priority(self, ident: str, value: object) -> str:
        if prio(value) is None:
            self.decisions.append(f"{ident}: priority {value!r} -> P2")
        return prio(value) or "P2"

    def deps(self, ident: str, raw: list, ids: set[str]) -> list[str]:
        out: list[str] = []
        names = "|".join(map(re.escape, self.plans))
        for item in raw:
            m = re.fullmatch(rf"(?:({names})/)?(story-\d+-\d+[a-z]?|bug-\d+)(?:\s*\(({names})\))?",
                             str(item).strip())
            dep = str(item)
            if not m:
                self.decisions.append(f"{ident}: dependency {dep!r} is not an id (md only, left out of the index)")
            else:
                comp, dep = m.group(1) or m.group(3), unpad(m.group(2))
                if comp and comp != self.plan:
                    dep = f"{comp}/{dep}"
                elif dep not in ids:
                    self.decisions.append(f"{ident}: dependency {dep} is not in the {self.plan} plan (kept)")
            if dep not in out:
                out.append(dep)
        return out

    def normalise(self) -> None:
        epics, bugs = self.data.get("epics", []), self.data.get("bugs", [])
        ids = {str(s.get("id")) for e in epics for s in e.get("stories", [])}
        ids |= {unpad(b.get("id", "")) for b in bugs}
        for e in epics:
            for s in e.get("stories", []):
                ident = str(s.get("id", ""))
                path = self.path("story", s, ident)
                h = self.header(path)
                sp = next((x for x in (size(s.get(k), True) for k in ("storyPoints", "effort", "effortEstimate")) if x), None)
                sp = sp or size(h.get("storypoints"), True) or size(h.get("effort"), True)
                if sp is None:
                    self.decisions.append(f"{ident}: no size anywhere -> M")
                deps = self.deps(ident, as_list(s.get("dependencies")) + as_list(s.get("dependsOn")), ids)
                md_deps = {unpad(i) for i in IDS.findall(h.get("dependson", "") + " " + h.get("dependencies", ""))
                           if not i.startswith("epic-")}
                md_only = sorted(md_deps - {unpad(d.split("/")[-1]) for d in deps} - {ident})
                if md_only:
                    st = token(s.get("status") or "", "story")[0]
                    if st in TERMINAL["story"]:  # a closed story's edges never gate /find-next
                        self.changed["story.md-only dependencies (closed story, left)"] += 1
                    else:
                        self.decisions.append(f"{ident}: md Depends on names {', '.join(md_only)}; the index "
                                              "does not (index kept; add them to plan.json if they gate it)")
                self.norm[id(s)] = {
                    "id": ident, "title": s.get("title", ""), "component": first_word(h.get("component")) or self.plan,
                    "status": self.status("story", ident, s.get("status") or ""), "priority": self.priority(ident, s.get("priority")),
                    "storyPoints": sp or "M", "dependencies": deps,
                    "file": self.file_of("story", s, ident, path), "_path": path,
                }
            self.norm[id(e)] = self.epic(e)
        for b in bugs:
            self.norm[id(b)] = self.bug(b)
        # One entry per id and one doc per entry, generated docs included: a duplicate would let
        # the last write win silently and drop the other entry's prose (#1877 final review).
        seen: dict[tuple[str, str], int] = {}
        owners: dict[str, str] = {}
        for raw_id, n in self.norm.items():
            kind = "story" if "storyPoints" in n else "epic" if "_deps" in n else "bug"
            if (kind, n["id"]) in seen:
                self.bad.append(f"{n['id']}: duplicate {kind} id (after unpadding); keep one entry")
            seen[(kind, n["id"])] = raw_id
            if n.get("file"):
                if n["file"] in owners:
                    self.bad.append(f"{n['id']} and {owners[n['file']]} resolve to the same file {n['file']}")
                owners.setdefault(n["file"], n["id"])

    def epic(self, e: dict) -> dict:
        ident = str(e.get("id", ""))
        path = self.path("epic", e, ident)
        h = self.header(path)
        stories = [self.norm[id(s)] for s in e.get("stories", [])]
        if (e.get("status") or "").strip():
            st = self.status("epic", ident, e["status"])
        else:
            states = {s["status"] for s in stories}
            closed = states & TERMINAL["story"]
            if stories and states <= TERMINAL["story"]:
                st = "Done" if "Done" in states else "Removed" if states <= {"Removed", "Superseded"} else "Deferred"
            elif "In Progress" in states or "Done" in closed:  # some shipped, some not: started
                st = "In Progress"
            else:
                st = "Planned"
            self.decisions.append(f"{ident}: no status; derived {st} from its stories")
        pr = prio(e.get("priority")) or prio(h.get("priority"))
        if pr is None:
            pr = min((s["priority"] for s in stories), default="P2")
            self.decisions.append(f"{ident}: no priority; {pr} from its stories")
        slug = "-".join(re.findall(r"[a-z0-9]+", str(e.get("title", "")).lower()))[:60].strip("-")
        return {
            "id": ident, "title": e.get("title", ""), "status": st, "priority": pr,
            "component": first_word(h.get("component")) or ("root" if any(s["component"] == "root" for s in stories) else self.plan),
            "file": path.relative_to(self.root).as_posix() if path else f"epics/{ident}-{slug or 'epic'}.md", "_path": path,
            "dependencies": [], "_deps": [str(x) for x in as_list(e.get("dependencies"))],
        }

    def bug(self, b: dict) -> dict:
        ident = unpad(str(b.get("id", "")))
        path = self.path("bug", b, ident)
        h = self.header(path)
        effort = next((x for x in (size(b.get(k), False) for k in ("effort", "storyPoints", "effortEstimate")) if x), None)
        effort = effort or size(h.get("effort"), False)
        if effort is None:
            self.decisions.append(f"{ident}: unsized -> S")
        comp = first_word(b.get("component"))
        if b.get("component") and comp is None:
            self.decisions.append(f"{ident}: component {b['component']!r} -> {self.plan}")
        elif comp and comp != self.plan:
            self.decisions.append(f"{ident}: component {comp} kept in the {self.plan} plan")
        created = b.get("created") if DATE.fullmatch(str(b.get("created"))) else None
        created = created or next((m.group(1) for k in FOUND if (m := DATE.search(h.get(k, "")))), None)
        if path and not created:
            created = self.dates.get(path.relative_to(self.repo).as_posix())
        if not created:
            created = datetime.date.today().isoformat()
            self.decisions.append(f"{ident}: no date found; created = {created}")
        return {
            "id": ident, "title": b.get("title", ""), "component": comp or self.plan,
            "status": self.status("bug", ident, b.get("status") or ""), "priority": self.priority(ident, b.get("priority")),
            "effort": effort or "S", "created": created,
            "file": self.file_of("bug", b, ident, path), "_path": path,
        }

    def docs(self, kind: str) -> None:
        epics = self.data.get("epics", [])
        if kind == "epic":
            entries = epics
        elif kind == "story":
            entries = [s for e in epics for s in e.get("stories", [])]
        else:
            entries = self.data.get("bugs", [])
        for raw in entries:
            n = self.norm[id(raw)]
            path = n["_path"]
            if path is None:
                path = self.root / n["file"]
                today = datetime.date.today().isoformat()
                self.writes[path] = self.epic_text(raw, n) if kind == "epic" else (
                    f"# {n['id']}: {n['title']}\n\n## Change Log\n- {today}: Generated from plan.json by "
                    "dev-brain plan_migrate.py; the entry had no md file.\n")
                self.changed[f"md.{kind}.generated"] += 1
            new = self.render(kind, raw, n, self.text(path))
            count = len(list(plan_lint.STATUS_RE.finditer(plan_lint.header(new))))
            if count != 1:
                self.bad.append(f"{n['id']}: the migrated header of {n['file']} shows {count} Status lines")
            if new != (path.read_text(encoding="utf-8") if path.is_file() else None):
                self.writes[path] = new
                self.changed[f"md.{kind}.written"] += 1

    def epic_text(self, raw: dict, n: dict) -> str:
        rows = []
        for s in raw.get("stories", []):
            sn = self.norm[id(s)]
            cells = [sn["id"], sn["title"], sn["priority"], sn["storyPoints"],
                     ", ".join(sn["dependencies"]) or "None", sn["status"]]
            rows.append("| " + " | ".join(str(c).replace("|", "\\|") for c in cells) + " |")
        goal = "\n\n".join(dict.fromkeys(render_value(raw[k]) for k in ("goal", "description") if not empty(raw.get(k))))
        metrics = render_value(raw["successMetrics"]) if not empty(raw.get("successMetrics")) else "None"
        return "\n".join([
            f"# {n['id']}: {n['title']}", "", "## Goal", "", goal or "None", "", "## Stories", "",
            "| Story | Title | Priority | Size | Depends on | Status |", "|---|---|---|---|---|---|", *rows, "",
            "## Success Metrics", "", metrics, "", "## Change Log",
            f"- {datetime.date.today().isoformat()}: Generated from plan.json by dev-brain plan_migrate.py", "",
        ])

    def field(self, kind: str, key: str, value: str) -> str | None:
        """Which new header line an old header line feeds: a HEADER name, 'notes', or None (dropped)."""
        k = norm(key)
        if empty(value) or norm(value).startswith("autofilled") or (k in DROP_HEADER and one_word(value)):
            return None
        if k == "type":
            return "Type" if kind == "story" else None if norm(value) == "bug" else "notes"
        named = {"status": "Status", "component": "Component", "priority": "Priority", "effort": "Effort"}
        if k in named:
            return named[k]
        if k in ("dependson", "dependencies") and kind != "bug":
            return "Depends on"
        if k in ("related", "relatedstories", "relatedbugs") and kind != "epic":
            return "Related+"
        return "Found" if k in FOUND and kind == "bug" else "notes"

    def render(self, kind: str, raw: dict, n: dict, text: str) -> str:
        lines, h1, pairs, used, end = parse(text)
        got: dict[str, tuple[str, str]] = {}
        moved: list[str] = []
        related: list[str] = []
        for key, value in pairs:
            f = self.field(kind, key, value)
            if f == "Related+":
                related.append(value)
            elif f == "notes" or f in got:
                moved.append(f"- {key}: {value}")
            elif f:
                got[f] = (key, value)

        def keep(f: str, ok: bool, fallback: str) -> str:
            if f not in got:
                return fallback
            if ok:
                return got[f][1]
            moved.append(f"- {got[f][0]}: {got[f][1]}")
            return fallback

        v = {f: got[f][1] for f in got}
        values: dict[str, str] = {}
        if n["id"] in self.overrides:
            values["Status"] = n["status"] or ""
            if "Status" in got and token(v["Status"], kind)[0] != n["status"]:  # once: a rerun finds it done
                moved.append(f"- Status (before the override): {v['Status']}")
                self.decisions.append(f"{n['id']}: status override (user ruling): {n['status']} "
                                      f"(md said {token(v['Status'], kind)[0] or v['Status']})")
        elif "Status" in got:
            tok, rest = token(v["Status"], kind)
            if tok is None:
                self.bad.append(f"{n['id']}: md status {v['Status']!r} has no mapping")
            elif tok != n["status"]:
                self.decisions.append(f"{n['id']}: status drift: plan.json {n['status']}, md {tok} (both kept)")
            values["Status"] = (tok or "") + rest if tok else v["Status"]
        else:
            values["Status"] = n["status"] or ""
        values["Priority"] = keep("Priority", prio(v.get("Priority")) == n["priority"], n["priority"])
        values["Component"] = keep("Component", first_word(v.get("Component")) == n["component"], n["component"])
        if kind != "epic":
            sz = n["storyPoints" if kind == "story" else "effort"]
            fits = bool(re.match(rf"{sz}(?![A-Za-z0-9-])", v.get("Effort", "")))
            values["Effort"] = keep("Effort", fits, sz)
            extra = []
            for key in ("relatedStories", "relatedBugs", "relatedBug", "supersededBy") + (("epic",) if kind == "bug" else ()):
                for item in as_list(raw.get(key)):
                    joined = "; ".join(related + extra)
                    found = IDS.findall(str(item))
                    if not empty(item) and (not found or unpad(found[0]) not in {unpad(i) for i in IDS.findall(joined)}):
                        extra.append(str(item))
            values["Related"] = "; ".join(related + [", ".join(extra)] if extra else related) or "None"
        if kind == "story":
            values["Type"] = v.get("Type") or (raw.get("type") if isinstance(raw.get("type"), str) and raw["type"] else "")
            if not values["Type"]:
                values["Type"] = "feature"
                self.decisions.append(f"{n['id']}: no Type anywhere -> feature")
        if kind != "bug":
            values["Depends on"] = v.get("Depends on") or ", ".join(n["dependencies"] or n.get("_deps", [])) or "None"
            # A dependency that is not an id is left out of the index, so it must reach the md line
            # even when the md already has one (#1877 final review).
            text_deps = [d for d in n.get("dependencies", []) if not IDS.search(d) and d not in values["Depends on"]]
            if text_deps and v.get("Depends on"):
                values["Depends on"] = values["Depends on"].rstrip() + "; " + "; ".join(text_deps)
        else:
            found = v.get("Found")
            values["Found"] = (found if DATE.search(found) else f"{n['created']}, {found}") if found else n["created"]
        head = [f"{f}: {values[f]}" for f in HEADER[kind]]
        old_h1 = lines[h1] if h1 >= 0 else ""
        new_h1 = f"# {n['id']}: {h1_title(kind, old_h1, n['title'])}"
        self.changed[f"md.{kind}.h1"] += new_h1 != old_h1
        self.changed[f"md.{kind}.header"] += head != [lines[k] for k in used]
        kept: list[str] = []  # body text of the header region, blank runs collapsed
        for k in range(h1 + 1, end):
            if k not in used and (lines[k].strip() or (kept and kept[-1].strip())):
                kept.append(lines[k])
        while kept and not kept[-1].strip():
            kept.pop()
        rest = kept + ([""] if kept and lines[end:] else []) + lines[end:]
        while rest and not rest[0].strip() and len(rest) > 1:
            rest = rest[1:]
        out = "\n".join(lines[:max(h1, 0)] + [new_h1, ""] + head + ([""] + rest if rest != [""] else [""]))
        if moved:
            out = add(out, "Notes (from header)", "\n".join(moved))
            self.changed[f"md.{kind}.notes_from_header"] += 1
        keys = present(out)
        sections: dict[str, list[str]] = {}
        notes: list[str] = []
        for key, value in sorted(raw.items(), key=lambda kv: kv[0] != "notes"):
            if carried(kind, key, value, out, keys):
                continue
            self.changed[f"md.{kind}.rescued.{key}"] += 1
            heading = SECTION[kind].get(key)
            if heading:
                sections.setdefault(heading, []).append(render_value(value))
            else:
                title = re.sub(r"([a-z])([A-Z])", r"\1 \2", key)
                notes.append(render_value(value) if key == "notes" else f"### {title[:1].upper() + title[1:]}\n\n{render_value(value)}")
        for heading, bodies in sections.items():
            out = add(out, heading, "\n\n".join(dict.fromkeys(bodies)))
        if notes:
            out = add(out, "Notes (from plan.json)", "\n\n".join(notes))
        if kind in REQUIRED and n["status"] not in TERMINAL[kind]:
            keys = present(out, filled=False)
            for heading, alias in REQUIRED[kind].items():
                if not has_section(alias, keys):
                    out = add(out, heading, "None")
                    self.changed[f"md.{kind}.sections_added"] += 1
        return out

    def entry(self, kind: str, raw: dict) -> dict:
        n = self.norm[id(raw)]
        text = self.text(self.root / n["file"]) if n.get("file") else ""
        keys = present(text)
        for key, value in raw.items():
            if key in INDEX[kind]:
                continue
            if not carried(kind, key, value, text, keys):
                self.bad.append(f"{n['id']}: json part would drop {key!r} but {n.get('file')} does not carry it "
                                f"yet (run the {DIRS[kind]} part first)")
            self.changed[f"{kind}.{key}: dropped"] += 1
        new = {k: n[k] for k in INDEX[kind] if k != "stories" and n.get(k) is not None}
        if kind == "story":  # text that is not an id stays in the md Depends on line only
            names = "|".join(map(re.escape, self.plans))
            new["dependencies"] = [d for d in n["dependencies"] if re.fullmatch(
                rf"(({names})/)?(story-\d+-\d+[a-z]?|bug-[1-9]\d*)", d, re.ASCII)]
        if kind == "epic":
            new["stories"] = [self.entry("story", s) for s in raw.get("stories", [])]
        for k in INDEX[kind]:
            if k != "stories" and raw.get(k) != new.get(k):
                self.changed[f"{kind}.{k}: changed"] += 1
        return new

    def index(self) -> str:
        out = {}
        for key, value in self.data.items():
            kind = {"epics": "epic", "bugs": "bug"}.get(key)
            out[key] = [self.entry(kind, x) for x in value] if kind else value
        schema = json.loads(SCHEMA.read_text(encoding="utf-8"))
        self.bad += [f"index: {e}" for e in validate(out, schema, schema)]
        return json.dumps(out, indent=2, ensure_ascii=True) + "\n"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--plan", required=True, help="a component of plan_sync/board.config.json `plans`")
    parser.add_argument("--dry-run", action="store_true", help="report only; write no plan file")
    parser.add_argument("--record", help="dry run: write the items and decisions here; apply: refuse unless they match")
    parser.add_argument("--part", choices=["all", "bugs", "stories", "epics", "json"], default="all")
    parser.add_argument("--status-override", default="",
                        help="comma-separated id=Status pairs a user ruled on (e.g. epic-1=Done,epic-21=In Progress); "
                             "they set the doc and the index, and must be passed again at the apply")
    add_root_args(parser)
    parser.add_argument("--repo", dest="root", type=Path, help=argparse.SUPPRESS)  # the old name of --root
    args = parser.parse_args(argv)
    try:
        repo, cfg = resolve(args)
    except ConfigError as exc:
        print(f"plan_migrate: {exc}")
        return 2
    dirs = plan_dirs(cfg)
    if args.plan not in dirs:
        print(f"plan_migrate: --plan {args.plan!r} is not a configured plan ({', '.join(dirs)})")
        return 2
    rel = dirs[args.plan]
    if not args.dry_run:
        if not args.record:
            print("plan_migrate: the apply needs --record <file> from a reviewed --dry-run --record <file>")
            return 1
        status = subprocess.run(["git", "-C", str(repo), "status", "--porcelain", "--", str(rel)],
                                capture_output=True, text=True)
        if status.returncode or status.stdout.strip():
            print(f"plan_migrate: {rel} is not clean (staged, unstaged or untracked files, or git failed); "
                  "the apply needs a clean plan dir (commit, or use --dry-run)")
            return 1
    plan_path = repo / rel / "plan.json"
    raw = plan_path.read_text(encoding="utf-8")
    overrides: dict[str, str] = {}
    for pair in filter(None, (x.strip() for x in args.status_override.split(","))):
        ident, sep, value = pair.partition("=")
        if not sep or not re.fullmatch(r"(story-\d+-\d+[a-z]?|bug-\d+|epic-\d+)", ident.strip(), re.ASCII) or not value.strip():
            print(f"plan_migrate: --status-override needs id=Status pairs, got {pair!r}")
            return 2
        overrides[unpad(ident.strip())] = value.strip()
    m = Migration(repo, args.plan, json.loads(raw), overrides, dirs)
    m.normalise()
    known = {n["id"] for n in m.norm.values()}
    m.bad += [f"--status-override: {i} is not in the {args.plan} plan" for i in overrides if i not in known]
    for part in ["bugs", "stories", "epics", "json"] if args.part == "all" else [args.part]:
        if part == "json":
            new = m.index()
            if new != raw:
                m.writes[plan_path] = new
        else:
            m.docs({"bugs": "bug", "stories": "story", "epics": "epic"}[part])
    print(f"plan_migrate --plan {args.plan} --part {args.part}" + (" (dry run: nothing written)" if args.dry_run else ""))
    for key in sorted(m.changed):
        if m.changed[key]:
            name, _, verb = key.partition(": ")
            print(f"  {name}: {m.changed[key]} {verb or 'changed'}")
    print(f"  TOTAL changes: {len(m.writes)} file(s)")
    decisions = list(dict.fromkeys(m.decisions))
    print(f"USER DECISIONS ({len(decisions)})" + "".join(f"\n  - {line}" for line in decisions))
    plan_dir = os.path.realpath(repo / rel)
    for path in m.writes:  # never a write outside the plan dir, through `..` or a symlink
        if ".." in path.parts or os.path.commonpath([plan_dir, os.path.realpath(path)]) != plan_dir:
            m.bad.append(f"{path}: outside {rel}")
    if m.bad:
        print(f"CANNOT MIGRATE ({len(m.bad)}): nothing written" + "".join(f"\n  - {x}" for x in dict.fromkeys(m.bad)))
        return 2
    record = {
        "plan": args.plan, "part": args.part, "decisions": decisions,
        "items": [{"path": path.relative_to(repo).as_posix(),
                   "before": digest(path.read_text(encoding="utf-8") if path.is_file() else None),
                   "after": digest(text)} for path, text in sorted(m.writes.items())],
    }
    if args.dry_run:
        if args.record:
            Path(args.record).write_text(json.dumps(record, indent=2) + "\n", encoding="utf-8")
            print(f"Record: {args.record} ({len(record['items'])} items). Review it, then apply with --record.")
        return 0
    try:
        approved = json.loads(Path(args.record).read_text(encoding="utf-8"))
    except (OSError, ValueError) as err:
        print(f"plan_migrate: cannot read the record {args.record}: {err}")
        return 1
    mismatch = [f"{k}: recorded {approved.get(k)!r}, now {record[k]!r}" for k in ("plan", "part") if approved.get(k) != record[k]]
    if approved.get("decisions") != decisions:
        mismatch.append("USER DECISIONS differ from the record")
    old = {i["path"]: i for i in approved.get("items", [])}
    new = {i["path"]: i for i in record["items"]}
    mismatch += [f"{p}: in the record, not in this run" for p in sorted(set(old) - set(new))]
    mismatch += [f"{p}: in this run, not in the record" for p in sorted(set(new) - set(old))]
    mismatch += [f"{p}: changed since the dry run (before or after hash differs)"
                 for p in sorted(set(old) & set(new)) if old[p] != new[p]]
    if mismatch:
        print(f"REFUSED ({len(mismatch)}): the plan moved since the reviewed dry run; nothing written"
              + "".join(f"\n  - {x}" for x in mismatch))
        return 1
    for path, text in m.writes.items():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
