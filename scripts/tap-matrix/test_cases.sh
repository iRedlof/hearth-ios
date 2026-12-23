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
# No scope is approved now, so on a made-up one ("s"), with the made-up symptom rules on made-up rows of its table.
import shutil, symptoms, symptoms_example, time
assert symptoms.APPROVAL is None and not symptoms.RULES and not symptoms.SOURCES and not symptoms.LIMITS and not json.load(open(docs + "known-failing.json"))["rows"]
print("ok   no scope is approved: no row may fail")
pats, made = ["CPW-*", "LA-*", "W-ALL-STAMP", "EX-*"], tempfile.mkdtemp(); mdocs, mtool = made + "/docs/tap-matrix/", made + "/scripts/tap-matrix/"
os.makedirs(mdocs); os.makedirs(mtool); table += sorted(symptoms_example.RULES)
for f in ("scope_rows", "record", "symptoms", "symptoms_example", "tile_times"): shutil.copy(f"{sys.argv[1]}/{f}.py", mtool)
open(mtool + "symptoms.py", "a").write("\nimport sys, symptoms_example\nsymptoms_example.install(sys.modules[__name__])\n")
json.dump({"rows": [{"id": r} for r in table]}, open(mdocs + "intent-table.json", "w"))
json.dump({"s": {"rows": pats, "approval": {"id": symptoms_example.APPROVAL, "text": "made up"}}}, open(mdocs + "scopes.json", "w"))
json.dump({"rows": {r: {"bug": "QA-1", "ruling": "r", "approval": symptoms_example.APPROVAL} for r in symptoms_example.RULES}}, open(mdocs + "known-failing.json", "w"))
out = made + "/rows.json"
def split(name): return subprocess.run([sys.executable, "-I", mtool + "scope_rows.py", name, out], capture_output=True).returncode
assert split("s") == 0
d = json.load(open(out)); os.remove(out)
assert sorted(d["inScope"] + d["outOfScope"]) == sorted(table) and not set(d["inScope"]) & set(d["outOfScope"])
assert set(d["inScope"]) == {r for r in table if any(fnmatch.fnmatchcase(r, p) for p in pats)}
assert {"CPW-04-ACCEPT", "W-ALL-STAMP", "EX-STAMP"} <= set(d["inScope"]) and {"W-ALL-BLANK", "APP-GALLERY"} <= set(d["outOfScope"])
print("ok   scope: every table row is in exactly one list, by the record's own matcher")
assert split("no-such-scope") == 1 and not os.path.exists(out)
print("ok   scope: an unknown scope is an error, never a list")
def fn(name): b = eng[eng.index(f"private func {name}("):]; return b[:b.index("\n    }\n")]
disc = fn("discover")
assert disc.count("if skipped(gid: gid") == 3 and disc.index("if item.isButton, !Self.namesItsButton(rule)") < disc.index("if skipped(gid: gid") > disc.index('"UNMAPPED-BUTTON" : "UNMAPPED-TEXT"') > disc.index("guard let rule = rules.first")
assert disc.index("identityMissing") < disc.index("if skipped(gid: gid") and disc.index('row: "AMBIGUOUS"') < disc.index("if skipped(gid: gid")
print("ok   scope: an unmapped, twice-drawn or wrong-widget control is reported before anything can be skipped")
for f in ("runCase", "runApp"): assert fn(f).count("if skipped(gid: gid, row: row, target: describe(target))") == 1, f
assert eng.count("Self.skips(") == 1 and 'result: "outOfScope", detail: "outOfScope, not tapped"' in fn("skipped")
print("ok   scope: one decision, by row id; a skipped row is written as not tapped, never as passed")
for f in ("runCase", "discover"):
    b = fn(f); assert b.index("judge(gid:") < b.index("restore(gid:"), f
print("ok   rerun L: a tap is judged before the Home Screen's proof is re-taken")
# Rerun L (2026-12-22): no result is lost, and every failure fails its method but those the scope's record allows.
for e in symptoms_example.EXAMPLES: assert not any(symptoms.is_symptom(e["row"], e, a) for a in (None, symptoms_example.APPROVAL)), e["name"]
symptoms_example.install(symptoms)
assert set(d["symptoms"]) == set(symptoms.RULES) and d["approval"] == symptoms.APPROVAL
assert d["symptoms"] == json.loads(json.dumps(symptoms.RULES)), "the harness is given other rules than the record's"
print("ok   results: the failures a method may have are exactly the ones the record allows in this scope, by the same rules")
for e in symptoms_example.EXAMPLES:
    assert symptoms.is_symptom(e["row"], e, symptoms.APPROVAL) is e["symptom"], e["name"]
    assert not symptoms.is_symptom(e["row"], e, None) and not symptoms.is_symptom(e["row"], e, "TF-LATER"), e["name"]
assert {e["row"] for e in symptoms_example.EXAMPLES if e["symptom"]} == set(symptoms.RULES)
print(f"ok   symptoms: {len(symptoms_example.EXAMPLES)} failures judged (the harness's self-test judges the same ones); none under another approval")
good = "case .open: return .openApp"
assert symptoms.source_problems("EX-UPDATE", lambda p: good) == []
for text in (None, "", "case .open: return .hearth", good + "\n" + good): assert symptoms.source_problems("EX-UPDATE", lambda p: text), text
print("ok   symptoms: a rule holds only while the source still says what it stands on")
# Every gated key, by group; no button is ever covered by a rule for any button.
groups = json.load(open(docs + "cases.json"))["groups"]
for g in groups:
    for r in (g.get("discover") or {}).get("rules", []):
        assert r.get("type") == "text" or r.get("blank") or r.get("edge") or r.get("match"), (g["id"], r)
print("ok   discovery: no rule takes any button; an unknown button is unmapped")
gated = {g["id"]: [(k["row"], k["label"]) for k in g["gated"]] for g in groups if g.get("gated")}
rows_ = {r["id"] for r in json.load(open(docs + "intent-table.json"))["rows"]}
assert {row for ks in gated.values() for row, _ in ks} <= rows_ and all(k["ruling"] for g in groups for k in g.get("gated", []))
for g in groups:
    if g["id"].startswith(("cpw:", "cpb:")) and g.get("discover"): assert ("Check again" in [l for _, l in gated.get(g["id"], [])]), g["id"]
for w in ("Home Alarm", "Thermostat", "Lights", "Favourites", "Quick", "Car", "Activity", "Batteries"):
    assert ("W-ALL-REFRESH", "Check again") in gated.get("w:" + w, []), w
print(f"ok   gated: {len(gated)} cards must each draw and answer their own keys")
stamp = next(r for r in cases.WIDGETS["Activity"]["rules"] if r["row"] == "W-ALL-STAMP")
for text, hit in {"Checked": 1, "Checking": 1, "6:57\u202fAM": 1, "12:03 PM": 1, "Checked in": 0, "6:57": 0, "Front door unlocked": 0}.items():
    assert bool(re.search(stamp["match"], text)) == bool(hit), text
print("ok   discovery: the stamp's word and its time are the gated stamp's row, on every widget")
w = fn("write"); run = eng[eng.index("func run(method: String)"):]
assert "defer { finish(method: method) }" in run[:run.index("\n    }\n")], "a method can end with no verdict on its results"
assert "failures.append(" in w and "return }" not in w and w.count("XCTFail(") == 2, "a result can be dropped in silence"
assert '"detail"' not in w[w.index("let brief"):w.index("NSLog(")], "the log line carries the long detail again"
assert "TAPMATRIX-END" in fn("finish") and "Self.methodFault(written: written, failures: failures)" in fn("finish")
print("ok   results: each is numbered, written whole to the file, logged short, and counted at the method's end")
r = fn("runWidget"); add = eng[eng.index("static func add(galleryTitle"):]; add = add[:add.index("\n    }\n")]
assert "Self.placed(add:" in r and "page: $0" in r, "only the gallery's first size is ever placed"
assert add.index("guard found else") < add.index("'Add Widget'\")"), "a widget is added from a page that isn't the one asked for"
assert add.index("let tapped = add.exists") < add.index("add.tap()") and "return tapped" in add and "return add.exists" not in add, "whether it was added is read after the gallery closed"
print("ok   rerun L: a widget's other sizes are tried until the one the group needs is on the Home Screen")
b = eng[eng.index("private func runApp("):]; b = b[:b.index("\n    }\n")]
assert b.index("lastSeq = seq") < b.index("guard perform(target") and b.index("Self.leavesState(stubLog(since: lastSeq))") < b.index("let seeded ="), "a case's service call is left for the next one"
print("ok   an app case after one that switched something gets the stage's own house again")
# What the merged fixes promise, read from the app's own source (coordinator rulings, 2026-12-22).
root = sys.argv[1] + "/../../"
swift = {os.path.relpath(os.path.join(d, f), root): open(os.path.join(d, f), encoding="utf-8").read()
         for top in ("Hearth", "Shared", "HearthWidgets", "HearthKit/Sources") for d, _, fs in os.walk(root + top) for f in fs if f.endswith(".swift")}
