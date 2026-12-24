"""TRIAL ONLY, never merged: QA-397's fix broken in eleven places and left out once, one after the other in one job.

Every time only PanelTilePlan.swift is changed, compiled again and the nine QA-397 tests run. A break counts only if all
nine tests ran and the failures written down below came, by file, line and card. These were written before any run, by
reading. Exact numbers are given where reading tells them; a card that fails does so at many sizes, so there the
number is only printed. Whatever isn't so is named at the end, and the job is red then. A break never stops the others.
"""
import re
import subprocess
import sys
import time
from collections import Counter
from pathlib import Path
from typing import NamedTuple

ROOT = Path(__file__).resolve().parent.parent
FIX = "92c8f46bc498f1a3d5afc654707b77ef73b2c7db"
SOURCE = "HearthKit/Sources/HearthKit/Panels/PanelTilePlan.swift"
BEFORE = "HearthKit/PanelTilePlan-before-397.txt"  # that file as in 671c00f2^, before QA-397
OWN = {".github/workflows/ios-checks.yml", "HearthKit/ci-breaks.py", BEFORE}
FILTER = r"^HearthKitTests\.(PanelTileNamesApartTests/|PanelTilePlanTests/whenNoTileFitsOneGlyphAndNameIsDrawn)"
TESTS = 9
# The job ends after 45 minutes. No break starts later than this, so that the fix still goes back in and is run again.
LAST_START, BEGAN = 38 * 60, time.monotonic()

N, P = "PanelTileNamesApartTests.swift", "PanelTilePlanTests.swift"
SIZES = "PanelTileNamesApartTests.swift:104"  # atEverySize, where every shortened name of a card is met
CARD_LINES = {f"{N}:{line}" for line in (79, 91, 104)}
FIFTH = {"the second in +N more", "the first of the two in +N more", "other capitals", "a hyphen", "the word alone", "a quote"}
OWN_SYMBOLS = {"one emoji", "one emoji, the other way round", "two different emoji", "an emoji without a space",
               "a bracket", "a bracket, the other way round"}
SYMBOLS = OWN_SYMBOLS | {"a quote"}
ALL = FIFTH | SYMBOLS | {"open, then close", "close, then open", "three alike", "the same name twice"}


def at(file, line):
    return f"{file}:{line}"


class Expect(NamedTuple):
    some: list = []      # each of these places has at least one failure
    every: set = set()   # each of these cards fails at SIZES
    cards: set = set()   # as `every`, and no other card and no other place fails
    may: set = set()     # besides `cards`, these cards may fail
    only: list = []      # no other place fails
    exactly: dict = {}   # these places and numbers, nothing else


BREAKS = [
    ('the old tooTall rule of 671c00f2',
     'return !names.isEmpty && panelPlacedTile(',
     'return !names.isEmpty && page.names.mayShorten(shown[index]) && panelPlacedTile(',
     Expect(some=[at(P, 373), at(N, 147)])),
    ('hidden tiles not counted',
     'names: PanelCardNames(tiles))',
     'names: PanelCardNames(Array(tiles.prefix(4))))',
     Expect(cards=FIFTH)),
    ('capitals not ignored',
     '    let names = tiles.map { panelFromFirstLetter($0.words.pieces.joined().lowercased()) }\n    return Set(tiles.indices.filter { index in\n        guard let first = tiles[index].words.first.map({ panelTrimmingSymbols($0.lowercased()) }) else { return false }',
     '    let names = tiles.map { panelFromFirstLetter($0.words.pieces.joined()) }\n    return Set(tiles.indices.filter { index in\n        guard let first = tiles[index].words.first.map({ panelTrimmingSymbols($0) }) else { return false }',
     Expect(cards={'other capitals'})),
    ('an emoji before the other name',
     'tiles.map { panelFromFirstLetter($0.words.pieces.joined().lowercased()) }',
     'tiles.map { $0.words.pieces.joined().lowercased() }',
     Expect(cards=SYMBOLS)),
    ('an emoji before the own name',
     'panelTrimmingSymbols($0.lowercased())',
     '$0.lowercased()',
     Expect(cards=OWN_SYMBOLS, may={'a quote'})),
    ('part of a word counts',
     'return panelIsUnspacedScript(next) || word.last.map(panelIsUnspacedScript) == true',
     'return true',
     Expect(exactly={at(N, 115): 1})),
    ('no word ends in Chinese',
     'return panelIsUnspacedScript(next) || word.last.map(panelIsUnspacedScript) == true',
     'return false',
     Expect(some=[at(N, 134)], only=[at(N, 134)])),
    ('first word in the page step',
     'firstWord: firstWord && page.names.mayShorten(shown[index])',
     'firstWord: firstWord',
     Expect(every=ALL)),
    ('first word on its own',
     'mayShorten: page.names.mayShorten(shown[index]), compactReading',
     'mayShorten: true, compactReading',
     Expect(every=ALL)),
    ('first word beside the glyph',
     'let mayShorten = page.names.mayShorten(tile)',
     'let mayShorten = true',
     Expect(some=[at(N, 158)])),
    ('no name gets smaller on its own',
     'return !names.isEmpty && panelPlacedTile(',
     'return !names.isEmpty || panelPlacedTile(',
     Expect(some=[at(N, 145)])),
]
WITHOUT = Expect(some=[at(N, 145), at(N, 158)], every=ALL)  # known from a run on a Mac before this job was written


