#!/usr/bin/env python3
"""The scoped gate's pins (re-reviews of 57089dc9 and a97d9d2f).

- A file that mixes code the scope gates with code it doesn't is pinned by its exact content at the
  release commit: `git ls-tree <S> -- <file>`, its mode and FULL blob id. The baseline is fixed, so
  that is the same as pinning its change since the baseline, and unlike a diff it doesn't depend on
  the clone (abbreviated ids, shallow history) or on anyone's diff config.
- The scope's approval is bound to a digest of the scope's definition (rows, surfaces, groups,
  baseline, paths, notApp, pins): changing any of them visibly invalidates the approval.
check_record.py uses these same functions.

Usage: scope_pins.py [--scope NAME] [--check]   prints the pins and the definition digest of NAME, or of
       every approved scope; --check exits 1 if a pin or an approval's digest no longer matches.
       With no approved scope nothing is pinned (exit 0) and check_record.py takes only full records."""
import hashlib, json, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
DEFINITION_KEYS = ("rows", "surfaces", "groups", "baselineCommit", "paths", "notApp", "pinned", "outOfScope")


def pin(repo, sha, path):
    """`<mode> blob <full id>` of `path` at `sha` ("" when it doesn't exist there)."""
    out = subprocess.run(["git", "-C", repo, "ls-tree", "--full-tree", sha, "--", path],
                         capture_output=True, text=True, check=True).stdout.strip()
    if not out:
        return ""
    meta = out.split("\t", 1)[0].split()
    # Exactly one entry, and a file: ls-tree gives a directory as ONE "040000 tree" line (round-4 check).
    if "\n" in out or len(meta) != 3 or meta[1] != "blob":
        raise ValueError(f"pin: {path} is not one file at {sha[:12]} ({out.splitlines()[0]})")
    return " ".join(meta)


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


def redigest_problems(repo, sha, name, approval_id):
    """Round-4 review: once the approval carries a definitionDigest, every later change of that digest
    in history must come with a `reconfirmations` entry {old, new, by, date, reason} added IN THE SAME
    commit, so each re-digest is a visible, attributable edit. --full-history: without it git skips the
    side of a merge whose file was not kept, and with it a retirement. Such a merge isn't listed either,
    so the file at `sha` itself is always the last state judged."""
    log = subprocess.run(["git", "-C", repo, "log", "--full-history", "--topo-order", "--reverse", "--format=%H", sha, "--", "docs/tap-matrix/scopes.json"],
                         capture_output=True, text=True).stdout.split()
    log = [c for c in log if c != sha] + [sha]
    out, prev_digest, prev_entries, broken = [], None, [], None
    for commit in log:
        raw = subprocess.run(["git", "-C", repo, "show", f"{commit}:docs/tap-matrix/scopes.json"], capture_output=True, text=True)
        try:
            scope = json.loads(raw.stdout).get(name) if raw.returncode == 0 else None
        except (ValueError, AttributeError):
            scope = None
        approval = (scope or {}).get("approval") if isinstance(scope, dict) else None
        if not isinstance(approval, dict) or approval.get("id") != approval_id or not approval.get("definitionDigest"):
            # Unparseable, or the approval gone or renamed, after its digest existed: a break, never a
            # reset (round-4 check). Its return needs a reconfirmation like any re-digest.
            if prev_digest:
                broken = broken or commit
            continue
        digest, entries = approval.get("definitionDigest"), approval.get("reconfirmations") or []
        if broken:
            ok = any(e.get("old") == prev_digest and e.get("new") == digest and e.get("by") and e.get("date") and e.get("reason")
                     and e not in prev_entries for e in entries)
            if not ok:
                out.append(f"the approval's scope was broken in {broken[:12]} (unreadable, gone or renamed) and came back in "
                           f"{commit[:12]} with no reconfirmation ({prev_digest[:12]} -> {str(digest)[:12]})")
            broken = None
            prev_digest, prev_entries = digest, entries
            continue
        if prev_digest and digest != prev_digest:
            ok = any(e.get("old") == prev_digest and e.get("new") == digest and e.get("by") and e.get("date") and e.get("reason")
                     and e not in prev_entries for e in entries)
            if not ok:
                out.append(f"the approval's definition digest changed in {commit[:12]} ({prev_digest[:12]} -> {str(digest)[:12]}) "
                           "with no reconfirmation added in that commit")
        prev_digest, prev_entries = digest, entries
    return out


def approved_scopes(scopes):
    """The scopes in scopes.json that carry an approval, complete or not (an incomplete one must fail)."""
    return {name: s for name, s in scopes.items() if isinstance(s, dict) and s.get("approval")}


def main():
    with open(os.path.join(REPO, "docs", "tap-matrix", "scopes.json"), encoding="utf-8") as f:
        scopes = json.load(f)
    chosen = approved_scopes(scopes)
    if "--scope" in sys.argv:
        name = sys.argv[sys.argv.index("--scope") + 1]
        if name not in chosen:
            print(f"FAIL: scope {name!r} is not an approved scope in scopes.json")
            return 1
        chosen = {name: chosen[name]}
    if not chosen:
        print("no approved scope: nothing is pinned, and a release needs the full matrix")
    found = []
    for name, scope in sorted(chosen.items()):
        print(f"scope {name}")
        for f in sorted(scope.get("pinned") or {}):
            print(f"{pin(REPO, 'HEAD', f)}  {f}")
        print(f"definition digest {definition_digest(scope)}")
        found += [f"{name}: {p}" for p in problems(REPO, "HEAD", scope)]
    if "--check" not in sys.argv:
        return 0
    for p in found:
        print("FAIL:", p)
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
