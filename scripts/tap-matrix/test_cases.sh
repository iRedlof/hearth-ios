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
# A scoped run (coordinator ruling B, 2026-12-22): rows are split by the scope's own patterns, exactly as
# the record splits them; the harness decides after the control has its row, in every place that taps.
import fnmatch, json, os, subprocess, tempfile, scope_rows
docs = sys.argv[1] + "/../../docs/tap-matrix/"
table = [r["id"] for r in json.load(open(docs + "intent-table.json"))["rows"]]
pats = json.load(open(docs + "scopes.json"))["cp-surfaces"]["rows"]
out = tempfile.mktemp()
def split(name): return subprocess.run([sys.executable, "-I", sys.argv[1] + "/scope_rows.py", name, out], capture_output=True).returncode
assert split("cp-surfaces") == 0
d = json.load(open(out)); os.remove(out)
assert sorted(d["inScope"] + d["outOfScope"]) == sorted(table) and not set(d["inScope"]) & set(d["outOfScope"])
assert set(d["inScope"]) == {r for r in table if any(fnmatch.fnmatchcase(r, p) for p in pats)}
assert {"CPW-04-ACCEPT", "W-ALL-REFRESH", "W-ALL-STAMP", "APP-GALLERY"} & set(table) <= set(d["inScope"]) and "W-ALL-BLANK" in d["outOfScope"]
print("ok   scope: every table row is in exactly one list, by the record's own matcher")
assert split("no-such-scope") == 1 and not os.path.exists(out)
print("ok   scope: an unknown scope is an error, never a list")
def fn(name): b = eng[eng.index(f"private func {name}("):]; return b[:b.index("\n    }\n")]
disc = fn("discover")
assert disc.count("if skipped(gid: gid") == 3 and disc.index("if skipped(gid: gid") > disc.index('"UNMAPPED-BUTTON" : "UNMAPPED-TEXT"') > disc.index("guard let rule = rules.first")
assert disc.index("identityMissing") < disc.index("if skipped(gid: gid") and disc.index('row: "AMBIGUOUS"') < disc.index("if skipped(gid: gid")
print("ok   scope: an unmapped, twice-drawn or wrong-widget control is reported before anything can be skipped")
for f in ("runCase", "runApp"): assert fn(f).count("if skipped(gid: gid, row: row, target: describe(target))") == 1, f
assert eng.count("Self.skips(") == 1 and 'result: "outOfScope", detail: "outOfScope, not tapped"' in fn("skipped")
print("ok   scope: one decision, by row id; a skipped row is written as not tapped, never as passed")
for f in ("runCase", "discover"):
    b = fn(f); assert b.index("judge(gid:") < b.index("restore(gid:"), f
print("ok   rerun L: a tap is judged before the Home Screen's proof is re-taken")
# Rerun L (2026-12-22): no result is lost, and every failure fails its method but those the scope's record allows.
known = json.load(open(docs + "known-failing.json"))["rows"]
assert set(d["knownFailing"]) == {r for r in d["inScope"] if known.get(r, {}).get("approval") == "TF-QA89-109-110"} and "W-ALL-STAMP" in d["knownFailing"]
print("ok   results: the failures a method may have are exactly the ones the record allows in this scope")
w = fn("write"); run = eng[eng.index("func run(method: String)"):]
assert "defer { finish(method: method) }" in run[:run.index("\n    }\n")], "a method can end with no verdict on its results"
assert "failures.append(" in w and "return }" not in w and w.count("XCTFail(") == 2, "a result can be dropped in silence"
assert '"detail"' not in w[w.index("let brief"):w.index("NSLog(")], "the log line carries the long detail again"
assert "TAPMATRIX-END" in fn("finish") and "Self.methodFault(written: written, failures: failures)" in fn("finish")
print("ok   results: each is numbered, written whole to the file, logged short, and counted at the method's end")
r = fn("runWidget"); add = eng[eng.index("static func add(galleryTitle"):]; add = add[:add.index("\n    }\n")]
assert "for page in 0..<3 where frame == nil" in r and "page: page" in r, "only the gallery's first size is ever placed"
assert add.index("guard found else") < add.index("'Add Widget'\")"), "a widget is added from a page that isn't the one asked for"
print("ok   rerun L: a widget's other sizes are tried until the one the group needs is on the Home Screen")
print("cases lint: all tests passed")
PY
