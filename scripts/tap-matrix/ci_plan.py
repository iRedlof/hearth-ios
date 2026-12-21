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

Usage: ci_plan.py --sha SHA --shards N [--scope NAME] [--only m1,m2] [--record] --out plan.json
Prints the GitHub matrix (JSON list of shard indices) on stdout. Standard library only.
"""
import argparse, json, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
SELF_TESTS = ["testSelfResolver", "testSelfLockJudge", "testSelfCardJudge", "testSelfStubLog", "testSelfScreenText"]
DEFAULT_SECONDS = 600   # about the measured hosted median (shard-weights.json)
MAX_SHARDS = 40


def select_methods(cases, scope_name, scopes, only):
    """run.sh's selection, line for line: unique methods in group order, by scope, then by --only."""
    seen = []
    for g in cases["groups"]:
        if g["method"] not in seen:
            seen.append(g["method"])
    wanted = [m for m in only.split(",") if m]
    if scope_name:
        sc = scopes[scope_name]
        keep = {g["method"] for g in cases["groups"]
                if g["surface"] in sc.get("surfaces", []) or g["id"] in sc.get("groups", [])}
        seen = [m for m in seen if m in keep]
    return [m for m in seen if not wanted or m in wanted]


def split(methods, n, weights):
    """Longest-first onto the lightest shard (ties: the lower index); each shard keeps run order."""
    cost = {m: float(weights.get(m, DEFAULT_SECONDS)) for m in methods}
    loads, members = [0.0] * n, [set() for _ in range(n)]
    for m in sorted(methods, key=lambda m: (-cost[m], methods.index(m))):
        k = min(range(n), key=lambda i: (loads[i], i))
        loads[k] += cost[m]; members[k].add(m)
    return [[m for m in methods if m in members[k]] for k in range(n)], loads


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sha", required=True); ap.add_argument("--shards", type=int, required=True)
    ap.add_argument("--scope", default=""); ap.add_argument("--only", default="")
    ap.add_argument("--record", action="store_true"); ap.add_argument("--out", required=True)
    ap.add_argument("--weights", default=os.path.join(REPO, "docs", "tap-matrix", "shard-weights.json"))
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
    if not 1 <= a.shards <= MAX_SHARDS:
        print(f"ci_plan: --shards must be 1..{MAX_SHARDS}"); return 2
    n = min(a.shards, len(methods))
    weights = json.load(open(a.weights, encoding="utf-8")).get("seconds", {}) if os.path.exists(a.weights) else {}
    parts, loads = split(methods, n, weights)
    plan = {"sha": a.sha, "scope": a.scope, "only": a.only, "record": a.record, "shardCount": n,
            "selfTests": SELF_TESTS, "methods": methods,
            "shards": [{"index": k + 1, "methods": parts[k], "expectedSeconds": round(loads[k])} for k in range(n)]}
    with open(a.out, "w", encoding="utf-8") as f:
        json.dump(plan, f, indent=1); f.write("\n")
    for s in plan["shards"]:
        print(f"shard {s['index']}/{n}: {len(s['methods'])} methods, ~{s['expectedSeconds'] // 60} min", file=sys.stderr)
    print(json.dumps([s["index"] for s in plan["shards"]]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
