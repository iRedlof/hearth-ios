#!/usr/bin/env python3
"""Compiles the approved intent table (docs/tap-matrix/intent-table.md) into
docs/tap-matrix/intent-table.json, the rows the harness and the guard key on.

A table row's first cell is its ID; "LA-11-NOTYET / -ACCEPT / -EARLY" names three rows (the last
segment replaced). Column meaning comes from each table's header (Stage / State / Widget / URL …,
Target, Expected …, Today, Flag). Standard library only; run with `python3 -I`.

Usage: table.py [--write] [--check]   (--check: exit 1 if the JSON is stale)
"""
import hashlib, json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
DOCS = os.path.join(HERE, "..", "..", "docs", "tap-matrix")


def expand(cell):
    parts = [p.strip() for p in cell.split(" / ")]
    first = parts[0]
    ids = [first]
    stem = first.rsplit("-", 1)[0]
    for p in parts[1:]:
        ids.append(stem + p if p.startswith("-") else p)
    return ids


def kind_of(header):
    h = header.lower()
    if h == "id": return "id"
    if h.startswith("expected"): return "expected"
    if h == "today" or h.startswith("today"): return "today"
    if h == "flag": return "flag"
    if h == "target": return "target"
    return "context"


def split_row(line):
    return [c.strip() for c in line.strip().strip("|").split("|")]


def parse(path):
    rows, section, header = [], "", None
    for raw in open(path, encoding="utf-8"):
        line = raw.rstrip("\n")
        m = re.match(r"^##+ (.*)", line)
        if m:
            section = m.group(1).strip(); header = None
            continue
        if not line.startswith("|"):
            header = None
            continue
        cells = split_row(line)
        if cells and cells[0] == "ID":
            header = [kind_of(c) for c in cells]
            continue
        if header is None or set(line) <= set("|- "):
            continue
        if len(cells) != len(header):
            raise SystemExit(f"table.py: {path}: a row has {len(cells)} cells, its header {len(header)}: {line[:80]}")
        fields = {"context": []}
        for k, v in zip(header, cells):
            if k == "context": fields["context"].append(v)
            else: fields[k] = v
        for rid in expand(fields["id"]):
            rows.append({"id": rid, "section": section, "context": " · ".join(fields["context"]),
                         "target": fields.get("target", ""), "expected": fields.get("expected", ""),
                         "today": fields.get("today", ""), "flag": fields.get("flag", "")})
    ids = [r["id"] for r in rows]
    dupes = sorted({i for i in ids if ids.count(i) > 1})
    if dupes:
        raise SystemExit(f"table.py: duplicate row ids: {', '.join(dupes)}")
    return rows


def compile_json(rows):
    body = json.dumps({"rows": rows}, indent=1, ensure_ascii=False, sort_keys=True) + "\n"
    return body


def table_sha256(path):
    return hashlib.sha256(open(path, "rb").read()).hexdigest()


def main():
    md = os.path.join(DOCS, "intent-table.md")
    out = os.path.join(DOCS, "intent-table.json")
    compiled = compile_json(parse(md))
    if "--write" in sys.argv:
        open(out, "w", encoding="utf-8").write(compiled)
        print(f"wrote {out}")
        return 0
    if "--check" in sys.argv:
        ok = os.path.exists(out) and open(out, encoding="utf-8").read() == compiled
        print("intent-table.json " + ("current" if ok else "STALE: run table.py --write"))
        return 0 if ok else 1
    sys.stdout.write(compiled)
    return 0


if __name__ == "__main__":
    sys.exit(main())
