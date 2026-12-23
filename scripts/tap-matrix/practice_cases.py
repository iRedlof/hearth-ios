#!/usr/bin/env python3
"""practice_cases.py <cases.json> <methods> <case ids>: PRACTICE ONLY. Whether TAPMATRIX_ONLY_CASES may be used as given (both lists comma separated).

With that variable a ChargePoint sweep's method taps the named cases alone and leaves its sweep out (TapMatrixEngine.runCard), so a case that was
never tried isn't met first in the long run. Without it every method runs whole. Such a run is never a record: the variable is an override, which
run.sh refuses with a recorded run and with a part, ci_shard.sh refuses on GitHub, and record.py refuses the mark each of its results carries.
Exit 0 when each case is known, named once and in a named method, and each named method is a sweep with a case; else 2 with the reason."""
import json
import sys


def fault(groups, methods, ids):
    """Why the two lists don't fit, or None."""
    sweeps, of = {}, {}
    for g in groups:
        if g["surface"] == "cp-widget" and g.get("discover") and not g.get("proofOnly"):
            sweeps.setdefault(g["method"], []).append(g["id"])
            of.update({c["id"]: g["method"] for c in g.get("cases", [])})
    if not ids:
        return "TAPMATRIX_ONLY_CASES names no case"
    if len(set(ids)) != len(ids):
        return "a case is named twice"
    if not methods:
        return "TAPMATRIX_ONLY_CASES goes with --only and its methods"
    if bad := [m for m in methods if m not in sweeps]:
        return f"{bad[0]} is no ChargePoint sweep: it always runs whole"
    if bad := [i for i in ids if i not in of]:
        return f"{bad[0]} is no case of a ChargePoint sweep"
    if bad := [i for i in ids if of[i] not in methods]:
        return f"{bad[0]} is a case of {of[bad[0]]}, which --only doesn't name"
    if bad := [m for m in methods if m not in {of[i] for i in ids}]:
        return f"no case of {bad[0]} is named"
    return None


if __name__ == "__main__":
    with open(sys.argv[1], encoding="utf-8") as f:
        why = fault(json.load(f)["groups"], [m for m in sys.argv[2].split(",") if m], [i for i in sys.argv[3].split(",") if i])
    if why:
        print(f"practice_cases: {why}")
        sys.exit(2)
