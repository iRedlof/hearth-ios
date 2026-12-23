#!/usr/bin/env python3
"""Nothing may vanish: what an earlier released record's full run tapped must still be in the case list, with the same reach, or its end is
written down in docs/tap-matrix/removed.json with who allowed it, when, why, and against which record.

Without this a shorter list passes as easily as a full one: the record is only checked against the list it ran. A case has
no name of its own (its id is its place in the group), so what is compared is each group's entries for each row of the table. An earlier
entry is still there when an entry of the same group and row reaches at least as far: as many taps of a case; for a rule, the same keys and
words, and every side, distance and place it had. A rule whose words changed can't be compared, so it needs a written word too.
A group the full run no longer makes (fullrun.py) is gone from it.
check_record.py asks at every release, for every full, passed record that was ever in releases/ios/ but the release's own.

What this can't see: another home or another start for the same group (`seed`), and how many keys a rule found on the card.
"""
import json, re

import fullrun

ENDED = "docs/tap-matrix/removed.json"
TAP = re.compile(r"(tap|appTap|settingTap|stripTap|appSwitch|appBeside|confirmLink|stepOpen)[A-Za-z]*")
SIDES = ("above", "below", "left", "right")
WIDER_LIST = ("sides", "distances", "places")   # more of it reaches further
WIDER_NUMBER = ("within", "taps")
WIDER_FLAG = ("centre", "links", "reported")
STRICTER = ("least",)                           # a higher one only asks for more
NOT_REACH = ("row", "expect")


def case_taps(target):
    """How many taps a case makes: its steps' (a double or a held-back second tap is two), or its one target's."""
    if "steps" not in target:
        return 0 if target.get("kind") == "none" else 1
    return sum(2 if k in ("tapTwice", "tapHeld") else 1 for step in target["steps"] for k in step if TAP.fullmatch(k))


def entries(group):
    """[(how, row, reach)] of one group; `how` is case, discover (a rule for whatever is drawn) or near."""
    every = {"onlyKeys": group.get("onlyKeys"), "gated": [str(k.get("target")) for k in group.get("gated") or []]}
    out = [("case", c.get("row"), {"taps": case_taps(c.get("target") or {}), "onlyKeys": every["onlyKeys"]}) for c in group.get("cases") or []]
    for how, rules in (("discover", (group.get("discover") or {}).get("rules")), ("near", group.get("near"))):
        for r in rules or []:
            reach = dict({k: v for k, v in r.items() if k not in NOT_REACH}, **every)
            if how == "near" and r.get("mode") in ("sweep", "edges"):
                reach.setdefault("sides", list(SIDES))
            out.append((how, r.get("row"), reach))
    return out


def covers(new, old):
    """Whether an entry reaches at least as far as an earlier one did. A field nobody knows here must be the same."""
    for k in set(new) | set(old):
        a, b = new.get(k), old.get(k)
        if k in WIDER_LIST:
            ok = set(a or []) >= set(b or [])
        elif k in WIDER_NUMBER or k in STRICTER:
            ok = b is None or (a is not None and a >= b)
        elif k in WIDER_FLAG:
            ok = bool(a) or not b
        elif k == "onlyKeys":   # none: every key
            ok = a is None or (b is not None and set(a) >= set(b))
        elif k == "gated":      # keys nobody taps
            ok = set(a or []) <= set(b or [])
        else:
            ok = a == b
        if not ok:
            return False
    return True


def still(old, new):
    """How many of the earlier entries still have one of their own that reaches as far (the most that can be paired)."""
    pair = {}

    def place(i, seen):
        for j, n in enumerate(new):
            if j not in seen and covers(n, old[i]):
                seen.add(j)
                if j not in pair or place(pair[j], seen):
                    pair[j] = i
                    return True
        return False
    return sum(place(i, set()) for i in range(len(old)))


