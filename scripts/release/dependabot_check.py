#!/usr/bin/env python3
"""dependabot_check.py: may Claude merge this Dependabot PR into staging itself? (user ruling 2026-11-14)

Fail closed: every check below must pass, and any failed or odd API answer is a refusal
(exit 2, "merge #N?" for the user). Exit 0 prints AUTO-MERGE OK and the head SHA; the merge
itself still goes through the dev-brain plugin's wait-green.sh <pr> and --match-head-commit.

This script is the dev-brain plugin's; the data is the consumer's: the allowed files are
`dependabot_files` in the consumer's scripts/release/release.config.json (see release_config.py)
and the integration branch (written `staging` below) is GUARD_INTEGRATION_BRANCH in its
.claude/guard.conf. --root defaults to the git top level of the current directory. The bot and
committer identities below are GitHub's, the same in every repository, so they stay in code.

1. The PR was opened by Dependabot (`app/dependabot`, a bot) into `staging`.
2. The paginated file list (old and new names) is non-empty, its count equals `changedFiles`,
   and every path is one of `dependabot_files` (the components' manifests and lockfiles).
3. Commits (the PR author field names only who opened the PR, and anyone with push access can
   add commits to the branch). The commit set is what git finds between origin/staging and the
   head, and must equal the API's list (the API returns at most 250: more is refused). Every
   non-merge commit is authored by `dependabot[bot]` AND committed by GitHub itself (committer
   `web-flow`, `noreply@github.com`, signature verified, reason `valid`): git lets anyone set the
   author, and a commit pushed from a laptop is not committed by web-flow. Every merge commit is
   a clean merge (its tree equals what `git merge-tree` computes from its parents) whose other
   parent is already on origin/staging (an update-branch merge brings only staging in).
   Known limit, recorded not chased (#1888 review): a commit made through GitHub's own web UI or
   contents API can carry a forged author and a web-flow signature; that needs write access to
   the repo (the owner's), and the fresh security review of the diff is the second layer.
4. Versions, read from Dependabot's own `updated-dependencies:` metadata in its commit messages
   (the PR body is truncated on big groups): at least one `dependency-name` entry, and every
   entry carries an `update-type` of `version-update:semver-minor` or `-patch` (an entry with no
   update-type is a refusal, never skipped).
5. With --expect-sha, the head must be that SHA (re-run it with the SHA wait-green prints, so
   the merge is pinned to the commit this script checked).

Usage (from the consumer checkout):
    python3 ${CLAUDE_PLUGIN_ROOT}/scripts/release/dependabot_check.py <pr-number> [--expect-sha <sha>]
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import release_config  # noqa: E402  (the consumer's dependabot_files and guard.conf branch)

# GitHub facts (identical in every repository): Dependabot's PR author and commit author, and
# the committer GitHub itself signs web commits with.
DEPENDABOT_PR_AUTHOR = "app/dependabot"
DEPENDABOT_COMMIT_AUTHOR = "dependabot[bot]"
GITHUB_COMMITTER_LOGIN = "web-flow"
GITHUB_COMMITTER_EMAIL = "noreply@github.com"
ENTRY = re.compile(r"^- dependency-name:\s*(\S+)\s*$", re.M)
UPDATE = re.compile(r"^\s*update-type:\s*(\S+)\s*$", re.M)
MAX_API_COMMITS = 250


def update_types(message: str) -> list[tuple[str, str | None]]:
    """(dependency, update-type or None) for each entry of Dependabot's updated-dependencies block."""
    block = message.split("updated-dependencies:", 1)
    if len(block) < 2:
        return []
    body = block[1].split("\n...", 1)[0]
    starts = [m.start() for m in ENTRY.finditer(body)] + [len(body)]
    out = []
    for a, b in zip(starts, starts[1:]):
        part = body[a:b]
        name = ENTRY.match(part).group(1)
        kind = UPDATE.search(part)
        out.append((name, kind.group(1) if kind else None))
    return out


class Refused(Exception):
    pass


def run(repo: Path, *args: str) -> str:
    proc = subprocess.run(list(args), cwd=repo, capture_output=True, text=True)
    if proc.returncode:
        raise Refused(f"{' '.join(args[:4])} failed: {proc.stderr.strip()[:300]}")
    return proc.stdout


