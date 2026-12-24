"""TRIAL ONLY, never merged: nine broken copies of the QA-182/428 fix, one after the other in one job.

Each copy is one commit directly on FIX that changes only PATH. The file is taken from that commit, built, and only
CpLiveOutcomeTests runs. A copy counts only if exactly 17 tests ran and exactly the issues written down below came,
by test and line. Whatever isn't so is named at the end, and the job is red then. A copy never stops the others.
"""
import os
import re
import subprocess
import sys
import time
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FIX = "83b1f313de72390813741422813cc7724f490b9c"
PATH = "HearthKit/Sources/HearthKit/CpLiveOutcome.swift"
TESTS = "HearthKit/Tests/HearthKitTests/CpLiveOutcomeTests.swift"
OWN = {".github/workflows/ios-checks.yml", "HearthKit/ci-quiet.py", "HearthKit/ci-breaks.py"}
# The job ends after 20 minutes. No copy starts later than this, so that the fix still goes back in and is run again.
LAST_START, BEGAN = 15 * 60, time.monotonic()

# a2314c's list, written before any run: {test: {line: issues}}. The two that main decided come first, then the reviewer's.
COPIES = [
    ("push-running", "bb0fe86a0be1cf7d276bcadb2932650480f29fec",
     {"aPushNeverDrawsRunning": {132: 1},
      "keysReturnBrieflyAndLeaveIsNotSentTwice": {140: 1}}),
    ("accept-blocked", "a76e28c4a0f17170914484ef67498ebef0202368",
     {"acceptNeverWaits": {238: 9}}),
    ("success-not-held", "528d8e070e35eb73ad40ea9971aaeef954e65cab",
     {"leaveAndSnoozeWaitAfterAccept": {209: 2}}),
    ("held-silent", "8fb9c3df5610c6043144ff6eae7b937071dc0950",
     {"heldTapIsAnswered": {220: 1}}),
    ("push-failure", "7b94a4f76b9c0faa79e444ba7c3f3f74daf3b39c",
     {"aPushKeepsTheFailure": {123: 1},
      "aPushNeverDrawsRunning": {133: 1}}),
    ("reread", "1e6e33605dcb2187360594d70ce7506e55873e10",
     {"rereadKeepsTheRunThenTheFailure": {66: 1, 71: 1, 72: 1},
      "aReadingDuringLeave": {80: 1, 81: 1},
      "noAnswerOverANewerState": {91: 1},
      "noAnswerNeverCoversAResult": {113: 1}}),
    ("no-hold", "dfecb04244ad837e89bbd32fa12d43796cf4edc3",
     {"keysReturnBrieflyAndLeaveIsNotSentTwice": {141: 1},
      "leaveAndSnoozeWaitForAccept": {193: 1, 195: 1},
      "leaveAndSnoozeWaitAfterAccept": {209: 2}}),
    ("redraw", "41fa84b6d4d2d10b32a3032b3eb89a814aea8094",
     {"anEndedFailureLeavesAtOnce": {249: 1}}),
    ("deadline", "4a3043f6801dffcd998387035fc9a12df0506ade",
     {"noAnswerNeverCoversAResult": {106: 1},
      "neverANewerOffer": {155: 1, 156: 1, 157: 1},
      "oldRecords": {182: 1},
      "leaveAndSnoozeWaitAfterAccept": {212: 2}}),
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


def names(source):
    """Each test's name as the log shows it, to its function."""
    found = dict(re.findall(r'@Test\("((?:[^"\\]|\\.)*)"\)\s+func (\w+)\(', source))
    return {f'"{shown}"': function for shown, function in found.items()}


def read(output, shown):
    """(tests, issues the run counted, Counter of (test, line)) of a run's own lines."""
    ends = re.findall(r"^\S Test run with (\d+) tests? in \d+ suites? (?:passed|failed) after [\d.]+ seconds"
                      r"(?: with (\d+) issues?)?\.", output, re.M)
    issues = Counter()
    for name, file, line in re.findall(r'^\S Test (".*?"|\w+\(\)) recorded an issue at (\w+\.swift):(\d+):\d+', output, re.M):
        issues[shown.get(name, name) if file == "CpLiveOutcomeTests.swift" else f"{file} {name}", int(line)] += 1
    return (int(ends[0][0]), int(ends[0][1] or 0), issues) if len(ends) == 1 else (None, None, issues)


def judge(code, output, shown, expected):
    """What isn't as written down; nothing means as expected. No expected issues: it has to be green."""
    tests, counted, issues = read(output, shown)
    wanted = Counter({(test, line): times for test, lines in expected.items() for line, times in lines.items()})
    wrong = []
    if code is None:
        wrong.append("the run was stopped at its limit")
    if tests != 17:
        wrong.append(f"{tests} tests ran, not 17")
    if (code == 0) == bool(wanted):
        wrong.append(f"exit code {code}")
    if counted != sum(wanted.values()):
        wrong.append(f"{counted} issues counted, not {sum(wanted.values())}")
    wrong += [f"missing: {test}:{line} x{times}" for (test, line), times in (wanted - issues).items()]
    wrong += [f"extra: {test}:{line} x{times}" for (test, line), times in (issues - wanted).items()]
    return wrong


def put(commit):
    """PATH as it is in `commit`, checked, with a new time so that it is compiled again."""
    blob = git("rev-parse", f"{commit}:{PATH}")
    if commit != FIX and git("diff", "--name-only", FIX, commit) != PATH:
        return blob, ["the copy changes another file as well"]
    (ROOT / PATH).write_bytes(subprocess.run(["git", "show", f"{commit}:{PATH}"], cwd=ROOT, check=True, capture_output=True).stdout)
    os.utime(ROOT / PATH)
    wrong = [] if git("hash-object", PATH) == blob else ["the file isn't the one of the commit"]
    others = set(git("diff", "--name-only", FIX).split("\n")) - OWN - ({PATH} if commit != FIX else set()) - {""}
    return blob, wrong + [f"also differs from the fix: {name}" for name in sorted(others)]


def compiled(since, output):
    """Where the build shows that PATH was compiled after `since`: its new object file, or its name in the build's log."""
    objects = [path for path in (ROOT / "HearthKit/.build").rglob("CpLiveOutcome*.o") if path.stat().st_mtime >= since]
    lines = [line for line in output.splitlines() if "CpLiveOutcome.swift" in line and "ompil" in line]
    return [f"new object file {path.name}" for path in objects[:1]] + [f"build log: {line.strip()[:160]}" for line in lines[:1]]


def one(name, commit, expected, shown):
    print(f"\n==== {name} {commit}", flush=True)
    blob, wrong = put(commit)
    print(f"== {PATH} is blob {blob}")
    if wrong:
        return wrong
    since = time.time() - 1
    code, output = call("swift", "build", "--build-tests", "-v", "--package-path", "HearthKit")
    if code != 0:
        return [f"it didn't build (exit code {code}): counts as nothing"]
    proof = compiled(since, output)
    print("== compiled again:", "; ".join(proof) or "NOT SHOWN")
    if not proof:
        return ["the build doesn't show that the file was compiled again"]
    return judge(*call("swift", "test", "--skip-build", "--package-path", "HearthKit", "--filter", "CpLiveOutcomeTests"), shown, expected)


def main():
    head = git("rev-parse", "HEAD")
    print(f"== job commit {head}, the fix {FIX}")
    differs = set(git("diff", "--name-only", FIX, head).split("\n"))
    if differs != OWN:
        sys.exit(f"::error::the job's commit differs from the fix in {sorted(differs)}")
    shown = names((ROOT / TESTS).read_text(encoding="utf-8"))
    results = {}

    print("\n==== the fix, all HearthKit tests", flush=True)
    code, output = call(sys.executable, "-I", "HearthKit/ci-quiet.py", "HearthKit", "--lines", limit=700)
    right = "== HearthKit: 2525 Swift tests and 936 XCTests listed" in output
    results["the fix, all tests"] = [] if code == 0 and right else [f"exit code {code}, 2,525 and 936 listed: {right}"]

    for name, commit, expected in COPIES:
        late = time.monotonic() - BEGAN > LAST_START
        results[f"{name} {commit[:8]}"] = ["NOT RUN: no time left"] if late else one(name, commit, expected, shown)
    results["the fix again, its 17 tests"] = one("the fix again", FIX, {}, shown)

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
