#!/usr/bin/env python3
"""One part of a split tap-matrix run: a hosted shard (ci_shard.sh) or the Mac's (run.sh --part).

  ci_part.py methods --plan P --part K             its methods, one a line ("mac-2", or a shard's index)
  ci_part.py products --plan P --build B --dd DIR  exit 0 only if DIR's products are the build job's, of the plan's commit
  ci_part.py write --plan P --part K --build B --dir DIR --attempt N --run-id ID --toolchain T --runtime R --device D
                   --host NAME --overrides "…" --tree-clean true|false --started ISO
                                                   DIR/part.json: what ran, where, on what, and whether it finished

  ci_part.py local --dir DIR --expected F --sha SHA --started ISO [--void]
                                                   DIR/part.json for a run of run.sh that is no part (ci_runs.py history)
  ci_part.py ready --plan P --part mac-K --dir DIR   exit 0 only if the Mac may run part K now; DIR/mac-*/attempt-* are its parts so far
  ci_part.py state --part mac-K --dir DIR            "undeclared: <why>" (stop_rule.py), "finished", "new", "stopped N", "repeat N…: <why>" (repeats.py), or
                                                   "failed: <what failed in a stopped attempt>", or, once the word for the other parts is there, "left: <why>"
  ci_part.py room --plan P                         "<the Mac's parts in all> <those that need more room, comma separated, or ->" (LONG_RUNS)
  ci_part.py repeat --part mac-K --dir DIR --attempt N   writes attempt N's repeat.json, if it repeats a finished one

A part is finished when every method it was given has an exit status in DIR/methods.jsonl. A red tap doesn't
unfinish it: the part is finished and the record fails. part.json is written after every method, so a part that is
stopped says so itself. Nothing here judges a tap. Standard library only.
"""
import argparse, datetime, glob, hashlib, json, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
# They wait through whole pauses of the cards' own reads, about 80 minutes for both and 140 at worst, so their Simulator grows beyond the usual 7 GB.
LONG_RUNS = {"testNearThermoMedium", "testNearLightsLarge"}
sys.path.insert(0, HERE)


def jsonl(path):
    if not os.path.exists(path):
        return []
    with open(path, encoding="utf-8") as f:
        return [json.loads(line) for line in f if line.strip()]


def methods_of(plan, part):
    if str(part).startswith("mac-"):
        of = [p for p in (plan.get("mac") or {}).get("parts") or [] if f"mac-{p['index']}" == part]
        if len(of) != 1:
            raise SystemExit(f"ci_part: {part} is not in the plan")
        return of[0]["methods"]
    mine = [s for s in plan["shards"] if str(s["index"]) == str(part)]
    if len(mine) != 1:
        raise SystemExit(f"ci_part: shard {part} is not in the plan")
    return mine[0]["methods"]


def environment(toolchain, runtime, device):
    """What must be the same on every host: the Xcode build, the iOS build and the device. CoreSimulator comes with
    Xcode and macOS, and is kept in part.json without being compared."""
    return [toolchain.split(", CoreSimulator")[0], runtime, device]


def products(plan, build, dd):
    out = os.path.join(dd, "build-here.json")
    subprocess.run([sys.executable, "-I", os.path.join(HERE, "build_identity.py"), "--dd", dd, "--out", out],
                   check=True, stdout=subprocess.DEVNULL)
    got = json.load(open(out, encoding="utf-8"))
    if got != build:
        return "the products aren't the build job's"
    if build.get("builtFrom") != plan["sha"]:
        return f"the products were built from {build.get('builtFrom')}, not the plan's {plan['sha']}"
    if not all(isinstance(build.get(k), str) and len(build[k]) == 64 for k in ("app", "widgets", "testBundle")):
        return "a product has no hash"
    return None


def finished(d, part):
    """The attempt directories of the Mac's part that ran to their end."""
    out = []
    for a in sorted(glob.glob(os.path.join(d, part, "attempt-*"))):
        try:
            with open(os.path.join(a, "part.json"), encoding="utf-8") as f:
                out += [a] if json.load(f).get("finished") is True else []
        except (OSError, ValueError):
            continue   # not finished
    return out