assert len(swift) > 50, "the app's sources weren't found"
# APP-HOUSECONFIRM went with its screen (QA-100, #303): nothing can open it, and no sheet exists without a case.
back = [f for f, t in swift.items() if re.search("houseConfirm", t, re.I)]
assert not back, ("a house confirm is back without its row", back)
enum = swift["Hearth/HearthApp.swift"]; enum = enum[enum.index("private enum HearthSheet"):]; enum = enum[:enum.index("var screenID")]
drawn, tested = set(re.findall(r"^    case (\w+)", enum, re.M)), {c[2]["screen"] for c in cases.APP_SHEETS}
assert drawn == tested and len(drawn) > 15, ("sheets with no case, or cases with no sheet", drawn ^ tested)
print("ok   nothing in the app opens a house confirm, and APP-SHEETS has every sheet the app can present")
# N-CP-LOCAL's push carries the thread the app's own ChargePoint alerts carry: every place that makes an alert is known.
makers = {f: t.count("UNMutableNotificationContent()") for f, t in swift.items() if "UNMutableNotificationContent()" in t}
assert makers == {"Shared/CpNotify.swift": 1, "Shared/HouseNotify.swift": 3}, ("a new place makes alerts: does its tap open what it's about?", makers)
assert "content.threadIdentifier = CpBrainPushAlerts.thread" in swift["Shared/CpNotify.swift"], "a phone-made ChargePoint alert has no thread: its tap opens nothing"
thread = re.search(r'static let thread = "(\w+)"', "".join(t for t in swift.values() if "enum CpBrainPushAlerts" in t)).group(1)
pushes = {r: t["steps"][0]["push"]["aps"].get("thread-id") for r, t, _ in cases.APP_EXTRA if r.startswith("N-")}
assert pushes == {"N-CP-BRAIN": thread, "N-CP-LOCAL": thread, "N-SAFETY": None}, pushes
print("ok   every ChargePoint alert the phone makes has the thread its tap needs, and the test pushes carry it")
# W-LIGHTS-TILE-PENDING: the second tap is inside the pending time, and the house confirms only after it.
ttl = float(re.search(r"lightPendingTTL: TimeInterval = (\d+)", swift["HearthKit/Sources/HearthKit/LightsPending.swift"]).group(1))
light = next(w for w in cases.WIDGET_STATES if w[0] == "lights-pending")
assert light[5][0][1]["steps"][-1]["within"] < ttl < light[4]["confirmAfter"], "the second tap isn't on a pending light"
print("ok   the pending light: tapped again within its pending time, confirmed after it")
# Review of d140f8d2: where the evidence rules (tested in testSelfEvidence) are used.
def fun(name): b = eng[eng.index(f"func {name}("):]; return b[:b.index("\n    }\n")]
for f in ("judge", "judgeLock", "judgeApp", "judgeOverdue"):   # every verdict that can pass a tap: one rule, after the last read of the log
    b = fun(f)
    assert b.count("sealed = verdictFault(gid: gid, row: row, target: target, outcome: outcome, expect: expect,") == b.count("verdictFault(") == 1 and "Self.sealFault(" not in b, f
    assert b.index("last = provenLog(since: seq)") < b.index("verdictFault(") < b.index("if sealed != nil { pass = false }") < b.rindex("record(gid:"), f
    assert "facts: facts(tapped: " in b[b.rindex("record(gid:"):] and "log: last," in b[b.rindex("record(gid:"):], (f, "the record can't judge its passes again")
    assert "pass = true" not in b[b.index("verdictFault("):] and "pass = " not in b[b.index("if sealed != nil { pass = false }") + 34:].replace("pass: pass", ""), f
b = fun("verdictFault"); assert all(x in b for x in ("return setupFault ??", "?? Self.crashFault(", "?? Self.sealFault(", "?? Self.undeclared(", "judgedTap = JudgedTap("))
judges = [n for n in re.findall(r"func (\w+)\(", eng) if n.startswith("judge")]
assert sorted(judges) == ["judge", "judgeApp", "judgeLock", "judgeOverdue"], judges
passes = re.findall(r"record\(gid: gid, row: ([^,]+), [^\n]*pass: true", eng)
assert passes == ['"DISCOVERY"', '"DISCOVERY"', '"PROBE"'], passes   # no other result can pass without a judge
assert eng.count("Self.setupSend(") == 1 and eng.count("mark(since: ") == 7 and "caseSeq = seq; setupFault = nil" in fun("runCase") and "caseSeq = seq; setupFault = nil" in fun("runApp")
print("ok   evidence: the four judges, and only they, pass a tap, each by the one rule for what it may send")
# Each case starts where the last read of the log ended (review of 7f18434f, C): stubSeq() alone is only for a
# method's first case, an alarm reset and the probes, which judge nothing.
starts = {n: fun(n).count("caseStart()") for n in ("runCase", "discover", "runLiveActivity", "runApp", "runDeepLinks", "finish")}
assert starts == {"runCase": 1, "discover": 3, "runLiveActivity": 2, "runApp": 1, "runDeepLinks": 1, "finish": 1}, starts
names = [(m.start(), m.group(1)) for m in re.finditer(r"\n    (?:private |static )*func (\w+)", eng)]
readers = {[n for at, n in names if at < m.start()][-1] for m in re.finditer(r"stubSeq\(\)", eng)}
assert readers == {"stubSeq", "quietLog", "seedStage", "caseStart", "sentWhile", "runProbe", "runWidget", "mark", "resetAlarm"}, (readers, "a case that starts at a new read of the log")
b = fun("caseStart"); assert b.count("stubLog(since: tap.seq)") == 1 and "return now.readable ? now.end : stubSeq()" in b and "record(gid: tap.gid, row: tap.row" in b
v = fun("verdictFault"); assert v.index("Self.undeclared(") < v.index("?? last.unproven"), "a wrong command could be taken for a case that wasn't judged"
assert fun("provenLog").index('stubPost("/_stub/probe"') < fun("provenLog").index("/_stub/log?since="), "the log is read before the probe"
assert fun("finish").index("caseStart()") < fun("finish").index("TAPMATRIX-END")
print("ok   evidence: every case starts exactly where the last read of the log ended; what falls between is the last tap's")
# The group's own widget (D, G) and every Lock Screen key (F).
assert "widgetIdentity = group[" in fun("runWidget") and "Self.pick(" in fun("widget") and "widgetFault = " in fun("widget")
seeds = {g["id"]: g for g in groups}
for g in groups:
    if g["surface"] != "widget": continue
    assert g.get("identity") if g["id"].startswith("w:") or "near" in g else g.get("tellApart"), (g["id"], "nothing tells it from another widget")
assert seeds["w:Batteries"]["identity"] == ["^Batteries$", "^Check again$"] and "^Sign in$" in seeds["w:Lights:ha-401"]["identity"] and "^Sign in$" in seeds["w:Home Alarm:ha-401"]["identity"]
assert all(g["seed"]["marker"] != "Home Alarm" for g in groups if g["surface"] == "widget"), "no card draws 'Home Alarm'"
for sid, keys in cases.LA_STAGE_KEYS.items():
    assert [k["label"] for k in seeds["la:" + sid]["gated"]] == keys, sid
    for key in seeds["la:" + sid]["gated"]: assert any(c["row"] == key["row"] and c["target"].get("label") == key["label"] for c in seeds["la:" + sid]["cases"]), (sid, key)
assert [c["row"] for c in seeds["la:08-offer-snoozes-unknown"]["cases"]] == ["LA-08-SECOND", "LA-04-ACCEPT", "LA-07-LEAVE"]
try: cases.lock_keys("la:x", ["Accept now", "Leave"], [("R", k("Leave"), {})]); raise AssertionError("an untapped key")
except SystemExit: pass
for w in cases.STAMPED: assert [key for key in seeds["w:" + w]["gated"] if key["row"] == "W-ALL-STAMP" and key["texts"] == ["Checked", "Checking"]], w
assert len(cases.STAMPED) == 8
# After its step expired, every key the stage draws is tapped and expects exactly what the live stage's does (LA-X-STALE).
live = {c["target"]["label"]: c["expect"] for c in seeds["la:04-offer"]["cases"] if c["target"].get("kind") == "key"}
stale = {}
for c in seeds["la:04-offer:stale"]["cases"]:
    steps = c["target"]["steps"]
    assert c["row"] == "LA-X-STALE" and steps[:4] == [{"tap": "Accept now"}, {"wait": 1.6}, {"expectDrawn": [cases.ACCEPT_STEP["all"][0], "Not yet"]}, {"wait": 40}], c
    if len(steps) > 4: assert len(steps) == 5; stale[steps[4]["tap"]] = c["expect"]
assert stale == {k_: live[k_] for k_ in cases.LA_STAGE_KEYS["04-offer"]} and len(stale) == 2, stale
print("ok   LA-X-STALE: after its step expired, each key acts as on the live stage")
# A key's word tapped again is the step's answer, so the step must be seen first (LA-17-LEAVE, 2026-12-22): on the Lock
# Screen by the case itself, elsewhere by the engine. Only an early tap can't wait: "Tap again" then proves the step.
def unseen(steps):
    """The taps of a word already tapped, with no step seen drawn since the tap before."""
    tapped, seen, out = set(), False, []
    for i, s in enumerate(steps):
        if "Not yet" in s.get("expectDrawn", []): seen = True
        if "tap" in s:
            if s["tap"] in tapped and not seen: out.append(i)
            tapped.add(s["tap"]); seen = False
    return out
again = 0
for gid, g in seeds.items():
    if not gid.startswith("la:"): continue
    for c in g["cases"]:
        steps = c["target"].get("steps") or []
        early = c["row"] in ("LA-11-EARLY", "LA-12-ACCEPT", "LA-12-NOTYET")
        assert unseen(steps) == ([2] if early else []), (gid, c["row"], steps)
        if early: assert steps[1] == {"wait": 0.3} and (c["expect"]["outcome"] == "early" if len(steps) == 3 else steps[3] == {"wait": 1.6} and "Tap again" in steps[4]["expectDrawn"]), c
        again += len([s for s in steps if "tap" in s]) > len({s["tap"] for s in steps if "tap" in s})
assert again == 41, again
tap, wait, seen_ = {"tap": "Leave"}, {"wait": 1.6}, {"expectDrawn": ["Tap Leave again", "Not yet"]}
assert unseen([tap, wait, tap]) == [2] and unseen([tap, seen_, tap, wait, tap]) == [4] and unseen([tap, wait, seen_, tap]) == []
# An engine skips a step it doesn't know, in silence: every step type must be one that its surface's own engine reads.
import re
engine = open("HearthTapMatrixTests/TapMatrixEngine.swift", encoding="utf-8").read()
def reads(name):
    body = engine[engine.index(f"    private func {name}("):]; body = body[:body.index("\n    }\n")]
    return set(re.findall(r'step\["(\w+)"\]', body))
lock, other = reads("runLiveActivity"), reads("perform")
assert lock == {"tap", "wait", "mark", "expectDrawn", "tapWorking"} and "waitDrawn" in other and "expectDrawn" not in other, (lock, other)
for gid, g in seeds.items():
    for c in g["cases"]:
        steps = c["target"].get("steps") or []
        for i, s in enumerate(steps):
            if "within" in s: assert g["surface"] != "cp-lock" and set(s) in ({"tap", "within"}, {"tapPending", "within"}) and i, ("within limits a tap after another", gid, c["row"]); s = {k: v for k, v in s.items() if k != "within"}
            kind = set(s) - {"sent"} - ({"above"} if "tapText" in s and g["surface"] == "cp-widget" else set()) - ({"atRest"} if "tapText" in s and g["surface"] == "widget" else set()) - ({"service", "refusal"} if "tapHeld" in s else set())   # each beside the step it qualifies
            assert kind <= (lock if g["surface"] == "cp-lock" else other) and len(kind) == 1, (gid, c["row"], s)
            if "expectDrawn" in s: assert i and "wait" in steps[i - 1], ("expectDrawn looks for 3 s only: wait first", gid, c["row"])
