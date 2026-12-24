#!/usr/bin/env python3
"""limited.py <seconds> <steps.jsonl> <name> -- <command...>: runs the command, its output and exit untouched, and ends it (with what it
started, by the saved process group) after so many seconds: exit 124. Its start and its end are a line each in <steps.jsonl>, with the time.

For the Simulator's own steps (sim_session.sh): on 2026-12-23 a shard on GitHub's Mac was silent for over two hours in a step that had no
limit. A limit says "not run", never anything about the app. Standard library only."""
import json, os, signal, subprocess, sys, time


def line(path, **what):
    try:
        with open(path, "a", encoding="utf-8") as f:
            f.write(json.dumps(dict(what, at=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()))) + "\n")
    except OSError as e:
        print(f"limited: {path} can't be written: {e}", file=sys.stderr)


def end(p):
    for sig, wait in ((signal.SIGTERM, 5), (signal.SIGKILL, 5)):
        try:
            os.killpg(p.pid, sig)
        except (ProcessLookupError, PermissionError):
            pass
        try:
            p.wait(timeout=wait)
        except subprocess.TimeoutExpired:
            continue
    # What ignored the first signal, though its parent is gone.
    try:
        os.killpg(p.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass


def main():
    limit, path, name, dash = float(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
    if dash != "--" or len(sys.argv) < 6:
        print(__doc__, file=sys.stderr); return 2
    began = time.monotonic(); line(path, step=name, event="start", limit=limit)
    try:
        p = subprocess.Popen(sys.argv[5:], start_new_session=True)
    except OSError as e:
        line(path, step=name, event="end", rc=127, seconds=0); print(f"limited: {name}: {e}", file=sys.stderr); return 127

    def stopped(number, _):   # this one is stopped: so is what it runs
        end(p); line(path, step=name, event="stopped", seconds=round(time.monotonic() - began, 1)); os._exit(128 + number)
    signal.signal(signal.SIGTERM, stopped); signal.signal(signal.SIGINT, stopped)
    try:
        rc = p.wait(timeout=limit)
    except subprocess.TimeoutExpired:
        end(p); rc = 124
        print(f"limited: {name} didn't end within {limit:g} s: stopped", file=sys.stderr)
    rc = 128 - rc if rc < 0 else rc
    line(path, step=name, event="end", rc=rc, seconds=round(time.monotonic() - began, 1), **({"late": True} if rc == 124 else {}))
    return rc


if __name__ == "__main__":
    sys.exit(main())
