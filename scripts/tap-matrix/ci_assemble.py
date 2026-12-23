#!/usr/bin/env python3
"""Joins a split tap-matrix run's parts into record.py's inputs (tap-matrix-sim.yml, `assemble`).

The parts: GitHub's shards of one run (`shard k/N`), and the Mac's part when the plan has one. Every rule here is
about the run's integrity; none judges or changes a tap. Anything wrong is a fault in ci.json, which record.py lists
as a harness fault, so the record fails. The rules:

 1. One plan: its commit is the record's, and its parts hold every planned method exactly once.
 2. One build: the plan's `build` job made it, from the plan's commit and tree, and every part tested exactly its
    products (the hashes of build.json). No host builds for itself.
 3. The plan and build jobs, and exactly N shard jobs, each concluded `success` (from the Actions API).
 4. Every part ran the plan's methods for it, with no override, and its checkout was still exactly the commit.
 5. Every part ran with the same Xcode build, iOS build and device. The products were built by the release's Xcode
    (release_xcode.py), which may be another one than ran them: the record names both.
 6. A part is finished when each of its methods has an exit status. Exactly one attempt of each part is finished,
    and it is the last: a missing part, a cancelled one and one finished twice are faults. An attempt that was
    dropped or stopped may be run again, alone.
 7. A failure is never repeated away. Whatever failed in an attempt that was then stopped is a fault, whatever the next
    attempt found (`stopped_faults` says which signs are a failure, and which only a stop). What a stopped attempt
    passed is not used.
 8. Every method's exit status comes from the part the plan gave it to, once. No status: record.py's fault.
Cases answered exactly once and DISCOVERY are record.py's own checks, over the union of the finished parts.

Usage: ci_assemble.py --plan P --build B --build-toolchain T --parts DIR --jobs J --run-id ID --run-attempt N
                      --repository OWNER/REPO --tree TREE --out DIR [--mac-commit SHA] [--by-run ID --by-attempt N]
DIR/<part>-a<attempt>[-c<chunk>]/ holds part.json, results.jsonl, methods.jsonl, and runner-<method>.jsonl, what each
method wrote as it went (part: `shard-<k>` or `mac`; each
chunk's upload holds all of its attempt so far, so the highest chunk counts). J: the jobs of the shards' run, at its
last attempt. --by-run: the run that joins and signs, when it isn't the shards' own.
Writes OUT/results.jsonl, methods.jsonl, expected-methods.txt, mode.json, ci.json, meta.json.
"""
import argparse, collections, glob, json, os, re, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ci_part, release_xcode  # noqa: E402

WORKFLOW = ".github/workflows/tap-matrix-sim.yml"
NAME = re.compile(r"(shard-\d+|mac)-a(\d+)(?:-c(\d+))?")


def read_jsonl(path):
    out = []
    if os.path.exists(path):
        for line in open(path, encoding="utf-8", errors="replace"):
            line = line.strip()
            if line:
                try:
                    out.append(json.loads(line))
                except ValueError:
                    out.append({"group": "*", "row": "*", "target": "results", "result": "failed", "detail": f"a line that doesn't parse: {line[:80]}"})
    return out


def job_checks(jobs, n, faults):
    """Rule 3. The jobs' conclusions, from the API: plan, build, and shard 1..n exactly once each."""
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


def uploads(root, faults):
    """{part: {attempt: its last upload's directory}}; a name that isn't a part's is a fault."""
    last = collections.defaultdict(dict)
    for name in sorted(os.listdir(root)) if os.path.isdir(root) else []:
        m = NAME.fullmatch(name)
        if not m:
            faults.append(f"an upload that is no part's: {name}"); continue
        part, attempt, chunk = m.group(1), int(m.group(2)), int(m.group(3) or 0)
        if chunk >= last[part].get(attempt, (-1, ""))[0]:
            last[part][attempt] = (chunk, os.path.join(root, name))
    return {part: {a: d for a, (_, d) in sorted(of.items())} for part, of in last.items()}


KILLED = {128 + s for s in (1, 2, 9, 15)}   # ended by a signal from outside: HUP, INT, KILL, TERM


