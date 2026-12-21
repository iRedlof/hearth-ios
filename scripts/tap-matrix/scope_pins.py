#!/usr/bin/env python3
"""The scoped gate's pinned files (re-review of 57089dc9): a file that mixes code the scope gates
with code it doesn't is pinned by the sha256 of its exact change since the scope's baseline, so any
later edit to it needs a new approval. check_record.py computes the same digest at the release commit.

Usage: scope_pins.py [--scope cp-surfaces] [--write]   (prints each pin; --write stores them in scopes.json)"""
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
    if "--write" in sys.argv:
        scope["pinned"] = pins
        open(path, "w", encoding="utf-8").write(json.dumps(doc, indent=1, ensure_ascii=False) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
