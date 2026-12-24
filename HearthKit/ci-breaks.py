"""TRIAL ONLY, never merged: ten broken copies of the double-tap protection, one after the other in one job.

Each copy is one commit directly on FIX. Its files are put in place, everything else is as in FIX, and the five test
files run. A copy counts only if all 85 tests ran and exactly the issues of LIST came, by file, line and count.
Whatever isn't so is named at the end, and the job is red then. A copy never stops the others.
"""
import hashlib
import os
import re
import subprocess
import sys
import time
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FIX = "83b1f313de72390813741422813cc7724f490b9c"
LIST = "HearthKit/expected-83b1f313.txt"  # a2314c's list, written before any run
LIST_SHA = "551464333854cd06bec7add9c473798bc6f94bbf31755e77e654f01ad126b2da"
OWN = {".github/workflows/ios-checks.yml", "HearthKit/ci-quiet.py", "HearthKit/ci-breaks.py", LIST}
KIT = "HearthKit/Sources/HearthKit/"
# HearthKit compiles only the first four. Its source tests read the other three as text.
FILES = [KIT + "AlarmHouse.swift", KIT + "AlarmNewKeys.swift", KIT + "HaStateStore.swift", KIT + "WidgetDoubleTap.swift",
         "HearthWidgets/HearthWidgetBundle.swift", "Shared/AlarmBeaconView.swift", "Shared/ClimateInlineIntents.swift"]
SHORT = {"N": "AlarmNewKeyTests.swift", "S": "AlarmKeySourceTests.swift", "T": "ThermostatDoubleTapTests.swift", "H": "AlarmHouseTests.swift"}
# All tests of the five files except WidgetStepIntentOrderTests (2), which wait in real time; the whole suite has them.
FILTER = (r"^HearthKitTests\.(AlarmNewKeyTests|AlarmKeySourceTests|ThermostatDoubleTapTests|AlarmHouseTests|GarageStepTests"
          r"|GarageCloseWindowTests)(/|$)")
TESTS = 85
# These two tests throw when the store can't be read: only a decoding error counts there, once per kind of record.
THROWN, KINDS = ("N:551", "N:569"), ("earlier keys", "broken keys", "broken taps")
DECODING = re.compile("DecodingError|keyNotFound|typeMismatch")
# The job ends after 20 minutes. No copy starts later than this, so that the fix still goes back in and is run again.
LAST_START, BEGAN = 15 * 60, time.monotonic()

COPIES = [
    ("ownarm", "c8bfc9ac1c5017e226a50ea9019b4198ad657d0b"),
    ("nokeys", "d4eb07f6c9de6936bfd3dbfa74b76e8b5cadb469"),
    ("norow", "bc41373cc06a8f99bfdb243819b2db45e37711e9"),
    ("noask", "48cd53ec46da7625629ecead93a239f56126ee1d"),
    ("goingoff-late", "5a84e4e7f8256c9553d01a59f5c6a504dbf1c3bb"),
    ("arrow", "69325b2e90404380ef1a3370224c5d31141c6a7c"),
    ("anyplace", "1b57c7ae37e6ae6a4515e0c79abc5f607061604c"),
    ("newkey-nosignal-thermostat-place-oldstore", "d39083a110f03d00755ed3fd1c5229d7d736aa2d"),
    ("exception", "3824c94779bd1391782e8a3e65c6b33947f6012b"),
    ("toowide", "fee7b11fe3c9c325f55056c46babf0741cb6c991"),
]


def call(*arguments, limit=300):
    """(exit code, output). The whole output is in the log. None: stopped at the limit."""
    print("$", *arguments, flush=True)
    try:
        done = subprocess.run(arguments, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=limit)
        code, output = done.returncode, done.stdout.decode("utf-8", "replace")
    except subprocess.TimeoutExpired as late:
        code, output = None, (late.stdout or b"").decode("utf-8", "replace")
    print(output.rstrip("\n"), f"== exit code {code}", sep="\n", flush=True)
    return code, output


def git(*arguments):
    return subprocess.run(["git", *arguments], cwd=ROOT, check=True, capture_output=True, text=True).stdout.strip()


def listed():
    """{copy: Counter of "N:152"} from LIST."""
    found = {}
    for line in (ROOT / LIST).read_text(encoding="utf-8").splitlines():
        if line and not line.startswith("#"):
            name, *places = line.split()
            found[name] = Counter({place.split("=")[0]: int(place.split("=")[1]) for place in places})
    return found


def judge(code, output, expected):
    """What isn't as written down; nothing means as expected. No expected issues: it has to be green."""
    long = {file: short for short, file in SHORT.items()}
    ends = re.findall(r"^\S Test run with (\d+) tests? in \d+ suites? (?:passed|failed) after [\d.]+ seconds"
                      r"(?: with (\d+) issues?)?\.", output, re.M)
    raw = [line for line in output.splitlines() if re.match(r"\S Test .*recorded an issue", line)]
    seen, wrong = Counter(), []
    for line in raw:
        place = re.search(r"recorded an issue.*? at (\w+\.swift):(\d+):\d+", line)
        seen[f"{long.get(place[1], place[1])}:{place[2]}" if place else "no file and line"] += 1
    if code is None:
        wrong.append("the run was stopped at its limit")
    if len(ends) != 1 or int(ends[0][0]) != TESTS:
        wrong.append(f"{[end[0] for end in ends]} tests ran, not {TESTS}")
    elif int(ends[0][1] or 0) != sum(expected.values()):
        wrong.append(f"{ends[0][1] or 0} issues counted, not {sum(expected.values())}")
    if (code == 0) == bool(expected):
        wrong.append(f"exit code {code}")
    wrong += [f"missing: {place} x{times}" for place, times in (expected - seen).items()]
    wrong += [f"extra: {place} x{times}" for place, times in (seen - expected).items()]
    for place in THROWN:
        if expected[place]:
            at = [line for line in raw if f" at {SHORT['N']}:{place[2:]}:" in line]
            wrong += [f"{place}: not a decoding error" for line in at if not DECODING.search(line)]
            wrong += [f"{place}: not once for {kind}" for kind in KINDS if sum(f'"{kind}"' in line for line in at) != 1]
    return wrong


