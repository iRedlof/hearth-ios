#!/usr/bin/env python3
"""Joins a split tap-matrix run's parts into record.py's inputs (tap-matrix-sim.yml, `assemble`).

The parts: GitHub's shards of one run (`shard k/N`), and the Mac's part when the plan has one. Every rule here is
about the run's integrity; none judges or changes a tap. Anything wrong is a fault in ci.json, which record.py lists
as a harness fault, so the record fails. The rules:

 1. One plan: its commit is the record's, and its parts hold every planned method exactly once.
 2. One build: the plan's `build` job made it, from the plan's commit and tree, and every part tested exactly its
    products (the hashes of build.json). No host builds for itself.
 3. The plan and build jobs, and exactly N shard jobs, each concluded `success` on a machine of GitHub's (from the
    Actions API).
 4. Every part ran the plan's methods for it, with no override, and its checkout was still exactly the commit.
 5. Every part ran with the same Xcode build, iOS build and device. The products were built by the release's Xcode
    (release_xcode.py), which may be another one than ran them: the record names both.
 6. A part is finished when each of its methods has an exit status. Exactly one attempt of each part is finished,
    and it is the last: a missing part, a cancelled one and one finished twice are faults. An attempt that was
    dropped or stopped may be run again, alone. One exception, for the Mac's parts only: repeats.py's closed list.
 7. A failure is never repeated away. Whatever failed in an attempt that was then stopped is a fault, whatever the next
    attempt found (`stopped_faults` says which signs are a failure, and which only a stop). What a stopped attempt
    passed is not used. GitHub's own list of every attempt's jobs says which attempts ran, not the uploads: an attempt
    without one is listed too, and a chunk that ended without its upload is a fault, because what it found isn't known.
    A chunk that was cancelled or never ended is only a stop. The Mac numbers its attempts from 1 without a gap.
 8. Every method's exit status comes from the part the plan gave it to, once. No status: record.py's fault.
Cases answered exactly once and DISCOVERY are record.py's own checks, over the union of the finished parts.

Usage: ci_assemble.py --plan P --build B --build-toolchain T --parts DIR --jobs J --run-id ID --run-attempt N
                      --repository OWNER/REPO --tree TREE --other-runs F --out DIR [--mac-commit SHA] [--by-run ID --by-attempt N]
DIR/<part>-a<attempt>[-c<chunk>]/ holds part.json, results.jsonl, methods.jsonl, and runner-<method>.jsonl, what each
method wrote as it went (part: `shard-<k>` or `mac-<k>`; each
chunk's upload holds all of its attempt so far, so the highest chunk counts). J: {attempt: its jobs}, every attempt of
the shards' run up to N. F: the other runs at the commit (ci_runs.py list); the Mac's own come with its part
(mac-history.json). They are named in the record; the gate judges them. --by-run: the run that joins and signs, when it isn't the shards' own.
Writes OUT/results.jsonl, methods.jsonl, expected-methods.txt, mode.json, ci.json, meta.json.
"""
import argparse, collections, glob, json, os, re, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ci_part, ci_provenance, mac_only, release_xcode, repeats  # noqa: E402

WORKFLOW = ".github/workflows/tap-matrix-sim.yml"
NAME = re.compile(r"((?:shard|mac)-\d+)-a(\d+)(?:-c(\d+))?")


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
        faults += [f"the {name} job {why}" for g in got for why in ci_provenance.elsewhere(g)]
    shard_jobs = {}
    for k in range(1, n + 1):
        got = by_name.get(f"shard {k}/{n}", [])
        if len(got) != 1:
            faults.append(f"shard {k}/{n}: {len(got)} jobs in this run attempt (exactly 1 needed)")
        shard_jobs[k] = got[0] if len(got) == 1 else {}
        if got and got[0].get("conclusion") != "success":
            faults.append(f"shard {k}/{n}: its job concluded {got[0].get('conclusion')!r}")
    # (Version B plans no shard: GitHub then lists the job it left out once, as skipped.)
    stray = sorted(nm for nm in by_name if nm and nm.startswith("shard ") and (n or any(j.get("conclusion") != "skipped" for j in by_name[nm])) and
                   nm not in {f"shard {k}/{n}" for k in range(1, n + 1)})
    if stray:
        faults.append(f"shard jobs the plan didn't make: {', '.join(stray)}")
    return shard_jobs


