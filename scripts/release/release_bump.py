#!/usr/bin/env python3
"""release_bump.py: compute and write the next version of each app for a staging -> main release.

story-58-5 (epic-58, versioning without a release bot). Python 3 standard library only.
This script is the dev-brain plugin's; the data is the consumer's. The apps, their deployable
paths, their version files, the changelog and the review record are in the consumer's
scripts/release/release.config.json (every key documented in release_config.py next to this
script). Every path is relative to --root, which defaults to the git top level of the current
directory, never to this script. Branch names here are the conventional ones; the project's
are GUARD_INTEGRATION_BRANCH and GUARD_DEFAULT_BRANCH in .claude/guard.conf.

Rules (SemVer 2.0; story-58-5 rulings 2026-11-12):
- One annotated tag per app per release: `<app>-vX.Y.Z` on main's merge commit of the release PR.
- The previous version is the app's newest `<app>-v*` tag. The PRs since then are the
  first-parent merge commits `Merge pull request #n from owner/<type>/<component>/<slug>`
  (GitHub puts the PR title in the body); a PR counts for an app when its diff touches one
  of the app's paths. A `release-<n>-prep` branch is skipped only when it changes nothing but
  the version strings of the version files, the CHANGELOG and review records (it is the bump
  itself; a dependency added to package.json or uv.lock in it counts). A two-parent commit
  that is not a GitHub PR merge but touches an app's paths is refused: it cannot be classified.
- Level: a `!` after the type in the PR title (`feat(x)!: ...`) is major (a GitHub merge body
  holds only the PR title, so mark a breaking PR in its title; a `BREAKING CHANGE:` footer is
  read on direct commits only), a `feat/` branch minor, any other
  type (fix, chore, docs, refactor, dependabot) patch. Below 1.0.0 a major bumps the minor
  (0.2.3 -> 0.3.0). An app with no PR since its tag keeps its version and gets no tag.
- --apply writes every version file of every bumped app (all must equal the tag version
  first) and one CHANGELOG.md section, newest first, citing the release PR and its review
  record. A section for the same release PR already present makes --apply a no-op. A config
  with `template` (a template repository) refuses --apply: the template version file and the
  template changelog are bumped by hand, and an app created from the template removes the
  `template` block first.
- --check (used by /dev-brain:release-review and /dev-brain:save before a promotion) exits 1
  unless every version file and the CHANGELOG already show the computed versions.

Usage (from the consumer checkout, on the release-prep branch cut from origin/staging):
    python3 ${CLAUDE_PLUGIN_ROOT}/scripts/release/release_bump.py --release-pr 1890            # dry run
    python3 ${CLAUDE_PLUGIN_ROOT}/scripts/release/release_bump.py --release-pr 1890 --apply
    python3 ${CLAUDE_PLUGIN_ROOT}/scripts/release/release_bump.py --release-pr 1890 --check
Exit codes: 0 done, 1 --check mismatch, 2 refused or a configuration error (nothing written).
"""

from __future__ import annotations

import argparse
import datetime
import re
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import release_config  # noqa: E402  (the consumer's config: find_root, load, unsafe_paths)

# GitHub's merge-commit subject (a GitHub fact, not a project value).
MERGE = re.compile(r"^Merge pull request #(\d+) from [^/\s]+/(\S+)$")
# The release-prep branch /dev-brain:save Step 12d names (the plugin's convention).
PREP = re.compile(r"(?:^|/)release-\d+-prep$")
VERSION = re.compile(r"[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}")  # ASCII digits, 1-9 per part
ORDER = {"patch": 0, "minor": 1, "major": 2}
TYPE_ORDER = ["feat", "fix"]


def bump(version: str, level_name: str) -> str:
    major, minor, patch = (int(x) for x in version.split("."))
    if level_name == "major":
        return f"{major + 1}.0.0" if major else f"0.{minor + 1}.0"
    if level_name == "minor":
        return f"{major}.{minor + 1}.0"
    return f"{major}.{minor}.{patch + 1}"


def level(kind: str, title: str, body: str = "") -> str:
    if re.match(r"^\w+(?:\([^)]*\))?!:", title) or re.search(r"^BREAKING[ -]CHANGE:", body, re.M):
        return "major"
    return "minor" if kind == "feat" else "patch"


def git(repo: Path, *args: str) -> str:
    run = subprocess.run(["git", "-C", str(repo), "-c", "core.quotepath=off", *args],
                         capture_output=True, text=True)
    if run.returncode:
        raise RuntimeError(f"git {' '.join(args)} failed: {run.stderr.strip()}")
    return run.stdout


