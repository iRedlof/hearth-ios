#!/bin/bash
# cases.py's specificity lint (review item 4): generic or shared assertions fail; the real cases pass.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# What cases.py and table.py write is what is checked in: a test added only to the written file is lost at the next --write.
python3 -I "$here/table.py" --check >/dev/null && python3 -I "$here/cases.py" --check >/dev/null || { echo "FAIL a written file is stale: run table.py --write, then cases.py --write"; exit 1; }
echo "ok   the written files are current"
python3 -I - "$here" <<'PY'
import re, sys; sys.path.insert(0, sys.argv[1]); import cases
def g(*items): return [{"id": "g", "cases": [{"row": r, "target": t, "expect": e} for r, t, e in items]}]
k = lambda l: {"kind": "key", "label": l}
assert cases.lint_specific(cases.cases()) == [], cases.lint_specific(cases.cases())
print("ok   the real cases are all specific")
# The Alarm panel's keys by the exact names the Home Screen gives them: each single name that made ten methods fail for good is refused.
assert cases.lint_alarm_names(cases.cases()) == [], cases.lint_alarm_names(cases.cases())
def named(steps=(), gallery="Home Alarm", **expect): return cases.lint_alarm_names([{"id": "g", "seed": {"gallery": gallery}, "cases": [{"target": {"kind": "flow", "steps": list(steps)}, "expect": expect}]}])
wrong = [named([{"tap": w}]) for w in ("Disarm", "Try again: Arm home", "Try again: Disarm", cases.WORKING_ARM_HOME, "Check again: Disarm, Check again: Disarm")] + [
    named([{"waitDrawn": "Working…"}]), named([{"newKey": "disarm", "running": "Working…"}]), named([{"tapTwice": "Check again", "slots": [["Check again", 0.5], ["Disarm", 0.5]]}]),
    named([{"tapWhenRead": ["Disarm", 0.5]}]), named(outcome="sends", then=["Try again: Arm home"]), named(outcome="drawn", all=["Disarm"])]
assert all(len(w) == 1 for w in wrong), wrong
assert named([{"tap": cases.DISARM}, {"waitDrawn": cases.WORKING_ARM_HOME}], outcome="drawn", all=[cases.DISARM]) == [] and named([{"tap": "Disarm"}], gallery="Car") == []
print("ok   an Alarm key is named as a stored card list has it, at every place a case names one")
import symptoms
assert symptoms.EXCEPTION_ROWS == () and cases.EXCEPTIONS == {} and "N-GOODNIGHT" not in cases.NOT_AUTOMATED, "a row goes out untapped: every row has its case or its substitute"
said = {"by": "x", "date": "2026-12-23", "until": "2026-12-27", "ruling": "one release"}   # how an exception works, on a row of its own
symptoms.EXCEPTION_ROWS, cases.EXCEPTIONS = ("N-MADE-UP",), {"N-MADE-UP": said}
assert symptoms.exception_problem("N-MADE-UP", said, "2026-12-27") is None and symptoms.exception_problem("N-MADE-UP", said, "2026-12-28") and symptoms.exception_problem("N-GOODNIGHT", said, "2026-12-27")
row = {"id": "N-MADE-UP", "section": "3"}
got = cases.remaining([row], [])["N-MADE-UP"]
assert got["substitute"] is False and got["exception"] == said and "approval" not in got, got
tapped = [{"id": "g", "cases": [{"row": "N-MADE-UP"}]}]
assert "N-MADE-UP" not in cases.remaining([row], tapped)
cases.NOT_AUTOMATED["N-MADE-UP"] = ("left behind", False)
assert "exception" not in cases.remaining([row], tapped)["N-MADE-UP"], "a row with its case still has the exception"
del cases.NOT_AUTOMATED["N-MADE-UP"]; symptoms.EXCEPTION_ROWS, cases.EXCEPTIONS = (), {}
print("ok   no row goes out untapped; an exception would hold for its own row until its day, and be gone once it has a case")
# N-GOODNIGHT: every notice whose tap opens the Alarm page, with Hearth in the background and ended, one over another page; by the id the
# app itself was told, everything the page shows read again, and the one text each case expects against all the others it could be.
told = {(g["id"].split(":")[1], c["expect"]["notice"], c["target"]["steps"][-1]["hearth"]) for g in cases.cases() if g["id"].startswith("notice:") for c in g["cases"]}
ids = set(cases.NOTICE_IDS.values())
assert {(i, h) for _, i, h in told} == {(i, h) for i in ids for h in ("background", "ended")} | {("safety-goodnight", "front")} and len(told) == 7, told
for group_ in cases.cases():
    if not group_["id"].startswith("notice:"): continue
    (c,) = group_["cases"]; steps, e = c["target"]["steps"], c["expect"]; last = steps[-1]
    assert c["row"] == "N-GOODNIGHT" and e["outcome"] == "opensApp" and e["screen"] == "widgetPage" and e["title"] == "Disarm & unlock" and len(e["readsAfter"]) == 5, group_["id"]
    assert last["notice"] not in last["never"] and last["never"] and last["sent"] and group_["seed"]["gallery"] == "Home Alarm", group_["id"]
    assert bool(group_["seed"].get("goodnight")) != bool(group_["seed"].get("safetyAlerts")) and ("goodnight" in steps[0]) == bool(group_["seed"].get("goodnight")), group_["id"]
    if last["hearth"] == "ended" and "goodnight" in steps[0]: assert steps[0]["goodnight"]["after"] == "cover.close_cover" and group_["seed"]["serviceMode"] == "hang", group_["id"]
    # A refusal's notice comes at once: only there the answered refusal stands for the 10 quiet seconds. Over another page: that page is proven.
    assert last.get("refused") == ("alarm_control_panel.alarm_disarm" if "disarm" in group_["id"] else None), group_["id"]
    if "disarm" in group_["id"]: assert last["sent"] == [last["refused"]] and group_["seed"]["serviceMode"] == "refuse", group_["id"]
    assert (last.get("page") == "Lights") == (last["hearth"] == "front"), group_["id"]
kit = open(sys.argv[1] + "/../../HearthKit/Sources/HearthKit/Goodnight/GoodnightAlert.swift").read() + open(sys.argv[1] + "/../../HearthKit/Sources/HearthKit/Goodnight/GoodnightGarageCheck.swift").read()
assert set(re.findall(r'public static let (?:id|disarmID) = "([^"]+)"', kit)) == ids, "a notice's id isn't the app's"
texts = "".join(open(sys.argv[1] + "/../../HearthKit/Sources/HearthKit/" + f).read() for f in ("Goodnight/GoodnightNotice.swift", "GarageStep.swift", "Goodnight/GoodnightArmCheck.swift"))
assert all(f'"{w}"' in texts for w in (cases.LATE, cases.MAYBE, cases.OPEN_STILL, cases.UNSURE, cases.ARMED_STILL)), "a notice's words aren't the app's"
print("ok   N-GOODNIGHT: all three notices tapped with Hearth in the background and ended, one over another page")
# LA-21-KEEP again, and W-ALARM-DOOR: the app's own words and numbers, each case with the one thing it is there to catch.
(lost,), (hidden,) = cases.KEEP_AGAIN["lost"], cases.KEEP_AGAIN["hidden"]
assert (lost[2]["posts"], lost[2]["outcome"], hidden[2]["posts"], hidden[2]["outcome"]) == (2, "sends", 1, "reads") and {lost[2]["again"], hidden[2]["again"]} == {"still"}
assert {"reveal": True} in hidden[1]["steps"] and {"reveal": True} not in lost[1]["steps"] and not any("stub" in s for x in (lost, hidden) for s in x[1]["steps"])
app = lambda f: open(sys.argv[1] + "/../../" + f).read()
assert "repeats the last one: looked for first" in app("Shared/CpBrainCommands.swift") and "repeats the last one: looked for first" in app("HearthTapMatrixTests/TapMatrixEngine.swift")
wait = float(re.search(r"ackWindow[^=\n]*= ([0-9]+)", app("HearthKit/Sources/HearthKit/CpBrainCommand.swift"))[1])
assert wait < cases.KEEP_ONCE[1]["wait"] and cases.KEEP_ONCE[1]["wait"] + cases.KEEP_ONCE[2]["within"] < 240, "Keep charging again: too early, or after the 5 minutes"
cards = {   # what each card says as a whole, in the app's words; the last: a card that never knew of the open door
    "alarm-door-before": ["Didn't arm, Main open", "Didn't arm", "Main open", "Main, open 5 minutes", "Deck, shut"],
    "alarm-doors-before": ["Didn't arm, 2 doors open", "Didn't arm", "2 doors open", "Main, open 5 minutes", "Deck, open 5 minutes"],
    "alarm-door-after": ["Didn't arm", "Main, open 22 seconds", "Deck, shut"], "unknown": ["Didn't arm", "Main, shut", "Deck, shut"]}
def takes(said, never, labels):
    return not (never and any(re.search(never, x) for x in labels)) and all(len({x for x in labels if re.search(w, x)}) == 1 for w in said)
assert {(d[0], card) for d in cases.DOOR_STATES for card in cards if takes([*d[3], d[4]], d[5], cards[card])} == {(d[0], d[0]) for d in cases.DOOR_STATES}, "a door case takes another card"
for sid, _, seed, *said in cases.DOOR_STATES:
    late = [to.get("in") for change in seed.get("afterService", {}).values() for to in change.values()]
    made = cases.door_cases(*said)
    assert late == ([3] if sid == "alarm-door-after" else []) and [c[0] for c in made] == ["W-ALARM-DOOR", "W-ALARM-RETRY"], sid
    # Every case first proves that the card knew of the open door ("Main, open …"), before its judged tap.
    assert all(c[1]["steps"][2]["rows"][0] == "^Main, open " and [("mark" in s) for s in c[1]["steps"]] == [False, False, False, True, False] for c in made), sid
print("ok   Keep charging twice is one request; an open door is named only when it was open before the Arm")
# The seams: the app's own action, only against the loopback stub, and the last brain command forgotten before the cards are drawn again.
seam = open(sys.argv[1] + "/../../Hearth/TapMatrixSeams.swift").read()
assert seam.startswith("#if DEBUG") and seam.rstrip().endswith("#endif") and seam.count("RunGoodnightIntent().perform()") == 1, "the Goodnight seam"
run = seam[seam.index("private static func runGoodnight()"):]; run = run[:run.index("\n    }\n")]
assert run.index("arguments.contains(goodnightFlag)") < run.index("loopbackStub(home) == stub") < run.index("RunGoodnightIntent()"), "Goodnight can run elsewhere than against the stub"
seeds = seam[seam.index("static func applyLaunchArguments()"):]; seeds = seeds[:seeds.index("\n        #else")]
assert seeds.index("loopbackStub(raw)") < seeds.index("forgetBrainCommand()") < seeds.rindex("WidgetReloads.all(.app)\n        noteScope()") < seeds.index("runGoodnight()"), "the seed's order"
assert '"expired"' in seam and seam.count("endGoodnight(held)") == 2, "the run's background task has no end of its own"
assert "HearthPage(displayName," in open(sys.argv[1] + "/../../Hearth/Widgets/WidgetPage.swift").read(), "a widget's page isn't titled by its widget"
assert open(sys.argv[1] + "/../../HearthKit/Sources/HearthKit/WidgetPreviewCatalog.swift").read().count('case .lights: "Lights"') == 1, "the Lights page's title"
print("ok   the seams: Goodnight only against the stub; a seed forgets the last ChargePoint command first")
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
assert eng.count("Self.skips(") == 3 and eng.count("!Self.skips(") == 2 and 'result: "outOfScope", detail: "outOfScope, not tapped"' in fn("skipped")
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
assert makers == {"Shared/CpNotify.swift": 1, "Shared/HouseNotify.swift": 4}, ("a new place makes alerts: does its tap open what it's about?", makers)
# The fourth, `replace` (#336), is for these only. Goodnight's three (its own, its Disarm's, its garages') are about the doors and the
# alarm: a tap opens the Alarm page, which reads them again. The lock's and the alarm's open Hearth, as every safety alert (N-SAFETY).
ALARM_PAGE = {"GoodnightAlert.id", "GoodnightAlert.disarmID", "GoodnightGarageAlert.id"}
def unknown_alerts(found):
    return set(found) - ALARM_PAGE - {"LockSafetyText.alertID", "LockSafetyText.secondID", "ArmSafetyText.alertID"}
def opens_alarm_page(source):
    """The ids whose tap asks for the Alarm page, read from the app's tap rule; nothing when the rule isn't the known one."""
    rule = re.search(r"UNNotificationDefaultActionIdentifier, \[([\w., ]+)\]\.contains\(request\.identifier\) \{\s*await MainActor\.run \{ AlarmPageRequest\.shared\.request = UUID\(\) \}\s*return", source)
    return set(rule.group(1).split(", ")) if rule else set()
replaced = [i for t in swift.values() for i in re.findall(r"HouseNotify\.replace\(id: ([\w.]+)", t)]
assert ALARM_PAGE <= set(replaced) and not unknown_alerts(replaced), ("an alert with no known tap", replaced)
assert unknown_alerts(replaced + ["GoodnightAlert.newID"]) == {"GoodnightAlert.newID"}, "a new alert without a known tap would pass"
assert sum(t.count("HouseNotify.replace(") for t in swift.values()) == len(replaced), "an alert is shown under an id this check can't read"
tapped = swift["Hearth/CpPushCenter.swift"]; tapped = tapped[tapped.index("didReceive response: UNNotificationResponse"):]
assert opens_alarm_page(tapped) == ALARM_PAGE, ("a tap on one of Goodnight's notices doesn't ask for the Alarm page, or another alert's does", opens_alarm_page(tapped) ^ ALARM_PAGE)
for one in ALARM_PAGE:   # each by itself: with its name out of the rule, this is red
    without = re.sub(r"(?:, )?" + re.escape(one) + r"(?=[,\]])", "", tapped, count=1).replace("[, ", "[")
    assert opens_alarm_page(without) == ALARM_PAGE - {one}, ("its name out of the tap rule goes unseen", one)
opened = swift["Hearth/HearthApp.swift"]; opened = opened[opened.index(".onChange(of: alarmPage.request, initial: true) {"):]; opened = opened[:opened.index("\n        }\n")]
assert "presentedSheet = .widgetPage(.alarm, UUID())" in opened, "a tap on Goodnight's notice doesn't open the Alarm page"
print("ok   every alert shown in another's place is known, and a tap on each of Goodnight's three opens the Alarm page")
assert "content.threadIdentifier = CpBrainPushAlerts.thread" in swift["Shared/CpNotify.swift"], "a phone-made ChargePoint alert has no thread: its tap opens nothing"
thread = re.search(r'static let thread = "(\w+)"', "".join(t for t in swift.values() if "enum CpBrainPushAlerts" in t)).group(1)
pushes = {r: t["steps"][0]["push"]["aps"].get("thread-id") for r, t, _ in cases.APP_EXTRA if r.startswith("N-")}
assert pushes == {"N-CP-BRAIN": thread, "N-CP-LOCAL": thread, "N-SAFETY": None}, pushes
print("ok   every ChargePoint alert the phone makes has the thread its tap needs, and the test pushes carry it")
# Every edit sheet that asks before a swipe drops a change (#295) is tapped: Rename, and the six in EDIT_SHEETS.
asking = {f: t.count(".hearthDiscardGuard(") for f, t in swift.items() if ".hearthDiscardGuard(" in t}
assert sum(asking.values()) == len(cases.EDIT_SHEETS) + 1, ("an edit sheet with no case, or a case with no sheet", asking)
assert 'noAlarmFlag = "-tapMatrixNoAlarm"' in swift["Hearth/TapMatrixSeams.swift"] and 'arguments.contains(noAlarmFlag) { config.entityId = "" }' in swift["Hearth/TapMatrixSeams.swift"]
saves = swift["HearthCore/Sources/HearthCore/HaBrainAccount.swift"] if "HearthCore/Sources/HearthCore/HaBrainAccount.swift" in swift else open("HearthCore/Sources/HearthCore/HaBrainAccount.swift", encoding="utf-8").read()
counted = eng[eng.index("var settingsSent: Int"):][:400]
assert 'accountSend("PUT", .settings,' in saves and 'accountSend("POST", .credentials,' in saves and 'method != "GET"' in counted, "a setting saved by a closed sheet isn't seen"
endpoints = open("HearthCore/Sources/HearthCore/HaBrain.swift", encoding="utf-8").read()
assert '/phone/\\(endpoint.phonePath)' in endpoints and all(f'"/phone/{e}"' in counted for e in ("settings", "credentials")), "an account address a sheet saves to isn't counted"
print("ok   every edit sheet that asks is tapped, both ways out")
# W-LIGHTS-TILE-PENDING: the second tap is inside the pending time, and the house confirms only after it.
ttl = float(re.search(r"lightPendingTTL: TimeInterval = (\d+)", swift["HearthKit/Sources/HearthKit/LightsPending.swift"]).group(1))
light = next(w for w in cases.WIDGET_STATES if w[0] == "lights-pending")
second = light[5][0][1]["steps"][-1]
b = fn("perform"); b = b[b.index('step["tapPending"]'):]; b = b[:b.index("} else if let")]
assert set(second) == {"tapPending", "within"} and "waitingBlankTaps = was; waitingTaps = 1" in b and "Self.allCaught(was: was, taken: taken, taps: waitingTaps)" in fn("judge"), "nothing proves that the second tap landed"
assert second["within"] < ttl < light[4]["confirmAfter"], "the second tap isn't on a pending light"
# Safety alerts (#333): one case alone may see a command sent twice, that exact number, and it is watched until no Arm can still come. No
# other alarm, lock or garage command may be sent more than once.
import symptoms as judge
twice = [(g, c) for g in cases.cases() for c in g["cases"] if "secondAfter" in c["expect"]]
assert [(g["id"], c["row"], c["expect"]["count"], c["expect"]["secondAfter"], g["seed"].get("safetyAlerts")) for g, c in twice] == [("ws:alarm-safety-arm", "W-ALARM-SAFETY-ARM", 2, [20, 100], True)], twice
house = [(c["row"], c["expect"].get("count", 1)) for g in cases.cases() for c in g["cases"] if (c["expect"].get("service") or "").split(".")[0] in ("alarm_control_panel", "lock", "cover")]
assert [r for r, n in house if n != 1] == ["W-ALARM-SAFETY-ARM"] and ("W-ALARM-SAFETY-DISARM", 1) in house, house
assert {g["method"] for g in cases.cases() if g["seed"].get("safetyAlerts")} == {"testWidgetSafetyAlerts", "testNoticeDisarm"} and all(c["target"]["steps"][-1] == {"waitSinceTap": 100} for _, _, items in cases.SAFETY_STATES for c in [{"target": i[1]} for i in items])
arm = twice[0][1]["expect"]; call = {"service": arm["service"], "entity": arm["entity"]}
sent = lambda *at, **k: judge.send_problem(arm, dict({"sent": [arm["service"]] * len(at), "opens": [], "rechecks": [], "calls": [call] * len(at), "times": list(at)}, **k))
assert sent(5.0, 26.0) is None and all(sent(*at) for at in ((5.0,), (5.0, 24.9), (5.0, 105.1), (5.0, 26.0, 47.0))) and sent(5.0, 26.0, times=None), "the second Arm's time"
print("ok   the pending light: tapped again within its pending time, confirmed after it")
# The tiles' steps (#307): the words the cases tap and the log lines they rest on are the app's own.
run, look = swift["Shared/TileRunRuntime.swift"], swift["HearthKit/Sources/HearthKit/TileRun.swift"]
assert 'category: "TileRun"' in run and 'logger.notice("tile tap sends nothing: ' in run and 'logger.error("tile tap not recorded, not sent: ' in run
assert "Application Support/TileRuns" in run and "Application Support/TileRuns" in open("scripts/tap-matrix/stub_server.py").read()
assert all(f'"{w}"' in look for w in ("Turning on…", ", running", "Not sent · Try again", "Didn't run · Try again", "No answer · Check again", " may have run; not confirmed."))
tiles_ = {w[0]: w for w in cases.WIDGET_STATES if w[0].startswith(("fav-", "quick-")) and w[0] != "quick-unavailable"}
assert {r for w in tiles_.values() for r, _, _ in w[5]} == {"W-TILE-RUNNING", "W-TILE-NOTRUN", "W-TILE-UNCONFIRMED"} and len(tiles_) == 10, sorted(tiles_)
for w in tiles_.values():
    for r, t, e in w[5]:
        proven = any("appSaid" in s for s in t["steps"])
        assert r != "W-TILE-RUNNING" or proven and e["count"] == 1, ("a tap that sends nothing, with no proof that it landed", w[0])
late = [(w[0], w[4].get("serviceMode"), w[5][0][1]["steps"], w[5][0][2]) for w in tiles_.values() if w[0].startswith("quick-late")]
assert {m for _, m, _, _ in late} == {"late", "late-fail"} and all("appSaid" in s[-1] and s[-2].get("within") == 8.0 and e["count"] == 1 for _, _, s, e in late), ("QA-270: a tap right after a late end is proven and sends nothing", late)
import re as re_
late_s = float(re_.search(r"SERVICE_LATE_S = ([\d.]+)", open("scripts/tap-matrix/stub_server.py").read())[1])
assert late_s + 3 == 8.0 and late_s == float(re_.search(r"serviceLate: TimeInterval = ([\d.]+)", open("HearthTapMatrixTests/TapMatrixEngine.swift").read())[1]), "the late answer and the 3 s rest make the 8 s"
print("ok   the tiles' running, not run and not confirmed cases tap the app's own words, and prove each tap that sends nothing")
# A run stopped while the record is locked: teardown frees it before it deletes the Simulator, or the folder keeps it from going.
session = open("scripts/tap-matrix/sim_session.sh", encoding="utf-8").read()
end = session[session.index("\nteardown)"):]
assert end.index("      free_tiles ") < end.index('simctl shutdown "$each"') < end.index('simctl delete "$each"')
import shutil, subprocess, tempfile
free = session[session.index("free_tiles() {"):]; free = free[:free.index("\n}\n") + 3]
with tempfile.TemporaryDirectory() as d:
    held = os.path.join(d, "group", "Library/Application Support/TileRuns"); os.makedirs(held)
    open(os.path.join(held, "record"), "w").close(); os.chmod(held, 0o500)
    shutil.rmtree(d, ignore_errors=True)
    assert os.path.isdir(held) or os.geteuid() == 0, "the locked folder didn't keep it from going: this test proves nothing"
    if os.path.isdir(held):
        assert subprocess.run(["bash", "-c", "log() { echo \"$*\"; }\n" + free + 'free_tiles "$1"; free_tiles "$1/none"', "-", d], capture_output=True, text=True).stdout == ""
        shutil.rmtree(d)
    os.makedirs(d, exist_ok=True)
print("ok   a tile record left locked by a stopped run is freed before its Simulator is deleted")
# Review of d140f8d2: where the evidence rules (tested in testSelfEvidence) are used.
def fun(name): b = eng[eng.index(f"func {name}("):]; return b[:b.index("\n    }\n")]
for f in ("judge", "judgeLock", "judgeApp", "judgeOverdue"):   # every verdict that can pass a tap: one rule, after the last read of the log
    b = fun(f)
    if f == "judge":   # the same rule, with what the case itself switched on the way as the count it declares (a tile that waits, #290)
        b, n = re.subn(r"outcome: outcome,\n +expect: Self\.counting\(expect, openings: tileOpenings\?\.sent\),", "outcome: outcome, expect: expect,", b); assert n == 1, n
    assert b.count("sealed = verdictFault(gid: gid, row: row, target: target, outcome: outcome, expect: expect,") == b.count("verdictFault(") == 1 and "Self.sealFault(" not in b, f
    assert b.index("last = provenLog(since: seq)") < b.index("verdictFault(") < b.index("if sealed != nil { pass = false }") < b.rindex("record(gid:"), f
    assert "facts: facts(tapped: " in b[b.rindex("record(gid:"):] and "log: last," in b[b.rindex("record(gid:"):], (f, "the record can't judge its passes again")
    assert "pass = true" not in b[b.index("verdictFault("):] and "pass = " not in b[b.index("if sealed != nil { pass = false }") + 34:].replace("pass: pass", ""), f
