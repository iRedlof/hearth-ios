"""Made-up symptom rules, and failures they must and must not allow: what symptoms.py's and the harness's evaluator are
tested on while no scope is approved (test_cases.sh, testSelfEvidence). Never read by a run, a record or the gate."""
from symptoms import HOME

APPROVAL = "TF-EXAMPLE"
# The stamp is two lines: its word and its time.
STAMP = r"text (Checked|Checking|[0-9]{1,2}:[0-9]{2}\s[AP]M)( \([0-9] of [0-9]\))?"
UUID = "[0-9A-Fa-f-]{36}"
RULES = {
    # QA-104: "stage 08 draws Accept + Leave. A user who meant to snooze is offered the key that gives up
    # their place." The missing key is the bug, so nothing is tapped; the answer keys are exactly these.
    "EX-NO-KEY": [{"groups": ["cpw:08-offer-snoozes-unknown"], "target": "key Snooze", "tapped": False,
                       "front": "springboard", "screen": None, "opens": [], "keys": ["Accept now", "Leave"]}],
    "EX-NO-LOCK-KEY": [{"groups": ["la:08-offer-snoozes-unknown"], "target": "key Snooze", "tapped": False,
                      "front": "springboard", "screen": None, "opens": [], "keys": ["Accept now", "Leave"]}],
    # QA-105: "updateHearth and updateBrain use action .open → chargepoint://".
    "EX-UPDATE": [dict(HOME, groups=["cpb:X-update-hearth", "cpb:X-update-brain"], target="key Open the ChargePoint app")],
    # QA-94: six widgets "have no widgetURL, so any non-control tap opens Hearth at its last screen. Car and
    # Thermostat have a whole-widget widgetURL, so any tap opens readings." The opened app may re-check the
    # plugs once (a read; coordinator, Q3): `recheck`.
    "EX-STAMP": [
        dict(HOME, groups=["w:Home Alarm", "w:Home Alarm:ha-401", "w:Lights", "w:Favourites", "w:Quick", "w:Activity", "w:Batteries"], target=STAMP, recheck=True),
        dict(HOME, groups=["w:Thermostat"], target=STAMP, screen="thermostat", opens=[f"hearth://thermostat-readings/{UUID}"], recheck=True),
        dict(HOME, groups=["w:Car"], target=STAMP, screen="car", opens=[f"hearth://car-readings/{UUID}"], recheck=True)],
}
LIMITS = {
    "EX-UPDATE": "ChargePoint isn't installed in the Simulator, so chargepoint:// itself isn't observed.",
    "EX-STAMP": "A checkPlugs is allowed only from the app itself (the stub tells it from the widget's by its sender and "
                   "`via`), once, and after the Home Screen was last seen in front: the harness looks about every 0.3 s.",
}
# What EX-UPDATE's symptom stands on, in a made-up file.
SOURCES = {"EX-UPDATE": [("Update.swift", r"case \.open: return \.openApp\b", 1)]}


def install(symptoms):
    """These rules in place of symptoms.py's own, for a test."""
    symptoms.APPROVAL, symptoms.RULES, symptoms.LIMITS, symptoms.SOURCES = APPROVAL, RULES, LIMITS, SOURCES


def _examples():
    """Failures the rules must and must not allow: (name, allowed, row, group, target, facts)."""
    uuid, app = "0F0E0D0C-0B0A-4908-8706-050403020100", [{"byApp": True, "afterHome": True}]
    home = {"tapped": True, "front": "hearth", "screen": "home", "sent": [], "opens": [], "rechecks": []}
    drawn = {"tapped": False, "front": "springboard", "sent": [], "opens": [], "rechecks": [], "keys": ["Accept now", "Leave"]}
    offer = ("EX-NO-KEY", "cpw:08-offer-snoozes-unknown", "key Snooze")
    lock = ("EX-NO-LOCK-KEY", "la:08-offer-snoozes-unknown", "key Snooze")
    update = ("EX-UPDATE", "cpb:X-update-hearth", "key Open the ChargePoint app")
    stamp = ("EX-STAMP", "w:Lights", "text Checked")
    signed = ("EX-STAMP", "w:Home Alarm:ha-401", "text Checked")   # the same card, signed out
    heat, car = [("EX-STAMP", g, "text Checked") for g in ("w:Thermostat", "w:Car")]
    readings = lambda page: [f"hearth://{page}-readings/{uuid}"]
    out = [("the offer without Snooze", True, *offer, drawn), ("the same on the Lock Screen", True, *lock, drawn),
           ("Update opens Hearth", True, *update, home), ("the other Update", True, update[0], "cpb:X-update-brain", update[2], home),
           ("a stamp opens Hearth's last screen", True, *stamp, home),
           ("the stamp's time", True, stamp[0], stamp[1], "text 6:57\u202fAM", home), ("one of two stamps", True, stamp[0], stamp[1], "text Checked (1 of 2)", home),
           ("the app's one plug re-check", True, *stamp, dict(home, sent=["checkPlugs"], rechecks=app)),
           ("signed out, the Alarm's stamp opens Hearth", True, *signed, home), ("its time", True, *signed[:2], "text 9:18 AM", home),
           ("signed out, the app's one plug re-check", True, *signed, dict(home, sent=["checkPlugs"], rechecks=app)),
           ("the Thermostat stamp opens readings", True, *heat, dict(home, screen="thermostat", opens=readings("thermostat"))),
           ("the Car stamp opens readings", True, *car, dict(home, screen="car", opens=readings("car")))]
    for at, facts in ((offer, drawn), (lock, drawn), (update, home), (stamp, home), (signed, home)):
        row = at[0] + (" signed out" if at is signed else "")
        out += [(f"{row}: {name}", False, *at, f) for name, f in (
            ("a harness fault without facts", None), ("no facts", {}), ("a fault", dict(facts, fault="base not shown")),
            ("the door unlocked", dict(facts, sent=["lock.unlock"])), ("a session command", dict(facts, sent=["leaveQueue"])),
            ("another app in front", dict(facts, front="com.apple.Maps")), ("tapped or not, the other way", dict(facts, tapped=not facts["tapped"])),
            ("a page opened too", dict(facts, opens=["https://example.com/"])), ("another screen", dict(facts, screen="alarm")))]
        out += [(f"{row}: another group", False, at[0], "cpw:X-other", at[2], facts), (f"{row}: another target", False, at[0], at[1], "key Leave", facts)]
    for at in (offer, lock):
        out += [(f"{at[0]}: keys {keys}", False, *at, dict(drawn, keys=keys)) for keys in (
            ["Accept now", "Leave", "Snooze"], ["Accept now"], ["Accept now", "Accept now", "Leave"], ["Accept now", "Leav"], None)]
        out += [(f"{at[0]}: a re-check", False, *at, dict(drawn, sent=["checkPlugs"], rechecks=app))]
    out += [("Update with a re-check", False, *update, dict(home, sent=["checkPlugs"], rechecks=app)),
            ("two re-checks", False, *stamp, dict(home, sent=["checkPlugs"] * 2, rechecks=app * 2)),
            ("signed out, two re-checks", False, *signed, dict(home, sent=["checkPlugs"] * 2, rechecks=app * 2)),
            ("signed out, another text", False, *signed[:2], "text Disarmed", home),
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
