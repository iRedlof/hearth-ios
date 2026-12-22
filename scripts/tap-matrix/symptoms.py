"""The exact failure each known-failing row may have, and nothing else (review of d140f8d2: a row alone
allowed any failure: a stamp that unlocked the door passed).

known-failing.json says WHICH rows may fail, by whose ruling; this says HOW (coordinator, 2026-12-22).
A failure is allowed only in a scoped run citing APPROVAL, for a rule here that its `facts` match in full.
No facts (a harness fault, an overlay, a crash, a missing widget) is never a match, nor is any send. The
rules end with the approval: a full run, or a later scope, has none.

One definition: record.py, check_record.py, method_results.py and scope_rows.py use it; scope_rows.py hands
`RULES` to the harness, whose own reading of it (TapMatrix.isSymptom) is tested on the same examples.
Standard library only.
"""
import re

APPROVAL = "TF-QA89-109-110"
HOME = {"tapped": True, "front": "hearth", "screen": "home", "opens": []}
# The stamp is two lines: its word and its time.
STAMP = r"text (Checked|Checking|[0-9]{1,2}:[0-9]{2}\s[AP]M)( \([0-9] of [0-9]\))?"
UUID = "[0-9A-Fa-f-]{36}"
RULES = {
    # QA-104: "stage 08 draws Accept + Leave. A user who meant to snooze is offered the key that gives up
    # their place." The missing key is the bug, so nothing is tapped; the answer keys are exactly these.
    "CPW-08-SECOND": [{"groups": ["cpw:08-offer-snoozes-unknown"], "target": "key Snooze", "tapped": False,
                       "front": "springboard", "screen": None, "opens": [], "keys": ["Accept now", "Leave"]}],
    "LA-08-SECOND": [{"groups": ["la:08-offer-snoozes-unknown"], "target": "key Snooze", "tapped": False,
                      "front": "springboard", "screen": None, "opens": [], "keys": ["Accept now", "Leave"]}],
    # QA-105: "updateHearth and updateBrain use action .open → chargepoint://".
    "CPB-UPDATE": [dict(HOME, groups=["cpb:X-update-hearth", "cpb:X-update-brain"], target="key Open the ChargePoint app")],
    # QA-94: six widgets "have no widgetURL, so any non-control tap opens Hearth at its last screen. Car and
    # Thermostat have a whole-widget widgetURL, so any tap opens readings." The opened app may re-check the
    # plugs once (a read; coordinator, Q3): `recheck`.
    "W-ALL-STAMP": [
        dict(HOME, groups=["w:Home Alarm", "w:Lights", "w:Favourites", "w:Quick", "w:Activity", "w:Batteries"], target=STAMP, recheck=True),
        dict(HOME, groups=["w:Thermostat"], target=STAMP, screen="thermostat", opens=[f"hearth://thermostat-readings/{UUID}"], recheck=True),
        dict(HOME, groups=["w:Car"], target=STAMP, screen="car", opens=[f"hearth://car-readings/{UUID}"], recheck=True)],
}
LIMITS = {
    "CPB-UPDATE": "ChargePoint isn't installed in the Simulator, so chargepoint:// itself isn't observed.",
    "W-ALL-STAMP": "A checkPlugs is allowed only from the app itself (the stub tells it from the widget's by its sender and "
                   "`via`), once, and after the Home Screen was last seen in front: the harness looks about every 0.3 s.",
}
# What CPB-UPDATE's symptom stands on: at the tested commit both notices still use .open, and .open still
# goes to chargepoint://. (file, pattern, how many times)
SOURCES = {"CPB-UPDATE": [
    ("HearthKit/Sources/HearthKit/CpBrainRead.swift", r"notice\(CpBrainText\.updateHearth, hero: \"Update\", action: \.open,", 1),
    ("HearthKit/Sources/HearthKit/CpBrainRead.swift", r"notice\(CpBrainText\.updateBrain, hero: \"Update\", action: \.open,", 1),
    ("HearthKit/Sources/HearthKit/CpWidgetKeys.swift", r"case \.open\?: return \.openApp\b", 1),
    ("Shared/CpBeaconView.swift", r"case \.openApp:\s*Link\(destination: URL\(string: \"chargepoint://\"\)!\)", 1)]}


def matches(rule, group, target, facts):
    """Whether one failure is exactly the rule's: every fact present and as the rule says."""
    if group not in rule["groups"] or not re.fullmatch(rule["target"], target or "") or not isinstance(facts, dict):
        return False
    if facts.get("fault") is not None or facts.get("tapped") is not rule["tapped"]:
        return False
    if facts.get("front") != rule["front"] or facts.get("screen") != rule["screen"]:
        return False
    sent, opens = facts.get("sent"), facts.get("opens")
    if not isinstance(sent, list) or not isinstance(opens, list):
        return False
    if sent:
        checks = facts.get("rechecks")
        if not (rule.get("recheck") and sent == ["checkPlugs"] and isinstance(checks, list) and len(checks) == 1
                and checks[0] == {"byApp": True, "afterHome": True}):
            return False
    if len(opens) != len(rule["opens"]) or not all(re.fullmatch(p, u) for p, u in zip(rule["opens"], opens)):
        return False
    return "keys" not in rule or facts.get("keys") == rule["keys"]


def is_symptom(row, result, approval):
    """Whether a failed result is its row's approved symptom, under this scope approval."""
    return approval == APPROVAL and any(matches(r, result.get("group"), result.get("target"), result.get("facts"))
                                        for r in RULES.get(row, []))


