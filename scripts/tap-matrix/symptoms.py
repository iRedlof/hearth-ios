"""The exact failure each known-failing row may have, and nothing else (review of d140f8d2: a row alone
allowed any failure: a stamp that unlocked the door passed).

known-failing.json says WHICH rows may fail, by whose ruling; this says HOW (coordinator, 2026-12-22).
A failure is allowed only in a scoped run citing APPROVAL, for a rule here that its `facts` match in full.
No facts (a harness fault, an overlay, a crash, a missing widget) is never a match, nor is any send. The
rules end with the approval: a full run, or a later scope, has none. TF-QA89-109-110's were removed with it.

One definition: record.py, check_record.py, method_results.py and scope_rows.py use it; scope_rows.py hands
`RULES` to the harness, whose own reading of it (TapMatrix.isSymptom) is tested on the same examples.
Standard library only.
"""
import re

APPROVAL = None   # the approved scope whose record the rules belong to; none is approved (2026-12-22)
HOME = {"tapped": True, "front": "hearth", "screen": "home", "opens": []}
# row -> the exact failures it may have. None: every row must pass. (The format, on made-up rows: symptoms_example.py.)
RULES = {}
# row -> what its symptom can't show, printed with it; row -> what the source must still say for it: (file, pattern, times).
LIMITS, SOURCES = {}, {}


# A row a release may go out with though nothing tapped it: by name, by a ruling, until a day, and for one release only. It is never
# "passed" and never a substitute: the record and the gate say NOT_TAPPED. Another row needs its own ruling and its own review here.
NOT_TAPPED = "not tapped (exception)"
EXCEPTION_ROWS = ()


def exception_problem(rid, said, today):
    """Why the exception doesn't hold for the row on this day (YYYY-MM-DD, UTC); None: it does."""
    if rid not in EXCEPTION_ROWS:
        return "no exception was ruled for this row"
    if not isinstance(said, dict) or not all(isinstance(said.get(k), str) and said[k] for k in ("by", "date", "until", "ruling")):
        return "its exception doesn't say by whom, when, until when and in which words"
    if not all(re.fullmatch(r"20\d\d-\d\d-\d\d", said[k]) for k in ("date", "until")):
        return "its exception's days can't be read"
    return None if said["date"] <= today <= said["until"] else f"its exception held from {said['date']} to {said['until']}: the row needs its tap case"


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


TARGETED = ("accept", "snooze", "rejoin", "still", "done", "stop")   # the commands that name the card's charger or session


def own_call(expect, label):
    """TapMatrix.ownCall: the one command of the key called `label`, or None."""
    own = [c for c in expect.get("calls") or [] if re.search(c.get("key") or "$^", label)]
    if len(own) != 1 or not own[0].get("service") or not own[0].get("entity"):
        return None
    out = {k: v for k, v in expect.items() if k != "calls"}
    out.update({k: own[0][k] for k in ("service", "entity", "mode") if k in own[0]})
    if "step" in own[0]:
        now = re.findall(r"now ([0-9.]+)", label)
        if not now:
            return None
        out["temperature"] = float(now[-1]) + own[0]["step"]
    return out


def _is_for(expect, call):
    """TapMatrix.StubLog.isFor: the device the case names, with its temperature or mode; no device named takes none, nor a mode the case doesn't name."""
    return (isinstance(call, dict) and call.get("entity") is not None and call["entity"] in [expect.get("entity"), *expect.get("entities", [])]
            and call.get("mode") == expect.get("mode") and ("temperature" not in expect or call.get("temperature") == expect["temperature"]))


def _spaced(expect, times):
    """TapMatrix.StubLog.spacingFault: the second of exactly two calls came within [at least, at most] seconds of the first."""
    window = expect.get("secondAfter")
    if window is None:
        return True
    return isinstance(times, list) and len(times) == 2 and window[0] <= times[1] - times[0] <= window[1]


def _declared(expect, facts):
    """Whether what was sent is exactly what the case declares (TapMatrix.StubLog.matches)."""
    sent, want = facts["sent"], expect.get("count", 1)
    services = [s for s in sent if "." in s]
    commands = [s for s in sent if "." not in s]
    if expect.get("command") is not None:
        minutes = expect.get("minutes")
        return commands == [expect["command"]] * want and not services and (minutes is None or facts.get("minutes") == [minutes] * want) \
            and facts.get("chargers") == ["right" if expect["command"] in TARGETED else "none"] * want
    if expect.get("service") is not None:
        calls = facts.get("calls")
        if expect.get("entities") and (not isinstance(calls, list) or want != len(expect["entities"]) or {c.get("entity") for c in calls if isinstance(c, dict)} != set(expect["entities"])):
            return False   # one for each
        return (len(services) == want and not commands and all(expect["service"] in s for s in services)
                and isinstance(calls, list) and [c.get("service") for c in calls] == services and all(_is_for(expect, c) for c in calls)
                and _spaced(expect, facts.get("times")))
    return False