def version_span(kind: str, text: str, package: str = "") -> tuple[int, int] | None:
    """(start, end) of the version string in a version file, or None when it is missing."""
    if kind == "json":
        m = re.search(r'^\s*"version"\s*:\s*"([^"]*)"', text, re.M)
    elif kind == "dunder":
        m = re.search(r'^__version__\s*=\s*"([^"]*)"', text, re.M)
    elif kind == "uvlock":
        m = re.search(rf'^name = "{re.escape(package)}"\nversion = "([^"]*)"', text, re.M)
    elif kind == "pyproject":  # the first `version =` inside [project], never another table's
        start = re.search(r"^\[project\][ \t]*$", text, re.M)
        if not start:
            return None
        end = re.search(r"^\[", text[start.end():], re.M)
        section_end = start.end() + end.start() if end else len(text)
        m = re.compile(r'^version\s*=\s*"([^"]*)"', re.M).search(text, start.end(), section_end)
    else:
        raise ValueError(f"unknown version file kind {kind!r}")
    return m.span(1) if m else None


def non_release_changes(repo: Path, config: dict, files: list[str], old: str, new: str) -> list[str]:
    """The files of an old..new diff that are more than a release change: anything but the
    CHANGELOG and review records, and any version file whose text differs beyond its version
    string (a dependency, a script or code in package.json / pyproject.toml / uv.lock /
    __init__.py is a real change). Used by the prep-PR skip and release_tag.py --pre-merge."""
    own = {f["path"]: f for comp in config["components"].values() for f in comp["files"]}
    record = re.escape(config["review_record"]).replace(re.escape("{pr}"), r"\d+")
    out = []
    for path in files:
        if path == config["changelog"] or re.fullmatch(record, path):
            continue
        if path not in own:
            out.append(path)
            continue
        texts = []
        for ref in (old, new):  # equal once each version string is masked: only the version moved
            proc = subprocess.run(["git", "-C", str(repo), "show", f"{ref}:{path}"], capture_output=True, text=True)
            text = proc.stdout if proc.returncode == 0 else None
            span = version_span(own[path]["kind"], text, own[path].get("package", "")) if text is not None else None
            texts.append(None if text is None else text[:span[0]] + "\0" + text[span[1]:] if span else text)
        if texts[0] is None or texts[0] != texts[1]:
            out.append(path)
    return out