def call(*arguments, limit=600):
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


def judge(code, output, expected):
    """What isn't as written down; nothing means as expected. None: it has to be green."""
    ends = re.findall(r"^\S Test run with (\d+) tests? in \d+ suites? (?:passed|failed) after [\d.]+ seconds"
                      r"(?: with (\d+) issues?)?\.", output, re.M)
    seen, cards, wrong = Counter(), set(), []
    for line in output.splitlines():
        if not re.match(r"\S Test .*recorded an issue", line):
            continue
        if "Time limit was exceeded" in line:
            wrong.append("a time limit was reached, which counts as nothing")
            continue
        found = re.search(r"recorded an issue(?: with \d+ arguments? \S+ → (.+?))? at (\w+\.swift):(\d+):\d+", line)
        place = f"{found[2]}:{found[3]}" if found else "no file and line"
        seen[place] += 1
        if found and found[1]:
            cards.add((place, found[1].strip('"')))
    print("== failures:", dict(seen) or "none")
    print("== cards that fail at every size:", sorted(card for place, card in cards if place == SIZES) or "none")
    if code is None:
        wrong.append("NOT RUN: the tests were ended by their limit")
    if len(ends) != 1 or int(ends[0][0]) != TESTS:
        wrong.append(f"{[end[0] for end in ends]} tests ran, not {TESTS}")
    elif int(ends[0][1] or 0) != sum(seen.values()):
        wrong.append(f"{ends[0][1] or 0} issues counted, {sum(seen.values())} read")
    if (code == 0) == (expected is not None):
        wrong.append(f"exit code {code}")
    if expected is None:
        return wrong + [f"extra: {place} x{times}" for place, times in seen.items()]
    wrong += [f"missing: {place}" for place in expected.some if not seen[place]]
    wrong += [f"missing: the card {card}" for card in sorted(expected.every | expected.cards) if (SIZES, card) not in cards]
    allowed = set(expected.only) | (CARD_LINES if expected.cards else set())
    if expected.exactly:
        wrong += [] if seen == Counter(expected.exactly) else [f"{dict(seen)}, not {expected.exactly}"]
    elif allowed:
        wrong += [f"extra: {place} x{times}" for place, times in seen.items() if place not in allowed]
    if expected.cards:
        wrong += [f"extra: the card {card} at {place}" for place, card in sorted(cards) if card not in expected.cards | expected.may]
    return wrong


def one(name, text, expected):
    print(f"\n==== {name}", flush=True)
    since = time.time() - 1
    (ROOT / SOURCE).write_text(text, encoding="utf-8")
    print(git("diff", "-U0", FIX, "--", SOURCE)[:3000] or "(as in the fix)", flush=True)
    code, _ = call("swift", "build", "--build-tests", "--package-path", "HearthKit")
    if code is None:
        return ["NOT RUN: the build was ended by its limit"]
    if code != 0:
        return [f"it didn't build (exit code {code}): counts as nothing"]
    fresh = any(path.stat().st_mtime >= since for path in (ROOT / "HearthKit/.build").rglob("PanelTilePlan.o"))
    print(f"== {SOURCE} compiled again: {'yes, new object file' if fresh else 'NOT SHOWN'}")
    if not fresh:
        return ["the build doesn't show that the file was compiled again"]
    wrong = judge(*call("swift", "test", "--skip-build", "--package-path", "HearthKit", "--filter", FILTER), expected)
    changed = set(git("diff", "--name-only", FIX).split("\n")) - OWN - {""}
    if changed != (set() if expected is None else {SOURCE}) or (ROOT / SOURCE).read_text(encoding="utf-8") != text:
        wrong.append(f"files that differ from the fix after the run: {sorted(changed)}")
    return wrong


def main():
    head = git("rev-parse", "HEAD")
    print(f"== job commit {head}, the fix {FIX}")
    differs = set(git("diff", "--name-only", FIX, head).split("\n"))
    if differs != OWN:
        sys.exit(f"::error::the job's commit differs from the fix in {sorted(differs)}")
    fixed = (ROOT / SOURCE).read_text(encoding="utf-8")
    copies = [("without the fix", (ROOT / BEFORE).read_text(encoding="utf-8"), WITHOUT)]
    for name, old, new, expected in BREAKS:
        if fixed.count(old) != 1:
            sys.exit(f"::error::{name}: its place is there {fixed.count(old)} times, not once")
        copies.append((name, fixed.replace(old, new), expected))

    # Without this one green no break starts: a red break would then say nothing.
    results = {"the fix before the breaks": one("the fix before the breaks", fixed, None)}
    if results["the fix before the breaks"]:
        results["the twelve others"] = ["NOT RUN: the fix wasn't green before them"]
    else:
        for name, text, expected in copies:
            late = time.monotonic() - BEGAN > LAST_START
            results[name] = ["NOT RUN: no time left"] if late else one(name, text, expected)
        results["the fix again"] = one("the fix again", fixed, None)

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