def check(repo: Path, slug: str, pr: int, expect: str | None, allowed: set[str], integration: str) -> str:
    """`slug` is origin's <owner>/<repo>: every gh call names it (gh never picks another remote)."""
    tracking = f"refs/remotes/origin/{integration}"  # full name: a tag `origin/<branch>` never stands in
    try:
        view = json.loads(run(repo, "gh", "pr", "view", str(pr), "--json", "state,author,baseRefName,headRefOid,changedFiles",
                              "-R", slug))
    except ValueError as err:
        raise Refused("gh pr view did not return JSON") from err
    if view.get("state") != "OPEN":
        raise Refused(f"#{pr} is {view.get('state')}, not OPEN")
    author = view.get("author") or {}
    if author.get("login") != DEPENDABOT_PR_AUTHOR or author.get("is_bot") is not True:
        raise Refused(f"#{pr} was not opened by Dependabot (author {author.get('login')!r})")
    if view.get("baseRefName") != integration:
        raise Refused(f"#{pr} is not into {integration} (base {view.get('baseRefName')!r})")
    head = view.get("headRefOid") or ""
    if not re.fullmatch(r"[0-9a-f]{40}", head):
        raise Refused("no head SHA")
    if expect and head != expect:
        raise Refused(f"the PR head {head[:8]} is not the expected {expect[:8]} (a push after the check)")

    listing = run(repo, "gh", "api", "--paginate", f"repos/{slug}/pulls/{pr}/files?per_page=100",
                  "--jq", ".[] | .filename, (.previous_filename // empty)").splitlines()
    files = [f for f in listing if f]
    names = run(repo, "gh", "api", "--paginate", f"repos/{slug}/pulls/{pr}/files?per_page=100",
                "--jq", ".[] | .filename").splitlines()
    if not files or len([n for n in names if n]) != view.get("changedFiles"):
        raise Refused(f"the file list is empty or its count differs from changedFiles ({view.get('changedFiles')})")
    other = sorted(set(files) - allowed)
    if other:
        raise Refused(f"#{pr} changes files outside the manifests and lockfiles: {', '.join(other[:8])}")

    commits = []
    for line in run(repo, "gh", "api", "--paginate", f"repos/{slug}/pulls/{pr}/commits?per_page=100",
                    "--jq", ".[]").splitlines():
        if line.strip():
            try:
                commits.append(json.loads(line))
            except ValueError as err:
                raise Refused("the commits API did not return JSON objects") from err
    if not commits or commits[-1].get("sha") != head:
        raise Refused("the commit list is empty or does not end at the PR head")

    run(repo, "git", "fetch", "-q", "origin", f"+refs/heads/{integration}:{tracking}", f"refs/pull/{pr}/head")
    if len(commits) >= MAX_API_COMMITS:
        raise Refused(f"{len(commits)} commits: the API list may be truncated at {MAX_API_COMMITS}")
    local = set(run(repo, "git", "rev-list", f"{tracking}..{head}").split())
    listed = {str(c.get("sha", "")) for c in commits}
    if local != listed:
        raise Refused(f"the API commit list ({len(listed)}) does not match the commits git finds "
                      f"between origin/{integration} and the head ({len(local)})")
    updates: list[tuple[str, str | None]] = []
    for c in commits:
        sha = str(c.get("sha", ""))
        parents = [str(p.get("sha", "")) for p in c.get("parents") or []]
        if not all(re.fullmatch(r"[0-9a-f]{40}", p) for p in parents):
            raise Refused(f"{sha[:8]}: the API names a parent that is not a 40-hex commit id")
        if len(parents) == 1:
            meta = c.get("commit") or {}
            sig = meta.get("verification") or {}
            genuine = ((c.get("author") or {}).get("login") == DEPENDABOT_COMMIT_AUTHOR
                       and (c.get("committer") or {}).get("login") == GITHUB_COMMITTER_LOGIN
                       and (meta.get("committer") or {}).get("email") == GITHUB_COMMITTER_EMAIL
                       and sig.get("verified") is True and sig.get("reason") == "valid")
            if not genuine:
                raise Refused(f"{sha[:8]} is not a verified Dependabot commit (author dependabot[bot], "
                              "committed by GitHub web-flow, signature valid)")
            updates += update_types(meta.get("message") or "")
        elif len(parents) == 2:
            merged = run(repo, "git", "merge-tree", "--write-tree", parents[0], parents[1]).split("\n")[0].strip()
            tree = run(repo, "git", "rev-parse", f"{sha}^{{tree}}").strip()
            if merged != tree:
                raise Refused(f"{sha[:8]} is not a clean merge (its tree differs from a plain merge of its parents)")
            on_integration = subprocess.run(["git", "merge-base", "--is-ancestor", parents[1], tracking],
                                            cwd=repo, capture_output=True).returncode == 0
            if not on_integration:
                raise Refused(f"{sha[:8]} merges in {parents[1][:8]}, which is not on origin/{integration}")
        else:
            raise Refused(f"{sha[:8]} has {len(parents)} parents")

    if not updates:
        raise Refused("no updated-dependencies metadata in the Dependabot commits")
    missing = [name for name, kind in updates if kind is None]
    if missing:
        raise Refused(f"{', '.join(sorted(set(missing)))} has no semver-minor or semver-patch update-type")
    bad = [kind for _, kind in updates if kind not in ("version-update:semver-minor", "version-update:semver-patch")]
    if bad:
        raise Refused(f"update types not semver-minor or semver-patch: {', '.join(sorted(set(map(str, bad))))}")
    return head


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("pr", type=int)
    parser.add_argument("--expect-sha", help="refuse unless the PR head is this SHA (the one wait-green printed)")
    parser.add_argument("--root", "--repo", dest="root",
                        help="the consumer checkout (default: git top level of the current directory)")
    parser.add_argument("--config", help=f"default: <root>/{release_config.CONFIG_REL} (its `dependabot_files`)")
    args = parser.parse_args(argv)
    try:
        repo = release_config.resolve_root(args.root)
        allowed = set(release_config.load(repo, args.config, need=("dependabot",))["dependabot_files"])
        integration = release_config.branches(repo)[0]
        slug = release_config.origin_repo(repo)
    except release_config.ConfigError as err:
        print(f"dependabot_check: {err} (merge #{args.pr}? for the user)", file=sys.stderr)
        return 2
    try:
        if args.expect_sha and not re.fullmatch(r"[0-9a-f]{40}", args.expect_sha):
            raise Refused("--expect-sha must be a 40-hex SHA")
        head = check(repo, slug, args.pr, args.expect_sha, allowed, integration)
    except Refused as err:
        print(f"REFUSED (merge #{args.pr}? for the user): {err}")
        return 2
    print(f"AUTO-MERGE OK for #{args.pr} at {head}; merge only through the dev-brain plugin's "
          f"scripts/ci/wait-green.sh {args.pr} (the absolute command its SessionStart hook prints) "
          "and its --match-head-commit line, after a fresh security review of this SHA is PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