class Release:
    def __init__(self, repo: Path, config: dict, pr: int, first_release: bool) -> None:
        self.repo, self.config, self.pr, self.first_release = repo, config, pr, first_release
        self.bad: list[str] = []
        self.plan: dict[str, dict] = {}
        self.merges_cache: dict[str, list[dict]] = {}
        for name, comp in config["components"].items():
            self.plan[name] = self.component(name, comp)

    def release_only(self, files: list[str], parent: str, sha: str) -> bool:
        return not non_release_changes(self.repo, self.config, files, parent, sha)

    def read(self, rel: str) -> str:
        path = self.repo / rel
        return path.read_text(encoding="utf-8") if path.is_file() else ""

    def current(self, comp: dict) -> dict[str, str | None]:
        out: dict[str, str | None] = {}
        for f in comp["files"]:
            text = self.read(f["path"])
            span = version_span(f["kind"], text, f.get("package", ""))
            out[f["path"]] = text[span[0]:span[1]] if span else None
        return out

    def prs_since(self, ref: str) -> list[dict]:
        if ref in self.merges_cache:
            return self.merges_cache[ref]
        out = []
        log = git(self.repo, "log", "--first-parent", "--format=%H%x1f%P%x1f%s%x1f%b%x1e", f"{ref}..HEAD")
        for record in log.split("\x1e"):
            fields = record.strip("\n").split("\x1f")
            if len(fields) < 4:
                continue
            sha, parents, subject, body = fields
            parents_list = parents.split()
            if not parents_list:
                continue
            files = [f for f in git(self.repo, "diff", "-z", "--name-only", "--no-renames", parents_list[0], sha).split("\0") if f]
            m = MERGE.match(subject)
            unmatched = False
            if m and len(parents_list) > 1:
                number, branch = int(m.group(1)), m.group(2)
                if PREP.search(branch) and self.release_only(files, parents_list[0], sha):
                    continue
                kind = branch.split("/")[0]
                title = next((line.strip() for line in body.splitlines() if line.strip()), branch.split("/")[-1])
            elif len(parents_list) == 1:  # a direct commit (protected branches make this rare)
                word = re.match(r"\w+", subject)
                number, kind, title = 0, word.group(0) if word else "chore", subject
            else:  # a merge that is not a GitHub PR merge: refused if it touches an app
                number, kind, title, unmatched = 0, "merge", subject, True
            out.append({"pr": number, "kind": kind, "title": title, "files": files, "sha": sha,
                        "unmatched": unmatched, "level": level(kind, title, body)})
        self.merges_cache[ref] = out
        return out

    def component(self, name: str, comp: dict) -> dict:
        versions = self.current(comp)
        found = {v for v in versions.values()}
        missing = [p for p, v in versions.items() if v is None or not VERSION.fullmatch(v)]
        if missing:
            self.bad.append(f"{name}: no X.Y.Z version found in {', '.join(missing)}")
        elif len(found) > 1:
            self.bad.append(f"{name}: version files disagree: "
                            + ", ".join(f"{p}={v}" for p, v in versions.items()))
        current = next(iter(versions.values()), None)
        tags = git(self.repo, "tag", "-l", f"{name}-v*", "--sort=-v:refname").split()
        tags = [t for t in tags if VERSION.fullmatch(t[len(name) + 2:])]
        if not tags:
            if not self.first_release:
                self.bad.append(f"{name}: no {name}-v* tag; pass --first-release for an app's first release")
            return {"previous": current, "next": current, "entries": [], "versions": versions,
                    "first": True, "tag": None}
        tag = tags[0]
        previous = tag[len(name) + 2:]
        entries = [e for e in self.prs_since(tag) if any(f.startswith(tuple(comp["paths"])) for f in e["files"])]
        for e in entries:
            if e["unmatched"]:
                self.bad.append(f"{name}: {e['sha'][:8]} {e['title']!r} is a merge but not a GitHub PR merge "
                                "and touches the app; classify it by hand")
        top = max((ORDER[e["level"]] for e in entries), default=None)
        nxt = previous if top is None else bump(previous, next(k for k, v in ORDER.items() if v == top))
        return {"previous": previous, "next": nxt, "entries": entries, "versions": versions,
                "first": False, "tag": tag}

    def bumped(self) -> list[str]:
        return [n for n, p in self.plan.items() if p["next"] != p["previous"]]

    def heading(self, date: str) -> str:
        names = self.bumped()
        tags = " / ".join(f"{n}-v{self.plan[n]['next']}" for n in names)
        return f"## {tags} ({date}, release #{self.pr})"

    def section(self, date: str) -> str:
        record = release_config.record_path(self.config, self.pr)
        lines = [self.heading(date), "", f"Review: {record}", ""]
        for name in self.bumped():
            lines += [f"### {name}-v{self.plan[name]['next']}", ""]
            entries = sorted(self.plan[name]["entries"],
                             key=lambda e: (TYPE_ORDER.index(e["kind"]) if e["kind"] in TYPE_ORDER else len(TYPE_ORDER), e["pr"]))
            lines += [f"- {e['title']}" + (f" (#{e['pr']})" if e["pr"] else "") for e in entries] + [""]
        return "\n".join(lines)

    def report(self) -> None:
        for name, p in self.plan.items():
            if p["first"]:
                print(f"  {name}: {p['previous']} (first release)")
            elif p["next"] == p["previous"]:
                print(f"  {name}: {p['previous']} (unchanged)")
            else:
                prs = ", ".join(f"#{e['pr']} {e['kind']}" for e in p["entries"])
                print(f"  {name}: {p['previous']} -> {p['next']}  ({prs})")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--release-pr", type=int, required=True, help="the staging -> main release PR number")
    parser.add_argument("--date", default=datetime.datetime.now(datetime.timezone.utc).date().isoformat())
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--apply", action="store_true", help="write the version files and the CHANGELOG section")
    mode.add_argument("--check", action="store_true", help="exit 1 unless the bump is already in place")
    parser.add_argument("--first-release", action="store_true", help="an app with no tag yet: release its current version")
    parser.add_argument("--root", "--repo", dest="root",
                        help="the consumer checkout (default: git top level of the current directory)")
    parser.add_argument("--config", help=f"default: <root>/{release_config.CONFIG_REL}")
    args = parser.parse_args(argv)
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", args.date):
        parser.error("--date must be YYYY-MM-DD")
    try:
        repo = release_config.resolve_root(args.root)
        config = release_config.load(repo, args.config, need=("release",))
        outside = release_config.unsafe_paths(repo, config)
    except release_config.ConfigError as err:
        print(f"release_bump: {err}", file=sys.stderr)
        return 2
    if outside:  # the consumer edits its config, never the plugin's script
        print(f"release_bump: config path(s) outside the repo, under .git, symlinked or untracked: {', '.join(outside)}")
        return 2
    if args.apply and "template" in config:
        print("release_bump: REFUSED (nothing written): release.config.json has `template`. A template repository "
              "bumps its template version file and closes its template changelog section by hand (release_tag.py "
              "tags <series>-vX.Y.Z); an app created from the template must remove the `template` block first.")
        return 2
    try:
        rel = Release(repo, config, args.release_pr, args.first_release)
    except RuntimeError as err:
        print(f"release_bump: {err}")
        return 2
    print(f"release_bump --release-pr {args.release_pr}" + (" --apply" if args.apply else " --check" if args.check else " (dry run)"))
    rel.report()
    changelog = rel.read(config["changelog"])
    already = re.search(rf"^## .*\(.*release #{args.release_pr}\)\s*$", changelog, re.M)

    if args.check:
        if rel.bad:
            print("REFUSED:" + "".join(f"\n  - {b}" for b in rel.bad))
            return 2
        wrong = [f"{n}: {p} = {v}, expected {rel.plan[n]['next']}" for n in rel.plan
                 for p, v in rel.plan[n]["versions"].items() if v != rel.plan[n]["next"]]
        if rel.bumped() and not (already and already.group(0).startswith(rel.heading(args.date).split(" (")[0] + " (")):
            wrong.append(f"{config['changelog']}: no `{rel.heading('<date>').split(' (')[0]} (..., release #{args.release_pr})` section")
        if already:
            section = changelog[already.start():]
            nxt = section.find("\n## ", 1)
            section = section if nxt < 0 else section[:nxt]
            wrong += [f"{config['changelog']}: #{e['pr']} ({n}) missing from the release #{args.release_pr} section"
                      for n in rel.bumped() for e in rel.plan[n]["entries"] if e["pr"] and f"(#{e['pr']})" not in section]
        if wrong:
            print("CHECK FAILED (run --apply on a release-prep branch):" + "".join(f"\n  - {w}" for w in wrong))
            return 1
        print("CHECK OK")
        return 0

    if args.apply and already:
        print(f"release #{args.release_pr} is already in {config['changelog']}; nothing to do")
        return 0
    if args.apply and git(repo, "status", "--porcelain", "--untracked-files=no").strip():
        rel.bad.append("the working tree is not clean (commit or discard tracked changes first)")
    for name, p in rel.plan.items():  # every app's files must show its newest tag's version
        drift = [path for path, v in p["versions"].items() if v != p["previous"]]
        if drift and not p["first"]:
            rel.bad.append(f"{name}: {', '.join(drift)} not at {p['previous']} (the {p['tag']} version)")
        tag = f"{name}-v{p['next']}"
        if name in rel.bumped() and git(repo, "tag", "-l", tag).strip():
            rel.bad.append(f"{name}: tag {tag} already exists")
    if rel.bad:
        print("REFUSED (nothing written):" + "".join(f"\n  - {b}" for b in rel.bad))
        return 2
    if not rel.bumped():
        print("nothing to bump: no PR since the last tags touches an app's paths")
        return 0
    if not args.apply:
        print("\n" + rel.section(args.date))
        return 0

    writes: dict[str, str] = {}
    for name in rel.bumped():
        for f in config["components"][name]["files"]:
            text = writes.get(f["path"], rel.read(f["path"]))
            start, end = version_span(f["kind"], text, f.get("package", ""))  # checked above
            writes[f["path"]] = text[:start] + rel.plan[name]["next"] + text[end:]
    header = changelog or ("# Changelog\n\nOne section per release, newest first (written by the dev-brain "
                           "plugin's scripts/release/release_bump.py).\n")
    first = re.search(r"^## ", header, re.M)
    cut = first.start() if first else len(header.rstrip("\n")) + 1
    body = header[:cut].rstrip("\n") + "\n\n" + rel.section(args.date).rstrip("\n") + "\n"
    writes[config["changelog"]] = body + ("\n" + header[cut:] if first else "")
    for rel_path, text in writes.items():
        (repo / rel_path).write_text(text, encoding="utf-8")
    print(f"wrote {len(writes)} file(s): {', '.join(sorted(writes))}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
