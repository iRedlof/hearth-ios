#!/usr/bin/env python3
"""What a release waits for besides its record: cases the night's run doesn't have, each proven once on the record's own build.

docs/tap-matrix/release-conditions.json names them, in the commit the record is for: {"conditions": [{"row", "what", "service": "domain/service",
"times", "secondAfter": [least, most] or null, "watch", "by", "date", "ruling"}]}. No file: nothing is asked.

The proof lands beside the record, releases/ios/<sha>.conditions.json: {"sha", "app", "widgets", "runner", "readBy", "readOn", "log", "results"}.
`log` is the stand-in home's whole stub-log.jsonl of that run and `results` its whole results.jsonl, both as they were written. No count and
no time is taken from anybody's word: the commands are counted and timed here, in the log. Its entries are numbered without a gap, so a line
taken out shows. `watch` is counted from the case's first command to a later question of the harness that the home answered (`probe`).

It is made on our own Mac: GitHub attests nothing of it, and the summary says so. Missing or unreadable is refused.
"""
import json, math, re

import record

FILE = "docs/tap-matrix/release-conditions.json"
APP = ("Hearth", "HearthKit", "HearthCore", "HearthWidgets", "Shared", "CpCardStages", "project.yml")   # what the tested app is made of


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
    if not isinstance(c, dict) or not all(words(c.get(k)) for k in ("row", "what", "by", "ruling")) or not day(c.get("date")) \
            or not isinstance(c.get("service"), str) or not re.fullmatch(r"[a-z_]+/[a-z_]+", c["service"]):
        return "a condition doesn't say its row, what it asks, its command, by whom, when and in which words"
    pair = c.get("secondAfter")
    if type(c.get("times")) is not int or c["times"] < 1 or not number(c.get("watch")) or c["watch"] <= 0:
        return f"{c['row']}: how often, and how long it is watched, isn't said"
    if (c["times"] == 2) != (pair is not None) or c["times"] > 2:
        return f"{c['row']}: a second command needs its earliest and latest time, and only a second"
    if pair is not None and not (isinstance(pair, list) and len(pair) == 2 and all(map(number, pair)) and 0 < pair[0] < pair[1]):
        return f"{c['row']}: the second command's times can't be read"
    return None


def lines(text):
    """The raw lines of a .jsonl file as dicts; None: something in it can't be read."""
    try:
        out = [json.loads(s) for s in text.splitlines()]
    except (AttributeError, ValueError):
        return None
    return out if out and all(isinstance(e, dict) for e in out) else None


def read_log(text):
    """(entries, None) or (None, why): the home's log, whole and in order."""
    log = lines(text)
    if log is None:
        return None, "the home's raw log is missing or can't be read"
    if not all(number(e.get("t")) and isinstance(e.get("kind"), str) for e in log) or [e.get("seq") for e in log] != list(range(1, len(log) + 1)):
        return None, "the home's raw log has a gap: its entries aren't numbered one after another"
    if any(a["t"] > b["t"] for a, b in zip(log, log[1:])):
        return None, "the home's raw log isn't in order"
    return log, None


def command(e):
    """The command of one entry, "domain/service", or None. A ChargePoint command is one too."""
    path = e.get("path")
    if e.get("kind") != "request" or e.get("method") != "POST" or not isinstance(path, str):
        return None
    if path.startswith("/api/services/"):
        return path[len("/api/services/"):]
    if not path.endswith("/phone/command"):
        return None
    body = e.get("body")
    said = body.get("command") if isinstance(body, dict) else None
    return None if said == "checkPlugs" else f"phone/command {said}"   # checkPlugs only reads: the app asks it when it opens


def row_fault(c, log, results):
    """Why the raw log and results don't prove one condition; None: they do."""
    mine = [r for r in results if r.get("row") == c["row"]]
    if len(mine) != 1 or mine[0].get("result") != "passed":
        return "there is no proof that it passed" if not mine else f"its results are {[r.get('result') for r in mine]}, not one pass"
    at = [i for i, e in enumerate(log) if command(e) == c["service"]]
    if len(at) != c["times"]:
        return f"{c['service']} was sent {len(at)} times, not exactly {c['times']}"
    first = log[at[0]]["t"]
    if c["secondAfter"] and not c["secondAfter"][0] <= log[at[1]]["t"] - first <= c["secondAfter"][1]:
        return f"the second {c['service']} came {log[at[1]]['t'] - first:.0f} s after the first, not {c['secondAfter'][0]} to {c['secondAfter'][1]}"
    end = next((i for i, e in enumerate(log) if i > at[-1] and e["kind"] == "probe" and e["t"] - first >= c["watch"]), None)
    if end is None:
        return f"the home wasn't watched for {c['watch']} s after the first command"
    if any(e["kind"] == "control" for e in log[at[0]:end]):
        return "the home was changed while it was watched"
    if not number(mine[0].get("at")) or not log[end]["t"] - 1 <= mine[0]["at"] <= log[end]["t"] + 60:
        return "its result wasn't written right after the watch"
    return None


