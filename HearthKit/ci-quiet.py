"""TRIAL ONLY: one package's tests without the Swift tests' own lines, their results taken from files.

    ci-quiet.py HearthKit           builds and lists, runs with --quiet, judges by the files
    ci-quiet.py HearthCore --lines  the same with the usual lines, to compare both ways on one log
    ci-quiet.py --selftest          every way a run can go wrong, with a made-up `swift`

Green only if the run ended well, both files are there and whole, and exactly the listed tests ran, none skipped.
Everything a run left behind is printed at the end, whatever happened.
"""
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ElementTree
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
# HearthKit's longest whole run so far took under 3 minutes; the job itself ends after 20.
LIMIT = float(os.environ.get("CI_QUIET_LIMIT", "480"))
SWIFT = json.loads(os.environ.get("CI_QUIET_SWIFT", '["swift"]'))


def read(path):
    return path.read_text(encoding="utf-8", errors="replace") if path.exists() else None


def run(arguments, output, limit=None):
    """Runs swift with its output in a file, so that no reader is woken by a line. None: stopped at the limit."""
    print("$ swift", *arguments, flush=True)
    with open(output, "wb") as file:
        process = subprocess.Popen([*SWIFT, *arguments], stdout=file, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            return process.wait(timeout=limit)
        except subprocess.TimeoutExpired:
            # Its own session, so this reaches the test process too and nothing else.
            os.killpg(process.pid, signal.SIGKILL)
            process.wait()
            return None


def show(title, text):
    print(f"== begin {title}")
    print("(no such file)" if text is None else text.rstrip("\n"))
    print(f"== end {title}", flush=True)


def listed(lines, module):
    """The build's own list: how many Swift tests and XCTests it has."""
    tests = [line for line in lines if re.match(rf"{module}\.\S", line)]
    swift_tests = sum(test.endswith(")") for test in tests)
    return swift_tests, len(tests) - swift_tests


def failures(events):
    """Name, place and message of each failure in the event stream, which is written as the run goes."""
    names, found, whole = {}, [], False
    for line in events.splitlines():
        try:
            record = json.loads(line)
        except ValueError:
            continue  # A crash can cut the last line; `whole` stays false then.
        payload = record.get("payload", {})
        if record.get("kind") == "test":
            names[payload.get("id")] = payload.get("displayName") or payload.get("name")
        elif payload.get("kind") == "runEnded":
            whole = True
        elif payload.get("kind") == "issueRecorded":
            issue = payload.get("issue") or {}
            if issue.get("isKnown") or issue.get("isFailure") is False:
                continue
            place = issue.get("sourceLocation") or {}
            file = place.get("fileID") or place.get("filePath") or place.get("_filePath") or "unknown file"
            test = payload.get("testID")
            said = " | ".join(message.get("text", "") for message in payload.get("messages", []))
            found.append(f"{names.get(test) or test or 'no test'} at {file}:{place.get('line', '?')}: {said}")
    return found, whole


def judge(code, output, xunit, events, expected, expected_xctests):
    """Everything that is wrong with a run; nothing means green."""
    problems = []
    if code is None:
        problems.append(f"The tests were still running after {LIMIT:.0f} s and were stopped.")
    elif code:
        problems.append(f"swift test failed (exit code {code}).")

    xctests = max((int(count) for count in re.findall(r"^\s*Executed (\d+) tests?, with ", output or "", re.M)), default=0)
    if xctests != expected_xctests:
        problems.append(f"{xctests} XCTests ran, {expected_xctests} are listed.")
    if re.search(r"^Test Case .* skipped|^\s*Executed .* tests? skipped", output or "", re.M):
        problems.append("An XCTest was skipped.")

    if events is None:
        problems.append("The event stream is missing.")
    else:
        found, whole = failures(events)
        problems += [f"FAILED {failure}" for failure in found]
        if not whole:
            problems.append("The event stream has no end: the test process stopped early.")

    if xunit is None:
        problems.append("The xunit file is missing.")
        return problems
    try:
        suite = ElementTree.fromstring(xunit.encode("utf-8")).find("testsuite")
    except ElementTree.ParseError as error:
        problems.append(f"The xunit file is not whole ({error}): the test process stopped early.")
        return problems
    if suite is None:
        problems.append("The xunit file has no results.")
        return problems
    cases = suite.findall("testcase")
    if len(cases) != expected or suite.get("tests") != str(expected):
        problems.append(f"{len(cases)} Swift tests in the xunit file ({suite.get('tests')} counted), {expected} are listed.")
    for case in cases:
        name = f"{case.get('classname')}.{case.get('name')}"
        if case.find("skipped") is not None:
            problems.append(f"Skipped: {name}")
        elif case.get("time") is None:
            problems.append(f"Never ended: {name}")
        if case.find("failure") is not None:
            problems.append(f"FAILED in the xunit file: {name}")
    if suite.get("failures") != "0" and not any("FAILED" in problem for problem in problems):
        problems.append(f"The xunit file counts {suite.get('failures')} failures outside any test.")
    return problems


def check(package, quiet):
    module, path = f"{package}Tests", str(ROOT / package)
    folder = Path(tempfile.mkdtemp(prefix=f"ci-quiet-{package}-", dir=os.environ.get("RUNNER_TEMP")))

    code = run(["test", "list", "--package-path", path], folder / "list.txt")
    text = read(folder / "list.txt")
    show(f"{package} list", text)
    expected, expected_xctests = listed((text or "").splitlines(), module)
    if code or not expected:
        return [f"The tests didn't build, or couldn't be listed (exit code {code}, {expected} Swift tests)."]

    started = time.monotonic()
    code = run(["test", "--skip-build", *(["--quiet"] if quiet else []), "--package-path", path,
                "--xunit-output", str(folder / "results.xml"),
                "--experimental-event-stream-output", str(folder / "events.jsonl")],
               folder / "output.txt", LIMIT)
    took = time.monotonic() - started
    output, events = read(folder / "output.txt"), read(folder / "events.jsonl")
    # SwiftPM adds this ending when a package may have XCTests as well.
    xunit = read(folder / "results-swift-testing.xml")
    if xunit is None:
        xunit = read(folder / "results.xml")
    show(f"{package} output", output)
    show(f"{package} xunit", xunit)
    show(f"{package} events", events)
    print(f"== {package}: {expected} Swift tests and {expected_xctests} XCTests listed, the run took {took:.1f} s, exit code {code}")
    return judge(code, output, xunit, events, expected, expected_xctests)


# A made-up `swift` for the self-test: two Swift tests and one XCTest, and one thing wrong at a time.
FAKE = r'''
import json, os, sys, time
mode, arguments = sys.argv[1], sys.argv[2:]
if arguments[1] == "list":
    if mode == "nobuild": print("error: no"); sys.exit(1)
    print("Build complete!\nHearthKitTests.S/a()\nHearthKitTests.b()\nHearthKitTests.X/testC"); sys.exit(0)
assert "--quiet" in arguments and "--skip-build" in arguments
value = lambda name: arguments[arguments.index(name) + 1]
print("\t Executed %d tests, with 0 failures (0 unexpected) in 0.1 (0.1) seconds" % (0 if mode == "noxctest" else 1), flush=True)
def event(kind, **more): return {"version": "6.4", "kind": "event", "payload": {"kind": kind, "messages": [], **more}}
lines = [{"version": "6.4", "kind": "test", "payload": {"kind": "function", "name": "b()", "displayName": "The b test", "id": "HearthKitTests.b()/B.swift:1:2"}}]
if mode in ("fail", "failzero"):
    lines.append(event("issueRecorded", testID="HearthKitTests.b()/B.swift:1:2", issue={"isKnown": False, "isFailure": True, "sourceLocation": {"fileID": "HearthKitTests/B.swift", "line": 7}}))
    lines[-1]["payload"]["messages"] = [{"symbol": "fail", "text": "1 == 2"}]
if mode not in ("crash", "hang", "cutevents"): lines.append(event("runEnded"))
if mode != "noevents":
    with open(value("--experimental-event-stream-output"), "w") as file: file.write("\n".join(json.dumps(line) for line in lines) + ("\n{\"ver" if mode == "crash" else "\n"))
b = {"fail": '<testcase classname="HearthKitTests" name="b()" time="0.1"><failure message="1 == 2" /></testcase>',
     "skip": '<testcase classname="HearthKitTests" name="b()"><skipped /></testcase>',
     "noend": '<testcase classname="HearthKitTests" name="b()" />', "short": ""}.get(mode, '<testcase classname="HearthKitTests" name="b()" time="0.1" />')
head = '<?xml version="1.0" encoding="UTF-8"?>\n<testsuites>\n'
body = '<testsuite name="TestResults" errors="0" tests="%d" failures="%d" skipped="0" time="0.2"><testcase classname="HearthKitTests.S" name="a()" time="0.2" />%s</testsuite></testsuites>\n' % (1 if mode == "short" else 2, mode == "fail", b)
if mode != "noxunit":
    with open(value("--xunit-output").replace(".xml", "-swift-testing.xml"), "w") as file: file.write(head + ("" if mode in ("crash", "hang", "cutxunit") else body))
if mode == "hang": time.sleep(60)
sys.exit({"fail": 1, "crash": 1}.get(mode, 0))
'''
# What each kind of run must say. "good" alone may say nothing.
SELFTEST = {
    "good": None, "fail": "FAILED The b test at HearthKitTests/B.swift:7: 1 == 2", "failzero": "FAILED The b test at",
    "crash": "stopped early", "hang": "were stopped", "noxunit": "The xunit file is missing", "cutxunit": "is not whole",
    "noevents": "The event stream is missing", "cutevents": "has no end", "short": "1 Swift tests in the xunit file",
    "skip": "Skipped: HearthKitTests.b()", "noend": "Never ended: HearthKitTests.b()", "noxctest": "0 XCTests ran", "nobuild": "didn't build",
}


def selftest():
    wrong = []
    with tempfile.TemporaryDirectory() as folder:
        fake = Path(folder) / "fake_swift.py"
        fake.write_text(FAKE, encoding="utf-8")
        for mode, says in SELFTEST.items():
            environment = {**os.environ, "RUNNER_TEMP": folder, "CI_QUIET_LIMIT": "2" if mode == "hang" else "30",
                           "CI_QUIET_SWIFT": json.dumps([sys.executable, "-I", str(fake), mode])}
            result = subprocess.run([sys.executable, "-I", __file__, "HearthKit"], env=environment, capture_output=True, text=True)
            right = result.returncode == (1 if says else 0) and (says or "== GREEN") in result.stdout
            print(f"{'ok  ' if right else 'WRONG'} {mode}: exit code {result.returncode}")
            if not right:
                wrong.append(mode)
                print(result.stdout, result.stderr)
    return [f"Self-test: {mode} was judged wrongly." for mode in wrong]


def main():
    arguments = sys.argv[1:]
    if arguments == ["--selftest"]:
        problems = selftest()
    elif arguments and arguments[0] in ("HearthKit", "HearthCore") and arguments[1:] in ([], ["--lines"]):
        problems = check(arguments[0], quiet=not arguments[1:])
    else:
        problems = [f"Unknown arguments: {arguments}"]
    for problem in problems:
        print("::error::" + problem.replace("%", "%25").replace("\r", "").replace("\n", "%0A"))
    print("== RED" if problems else "== GREEN", flush=True)
    sys.exit(1 if problems else 0)


if __name__ == "__main__":
    main()
