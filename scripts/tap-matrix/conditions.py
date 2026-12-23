#!/usr/bin/env python3
"""What a release waits for besides its record: cases the night's run doesn't have, each proven once on the record's own build.

docs/tap-matrix/release-conditions.json names them, in the commit the record is for: {"conditions": [{"row", "what", "service", "times",
"secondAfter": [least, most] or null, "watch", "by", "date", "ruling"}]}. No file: nothing is asked.
The proof lands beside the record, releases/ios/<sha>.conditions.json: {"sha", "app", "widgets", "runner", "readBy", "readOn", "rows": {row:
{"result", "tappedAt", "sent": [{"service", "at"}], "watchedUntil"}}}, times in seconds since 1970. `sent` is every command the stub got
from the tap to the end of the watch. The word "passed" alone counts for nothing: the commands and their times are judged here.
"""
import json, math, re

FILE = "docs/tap-matrix/release-conditions.json"


def proof_file(x):
    return f"releases/ios/{x}.conditions.json"


def number(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v)


def words(v):
    return isinstance(v, str) and bool(v.strip())


def day(v):
    return isinstance(v, str) and bool(re.fullmatch(r"20\d\d-\d\d-\d\d", v))


def condition_fault(c):
    """What is wrong with one condition as it is written; None: nothing."""
    if not isinstance(c, dict) or not all(words(c.get(k)) for k in ("row", "what", "service", "by", "ruling")) or not day(c.get("date")):
        return "a condition doesn't say its row, what it asks, its command, by whom, when and in which words"
    pair = c.get("secondAfter")
    if type(c.get("times")) is not int or c["times"] < 1 or not number(c.get("watch")) or c["watch"] <= 0:
        return f"{c['row']}: how often, and how long it is watched, isn't said"
    if (c["times"] == 2) != (pair is not None) or c["times"] > 2:
        return f"{c['row']}: a second command needs its earliest and latest time, and only a second"
    if pair is not None and not (isinstance(pair, list) and len(pair) == 2 and all(map(number, pair)) and 0 < pair[0] < pair[1] <= c["watch"]):
        return f"{c['row']}: the second command's times can't be read"
    return None


def row_fault(c, got):
    """Why one row's proof doesn't hold; None: it does."""
    if not isinstance(got, dict):
        return "there is no proof that it passed"
    if got.get("result") != "passed":
        return f"its result is {got.get('result')!r}"
    sent, tapped, end = got.get("sent"), got.get("tappedAt"), got.get("watchedUntil")
    if not number(tapped) or not number(end) or not isinstance(sent, list) \
            or not all(isinstance(s, dict) and words(s.get("service")) and number(s.get("at")) for s in sent):
        return "its tap, its commands or its watch have no time"
    if end - tapped < c["watch"]:
        return f"it was watched for {end - tapped:.0f} s, not {c['watch']}"
    if other := [s["service"] for s in sent if s["service"] != c["service"]]:
        return f"{other[0]} was sent too"
    if len(sent) != c["times"]:
        return f"{c['service']} was sent {len(sent)} times, not exactly {c['times']}"
    at = sorted(s["at"] for s in sent)
    if at[0] < tapped or at[-1] > end:
        return "a command's time isn't between the tap and the end of the watch"
    if c["secondAfter"] and not c["secondAfter"][0] <= at[1] - at[0] <= c["secondAfter"][1]:
        return f"the second {c['service']} came {at[1] - at[0]:.0f} s after the first, not {c['secondAfter'][0]} to {c['secondAfter'][1]}"
    return None


def refusals(asked, proof, x, build):
    """(why the release waits, what the summary says). `asked` and `proof` are the files' texts or None, `build` the record's."""
    if asked is None:
        return [], []
    try:
        listed = json.loads(asked)["conditions"]
        assert isinstance(listed, list) and listed
    except (ValueError, KeyError, TypeError, AssertionError):
        return [f"{FILE} can't be read"], []
    if faults := [f for f in map(condition_fault, listed) if f]:
        return [f"{FILE}: {faults[0]}"], []
    rows = [c["row"] for c in listed]
    if len(set(rows)) != len(rows):
        return [f"{FILE} names a row twice"], []
    try:
        got = json.loads(proof) if proof is not None else {}
    except ValueError:
        got = None
    if not isinstance(got, dict) or not isinstance(got.get("rows", {}), dict):
        return [f"{proof_file(x)} can't be read"], []
    if proof is None:
        return [f"release condition {r}: there is no proof that it passed ({proof_file(x)})" for r in rows], []
    why = []
    if got.get("sha") != x:
        why.append(f"the release conditions' proof is for {str(got.get('sha'))[:12]}, not {x[:12]}")
    why += [f"the release conditions were proven on another build (its {k} isn't the record's)" for k in ("app", "widgets")
            if not isinstance(build.get(k), str) or got.get(k) != build[k]]
    if not isinstance(got.get("runner"), str) or not re.fullmatch(r"[0-9a-f]{40}", got["runner"]):
        why.append("the release conditions' proof doesn't say which commit's tests ran")
    if not words(got.get("readBy")) or not day(got.get("readOn")):
        why.append("the release conditions' proof doesn't say who read it and when")
    if extra := sorted(set(got.get("rows", {})) - set(rows)):
        why.append(f"the release conditions' proof names {extra[0]}, which isn't asked for")
    why += [f"release condition {c['row']}: {f}" for c in listed if (f := row_fault(c, got.get("rows", {}).get(c["row"])))]
    if why:
        return why, []
    return [], [f"Not in the record, proven separately on the same build ({proof_file(x)}, tests of {got['runner'][:12]}, read by {got['readBy']}, {got['readOn']}):"] \
        + [f"- {c['row']}: {c['what']}" for c in listed]