def put(commit):
    """All of FILES as in `commit`, by blob id. (what is wrong, the HearthKit files written now)"""
    wrong, written = [], []
    changed = set(git("diff", "--name-only", FIX, commit).split("\n")) - {""}
    if commit != FIX and (not changed or changed - set(FILES)):
        return [f"it has to change some of the seven files and nothing else: {sorted(changed)}"], []
    for path in FILES:
        blob = git("rev-parse", f"{commit}:{path}")
        if git("hash-object", path) != blob:
            (ROOT / path).write_bytes(subprocess.run(["git", "show", f"{commit}:{path}"], cwd=ROOT, check=True, capture_output=True).stdout)
            os.utime(ROOT / path)
            written += [path] if path.startswith(KIT) else []
    others = set(git("diff", "--name-only", FIX).split("\n")) - OWN - changed - {""}
    return wrong + [f"also differs from the fix: {name}" for name in sorted(others)], written


def in_place(commit):
    """The seven files' blob ids in the working folder, printed; what isn't as in `commit`."""
    wrong = []
    for path in FILES:
        here, there, fix = git("hash-object", path), git("rev-parse", f"{commit}:{path}"), git("rev-parse", f"{FIX}:{path}")
        print(f"== {here} {path}: {'CHANGED by this copy' if there != fix else 'as in the fix'}" + ("" if here == there else ", NOT IN PLACE"))
        wrong += [] if here == there else [f"not in place: {path}"]
    return wrong


def one(name, commit, expected):
    print(f"\n==== {name} {commit}", flush=True)
    wrong, written = put(commit)
    if wrong:
        return wrong
    since = time.time() - 1
    code, _ = call("swift", "build", "--build-tests", "--package-path", "HearthKit")
    if code != 0:
        return [f"it didn't build (exit code {code}): counts as nothing"]
    # Also what the copy before had changed and is now as in the fix again has to be compiled again.
    objects = {path.name for path in (ROOT / "HearthKit/.build").rglob("*.o") if path.stat().st_mtime >= since}
    for path in written:
        fresh = Path(path).stem + ".o" in objects
        print(f"== {path} compiled again: {'yes, new object file' if fresh else 'NOT SHOWN'}")
        wrong += [] if fresh else [f"the build doesn't show that {path} was compiled again"]
    wrong += in_place(commit)
    if wrong:
        return wrong
    return judge(*call("swift", "test", "--skip-build", "--package-path", "HearthKit", "--filter", FILTER), expected) + in_place(commit)


def main():
    head = git("rev-parse", "HEAD")
    print(f"== job commit {head}, the fix {FIX}")
    differs = set(git("diff", "--name-only", FIX, head).split("\n"))
    if differs != OWN:
        sys.exit(f"::error::the job's commit differs from the fix in {sorted(differs)}")
    sha, expected = hashlib.sha256((ROOT / LIST).read_bytes()).hexdigest(), listed()
    print(f"== the list {LIST}: sha256 {sha}")
    if sha != LIST_SHA or list(expected) != [name for name, _ in COPIES]:
        sys.exit("::error::not the agreed list, or not the same ten copies")
    results = {}

    print("\n==== the fix, all HearthKit tests", flush=True)
    code, output = call(sys.executable, "-I", "HearthKit/ci-quiet.py", "HearthKit", "--lines", limit=700)
    right = "== HearthKit: 2525 Swift tests and 936 XCTests listed" in output
    results["the fix, all tests"] = [] if code == 0 and right else [f"exit code {code}, 2,525 and 936 listed: {right}"]

    # Without this one green no copy starts: a red copy would then say nothing.
    first = results["the fix, the five test files before the copies"] = one("the fix, before the copies", FIX, Counter())
    for name, commit in [] if first else COPIES:
        late = time.monotonic() - BEGAN > LAST_START
        results[f"{name} {commit[:8]}"] = ["NOT RUN: no time left"] if late else one(name, commit, expected[name])
    if first:
        results["the ten copies"] = ["NOT RUN: the fix wasn't green before them"]
    else:
        results["the fix again, the five test files"] = one("the fix again", FIX, Counter())

    print("\n==== results")
    for name, wrong in results.items():
        print(f"{'NOT AS EXPECTED' if wrong else 'as expected'}: {name}" + "".join(f"\n    {fault}" for fault in wrong))
    bad = [name for name, wrong in results.items() if wrong]
    if bad:
        print("::error::not as expected: " + ", ".join(bad))
    print(f"== {'RED' if bad else 'GREEN'} after {time.monotonic() - BEGAN:.0f} s", flush=True)
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
