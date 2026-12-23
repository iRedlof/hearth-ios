"""Holds this Mac's build locks for one live trial, until Ctrl-C: nothing else builds meanwhile.

    python3 scripts/brain-e2e/hold-mac.py            # xcodebuild.lock and portal.lock
    python3 scripts/brain-e2e/hold-mac.py sim-03     # that one too

Each lock's .who file says "trial <this process>", which brain-e2e.sh takes for its own only while this
process is alive and has the lock open (refuse_if_busy). It waits for a lock somebody else holds.
The folder is in /tmp, so it must be a real folder of this user's, and no file in it is followed as a link.
"""
import fcntl
import os
import pathlib
import signal
import stat
import sys
import time

LOCKS = pathlib.Path(os.environ.get("HEARTH_LOCKS_DIR", "/tmp/hearth-locks"))


def open_own(name: str) -> int:
    return os.open(LOCKS / name, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)


def check_folder() -> None:
    LOCKS.mkdir(exist_ok=True)
    seen = os.lstat(LOCKS)
    if not stat.S_ISDIR(seen.st_mode) or seen.st_uid != os.getuid():
        sys.exit(f"REFUSED: {LOCKS} is not a real folder of this user's")


def write_who(who: int, text: str) -> None:
    os.ftruncate(who, 0)
    os.pwrite(who, text.encode(), 0)


def main() -> None:
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    check_folder()
    held = []
    try:
        for name in sorted({"xcodebuild", "portal", *sys.argv[1:]}):
            try:
                lock, who = open_own(f"{name}.lock"), open_own(f"{name}.who")
            except OSError as error:
                sys.exit(f"REFUSED: {name}.lock or {name}.who can't be opened safely: {error.strerror}")
            print(f"{name}.lock: waiting", flush=True)
            fcntl.flock(lock, fcntl.LOCK_EX)
            held.append((lock, who))
            write_who(who, f"trial {os.getpid()} (held {time.strftime('%H:%M:%S')})\n")
        print("HELD for the trial. Ctrl-C lets go.", flush=True)
        while True:
            time.sleep(3600)
    except KeyboardInterrupt:
        pass
    finally:
        for lock, who in held:  # The name goes before the lock does.
            write_who(who, "")
            os.close(lock)
        print("let go", flush=True)


if __name__ == "__main__":
    main()
