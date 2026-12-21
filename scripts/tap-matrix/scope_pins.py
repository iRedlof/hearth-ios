#!/usr/bin/env python3
"""The scoped gate's pinned files (re-review of 57089dc9): a file that mixes code the scope gates
with code it doesn't is pinned by the sha256 of its exact change since the scope's baseline, so any
later edit to it needs a new approval. check_record.py computes the same digest at the release commit.

Usage: scope_pins.py [--scope cp-surfaces] [--check | --write]   (prints each pin; --check fails on a changed pin)"""
import hashlib, json, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))


def change_digest(repo, base, sha, path):
    """sha256 of the file's exact change from base to sha (no renames, no context, no colour)."""
    out = subprocess.run(["git", "-C", repo, "-c", "core.quotepath=off", "diff", "--no-color", "--no-ext-diff",
                          "--no-renames", "-U0", base, sha, "--", path], capture_output=True, check=True).stdout
    return hashlib.sha256(out).hexdigest()


def main():
    name = sys.argv[sys.argv.index("--scope") + 1] if "--scope" in sys.argv else "cp-surfaces"
    path = os.path.join(REPO, "docs", "tap-matrix", "scopes.json")
    doc = json.load(open(path, encoding="utf-8")); scope = doc[name]
    pins = {f: change_digest(REPO, scope["baselineCommit"], "HEAD", f) for f in sorted(scope.get("pinned", {}))}
    for f, h in pins.items():
        print(f"{h}  {f}")
    if "--check" in sys.argv:
        stale = [f for f, h in pins.items() if scope["pinned"].get(f) != h]
        for f in stale:
            print(f"FAIL: {f} changed since its pinned approval (a new approval is needed; then scope_pins.py --write)")
        return 1 if stale else 0
    if "--write" in sys.argv:
        scope["pinned"] = pins
        open(path, "w", encoding="utf-8").write(json.dumps(doc, indent=1, ensure_ascii=False) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