assert "if flowTaps.contains(label), !Self.stepButtonWords.contains(label), !waitStepOpen(in: frame) {" in open("HearthTapMatrixTests/TapMatrixEngine.swift").read()
print("ok   a key's word is tapped again only once its step is seen drawn (the early taps: then 'Tap again')")
# The Lock Screen's words are the drawn ones, from the app's own source (testLiveActivity12, 2026-12-22: it looked for the spoken one).
def source(path): return open(path, encoding="utf-8").read()
import json, re
drawn_open = re.search(r'cpOpenAppKeyLabel = "([^"]+)"', source("HearthCore/Sources/HearthCore/ChargePointView.swift")).group(1)
body = source("HearthKit/Sources/HearthKit/CpCard/CpCardModel.swift")
body = body[body.index("func cpCardKeyTitle"):]; titles = set(re.findall(r'"([A-Z][^"]*)"', body[:body.index("default: nil")])) | {drawn_open}
for sid, keys in cases.LA_STAGE_KEYS.items(): assert set(keys) <= titles, (sid, set(keys) - titles)
assert sum(drawn_open in keys for keys in cases.LA_STAGE_KEYS.values()) == 9
for gid, g in seeds.items():
    if gid.startswith("la:"): assert cases.OPEN not in json.dumps(g), gid
# No answer: at the app's own time, never before; and what was sent by then is one command.
window = int(re.search(r"resultWindow: TimeInterval = (\d+)\n", source("HearthKit/Sources/HearthKit/CpBrainCommand.swift")).group(1))
extra = int(re.search(r"pendingFor: TimeInterval = CpBrainCommandRun.resultWindow \+ (\d+)\n", source("HearthKit/Sources/HearthKit/CpBrainCommandFeedback.swift")).group(1))
assert cases.NO_ANSWER_AFTER == window + extra
for gid, word in (("la:04-offer:lost", "expectDrawn"), ("cpw:04-offer:lost", "waitDrawn")):
    late = seeds[gid]["cases"]
    assert len(late) == 2 and seeds[gid]["seed"]["commandMode"] == "lost", gid
    for c in late:
        steps = c["target"]["steps"]; i = steps.index({"wait": 30})
        said = [[s[word]] if isinstance(s[word], str) else s[word] for s in (steps[i + 1], steps[i + 3])]
        assert said[0] == ["Accepting" if gid.startswith("la:") else "Accepting…"] and said[1][0].startswith("No answer yet") and steps[i + 2] == {"wait": window + extra + 3 - 30}, c
        assert steps[i + 4] == {"mark": True, "sent": ["accept"]} and c["expect"].get("count", 1) == 1, c
mapping = source("HearthKit/Sources/HearthKit/CpCard/CpCardMapping.swift")
assert "if let working = cpLiveWorkingLabel(c) {" in mapping and "} else if let failed = cpLiveFailedButtons(c) {" in mapping   # one or the other
assert [c["row"] for c in seeds["cpw:04-offer:hang"]["cases"]] == ["CPW-13-WORKING"] and seeds["cpw:04-offer:hang"]["seed"]["commandMode"] == "hang"
print("ok   the Lock Screen is read by its drawn words; no answer is judged at the app's own time, after 'Accepting…' at 30 s")
# The stub's command modes, over HTTP as the phone sees them.
import importlib.util, os, tempfile, threading, urllib.request
os.environ["STUB_DELAY"] = "0"
spec = importlib.util.spec_from_file_location("stub_server", "scripts/tap-matrix/stub_server.py"); stub = importlib.util.module_from_spec(spec); spec.loader.exec_module(stub)
with tempfile.TemporaryDirectory() as d:
    os.mkdir(d + "/stages"); open(d + "/stages/s.json", "w").write('{"now": "2026-12-22T00:00:00Z"}'); stub.DATA["dir"] = d
    server = stub.StubServer(("127.0.0.1", 0), stub.Handler); threading.Thread(target=server.serve_forever, daemon=True).start()
    def call(path, body=None):
        req = urllib.request.Request(f"http://127.0.0.1:{server.server_port}{path}", data=None if body is None else json.dumps(body).encode())
        with urllib.request.urlopen(req, timeout=10) as r: return r.status, json.load(r)
    phone = "/api/hearth_brain/sandbox/phone/"
    def sent(): return [e["body"]["command"] for e in call("/_stub/log?since=0")[1]["entries"] if e.get("method") == "POST" and e["path"].endswith("/phone/command")]
    def accept(rid): assert call(phone + "command", {"command": "accept", "requestId": rid}) == (202, {"requestId": rid})
    def rows(): return [(r["id"], r["outcome"]) for r in call(phone + "snapshot")[1]["requests"]]
    call("/_stub/stage", {"id": "s", "commandMode": "lost"}); assert stub.STATE["commandMode"] == "lost"; accept("a"); accept("a")
    assert rows() == [] and sent() == ["accept", "accept"], sent()
    accept("b"); assert rows() == [] and sent() == ["accept"] * 3 + ["accept (a new request id)"], sent()
    assert [e["sameRequest"] for e in stub.LOG if e.get("kind") == "lost" and "sameRequest" in e] == [True, True, False]
    call("/_stub/stage", {"id": "s", "commandMode": "lost"}); stub.LOG.clear(); accept("c"); assert sent() == ["accept"], "each case starts anew"
    call("/_stub/stage", {"id": "s", "commandMode": "hang"}); stub.LOG.clear(); accept("a"); accept("b")
    assert rows() == [("a", "running"), ("b", "running")] and sent() == ["accept", "accept"]
    # A switched entity reads as it was switched, everywhere the app reads it, until the next stage; nothing else changes.
    lights = [{"entity_id": "light.a", "state": "on", "since": "x"}, {"entity_id": "light.b", "state": "off", "since": "x"}]
    stub.DATA["ha"] = {"states": [{"entity_id": e, "state": v, "attributes": {}} for e, v in (("switch.c", "off"), ("light.a", "on"), ("light.b", "off"), ("lock.d", "unlocked"), ("switch.gone", "unavailable"))],
                       "templates": {"lights": json.dumps(lights)}}
    def state(e): return call("/api/states/" + e)[1]["state"]
    def card(): return {l["entity_id"]: l["state"] for l in call("/api/template", {"template": "{{ states.light }}"})[1]}
    call("/_stub/stage", {"id": "s"})
    call("/api/services/switch/turn_on", {"entity_id": "switch.c"}); call("/api/services/light/turn_off", {"entity_id": ["light.a"]})
    call("/api/services/lock/lock", {"entity_id": "lock.d"}); call("/api/services/switch/turn_on", {"entity_id": "switch.gone"}); call("/api/services/switch/turn_on", {"entity_id": "light.b"})
    assert (state("switch.c"), state("light.a"), state("light.b"), state("lock.d"), state("switch.gone")) == ("on", "off", "off", "unlocked", "unavailable")
    assert card() == {"light.a": "off", "light.b": "off"}, card()
    call("/api/services/switch/toggle", {"entity_id": "switch.c"}); assert state("switch.c") == "off"
    call("/_stub/stage", {"id": "s"}); assert (state("light.a"), card()["light.a"]) == ("on", "on"), "the next stage puts the house back"
    # Confirmed later (the pending light): accepted at once, read as it was until then, and never into a later stage.
    call("/_stub/stage", {"id": "s", "confirmAfter": 0.5}); call("/api/services/light/turn_off", {"entity_id": "light.a"})
    assert (state("light.a"), card()["light.a"]) == ("on", "on"), "confirmed at once"
    time.sleep(0.9); assert (state("light.a"), card()["light.a"]) == ("off", "off"), "never confirmed"
    call("/_stub/stage", {"id": "s", "confirmAfter": 0.5}); call("/api/services/light/turn_off", {"entity_id": "light.a"}); call("/_stub/stage", {"id": "s"})
    time.sleep(0.9); assert state("light.a") == "on", "an earlier stage's tap changed this one"
    call("/api/services/light/turn_off", {"entity_id": "light.a"}); assert state("light.a") == "off", "the delay outlived its stage"
    # A delay the stub can't keep is refused: turned into "at once" it made a light that should never answer answer at once.
    for g in json.load(open("docs/tap-matrix/cases.json"))["groups"]:
        if (wait := g["seed"].get("confirmAfter")) is not None:
            assert call("/_stub/stage", {"id": "s", "confirmAfter": wait})[0] == 200 and stub.STATE["confirmAfter"] == wait, (g["id"], wait)
    for wait in (-1, 0, "5", True, stub.LONGEST_CONFIRM + 1):
        try: call("/_stub/stage", {"id": "s", "confirmAfter": wait}); raise AssertionError(f"accepted a delay of {wait!r}")
        except urllib.error.HTTPError as e: assert e.code == 400, wait
    call("/_stub/stage", {"id": "s"}); assert stub.STATE["confirmAfter"] == 0
    # slow: it runs, then goes through; "after": the brain is then in that stage, once the command it names is done, and only then.
    def now_stage(): return call(phone + "snapshot")[1].get("which")
    def until(ok):
        for _ in range(100):
            if ok(): return True
            time.sleep(0.05)
    open(d + "/stages/t.json", "w").write('{"now": "2026-12-22T00:00:00Z", "which": "t"}')
    stub.SLOW = 2; call("/_stub/stage", {"id": "s", "commandMode": "slow", "after": {"accept": "t"}}); accept("a")
    assert rows() == [("a", "running")] and now_stage() is None, "a slow command wasn't still running at once: a very busy Mac, or it went through early"
    assert until(lambda: rows() == [("a", "finished")]) and now_stage() == "t"
    call("/_stub/stage", {"id": "s", "after": {"leave": "t"}}); accept("a"); assert until(lambda: rows() == [("a", "finished")]) and now_stage() is None
    call("/_stub/stage", {"id": "s", "commandMode": "fail", "after": {"accept": "t"}}); accept("a"); assert until(lambda: rows() == [("a", "failed")]) and now_stage() is None
    call("/_stub/stage", {"id": "s", "commandMode": "slow", "after": {"accept": "t"}}); accept("a"); call("/_stub/stage", {"id": "s"}); time.sleep(2.5)
    assert rows() == [] and now_stage() is None and stub.STATE["after"] == {}, "a stage posted again takes nothing of the last one"
    server.shutdown(); server.server_close()