b = fun("verdictFault"); assert all(x in b for x in ("return setupFault ??", "?? Self.crashFault(", "?? Self.sealFault(", "?? Self.undeclared(", "judgedTap = JudgedTap("))
judges = [n for n in re.findall(r"func (\w+)\(", eng) if n.startswith("judge")]
assert sorted(judges) == ["judge", "judgeApp", "judgeLock", "judgeMoved", "judgeOverdue"], judges
passes = re.findall(r"record\(gid: gid, row: ([^,]+), [^\n]*pass: true", eng)
assert passes == ['"DISCOVERY"', '"DISCOVERY"', '"DISCOVERY"', '"PROBE"'], passes   # no other result can pass without a judge
assert eng.count("Self.setupSend(") == 1 and eng.count("mark(since: ") == 11 and "caseSeq = seq; setupFault = nil" in fun("runCase") and "caseSeq = seq; setupFault = nil" in fun("runApp")
print("ok   evidence: the five judges, and only they, pass a tap, each by the one rule for what it may send")
# Each case starts where the last read of the log ended (review of 7f18434f, C): stubSeq() alone is only for a
# method's first case, an alarm reset and the probes, which judge nothing.
starts = {n: fun(n).count("caseStart()") for n in ("runCase", "discover", "runLiveActivity", "runApp", "runDeepLinks", "finish")}
assert starts == {"runCase": 1, "discover": 3, "runLiveActivity": 2, "runApp": 1, "runDeepLinks": 1, "finish": 1}, starts
names = [(m.start(), m.group(1)) for m in re.finditer(r"\n    (?:private |static )*func (\w+)", eng)]
readers = {[n for at, n in names if at < m.start()][-1] for m in re.finditer(r"stubSeq\(\)", eng)}
assert readers == {"stubSeq", "quietLog", "seedStage", "caseStart", "sentWhile", "runProbe", "runWidget", "mark", "resetAlarm", "run", "setUpStart"}, (readers, "a case that starts at a new read of the log")
b = fun("caseStart"); assert b.count("settledLog(since: tap.seq)") == 1 and "heardTo = now.readable ? now.end : stubSeq()\n        return heardTo" in b and "record(gid: tap.gid, row: tap.row" in b
v = fun("verdictFault"); assert v.index("Self.undeclared(") < v.index("?? last.unproven"), "a wrong command could be taken for a case that wasn't judged"
assert fun("provenLog").index('stubPost("/_stub/probe"') < fun("provenLog").index("/_stub/log?since="), "the log is read before the probe"
assert fun("finish").index("caseStart()") < fun("finish").index("silentSetup") < fun("finish").index("TAPMATRIX-END")
# A connection without a request after a verdict: charged by when it was opened, none lost while it is open, none unsaid.
assert "judged: tap.log.entries.count, open: open)" in b and "?? silent.tapFault ??" in b and b.index("silent.tapFault") < b.index("say(silent, fault: silent.stepFault") < b.index("heardTo = now.readable")
s = fun("settledLog"); assert 'answer?["waiting"] as? Int ?? 1' in s and "!log.readable || open == 0 || Date() > until" in s and "silentSetup" not in fun("record")
w = fun("write"); assert 'entry["setup"] = silentSetup; silentSetup = []' in w and w.index("silentSetup") < w.index("written += 1") and "silentSetup.append(note)" in fun("say")
f = fun("setUpStart"); assert "settledLog(since: heardTo)" in f and "silent.setupFault ?? silent.stepFault" in f and "guard let tap = judgedTap else { return setUpStart() }" in b and fun("run").index("heardTo = stubSeq()") < fun("run").index("runGroup(group)")
silent_s = int(re.search(r"^SILENT_S = (\d+)", open("scripts/tap-matrix/stub_server.py").read(), re.M)[1]); assert float(re.search(r"silentLimit: TimeInterval = (\d+)", eng)[1]) > silent_s, "asked for less long than the stub waits"
# What the readers of the results make of it: the field "setup" (a result's, the end line's) changes nothing, the set-up's own row fails the run.
import importlib; sys.path.insert(0, "scripts/tap-matrix"); mr, cr, st = (importlib.import_module(n) for n in ("method_results", "ci_runs", "stop_rule"))
def reads(end=None, *rows):
    rows = [dict(r, n=i + 1) for i, r in enumerate(rows)]; bad = sum(r["result"] == "failed" for r in rows)
    end = dict({"method": "testX", "count": len(rows), "failed": bad, "unexpected": bad, "launches": 1}, **(end or {}))
    return mr.reconcile("testX", ["TAPMATRIX-RESULT " + json.dumps(r) for r in rows] + ["TAPMATRIX-END " + json.dumps(end)], [json.dumps(r) for r in rows], 65 if bad else 0)
fine = {"group": "g", "row": "R", "result": "passed", "detail": "sent"}; said = ["1 connection(s) without a request, opened 0.98 s after Hearth's start; Hearth read the home after them: true"]
assert reads(None, fine)[1] == [] and reads({"setup": said}, dict(fine, setup=said))[1] == [], "the set-up's note is taken for a fault"
own = {"group": "g", "row": "*", "target": "set-up", "result": "failed", "detail": "LOG FAULT: not judged: 1 connection(s) of the set-up brought no request, and Hearth didn't read the home after them"}
assert reads(None, fine, own)[1] == [] and cr.NOT_JUDGED.match(own["detail"]) and not st.said_wrong([own]) and not st.said_wrong([dict(own, setup=said)]), "the set-up's row isn't read as it is"
def recorded(*rows):   # record.py itself, in a repository of its own: a full, clean run of one case
    with tempfile.TemporaryDirectory() as d:
        put = lambda path, x: (os.makedirs(os.path.dirname(f"{d}/{path}"), exist_ok=True), open(f"{d}/{path}", "w").write(x if isinstance(x, str) else json.dumps(x)))
        for n in ("record", "symptoms", "tile_times"): put(f"scripts/tap-matrix/{n}.py", open(f"scripts/tap-matrix/{n}.py").read())
        put("docs/tap-matrix/intent-table.json", {"rows": [{"id": "R", "flag": "OK"}]}); put("docs/tap-matrix/intent-table.md", "t"); put("docs/tap-matrix/known-failing.json", {"rows": {}})
        put("docs/tap-matrix/cases.json", {"groups": [{"id": "g", "method": "testX", "cases": [{"id": "g#0", "row": "R"}]}], "notAutomated": {}})
        git = lambda *a: subprocess.run(["git", "-C", d, "-c", "user.name=t", "-c", "user.email=t@e", *a], check=True, capture_output=True, text=True).stdout.strip()
        git("init", "-q"); git("add", "-A"); git("commit", "-qm", "x"); sha, h = git("rev-parse", "HEAD"), "a" * 64
        rows = [dict(r, n=i + 1, method="testX") for i, r in enumerate(rows)]
        put("o/r", "".join(json.dumps(r) + "\n" for r in rows)); put("o/m", {"method": "testX", "rc": 0, "watchdog": False, "stored": len(rows), "faults": 0}); put("o/e", "testX\n")
        put("o/c", {"anchors": 1, "unmapped": 0, "stagesCovered": 1, "problems": []}); put("o/k", {"clean": True})
        put("o/b", {"builtFrom": sha, "tree": git("rev-parse", "HEAD^{tree}"), "app": h, "widgets": h, "testBundle": h})
        subprocess.run([sys.executable, "-I", f"{d}/scripts/tap-matrix/record.py", "--sha", sha, "--results", f"{d}/o/r", "--coverage", f"{d}/o/c", "--out", f"{d}/o/out", "--build", f"{d}/o/b",
                        "--mode", f"{d}/o/k", "--methods", f"{d}/o/m", "--expected-methods", f"{d}/o/e"], capture_output=True, text=True)
        out = json.load(open(f"{d}/o/out")); return out["result"], [x["target"] for x in out["harnessFaults"]]
good = dict(fine, case="g#0", target="a", outcome="noop", facts={"sent": [], "opens": [], "rechecks": []})
assert recorded(good) == ("passed", []) == recorded(dict(good, setup=said)), (recorded(good), "the set-up's note changes the record")
assert recorded(good, own) == ("failed", ["set-up"]), "a set-up row that failed let the record pass, though every method ended with 0"
print("ok   evidence: a connection of the set-up without a request is kept beside the result and changes no verdict; the set-up's own row fails the record")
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
assert [c["row"] for c in seeds["la:08-offer-snoozes-unknown"]["cases"]] == ["LA-08-SECOND", "LA-04-ACCEPT"]
# QA-105: "Update Hearth" leads to Hearth's own TestFlight page, the whole address.
invite = re.search(r'hearthTestFlightInvite = URL\(string: "([^"]+)"\)', swift["HearthKit/Sources/HearthKit/Home/UpdateSource.swift"])[1]
assert [c["expect"]["url"] for c in seeds["cpb:X-update-hearth"]["cases"]] == [invite], "another page than the app's own invite"
# F-105 Q5 (QA-104): an unknown snooze count draws Snooze, never Leave, on all three cards.
for card in ("cpw", "la", "di"): assert {c["target"].get("label") for c in seeds[card + ":08-offer-snoozes-unknown"]["cases"]} == {"Accept now", "Snooze"}, card
try: cases.lock_keys("la:x", ["Accept now", "Leave"], [("R", k("Leave"), {})]); raise AssertionError("an untapped key")
except SystemExit: pass
for w in cases.STAMPED: assert [key for key in seeds["w:" + w]["gated"] if key["row"] == "W-ALL-STAMP" and key["texts"] == ["Checked", "Checking"]], w
assert len(cases.STAMPED) == 8
# QA-430, two questions apart. (1) A tap on a step that is over sends nothing: the step is still drawn past its 10 s, its answer
# tapped. (2) When it closes by itself: measured, up to 180 s. After either, every key the stage draws does what the live stage's does.
live = {c["target"]["label"]: c["expect"] for c in seeds["la:04-offer"]["cases"] if c["target"].get("kind") == "key"}
opened = [{"tap": "Accept now"}, {"wait": 1.6}, {"expectDrawn": [cases.ACCEPT_STEP["all"][0], "Not yet"]}]
closed = {"closesIn": {"gone": ["Not yet", cases.ACCEPT_STEP["all"][0]], "within": 180}}
got = [(c["row"], c["target"]["steps"], c["expect"]) for c in seeds["la:04-offer:stale"]["cases"]]
over = dict(cases.expect("closes"), absent=[cases.ACCEPT_STEP["all"][0]])
nothing = {"mark": True, "sent": []}
assert got == [("LA-X-STALE", opened + [{"lateTap": "Accept now"}], over), ("LA-X-STALE", opened + [closed], over)] + [
    ("LA-X-STALE", opened + [closed, nothing, {"tap": k_}], live[k_]) for k_ in cases.LA_STAGE_KEYS["04-offer"]], got
# A charging card has no deadline, so iOS gets its redraw time another way there: its question closes by itself too, then Stop asks again (a1d5375).
alone = seeds["la:23-charging:closes"]
assert alone["method"] == "testLiveActivityStaleCharging" and alone["seed"]["stage"] == "23-charging" and [(c["row"], c["target"]["steps"], c["expect"]) for c in alone["cases"]] == [
    ("LA-X-STALE", [{"tap": "Stop"}, {"wait": 1.6}, {"expectDrawn": [cases.STOP_STEP["all"][0], "Not yet"]},
                    {"closesIn": {"gone": ["Not yet", cases.STOP_STEP["all"][0]], "within": 180}}, nothing, {"tap": "Stop"}], cases.STOP_STEP)], alone
late = [c for gid, g in seeds.items() if gid.startswith("la:") and gid.endswith(":stale") and gid != "la:04-offer:stale" for c in g["cases"]]
assert len(late) == 8 == len(cases.LA_EXPIRED_MORE)
for c in late:   # opened, tapped late (nothing sent up to the mark), closed by that tap, then the key
    s_ = c["target"]["steps"]
    assert [next(iter(x)) for x in s_] == ["tap", "wait", "expectDrawn", "lateTap", "closesIn", "mark", "tap"] and s_[5] == nothing, c
    assert s_[3]["lateTap"] in ("Leave", "Accept", "Rejoin", "10 min", "I'm done", "Stop") and s_[4]["closesIn"]["within"] == 12 and "Not yet" in s_[4]["closesIn"]["gone"], c
print("ok   LA-X-STALE: a late tap sends nothing, the close is timed, and each key then acts as on the live stage")
# A key's word tapped again is the step's answer, so the step must be seen first (LA-17-LEAVE, 2026-12-22): on the Lock
# Screen by the case itself, elsewhere by the engine. Only an early tap can't wait: "Tap again" then proves the step.
def unseen(steps):
    """The taps of a word already tapped, with no step seen drawn since the tap before."""
    tapped, seen, out = set(), False, []
    for i, s in enumerate(steps):
        if "Not yet" in s.get("expectDrawn", []) or "waitKey" in s: seen = True   # Keep charging has no step: its key is back, looked for
        if "closesIn" in s: tapped = set()   # the step is seen gone: the word is the stage's own key again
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
        assert unseen(steps) == [], (gid, c["row"], steps)
        if early: assert steps[1:3] == [{"wait": 0.15}, {"tapWhere": "Snooze"}] and (c["expect"]["outcome"] == "early" if len(steps) == 3 else steps[3] == {"wait": 1.6} and "Tap again" in steps[4]["expectDrawn"]), c
        if not gid.endswith(":every-read"): again += len([s for s in steps if "tap" in s]) > len({s["tap"] for s in steps if "tap" in s})
assert again == 46, again   # two of them: Keep charging, twice (LA-21-KEEP); two the Accept before a held key; two: the ring of Stop (QA-366); one: Stop after its question closed by itself (QA-430)
# The harder home (every read a new state) taps and judges exactly what the usual one does, for every command that runs, fails or gets no answer.
for gid, g in seeds.items():
    if not gid.endswith(":every-read"): assert "times" not in g["seed"], gid; continue
    usual = seeds[gid.removesuffix(":every-read")]
    assert g["seed"]["times"] == "every-read" and all(g["seed"].get(k) == usual["seed"].get(k) for k in ("stage", "commandMode", "keys", "cardFrom")), gid
    held = {"orKeys": True} if ":held:" in gid else {}   # its card may have read the newer state already
    assert [(c["row"], c["target"], c["expect"]) for c in g["cases"]] == [(c["row"], c["target"], {**c["expect"], **held}) for c in usual["cases"]] and all("orKeys" not in c["expect"] for c in usual["cases"]), gid
for gid, g in seeds.items():   # only Hearth's own record tells a held tap from one that missed: every such case asks for it, and no other does
    for c in g["cases"]: assert (c["expect"].get("held") is True) == (":held:" in gid), gid
moving = {gid.removesuffix(":every-read") for gid in seeds if gid.endswith(":every-read")}
assert moving == {gid for gid, g in seeds.items() if not g.get("proofOnly") and re.fullmatch(r"la:(?!21-not-charging:again)[^:]+:(slow|fail|lost|held)(:\w+)?", gid)}, moving
assert [gid for gid, g in seeds.items() if g.get("proofOnly") and re.fullmatch(r"la:[^:]+:(slow|fail|lost|held)(:\w+)?", gid)] == ["la:23-charging:slow:ring"], "a proof-only command without its harder home"
# A card is started in the waitlist only, so a stage outside it is reached from one inside (cpLiveShouldStart), on the Lock Screen and the island.
for gid, g in seeds.items():
    if g["surface"] in ("cp-lock", "cp-island", "cp-compact"):
        assert g["seed"].get("cardFrom") == (None if g["seed"].get("liveSeam") else cases.CARD_FROM.get(g["seed"]["stage"])), gid
    else: assert "cardFrom" not in g["seed"], gid
    if "cardFrom" in g["seed"]:   # the real stage is told from the hold by its keys: each key of the hold is the stage's own or proven absent
        own, hold = g["seed"]["cardKeys"], cases.LA_STAGE_KEYS[g["seed"]["cardFrom"]]
        assert own == (["Charging"] if g["seed"].get("stopTarget") == "no-charger" else cases.LA_STAGE_KEYS[g["seed"]["stage"]]) != hold and set(hold) - set(own) and set(hold) - set(own) - set(g["seed"].get("keys", [])) <= set(g["seed"]["cardNot"]) and not set(own) & set(g["seed"]["cardNot"]), gid
assert "guard case .inLine = state.waitlist else { return false }" in open("HearthCore/Sources/HearthCore/CpLiveActivityDecision.swift", encoding="utf-8").read(), "the app's rule for starting a card changed"
tap, wait, seen_ = {"tap": "Leave"}, {"wait": 1.6}, {"expectDrawn": ["Tap Leave again", "Not yet"]}
assert unseen([tap, wait, tap]) == [2] and unseen([tap, seen_, tap, wait, tap]) == [4] and unseen([tap, wait, seen_, tap]) == []
# Lock and Unlock swapped in the card would be seen only by what each key sends: each has a case that taps it and judges its command.
for row, label, service in (("W-LOCK-LOCK", "Lock Front Door", "lock.lock"), ("W-LOCK-UNLOCK", "Unlock Front Door", "lock.unlock")):
    assert any(c["row"] == row and c["target"].get("steps") == [{"tap": label}] and c["expect"].get("outcome") == "sends" and c["expect"].get("service") == service
               for g in seeds.values() for c in g["cases"]), f"no case taps {label} and judges {service}"
# An engine skips a step it doesn't know, in silence: every step type must be one that its surface's own engine reads.
import re
engine = open("HearthTapMatrixTests/TapMatrixEngine.swift", encoding="utf-8").read()
def reads(name):
    body = engine[engine.index(f"    private func {name}("):]; body = body[:body.index("\n    }\n")]
    return set(re.findall(r'step\["(\w+)"\]', body))
lock, other = reads("runLiveActivity"), reads("perform")
assert lock == {"tap", "wait", "mark", "expectDrawn", "tapWorking", "leftOf", "waitKey", "within", "reveal", "timeUp", "thenKeys", "tapOld", "tapWhere", "lateTap", "closesIn"} and "waitDrawn" in other and "expectDrawn" not in other, (lock, other)
for gid, g in seeds.items():
    for c in g["cases"]:
        steps = c["target"].get("steps") or []
        for i, s in enumerate(steps):
            if "again" in s: assert set(s) == {"tap", "again", "drawn"} and s["again"] is True and s["drawn"] and g["surface"] == "widget", ("a marked second tap says something else", gid, c["row"]); s = {"tap": s["tap"]}
            if "waitLabels" in s: assert set(s) <= {"waitLabels", "rows", "never"} and (s.get("rows") or s == cases.DISARM_SAYS) and g["surface"] == "widget", (gid, c["row"]); s = {"waitLabels": s["waitLabels"]}
            if "notice" in s: assert set(s) - {"sent"} <= reads("tapNotice") | {"notice"} and s is steps[-1], ("a notice's step says something nobody reads", gid, c["row"]); s = {"notice": s["notice"]}
            if "tapWhere" in s and g["surface"] == "cp-lock":   # a tap where another key stood, on the question that has just taken its place
                assert set(s) == {"tapWhere"} and s["tapWhere"] == "Snooze" and i == 2 and steps[:2] == [{"tap": "Accept now"}, {"wait": 0.15}] and c["row"] in ("LA-11-EARLY", "LA-12-ACCEPT", "LA-12-NOTYET"), (gid, c["row"])
            if "timeUp" in s:   # QA-429: from the live card's keys to the ended one's
                assert i == 0 and g["surface"] == "cp-lock" and s["timeUp"] == g["seed"]["keys"] and s["thenKeys"] == cases.LA_STAGE_KEYS[g["seed"]["endsAs"]] != s["timeUp"] and s["within"] == 180, (gid, c["row"])
                assert set(s) - {"tapOld"} == {"timeUp", "thenKeys", "within"} and (s["tapOld"] in s["timeUp"] and s["tapOld"] not in s["thenKeys"] and len(steps) == 1 and c["expect"] == {"outcome": "expired", "all": s["thenKeys"]} if "tapOld" in s else steps[1:] == [{"tap": "Leave"}]), (gid, c["row"]); s = {"timeUp": s["timeUp"]}
            if "waitKey" in s and ":held:" in gid:   # an Accept sent and through, then another key that must be held
                assert steps[-3:] == [{"waitKey": s["waitKey"], "within": 30}, cases.SENT("accept"), {"tap": s["waitKey"]}] and s["waitKey"] in ("Leave", "Snooze") and steps[i - 2] == {"tap": "Accept now"} and c["expect"]["outcome"] == "busy", (gid, c["row"]); s = {"waitKey": s["waitKey"]}
            if "waitKey" in s and set(s) != {"waitKey"}: assert "wait" in steps[i - 1] and steps[i - 2] == {"tap": s["waitKey"]} == steps[-1] and s["within"] <= 240, ("a key waited for is tapped again", gid, c["row"]); s = {"waitKey": s["waitKey"]}
            if "within" in s: assert g["surface"] != "cp-lock" and set(s) in ({"tap", "within"}, {"tapPending", "within"}) and i, ("within limits a tap after another", gid, c["row"]); s = {k: v for k, v in s.items() if k != "within"}
            if "seen" in s: assert set(s) == {"tapTwice", "apart", "seen"} and s["apart"] == cases.APART and s["seen"] == "Stop Garage" == steps[-1].get("waitDrawn") and gid in ("ws:garage-double-open", "ws:garage-double-close") and steps[i + 2].get("want") == "held", ("only Stop is waited for between two taps", gid, c["row"]); s = {k: v for k, v in s.items() if k != "seen"}
            if "tapTwice" in s: assert set(s) - {"nth", "slots"} == {"tapTwice", "apart"} and 0.3 <= s["apart"] < 0.7 and (c["expect"].get("count") == 1 or c["expect"].get("quiet") is True), ("two taps, one command at most", gid, c["row"]); s = {"tapTwice": s["tapTwice"]}
            if "sinceTap" in s: assert gid.startswith("ws:thermo-double-") and s["sinceTap"] is True and steps[i - 1] == {"tap": s["tapWhenRead"][0]} and s["entity"] == cases.HALLWAY, ("only the row that the tap before asks for is tapped blind after a tap", gid, c["row"])
            if "tapWhenRead" in s: assert set(s) - {"sinceTap", "picture", "fromRead", "readIn"} == {"tapWhenRead", "entity", "delay"} and ("picture" in s) == (gid == "ws:alarm-own-arm") and ("fromRead" in s) == ("readIn" in s) == (gid == "ws:alarm-siren") and ("sinceTap" in s or "stub" in steps[i - 1]) and "newKey" in steps[i + 1], ("a blind tap follows the change it waits for, and is judged at once", gid, c["row"]); s = {"tapWhenRead": s["tapWhenRead"]}
            if "newKey" in s: assert set(s) == {"newKey", "after", "want", "service"} | ({"said", "entity", "sent", "list", "lands"} if gid.startswith("ws:thermo-double-") else {"arm", "list"} if gid in ("ws:alarm-own-arm", "ws:alarm-siren") else set()) and any(k in steps[i - 1] for k in ("tap", "tapTwice", "tapWhenRead", "times")), ("a new key is judged right after its tap", gid, c["row"]); s = {"newKey": s["newKey"]}
            if "missed" in s:   # what a missed second tap may leave behind is what the case itself lets both taps send
                e = c["expect"]; now = [e["service"]] if s.get("times") == 2 else []
                assert gid in ("ws:garage-double-open", "ws:garage-double-close", "ws:garage-double-old") and "tapTwice" in steps[i - 1] and s["missed"] == now and (now or not any("sent" in x and x["sent"] for x in steps)), ("a missed second tap excuses a command", gid, c["row"]); s = {k: v for k, v in s.items() if k != "missed"}
            if "times" in s: assert set(s) <= {"appSaid", "times", "gapFrom"} and s["times"] == 2 and "tapTwice" in steps[i - 1], ("two log lines are a double tap's", gid, c["row"]); s = {"appSaid": s["appSaid"]}
            if "alertSaid" in s: assert set(s) == {"alertSaid", "lookFor", "never"} and "tap" in steps[i - 1], ("a notification is looked for right after the tap it is about", gid, c["row"]); s = {"alertSaid": s["alertSaid"]}
            if "appSaid" in s: assert any(k in steps[i - 1] for k in ("tap", "tapTwice")) or "times" in steps[i - 1], ("the app's log is read right after the tap it is about", gid, c["row"])
            kind = set(s) - {"sent"} - ({"above", "nearestTo", "leftOf"} if "tapText" in s and g["surface"] == "cp-widget" else set()) - ({"leftOf"} if "tapWorking" in s else set()) - ({"atRest"} if "tapText" in s and g["surface"] == "widget" else set()) - ({"service", "refusal"} if "tapHeld" in s else set()) - ({"at"} if "appTap" in s else set()) - ({"part", "movesIn", "calendar", "notifies", "asks", "to"} if "settingTap" in s else set()) - ({"is"} if "settingRead" in s else set())   # each beside the step it qualifies
            assert kind <= (lock if g["surface"] == "cp-lock" else other) and len(kind) == 1, (gid, c["row"], s)
            if "expectDrawn" in s: assert i and "wait" in steps[i - 1], ("expectDrawn looks for 3 s only: wait first", gid, c["row"])
# The look for Stop between two taps never keeps the second one back: no way out before it, no other wait, and looks only while `mayLook` says so.
def pause_fault(e):
    two = e[e.index('step["tapTwice"] as? String'):e.index('step["restCard"] as? Bool')]; between = two[two.index("let one = Date()"):two.index("tap(then)")]
    look = e[e.index("    private func pause("):]; look = look[:look.index("\n    }\n")]
    if "return false" in between or "seenNote = pause(apart, orUntil: key, since: one, in: frame)" not in between: return "the second tap isn't always made"
    if look.count("Thread.sleep") != 1 or "Thread.sleep(forTimeInterval: Self.restOfPause(seen: seen, looked, of: apart))" not in look: return "it waits for something else"
    if "while !seen, Self.mayLook(Date().timeIntervalSince(one), within: apart) {" not in look: return "a look is begun too late, or after Stop was seen"
assert pause_fault(engine) is None, pause_fault(engine)
for old, new in (("                    let second = Date()\n", "                    guard seenNote != nil else { return false }\n                    let second = Date()\n"), ("while !seen, Self.mayLook(Date().timeIntervalSince(one), within: apart) {", "while !seen {"),
                 ("Self.restOfPause(seen: seen, looked, of: apart)", "apart"), ("while !seen, Self.mayLook(", "while Self.mayLook(")):
    assert engine.count(old) == 1 and pause_fault(engine.replace(old, new)), ("a planted fault passes", old)
# Two taps too far apart: a run may go on after it, so a late command is waited for before either log is read, as long as a verdict waits for one.
def apart_fault(e):
    s = e[e.index("guard Self.isDoubleTap(gap) else {"):]; s = s[:s.index("return false")]
    if "Thread.sleep(forTimeInterval: Self.sendWait + 2.5)" not in s or "outcome == \"sends\" ? 2.5 : 1.2" not in e: return "nobody waits for a late command"
    if not 0 < s.find("Thread.sleep") < s.find("let began = appSaid(") < s.find("Self.apartWords(gap, appLog: began)"): return "Hearth's log is read too early, or not at all"
