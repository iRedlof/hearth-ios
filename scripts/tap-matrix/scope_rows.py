#!/usr/bin/env python3
"""Which table rows a scoped run taps: scope_rows.py NAME OUT writes {"scope", "inScope",
"outOfScope", "symptoms"}.

Every row of the intent table is in exactly one list, by the scope's own `rows` patterns (scopes.json)
and the matcher record.py and check_record.py use. The harness skips a control only when its row is in
`outOfScope`; a row in neither list (unknown) is tapped. A scope that isn't in scopes.json, or has no
in-scope row, is an error: nothing is skipped by accident. `symptoms` is, for the rows
known-failing.json allows in this scope, the one failure each may have (symptoms.py): it is recorded as failed,
and is the only failure that doesn't fail its test method. Standard library only.
"""
import fnmatch, json, os, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import record, symptoms

DOCS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "docs", "tap-matrix")


def split(rows, patterns):
    inside = [r for r in rows if any(fnmatch.fnmatchcase(r, p) for p in patterns)]
    return inside, [r for r in rows if r not in set(inside)]


def main():
    if len(sys.argv) != 3:
        print("usage: scope_rows.py NAME OUT", file=sys.stderr); return 2
    name, out = sys.argv[1:]
    spec = json.load(open(os.path.join(DOCS, "scopes.json"), encoding="utf-8")).get(name)
    table = [r["id"] for r in json.load(open(os.path.join(DOCS, "intent-table.json"), encoding="utf-8"))["rows"]]
    inside, outside = split(table, spec["rows"]) if isinstance(spec, dict) and spec.get("rows") and (spec.get("approval") or {}).get("id") else ([], [])
    if not inside:
        print(f"scope_rows: scope {name!r} names no row of the intent table, or has no approval", file=sys.stderr); return 1
    known = json.load(open(os.path.join(DOCS, "known-failing.json"), encoding="utf-8")).get("rows", {})
    allowed = {r: symptoms.RULES[r] for r in inside if r in symptoms.RULES and record.known_allowed(known.get(r), spec)}
    json.dump({"scope": name, "inScope": inside, "outOfScope": outside, "approval": spec["approval"]["id"], "symptoms": allowed}, open(out, "w", encoding="utf-8"))
    print(f"scope {name}: {len(inside)} rows gated, {len(outside)} out of scope (not tapped)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
