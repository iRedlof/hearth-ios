#!/usr/bin/env python3
"""The Xcode that builds the release, and so must build what the tap matrix tests.

docs/tap-matrix/release-xcode.json pins it: `developerDir` (its path on the hosted image) and `build` (the exact
Xcode build). ios-release.yml must use that path in every job; the gate, which runs in that workflow before anything
is built, also checks that the Xcode at that path is that build. So a changed image or a moved release stops here
instead of shipping an app compiled by an Xcode the matrix never tested.

  release_xcode.py --check-here        the Xcode in use here (DEVELOPER_DIR or xcode-select) is the release's
  release_xcode.py --built-by "TEXT"   TEXT (toolchain.py's line) names the release's Xcode

Exit 0, or 1 with the reason. Standard library only.
"""
import argparse, json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
PIN = "docs/tap-matrix/release-xcode.json"
RELEASE = ".github/workflows/ios-release.yml"
MACOS_JOB = re.compile(r"^    runs-on:\s*(?!ubuntu)\S+", re.M)
DEVELOPER_DIR = re.compile(r"^\s*DEVELOPER_DIR:\s*(\S+)\s*$", re.M)


def pinned(read):
    """(the pin, None) or (None, why it can't be used). read(path) gives a file's text at the commit, or None."""
    try:
        pin = json.loads(read(PIN) or "")
        path, build = pin["developerDir"], pin["build"]
    except (ValueError, KeyError, TypeError):
        return None, f"{PIN} doesn't say which Xcode builds the release"
    if not re.fullmatch(r"\d+[A-Z]\d+[a-z]?", str(build)):
        return None, f"{PIN}: {build!r} is not an Xcode build"
    workflow = read(RELEASE) or ""
    used = DEVELOPER_DIR.findall(workflow)
    if not used or set(used) != {path} or len(used) < len(MACOS_JOB.findall(workflow)):
        return None, f"{RELEASE} doesn't use the pinned Xcode ({path}) in every macOS job (found {sorted(set(used)) or 'none'})"
    return pin, None


def build_of(toolchain):
    """The Xcode build in toolchain.py's line, or None."""
    m = re.match(r"Xcode \S+ Build version (\S+?)(?:,|$)", str(toolchain or ""))
    return m.group(1) if m else None


def why_not(toolchain, read):
    """None when `toolchain` is the release's Xcode, else the reason."""
    pin, problem = pinned(read)
    if problem:
        return problem
    got = build_of(toolchain)
    return None if got == pin["build"] else f"built with Xcode {got}, and the release is built with {pin['build']}"


def release_here():
    """In the release workflow, the Xcode it is about to build with (toolchain.py's line); elsewhere None."""
    if "/.github/workflows/ios-release.yml@" not in os.environ.get("GITHUB_WORKFLOW_REF", ""):
        return None
    try:
        sys.path.insert(0, HERE)
        import toolchain
        return toolchain.versions()
    except Exception as e:   # unreadable is not "the same"
        return f"unreadable ({e})"


def from_tree(path):
    try:
        with open(os.path.join(REPO, path), encoding="utf-8") as f:
            return f.read()
    except OSError:
        return None


def main():
    ap = argparse.ArgumentParser()
    g = ap.add_mutually_exclusive_group(required=True)
    g.add_argument("--check-here", action="store_true"); g.add_argument("--built-by")
    a = ap.parse_args()
    if a.check_here:
        sys.path.insert(0, HERE)
        import toolchain
        a.built_by = toolchain.versions()
    why = why_not(a.built_by, from_tree)
    print(f"release_xcode: {why}" if why else f"release_xcode: {a.built_by} is the release's")
    return 1 if why else 0


if __name__ == "__main__":
    sys.exit(main())
