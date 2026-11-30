#!/usr/bin/env python3
"""Generate the ER diagram and enum tables of the database doc from the schema source of truth.

(story-56-6, stdlib only.) Parses a schema written in the Prisma schema language (`model` and
`enum` blocks), never writes it, and rewrites two blocks of the database doc between
`<!-- generated:er:start -->` / `<!-- generated:er:end -->` and
`<!-- generated:enums:start -->` / `...:end -->`. Everything outside the markers is
hand-written and kept byte for byte.

The schema file is `generators.schema` and the doc `generators.databaseDoc` of the
consumer's plan_sync/board.config.json (devbrain_config.py), both relative to the root:

    python3 ${CLAUDE_PLUGIN_ROOT}/scripts/docs/prisma_to_mermaid.py            # rewrite the blocks
    python3 ${CLAUDE_PLUGIN_ROOT}/scripts/docs/prisma_to_mermaid.py --check    # exit 1 if a block is stale
    python3 ${CLAUDE_PLUGIN_ROOT}/scripts/docs/prisma_to_mermaid.py --root R --schema S --doc D

Exit codes: 0 current or written, 1 stale (--check), 2 missing marker, unsupported syntax, or
no schema configured (`configure generators.schema in plan_sync/board.config.json`).
The parser covers the subset a schema commonly uses (model and enum blocks; field type, `?`,
`[]`, `@id`, `@unique`, `@default`, `@relation(fields:)`; `@@index`, `@@unique`). It stops
on syntax that renames or re-keys tables or columns (`@map`, `@@map`, `@@id`, `@ignore`,
`@@ignore`, `@@schema`, `view`, `type`): extend this script, never edit the block by hand.
"""

from __future__ import annotations

import argparse
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from devbrain_config import ConfigError, add_root_args, resolve  # noqa: E402

MARKERS = {
    "er": ("<!-- generated:er:start -->", "<!-- generated:er:end -->"),
    "enums": ("<!-- generated:enums:start -->", "<!-- generated:enums:end -->"),
}
SCALARS = {"String": "string", "Int": "int", "BigInt": "bigint", "Float": "float", "Decimal": "decimal",
           "Boolean": "boolean", "DateTime": "datetime", "Json": "json", "Bytes": "bytes"}
BLOCK_RE = re.compile(r"^(\w+)\s+(\w+)\s*\{$")
FIELD_RE = re.compile(r"^(\w+)\s+(\w+)(\[\])?(\?)?(?:\s+(.*))?$")
UNSUPPORTED_RE = re.compile(r"(^|\s)(@@map|@@id|@@ignore|@@schema|@map|@ignore)\b")
NO_SCHEMA = "configure generators.schema in plan_sync/board.config.json (or pass --schema)"


class UnsupportedSyntax(ValueError):
    """The schema uses syntax this generator does not model."""


@dataclass
class Field:
    name: str
    type: str
    optional: bool
    is_list: bool
    attrs: str


@dataclass
class Block:
    kind: str
    name: str
    fields: list[Field] = field(default_factory=list)
    values: list[tuple[str, str]] = field(default_factory=list)


@dataclass
class Schema:
    models: list[Block]
    enums: list[Block]


def parse_schema(text: str) -> Schema:
    blocks: list[Block] = []
    cur: Block | None = None
    for n, raw in enumerate(text.splitlines(), 1):
        code, _, comment = raw.partition("//")  # no string literal in the schema holds `//`
        code, comment = code.strip(), comment.lstrip("/").strip()  # `///` doc comments too
        if not code:
            continue
        if UNSUPPORTED_RE.search(code):
            raise UnsupportedSyntax(f"line {n}: `{code}`")
        if cur is None:
            m = BLOCK_RE.match(code)
            if m and m.group(1) not in ("model", "enum", "generator", "datasource"):
                raise UnsupportedSyntax(f"line {n}: `{m.group(1)}` blocks")
            if m:
                cur = Block(*m.groups())
            continue
        if code == "}":
            blocks.append(cur)
            cur = None
        elif cur.kind == "enum":
            if not re.fullmatch(r"\w+", code):
                raise UnsupportedSyntax(f"line {n}: enum value `{code}`")
            cur.values.append((code, comment))
        elif cur.kind == "model" and not code.startswith("@@"):  # @@index / @@unique: not drawn
            m = FIELD_RE.match(code)
            if not m:
                raise UnsupportedSyntax(f"line {n}: cannot parse field `{code}`")
            name, ftype, lst, opt, attrs = m.groups()
            cur.fields.append(Field(name, ftype, bool(opt), bool(lst), attrs or ""))
    if cur is not None:
        raise UnsupportedSyntax(f"unterminated `{cur.kind} {cur.name}` block")
    return Schema([b for b in blocks if b.kind == "model"], [b for b in blocks if b.kind == "enum"])


def relation(attrs: str) -> tuple[str | None, list[str]]:
    """(relation name, key fields) of an `@relation(...)`; ([], absent) on the back-relation side."""
    i = attrs.find("@relation(")
    j = attrs.find(")", i)  # str.find, not a regex: linear on any line (security review P3)
    if i < 0 or j < 0:
        return None, []
    body = attrs[i + len("@relation(") : j]
    name = re.match(r'\s*"([^"]*)"', body) or re.search(r'name:\s*"([^"]*)"', body)
    keys = re.search(r"fields:\s*\[([^\]]*)\]", body)
    return (name.group(1) if name else None), ([k.strip() for k in keys.group(1).split(",")] if keys else [])