def attempts_run(jobs, k, n, faults):
    """{attempt: {chunk: its step's conclusion}}: the attempts in which GitHub gave shard k a machine.

    A new attempt lists the jobs it keeps under a new id and its own attempt number; only their start stays the old
    one. So a job that started when an earlier attempt's did is that one, not another run of the shard."""
    out, started = {}, set()
    for number in sorted(map(int, jobs)):
        for j in [j for j in jobs[str(number)] if j.get("name") == f"shard {k}/{n}"]:
            if not j.get("runner_name") or j.get("started_at") in started:
                continue   # it only waited, or it is kept from an earlier attempt
            started.add(j.get("started_at"))
            steps = {int(m.group(1)): s.get("conclusion") for s in j.get("steps") or []
                     if (m := re.fullmatch(r"Chunk (\d+)", str(s.get("name")))) and s.get("conclusion") != "skipped"}
            faults += [f"shard {k}/{n}: attempt {number} {why}" for why in ci_provenance.elsewhere(j)]
            if number in out:
                faults.append(f"shard {k}/{n}: attempt {number} has more than one job")
            if j.get("conclusion") == "success" and not steps:
                faults.append(f"shard {k}/{n}: attempt {number} passed, and GitHub lists no chunk of it")
            out[number] = steps
    return out


def shard_uploads(label, ran, here, faults):
    """{attempt: its last upload's directory, or None}, over what GitHub says ran (rule 7)."""
    for number in sorted(set(here) - set(ran)):
        faults.append(f"{label}: an upload of attempt {number}, which GitHub says didn't run")
    for number, steps in ran.items():
        for chunk, end in sorted(steps.items()):
            if end not in (None, "cancelled") and chunk not in here.get(number, {}):
                faults.append(f"{label}: attempt {number}'s chunk {chunk} ended ({end}) and its upload is missing: what it found isn't known")
    return {number: last_of(here.get(number)) for number in sorted(set(ran) | set(here))}


def last_of(chunks):
    return chunks[max(chunks)] if chunks else None


def uploads(root, faults):
    """{part: {attempt: {chunk: its upload's directory}}}; a name that isn't a part's is a fault."""
    out = collections.defaultdict(lambda: collections.defaultdict(dict))
    for name in sorted(os.listdir(root)) if os.path.isdir(root) else []:
        m = NAME.fullmatch(name)
        if name == MAC_HISTORY:
            continue
        if not m:
            faults.append(f"an upload that is no part's: {name}"); continue
        part, attempt, chunk = m.group(1), int(m.group(2)), int(m.group(3) or 0)
        out[part][attempt][chunk] = os.path.join(root, name)
    return out


MAC_HISTORY = "mac-history.json"   # ci_runs.py history, by publish_part.sh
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
    return [s["what"] + (f" ({s['detail'][:100]})" if s["detail"] else "") for s in failure_signs(d, part, methods)]


