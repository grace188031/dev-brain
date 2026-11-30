#!/usr/bin/env python3
"""Generate the read-only project board (scrumban view) from the plan.json files (story-58-6).

Columns are derived, never stored: Backlog (Draft, or Planned with unmet dependencies), Ready (the
/find-next set; Open bugs), Implementation (In Progress, no open PR), Testing (In Progress with an
open PR and its CI colour), Blocked, Awaiting exam (Done, Fixed or Documented in no release tag),
Released (Done at the newest release tag). Inputs: the consumer's plan_sync/board.config.json
(devbrain_config.py: `plans`, `wipLimit`, `titleDenyList`, `releaseTagPatterns`, `outputHtml`,
`outputMd`, `ghTimeoutSeconds`), each plan.json (index keys), the md each `file` names,
`gh pr list` (optional) and `git tag -l`. stdlib only.
Usage: python3 ${CLAUDE_PLUGIN_ROOT}/scripts/plan_board.py [--root R] [--config C] [--no-gh] [--hook]
  --hook: PostToolUse JSON on stdin; regenerates only when the tool call wrote a configured
  plan.json or a stories/ or bugs/ md of a plan dir, with the root taken from the call's `cwd`.
"""

from __future__ import annotations

import argparse
import fnmatch
import html
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from datetime import date, datetime, timezone
from pathlib import Path
from typing import Any, Iterable, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
import devbrain_config  # noqa: E402

COLUMNS = ("Backlog", "Ready", "Implementation", "Testing", "Blocked", "Awaiting exam", "Released")
DONE_STORY = {"Done"}
DONE_BUG = {"Fixed", "Documented"}
# A release tag can predate a status migration (an older tag can hold bugs as "Done" that story-56-4
# renamed "Fixed"), so the tag snapshot also accepts BUG_TEMPLATE's legacy done words.
TAG_DONE_BUG = DONE_BUG | {"Done", "Resolved"}
OFF_BOARD = {"Deferred", "Superseded", "Removed", "Wontfix", "Killed", "Cancelled"}
NOT_COUNTED_IN_EPIC = {"Removed", "Superseded"}
PRIORITY = {"P0": 0, "P1": 1, "P2": 2, "P3": 3}
CI_RANK = {"green": 0, "pending": 1, "red": 2}
HOOK_DOC_RE = re.compile(r"^(?:stories|bugs)/[^/]+\.md$")
BRANCH_ID_RE = re.compile(r"(?:^|/)(story-\d+-\d+[a-z]?|bug-[1-9]\d*)(?=-|$)")
CHANGELOG_LINE_RE = re.compile(r"^[ \t]*[-*][ \t]*\**[ \t]*(\d{4}-\d{2}-\d{2})\b(.*)$")
TYPE_LINE_RE = re.compile(r"^(?:Type|Category)[ \t]*:[ \t]*(.*)$", re.M | re.I)
NOTE_NO_GH = "gh unavailable or not signed in: Testing folded into Implementation, no CI colours"
NOTE_NO_TAGS = "no release tags found: Released is empty"



def load_config(path: Path, root: Optional[Path] = None) -> dict[str, Any]:
    """devbrain_config.load_config on one file (defaults filled; `plans` required)."""
    path = Path(path)
    return devbrain_config.load_config(root if root is not None else path.resolve().parents[1], path)


def load_plans(root: Path, cfg: dict[str, Any]) -> list[tuple[str, dict[str, Any], Path]]:
    """(component, plan, plan directory) per configured plan, in config order."""
    out = []
    for entry in cfg["plans"]:
        path = Path(root) / entry["path"]
        out.append((entry["component"], json.loads(path.read_text(encoding="utf-8")), path.parent))
    return out


