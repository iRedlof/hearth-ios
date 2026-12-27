#!/usr/bin/env bash
# HearthKit's tests in two runs, one after the other (QA-593). Used by ios-checks.yml and ios-release.yml:
#
#   scripts/hearthkit-tests.sh rest    builds, then runs every test but the suite below
#   scripts/hearthkit-tests.sh alone   runs that suite, then checks that no test was left out
#
# Why: Swift Testing starts all tests at once, so each new one makes the others wait longer on GitHub's small Macs, and the
# slowest is close to the 30 s limit there (QA-516). QA-593's fix had to come before that is cured. The split goes with
# QA-516; no other suite belongs here. A plain `swift test` still runs everything together and has to pass too.
#
# Both are needed, and `alone` has to run also when `rest` failed. The numbers come from `swift test list` and from the
# result files, so a renamed suite (0 found) or a test that ran in neither is an error.
set -euo pipefail

suite="AlarmAskedMeanwhileTests"
package="$(cd "$(dirname "$0")/.." && pwd)/HearthKit"
out="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/hearthkit-tests"

fail() { echo "::error::$1" >&2; exit 1; }

# How many Swift tests the result file of a run names. SwiftPM adds "-swift-testing" to the name it is given.
ran() {
  [ -s "$out/$1-swift-testing.xml" ] || fail "The run '$1' left no result file."
  grep -c '<testcase ' "$out/$1-swift-testing.xml" || true
}

# How many Swift tests there are: of the suite, or all. An XCTest is listed without parentheses.
listed() {
  [ -s "$out/list.txt" ] || fail "There is no list of the tests: 'rest' didn't get that far."
  grep -cE "^HearthKitTests\.$1.*\)\$" "$out/list.txt" || true
}

same() { [ "$2" -gt 0 ] && [ "$2" -eq "$3" ] || fail "$1: $3 tests ran, $2 are listed."; }

case "${1:-}" in
  rest)
    rm -rf "$out"
    mkdir -p "$out"
    # This also builds, and a compile error would stay in the file.
    swift test list --package-path "$package" > "$out/list.txt" || { cat "$out/list.txt"; fail "The tests couldn't be built or listed."; }
    own="$(listed "$suite/")"
    [ "$own" -gt 0 ] || fail "No test of $suite is listed: was it renamed?"
    echo "== HearthKit run 1 of 2: every test but $suite"
    swift test --skip-build --package-path "$package" --skip "$suite" --xunit-output "$out/rest.xml"
    ;;
  alone)
    echo "== HearthKit run 2 of 2: $suite alone"
    swift test --skip-build --package-path "$package" --filter "$suite" --xunit-output "$out/alone.xml"
    # One line each: `set -e` sees only the last of several.
    all="$(listed "")"
    own="$(listed "$suite/")"
    first="$(ran rest)"
    second="$(ran alone)"
    same "$suite" "$own" "$second"
    same "Both runs together" "$all" "$((first + second))"
    echo "== HearthKit: $first + $second = $all Swift tests, none left out"
    ;;
  *)
    echo "usage: $0 rest|alone" >&2
    exit 2
    ;;
esac
