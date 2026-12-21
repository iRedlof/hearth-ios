#!/usr/bin/env python3
"""The scoped gate's pins (re-reviews of 57089dc9 and a97d9d2f).

- A file that mixes code the scope gates with code it doesn't is pinned by its exact content at the
  release commit: `git ls-tree <S> -- <file>`, its mode and FULL blob id. The baseline is fixed, so
  that is the same as pinning its change since the baseline, and unlike a diff it doesn't depend on
  the clone (abbreviated ids, shallow history) or on anyone's diff config.
- The scope's approval is bound to a digest of the scope's definition (rows, surfaces, groups,
  baseline, paths, notApp, pins): changing any of them visibly invalidates the approval.
check_record.py uses these same functions.

Usage: scope_pins.py [--scope cp-surfaces] [--check]   prints the pins and the definition digest;
       --check exits 1 if a pin or the approval's digest no longer matches."""
import hashlib, json, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
DEFINITION_KEYS = ("rows", "surfaces", "groups", "baselineCommit", "paths", "notApp", "pinned", "outOfScope")


def pin(repo, sha, path):
    """`<mode> blob <full id>` of `path` at `sha` ("" when it doesn't exist there)."""
    out = subprocess.run(["git", "-C", repo, "ls-tree", "--full-tree", sha, "--", path],
                         capture_output=True, text=True, check=True).stdout.strip()
    return out.split("\t", 1)[0] if out else ""


def definition_digest(scope):
    """sha256 of the scope's definition (everything but its approval and notes), canonical JSON."""
    body = {k: scope.get(k) for k in DEFINITION_KEYS}
    return hashlib.sha256(json.dumps(body, sort_keys=True, ensure_ascii=False).encode()).hexdigest()


def problems(repo, sha, scope):
    """Why the scope's pins or its approval's binding don't hold at `sha` (empty: they hold)."""
    out = []
    for f, want in sorted((scope.get("pinned") or {}).items()):
        if pin(repo, sha, f) != want:
            out.append(f"the pinned file {f} changed since its approval (a new approval is needed)")
    if (scope.get("approval") or {}).get("definitionDigest") != definition_digest(scope):
        out.append("the scope's definition (rows, paths, notApp, pins…) isn't the one its approval was given for")
    return out


def main():
    name = sys.argv[sys.argv.index("--scope") + 1] if "--scope" in sys.argv else "cp-surfaces"
    scope = json.load(open(os.path.join(REPO, "docs", "tap-matrix", "scopes.json"), encoding="utf-8"))[name]
    for f in sorted(scope.get("pinned") or {}):
        print(f"{pin(REPO, 'HEAD', f)}  {f}")
    print(f"definition digest {definition_digest(scope)}")
    if "--check" in sys.argv:
        found = problems(REPO, "HEAD", scope)
        for p in found:
            print("FAIL:", p)
        return 1 if found else 0
    return 0


if __name__ == "__main__":
    sys.exit(main())