class DependencyResolver:
    """/dev-brain:find-next's dependency resolution (${CLAUDE_PLUGIN_ROOT}/commands/find-next.md, "# Build done set"
    to "# Check dependencies"), ported line for line; test_plan_board pins the two to the same answer."""

    def __init__(self, plans: Iterable[tuple[str, dict[str, Any], Path]]) -> None:
        plans = list(plans)
        all_stories = {(comp, s["id"]): s for comp, plan, _ in plans
                       for e in plan.get("epics", []) for s in e.get("stories", [])}
        self.done_keys = {key for key, s in all_stories.items() if s.get("status") == "Done"}
        for comp, plan, _ in plans:
            self.done_keys |= {(comp, b["id"]) for b in plan.get("bugs", []) if b.get("status") in DONE_BUG}
        self.done_any = {sid for (_, sid) in self.done_keys}
        self.known_keys = set(all_stories) | {(comp, b["id"]) for comp, plan, _ in plans for b in plan.get("bugs", [])}

    def unmet(self, component: str, deps: Iterable[str]) -> list[str]:
        unmet = []
        for d in deps:
            if "/" in d:
                dep_comp, dep_sid = d.split("/", 1)
                if (dep_comp, dep_sid) not in self.done_keys:
                    unmet.append(d)
            else:
                own = (component, d)
                if (own not in self.done_keys) if own in self.known_keys else (d not in self.done_any):
                    unmet.append(d)
        return unmet


def ci_colour(rollup: Optional[list[dict[str, Any]]]) -> str:
    """red if any check failed, else pending if any has not finished (or none reported), else green."""
    if not rollup:
        return "pending"
    pending = False
    for check in rollup:
        conclusion = str(check.get("conclusion") or "").upper()
        state = str(check.get("state") or "").upper()
        status = str(check.get("status") or "").upper()
        if conclusion in {"FAILURE", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE"} \
                or state in {"FAILURE", "ERROR"}:
            return "red"
        if state:
            pending = pending or state in {"PENDING", "EXPECTED"}
        elif status != "COMPLETED":
            pending = True
    return "pending" if pending else "green"


def parse_prs(prs: list[dict[str, Any]]) -> dict[str, list[dict[str, Any]]]:
    """Story or bug id -> open PRs on a `{type}/{component}/{id}-{slug}` branch."""
    out: dict[str, list[dict[str, Any]]] = {}
    for pr in prs:
        branch = str(pr.get("headRefName") or "")
        m = BRANCH_ID_RE.search(branch)
        if not m:
            continue
        parts = branch.split("/")
        out.setdefault(m.group(1), []).append({
            "number": pr.get("number"),
            "component": parts[1] if len(parts) >= 3 else "",
            "ci": ci_colour(pr.get("statusCheckRollup")),
        })
    return out


def read_gh_prs(root: Path, timeout: float) -> Optional[list[dict[str, Any]]]:
    """Open PRs, or None when gh is missing, not signed in, offline or slow. Never prompts."""
    if shutil.which("gh") is None:
        return None
    env = dict(os.environ, GH_PROMPT_DISABLED="1", GH_NO_UPDATE_NOTIFIER="1")
    try:
        r = subprocess.run(["gh", "pr", "list", "--state", "open", "--limit", "200",
                            "--json", "number,headRefName,statusCheckRollup"],
                           cwd=root, capture_output=True, text=True, timeout=timeout, env=env,
                           stdin=subprocess.DEVNULL)
        data = json.loads(r.stdout) if r.returncode == 0 else None
    except (OSError, subprocess.SubprocessError, ValueError):
        return None
    return data if isinstance(data, list) else None


def _git(root: Path, *args: str) -> Optional[str]:
    try:
        r = subprocess.run(["git", "-C", str(root), *args], capture_output=True, text=True, timeout=10,
                           stdin=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError):
        return None
    return r.stdout if r.returncode == 0 else None


def read_released(root: Path, cfg: dict[str, Any]) -> Optional[frozenset[tuple[str, str]]]:
    """(component, id) of every item done in the plans at the newest tag of each release pattern, read in
    the tag's own vocabulary (bugs: TAG_DONE_BUG, padded ids unpadded); None when there is no git or no tag."""
    patterns = list(cfg.get("releaseTagPatterns") or [])
    if not patterns:
        return None
    listing = _git(root, "tag", "-l", "--sort=-creatordate", *patterns)
    if not listing:
        return None
    tags = [t for t in listing.splitlines() if t.strip()]
    newest = []
    for pattern in patterns:
        hit = next((t for t in tags if fnmatch.fnmatchcase(t, pattern)), None)
        if hit and hit not in newest:
            newest.append(hit)
    if not newest:
        return None
    released: set[tuple[str, str]] = set()
    for tag in newest:
        for entry in cfg["plans"]:
            text = _git(root, "show", f"refs/tags/{tag}:{entry['path']}")
            try:
                plan = json.loads(text) if text else None
            except ValueError:
                plan = None
            if not isinstance(plan, dict):
                continue
            released |= {(entry["component"], s["id"]) for e in plan.get("epics", []) for s in e.get("stories", [])
                         if s.get("status") in DONE_STORY}
            raw_ids = {str(b.get("id")) for b in plan.get("bugs", [])}
            # fail closed: a padded id whose unpadded form also exists in the snapshot is ambiguous
            released |= {(entry["component"], _unpad(b["id"])) for b in plan.get("bugs", [])
                         if b.get("status") in TAG_DONE_BUG
                         and (_unpad(b["id"]) == str(b["id"]) or _unpad(b["id"]) not in raw_ids)}
    return frozenset(released)


def _unpad(bug_id: str) -> str:
    """bug-044 -> bug-44: an older tag holds zero-padded ids, the index is unpadded since story-56-4."""
    m = re.fullmatch(r"bug-0*(\d+)", str(bug_id))
    return f"bug-{int(m.group(1))}" if m else str(bug_id)



def _section(text: str, heading: str) -> str:
    m = re.search(rf"^## {re.escape(heading)}[ \t]*\n(.*?)(?=^## |\Z)", text, re.M | re.S)
    return m.group(1) if m else ""


def read_md(plan_dir: Path, rel: str) -> dict[str, Any]:
    try:
        path = (plan_dir / rel).resolve()
        path.relative_to(plan_dir.resolve())  # a plan entry's `file` never reads outside its plan dir
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError, ValueError):
        return {"log": [], "type": "", "blocked": ""}
    header = text.split("\n## ", 1)[0]
    type_m = TYPE_LINE_RE.search(header)
    log = []
    for line in _section(text, "Change Log").splitlines():
        m = CHANGELOG_LINE_RE.match(line)
        if m:
            try:
                log.append((date.fromisoformat(m.group(1)), m.group(2)))
            except ValueError:
                continue
    blocked = next((ln.strip() for ln in _section(text, "Blocked Reason").splitlines()
                    if ln.strip() and ln.strip() != "None"), "")
    return {"log": log, "type": type_m.group(1).strip() if type_m else "", "blocked": blocked}


