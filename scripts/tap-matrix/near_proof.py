#!/usr/bin/env python3
"""QA-177's proof (docs/tap-matrix/plan.md 10.3): which near-key methods to run, and the verdict on their results.

  near_proof.py plan gate                          before the merge, on the fix: every card with a lock, garage, alarm
                                                   or thermostat key and Lights: readings 3 times, sweeps and edges once
  near_proof.py plan gate-main                     before the merge, on main: one point a card, to show the test can fail
  near_proof.py verdict gate RESULTS.jsonl...
  near_proof.py plan main                          on main: readings as often as on the fix; edges and sweeps once
  near_proof.py plan head                          on the fix: safety keys (Unlock, Lock, Open, Close, Stop, Arm,
                                                   Disarm) readings and edges 5 times, sweeps 3; the rest 3, 3 and 1
  near_proof.py plan repeat --main MAIN.jsonl      on the fix, the passes up to 5 wherever main sent a command
  near_proof.py verdict head --main MAIN.jsonl RESULTS.jsonl...

`plan` prints the methods, comma-separated, for run.sh --only or the hosted run's `only`. The verdict has no
majority: one tap that fails, in any pass, fails its point, and a planned group that never read its card, or
tapped nothing, fails. Coordinator's ruling, 2026-12-22. Standard library only; run with `python3 -I`.
"""
import argparse, json, os, re, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cases  # noqa: E402

TIMES = {True: {"reading": 5, "edges": 5, "sweep": 3}, False: {"reading": 3, "edges": 3, "sweep": 1}}
MOST = cases.NEAR_PASSES


def passes(sid, part, count, first=1):
    """The methods of one state's readings (part ""), or of a key's part ("Key0Edges"), passes first...count."""
    return [f"testNear{sid}" + ("" if not part and n == 1 else f"{part}P{n}") for n in range(first, count + 1)]


def working(count, first=1):
    return ["testNearWorking" + ("" if n == 1 else f"P{n}") for n in range(first, count + 1)]


def plan(which, sent=frozenset()):
    """`sent`: (state, None) for a reading, (state, key index) for a sweep, that sent a command on main."""
    if which == "gate-main":
        return [f"testNear{sid}OnMain" for sid in cases.NEAR_ON_MAIN]
    if which == "gate":   # Lights first: the card the bug was measured on
        order = sorted(cases.NEAR_GATE, key=lambda s: not s.startswith("Lights"))
        return [f"testNear{sid}Gate" for sid in order] + ["testNearWorking"] + [
            f"testNear{sid}Edges{i // 2}" for sid in order for i in range(0, len(cases.NEAR[sid]["keys"]), 2)]
    out = []
    for sid, st in cases.NEAR.items():
        times = TIMES[st["safety"]]
        if which == "repeat":
            if (sid, None) in sent:
                out += passes(sid, "", MOST, times["reading"] + 1)
        else:
            out += passes(sid, "", times["reading"])
        for i in range(len(st["keys"])):
            if which == "repeat":
                if (sid, i) in sent:
                    out += passes(sid, f"Key{i}Sweep", MOST, times["sweep"] + 1)
            elif which == "main":
                out += passes(sid, f"Key{i}Edges", 1)
                out += [f"testNear{sid}Key{i}Sweep{s.capitalize()}" for s in cases.SIDES] if st["safety"] else passes(sid, f"Key{i}Sweep", 1)
            else:
                out += passes(sid, f"Key{i}Edges", times["edges"]) + passes(sid, f"Key{i}Sweep", times["sweep"])
    if which != "repeat":
        out += working(TIMES[True]["reading"]) + [m for m in cp_methods()]
    elif ("ChargePoint", None) in sent:
        out += cp_methods(first=2)
    return out


def cp_methods(first=1):
    last = MOST if first > 1 else TIMES[False]["reading"]
    return ["testNearChargePoint" + ("" if n == 1 else f"P{n}") for n in range(first, last + 1)]


def results(path):
    with open(path, encoding="utf-8") as f:
        return [json.loads(line) for line in f if line.strip()]


def sent_on_main(rows):
    """Where main sent a command it must not: a failed near tap (not an edge) whose stub log names a command."""
    out = set()
    for r in rows:
        group, row = r.get("group") or "", r.get("row") or ""
        if not group.startswith("near:") or row == "W-NEAR-EDGE" or not row.startswith("W-NEAR-"):
            continue
        if not (r.get("facts") or {}).get("sent"):
            continue
        sid, _, part = group[len("near:"):].partition(":")
        if sid.startswith("ChargePoint"):
            out.add(("ChargePoint", None)); continue
        if row != "W-NEAR-SWEEP":
            out.add((sid, None)); continue
        key = re.match(r"Key(\d+)", part)
        if key:
            out.add((sid, int(key.group(1))))
        else:   # the standing 7 pt sweep: the key by its label
            label = (r.get("target") or "").rsplit(", ", 1)[0]
            out |= {(sid, i) for i, (k, _) in enumerate(cases.NEAR[sid]["keys"]) if re.search(k, label)}
    return out


def verdict(methods, rows):
    """(problems, {(state, row, target): [passed, failed]}) for the planned methods' groups."""
    groups = {}
    for g in cases.cases():
        if g["method"] in methods:
            groups[g["id"]] = g
    problems, points, read, tapped = [], {}, set(), set()
    for r in rows:
        gid = r.get("group")
        if gid not in groups:
            continue
        ok = r.get("result") == "passed"
        if r.get("row") == "DISCOVERY":
            read |= {gid} if ok else set(); continue
        if r.get("row") == "RESET" and r.get("result") == "reset":
            continue
        if str(r.get("row")).startswith("W-NEAR-"):
            tapped.add(gid)
        point = (gid[len("near:"):].partition(":")[0], r.get("row"), r.get("target"))
        points.setdefault(point, [0, 0])[0 if ok else 1] += 1
        if not ok:
            problems.append(f"FAILED {gid} {r.get('row')} {r.get('target')}: {str(r.get('detail'))[:200]}")
    for gid, g in groups.items():
        if g.get("near") and gid not in read:
            problems.append(f"NOT READ {gid}")
        if gid not in tapped:
            problems.append(f"NOTHING TAPPED {gid}")
    return problems + [f"NO SUCH METHOD {m}" for m in methods if m not in {g["method"] for g in groups.values()}], points


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("what", choices=["plan", "verdict"]); ap.add_argument("which", choices=["gate", "gate-main", "main", "head", "repeat"])
    ap.add_argument("results", nargs="*"); ap.add_argument("--main")
    a = ap.parse_args()
    sent = sent_on_main(results(a.main)) if a.main else set()
    if a.which == "repeat" and not a.main:
        print("near_proof: repeat needs --main, main's results"); return 2
    methods = plan(a.which, sent)
    if a.what == "plan":
        print(",".join(methods)); return 0
    if a.main and a.which == "head":
        methods += plan("repeat", sent)
    problems, points = verdict(methods, [r for p in a.results for r in results(p)])
    for (sid, row, target), (good, bad) in sorted(points.items(), key=str):
        print(f"{'FAIL' if bad else 'ok  '} {good}/{good + bad} {sid} {row} {target}")
    print("\n".join(problems)); print(f"{len(points)} points, {len(problems)} problems")
    return 1 if problems or not points else 0


if __name__ == "__main__":
    sys.exit(main())