# One connection that says nothing keeps nobody out, and is never "nothing was sent": it is counted while it is open and logged when it ends.
import socket, ssl, subprocess, time
with tempfile.TemporaryDirectory() as d:
    subprocess.run(["bash", "scripts/tap-matrix/mkcert.sh", d], check=True, stdout=subprocess.DEVNULL)
    trust = ssl.create_default_context(cafile=d + "/ca.pem"); own = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); own.load_cert_chain(d + "/server.pem", d + "/server.key")
    stub.LOG.clear(); server = stub.StubServer(("127.0.0.1", 0), stub.Handler, tls=own); threading.Thread(target=server.serve_forever, daemon=True).start()
    def ask(path, body=None):
        req = urllib.request.Request(f"https://127.0.0.1:{server.server_port}{path}", data=None if body is None else json.dumps(body).encode())
        with urllib.request.urlopen(req, timeout=5, context=trust) as r: return json.load(r)
    def kinds(): a = ask("/_stub/log?since=0"); return [e["kind"] for e in a["entries"]], a["waiting"]
    def soon(want):
        end = time.time() + 5
        while kinds() != want and time.time() < end: time.sleep(0.05)
        assert kinds() == want, (kinds(), want)
    assert kinds() == ([], 0), "a question about the log counted itself"
    before_tls = socket.create_connection(("127.0.0.1", server.server_port)); soon(([], 1))
    after_tls = trust.wrap_socket(socket.create_connection(("127.0.0.1", server.server_port)), server_hostname="127.0.0.1"); soon(([], 2))
    ask("/api/services/lock/lock", {"entity_id": "lock.d"}); ask("/_stub/probe", {"id": "p"}); soon((["request", "probe"], 2))
    before_tls.close(); soon((["request", "probe", "noRequest"], 1)); after_tls.close(); soon((["request", "probe", "noRequest", "noRequest"], 0))
    stub.SILENT_S = 0.3; quiet = socket.create_connection(("127.0.0.1", server.server_port)); soon((["request", "probe"] + ["noRequest"] * 3, 0)); quiet.close()
    server.shutdown(); server.server_close()
# One connection that says nothing keeps nobody out, and is never "nothing was sent": it is counted while it is open and logged when it ends.
import socket, ssl, subprocess, time
with tempfile.TemporaryDirectory() as d:
    subprocess.run(["bash", "scripts/tap-matrix/mkcert.sh", d], check=True, stdout=subprocess.DEVNULL)
    trust = ssl.create_default_context(cafile=d + "/ca.pem"); own = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); own.load_cert_chain(d + "/server.pem", d + "/server.key")
    stub.LOG.clear(); server = stub.StubServer(("127.0.0.1", 0), stub.Handler, tls=own); threading.Thread(target=server.serve_forever, daemon=True).start()
    def ask(path, body=None):
        req = urllib.request.Request(f"https://127.0.0.1:{server.server_port}{path}", data=None if body is None else json.dumps(body).encode())
        with urllib.request.urlopen(req, timeout=5, context=trust) as r: return json.load(r)
    def kinds(): a = ask("/_stub/log?since=0"); return [e["kind"] for e in a["entries"]], a["waiting"]
    def soon(want):
        end = time.time() + 5
        while kinds() != want and time.time() < end: time.sleep(0.05)
        assert kinds() == want, (kinds(), want)
    assert kinds() == ([], 0), "a question about the log counted itself"
    before_tls = socket.create_connection(("127.0.0.1", server.server_port)); soon(([], 1))
    after_tls = trust.wrap_socket(socket.create_connection(("127.0.0.1", server.server_port)), server_hostname="127.0.0.1"); soon(([], 2))
    ask("/api/services/lock/lock", {"entity_id": "lock.d"}); ask("/_stub/probe", {"id": "p"}); soon((["request", "probe"], 2))
    before_tls.close(); soon((["request", "probe", "noRequest"], 1)); after_tls.close(); soon((["request", "probe", "noRequest", "noRequest"], 0))
    stub.SILENT_S = 0.3; quiet = socket.create_connection(("127.0.0.1", server.server_port)); soon((["request", "probe"] + ["noRequest"] * 3, 0)); quiet.close()
    server.shutdown(); server.server_close()
twins = seeds["w:Home Alarm:ha-401"]["cases"]
assert [(c["row"], c["target"]["label"], c["target"]["nth"], c["expect"]["screen"]) for c in twins] == [("W-ALL-SETUP", "Sign in", n, "reconnect") for n in (0, 1)]
assert 50 < window + extra and "SLOW = 50.0\n" in source("scripts/tap-matrix/stub_server.py"), "slow ends before the phone gives up"
print("ok   the stub's slow command goes through, and leaves the brain where the case says, once")
# Every command of the card and the Beacon has its working, failed and unanswered cases, on the row of the answer it repeats.
answers = {}
for gid, g in seeds.items():
    if not gid.startswith(("cpw:", "cpb:")) or gid.count(":") != 1: continue
    for c in g["cases"]:
        if c["expect"]["outcome"] == "sends" and c["target"]["kind"] == "flow": answers.setdefault((gid[:3], c["expect"]["command"]), set()).add(c["row"])
assert {k[1] for k in answers if k[0] == "cpw"} == {"accept", "snooze", "leave", "unsnooze", "stop", "done"}
assert {k[1] for k in answers if k[0] == "cpb"} == {"join", "joinAuto", "autoOff", "autoOn"}
modes = {}
for gid, g in seeds.items():
    mode = g["seed"].get("commandMode")
    if gid.startswith(("cpw:", "cpb:")) and mode: modes.setdefault((gid[:3], gid.split(":")[3] if gid.count(":") == 3 else "accept"), {})[mode] = g["cases"]
assert set(modes) == set(answers), set(modes) ^ set(answers)
for (surface, command), by in modes.items():
    assert set(by) == ({"fail", "lost", "hang"} if command == "accept" else {"fail", "lost", "slow"}), (surface, command)
    for mode, cs in by.items():
        for c in cs:
            names = [n for s in c["target"]["steps"] for n in s.get("sent", [])]
            assert names in ([command], []) and (names or c["expect"].get("count") == 2), (surface, command, mode)
            if c["expect"]["outcome"] == "sends":
                assert c["expect"]["command"] == command and (surface == "cpb" or command == "accept" or c["row"] in answers[surface, command]), (command, c["row"])
print("ok   every ChargePoint widget command: working, failed and unanswered, each sent once")
# B-zero (ruling c): its yes-answer is never tapped.
zero = [s.get("tap") for c in seeds["cpb:B-zero"]["cases"] for s in c["target"].get("steps", [])]
assert "Join & start auto" not in zero and "Join" not in zero and zero.count("Cancel") == 2, zero
print("ok   the stub switches what it's told to switch, and only that, until the next stage")
print("ok   a delayed confirmation comes after its time, and never into a later stage")
print("ok   the stub's lost command: accepted, no row, and a retry under a new id is a send no case declares")
print("ok   review of 7f18434f: each widget by its own identity; every Lock Screen key and every stamp is required")
# The send rule, on the examples the harness's self-test judges too, and against the real cases.
for e in symptoms.SEND_EXAMPLES:
    assert (symptoms.send_problem(e["expect"], symptoms.log_facts(e["log"])) is None) is e["ok"], e["name"]
lapsed = next(c for c in seeds["la:X-lapsed"]["cases"] if c["row"] == "LA-X-LAPSED-SIGNIN")
signin = dict(group="la:X-lapsed", case=lapsed["id"], row=lapsed["row"], target="key Sign in", outcome="opensUrl")
assert symptoms.pass_problem(groups, dict(signin, facts=symptoms.log_facts(["open hearth://brain-page"]))) is None
assert "leave" in symptoms.pass_problem(groups, dict(signin, facts=symptoms.log_facts(["open hearth://brain-page", "leave"])))
for case in ("la:X-lapsed#99", None): assert symptoms.pass_problem(groups, dict(signin, case=case, facts=symptoms.log_facts([])))
heat = dict(group="w:Thermostat", row="W-THERMO-STEP", target="button Raise heat setpoint, now 68° (1 of 2)", outcome="sends")
assert symptoms.pass_problem(groups, dict(heat, facts=symptoms.log_facts(["climate.set_temperature"]))) is None and symptoms.pass_problem(groups, dict(heat, facts=symptoms.log_facts(["lock.unlock"])))
print(f"ok   sends: {len(symptoms.SEND_EXAMPLES)} taps judged by what they sent and opened; Sign in that leaves is refused")
rc, ra = fun("runCase"), fun("resetAlarm")   # every case that got as far as its base clears its command, judged or not, and what comes meanwhile is seen
assert rc.index("guard ensureBase(") < rc.index("defer { if let since = resetSeq { resetAlarm(") < rc.index("settle(frame())") < rc.index("guard perform("), "a case that isn't judged leaves its command on the card"
assert ra.index("launch([") < ra.index("reseed()") < ra.index("let after = stubLog(since: since)") < ra.index("Self.sentInReset(") < ra.index("resetSeq = after.readable ? after.end : stubSeq()") < ra.index("if let late { record(") and "pass: false, detail: late)" in ra, "a command during the reset is lost"
assert "guard log.readable else" in fun("resetAlarm") and "stubGet" not in fun("judge") + fun("judgeApp") + fun("judgeLock")
print("ok   evidence: every judge reads the log through the one reader that knows an unread log")
assert fun("run").index("loadApps()") < fun("run").index("runGroup(") and "for (id, app) in installed where app.state == .runningForeground { return id }" in fun("frontmost")
print("ok   evidence: every installed app is named when it is in front")
assert eng.count("Render.launch(") == 1 and "launches += 1" in fun("launch"), "an app launch isn't counted"
print("ok   evidence: every app launch goes through the one counter")
# XCUITest ends the method when it can't tell whether an element takes a tap (run O: the text "shut", a button scrolled off
# screen), so that is asked in one place, after what can be told beforehand, and never of a text.
code = [l.split("//")[0] for l in eng.splitlines()]
assert [l.strip() for l in code if "isHittable" in l] == ["return (f, el.isHittable)"], "an element is asked whether it takes a tap outside liveRead"
read = eng[eng.index("static func liveRead("):]; read = read[:read.index("\n    }\n")]
assert read.index("el.snapshot()") < read.index("hasHitPoint(f, screen: screen) else { return (f, false) }") < read.index("el.isHittable")
assert "case .staticText, .image: return Item(label: n.label, isButton: false, frame: n.frame, hittable: false)" in eng
asked = [l for l in code if "liveRead(el" in l and "hittability:" in l and "func " not in l]
assert asked and all("hittability: isButton" in l or "hittability: false" in l or "Self.liveRead(el, hittability: hittability" in l for l in asked), asked
# Every key and text is read again just before its tap, and an app's key is tapped only once it holds still.
target = eng[eng.index("struct Target {"):]; target = target[:target.index("\n    }\n")]
assert target.index("tapFault(") < target.index("engine.tap("), "a target is tapped before it is read again"
app = eng[eng.index("private func perform("):]; app = app[:app.index("\n    }\n")]; assert app.count("tapAppKey(") == 4 and app.count("tapStill(") == 2 and "query.element" not in app
# An app key below the fold is scrolled to as a person does (run of 3ec9b22e: "Card style" at y 1124 was refused), a few times at most.
key = fun("tapAppKey"); assert "scrolls: Int = 6" in key and "scrolls: scrolls - 1, sought: key" in key and "if let sought, !Self.sameKey(found[key].match, sought)" in key and key.index("Self.scrollTo(") < key.index('"NOT TAPPABLE:')
# A text's tap is judged as a covered point: nothing but "nothing happens", nothing read, the whole card's picture.
assert 'if textTapped { judged["coveredPoint"] = true }' in fun("runCase") and "pictureBefore = cardPicture(frame)" in app
judge = fun("judge"); covered = judge[judge.index('if expect["coveredPoint"] as? Bool == true {'):]
assert "log.reads == 0 && differs == nil" in covered and 'case _ where expect["coveredPoint"] as? Bool == true && outcome != "noop":' in judge
# ...so a case whose judged tap is a text can expect nothing else: with any other result it could never pass (review of cc6f02bd).
def cannot_pass(all_groups):
    out = []
    for g in all_groups:
        for c in g["cases"]:
            steps = c["target"].get("steps") or []
            if steps and "tapText" in steps[-1] and c["expect"]["outcome"] != "noop": out.append((g["id"], c["row"], c["expect"]["outcome"]))
            assert not any("tapText" in s for s in steps[:-1]), (g["id"], c["row"], "a text tapped on the way to another tap")
            if c["expect"].get("moving"): assert c["expect"]["outcome"] == "noop" and set(c["expect"]["moving"]) == {"ring", "line"} and "tapText" in steps[-1] and any("sent" in s for s in steps), (g["id"], c["row"])
    return out
