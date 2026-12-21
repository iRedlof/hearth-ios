#!/usr/bin/env python3
"""Merges a hosted tap-matrix run's shards into record.py's inputs (tap-matrix-sim.yml, `assemble`).

Every check here is about the run's integrity; none changes a verdict. Anything wrong becomes a
fault in ci.json, which record.py lists as a harness fault, so the record fails:
- the plan and build jobs passed; there are exactly N shard jobs (`shard k/N`), each concluded
  `success` (from the Actions API, not from the shard), and each uploaded its results;
- each shard ran at the plan's commit and tree, in this run and attempt, the build job's exact
  products (build.json), the plan's methods for it, no override, and its checkout was still exactly
  the commit afterwards;
- every planned method (the self-tests too) has at most one exit status, from its own shard (a
  missing one is record.py's "no exit status" fault);
- every shard used the same Xcode, Simulator runtime and device.
Cases answered exactly once across all shards and DISCOVERY are record.py's own checks, over the
union of the shards' results.

Usage: ci_assemble.py --plan P --build B --shards DIR --jobs J --run-id ID --run-attempt N
                      --repository OWNER/REPO --out DIR
DIR/shard-<k>/ holds shard k's shard.json, results.jsonl and methods.jsonl. J is the run attempt's
jobs (`gh api .../actions/runs/ID/attempts/N/jobs`, `.jobs` merged across pages).
Writes OUT/results.jsonl, methods.jsonl, expected-methods.txt, mode.json, ci.json, meta.json.
"""
import argparse, json, os, sys

WORKFLOW = ".github/workflows/tap-matrix-sim.yml"


def read_jsonl(path):
    out = []
    if os.path.exists(path):
        for line in open(path, encoding="utf-8"):
            line = line.strip()
            if line:
                try:
                    out.append(json.loads(line))
                except ValueError:
                    out.append({"_unparsed": line})
    return out


def job_checks(jobs, n, faults):
    """The jobs' conclusions, from the API: plan, build, and shard 1..n exactly once each."""
    by_name = {}
    for j in jobs:
        by_name.setdefault(j.get("name"), []).append(j)
    for name in ("plan", "build"):
        got = by_name.get(name, [])
        if len(got) != 1 or got[0].get("conclusion") != "success":
            faults.append(f"the {name} job didn't pass ({[g.get('conclusion') for g in got] or 'missing'})")
    shard_jobs = {}
    for k in range(1, n + 1):
        got = by_name.get(f"shard {k}/{n}", [])
        if len(got) != 1:
            faults.append(f"shard {k}/{n}: {len(got)} jobs in this run attempt (exactly 1 needed)")
        shard_jobs[k] = got[0] if len(got) == 1 else {}
        if got and got[0].get("conclusion") != "success":
            faults.append(f"shard {k}/{n}: its job concluded {got[0].get('conclusion')!r}")
    stray = sorted(nm for nm in by_name if nm and nm.startswith("shard ") and
                   nm not in {f"shard {k}/{n}" for k in range(1, n + 1)})
    if stray:
        faults.append(f"shard jobs the plan didn't make: {', '.join(stray)}")
    return shard_jobs


def shard_checks(k, plan, build, tree, s, args, faults):
    n = plan["shardCount"]
    want = next(x["methods"] for x in plan["shards"] if x["index"] == k)
    expect = {"index": k, "shardCount": n, "sha": plan["sha"], "tree": tree,
              "runId": str(args.run_id), "runAttempt": str(args.run_attempt), "build": build, "methods": want,
              "overrides": "", "treeCleanAfter": True}
    for key, v in expect.items():
        if s.get(key) != v:
            faults.append(f"shard {k}/{n}: {key} is {str(s.get(key))[:80]!r}, not the plan's {str(v)[:80]!r}")


