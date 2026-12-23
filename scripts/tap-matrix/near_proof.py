#!/usr/bin/env python3
"""QA-177's proof (docs/tap-matrix/plan.md 10.3): which near-key methods to run, and the verdict on their results.

  near_proof.py plan gate                          before the merge, on the fix: every card with a lock, garage, alarm
                                                   or thermostat key and Lights: readings 3 times, sweeps and edges once
  near_proof.py plan gate-main                     before the merge, on main: one point a card, to show the test can fail
  near_proof.py verdict gate RESULTS.jsonl... --methods METHODS.jsonl...
  near_proof.py plan main                          on main: readings as often as on the fix; edges and sweeps once
  near_proof.py plan head                          on the fix: safety keys (Unlock, Lock, Open, Close, Stop, Arm,
                                                   Disarm) readings and edges 5 times, sweeps 3; the rest 3, 3 and 1
  near_proof.py plan repeat --main MAIN.jsonl      on the fix, the passes up to 5 wherever main sent a command
  near_proof.py verdict head --main MAIN.jsonl RESULTS.jsonl... --methods METHODS.jsonl...

`plan` prints the methods, comma-separated, for run.sh --only or the hosted run's `only`. The verdict has no
majority: one tap that fails, in any pass, fails its point. So does a method that didn't finish, a failure of
the method itself, and any planned tap that wasn't made, in any pass. Coordinator's ruling, 2026-12-22. Standard library only; run with `python3 -I`.
"""
import argparse, collections, json, os, re, sys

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
        # The Lights tiles' own taps before all: a tap on a key still acts there, which every "nothing sent" beside one rests on.
        edges = [f"testNear{sid}Edges{i // 2}" for sid in order for i in range(0, len(cases.NEAR[sid]["keys"]), 2)]
        idle = [f"testNear{sid}Idle" for sid in cases.NEAR_IDLE]   # no read in the 35 s after a tap on empty space
        return edges[:1] + idle + [f"testNear{sid}Gate" for sid in order] + ["testNearWorking"] + edges[1:] + faces()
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


