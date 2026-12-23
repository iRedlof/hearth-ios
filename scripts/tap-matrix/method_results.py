#!/usr/bin/env python3
"""Stores one method's results, and proves none was lost (rerun L, 2026-12-22: a failed result's log line
was cut at ~1,000 characters, dropped, and the method counted as passed).

The harness writes every result to its own file (one JSON line, numbered `n` from 1). For each it also
logs a short `TAPMATRIX-RESULT {n, group, row, result}`, and at the method's end one
`TAPMATRIX-END {method, count, failed, unexpected, launches}`. The file is what is stored; the log is the witness.
A fault, each stored as a failed "*" result (so the record can't pass) and exit 1:
  - a line of either that doesn't parse, or a number missing, repeated or out of order;
  - a result in one and not in the other, or with another group, row or verdict;
  - no end line (a crash, a watchdog stop), or a count of results, failures or unexpected failures there that
    isn't what the stored results say (unexpected: failed, and not an approved symptom of symptoms.py);
  - more app launches than the Simulator bears in one method (12);
  - no result at all, for any method but a testSelf*;
  - failures the scope doesn't allow, from a method that exited 0.

Usage: method_results.py --method M --log TEST.log --runner RUNNER.jsonl --results R.jsonl
                         --methods METHODS.jsonl --rc N --watchdog true|false [--scope-rows FILE]
Standard library only.
"""
import argparse, json, os, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import symptoms

MAX_LAUNCHES = 12   # RenderSupport.maxLaunchesPerTest
RESULT, END = "TAPMATRIX-RESULT ", "TAPMATRIX-END "


def parsed(text):
    """The JSON object `text` is, or None."""
    try:
        value = json.loads(text)
    except ValueError:
        return None
    return value if isinstance(value, dict) else None


def lines_of(path):
    if not os.path.exists(path):
        return []
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read().split("\n")


def reconcile(method, log_lines, runner_lines, rc, scope=None):
    """(the stored results, the faults) of one method."""
    faults = []
    stored = [parsed(line) for line in runner_lines if line.strip()]
    logged = [parsed(line.split(RESULT, 1)[1]) for line in log_lines if RESULT in line]
    ends = [parsed(line.split(END, 1)[1]) for line in log_lines if END in line]
    for name, items in (("result file", stored), ("log", logged)):
        broken = sum(1 for i in items if i is None)
        if broken:
            faults.append(f"{broken} line(s) of the {name} don't parse")
    if len(stored) != len(logged):
        faults.append(f"{len(logged)} results logged, {len(stored)} stored")
    good, seen = [r for r in stored if r is not None], [r for r in logged if r is not None]
    for name, items in (("result file", good), ("log", seen)):
        if [i.get("n") for i in items] != list(range(1, len(items) + 1)):
            faults.append(f"the {name}'s numbers aren't 1 to {len(items)}")
    key = lambda r: (r.get("n"), r.get("group"), r.get("row"), r.get("result"))
    if [key(r) for r in good] != [key(r) for r in seen]:
        faults.append("the log and the result file don't hold the same results")
    if method.startswith("testSelf"):
        return good, faults   # answered by the exit code; results are neither needed nor expected
    if not good:
        faults.append("no result at all")
    if len(ends) != 1 or ends[0] is None:
        faults.append(f"{len(ends)} end lines (exactly 1, readable): the method didn't finish")
    else:
        end = ends[0]
        if end.get("method") != method or end.get("count") != len(good):
            faults.append(f"the end line says {end.get('count')} results for {end.get('method')}, {len(good)} stored")
        failed = [r for r in good if r.get("result") == "failed"]
        allowed = [r for r in failed if r.get("row") in (scope or {}).get("symptoms", {})
                   and symptoms.is_symptom(r["row"], r, scope.get("approval"))]
        for name, value in (("failed", len(failed)), ("unexpected", len(failed) - len(allowed))):
            if end.get(name) != value:
                faults.append(f"the end line says {end.get(name)} {name}, the results say {value}")
        if len(failed) > len(allowed) and rc == 0:
            faults.append(f"{len(failed) - len(allowed)} failures, but xcodebuild exited 0")
        launches = end.get("launches")
        if not isinstance(launches, int) or launches > MAX_LAUNCHES:
            faults.append(f"{launches} app launches (at most {MAX_LAUNCHES})")
    return good, faults


def main():
    ap = argparse.ArgumentParser()
    for a in ("--method", "--log", "--runner", "--results", "--methods", "--rc", "--watchdog"):
        ap.add_argument(a, required=True)
    ap.add_argument("--scope-rows", default="")
    args = ap.parse_args()
    scope = json.load(open(args.scope_rows, encoding="utf-8")) if args.scope_rows else None
    rc = int(args.rc)
    good, faults = reconcile(args.method, lines_of(args.log), lines_of(args.runner), rc, scope)
    with open(args.results, "a", encoding="utf-8") as f:
        for r in good:
            f.write(json.dumps(dict(r, method=args.method), sort_keys=True) + "\n")
        for fault in faults:
            f.write(json.dumps({"group": args.method, "row": "*", "target": "results", "result": "failed",
                                "detail": f"{fault} (see test-{args.method}.log)"}) + "\n")
    count = {v: sum(1 for r in good if r.get("result") == v) for v in ("passed", "failed", "outOfScope")}
    with open(args.methods, "a", encoding="utf-8") as f:
        f.write(json.dumps({"method": args.method, "rc": rc, "watchdog": args.watchdog == "true",
                            "stored": len(good), "faults": len(faults)}) + "\n")
    print(f"{args.method}: {count['passed']} passed, {count['failed']} failed, {count['outOfScope']} not tapped (xcodebuild {rc})"
          + "".join(f" · RESULTS LOST OR INCOMPLETE: {x}" for x in faults))
    return 1 if faults else 0


if __name__ == "__main__":
    sys.exit(main())
