#!/usr/bin/env python3
"""The release gate: refuses unless a passing tap-matrix record covers this exact commit.

A record `releases/ios/<X>.json` covers commit S when X == S, or when X is an ancestor of S and every
file changed from X to S is under `releases/ios/` (the record's own commit, as the brain's
ha/releases records land). It must say result "passed"; 0 failed cases; 0 notRun / failed rows;
0 unmapped anchors; nothing drawn without a row; no harness fault; harness version current; and its
table hash and row count must equal the intent table at S (a changed table needs a new run).

Usage: check_record.py <sha> [--repo DIR]     Exit 0 covered, 1 refused (with the reason).
Standard library only (the self-hosted runner needs nothing installed).
"""
import hashlib, json, os, subprocess, sys

HARNESS_VERSION = "1"


def git(repo, *args, check=True):
    p = subprocess.run(["git", "-C", repo, *args], capture_output=True, text=True)
    if check and p.returncode != 0:
        raise SystemExit(f"tap-matrix gate: git {' '.join(args)} failed: {p.stderr.strip()}")
    return p


def refuse(msg):
    print(f"::error::tap-matrix gate: {msg}")
    print("No TestFlight build ships without a passing tap-matrix record for its commit "
          "(owner HARD RULE 2026-12-20; docs/tap-matrix/plan.md §5). Run scripts/tap-matrix/run.sh on this commit.")
    return 1


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    repo = sys.argv[sys.argv.index("--repo") + 1] if "--repo" in sys.argv else os.getcwd()
    if not args or len(args[0]) != 40:
        return refuse("usage: check_record.py <40-hex sha>")
    sha = args[0]
    if "--repo" in sys.argv:
        args = [a for a in args if a != repo]
    listing = git(repo, "ls-tree", "--name-only", f"{sha}:releases/ios", check=False)
    names = [n for n in listing.stdout.split() if n.endswith(".json")] if listing.returncode == 0 else []
    table = git(repo, "show", f"{sha}:docs/tap-matrix/intent-table.md", check=False)
    if table.returncode != 0:
        return refuse(f"{sha[:12]} has no docs/tap-matrix/intent-table.md")
    table_sha = hashlib.sha256(table.stdout.encode()).hexdigest()
    compiled = git(repo, "show", f"{sha}:docs/tap-matrix/intent-table.json", check=False)
    rows = len(json.loads(compiled.stdout)["rows"]) if compiled.returncode == 0 else -1
    candidates = []
    for name in names:
        x = name[:-5]
        if len(x) != 40:
            continue
        if x == sha:
            candidates.append(x); continue
        if git(repo, "merge-base", "--is-ancestor", x, sha, check=False).returncode != 0:
            continue
        changed = git(repo, "diff", "--name-only", x, sha).stdout.split()
        if all(c.startswith("releases/ios/") for c in changed):
            candidates.append(x)
    if not candidates:
        return refuse(f"no record in releases/ios/ covers {sha[:12]} (a record for an ancestor counts only "
                      "when nothing but releases/ios/ changed since)")
    reasons = []
    for x in candidates:
        rec = json.loads(git(repo, "show", f"{sha}:releases/ios/{x}.json").stdout)
        why = []
        if rec.get("sha") != x: why.append("its sha field doesn't match its name")
        if rec.get("result") != "passed": why.append(f"result is {rec.get('result')!r}")
        if rec.get("harness") != HARNESS_VERSION: why.append(f"harness {rec.get('harness')!r} is not {HARNESS_VERSION}")
        if (rec.get("cases") or {}).get("failed") != 0: why.append("failed cases")
        counts = rec.get("counts") or {}
        if counts.get("failed", 0) or counts.get("notRun", 0): why.append(f"rows failed/notRun: {counts}")
        if (rec.get("coverage") or {}).get("unmapped") != 0: why.append("unmapped anchors")
        if rec.get("drawnWithoutRow"): why.append("elements drawn without a row")
        if rec.get("harnessFaults"): why.append("harness faults")
        if (rec.get("table") or {}).get("sha256") != table_sha: why.append("the intent table changed since the run")
        if (rec.get("table") or {}).get("rows") != rows: why.append("the table's row count changed since the run")
        if not why:
            print(f"tap-matrix gate: {sha[:12]} is covered by releases/ios/{x}.json "
                  f"({rec.get('cases', {}).get('total')} cases, {rec.get('endedAt')}).")
            return 0
        reasons.append(f"{x[:12]}: " + "; ".join(why))
    return refuse("no passing record: " + " | ".join(reasons))


if __name__ == "__main__":
    sys.exit(main())