assert not cannot_pass(groups), cannot_pass(groups)
for o in ("busy", "opensApp", "sends"): assert cannot_pass([{"id": "g", "cases": [{"row": "R", "target": {"steps": [{"tapText": "x"}]}, "expect": {"outcome": o}}]}]), o
assert "liveTextLabels(in: frame()).contains(word)" in covered and "changed && workingText == nil" in judge
# What moves in each working case, and where the app draws it: its own rings, sizes and words.
moving = {(g["id"], c["row"]): c["expect"]["moving"] for g in groups for c in g["cases"] if c["expect"].get("moving")}
assert moving == {("ws:alarm-working", "W-ALL-WORKING"): {"ring": False, "line": []}, ("cpw:04-offer:hang", "CPW-13-WORKING"): {"ring": True, "line": []},
                  ("ws:lock-held", "W-ALL-WORKING"): {"ring": True, "line": ["Locking front door…", "Waiting for the lock…"]},
                  **{(f"cpw:{sid}:slow:{command}", "CPW-ALL-WORKING"): {"ring": True, "line": []} for sid, _, _, command, *_ in cases.CPW_COMMANDS}}, moving
key, alarm, row = source("Shared/Panels/BeaconPanelKey.swift"), source("Shared/AlarmBeaconView.swift"), source("Shared/AlarmCompactDoorRow.swift")
assert "ringSize: CGFloat = 13\n" in key and "keyIconGap: CGFloat = 5\n" in source("Shared/Panels/PanelMetrics.swift") and all("ringGap: CGFloat = 5\n" in f for f in (alarm, row))
assert "var size: CGFloat = 13\n" in source("Shared/WidgetProgressViews.swift") and "size: layout.buttonTextSize)" in row and "buttonTextSize = 12.0\n" in source("HearthKit/Sources/HearthKit/AlarmDoorRowsLayout.swift")
assert "static let ringGap: CGFloat = 5, ringSize: CGFloat = 13\n" in eng
label = alarm[alarm.index("private func actionLabel("):]; assert "ring" not in label[:label.index("\n    }\n")], "the arm keys draw a ring now"
assert "icon: armIcon(action)" in label[:label.index("\n    }\n")], "the arm keys lost the icon that stands where a ring would"
steps_ = source("HearthKit/Sources/HearthKit/WidgetProgress.swift")
assert 'case .lock: "Locking \\(name.lowercased())…"' in steps_ and 'case .lock, .unlock: "Waiting for the lock…"' in steps_
print("ok   every tapped text expects nothing to happen: the one result the engine can pass there")
# An open step is watched until 3 s after the tap (review of a03c60a3): a redraw shows ~2 s late.
assert app.count("readOpenStep(frame)") == 2 and "Self.watchOpenStep(" in fun("readOpenStep") and "static let stepWatch: TimeInterval = 3\n" in eng and "guard watched >= stepWatch else {" in eng
texts = [c["target"]["steps"] for c in seeds["cpb:B-idle"]["cases"] if c["row"] == "CPB-STEP-TEXT"]
assert [[next(iter(x)) for x in t] for t in texts] == [["tap", "stepOpen", "tapText"]] * 3 + [["tap", "stepOpen", "tapPoint"]] * 2, texts
assert all(t[1]["stepOpen"] == ["Join the waitlist?", "Cancel"] for t in texts)
point = app[app.index('step["tapPoint"]'):]; assert point.index("guard openStep != nil") < point.index("liveElement(at: p") < point.index("textTapped = true") < point.index("tap(p)")
assert "Self.isQuiet(front: front, log) && log.reads == 0 && fault == nil" in judge[judge.index("if let open = openStep {"):]
assert "guard scope != nil else { return [] }" in fun("countdownFrames"), "the island leaves something out of its picture"
print("ok   the engine asks only a key whether it takes a tap, reads it again before the tap, and judges a text as a covered point")
# Placing on a full page: only the widget menu's own "Edit Home Screen", by its label; and what was placed is proven Hearth's, with nothing sent.
menu = fun("editFromWidgetMenu")
assert menu.count(".tap()") == 1 and 'springboard.buttons["Edit Home Screen"].tap()' in menu and menu.index("guard isWidgetMenu(") < menu.index("NSLog(") < menu.index(".tap()")
for runner in ("runCard", "runWidget", "runPlaceholder"): assert "sentWhile" in fun(runner) and "notHearths" in fun(runner), runner
print("ok   a widget placed on a full page: from the widget's menu only, proven Hearth's, nothing sent while placing")
# QA-177: the near-key rows (intent table 6e).
groups = cases.cases(); near = [g for g in groups if g["id"].startswith("near:")]; rules = [(g, r) for g in near for r in g.get("near", [])]
nearRows = {r for r in table if r.startswith("W-NEAR-")}
assert nearRows and {r["row"] for g, r in rules if not g.get("proofOnly")} | {c["row"] for g in near if not g.get("proofOnly") for c in g["cases"]} == nearRows, "a W-NEAR row has no tap in a full run"
flags = {r["id"]: r["flag"] for r in json.load(open(docs + "intent-table.json"))["rows"]}
assert not any("MISMATCH" in flags[r] for r in nearRows), "a W-NEAR row flagged MISMATCH would fail the record when it passes"
print("ok   QA-177: every W-NEAR row is tapped in a full run")
scopes = {k: v for k, v in json.load(open(docs + "scopes.json")).items() if not k.startswith("_")}   # none since ios-train-1 (#329)
assert not {g["id"] for g in near} & {i for sc in scopes.values() for i in sc.get("groups", [])}
print("ok   QA-177: no W-NEAR group is in a scope")
runsh = open(sys.argv[1] + "/run.sh").read()
pick = re.search(r"python3 -I -c '\n(import json,sys\nd=json.load.*?)' docs/tap-matrix/cases.json", runsh, re.S) or re.search(r"-c '((?:(?!').)*proofOnly(?:(?!').)*)' docs/tap-matrix/cases.json", runsh, re.S)
def picked(only="", scope=""):
    return subprocess.run([sys.executable, "-I", "-c", pick.group(1), docs + "cases.json", only, scope, docs + "scopes.json"], capture_output=True, text=True, check=True).stdout.split()
proof = {g["method"] for g in near if g.get("proofOnly")}; standing = {g["method"] for g in near} - proof
assert proof and standing <= set(picked()) and not proof & set(picked())
for sc in scopes: assert not (proof | standing) & set(picked(scope=sc)), sc
one = sorted(proof)[0]; assert picked(only=one) == [one]
print("ok   QA-177: run.sh leaves the proof's repeats out of a full run and all of them out of any scope; --only runs one")
for g, r in rules:
    o = r["expect"]
    if r.get("unusable"): assert r["mode"] == "edges" and r["row"] == "W-ALL-DISABLED" and r["centre"] and len(r["sides"]) == 4 and o == {"outcome": "noop", "noReads": True}, g["id"]
    elif r["mode"] == "edges": assert o["outcome"] == "sends" and o["service"], g["id"]
    elif r["row"] == "W-NEAR-THERMO-S": assert o == {"outcome": "opensApp", "screen": "thermostat"}, g["id"]
    else: assert o == dict({"outcome": "noop", "noReads": True}, **({"quietFor": 35} if g["id"].endswith(":Idle") else {})), (g["id"], o)
print("ok   QA-177: a tap beside a key never expects a command; only a tap inside a key does")
# Every widget and size has a card with its stamp and texts tapped, and every key of it that sends is swept.
sizes = {(g["seed"]["gallery"], g["seed"]["family"]) for g in groups if g["surface"] == "widget" and not g["id"].startswith("near:")}
tapped = {(g["seed"]["gallery"], g["seed"]["family"]) for g, r in rules if g["surface"] == "widget" and not g.get("proofOnly")}
large = {(w, "large") for w in ("Lights", "Favourites", "Activity")}   # the rest of the matrix taps no large card
assert sizes | large == tapped, (sizes | large) ^ tapped
print("ok   QA-177: every widget and size, the three large ones too, is tapped beside its keys")
for g in near:   # a method has 12 launches: 1 or 2 to seed, 2 per alarm command, 3 kept in reserve
    sends = sum(len(r["sides"]) + r["centre"] + r.get("reported", False) for r in g.get("near", []) if r["mode"] == "edges")
    if cases.NEAR.get(g["id"].split(":")[1], {}).get("safety"): assert 1 + 2 * max(sends - 1, 0) + 3 <= 12, (g["id"], sends)
    if re.search("Sweep(Above|Below|Left|Right)$", g["id"]): assert len(g["near"]) == 1 and len(g["near"][0]["sides"]) == 1, g["id"]
