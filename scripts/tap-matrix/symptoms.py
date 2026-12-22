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
        dict(HOME, groups=["w:Home Alarm", "w:Home Alarm:ha-401", "w:Lights", "w:Favourites", "w:Quick", "w:Activity", "w:Batteries"], target=STAMP, recheck=True),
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


# Outcomes where Hearth comes forward (or is in front) and may re-check the plugs, once.
FORWARD = ("opensApp", "exception", "opensUrl", "appShows", "appAbsent", "systemAlert", "appReads")


def _declared(expect, facts):
    """Whether what was sent is exactly what the case declares (TapMatrix.StubLog.matches)."""
    sent, want = facts["sent"], expect.get("count", 1)
    services = [s for s in sent if "." in s]
    commands = [s for s in sent if "." not in s]
    if expect.get("command") is not None:
        minutes = expect.get("minutes")
        return commands == [expect["command"]] * want and not services and (minutes is None or facts.get("minutes") == [minutes] * want)
    if expect.get("service") is not None:
        return len(services) == want and not commands and all(expect["service"] in s for s in services)
    return False


def send_problem(expect, facts):
    """What a PASSED tap sent or opened that its case doesn't declare, or why that can't be told; None: nothing.
    The harness's own rule (TapMatrix.undeclared) judged again from the stored facts, so a pass that sent
    `leave` is refused by the record and by the gate (review of 7f18434f, A)."""
    if not isinstance(facts, dict):
        return "a pass with no facts"
    if facts.get("fault") is not None:
        return f"a pass with a fault: {facts['fault']}"
    sent, opens, checks = facts.get("sent"), facts.get("opens"), facts.get("rechecks")
    if not all(isinstance(x, list) for x in (sent, opens, checks)) or len(checks) != sent.count("checkPlugs"):
        return "a pass whose facts are incomplete"
    outcome = (expect or {}).get("outcome")
    own = sum(1 for c in checks if c == {"byApp": True, "afterHome": True})
    excused = min(1, own) if outcome in FORWARD else min(1, facts.get("widgetRechecks") or 0) if outcome == "reads" else 0
    extra = [s for s in sent if s != "checkPlugs"] + ["checkPlugs"] * (len(checks) - excused)
    declares = expect and (expect.get("command") is not None or expect.get("service") is not None)
    if outcome in ("sends", "appSends") or outcome == "inPlace" and declares:
        extra = [] if _declared(expect, facts) else extra + ["(not exactly what the case declares)"]
    opened = list(opens)
    if outcome in ("opensApp", "exception"):
        link = next((u for u in opened if u.startswith("hearth://")), None)
        if link is not None:
            opened.remove(link)
    elif outcome == "opensUrl":
        want = expect.get("url") or ""
        web, own_link = want.startswith("https:"), want.startswith("hearth:")
        opened = [u for u in opened if not (want and u.startswith(want) or web and u == "hearth://brain-page"
                                            or not web and not own_link and u.startswith("https://apps.apple.com/"))]
    return f"it sent {extra} and opened {opened}, which its case doesn't declare" if extra or opened else None


def expects_of(groups, result):
    """What a result's own case expects, from cases.json: its case by id, or the discovery rules of its row
    that match its target. A tap judged as a no-op (a covered point) may send nothing at all."""
    group = next((g for g in groups if g.get("id") == result.get("group")), {})
    if result.get("case"):
        return [c.get("expect") or {} for c in group.get("cases", []) if c.get("id") == result["case"] and c.get("row") == result.get("row")]
    if result.get("outcome") == "noop":
        return [{"outcome": "noop"}]
    kind, _, label = str(result.get("target")).partition(" ")
    label = re.sub(r" \([0-9]+ of [0-9]+\)$", "", label)
    return [r.get("expect") or {} for r in (group.get("discover") or {}).get("rules", []) if r.get("row") == result.get("row")
            and (not r.get("match") or re.search(r["match"], label)) and r.get("type", kind) == kind
            and (r.get("expect") or {}).get("outcome") == result.get("outcome")]


def pass_problem(groups, result):
    """Why a passed result can't count (None: it can), from what it sent and opened."""
    if result.get("row") in ("DISCOVERY", "PROBE"):   # reads and probes: no case, no verdict
        return None
    expects = expects_of(groups, result)
    if not expects:
        return "a pass that no case or rule of its card expects"
    problems = [send_problem(e, result.get("facts")) for e in expects]
    return None if None in problems else problems[0]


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
    signed = ("W-ALL-STAMP", "w:Home Alarm:ha-401", "text Checked")   # the same card, signed out
    heat, car = [("W-ALL-STAMP", g, "text Checked") for g in ("w:Thermostat", "w:Car")]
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