_WORDS = {
    "Backlog": r"\b(?:draft|planned|created)\b",
    "Ready": r"\b(?:planned|created|open|filed)\b",
    "Implementation": r"\bin progress\b",
    "Testing": r"\bin progress\b",
    "Blocked": r"\bblocked\b",
    "Awaiting exam": r"\b(?:done|fixed|documented)\b",
    "Released": r"\b(?:done|fixed|documented)\b",
}


def _dates(log: list[tuple[date, str]], pattern: str) -> list[date]:
    rx = re.compile(pattern, re.I)
    return [d for d, rest in log if rx.search(rest)]



def _sort_key(card: dict[str, Any]) -> tuple:
    nums = tuple(int(x) for x in re.findall(r"\d+", card["id"]))
    return (PRIORITY.get(card["priority"], 9), card["kind"] != "story", nums, card["plan"])


def build_board(plans: list[tuple[str, dict[str, Any], Path]], prs: Optional[list[dict[str, Any]]],
                released: Optional[frozenset[tuple[str, str]]], cfg: dict[str, Any], today: date) -> dict[str, Any]:
    deny = re.compile(cfg.get("titleDenyList") or r"(?!x)x", re.I)
    resolver = DependencyResolver(plans)
    pr_map = parse_prs(prs) if prs is not None else {}
    released_set = released or frozenset()
    ids_seen: dict[str, int] = {}
    for _, plan, _ in plans:
        for item in [s for e in plan.get("epics", []) for s in e.get("stories", [])] + plan.get("bugs", []):
            ids_seen[item["id"]] = ids_seen.get(item["id"], 0) + 1

    columns: dict[str, list[dict[str, Any]]] = {c: [] for c in COLUMNS}
    epics, off_board = [], 0

    def epic_name(epic: dict[str, Any]) -> str:
        return f"epic {epic['id']}" if deny.search(epic.get("title", "")) else epic.get("title", "")

    def place(kind: str, item: dict[str, Any], plan_comp: str, plan_dir: Path, epic: Optional[dict[str, Any]]) -> None:
        nonlocal off_board
        status = item.get("status", "")
        if status in OFF_BOARD:
            off_board += 1
            return
        md = read_md(plan_dir, item.get("file", ""))
        card: dict[str, Any] = {
            "kind": kind, "id": item["id"], "title": item.get("title", ""), "plan": plan_comp,
            "component": item.get("component", plan_comp), "priority": item.get("priority", ""),
            "status": status, "epic_id": epic["id"] if epic else "bugs",
            "epic_key": f"{plan_comp}/{epic['id']}" if epic else "bugs",  # epic ids repeat across plans
            "epic_title": epic_name(epic) if epic else "Bugs",
            "ci": "", "prs": [], "days": None, "cycle_days": None, "blocked_reason": "",
        }
        secret = "security" in md["type"].lower() or bool(deny.search(card["title"]))
        done = status in (DONE_STORY if kind == "story" else DONE_BUG)
        if status in ("Draft", "Planned"):
            unmet = resolver.unmet(plan_comp, item.get("dependencies", [])) if status == "Planned" else ["draft"]
            column = "Ready" if not unmet else "Backlog"
        elif status == "Open":
            column = "Ready"
        elif status == "In Progress":
            column = "Implementation"
            hits = pr_map.get(item["id"], [])
            mine = [p for p in hits if p["component"] in (card["component"], plan_comp)]
            hits = mine or (hits if ids_seen.get(item["id"], 0) == 1 else [])
            if hits:
                column = "Testing"
                card["prs"] = sorted(p["number"] for p in hits)
                card["ci"] = max((p["ci"] for p in hits), key=lambda c: CI_RANK[c])
        elif status == "Blocked":
            column = "Blocked"
            reason = md["blocked"][:200]
            # #1950 known limit (a): a blocked bug is unreleased by definition, and its reason can describe
            # the hole as well as its title can, so a bug's reason is always withheld (fail closed).
            withhold = secret or kind == "bug" or deny.search(reason)
            card["blocked_reason"] = "(reason withheld)" if reason and withhold else reason
        elif done:
            column = "Released" if (plan_comp, item["id"]) in released_set else "Awaiting exam"
            starts = _dates(md["log"], _WORDS["Implementation"])
            ends = _dates(md["log"], _WORDS["Released"])
            if starts and ends and max(ends) >= min(starts):
                card["cycle_days"] = (max(ends) - min(starts)).days
        else:
            column = "Backlog"  # an unknown token: plan_lint reports it; the board still shows the card
        if secret and (kind == "bug" or column != "Released"):
            # Redacted once, here, before any renderer. A security story stays redacted until Released, not
            # only while open (batch-2026-11-21 B6): Done on staging can still describe a hole production has.
            card["title"] = f"security {kind} {item['id']}"
        elif kind == "bug" and column != "Released":
            # Fail closed (#1950 review F1): a word list never catches every security bug, and an unreleased
            # bug's title can describe a hole production still has. Titles show once the fix is released.
            card["title"] = f"bug {item['id']}"
        entered = _dates(md["log"], _WORDS[column])
        if entered:
            card["days"] = max(0, (today - max(entered)).days)
        card["column"] = column
        columns[column].append(card)

    for plan_comp, plan, plan_dir in plans:
        for epic in plan.get("epics", []):
            stories = epic.get("stories", [])
            counted = [s for s in stories if s.get("status") not in NOT_COUNTED_IN_EPIC]
            epics.append({"id": epic["id"], "title": epic_name(epic), "plan": plan_comp,
                          "component": epic.get("component", plan_comp),
                          "done": sum(1 for s in counted if s.get("status") in DONE_STORY), "total": len(counted)})
            for s in stories:
                place("story", s, plan_comp, plan_dir, epic)
        for b in plan.get("bugs", []):
            place("bug", b, plan_comp, plan_dir, None)

    for cards in columns.values():
        cards.sort(key=_sort_key)
    notes = []
    if prs is None:
        notes.append(NOTE_NO_GH)
    if released is None:
        notes.append(NOTE_NO_TAGS)
    wip = len(columns["Implementation"]) + len(columns["Testing"])
    limit = int(cfg.get("wipLimit") or 0)
    return {"columns": columns, "epics": epics, "notes": notes, "off_board": off_board,
            "wip_count": wip, "wip_limit": limit, "wip_exceeded": bool(limit) and wip > limit}