def tapped(doc):
    """{(group, how, row): [reach]} over the groups a full run makes."""
    out = {}
    for g in filter(fullrun.in_full_run, doc.get("groups") or []):
        for how, row, reach in entries(g):
            out.setdefault((g["id"], how, row), []).append(reach)
    return out


def ended_faults(ended):
    """What is wrong with removed.json: each entry names what ended, how many are left as they were, the record it was compared with, and the decision."""
    if not isinstance(ended, list):
        return [f"{ENDED} isn't a list"]

    def said(e, k):
        v = e.get(k)
        if k == "left":
            return isinstance(v, int) and not isinstance(v, bool) and v >= 0
        return isinstance(v, str) and bool(re.fullmatch(r"[0-9a-f]{40}", v) if k == "record" else v.strip())
    return [f"{ENDED} entry {i + 1} doesn't say {k}" for i, e in enumerate(ended)
            for k in (("group", "how", "row", "left", "record", "why", "by", "date") if not isinstance(e, dict) or "group" in e else ("row", "record", "why", "by", "date"))
            if not isinstance(e, dict) or not said(e, k)]


def vanished(old, now, old_rows, now_rows, ended):
    """The faults, against one earlier record: `old`/`now` are cases.json, the rows the tables' ids, `ended` the words of removed.json that hold for it."""
    left = {}
    for e in ended:
        if "group" in e:
            k = (e["group"], e["how"], e["row"]); left[k] = min(e["left"], left.get(k, e["left"]))
    gone_rows = {e["row"] for e in ended if "group" not in e}
    before, after = tapped(old), tapped(now)
    if not before:
        return ["the earlier record's case list has no case: it can't be compared"]
    out = []
    for key, was in sorted(before.items(), key=str):
        group, how, row = key; n, new = len(was), after.get(key, []); kept = still(was, new)
        if kept < min(n, left.get(key, n)):
            out.append(f"{group}: {row} had {n} {how} entr{'y' if n == 1 else 'ies'}, now {kept}"
                       + (f" that reach{'es' if kept == 1 else ''} as far ({len(new)} in all)" if len(new) > kept else ""))
    return out + [f"row {r} left the table" for r in sorted(set(old_rows) - set(now_rows) - gone_rows)]


def refusals(show, listed, own, older):
    """(faults, what to print). `show(commit, path)` is that file's text or None; `listed` {commit: record}, every full, passed one there ever was;
    `own` the records that cover the release; `older(a, b)` whether commit a is b's ancestor. A word in removed.json holds for the record it was
    written against and for those before it, never for a later one, which tapped the thing again."""
    def read(commit, path):
        text = show(commit, path)
        return json.loads(text) if text is not None else None
    earlier = [x for x, r in sorted(listed.items()) if x not in own and r.get("result") == "passed" and not r.get("scope")]
    ended = read(None, ENDED)
    ended = [] if ended is None else ended
    if faults := ended_faults(ended):
        return faults, ""
    if not earlier:
        return [], "Nothing may vanish: no earlier full record to compare with; this record's case list is the first."
    now, table = (read(None, f"docs/tap-matrix/{n}.json") for n in ("cases", "intent-table"))
    if now is None or table is None:
        return ["the case list or the table can't be read at this commit"], ""
    faults = []
    for x in earlier:
        old, old_table = read(x, "docs/tap-matrix/cases.json"), read(x, "docs/tap-matrix/intent-table.json")
        if old is None or old_table is None:
            faults.append(f"the case list of the earlier record {x[:12]} can't be read"); continue
        found = vanished(old, now, [r["id"] for r in old_table["rows"]], [r["id"] for r in table["rows"]],
                         [e for e in ended if e["record"] == x or older(x, e["record"])])
        faults += [f"tapped for {x[:12]} and gone now, with no word in {ENDED}: {f}" if " had " in f or f.startswith("row ") else f for f in found]
    return faults, f"Nothing may vanish: every case of {len(earlier)} earlier full record(s) is still in the list" \
                   + (f"; {len(ended)} ended with a written decision ({ENDED})." if ended else ".")
