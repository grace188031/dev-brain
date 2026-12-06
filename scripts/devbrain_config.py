#!/usr/bin/env python3
"""devbrain_config.py: where the plugin's Python tools read a consumer's values from.

The tools live in the plugin, the data in the consumer. Nothing in the plugin names a
project, so every project value comes from the consumer's `plan_sync/board.config.json`,
read with `load_config(root)`. Python 3 standard library only.

    from devbrain_config import find_root, load_config, plan_dirs, TEMPLATES_DIR
    root = find_root()                    # git top level of the cwd, else the cwd
    cfg = load_config(root)               # <root>/plan_sync/board.config.json
    dirs = plan_dirs(cfg)                 # {"<component>": Path("<dir of its plan.json>"), ...}

`find_root(start=None)`: `git rev-parse --show-toplevel` run from `start` (default: the
current directory); the current directory when that is not a git checkout. Every CLI's
`--root` defaults to it, never to a path relative to the script.

`load_config(root, path=None)`: reads `<root>/plan_sync/board.config.json` (or `path`),
fills the defaults below and returns one dict. A missing file, invalid JSON, or a missing
or empty `plans` list raises `ConfigError` with the path in the message. The file is read like
every consumer file (`read_inside`): a regular UTF-8 file of at most READ_CAP bytes, and, when it lies
under the root (the default location always does), inside the root once symlinks are followed.
An explicit `path` outside the root (an operator's `--config`) is read as given, still capped
and regular-file only. Anything else is a `ConfigError` with a fixed reason, never the content.

Keys of board.config.json (every one but `plans` is optional):

  plans               REQUIRED. List of {"component": name, "path": "<dir>/plan.json"}; the
                      path is relative to the root (no leading `/`, no `..`). The component is
                      the plan's name in `--plan`, in qualified dependencies (`<component>/<id>`)
                      and in `GUARD_STOP_<name>` of `.claude/guard.conf`. The directory of each
                      path is the plan dir: `<plan dir>/stories/*.md`, `bugs/*.md`, `epics/*.md`.
  wipLimit            int, default 3. plan_board: in-progress cards above it raise the WIP banner
                      (equals `/dev-brain:autopilot --max-parallel`).
  titleDenyList       regex, default "" (matches nothing). plan_board: a story, bug or epic
                      title matching it is redacted on the board.
  releaseTagPatterns  list of glob patterns, default []. plan_board: the newest tag per pattern
                      defines the Released column (`git tag -l`).
  outputHtml          default "plan_sync/BOARD.html". plan_board's HTML output; must stay under
                      `plan_sync/`.
  outputMd            default "plan_sync/BOARD.md". plan_board's Markdown output; same rule.
  ghTimeoutSeconds    number, default 8. plan_board: `gh pr list` timeout; gh is optional.
  artifactUrl         default "". plan_board: the private page the board is republished to,
                      when there is one. A URL, never written into this repository.
  archDocs            list of doc paths relative to the root (no leading `/`, no `..`), default
                      the six of the plugin's arch-docs skill: plan_sync/ARCHITECTURE.md,
                      FLOWCHART.md, DATABASE.md, API_CONTRACT.md, SECURITY.md, LOGGING_CONTRACT.md.
                      plan_lint's arch-docs check: each must exist inside the root with a `# `
                      title. A project may add docs (ops runbooks) or drop one; [] switches the
                      existence check off (plan_lint prints a NOTICE).
  generators          object, merged over these defaults (a key the file omits keeps its default):
    schema            default null. prisma_to_mermaid: the schema file (Prisma schema language),
                      relative to the root. Unset: `--schema` is required.
    modelsDir         default null. The directory of the ORM model mirrors that the `schema`
                      skill keeps in step with `schema`; not read by the generators here.
    databaseDoc       default "plan_sync/DATABASE.md". prisma_to_mermaid: the doc whose
                      generated ER and enum blocks it rewrites. This key, `apiContractDoc` and
                      `authPins` must be paths relative to the root without `..` (like
                      `archDocs`); null or "" means the default.
    apiDir            default null. openapi_to_table: the API app directory put on sys.path
                      to import the app (`--api-dir`). Unset: the import runs from the root.
    apiContractDoc    default "plan_sync/API_CONTRACT.md". openapi_to_table: the doc whose
                      generated endpoint block it rewrites.
    pythonBin         default null. openapi_to_table: the interpreter that can import the app
                      (the app's virtualenv python), relative to the root or absolute. Unset: the
                      current interpreter.
    authPinsCheck     default False. openapi_to_table: when true, --check and the rewrite also
                      compare every route with authPins (off: the consumer\'s own pin test does it).
    authPins          default "plan_sync/api-auth-pins.json". openapi_to_table: the expected
                      auth alias per route (`{"routes": {"METHOD /path": "Alias"}}`), compared
                      with the live walk when the file exists.
    appModule         default "app.main:app". openapi_to_table: `module:attribute` of the app.
    authModule        default "app.auth". openapi_to_table: the module whose `Annotated`
                      aliases name the auth dependencies (`RequireJWT`, ...).
    importEnv         object, default {}. openapi_to_table: the only environment the app import
                      sees besides PATH, HOME, TMPDIR and LANG (mock providers, placeholder
                      secrets; never real values).
    inHandlerAuth     object, default {}. openapi_to_table: `{"METHOD /path": "label"}` for
                      routes that authenticate inside the handler (for example a webhook
                      signature), where no dependency shows it.

`plan_dirs(cfg)`: {component: Path(dirname of path)} in config order, relative to the root.

`inside(root, rel)`: the resolved path of `rel` when it is relative, has no `..` and resolves
(symlinks followed) inside the root, else None. plan_lint.py reads every consumer file through
`read_inside(root, rel, cap=READ_CAP)`, which uses it: (text, None) for a regular file inside the
root of at most `cap` bytes (opened without following a final symlink and without blocking, then
checked on the open descriptor) that decodes as strict UTF-8, else (None, a fixed reason: NOT_INSIDE,
the too-large reason, NOT_UTF8). A file is never decoded lossily, so a tool that writes back what it
read (plan_lint --fix) never writes a replacement character over a byte it could not decode.
The generators (prisma_to_mermaid, openapi_to_table) and plan_board still open their configured
paths directly.

Read caps: READ_CAP (1 MiB) for every consumer file but plan.json; PLAN_READ_CAP (8 MiB) for a
plan.json index (plan_lint passes it). Real indexes pass 300 KB and only grow, so the index has
its own, larger cap.

`TEMPLATES_DIR`: the plugin's `skills/plan-templates/` (plan.schema.json, STORY_TEMPLATE.md,
BUG_TEMPLATE.md, EPIC_TEMPLATE.md). The schema and templates are the plugin's, never the
consumer's.
"""