def wip_message(board: dict[str, Any]) -> str:
    return f"WIP limit {board['wip_limit']} exceeded: {board['wip_count']} in progress"



CSS = """
:root{--bg:#f6f4ef;--panel:#fffdf8;--ink:#2b2a27;--muted:#6f6a60;--line:#e3ddd0;--accent:#1f7a72;
--red:#b3261e;--amber:#9a6700;--green:#1a7f37;--wipbg:#fde8e6}
@media (prefers-color-scheme: dark){:root{--bg:#1c1b19;--panel:#262522;--ink:#ece8df;--muted:#a39d91;
--line:#3a3833;--accent:#5cc2b8;--red:#f2867d;--amber:#e3b341;--green:#56d364;--wipbg:#3d1f1c}}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);
font:14px/1.4 system-ui,-apple-system,"Segoe UI",sans-serif}
header{padding:16px}h1{margin:0 0 4px;font-size:20px}.gen,.note{color:var(--muted);margin:2px 0}
.wip{background:var(--wipbg);color:var(--red);border:1px solid var(--red);border-radius:6px;padding:8px 12px;
margin:8px 0;font-weight:600}
.filters{display:flex;gap:12px;flex-wrap:wrap;margin-top:8px}select{font:inherit;padding:4px;
background:var(--panel);color:var(--ink);border:1px solid var(--line);border-radius:4px}
.epics{padding:0 16px 8px;display:grid;grid-template-columns:repeat(auto-fill,minmax(260px,1fr));gap:6px}
.epic{background:var(--panel);border:1px solid var(--line);border-radius:6px;padding:6px 8px}
.epic small{color:var(--muted)}.bar{height:6px;background:var(--line);border-radius:3px;overflow:hidden;margin-top:4px}
.bar span{display:block;height:100%;background:var(--accent)}
main{display:flex;gap:10px;padding:0 16px 16px;overflow-x:auto;align-items:flex-start}
.col{flex:0 0 260px;background:var(--panel);border:1px solid var(--line);border-radius:8px;padding:8px}
.col h2{font-size:14px;margin:0 0 8px;display:flex;justify-content:space-between}
.card{border:1px solid var(--line);border-radius:6px;padding:6px 8px;margin-bottom:6px;background:var(--bg)}
.card .id{font-weight:600;font-family:ui-monospace,monospace;font-size:12px}.card .t{margin:2px 0}
.card .m{color:var(--muted);font-size:12px}.ci{font-weight:600}.ci-red{color:var(--red)}
.ci-pending{color:var(--amber)}.ci-green{color:var(--green)}.reason{font-size:12px;color:var(--red)}
details summary{cursor:pointer;color:var(--muted);margin-bottom:6px}[hidden]{display:none!important}
@media (max-width:600px){main{flex-direction:column}.col{flex:1 1 auto;width:100%}}
"""