assert apart_fault(engine) is None, apart_fault(engine)
for old, new in (("Thread.sleep(forTimeInterval: Self.sendWait + 2.5)\n", "\n"), ("Self.apartWords(gap, appLog: began)", "Self.apartWords(gap, appLog: [])")): assert engine.count(old) == 1 and apart_fault(engine.replace(old, new)), ("a planted fault passes", old)
import repeats
words = "TIMING: the two taps were %.2f s apart, not %.1f to %.1f s"
assert engine.count(words) == 1 and repeats.APART.fullmatch(words % (1.92, 0.3, 1.0)) and repeats.LIMIT == 2, "repeats.py doesn't know the words any more"
# Keys that take another's place (QA-273): every such case starts at rest, whatever the one before it left, before its first tap or change; its
# timing is judged by the engine's one rule, 0.1 s clear of the app's own second; no such case asks for a card's own read, which could draw a key again.
fresh = [(gid, c, c["target"]["steps"]) for gid, g in seeds.items() for c in g["cases"] if any("newKey" in s for s in c["target"].get("steps") or [])]
assert {gid for gid, _, _ in fresh} == {"ws:garage-double-open", "ws:garage-double-close", "ws:alarm-double-check"} | {f"ws:{d[0]}" for d in cases.DOUBLE_TAPS + cases.THERMO_DOUBLE_TAPS} | {"ws:alarm-disarm-back"}, sorted({gid for gid, _, _ in fresh})
for gid, c, steps in fresh + [(gid, c, c["target"]["steps"]) for gid in ("ws:garage-double-old",) for c in seeds[gid]["cases"]]:
    rest = steps.index({"restCard": True})
    held_first = {"ws:lock-double-check": ("Lock Front Door", 33, "lock.lock"), "ws:garage-double-check": ("Close Garage", 63, "cover.close_cover")}.get(gid)
    assert rest == 0 or steps[:rest] == cases.OLD_READING or held_first and steps[:rest] == [{"tap": held_first[0]}, {"wait": held_first[1]}, cases.SENT(held_first[2])], ("something is done before the card is at rest", gid, steps[:rest])
    assert "due" not in json.dumps(steps), ("a card's own read may draw a key again", gid)
window = float(re.search(r"widgetDoubleTapWindow: TimeInterval = ([\d.]+)", "".join(swift[f] for f in swift if f.startswith("HearthKit/Sources/"))).group(1))
held, free = (float(re.search(rf"\b{n} = ([\d.]+)", engine[engine.index("static let newKeyHeld"):]).group(1)) for n in ("newKeyHeld", "newKeyFree"))
assert window == 1.0 and (held, free) == (0.9, 1.1), (window, held, free)
rested = engine[engine.index("    private func restCard("):]; rested = rested[:rested.index("\n    }\n")]
assert float(re.search(r"restLook: TimeInterval = ([\d.]+)", engine).group(1)) > free and "tap(" not in rested, "the look at rest is no longer than the app's second, or taps"
assert 'StepTiming.mark("key.double-tap", action)' in swift["Shared/AlarmLiveSnapshot.swift"], "Hearth doesn't log a refused new key in these words"
assert 'StepTiming.mark("choice.double-tap")' in swift["Shared/ClimateInlineIntents.swift"], "Hearth doesn't log a refused choice in these words"
# "Check again" and the choices write no mark of their own tap: after them a new key's age counts from its drawing, or the read that brought it.
# The four of 2026-12-24 (#359): each with the one tap it is there to catch, and each fault it could have refused here.
def new_key_fault(gid, c):
    s, e = c["target"]["steps"], c["expect"]; at = next(i for i, x in enumerate(s) if "newKey" in x); key, two = s[at], s[at - 1]
    if str(two.get("tapTwice", "")).startswith("Check again") and key["after"] != "drawn": return "judged from a tap that leaves no mark"
    if gid not in FOUR: return None
    first, service, after, entity, said, change = FOUR[gid]
    if entity:
        if s[at - 2] != {"tap": first} or two.get("tapWhenRead", [None])[0] != first or two.get("sinceTap") is not True or two.get("entity") != entity: return "not a tap on " + first + " and a blind one in its row"
        if not two["delay"] < 0.9 - 0.5 or key.get("list") is not True: return "too late for the row's first second, or its list isn't kept"
        if s[1:at - 2] != [{"standIn": entity}]: return "the home isn't proven to be the stand-in before the first tap"
        if key.get("lands") != LANDS[gid]: return "nobody looks where the second tap fell"
    elif two.get("tapTwice") != first or two["apart"] != cases.APART: return "not a double tap on " + first
    if (key["want"], key["after"], key["service"]) != ("held", "drawn", service): return "the new key isn't judged as held"
    if key.get("said") != said or key.get("entity") != entity or key.get("sent") != ([service] if entity else None): return "the choice's own mark, read or possible command is missing"
    if change is not None and s[at - 2] != change: return "the house didn't do it: the new key would be another"
    if s[at + 1:] != [{"waitDrawn": after}] + ([{"landed": True}] if entity else []): return "nobody looks whether it is still there"
    if e.get("outcome") != "drawn" or e.get("quiet") is not True: return "a command would pass"
LANDS = {"ws:thermo-double-mode": "^Set mode to ", "ws:thermo-double-fan": "^Set fan to On$"}
FOUR = {"ws:lock-double-check": ("Check again Front Door", "lock.unlock", "Unlock Front Door", None, None, cases.HOUSE(cases.LOCK, "locked")),
        "ws:garage-double-check": ("Check again Garage", "cover.open_cover", "Open Garage", None, None, cases.HOUSE(cases.GARAGE, "closed")),
        "ws:thermo-double-mode": ("Mode, Heat", "climate.set_hvac_mode", "Set mode to Cool", cases.HALLWAY, "STEP choice.double-tap", None),
        "ws:thermo-double-fan": ("Fan, Auto", "climate.set_fan_mode", "Set fan to On", cases.HALLWAY, "STEP choice.double-tap", None)}
assert FOUR.keys() <= {gid for gid, _, _ in fresh} and [x for x in (new_key_fault(gid, c) for gid, c, _ in fresh) if x] == [], [(gid, new_key_fault(gid, c)) for gid, c, _ in fresh]
def spoilt(c, change):
    c = json.loads(json.dumps(c)); s = c["target"]["steps"]; at = next(i for i, x in enumerate(s) if "newKey" in x); change(c, s, at); return c
# A Disarm nobody answered (QA-500): both methods, six cases, each of them with one Disarm of its own at most before what is judged.
back = {gid: g for gid, g in seeds.items() if gid.startswith("ws:alarm-disarm-")}; ONCE = cases.SENT("alarm_control_panel.alarm_disarm")
assert [(g["method"], len(g["cases"])) for g in back.values()] == [("testDisarmBack", 3), ("testDisarmBackGuards", 3)] and all(g["seed"]["haPatch"] == {cases.ALARM: {"state": "armed_home"}} for g in back.values())
a1, a2, old, b, off, e_ = [(c["target"]["steps"], c["expect"]) for g in back.values() for c in g["cases"]]
for s, e in (a1, a2, old): assert e == {"outcome": "sends", "service": "alarm_control_panel.alarm_disarm", "entity": cases.ALARM, "count": 1} and "Arm home" not in json.dumps(s), e
for s, e in (off, e_): assert e == {"outcome": "drawn", "all": ["Arm home"], "absent": ["Disarm, ", "Try again: Disarm", "Check again: ", "No answer from the alarm"], "quiet": True}, e
for s, _ in (a1, a2, b, off, e_): assert s[:8] == cases.DISARM_UNANSWERED and s[5]["stub"]["serviceMode"] == "down" and s.count(ONCE) == 1 == sum("mark" in x for x in s), s
assert b[1] == {"outcome": "reads"} and b[0][8:] == [ONCE, cases.CHECK_PANEL, {"wait": 6}, cases.CHECK_PANEL] and not any("stub" in x for x in b[0][8:]), "the home must stay away"
assert a1[0].index(ONCE) > a1[0].index({"wait": 1.5}) and a1[0][-1]["want"] == "free" and a2[0][-1]["want"] == "sends" and a2[0][-3:-1] == [{"waitDrawn": cases.DISARM}, cases.TAP_AGAIN(cases.DISARM, "triggered", "No answer yet", "Disarm")], "the siren's Disarm is tapped without a wait"
assert e_[0][-4:] == [cases.HOUSE(cases.ALARM, "disarmed"), cases.TAP_AGAIN(cases.DISARM, "No answer yet", "Disarm"), {"unreadBefore": cases.ALARM}, {"waitDrawn": "Arm home"}]
assert [x for x in old[0] if "alarmRecord" in x or "mark" in x] == [{"alarmRecord": "clear"}, {"alarmRecord": "write"}, {"alarmRecord": "stands"}, cases.SENT()] and old[0][-1] == {"tap": cases.DISARM} and {"wait": 1.5} in old[0]
for s, _ in (a1, a2, old, b, off, e_): assert s[:5] == cases.FRESH_ALARM and [x for x in s if x.get("alarmRecord") == "clear"] == [{"alarmRecord": "clear"}], "a case starts with the command the one before left"
CLEARS = lambda s, g: [i for i, x in enumerate(s) if x.get("alarmRecord") == "clear"] == ([1] if g["id"] in back else [])   # only in these groups' opening
assert all(CLEARS(c["target"].get("steps") or [], g) for g in seeds.values() for c in g["cases"]) and '"clear"' not in json.dumps([g for g in groups if g["id"] not in back])
assert not CLEARS(a1[0] + [{"alarmRecord": "clear"}], {"id": "ws:alarm-disarm-back"}) and not CLEARS(a1[0], {"id": "ws:lock-held"}) and all(any("stub" in x for x in s) for s, _ in (a1, a2, old, b, off, e_)), "without a stage of its own the group's seed doesn't come back"
assert [s for s, _ in (a1, a2, old, b, off, e_) if cases.DISARM_SAYS in s] == [a1[0], old[0], e_[0]] and cases.DISARM_SAYS == {"waitLabels": [cases.DISARM_NO_ANSWER_YET]}
YET = lambda s: any("from the alarm yet" in json.dumps(v) for k, v in s.items() if k not in ("waitLabels", "steps"))   # the rail's line is no text: only waitLabels sees it
assert not any(YET(s) for g in seeds.values() for c in g["cases"] for s in [*(c["target"].get("steps") or []), c["target"], c["expect"]]) and YET({"waitText": cases.DISARM_NO_ANSWER_YET}), "looked for where it is never found"
assert sum(json.dumps(x).count("from the alarm yet") for x in (a1, a2, old, b, off, e_)) == 3 and open(cases.__file__).read().count("from the alarm yet\\\\.$") == 1, "the card's words stand in one place"
# A key tapped again on a card that asks nothing (345's green run, 2026-12-25): five cases, each marked; every other shape of it is refused.
AGAIN = [(g["id"], i, n) for g in seeds.values() for i, c in enumerate(g["cases"]) for n, x in enumerate(c["target"].get("steps") or []) if x.get("again")]
assert [x[:2] for x in AGAIN] == [("ws:lights-page-last", 0), ("ws:lights-page-end", 0), ("ws:alarm-disarm-back", 0), ("ws:alarm-disarm-back", 1), ("ws:alarm-disarm-guards", 2)] and cases.lint_repeats(groups) == [], (AGAIN, cases.lint_repeats(groups))
def repeats(gid, i, change, **group):
    g = {**json.loads(json.dumps(seeds[gid])), **group}; g["cases"] = [g["cases"][i]]; s = g["cases"][0]["target"]["steps"]; change(s, next(n for n, x in enumerate(s) if x.get("again"))); return len(cases.lint_repeats([g]))
def blind(s, n):   # every look between the two taps taken away
    first = max(k for k, x in enumerate(s[:n]) if x.get("tap") == s[n]["tap"]); s[first + 1:n] = [x for x in s[first + 1:n] if "waitDrawn" not in x]
for gid, i, _ in AGAIN:
    assert repeats(gid, i, lambda s, n: None) == 0 and repeats(gid, i, lambda s, n: s[n].pop("again")) == 1 and repeats(gid, i, lambda s, n: s[n].pop("drawn")) == 1, gid
    assert repeats(gid, i, lambda s, n: None, surface="cp-widget") == 1, "ChargePoint's second tap answers a question"
    assert repeats(gid, i, blind) == 1, (gid, "tapped again, and nothing new was looked for")
    if "alarm" in gid: assert repeats(gid, i, lambda s, n: s.remove(cases.CHECK_PANEL)) == 1, (gid, "the panel was never asked")
assert repeats("ws:alarm-disarm-back", 0, lambda s, n: s.pop(next(k for k, x in enumerate(s) if "tap" in x))) == 1, "marked, and tapped once"
print("ok   A key tapped again on a card that asks nothing: only the five marked ones, each after something new")
print("ok   Disarm that comes back: each case opens by taking the old command away, and no other group does; the line beside the key is only read as a label")
caught = 0
for gid, c, _ in [x for x in fresh if x[0] in FOUR]:
    faults = [lambda c, s, at: s[at].update(want="free"), lambda c, s, at: s[at].update(want="always"), lambda c, s, at: s[at].update(after="tap"), lambda c, s, at: s[at].update(service="light.turn_on"),
              lambda c, s, at: s.__setitem__(at - 1, {"tap": "Arm home"}), lambda c, s, at: s[at - 1].update({"tapWhenRead": ["Arm home", 0.5]} if "tapWhenRead" in s[at - 1] else {"tapTwice": "Arm home"}), lambda c, s, at: s.pop(at + 1), lambda c, s, at: c["expect"].pop("quiet"), lambda c, s, at: c["expect"].update(outcome="noop")]
    faults += [lambda c, s, at: s[at].pop("said"), lambda c, s, at: s[at].pop("entity"), lambda c, s, at: s[at].pop("sent"), lambda c, s, at: s[at].pop("list"), lambda c, s, at: s[at - 1].pop("sinceTap"), lambda c, s, at: s[at - 1].update(delay=0.45), lambda c, s, at: s.pop(at - 2), lambda c, s, at: s.pop(at - 3), lambda c, s, at: s[at].pop("lands"), lambda c, s, at: s.pop(at + 2)] if FOUR[gid][3] else [lambda c, s, at: s.pop(at - 2)]
    for i, f in enumerate(faults): assert new_key_fault(gid, spoilt(c, f)), ("a planted fault passes", gid, i); caught += 1
assert caught == 2 * 10 + 2 * 19, caught
# The one name without a stored card list (main, 2026-12-24): looked for, and its frame compared with the tap's place; no step taps it by its name.
FAN_ON = "Set fan to On"; places = [(gid, k) for gid, g in seeds.items() for c in g["cases"] for s in [*(c["target"].get("steps") or []), c["target"], c["expect"]] for k, v in s.items() if k != "steps" and "set fan" in json.dumps(v).lower()]
assert places == [("ws:thermo-double-fan", "lands"), ("ws:thermo-double-fan", "waitDrawn")] and FOUR["ws:thermo-double-fan"][2] == FAN_ON and seeds["ws:thermo-double-fan"]["cases"][0]["target"]["steps"][-2] == {"waitDrawn": FAN_ON}, places
fan = swift["HearthKit/Sources/HearthKit/ThermostatInlinePicker.swift"]
assert ': "Set \\(control) to \\(option.label)"' in fan and '["Fan Auto, current. Close", "Set fan to On"]' in open("HearthKit/Tests/HearthKitTests/ThermostatInlinePickerTests.swift", encoding="utf-8").read(), "the name's only source has changed"
# Not found is red, in words red-watch.py stops on: the step's own, and it never says NOT PROVEN.
looked = engine[engine.index('step["waitDrawn"] as? String'):engine.index('step["waitText"] as? String')]
assert looked.count("lastAmbiguity = ") == 1 and "lastAmbiguity = \"'\\(word)' wasn't drawn in 12 s\"; return false" in looked and "NOT PROVEN" not in looked and "tap(" not in looked, "a name that isn't found isn't red"
# The second tap falls on a choice that would change something: Off, and On; each chip an equal share of the row (the demo house's own lists).
demo = swift["Hearth/DemoHouse/DemoHouseCatalog.swift"]; row = (142.0, 336.7); at = {"mode": 142.0 + 61.0 * 0.5, "fan": 209.0 + 60.7 * 0.85}   # testWidgetState08's list on f8958eef
for kind, name, now, lands in (("mode", "hvac_modes", "heat", "off"), ("fan", "fan_modes", "auto", "on")):
    options = re.findall(r'"(\w+)"', re.search(rf'"{name}": \[([^\]]*)\]', demo)[1]); step = (row[1] - row[0]) / len(options); place = (at[kind] - row[0]) / step
    assert options[int(place)] == lands != now and 0.15 < place % 1 < 0.85, (kind, options, place)
# The engine reads what the step names: Hearth's words for the refusal, and the read that brought the row.
judged_key = engine[engine.index("    private func whyNewKeyFails("):]; judged_key = judged_key[:judged_key.index("\n    }\n")]
assert "refused = said(mark, from)" in judged_key and judged_key.index("} else if let entity {") < judged_key.index("source = .read") < judged_key.index("Self.firstRead(before.lowerBound, entity, ") < judged_key.index("source = .start")
judging = engine[engine.index('step["newKey"] as? String'):engine.index('step["appSaid"] as? [String]')]
assert 'mark: step["said"] as? String ?? "STEP key.double-tap \\(action)", entity: step["entity"] as? String)' in judging
assert judging.index("let why = whyNewKeyFails(") < judging.index('step["list"] as? Bool == true') < judging.index("listSeen += ") < judging.index("if let why { lastAmbiguity = why; return false }"), "the list isn't kept when the tap isn't proven"
assert "detail + earlyGap + linksCame + listSeen" in engine and engine.count('listSeen = ""') == 2, "the list isn't in the result, or stays for the next one"
blind = engine[engine.index('step["tapWhenRead"] as? [Any]'):engine.index('step["newKey"] as? String')]
assert "Self.readsFrom(sinceTap: own, touches: touches, now: " in blind and "let read = Self.firstRead(from, entity, entries)" in blind and "exact ? Self.blindWait(read: read, delay: delay, now: " in blind and "tap(" in blind[blind.index("blindWait"):], "the blind tap isn't counted from the read of the tap before"
assert blind.index("Self.blindWait(") < blind.index("if exact, let why = Self.tooLate(read: read, now: ") < blind.index("blindAt = at") < blind.index("                    tap(at)"), "a late second tap is made, or its place isn't kept"
stand = engine[engine.index('step["standIn"] as? String'):engine.index('step["landed"] as? Bool')]
assert "Self.standInFault(config.stub, read: Self.readSince(launchedAt, entity, entries))" in stand and "lastAmbiguity = why; return false" in stand and "tap(" not in stand, "a home that isn't the stand-in is tapped"
assert "if let landingFault { lastAmbiguity = landingFault; return false }" in engine and "Self.landing(blindAt, on: labels(in: frame).filter(\\.isButton)" in judging, "nobody looks where the blind tap fell"
# A choice that was sent comes before every other reason, whatever kept the case from its verdict; with a verdict, `quiet` makes it red.
notMade = engine[engine.index("guard perform(target, frame: f) else {"):]; notMade = notMade[:notMade.index("facts: facts(")]
assert "?? Self.choiceSent(steps, services: log.services)" in notMade and "detail: Self.led(by: first, words) ?? words" in notMade and "provenLog(since: seq)" in notMade, "a sent choice isn't said first"
# Disarm after Hearth's own Arm: the stub's log proves that Arm, never a word on the card, whose missing progress is only written down (QA-462).
own_arm = next(c for gid, c, _ in fresh if gid == "ws:alarm-own-arm")
def own_arm_fault(c):
    want = [cases.REST, cases.TAP("Arm home"), {"waitSinceTap": 1.5}, cases.SENT("alarm_control_panel.alarm_arm_home"), {"armRuns": cases.ALARM}, cases.HOUSE(cases.ALARM, "armed_home"),
            {"tapWhenRead": ["Arm home", 0.5], "entity": cases.ALARM, "delay": 0.4, "picture": True},
            {"newKey": "disarm", "after": "drawn", "want": "held", "service": "alarm_control_panel.alarm_disarm", "arm": cases.ALARM, "list": True}, {"waitDrawn": cases.DISARM}]
    if c["target"]["steps"] != want: return "other steps"
    if c["expect"] != {"outcome": "drawn", "all": [cases.DISARM], "quiet": True}: return "another verdict"
assert own_arm_fault(own_arm) is None and seeds["ws:alarm-own-arm"]["cases"] == [own_arm], own_arm
for i, f in enumerate([lambda c, s, at: s.pop(at - 3), lambda c, s, at: s[at].pop("arm"), lambda c, s, at: s[at].pop("list"), lambda c, s, at: s[at - 1].pop("picture"), lambda c, s, at: s[at].update(want="always"), lambda c, s, at: c["expect"].pop("quiet")]):
    assert own_arm_fault(spoilt(own_arm, f)), ("a planted fault passes", i)
# Disarm while the siren goes, after Hearth's own Arm (QA-463): tapped once, 0.3 s after the garage's read, which only the card's redraw makes.
siren = next(c for gid, c, _ in fresh if gid == "ws:alarm-siren")
def siren_fault(c):
    want = [cases.REST, cases.TAP("Arm home"), {"waitSinceTap": 1.5}, cases.SENT("alarm_control_panel.alarm_arm_home"), {"armRuns": cases.ALARM}, cases.HOUSE(cases.ALARM, "triggered"),
            {"tapWhenRead": ["Arm home", 0.5], "entity": cases.GARAGE, "delay": 0.3, "fromRead": True, "readIn": 30},
            {"newKey": "disarm", "after": "drawn", "want": "always", "service": "alarm_control_panel.alarm_disarm", "arm": cases.ALARM, "list": True}]
    if c["target"]["steps"] != want: return "other steps"
    if c["expect"] != cases.ONE("alarm_control_panel.alarm_disarm", cases.ALARM, count=1): return "another verdict"
assert siren_fault(siren) is None and seeds["ws:alarm-siren"]["cases"] == [siren], siren
for i, f in enumerate([lambda c, s, at: s.pop(at - 3), lambda c, s, at: s.pop(at - 2), lambda c, s, at: s[at - 1].update(entity=cases.ALARM), lambda c, s, at: s[at - 1].update(delay=0.6), lambda c, s, at: s[at - 1].pop("fromRead"), lambda c, s, at: s[at - 1].pop("readIn"),
                       lambda c, s, at: s[at - 1].update(readIn=60), lambda c, s, at: s.__setitem__(at - 1, {"tap": cases.DISARM}), lambda c, s, at: s[at].update(want="free"), lambda c, s, at: s[at].pop("arm"), lambda c, s, at: c["expect"].pop("count"), lambda c, s, at: c["expect"].update(count=2)]):
    assert siren_fault(spoilt(siren, f)), ("a planted fault passes", i)
def siren_unproven(eng):
    step = eng[eng.index('step["tapWhenRead"] as? [Any]'):eng.index('step["armRuns"] as? String')]; at = [step.find(w) for w in (
        'step["readIn"] as? Double ?? 12 ', "begun.addingTimeInterval(readIn)", 'let exact = own || step["fromRead"] as? Bool == true', "Self.readSince(from, entity, entries)", "Self.unread(entity, in: readIn); return false", "exact ? Self.blindWait(",
        "if exact, let why = Self.tooLate(", "                    tap(at)", "blindRead = (entity, read)")]
    if -1 in at or at != sorted(at): return "the siren's tap"
    if step.count("tap(at)") != 1: return "another tap"
    if "case .held, .always: return young ? nil : " not in eng: return "a late Disarm is green"
    if "blindRead.map {" not in eng: return "the read isn't named in the result"
assert siren_unproven(engine) is None, siren_unproven(engine)
for name, old, new in (("12 s", "begun.addingTimeInterval(readIn)", "begun.addingTimeInterval(12)"), ("a longer wait for all", 'step["readIn"] as? Double ?? 12 ', 'step["readIn"] as? Double ?? 30 '), ("no cut-off", "if exact, let why = Self.tooLate(", "if own, let why = Self.tooLate("),
                       ("counted from when it was noticed", "exact ? Self.blindWait(", "own ? Self.blindWait("), ("a late one green", "case .held, .always: return young ? nil : ", "case .held, .always: return nil ?? "), ("the read not named", "blindRead.map {", "nothing.map {")):
    assert engine.count(old) == 1 and siren_unproven(engine.replace(old, new)), ("a planted fault passes", name)
def arm_unproven(eng):
    step = eng[eng.index('step["armRuns"] as? String'):eng.index('step["newKey"] as? String')]
    key = eng[eng.index("    private func whyNewKeyFails("):]; key = key[:key.index("\n    }\n")]
    verdict = eng[eng.index("    static func newKeyFault("):]; verdict = verdict[:verdict.index("\n    }\n")]
    for part, words in ((step, ("changed: false)", "if let fault { lastAmbiguity = fault; return false }", "drawn = labelDump(frame)", "keepImage(picture, ", "listSeen = Self.armShown(drawn)", "guard picture != nil, !drawn.isEmpty")),
                        (key, ("if let arm {", "Self.armFault(log.entries, alarm: arm, tapped: before.lowerBound, changed: true)", "from: source, unproven: unproven)")),
                        (verdict, ("if sent > 1 {", "if let unproven { return unproven }", "if young, want != .always, sent > 0 {"))):
        at = [part.find(w) for w in words]
        if -1 in at or at != sorted(at): return words
    if "tap(" in step: return "the step taps"
    if 'if step["picture"] as? Bool == true { keepImage(XCUIScreen.main.screenshot()' not in eng: return "no picture after the tap"
    if "static let armLasts = 15.0, armAnswered = 10.0, readAlone = 0.3\n" not in eng: return "another limit"
assert arm_unproven(engine) is None, arm_unproven(engine)
for name, old, new in (("QA-462 left out", "listSeen = Self.armShown(drawn)", ""), ("the proof not used", "from: source, unproven: unproven)", "from: source)"), ("the proof not judged", "if let unproven { return unproven }", ""),
                       ("no picture before", 'keepImage(picture, "before-armed-home-', 'print("before-armed-home-'), ("a longer limit", "armLasts = 15.0", "armLasts = 25.0"), ("the change not needed", "tapped: before.lowerBound, changed: true)", "tapped: before.lowerBound, changed: false)")):
    assert engine.count(old) == 1 and arm_unproven(engine.replace(old, new)), ("a planted fault passes", name)
print("ok   a key that takes another's place: from rest, under 0.9 s refused, over 1.1 s sent")
# A page's own link is waited for before its verdict (the small Thermostat's "°", 2026-12-22), in both judges by one function, and only once
# the expected page has been read: a page that comes late stays late (review of 1b0b087a). A link that never comes fails, and the log is read again at the seal.
for name in ("judge", "judgeLock"):
    body = engine[engine.index(f"    private func {name}("):]; body = body[:body.index("\n    }\n")]
    assert body.count("= self.landing(log, front: front, byLink: ") == 1 and "currentScreen()" not in body and "if landing.missed { pass = false }" in body, name
    assert body.index("= self.landing(log,") < body.index("let linked = awaitLinks(") < body.index("if linked.fault != nil { pass = false }") < body.index("provenLog(since: seq)"), ("a case that names its links fails without exactly those", name)
    assert body.index("= self.landing(log,") < body.index("if landing.missed") < body.index("provenLog(since: seq)"), name
