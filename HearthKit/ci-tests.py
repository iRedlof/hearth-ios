"""HearthKit's tests on GitHub in two steps on one build: first everything but the `.takesTurns` suites, then only those.

One pattern splits the tests: step 1 skips what step 2 takes, so a suite nobody thought of runs in step 1.
What ran is compared with the build's own list of tests, step by step and in all. Both steps always run.
"""
import re
import subprocess
import sys
from pathlib import Path

PACKAGE = Path(__file__).resolve().parent
TESTS = PACKAGE / "Tests" / "HearthKitTests"
SUITE = re.compile(r"^@Suite\(.*\.takesTurns\b.*\)\n(?:struct|final class|actor) (\w+)", re.M)


def stop(message):
    print(f"::error::{message}", flush=True)
    sys.exit(1)


def swift(*arguments):
    """Runs `swift test`, shows its output as it comes, and returns its exit code and lines."""
    command = ["swift", "test", *arguments, "--package-path", str(PACKAGE)]
    print("$", *command, flush=True)
    lines = []
    with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace") as process:
        for line in process.stdout:
            print(line, end="", flush=True)
            lines.append(line.rstrip("\n"))
    return process.returncode, lines


def heavy_suites():
    """The suites marked `.takesTurns` in the source. A mark this can't read stops the job instead of being missed."""
    suites, uses = [], 0
    for file in sorted(TESTS.rglob("*.swift")):
        text = file.read_text(encoding="utf-8")
        suites += SUITE.findall(text)
        if file.name != "TakesTurns.swift":
            uses += sum(".takesTurns" in line for line in text.splitlines() if not line.lstrip().startswith("//"))
    if not suites or len(suites) != uses:
        stop(f"{uses} uses of .takesTurns but {len(suites)} suites found: write it as @Suite(\"…\", .takesTurns) on the line above the struct.")
    return suites


def ran(lines):
    """How many Swift tests and XCTests a run reports, and the lines about skipped ones. No count: -1."""
    swift_tests = [int(m[1]) for line in lines if (m := re.match(r"\S+ Test run with (\d+) tests? ", line))]
    xctests = [int(m[1]) for line in lines if (m := re.match(r"\s*Executed (\d+) tests?, with ", line))]
    skipped = [line for line in lines if re.search(r"skipped(\.|: .*)?$|tests? skipped", line) and not re.search(r" started\.$", line)]
    return (swift_tests[0] if len(swift_tests) == 1 else -1), max(xctests, default=0), skipped


def main():
    suites = heavy_suites()
    pattern = rf"^HearthKitTests\.({'|'.join(suites)})(/|$)"

    code, lines = swift("list")
    if code:
        stop(f"The tests didn't build, or couldn't be listed (exit code {code}).")
    listed = [line for line in lines if re.match(r"HearthKitTests\.\S", line)]
    swift_tests = [test for test in listed if test.endswith(")")]
    heavy = [test for test in swift_tests if re.search(pattern, test)]
    xctests = len(listed) - len(swift_tests)
    for suite in suites:
        if not any(test.startswith(f"HearthKitTests.{suite}/") for test in heavy):
            stop(f"{suite} takes turns but has no test in the list.")

    problems, counts = [], []
    steps = [("1 of 2, all other suites", "--skip", len(swift_tests) - len(heavy), xctests),
             ("2 of 2, suites that take turns", "--filter", len(heavy), 0)]
    for name, option, expected, expected_xctests in steps:
        print(f"== HearthKit step {name}", flush=True)
        code, lines = swift("--skip-build", option, pattern)
        count, xc, skipped = ran(lines)
        counts.append(count)
        if code:
            problems.append(f"Step {name}: failed (exit code {code}).")
        if (count, xc) != (expected, expected_xctests):
            problems.append(f"Step {name}: ran {count} Swift tests and {xc} XCTests, expected {expected} and {expected_xctests}.")
        if skipped:
            problems.append(f"Step {name}: skipped tests: {skipped[0]}")

    print(f"== HearthKit: {counts[0]} + {counts[1]} = {sum(counts)} Swift tests, {len(swift_tests)} listed; {xctests} XCTests listed.")
    if sum(counts) != len(swift_tests):
        problems.append(f"{sum(counts)} Swift tests ran, {len(swift_tests)} are listed.")
    for problem in problems:
        print(f"::error::{problem}")
    sys.exit(1 if problems else 0)


if __name__ == "__main__":
    main()
