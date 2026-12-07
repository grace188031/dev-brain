#!/usr/bin/env python3
"""release_config.py: where the dev-brain plugin's release scripts read a consumer's values from.

The scripts (release_bump.py, release_tag.py, dependabot_check.py) live in the plugin; the data
lives in the consumer. Python 3 standard library only.

    root   = find_root()                          # git top level of the cwd (--root overrides)
    config = load(root, need=("release",))        # <root>/scripts/release/release.config.json
    integration, default = branches(root)         # from <root>/.claude/guard.conf

Every path in the config is relative to the root (never to the script): no leading `/`, no
`..`, nothing under `.git/`, no symlink, and every version file tracked by git.

Keys of scripts/release/release.config.json (start from the plugin's
scripts/release/release.config.example.json; keys starting with `_` are comments):

  changelog         REQUIRED for release_bump/release_tag. The changelog file, for example
                    "CHANGELOG.md". One section per release, newest first; may not exist yet.
  review_record     REQUIRED for release_bump/release_tag. The release review record, with
                    `{pr}` where the release PR number goes, for example
                    "plan_sync/reviews/release-{pr}.md" (what /dev-brain:release-review writes);
                    relative, no `..`, not under .git.
  components        REQUIRED for release_bump/release_tag. An object {name: component}; the name
                    is the tag series (`<name>-vX.Y.Z`, matching GUARD_RELEASE_TAG_ERE) and the
                    `<component>` of branch names. Each component has:
    paths           non-empty list of path prefixes, for example ["apps/web/"]; a PR whose diff
                    touches one counts for this component.
    files           non-empty list of version files, each {"path": ..., "kind": ...}; all must
                    hold the same X.Y.Z. A kind is one of:
      kind          "json" (a top-level "version" key, e.g. package.json), "pyproject" (the
                    `version =` of [project]), "dunder" (`__version__ = "..."`), "uvlock" (the
                    project's own [[package]] entry in uv.lock; needs `package`).
    package         the package name of a "uvlock" file's own entry.
  template          OPTIONAL; only in a GitHub template repository (an app created from it removes
                    it, and release_tag.py refuses it in a repository whose is_template is not
                    true). An object; with it, release_tag.py is in TEMPLATE MODE: it never tags a
                    component (the template's components and CHANGELOG are content its apps
                    inherit; `components` stays required and is validated as above) and never runs
                    release_bump.py; it tags only the template's own `<series>-vX.Y.Z`. Keys:
    series          the tag series, matching SAFE_NAME; not a component name, and neither tag
                    prefix `<series>-v` / `<component>-v` may start the other. Add it to
                    GUARD_RELEASE_TAG_ERE (for example `(frontend|backend|template)`) and its
                    `<series>-v*` to `releaseTagPatterns` in plan_sync/board.config.json (the tag
                    ruleset bootstrap.sh writes).
    version_file    the template's version file, kind "plain": the whole file is `X.Y.Z` and at
                    most one trailing newline (anything else is no version). Tracked by git; not
                    a component version file.
    changelog       the template's own changelog, for example "TEMPLATE_CHANGELOG.md"; may not
                    exist yet; not the `changelog` above nor a component version file. A
                    release's section is a `## ` heading whose first token is `X.Y.Z` or
                    `<series>-vX.Y.Z`, optionally in brackets (then a space, `(` or the line
                    end), outside code fences and HTML comments, plain ASCII; `## Unreleased...`
                    or `## X.Y.Z (unreleased)` does not count. No `release #N` is needed: the
                    release PR's merge commit binds the tag to the release.
  dependabot_files  REQUIRED for dependabot_check. The repo-relative manifests and lockfiles a
                    Dependabot PR may change and still be merged by Claude, for example
                    ["apps/web/package.json", "apps/web/pnpm-lock.yaml"]. Any other path is a
                    refusal ("merge #N?" for the user).

Values read from .claude/guard.conf (one source of truth with the hooks, same parsing: the
last `KEY=value` line wins, quotes stripped, an empty value means the default):

  GUARD_INTEGRATION_BRANCH  REQUIRED for release_tag and dependabot_check (release PRs are
                            <integration> -> <default>; Dependabot PRs target <integration>).
  GUARD_DEFAULT_BRANCH      default "main", as in the hooks.

The tag name `<component>-vX.Y.Z` is the plugin's convention; GUARD_RELEASE_TAG_ERE (the hooks'
matcher) must accept it. The release-prep branch `.../release-<N>-prep` is /dev-brain:save's.

Usage (a cheap validation, run by a consumer's backend CI; exit 0 OK, 2 a config error):
    python3 ${CLAUDE_PLUGIN_ROOT}/scripts/release/release_config.py --check [--root R] [--config C]
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path
from typing import Iterable, Optional

CONFIG_REL = Path("scripts/release/release.config.json")
GUARD_REL = Path(".claude/guard.conf")
KINDS = ("json", "pyproject", "dunder", "uvlock")
EXAMPLE = "the dev-brain plugin's scripts/release/release.config.example.json"
SAFE_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")
SAFE_BRANCH = re.compile(r"[A-Za-z0-9][A-Za-z0-9._/-]*")
# <owner>/<name> of a GitHub repository: the plugin's scripts/lib/plugin-install.sh
# PI_SLUG_STRICT_RE. origin_slug below accepts the URL forms its origin_slug does plus GitHub's
# documented ssh ports (22 on github.com, 443 on ssh.github.com); no host alias, no other port.
SLUG_STRICT = re.compile(r"[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_][A-Za-z0-9._-]*")
# Matched after strip_userinfo (ssh://git@github.com:22/... is ssh://github.com:22/... then).
GITHUB_PREFIXES = ("https://github.com/", "ssh://github.com/", "ssh://github.com:22/", "ssh://ssh.github.com:443/",
                   "git@github.com:", "git@ssh.github.com:")
GITHUB_FORMS = ("https://github.com/<owner>/<repo>", "ssh://git@github.com/<owner>/<repo>",
                "ssh://git@github.com:22/<owner>/<repo>", "ssh://git@ssh.github.com:443/<owner>/<repo>",
                "git@github.com:<owner>/<repo>", "git@ssh.github.com:<owner>/<repo>")


TEMPLATE_KEYS = ("series", "version_file", "changelog")


class ConfigError(ValueError):
    """The consumer's release configuration is missing, unreadable or incomplete."""