print("ok   QA-177: each method's commands fit its launches, also where every sweep point sends")
# The keys that take taps around their drawing: planned by the app's own functions, which count with the app's own numbers.
kit = sys.argv[1] + "/../../HearthKit/Sources/HearthKit/"; tests = sys.argv[1] + "/../../HearthTapMatrixTests/"
numbers = lambda path: dict(re.findall(r"public static let (\w+) = ([0-9.]+)$", open(path).read(), re.M))
app, copy = numbers(kit + "Panels/PanelLayout.swift"), numbers(tests + "PanelNumbers.swift")
assert len(copy) == 6 and all(app.get(k) == v for k, v in copy.items()), "PanelNumbers.swift differs from the app's PanelLayout"
yml = open(sys.argv[1] + "/../../project.yml").read()
assert all("      - path: HearthKit/Sources/HearthKit/" + f in yml for f in ("Panels/KeyTouchArea.swift", "AlarmDoorRowsLayout.swift")), "the areas aren't the app's"
grown = {r["keys"] for g, r in rules if r.get("reported")}
assert grown == {k for sid, st in cases.NEAR.items() if st["safety"] or sid == "ThermoMedium" for k, _ in st["keys"]}, "a key that grows has no Grown method"
assert "key.frame" not in eng[eng.index("static func nearTaps("):eng.index("private static func areaList(")].replace("area == key.frame", "").replace("key.frame.offsetBy", "").replace("x: key.frame.midX, y: key.frame.midY", ""), "a near-key point is measured from a reported frame"
print("ok   QA-177: a key that grows is tapped by its planned area, counted with the app's own numbers")
n = fn("near"); assert "if plan.taps.isEmpty, " in n and "pass: false" in n[n.index("if plan.taps.isEmpty, "):], "a rule with nothing to tap passes unseen"
t = fn("nearTap"); assert t.index("skipped(gid:") < t.index("tap(CGPoint") < t.index("judge(gid:") < t.index("restore(gid:")
assert "notSent" not in eng
print("ok   QA-177: a rule that finds nothing fails, and a tap is judged before the card is restored")
# The proof's plan and its verdict (near_proof.py).
import near_proof as np
main, head = np.plan("main"), np.plan("head"); known = {g["method"] for g in groups}
gate, once = np.plan("gate"), np.plan("gate-main"); byMethod = {g["method"]: g for g in near}
assert set(gate + once) <= known and len(set(gate)) == len(gate) == 23 + len(np.faces()) and len(once) == 4, (len(gate), len(once), set(gate + once) - known)
for sid, st in cases.NEAR.items():   # every card with a safety or thermostat key, and Lights: each key swept and edge-tapped
    if not (st["safety"] or sid.startswith(("Thermo", "Lights"))): assert f"testNear{sid}Gate" not in gate; continue
    g = byMethod[f"testNear{sid}Gate"]["near"]
    assert {r["keys"] for r in g if r["mode"] == "sweep" and r["distances"] == [2, 11] and len(r["sides"]) == 4} == {k for k, _ in st["keys"]}, sid
    assert all(sum(r == x for r in g) == 3 * st["rules"].count(x) for x in st["rules"]), sid
    assert {r["keys"] for m in gate if m.startswith(f"testNear{sid}Edges") for r in byMethod[m]["near"]} == {k for k, _ in st["keys"]}, sid
assert gate[:3] == ["testNearLightsMediumEdges0", "testNearLightsMediumIdle", "testNearFavouritesMediumIdle"], gate[:3]
for m in gate[1:3]:
    (r,) = byMethod[m]["near"]; assert r["distances"] == [2] and r["sides"] == ["above"] and r["expect"] == {"outcome": "noop", "noReads": True, "quietFor": 35}, r
q = fn("judge"); q = q[q.index('expect["quietFor"]'):]; assert q.index("Since(lastTap)") < q.index("log = stubLog(since: seq)") < q.index("Self.staysQuiet(") < q.index("Self.caught("), "the log is read again only once the watch is over"
# The wrong unlock of 2026-12-23: every card's stamp and texts are tapped along the side that faces a key, before the merge.
for sid in cases.NEAR:
    assert f"testNear{sid}Faces" in gate, sid
    assert [(r["mode"], r["keys"], r["row"], r["most"]) for r in byMethod[f"testNear{sid}Faces"]["near"]] == [("facing", ".", "W-NEAR-STAMP", 6), ("facing", ".", "W-NEAR-TEXT", 3)], sid
    dense = [r for r in byMethod.get(f"testNear{sid}Spots", {"near": []})["near"]]
    if sid.startswith("Alarm"): assert [(r["spacing"], r["most"], r["middle"]) for r in dense] == [(3, 15, 5)], sid
    elif sid.startswith("Lights"): assert [r["middle"] for r in dense] == [3], sid
assert {g["seed"]["stage"] for g in near if g["method"] == "testNearChargePointFaces"} == set(cases.NEAR_CP)
for sid, keys in (("B-idle", {"Auto-run", "Cancel", "Join"}), ("01-joined-no-place", {"Not yet", "Leave"})):
    (g,) = [g for g in near if g["id"] == f"near:ChargePoint-{sid}:Question"]
    steps = [c["target"]["steps"] for c in g["cases"]]
    assert {(s[-1]["above"]["key"], s[-1]["above"]["pt"]) for s in steps} == {(k, pt) for k in keys for pt in (1, 2, 5)} and all("stepOpen" in s[1] for s in steps) and all(c["expect"]["outcome"] == "noop" for c in g["cases"]), sid
# Where and when the old build leaked, and on the card's own changes at 3 and 10 s: 3 openings of 20 taps, or one tap an opening (review of 2026-12-23).
tw = lambda m: [(c["target"]["steps"][0]["tapWaiting"], c["expect"]["service"]) for c in byMethod[m]["cases"]]
for m, x, up in (("Again198", 56, 6.7), ("Again270", 128, 6.7), ("Again176", 34, 10.9), ("ArmedAgain180", 38, 6.7), ("ArmedAgain272", 130, 6.7)):
    assert [(t["across"], t["up"], t["after"]) for t, _ in tw("testNearAlarm" + m)] == [([x] * 20, up, 2.5)] * 3, m
lands_at = lambda t: round(t["after"] + (0.15 if "lands" in t else 0.5), 2)   # the early tap comes straight after its wait
for m, x, at in (("ArmedSingle180", 38, [11, 11.5, 12]), ("ArmedSingle272", 130, [3, 3.5, 4]), ("SingleAtTen", 56, [9.8, 10, 10.2, 10.4, 10.6]), ("SingleAtTenLine", 34, [9.8, 10, 10.2, 10.4, 10.6])):
    assert [(t["across"], lands_at(t)) for t, _ in tw("testNearAlarm" + m)] == [([x], t) for t in at], m
assert {lands_at(t) for t, _ in tw("testNearAlarmSingleAtThree")} == {2.8, 3, 3.2} and {t["shows"] for t, _ in tw("testNearAlarmSingleAtThree")} == {"bar", "line"}
assert [lands_at(t) for t, _ in tw("testNearAlarmSingleStamp")] == [3, 3.2, 10, 10.2, 11.5] and all("text" in t for t, _ in tw("testNearAlarmSingleStamp"))
for m in [n for n in byMethod if n.startswith(("testNearAlarmAgain", "testNearAlarmSingle", "testNearAlarmArmedAgain", "testNearAlarmArmedSingle"))]:
    assert m in gate and byMethod[m]["proofOnly"] and all(t["caught"] and s == ("cover.close_cover" if "Armed" in m else "cover.open_cover") for t, s in tw(m)), m
# Up to 4 s the bar may not be drawn: such a tap, and no later one, must show the row changing and its own measured second.
timed = [(m, t, lands_at(t)) for m in byMethod if "Single" in m for t, _ in tw(m)]
assert sorted({m for m, _, s in timed if s <= 4}) == ["testNearAlarmArmedSingle272", "testNearAlarmSingle270", "testNearAlarmSingleAtThree", "testNearAlarmSingleStamp"] and len([1 for _, _, s in timed if s <= 4]) == 13
for m, t, s in timed: assert t.get("lands") == (s if s <= 4 else None) and (t.get("across") is None or len(t["across"]) == 1), (m, t)
assert not [m for m, g in byMethod.items() if "Single" not in m and "'lands'" in str(g["cases"])]
f = fn("perform"); f = f[f.index("if let lands, let still {"):]; f = f[:f.index('if let along = wait["along"]')]
order = ["let seen = Date()", 'kept("first")', "Thread.sleep(until: next)", "tap(point)", "waitingTapMade = true", "let tapped = lastTap", "Self.garageCommand(stubLog(since: caseSeq), before: tapped)", "if let why = Self.earlyFault("]
assert [f.index(x) for x in order] == sorted(f.index(x) for x in order) and f.count(" tap(") == 1 and f.count("waitingTapMade = true") == 1 and "return false" in f[f.index("Self.earlyFault("):], "the row is looked at before the tap, and the tap's second is measured after it"
r = fn("runCase"); r = r[r.index("guard perform(target"):]; r = r[:r.index("return record(") + 400]
assert "Self.wrongCommand(expect: expect, steps: steps, tiles: tileOpenings?.sent, log: log)" in r and "detail: Self.led(by: first, words)" in r and "let fault = Self.led(by: first, why)" in r and "tapped: waitingTapMade" in r, "a wrong command comes first in a case that ends without a verdict"
j = fn("judge"); assert "Self.wrongCommand(expect: expect, steps: [], tiles: tileOpenings?.sent, log: last)" in j and "if first != nil { pass = false }" in j and "let detail = (first.map" in j, "and in the verdict of a tap on what waits"
w = fn("perform"); assert w.index('kept("base")') < w.index("tap(middle)\n                    let next") < w.index("waitingBlankTaps = was\n                    }\n") < w.index("if let lands, let still {"), "the base picture and the catcher's count come before the judged tap"
assert "landing.map" in fn("judge") and "bar in the picture" in f and "landing = nil" in fn("runCase"), "a result doesn't say what was seen"
held = byMethod["testNearAlarmHeld"]; assert held["seed"]["serviceMode"] == "hang" and all(c["expect"]["service"] == "cover.open_cover" and c["expect"]["exact"] and c["expect"]["count"] == 1 and c["target"]["steps"][0]["tapWaiting"]["caught"] for c in held["cases"])
for f in ("Medium", "Large"):   # the waiting tile whole, and that it is a key again: with no answer, a quick one and a late one
    tiles = {n: [c["target"]["steps"][0]["tapTile"] for c in byMethod[f"testNearLights{f}{n}"]["cases"]] for n in ("Waiting", "Answered", "Late", "LateTapped")}
    assert [t["over"] for t in tiles["Waiting"]] == ["right", "below", "inside"] and all(ts[-1]["again"] for ts in tiles.values()), f
    assert all(t.get("silent") for t in tiles["Waiting"]) and [len(tiles[n]) for n in ("Answered", "Late")] == [3, 3], "no answer is proven silent; each answer is timed three times"
    assert byMethod[f"testNearLights{f}Waiting"]["seed"]["confirmAfter"] > 60 and byMethod[f"testNearLights{f}Answered"]["seed"]["confirmAfter"] < 3, f