land = engine[engine.index("    static func landing(first:"):]; land = land[:land.index("\n    }\n")]
assert land.index("screen: front == \"hearth\" ? screen() : nil") < land.index("out.screen == expect[\"screen\"]") < land.index("while out.missed") < land.index("out.screen = screen()"), "the page is read before its link is waited for, and again after"
links = engine[engine.index("static let pageLinks = ["):]; links = links[:links.index("\n    ]")]
routes = "".join(open(f"HearthKit/Sources/HearthKit/{f}", encoding="utf-8").read() for f in ("CpConfirm.swift", "CpWidgetKeys.swift", "CpLinkLanding.swift", "ThermostatNavigation.swift")) \
    + "".join(open(f, encoding="utf-8").read() for f in __import__("glob").glob("**/*.swift", recursive=True) if "LightsLink" in f or "CarReadings" in f)
for host in set(re.findall(r'"([a-z-]+)"', links.split("= [", 1)[1])) & {"thermostat-readings", "car-readings", "lights", "chargepoint-details", "chargepoint-excluded", "home"}:
    assert f'hearth://{host}"' in routes or f'"{host}"' in routes, ("the app routes no such link", host)
assert not set(re.findall(r'"([A-Za-z-]+)": \[', links)) & {"reconnect", "homeAssistantPage", "widgetPage"}, "an intent opens these: no link comes"
print("ok   a page's own link is waited for once the page is there, in both judges; nothing else is")
# A setting (QA-340): read before and after its tap and on its page opened again, once by its switch and once by its row's words.
kept = [c for gid, g in seeds.items() for c in g["cases"] if "kept" in c["expect"] and not gid.startswith(("app:switches:", "app:notify-ask"))]
assert [(c["row"], c["expect"]["kept"], [min(set(s) - {"part"}) for s in c["target"]["steps"]]) for c in kept] == [
    (r, k, ["mark", "settingTap", "appTap", "wait", "appTap", "settingRead"]) for r, k in (("APP-WIDGETPAGE-SAFETY", "changed"), ("APP-WIDGETPAGE-SAFETY-WORDS", "same"))], kept
# The one ask for notifications: a Simulator to itself, no brain (its launch would ask), no launch before the case's own, and nobody else answers.
ask = seeds["app:notify-ask"]; first, then, leave = ask["cases"]
assert leave["row"] == "APP-NOTIFY-TURNON" and leave["target"]["steps"] == [{"appTap": "Turn on"}] and leave["expect"] == {"outcome": "appLeaves", "front": "com.apple.Preferences"}, leave
assert [c["id"] for g in seeds.values() for c in g["cases"] if c["expect"].get("outcome") == "appLeaves" or "front" in c["expect"]] == ["app:notify-ask#2"], "an outcome nobody judges"
assert ask["alone"] is ask["neverAsked"] is True and ask["surface"] == "app-ask" and [g["id"] for g in seeds.values() if g.get("neverAsked") or g["surface"] == "app-ask"] == ["app:notify-ask"], ask
assert [g["id"] for g in seeds.values() if g["method"] == ask["method"]] == ["app:notify-ask"] and all(c["target"]["probe"] == 501 for c in ask["cases"]), ask
assert [[s["notifies"] for s in c["target"]["steps"] if "notifies" in s] for c in (first, then)] == [["Don\u2019t Allow"], ["none"]], ask
assert all(c["expect"] == {"outcome": "appNoSend", "kept": "changed", "words": ["Notifications are off for Hearth"]} for c in (first, then)), ask
for said in ('if !mine.contains(where: { $0["neverAsked"] as? Bool == true }) { answerHearthPermissions(wait: 1) }', "let seeded = fresh ? postStage(seed)", "if !fresh { answerHearthPermissions(wait: 0.5) }",
             "if fresh, springboard.alerts.matching(Self.notificationsAsk).firstMatch.exists {"): assert engine.count(said) == 1, said
# Every switch of Settings the Simulator can reach: tapped on the switch, its page left and opened again. One that stays on this phone goes
# both ways, so no later widget's card changes; one saved in the brain says exactly what arrives there.
moved = {}
for gid, g in seeds.items():
    if not gid.startswith("app:switches:"): continue
    assert len(g["cases"]) <= 9, ("a method has 12 launches", gid)
    for c in g["cases"]:
        if c["row"] == "APP-SWITCH-COMMUTE-DAYS": continue   # several switches in one case: below
        steps, e = [s for s in c["target"]["steps"] if "to" not in s], c["expect"]; taps = [s for s in steps if "settingTap" in s]; at = steps.index(taps[0])
        assert len(taps) == 1 and taps[0]["part"] == "switch" and steps[at - 1] == {"mark": True} and steps[-1] == {"settingRead": taps[0]["settingTap"]} and at < len(steps) - 2, c
        assert e["kept"] == ("still" if c["row"] in ("APP-SWITCH-COMMUTE-CHECK", "APP-SWITCH-COMMUTE-LASTDAY", "APP-SWITCH-ROUTINES-CANCEL") else "off" if c["row"].endswith("-REFUSED") else "changed"), c
        assert set(taps[0]) <= {"settingTap", "part", "movesIn", "calendar", "asks"} and taps[0].get("movesIn", 0) <= 12 and all(f'step["{k}"] as?' in engine for k in taps[0]), c
        assert (e["outcome"] == "appSaves") == ("setting" in e) and ("calendar" in taps[0]) == (c["target"].get("asksCalendar") is True), c
        moved.setdefault((c["row"], taps[0]["settingTap"]), []).append(e["outcome"])
assert len({title for _, title in moved}) == 16, sorted(moved)
once = {k for k, v in moved.items() if len(v) == 1}
assert {r for r, _ in once} == {"APP-SWITCH-CP-ALERTS", "APP-SWITCH-CP-AVOIDSHARED", "APP-SWITCH-COMMUTE-CHECK", "APP-SWITCH-LEAVEBY-REFUSED", "APP-SWITCH-TRAVEL-REFUSED",
                                  "APP-SWITCH-ROUTINES-CANCEL", "APP-SWITCH-ROUTINES-FORGET", "APP-SWITCH-COMMUTE-LASTDAY"}, once
# The commute's days: six of them each off and on, every state read on the page opened again, and Friday tapped while it is the only one left.
learned = {c["id"].split("#")[1]: c for c in seeds["app:switches:learned"]["cases"]}
WEEK = {"Monday": True, "Tuesday": True, "Wednesday": True, "Thursday": True, "Friday": True, "Saturday": False, "Sunday": False}   # COMMUTE_WEEKDAYS
now_, ways = dict(WEEK), []
for n in ("4", "5", "6"):
    c = learned[n]; steps = c["target"]["steps"]; assert c["target"]["args"][0] == "-tapMatrixDays", c
    for s in steps:
        if "to" in s:
            assert now_[s["settingTap"]] != (s["to"] == "On"), s; now_[s["settingTap"]] = s["to"] == "On"; ways.append((s["settingTap"], s["to"])); left = False
        elif "settingTap" in s: assert s["settingTap"] == "Friday" and [d for d in now_ if now_[d]] == ["Friday"], (s, now_)
        elif s == {"appTap": "Days"}: left = True
        elif "is" in s: assert left and now_[s["settingRead"]] == (s["is"] == "On"), s
    if n != "5": assert {s["settingRead"] for s in steps if "is" in s} == set(WEEK) - {"Friday"}, c
assert now_ == WEEK and sorted(ways) == sorted((d, to) for d in set(WEEK) - {"Friday"} for to in ("On", "Off")), (now_, ways)
# What those cases and the learned routine change is lent: any launch of another case takes it back, before the widgets are told to read.
seams = open("Hearth/TapMatrixSeams.swift", encoding="utf-8").read(); apply = seams[seams.index("static func applyLaunchArguments()"):seams.index("private static func lendSettings()")]
assert seams.startswith("#if DEBUG\n") and seams.rstrip().endswith("#endif") and seams.count("#if DEBUG") == 1, "a launch argument of the tests is in the release app"
assert apply.count("            lendSettings()\n") == apply.count("\n        lendSettings()\n") == 1 and all(p.index("lendSettings()") < p.index("WidgetReloads.all") for p in apply.split("            return\n        }\n", 1)), "a lent setting is still there when the widgets read"
assert 'routineFlag = "-tapMatrixRoutine"' in seams and 'daysFlag = "-tapMatrixDays"' in seams and [c["target"]["args"][0] for n, c in sorted(learned.items()) if n < "2"] == ["-tapMatrixRoutine"] * 2
halfway, back_ = learned["7"]["target"], learned["8"]["target"]   # left changed by one launch, as it was at the next, which doesn't ask for it
assert [s for s in halfway["steps"] if "settingTap" in s] == halfway["steps"][-1:] == [{"settingTap": "Monday", "part": "switch", "to": "Off"}] and halfway["args"][0] == "-tapMatrixDays", halfway
assert {s["settingRead"]: s["is"] == "On" for s in back_["steps"] if "is" in s} == WEEK and back_["args"] == ["-morningCommute"] and len(learned) == 9, back_
assert learned["2"]["target"]["args"] == ["-routines"] and learned["2"]["expect"] == {"outcome": "appNoSend", "kept": "changed", "words": ["Learning..."]}, learned["2"]
lenders = {g["method"] for g in seeds.values() for c in g["cases"] if {"-tapMatrixRoutine", "-tapMatrixDays"} & set(c["target"].get("args") or [])}
assert lenders == {"testAppSwitches05"}, lenders
names = set(re.search(r"alertNames = \[(.*?)\]", saves).group(1).replace('"', "").split(", "))
assert {n for g in seeds.values() for c in g["cases"] for n in c["expect"].get("setting", {}).get("alerts", {})} == names, "an alert of the brain's has no case"
assert "switchDrawn = []" in engine[engine.index("    private func runApp("):engine.index("    static func leavesState(")], "a case would judge the case before's switch"
metrics = open("HearthKit/Sources/HearthKit/Design/HearthMetrics.swift", encoding="utf-8").read()
for name, points in (("groupInset", 16), ("rowSidePadding", 16), ("switchW", 46), ("switchH", 28), ("switchThumb", 20)): assert f"{name}: CGFloat = {points}\n" in metrics, ("the switch is drawn elsewhere now", name)
# A row whose title takes no touch: its switch or menu is tapped beside it; Get started's row at its key, and once away from it (F-104).
titled = {l: [c["row"] for g in seeds.values() for c in g["cases"] for t in c["target"].get("steps") or [] if t.get("appTap") == l] for l in ("Watch-only", "Start hour")}
assert titled == {"Watch-only": [], "Start hour": []}, titled
first = {c["row"]: (c["target"]["steps"][0].get("at"), c["expect"]["outcome"], c["expect"].get("screen")) for c in seeds["app:first-run"]["cases"]}
assert first == {"APP-HOME-GETSTARTED": ([0.9, 0.5], "appShows", None), "APP-HOME-GETSTARTED-ROW": ([0.5, 0.5], "appAbsent", "home")}, first
again = open("HearthTapMatrixTests/TapMatrixEngine.swift").read()
assert "if flowTaps.contains(label), !Self.stepButtonWords.contains(label), !waitStepOpen(in: frame) {" in again
# A marked second tap: told before the case's first tap when it can't run, tapped only with no question open, its picture taken right before it.
assert again.index("if let why = Self.secondTapFault(") < again.index("guard ensureBase(frame: frame, base: base, reseed: reseed) else {") and "if again { keepBeforeAgain(label, words: step[\"drawn\"] as? [String] ?? [], in: frame) }\n                    let tapping = Date()\n                    guard el.tap()" in again
assert "if let why = Self.againFault(label, questions: questionKeys(in: frame)) { lastAmbiguity = why; return false }" in again and "listSeen + againNote()" in again
# A label tapped in the app is one the app's source has ("Goodnight" was tapped where the row says "Goodnight key").
import glob
words = "".join(open(f, encoding="utf-8").read() for d in ("Hearth", "HearthKit/Sources", "HearthCore/Sources", "Shared") for f in glob.glob(f"{d}/**/*.swift", recursive=True))
MADE = {"3 AM", "HBR7-14", "Step 1 of 1", *WEEK}   # put together as the app runs: a time, the stub's station, a count, a weekday
for gid, g in seeds.items():
    for c in g["cases"]:
        for s in c["target"].get("steps") or []:
            for label in (s.get("appTap"), s.get("appSwitch"), s.get("appBeside"), s.get("settingTap"), s.get("settingRead"), s.get("stripTap")):
                assert not label or label in MADE or f'"{label}"' in words, ("no source has this label", gid, c["row"], label)
