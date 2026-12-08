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

Every mode: origin's branches are read by full name (refs/remotes/origin/<branch>, fetched with
explicit refspecs; a tag named `origin/<branch>` never stands in), a commit id from the review
record or the API must name a commit (not a tag or branch of that name); every gh call names
origin's <owner>/<repo> (from remote.origin.url; another remote is never asked); the GitHub
repository's `is_template` is read and must match the mode (template mode only in a template
repository, component mode never in one; a failed read is a refusal); and the release config
must be byte for byte the one committed at the PR head (--pre-merge), the merge commit (--tag)
or origin/main's current tip (--tag --past), so a working-tree edit never changes the plan (a --config outside the repository is a
dry run only). An unexpected error prints its class name only and exits 2.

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
  merge commit, and the review record must be there (a regular file naming a HEAD_SHA that is a
  commit and an ancestor of the merge commit); the release config is today's (above). A
  component whose version is the same at the merge commit's first parent did not move in that
  release and is skipped, tagged or not. A tag that exists already is never moved; a new tag
  below an existing one of its series goes only on a commit strictly older than the
  next-higher tag's commit and strictly newer than the next-lower one's, so tags rise along
  history.

TEMPLATE MODE (the config has `template`; release_config.py): a GitHub template repository
  (`is_template` true, read through the API, else refused) tags only `<series>-vX.Y.Z`, never a
  component (its components' version files and CHANGELOG are content its apps inherit), and
  never runs release_bump.py. --pre-merge: the same PR and review-record checks, where the head
  may differ from the record's HEAD_SHA only in the template version file, the template
  changelog and this PR's own review record; the version file at the head (kind "plain": X.Y.Z
  and one newline, 1-9 digits a part) is above the series' newest tag on origin; and the
  template changelog has a closed section for it (closed_section: a `## ` heading led by
  `X.Y.Z` or the tag name, outside fences and comments; not Unreleased). No
  `release #N` is required: the merge commit binds the tag to the release. --tag: the same PR
  checks, the ruleset on `refs/tags/<series>-v*`, and one tag from the version file at the
  merge commit under the component rules (on this commit already: nothing to do; elsewhere,
  below the newest, or missing its changelog section: refused).