JS = """(function(){var c=document.getElementById('f-component'),e=document.getElementById('f-epic');
function apply(){var cv=c.value,ev=e.value;document.querySelectorAll('.card').forEach(function(k){
k.hidden=(cv!=='' && k.dataset.component!==cv)||(ev!=='' && k.dataset.epic!==ev);});
document.querySelectorAll('.col').forEach(function(col){
col.querySelector('.n').textContent=col.querySelectorAll('.card:not([hidden])').length;});}
c.addEventListener('change',apply);e.addEventListener('change',apply);})();"""


def _e(text: Any) -> str:
    return html.escape(str(text), quote=True)


def _meta(card: dict[str, Any]) -> list[str]:
    parts = [card["epic_title"] or card["epic_id"], card["priority"], card["component"]]
    parts.append(f"{card['days']}d in column" if card["days"] is not None else "days ?")
    if card["cycle_days"] is not None:
        parts.append(f"cycle {card['cycle_days']}d")
    return parts


def _card_html(card: dict[str, Any]) -> str:
    ci = ""
    if card["prs"]:
        prs = ", ".join(f"#{n}" for n in card["prs"])
        ci = f'<div class="m">PR {_e(prs)} <span class="ci ci-{_e(card["ci"])}">CI {_e(card["ci"])}</span></div>'
    reason = f'<div class="reason">{_e(card["blocked_reason"])}</div>' if card["blocked_reason"] else ""
    return (f'<article class="card" data-component="{_e(card["component"])}" data-epic="{_e(card["epic_key"])}">'
            f'<div class="id">{_e(card["id"])}</div><div class="t">{_e(card["title"])}</div>'
            f'<div class="m">{_e(" · ".join(_meta(card)))}</div>{ci}{reason}</article>')