def log_facts(log):
    """The facts of a stub log in short: "app" / "app-early" / "widget" / "other" are plug re-checks by sender
    (Hearth on coming forward, Hearth before that, a widget's refresh key, anyone else), "open URL" an opened
    link, "snooze 10" a command with its minutes, a name with a dot a service."""
    checks = {"app": (True, True), "app-early": (True, False), "widget": (False, True), "other": (False, True)}
    sent = ["checkPlugs" if e in checks else e.split()[0] for e in log if not e.startswith("open ")]
    return {"tapped": True, "sent": [s for s in sent if "." not in s] + [s for s in sent if "." in s],
            "opens": [e[5:] for e in log if e.startswith("open ")], "widgetRechecks": log.count("widget"),
            "minutes": [int(e.split()[1]) for e in log if " " in e and not e.startswith("open ")],
            "rechecks": [dict(zip(("byApp", "afterHome"), checks[e])) for e in log if e in checks]}


def _send_examples():
    """Taps and what they sent: (name, may pass, expect, log). Judged by send_problem and by the harness's own
    self-test; each outcome a case can expect is here with a command it doesn't declare."""
    e = lambda outcome, **k: dict(k, outcome=outcome)
    page, details = "open hearth://brain-page", "open hearth://chargepoint-details"
    signin, cp = e("opensUrl", url="hearth://brain-page"), e("opensUrl", url="chargepoint://")
    out = [("Sign in opens the brain page", True, signin, [page]), ("Sign in that also leaves the queue", False, signin, [page, "leave"]),
           ("the app's re-check beside it", True, signin, [page, "app"]), ("two of the app's re-checks", False, signin, [page, "app", "app"]),
           ("a widget's re-check beside it", False, signin, [page, "widget"]), ("an unknown sender's", False, signin, [page, "other"]),
           ("the app's before it came forward", False, signin, [page, "app-early"]), ("another page too", False, signin, [page, details]),
           ("the App Store beside a page of Hearth's own", False, signin, [page, "open https://apps.apple.com/app/id1"]),
           ("the missing app's store page", True, cp, ["open chargepoint://", "open chargepoint://", "open https://apps.apple.com/app/id356866743"]),
           ("another web page", False, cp, ["open chargepoint://", "open https://example.com/"]),
           ("a web page reached by its link", True, e("opensUrl", url="https://127.0.0.1"), [page, "open https://127.0.0.1/x"]),
           ("a web page reached by another link", False, e("opensUrl", url="https://127.0.0.1"), [details, "open https://127.0.0.1/x"]),
           ("no URL named", False, e("opensUrl"), [page]),
           ("one link of Hearth's", True, e("opensApp", screen="car"), [details]), ("two", False, e("opensApp", screen="car"), [details, details]),
           ("another app's link", False, e("exception", screen="car"), ["open tesla://"]),
           ("the refresh key", True, e("reads"), ["widget"]), ("the refresh key twice", False, e("reads"), ["widget", "widget"]),
           ("the app's re-check on a refresh key", False, e("reads"), ["app"]), ("a refresh key that opens a page", False, e("reads"), ["widget", page]),
           ("a join", True, e("sends", command="join"), ["join"]), ("a join and a leave", False, e("sends", command="join"), ["join", "leave"]),
           ("a join twice", False, e("sends", command="join"), ["join", "join"]), ("a join sent twice as declared", True, e("sends", command="join", count=2), ["join", "join"]),
           ("a join that opens a page", False, e("sends", command="join"), ["join", page]), ("nothing sent", False, e("sends", command="join"), []),
           ("snooze 10", True, e("sends", command="snooze", minutes=10), ["snooze 10"]), ("30 for 10", False, e("sends", command="snooze", minutes=10), ["snooze 30"]),
           ("a service", True, e("sends", service="light."), ["light.turn_on"]), ("another service", False, e("sends", service="light."), ["lock.unlock"]),
           ("a service and a re-check", False, e("appSends", service="light."), ["light.turn_on", "app"]),
           ("in place, by its words", True, e("inPlace", all=["x"]), []), ("in place, by its send", True, e("inPlace", command="still"), ["still"]),
           ("in place, by its words, and a send", False, e("inPlace", all=["x"]), ["still"])]
    for outcome in ("noop", "step", "early", "closes", "reads", "refused", "busy", "drawn", "inPlace", "openAppKey", "opensApp", "exception", "opensUrl",
                    "appShows", "appAbsent", "systemAlert", "appReads", "appNoSend", "anything new"):
        out += [(f"{outcome}: a tap that unlocks the door", False, e(outcome), ["lock.unlock"]), (f"{outcome}: nothing sent", True, e(outcome), []),
                (f"{outcome}: another app's page", False, e(outcome), ["open https://example.com/"]),
                (f"{outcome}: the app's one re-check", outcome in FORWARD, e(outcome), ["app"]), (f"{outcome}: two of them", False, e(outcome), ["app", "app"])]
        if outcome not in ("opensApp", "exception"):
            out.append((f"{outcome}: Hearth's own page", False, e(outcome), [details]))
    return [dict(zip(("name", "ok", "expect", "log"), x)) for x in out]


SEND_EXAMPLES = _send_examples()
