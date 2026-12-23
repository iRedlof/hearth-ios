#!/usr/bin/env python3
"""The hosted (GitHub Actions) tap-matrix run's plan: which methods run, split into N shards.

The methods are chosen exactly as run.sh chooses them (cases.json's order, a scope's groups by
surface or id, --only, after the harness self-tests); test_ci.sh proves the two agree. Each method,
self-tests included, runs exactly once, in exactly one shard: the shards run one build (its hashes
checked in every shard), so a self-test of its judges holds for all of them, as in one Mac run.
Shards are balanced by expected seconds (docs/tap-matrix/shard-weights.json, measured on hosted
runners; a method it doesn't name costs DEFAULT_SECONDS), longest first onto the lightest shard.

A recorded (gating) run is a clean run: --only refuses, as in run.sh. A scope needs its owner
approval (text and id) in scopes.json.

--mac-surfaces cp-lock,testLiveActivity01,…: the methods whose every group is on one of these surfaces, those named, and the
self-tests, go to one more part, the Mac's (`run.sh --part <run id>`), which tests this run's own
products there; the shards get the rest. The record is then written by a joining run (tap-matrix-sim.yml
with `join`), never by the run that planned it. docs/tap-matrix/run-first.json ({"methods": […]}, if it is there) names the
methods whose parts the Mac runs first. It changes the order only: each method still runs once, whatever the file says.

Usage: ci_plan.py --sha SHA --shards N [--scope NAME] [--only m1,m2] [--mac-surfaces surface|method,…] [--record] --out plan.json
Prints the GitHub matrix (JSON list of shard indices) on stdout. Standard library only.
"""
import argparse, json, os, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.dont_write_bytecode = True   # the checkout stays exactly the commit
import fullrun, mac_only, repeats  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
SELF_TESTS = ["testSelfResolver", "testSelfEvidence", "testSelfLockJudge", "testSelfCardJudge", "testSelfStubLog", "testSelfScreenText",
              "testSelfWorking", "testSelfNear"]
DEFAULT_SECONDS = 600   # about the measured hosted median (shard-weights.json)
MAX_SHARDS = 40
JOB_MINUTES = 345            # the shard job's timeout-minutes (tap-matrix-sim.yml)
SETTLE_MINUTES = 25          # the longest wait for a calm machine: machine_check.sh once, then settle.sh before every method
SETUP_MINUTES = 10           # a hosted shard's Simulator, app and stub: 370 s measured
MAC_PART_SECONDS = 45 * 60   # how long a part of the Mac's is meant to be: sizes the plan, stops nothing
MAC_START_LESS = 300         # shard-weights.json is hosted: its restart and start-up are about this much longer


def select_methods(cases, scope_name, scopes, only):
    """run.sh's selection, line for line: unique methods in group order (a probe, or a proof's repeat, only by name), by scope, then by --only."""
    seen, named = [], [m for m in only.split(",") if m]
    for g in cases["groups"]:
        if not fullrun.in_full_run(g) and g["method"] not in named:
            continue
        if g["method"] not in seen:
            seen.append(g["method"])
    if scope_name:
        sc = scopes[scope_name]
        keep = {g["method"] for g in cases["groups"]
                if g["surface"] in sc.get("surfaces", []) or g["id"] in sc.get("groups", [])}
        seen = [m for m in seen if m in keep]
    return [m for m in named if m in seen] if named else seen   # --only keeps its own order


def mac_methods(cases, methods, surfaces, named=()):
    """The methods that go to the Mac: every one of their groups is on one of `surfaces`, or it is in `named`."""
    on = {}
    for g in cases["groups"]:
        on.setdefault(g["method"], set()).add(g["surface"])
    return [m for m in methods if m in on and (on[m] <= set(surfaces) or m in named)]


def alone(cases):
    """The methods that need a Simulator to themselves (a Gate: another card's widget would read while it taps). The self-tests place none."""
    return {g["method"] for g in cases["groups"] if g.get("alone")}


def crowded(parts, single):
    """The first of `single` that shares its part with another method, or None."""
    for ms in parts:
        ms = [m for m in ms if m not in SELF_TESTS]
        if len(ms) > 1 and single & set(ms):
            return next(m for m in ms if m in single)
    return None


