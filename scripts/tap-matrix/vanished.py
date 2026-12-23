#!/usr/bin/env python3
"""Nothing may vanish: what an earlier released record's full run tapped must still be in the case list, or its end is
written down in docs/tap-matrix/removed.json with who allowed it, when and why.

Without this a shorter list passes as easily as a full one: the record is only checked against the list it ran. A case has
no name of its own (its id is its place in the group), so what is compared is how many cases each group has for each row of
the table. A case that only the proof runs still make (`proofOnly`) is gone from the full run.
check_record.py asks at every release, for every full, passed record in releases/ios/ but the release's own.
"""
import collections, json

ENDED = "docs/tap-matrix/removed.json"


def tapped(doc):
    """{(group, how, row): number} over the full run's groups: `how` is case, discover (a rule for whatever is drawn) or near."""
    out = collections.Counter()
    for g in doc.get("groups") or []:
        if g.get("proofOnly"):
            continue
        rules = (("case", g.get("cases")), ("discover", (g.get("discover") or {}).get("rules")), ("near", g.get("near")))
        for how, entries in rules:
            for e in entries or []:
                out[(g["id"], how, e.get("row"))] += 1
    return out


def ended_faults(ended):
    """What is wrong with removed.json: each entry names what ended, how many are left, and the decision."""
    if not isinstance(ended, list):
        return [f"{ENDED} isn't a list"]
    return [f"{ENDED} entry {i + 1} doesn't say {k}" for i, e in enumerate(ended)
            for k in (("group", "how", "row", "left", "why", "by", "date") if not isinstance(e, dict) or "group" in e else ("row", "why", "by", "date"))
            if not isinstance(e, dict) or not (isinstance(e.get(k), int) and not isinstance(e.get(k), bool) and e[k] >= 0 if k == "left" else isinstance(e.get(k), str) and e[k].strip())]


def vanished(old, now, old_rows, now_rows, ended):
    """The faults, against one earlier record: `old`/`now` are cases.json, the rows the tables' ids, `ended` removed.json."""
    faults = ended_faults(ended)
    if faults:
        return faults
    left = {(e["group"], e["how"], e["row"]): e["left"] for e in ended if "group" in e}
    gone_rows = {e["row"] for e in ended if "group" not in e}
    before, after = tapped(old), tapped(now)
    if not before:
        return ["the earlier record's case list has no case: it can't be compared"]
    out = [f"{group}: {row} had {n} {how} entr{'y' if n == 1 else 'ies'}, now {after[(group, how, row)]}"
           for (group, how, row), n in sorted(before.items(), key=str)
           if after[(group, how, row)] < min(n, left.get((group, how, row), n))]
    return out + [f"row {r} left the table" for r in sorted(set(old_rows) - set(now_rows) - gone_rows)]


def refusals(show, listed, own):
    """(faults, what to print). `show(commit, path)` is that file's text or None; `listed` {commit: record} at the release's
    commit; `own` the records that cover it."""
    def read(commit, path):
        text = show(commit, path)
        return json.loads(text) if text is not None else None
    earlier = [x for x, r in sorted(listed.items()) if x not in own and r.get("result") == "passed" and not r.get("scope")]
    if not earlier:
        return [], "Nothing may vanish: no earlier full record to compare with; this record's case list is the first."
    now, table, ended = (read(None, f"docs/tap-matrix/{n}.json") for n in ("cases", "intent-table", "removed"))
    if now is None or table is None:
        return ["the case list or the table can't be read at this commit"], ""
    faults = []
    for x in earlier:
        old, old_table = read(x, "docs/tap-matrix/cases.json"), read(x, "docs/tap-matrix/intent-table.json")
        if old is None or old_table is None:
            faults.append(f"the case list of the earlier record {x[:12]} can't be read"); continue
        found = vanished(old, now, [r["id"] for r in old_table["rows"]], [r["id"] for r in table["rows"]], ended or [])
        faults += [f"tapped for {x[:12]} and gone now, with no word in {ENDED}: {f}" if " had " in f or f.startswith("row ") else f for f in found]
    return faults, f"Nothing may vanish: every case of {len(earlier)} earlier full record(s) is still in the list" \
                   + (f"; {len(ended)} ended with a written decision ({ENDED})." if ended else ".")