def render_html(board: dict[str, Any], generated_at: str) -> str:
    cols = board["columns"]
    components = sorted({c["component"] for cards in cols.values() for c in cards})
    epic_opts = [(f'{e["plan"]}/{e["id"]}', e["title"]) for e in board["epics"]]
    out = ['<!doctype html>\n<html lang="en"><head><meta charset="utf-8">',
           '<meta name="viewport" content="width=device-width, initial-scale=1">',
           f"<title>Project board</title><style>{CSS}</style></head><body><header>",
           "<h1>Project board</h1>", f'<p class="gen">generated at {_e(generated_at)} (read-only, generated from plan.json)</p>']
    out += [f'<p class="note">{_e(n)}</p>' for n in board["notes"]]
    if board["wip_exceeded"]:
        out.append(f'<div class="wip">{_e(wip_message(board))}</div>')
    out.append('<div class="filters"><label>Component <select id="f-component"><option value="">all</option>')
    out += [f'<option value="{_e(c)}">{_e(c)}</option>' for c in components]
    out.append('</select></label><label>Epic <select id="f-epic"><option value="">all</option>')
    out += [f'<option value="{_e(i)}">{_e(i)}: {_e(t)}</option>' for i, t in epic_opts]
    out.append('<option value="bugs">bugs</option></select></label></div></header>')

    open_epics = [e for e in board["epics"] if e["total"] and e["done"] < e["total"]]
    out.append('<section class="epics">')
    for e in open_epics:
        pct = int(round(100 * e["done"] / e["total"]))
        out.append(f'<div class="epic"><div>{_e(e["id"])}: {_e(e["title"])}</div>'
                   f'<small>{e["done"]} / {e["total"]} done · {_e(e["plan"])}</small>'
                   f'<div class="bar"><span style="width:{pct}%"></span></div></div>')
    out.append(f'</section><p class="note" style="padding:0 16px">'
               f'{len(board["epics"]) - len(open_epics)} epics complete; {board["off_board"]} items off the board '
               f'(Deferred, Superseded, Removed, Wontfix)</p><main>')
    for name in COLUMNS:
        cards = cols[name]
        body = "".join(_card_html(c) for c in cards)
        if name == "Released" and cards:
            body = f"<details><summary>show {len(cards)} released</summary>{body}</details>"
        out.append(f'<section class="col"><h2>{_e(name)} <span class="n">{len(cards)}</span></h2>{body}</section>')
    out.append(f"</main><script>{JS}</script></body></html>\n")
    return "".join(out)