def source_problems(row, read):
    """Why the source no longer gives this row's symptom; `read(path)` is a file at the tested commit, or None."""
    out = []
    for path, pattern, count in SOURCES.get(row, []):
        text = read(path)
        if text is None or len(re.findall(pattern, text)) != count:
            out.append(f"{path} no longer has {pattern!r}")
    return out


def _examples():
    """Failures the rules must and must not allow: (name, allowed, row, group, target, facts)."""
    uuid, app = "0F0E0D0C-0B0A-4908-8706-050403020100", [{"byApp": True, "afterHome": True}]
    home = {"tapped": True, "front": "hearth", "screen": "home", "sent": [], "opens": [], "rechecks": []}
    drawn = {"tapped": False, "front": "springboard", "sent": [], "opens": [], "rechecks": [], "keys": ["Accept now", "Leave"]}
    offer = ("CPW-08-SECOND", "cpw:08-offer-snoozes-unknown", "key Snooze")
    lock = ("LA-08-SECOND", "la:08-offer-snoozes-unknown", "key Snooze")
    update = ("CPB-UPDATE", "cpb:X-update-hearth", "key Open the ChargePoint app")
    stamp = ("W-ALL-STAMP", "w:Lights", "text Checked")
    heat, car = [("W-ALL-STAMP", g, "text Checked") for g in ("w:Thermostat", "w:Car")]
    readings = lambda page: [f"hearth://{page}-readings/{uuid}"]
    out = [("the offer without Snooze", True, *offer, drawn), ("the same on the Lock Screen", True, *lock, drawn),
           ("Update opens Hearth", True, *update, home), ("the other Update", True, update[0], "cpb:X-update-brain", update[2], home),
           ("a stamp opens Hearth's last screen", True, *stamp, home),
           ("the stamp's time", True, stamp[0], stamp[1], "text 6:57\u202fAM", home), ("one of two stamps", True, stamp[0], stamp[1], "text Checked (1 of 2)", home),
           ("the app's one plug re-check", True, *stamp, dict(home, sent=["checkPlugs"], rechecks=app)),
           ("the Thermostat stamp opens readings", True, *heat, dict(home, screen="thermostat", opens=readings("thermostat"))),
           ("the Car stamp opens readings", True, *car, dict(home, screen="car", opens=readings("car")))]
    for at, facts in ((offer, drawn), (lock, drawn), (update, home), (stamp, home)):
        row = at[0]
        out += [(f"{row}: {name}", False, *at, f) for name, f in (
            ("a harness fault without facts", None), ("no facts", {}), ("a fault", dict(facts, fault="base not shown")),
            ("the door unlocked", dict(facts, sent=["lock.unlock"])), ("a session command", dict(facts, sent=["leaveQueue"])),
            ("another app in front", dict(facts, front="com.apple.Maps")), ("tapped or not, the other way", dict(facts, tapped=not facts["tapped"])),
            ("a page opened too", dict(facts, opens=["https://example.com/"])), ("another screen", dict(facts, screen="alarm")))]
        out += [(f"{row}: another group", False, row, "cpw:X-other", at[2], facts), (f"{row}: another target", False, row, at[1], "key Leave", facts)]
    for at in (offer, lock):
        out += [(f"{at[0]}: keys {keys}", False, *at, dict(drawn, keys=keys)) for keys in (
            ["Accept now", "Leave", "Snooze"], ["Accept now"], ["Accept now", "Accept now", "Leave"], ["Accept now", "Leav"], None)]
        out += [(f"{at[0]}: a re-check", False, *at, dict(drawn, sent=["checkPlugs"], rechecks=app))]
    out += [("Update with a re-check", False, *update, dict(home, sent=["checkPlugs"], rechecks=app)),
            ("two re-checks", False, *stamp, dict(home, sent=["checkPlugs"] * 2, rechecks=app * 2)),
            ("one re-check sent, two described", False, *stamp, dict(home, sent=["checkPlugs"], rechecks=app * 2)),
            ("the widget's re-check", False, *stamp, dict(home, sent=["checkPlugs"], rechecks=[{"byApp": False, "afterHome": True}])),
            ("a re-check before Hearth came forward", False, *stamp, dict(home, sent=["checkPlugs"], rechecks=[{"byApp": True, "afterHome": False}])),
            ("a re-check and an unlock", False, *stamp, dict(home, sent=["checkPlugs", "lock.unlock"], rechecks=app)),
            ("a small Thermostat", False, stamp[0], "w:Thermostat#small", "text Checked", home), ("signed out", False, stamp[0], "w:Lights:ha-401", "text Checked", home),
            ("another text", False, stamp[0], stamp[1], "text Checked in", home), ("Thermostat opens home", False, *heat, home),
            ("readings without the link", False, *heat, dict(home, screen="thermostat")),
            ("readings opened twice", False, *heat, dict(home, screen="thermostat", opens=readings("thermostat") * 2)),
            ("the Car stamp opens the Thermostat", False, *car, dict(home, screen="thermostat", opens=readings("thermostat"))),
            ("a link with more behind it", False, *car, dict(home, screen="car", opens=[readings("car")[0] + "/x"])),
            ("a row with no rule", False, "CPW-04-ACCEPT", "cpw:04-offer", "key Accept now", home), ("a missing widget", False, "*", "w:Lights", "locate", None)]
    return [dict(zip(("name", "symptom", "row", "group", "target", "facts"), e)) for e in out]


EXAMPLES = _examples()