def failure_signs(d, part, methods):
    """stopped_faults, each as {"what", "detail", "method", "row": a failed result, "exit": a method's exit status}."""
    if d is None:   # nothing uploaded; shard_uploads says whether something should have been
        return []
    if part is None and not os.path.exists(os.path.join(d, "methods.jsonl")) and not os.path.exists(os.path.join(d, "results.jsonl")):
        return []
    out = []

    def sign(what, detail="", method=None, row=False, exit=False):
        out.append({"what": what, "detail": detail, "method": method, "row": row, "exit": exit})
    for f in ("results.jsonl", "methods.jsonl"):
        if not os.path.exists(os.path.join(d, f)):
            sign(f"{f} is missing")
    statuses = read_jsonl(os.path.join(d, "methods.jsonl"))
    if part is None:
        sign("part.json is missing or doesn't parse")
    elif len(statuses) < (part.get("done") or 0):
        sign(f"methods.jsonl holds {len(statuses)} of the {part['done']} methods that ran")
    ended = set()
    for i, s in enumerate(statuses):
        m, rc = s.get("method"), s.get("rc")
        if not isinstance(m, str) or not isinstance(rc, int):
            sign("methods.jsonl can't be read", str(s.get("detail"))); continue
        if s.get("watchdog") is not False:
            sign(f"{m} was stopped by the watchdog", method=m)
        elif rc in KILLED and i == len(statuses) - 1:
            continue   # the method that was running when it was stopped: what it had written is read below
        elif rc != 0:
            sign(f"{m} ended with exit {rc}", method=m, exit=True)
        elif s.get("faults") != 0:
            sign(f"{m} has {s.get('faults')} faults in its results", method=m)
        ended.add(m)
    results = read_jsonl(os.path.join(d, "results.jsonl"))
    # run.sh sets a void run's results aside under another name. They are this run's own only if it is marked void: beside a
    # run that isn't, they are an earlier one's, and never explain or excuse what this one found.
    aside = os.path.join(d, "results.void.jsonl")
    if os.path.exists(aside):
        if (part or {}).get("void") is True or os.path.exists(os.path.join(d, "VOID.txt")):
            results += read_jsonl(aside)
        else:
            sign("a void run's results are beside this one's, which isn't void")
    for m in methods:
        if m not in ended:
            for path in glob.glob(os.path.join(glob.escape(d), "**", f"runner-{m}.jsonl"), recursive=True):
                results += [r for r in read_jsonl(path)[:-1] + read_last(path) if r not in results]
    for r in results:
        if r.get("result") == "failed":
            sign(f"{r.get('row')} in {r.get('group')}", str(r.get("detail")), r.get("method"), row=True)
    return out


def read_last(path):
    """The last line of a file whose writer was killed: half a line is no failure."""
    lines = [line for line in open(path, encoding="utf-8", errors="replace").read().split("\n") if line.strip()]
    try:
        return [json.loads(lines[-1])] if lines else []
    except ValueError:
        return []


def read_part(d):
    if d is None:
        return None
    try:
        return json.load(open(os.path.join(d, "part.json"), encoding="utf-8"))
    except (OSError, ValueError):   # stopped_faults says what that means
        return None


