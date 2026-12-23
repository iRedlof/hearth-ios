#!/usr/bin/env python3
"""The Mac's Xcode and CoreSimulator, for run.sh: which ones, and whether simctl answers.

  toolchain.py versions              one line: Xcode's version and build, and CoreSimulator's version
  toolchain.py simctl [--within S]   exit 0 only if `xcrun simctl` answers within S seconds (default 60)

2026-12-22: the App Store replaced Xcode during a build, and simctl then waited for an admin password.
The versions are read from the bundles' plists, never by running an Xcode tool (those can hang just
then); a missing or unreadable plist is an error, so a half-replaced Xcode never reads as unchanged.
Standard library only.
"""
import argparse, json, os, plistlib, signal, subprocess, sys, tempfile

CORE_SIMULATOR = "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/Info.plist"


def plist(path, *keys):
    with open(path, "rb") as f:
        d = plistlib.load(f)
    return [d[k] for k in keys]


def versions():
    dev = os.environ.get("DEVELOPER_DIR") or subprocess.run(
        ["/usr/bin/xcode-select", "-p"], capture_output=True, text=True, check=True, timeout=20).stdout.strip()
    contents = dev if dev.endswith("/Contents") else os.path.join(dev, "Contents") if dev.endswith(".app") else os.path.dirname(dev)
    version, build = plist(os.path.join(contents, "version.plist"), "CFBundleShortVersionString", "ProductBuildVersion")
    sim, = plist(CORE_SIMULATOR, "CFBundleVersion")
    return f"Xcode {version} Build version {build}, CoreSimulator {sim}"


def simctl(within):
    """None when it answers, else what went wrong. Its output goes to a file: a child left holding a
    pipe would keep us waiting past the limit."""
    with tempfile.TemporaryFile() as out:
        p = subprocess.Popen(["xcrun", "simctl", "list", "runtimes", "-j"], stdin=subprocess.DEVNULL,
                             stdout=out, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            rc = p.wait(timeout=within)
        except subprocess.TimeoutExpired:
            try:
                os.killpg(p.pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError) as e:
                print(f"toolchain: the hung simctl (pid {p.pid}) wasn't stopped: {e}", file=sys.stderr)
            return (f"simctl didn't answer within {within:g} s. After an Xcode update it waits for an admin password: "
                    "the Mac's owner runs `sudo xcodebuild -runFirstLaunch`, then start this run again")
        out.seek(0)
        text = out.read().decode(errors="replace")
    if rc != 0:
        return f"simctl failed (exit {rc}): {text.strip()[-300:]}"
    try:
        json.loads(text[text.index("{"):])
    except ValueError:
        return f"simctl's answer isn't its runtime list: {text.strip()[:300]}"
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("what", choices=["versions", "simctl"])
    ap.add_argument("--within", type=float, default=60)
    args = ap.parse_args()
    try:
        if args.what == "versions":
            print(versions()); return 0
        problem = simctl(args.within)
    except (OSError, KeyError, ValueError, plistlib.InvalidFileException, subprocess.SubprocessError) as e:
        problem = f"can't read the toolchain ({type(e).__name__}: {e})"
    if problem:
        print(f"toolchain: {problem}", file=sys.stderr)
    return 1 if problem else 0


if __name__ == "__main__":
    sys.exit(main())