def render_er(schema: Schema) -> str:
    models = {m.name: m for m in schema.models}
    fks: dict[str, set[str]] = {name: set() for name in models}
    out = ["```mermaid", "erDiagram"]
    for child in schema.models:
        for f in child.fields:
            rel_name, keys = relation(f.attrs)
            if f.type not in models or not keys:
                continue  # a scalar, or the back-relation side (drawn from the side holding the key)
            fks[child.name].update(keys)
            parent = models[f.type]
            backs = [b for b in parent.fields if b.type == child.name and relation(b.attrs) == (rel_name, [])]
            if len(backs) != 1:
                raise UnsupportedSyntax(f"{child.name}.{f.name}: {len(backs)} back-relations on {parent.name}")
            left = "|o" if f.optional else "||"
            right = "o{" if backs[0].is_list else "o|"
            out.append(f'    {parent.name} {left}--{right} {child.name} : "{",".join(keys)}"')
    for model in schema.models:
        out += ["", f"    {model.name} {{"]
        for f in model.fields:
            if f.type in models:
                continue  # relation fields are the relationship lines above
            keys = [k for k, on in (("PK", re.search(r"@id\b", f.attrs)), ("FK", f.name in fks[model.name]),
                                    ("UK", re.search(r"@unique\b", f.attrs))) if on]
            notes = ["nullable"] if f.optional else []
            default = re.search(r"@default\(([^()]*)\)", f.attrs)  # literals only; cuid(), now() are not drawn
            if default:
                notes.append("default " + default.group(1).replace('"', ""))
            line = f"        {SCALARS.get(f.type, f.type)}{'_arr' if f.is_list else ''} {f.name}"
            line += (" " + ", ".join(keys)) * bool(keys) + (' "' + ", ".join(notes) + '"') * bool(notes)
            out.append(line)
        out.append("    }")
    return "\n".join(out + ["```"])


def render_enums(schema: Schema) -> str:
    out: list[str] = []
    for enum in schema.enums:
        out += ["", f"**`{enum.name}`** ({len(enum.values)} values)", "", "| Value | Schema comment |",
                "|-------|----------------|"]
        out += [f"| `{value}` | {comment.replace('|', chr(92) + '|')} |".replace("|  |", "| |")
                for value, comment in enum.values]
    return "\n".join(out[1:])


def generate(doc: str, schema: Schema, source: str) -> str:
    note = (f"<!-- Generated by dev-brain prisma_to_mermaid.py from {source}; "
            "edit the schema and re-run it, never this block. -->\n\n")
    for key, body in (("er", render_er(schema)), ("enums", render_enums(schema))):
        start, end = MARKERS[key]
        if doc.count(start) != 1 or doc.count(end) != 1 or doc.index(end) < doc.index(start):
            raise KeyError(f"expected one `{start}` followed by one `{end}` marker")
        doc = doc[: doc.index(start) + len(start)] + "\n" + note + body + "\n" + doc[doc.index(end):]
    return doc


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    add_root_args(ap)
    ap.add_argument("--schema", type=Path, default=None,
                    help="the schema file (default: generators.schema, relative to the root)")
    ap.add_argument("--doc", type=Path, default=None,
                    help="the database doc (default: generators.databaseDoc, relative to the root)")
    ap.add_argument("--check", action="store_true", help="exit 1 if the generated blocks are stale; write nothing")
    args = ap.parse_args(argv)
    try:
        root, cfg = resolve(args)
    except ConfigError as exc:
        print(f"prisma_to_mermaid: {exc}", file=sys.stderr)
        return 2
    gens = cfg["generators"]
    if args.schema is None and not gens.get("schema"):
        print(f"prisma_to_mermaid: no schema file: {NO_SCHEMA}", file=sys.stderr)
        return 2
    schema_path = args.schema if args.schema is not None else root / gens["schema"]
    doc_path = args.doc if args.doc is not None else root / (gens.get("databaseDoc") or "plan_sync/DATABASE.md")
    try:
        source = schema_path.resolve().relative_to(root).as_posix()
    except ValueError:
        source = schema_path.name
    current = doc_path.read_text(encoding="utf-8")
    try:
        schema = parse_schema(schema_path.read_text(encoding="utf-8"))
        wanted = generate(current, schema, source)
    except UnsupportedSyntax as exc:
        print(f"prisma_to_mermaid: unsupported schema syntax in {schema_path}: {exc}", file=sys.stderr)
        return 2
    except KeyError as exc:
        print(f"prisma_to_mermaid: {doc_path}: {exc.args[0]}", file=sys.stderr)
        return 2
    counts = f"{len(schema.models)} models, {len(schema.enums)} enums"
    if args.check:
        if wanted != current:
            print(f"prisma_to_mermaid: {doc_path}: generated blocks are stale; "
                  "run python3 ${CLAUDE_PLUGIN_ROOT}/scripts/docs/prisma_to_mermaid.py and commit the result.")
            return 1
        print(f"prisma_to_mermaid: {doc_path} is current ({counts}).")
    elif wanted != current:
        doc_path.write_text(wanted, encoding="utf-8")
        print(f"prisma_to_mermaid: wrote {doc_path} ({counts}).")
    else:
        print(f"prisma_to_mermaid: {doc_path} already current ({counts}).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
