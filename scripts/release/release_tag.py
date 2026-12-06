#!/usr/bin/env python3
"""release_tag.py: the fail-closed gates around a staging -> main promotion and its tags.

story-58-5 (/dev-brain:save Step 12e and 12g). Python 3 standard library plus the `gh` CLI the
session already uses. Every check stops the run (exit 2, nothing tagged); nothing here moves,
deletes or force-pushes a tag.

This script is the dev-brain plugin's; the data is the consumer's: the apps, version files,
changelog and review record come from the consumer's scripts/release/release.config.json (keys
in release_config.py), and the branch names from its .claude/guard.conf
(GUARD_INTEGRATION_BRANCH, written `staging` below, and GUARD_DEFAULT_BRANCH, written `main`).
--root defaults to the git top level of the current directory.

--pre-merge (Step 12e, before asking the user "merge #N?"):
  the release PR is OPEN, main <- staging; origin/staging is its head; the review record
  (`review_record`, for example `plan_sync/reviews/release-<N>.md`) at that head names a HEAD_SHA
  and the head differs from it only in version files, the CHANGELOG and review records (else
  rerun /dev-brain:release-review); and `release_bump.py --check` passes on exactly that head.
  Prints `RELEASE_SHA=<head>`.

--tag --release-sha <RELEASE_SHA> (Step 12g, after the user's "merge #N" and the merge):
  the PR is MERGED, main <- staging, and its head is RELEASE_SHA (what --pre-merge checked);
  its merge commit is origin/main's tip; an active GitHub tag ruleset with no bypass actors
  restricts update, deletion and force push on every app's `refs/tags/<app>-v*`; each app's
  version files at the merge commit agree, and an app whose version moved past its newest tag
  gets `<app>-vX.Y.Z` (named from those files, never typed), which must not exist yet and must
  head a CHANGELOG section for release #N. Dry run by default; --push creates the annotated
  tags on the merge commit, pushes them and checks each peels to it on origin.

--tag --past (a release that was not tagged when it merged): the merge commit need not be
  origin/main's tip; it must be on origin/main's first-parent history (a commit reachable only
  through a side branch is refused). Every other gate is the same, with the files read at that
  merge commit. A tag that exists already is never moved; a new tag below an existing one of
  its series goes only on a commit strictly older than the next-higher tag's commit and
  strictly newer than the next-lower one's, so tags rise along history.

TEMPLATE MODE (the config has `template`; release_config.py): a GitHub template repository
  (`is_template` true, read through the API, else refused) tags only `<series>-vX.Y.Z`, never a
  component (its components' version files and CHANGELOG are content its apps inherit), and
  never runs release_bump.py. --pre-merge: the same PR and review-record checks, where the head
  may differ from the record's HEAD_SHA only in the template version file, the template
  changelog and review records; the version file at the head (kind "plain": X.Y.Z and one
  newline) is above the series' newest tag on origin; and the template changelog has a closed
  section for it (`## X.Y.Z (...)` or a heading naming the tag; not Unreleased). No
  `release #N` is required: the merge commit binds the tag to the release. --tag: the same PR
  checks, the ruleset on `refs/tags/<series>-v*`, and one tag from the version file at the
  merge commit under the component rules (on this commit already: nothing to do; elsewhere,
  below the newest, or missing its changelog section: refused).

Usage (from the consumer's main checkout):
    python3 ${CLAUDE_PLUGIN_ROOT}/scripts/release/release_tag.py --release-pr <N> --pre-merge
    python3 ${CLAUDE_PLUGIN_ROOT}/scripts/release/release_tag.py --release-pr <N> --tag --release-sha <SHA> [--past] [--push]
"""

from __future__ import annotations

import argparse
import contextlib
import io
import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import release_bump  # noqa: E402  (version_span, non_release_changes, --check)
import release_config  # noqa: E402  (the consumer's config and guard.conf branches)