def stop_files(d, part="mac-*"):
    return sorted(glob.glob(os.path.join(glob.escape(d), part, "attempt-*", "STOPPED")))


def words(d):
    """What GO-ON-PARTS has to say, a line for each stop of this run: only main's word makes one, after both reviewers saw the evidence
    (main, 2026-12-25). It names the stop by its file and that file's bytes, so a new stop, or one more line in an old one, asks for a new word."""
    return [f"go on with the other parts after {os.path.relpath(p, d)} {hashlib.sha256(open(p, 'rb').read()).hexdigest()}" for p in stop_files(d)]


def undeclared(d):
    """What the first attempt that sent an undeclared command says (stop_rule.py's STOPPED), or None: after one, nothing is tapped, until
    GO-ON-PARTS says exactly the words for every stop. The stop itself stays: STOPPED, its reds, and mac_parts.sh's 86."""
    stops = stop_files(d)
    try:
        with open(os.path.join(d, "GO-ON-PARTS"), encoding="utf-8") as f:
            said = f.read()
    except (OSError, ValueError):
        said = None
    if not stops or said == "".join(w + "\n" for w in words(d)):
        return None
    with open(stops[0], encoding="utf-8", errors="replace") as f:
        return f"{os.path.relpath(stops[0], d)}: {(f.readline().strip() or 'no reason in it')[:300]}"


def not_ready(plan, part, d):
    """Why the Mac may not run this part now, or None. A finished part is run again only by repeats.py's list; the later
    parts wait for the first one, whose self-tests must all have passed."""
    methods_of(plan, part)
    if why := undeclared(d):
        return f"a tap of this run sent a command no case declares ({why}): the reviewer first"
    if stop_files(d, part):
        return f"{part} was stopped by a command no case declares: the word is for the other parts, it isn't run again"
    if finished(d, part) and (no := no_repeat(d, part)):
        return f"{part} has already run to its end: {no}"
    if part == "mac-1":
        return None
    # Cut by a stop, with the word (above): it never ends, and its self-tests, which come first, are judged as ever: each there, and passed.
    first = finished(d, "mac-1") or [os.path.dirname(p) for p in stop_files(d, "mac-1")]
    if not first:
        return "mac-1 hasn't run to its end: its self-tests come before every other part"
    if not stop_files(d, "mac-1") and not no_repeat(d, "mac-1"):
        return "mac-1 is to be repeated first"
    exits = {m.get("method"): m for m in jsonl(os.path.join(first[-1], "methods.jsonl"))}
    bad = [m for m in plan["selfTests"] if (exits.get(m) or {}).get("rc") != 0 or exits[m].get("watchdog") is not False or exits[m].get("faults") != 0]
    return f"mac-1's self-tests didn't all pass ({', '.join(bad)}): no other part starts" if bad else None


def no_repeat(d, part):
    """Why the part's last finished attempt isn't to be repeated, or None."""
    import ci_assemble, repeats   # here: they import this file
    done = finished(d, part)
    _, no = repeats.reasons(done[-1], ci_assemble.read_part(done[-1]))
    return no or (f"it was repeated {repeats.LIMIT} times already" if len(done) > repeats.LIMIT else None)


def state(d, part):
    """Where the Mac's part stands, by the joining run's own rules (ci_assemble.py, repeats.py)."""
    import ci_assemble, repeats
    if stop_files(d, part) and (why := undeclared(d)):
        return f"undeclared: {why}"
    done = finished(d, part)
    if stop_files(d, part):   # with the word: never repeated, whatever repeats.py would say
        return "finished" if done else "left: it was stopped and doesn't go on, what it didn't reach stays not run"
    if done and no_repeat(d, part):
        return "finished"
    stops = [a for a in sorted(glob.glob(os.path.join(d, part, "attempt-*"))) if a not in done]
    failed = []
    for a in stops:
        of = ci_assemble.read_part(a)
        failed += ci_assemble.stopped_faults(a, of, (of or {}).get("methods") or [])
    if failed:
        return "failed: " + "; ".join(failed)
    if done and len(stops) < STOPS:
        words, _ = repeats.reasons(done[-1], ci_assemble.read_part(done[-1]))
        return f"repeat {len(done)}{f', stopped {len(stops)}' if stops else ''}: {'; '.join(words)}"
    return f"stopped {len(stops)}" if stops else "new"


