"""Holds this Mac's build locks for one live trial, until Ctrl-C: nothing else builds meanwhile.

    python3 scripts/brain-e2e/hold-mac.py            # xcodebuild.lock and portal.lock
    python3 scripts/brain-e2e/hold-mac.py sim-03     # that one too

Each lock's .who file says "trial <this process>", which brain-e2e.sh takes for its own only while this
process is alive and has the lock open (refuse_if_busy). It waits for a lock somebody else holds.
"""
import fcntl
import os
import pathlib
import signal
import sys
import time

LOCKS = pathlib.Path(os.environ.get("HEARTH_LOCKS_DIR", "/tmp/hearth-locks"))


def main() -> None:
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    LOCKS.mkdir(exist_ok=True)
    held = []
    try:
        for name in sorted({"xcodebuild", "portal", *sys.argv[1:]}):
            lock = open(LOCKS / f"{name}.lock", "a")
            print(f"{name}.lock: waiting", flush=True)
            fcntl.flock(lock, fcntl.LOCK_EX)
            held.append((lock, LOCKS / f"{name}.who"))
            held[-1][1].write_text(f"trial {os.getpid()} (held {time.strftime('%H:%M:%S')})\n")
        print("HELD for the trial. Ctrl-C lets go.", flush=True)
        while True:
            time.sleep(3600)
    except KeyboardInterrupt:
        pass
    finally:
        for lock, who in held:  # The name goes before the lock does.
            who.write_text("")
            lock.close()
        print("let go", flush=True)


if __name__ == "__main__":
    main()