RECORD_HEAD = re.compile(r"^- HEAD_SHA[^`\n]*`([0-9a-f]{7,40})`", re.M)
# GitHub ruleset rule types that make a tag immutable (GitHub facts).
NEEDED_RULES = {"update", "deletion", "non_fast_forward"}


class Refused(Exception):
    pass


def run(repo: Path, *args: str) -> str:
    proc = subprocess.run(list(args), cwd=repo, capture_output=True, text=True)
    if proc.returncode:
        raise Refused(f"{' '.join(args[:4])} failed: {proc.stderr.strip()[:300]}")
    return proc.stdout


def git(repo: Path, *args: str) -> str:
    return run(repo, "git", "-c", "core.quotepath=off", *args)


def gh_json(repo: Path, *args: str) -> object:
    out = run(repo, "gh", *args)
    try:
        return json.loads(out)
    except ValueError as err:
        raise Refused(f"gh {' '.join(args[:3])} did not return JSON") from err


def pr_view(repo: Path, pr: int, branches: tuple) -> dict:
    integration, default = branches
    data = gh_json(repo, "pr", "view", str(pr), "--json",
                   "number,state,baseRefName,headRefName,headRefOid,mergeCommit")
    if not isinstance(data, dict) or data.get("number") != pr:
        raise Refused(f"gh pr view {pr} returned an unexpected payload")
    if data.get("baseRefName") != default or data.get("headRefName") != integration:
        raise Refused(f"#{pr} is {data.get('headRefName')} -> {data.get('baseRefName')}, not {integration} -> {default}")
    return data


def show(repo: Path, ref: str, path: str) -> str | None:
    proc = subprocess.run(["git", "show", f"{ref}:{path}"], cwd=repo, capture_output=True, text=True)
    return proc.stdout if proc.returncode == 0 else None


def vtuple(version: str) -> tuple:
    return tuple(map(int, version.split(".")))


def plain_version(data: bytes | None) -> str | None:
    """Kind "plain": the whole file is X.Y.Z (ASCII, no leading zero) and at most one trailing
    newline; anything else is no version."""
    if data is None or not data.isascii():
        return None
    text = data.decode("ascii")
    text = text[:-1] if text.endswith("\n") else text
    if not release_bump.VERSION.fullmatch(text) or any(len(p) > 1 and p[0] == "0" for p in text.split(".")):
        return None
    return text


def blob_at(repo: Path, sha: str, path: str) -> bytes | None:
    """The bytes of a regular file at a commit, or None (missing, a directory, a symlink, a submodule)."""
    proc = subprocess.run(["git", "ls-tree", "-z", sha, "--", path], cwd=repo, capture_output=True)
    entries = [e for e in proc.stdout.split(b"\0") if e] if proc.returncode == 0 else []
    if len(entries) != 1:
        return None
    meta, _, name = entries[0].partition(b"\t")
    mode, kind, oid = (meta.split(b" ") + [b"", b"", b""])[:3]
    if name != path.encode() or kind != b"blob" or mode not in (b"100644", b"100755"):
        return None
    blob = subprocess.run(["git", "cat-file", "blob", oid.decode("ascii", "replace")], cwd=repo, capture_output=True)
    return blob.stdout if blob.returncode == 0 else None


def closed_section(changelog: str, series: str, version: str) -> bool:
    """A `## ` heading that starts `## X.Y.Z` (then a space, `(` or the line end) or names
    `<series>-vX.Y.Z` as a whole word; a heading that says Unreleased does not count."""
    tag = re.escape(f"{series}-v{version}")
    for line in changelog.splitlines():
        if not line.startswith("## ") or re.search(r"unreleased", line, re.I):
            continue
        if re.match(rf"## {re.escape(version)}(?:[ (]|$)", line) or \
                re.search(rf"(?<![\w.-]){tag}(?![\w-])(?!\.\d)", line):
            return True
    return False