def split(methods, n, weights, first=0.0):
    """Longest-first onto the lightest shard (ties: the lower index); each shard keeps run order. first: what the first one already has."""
    cost = {m: float(weights.get(m, DEFAULT_SECONDS)) for m in methods}
    loads, members = [first] + [0.0] * (n - 1), [set() for _ in range(n)]
    for m in sorted(methods, key=lambda m: (-cost[m], methods.index(m))):
        k = min(range(n), key=lambda i: (loads[i], i))
        loads[k] += cost[m]; members[k].add(m)
    return [[m for m in methods if m in members[k]] for k in range(n)], loads


def longest_minutes(methods, seconds):
    """A shard's job with every wait for a calm machine at its longest: what has to fit in JOB_MINUTES."""
    return SETUP_MINUTES + SETTLE_MINUTES * (len(methods) + 1) + seconds / 60


def mac_parts(methods, weights, single=frozenset(), early=frozenset()):
    """The Mac's methods in parts of about MAC_PART_SECONDS, the self-tests all in the first. Fixed here, before any tap:
    the Mac runs them by number and never splits again. A stopped part costs only itself. Each of `single` is a part of its own, after the others.
    `early`: their parts come before those of the rest (run-first.json: what has no result yet, so that a surprise shows in the evening)."""
    if early & set(methods) and set(methods) - early:
        parts = mac_parts([m for m in methods if m in early], weights, single)
        for q in mac_parts([m for m in methods if m not in early], weights, single):
            ms = [m for m in q["methods"] if m not in SELF_TESTS]   # they are in the first part
            if ms:
                parts.append({"index": len(parts) + 1, "methods": ms, "expectedSeconds": q["expectedSeconds"]})
        return parts
    single, methods = [m for m in methods if m in single], [m for m in methods if m not in single]
    cost = {m: max(60.0, float(weights.get(m, DEFAULT_SECONDS)) - MAC_START_LESS) for m in SELF_TESTS + methods + single}
    own = sum(cost[m] for m in SELF_TESTS)
    n = 1
    while True:
        parts, loads = split(methods, n, cost, own)
        # A method that is longer than a part by itself has one of its own (never the first, which has the self-tests); the others
        # aren't split for it.
        if all(load <= MAC_PART_SECONDS or len(ms) <= (k > 0) for k, (ms, load) in enumerate(zip(parts, loads))) or n > len(methods):
            break
        n += 1
    parts[0] = SELF_TESTS + parts[0]
    parts, loads = parts + [[m] for m in single], loads + [cost[m] for m in single]
    return [{"index": i, "methods": ms, "expectedSeconds": round(load)} for i, (ms, load) in enumerate(((ms, l) for ms, l in zip(parts, loads) if ms), 1)]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sha", required=True); ap.add_argument("--shards", type=int, required=True)
    ap.add_argument("--scope", default=""); ap.add_argument("--only", default="")
    ap.add_argument("--mac-surfaces", default="")
    ap.add_argument("--record", action="store_true"); ap.add_argument("--out", required=True)
    ap.add_argument("--weights", default=os.path.join(REPO, "docs", "tap-matrix", "shard-weights.json"))
    ap.add_argument("--first", default=os.path.join(REPO, "docs", "tap-matrix", "run-first.json"))
    a = ap.parse_args()
    docs = os.path.join(REPO, "docs", "tap-matrix")
    if len(a.sha) != 40:
        print("ci_plan: --sha must be a full 40-hex commit"); return 2
    if a.record and a.only:
        print("ci_plan: a recorded run is a clean run: no --only (use a debug run to try)"); return 2
    scopes = json.load(open(os.path.join(docs, "scopes.json"), encoding="utf-8"))
    if a.scope:
        approval = (scopes.get(a.scope) or {}).get("approval") if isinstance(scopes.get(a.scope), dict) else None
        if not approval or not approval.get("text") or not approval.get("id"):
            print(f"ci_plan: scope '{a.scope}' has no owner approval in docs/tap-matrix/scopes.json"); return 2
    cases = json.load(open(os.path.join(docs, "cases.json"), encoding="utf-8"))
    methods = SELF_TESTS + select_methods(cases, a.scope, scopes, a.only)   # run.sh: the self-tests first
    unknown = [m for m in a.only.split(",") if m and m not in {g["method"] for g in cases["groups"]} and m not in SELF_TESTS]
    if unknown:
        print(f"ci_plan: --only names no method: {', '.join(unknown)}"); return 2
    alone_here = a.shards == 0   # version B (mac_only.py): off unless its file is there
    if alone_here and (why := mac_only.allowed(open(p, encoding="utf-8").read() if os.path.exists(p := os.path.join(REPO, mac_only.FILE)) else None)[1]):
        print(f"ci_plan: --shards must be 1..{MAX_SHARDS}: {why}"); return 2
    if alone_here != (a.mac_surfaces == mac_only.WHOLE):
        print(f"ci_plan: --shards 0 and --mac-surfaces {mac_only.WHOLE} go together, and only so"); return 2
    if not alone_here and not 1 <= a.shards <= MAX_SHARDS:
        print(f"ci_plan: --shards must be 1..{MAX_SHARDS}"); return 2
    weights = json.load(open(a.weights, encoding="utf-8")).get("seconds", {}) if os.path.exists(a.weights) else {}
    mac, asked = None, [s for s in a.mac_surfaces.split(",") if s]
    if alone_here:
        asked = sorted({g["surface"] for g in cases["groups"] if g["method"] in methods})
    if asked:
        named = [s for s in asked if s in methods and s not in SELF_TESTS]   # one method, wherever the rest of its surface runs
        surfaces = [s for s in asked if s not in named]
        unknown = set(surfaces) - {g["surface"] for g in cases["groups"]}
        if unknown:
            print(f"ci_plan: --mac-surfaces names no surface and no method of this run: {', '.join(sorted(unknown))}"); return 2
        there = mac_methods(cases, methods, surfaces, named)
        mac = {"surfaces": surfaces, "named": named, "methods": SELF_TESTS + there}
        if not there or (len(mac["methods"]) == len(methods)) != alone_here:
            print("ci_plan: --mac-surfaces leaves the Mac or the shards nothing to run"); return 2
        early = json.load(open(a.first, encoding="utf-8"))["methods"] if os.path.exists(a.first) else []
        gone = [m for m in early if m not in {g["method"] for g in cases["groups"]}]
        if gone:
            print(f"ci_plan: run-first.json names no method of cases.json: {', '.join(gone)}"); return 2
        mac["parts"], mac["repeats"] = mac_parts(there, weights, alone(cases), frozenset(early)), repeats.LIMIT
    hosted = [m for m in methods if not mac or m not in mac["methods"]]
    n = min(a.shards, len(hosted))
    single = [m for m in hosted if m in alone(cases)]
    if alone_here:
        parts, loads = [], []
    elif len(single) < n:   # each of them on a shard of its own, after the others
        parts, loads = split([m for m in hosted if m not in single], n - len(single), weights)
        parts, loads = parts + [[m] for m in single], loads + [float(weights.get(m, DEFAULT_SECONDS)) for m in single]
    else:
        parts, loads = split(hosted, n, weights)
    shared = crowded(parts, alone(cases))
    if shared:
        print(f"ci_plan: {shared} needs a Simulator to itself: give it to the Mac (--mac-surfaces), or name it alone"); return 2
    plan = {"sha": a.sha, "scope": a.scope, "only": a.only, "record": a.record, "shardCount": n,
            "selfTests": SELF_TESTS, "methods": methods, "mac": mac,
            "shards": [{"index": k + 1, "methods": parts[k], "expectedSeconds": round(loads[k])} for k in range(n)]}
    with open(a.out, "w", encoding="utf-8") as f:
        json.dump(plan, f, indent=1); f.write("\n")
    for s in plan["shards"]:
        print(f"shard {s['index']}/{n}: {len(s['methods'])} methods, ~{s['expectedSeconds'] // 60} min", file=sys.stderr)
        if (most := longest_minutes(s["methods"], s["expectedSeconds"])) > JOB_MINUTES:   # GitHub would stop it: a stop, no result, but its hours lost
            print(f"::warning::shard {s['index']}/{n} could need {most:.0f} min with every wait for a calm machine at its longest, and its job has {JOB_MINUTES}: use more shards", file=sys.stderr)
    if mac:
        print(f"Mac: {len(mac['methods'])} methods in {len(mac['parts'])} parts, ~{[p['expectedSeconds'] // 60 for p in mac['parts']]} min", file=sys.stderr)
    print(json.dumps([s["index"] for s in plan["shards"]]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