from __future__ import annotations

import copy
import json
import os
import stat
import subprocess
from pathlib import Path
from typing import Any, Optional

TEMPLATES_DIR = Path(__file__).resolve().parent.parent / "skills" / "plan-templates"
CONFIG_REL = Path("plan_sync") / "board.config.json"

GENERATOR_DEFAULTS: dict[str, Any] = {
    "schema": None,
    "modelsDir": None,
    "databaseDoc": "plan_sync/DATABASE.md",
    "apiDir": None,
    "apiContractDoc": "plan_sync/API_CONTRACT.md",
    "pythonBin": None,
    "authPins": "plan_sync/api-auth-pins.json",
    "authPinsCheck": False,
    "appModule": "app.main:app",
    "authModule": "app.auth",
    "importEnv": {},
    "inHandlerAuth": {},
}

DEFAULTS: dict[str, Any] = {
    "wipLimit": 3,
    "titleDenyList": "",
    "releaseTagPatterns": [],
    "outputHtml": "plan_sync/BOARD.html",
    "outputMd": "plan_sync/BOARD.md",
    "ghTimeoutSeconds": 8,
    "artifactUrl": "",
    "archDocs": [f"plan_sync/{d}.md" for d in
                 ("ARCHITECTURE", "FLOWCHART", "DATABASE", "API_CONTRACT", "SECURITY", "LOGGING_CONTRACT")],
}