def series_tags(repo: Path, series: str) -> tuple[list[str], list[str]]:
    """(every tag name of the series on origin, the X.Y.Z ones newest first). Origin's tags, never
    local ones: a tag left behind by a failed push is not released."""
    remote = git(repo, "ls-remote", "--tags", "--refs", "origin", f"refs/tags/{series}-v*")
    names = [line.split("\t")[1][len("refs/tags/"):] for line in remote.splitlines() if "\t" in line]
    existing = sorted((n for n in names if release_bump.VERSION.fullmatch(n[len(series) + 2:])),
                      key=lambda n: vtuple(n[len(series) + 2:]), reverse=True)
    return names, existing


def tag_commit(repo: Path, tag: str) -> str:
    """The commit a tag on origin points to (peeled when annotated)."""
    remote = git(repo, "ls-remote", "--tags", "origin", f"refs/tags/{tag}", f"refs/tags/{tag}^{{}}")
    refs = {line.split("\t")[1]: line.split("\t")[0] for line in remote.splitlines() if "\t" in line}
    oid = refs.get(f"refs/tags/{tag}^{{}}") or refs.get(f"refs/tags/{tag}", "")
    if not re.fullmatch(r"[0-9a-f]{40}", oid):
        raise Refused(f"cannot read the commit of {tag} on origin; check it by hand")
    return oid


def is_ancestor(repo: Path, old: str, new: str) -> bool:
    proc = subprocess.run(["git", "merge-base", "--is-ancestor", old, new], cwd=repo, capture_output=True)
    if proc.returncode not in (0, 1):
        raise Refused(f"git merge-base --is-ancestor {old[:8]} {new[:8]} failed: {proc.stderr.strip()[:300]!r}")
    return proc.returncode == 0


def plan_past(repo: Path, series: str, version: str, sha: str, documented: bool, unchanged_ok: bool,
              missing: str, default: str) -> bool:
    """--past: whether `<series>-v<version>` is to be created on the past merge commit `sha`.
    An existing tag is never moved: on `sha` it is a no-op; elsewhere it is refused, except a
    component whose version did not move in that release (`unchanged_ok`, no section)."""
    names, existing = series_tags(repo, series)
    tag = f"{series}-v{version}"
    if tag in names:
        peeled = tag_commit(repo, tag)
        if peeled == sha or (unchanged_ok and not documented):
            return False
        raise Refused(f"{tag} already exists on origin on {peeled[:8]}, not on {sha[:8]}; check it by hand, never move a tag")
    same = [n for n in existing if vtuple(n[len(series) + 2:]) == vtuple(version)]
    if same:
        raise Refused(f"{series}: {same[0]} on origin already holds version {version}")
    if not documented:
        raise Refused(missing)
    higher = [n for n in existing if vtuple(n[len(series) + 2:]) > vtuple(version)]
    lower = [n for n in existing if vtuple(n[len(series) + 2:]) < vtuple(version)]
    if higher:
        nxt = higher[-1]  # the lowest of the higher ones
        at = tag_commit(repo, nxt)
        if at == sha or not is_ancestor(repo, sha, at):
            raise Refused(f"{tag} on {sha[:8]} is not older than {nxt} (on {at[:8]}): tags must rise along "
                          f"origin/{default}'s history; ask the user")
    if lower:
        prv = lower[0]  # the highest of the lower ones
        at = tag_commit(repo, prv)
        if at == sha or not is_ancestor(repo, at, sha):
            raise Refused(f"{tag} on {sha[:8]} is not newer than {prv} (on {at[:8]}): tags must rise along "
                          f"origin/{default}'s history; ask the user")
    return True


def require_template_repo(repo: Path) -> None:
    """Template mode only in a GitHub template repository: an app created from the template
    inherits its config, and the key alone must never switch the app's tagging off."""
    data = gh_json(repo, "api", "repos/{owner}/{repo}")
    if not isinstance(data, dict) or data.get("is_template") is not True:
        raise Refused("release.config.json has `template`, but this repository is not a GitHub template repository "
                      "(is_template is not true); an app created from the template removes the `template` key")