def _links(opened, want):
    """Exactly the links a case names, in their order (TapMatrix.areLinks): "stub:/path" is that page of the test home."""
    fits = lambda url, w: re.fullmatch(r"https://127\.0\.0\.1:[0-9]+" + re.escape(w[5:]), url) is not None if w.startswith("stub:") else url == w
    return len(opened) == len(want) and all(fits(u, w[0]) for u, w in zip(opened, want))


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
    if (expect or {}).get("links") is not None:
        opened = [] if _links(opened, expect["links"]) else opened + ["(not exactly the links the case declares)"]
    elif outcome in ("opensApp", "exception"):
        link = next((u for u in opened if u.startswith("hearth://")), None)
        if link is not None:
            opened.remove(link)
    elif outcome == "opensUrl":
        want = expect.get("url") or ""
        web, own_link = want.startswith("https:"), want.startswith("hearth:")
        opened = [u for u in opened if not (want and u.startswith(want) or web and u == "hearth://brain-page"
                                            or not web and not own_link and u.startswith("https://apps.apple.com/"))]
    return f"it sent {extra} and opened {opened}, which its case doesn't declare" if extra or opened else None


MOST_OPENINGS = 12   # TapMatrix.mayOpen, for one case; a step's `again` is one command more


def _per_opening(case, facts):
    """What a case expects. A tile that waits is made to wait anew for more taps, one command each time (its `tapTile` step): then exactly as many as
    the engine says it made, within its own limit. Any other case keeps its own count, whatever its facts claim."""
    expect, tiles = case.get("expect") or {}, [s["tapTile"] for s in (case.get("target") or {}).get("steps") or [] if "tapTile" in s]
    if not tiles:
        return expect
    made = facts.get("openings") if isinstance(facts, dict) else None
    fits = len(tiles) == 1 and type(made) is int and 1 <= made <= MOST_OPENINGS + (tiles[0].get("again") is True)
    return dict(expect, count=made) if fits else {"outcome": "no number of openings"}


def expects_of(groups, result):
    """What a result's own case expects, from cases.json: its case by id, or the discovery rules of its row
    that match its target. A tap judged as a no-op (a covered point) may send nothing at all."""
    group = next((g for g in groups if g.get("id") == result.get("group")), {})
    if result.get("case"):
        return [_per_opening(c, result.get("facts")) for c in group.get("cases", []) if c.get("id") == result["case"] and c.get("row") == result.get("row")]
    if result.get("outcome") == "noop":
        return [{"outcome": "noop"}]
    kind, _, label = str(result.get("target")).partition(" ")
    label = re.sub(r" \([0-9]+ of [0-9]+\)$", "", label)
    found = [r.get("expect") or {} for r in (group.get("discover") or {}).get("rules", []) if r.get("row") == result.get("row")
             and (not r.get("match") or re.search(r["match"], label)) and r.get("type", kind) == kind
             and (r.get("expect") or {}).get("outcome") == result.get("outcome")]
    # A tap beside or just inside a key: "<the key>, left edge", or "'<reading>' 3 pt from <the key>".
    label = re.sub(r"^'.*' [0-9]+ pt from |, (centre|reported middle|(above|below|left|right) edge|[0-9]+ pt (above|below|left|right))$", "", str(result.get("target")))
    near = [r.get("expect") or {} for r in group.get("near") or [] if r.get("row") == result.get("row") and re.search(r.get("keys") or "$^", label)
            and (r.get("expect") or {}).get("outcome") == result.get("outcome")]
    # A rule for several keys: only the tapped one's own command. None written for it: nothing can pass.
    return [own_call(e, label if e in near else re.sub(r" \([0-9]+ of [0-9]+\)$", "", str(result.get("target")).partition(" ")[2])) or {"outcome": "no exact command"}
            if "calls" in e else e for e in found + near]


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
    return approval is not None and approval == APPROVAL and any(matches(r, result.get("group"), result.get("target"), result.get("facts"))
                                                                 for r in RULES.get(row, []))