def _md_cell(text: Any) -> str:
    return re.sub(r"[\r\n]+", " ", str(text)).replace("|", "\\|").replace("[", "\\[").replace("<", "&lt;").replace(">", "&gt;")


def render_md(board: dict[str, Any], generated_at: str) -> str:
    lines = ["# Project board", "",
             f"generated at {generated_at}. Read-only: generated by dev-brain plan_board.py from plan.json; "
             "never edit by hand.", ""]
    lines += [f"> {_md_cell(n)}" for n in board["notes"]]
    if board["wip_exceeded"]:
        lines.append(f"> **{wip_message(board)}**")
    if board["notes"] or board["wip_exceeded"]:
        lines.append("")
    open_epics = [e for e in board["epics"] if e["total"] and e["done"] < e["total"]]
    lines += ["## Epics in progress", "", "| plan | epic | title | done | total |", "|---|---|---|---|---|"]
    lines += ["| " + " | ".join(_md_cell(e[k]) for k in ("plan", "id", "title", "done", "total")) + " |" for e in open_epics]
    lines += ["", f"{len(board['epics']) - len(open_epics)} epics complete; {board['off_board']} items off the board.", ""]
    for name in COLUMNS:
        cards = board["columns"][name]
        lines += [f"## {name} ({len(cards)})", ""]
        if not cards:
            lines += ["None.", ""]
            continue
        lines += ["| id | title | component | epic | priority | days | PR / CI | cycle |",
                  "|---|---|---|---|---|---|---|---|"]
        for c in cards:
            pr = ", ".join(f"#{n}" for n in c["prs"]) + (f" {c['ci']}" if c["ci"] else "")
            title = c["title"] + (f" (blocked: {c['blocked_reason']})" if c["blocked_reason"] else "")
            cells = [c["id"], title, c["component"], c["epic_id"], c["priority"], "" if c["days"] is None else c["days"],
                     pr, "" if c["cycle_days"] is None else f"{c['cycle_days']}d"]
            lines.append("| " + " | ".join(_md_cell(x) for x in cells) + " |")
        lines.append("")
    return "\n".join(lines)



def hook_path_matches(path: str, root: Path, cfg: dict[str, Any]) -> bool:
    """True for a configured plan.json, or a stories/ or bugs/ md directly under a configured plan dir.
    A relative path is taken from the root; an absolute one must lie inside it."""
    raw = str(path).replace("\\", "/")
    if not raw:
        return False
    rel: Optional[Path] = Path(raw)
    if rel.is_absolute():
        rel = None  # the root or the path may go through a symlink (a temp dir): try both spellings
        for cand in (Path(raw), Path(raw).resolve()):
            for base in (Path(root), Path(root).resolve()):
                try:
                    rel = cand.relative_to(base)
                    break
                except ValueError:
                    continue
            if rel is not None:
                break
        if rel is None:
            return False
    for entry in cfg["plans"]:
        plan = Path(entry["path"])
        if rel == plan:
            return True
        try:
            inner = rel.relative_to(plan.parent)
        except ValueError:
            continue
        if HOOK_DOC_RE.match(inner.as_posix()):
            return True
    return False


ALLOWED_OUTPUTS = ("plan_sync/BOARD.html", "plan_sync/BOARD.md")
OUTPUT_DIR = "plan_sync"


def allowed_outputs(cfg: dict[str, Any]) -> tuple[str, ...]:
    """The defaults plus the configured outputs, which must stay under plan_sync/ (never a guard or locked file)."""
    out = list(ALLOWED_OUTPUTS)
    for key in ("outputHtml", "outputMd"):
        rel = str(cfg.get(key) or "").replace("\\", "/")
        parts = Path(rel).parts
        if rel and (Path(rel).is_absolute() or ".." in parts or len(parts) < 2 or parts[0] != OUTPUT_DIR
                    or Path(rel).suffix.lower() not in (".html", ".md")):
            raise ValueError(f"{key} must be a .html or .md file under {OUTPUT_DIR}/, not {rel!r}")
        if rel and rel not in out:
            out.append(rel)
    return tuple(out)