# Every tile of "Your widgets" once, and the words that prove its page are the app's own, never what another tile's case proves.
strip = {c["target"]["steps"][0]["stripTap"]: c["expect"] for g in seeds.values() for c in g["cases"] if "stripTap" in (c["target"].get("steps") or [{}])[0]}
kinds = open("HearthKit/Sources/HearthKit/Home/HomeWidgetInventory.swift", encoding="utf-8").read().split("var displayName")[1].split("\n    }\n")[0]
assert set(strip) == set(__import__("re").findall(r'"([^"]+)"', kinds)) - {"Alarm"} | {"Add"}, ("a widget has no tile case", set(strip))
for tile, want in strip.items(): assert want["title"].rstrip(", ") in words, (tile, want)
titles_ = [w["title"] for w in strip.values()]
assert not [(a, b) for a in titles_ for b in titles_ if a is not b and a.startswith(b)], "two tiles share their proof"
tap = open("HearthTapMatrixTests/TapMatrixEngine.swift", encoding="utf-8").read().split("private func tapStripTile(")[1].split("\n    }\n")[0]
assert tap.count("tapStill(") == 1 and "return tapStill(at.el, name: name, was: at.match)" in tap, "a tile is tapped only as it was just read: never the heading's own Add"
print("ok   every label the cases tap in the app is one of its own words")
# A late tap is late: past the step's own time, counted from its key's tap, with room for a slow start of Hearth (4.1 s seen).
life = int(re.search(r"CP_PENDING_CONFIRM_SECONDS: TimeInterval = (\d+)", open("HearthKit/Sources/HearthKit/CpPendingConfirm.swift", encoding="utf-8").read()).group(1))
assert float(re.search(r"static let lateAfter: TimeInterval = (\d+)", engine).group(1)) >= life + 5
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
import copy, importlib.util, math, os, tempfile, threading, time, urllib.request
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
    # Signed out: the renewal is refused in Home Assistant's own words, which Hearth's rule must know (haRefusedSignIn).
    def refused(path):
        try: call(path); raise AssertionError(path)
        except urllib.error.HTTPError as e: return e.code, json.load(e)
    # A charger asked for on a stage that charges nothing, or a word the stub doesn't know: said so, never served as something else.
    for word_, why_ in (("with-charger", "isn't a charging stage"), ("charger", "no stopTarget")):
        try: call("/_stub/stage", {"id": "s", "stopTarget": word_}); raise AssertionError(word_)
        except urllib.error.HTTPError as e: assert e.code == 400 and why_ in json.load(e)["error"], word_
    call("/_stub/stage", {"id": "s", "ha": 401}); code_, body_ = refused("/auth/token")
    rule = source("HearthCore/Sources/HearthCore/HaClient.swift"); rule = rule[rule.index("func haRefusedSignIn("):]
    assert code_ == 400 and f'"{body_["error"]}"' in rule[rule.index("case 400, 401:"):].split("\n")[0] and refused("/api/states")[0] == 401
    call("/_stub/stage", {"id": "s", "ha": 503}); assert refused("/auth/token")[0] == 503
    call("/_stub/stage", {"id": "s", "commandMode": "lost"}); assert stub.STATE["commandMode"] == "lost"; accept("a"); accept("a")
    assert rows() == [] and sent() == ["accept", "accept"], sent()
    accept("b"); assert rows() == [] and sent() == ["accept"] * 3 + ["accept (a new request id)"], sent()
    assert [e["sameRequest"] for e in stub.LOG if e.get("kind") == "lost" and "sameRequest" in e] == [True, True, False]
    call("/_stub/stage", {"id": "s", "commandMode": "lost"}); stub.LOG.clear(); accept("c"); assert sent() == ["accept"], "each case starts anew"
    # A step seen closed: the next one's request is a new one and no command of its own. Within a step another id stays one, and nothing else is forgotten.
    call("/_stub/stage", {"id": "s", "commandMode": "lost", "link": "bound"}); stub.LOG.clear(); accept("a"); kept_state = {k: copy.deepcopy(v) for k, v in stub.STATE.items() if k != "lost"}
    assert stub.STATE["lost"] == {"accept": "a"} and call("/_stub/step-closed", {}) == (200, {"ok": True}) and stub.STATE["lost"] == {}
    assert {k: v for k, v in stub.STATE.items() if k != "lost"} == kept_state, "the closed step took more with it"
    accept("b"); assert sent() == ["accept", "accept"], sent()
    accept("b"); accept("c"); assert sent() == ["accept"] * 4 + ["accept (a new request id)"], sent()
    snooze = lambda rid, m: call(phone + "command", {"command": "snooze", "minutes": m, "requestId": rid})
    call("/_stub/stage", {"id": "s", "commandMode": "lost"}); stub.LOG.clear(); snooze("a", 10); snooze("a", 10); snooze("b", 30); assert sent() == ["snooze"] * 3, sent()
    snooze("c", 30); snooze("d", 10); assert sent() == ["snooze"] * 4 + ["snooze (a new request id)", "snooze", "snooze (a new request id)"], sent()
    # The brain runs a request once: another length, or another command, with a request that was used already would be lost without a word.
    call("/_stub/stage", {"id": "s", "commandMode": "lost"}); stub.LOG.clear(); snooze("a", 10); snooze("a", 30); assert sent() == ["snooze"] * 2 + ["snooze (another command's request id)"], sent()
    snooze("b", 30); snooze("b", 30); assert sent() == ["snooze"] * 2 + ["snooze (another command's request id)"] + ["snooze"] * 2, "a borrowed request was taken for the first one of 30 minutes"
    accept("a"); assert sent()[-2:] == ["accept", "accept (another command's request id)"], sent()
    call("/_stub/stage", {"id": "s", "commandMode": "lost"}); stub.LOG.clear(); snooze("a", 10); snooze("b", 30); assert sent() == ["snooze"] * 2, sent()
    # The state's time, as the brain gives it (LiveRevision): the same on every read, later after each command's end, a failed one too; it stays while a command runs or is lost. "every-read": none, so the app takes each answer's own `now`.
    open(d + "/stages/p.json", "w").write('{"now": "2026-12-22T00:00:00Z", "phone": {"observedAt": "2026-12-21T23:58:00Z"}}')
    def state_time(): return call(phone + "snapshot")[1]["phone"].get("updatedAt")
    def ended(rid):
        for _ in range(100):
            if any(r[0] == rid and r[1] != "running" for r in rows()): return
            time.sleep(0.05)
        raise AssertionError(f"{rid} never ended")
    call("/_stub/stage", {"id": "p"}); first = state_time(); time.sleep(1.1); assert first and state_time() == first, "the state's time moved with a read"
    whole = stub.parse_iso(first)
    for n, mode in enumerate(("ok", "fail")):
        call("/_stub/stage", {"id": "p", "commandMode": mode}); was = stub.parse_iso(state_time()); assert was > whole, "a new stage isn't later"
        stub.STATE["liveAt"] = was = int(time.time()); sent_at = time.time()   # (the many stages above ran it ahead of the clock)
        accept(f"t{n}"); ended(f"t{n}"); whole = stub.parse_iso(state_time()); assert math.ceil(sent_at) + 2 <= whole <= math.ceil(time.time()) + 2, (mode, was, whole)
        again_ = f"v{n}"; accept(again_); ended(again_); assert stub.parse_iso(state_time()) > whole, "two ends within a second have one time"; whole = stub.parse_iso(state_time())
    for mode in ("hang", "lost", "hidden"):
        call("/_stub/stage", {"id": "p", "commandMode": mode}); was = state_time(); accept("u"); time.sleep(1.1); assert state_time() == was, mode
    call("/_stub/stage", {"id": "p", "times": "every-read"}); assert state_time() is None
    call("/_stub/stage", {"id": "p"}); assert state_time(), "the harder home stayed on for the next stage"
    try: call("/_stub/stage", {"id": "p", "times": "often"}); raise SystemExit("unknown times were taken")
    except urllib.error.HTTPError as e: assert e.code == 400
    print("ok   the stub: a closed step's request is forgotten, only then; the state's time moves as the brain's does, or on every read when asked")
    # A time that runs out (QA-429): one offer, ending when asked, whose card is the ended one from then on, as a new state.
    open(d + "/stages/live.json", "w").write(json.dumps({"now": "2026-12-22T00:00:00Z", "target": {"startMs": 1797897000000}, "phone": {"display": {"deadline": "2026-12-22T00:20:00Z"}, "state": {"waitlist": {"offer": {"startMs": 1797897000000, "untilMs": 1797898800000}}}}}))
    open(d + "/stages/over.json", "w").write(json.dumps({"now": "2026-12-22T00:00:00Z", "target": {"startMs": 1797890000000}, "phone": {"display": {"sub": "Time elapsed"}, "state": {"waitlist": {"offer": {"startMs": 1797890000000, "untilMs": 1797891800000}}}}}))
    def seen_offer(): s = call(phone + "snapshot")[1]; return s["phone"]["state"]["waitlist"]["offer"], s["target"]["startMs"], s["phone"]["display"].get("deadline"), stub.parse_iso(s["phone"]["updatedAt"])
    asked = time.time(); ends = call("/_stub/stage", {"id": "live", "endsIn": 2, "endsAs": "over"})[1]["ends"]; assert asked + 2 <= ends < asked + 4, ends
    offer, target_, deadline, was = seen_offer(); assert stub.parse_iso(deadline) == ends == offer["untilMs"] / 1000 and offer["startMs"] == target_ == (ends - 1800) * 1000
    time.sleep(max(0, ends + 0.1 - time.time())); over = seen_offer(); assert over[0] == offer and over[1] == target_ and over[2] is None and over[3] > was and seen_offer() == over, over
    call("/_stub/stage", {"id": "live"}); assert seen_offer()[2] and stub.STATE["ends"] is None, "the next stage still ends"
    for bad in ({"endsIn": 5}, {"endsAs": "over"}, {"endsIn": 0, "endsAs": "over"}, {"endsIn": 5, "endsAs": "none"}):
        try: call("/_stub/stage", {"id": "live", **bad}); raise SystemExit(f"taken: {bad}")
        except urllib.error.HTTPError as e: assert e.code == 400
    print("ok   the stub: an offer ends when asked, and is the ended card's from then on")
    # Hearth's own records of a tap: uploaded, in its ring or not yet, each once; another name, an earlier tap and a half-written line never count.
    rec = lambda at, name="confirmOpen", **k: {"kind": "intent", "name": name, "surface": "liveActivity", "tapAt": at, "outcome": "cancelled", "code": "busy", **k}
    line = lambda e: json.dumps({"scope": "s", "entry": e}) + "\n"
    got = stub.intents_since([{"entries": [rec(101.0), rec(50.0)]}, None], json.dumps({"entries": [{"seq": 1, "entry": rec(101.0)}, {"seq": 2, "entry": rec(102.0, outcome="done", code=None)}]}), line(rec(103.0)) + line(rec(104.0, name="confirmCancel")) + '{"scope": "s", "ent', "confirmOpen", 100)
    assert [(e["tapAt"], e["outcome"]) for e in got] == [(101.0, "cancelled"), (102.0, "done"), (103.0, "cancelled")] and set(got[0]) == {"surface", "outcome", "code", "tapAt"}, got
    assert stub.intents_since([], "", "", "confirmOpen", 0) == [] and stub.intents_since([{"entries": [rec("2026-12-24T00:00:00Z")]}], "", "", "confirmOpen", 0)[0]["tapAt"] == stub.parse_iso("2026-12-24T00:00:00Z")
    log_ = open("Shared/CpPhoneLog.swift", encoding="utf-8").read(), open("HearthKit/Sources/HearthKit/CpPhoneDiagnosticsStore.swift", encoding="utf-8").read()
    assert '"Library/Application Support/CPBrain"' in log_[0] and 'name = "cp-phone-diagnostics"' in log_[1] and 'Self.name + ".pending"' in log_[1] and '"entries.jsonl"' in log_[1], "where Hearth keeps its records changed"
    # hidden: as lost, until the harness lets the brain show it: then running for good. Nothing to show is an error; a new stage forgets it.
    show = lambda: call("/_stub/reveal", {})
    call("/_stub/stage", {"id": "s", "commandMode": "hidden"}); stub.LOG.clear(); accept("a"); accept("a"); assert rows() == [] and sent() == ["accept"] * 2, sent()
    show(); assert [(r["id"], r["outcome"]) for r in stub.STATE["rows"]] == [("a", "running")], stub.STATE["rows"]
    call("/_stub/stage", {"id": "s", "commandMode": "hidden"}); accept("a"); call("/_stub/stage", {"id": "s"})
    try: show(); raise SystemExit("nothing hidden, and the stub said it showed something")
    except urllib.error.HTTPError as e: assert e.code == 409 and rows() == []
    call("/_stub/stage", {"id": "s", "commandMode": "hang"}); stub.LOG.clear(); accept("a"); accept("b")
    assert rows() == [("a", "running"), ("b", "running")] and sent() == ["accept", "accept"]
    # A linked account: its settings are there, each change stays, the rest of them too, and the next stage starts anew.
    def put(body):
        req = urllib.request.Request(f"http://127.0.0.1:{server.server_port}{phone}settings", data=json.dumps(body).encode(), method="PUT")
        try:
            with urllib.request.urlopen(req, timeout=10) as r: return r.status
        except urllib.error.HTTPError as error: return error.code
    def linked(): return call(phone + "snapshot")[1].get("settings")
    call("/_stub/stage", {"id": "s"}); assert linked() is None and put({"avoidShared": True}) == 200 and stub.STATE["settings"] == stub.SETTINGS, "an account that isn't linked kept a setting"
    call("/_stub/stage", {"id": "s", "link": "bound"}); assert linked() == stub.SETTINGS
    assert put({"alerts": {"offer": False}}) == put({"avoidShared": True}) == put({"acceptMode": "rightAway"}) == 200
    assert linked() == {**stub.SETTINGS, "avoidShared": True, "alerts": {**stub.SETTINGS["alerts"], "offer": False}}, linked()
    kept_ = linked()
    for bad in ({}, {"alerts": {}}, {"alerts": {"offer": 1}}, {"alerts": {"other": True}}, {"watchOnly": False}, {"avoidShared": "yes"}, {"avoidShared": False, "x": 1}, {"fullSpeedOnly": True}, {"acceptMode": "lastTwoMinutes", "fullSpeedOnly": False}): assert put(bad) == 400 and linked() == kept_, bad
    call("/_stub/stage", {"id": "s", "link": "bound"}); assert linked() == stub.SETTINGS, "a setting outlived its stage"
    assert [c["name"] for c in call(phone + "location/stations")[1]["stations"]] == ["HBR7-14", "HBR7-15"]
    for card_, want in (({"display": {"autoOn": True}, "state": {"waitlist": {"kind": "inLine"}}}, {"active": True, "auto": True}), ({"display": {"autoOn": False}, "state": {"waitlist": {"kind": "inLine"}}}, {"active": True, "auto": False}), ({}, {"active": False, "auto": False})):
        stub.STATE["snapshot"]["phone"] = card_; assert call(phone + "snapshot")[1]["run"] == want, card_
    # The app reads each of these: a name it doesn't know would leave the rows out again.
    reader = source("HearthKit/Sources/HearthKit/CpBrainSnapshotRead.swift")
    assert set(re.findall(r'settings\["(\w+)"\]', reader)) - set(stub.SETTINGS) == {"fullSpeedOnly"}, "the app reads a setting the stub doesn't send"
    # The one exception: the brain has it turned off, leaves it out and refuses it (F-44). Turned on, its switch needs its case back.
    policy = re.findall(r"static let fullSpeedEnabled = (\w+)", source("brain/Sources/BrainCore/Runtime/AutoState.swift"))
    assert policy == ["false"], ("'Full speed only' is on in the brain now: the stub must send and take it, and its switch needs a case", policy)
    assert stub.save_settings({"fullSpeedOnly": True}) == "unsupported-setting" and 'unsupportedSetting = "unsupported-setting"' in source("brain/Sources/BrainCore/API/APIInput+Settings.swift")
    stations_ = source("HearthCore/Sources/HearthCore/HaBrainStations.swift")
    assert set(re.findall(r'object\["(deviceId|name|level|ports|twoPort|excluded|maxPowerKw)"\]', stations_)) <= {*stub.CHARGERS[0], "excluded"}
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
    # The big home: its lights stand on the pages the page cases name, switch like the others, and are gone with the next stage.
    demo = [("Kitchen", "on"), ("Living Room", "on"), ("Bedroom", "off"), ("Porch", "on"), ("Corner lamp", "off")]
    usual, stub.DATA["ha"] = stub.DATA["ha"], {"states": [{"entity_id": "light." + n.lower().replace(" ", "_"), "state": v, "attributes": {}} for n, v in demo],
        "templates": {"lights": json.dumps([{"entity_id": "light." + n.lower().replace(" ", "_"), "name": n, "state": v, "since": "x"} for n, v in demo])}}
    def pages(size):   # orderedLights: lit first, then by name (no light here has an area)
        drawn = sorted(call("/api/template", {"template": "{{ states.light }}"})[1], key=lambda l: (l["state"] != "on", l["name"].lower()))
        return [[f"{l['name']}, {l['state'].capitalize()}" for l in drawn[i:i + size]] for i in range(0, len(drawn), size)]
    seen = {}
    for g in json.load(open(os.path.join(root, "docs/tap-matrix/cases.json")))["groups"]:
        if not g["id"].startswith("ws:lights-page-"): continue
        call("/_stub/stage", dict({"id": "s"}, **{k: g["seed"][k] for k in ("home", "haPatch") if k in g["seed"]}))
        lit = (g["seed"]["family"], tuple(sorted(l["entity_id"] for l in call("/api/template", {"template": "{{ states.light }}"})[1] if l["state"] == "on")))
        assert lit not in seen, f"{g['id']} and {seen[lit]} light the same: one's page stays for the other"
        seen[lit] = g["id"]
        now, all_pages = 0, pages(10 if g["seed"]["family"] == "large" else 6)
        for c in g["cases"]:
            for step in c["target"]["steps"]:
                if step.get("tap") in ("Next page", "Previous page"): now += 1 if step["tap"] == "Next page" else -1
                word = step.get("waitDrawn") or step.get("tap") or step.get("tapTwice")
                if word and ", O" in word: assert [i for i, page in enumerate(all_pages) if word in page] == [now], (g["id"], word, now, all_pages)
                if step.get("tapText") == "^Next page, unavailable$": assert now == len(all_pages) - 1, (g["id"], now)
            for word in c["expect"].get("all", []):
                if ", O" in word: assert any(t.startswith(word) for t in all_pages[now]) and sum(t.startswith(word) for page in all_pages for t in page) == 1, (g["id"], word)
                if word.endswith("page, unavailable"): assert now == (0 if word.startswith("Previous") else len(all_pages) - 1), (g["id"], word)
    assert len(seen) == 8, seen
    call("/_stub/stage", {"id": "s", "home": "big"}); call("/api/services/light/turn_on", {"entity_id": "light.studio"})
    assert state("light.studio") == "on" and card()["light.studio"] == "on" and len(card()) == 14
    call("/_stub/stage", {"id": "s"}); assert len(card()) == 5, "the big home outlived its stage"
    try: call("/_stub/stage", {"id": "s", "home": "bigger"}); raise SystemExit("an unknown home was served as the usual one")
    except urllib.error.HTTPError as error: assert error.code == 400
    stub.DATA["ha"] = usual
    # A delay the stub can't keep is refused: turned into "at once" it made a light that should never answer answer at once.
    for g in json.load(open("docs/tap-matrix/cases.json"))["groups"]:
        if (wait := g["seed"].get("confirmAfter")) is not None:
            assert call("/_stub/stage", {"id": "s", "confirmAfter": wait})[0] == 200 and stub.STATE["confirmAfter"] == wait, (g["id"], wait)
    for wait in (-1, 0, "5", True, stub.LONGEST_CONFIRM + 1):
        try: call("/_stub/stage", {"id": "s", "confirmAfter": wait}); raise AssertionError(f"accepted a delay of {wait!r}")
        except urllib.error.HTTPError as e: assert e.code == 400, wait
    call("/_stub/stage", {"id": "s"}); assert stub.STATE["confirmAfter"] == 0
    # N-GOODNIGHT: an answer that comes late only for a read asked for in its window after the run began, and said in the log; what the
    # house reads from one service call on. The next stage post ends both.
    late = lambda: [e for e in stub.LOG if "lateAnswer" in e]
    call("/_stub/stage", {"id": "s", "lateReads": {"from": 0.4, "until": 30, "for": 0.3}, "afterService": {"cover.close_cover": {"light.a": {"state": "closing"}}}})
    call("/api/states/light.a"); assert not late(), "a read was held before a run began"
    call("/_stub/event", {"kind": "goodnight", "run": "started"}); call("/api/states/light.a"); assert not late(), "held before its window"
    time.sleep(0.5); began = time.time(); call("/api/states/light.a"); assert time.time() - began >= 0.3 and len(late()) == 1 and late()[0]["lateAnswer"] == "/api/states/light.a", late()
    call("/api/services/light/turn_off", {"entity_id": "light.b"}); assert call("/api/states/light.a")[1]["state"] != "closing"
    call("/api/services/cover/close_cover", {"entity_id": "cover.x"}); assert call("/api/states/light.a")[1]["state"] == "closing"
    held = len(late()); call("/_stub/stage", {"id": "s"}); assert call("/api/states/light.a")[1]["state"] != "closing" and len(late()) == held and stub.STATE["goodnightAt"] is None
    # W-ALARM-DOOR: a door that opens some seconds after the Arm, by its own time; never in a later stage.
    opened = lambda: (lambda s: (s["state"], s.get("last_changed")))(call("/api/states/light.a")[1])
    after = {"id": "s", "afterService": {"alarm_control_panel.alarm_arm_home": {"light.a": {"state": "on", "in": 1.2}}}}
    call("/_stub/stage", {"id": "s"}); shut = opened()
    call("/_stub/stage", after); armed_at = stub.now_iso(); call("/api/services/alarm_control_panel/alarm_arm_home", {}); assert opened() == shut
    time.sleep(1.5); assert opened()[0] == "on" and opened()[1] > armed_at, (opened(), armed_at)
    call("/_stub/stage", after); call("/api/services/alarm_control_panel/alarm_arm_home", {}); call("/_stub/stage", {"id": "s"}); time.sleep(1.5); assert opened() == shut, "it opened in a later stage"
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
    # A refused service is Home Assistant's own "no" (4xx), a failed one isn't; and the app's log is counted by words and time.
    import urllib.error
    def code(mode):
        call("/_stub/stage", {"id": "s", "serviceMode": mode})
        try: call("/api/services/light/turn_on", {"entity_id": "light.b"}); return 200
        except urllib.error.HTTPError as e: return e.code
    assert (code("refuse"), code("fail"), code("ok"), code("nonsense")) == (400, 500, 200, 200)
    def read_code():
        try: return call("/api/states") and 200
        except urllib.error.HTTPError as e: return e.code
    assert read_code() == 200 and code("down") == 500 == read_code(), "the home goes away with the command, reads and all"
    assert read_code() == 500, "it stays away"; call("/_stub/stage", {"id": "s"}); assert read_code() == 200, "until the next stage"
    said = [e for e in stub.LOG if e.get("answered")]; assert [(e["answered"], e["code"]) for e in said] == [("light.turn_on", 400)], "only a refusal is written down as answered"
    stub.SERVICE_LATE_S, began = 0.3, time.time(); assert (code("late"), code("late-fail"), code("ok")) == (200, 500, 200) and time.time() - began >= 0.6, "a late service answers late, then as asked"
    # A held reload: nothing is answered from the first read on, for that long; then as ever, and a new stage ends it.
    held = lambda: call("/_stub/held")[1]["held"]
    call("/_stub/stage", {"id": "s", "readHold": 1}); assert not held(), "it starts with the first read"
    began = time.time(); t = threading.Thread(target=lambda: call("/api/states")); t.start(); time.sleep(0.4); assert held() and began <= call("/_stub/held")[1]["since"] <= began + 0.4, "since when it is held"; t.join(); assert 0.9 < time.time() - began < 4 and not held()
    began = time.time(); call("/api/states"); assert time.time() - began < 0.8, "only once"
    for bad in (-1, 21, "6", None): call("/_stub/stage", {"id": "s", "readHold": bad}); assert stub.STATE["readHold"] == 0, bad
    line = lambda t, m: json.dumps({"timestamp": f"2026-12-22 13:50:{t:02d}.500000-0800", "eventMessage": m})
    at = 1797976235.0   # 13:50:35 there
    lines = ["Filtering the log data", line(30, "tile tap sends nothing: used"), line(36, "tile tap sends nothing: used"), line(37, "tile command done"), "", '{"count": 3}']
    assert len(stub.said_since(lines, "tile tap sends nothing", at)) == 1 and len(stub.said_since(lines, "tile tap", at - 10)) == 2 and stub.said_since(lines, "none", 0) == [] and len(stub.said_since(lines, "none|tile tap", at - 10)) == 2
    assert stub.lock_tile_record(False) is None and stub.lock_tile_record(True), "with no Simulator nothing can be locked, and it says so"
    assert stub.app_said("TileRun", "x", 0) is None, "with no Simulator its log can't be read"
    # 101's record in Hearth's store (QA-500, d): each planted fault is refused and leaves the store as it was; no Simulator is used here.
    import fcntl, hashlib, types
    assert stub.seed_alarm_record() == "no Simulator of this run" == stub.alarm_record_stands()
    udid, other_ = "11111111-2222-3333-4444-555555555555", "99999999-2222-3333-4444-555555555555"
    stub.DEVICES, stub.STORE_LOCK_S, real_run, ours = d + "/devices", 0.3, stub.subprocess, dict(stub.DATA)
    def store(of): return f"{stub.DEVICES}/{of}/data/Containers/Shared/AppGroup/G/Library/Application Support/HAState"
    def answer(*groups): stub.subprocess = types.SimpleNamespace(SubprocessError=real_run.SubprocessError, TimeoutExpired=real_run.TimeoutExpired, run=lambda *a, **k: types.SimpleNamespace(returncode=0, stderr="", stdout="".join(f"group.com.rohit.hearth\t{g}\n" for g in groups)))
    group = lambda of: store(of).split("/Library/")[0]
    before = {"version": 1, "alarmRevision": "r", "scope": "s", "readings": {"alarm_control_panel.home_alarm": {"checkedAt": 1, "json": '{"state": "armed_home"}'}}}
    for of in (udid, other_):
        os.makedirs(store(of)); open(store(of) + "/ha-state.lock", "w").close(); json.dump(before, open(store(of) + "/ha-state.json", "w")); os.chmod(store(of) + "/ha-state.json", 0o600)
    path = store(udid) + "/ha-state.json"; now_ = lambda: json.load(open(path)); put = lambda v: json.dump(v, open(path, "w"))
    stub.DATA["udid"] = udid
    for wrong, why in (((), "0 App Groups"), ((group(udid), group(udid)), "2 App Groups"), ((group(other_),), "isn't inside this run's Simulator"), ((d,), "isn't inside this run's Simulator")):
        answer(*wrong); assert why in (stub.seed_alarm_record() or ""), wrong
    answer(group(udid))
    with open(store(udid) + "/ha-state.lock") as lock_:
        fcntl.flock(lock_, fcntl.LOCK_EX); assert stub.seed_alarm_record() == "the store's lock wasn't free in time"
    put({**before, "alarmOperation": {"id": "x"}}); assert "already" in stub.seed_alarm_record() and now_()["alarmOperation"] == {"id": "x"}; put(before)
    good, honest = stub.ALARM_RECORD, stub.with_record
    stub.ALARM_RECORD = d + "/none.json"; assert "FileNotFoundError" in stub.seed_alarm_record()
    open(d + "/other.json", "w").write("{}"); stub.ALARM_RECORD = d + "/other.json"; assert "isn't the one that was read" in stub.seed_alarm_record(); stub.ALARM_RECORD = good
    stub.with_record = lambda held, made: {**honest(held, made), "scope": "another"}; assert "more than the alarm command" in stub.seed_alarm_record(); stub.with_record = honest
    assert now_() == before and "the record is gone" == stub.alarm_record_stands(), "a refused record leaves the store as it was"
    assert stub.seed_alarm_record() is None and stub.only_the_alarm_changed(before, now_()) and now_()["alarmOperation"] == json.load(open(good))["alarmOperation"]
    assert os.stat(path).st_mode & 0o777 == 0o600 and sorted(os.listdir(store(udid))) == ["ha-state.json", "ha-state.lock"] and json.load(open(store(other_) + "/ha-state.json")) == before
    assert "no reading" in stub.alarm_record_stands(); seeded = now_()
    read_as = lambda state: put({**seeded, "readings": {"alarm_control_panel.home_alarm": {"checkedAt": time.time() - 978307200 + 1, "json": json.dumps({"state": state})}}})
    read_as("disarmed"); assert "doesn't say armed" in stub.alarm_record_stands()
    read_as("armed_home"); assert stub.alarm_record_stands() is None
    # The command is taken away, and nothing else: not without this run's Simulator or the lock, and nothing is written when there is none.
    full = now_()
    with open(store(udid) + "/ha-state.lock") as lock_:
        fcntl.flock(lock_, fcntl.LOCK_EX); assert stub.clear_alarm_command() == "the store's lock wasn't free in time" and now_() == full
    clean = stub.only_the_alarm_changed; stub.only_the_alarm_changed = lambda a, b: False; assert "more than the alarm command" in stub.clear_alarm_command() and now_() == full; stub.only_the_alarm_changed = clean
    stub.DATA["udid"] = other_; assert "isn't inside this run's Simulator" in stub.clear_alarm_command(); stub.DATA["udid"] = udid; assert now_() == full
    whole = stub.with_store   # Hearth writes between the change and the look
    def between(change, calls=[]):
        calls.append(1)
        if len(calls) == 2: put({**now_(), "scope": "another"})
        return whole(change)
    stub.with_store = between; assert "Hearth wrote to it in between" in stub.clear_alarm_command(); stub.with_store = whole; put(full)
    assert stub.clear_alarm_command() is None and stub.LOG[-1].get("alarmRecord") == "cleared" and stub.LOG[-1].get("action") == "disarm"
    put(full); assert stub.clear_alarm_command() is None and "alarmOperation" not in now_() and now_()["alarmRevision"] != full["alarmRevision"] and stub.only_the_alarm_changed(full, now_())
    assert os.stat(path).st_mode & 0o777 == 0o600 and sorted(os.listdir(store(udid))) == ["ha-state.json", "ha-state.lock"] and stub.alarm_record_stands() == "the record is gone"
    empty = now_(); assert stub.clear_alarm_command() is None and now_() == empty and stub.LOG[-1].get("alarmRecord") == "nothing to clear", "nothing to take away, and the store was written"
    assert stub.seed_alarm_record() is None; put(full)
    made_ = json.load(open(good))["alarmOperation"]; assert made_["action"] == "disarm" and made_["sendUncertain"] is True and "endedAt" not in made_ and made_["entityID"] == cases.ALARM
    assert not any("scope" in e or "readings" in e for e in stub.LOG if "alarmRecord" in e), "nothing of the store goes into the log"
    stub.subprocess, stub.DATA["udid"] = real_run, ours.get("udid")
    print("ok   the stub: only the alarm command is taken away; refused with the lock held, another Simulator, another change or a write by Hearth in between")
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
assert {k[1] for k in answers if k[0] == "cpw"} == {"accept", "snooze", "leave", "rejoin", "stop", "done"}
# A command is judged by the word the phone sends, read here from the app's own code: 13 cases waited for the card's "unsnooze", which is sent
# as "rejoin", so none of them could ever pass.
import re as words_re
code = source("HearthKit/Sources/HearthKit/CpBrainCommand.swift") + source("HearthKit/Sources/HearthKit/CpBrainPlugCheck.swift")
action = code[code.index("public static func action("):code.index("static let autoOffName")]
own = words_re.search(r'case ([^:]+):\s+return CpBrainCommandRequest\(word: name', action)[1]
sends = set(words_re.findall(r'"(\w+)"', own)) | set(words_re.findall(r'word: "(\w+)"', code))
used = {c["expect"]["command"] for g in seeds.values() for c in g["cases"] if c["expect"].get("command")} | \
       {w for g in seeds.values() for c in g["cases"] for s in (c["target"].get("steps") or []) for w in s.get("sent") or [] if "." not in w}
assert {"accept", "rejoin", "joinAuto", "checkPlugs"} <= sends and "unsnooze" not in sends and used <= sends, ("a case waits for a word the phone never sends", used - sends)
kinds = source("brain/Sources/BrainCore/API/CommandQueue.swift"); kinds = kinds[kinds.index("enum BrainCommandKind"):]; kinds = kinds[:kinds.index("public var action")]
takes = {w for line in words_re.findall(r"^    case (.+)$", kinds, words_re.M) for w in line.split(", ")}
assert {"accept", "rejoin", "joinAuto"} <= takes and used <= takes, ("a case waits for a word the brain doesn't take", used - takes)
said = {(r["id"], w) for r in json.load(open("docs/tap-matrix/intent-table.json"))["rows"] if r["id"].startswith(("CPW-", "CPB-", "LA-", "DI-"))
        for w in words_re.findall(r"sends `(\w+)`", r["expected"])}
assert ("LA-19-REJOIN", "rejoin") in said and {w for _, w in said} <= sends & takes, ("a row names a word that is never sent", sorted(x for x in said if x[1] not in sends & takes))
print("ok   every command a case waits for, or a row names, is a word the phone sends and the brain takes")
assert {k[1] for k in answers if k[0] == "cpb"} == {"join", "joinAuto", "autoOff", "autoOn"}
modes = {}
for gid, g in seeds.items():
    mode = g["seed"].get("commandMode")
    if gid.startswith(("cpw:", "cpb:")) and mode: modes.setdefault((gid[:3], gid.split(":")[3].replace("unsnooze", "rejoin") if gid.count(":") >= 3 else "accept"), {}).setdefault(mode, []).extend(g["cases"])
assert set(modes) == set(answers), set(modes) ^ set(answers)
for (surface, command), by in modes.items():
    assert set(by) == ({"fail", "lost", "hang"} if command == "accept" else {"fail", "lost", "slow"}), (surface, command)
    for mode, cs in by.items():
        for c in cs:
            names = [n for s in c["target"]["steps"] for n in s.get("sent", [])]
            assert names in ([command], []) and (names or c["expect"].get("count") == 2), (surface, command, mode)
            if c["expect"]["outcome"] == "sends":
                assert c["expect"]["command"] == command and (surface == "cpb" or command == "accept" or c["row"] in answers[surface, command]), (command, c["row"])
for gid, g in seeds.items():   # each on a card nothing was asked on before
    if gid.startswith("cpb:") and g["seed"].get("commandMode") in ("slow", "fail", "lost"): assert len(g["cases"]) == 1 and [x["method"] for x in groups].count(g["method"]) == 1, gid
store_ = source("Shared/CpPendingConfirmStore.swift"); import safety_alerts
assert '"cp.pendingConfirm.\\(surface.rawValue)"' in store_ and set(safety_alerts.OPEN_STEPS) == {"cp.pendingConfirm.widget", "cp.pendingConfirm.liveActivity"}, "where Hearth keeps an open question changed"
for mode in ("fail", "lost"):   # each length after a failed and an unanswered Snooze, once, with its own minutes
    cs = seeds[f"cpw:04-offer:{mode}:snooze"]["cases"]; assert [(c["row"], c["target"]["steps"][-1]["tap"], c["expect"].get("minutes")) for c in cs] == \
        [("CPW-16-10", "10 min", 10), ("CPW-16-NOTYET", "Not yet", None), ("CPW-16-30", "30 min", 30), ("CPW-16-60", "60 min", 60)] and all(c["expect"].get("count", 1) == 1 for c in cs), mode
print("ok   every ChargePoint widget command: working, failed and unanswered, each sent once")
# B-zero (ruling c): its yes-answer is never tapped.
zero = [s.get("tap") for c in seeds["cpb:B-zero"]["cases"] for s in c["target"].get("steps", [])]
assert "Join & start auto" not in zero and "Join" not in zero and zero.count("Cancel") == 2, zero
print("ok   the stub switches what it's told to switch, and only that, until the next stage")
print("ok   a delayed confirmation comes after its time, and never into a later stage")
print("ok   the stub's lost command: accepted, no row, and a retry under a new id is a send no case declares")
# Which charger a command named, as the stub writes it beside the command: the one its snapshot shows then, or another.
was = dict(stub.STATE)
offer = {"phase": "ACCEPT_PENDING", "deviceId": 1, "port": 1, "stationIds": [1, 2], "startMs": 1797886919985}
stub.STATE.update(snapshot={"target": offer, "stopTarget": {"sessionId": 7}}, delta=0.0, exportNow=None, rows=[])
shown = stub.current_snapshot()
for word in stub.TARGETED:
    named = lambda t: stub.charger({"command": word, "target": t})
    assert named(shown["target"]) == "right" and named(None) == "none", word
    for other in ({"deviceId": 2}, {"port": 2}, {"stationIds": [1]}, {"startMs": 1}, {"phase": "PASS"}):
        assert named(dict(shown["target"], **other)) == "wrong", (word, other)
    assert named({k: v for k, v in shown["target"].items() if k != "port"}) == "wrong" and named(shown["stopTarget"]) == "wrong", word
stop = lambda t: stub.charger({"command": "stop", "target": t})
assert stop(shown["stopTarget"]) == "right" and stop({"sessionId": 8}) == "wrong" and stop(shown["target"]) == "wrong" and stub.charger({"command": "stop"}) == "none"
assert stub.charger({"command": "leave"}) == "none" and stub.charger({"command": "leave", "target": shown["target"]}) == "wrong"
stub.STATE["snapshot"] = {}; assert stub.charger({"command": "accept", "target": offer}) == "wrong", "no offer is shown, and one was named"
# Stop's session, by the brain's own rule: only a whole number above 0 that may be stopped, else null, and the key is always there.
charging = lambda **c: {"phone": {"state": {"charging": c}}}
for c, want in ((dict(canStop=True, sessionId=9), {"sessionId": 9}), (dict(canStop=False, sessionId=9), None), (dict(sessionId=9), None), (dict(canStop=True), None),
                (dict(canStop=True, sessionId=0), None), (dict(canStop=True, sessionId=True), None), (dict(canStop=True, sessionId="9"), None), (dict(canStop=1, sessionId=9), None)):
    stub.STATE["snapshot"] = charging(**c); s = stub.current_snapshot(); assert "stopTarget" in s and s["stopTarget"] == want, (c, s["stopTarget"])
stub.STATE["snapshot"] = {}; assert stub.current_snapshot()["stopTarget"] is None
stub.STATE["snapshot"] = charging(canStop=True, sessionId=9); assert stop({"sessionId": 9}) == "right" and stop({"sessionId": 8}) == "wrong"
stub.STATE["noSession"] = True; assert stub.current_snapshot()["stopTarget"] is None and stop({"sessionId": 9}) == "wrong", "a stage without a session names one"
brain_ = source("brain/Sources/BrainCore/Runtime/BrainPhoneView.swift").split("static func stopTarget(", 1)[1].split("\n    }\n", 1)[0]
assert "identity.sessionID" in brain_ and "charging?.canStop == true else { return nil }" in brain_ and "StopTarget(sessionId: session)" in brain_, "the brain's rule for stopTarget changed"
assert "c.encodeExplicitly(dto.stopTarget.map { StopTargetJSON(sessionId: $0.sessionId) }, forKey: .stopTarget)" in source("brain/Sources/BrainCore/API/SnapshotDTO.swift"), "null or absent"
assert "var stopIsLive: Bool { canStop == true && stopTarget != nil }" in source("HearthCore/Sources/HearthCore/CpBrainKeyOrigin.swift")
stub.STATE["noSession"] = False
# A charging stage with its charger: the charger of the hold its card came from, in the form of the push the brain recorded.
import tempfile as tempfile_, shutil as shutil_
DEMO_, dir_was = {"charger": "HBR7 - 14 P2", "deviceId": 1, "port": 1}, stub.DATA.get("dir")
hold_ = {"target": {"phase": "PENDING_PLUG_IN", "deviceId": 1, "port": 1, "stationIds": [1, 2], "startMs": 1797886919985},
         "phone": {"state": {"waitlist": {"auto": True, "kind": "inLine", "place": 3, "stations": 43, "state": "PENDING_PLUG_IN", "offer": dict(DEMO_, startMs=1797886919985, untilMs=1797888719985)}}}}