def finished_attempt(label, methods, attempts, faults, again=False):
    """Rules 6 and 7: the one attempt that counts (its directory, part.json, number), or None. `again`: a part of the
    Mac's, which repeats.py may allow to be repeated."""
    seen, done = [], []
    for number, d in sorted(attempts.items()):
        part = read_part(d)
        ok = bool(part and part.get("finished") is True)
        failed = [r for r in read_jsonl(os.path.join(d, "results.jsonl")) if r.get("result") == "failed"] if ok else stopped_faults(d, part, methods)
        seen.append({"attempt": number, "uploaded": d is not None, "finished": ok, "methodsDone": (part or {}).get("done", 0), "failed": len(failed)})
        if again:
            before = (done[-1][2], done[-1][0], done[-1][1]) if done else None
            faults += [f"{label}: {why}" for why in repeats.attempt_faults(before, number, d)]
            note = repeats.read(d) if d else None
            seen[-1]["repeats"], seen[-1]["why"] = (note or {}).get("repeats"), (note or {}).get("reasons") or []
        if ok:
            done.append((d, part, number))
        else:
            faults += [f"{label}: attempt {number} was stopped after a failure, which stays: {why}" for why in failed]
    if not done:
        faults.append(f"{label}: no finished attempt ({'nothing was uploaded' if not any(s['uploaded'] for s in seen) else 'it was dropped, stopped or cancelled'})")
    elif len(done) > 1 + (repeats.LIMIT if again else 0):
        faults.append(f"{label}: finished in attempts {[n for _, _, n in done]}: {f'at most {repeats.LIMIT} repeats' if again else 'a finished part is never run again'}")
    elif done[-1][2] != max(attempts):
        faults.append(f"{label}: attempt {done[-1][2]} finished, and it was run again after that")
    return (done[-1] if done and (again or len(done) == 1) else None), seen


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
    for a in ("--plan", "--build", "--build-toolchain", "--parts", "--jobs", "--run-id", "--run-attempt", "--repository", "--out", "--tree", "--other-runs"):
        ap.add_argument(a, required=True)
    ap.add_argument("--mac-commit", default=""); ap.add_argument("--by-run", default=""); ap.add_argument("--by-attempt", default="")
    args = ap.parse_args()
    plan = json.load(open(args.plan, encoding="utf-8"))
    build = json.load(open(args.build, encoding="utf-8"))
    jobs = json.load(open(args.jobs, encoding="utf-8"))
    n, mac, faults = plan["shardCount"], plan.get("mac"), []
    alone, why = mac_only.allowed(release_xcode.from_tree(mac_only.FILE)) if n == 0 else (None, None)
    if why or (n == 0 and not mac):
        faults.append(f"the plan has no shard of GitHub's: {why or 'and no part for the Mac'}")
    if build.get("builtFrom") != plan["sha"] or build.get("tree") != args.tree:
        faults.append("the build job's products aren't from the plan's commit and tree")
    if not all(isinstance(build.get(k), str) and len(build[k]) == 64 for k in ("app", "widgets", "testBundle")):
        faults.append("the build job's products aren't all hashed")
    if sorted(jobs) != sorted(str(a) for a in range(1, int(args.run_attempt) + 1)):
        faults.append(f"the jobs of attempts {sorted(jobs)} were read, not of all {args.run_attempt}")
    shard_jobs = job_checks(jobs.get(args.run_attempt) or [], n, faults)
    given = {f"shard-{x['index']}": x["methods"] for x in plan["shards"]}
    if mac:
        given.update({f"mac-{p['index']}": p["methods"] for p in mac.get("parts") or []})
        if [p.get("index") for p in mac.get("parts") or []] != list(range(1, len(mac.get("parts") or []) + 1)) or not mac.get("parts"):
            faults.append("the plan's parts for the Mac aren't numbered from 1 without a gap")
        if mac.get("repeats") != repeats.LIMIT:
            faults.append(f"the plan allows {mac.get('repeats')} repeats of a part, not {repeats.LIMIT}")
    held = collections.Counter(m for ms in given.values() for m in ms)
    if sorted(held) != sorted(plan["methods"]) or set(held.values()) != {1} or len(plan["shards"]) != n:
        faults.append("the plan's parts don't hold every method exactly once")
    here = uploads(args.parts, faults)
    other_runs, mac_runs = json.load(open(args.other_runs, encoding="utf-8")), None
    if mac:
        try:
            mac_runs = json.load(open(os.path.join(args.parts, MAC_HISTORY), encoding="utf-8"))
        except (OSError, ValueError):
            faults.append("the Mac's part doesn't say what else the Mac ran at this commit")
    for stray in sorted(set(here) - set(given)):
        faults.append(f"{stray}: a part the plan didn't make")
    if mac and not re.fullmatch(r"[0-9a-f]{40}", args.mac_commit):
        faults.append("the Mac's part names no commit it was read from")
    results, statuses, listed, env, overrides, clean_tree = [], {}, {}, {}, set(), True
    failed = []   # by name, over every attempt: a later run at this commit has to answer for them
    other = release_xcode.why_not(args.build_toolchain, release_xcode.from_tree)
    if other:
        faults.append(f"the build: {other}")
    for name, methods in given.items():
        k = int(name.split("-")[1]) if name.startswith("shard-") else None
        label = f"shard {k}/{n}" if k else f"the Mac's part {name[4:]}/{len(mac['parts'])}"
        entry, chosen = {"methods": len(methods)}, None
        if k:
            job = shard_jobs.get(k) or {}
            entry.update({"index": k, "job": f"shard {k}/{n}", "jobId": job.get("id"), "conclusion": job.get("conclusion")})
            attempts = shard_uploads(label, attempts_run(jobs, k, n, faults), here.get(name, {}), faults)
        else:
            entry["index"] = int(name[4:])
            attempts = {number: last_of(chunks) for number, chunks in here.get(name, {}).items()}
            if sorted(attempts) != list(range(1, len(attempts) + 1)):
                faults.append(f"{label}: attempts {sorted(attempts)} were handed over: one is missing")
        chosen, entry["attempts"] = finished_attempt(label, methods, attempts, faults, again=not k)
        listed[name] = entry
        failed += [s["what"] for d in attempts.values() for s in failure_signs(d, read_part(d), methods)]
        if not chosen:
            continue
        d, part, number = chosen
        part_checks(label, name, part, number, methods, plan, build, args.tree, args.run_id, faults)
        entry.update({key: part.get(key) for key in ("startedAt", "endedAt", "toolchain", "runtime", "device", "host")})
        env[label] = tuple(ci_part.environment(str(part.get("toolchain")), part.get("runtime"), part.get("device")))
        overrides |= set(str(part.get("overrides") or "").split()); clean_tree = clean_tree and part.get("treeClean") is True
        results += [dict(r, place="github" if k else "mac") for r in read_jsonl(os.path.join(d, "results.jsonl"))]   # record.py counts them by it
        for st in read_jsonl(os.path.join(d, "methods.jsonl")):
            m = st.get("method")
            if m not in methods:
                faults.append(f"{label} reported {m!r}, which the plan didn't give it"); continue
            if m in statuses:
                faults.append(f"{m}: more than one exit status"); continue
            statuses[m] = st
    # The Mac's self-tests are its first part's, and no other part starts before that one has ended.
    first = listed.get("mac-1") or {}
    for name in [nm for nm in given if nm.startswith("mac-") and nm != "mac-1"]:
        for number, chunks in here.get(name, {}).items():
            start = (read_part(last_of(chunks)) or {}).get("startedAt")
            if not first.get("endedAt") or not start or start < first["endedAt"]:
                faults.append(f"the Mac's part {name[4:]}/{len(mac['parts'])}: attempt {number} began before the first part, with the self-tests, had ended")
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
          "mac": dict(commit=args.mac_commit, surfaces=mac["surfaces"], named=mac.get("named", []), otherRuns=mac_runs, parts=[e for nm, e in listed.items() if nm.startswith("mac-")]) if mac else None,
          **({"macOnly": alone} if n == 0 else {}),
          "otherRuns": other_runs, "localRuns": "listed with the Mac's part" if mac else "local runs not listed",
          "failures": sorted(set(failed)),
          "faults": [{"group": "*", "target": "ci", "detail": f} for f in faults]}
    json.dump(ci, open(os.path.join(args.out, "ci.json"), "w"), indent=1, sort_keys=True)
    json.dump({"xcode": xcode, "buildXcode": args.build_toolchain.split(", CoreSimulator")[0], "runtime": runtime, "device": device}, open(os.path.join(args.out, "meta.json"), "w"))
    macs = f" and {len(mac['parts'])} parts of the Mac's" if mac else ""
    print(f"assemble: {n} shards{macs}, {len(results)} results, {len(statuses)} method statuses, {len(faults)} faults")
    for f in faults:
        print(f"  fault: {f}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