def stopped_faults(d, part, methods):
    """Rule 7: what failed in an attempt that didn't finish, so running it again can't make it good. [] means only a
    stop: GitHub had no Mac, dropped the runner, or somebody stopped it.

    A failure is any of: a failed result; a method that ended with an exit status other than 0, by the watchdog (it
    also strikes when a test hangs, so it is never taken for a stop), or with faults in its results; a failed result a
    method had written when it was cut short; a file that is missing, doesn't parse, or holds fewer methods than
    part.json says ran.
    Only a stop: nothing uploaded; or part.json and both files whole, with nothing of the above. One exit status may
    then be a signal's (KILLED), with no watchdog: the last one, for the method that was running."""
    if part is None and not os.path.exists(os.path.join(d, "methods.jsonl")) and not os.path.exists(os.path.join(d, "results.jsonl")):
        return []
    out = [f"{f} is missing" for f in ("results.jsonl", "methods.jsonl") if not os.path.exists(os.path.join(d, f))]
    statuses = read_jsonl(os.path.join(d, "methods.jsonl"))
    if part is None:
        out.append("part.json is missing or doesn't parse")
    elif len(statuses) < (part.get("done") or 0):
        out.append(f"methods.jsonl holds {len(statuses)} of the {part['done']} methods that ran")
    ended = set()
    for i, s in enumerate(statuses):
        m, rc = s.get("method"), s.get("rc")
        if not isinstance(m, str) or not isinstance(rc, int):
            out.append(f"methods.jsonl can't be read ({str(s.get('detail'))[:80]})"); continue
        if s.get("watchdog") is not False:
            out.append(f"{m} was stopped by the watchdog")
        elif rc in KILLED and i == len(statuses) - 1:
            continue   # the method that was running when it was stopped: what it had written is read below
        elif rc != 0:
            out.append(f"{m} ended with exit {rc}")
        elif s.get("faults") != 0:
            out.append(f"{m} has {s.get('faults')} faults in its results")
        ended.add(m)
    results = read_jsonl(os.path.join(d, "results.jsonl"))
    for m in methods:
        if m not in ended:
            for path in glob.glob(os.path.join(glob.escape(d), "**", f"runner-{m}.jsonl"), recursive=True):
                results += [r for r in read_jsonl(path)[:-1] + read_last(path) if r not in results]
    return out + [f"{r.get('row')} in {r.get('group')} ({str(r.get('detail'))[:100]})" for r in results if r.get("result") == "failed"]


def read_last(path):
    """The last line of a file whose writer was killed: half a line is no failure."""
    lines = [line for line in open(path, encoding="utf-8", errors="replace").read().split("\n") if line.strip()]
    try:
        return [json.loads(lines[-1])] if lines else []
    except ValueError:
        return []


def read_part(d):
    try:
        return json.load(open(os.path.join(d, "part.json"), encoding="utf-8"))
    except (OSError, ValueError):   # stopped_faults says what that means
        return None


def finished_attempt(label, methods, attempts, faults):
    """Rules 6 and 7: the one attempt that counts (its directory, part.json, number), or None."""
    seen, done = [], []
    for number, d in sorted(attempts.items()):
        part = read_part(d)
        ok = bool(part and part.get("finished") is True)
        failed = [r for r in read_jsonl(os.path.join(d, "results.jsonl")) if r.get("result") == "failed"] if ok else stopped_faults(d, part, methods)
        seen.append({"attempt": number, "finished": ok, "methodsDone": (part or {}).get("done", 0), "failed": len(failed)})
        if ok:
            done.append((d, part, number))
        else:
            faults += [f"{label}: attempt {number} was stopped after a failure, which stays: {why}" for why in failed]
    if not done:
        faults.append(f"{label}: no finished attempt ({'nothing was uploaded' if not seen else 'it was dropped, stopped or cancelled'})")
    elif len(done) > 1:
        faults.append(f"{label}: finished in attempts {[n for _, _, n in done]}: a finished part is never run again")
    elif done[0][2] != max(attempts):
        faults.append(f"{label}: attempt {done[0][2]} finished, and it was run again after that")
    return (done[0] if len(done) == 1 else None), seen


def part_checks(label, name, part, number, methods, plan, build, tree, run_id, faults):
    """Rules 2 and 4, for the attempt that counts."""
    if part.get("build") != build or (part.get("build") or {}).get("tree") != tree:
        faults.append(f"{label}: it tested other products than the build job's")
    for key, want in {"part": name.replace("shard-", ""), "attempt": number, "sha": plan["sha"], "runId": str(run_id),
                      "methods": methods, "overrides": "", "treeClean": True}.items():
        if part.get(key) != want:
            faults.append(f"{label}: {key} is {str(part.get(key))[:80]!r}, not the plan's {str(want)[:80]!r}")