bare_ = lambda **more: {"target": None, "phone": {"state": {"charging": {"canStop": True, "sessionId": 9}, "waitlist": {"kind": "notQueued"}}}, **more}
t_ = tempfile_.mkdtemp(); os.makedirs(t_ + "/stages"); json.dump(hold_, open(t_ + "/stages/20-on-hold.json", "w")); stub.DATA["dir"] = t_
stub.STATE["snapshot"] = bare_(); s = stub.current_snapshot(); assert s["target"] is None and s["phone"]["state"]["waitlist"] == {"kind": "notQueued"}, "without being asked for, a charger"
stub.STATE["withCharger"] = True; s = stub.current_snapshot(); push = json.loads(source("brain/Tests/BrainCoreTests/Fixtures/phone-push/charging.json"))["snapshot"]
shape = lambda v: {k: shape(x) for k, x in v.items()} if isinstance(v, dict) else [type(v[0])] if isinstance(v, list) else type(v)
for ours, real in ((s["target"], push["target"]), (s["stopTarget"], push["stopTarget"]), (s["phone"]["state"]["waitlist"], push["phone"]["state"]["waitlist"])):
    assert shape(ours) == shape(real), (ours, real)
wait_, real_ = s["phone"]["state"]["waitlist"], push["phone"]["state"]["waitlist"]
assert (s["target"]["phase"], s["target"]["startMs"]) == (push["target"]["phase"], push["target"]["startMs"]) == ("CHARGING", None)
assert [(w["kind"], w["state"], w["offer"]["startMs"], w["offer"]["untilMs"]) for w in (wait_, real_)] == [("inLine", "CHARGING", 0, 0)] * 2
assert {k: wait_["offer"][k] for k in DEMO_} == DEMO_ and s["target"] == dict(hold_["target"], phase="CHARGING", startMs=None) and s["stopTarget"] == {"sessionId": 9} and stop({"sessionId": 9}) == "right"
assert not any(str(v) in json.dumps(s) for v in (push["target"]["deviceId"], push["stopTarget"]["sessionId"], push["phone"]["state"]["location"]["city"])), "the recorded push's own values"
barred_ = bare_(); barred_["phone"]["state"]["charging"]["canStop"] = False; stub.STATE["snapshot"] = barred_; s = stub.current_snapshot()
assert s["target"] == dict(hold_["target"], phase="CHARGING", startMs=None) and s["stopTarget"] is None and s["phone"]["state"]["waitlist"]["state"] == "CHARGING", "a session that can't be stopped keeps its charger and names no session"
for other in (bare_(target=offer), {"phone": {"state": {"waitlist": {"kind": "notQueued"}}}}, hold_, {}):   # names one itself, charges nothing, a hold, nothing
    assert stub.with_charger(other) is None, other
stub.STATE["withCharger"] = False; stub.DATA["dir"] = dir_was; shutil_.rmtree(t_)
brain_ = source("brain/Sources/BrainCore/Runtime/BrainPhoneView.swift").split("static func target(_ reading", 1)[1].split("\n    }\n", 1)[0]
assert "guard identity.queued, cpHasActionableQueue(reading.observation) else { return nil }" in brain_, "the brain's rule for target changed"
assert "guard record.state != nil, let target = record.target else { return nil }" in source("HearthKit/Sources/HearthKit/CpBrainCommandFeedback.swift"), "the app's rule for the keys' origin changed"
charged = {g["id"]: g for g in groups if g["seed"].get("stopTarget") == "with-charger"}
none_named = {g["id"]: g for g in groups if g["seed"].get("stopTarget") == "no-charger"}   # QA-520: the state itself, by the brain's answer and by the seam
assert set(none_named) == {"la:23-charging:inert", "la:23-charging:no-charger", "la:23-charging:no-charger:xxxl"} and all((g["seed"]["keys"], g["seed"]["notKeys"], [(c["row"], c["target"], c["expect"]) for c in g["cases"]]) ==
    (["Open app"], ["Stop"], [("LA-23-OPEN", {"kind": "key", "label": "Open app"}, cases.OPEN_CP)]) for g in none_named.values()) and [i for i, g in none_named.items() if g.get("proofOnly")] == ["la:23-charging:no-charger:xxxl"]
# Each "Open app" row is approved by its own ruling: these 18 on 2026-12-20, every later one by name, with its date.
OPEN_18 = {"CPB-IDLE-OPEN", "CPB-NOTALLOWED", "CPB-WAITING", "CPW-18-OPEN", "CPW-20-OPEN", "CPW-27-OPEN", "CPW-28-OPEN", "CPW-X-CANSTOPFALSE", "CPW-X-HOLDUP-OPEN", "CPW-X-LAPSED-OPEN",
           "CPW-X-PROMPTUP-OPEN", "CPW-X-SNOOZEUP-OPEN", "LA-18-OPEN", "LA-20-OPEN", "LA-27-OPEN", "LA-X-CANSTOPFALSE", "LA-X-LAPSED-OPEN", "LA-X-PROMPTUP"}
# These rows tap every key of their stages, Open app among them: they are no substitutes, and no ruling names them. Each must tap other keys too.
EVERY_KEY = {"CPW-X-STALE-KEYS", "DI-X-KEYS", "LA-X-STALE"}
def open_faults(older, later, said, tapped):
    bad = [f"{r}: in the list of 2026-12-20 without that ruling" for r in sorted(set(older) - OPEN_18)] + [f"{r}: gone from the list" for r in sorted(OPEN_18 - set(older))]
    bad += [f"{r}: tapped as Open app without a ruling" for r in sorted(tapped - set(older) - set(later) - EVERY_KEY)]
    for r in sorted(set(older) | set(later)):
        got = (said.get(r) or {}).get("approval") or {}
        day = {"LA-23-OPEN": "2026-12-25"}.get(r, "2026-12-20" if r in OPEN_18 else None)
        if day is None or got.get("date") != day or not got.get("by") or not got.get("ruling"): bad.append(f"{r}: approval {got.get('date')}, ruled {day}")
        if r in later and (r in older or got != later[r]): bad.append(f"{r}: not its own ruling")
    return bad
said_ = json.load(open("docs/tap-matrix/cases.json"))["notAutomated"]
tapped_ = {c["row"] for g in groups for c in g["cases"] if c["expect"] == cases.OPEN_CP}
assert open_faults(cases.OPEN_ROWS, cases.OPEN_LATER, said_, tapped_) == [], open_faults(cases.OPEN_ROWS, cases.OPEN_LATER, said_, tapped_)
assert all({c["expect"]["outcome"] for g in groups for c in g["cases"] if c["row"] == r} > {"openAppKey"} and r not in said_ for r in EVERY_KEY)
old_ = {"approval": dict(cases.APPROVER, ruling="copied")}
for older, later, said, tapped, want in (
        (cases.OPEN_ROWS + ["LA-99-OPEN"], cases.OPEN_LATER, {**said_, "LA-99-OPEN": old_}, tapped_, "LA-99-OPEN: in the list of 2026-12-20"),
        (cases.OPEN_ROWS + ["LA-23-OPEN"], {}, {**said_, "LA-23-OPEN": old_}, tapped_, "LA-23-OPEN: in the list of 2026-12-20"),
        (cases.OPEN_ROWS, {**cases.OPEN_LATER, "LA-99-OPEN": {}}, said_, tapped_, "LA-99-OPEN: approval None"),
        (cases.OPEN_ROWS, cases.OPEN_LATER, said_, tapped_ | {"LA-99-OPEN"}, "LA-99-OPEN: tapped as Open app"),
        (cases.OPEN_ROWS, cases.OPEN_LATER, {**said_, "LA-23-OPEN": old_}, tapped_, "LA-23-OPEN: approval 2026-12-20"),
        (cases.OPEN_ROWS, cases.OPEN_LATER, {**said_, "LA-18-OPEN": {"approval": dict(cases.APPROVER, date="2026-12-25", ruling="x")}}, tapped_, "LA-18-OPEN: approval 2026-12-25")):
    assert any(f.startswith(want) for f in open_faults(older, later, said, tapped)), want
print("ok   LA-23-OPEN carries its own ruling of 2026-12-25, the 18 older Open-app rows theirs of 2026-12-20; a new row without one is refused")
assert all("Stop" not in g["seed"].get("cardNot", []) and "Snooze" in g["seed"].get("cardNot", ["Snooze"]) for g in none_named.values()), "a card with Stop is told from the hold, and then by its own words"
assert eng.index('seed["stubFirst"] as? Bool == true') < eng.index('launch(["-cpCardStage"') and eng.index('(seed["notKeys"] as? [String] ?? [])') < eng.index("var ranOut = false, used = false"), "a foreign key is seen before any tap"
want_ = {g["id"] for g in groups if g["surface"] in ("cp-lock", "cp-island", "cp-compact") and g["seed"].get("stage") in (*cases.LA_CHARGER, "X-canstop-false")} - set(none_named)
assert set(charged) == want_ and len(charged) == 20 and len({g["method"] for g in charged.values()}) == 19, sorted(set(charged) ^ want_)
no_stop = charged["la:X-canstop-false"]   # its charger is named and its session may not be stopped: only the canStop rule is left to draw "Open app"
assert (no_stop["method"], no_stop["seed"]["keys"], [(c["row"], c["expect"]) for c in no_stop["cases"]]) == ("testLiveActivity13", ["Open app"], [("LA-X-CANSTOPFALSE", cases.OPEN_CP)]) and "Stop" in no_stop["seed"]["cardNot"]
assert cases.LA_CHARGER == tuple(sid for sid in cases.CARD_FROM if cases.LA_STAGE_KEYS[sid] == ["Stop"]), "a stage whose card draws Stop has no charger"
print("ok   a charging Live Activity names its charger as the brain's recorded push does; the widget's stages stay as exported")
none_ = [g for g in groups if g["seed"].get("stopTarget") not in (None, "no-charger", "with-charger")]
assert [(g["id"], g["seed"]["stopTarget"], [(c["row"], c["target"]["steps"], c["expect"]["outcome"]) for c in g["cases"]]) for g in none_] == [
    ("cpw:23-charging:no-session", "none", [("CPW-ALL-OFFKEY", [{"tapText": "^Stop$"}], "noop")])] and '"afterService", "stopTarget"]' in eng
stays = {g["id"]: g["seed"]["mayStillSay"] for g in groups if "mayStillSay" in g["seed"]}
assert stays == {f"cpw:{sid}:{mode}:{c}": w for sid, c, w in (("04-offer", "snooze", "Didn't snooze"), ("07-offer-no-snoozes", "leave", "Didn't leave"), ("19-snoozed", "unsnooze", "Didn't rejoin"),
                 ("23-charging", "stop", "Didn't stop"), ("21-not-charging", "done", "Didn't work")) for mode in ("fail", "lost")}, stays
line_ = source("HearthCore/Sources/HearthCore/CpWidgetCommands.swift").split("func cpFailedLine(", 1)[1].split("\n}\n", 1)[0]
for c, w in cases.STAYS_SAID.items(): assert re.search(rf'case [^\n]*"{c}"[^\n]*: "{w}"', line_) or (f'"{c}"' not in line_ and f'default: "{w}"' in line_), (c, w)
assert "failureShownFor: TimeInterval = 5 * 60" in source("HearthKit/Sources/HearthKit/CpBrainCommandFeedback.swift"), "how long a failure stays said changed"
e_ = fun("ensureBase"); assert e_.index("if now == sig { return true }") < e_.index("Self.oneTextMore(now, than: sig), liveCount(line, button: false, in: frame()) == 1 else { return false }")
print("ok   after a failed or unanswered command the next case starts on the card that still says so: that one line more, every key as before")
print("ok   Stop's session is the brain's own: named where it may be stopped, null elsewhere, and one stage without it")
stub.STATE.clear(); stub.STATE.update(was)
assert set(stub.TARGETED) | {"stop"} == set(symptoms.TARGETED)
import re as _re
words = _re.search(r"targetedWords: Set<String> = \[(.*?)\]", open("HearthKit/Sources/HearthKit/CpBrainCommand.swift").read()).group(1)
assert set(_re.findall(r'"(\w+)"', words)) == set(stub.TARGETED), "the app's own list of commands that name a charger changed"
assert set(_re.findall(r'"(\w+)"', _re.search(r"static let targeted: Set<String> = \[(.*?)\]", eng).group(1))) == set(symptoms.TARGETED)
print("ok   exact targets: the stub tells the shown charger from another one, or none, for every command that names one")
print("ok   review of 7f18434f: each widget by its own identity; every Lock Screen key and every stamp is required")
# The send rule, on the examples the harness's self-test judges too, and against the real cases.
for e in symptoms.SEND_EXAMPLES:
    assert (symptoms.send_problem(e["expect"], symptoms.log_facts(e["log"])) is None) is e["ok"], e["name"]
lapsed = next(c for c in seeds["la:X-lapsed"]["cases"] if c["row"] == "LA-X-LAPSED-SIGNIN")
signin = dict(group="la:X-lapsed", case=lapsed["id"], row=lapsed["row"], target="key Sign in", outcome="opensUrl")
both = ["open hearth://brain-page", "open https://127.0.0.1:18480/dashboard/brain"]   # Hearth hands its own link on to the brain's page
assert symptoms.pass_problem(groups, dict(signin, facts=symptoms.log_facts(both))) is None
assert "not exactly the links" in symptoms.pass_problem(groups, dict(signin, facts=symptoms.log_facts(both[:1])))
assert "leave" in symptoms.pass_problem(groups, dict(signin, facts=symptoms.log_facts([*both, "leave"])))
for case in ("la:X-lapsed#99", None): assert symptoms.pass_problem(groups, dict(signin, case=case, facts=symptoms.log_facts([])))
heat = dict(group="w:Thermostat", row="W-THERMO-STEP", target="button Raise heat setpoint, now 68° (1 of 2)", outcome="sends")
up = "climate.set_temperature climate.hallway t="
said = lambda result, *log: symptoms.pass_problem(groups, dict(result, facts=symptoms.log_facts(list(log))))
assert said(heat, up + "69") is None and said(heat, up + "67") and said(heat, "climate.set_temperature climate.climate t=69") and said(heat, "lock.unlock lock.front_door")
# The exact target, on the real cases: every send names its device (or its key's own command), and for each of them the same
# send to another device, charger, temperature or mode is refused.
def bad_sends(expect):
    if expect.get("command"):
        word = expect["command"] + (f" {expect['minutes']}" if expect.get("minutes") else ""); n = expect.get("count", 1)
        return [word] * n, [[word + (" none" if expect["command"] in symptoms.TARGETED else " wrong")] * n, [word + " wrong"] * n]
    more = (f" t={expect['temperature']:g}" if "temperature" in expect else "") + (f" m={expect['mode']}" if "mode" in expect else "")
    if expect.get("entities"):   # one for each of them, never two for one
        each = [f"{expect['service']} {x}" for x in expect["entities"]]
        return each, [each[:1] * len(each), each[:-1], each[:-1] + [each[-1].split(".")[0] + ".another"]]
    call, n = f"{expect['service']} {expect['entity']}{more}", expect.get("count", 1)
    bad = [[f"{expect['service']} {expect['entity'].split('.')[0]}.another{more}"] * n, [f"{expect['service']}{more}"] * n]
    if "temperature" in expect: bad += [[f"{expect['service']} {expect['entity']} t={expect['temperature'] - 1:g}"] * n]
    if "mode" in expect: bad += [[f"{expect['service']} {expect['entity']} m=other"] * n]
    if ".turn_o" in expect["service"]: bad += [[call.replace(".turn_on ", ".turn_x ").replace(".turn_off ", ".turn_on ").replace(".turn_x ", ".turn_off ")] * n]
    return [call] * n, bad
every = [(c["id"], c["expect"]) for g in groups for c in g["cases"]] + [(f"{g['id']} {r['row']}", dict({k: v for k, v in r["expect"].items() if k != "calls"}, **{k: v for k, v in o.items() if k != "key"},
         **({"temperature": 70.0} if "step" in o else {}))) for g in groups for r in (g.get("discover") or {}).get("rules", []) + (g.get("near") or []) for o in r["expect"].get("calls", [])] \
    + [(f"{g['id']} {r['row']}", r["expect"]) for g in groups for r in (g.get("discover") or {}).get("rules", []) if r["expect"].get("entity")]
rules = [r["expect"] for g in groups for r in (g.get("discover") or {}).get("rules", []) + (g.get("near") or []) if r["expect"]["outcome"] in ("sends", "appSends")]
assert all(e.get("calls") or e.get("entity") for e in rules), "a rule that sends without its keys' exact commands"
tried = 0
for name, want in every:
    if want["outcome"] not in ("sends", "appSends"): continue
    good, bad = bad_sends(want); at = {"times": [5.0, 26.0]} if "secondAfter" in want else {}   # W-ALARM-SAFETY-ARM: its second send's time is judged too
    assert symptoms.send_problem(want, dict(symptoms.log_facts(good), **at)) is None, (name, want, good)
    for log in bad: assert symptoms.send_problem(want, dict(symptoms.log_facts(log), **at)), (name, want, log); tried += 1
    old = {k: v for k, v in symptoms.log_facts(good).items() if k not in ("calls", "chargers")}
    assert symptoms.send_problem(want, old), (name, "facts that don't say the target passed")
print(f"ok   exact targets: every send names its device, charger, temperature or mode; {tried} sends to another one are refused")
# The other lock and the other cover of the test home, beside a tile, a mode key and a near-key tap, by the result's own words.
door = dict(group="w:Home Alarm", outcome="sends")
for row, key, service, right, wrong in (("W-LOCK-UNLOCK", "Unlock Front Door", "lock.unlock", "lock.front_door", "lock.stargate_lock"),
                                        ("W-GARAGE-OPEN", "Open Garage", "cover.open_cover", "cover.garage_door", "cover.side_gate")):
    assert said(dict(door, row=row, target="button " + key), f"{service} {right}") is None and said(dict(door, row=row, target="button " + key), f"{service} {wrong}"), key
tile = dict(group="w:Lights", row="W-LIGHTS-TILE", outcome="sends", target="button Porch, On")
assert said(tile, "light.turn_off light.porch") is None and said(tile, "light.turn_on light.porch") and said(tile, "light.turn_off light.kitchen")
mode = dict(group="w:Thermostat#small", row="W-THERMO-MODEKEY", outcome="sends", target="button Set auto")
assert said(mode, "climate.set_hvac_mode climate.hallway m=heat_cool") is None and said(mode, "climate.set_hvac_mode climate.hallway m=heat")
edge = dict(group="near:Lights:Edges0", row="W-NEAR-EDGE", outcome="sends", target="Porch, On, left edge")
near_ids = {g["id"] for g in groups if any(r["row"] == "W-NEAR-EDGE" for r in g.get("near") or []) and g["id"].startswith("near:Lights")}
edge["group"] = sorted(near_ids)[0]
assert said(edge, "light.turn_off light.porch") is None and said(edge, "light.turn_off light.kitchen") and said(dict(edge, target="Attic, On, left edge"), "light.turn_off light.porch"), edge
print("ok   exact targets: the other lock, the other cover, another tile, on for off, another mode; a near-key tap by its own key")
print(f"ok   sends: {len(symptoms.SEND_EXAMPLES)} taps judged by what they sent and opened; Sign in that leaves is refused")
rc, ra = fun("runCase"), fun("resetAlarm")   # every case that got as far as its base clears its command, judged or not, and what comes meanwhile is seen
assert rc.index("guard ensureBase(") < rc.index("defer { if let since = resetSeq { resetAlarm(") < rc.index("settle(frame())") < rc.index("guard perform("), "a case that isn't judged leaves its command on the card"
assert ra.index("launch([") < ra.index("reseed()") < ra.index("let after = stubLog(since: since)") < ra.index("Self.sentInReset(") < ra.index("resetSeq = after.readable ? after.end : stubSeq()") < ra.index("if let late { record(") and "pass: false, detail: late)" in ra, "a command during the reset is lost"
def TAKES(text, reset):   # nothing sent, but a record written (345's red run): it is taken away there, and writing one sets the flag
    none = reset[reset.index("let sent = "):reset.index("let keys = ")]
    return (none.count("wrote = wroteRecord\n        wroteRecord = false\n        switch Self.cleanUp(sent: sent, wrote: wrote) {\n        case .nothing: return\n        case .command: break\n        case .record:\n") == 1 and none.rstrip().endswith("return\n        }")
            and none.count('            if stubAnswer("/_stub/alarm-record", ["do": "clear"])?["ok"] as? Bool != true {') == 1 and "couldn't be taken away" in none
            and text.count('if what == "write" { wroteRecord = true }\n                    let answer = stubAnswer("/_stub/alarm-record", ["do": what])') == 1)
assert TAKES(eng, ra), "a record its case wrote stays for the next method"
CALL = 'if stubAnswer("/_stub/alarm-record", ["do": "clear"])?["ok"] as? Bool != true {'
assert not TAKES(eng, ra.replace(CALL, "if false {")), "the clean-up without its call passed"
RULE = "{ !sent.isEmpty ? .command : wrote ? .record : .nothing }"
assert eng.count("static func cleanUp(sent: [String], wrote: Bool) -> CleanUp " + RULE) == 1, "nothing sent, nothing done: the old rule"
assert not TAKES(eng.replace('if what == "write" { wroteRecord = true }', ""), ra), "a write that sets no flag passed"
print("ok   a record that a case wrote is taken away at its end though nothing was sent; without the call, or without the flag, this is red")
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
app = eng[eng.index("private func perform("):]; app = app[:app.index("\n    }\n")]; assert app.count("tapAppKey(") == 5 and app.count("tapStill(") == 2 and "query.element" not in app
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
# QA-390: beside a tile of Quick and of Favourites that waits: seen waiting, then one tap in the 6 pt between it and the tile above, or beside it. The catcher takes it; the one command is the tile's own.
beside = [g for g in groups if g["method"] == "testTileBesideWaiting"]
assert [(g["seed"]["gallery"], g["seed"]["serviceMode"], bool(g.get("proofOnly"))) for g in beside] == [("Favourites", "hang", False), ("Quick", "hang", False)]
for g in beside:
    spots_ = [c["target"]["steps"] for c in g["cases"]]
    assert all(s[1]["waitDrawn"] == s[2]["tapSpot"]["over"] != s[0]["tap"] and s[1]["waitDrawn"].split(",")[0] == s[0]["tap"].split(",")[0] and len(s) == 3 for s in spots_), g["id"]
    assert [(s[2]["tapSpot"]["up"], s[2]["tapSpot"]["along"]) for s in spots_] == [(3.0, 0.5), (-28.0, -0.032)] and len({c["expect"]["entity"] for c in g["cases"]}) == 2, g["id"]
    assert all(c["row"] == "W-TILE-RUNNING" and c["expect"]["outcome"] == "sends" and c["expect"]["count"] == 1 and c["expect"]["exact"] for c in g["cases"]), g["id"]
# What moves in each working case, and where the app draws it: its own rings, sizes and words.
moving = {(g["id"], c["row"]): c["expect"]["moving"] for g in groups for c in g["cases"] if c["expect"].get("moving")}
assert moving == {("ws:alarm-working", "W-ALL-WORKING"): {"ring": False, "line": []}, ("cpw:04-offer:hang", "CPW-13-WORKING"): {"ring": True, "line": []}, ("near:ChargePoint-04-offer:RingSpots", "CPW-13-WORKING"): {"ring": True, "line": []}, ("near:ChargePoint-21-not-charging:KeepRing", "CPW-ALL-WORKING"): {"ring": True, "line": []},
                  ("ws:lock-held", "W-ALL-WORKING"): {"ring": False, "line": ["Locking front door…", "Waiting for the lock…"]},
                  **{(f"cpw:{sid}:slow:{command}", "CPW-ALL-WORKING"): {"ring": True, "line": []} for sid, _, _, command, *_ in cases.CPW_COMMANDS}}, moving
# Every command names itself while it runs and once it failed: a case that lets any command's words through hides a mix-up (QA-209).
words = cases.COMMAND_WORDS
assert len(set(words.values())) == len(words) - 1 and words["join"] == words["joinAuto"], words   # Auto-run joins first
def any_words(all_groups):
    return [(g["id"], c["row"], s) for g in all_groups for c in g["cases"] for s in c["target"].get("steps") or []
            if s.get("tapText") == "…$" or s.get("waitText") in ("…$", "try again$") or s.get("tapWorking") is True
            or s.get("tapKey") == "…$" or s.get("expectDrawn") in (["try again", "Not yet"], ["Couldn't", "Not yet"])]
assert not any_words(groups), any_words(groups)
for s in ({"tapText": "…$"}, {"waitText": "try again$"}, {"tapWorking": True}, {"tapKey": "…$"}, {"expectDrawn": ["Couldn't", "Not yet"]}):
    assert any_words([{"id": "g", "cases": [{"row": "R", "target": {"steps": [s]}}]}]), s