def source_problems(row, read):
    """Why the source no longer gives this row's symptom; `read(path)` is a file at the tested commit, or None."""
    out = []
    for path, pattern, count in SOURCES.get(row, []):
        text = read(path)
        if text is None or len(re.findall(pattern, text)) != count:
            out.append(f"{path} no longer has {pattern!r}")
    return out


def log_facts(log):
    """The facts of a stub log in short: "app" / "app-early" / "widget" / "other" are plug re-checks by sender
    (Hearth on coming forward, Hearth before that, a widget's refresh key, anyone else), "open URL" an opened
    link, "snooze 10" a command with its minutes (and "wrong" or "none" when it doesn't name the card's charger), a name
    with a dot a service: "climate.set_temperature climate.hallway t=73", "climate.set_hvac_mode climate.hallway m=cool"."""
    checks = {"app": (True, True), "app-early": (True, False), "widget": (False, True), "other": (False, True)}
    sent = ["checkPlugs" if e in checks else e.split()[0] for e in log if not e.startswith("open ")]
    own = [e.split() for e in log if e not in checks and not e.startswith("open ")]
    call = lambda w: dict({"service": w[0], "entity": next((x for x in w[1:] if "=" not in x), None)},
                          **{{"t": "temperature", "m": "mode"}[x[0]]: float(x[2:]) if x[0] == "t" else x[2:] for x in w[1:] if "=" in x})
    named = lambda w: next((x for x in w[1:] if x in ("right", "wrong", "none")), "right" if w[0] in TARGETED else "none")
    return {"tapped": True, "sent": [s for s in sent if "." not in s] + [s for s in sent if "." in s],
            "calls": [call(w) for w in own if "." in w[0]],
            "chargers": ["none" if e in checks else named(e.split()) for e in log if e in checks or not e.startswith("open ") and "." not in e.split()[0]],
            "opens": [e[5:] for e in log if e.startswith("open ")], "widgetRechecks": log.count("widget"),
            "minutes": [int(w[1]) for w in own if len(w) > 1 and w[1].isdigit()],
            "rechecks": [dict(zip(("byApp", "afterHome"), checks[e])) for e in log if e in checks]}


# A door, garage, alarm, script or tile command: its own device, and another one the test home also has.
EXACT = [("lock.lock", "lock.front_door", "lock.stargate_lock"), ("lock.unlock", "lock.front_door", "lock.lock"),
         ("cover.open_cover", "cover.garage_door", "cover.side_gate"), ("cover.close_cover", "cover.garage_door", "cover.side_gate"),
         ("cover.stop_cover", "cover.garage_door", "cover.trunk"),
         *[(f"alarm_control_panel.alarm_{x}", "alarm_control_panel.home_alarm", "alarm_control_panel.other") for x in ("arm_home", "arm_away", "disarm")],
         ("button.press", "button.hallway_resume", "button.other"), ("script.turn_on", "script.movie_time", "script.good_night"),
         ("switch.turn_on", "switch.coffee_maker", "switch.sentry_mode")]