def template_version(repo: Path, config: dict, sha: str) -> str:
    path = config["template"]["version_file"]
    version = plain_version(blob_at(repo, sha, path))
    if version is None:  # the content is never echoed: it is untrusted
        raise Refused(f"{path} at {sha[:8]} holds no X.Y.Z (the whole file is X.Y.Z and at most one newline)")
    return version


def template_documented(repo: Path, config: dict, sha: str, version: str) -> bool:
    data = blob_at(repo, sha, config["template"]["changelog"])
    return closed_section((data or b"").decode("utf-8", "replace"), config["template"]["series"], version)


def template_no_section(config: dict, sha: str, tag: str, version: str) -> str:
    return (f"{config['template']['changelog']} at {sha[:8]} has no closed section for {tag} "
            f"(a `## {version} (...)` heading or one naming {tag}; not Unreleased)")


def template_pre_merge(repo: Path, config: dict, head: str) -> None:
    series = config["template"]["series"]
    version = template_version(repo, config, head)
    _, existing = series_tags(repo, series)
    if existing and vtuple(version) <= vtuple(existing[0][len(series) + 2:]):
        raise Refused(f"{config['template']['version_file']} at {head[:8]} holds {version}, which is not above "
                      f"the newest tag {existing[0]}; bump it in the release-prep PR")
    tag = f"{series}-v{version}"
    if not template_documented(repo, config, head, version):
        raise Refused(template_no_section(config, head, tag, version))


def template_changes(config: dict, files: list[str]) -> list[str]:
    """Template mode: the files of a reviewed..head diff beyond the template's release files."""
    tpl = config["template"]
    record = re.escape(config["review_record"]).replace(re.escape("{pr}"), r"\d+")
    return [f for f in files if f not in (tpl["version_file"], tpl["changelog"]) and not re.fullmatch(record, f)]


def plan_template(repo: Path, config: dict, sha: str, past: bool, default: str) -> list[str]:
    series = config["template"]["series"]
    version = template_version(repo, config, sha)
    tag = f"{series}-v{version}"
    documented = template_documented(repo, config, sha, version)
    if past:
        return [tag] if plan_past(repo, series, version, sha, documented, False,
                                  template_no_section(config, sha, tag, version), default) else []
    names, existing = series_tags(repo, series)
    if tag in names:
        peeled = tag_commit(repo, tag)
        if peeled == sha:
            return []  # this release was already tagged (a rerun)
        raise Refused(f"{tag} already exists on origin on {peeled[:8]}, not on {sha[:8]}; check it by hand, never move a tag")
    if existing and vtuple(version) <= vtuple(existing[0][len(series) + 2:]):
        raise Refused(f"{series}: version {version} at {sha[:8]} is not above its newest tag {existing[0]}")
    if not documented:
        raise Refused(template_no_section(config, sha, tag, version))
    return [tag]


