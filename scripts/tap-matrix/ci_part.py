#!/usr/bin/env python3
"""One part of a split tap-matrix run: a hosted shard (ci_shard.sh) or the Mac's (run.sh --part).

  ci_part.py methods --plan P --part K             its methods, one a line ("mac", or a shard's index)
  ci_part.py products --plan P --build B --dd DIR  exit 0 only if DIR's products are the build job's, of the plan's commit
  ci_part.py write --plan P --part K --build B --dir DIR --attempt N --run-id ID --toolchain T --runtime R --device D
                   --host NAME --overrides "…" --tree-clean true|false --started ISO
                                                   DIR/part.json: what ran, where, on what, and whether it finished

  ci_part.py local --dir DIR --expected F --sha SHA --started ISO [--void]
                                                   DIR/part.json for a run of run.sh that is no part (ci_runs.py history)

A part is finished when every method it was given has an exit status in DIR/methods.jsonl. A red tap doesn't
unfinish it: the part is finished and the record fails. part.json is written after every method, so a part that is
stopped says so itself. Nothing here judges a tap. Standard library only.
"""
import argparse, datetime, json, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))


def jsonl(path):
    if not os.path.exists(path):
        return []
    with open(path, encoding="utf-8") as f:
        return [json.loads(line) for line in f if line.strip()]


def methods_of(plan, part):
    if part == "mac":
        if not plan.get("mac"):
            raise SystemExit("ci_part: this plan has no Mac part")
        return plan["mac"]["methods"]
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


def put(d, part):
    path = os.path.join(d, "part.json")
    with open(path + ".new", "w", encoding="utf-8") as f:
        json.dump(part, f, indent=1, sort_keys=True)
    os.replace(path + ".new", path)   # never half written


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("what", choices=["methods", "products", "write", "local"])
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
    plan = json.load(open(a.plan, encoding="utf-8"))
    if a.what == "methods":
        print("\n".join(methods_of(plan, a.part))); return 0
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
            "endedAt": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}
    put(a.dir, part)
    return 0


if __name__ == "__main__":
    sys.exit(main())