def find_root(start: Optional[Path] = None) -> Path:
    """The git top level of `start` (default: the cwd). Not a checkout: ConfigError."""
    base = Path(start) if start is not None else Path.cwd()
    try:
        run = subprocess.run(["git", "-C", str(base), "rev-parse", "--show-toplevel"],
                             capture_output=True, text=True, timeout=10, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError) as exc:
        raise ConfigError(f"cannot run git to find the repository root ({exc})") from exc
    if run.returncode or not run.stdout.strip():
        raise ConfigError(f"{base} is not inside a git repository: run from the consumer's checkout "
                          "or pass --root <consumer checkout>")
    return Path(run.stdout.strip()).resolve()


def resolve_root(root: Optional[str]) -> Path:
    return Path(root).resolve() if root else find_root()


def config_path(root: Path, path: Optional[str] = None) -> Path:
    return Path(path) if path else Path(root) / CONFIG_REL


def _relative(where: Path, key: str, value: object) -> str:
    if not isinstance(value, str) or not value:
        raise ConfigError(f"{where}: `{key}` must be a non-empty repo-relative path")
    return value


def load(root: Path, path: Optional[str] = None, need: Iterable[str] = ("release",)) -> dict:
    """The consumer's release.config.json, checked for the keys `need` names
    ("release": changelog, review_record, components; "dependabot": dependabot_files)."""
    where = config_path(root, path)
    try:
        raw = json.loads(where.read_text(encoding="utf-8"))
    except FileNotFoundError as exc:
        raise ConfigError(f"{where}: no release configuration. Each project keeps its own "
                          f"{CONFIG_REL}; start from {EXAMPLE}") from exc
    except OSError as exc:
        raise ConfigError(f"{where}: cannot read the release configuration ({exc.strerror or exc})") from exc
    except ValueError as exc:
        raise ConfigError(f"{where}: not valid JSON ({exc})") from exc
    if not isinstance(raw, dict):
        raise ConfigError(f"{where}: the top level must be a JSON object")
    need = tuple(need)
    if "release" in need:
        _relative(where, "changelog", raw.get("changelog"))
        record = _relative(where, "review_record", raw.get("review_record"))
        if "{pr}" not in record:
            raise ConfigError(f"{where}: `review_record` must contain {{pr}} (for example "
                              "\"plan_sync/reviews/release-{pr}.md\")")
        comps = raw.get("components")
        if not isinstance(comps, dict) or not comps:
            raise ConfigError(f"{where}: required key `components` is missing or empty: an object "
                              '{"<name>": {"paths": [...], "files": [{"path": ..., "kind": ...}]}}')
        for name, comp in comps.items():
            if not SAFE_NAME.fullmatch(name):
                raise ConfigError(f"{where}: component name {name!r} must match {SAFE_NAME.pattern} (it names the tag)")
            if not isinstance(comp, dict):
                raise ConfigError(f"{where}: `components.{name}` must be an object with `paths` and `files`")
            paths = comp.get("paths")
            if not isinstance(paths, list) or not paths or not all(isinstance(p, str) and p for p in paths):
                raise ConfigError(f"{where}: `components.{name}.paths` must be a non-empty list of path prefixes")
            files = comp.get("files")
            if not isinstance(files, list) or not files:
                raise ConfigError(f"{where}: `components.{name}.files` must be a non-empty list of version files")
            for i, f in enumerate(files):
                if not isinstance(f, dict):
                    raise ConfigError(f"{where}: `components.{name}.files[{i}]` must be an object")
                _relative(where, f"components.{name}.files[{i}].path", f.get("path"))
                if f.get("kind") not in KINDS:
                    raise ConfigError(f"{where}: `components.{name}.files[{i}].kind` must be one of "
                                      f"{', '.join(KINDS)} (got {f.get('kind')!r})")
                if f["kind"] == "uvlock" and not (isinstance(f.get("package"), str) and f["package"]):
                    raise ConfigError(f"{where}: `components.{name}.files[{i}].package` is required for kind uvlock "
                                      "(the project's own package name in uv.lock)")
        if "template" in raw:
            _template(where, raw)
    if "dependabot" in need:
        files = raw.get("dependabot_files")
        if not isinstance(files, list) or not files or not all(isinstance(p, str) and p for p in files):
            raise ConfigError(f"{where}: required key `dependabot_files` is missing or empty: the list of "
                              "manifests and lockfiles a Dependabot PR may change (for example "
                              '["apps/web/package.json", "apps/web/pnpm-lock.yaml"])')
    return raw