def pre_merge(repo: Path, config: dict, pr: int, branches: tuple, config_file: Path) -> str:
    integration, default = branches
    template = "template" in config
    if template:
        require_template_repo(repo)
    data = pr_view(repo, pr, branches)
    if data.get("state") != "OPEN":
        raise Refused(f"#{pr} is {data.get('state')}, not OPEN")
    head = data["headRefOid"]
    git(repo, "fetch", "-q", "origin", default, integration, "--tags")
    if git(repo, "rev-parse", f"origin/{integration}").strip() != head:
        raise Refused(f"origin/{integration} is not the release PR's head; fetch again or ask the user")
    record_path = config["review_record"].format(pr=pr)
    record = show(repo, head, record_path)
    m = RECORD_HEAD.search(record or "")
    if not m:
        raise Refused(f"{record_path} is not on {integration} or names no HEAD_SHA "
                      f"(run /dev-brain:release-review {pr}, Step 12d)")
    reviewed = git(repo, "rev-parse", m.group(1)).strip()
    moved = [f for f in git(repo, "diff", "-z", "--name-only", "--no-renames", reviewed, head).split("\0") if f]
    if template:  # the components' version files and CHANGELOG are content here
        other = template_changes(config, moved)
    else:
        other = release_bump.non_release_changes(repo, config, moved, reviewed, head)  # version files: version string only
    if other:
        raise Refused(f"{integration} moved after the review ({reviewed[:8]}): {', '.join(other[:8])}; "
                      f"rerun /dev-brain:release-review {pr}")
    if template:
        template_pre_merge(repo, config, head)
        return head
    tmp = Path(tempfile.mkdtemp(prefix="release_tag_"))
    try:
        git(repo, "worktree", "add", "-q", "--detach", str(tmp / "head"), head)
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            # The same consumer config this run loaded, applied to the head's tree.
            rc = release_bump.main(["--release-pr", str(pr), "--check", "--root", str(tmp / "head"),
                                    "--config", str(config_file)])
        if rc != 0:
            raise Refused(f"release_bump.py --check on {head[:8]} exited {rc}:\n{out.getvalue().strip()}")
    finally:
        subprocess.run(["git", "worktree", "remove", "--force", str(tmp / "head")], cwd=repo, capture_output=True)
        shutil.rmtree(tmp, ignore_errors=True)
    return head


def ruleset_covers(repo: Path, apps: list[str]) -> None:
    listing = gh_json(repo, "api", "repos/{owner}/{repo}/rulesets")
    if not isinstance(listing, list):
        raise Refused("the rulesets API did not return a list")
    covered: set[str] = set()
    for item in listing:
        if not isinstance(item, dict) or item.get("target") != "tag":
            continue
        full = gh_json(repo, "api", f"repos/{{owner}}/{{repo}}/rulesets/{int(item['id'])}")
        # Judge the full ruleset only, and fail closed on every field: a field the token cannot
        # see (bypass_actors needs admin read) counts as not protected (#1879 re-review).
        if not isinstance(full, dict) or full.get("target") != "tag" or full.get("enforcement") != "active":
            continue
        # Field names and values below are GitHub's rulesets API.
        if not isinstance(full.get("bypass_actors"), list) or full["bypass_actors"]:
            continue
        if full.get("current_user_can_bypass") != "never":
            continue
        rules = full.get("rules")
        if not isinstance(rules, list) or not NEEDED_RULES <= {r.get("type") for r in rules if isinstance(r, dict)}:
            continue
        names = (full.get("conditions") or {}).get("ref_name") or {}
        include, exclude = names.get("include") or [], names.get("exclude") or []
        # Any exclude can leave some versions unprotected (`<app>-v0.2.*`), and which ones is
        # not decidable from a sample: a ruleset with an exclude counts as not covering (B3).
        if not isinstance(include, list) or exclude:
            continue
        covered |= {a for a in apps if f"refs/tags/{a}-v*" in include or "~ALL" in include}
    missing = [a for a in apps if a not in covered]
    if missing:
        raise Refused("no active tag ruleset (update, deletion and force push restricted, no bypass actors) covers "
                      + ", ".join(f"refs/tags/{a}-v*" for a in missing) + "; ask the user to create it (.claude/rules/merge-gates.md)")