def _send_examples():
    """Taps and what they sent: (name, may pass, expect, log). Judged by send_problem and by the harness's own
    self-test; each outcome a case can expect is here with a command it doesn't declare."""
    e = lambda outcome, **k: dict(k, outcome=outcome)
    page, details = "open hearth://brain-page", "open hearth://chargepoint-details"
    signin, cp = e("opensUrl", url="hearth://brain-page"), e("opensUrl", url="chargepoint://")
    porch, warmer = e("sends", service="light.turn_on", entity="light.porch"), e("sends", service="climate.set_temperature", entity="climate.hallway", temperature=73.0)
    cool = e("sends", service="climate.set_hvac_mode", entity="climate.hallway", mode="cool")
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
           ("a service", True, porch, ["light.turn_on light.porch"]), ("another service", False, porch, ["lock.unlock light.porch"]),
           ("a service and a re-check", False, dict(porch, outcome="appSends"), ["light.turn_on light.porch", "app"]),
           ("a case that names no device", False, e("sends", service="light."), ["light.turn_on light.porch"]),
           ("a call that names no device", False, porch, ["light.turn_on"]), ("another light", False, porch, ["light.turn_on light.kitchen"]),
           ("off for on", False, porch, ["light.turn_off light.porch"]), ("one light, then another", False, dict(porch, count=2), ["light.turn_on light.porch", "light.turn_on light.kitchen"]),
           *[(f"two lights: {name}", ok, e("sends", service="light.", entities=["light.kitchen", "light.porch"], count=2), [f"light.turn_off light.{x}" for x in lights]) for name, ok, lights in (
               ("each once", True, ("kitchen", "porch")), ("only one", False, ("kitchen",)), ("one of them twice", False, ("kitchen", "kitchen")),
               ("a third", False, ("kitchen", "bedroom")), ("and a third", False, ("kitchen", "porch", "bedroom")))],
           *[x for service, right, wrong in EXACT for x in (
               (f"{service} on its own device", True, e("sends", service=service, entity=right), [f"{service} {right}"]),
               (f"{service} on another device", False, e("sends", service=service, entity=right), [f"{service} {wrong}"]))],
           ("one degree up", True, warmer, ["climate.set_temperature climate.hallway t=73"]), ("one down for one up", False, warmer, ["climate.set_temperature climate.hallway t=71"]),
           ("no temperature", False, warmer, ["climate.set_temperature climate.hallway"]), ("the other thermostat", False, warmer, ["climate.set_temperature climate.climate t=73"]),
           ("one up, with a mode nobody asked for", False, warmer, ["climate.set_temperature climate.hallway t=73 m=cool"]),
           ("the mode's key", True, cool, ["climate.set_hvac_mode climate.hallway m=cool"]), ("another mode", False, cool, ["climate.set_hvac_mode climate.hallway m=heat"]),
           ("no mode", False, cool, ["climate.set_hvac_mode climate.hallway"]),
           *[x for word in TARGETED for x in (
               (f"{word}: the charger on the card", True, e("sends", command=word), [word]), (f"{word}: another charger", False, e("sends", command=word), [f"{word} wrong"]),
               (f"{word}: no charger named", False, e("sends", command=word), [f"{word} none"]))],
           ("a leave that names a charger", False, e("sends", command="leave"), ["leave wrong"]),
           ("snooze 10 on another charger", False, e("sends", command="snooze", minutes=10), ["snooze 10 wrong"]),
           ("in place, by its words", True, e("inPlace", all=["x"]), []), ("in place, by its send", True, e("inPlace", command="still"), ["still"]),
           ("in place, by its words, and a send", False, e("inPlace", all=["x"]), ["still"])]
    named = [("Open app", e("openAppKey", links=[["chargepoint://", "onOpenURL"], ["chargepoint://", "openFirst"], ["https://apps.apple.com/app/id356866743", "openFirst"]]),
              ["open chargepoint://", "open chargepoint://", "open https://apps.apple.com/app/id356866743"]),
             ("Sign in", e("opensUrl", url="hearth://brain-page", links=[["hearth://brain-page", "onOpenURL"], ["stub:/dashboard/brain", "openFirst"]]),
              [page, "open https://127.0.0.1:18480/dashboard/brain"])]
    for name, want, right in named:
        out += [(f"{name}: its links", True, want, right), (f"{name}: only the first", False, want, right[:1]), (f"{name}: none", False, want, []),
                (f"{name}: the last one twice", False, want, right + right[-1:]), (f"{name}: another order", False, want, right[::-1]),
                (f"{name}: and a foreign link", False, want, right + ["open https://example.com/"]), (f"{name}: and a command", False, want, right + ["leave"])]
    out += [("Open app: only two", False, named[0][1], named[0][2][:2]), ("Sign in: another page of the test home", False, named[1][1], [page, "open https://127.0.0.1:18480/dashboard/lights"]),
            ("Sign in: another host", False, named[1][1], [page, "open https://192.0.2.1:18480/dashboard/brain"]), ("a dead key that opens ChargePoint", False, e("noop"), named[0][2])]
    for outcome in ("noop", "step", "early", "closes", "reads", "refused", "busy", "drawn", "inPlace", "openAppKey", "opensApp", "exception", "opensUrl",
                    "appShows", "appAbsent", "systemAlert", "appReads", "appNoSend", "appSaves", "anything new"):
        out += [(f"{outcome}: a tap that unlocks the door", False, e(outcome), ["lock.unlock"]), (f"{outcome}: nothing sent", True, e(outcome), []),
                (f"{outcome}: another app's page", False, e(outcome), ["open https://example.com/"]),
                (f"{outcome}: the app's one re-check", outcome in FORWARD, e(outcome), ["app"]), (f"{outcome}: two of them", False, e(outcome), ["app", "app"])]
        if outcome not in ("opensApp", "exception"):
            out.append((f"{outcome}: Hearth's own page", False, e(outcome), [details]))
    return [dict(zip(("name", "ok", "expect", "log"), x)) for x in out]


SEND_EXAMPLES = _send_examples()