def _template(where: Path, raw: dict) -> None:
    """The optional `template` object (a template repository's own tag series)."""
    tpl = raw["template"]
    if not isinstance(tpl, dict):
        raise ConfigError(f"{where}: `template` must be an object with {', '.join(TEMPLATE_KEYS)}")
    unknown = [k for k in tpl if k not in TEMPLATE_KEYS and not str(k).startswith("_")]
    if unknown:
        raise ConfigError(f"{where}: `template` has unknown key(s) {unknown!r}; it takes {', '.join(TEMPLATE_KEYS)}")
    series = tpl.get("series")
    if not isinstance(series, str) or not SAFE_NAME.fullmatch(series):
        raise ConfigError(f"{where}: `template.series` {series!r} must match {SAFE_NAME.pattern} (it names the tag)")
    for name in raw["components"]:
        if series == name or f"{series}-v".startswith(f"{name}-v") or f"{name}-v".startswith(f"{series}-v"):
            raise ConfigError(f"{where}: `template.series` {series!r} collides with component {name!r} "
                              "(the same name or one tag prefix starts the other)")
    _relative(where, "template.version_file", tpl.get("version_file"))
    _relative(where, "template.changelog", tpl.get("changelog"))
    if tpl["changelog"] == raw["changelog"]:
        raise ConfigError(f"{where}: `template.changelog` must not be `changelog` ({raw['changelog']}): "
                          "the components' changelog is content the template's apps inherit")
    own = {f.get("path") for c in raw["components"].values() for f in c["files"]}
    if tpl["version_file"] in own or tpl["version_file"] in (raw["changelog"], tpl["changelog"]):
        raise ConfigError(f"{where}: `template.version_file` {tpl['version_file']!r} must be a file of its own, "
                          "not a component version file or a changelog")
    if tpl["changelog"] in own:
        raise ConfigError(f"{where}: `template.changelog` {tpl['changelog']!r} must be a file of its own, "
                          "not a component version file")