def write_repeat(d, part, attempt):
    """Before the attempt's Simulator: what it repeats and why, in its own folder. Nothing when no finished one is before it."""
    import ci_assemble, repeats
    done = finished(d, part)
    if not done:
        return
    words, no = repeats.reasons(done[-1], ci_assemble.read_part(done[-1]))
    if no:
        raise SystemExit(f"ci_part: {part} can't be repeated: {no}")
    with open(os.path.join(d, part, f"attempt-{attempt}", "repeat.json"), "w", encoding="utf-8") as f:
        json.dump({"repeats": int(done[-1].rsplit("-", 1)[1]), "reasons": words, "writtenAt": now()}, f, indent=1, sort_keys=True)


STOPS = 3   # stopped attempts of a part that are enough (mac_parts.sh)


def now():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def put(d, part):
    path = os.path.join(d, "part.json")
    with open(path + ".new", "w", encoding="utf-8") as f:
        json.dump(part, f, indent=1, sort_keys=True)
    os.replace(path + ".new", path)   # never half written


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("what", choices=["methods", "products", "write", "local", "ready", "state", "repeat", "room"])
    ap.add_argument("--plan"); ap.add_argument("--void", action="store_true")
    for a in ("--part", "--build", "--dd", "--dir", "--attempt", "--run-id", "--toolchain", "--runtime", "--device", "--host",
              "--overrides", "--tree-clean", "--started", "--expected", "--sha"):
        ap.add_argument(a, default="")
    a = ap.parse_args()
    if a.what == "local":
        mine = open(a.expected, encoding="utf-8").read().split()
        done = [m.get("method") for m in jsonl(os.path.join(a.dir, "methods.jsonl"))]
        put(a.dir, {"part": "local", "sha": a.sha, "methods": mine, "finished": sorted(done) == sorted(mine), "done": len(done), "void": a.void, "startedAt": a.started})
        return 0
    if a.what == "state":
        print(state(a.dir, a.part)); return 0
    if a.what == "repeat":
        write_repeat(a.dir, a.part, a.attempt); return 0
    plan = json.load(open(a.plan, encoding="utf-8"))
    if a.what == "room":
        parts = (plan.get("mac") or {}).get("parts") or []
        print(len(parts), ",".join(str(p["index"]) for p in parts if LONG_RUNS & set(p["methods"])) or "-"); return 0
    if a.what == "methods":
        print("\n".join(methods_of(plan, a.part))); return 0
    if a.what == "ready":
        why = not_ready(plan, a.part, a.dir)
        if why:
            print(f"ci_part: {why}", file=sys.stderr)
        return 1 if why else 0
    build = json.load(open(a.build, encoding="utf-8"))
    if a.what == "products":
        problem = products(plan, build, a.dd)
        if problem:
            print(f"ci_part: {problem}", file=sys.stderr)
        return 1 if problem else 0
    mine = methods_of(plan, a.part)
    done = [m.get("method") for m in jsonl(os.path.join(a.dir, "methods.jsonl"))]
    path = os.path.join(a.dir, "part.json")
    before = json.load(open(path, encoding="utf-8")) if os.path.exists(path) else {}
    part = {"part": str(a.part), "attempt": int(a.attempt), "runId": a.run_id, "sha": plan["sha"], "methods": mine,
            "finished": sorted(done) == sorted(mine), "done": len(done), "build": build, "toolchain": a.toolchain,
            "runtime": a.runtime, "device": a.device, "host": a.host, "overrides": a.overrides.strip(),
            "treeClean": a.tree_clean == "true" and before.get("treeClean", True) is True,   # once changed, never clean again
            "startedAt": a.started,
            "endedAt": now()}
    if setups := jsonl(os.path.join(a.dir, "setup.jsonl")):   # on GitHub's Macs: every try of the setup, the failed one too
        part["setups"] = setups
    put(a.dir, part)
    return 0


if __name__ == "__main__":
    sys.exit(main())
