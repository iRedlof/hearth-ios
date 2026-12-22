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
# Rerun L (2026-12-22): the Home Alarm card's door keys, by their spoken labels: each its own row and
# service, once; any other key stays unmapped (a failure), never taken for one of these.
def rule(label):
    r = next((r for r in cases.WIDGETS["Home Alarm"]["rules"] if r.get("type") != "text" and "match" in r and re.search(r["match"], label)), None)
    return r and (r["row"], r["expect"]["outcome"], r["expect"].get("service"), r["expect"].get("count", 1))
for label, want in {"Unlock Front Door": ("W-LOCK-UNLOCK", "sends", "lock.unlock", 1), "Lock Front Door": ("W-LOCK-LOCK", "sends", "lock.lock", 1),
                    "Open Garage": ("W-GARAGE-OPEN", "sends", "cover.open_cover", 1), "Close Garage": ("W-GARAGE-CLOSE", "sends", "cover.close_cover", 1),
                    "Unlock": None, "Open": None, "Open Settings": None, "Open Tesla": None, "Try again, Unlock Front Door": None,
                    "Check again Garage": None, "Stop Garage": None, "Try again: Arm away": None}.items():
    assert rule(label) == want, (label, rule(label))
print("ok   rerun L: the alarm card's door keys map to their own row and service; other keys stay unmapped")
for f in ("runCard", "runWidget"):
    b = eng[eng.index(f"private func {f}("):]; b = b[:b.index("\n    }\n")]
    assert "cardRelocate = {" in b, f"{f} never finds its card again after an app came forward"
b = eng[eng.index("private func rebaselineHome("):]; b = b[:b.index("\n    }\n")]
assert "guard Self.mayRebaseline(front: frontmost()" in b, "the Home Screen's proof is re-taken without checking what is in front"
print("ok   rerun L: both card runners re-take the Home Screen proof, only from the Home Screen")
print("cases lint: all tests passed")
PY