def record_path(config: dict, pr: int) -> str:
    """The review record of release PR `pr`: `review_record` with `{pr}` replaced (never
    str.format: any other brace in the path is literal)."""
    return config["review_record"].replace("{pr}", str(int(pr)))


def unsafe_paths(root: Path, config: dict) -> list:
    """The changelog and version-file paths that escape the root, sit under .git, are symlinks,
    or (version files only) are not tracked by git. The config is data: a path in it never
    reaches outside the consumer's checkout. With `template`, its version file and changelog
    are checked the same way (the version file tracked, the changelog may be new). The
    `review_record` pattern itself (the value, `{pr}` and all) must be relative, without `..`,
    and not under .git."""
    root = Path(root).resolve()
    record = config["review_record"]
    bad_record = [record] if (Path(record).is_absolute() or ".." in Path(record).parts
                              or Path(record).parts[:1] == (".git",)) else []
    paths = [config["changelog"]] + [f["path"] for c in config["components"].values() for f in c["files"]]
    may_be_new = {0}  # the changelog
    if isinstance(config.get("template"), dict):
        paths += [config["template"]["version_file"], config["template"]["changelog"]]
        may_be_new.add(len(paths) - 1)
    out = []
    for p in paths:
        target = root / p
        try:
            target.resolve().relative_to(root)
            inside = True
        except ValueError:
            inside = False
        if Path(p).is_absolute() or ".." in Path(p).parts or target.is_symlink() or not inside \
                or Path(p).parts[:1] == (".git",):
            out.append(p)
    inside_paths = [p for p in paths if p not in out]  # git refuses a pathspec outside the repo
    tracked = subprocess.run(["git", "-C", str(root), "ls-files", "-z", "--", *inside_paths],
                             capture_output=True, text=True)
    if tracked.returncode:
        raise ConfigError(f"git ls-files failed in {root}: {tracked.stderr.strip()}")
    known = set(tracked.stdout.split("\0"))
    out += [p for i, p in enumerate(paths) if i not in may_be_new and p not in known and p not in out]  # a changelog may be new
    return bad_record + out


def strip_userinfo(url: str) -> str:
    """The URL without the userinfo of a scheme://user:secret@host/path form (cut at the
    authority's LAST `@`; an `@` in the path stays): plugin-install.sh's strip_userinfo."""
    if "://" not in url:
        return url
    scheme, rest = url.split("://", 1)
    auth, sep, path = rest.partition("/")
    return f"{scheme}://{auth.rsplit('@', 1)[-1]}{sep}{path}"


def origin_slug(url: str) -> Optional[str]:
    """<owner>/<name> (lower case) of a GitHub URL of one of the GITHUB_FORMS, or None:
    plugin-install.sh's origin_slug plus the ssh port forms. The URL itself is never printed."""
    u = strip_userinfo(url)
    u = u[:-1] if u.endswith("/") else u
    u = u[:-4] if u.endswith(".git") else u
    for prefix in GITHUB_PREFIXES:
        if u.startswith(prefix):
            u = u[len(prefix):]
            return u.lower() if SLUG_STRICT.fullmatch(u) else None
    return None