def _write(root: Path, rel: str, text: str, allowed: tuple[str, ...] = ALLOWED_OUTPUTS) -> Path:
    if str(rel).replace("\\", "/") not in allowed:  # #1950 review F2: never a guard or locked file
        raise ValueError(f"board output must be one of {allowed}, not {rel!r}")
    # #1950 known limit (b): a symlink at the output (or its directory) that resolves inside the repo, onto a
    # guard file, passes the relative_to check, so a link is refused outright, and the write replaces the
    # unresolved path (os.replace swaps a link that appears after the check, it never writes through it).
    target = Path(root) / rel
    for p in (target.parent, target):
        if os.path.islink(p):
            raise ValueError(f"board output {rel!r}: {p} is a symlink; refusing to follow it")
    target.parent.mkdir(parents=True, exist_ok=True)
    if os.path.islink(target.parent):
        raise ValueError(f"board output {rel!r}: {target.parent} is a symlink; refusing to follow it")
    target.parent.resolve().relative_to(Path(root).resolve())  # a configured output path stays inside the repo
    fd, tmp = tempfile.mkstemp(dir=target.parent, prefix=".board-", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text)
        os.chmod(tmp, 0o644)
        os.replace(tmp, target)
    finally:
        if os.path.lexists(tmp):  # only when the replace did not happen
            os.remove(tmp)
    return target


def generate(root: Path, config: Path, use_gh: bool, quiet: bool, cfg: Optional[dict[str, Any]] = None) -> int:
    cfg = cfg if cfg is not None else load_config(config, root)
    plans = load_plans(root, cfg)
    prs = read_gh_prs(root, float(cfg.get("ghTimeoutSeconds") or 8)) if use_gh else None
    board = build_board(plans, prs, read_released(root, cfg), cfg, datetime.now(timezone.utc).date())
    generated_at = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    allowed = allowed_outputs(cfg)
    _write(root, cfg["outputHtml"], render_html(board, generated_at), allowed)
    _write(root, cfg["outputMd"], render_md(board, generated_at), allowed)
    if not quiet:
        counts = ", ".join(f"{k} {len(v)}" for k, v in board["columns"].items())
        print(f"board: {counts}; wrote {cfg['outputHtml']} and {cfg['outputMd']}")
        for note in board["notes"]:
            print(f"note: {note}")
        if board["wip_exceeded"]:
            print(f"note: {wip_message(board)}")
    return 0


def main(argv: Optional[list[str]] = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    devbrain_config.add_root_args(ap)
    ap.add_argument("--no-gh", action="store_true", help="skip gh pr list (offline)")
    ap.add_argument("--hook", action="store_true", help="PostToolUse mode: read the tool call on stdin")
    args = ap.parse_args(argv)
    if not args.hook:
        try:
            root, cfg = devbrain_config.resolve(args)
        except devbrain_config.ConfigError as exc:
            print(f"plan_board: {exc}", file=sys.stderr)
            return 2
        return generate(root, devbrain_config.config_path(root, args.config), not args.no_gh, quiet=False, cfg=cfg)
    try:  # a hook never fails the tool call it follows
        payload = json.loads(sys.stdin.read() or "{}")
        payload = payload if isinstance(payload, dict) else {}
        tool_input = payload.get("tool_input") or {}
        path = tool_input.get("file_path") or tool_input.get("notebook_path") or ""
        if not path:
            return 0
        if args.root is not None:
            root = Path(args.root).resolve()
        else:  # the tool call's cwd names the consumer; the plugin's own location never does
            root = devbrain_config.find_root(payload.get("cwd") or os.getcwd())
        config = devbrain_config.config_path(root, args.config)
        if config.exists():
            cfg = load_config(config, root)
            if hook_path_matches(path, root, cfg):
                generate(root, config, not args.no_gh, quiet=True, cfg=cfg)
    except Exception as exc:  # noqa: BLE001 - report and carry on
        print(f"plan_board hook: {type(exc).__name__}: {exc}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