def plan_tags(repo: Path, config: dict, pr: int, sha: str, past: bool = False, default: str = "") -> list[str]:
    changelog = show(repo, sha, config["changelog"]) or ""
    tags = []
    for app, comp in config["components"].items():
        versions = set()
        for f in comp["files"]:
            text = show(repo, sha, f["path"]) or ""
            span = release_bump.version_span(f["kind"], text, f.get("package", ""))
            versions.add(text[span[0]:span[1]] if span else None)
        if len(versions) != 1 or not release_bump.VERSION.fullmatch(str(next(iter(versions)))):
            raise Refused(f"{app}: version files at {sha[:8]} disagree or hold no X.Y.Z: {sorted(map(str, versions))}")
        version = versions.pop()
        # Origin's tags, never local ones: a tag left behind by a failed push is not released.
        remote = git(repo, "ls-remote", "--tags", "--refs", "origin", f"refs/tags/{app}-v*")
        names = [line.split("\t")[1][len("refs/tags/"):] for line in remote.splitlines() if "\t" in line]
        existing = sorted((n for n in names if release_bump.VERSION.fullmatch(n[len(app) + 2:])),
                          key=lambda n: tuple(map(int, n[len(app) + 2:].split("."))), reverse=True)
        latest = existing[0][len(app) + 2:] if existing else None
        tag = f"{app}-v{version}"
        listed = re.search(rf"^## .*\b{re.escape(tag)}\b.*\(.*release #{pr}\)\s*$", changelog, re.M)
        if past:
            if plan_past(repo, app, version, sha, bool(listed), True,
                         f"{config['changelog']} at {sha[:8]} has no section for {tag} and release #{pr}", default):
                tags.append(tag)
            continue
        if latest == version:
            if listed:  # this release is meant to tag it: it must already be on the merge commit
                peeled = git(repo, "ls-remote", "--tags", "origin", f"refs/tags/{tag}^{{}}").split("\t")[0].strip()
                if peeled != sha:
                    raise Refused(f"{tag} already exists on origin on {peeled[:8] or 'an unknown commit'}, not on {sha[:8]}; "
                                  "check it by hand, never move a tag")
            continue  # unchanged app keeps its tag, or this release was already tagged (a rerun)
        if latest and tuple(map(int, version.split("."))) < tuple(map(int, latest.split("."))):
            raise Refused(f"{app}: version {version} at {sha[:8]} is below its newest tag {existing[0]}")
        if tag in names:
            raise Refused(f"{tag} already exists on origin")
        if not listed:
            raise Refused(f"{config['changelog']} at {sha[:8]} has no section for {tag} and release #{pr}")
        tags.append(tag)
    return tags