# Lit lights come first, so a tile moves once its light is answered (QA-367): the light under every point is read before the tap.
t = fn("tapTile"); assert t.count(" tap(") == 1 and t.index("Self.notThere(name, state: state, under: lights(at: p, on: scope))") < t.index(" tap(p)") and t.count("tapLight(") == 5 and 'tapLight(middle, sent == 0 ? ", On"' in t, "a tile is tapped without a look at what is there"
j = fn("judge"); assert "if let was = waitingBlankTaps {" in j and "waitingBlankTaps = nil" in eng and "pass = pass && Self.allCaught(was: was, taken: taken, taps: waitingTaps)" in j[j.index("if let was = waitingBlankTaps {"):]
# A tap on what waits sends nothing, so only the catcher's count shows it landed (a87e8e's review): read before it, unread is no tap.
pend = fn("perform"); pend = pend[pend.index('step["tapPending"]'):pend.index('step["waitDrawn"]')]
assert pend.index("Self.countBefore(blankTaps())") < pend.index("waitingBlankTaps = was; waitingTaps = 1") < pend.index("guard Date() < until else") < pend.index("tile.tap()")
assert eng.count("Self.countBefore(blankTaps())") == 3 and "waitingBlankTaps = blankTaps()" not in eng and "waitingBlankTaps = nil; waitingTaps = 1;" in eng
# What moves (2026-12-23): the bar every 3 pt up to Stop's area, the line, both locks; pictured before and after; one command only.
runs = lambda m: [c for n in (m, m + "P2", m + "P3") if n in byMethod for c in byMethod[n]["cases"]]
xs = lambda m, shows: sorted({x for c in runs(m) for t in [c["target"]["steps"][0]["tapWaiting"]] if t.get("shows") == shows and (shows != "bar" or t["up"] == 6.7) for x in t["across"]})
for m, command in (("testNearAlarmGarageRuns", "cover.open_cover"), ("testNearAlarmArmedGarageRuns", "cover.close_cover")):
    assert set(range(1, 134, 3)) <= set(xs(m, "bar")) and max(xs(m, "bar")) < 136 and len(xs(m, "line")) >= 20, (m, xs(m, "bar"))
    assert {c["expect"]["service"] for c in byMethod[m]["cases"]} == {command} and not byMethod[m].get("proofOnly"), m
    assert {t["up"] for c in runs(m) for t in [c["target"]["steps"][0]["tapWaiting"]] if t["shows"] == "bar"} == {4.7, 6.7, 8.7}, m
    bars = [t["across"] for c in runs(m) for t in [c["target"]["steps"][0]["tapWaiting"]] if t["shows"] == "bar" and t["up"] == 6.7]
    assert all(b[::-1] in bars for b in bars[:4]) and max(c["target"]["steps"][0]["tapWaiting"]["after"] for c in runs(m)) > 30, "each place at two moments, and to the bar's end"
for m, command in (("testNearAlarmLockRuns", "lock.unlock"), ("testNearAlarmArmedLockRuns", "lock.lock")):
    assert xs(m, "line") and xs(m, "ring") and {c["expect"]["service"] for c in byMethod[m]["cases"]} == {command} and not byMethod[m].get("proofOnly"), m
assert all(c["expect"]["exact"] and c["expect"]["count"] == 1 for g in near for c in g["cases"] if c["row"] == "W-NEAR-MOVING")
stop = byMethod["testNearAlarmStop"]["cases"] + byMethod["testNearAlarmStop2"]["cases"]
assert len(stop) == 7 and {c["expect"]["service"] for c in stop} == {"cover.stop_cover"} and {c["target"]["steps"][-1]["tapInside"].get("side") for c in stop} == {None, "above", "below", "left", "right"}
assert eng.count("NOT PROVEN: no \\(shows) drawn") == 3, "taps count only when what moves was drawn"
print("ok   QA-177: what moves is tapped densely while it is drawn, and the keys beside it keep their edges")
# On main a key takes taps where it is drawn, never in the area planned for the fix; on the fix no rule may say so.
assert all(r.get("drawn") for m in once for r in byMethod[m]["near"]) and {g["method"] for g in near for r in g.get("near", []) if r.get("drawn")} == set(once)
print("ok   QA-177: every card's texts are tapped along their sides, and main's points are measured from the keys as drawn")
print("ok   QA-177: before the merge every lock, garage, alarm, thermostat and Lights key is swept and tapped inside its edges")
assert len(set(main)) == len(main) and len(set(head)) == len(head) and set(main) | set(head) <= known, set(main + head) - known
count = lambda ms, stem: sum(bool(re.fullmatch(stem + r"(P[0-9])?", m)) for m in ms)
assert [count(head, "testNearAlarm" + x) for x in ("", "Key0Edges", "Key0Sweep")] == [5, 5, 3]
assert [count(head, "testNearLightsMedium" + x) for x in ("", "Key0Edges", "Key0Sweep")] == [3, 3, 1]
assert "testNearAlarmKey0SweepAbove" in main and count(main, "testNearAlarmKey0Edges") == 1
row = lambda group, r, target, result="failed", sent=(): {"group": group, "row": r, "target": target, "result": result, "facts": {"sent": list(sent)}}
sent = np.sent_on_main([row("near:LightsMedium", "W-NEAR-STAMP", "x", sent=["light.turn_off"]), row("near:Alarm:Key1SweepAbove", "W-NEAR-SWEEP", "x", sent=["cover.open_cover"]),
                        row("near:QuickMedium", "W-NEAR-TEXT", "x"), row("near:Alarm:Key2EdgesP1", "W-NEAR-EDGE", "x", sent=["y"])])
assert sent == {("LightsMedium", None), ("Alarm", 1)}, sent
assert np.plan("repeat", sent) == ["testNearAlarmKey1SweepP4", "testNearAlarmKey1SweepP5", "testNearLightsMediumP4", "testNearLightsMediumP5"]
print("ok   QA-177: the proof runs each part as often as ruled, and five times wherever main sent a command")
gid, m = "near:LightsMedium:P2", "testNearLightsMediumP2"; other, m3 = "near:LightsMedium:P3", "testNearLightsMediumP3"
def ran(g, points, failed=(), planned=None): return [dict(row(g, "DISCOVERY", "near", "passed"), facts={"planned": [["W-NEAR-STAMP", p] for p in (planned or points)]})] + [
    row(g, "W-NEAR-STAMP", p, "failed" if p in failed else "passed") for p in points]
end = lambda method, rc=0, watchdog=False: {"method": method, "rc": rc, "watchdog": watchdog}
two = ["'9:41 AM' 12 pt from Porch, On", "'Checked' 14 pt from Porch, On"]; later = [t.replace("9:41", "9:52") for t in two]
problems = lambda rows, runs, methods=(m,): np.verdict(list(methods), rows, runs)[0]
assert problems(ran(gid, two), [end(m)]) == []
assert problems(ran(gid, two) + ran(other, later), [end(m), end(m3)], (m, m3)) == [], "the clock in a point's name is no difference"
for why, rows, runs, methods in [
        ("one wrong command among passes", ran(gid, two) + ran(other, later, failed=later[:1]), [end(m), end(m3)], (m, m3)),
        ("a method that stopped after one tap", ran(gid, two[:1], planned=two), [end(m)], (m,)),
        ("a point tapped in one pass of two", ran(gid, two) + ran(other, later[:1]), [end(m), end(m3)], (m, m3)),
        ("a failure under the method's name", ran(gid, two) + [row(m, "*", "results")], [end(m)], (m,)),
        ("a method that failed at its end", ran(gid, two), [end(m, rc=65)], (m,)),
        ("a method the watchdog stopped", ran(gid, two), [end(m, watchdog=True)], (m,)),
        ("a clean rerun after a stopped run", ran(gid, two[:1], planned=two) + ran(gid, two), [end(m, rc=65), end(m)], (m,)),
        ("a method with no end", ran(gid, two), [], (m,)), ("no results at all", [], [end(m)], (m,)),
        ("a card read and not tapped", ran(gid, [], planned=two), [end(m)], (m,)), ("a plan of nothing", ran(gid, []), [end(m)], (m,)),
        ("taps with no plan", ran(gid, two)[1:], [end(m)], (m,)), ("no such method", ran(gid, two), [end(m)], (m, "testNope")),
        ("a pass missing", ran(gid, two), [end(m)], (m, m3))]:
    assert problems(rows, runs, methods), why
work = [row("near:Working", "W-NEAR-WORKING", str(i), "passed") for i in range(2)]
assert problems(work, [end("testNearWorking")], ("testNearWorking",)) == [] and problems(work[:1], [end("testNearWorking")], ("testNearWorking",))
print("ok   QA-177: the proof fails on a wrong command, an unfinished method, a method's own failure, a missing pass and a missing tap")
# Every key that sends has one command of its own, by service and entity; a step by its temperature.
for sid, st in cases.NEAR.items():
    for pattern, e in st["keys"]:
        assert e["calls"] and all(c["service"].startswith(e["service"]) or e["service"] in c["service"] for c in e["calls"]), sid
        assert all(c["entity"].count(".") == 1 for c in e["calls"]), sid
        if "set_temperature" in e["service"]: assert sorted(c["step"] for c in e["calls"]) == [-1.0, 1.0], sid
for n in ("near", "nearTap"): assert fn(n)
t = fn("nearTap"); order = ["quietLog()", "sameFrame(", "expectCaught(&expect)", "caseStart()", "tap(CGPoint"]
assert [t.index(x) for x in order] == sorted(t.index(x) for x in order), "the key's place, the quiet log and the catcher's count are read before the tap"
c = fn("expectCaught"); assert c.index("quietLog()") < c.index("blankTaps()") and 'expect["noReads"] = true; expect["blankTaps"] = taken' in c
j = fn("judge"); assert 'pass = pass && Self.caught(reads: after.reads, noReads: noReads, was: landed?.0, now: landed?.1)\n        case "reads"' in j
print("ok   QA-177: an edge tap needs its own key's command; a no-op beside a key reads nothing and lands on the catcher")
import importlib.util
stub = importlib.util.module_from_spec(importlib.util.spec_from_file_location("stub_server", sys.argv[1] + "/stub_server.py")); stub.__spec__.loader.exec_module(stub)
class Answer:
    def __init__(self, rc, out="", err=""): self.returncode, self.stdout, self.stderr = rc, out, err
def count(answer, group=Answer(0, "/g")):
    real, stub.subprocess.run = stub.subprocess.run, lambda a, **k: group if a[2] == "get_app_container" else answer
    try: return stub.blank_taps("widget.blankTaps")
    finally: stub.subprocess.run = real
stub.DATA["udid"] = "U"
assert count(Answer(0, "7\n")) == 7 and count(Answer(1, "", "Error: Could not find key 'widget.blankTaps' in domain '/g/Library'.")) == 0
assert count(Answer(1, "", "Error: Domain '/g/Library' not found.")) == 0 and count(Answer(1, "", "Could not find key widget.blankTaps in domain /g")) == 0
assert isinstance(count(Answer(1, "", "Error: Could not find key 'other' in domain '/g'.")), str) and isinstance(count(Answer(1)), str)
assert isinstance(count(Answer(1, "", "Unable to lookup")), str) and isinstance(count(Answer(0, "x")), str) and isinstance(count(Answer(0, "7"), Answer(2, "", "no device")), str)
def due(answer, group=Answer(0, "/g")):
    real, stub.subprocess.run = stub.subprocess.run, lambda a, **k: group if a[2] == "get_app_container" else answer
    try: return stub.card_due()
    finally: stub.subprocess.run = real