def faces():
    """The wrong unlock of 2026-12-23: the exact spots first, what waits, the keys beside the catcher, then every card's texts."""
    spots = [f"testNear{sid}Spots" for sid in cases.NEAR if cases.spots(sid)]
    return (["testNearAlarmSpots", "testNearAlarmHeld"] + [f"testNear{sid}{name}" + (f"P{part // 5 + 1}" if part else "") for (sid, name), items in cases.NEAR_MOVING.items() for part in range(0, len(items), 5)] +
            ["testNearAlarmStop", "testNearAlarmStop2", "testNearAlarmArmTopEdge", "testNearAlarmArmedDisarmTopEdge"] + [m for m in spots if m != "testNearAlarmSpots"] +
            [*[f"testNearLights{family}{what}" for family in ("Medium", "Large") for what in ("Waiting", "Answered", "Late", "LateTapped")], "testNearChargePointQuestionIdle", "testNearChargePointQuestionPlace",
             "testNearChargePointInside", "testNearRefreshInside"] + [f"testNear{sid}Faces" for sid in cases.NEAR] + ["testNearChargePointFaces"] +
            # ChargePoint's moving and waiting parts, the garage that can't stop, and the stamp on every card while its reload waits.
            [f"testNearChargePoint{name}" for _, name, _ in cases.CP_SPOTS] + [f"testNearChargePointIsland{name}" for _, name in cases.ISLAND_SPOTS] +
            ["testNearAlarmNoStop", "testNearAlarmArmedNoStop"] + [f"testNearStampWaits{i}" for i in range((len(cases.NEAR_STAMPED + cases.NEAR_STAMPED_CP) + 1) // 2)])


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


CLOCK = re.compile(r"[0-9]{1,2}:[0-9]{2}\s[AP]M")


def same(target):
    """A point's name without the clock it may quote, which differs from pass to pass."""
    return CLOCK.sub("<time>", str(target))


def verdict(methods, rows, runs):
    """(problems, {(state, row, target): [passed, failed]}). `rows`: every result of the runs; `runs`: their
    methods.jsonl. A pass needs every planned method to have finished cleanly each time it ran, no failed result
    anywhere (a method's own failure too), and every tap that a group planned made as often as it was planned, the
    same ones in every pass of the same rules."""
    groups = {g["id"]: g for g in cases.cases() if g["method"] in methods}
    known = {g["method"] for g in groups.values()}
    problems, points, planned, made = [f"NO SUCH METHOD {m}" for m in methods if m not in known], {}, {}, {}
    for m in methods:
        ran = [r for r in runs if r.get("method") == m]
        if not ran:
            problems.append(f"NOT RUN {m}")
        problems += [f"DIDN'T FINISH {m}: exit {r.get('rc')}, stopped by the watchdog: {r.get('watchdog')}" for r in ran
                     if r.get("rc") != 0 or r.get("watchdog") is not False]
        # How often its groups must have made their taps: once per run of the method.
        for g in groups.values():
            if g["method"] == m:
                g["runs"] = len(ran)
    for r in rows:
        gid, row, ok = r.get("group"), str(r.get("row")), r.get("result") == "passed"
        if row == "RESET" and r.get("result") == "reset":
            continue
        if not ok:
            problems.append(f"FAILED {gid} {row} {r.get('target')}: {str(r.get('detail'))[:200]}")
        if gid not in groups:
            continue
        if row == "DISCOVERY":
            if ok:
                planned.setdefault(gid, []).append(collections.Counter((x, same(t)) for x, t in (r.get("facts") or {}).get("planned") or []))
        elif row.startswith("W-NEAR-"):
            point = (row, same(r.get("target")))
            made.setdefault(gid, collections.Counter())[point] += 1
            points.setdefault((gid[len("near:"):].partition(":")[0], *point), [0, 0])[0 if ok else 1] += 1
    alike = {}
    for gid, g in groups.items():
        taps = made.get(gid, collections.Counter())
        if not g.get("near"):   # explicit cases: each made once a run
            wanted = collections.Counter({c["row"]: 0 for c in g["cases"]}); wanted.update(c["row"] for c in g["cases"])
            got = collections.Counter()
            for (row, _), n in taps.items(): got[row] += n
            problems += [f"MISSING {gid} {row}: made {got[row]} of {n * g['runs']}" for row, n in wanted.items() if got[row] != n * g["runs"]]
            continue
        plans = planned.get(gid, [])
        if len(plans) != g["runs"] or not g["runs"] or not all(plans):
            problems.append(f"NOT READ {gid}: {len(plans)} of {g['runs']} runs planned their taps")
        total = sum(plans, collections.Counter())
        problems += [f"MISSING {gid} {row} {t}: made {taps[(row, t)]} of {n}" for (row, t), n in total.items() if taps[(row, t)] != n]
        problems += [f"NOT PLANNED {gid} {row} {t}" for row, t in taps if (row, t) not in total]
        for plan in plans:   # two passes of the same rules on the same card plan the same points
            key = json.dumps([g["seed"], g["near"]], sort_keys=True)
            first = alike.setdefault(key, (gid, plan))
            if first[1] != plan:
                problems.append(f"NOT THE SAME POINTS {gid} and {first[0]}: {sorted((first[1] - plan) + (plan - first[1]))[:4]}")
    return problems, points


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("what", choices=["plan", "verdict"]); ap.add_argument("which", choices=["gate", "gate-main", "main", "head", "repeat"])
    ap.add_argument("results", nargs="*"); ap.add_argument("--main")
    ap.add_argument("--methods", action="append", default=[], help="a run's methods.jsonl (its evidence's logs/), one per results file")
    a = ap.parse_args()
    sent = sent_on_main(results(a.main)) if a.main else set()
    if a.which == "repeat" and not a.main:
        print("near_proof: repeat needs --main, main's results"); return 2
    methods = plan(a.which, sent)
    if a.what == "plan":
        print(",".join(methods)); return 0
    if a.main and a.which == "head":
        methods += plan("repeat", sent)
    if len(a.methods) != len(a.results) or not a.results:
        print("near_proof: a verdict needs each run's results.jsonl and its methods.jsonl (--methods)"); return 2
    problems, points = verdict(methods, [r for p in a.results for r in results(p)], [r for p in a.methods for r in results(p)])
    for (sid, row, target), (good, bad) in sorted(points.items(), key=str):
        print(f"{'FAIL' if bad else 'ok  '} {good}/{good + bad} {sid} {row} {target}")
    print("\n".join(problems)); print(f"{len(points)} points, {len(problems)} problems")
    return 1 if problems or not points else 0


if __name__ == "__main__":
    sys.exit(main())