said_by = source("HearthKit/Sources/HearthKit/CpConfirmSending.swift")
for w in {w for pair in words.values() for w in pair}: assert f'"{w}"' in said_by or f'"{w}"' in source("HearthKit/Sources/HearthKit/CpLiveWorkingStep.swift"), w
key, alarm, row = source("Shared/Panels/BeaconPanelKey.swift"), source("Shared/AlarmBeaconView.swift"), source("Shared/AlarmCompactDoorRow.swift")
assert "ringSize: CGFloat = 13\n" in key and "keyIconGap: CGFloat = 5\n" in source("Shared/Panels/PanelMetrics.swift") and "ringGap: CGFloat = 5\n" in row and "ringGap" not in alarm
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
assert point.index("flowBlankTaps = blankTaps()") < point.index("NOT TAPPED: the catcher's count") < point.index("tap(p)"), "nothing shows that the tap on the step's empty part wasn't a key's"
# A widget's snapshot counts from the card's corner, a tap from the screen's (12-23, gone-3): no function that takes a card's snapshot may read a place from it.
# snapshotLabels only counts what it holds, and takes each place from the live element; marks compares two snapshots with each other. lights hands its frames on
# only as `drawn`, and liveLights compares only sizes with them: the places it returns, and lightsUnder asks, are the live elements'.
def snapshot_places(eng):
    """What reads a place from a card's snapshot; [] is good."""
    def fun(name): b = eng[eng.index(f"func {name}("):]; return b[:b.index("\n    }\n")]
    bad = []
    for body in re.split(r"\n(?=    (?:@\w+ )?(?:private |static |private\(set\) )*func )", eng):
        if "scope.snapshot()" in body or "scopeFor(card).flatMap" in body:
            name = re.search(r"func (\w+)", body).group(1); used = re.findall(r"\b(?:e|n|snap|root|s)\.frame\b|drawnTexts\(", body.split("\n    }\n")[0])
            if used and (name, used) not in [("snapshotLabels", ["n.frame"]), ("lights", ["e.frame"])]: bad.append((name, used))
    lights, held = fun("lights"), fun("liveLights")
    if not (lights.count("drawn.append((e.label, e.frame))") == 1 and lights.count("live.append(") == 1 and "live.append((label, frame))" in lights and "let frame = Self.liveRead(query.element(boundBy: i)" in lights
            and lights.rstrip().endswith("return Self.liveLights(drawn: Self.oneEach(drawn), live: Self.oneEach(live), card: card)")): bad.append("lights")
    if not (re.findall(r"\$0\.frame\.\w+", held) == ["$0.frame.width", "$0.frame.height"] and held.rstrip().endswith("return live")): bad.append("liveLights")
    return bad
assert not snapshot_places(eng), snapshot_places(eng)
# Each break planted on its own must be found.
for was, now in (("live.append((label, frame))", "live.append((label, own[i].frame))"), ("        return live\n", "        return drawn\n"),
                 ("return Self.liveLights(drawn: Self.oneEach(drawn), live: Self.oneEach(live), card: card)", "return Self.oneEach(drawn)"), ("abs($0.frame.width - l.frame.width)", "abs($0.frame.minX - l.frame.minX)"),
                 ("guard let scope = scopeFor(frame) else { return \"an unread card\" }\n", "guard let scope = scopeFor(frame), let root = try? scope.snapshot() else { return \"an unread card\" }\n        if root.frame.contains(p) { return root.label }\n")):
    assert eng.count(was) == 1, (eng.count(was), was)
    assert snapshot_places(eng.replace(was, now)), ("a snapshot's place goes unseen", now)
under_ = fun("under"); assert "e.own" not in under_ and ".own" not in under_ and "liveRead(el, hittability: false)" in fun("liveElement") and "liveRead(q.element(boundBy: i)" in fun("workingParts")
assert "Self.isQuiet(front: front, log) && log.reads == 0 && fault == nil" in judge[judge.index("if let open = openStep {"):]
assert "guard scope != nil else { return [] }" in fun("countdownFrames"), "the island leaves something out of its picture"
print("ok   the engine asks only a key whether it takes a tap, reads it again before the tap, and judges a text as a covered point")
# Placing on a full page: only the widget menu's own "Edit Home Screen", by its label; and what was placed is proven Hearth's, with nothing sent.
menu = fun("editFromWidgetMenu")
assert menu.count(".tap()") == 1 and 'springboard.buttons["Edit Home Screen"].tap()' in menu and menu.index("guard isWidgetMenu(") < menu.index("NSLog(") < menu.index(".tap()")
for runner in ("runCard", "runWidget", "runPlaceholder"): assert "sentWhile" in fun(runner) and "notHearths" in fun(runner), runner
print("ok   a widget placed on a full page: from the widget's menu only, proven Hearth's, nothing sent while placing")
# A method's last tap has no next case: it is listened to before the method's end is written, by the same reading as any other.
end = fun("finish")
assert end.index("listenAfterTheLast()") < end.index("caseStart()") < end.index("TAPMATRIX-END"), "the last case's late sends are read before they can come"
assert "Self.lastListen(longest: longestListen)" in fun("listenAfterTheLast") and "tap.gid == runningGroup" in fun("caseStart") and "runningGroup = gid" in fun("runGroup")
print("ok   a method's last tap is listened to as long as the ones before it")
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
# A Gate needs a Simulator to itself, and every widget group knows what its own card reads.
assert {g["method"] for g in near if g.get("alone")} == {g["method"] for g in near if g["method"].endswith("Gate")} and len({g["method"] for g in near if g.get("alone")}) == 9
early = runsh[runsh.index("# A Gate needs a Simulator to itself"):].split("|| exit 2")[0]; rule_ = re.search(r"-c '\n(.*?)' ", early, re.S).group(1)
def together(only): return subprocess.run([sys.executable, "-I", "-c", rule_, docs + "cases.json", only], capture_output=True, text=True).stderr
assert "needs a Simulator to itself" in together("testNearAlarmGate,testNearLightsLargeGate") and "needs a Simulator to itself" in together("testApp,testNearAlarmGate") and together("testNearAlarmGate") == together("testApp,testNearAlarm") == ""
assert {g["ownRead"] for g in near if g["seed"].get("gallery") == "Home Alarm"} == {"^/api/states/alarm_control_panel\\."}
engine_ = open(sys.argv[1] + "/../../HearthTapMatrixTests/TapMatrixEngine.swift", encoding="utf-8").read(); hold = engine_[engine_.index("private func nearTap("):]; hold = hold[:hold.index("\n    }\n")]
assert hold.index("clearOfPlannedReads(") < hold.index("func inPlace(") < hold.index("expectCaught(&expect,") < hold.index("freshBodyHash(") < hold.index("caseStart()") < hold.index("        tap("), "something measured before the hold is used after it"
assert engine_.count("PlannedReads.hold(") == 2 and "PlannedReads" not in engine_[engine_.index("    private func judge(gid"):engine_.index("    private func restore(gid")], "a verdict asks about the plan"
print("ok   gate: a Gate runs alone, its taps wait before anything is measured, and no verdict asks about the plan")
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
assert {lands_at(t) for t, _ in tw("testNearAlarmSingleAtThree")} == {2.8, 3, 3.2} and {t["place"] for t, _ in tw("testNearAlarmSingleAtThree")} == {"bottom edge", "seconds"} and {t["shows"] for t, _ in tw("testNearAlarmSingleAtThree")} == {"stop"}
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
assert "(rowLanding.map" in fn("judge") and "bar in the picture" in f and "rowLanding = nil" in fn("runCase") and not re.search(r"var landing\b", eng), "a result doesn't say what was seen"
held = byMethod["testNearAlarmHeld"]; assert held["seed"]["serviceMode"] == "hang" and all(c["expect"]["service"] == "cover.open_cover" and c["expect"]["exact"] and c["expect"]["count"] == 1 and c["target"]["steps"][0]["tapWaiting"]["caught"] for c in held["cases"])
for f in ("Medium", "Large"):   # the waiting tile whole, and that it is a key again: with no answer, a quick one and a late one
    tiles = {n: [c["target"]["steps"][0]["tapTile"] for c in byMethod[f"testNearLights{f}{n}"]["cases"]] for n in ("Waiting", "Answered", "Late", "LateTapped")}
    assert [t["over"] for t in tiles["Waiting"]] == ["right", "below", "inside"] and all(ts[-1]["again"] for ts in tiles.values()), f
    assert all(t.get("silent") for t in tiles["Waiting"]) and [len(tiles[n]) for n in ("Answered", "Late")] == [3, 3], "no answer is proven silent; each answer is timed three times"
    assert byMethod[f"testNearLights{f}Waiting"]["seed"]["confirmAfter"] > 60 and byMethod[f"testNearLights{f}Answered"]["seed"]["confirmAfter"] < 3, f
    # QA-390: unanswered, no key before its 10 s are over, and then "No answer" or what was read; answered after 5 s, "Turning off…" is seen first.
    assert all(t["notBefore"] == 9.5 and t["ends"] == ["Kitchen, No answer", "Kitchen, On"] for t in tiles["Waiting"]), f
    assert all(t.get("waits", True) and t["limit"] == 9.5 for n in ("Late", "LateTapped") for t in tiles[n]) and tiles["LateTapped"][0]["once"] < byMethod[f"testNearLights{f}LateTapped"]["seed"]["confirmAfter"], f
ends = {n: (byMethod[f"testNearLightsMedium{n}"]["seed"], [(c["target"]["steps"][0].get("tapTile") or c["target"]["steps"][0]["tapTwoTiles"], c["expect"]) for c in byMethod[f"testNearLightsMedium{n}"]["cases"]]) for n in ("Quick", "Refused", "ServerError", "NoAnswer", "Two", "Turns")}
assert {n: seed.get("serviceMode") for n, (seed, _) in ends.items()} == {"Quick": None, "Refused": "refuse", "ServerError": "fail", "NoAnswer": "hang", "Two": None, "Turns": None}
assert "confirmAfter" not in ends["Quick"][0] and ends["Refused"][1][0][0]["refused"] and all(t["again"] for n in ("Refused", "ServerError", "NoAnswer") for t, _ in ends[n][1])
assert all(t["silent"] and t["notBefore"] == 9.5 and t["limit"] >= 20 and t["ends"][0].endswith("No answer") for n in ("ServerError", "NoAnswer") for t, _ in ends[n][1])
assert ends["Two"][0]["confirmAfter"] >= 2 and all((t["names"], t["within"]) == (["Kitchen", "Porch"], 0.8) and e["entities"] == ["light.kitchen", "light.porch"] and e["count"] == 2 for t, e in ends["Two"][1])
assert ends["Turns"][1][0][0]["turns"] == 12 and ends["Turns"][1][0][0]["limit"] == 9.5 and [(t["turns"], t["direct"]) for t, _ in ends["Quick"][1]] == [(3, True)] and all(t["watch"] == 5 for n in ("ServerError", "NoAnswer") for t, _ in ends[n][1])
# Every tap of the two and of the row looks at what is there first; two taps too far apart prove nothing, and a lost one is a failure.
two, row = fn("tapTwoTiles"), fn("tapTileInTurns")
assert two.count(" tap(") == 1 and two.index("if let why = key.why { return") < two.index("for p in points { tap(p) }") and "LOST: the home got" in two and two.index("LOST: the home got") < two.index("guard Self.tappedTogether(took, within: within) else") and two.index("for p in points { tap(p) }\n        let took = ") and "gap" not in two
assert row.index("guard key.why == nil") < row.index("            tap(key.at)") and "Self.notThere(name," in fn("switchable") and "tileOpenings = (turn, times)" in row and "return direct && Self.neverDirect(turningSeen: turningSeen) ?" in row and "Self.refusalFault(no: no, turningTo: turningTo, unanswered: unansweredFrom)" in fn("tapTile")
# Lit lights come first, so a tile moves once its light is answered (QA-367): the light under every point is read before the tap.
t = fn("tapTile"); assert t.count(" tap(") == 1 and t.index("now = lights(on: scope, card: frame)") < t.index("late = inWait && !Self.stillInTime(") < t.index("if late {") < t.index("Self.notThere(name, states: states, under: now.map { Self.lightsUnder(p, $0) })") < t.index(" tap(p)") and t.count("tapLight(") == 5 and 'tapLight(middle, sent == 0 ? [", On"]' in t, "a tile is tapped without a look at what is there"
# The record judges a passed tile case again (symptoms.py): exactly one command, on its own light, for each opening the engine made; no other case may claim openings.
import symptoms as record_
tiled = [(g, c) for g in groups for c in g["cases"] if any("tapTile" in s for s in c["target"].get("steps") or [])]; assert tiled and "{ inCase < %d && inMethod < 29 }" % record_.MOST_OPENINGS in eng
for g, c in tiled:
    own, again = c["expect"], next(s["tapTile"] for s in c["target"]["steps"] if "tapTile" in s).get("again") is True
    def refused(n, openings, entity=None, case=c):
        call = {"service": own["service"], "entity": entity or own["entity"]}
        facts = {"tapped": True, "sent": [own["service"]] * n, "calls": [{"service": own["service"], "entity": own["entity"]}] * (n - 1) + [call], "opens": [], "rechecks": [], "times": [float(i * 11) for i in range(n)]}
        return record_.pass_problem([dict(g, cases=[case])], {"group": g["id"], "case": case["id"], "row": case["row"], "outcome": own["outcome"], "facts": facts if openings is None else dict(facts, openings=openings)})
    most = record_.MOST_OPENINGS + again
    assert refused(1, 1) is None and refused(5, 5) is None and refused(most, most) is None, (c["id"], refused(5, 5))
    assert all((refused(6, 5), refused(4, 5), refused(5, 5, "light.bedroom" if own["entity"] != "light.bedroom" else "light.porch"), refused(5, None), refused(1, None), refused(most + 1, most + 1), refused(1, True))), c["id"]
    assert refused(5, 5, case=dict(c, target={"kind": "flow", "steps": [{"tap": "x"}]})), "a case without such a step claims openings"
print("ok   a tile's openings are counted again by the record, one command each, and only there")
j = fn("judge"); assert "if let was = waitingBlankTaps {" in j and "waitingBlankTaps = nil" in eng and "pass = pass && Self.allCaught(was: was, taken: taken, taps: waitingTaps)" in j[j.index("if let was = waitingBlankTaps {"):]
# A tap on what waits sends nothing, so only the catcher's count shows it landed (a87e8e's review): read before it, unread is no tap.
pend = fn("perform"); pend = pend[pend.index('step["tapPending"]'):pend.index('step["waitDrawn"]')]
assert pend.index("Self.countBefore(blankTaps())") < pend.index("waitingBlankTaps = was; waitingTaps = 1") < pend.index("guard Date() < until else") < pend.index("tile.tap()")
assert eng.count("Self.countBefore(blankTaps())") == 4 and "waitingBlankTaps = blankTaps()" not in eng and "waitingBlankTaps = nil; waitingTaps = 1;" in eng
# The garage's and the doors' rows while a command runs (2026-12-23): the bottom edge every 3 pt up to Stop's area, where the seconds were, both locks; one command only.
# Nothing there may look for what moved: no bar and no seconds are drawn any more.
runs = lambda m: [c for n in (m, m + "P2", m + "P3") if n in byMethod for c in byMethod[n]["cases"]]
xs = lambda m, place: sorted({x for c in runs(m) for t in [c["target"]["steps"][0]["tapWaiting"]] if t.get("place") == place and (place != "bottom edge" or t["up"] == 6.7) for x in t["across"]})
for m, command in (("testNearAlarmGarageRuns", "cover.open_cover"), ("testNearAlarmArmedGarageRuns", "cover.close_cover")):
    assert set(range(1, 134, 3)) <= set(xs(m, "bottom edge")) and max(xs(m, "bottom edge")) < 136 and len(xs(m, "seconds")) >= 20, (m, xs(m, "bottom edge"))
    assert {c["expect"]["service"] for c in byMethod[m]["cases"]} == {command} and not byMethod[m].get("proofOnly"), m
    assert {t["up"] for c in runs(m) for t in [c["target"]["steps"][0]["tapWaiting"]] if t["place"] == "bottom edge"} == {4.7, 6.7, 8.7}, m
    bars = [t["across"] for c in runs(m) for t in [c["target"]["steps"][0]["tapWaiting"]] if t["place"] == "bottom edge" and t["up"] == 6.7]
    assert all(b[::-1] in bars for b in bars[:4]) and max(c["target"]["steps"][0]["tapWaiting"]["after"] for c in runs(m)) > 30, "each place at two moments, and again at 31 s"
    assert {t["shows"] for c in runs(m) for t in [c["target"]["steps"][0]["tapWaiting"]]} == {"stop"}, m
for m, command in (("testNearAlarmLockRuns", "lock.unlock"), ("testNearAlarmArmedLockRuns", "lock.lock")):
    assert xs(m, "seconds") and xs(m, "busy word") and max(xs(m, "before the word")) < -13 and {c["target"]["steps"][0]["tapWaiting"]["shows"] for c in runs(m)} == {"locking"} and {c["expect"]["service"] for c in byMethod[m]["cases"]} == {command} and not byMethod[m].get("proofOnly"), m
assert all(c["expect"]["exact"] and c["expect"]["count"] == 1 for g in near for c in g["cases"] if c["row"] == "W-NEAR-MOVING")
stop = byMethod["testNearAlarmStop"]["cases"] + byMethod["testNearAlarmStop2"]["cases"]
assert len(stop) == 7 and {c["expect"]["service"] for c in stop} == {"cover.stop_cover"} and {c["target"]["steps"][-1]["tapInside"].get("side") for c in stop} == {None, "above", "below", "left", "right"}
assert eng.count("guard underWay(") == 4 and eng.count("NOT PROVEN: the rail says no step") + len(re.findall("NOT PROVEN: the row (?:beside .{1,12} )?doesn't say its command runs", eng)) == 4, "taps count only while the row says that its command runs"
state = eng[eng.index("private func underWay("):eng.index("private struct NearTap {")]; assert "label == 'Stop Garage'" in state and "moves(" not in eng and not re.search(r"pixel|colour|[0-9]+ s", state), "known by the row's words or its Stop key"
for m, sid, command in (("testNearAlarmNoStop", "Alarm", "cover.open_cover"), ("testNearAlarmArmedNoStop", "AlarmArmed", "cover.close_cover")):
    g = byMethod[m]; own = cases.NEAR[sid]["seed"].get("haPatch", {})
    assert g["seed"]["haPatch"][cases.GARAGE]["attributes"]["supported_features"] & 8 == 0 and {k: v for k, v in g["seed"]["haPatch"].items() if k != cases.GARAGE} == {k: v for k, v in own.items() if k != cases.GARAGE}, m
    assert g["seed"]["haPatch"][cases.GARAGE].get("state") == own.get(cases.GARAGE, {}).get("state") and {c["expect"]["service"] for c in g["cases"]} == {command} and all(c["target"]["steps"][0]["tapWaiting"]["caught"] for c in g["cases"]), m
edge = [c for m in ("testNearAlarmArmTopEdge", "testNearAlarmArmedDisarmTopEdge") for c in byMethod[m]["cases"]]
assert [(c["target"]["steps"][-1]["tapInside"], c["expect"]["service"], c["expect"]["count"]) for c in edge] == [({"key": k, "beside": "stop", "side": "above"}, "alarm_control_panel." + s, 1) for k, s in (("Arm home", "alarm_arm_home"), ("Arm away", "alarm_arm_away"), ("Disarm, Disarm", "alarm_disarm"))]
print("ok   QA-177: the places of the old bar and seconds are tapped densely while the command runs, and the keys beside them keep their edges")
# The stamp while its card's own reload waits, on every card that prints one: held by the stub, and proven held after the tap.
waits = [g for g in near if g["id"].endswith(":StampWaits")]; assert not any(g.get("proofOnly") for g in waits)
stamped = {sid for sid, st in cases.NEAR.items() if any(r.get("row") == "W-NEAR-STAMP" for r in st["rules"])}
assert {g["id"].split(":")[1] for g in waits} == (stamped | {"AlarmArmed"}) | {"ChargePoint-04-offer", "ChargePoint-B-idle"} and stamped >= {"Alarm", "LightsMedium", "BatteriesMedium"}, stamped
for g in waits:
    steps = [c["target"]["steps"] for c in g["cases"]]
    sid = g["id"].split(":")[1]; toward = {"Alarm": "^Unlock Front Door$", "AlarmArmed": "^Lock Front Door$", "LightsMedium": "^Porch", "ChargePoint-04-offer": "^Check again$"}.get(sid)
    assert [(s[1]["tapWaiting"]["after"], s[1]["tapWaiting"].get("toward")) for s in steps] == [(0.1, None), (1.5, None), (4, None)] + ([(0.1, toward), (1, toward)] if toward else [])
    assert all(s[0]["stub"]["readHold"] == 6 and s[1]["tapWaiting"]["held"] and s[1]["tapWaiting"]["caught"] for s in steps) and {c["expect"]["outcome"] for c in g["cases"]} == {"reads"}, g["id"]
    assert all(s[0]["stub"].get("haPatch") == g["seed"].get("haPatch") and s[0]["stub"]["id"] == g["seed"].get("stage", "B-idle") for s in steps), "the card stays the one it was"
assert eng.index('wait["held"] as? Bool == true') < eng.index("Self.heldDuring(answer, tap: at)") < eng.index("NOT PROVEN: the reload didn't wait for its answer")
# A counted tap is judged under every outcome a case with one may have; else a tap that hit nothing passes.
verdicts = fn("judge")
for o in {c["expect"]["outcome"] for g in groups for c in g["cases"] for s in c["target"].get("steps") or [] if isinstance(s.get("tapWaiting"), dict) and s["tapWaiting"].get("caught")} | {"sends", "reads"}:
    body = verdicts[verdicts.index(f'        case "{o}":'):]; body = body[:body.index("\n        case ", 10)]
    assert "if let was = waitingBlankTaps {" in body and "pass = pass && Self.allCaught(was: was, taken: taken, taps: waitingTaps)" in body, (o, "the catcher's count isn't judged")
near_text = eng[eng.index('step["tapTextNear"]'):eng.index('step["tapSpot"]')]; assert "TAPMATRIX-SPOT" in near_text and "lastCommandTime" in near_text and "keys[0].label" in near_text
print("ok   QA-177: every card's stamp is tapped while its reload waits")
# QA-366: Stop's own ring on the Lock Screen, twice: the slow Stop case with its last tap on the ring left of the word, not on the word. A proof run only.
ring, word = (next(g for g in groups if g["method"] == "testLiveActivity" + n) for n in ("RingStop", "SlowStop"))
assert ring["proofOnly"] and ring["seed"] == word["seed"] and len(ring["cases"]) == 2 and all(c["row"] == "LA-ALL-WORKING" and c["expect"] == word["cases"][0]["expect"] for c in ring["cases"])
assert all(c["target"]["steps"] == [*word["cases"][0]["target"]["steps"][:-1], {"tapWorking": "Stopping…", "leftOf": 11.5}] for c in ring["cases"]), ring["cases"]
ringTap = eng[eng.index('step["tapWorking"]'):eng.index('step["mark"]', eng.index('step["tapWorking"]'))]
assert ringTap.index("isWorkingWord(words[0].text, of: word)") < ringTap.index('step["leftOf"]') < ringTap.index("Self.marked(") < ringTap.index("tap(at)"), "the ring is tapped only beside its own word, with a picture of the spot"
# ChargePoint's moving and waiting parts: proof runs only; an open question is proven open before the tap, and stays.
spots = [g for g in near if any("tapSpot" in s for c in g["cases"] for s in c["target"].get("steps", [])) and g["method"] != "testNearChargePointIslandCamera"]
# The gap around the open Island's camera (QA-426): twice left of it, once right, once below, and one look without a tap: that one shows what stays by itself.
camera = [g for g in near if g["method"] == "testNearChargePointIslandCamera"]
assert len(camera) == 1 and camera[0]["surface"] == "cp-island" and camera[0]["seed"]["stage"] == "04-offer"
assert [[s["tapSpot"]["card"] for s in c["target"]["steps"] if "tapSpot" in s] for c in camera[0]["cases"]] == [[[155, 22]], [[155, 22]], [[219, 22]], [[186, 76]], []], "the camera's gap"
assert all(c["expect"] == {"outcome": "busy", "all": ["Accept now", "Snooze"]} for c in camera[0]["cases"]), "a tap beside the camera does nothing, and the offer stays"
# A Live Activity card without a time limit stays the same card when it is seeded again (QA-182): nothing taps Leave or Snooze after a case that sent, and a
# command that fails or is lost is its method's only case. Every other card is a new offer: made anew after each case that sends.
for m in {g["method"] for g in groups if g["surface"] in ("cp-lock", "cp-island") and g["seed"].get("stage") in cases.NO_LIMIT}:
    mine = [(g, c) for g in groups if g["method"] == m for c in g["cases"]]
    if mine[0][0]["seed"].get("commandMode") in ("fail", "lost"): assert len(mine) == 1, ("the card would still say how the case before ended", m)
    sent = [i for i, (_, c) in enumerate(mine) if c["expect"].get("command") in ("leave", "accept", "snooze")]
    after = [c["id"] for _, c in mine[sent[0] + 1:] if re.search('"(Leave|Snooze)"', json.dumps(c["target"]))] if sent else []
    assert not after, ("held after the case before it", after)
lock = eng[eng.index("private func runLiveActivity("):]; assert lock.index("let again = ranOut || used") < lock.index("used = Self.sendsCommand(c)") < lock.index("if again || regionHash(keyRow(card)) != baseRow { reseed() }")
# A method has 12 launches: each state that took them all in practice is alone in its method.
assert all(len([g for g in groups if g["method"] == next(x["method"] for x in groups if x["id"] == "ws:" + sid)]) == 1 for sid in cases.STATE_ALONE), "two states in a method that has launches for one"
assert {g["method"] for g in spots} == {"testNearChargePoint" + n for n in ("ClockSpots", "ClockAsks", "ClockLeave", "ClockRejoin", "ClockDone", "ClockUnplugged", "IslandLeave", "IslandAccept", "IslandTapAgain", "IslandKeep",
                                                                          "IslandSnooze", "IslandRejoin", "IslandDone", "IslandUnplugged")}
