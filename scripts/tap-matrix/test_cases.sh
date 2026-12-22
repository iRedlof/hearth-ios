#!/bin/bash
# cases.py's specificity lint (review item 4): generic or shared assertions fail; the real cases pass.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
python3 -I - "$here" <<'PY'
import sys; sys.path.insert(0, sys.argv[1]); import cases
def g(*items): return [{"id": "g", "cases": [{"row": r, "target": t, "expect": e} for r, t, e in items]}]
k = lambda l: {"kind": "key", "label": l}
assert cases.lint_specific(cases.cases()) == [], cases.lint_specific(cases.cases())
print("ok   the real cases are all specific")
assert cases.lint_specific(g(("R", k("Accept"), {"outcome": "step", "all": ["Not yet"]})))
print("ok   a step that names only Not yet fails")
assert cases.lint_specific(g(("R", k("A"), {"outcome": "sends"})))
print("ok   a sends with no command fails")
assert cases.lint_specific(g(("R", k("A"), {"outcome": "opensApp"})))
print("ok   an app-open with no screen fails")
assert any("SHARED" in p for p in cases.lint_specific(g(("R1", k("Accept now"), cases.ACCEPT_STEP), ("R2", k("Snooze"), cases.ACCEPT_STEP))))
print("ok   two keys sharing one step assertion fail (a swapped wiring would pass both)")
for o in ("inPlace", "busy"):
    assert any("NEGATIVE" in p for p in cases.lint_specific(g(("R", k("A"), {"outcome": o}))))
    print(f"ok   review I10: {o} with no words or send fails")
assert any("NEGATIVE" in p for p in cases.lint_specific(g(("R", k("A"), {"outcome": "refused"}))))
print("ok   review I10: a refusal that names no words fails")
assert any("NEGATIVE" in p for p in cases.lint_specific(g(("R", k("A"), {"outcome": "busy", "command": "x"}))))
print("ok   busy with only a send fails the lint, as the judge (it needs its drawn label)")
import re
eng = open(sys.argv[1] + "/../../HearthTapMatrixTests/TapMatrixEngine.swift").read()
body = eng[eng.index("private func runCase("):][:400]
assert 'currentCase = c["id"]' in body, "runCase doesn't tag its result with the case id"
print("ok   re-review I-3: runCase tags every result with its case id")
for needle, why in [('proofBefore = proofWords.filter(appHasText)', "the mark's before-set is built from existence anywhere"),
                    ('let startShown = proofWords.filter(appHasText)', "the before-action set is built from existence anywhere"),
                    ('contains(where: appHasText)   // anywhere', "appAbsent is plain existence"),
                    ('proofWords = []; proofBefore = nil', "runCase resets the proof state")]:
    assert needle in eng, why
    print(f"ok   round-4: {why}")
assert not cases.lint_specific(g(("R", k("A"), {"outcome": "busy", "all": ["Working…"]})))
print("ok   busy with its drawn label passes the lint")
print("cases lint: all tests passed")
PY