def origin_repo(root: Path) -> str:
    """<owner>/<name> of the checkout's `origin` remote (remote.origin.url as configured), which
    every gh call of the release scripts names explicitly: gh never picks another remote."""
    try:
        run = subprocess.run(["git", "-C", str(root), "config", "--get", "remote.origin.url"],
                             capture_output=True, text=True, timeout=10, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError) as exc:
        raise ConfigError(f"cannot run git to read origin's URL ({type(exc).__name__})") from exc
    slug = origin_slug(run.stdout.rstrip("\n")) if run.returncode == 0 else None
    if not slug:
        raise ConfigError(f"{root}: origin is missing or not a GitHub URL of an accepted form "
                          f"({', '.join(GITHUB_FORMS)}, each optionally ending .git; the URL is not printed); "
                          "the release scripts name origin's <owner>/<repo> in every gh call")
    return slug


def guard_values(root: Path, key: str) -> list:
    """Every value of KEY in <root>/.claude/guard.conf, parsed like the hooks' guard_conf_all."""
    path = Path(root) / GUARD_REL
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except OSError:
        return []
    out = []
    for line in lines:
        m = re.match(rf"^\s*{re.escape(key)}\s*=\s*(.*)$", line)
        if not m:
            continue
        value = m.group(1)
        q = re.fullmatch(r"'(.*)'\s*(#.*)?", value) or re.fullmatch(r'"(.*)"\s*(#.*)?', value)
        out.append(q.group(1) if q else value.rstrip())
    return out


def guard_value(root: Path, key: str, default: str = "") -> str:
    """The last value of KEY, or the default when it is absent or empty (guard_conf_get)."""
    values = guard_values(root, key)
    return values[-1] if values and values[-1] else default


def branches(root: Path) -> tuple:
    """(integration, default) from the consumer's guard.conf."""
    where = Path(root) / GUARD_REL
    integration = guard_value(root, "GUARD_INTEGRATION_BRANCH")
    default = guard_value(root, "GUARD_DEFAULT_BRANCH", "main")
    if not integration:
        raise ConfigError(f"{where}: GUARD_INTEGRATION_BRANCH is unset or the file is missing; the release "
                          "scripts need it (release PRs are <integration> -> <default>, Dependabot PRs target "
                          "<integration>)")
    for key, value in (("GUARD_INTEGRATION_BRANCH", integration), ("GUARD_DEFAULT_BRANCH", default)):
        if not SAFE_BRANCH.fullmatch(value):
            raise ConfigError(f"{where}: {key}={value!r} is not a plain branch name")
    return integration, default


def main(argv: Optional[list] = None) -> int:
    parser = argparse.ArgumentParser(
        description="Validate a consumer's scripts/release/release.config.json and the guard.conf "
                    "values the dev-brain release scripts read.")
    parser.add_argument("--check", action="store_true", required=True,
                        help="check every key of the release config and GUARD_INTEGRATION_BRANCH")
    parser.add_argument("--root", help="the consumer checkout (default: git top level of the cwd)")
    parser.add_argument("--config", help=f"default: <root>/{CONFIG_REL}")
    args = parser.parse_args(argv)
    try:
        root = resolve_root(args.root)
        config = load(root, args.config, need=("release", "dependabot"))
        bad = unsafe_paths(root, config)
        if bad:
            raise ConfigError(f"{config_path(root, args.config)}: path(s) outside the repo, under .git, "
                              f"symlinked or untracked: {', '.join(bad)}")
        integration, default = branches(root)
    except ConfigError as err:
        print(f"release_config: {err}", file=sys.stderr)
        return 2
    tpl = config.get("template")
    print(f"CONFIG OK: {len(config['components'])} component(s) ({', '.join(config['components'])}), "
          f"{len(config['dependabot_files'])} Dependabot file(s), release PRs {integration} -> {default}"
          + (f", template series {tpl['series']}-v* ({tpl['version_file']}, {tpl['changelog']})" if tpl else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