# The generator keys that name a consumer file: validated like `archDocs` (null or "" = the default).
GENERATOR_PATH_KEYS = ("databaseDoc", "apiContractDoc", "authPins")

READ_CAP = 1 << 20  # a consumer file over 1 MiB is not read
PLAN_READ_CAP = 8 << 20  # a plan.json index over 8 MiB is not read (module docstring)
NOT_INSIDE = "is not a regular file inside the repository"
NOT_UTF8 = "is not valid UTF-8; not read"


def too_large(cap: int = READ_CAP) -> str:
    return f"is larger than {cap} bytes; not read"


TOO_LARGE = too_large(READ_CAP)


class ConfigError(ValueError):
    """board.config.json is missing, unreadable or lacks a required key."""


def find_root(start: Optional[os.PathLike] = None) -> Path:
    """The git top level of `start` (default: the cwd), else the cwd itself."""
    base = Path(start) if start is not None else Path.cwd()
    if not base.is_dir():
        base = base.parent
    try:
        run = subprocess.run(["git", "-C", str(base), "rev-parse", "--show-toplevel"],
                             capture_output=True, text=True, timeout=10, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError):
        run = None
    if run is not None and run.returncode == 0 and run.stdout.strip():
        return Path(run.stdout.strip()).resolve()
    return base.resolve()


def config_path(root: os.PathLike, path: Optional[os.PathLike] = None) -> Path:
    return Path(path) if path is not None else Path(root) / CONFIG_REL


def relative_ok(rel: Any) -> bool:
    """A non-empty path string relative to the root: no leading `/`, no `..`, no NUL."""
    if not isinstance(rel, str) or not rel or "\0" in rel:
        return False
    parts = Path(rel).parts
    return bool(parts) and not Path(rel).is_absolute() and ".." not in parts


def inside(root: os.PathLike, rel: Any) -> Optional[Path]:
    """The resolved path of `rel` when it stays inside the root once symlinks are followed, else None."""
    if not relative_ok(rel):
        return None
    base = Path(root).resolve()
    try:
        target = (base / rel).resolve()
        target.relative_to(base)
    except (OSError, ValueError, RuntimeError):
        return None
    return target if target != base else None


def read_regular(path: os.PathLike, follow: bool = False,
                 cap: int = READ_CAP) -> tuple[Optional[str], Optional[str]]:
    """(text, None) for a regular file of at most `cap` bytes that is valid UTF-8, else (None, a
    fixed reason).

    Opened first (O_NONBLOCK: a FIFO never blocks; O_NOFOLLOW unless `follow`), then the open
    descriptor is checked (fstat: a regular file, the size), so nothing is swapped in between.
    Decoded strictly: a byte that is not UTF-8 is NOT_UTF8, never a replacement character."""
    flags = os.O_RDONLY | getattr(os, "O_NONBLOCK", 0) | (0 if follow else getattr(os, "O_NOFOLLOW", 0))
    try:
        fd = os.open(path, flags)
    except FileNotFoundError:
        return None, "is missing"
    except (OSError, ValueError):
        return None, NOT_INSIDE
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            return None, NOT_INSIDE
        if st.st_size > cap:
            return None, too_large(cap)
        chunks, size = [], 0
        while size <= cap:
            chunk = os.read(fd, cap + 1 - size)
            if not chunk:
                break
            chunks.append(chunk)
            size += len(chunk)
    except OSError:
        return None, NOT_INSIDE
    finally:
        os.close(fd)
    if size > cap:
        return None, too_large(cap)
    try:
        return b"".join(chunks).decode("utf-8"), None
    except UnicodeDecodeError:
        return None, NOT_UTF8


def read_inside(root: os.PathLike, rel: Any, cap: int = READ_CAP) -> tuple[Optional[str], Optional[str]]:
    """(text, None) for a regular UTF-8 file inside the root of at most `cap` bytes (module
    docstring), else (None, a fixed reason)."""
    path = inside(root, rel)
    if path is None:
        return None, NOT_INSIDE
    return read_regular(path, cap=cap)


