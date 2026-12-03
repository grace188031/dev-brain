---
description: Find the next priority story to work on across every component's plan
allowed-tools: Read, Glob, Grep, Bash(git *), Bash(python *), Bash(python3 *), Bash(ls *), Bash(head *), Agent
---

Project configuration: branch names here are the conventional ones (`staging` integration, `main` default); the project's are `GUARD_INTEGRATION_BRANCH` and `GUARD_DEFAULT_BRANCH` in `.claude/guard.conf`, the review label is `GUARD_REVIEW_LABEL`, the plans are the `plans` of `plan_sync/board.config.json`, and the components and their gate commands are `GUARD_STOP_<name>_*`.

# Find Next Priority Story

Analyze every plan.json listed in `plan_sync/board.config.json` `plans`, filter by status and dependencies, and recommend the next story to work on.

**EXECUTION STRATEGY: Run exactly 2 Bash calls in parallel (1 turn), then produce the final report (1 turn). Target: 2 turns total, 2 tool calls, 0 permission prompts.**

---

## Turn 1: Run these 2 Bash calls IN PARALLEL

### Call A: Comprehensive Python analysis script

Run this as `python -c "..."` — it does ALL plan parsing, dependency checking, stale detection, and file-touch extraction in ONE call:

```python
import json, os, re, glob
from collections import Counter

# Terminal statuses — stories in these states are NOT actionable and must be excluded
# from the candidate queue. Vocabulary: ${CLAUDE_PLUGIN_ROOT}/skills/plan-templates/STORY_TEMPLATE.md
# section A (Done, Deferred, Superseded, Removed are terminal); Killed, Cancelled and Wontfix
# are legacy tokens kept terminal until story-56-2 migrates them. Draft, Planned, To Do,
# In Progress, Active and Blocked are all non-terminal.
TERMINAL_STATUSES = {"Done", "Removed", "Superseded", "Killed", "Deferred", "Cancelled", "Wontfix"}

# Load every plan: the `plans` of plan_sync/board.config.json ({"component": ..., "path": ...})
with open("plan_sync/board.config.json") as f:
    board_cfg = json.load(f)
plans = {}
plan_dirs = {}
for entry in board_cfg["plans"]:
    comp, path = entry["component"], entry["path"]
    with open(path) as f:
        plans[comp] = json.load(f)
    plan_dirs[comp] = os.path.dirname(path) or "."

# Build global story map keyed by (component, sid) to avoid collisions —
# the same story-id can exist in several plans with different statuses.
all_stories = {}
incomplete = []
for comp, plan in plans.items():
    story_dir = f"{plan_dirs[comp]}/stories"
    for epic in plan.get("epics", []):
        epic_id = epic.get("id", "")
        epic_title = epic.get("title", "")
        for s in epic.get("stories", []):
            sid = s["id"]
            # story-56-4: plan.json is an index (every plan); the preview and the files come from
            # the story md (## Goal, ## Files Likely Touched).
            goal, md_touch = "", []
            md_hits = glob.glob(f"{story_dir}/{sid}-*.md")
            if md_hits:
                try:
                    text = open(md_hits[0], encoding="utf-8").read()
                    for head in ("Goal", "Description"):  # an older story keeps its text under Description
                        g = re.search(rf"^## {head}[ \t]*\n(.*?)(?=^## |\Z)", text, re.M | re.S)
                        goal = next((l.strip() for l in g.group(1).splitlines() if l.strip() and l.strip() != "None"), "") if g else ""
                        if goal:
                            break
                    f = re.search(r"^## (?:Files Likely Touched|Files Touched|Affected Files|Files Changed)[ \t]*\n(.*?)(?=^## |\Z)",
                                  text, re.M | re.S | re.I)
                    if f:
                        for l in f.group(1).splitlines():
                            l = l.strip()
                            if l.startswith("|"):  # a file table: the backticked cells
                                toks = re.findall(r"`([^`]+)`", l)
                            elif l[:1] not in ("-", "*") or l.startswith(("**", "---")):
                                continue
                            else:
                                toks = re.split(r"[,;]\s*|\s+", l.lstrip("-* \t"))
                            for tok in toks:
                                tok = tok.lstrip("`'\"([").rstrip("`'\"()[].:,;")  # keep a leading dot: .claude/, .github/
                                if ("/" in tok or "." in tok) and not tok.startswith(("http", "#")) and tok not in md_touch:
                                    md_touch.append(tok)  # path-like tokens only
                except (OSError, UnicodeDecodeError):
                    pass
            info = {
                "id": sid,
                "title": s.get("title", ""),
                "status": s.get("status", ""),
                "priority": s.get("priority", "P2"),
                "effort": s.get("storyPoints", "?"),
                "deps": s.get("dependencies", []),
                "files": md_touch,
                "component": comp,
                "epic_id": epic_id,
                "epic_title": epic_title,
                "description": goal[:200],
            }
            all_stories[(comp, sid)] = info
            if info["status"] not in TERMINAL_STATUSES:
                # Stale check: read story .md file header if it exists
                md_pattern = f"{story_dir}/{sid}-*.md"
                md_files = glob.glob(md_pattern)
                md_status = None
                if md_files:
                    try:
                        with open(md_files[0]) as mf:
                            header = mf.read(500)
                            m = re.search(r"[Ss]tatus:\s*(\S+)", header)
                            if m:
                                md_status = m.group(1)
                    except:
                        pass
                info["md_status"] = md_status
                # Stale = .md says terminal but plan.json doesn't
                info["stale"] = (md_status in TERMINAL_STATUSES and info["status"] not in TERMINAL_STATUSES) if md_status else False
                incomplete.append(info)

# Build done set as (component, sid) tuples for accurate dep resolution
done_keys = {(comp, sid) for (comp, sid), info in all_stories.items() if info["status"] == "Done"}
# A bug dependency is met once the bug is Fixed or Documented
# (${CLAUDE_PLUGIN_ROOT}/skills/plan-templates/BUG_TEMPLATE.md section A)
for comp, plan in plans.items():
    done_keys |= {(comp, b["id"]) for b in plan.get("bugs", []) if b.get("status") in ("Fixed", "Documented")}
# Flat set fallback for unqualified deps that don't specify a component. It is used only when the
# story's own plan has no entry with that id: ids repeat across the plans (the source project had
# 88 repeated bug ids), so a bare `bug-56` Deferred in this plan must not be met by another plan's
# Fixed bug-56 (IELTS #1897 review).
done_sids_any_component = {sid for (_, sid) in done_keys}
known_keys = set(all_stories) | {(comp, b["id"]) for comp, plan in plans.items() for b in plan.get("bugs", [])}

# Check dependencies
unblocked = []
blocked = []
for s in incomplete:
    if s["stale"]:
        continue  # Skip stale — treat as effectively done
    unmet = []
    for d in s["deps"]:
        if "/" in d:
            # Component-qualified dep like "<component>/story-24-1"
            dep_comp, dep_sid = d.split("/", 1)
            if (dep_comp, dep_sid) not in done_keys:
                unmet.append(d)
        else:
            # Unqualified: the story's own plan decides when it has the id; otherwise any component
            own = (s["component"], d)
            if (own not in done_keys) if own in known_keys else (d not in done_sids_any_component):
                unmet.append(d)
    s["unmet_deps"] = unmet
    if unmet:
        blocked.append(s)
    else:
        unblocked.append(s)

# Sort: P0 > P1 > P2 > P3, then epic number, then story number
priority_order = {"P0": 0, "P1": 1, "P2": 2, "P3": 3}
def sort_key(s):
    epic_num = int(re.search(r"(\d+)", s["epic_id"]).group(1)) if re.search(r"(\d+)", s["epic_id"]) else 99
    story_parts = re.findall(r"(\d+)", s["id"])
    story_num = tuple(int(x) for x in story_parts) if story_parts else (99,)
    return (priority_order.get(s["priority"], 9), epic_num, story_num)

unblocked.sort(key=sort_key)
blocked.sort(key=sort_key)

# Output
print("=== UNBLOCKED ===")
for s in unblocked[:15]:
    files_str = "; ".join(s["files"][:5]) if s["files"] else "(infer from story)"
    print(f"{s['id']}|{s['component']}|{s['priority']}|{s['effort']}|{s['epic_title']}|{s['title']}|{files_str}|{s['description']}")

print("\n=== BLOCKED (high priority) ===")
for s in blocked[:10]:
    if s["priority"] in ("P0", "P1"):
        print(f"{s['id']}|{s['component']}|{s['priority']}|{s['title']}|blocked by: {', '.join(s['unmet_deps'])}")

print("\n=== STALE (terminal in .md but not in plan.json) ===")
for s in incomplete:
    if s.get("stale"):
        print(f"{s['id']}|{s['component']}|plan={s['status']}|md={s['md_status']}")

# Status breakdown for context
status_count = Counter(info["status"] for info in all_stories.values())
print(f"\n=== STATUS BREAKDOWN ({sum(status_count.values())} stories total) ===")
for st, n in sorted(status_count.items(), key=lambda x: -x[1]):
    print(f"  {st or '(blank)'}: {n}")

print(f"\nSUMMARY: {len(unblocked)} unblocked, {len(blocked)} blocked, {len([s for s in incomplete if s.get('stale')])} stale")
```

### Call B: Combined git state (one command)

```bash
git branch --list --all 2>/dev/null | head -50 && echo "---GIT-LOG---" && git log --oneline -20 2>/dev/null && echo "---GIT-DIFF---" && git diff --stat main...HEAD 2>/dev/null || true
```

---

## Turn 2: Analyze outputs and produce the full report

From the 2 tool call outputs, produce the complete report in ONE message. Do NOT make additional tool calls unless the Python script failed.

### Ranking rules
Sort unblocked, not-in-progress stories by:
1. **Priority**: P0 > P1 > P2 > P3
2. **Epic order**: Lower epic number first (foundation before features)
3. **Story order**: Lower story number first within an epic

### Detect in-progress stories
From git branches, look for patterns like `feat/*/story-*`, `chore/*/story-*`, `fix/*/story-*` and cross-reference with story IDs.

### Output format

```
NEXT STORY CANDIDATES
═════════════════════

  #1 (Recommended)
  ┌─────────────────────────────────────────────┐
  │ story-{id}: {title}                         │
  │ Component: {component}                      │
  │ Priority: {P0|P1|P2}  Effort: {S|M|L}      │
  │ Epic: {epic title}                          │
  │ Dependencies: {all met / list}              │
  │ Rationale: {why this is #1}                 │
  └─────────────────────────────────────────────┘

  #2  story-{id}: {title}
      Component: {component} | Priority: {P0} | Effort: {M}

  #3  story-{id}: {title}
      Component: {component} | Priority: {P0} | Effort: {S}

  ...
```

If there are blocked stories worth noting (high priority but blocked):

```
BLOCKED (would be high priority if unblocked):
  - story-{id}: {title} — blocked by {dep1}, {dep2}
```

In-progress from git branches:

```
IN PROGRESS (detected from git branches):
  - story-{id} on branch {branch-name}
```

Stale stories detected:

```
STALE (Done in .md but not in plan.json — update plan.json):
  - story-{id}: plan={status}, md=Done
```

### Parallel Work Group

From the top 10 unblocked candidates, identify up to 5 stories that can be worked on **simultaneously without file conflicts**.

Conflict detection rules:
- Stories touching the **same file** conflict
- Stories touching the **same service/route/domain module** conflict
- Stories in **different components** never conflict (different codebases)
- Use the files from the Python output (the story md's `## Files Likely Touched`); if empty, infer from epic/title

```
PARALLEL WORK GROUP (up to 5 non-conflicting stories)
═════════════════════════════════════════════════════

  1. story-{id}: {title} ({component}, {priority}, {effort})
     Touches: {primary files/modules}

  2. story-{id}: {title} ({component}, {priority}, {effort})
     Touches: {primary files/modules}

  ...

  CONFLICT MAP (stories that CANNOT be parallelized):
  - story-{a} <> story-{b}: both touch {shared file/module}
```

### Final Recommendation

```
Recommendation: Run `/dev-brain:start story-{id}` to begin work on "{title}"

For parallel work:
  `/dev-brain:start story-{id}` — {one-line reason}
  `/dev-brain:start story-{id}` — {one-line reason}
  ...
```