assert due(Answer(0, "1798033055.25\n")) == 1798033055.25 and due(Answer(1, "", "Error: Could not find key 'cp.widget.nextReadAt' in domain '/g'.")) is None
for odd in (Answer(0, "nan"), Answer(0, ""), Answer(0, "-5"), Answer(1, "", "Unable to lookup")): assert isinstance(due(odd), str)
assert isinstance(due(Answer(0, "7"), Answer(2, "", "no device")), str)
# A tap on nothing once the card's own read is overdue (#290): made so in the App Group of this run's own Simulator, or by a light nobody confirms.
asked = []
def wrote(rc, group=Answer(0, "/g\n")):
    real, stub.subprocess.run = stub.subprocess.run, lambda a, **k: asked.append(a) or (group if a[2] == "get_app_container" else Answer(rc))
    try: return stub.set_card_due(1798033055.5)
    finally: stub.subprocess.run = real
assert wrote(0) and asked[-1] == ["xcrun", "simctl", "spawn", "U", "defaults", "write", "/g/Library/Preferences/group.com.rohit.hearth", "cp.widget.nextReadAt", "-float", "1798033055.500"], asked[-1:]
assert not wrote(1) and not wrote(0, Answer(2, "", "no device"))
two = [c for g in json.load(open("docs/tap-matrix/cases.json"))["groups"] for c in g["cases"] if c["target"]["kind"] == "overdue"]
source = lambda p: open(p, encoding="utf-8").read()
assert [c["id"] for c in two] == ["ws:lights-overdue#0", "cpw:overdue#0"] or [c["id"] for c in two] == ["cpw:overdue#0", "ws:lights-overdue#0"], two
for c in two:
    category, words = c["target"]["said"]; swift = source("HearthWidgets/CpWidget.swift" if category == "CpTimeline" else "HearthWidgets/WidgetTimelineServe.swift")
    assert f'category: "{category}")' in swift and words in swift and c["expect"] == {"outcome": "noop"}, "the app no longer says when a tap drew the kept card"
print("ok   #290: an overdue card reads once for a tap on nothing, and not for the next one")
session = open(sys.argv[1] + "/sim_session.sh").read(); block = session[session.index("\nstub)"):session.index("\nmethod)")]
assert block.index("/_stub/blank-taps") < block.index("no tap could be proven"), "a run whose count can't be read must stop at its start"
check = re.search(r"python3 -I -c '(import json, sys\nc = .*?)'", block, re.S).group(1)
readable = lambda counts, want: subprocess.run([sys.executable, "-I", "-c", check, counts, want], capture_output=True).returncode == 0
assert readable('{"widget": 0, "chargePoint": 3}', ",widget,chargePoint") and readable('{"widget": null, "chargePoint": 0}', ",chargePoint") and readable('{"widget": null}', "")
assert not readable('{"widget": "not read: x"}', ",widget") and not readable('{"widget": null}', ",widget") and not readable("", ",widget") and not readable('{"widget": true}', "widget")
p = fn("perform"); assert p.index("flowBlankTaps = blankTaps()") < p.index("NearPoints.nearest(in: hits[0].frame") and "taken != was + 1 { pass = false }" in fn("judge") and "flowBlankTaps = nil" in fn("runCase")
print("ok   QA-177: the catcher's count is a number, 0 before the first, and never a guess")
# Off a key on a Home Screen card, every tap needs the catcher's own proof: the edges, the blank points and the texts alike.
d = fn("discover"); assert d.count("expectCaught(&expect)") == 3, "an edge, blank or text tap isn't proven to have landed"
for part in (d[d.index('"edge"'):d.index('"blank"] as? Bool')], d[d.index('"blank"] as? Bool'):]):
    assert part.index("expectCaught(&expect)") < part.index("caseStart()") < part.index("tap(p)") < part.index("expect: expect"), "the log is quiet and the count read before the tap, and judged after it"
assert "expectCaught(&expect)" in fn("nearTap") and "Self.caught(" in fn("judge")
assert 'catcher = "chargePoint"' in fn("runCard") and 'catcher = "widget"' in fn("runWidget"), "each card's own catcher is counted"
left, reads = cases.not_proven_landed(groups), cases.reads_not_judged(groups)
assert {"LA-ALL-EDGE", "LA-ALL-BLANK", "LA-ALL-INERT", "DI-X-ALL-BLANK", "DI-X-INLINE", "DI-X-CHARGING", "DI-X-WORKING"} <= set(left), left
assert {r for r in left if r.startswith(("W-", "CPW-", "CPB-"))} == {r for r, s, how in cases.off_key_rows(groups) if how == "key" and s in ("widget", "cp-widget")}, left
assert set(reads) == {"CPB-STEP-TEXT", "CPW-ALL-WORKING", "CPW-13-WORKING", "W-ALL-WORKING"}, reads
# A second tap while the first one's command runs (coordinator's ruling 2026-12-22): the case's only step, in a home that holds
# the command, on its own row; exactly one command in all, the card's count unmoved, and the app's own refusal line. An app
# log that can't be read is a fault, never a pass, and two commands are judged before that log is asked for.
held = [(g, c) for g in groups for c in g["cases"] if any("tapHeld" in x for x in c["target"].get("steps", []))]
assert [c["id"] for g, c in held] == ["ws:thermo-working#0"], [c["id"] for g, c in held]
for g, c in held:
    step, want = c["target"]["steps"], c["expect"]
    assert g["surface"] == "widget" and g["seed"].get("serviceMode") == "hang" and len(step) == 1 and set(step[0]) == {"tapHeld", "service", "refusal"} and c["row"] == "W-THERMO-SECOND", c
    assert want["outcome"] == "sends" and want["count"] == 1 and want["service"] == step[0]["service"].replace("/", ".") and "temperature" in want, c
h = fn("tapHeld"); first = h.index("tap(at)"); second = h.index("tap(at)", first + 1)
assert first < h.index("sends().first") < h.index("flowBlankTaps = blankTaps()") < h.index("let tapping = Date()") < second < h.index("let tapped = Date()") and h.count("tap(at)") == 2, "the count, then the time, then the second tap"
assert h.index("Self.heldOver") < h.index("Self.heldFault(sends: sent2") < h.index("sent2.count > 1") < h.index("Self.refusal(appLog(since: began)")
assert "Self.secondTap(" in fn("judge") and "taken == was + 1" not in fn("judge")
assert float(re.search(r"static let heldOver = ([0-9.]+)", eng)[1]) >= 22 and "tapped + Self.heldOver" in h, "the wait after the second tap"
def applog(rc, out, err=""):
    real, stub.subprocess.run = stub.subprocess.run, lambda a, **k: Answer(rc, out, err)
    try: return stub.app_log("ClimateAction", 1797990000.0)
    finally: stub.subprocess.run = real
row = '{"timestamp":"2026-12-22 17:51:40.150952-0800","eventMessage":"Climate heatUp not started"}\n'
assert applog(0, "getpwuid_r did not find a match for uid 502\n" + row + '{"count":1,"finished":1}\n') == {"lines": [{"t": 1797990700.150952, "text": "Climate heatUp not started"}]}
assert applog(0, '{"count":0,"finished":1}\n') == {"lines": []} and stub.app_log("x;y", 0.0)["lines"] is None
early = row.replace("17:51:40", "17:39:59"); assert applog(0, early + '{"count":1,"finished":1}\n') == {"lines": []}, "a line from before the case"
for bad in ((1, "", "no device"), (0, ""), (0, row), (0, row + '{"count":2,"finished":1}\n'), (0, '{"count":0,"finished":0}\n'), (0, "not json\n" + '{"count":1,"finished":1}\n')):
    assert applog(*bad)["lines"] is None, bad
print("ok   the second tap: refused by the app, one command, and an unread app log is no pass")
assert sum(c["row"] == "W-ALL-DISABLED" and any(x.get("atRest") for x in c["target"].get("steps", [])) for g in groups for c in g["cases"]) == 5
rest = {r for r, s, how in cases.off_key_rows(groups) if how == "atRest"}
assert rest == {"W-LIGHTS-UNAVAIL", "W-THERMO-FAILED", "W-THERMO-LITKEY", "W-TILE-UNAVAIL", "W-ALL-DISABLED"}, rest
doc = json.load(open(docs + "cases.json")); assert doc["notProvenLanded"] == left and doc["readsNotJudged"] == reads
r = fn("runCase"); assert r.index("expectCaught(&expect)") < r.index("caseStart()") < r.index("perform(target"), "a point's count is read before its tap"
t = p[p.index('step["tapText"] as? String'):p.index('step["tapTextNear"]')]
assert t.index("quietLog()") < t.index("flowBlankTaps = blankTaps()") < t.index("flowReadsFrom = quietAt") < t.index("el.tap()"), "a text's count is read before its tap"
assert 'expect["blankTaps"] as? Int ?? flowBlankTaps' in j and "flowReadsFrom != nil" in j and 'catcher = "chargePoint"' in fn("runPlaceholder")
e = fn("ensureBase"); assert e.index("awaitCatcherRead()") < e.index("base.isEmpty") and "noteCaught(landed, seq: seq)" in j, "the next tap doesn't wait for the card's own read"
print("ok   QA-177: every tap off a key of a Home Screen card proves it landed; the rest are listed as not proven")
# The one-door card (run 2, 2026-12-22): with no garage chosen, a garage left in Doors is still a plain "Garage" line of the
# card's door table, so the seed takes it out of both.
seams = open(sys.argv[1] + "/../../Hearth/TapMatrixSeams.swift").read()
cat = open(sys.argv[1] + "/../../Hearth/DemoHouse/DemoHouseCatalog.swift").read()
assert "static let doorIDs = [garageID, " in cat, "the made-up home's Doors no longer hold its garage: look at the no-garage seed again"
b = seams[seams.index("if arguments.contains(noGarageFlag)"):]; b = b[:b.index("\n        }")]
assert 'config.garageId = ""' in b and "config.doorIdsJson = " in b and "cover." not in b and "garageID" not in b, "the no-garage seed leaves the garage in Doors"
print("ok   the no-garage seed takes the garage out of the card's row and of Doors")
# The longest method (2026-12-22): one near-key Gate plans 69 taps at about a minute each, and a stop at the limit loses all of it.
limit = re.search(r"^  method_limit=([0-9]+)", session, re.M)
assert limit and 69 * 60 + 15 * 60 <= int(limit[1]) <= 7200 and '-gt "$method_limit" ]' in session, "the watchdog stops a method that is still tapping"
print("ok   the watchdog gives the longest method time to finish")
print("cases lint: all tests passed")
PY