def main():
    ap = argparse.ArgumentParser()
    for a in ("--plan", "--build", "--shards", "--jobs", "--run-id", "--run-attempt", "--repository", "--out", "--tree"):
        ap.add_argument(a, required=True)
    args = ap.parse_args()
    plan = json.load(open(args.plan, encoding="utf-8"))
    build = json.load(open(args.build, encoding="utf-8"))
    jobs = json.load(open(args.jobs, encoding="utf-8"))
    n, faults = plan["shardCount"], []
    if build.get("builtFrom") != plan["sha"] or build.get("tree") != args.tree:
        faults.append("the build job's products aren't from the plan's commit and tree")
    shard_jobs = job_checks(jobs, n, faults)
    owner = {m: x["index"] for x in plan["shards"] for m in x["methods"]}
    if sorted(owner) != sorted(plan["methods"]) or sum(len(x["methods"]) for x in plan["shards"]) != len(plan["methods"]):
        faults.append("the plan's shards don't hold every method exactly once")
    results, statuses, shards, env, overrides = [], {}, [], set(), set()
    for k in range(1, n + 1):
        d = os.path.join(args.shards, f"shard-{k}")
        sj = os.path.join(d, "shard.json")
        job = shard_jobs.get(k) or {}
        entry = {"index": k, "job": f"shard {k}/{n}", "jobId": job.get("id"), "conclusion": job.get("conclusion"),
                 "artifact": os.path.exists(sj)}
        if not os.path.exists(sj):
            faults.append(f"shard {k}/{n}: no results uploaded (it crashed, was stopped or never ran)")
            shards.append(entry); continue
        s = json.load(open(sj, encoding="utf-8"))
        shard_checks(k, plan, build, args.tree, s, args, faults)
        entry.update({"methods": len(s.get("methods") or []), "startedAt": s.get("startedAt"), "endedAt": s.get("endedAt"),
                      "runtime": s.get("runtime")})
        shards.append(entry)
        env.add((s.get("xcode"), s.get("runtime"), s.get("device")))
        overrides |= set(str(s.get("overrides") or "").split())
        results += read_jsonl(os.path.join(d, "results.jsonl"))
        for st in read_jsonl(os.path.join(d, "methods.jsonl")):
            m = st.get("method")
            if owner.get(m) != k:
                faults.append(f"shard {k}/{n} reported {m!r}, which the plan gave to shard {owner.get(m)}"); continue
            if m in statuses:
                faults.append(f"{m}: more than one exit status"); continue
            statuses[m] = st
    merged = []
    for m in plan["methods"]:
        if m in statuses:
            merged.append(statuses[m])   # a missing one is record.py's fault ("no exit status")
    if len(env) > 1:
        faults.append(f"the shards ran on different Xcodes, runtimes or devices: {sorted(map(str, env))}")
    xcode, runtime, device = sorted(env)[0] if len(env) == 1 else ("mixed", "mixed", "mixed")
    os.makedirs(args.out, exist_ok=True)
    with open(os.path.join(args.out, "results.jsonl"), "w", encoding="utf-8") as f:
        for r in results:
            f.write(json.dumps(r, sort_keys=True) + "\n")
    with open(os.path.join(args.out, "methods.jsonl"), "w", encoding="utf-8") as f:
        for st in merged:
            f.write(json.dumps(st, sort_keys=True) + "\n")
    with open(os.path.join(args.out, "expected-methods.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(plan["methods"]) + "\n")
    # run.sh's rule: clean means no --only, a fresh build and no override env. Each job checked out
    # exactly the commit on a fresh runner (and each shard re-checked it afterwards).
    clean = not plan["only"] and not overrides
    mode = {"clean": clean, "only": plan["only"], "noBuild": False, "overrides": " ".join(sorted(overrides)), "scope": plan["scope"],
            "freshTree": True, "runner": "github-actions"}
    json.dump(mode, open(os.path.join(args.out, "mode.json"), "w"), sort_keys=True)
    ci = {"runId": str(args.run_id), "runAttempt": str(args.run_attempt), "repository": args.repository,
          "workflow": WORKFLOW, "shardCount": n, "shards": shards,
          "faults": [{"group": "*", "target": "ci", "detail": f} for f in faults]}
    json.dump(ci, open(os.path.join(args.out, "ci.json"), "w"), indent=1, sort_keys=True)
    json.dump({"xcode": xcode, "runtime": runtime, "device": device}, open(os.path.join(args.out, "meta.json"), "w"))
    print(f"assemble: {n} shards, {len(results)} results, {len(merged)} method statuses, {len(faults)} faults")
    for f in faults:
        print(f"  fault: {f}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