def tag_release(repo: Path, config: dict, pr: int, release_sha: str, push: bool, branches: tuple,
                past: bool = False) -> list[str]:
    default = branches[1]
    template = "template" in config
    if template:
        require_template_repo(repo)
    data = pr_view(repo, pr, branches)
    if data.get("state") != "MERGED":
        raise Refused(f"#{pr} is {data.get('state')}, not MERGED")
    if data.get("headRefOid") != release_sha:
        raise Refused(f"#{pr} merged head {str(data.get('headRefOid'))[:8]} is not the checked RELEASE_SHA {release_sha[:8]}")
    sha = (data.get("mergeCommit") or {}).get("oid", "")
    git(repo, "fetch", "-q", "origin", default, "--tags")
    if past:  # an older release: on the default branch's own (first-parent) history, not a side branch
        chain = git(repo, "rev-list", "--first-parent", f"origin/{default}").split()
        if not re.fullmatch(r"[0-9a-f]{40}", str(sha)) or sha not in chain:
            raise Refused(f"#{pr}'s merge commit {str(sha)[:8]} is not on origin/{default}'s first-parent history; ask the user")
    elif not sha or git(repo, "rev-parse", f"origin/{default}").strip() != sha:
        raise Refused(f"#{pr}'s merge commit {sha[:8]} is not origin/{default}'s tip; ask the user")
    if template:
        ruleset_covers(repo, [config["template"]["series"]])
        tags = plan_template(repo, config, sha, past, default)
    else:
        ruleset_covers(repo, list(config["components"]))
        tags = plan_tags(repo, config, pr, sha, past, default)
    if not tags or not push:
        return tags
    message = f"Release #{pr}, review {config['review_record'].format(pr=pr)}"
    for tag in tags:
        local = subprocess.run(["git", "rev-parse", "-q", "--verify", f"refs/tags/{tag}"], cwd=repo,
                               capture_output=True, text=True)
        if local.returncode == 0:  # left by an earlier failed push: reuse it only if it is this release's
            kind = git(repo, "cat-file", "-t", f"refs/tags/{tag}").strip()
            target = git(repo, "rev-parse", f"refs/tags/{tag}^{{commit}}").strip()
            body = git(repo, "for-each-ref", "--format=%(contents)", f"refs/tags/{tag}").strip()
            if kind != "tag" or target != sha or body != message:
                raise Refused(f"a local {tag} exists but is not this release's annotated tag on {sha[:8]} "
                              f"(message {message!r}); check it by hand")
        else:
            git(repo, "tag", "-a", tag, sha, "-m", message)
    try:
        # --no-follow-tags: never carry another annotated tag along (push.followTags=true would)
        git(repo, "-c", "push.followTags=false", "push", "--no-follow-tags", "origin", *[f"refs/tags/{t}" for t in tags])
    except Refused as err:
        raise Refused(f"{', '.join(tags)} created locally on {sha[:8]} but NOT pushed ({err}); "
                      "fix the cause and rerun (the local tags are reused)") from err
    remote = git(repo, "ls-remote", "--tags", "origin", *[f"refs/tags/{t}^{{}}" for t in tags])
    peeled = {line.split("\t")[1][len("refs/tags/"):-3]: line.split("\t")[0] for line in remote.splitlines() if "\t" in line}
    wrong = [t for t in tags if peeled.get(t) != sha]
    if wrong:
        raise Refused(f"origin does not show {', '.join(wrong)} on {sha[:8]}; check by hand, never move a tag")
    return tags


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--release-pr", type=int, required=True)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--pre-merge", action="store_true")
    mode.add_argument("--tag", action="store_true")
    parser.add_argument("--release-sha", help="--tag: the RELEASE_SHA --pre-merge printed")
    parser.add_argument("--push", action="store_true", help="--tag: create and push the tags (default: dry run)")
    parser.add_argument("--past", action="store_true",
                        help="--tag: the merge commit may be an older commit on the default branch's first-parent history")
    parser.add_argument("--root", "--repo", dest="root",
                        help="the consumer checkout (default: git top level of the current directory)")
    parser.add_argument("--config", help=f"default: <root>/{release_config.CONFIG_REL}")
    args = parser.parse_args(argv)
    if args.tag and not (args.release_sha and re.fullmatch(r"[0-9a-f]{40}", args.release_sha)):
        parser.error("--tag needs --release-sha <40-hex RELEASE_SHA from --pre-merge>")
    if args.past and not args.tag:
        parser.error("--past is only for --tag")
    try:
        repo = release_config.resolve_root(args.root)
        config_file = release_config.config_path(repo, args.config).resolve()
        config = release_config.load(repo, str(config_file), need=("release",))
        branches = release_config.branches(repo)
        if "template" in config:  # template mode does not run release_bump.py, which checks the paths otherwise
            bad = release_config.unsafe_paths(repo, config)
            if bad:
                raise release_config.ConfigError(f"{config_file}: path(s) outside the repo, under .git, symlinked or "
                                                 f"untracked: {', '.join(bad)}")
    except release_config.ConfigError as err:
        print(f"release_tag: {err}", file=sys.stderr)
        return 2
    try:
        if args.pre_merge:
            head = pre_merge(repo, config, args.release_pr, branches, config_file)
            print(f"PRE-MERGE OK for #{args.release_pr}\nRELEASE_SHA={head}")
            return 0
        if "template" in config:
            print(f"template mode (series {config['template']['series']}): component tags are never planned")
        tags = tag_release(repo, config, args.release_pr, args.release_sha, args.push, branches, args.past)
    except Refused as err:
        print(f"REFUSED: {err}")
        return 2
    if not tags and "template" in config:
        print("nothing to tag: the template tag is already on the merge commit")
    elif not tags:
        print("no app's version moved: nothing to tag")
    else:
        print(("tagged and pushed: " if args.push else "would tag (dry run; --push to create): ") + ", ".join(tags))
    return 0


if __name__ == "__main__":
    sys.exit(main())