def main():
    ap = argparse.ArgumentParser()
    for a in ("--plan", "--build", "--build-toolchain", "--parts", "--jobs", "--run-id", "--run-attempt", "--repository", "--out", "--tree"):
        ap.add_argument(a, required=True)
    ap.add_argument("--mac-commit", default=""); ap.add_argument("--by-run", default=""); ap.add_argument("--by-attempt", default="")
    args = ap.parse_args()
    plan = json.load(open(args.plan, encoding="utf-8"))
    build = json.load(open(args.build, encoding="utf-8"))
    jobs = json.load(open(args.jobs, encoding="utf-8"))
    n, mac, faults = plan["shardCount"], plan.get("mac"), []
    if build.get("builtFrom") != plan["sha"] or build.get("tree") != args.tree:
        faults.append("the build job's products aren't from the plan's commit and tree")
    if not all(isinstance(build.get(k), str) and len(build[k]) == 64 for k in ("app", "widgets", "testBundle")):
        faults.append("the build job's products aren't all hashed")
    shard_jobs = job_checks(jobs, n, faults)
    given = {f"shard-{x['index']}": x["methods"] for x in plan["shards"]}
    if mac:
        given["mac"] = mac["methods"]
    held = collections.Counter(m for ms in given.values() for m in ms)
    if sorted(held) != sorted(plan["methods"]) or set(held.values()) != {1} or len(plan["shards"]) != n:
        faults.append("the plan's parts don't hold every method exactly once")
    here = uploads(args.parts, faults)
    for stray in sorted(set(here) - set(given)):
        faults.append(f"{stray}: a part the plan didn't make")
    if mac and not re.fullmatch(r"[0-9a-f]{40}", args.mac_commit):
        faults.append("the Mac's part names no commit it was read from")
    results, statuses, listed, env, overrides, clean_tree = [], {}, {}, {}, set(), True
    other = release_xcode.why_not(args.build_toolchain, release_xcode.from_tree)
    if other:
        faults.append(f"the build: {other}")
    for name, methods in given.items():
        k = int(name.split("-")[1]) if name != "mac" else None
        label = f"shard {k}/{n}" if k else "the Mac's part"
        entry, chosen = {"methods": len(methods)}, None
        if k:
            job = shard_jobs.get(k) or {}
            entry.update({"index": k, "job": f"shard {k}/{n}", "jobId": job.get("id"), "conclusion": job.get("conclusion")})
        chosen, entry["attempts"] = finished_attempt(label, methods, here.get(name, {}), faults)
        listed[name] = entry
        if not chosen:
            continue
        d, part, number = chosen
        part_checks(label, name, part, number, methods, plan, build, args.tree, args.run_id, faults)
        entry.update({key: part.get(key) for key in ("startedAt", "endedAt", "toolchain", "runtime", "device", "host")})
        env[label] = tuple(ci_part.environment(str(part.get("toolchain")), part.get("runtime"), part.get("device")))
        overrides |= set(str(part.get("overrides") or "").split()); clean_tree = clean_tree and part.get("treeClean") is True
        results += read_jsonl(os.path.join(d, "results.jsonl"))
        for st in read_jsonl(os.path.join(d, "methods.jsonl")):
            m = st.get("method")
            if m not in methods:
                faults.append(f"{label} reported {m!r}, which the plan didn't give it"); continue
            if m in statuses:
                faults.append(f"{m}: more than one exit status"); continue
            statuses[m] = st
    tested = set(env.values())   # rule 5
    if len(tested) > 1:
        faults.append("the parts ran on different Xcodes, iOS builds or devices: " + "; ".join(f"{k}: {', '.join(map(str, v))}" for k, v in sorted(env.items())))
    xcode, runtime, device = sorted(tested)[0] if len(tested) == 1 else ("mixed", "mixed", "mixed")
    os.makedirs(args.out, exist_ok=True)

    def lines(name, items):
        with open(os.path.join(args.out, name), "w", encoding="utf-8") as f:
            f.writelines(json.dumps(i, sort_keys=True) + "\n" for i in items)
    lines("results.jsonl", results)
    lines("methods.jsonl", [statuses[m] for m in plan["methods"] if m in statuses])
    with open(os.path.join(args.out, "expected-methods.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(plan["methods"]) + "\n")
    # run.sh's rule: clean means no --only, a build of exactly the commit and no override env.
    mode = {"clean": not plan["only"] and not overrides and clean_tree, "only": plan["only"], "noBuild": False,
            "overrides": " ".join(sorted(overrides)), "scope": plan["scope"], "freshTree": True, "runner": "github-actions"}
    json.dump(mode, open(os.path.join(args.out, "mode.json"), "w"), sort_keys=True)
    ci = {"runId": str(args.by_run or args.run_id), "runAttempt": str(args.by_attempt or args.run_attempt),
          "shardsRunId": str(args.run_id), "shardsRunAttempt": str(args.run_attempt),
          "repository": args.repository, "workflow": WORKFLOW, "shardCount": n,
          "shards": [listed[f"shard-{k}"] for k in range(1, n + 1)],
          "mac": dict(listed["mac"], commit=args.mac_commit, surfaces=mac["surfaces"]) if mac else None,
          "faults": [{"group": "*", "target": "ci", "detail": f} for f in faults]}
    json.dump(ci, open(os.path.join(args.out, "ci.json"), "w"), indent=1, sort_keys=True)
    json.dump({"xcode": xcode, "buildXcode": args.build_toolchain.split(", CoreSimulator")[0], "runtime": runtime, "device": device}, open(os.path.join(args.out, "meta.json"), "w"))
    print(f"assemble: {n} shards{' and the Mac' if mac else ''}, {len(results)} results, {len(statuses)} method statuses, {len(faults)} faults")
    for f in faults:
        print(f"  fault: {f}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