assert all(c["expect"]["outcome"] == "busy" and c["expect"]["all"] and "tapSpot" in c["target"]["steps"][-1] for g in spots for c in g["cases"])
assert all([s["tapSpot"]["along"] for c in g["cases"] for s in c["target"]["steps"][-1:] if "over" in s["tapSpot"]] == ([0.5] * 3 if g["method"].endswith("Snooze") else [0.2, 0.5, 0.8]) for g in spots if g["surface"] == "cp-island")
named = [re.sub("[^A-Za-z0-9]", "-", c["id"]).lower() for g in spots for c in g["cases"]]   # TapMatrix.spotName's rule; lower: the Mac's disk takes A for a
onClock = [c for g in spots if g["surface"] == "cp-widget" for c in g["cases"]]
assert len(onClock) == 14 and all(c["target"]["steps"][-1]["tapSpot"] == {"card": [78, 85], "clock": True} for c in onClock), "a widget's clock is tapped on the clock, or not at all"
asks = [c for c in onClock if "stepOpen" in c["target"]["steps"][-2]]
assert len(asks) == 10 and all(set(c["expect"]["all"]) <= set(c["target"]["steps"][-2]["stepOpen"]) and "Not yet" in c["expect"]["all"] for c in asks), "a question is proven open before the tap on its clock, and stays"
spot = eng[eng.index('step["tapSpot"]'):eng.index('step["tapWaiting"]')]; assert spot.index("lies on the key") < spot.index("flowBlankTaps = was") < spot.index("Self.marked(XCUIScreen.main.screenshot().image, at: at)") < spot.index("tap(at)") and spot.count("NOT TAPPED") >= 4 and "if catcher != nil" in spot
assert len(named) == len(set(named)) == 42 and '"[^A-Za-z0-9]", with: "-"' in eng and "options: .withoutOverwriting" in spot, "two spots share a picture, or one is written over"
more = {n: byMethod["testNearChargePoint" + n] for n in ("QuestionFailed", "QuestionTitle", "QuestionWaits", "RingSpots", "KeepRing")}
assert all(g.get("proofOnly") for g in [*spots, *more.values()])
last = {n: [c["target"]["steps"][-1] for c in g["cases"]] for n, g in more.items()}
assert [s["above"]["pt"] for s in last["QuestionFailed"]] == [1, 2, 5] and all(s["nearestTo"] == "Auto-run" for s in last["QuestionTitle"]) and all(s["leftOf"] == 11.5 for s in last["RingSpots"] + last["KeepRing"])
assert all("stepOpen" in c["target"]["steps"][-2] and c["expect"]["outcome"] == "noop" for n in ("QuestionFailed", "QuestionTitle") for c in more[n]["cases"])
assert [c["expect"] for c in more["QuestionWaits"]["cases"]] == [{"outcome": "sends", "command": "joinAuto", "count": 1, "exact": True}] * 2
# One command alone doesn't show where a second tap landed: the verdict on a send wants the catcher's one more as well.
sends = eng[eng.index('case "sends":\n            let want = Self.counting(expect, openings: tileOpenings'):eng.index('case "opensApp", "exception":')]
assert "if let was = flowBlankTaps, heldTimes == nil {" in sends and "pass = pass && Self.allCaught(was: was, taken: taken, taps: 1)" in sends
print("ok   ChargePoint: the places near its keys that move or wait, on the widget and the island, with the count where there is one")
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
t = fn("nearTap"); order = ["clearOfPlannedReads(", "quietLog()", "sameFrame(", "expectCaught(&expect,", "caseStart()", "tap(CGPoint"]
assert [t.index(x) for x in order] == sorted(t.index(x) for x in order), "the key's place, the quiet log and the catcher's count are read before the tap"
w = fn("clearOfPlannedReads"); assert w.index("case .missed(let why): return") < w.index("case .go:") < w.index("guard quietLog() else { return") < w.index("== .go { return nil }") and w.count("return nil }") == 1, "a tap goes ahead without its quiet moment"
# The card's own read is fetched by opening Hearth, within the method's launches; the last tap is judged to its end first, and the read has to come.
assert w.index("PlannedReads.ownDue(") < w.index("launches + 1 + Self.nearLaunchReserve <= Render.maxLaunchesPerTest") < w.index("heldLast = true") < w.index("readAgain(reseed)") < w.index("PlannedReads.hold("), w
again = fn("readAgain"); assert again.index("listenAfterTheLast(); caseStart()") < again.index("        reseed()\n") < again.index("PlannedReads.isOwn($0, ownRead)") < again.index('return "NOT TAPPED, not run:') and again.count("return nil }") == 1, again
# After a wait every caller proves again what its point was measured from, or nothing is tapped.
assert engine_.count("expectCaught(&expect") - 1 == engine_.count("measured: {") == 6 and engine_.count("again: true, reseed: reseed, measured: measured)") == 1 and engine_.count("waited: waited") == 3 and engine_.count("waitFirst(") == 6, "a caller that taps a point from before the wait"
quick, batteries = [re.search(rf'kind: "com.rohit.hearth.{k}".*?addingTimeInterval\((\d+) \* 60\)', open("HearthWidgets/HearthWidgetBundle.swift", encoding="utf-8").read(), re.S)[1] for k in ("quick", "battery")]
assert (quick, batteries) == ("60", "60") and "{%- set ns = namespace(skip=[], l=[]) -%}" == re.search(r'BATTERY_TEMPLATE = """\n(.*)\n', open("HearthKit/Sources/HearthKit/Battery.swift", encoding="utf-8").read())[1], "a card reads at another pace than PlannedReads says"
c = fn("expectCaught"); assert c.index("clearOfPlannedReads(") < c.index("if waited || heldLast || cardWaited, !measured() { return") < c.index("blankTaps()") and 'expect["noReads"] = true; expect["blankTaps"] = taken' in c
# ChargePoint's card (#290): its own read, once due, is what the first tap on nothing makes. It is waited for or fetched, never excused.
assert c.index("clearOfCardRead(needs: Self.cardReadAhead") < c.index("clearOfPlannedReads(")
assert c.index("let taken = blankTaps()") < c.index("case .at(let due) = cardRead()") < c.index("needs: Self.cardReadAtTap") < c.index('expect["noReads"] = true'), "the time is read last, right before the tap"
# TRIAL, off by default: a press on Check again instead of the wait. Its own row, one try, no opening of Hearth, and nothing pressed before a sweep's first empty tap.
trial = fn("pressForRead"); assert "reseed" not in trial and "launch(" not in trial and trial.count("tap(CGPoint(") == 1 and trial.index("guard !pressed else") < trial.index("pressed = true") < trial.index("quietLog()") < trial.index("tap(CGPoint(") < trial.index("Self.pressFault(") < trial.index("verdictFault(") < trial.index("record(gid: gid, row: row") < trial.index("rehost(card)") < trial.index("Self.restFault(")
assert "if pressing, emptyMade, sweepHasKey { return pressForRead(due: due, needs: needs) }" in fn("clearOfCardRead") and 'config.trial.contains("press") && sweep != nil' in eng and eng.count("pressForRead(") == 2
assert "if pressing, sweepHasKey, !now { return }" in fn("awaitCatcherRead") and "awaitCatcherRead(now: true)" in fn("endSweep") and "if item.isButton { awaitCatcherRead(now: true) }" in fn("discover")
g = eng.split("private func tapGroup(_ own", 1)[1].split("\n    }\n", 1)[0]; order = ["waitFirst(", "ensureBase(", "expectCaught(&expect", "rehost(frame())", "caseStart()", "blankTaps()", "clearOfRead(due: due", "tap(k == 2", "groupPicture(f, clocks: clocks, name: \"group\\(number)-\\(k + 1)\")", "stubLog(since: seq)", "wrongCommand(", "groupFault(wrong: wrong"]
assert [g.index(x) for x in order] == sorted(g.index(x) for x in order) and g.count("record(") == 2 and "pass: why == nil" in g, "a group is measured before its first tap and judged after its last"
n = eng.split("private func notePlaces(", 1)[1].split("\n    }\n", 1)[0]
assert "guard !config.trial.isEmpty, sweep != nil else { return }" in n and "record(" not in n and eng.count("notePlaces(") == 2 and eng.count("placesBefore") == 4, "the places are only told in the log, and only in a trial"
k = eng.split("func liveKeys(in frame", 1)[1].split("\n    }\n", 1)[0]
assert k.count("scopeFor(frame)") == 1 and "?? -1)" in k and "let card = scope == nil ? nil : scopeFor(frame)" in k, "the keys of one read are counted on one card, looked up for that read; no card is no count"
assert 'config.trial.contains("groups") && sweep != nil && catcher == "chargePoint"' in eng and eng.count("groupsOnce()") == 3, "groups only on ChargePoint's sweeps, only in a trial"
assert 'practiceCases(env["TAPMATRIX_TRIAL"]) ?? []' in eng and "!config.trial.isEmpty { entry[\"practice\"]" in eng, "a trial's results say so, and record.py refuses them"
print("ok   TRIAL: Check again may bring the card's next read, off by default and for no record")
own = fn("clearOfCardRead"); assert own.index("Self.clearOfRead(due: due, now: now, needs: needs) else { return nil }") < own.index("heldLast = true") < own.index("redrawn(until: max(due, now)") < own.index("launches + 1 + Self.nearLaunchReserve <= Render.maxLaunchesPerTest") < own.index("listenAfterTheLast(); caseStart(); reseed()") and own.count("return nil }") == 2, own
assert "clearOfCardRead(needs: Self.cardReadAhead" in fn("waitFirst") and '== "point" || restsFirst, let why = waitFirst(' in fn("runCase")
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
# The App Group's folder is kept for one method: whatever isn't a value read from it is asked again where the app is now.
import tempfile
def asks(answers, method, key="cp.widget.blankTaps"):   # what `answers` (by folder) give, and which simctl calls it took
    calls, real = [], stub.subprocess.run
    def run(a, **k):
        calls.append(a[2]); return Answer(0, now[0] + "\n") if a[2] == "get_app_container" else answers[a[6].split("/Library/")[0]]
    stub.subprocess.run = run
    try: return stub.blank_taps(key, method), calls
    finally: stub.subprocess.run = real
with tempfile.TemporaryDirectory() as one, tempfile.TemporaryDirectory() as two_:
    now, gone = [one], Answer(1, "", "Error: Domain '/x' not found.")
    look, read = ["get_app_container", "spawn"], ["spawn"]
    assert asks({one: Answer(0, "3")}, "A") == (3, look) and asks({one: Answer(0, "4")}, "A") == (4, read), "the folder isn't kept for the method"
    assert asks({one: Answer(0, "4")}, "B") == (4, look) and asks({one: Answer(0, "4")}, None) == (4, look), "a folder kept for another method, or for a caller that names none"
    assert asks({one: Answer(0, "4")}, "B") == (4, look), "a caller without a mark leaves no folder behind"
    now[0] = two_
    assert asks({one: gone, two_: Answer(0, "9")}, "B") == (9, read + look), "an app installed anew read as 0 taps"
    assert asks({two_: Answer(1, "", "Unable to lookup")}, "B") == ("not read: Unable to lookup", read + look), "an unreadable count isn't a fault"
    assert asks({two_: gone}, "B") == (0, look), "a failed read left its folder"
    stub.DATA["udid"] = "V"; assert asks({two_: Answer(0, "1")}, "B")[1] == look, "another Simulator's folder"; assert asks({two_: Answer(0, "1")}, "B")[1] == read
    stub.DATA["udid"] = "U"; assert asks({two_: Answer(0, "1")}, "B")[1] == look
assert not __import__("os").path.isdir(two_) and asks({two_: Answer(0, "1")}, "B")[1] == look, "a folder that is gone is asked"
def due(answer, group=Answer(0, "/g")):
    real, stub.subprocess.run = stub.subprocess.run, lambda a, **k: group if a[2] == "get_app_container" else answer
    try: return stub.card_due()
    finally: stub.subprocess.run = real
assert due(Answer(0, "1798033055.25\n")) == 1798033055.25 and due(Answer(1, "", "Error: Could not find key 'cp.widget.nextReadAt' in domain '/g'.")) is None
for odd in (Answer(0, "nan"), Answer(0, ""), Answer(0, "-5"), Answer(1, "", "Unable to lookup")): assert isinstance(due(odd), str)
assert isinstance(due(Answer(0, "7"), Answer(2, "", "no device")), str)
# A tap on nothing once the card's own read is overdue (#290): made so in the App Group of this run's own Simulator, for Lights by way of its extension (DEBUG).
asked = []
def wrote(rc, group=Answer(0, "/g\n")):
    real, stub.subprocess.run = stub.subprocess.run, lambda a, **k: asked.append(a) or (group if a[2] == "get_app_container" else Answer(rc))
    try: return stub.set_card_due(1798033055.5)
    finally: stub.subprocess.run = real
assert wrote(0) and asked[-1] == ["xcrun", "simctl", "spawn", "U", "defaults", "write", "/g/Library/Preferences/group.com.rohit.hearth", "cp.widget.nextReadAt", "-float", "1798033055.500"], asked[-1:]
def cleared(rc):
    real, stub.subprocess.run = stub.subprocess.run, lambda a, **k: asked.append(a) or (Answer(0, "/g\n") if a[2] == "get_app_container" else Answer(rc))
    try: return stub.set_card_due(None, "tapMatrix.widgetDue.w")
    finally: stub.subprocess.run = real
assert cleared(0) and asked[-1][5:] == ["delete", "/g/Library/Preferences/group.com.rohit.hearth", "tapMatrix.widgetDue.w"] and not cleared(1), asked[-1:]
assert not wrote(1) and not wrote(0, Answer(2, "", "no device"))
two = [c for g in json.load(open("docs/tap-matrix/cases.json"))["groups"] for c in g["cases"] if c["target"]["kind"] == "overdue"]
source = lambda p: open(p, encoding="utf-8").read()
assert [c["id"] for c in two] == ["ws:lights-overdue#0", "cpw:overdue#0"] or [c["id"] for c in two] == ["cpw:overdue#0", "ws:lights-overdue#0"], two
for c in two:
    category, words = c["target"]["said"]; swift = source("HearthWidgets/CpWidget.swift" if category == "CpTimeline" else "HearthWidgets/WidgetTimelineServe.swift")
    assert f'category: "{category}")' in swift and words in swift and c["expect"] == {"outcome": "noop"}, "the app no longer says when a tap drew the kept card"
# Lights: the extension takes the test's time over, before the app's own rule and never around it; no word of it is in a Release build.
serve, seam, keep = (source(p) for p in ("HearthWidgets/WidgetTimelineServe.swift", "HearthWidgets/WidgetDueSeam.swift", "HearthKit/Sources/HearthKit/Widgets/WidgetKeptTimeline.swift"))
assert "#if DEBUG\n        WidgetDueSeam.apply(key, to: kept)\n        #endif\n        // A blank tap's reload" in serve and serve.count("WidgetDueSeam") == 1, "the hook isn't Debug only, or not before the rule"
assert seam.startswith("#if DEBUG\n") and seam.endswith("#endif\n") and seam.count("#if") == seam.count("#endif") == 1 and "isLoopbackStub(home)," in seam and "completion" not in seam and "WidgetKeptTimelines.drawsKept(scheduled: hit.nextReload, now: askedAt)" in serve
debug = "".join(re.findall(r"#if DEBUG\n(.*?)#endif", keep, re.S)); assert keep.count("func makeDue(") == debug.count("func makeDue(") == 1 and keep.count("func isLoopbackStub(") == debug.count("func isLoopbackStub(") == 1
swifts = [os.path.join(d, f) for top in ("Hearth", "HearthWidgets", "Shared", "HearthKit/Sources") for d, _, fs in os.walk(top) for f in fs if f.endswith(".swift")]
assert [p for p in swifts if "tapMatrix.widgetDue" in source(p)] == ["HearthWidgets/WidgetDueSeam.swift"]
family = {"small": "systemSmall", "medium": "systemMedium", "large": "systemLarge"}
for g in json.load(open("docs/tap-matrix/cases.json"))["groups"]:
    for c in g["cases"]:
        if c["target"]["kind"] == "overdue" and g["id"] != "cpw:overdue": assert c["target"]["widget"].endswith("|" + family[g["seed"]["family"]]) and '"' + c["target"]["widget"].split("|")[0] + '"' in source("Shared/LightsPageStore.swift"), g["id"]
b = fun("judgeOverdue"); assert b.index('stubPost("/_stub/card-due"') < b.index("tap(p)") < b.index("let took = Self.takenOver(") < b.index("if took == .unreadable { return fault(") < b.index("if took == .left {") < b.index("guard dueRemoved(widget)") < b.index("unjudged = mark(since: seq") < b.index("the card had kept nothing, attempt") < b.index("let again = ") < b.rindex("tap(p)") and b.count("tap(p)") == 2, "a card that kept nothing is tapped again, or judged"
assert b.count("defer {") == 1 and b.index("defer { if let widget, !dueRemoved(widget) { fault(") < b.index("while lost < 4") and "return" not in b[b.index("let widget = "):b.index("defer {")] and b.index("defer {") < b.index('stubPost("/_stub/card-due"'), "a way out leaves the test's time behind"
r = fun("dueRemoved"); assert r.index('["clear": true') < r.rindex("Self.takenOver(stubGet(path)) == .taken") and r.count("return true") == 1
print("ok   #290: an overdue card reads once for a tap on nothing, and not for the next one")
# A tile that takes no tap between live ones (#304): its judge, the card's record it goes by, and the app's own words and numbers.
b = fun("judgeMoved")
assert b.index("last = provenLog(since: seq)") < b.index("verdictFault(") < b.index("let pass = failed == nil && sealed == nil &&") < b.rindex("record(gid:") and b.count("pass = ") == 1, "a round can pass without the one rule"
assert b.index("quietLog()") < b.index("blankTaps())") < b.index('button("Check again"') < b.index("any.count == 0") < b.index("let live = ") < b.index("XCUIScreen.main.screenshot()") < b.index("tap(p)") < b.index("tile-card?size=") < b.index("Self.round(taps:") < b.index("Self.besides(r, drawn) == sides") < b.index("// The controls"), "a round's order"
assert "end = from + 3" in b and "public let tileMovedHoldsFor: TimeInterval = 3\n" in source("HearthKit/Sources/HearthKit/Panels/TileCardHistory.swift"), "the wait isn't the app's"
with tempfile.TemporaryDirectory() as g:
    home = os.path.join(g, "Library/Application Support/TileRuns"); os.makedirs(home)
    def card(text, size="systemMedium"):
        with open(os.path.join(home, "tile-cards.json"), "w") as f: f.write(text)
        real, stub.subprocess.run = stub.subprocess.run, lambda a, **k: Answer(0, f"group.com.rohit.hearth\t{g}\n")
        try: return stub.tile_card(size)
        finally: stub.subprocess.run = real
    step = lambda n, t: {"from": t, "drawn": {"names": [{"id": f"light.{i}"} for i in range(n)]}}
    kept = lambda *steps: json.dumps({"com.rohit.hearth.favourites|systemMedium": {"steps": list(steps)}})
    assert card(kept(step(3, 10), step(4, 20.5))) == {"from": 978307220.5, "tiles": [f"light.{i}" for i in range(4)], "before": 3}, "Swift's clock starts in 2001"
    assert card(kept(step(4, 5)))["before"] == 0
    for odd in ("", "{}", kept(), "[]"): assert "error" in card(odd), odd
    assert "error" in card(kept(step(4, 5)), "systemLarge")
moved = {c["id"]: c for g in json.load(open("docs/tap-matrix/cases.json"))["groups"] for c in g["cases"] if c["target"]["kind"] == "moved"}
assert sorted(moved) == sorted(f"ws:fav-{k}-{s}#0" for k in ("moved", "moved-every", "unavailable") for s in ("large", "medium")) and all(c["expect"] == {"outcome": "noop"} for c in moved.values()), sorted(moved)
for i, c in moved.items():
    t = c["target"]; points = {p for r in t["rounds"] for p in r}
    assert points == {"middle", "left", "left-high", "top", "top-left", "right", "bottom"} and t["waits"] == ("moved" in i) and len(t["beside"]) == 3 and set(t["ids"]) == {t["tile"], *t["beside"]}, i
    assert not t["waits"] or ["middle", "middle"] in t["rounds"] and max(map(len, t["rounds"])) == 2, i
assert {g["id"] for g in groups if g.get("proofOnly") and g["id"].startswith("ws:fav-")} == {"ws:fav-moved-every-large", "ws:fav-moved-every-medium"}, "the planted-fault proof is in a full run, or a real case isn't"
for s in ("large", "medium"): assert dict(moved[f"ws:fav-moved-{s}#0"]["target"], everyRound=True) == moved[f"ws:fav-moved-every-{s}#0"]["target"], "the proof isn't the same case"
print("ok   #304: a waiting or unavailable tile between live ones, its record, its order and its controls")
session = open(sys.argv[1] + "/sim_session.sh").read(); block = session[session.index("\nstub)"):session.index("\nmethod)")]
assert block.index("/_stub/blank-taps") < block.index("no tap could be proven"), "a run whose count can't be read must stop at its start"
check = re.search(r"python3 -I -c '(import json, sys\nc = .*?)'", block, re.S).group(1)
readable = lambda counts, want: subprocess.run([sys.executable, "-I", "-c", check, counts, want], capture_output=True).returncode == 0
assert readable('{"widget": 0, "chargePoint": 3}', ",widget,chargePoint") and readable('{"widget": null, "chargePoint": 0}', ",chargePoint") and readable('{"widget": null}', "")
assert not readable('{"widget": "not read: x"}', ",widget") and not readable('{"widget": null}', ",widget") and not readable("", ",widget") and not readable('{"widget": true}', "widget")
p = fn("perform"); assert p.index("flowBlankTaps = blankTaps()") < p.index("NearPoints.nearest(in: hits[0].frame") and "taken != was + 1 { pass = false }" in fn("judge") and "flowBlankTaps = nil" in fn("runCase")
print("ok   QA-177: the catcher's count is a number, 0 before the first, and never a guess")
# Off a key on a Home Screen card, every tap needs the catcher's own proof: the edges, the blank points and the texts alike.
d = fn("discover"); assert d.count("expectCaught(&expect,") == 3, "an edge, blank or text tap isn't proven to have landed"
d = d[d.index('"edge"'):]   # past the groups of a trial, which name the blank row too
for part in (d[:d.index('"blank"] as? Bool')], d[d.index('"blank"] as? Bool'):]):
    assert part.index("expectCaught(&expect,") < part.index("caseStart()") < part.index("tap(p)") < part.index("expect: expect"), "the log is quiet and the count read before the tap, and judged after it"
assert "expectCaught(&expect," in fn("nearTap") and "Self.caught(" in fn("judge")
assert 'catcher = "chargePoint"' in fn("runCard") and 'catcher = "widget"' in fn("runWidget"), "each card's own catcher is counted"
left, reads = cases.not_proven_landed(groups), cases.reads_not_judged(groups)
assert {"LA-ALL-EDGE", "LA-ALL-BLANK", "LA-ALL-INERT", "DI-X-ALL-BLANK", "DI-X-INLINE", "DI-X-CHARGING", "DI-X-WORKING"} <= set(left), left
assert {r for r in left if r.startswith(("W-", "CPW-", "CPB-"))} == {r for r, s, how in cases.off_key_rows(groups) if how == "key" and s in ("widget", "cp-widget")}, left
assert set(reads) == {"CPB-STEP-TEXT", "CPW-13-WORKING", "CPW-ALL-OFFKEY", "CPW-ALL-WORKING", "W-ALL-DISABLED", "W-ALL-WORKING"}, reads
# The island: on every stage where it draws keys (cpLiveIslandDrawsKeys: not in line, not charging), each key of the live card is tapped.
no_keys = {"01-joined-no-place", "02-in-line", "02-in-line-long-levels", "02-in-line-6levels-leave-asks", "03-in-line-auto-off", "X-pending",   # in line
           "23-charging", "24-charging-slowed", "25-charging-no-numbers", "26-charging-numbers-unavailable", "X-canstop-false", "X-lapsed"}
for sid, keys in cases.LA_STAGE_KEYS.items():
    first = {c["target"].get("label") for g in groups if g["id"] == f"di:{sid}" for c in g["cases"]}
    want = {cases.OPEN if k == cases.LA_OPEN else k for k in keys}
    assert sid in no_keys or want <= first, ("island keys not tapped", sid, want - first)
# A stage without discovery has its whole list of keys read before the first tap: an extra or a missing key fails.
bare = [g for g in groups if g["id"].startswith("di:") and not g.get("discover")]
assert not [g["id"] for g in groups if g.get("onlyKeys") and g.get("discover")], "a stage's keys are read as a whole list, or discovered: never both"
assert len(bare) == 9 and all(sorted(g["onlyKeys"]) == sorted(cases.OPEN if k == cases.LA_OPEN else k for k in cases.LA_STAGE_KEYS[g["id"][3:]]) for g in bare), bare
b = fun("runIsland"); assert "Self.keyListFault(only, drawn: drawn)" in b and b.index("keyListFault") < b.index("runCase("), "the list isn't read before the first tap"
print("ok   every key the island draws is tapped at least once on its stage")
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
import collections
greyed = collections.Counter(g["id"] for g in groups for c in g["cases"] if c["row"] == "W-ALL-DISABLED" and any(x.get("atRest") for x in c["target"].get("steps", [])))
assert greyed == {"ws:thermo-choices": 1, "ws:lights-unavailable": 2, "ws:thermo-greyed": 4, "ws:thermo-limit": 1, "ws:thermo-limit-low": 1, "ws:lights-page-end": 1}, greyed   # #290's and #307's
rest = {r for r, s, how in cases.off_key_rows(groups) if how == "atRest"}
assert rest == {"W-LIGHTS-UNAVAIL", "W-THERMO-FAILED", "W-THERMO-LITKEY", "W-TILE-UNAVAIL", "W-ALL-DISABLED", "W-ALARM-DOOR"}, rest
doc = json.load(open(docs + "cases.json")); assert doc["notProvenLanded"] == left and doc["readsNotJudged"] == reads
r = fn("runCase"); assert r.index("expectCaught(&expect,") < r.index("caseStart()") < r.index("perform(target"), "a point's count is read before its tap"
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
import method_limit
gates = {g["method"] for g in groups if g.get("alone")}
assert gates and all(69 * 60 + 15 * 60 <= method_limit.seconds(groups, m) <= 7200 for m in gates) and '-gt "$limit" ]' in session, "the watchdog stops a method that is still tapping"
print("ok   the watchdog gives the longest method time to finish")
print("cases lint: all tests passed")
PY