def line_fault(r):
    """What is wrong with one line of the raw results; None: nothing. The harness writes a RESET after each case that sent an alarm command:
    judged as in the record. Every other line is a case and has to be a pass."""
    if r.get("row") != "RESET":
        return None if r.get("result") == "passed" else f"a result that isn't a pass ({r.get('row')}: {r.get('result')})"
    why = record.reset_problem(r, False) or (None if r.get("result") == "reset" else f"its result is {r.get('result')}")
    return why and f"an alarm reset that isn't in order ({why})"


def refusals(asked, proof, x, build, git):
    """(why the release waits, what the summary says). `asked` and `proof` are the files' texts or None, `build` the record's;
    `git(*args)` runs git in the release's repo and has returncode and stdout."""
    if asked is None:
        return [], []
    try:
        listed = json.loads(asked)["conditions"]
    except (ValueError, KeyError, TypeError):
        listed = None
    if not isinstance(listed, list) or not listed:
        return [f"{FILE} can't be read"], []
    if faults := [f for f in map(condition_fault, listed) if f]:
        return [f"{FILE}: {faults[0]}"], []
    rows = [c["row"] for c in listed]
    if len(set(rows)) != len(rows) or len({c["service"] for c in listed}) != len(rows):
        return [f"{FILE} names a row or a command twice"], []
    if proof is None:
        return [f"release condition {r}: there is no proof that it passed ({proof_file(x)})" for r in rows], []
    try:
        got = json.loads(proof)
    except ValueError:
        got = None
    if not isinstance(got, dict):
        return [f"{proof_file(x)} can't be read"], []
    why, runner = [], got.get("runner")
    if got.get("sha") != x:
        why.append(f"the release conditions' proof is for {str(got.get('sha'))[:12]}, not {x[:12]}")
    why += [f"the release conditions were proven on another build (its {k} isn't the record's)" for k in ("app", "widgets")
            if not isinstance(build.get(k), str) or got.get(k) != build[k]]
    if not isinstance(runner, str) or not re.fullmatch(r"[0-9a-f]{40}", runner) or runner == x or git("merge-base", "--is-ancestor", runner, x).returncode != 0:
        why.append("the release conditions' tests aren't from an earlier commit of the record's own history")
    else:
        if git("diff", "--quiet", "--no-renames", runner, x, "--", *APP).returncode != 0:
            why.append(f"the release conditions' tests are from {runner[:12]}, whose app isn't the record's")
        try:
            has = {k["row"] for g in json.loads(git("show", f"{runner}:docs/tap-matrix/cases.json").stdout)["groups"] for k in g["cases"]}
        except (ValueError, KeyError, TypeError):
            has = set()
        why += [f"release condition {r}: {runner[:12]} has no case for it" for r in rows if r not in has]
    if not words(got.get("readBy")) or not day(got.get("readOn")):
        why.append("the release conditions' proof doesn't say who read the raw log and when")
    log, fault = read_log(got.get("log"))
    results = lines(got.get("results"))
    if fault or results is None:
        return why + [fault or "the raw results are missing or can't be read"], []
    if bad := [f for f in map(line_fault, results) if f]:
        why.append(f"the release conditions' run has {bad[0]}")
    if other := [s for s in map(command, log) if s and s not in {c["service"] for c in listed}]:
        why.append(f"the release conditions' run sent {other[0]} too")
    why += [f"release condition {c['row']}: {f}" for c in listed if (f := row_fault(c, log, results))]
    if why:
        return why, []
    return [], [f"Not in the record, proven separately on the same build ({proof_file(x)}, tests of {runner[:12]}). This proof was made on our own Mac and is "
                f"NOT attested by GitHub; {got['readBy']} read its raw log on {got['readOn']}:"] + [f"- {c['row']}: {c['what']}" for c in listed]