Usage (from the consumer's main checkout):
    python3 ${CLAUDE_PLUGIN_ROOT}/scripts/release/release_tag.py --release-pr <N> --pre-merge
    python3 ${CLAUDE_PLUGIN_ROOT}/scripts/release/release_tag.py --release-pr <N> --tag --release-sha <SHA> [--past] [--push]
<SHA>, for a normal --tag, is exactly the RELEASE_SHA that --pre-merge printed. --tag refuses unless
the merged PR's headRefOid equals it: that equality is the only link between what --pre-merge
checked and what merged. When the tagger refuses because the merged head differs, stop and ask the
user; never re-read headRefOid after the merge to make it pass (it always equals the merged head, so
a head --pre-merge never checked would be tagged). Only for --tag --past (a release that was not
pre-merge checked when it merged) is <SHA> read from the merged PR's headRefOid
(`gh pr view <N> --json headRefOid`). It is never the merge commit and never the review record's
HEAD_SHA (an earlier head, before the version and CHANGELOG commits).
What reads the record: --pre-merge requires the PR head to differ from the record's HEAD_SHA only
in release files (above); --tag --past requires the record at the merge commit to name a HEAD_SHA
that is an ancestor of the merge commit; a plain --tag does not read the record.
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

# The review record's reviewed head: a list line `- HEAD_SHA ...: \`<id>\``, or a table row
# `| HEAD_SHA | <id> ... |` (the id bare or in backticks, first in its cell). A record that keeps
# several versions lists the current one first: the first such line in the file counts.
RECORD_HEAD = re.compile(r"^(?:- HEAD_SHA[^`\n]*`([0-9a-f]{7,40})`"
                         r"|\|[ \t]*HEAD_SHA[ \t]*\|[ \t]*`?([0-9a-f]{7,40})`?(?![0-9A-Za-z])[^\n]*\|[ \t]*$)", re.M)


def record_head(text: str) -> str | None:
    m = RECORD_HEAD.search(text)
    return (m.group(1) or m.group(2)) if m else None
# X.Y.Z with ASCII digits and 1 to 9 per part: a version read from a file or a tag name on
# origin (anything longer or another script's digits is no version, never an int() of it).
VERSION = re.compile(r"[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}")
FENCE = re.compile(r" {0,3}(`{3,}|~{3,})(.*)$")
# A not-yet-released marker after the version in a changelog heading: the word, in any case, not
# part of a longer or hyphenated word (`unreleased-notes` in prose is not one).
UNRELEASED = re.compile(r"(?<![A-Za-z0-9_-])(?:unreleased|wip)(?![A-Za-z0-9_-])", re.I)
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


def pr_view(repo: Path, slug: str, pr: int, branches: tuple) -> dict:
    integration, default = branches
    data = gh_json(repo, "pr", "view", str(pr), "--json",
                   "number,state,baseRefName,headRefName,headRefOid,mergeCommit", "-R", slug)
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


def remote_ref(branch: str) -> str:
    """Origin's branch by its full name: a short `origin/<branch>` resolves a tag of that
    name (refs/tags/origin/<branch>) before the remote-tracking ref."""
    return f"refs/remotes/origin/{branch}"


def fetch(repo: Path, *branches: str) -> None:
    """Fetch the branches into their remote-tracking refs with explicit refspecs (a narrowed or
    stale remote.origin.fetch cannot leave them old) and origin's tags."""
    git(repo, "fetch", "-q", "origin", *[f"+refs/heads/{b}:{remote_ref(b)}" for b in branches], "--tags")


def tip(repo: Path, branch: str) -> str:
    return git(repo, "rev-parse", "-q", "--verify", f"{remote_ref(branch)}^{{commit}}").strip()


def resolve_commit(repo: Path, hexid: str, what: str) -> str:
    """The full id of the commit a 7-40 hex id taken from a file or the API abbreviates; a tag
    or branch that happens to carry that name never stands in for it."""
    if not re.fullmatch(r"[0-9a-f]{7,40}", str(hexid)):
        raise Refused(f"{what} is not a 7-40 hex commit id")
    proc = subprocess.run(["git", "rev-parse", "-q", "--verify", f"{hexid}^{{commit}}"], cwd=repo,
                          capture_output=True, text=True)
    full = proc.stdout.strip()
    if proc.returncode or not re.fullmatch(r"[0-9a-f]{40}", full) or not full.startswith(hexid):
        raise Refused(f"{what} {hexid} names no commit here (a tag or branch of that name does not count)")
    return full


def check_repo_mode(repo: Path, slug: str, template: bool) -> None:
    """Template mode only in a GitHub template repository (an app created from the template
    inherits its config, and the key alone must never switch the app's tagging off); component
    mode never in one (a template repository must use template mode). Fail closed: a gh error,
    a non-JSON answer or a missing field is a refusal."""
    data = gh_json(repo, "api", f"repos/{slug}")
    flag = data.get("is_template") if isinstance(data, dict) else None
    if template:
        if flag is not True:
            raise Refused("release.config.json has `template`, but this repository is not a GitHub template repository "
                          "(is_template is not true); an app created from the template removes the `template` key")
    elif not isinstance(flag, bool):
        raise Refused(f"cannot read is_template of {slug} through the API; ask the user")
    elif flag:
        raise Refused(f"{slug} is a GitHub template repository (is_template true) but release.config.json has no "
                      "`template`: a template repository must use template mode")


def require_committed_config(repo: Path, config_file: Path, config_rel: str | None, sha: str, what: str) -> None:
    """The plan comes from the config committed at `sha` (the PR head or the merge commit), never
    from a working-tree edit: the working-tree file must be byte for byte that one."""
    if config_rel is None:
        raise Refused("the release config is outside the repository (--config): --pre-merge and --push read "
                      "only a config committed in it")
    committed = blob_at(repo, sha, config_rel)
    try:
        current = config_file.read_bytes()
    except OSError:
        current = None
    if committed is None or current != committed:
        raise Refused(f"the release config {config_rel} in the working tree is not the one committed at {sha[:8]} "
                      f"({what}); the plan reads only the committed config: make the working-tree file that "
                      "committed one (git checkout it, or commit the change through a PR first), or ask the user")


def plain_version(data: bytes | None) -> str | None:
    """Kind "plain": the whole file is X.Y.Z (ASCII, no leading zero) and at most one trailing
    newline; anything else is no version."""
    if data is None or not data.isascii():
        return None
    text = data.decode("ascii")
    text = text[:-1] if text.endswith("\n") else text
    if not VERSION.fullmatch(text) or any(len(p) > 1 and p[0] == "0" for p in text.split(".")):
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


def _code_span_end(line: str, at: int) -> int:
    """At a run of backticks starting at `at`: the index just past the run of exactly as many
    backticks that closes it on the same line, or -1 when none does (the run is then literal)."""
    n = len(line) - len(line[at:].lstrip("`"))
    run = line[at:n]
    i = n
    while True:
        i = line.find(run, i)
        if i < 0:
            return -1
        j = i + len(run)
        if j < len(line) and line[j] == "`":  # a longer run: skip all of it
            i = len(line) - len(line[j:].lstrip("`"))
            continue
        return j


def _scan_comments(line: str, in_comment: bool, code_spans: bool) -> tuple[str, bool]:
    """(the part of the line outside HTML comments, whether a comment is still open after it).
    `<!--` opens a comment only outside an inline code span (when code_spans: Markdown text, not
    raw HTML), and a span is only one closed on the same line."""
    rest, shown = line, ""
    while True:
        if in_comment:
            end = rest.find("-->")
            if end < 0:
                return shown, True
            rest, in_comment = rest[end + 3:], False
            continue
        start = rest.find("<!--")
        tick = rest.find("`") if code_spans else -1
        if 0 <= tick and (start < 0 or tick < start):
            close = _code_span_end(rest, tick)
            if close < 0:  # literal backticks
                close = len(rest) - len(rest[tick:].lstrip("`"))
            shown, rest = shown + rest[:close], rest[close:]
            continue
        if start < 0:
            return shown + rest, False
        shown, rest, in_comment = shown + rest[:start], rest[start + 4:], True


# CommonMark HTML blocks: type 1 (<pre>, <script>, <style>, <textarea>) runs to the line holding
# its closing tag; any other tag at the line start (types 6 and 7, read wider than the spec: an
# extra hidden heading only refuses) runs to a blank line; types 3-5 (<?, <!X, <![CDATA[) run to
# their end marker.
HTML_RAW = re.compile(r" {0,3}<(pre|script|style|textarea)(?=[\s>]|$)", re.I)
HTML_TAG = re.compile(r" {0,3}</?[A-Za-z]")
HTML_OTHER = ((re.compile(r" {0,3}<\?"), "?>"), (re.compile(r" {0,3}<!\[CDATA\["), "]]>"),
              (re.compile(r" {0,3}<![A-Za-z]"), ">"))


def headings(text: str):
    """The `## ` lines a reader sees. Lines end at a newline only (`\\r\\n` counts as one; a form
    feed, U+2028 or other separator stays inside its line, which then holds no heading or one
    closed_section refuses). None inside a fenced code block (``` or ~~~, closed by the same
    character at least as long, nothing after it), an HTML comment (`<!-- -->`, across lines; an
    unclosed one hides the rest; `<!--` inside an inline code span is text) or an HTML block
    (above); a comment inside a heading is cut out."""
    fence, in_comment, block = None, False, None
    for line in text.replace("\r\n", "\n").split("\n"):
        if fence:
            m = FENCE.match(line)
            if m and m.group(1)[0] == fence[0] and len(m.group(1)) >= len(fence) and not m.group(2).strip():
                fence = None
            continue
        began_hidden = in_comment
        shown, in_comment = _scan_comments(line, in_comment, code_spans=block is None and not began_hidden)
        if block is not None:  # inside an HTML block: raw HTML, never a heading
            if (block == "" and not line.strip()) or (block and block in line.lower()):
                block = None
            continue
        if began_hidden:
            continue
        m = FENCE.match(line)
        if m and not (m.group(1)[0] == "`" and "`" in m.group(2)):
            fence = m.group(1)
            continue
        raw = HTML_RAW.match(line)
        if raw:
            close = f"</{raw.group(1).lower()}>"
            block = None if close in line.lower()[raw.end():] else close
            continue
        other = next((end for pat, end in HTML_OTHER if pat.match(line)), None)
        if other is not None:
            block = None if other in line[line.index("<") + 2:] else other
            continue
        if HTML_TAG.match(line):
            block = "" if line.strip() else None
            continue
        if line.startswith("## "):
            yield shown


def closed_section(changelog: str, series: str, version: str) -> bool:
    """A `## ` heading (headings()) whose first token is `X.Y.Z` or `<series>-vX.Y.Z`, optionally
    in brackets, then a space, `(` or the line end; with no `unreleased` or `WIP` word (any case,
    anywhere) after the version (`## 0.2.0 [Unreleased]`, `## 0.2.0 (2026-12-01, unreleased)`);
    a hyphenated word such as `unreleased-notes` is not that word. `## Unreleased...` never
    counts (its first token is not the version). A heading with a non-ASCII or control
    character does not count."""
    for line in headings(changelog):
        if any(not c.isascii() or ord(c) < 32 or ord(c) == 127 for c in line):
            continue
        rest = line[3:]
        for token in (re.escape(version), re.escape(f"{series}-v{version}")):
            m = re.match(rf"(?:\[{token}\]|{token})(?=[ (]|$)", rest)
            if m:
                break
        else:
            continue
        if UNRELEASED.search(rest[m.end():]):
            continue
        return True
    return False


def series_tags(repo: Path, series: str) -> tuple[list[str], list[str]]:
    """(every tag name of the series on origin, the X.Y.Z ones newest first). Origin's tags, never
    local ones: a tag left behind by a failed push is not released."""
    remote = git(repo, "ls-remote", "--tags", "--refs", "origin", f"refs/tags/{series}-v*")
    names = [line.split("\t")[1][len("refs/tags/"):] for line in remote.splitlines() if "\t" in line]
    existing = sorted((n for n in names if VERSION.fullmatch(n[len(series) + 2:])),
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


def plan_past(repo: Path, series: str, version: str, sha: str, documented: bool,
              missing: str, default: str) -> bool:
    """--past: whether `<series>-v<version>` is to be created on the past merge commit `sha`.
    An existing tag is never moved: on `sha` it is a no-op; elsewhere it is refused (a
    component that did not move in that release never gets here: plan_tags skips it)."""
    names, existing = series_tags(repo, series)
    tag = f"{series}-v{version}"
    if tag in names:
        peeled = tag_commit(repo, tag)
        if peeled == sha:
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


def template_changes(config: dict, files: list[str], pr: int) -> list[str]:
    """Template mode: the files of a reviewed..head diff beyond the template's release files
    (its version file, its changelog and this release PR's own review record)."""
    tpl = config["template"]
    allowed = (tpl["version_file"], tpl["changelog"], release_config.record_path(config, pr))
    return [f for f in files if f not in allowed]


def plan_template(repo: Path, config: dict, sha: str, past: bool, default: str) -> list[str]:
    series = config["template"]["series"]
    version = template_version(repo, config, sha)
    tag = f"{series}-v{version}"
    documented = template_documented(repo, config, sha, version)
    if past:
        return [tag] if plan_past(repo, series, version, sha, documented,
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


def pre_merge(repo: Path, slug: str, config: dict, pr: int, branches: tuple, config_file: Path,
              config_rel: str | None) -> str:
    integration, default = branches
    template = "template" in config
    check_repo_mode(repo, slug, template)
    data = pr_view(repo, slug, pr, branches)
    if data.get("state") != "OPEN":
        raise Refused(f"#{pr} is {data.get('state')}, not OPEN")
    head = str(data.get("headRefOid") or "")
    fetch(repo, default, integration)
    if not re.fullmatch(r"[0-9a-f]{40}", head) or tip(repo, integration) != head:
        raise Refused(f"origin/{integration} is not the release PR's head; fetch again or ask the user")
    require_committed_config(repo, config_file, config_rel, head, "the PR head")
    record_path = release_config.record_path(config, pr)
    record = show(repo, head, record_path)
    named = record_head(record or "")
    if not named:
        raise Refused(f"{record_path} is not on {integration} or names no HEAD_SHA "
                      f"(run /dev-brain:release-review {pr}, Step 12d)")
    reviewed = resolve_commit(repo, named, f"{record_path}'s HEAD_SHA")
    moved = [f for f in git(repo, "diff", "-z", "--name-only", "--no-renames", reviewed, head).split("\0") if f]
    if template:  # the components' version files and CHANGELOG are content here
        other = template_changes(config, moved, pr)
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


def ruleset_covers(repo: Path, slug: str, apps: list[str]) -> None:
    listing = gh_json(repo, "api", f"repos/{slug}/rulesets")
    if not isinstance(listing, list):
        raise Refused("the rulesets API did not return a list")
    covered: set[str] = set()
    for item in listing:
        if not isinstance(item, dict) or item.get("target") != "tag":
            continue
        full = gh_json(repo, "api", f"repos/{slug}/rulesets/{int(item['id'])}")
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


def versions_at(repo: Path, comp: dict, sha: str) -> set:
    """The set of version strings a component's version files hold at a commit (None for a file
    with no version)."""
    versions = set()
    for f in comp["files"]:
        text = show(repo, sha, f["path"]) or ""
        span = release_bump.version_span(f["kind"], text, f.get("package", ""))
        versions.add(text[span[0]:span[1]] if span else None)
    return versions


def first_parent(repo: Path, sha: str) -> str | None:
    proc = subprocess.run(["git", "rev-parse", "-q", "--verify", f"{sha}^1^{{commit}}"], cwd=repo,
                          capture_output=True, text=True)
    out = proc.stdout.strip()
    return out if proc.returncode == 0 and re.fullmatch(r"[0-9a-f]{40}", out) else None


def component_listed(changelog: str, tag: str, pr: int) -> bool:
    """A real `## ` heading (headings(): none in a fence, comment or HTML block) that names `tag`
    as a whole token (not `admin-<tag>`, `<tag>-rc1` or `<tag>.1`), ends `(..., release #N)` and carries
    no `unreleased` or `WIP` word (closed_section's rule for the template changelog)."""
    section = re.compile(rf"## .*(?<![\w.-]){re.escape(tag)}(?![\w.-]).*\(.*release #{pr}\)\s*$")
    return any(section.match(line) and not UNRELEASED.search(line) for line in headings(changelog))


def plan_tags(repo: Path, config: dict, pr: int, sha: str, past: bool = False, default: str = "") -> list[str]:
    changelog = show(repo, sha, config["changelog"]) or ""
    parent = first_parent(repo, sha) if past else None
    tags = []
    for app, comp in config["components"].items():
        versions = versions_at(repo, comp, sha)
        if len(versions) != 1 or not VERSION.fullmatch(str(next(iter(versions)))):
            raise Refused(f"{app}: version files at {sha[:8]} disagree or hold no X.Y.Z: {sorted(map(str, versions))}")
        version = versions.pop()
        # Origin's tags, never local ones: a tag left behind by a failed push is not released.
        remote = git(repo, "ls-remote", "--tags", "--refs", "origin", f"refs/tags/{app}-v*")
        names = [line.split("\t")[1][len("refs/tags/"):] for line in remote.splitlines() if "\t" in line]
        existing = sorted((n for n in names if VERSION.fullmatch(n[len(app) + 2:])),
                          key=lambda n: vtuple(n[len(app) + 2:]), reverse=True)
        latest = existing[0][len(app) + 2:] if existing else None
        tag = f"{app}-v{version}"
        listed = component_listed(changelog, tag, pr)
        if past:
            if parent and versions_at(repo, comp, parent) == {version}:
                print(f"{app}: {version} did not move in this release (the same at the merge commit's first parent "
                      f"{parent[:8]}): skipped")
                continue
            if plan_past(repo, app, version, sha, bool(listed),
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
        if latest and vtuple(version) < vtuple(latest):
            raise Refused(f"{app}: version {version} at {sha[:8]} is below its newest tag {existing[0]}")
        if tag in names:
            raise Refused(f"{tag} already exists on origin")
        if not listed:
            raise Refused(f"{config['changelog']} at {sha[:8]} has no section for {tag} and release #{pr}")
        tags.append(tag)
    return tags


def tag_release(repo: Path, slug: str, config: dict, pr: int, release_sha: str, push: bool, branches: tuple,
                past: bool = False, config_file: Path | None = None, config_rel: str | None = None) -> list[str]:
    default = branches[1]
    template = "template" in config
    check_repo_mode(repo, slug, template)
    data = pr_view(repo, slug, pr, branches)
    if data.get("state") != "MERGED":
        raise Refused(f"#{pr} is {data.get('state')}, not MERGED")
    if data.get("headRefOid") != release_sha:
        raise Refused(f"#{pr} merged head {str(data.get('headRefOid'))[:8]} is not the checked RELEASE_SHA {release_sha[:8]}")
    sha = str((data.get("mergeCommit") or {}).get("oid") or "")
    fetch(repo, default)
    if past:  # an older release: on the default branch's own (first-parent) history, not a side branch
        chain = git(repo, "rev-list", "--first-parent", remote_ref(default)).split()
        if not re.fullmatch(r"[0-9a-f]{40}", sha) or sha not in chain:
            raise Refused(f"#{pr}'s merge commit {sha[:8]} is not on origin/{default}'s first-parent history; ask the user")
    elif not re.fullmatch(r"[0-9a-f]{40}", sha) or tip(repo, default) != sha:
        raise Refused(f"#{pr}'s merge commit {sha[:8]} is not origin/{default}'s tip; ask the user")
    if config_rel is None and not push:
        print("note: the release config is outside the repository (--config): a dry run only, --push refuses it")
    elif past:  # today's committed config (a later `template` block counts); the files are read at `sha`
        now = tip(repo, default)
        require_committed_config(repo, config_file or Path(), config_rel, now, f"origin/{default}'s tip, which --past reads")
    else:
        require_committed_config(repo, config_file or Path(), config_rel, sha, "the merge commit")
    if past:  # the release was reviewed: its record is at the merge commit (what --pre-merge read at the head)
        record_path = release_config.record_path(config, pr)
        named = record_head((blob_at(repo, sha, record_path) or b"").decode("utf-8", "replace"))
        if not named:
            raise Refused(f"{record_path} at the merge commit {sha[:8]} is missing, not a regular file or names no "
                          "HEAD_SHA: --past tags only a reviewed release; ask the user")
        reviewed = resolve_commit(repo, named, f"{record_path}'s HEAD_SHA at the merge commit {sha[:8]}")
        if not is_ancestor(repo, reviewed, sha):
            raise Refused(f"{record_path}'s HEAD_SHA {reviewed[:8]} is not an ancestor of the merge commit {sha[:8]}: "
                          "that review is not of this release; ask the user")
    if template:
        ruleset_covers(repo, slug, [config["template"]["series"]])
        tags = plan_template(repo, config, sha, past, default)
    else:
        ruleset_covers(repo, slug, list(config["components"]))
        tags = plan_tags(repo, config, pr, sha, past, default)
    if not tags or not push:
        return tags
    message = f"Release #{pr}, review {release_config.record_path(config, pr)}"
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
    """_main(), with a last resort: an unexpected error prints its class name only (never its
    message, which may carry consumer text) and exits 2, never 0."""
    try:
        return _main(argv)
    except Exception as exc:  # noqa: BLE001
        sys.stdout.flush()
        print(f"release_tag: internal error ({type(exc).__name__}); no detail is printed, nothing more was done",
              file=sys.stderr)
        return 2


def _main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--release-pr", type=int, required=True)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--pre-merge", action="store_true")
    mode.add_argument("--tag", action="store_true")
    parser.add_argument("--release-sha", help="--tag: exactly the RELEASE_SHA --pre-merge printed; if the merged "
                        "head differs, stop and ask the user, never re-read headRefOid to make it pass. Only with "
                        "--past (no pre-merge check at merge time): the merged PR's headRefOid. Never the merge "
                        "commit or the review record's HEAD_SHA")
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
        try:  # the config's path in the repository, checked against the committed one
            config_rel: str | None = config_file.relative_to(repo).as_posix()
        except ValueError:
            config_rel = None
        standard = release_config.CONFIG_REL.as_posix()
        if args.push and config_rel is not None and config_rel != standard:
            raise release_config.ConfigError(f"--push reads only the standard release config {standard}, not "
                                             f"{config_rel}: a dry run may name another one, a push may not")
        slug = release_config.origin_repo(repo)  # every gh call names origin's <owner>/<repo>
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
            head = pre_merge(repo, slug, config, args.release_pr, branches, config_file, config_rel)
            print(f"PRE-MERGE OK for #{args.release_pr}\nRELEASE_SHA={head}")
            return 0
        if "template" in config:
            print(f"template mode (series {config['template']['series']}): component tags are never planned")
        tags = tag_release(repo, slug, config, args.release_pr, args.release_sha, args.push, branches, args.past,
                           config_file, config_rel)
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