def _rel_under(root: os.PathLike, where: Path) -> Optional[str]:
    """`where` relative to the root when it lies under it (lexically, as given or resolved), else None."""
    absolute = Path(os.path.normpath(os.path.abspath(where)))
    for base in (Path(os.path.normpath(os.path.abspath(root))), Path(root).resolve()):
        try:
            rel = absolute.relative_to(base)
        except ValueError:
            continue
        return rel.as_posix() if rel.parts else "."
    return None


def load_config(root: os.PathLike, path: Optional[os.PathLike] = None) -> dict[str, Any]:
    """The consumer's board.config.json with every default filled in (see the module docstring)."""
    where = config_path(root, path)
    rel = _rel_under(root, where)
    text, why = read_inside(root, rel) if rel is not None else read_regular(where, follow=True)
    if text is None:
        raise ConfigError(f"{where}: cannot read the configuration (it {why}); "
                          "every consumer needs plan_sync/board.config.json with a `plans` list")
    try:
        raw = json.loads(text)
    except RecursionError as exc:
        raise ConfigError(f"{where}: not valid JSON (nested too deeply)") from exc
    except ValueError as exc:
        raise ConfigError(f"{where}: not valid JSON ({exc})") from exc
    if not isinstance(raw, dict):
        raise ConfigError(f"{where}: the top level must be an object")
    plans = raw.get("plans")
    if not isinstance(plans, list) or not plans:
        raise ConfigError(f"{where}: `plans` is required: a non-empty list of "
                          '{"component": name, "path": "<dir>/plan.json"}')
    seen: set[str] = set()
    for i, entry in enumerate(plans):
        comp, rel = (entry.get("component"), entry.get("path")) if isinstance(entry, dict) else (None, None)
        if not isinstance(comp, str) or not comp or not isinstance(rel, str) or not rel:
            raise ConfigError(f"{where}: plans[{i}] needs a `component` name and a `path` to its plan.json")
        if not relative_ok(rel):
            raise ConfigError(f"{where}: plans[{i}].path {rel!r} must be relative to the root, without `..`")
        if comp in seen:
            raise ConfigError(f"{where}: plans names component {comp!r} twice")
        seen.add(comp)
    docs = raw.get("archDocs", DEFAULTS["archDocs"])
    if not isinstance(docs, list) or not all(relative_ok(d) for d in docs):
        raise ConfigError(f"{where}: `archDocs` must be a list of doc paths relative to the root, without `..`")
    cfg: dict[str, Any] = copy.deepcopy(DEFAULTS)
    cfg.update({k: v for k, v in raw.items() if k != "generators"})
    cfg["plans"] = [{"component": e["component"], "path": e["path"]} for e in plans]
    gens = copy.deepcopy(GENERATOR_DEFAULTS)
    extra = raw.get("generators")
    if extra is not None:
        if not isinstance(extra, dict):
            raise ConfigError(f"{where}: `generators` must be an object")
        gens.update(extra)
    for key in GENERATOR_PATH_KEYS:
        if gens[key] is None or gens[key] == "":
            gens[key] = GENERATOR_DEFAULTS[key]  # what the generators read an unset key as
        elif not relative_ok(gens[key]):
            raise ConfigError(f"{where}: `generators.{key}` must be a path relative to the root, without `..`")
    cfg["generators"] = gens
    return cfg


def plan_dirs(cfg: dict[str, Any]) -> dict[str, Path]:
    """{component: plan dir} relative to the root, in config order."""
    return {entry["component"]: Path(entry["path"]).parent for entry in cfg["plans"]}


def add_root_args(parser) -> None:
    """The two options every tool shares: --root and --config."""
    parser.add_argument("--root", type=Path, default=None,
                        help="the consumer repository (default: git top level of the cwd, else the cwd)")
    parser.add_argument("--config", type=Path, default=None,
                        help="default: <root>/plan_sync/board.config.json")


def resolve(args) -> tuple[Path, dict[str, Any]]:
    """(root, cfg) from parsed --root/--config."""
    root = (Path(args.root) if args.root is not None else find_root()).resolve()
    return root, load_config(root, args.config)
