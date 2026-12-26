#!/usr/bin/env python3
"""The tap matrix's loopback stub: a fake Home Assistant + Hearth Brain (sandbox phone routes).

Never a real HA, brain or ChargePoint. It binds 127.0.0.1 only, over HTTPS with the run's throwaway
CA (scripts/tap-matrix/run.sh), and serves what the Simulator's Hearth app and widget extension
ask for once `-tapMatrixStub https://127.0.0.1:<port>` points them here:

- HA REST, as the DEBUG demo house answers it (`Hearth/DemoHouse/DemoHouseURLProtocol.swift`), from
  `<data>/ha.json` (written by the app's `-tapMatrixExport`): /api/, /api/config, /api/states[/<id>],
  /api/template, /api/logbook/…, /api/services/<domain>/<service> (logged: these are the commands),
  /auth/token.
- Hearth Brain at /api/hearth_brain/<instance>/phone/…: `snapshot` answers the current stage's
  snapshot (`<data>/stages/<id>.json`, its times moved to now); `command` answers 202 with the request
  id, and its request row runs for STUB_DELAY seconds, then finishes. Every other phone route: 200 {}.
- Control (the harness): POST /_stub/stage {"id": "<stage id>"[, "commandMode": ok|fail|slow|hang|lost|hidden][, "after": {command: stage id}][, "ha": 401]
  [, "haPatch": {entity_id: {"state", "attributes"}}][, "serviceMode": ok|fail|refuse|hang|late|late-fail|down (this command and everything after it: 500)][, "home": "big"][, "tileRecord": "locked"][, "confirmAfter": <seconds until a switched entity reads so>][, "readHold": <seconds from the next read until any read is answered>][, "stopTarget": none|no-charger|with-charger (the brain names no session; a charging stage as it is exported, without a charger; or with it: `with_charger`)]
  [, "times": steady|every-read (the state's time: the brain's own, or none, so each read's `now` counts as a new state)][, "endsIn": <seconds>, "endsAs": <stage id> (the offer, hold or snooze ends then, and from then on that stage is served for the same offer)][, "lateReads": {"from", "until", "for"}][, "afterService": {service: {entity_id: {"state"}}}]} or {"probe": <http code>} (the brain
  answers that code, e.g. 403 not allowed, 503 unreachable); POST /_stub/reset; GET /_stub/log
  [?since=<seq>]; POST /_stub/event (the app's opened-URL notes, `TapMatrixSeams.noteOpened`).

Every request is logged (Authorization redacted) to memory and to --log as JSONL.
Standard library only; run with `python3 -I`.
"""
import argparse, copy, datetime, fcntl, hashlib, json, math, os, re, socket, ssl, struct, subprocess, sys, threading, time, uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

LOCK = threading.Lock()
LOG = []
# What a linked account's snapshot says beside the card (the brain's SnapshotDTO, SettingsSnapshotJSON), and its site's chargers. Without
# `settings` the app draws none of the account's rows (CpBrainAccountSettings). Every stage post starts from these again. No `fullSpeedOnly`:
# this brain has it turned off, leaves it out and refuses it (FullSpeedPolicy, F-44), so the app draws no such switch; test_cases.sh checks that.
SETTINGS = {"acceptMode": "rightAway", "watchOnly": True, "historyDays": 30,
            "alerts": {"offer": True, "accepted": True, "snoozed": False, "second": True, "move": True},
            "location": {"id": "loc-00000000fa4e0001", "name": "Harbor Garage"}, "excludedChargers": [], "avoidShared": False, "includeShared": [],
            "sharedExcluded": [], "sharedCheckedAt": None, "zeroIncluded": False}
CHARGERS = [{"deviceId": 14, "name": "HBR7-14", "level": "P1", "ports": 1, "portPowerKw": 6.6, "maxPowerKw": 6.6, "twoPort": False, "shared": None},
            {"deviceId": 15, "name": "HBR7-15", "level": "P1", "ports": 2, "portPowerKw": 6.6, "maxPowerKw": 6.6, "twoPort": True, "shared": None}]
STATE = {"stage": None, "snapshot": None, "exportNow": None, "probe": 200, "rows": [], "commandMode": "ok", "ha": 200,
         "after": {}, "haPatch": {}, "serviceMode": "ok", "confirmAfter": 0, "readHold": 0, "heldFrom": 0, "heldUntil": 0, "posts": 0, "link": None, "noSession": False, "withCharger": False, "settings": copy.deepcopy(SETTINGS), "lost": {}, "liveAt": 0, "times": "steady", "ends": None, "endsAs": None, "kept": [], "home": None,
         "lateReads": None, "afterService": {}, "goodnightAt": None}
# A linked brain account (APP-CPB-*): HaBrainLink's wire; the id is acc_ + 8 of 0-9A-Z without I L O U.
LINK_BOUND = {"bound": True, "account": {"id": "acc_7K2M9QXZ", "nickname": "Main"}, "accounts": [], "canCreate": False}
TARGETED = ("accept", "snooze", "rejoin", "still", "done")   # CpBrainCommandRequest.targetedWords
SERVICE_LATE_S = 5.0   # late, late-fail: a slow script; under the app's 10 s wait. The engine's `serviceLate` is the same
SERVICE_HANG_S = 90   # longer than any widget's own hold (it must give up first)
DELAY = float(os.environ.get("STUB_DELAY", "2"))
SLOW = 50.0
DATA = {"dir": None, "ha": {}}
LOG_FILE = {"path": None}


def iso(t):
    return datetime.datetime.fromtimestamp(t, datetime.timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def now_iso():
    return iso(time.time())


def parse_iso(text):
    try:
        return datetime.datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None


ISO = re.compile(r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?(?:Z|[+-]\d\d:\d\d)$")


def shift(obj, delta, around):
    """Every time in the stage (ISO strings, millisecond ints near the export) moves by `delta` s."""
    if isinstance(obj, dict):
        return {k: shift(v, delta, around) for k, v in obj.items()}
    if isinstance(obj, list):
        return [shift(v, delta, around) for v in obj]
    if isinstance(obj, bool):
        return obj
    if isinstance(obj, int) and abs(obj - around * 1000) < 30 * 86400 * 1000:
        return obj + int(delta * 1000)
    if isinstance(obj, str) and ISO.match(obj):
        t = parse_iso(obj)
        if t is not None:
            return datetime.datetime.fromtimestamp(t + delta, datetime.timezone.utc) \
                .isoformat(timespec="seconds").replace("+00:00", "Z")
    return obj


def charger(body):
    """Whether a command names the charger or session the brain shows now: "right", "wrong", or "none" (it names none).
    Accept, snooze, rejoin, still and done name the snapshot's `target`, Stop its `stopTarget`; no other command names any."""
    word, named = body.get("command"), body.get("target")
    if named is None:
        return "none"
    shown = (current_snapshot() or {}).get({"stop": "stopTarget"}.get(word, "target" if word in TARGETED else ""))
    return "right" if isinstance(shown, dict) and named == shown else "wrong"


def record(entry):
    with LOCK:
        entry["seq"] = len(LOG) + 1
        entry["t"] = time.time()
        LOG.append(entry)
        if LOG_FILE["path"]:
            with open(LOG_FILE["path"], "a") as f:
                f.write(json.dumps(entry) + "\n")


def stamp(ended=False):
    """The brain's time for the state its card shows (LiveRevision.swift), under LOCK: whole seconds, the same on every read, always later than
    the last. A new state is stamped now; the end of a phone's command 2 s ahead (its `bumpLead`)."""
    now = time.time()
    STATE["liveAt"] = max(math.ceil(now) + 2 if ended else int(now), STATE["liveAt"] + 1)


def load_stage(stage_id):
    path = os.path.join(DATA["dir"], "stages", f"{stage_id}.json")
    if not os.path.exists(path):
        return False
    snapshot = json.load(open(path))
    with LOCK:
        # The stage's times move to now ONCE, when it is served first (rerun 2 probes: shifting them on
        # every read moved the offer's startMs each time, so every read was a "changed card" and the
        # widget rightly dropped its open step). Like a real brain, an unchanged state reads the same;
        # only `now` moves, so countdowns count down.
        STATE.update(stage=stage_id, snapshot=snapshot, exportNow=parse_iso(snapshot["now"]), probe=200, rows=[], lost={}, kept=[], settings=copy.deepcopy(SETTINGS),
                     commandMode="ok", ha=200, delta=time.time() - (parse_iso(snapshot["now"]) or time.time()), times="steady", ends=None, endsAs=None)
        stamp()
    return True


OFFER_LASTS = 30 * 60   # seconds from an offer's start to its end, in the exported stages


def timed(body, ends):
    """The stage's one offer, hold or snooze, ending at `ends`: the same offer before its time and after it."""
    phone, start = body.get("phone") or {}, int((ends - OFFER_LASTS) * 1000)
    offer = ((phone.get("state") or {}).get("waitlist") or {}).get("offer")
    if isinstance(offer, dict):
        offer.update(startMs=start, untilMs=int(ends * 1000))
    if isinstance(body.get("target"), dict):
        body["target"]["startMs"] = start
    if (phone.get("display") or {}).get("deadline"):
        phone["display"]["deadline"] = iso(ends)


def stop_target(snap):
    """The brain's own rule for the snapshot's `stopTarget` (BrainPhone.stopTarget, SnapshotDTO; the same in 0.3.41): the session ChargePoint
    lets this account stop, else null. The key is always sent. The app's Stop is a key only with it (CpBrainKeyOrigin.stopIsLive)."""
    charging = ((snap.get("phone") or {}).get("state") or {}).get("charging") or {}
    session = charging.get("sessionId")
    whole = isinstance(session, int) and not isinstance(session, bool) and session > 0
    return {"sessionId": session} if whole and charging.get("canStop") is True else None


HOLD_STAGE, STOP_TARGETS = "20-on-hold", (None, "none", "no-charger", "with-charger")


def with_charger(snap):
    """`target` and `waitlist` of a session charging at the hold's charger, in the form of a push the brain recorded
    (brain/Tests/BrainCoreTests/Fixtures/phone-push/charging.json): the entry says CHARGING and names the charger, without a time. The
    exported charging stages have no entry at all, and there the brain names no charger. None: this stage charges nothing, or names one itself."""
    state = (snap.get("phone") or {}).get("state") or {}
    if not state.get("charging") or snap.get("target") or (state.get("waitlist") or {}).get("kind") != "notQueued":
        return None
    with open(os.path.join(DATA["dir"], "stages", f"{HOLD_STAGE}.json")) as f:
        hold = json.load(f)
    entry = hold["phone"]["state"]["waitlist"]
    return dict(hold["target"], phase="CHARGING", startMs=None), dict(entry, state="CHARGING", offer=dict(entry["offer"], startMs=0, untilMs=0))


def current_snapshot():
    with LOCK:
        if STATE["endsAs"] and time.time() >= STATE["ends"]:   # its time is over: the brain says so from its next read on, as a new state
            STATE["snapshot"] = json.load(open(os.path.join(DATA["dir"], "stages", f"{STATE['endsAs']}.json")))
            STATE["endsAs"] = None
            stamp()
        ends = STATE["ends"]
        no_session, names_charger = STATE["noSession"], STATE["withCharger"]
        snap, export_now, rows = STATE["snapshot"], STATE["exportNow"], [dict(r) for r in STATE["rows"]]
        live = STATE["liveAt"] if STATE["times"] == "steady" else None
        delta, settings = STATE.get("delta", 0.0), copy.deepcopy(STATE["settings"]) if STATE["link"] == "bound" else None
    if snap is None:
        return None
    body = shift(snap, delta, export_now or time.time())
    body["now"] = now_iso()
    body["requests"] = rows
    if ends:
        timed(body, ends)
    if live and isinstance(body.get("phone"), dict):   # without it the app takes the answer's own `now`: a new time on every read
        body["phone"]["updatedAt"] = iso(live)
    if no_session or "stopTarget" not in snap:   # the exported stages have none; "stopTarget": "none" is a brain that names no session
        body["stopTarget"] = None if no_session else stop_target(snap)
    named = with_charger(snap) if names_charger else None
    if named:
        body["target"], body["phone"]["state"]["waitlist"] = named
    if settings is not None:   # the linked account; its run is what the stage's own card says
        phone = snap.get("phone") or {}
        waitlist = (phone.get("state") or {}).get("waitlist") or {}
        body.update(settings=settings, account={"hint": "r•••@example.com", "paused": False, "idle": False},
                    run={"active": waitlist.get("kind") == "inLine", "auto": (phone.get("display") or {}).get("autoOn") is True})
    return body


def hold_read():
    """`readHold`: from the first read after the stage post, no read is answered for that long; the ones after it as ever."""
    with LOCK:
        if STATE["readHold"]:
            now = time.time()
            STATE["heldFrom"], STATE["heldUntil"], STATE["readHold"] = now, now + STATE["readHold"], 0
        left = STATE["heldUntil"] - time.time()
    if left > 0:
        time.sleep(left)


def hold_late(path):
    """`lateReads` {"from", "until", "for"}: a read asked for between so many seconds after a Goodnight run began waits that long for its
    answer, and the log says so: an old answer that comes late (N-GOODNIGHT: a run longer than the 30 s iOS gives an action)."""
    with LOCK:
        late, began = STATE["lateReads"], STATE["goodnightAt"]
    age = time.time() - began if began else -1
    if late and late["from"] <= age < late["until"]:
        record({"kind": "control", "lateAnswer": path, "asked": round(age, 1), "held": late["for"]})
        time.sleep(late["for"])


def after_service(name):
    """`afterService` {service: {entity: {"state", ..., "in": seconds}}}: what the house reads from that call on (a garage that says it is
    closing), or from so many seconds after it (a door opened after the Arm). Never into a later stage."""
    def change(eid, to):
        with LOCK:
            same = STATE["posts"] == post
            if same:
                STATE["haPatch"] = {**STATE["haPatch"], eid: dict(STATE["haPatch"].get(eid, {}), **to, since=now_iso())}
        if same:
            record({"kind": "control", "afterService": name, "now": {eid: to}})
    with LOCK:
        changes, post = STATE["afterService"].get(name) or {}, STATE["posts"]
    for eid, to in changes.items():
        now = {k: v for k, v in to.items() if k != "in"}
        if to.get("in"):
            timer = threading.Timer(to["in"], change, (eid, now))
            timer.daemon = True
            timer.start()
        else:
            change(eid, now)


def save_settings(change):
    """PUT …/phone/settings as the brain does it: what is named changes, the rest stays, and the next read says so. The error of
    a change this brain wouldn't take (400), of which nothing is kept, or None."""
    flags = lambda v: isinstance(v, dict) and v and set(v) <= set(SETTINGS["alerts"]) and all(isinstance(x, bool) for x in v.values())
    good = {"acceptMode": lambda v: v in ("rightAway", "lastTwoMinutes"), "alerts": flags, "avoidShared": lambda v: isinstance(v, bool)}
    if isinstance(change, dict) and "fullSpeedOnly" in change:
        return "unsupported-setting"
    if not isinstance(change, dict) or not change or not all(k in good and good[k](v) for k, v in change.items()):
        return "bad-settings"
    with LOCK:
        now = STATE["settings"]
        STATE["settings"] = {**now, **change, **({"alerts": {**now["alerts"], **change["alerts"]}} if "alerts" in change else {})}
    return None


def blank_taps(key, method=None):
    """How often a card's catcher was tapped. 0 before the first; an error's text when it can't be read."""
    said = app_group_value(key, method)
    if said is None:
        return 0
    return int(said) if said.isdigit() else said if said.startswith(("not read:", "no App Group:")) else f"not a count: {said[:80]}"


GROUP = {"of": None, "path": None}   # the App Group's folder, kept for the test method that asked: the next one can find the app installed anew


def app_group_value(key, method=None):
    """One value in the app's App Group, as text, read through the Simulator's own `defaults`, so it is never a stale file. None: there is no
    such key; "not read: …" or "no App Group: …" when it can't be read. `method`: the asking method's own mark; its folder is looked up once.
    Only a value that was read is taken from a kept folder: anything else, "no such key" too, is asked again where the app is now."""
    of = (DATA.get("udid"), method)
    with LOCK:
        kept = GROUP["path"] if method and GROUP["of"] == of else None
    if kept and os.path.isdir(kept):
        try:
            out = subprocess.run(["xcrun", "simctl", "spawn", DATA["udid"], "defaults", "read", kept + "/Library/Preferences/group.com.rohit.hearth", key],
                                 capture_output=True, text=True, timeout=20)
            if out.returncode == 0:
                return out.stdout.strip()
        except (subprocess.TimeoutExpired, OSError):
            pass
    with LOCK:
        GROUP.update(of=None, path=None)
    run = lambda *a: subprocess.run(["xcrun", "simctl", *a], capture_output=True, text=True, timeout=20)
    try:
        group = run("get_app_container", DATA["udid"], "com.rohit.hearth", "group.com.rohit.hearth")
        if group.returncode != 0:
            return f"no App Group: {group.stderr.strip()[:200]}"
        out = run("spawn", DATA["udid"], "defaults", "read", group.stdout.strip() + "/Library/Preferences/group.com.rohit.hearth", key)
        if method and out.returncode == 0:
            with LOCK:
                GROUP.update(of=of, path=group.stdout.strip())
    except (subprocess.TimeoutExpired, OSError, TypeError) as error:
        return f"not read: {error}"
    if out.returncode != 0:
        # Before the first blank tap there is no such key, or no such file yet: `defaults` says so in these two ways.
        absent = re.search(rf"Could not find key '?{re.escape(key)}'? in domain|Domain .* not found", out.stderr)
        return None if absent else f"not read: {out.stderr.strip()[:200]}"
    return out.stdout.strip()


def card_due(key="cp.widget.nextReadAt", method=None):
    """When ChargePoint's widget asked to be read next (seconds since 1970); None: no such key (a build before #290, or nothing drawn yet)."""
    said = app_group_value(key, method)
    if said is None or said.startswith(("not read:", "no App Group:")):
        return said
    return float(said) if re.fullmatch(r"\d+(\.\d+)?", said) else f"not a time: {said[:80]}"


def set_card_due(at, key="cp.widget.nextReadAt"):
    """A card's next read (None: the value is removed), by default ChargePoint's own, in the App Group of the Simulator this run made; never a phone's."""
    run = lambda *a: subprocess.run(["xcrun", "simctl", *a], capture_output=True, text=True, timeout=20)
    try:
        group = run("get_app_container", DATA["udid"], "com.rohit.hearth", "group.com.rohit.hearth")
        return group.returncode == 0 and run("spawn", DATA["udid"], "defaults", "delete" if at is None else "write", group.stdout.strip() + "/Library/Preferences/group.com.rohit.hearth",
                                             key, *([] if at is None else ["-float", f"{at:.3f}"])).returncode == 0
    except (subprocess.TimeoutExpired, OSError, TypeError):
        return False


# "home": "big": nine more lights, all off, so the Lights widget has pages (medium 6, 6 and 2; large 10 and 4).
MORE_LIGHTS = {"big": ("Attic", "Cellar", "Den", "Garden", "Hall", "Laundry", "Nursery", "Office", "Studio")}


def more_lights():
    with LOCK:
        return [("light." + name.lower(), name) for name in MORE_LIGHTS.get(STATE["home"], ())]


def app_log(category, since):
    """What Hearth itself logged in one category since `since`: {"lines": [{"t", "text"}]}, or None with an error when the
    log can't be read to its end (then it proves nothing)."""
    try:
        if not re.fullmatch(r"[A-Za-z]+", category):
            raise ValueError("not a category")
        start = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(since))
        out = subprocess.run(["xcrun", "simctl", "spawn", DATA["udid"], "log", "show", "--start", start, "--style", "ndjson", "--predicate",
                              f'subsystem == "com.rohit.hearth" AND category == "{category}"'], capture_output=True, text=True, timeout=20)
        rows = [json.loads(l) for l in out.stdout.splitlines() if l.startswith("{")]
        end = rows.pop() if rows else {}
        if out.returncode != 0 or end.get("finished") != 1 or end.get("count") != len(rows):
            raise ValueError(f"exit {out.returncode}, {len(rows)} lines, end {end}: {out.stderr.strip()[:200]}")
        lines = [{"t": datetime.datetime.strptime(r["timestamp"], "%Y-%m-%d %H:%M:%S.%f%z").timestamp(), "text": r["eventMessage"]} for r in rows]
        return {"lines": [l for l in lines if l["t"] >= since]}
    except (subprocess.TimeoutExpired, OSError, TypeError, ValueError, KeyError) as error:
        return {"lines": None, "error": str(error)[:300]}


def patched_states(states):
    """The demo house's states with the group's overrides ({entity_id: {"state": …, "attributes": {…}}})."""
    with LOCK:
        patch = dict(STATE["haPatch"])
    out = []
    for s in list(states) + [{"entity_id": eid, "state": "off", "attributes": {"friendly_name": name}, "last_changed": states[0].get("last_changed"), "last_updated": states[0].get("last_changed")}
                             for eid, name in more_lights()]:
        o = patch.get(s.get("entity_id"))
        if o:
            s = dict(s, state=o.get("state", s.get("state")),
                     attributes=dict(s.get("attributes", {}), **o.get("attributes", {})))
            if o.get("since"):
                s = dict(s, last_changed=o["since"], last_updated=o["since"])
        out.append(s)
    return out


SWITCHED = ("switch", "light", "fan", "input_boolean")
LONGEST_CONFIRM = 3600   # seconds: longer than any test method, so a light that gets this never answers in it


def switch(domain, service, body, late=False):
    """turn_on / turn_off / toggle changes what the next read says, as in a real house, so a tile that keeps its old state
    is seen (2026-12-22: it changed nothing, and no row could have told). An unavailable entity stays so; the next stage
    post puts the house back. Alarm, lock, garage, thermostat and scripts answer and never confirm: their own cases
    ("Didn't arm", "Check again") are about that."""
    with LOCK:
        wait, post = STATE["confirmAfter"], STATE["posts"]
    if wait and not late:   # accepted now, seen later (W-LIGHTS-TILE-PENDING: the tile says "Turning off…" until then)
        def confirm():
            with LOCK:
                same = STATE["posts"] == post
            if same:   # never into a later stage
                switch(domain, service, body, late=True)
        timer = threading.Timer(wait, confirm)
        timer.daemon = True
        timer.start()
        return []
    if domain not in SWITCHED or service not in ("turn_on", "turn_off", "toggle"):
        return []
    ids = (body or {}).get("entity_id") if isinstance(body, dict) else None
    now = {s.get("entity_id"): s.get("state") for s in patched_states(DATA["ha"].get("states", []))}
    done = []
    for eid in [ids] if isinstance(ids, str) else ids or []:
        if not eid.startswith(domain + ".") or now.get(eid) not in ("on", "off"):
            continue
        state = {"turn_on": "on", "turn_off": "off"}.get(service) or ("off" if now[eid] == "on" else "on")
        with LOCK:
            patch = dict(STATE["haPatch"])
            patch[eid] = dict(patch.get(eid, {}), state=state, since=now_iso())
            STATE["haPatch"] = patch
        done.append({"entity_id": eid, "state": state})
    if done:
        record({"kind": "control", "switched": done})
    return done


def patched_lights(text):
    """The Lights card reads its lights from a template: the same changes there."""
    with LOCK:
        patch = dict(STATE["haPatch"])
    try:
        lights = json.loads(text)
    except ValueError:
        return text
    lights += [{"entity_id": eid, "name": name, "state": "off", "since": lights[0]["since"] if lights else None, "group": False, "brightness": None, "rgb": None} for eid, name in more_lights()]
    return json.dumps([dict(l, state=patch[l["entity_id"]]["state"], since=patch[l["entity_id"]].get("since", l.get("since")))
                       if patch.get(l.get("entity_id"), {}).get("state") else l for l in lights])


def lose(rid, command, path, minutes=None):
    """lost: the brain accepts the request (202) and never shows a row of it. The phone's Try again must then send the
    SAME request (the brain runs an id once). Which it did is logged; another id is logged as a command of its own
    name too, so every verdict that counts commands sees one that no case declares. A Snooze of another length is another wish, with a
    request of its own (CpBrainCommandFeedback.repeats: the same word and minutes). One that comes with another command's request is lost for
    good: the brain has run that id already. It is logged as a command of its own name too, and is never that command's first request."""
    wish = command if minutes is None else f"{command} {minutes}"
    with LOCK:
        taken = any(r == rid for w, r in STATE["lost"].items() if w != wish)
        first = STATE["lost"].get(wish) if taken else STATE["lost"].setdefault(wish, rid)
    record({"kind": "lost", "command": command, "sameRequest": rid == first})
    if rid != first:
        why = "another command's request id" if taken else "a new request id"
        record({"kind": "lost", "method": "POST", "path": path, "body": {"command": f"{command} ({why})", "requestId": rid}})


def settle(row, mode):
    """ok: the row finishes after STUB_DELAY; slow: after SLOW (the phone still waits: it gives up at 65 s); fail: it fails
    (ChargePoint refused); hang: it never ends. A command named in the stage's `after` then leaves the brain in that stage."""
    if mode == "hang":
        return
    time.sleep(SLOW if mode == "slow" else DELAY)
    with LOCK:
        if row not in STATE["rows"]:   # the stage was posted again meanwhile: a late row changes nothing of the new one
            return
        if mode == "fail":
            row["outcome"], row["note"] = "failed", "ChargePoint didn't accept it (tap-matrix stub)"
        else:
            row["outcome"] = "finished"
            then = STATE["after"].get(row["command"])
            if then:
                STATE["snapshot"] = json.load(open(os.path.join(DATA["dir"], "stages", f"{then}.json")))
        stamp(ended=True)   # a failed one too


def tile_dirs():
    """Where the tiles' records are, in the App Group of the run's own Simulator."""
    got = subprocess.run(["xcrun", "simctl", "get_app_container", DATA["udid"], "com.rohit.hearth", "groups"], capture_output=True, text=True, timeout=20)
    dirs = [os.path.join(line.split("\t", 1)[1].strip(), "Library/Application Support/TileRuns") for line in got.stdout.splitlines() if "\t" in line]
    return [d for d in dirs if os.path.isdir(d)]


def tile_card(size):
    """What the Favourites card of `size` drew last (#304, TileCardHistoryStore): since when, in Unix time, its tiles, and how many the step
    before had. {"error"} when that can't be read: then no tap's time can be judged."""
    try:
        dirs = tile_dirs() if DATA.get("udid") else []
        if len(dirs) != 1:
            return {"error": f"{len(dirs)} tile records found, not one"}
        with open(os.path.join(dirs[0], "tile-cards.json"), encoding="utf-8") as f:
            steps = json.load(f)[f"com.rohit.hearth.favourites|{size}"]["steps"]
        return {"from": steps[-1]["from"] + 978307200, "tiles": [n["id"] for n in steps[-1]["drawn"]["names"]],   # Swift counts from 2001
                "before": len(steps[-2]["drawn"]["names"]) if len(steps) > 1 else 0}
    except (OSError, ValueError, KeyError, IndexError, TypeError, subprocess.TimeoutExpired) as error:
        return {"error": f"{type(error).__name__}: {error}"[:200]}


def lock_tile_record(locked):
    """The tiles' own record (#307, TileRunRuntime) can't be written while `locked`; every other stage post frees it. The run's
    own Simulator only. Why it couldn't be done, or None."""
    if locked == DATA.get("tileRecordLocked", False):
        return None
    if not DATA.get("udid"):
        return "no Simulator to lock the tile record in"
    dirs = tile_dirs()
    if len(dirs) != 1:
        return f"{len(dirs)} tile records found, not one"
    os.chmod(dirs[0], 0o500 if locked else 0o700)
    DATA["tileRecordLocked"] = locked
    record({"kind": "control", "tileRecord": "locked" if locked else "free"})
    return None


# The alarm record TestFlight 101 left behind after a Disarm nobody answered (QA-500), written by 101's own code; made-up names only.
ALARM_RECORD = os.path.join(os.path.dirname(os.path.abspath(__file__)), "records", "ha-state-101-no-answer.json")
ALARM_RECORD_SHA = "b1de811f44bede1fecb5e246bd3ddaba5d3f19874bb0cbb9baa507ac03af34b8"
DEVICES = os.path.expanduser("~/Library/Developer/CoreSimulator/Devices")
STORE_LOCK_S = 5.0   # how long the app's store may keep its lock before nothing is written
SEEDED = {"id": None, "at": None}


def alarm_store():
    """The folder of Hearth's own store in the App Group of the run's own Simulator. Never a path from outside; ValueError says what is wrong."""
    udid = DATA.get("udid") or ""
    if not re.fullmatch(r"[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}", udid):
        raise ValueError("no Simulator of this run")
    got = subprocess.run(["xcrun", "simctl", "get_app_container", udid, "com.rohit.hearth", "groups"], capture_output=True, text=True, timeout=20)
    found = [line.split("\t", 1)[1].strip() for line in got.stdout.splitlines() if line.split("\t", 1)[0] == "group.com.rohit.hearth" and "\t" in line]
    if len(found) != 1:
        raise ValueError(f"{len(found)} App Groups found, not one")
    folder = os.path.realpath(os.path.join(found[0], "Library/Application Support/HAState"))
    if not folder.startswith(os.path.realpath(os.path.join(DEVICES, udid, "data/Containers/Shared/AppGroup")) + os.sep):
        raise ValueError("the App Group isn't inside this run's Simulator")
    return folder


def with_store(change):
    """`change(what the store holds)` under the store's own lock (ha-state.lock, flock, as HaStateStore.locked). What it returns, if anything, takes
    the file's place in one step, with its permissions; no copy stays. The lock not free in time: ValueError, and nothing is written."""
    folder = alarm_store()
    path, lock = os.path.join(folder, "ha-state.json"), os.open(os.path.join(folder, "ha-state.lock"), os.O_RDWR | os.O_NOFOLLOW)
    try:
        until = time.time() + STORE_LOCK_S
        while True:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.time() >= until:
                    raise ValueError("the store's lock wasn't free in time")
                time.sleep(0.05)
        with open(os.open(path, os.O_RDONLY | os.O_NOFOLLOW), encoding="utf-8") as f:
            mode, held = os.fstat(f.fileno()).st_mode & 0o777, json.load(f)
        new = change(held)
        if new is None:
            return
        staged = os.path.join(folder, ".ha-state-tap-matrix.json")
        try:
            with open(os.open(staged, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, mode), "w", encoding="utf-8") as f:
                json.dump(new, f)
            os.chmod(staged, mode)
            os.rename(staged, path)
        finally:
            if os.path.lexists(staged):
                os.unlink(staged)
    finally:
        os.close(lock)   # frees it


def with_record(held, record_):
    """What the store holds, with the record's alarm operation and its revision in place, and nothing else touched."""
    if held.get("alarmOperation") is not None:
        raise ValueError("the store has an alarm command already")
    if not isinstance(record_.get("alarmOperation"), dict) or not record_.get("alarmRevision"):
        raise ValueError("the record holds no alarm command")
    return {**held, "alarmOperation": record_["alarmOperation"], "alarmRevision": record_["alarmRevision"]}


def only_the_alarm_changed(before, after):
    rest = lambda d: {k: v for k, v in d.items() if k not in ("alarmOperation", "alarmRevision")}
    return rest(before) == rest(after)


def seed_alarm_record():
    """Puts 101's record into the store. Why it couldn't be done, or None. Only yes or no ever leaves this function, never what the store holds."""
    try:
        raw = open(ALARM_RECORD, "rb").read()
        if hashlib.sha256(raw).hexdigest() != ALARM_RECORD_SHA:
            raise ValueError("the record isn't the one that was read")
        made, seen = json.loads(raw), {}

        def change(held):
            new = with_record(held, made)
            if not only_the_alarm_changed(held, new):
                raise ValueError("more than the alarm command would change")
            seen["before"] = held
            return new

        def look(held):
            if held.get("alarmOperation") != made["alarmOperation"] or not only_the_alarm_changed(seen["before"], held):
                raise ValueError("the store isn't what was written, or Hearth wrote to it in between")
        with_store(change)
        SEEDED.update(id=made["alarmOperation"]["id"], at=time.time())
        with_store(look)
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        return f"{type(error).__name__}: {error}"[:200] if not isinstance(error, ValueError) else str(error)[:200]
    record({"kind": "control", "alarmRecord": "written", "sha256": ALARM_RECORD_SHA})
    return None


def clear_alarm_command():
    """Takes away the alarm command the case before left in the store: a new launch with the same home keeps it. As Hearth's own applyConfig does
    when another alarm is chosen: no command, a new revision. Nothing to take away is fine. Why it couldn't be done, or None."""
    seen = {"action": None}

    def change(held):
        seen["after"] = held
        if held.get("alarmOperation") is None:
            return None
        seen["action"] = str(held["alarmOperation"].get("action"))
        new = {**{k: v for k, v in held.items() if k != "alarmOperation"}, "alarmRevision": str(uuid.uuid4()).upper()}
        if not only_the_alarm_changed(held, new):
            raise ValueError("more than the alarm command would change")
        seen["after"] = new
        return new

    def look(held):
        if held != seen["after"]:
            raise ValueError("the store isn't what was written, or Hearth wrote to it in between")
    SEEDED.update(id=None, at=None)
    try:
        with_store(change)
        with_store(look)
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        return str(error)[:200] if isinstance(error, ValueError) else f"{type(error).__name__}: {error}"[:200]
    record({"kind": "control", "alarmRecord": "cleared", "action": seen["action"]} if seen["action"] else {"kind": "control", "alarmRecord": "nothing to clear"})
    return None


def alarm_record_stands():
    """Whether the seeded command still stands and Hearth has read the alarm armed since. Why not, or None."""
    def look(held):
        if not SEEDED["id"] or (held.get("alarmOperation") or {}).get("id") != SEEDED["id"]:
            raise ValueError("the record is gone")
        reading = (held.get("readings") or {}).get("alarm_control_panel.home_alarm") or {}
        if reading.get("checkedAt", 0) + 978307200 <= SEEDED["at"]:   # Swift counts from 2001
            raise ValueError("no reading of the alarm since the record was written")
        if not str(json.loads(reading.get("json") or "{}").get("state", "")).startswith("armed"):
            raise ValueError("the last reading doesn't say armed")
    try:
        with_store(look)
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
        return str(error)[:200] if isinstance(error, ValueError) else f"{type(error).__name__}: {error}"[:200]
    record({"kind": "control", "alarmRecord": "stands"})
    return None


def said_since(lines, words, since):
    """When log lines (`log show --style ndjson`) say `words` ("a|b": either) at or after `since`, in order."""
    said = []
    for line in lines:
        try:
            e = json.loads(line)
            at = datetime.datetime.strptime(e["timestamp"], "%Y-%m-%d %H:%M:%S.%f%z").timestamp()
        except (ValueError, KeyError, TypeError):
            continue   # the header and the closing line are no entries
        if at >= since and any(w in (e.get("eventMessage") or "") for w in words.split("|")):
            said.append(at)
    return sorted(said)


def app_said(category, words, since):
    """What Hearth itself logged in the run's Simulator: the proof that a tap which must send nothing did reach it."""
    if not DATA.get("udid") or not re.fullmatch(r"\w+", category) or not words:
        return None
    last = max(10, int(time.time() - since) + 5)
    got = subprocess.run(["xcrun", "simctl", "spawn", DATA["udid"], "log", "show", "--last", f"{last}s", "--style", "ndjson", "--predicate",
                          f'subsystem == "com.rohit.hearth" AND category == "{category}"'], capture_output=True, text=True)
    return said_since(got.stdout.splitlines(), words, since) if got.returncode == 0 else None


def seconds(value):
    """A record's time: seconds, or the ISO text an upload carries."""
    return value if isinstance(value, (int, float)) and not isinstance(value, bool) else parse_iso(value) if isinstance(value, str) else None


def intents_since(uploads, ring, pending, name, since):
    """Hearth's own records of taps on `name` made at `since` or later, each once: those it uploaded, its ring's and the lines not in it yet."""
    entries = [e for b in uploads for e in (b.get("entries") or [] if isinstance(b, dict) else [])]
    entries += [k.get("entry") for k in (json.loads(ring).get("entries") or [] if ring else [])]
    for line in pending.splitlines():
        try:
            entries.append(json.loads(line).get("entry"))
        except ValueError:
            pass   # the line being written now: the next look has it
    found = {}
    for e in entries:
        at = seconds(e.get("tapAt")) if isinstance(e, dict) and e.get("kind") == "intent" and e.get("name") == name else None
        if at is not None and at >= since:
            found[(e.get("surface"), e.get("outcome"), e.get("code"), round(at, 1))] = {"surface": e.get("surface"), "outcome": e.get("outcome"), "code": e.get("code"), "tapAt": at}
    return sorted(found.values(), key=lambda e: e["tapAt"])


def app_intents(name, since):
    """`intents_since` in the run's Simulator; None: its App Group can't be read. Read only, names and times, never an account."""
    if not DATA.get("udid"):
        return None
    try:
        got = subprocess.run(["xcrun", "simctl", "get_app_container", DATA["udid"], "com.rohit.hearth", "group.com.rohit.hearth"], capture_output=True, text=True, timeout=20)
        if got.returncode != 0:
            return None
        base = os.path.join(got.stdout.strip(), "Library", "Application Support", "CPBrain", "cp-phone-diagnostics")
        read = lambda p: open(p, encoding="utf-8").read() if os.path.exists(p) else ""
        pending, ring = read(base + ".pending/entries.jsonl"), read(base + ".json")   # in this order: a line moves from the first to the second
        with LOCK:
            uploads = [e.get("body") for e in LOG if e.get("method") == "POST" and str(e.get("path")).endswith("/phone/diagnostics")]
        return intents_since(uploads, ring, pending, name, since)
    except (subprocess.TimeoutExpired, OSError, ValueError):
        return None


OPEN = {}   # connections whose request hasn't come yet: the caller's address -> when it connected
SILENT_S = 20   # a connection may take this long to say what it wants (longer than the app waits for an answer)


def received(fd):
    """How many bytes came in on a connection (macOS: tcp_connection_info.tcpi_rxbytes); None: it can't be told."""
    try:
        with socket.socket(fileno=os.dup(fd)) as s:
            return struct.unpack_from("=Q", s.getsockopt(socket.IPPROTO_TCP, 0x106, 256), 88)[0]
    except (OSError, TypeError, struct.error):
        return None


class StubServer(ThreadingHTTPServer):
    """Every connection in its own thread, from the first byte. The TLS handshake used to be part of accepting, so one
    connection that said nothing kept every later request out, and the log then read as if nothing had been sent
    (2026-12-22). A connection that ends without a request is logged ("noRequest"), and one that is still open without
    one is counted ("waiting" in the log's answer): nobody can take either for "nothing was sent"."""
    daemon_threads = True
    request_queue_size = 128

    def __init__(self, address, handler, tls=None):
        self.tls = tls
        super().__init__(address, handler)

    def process_request(self, request, client_address):   # in the accepting loop: nothing here may wait
        with LOCK:
            OPEN[client_address] = time.time()
        super().process_request(request, client_address)

    def process_request_thread(self, request, client_address):
        spoke, dup = None, None   # information for a silent connection only: no verdict reads it, and nothing waits for it
        try:
            request.settimeout(SILENT_S)
            if self.tls:
                spoke, dup = False, os.dup(request.fileno())   # a failed handshake closes the socket itself
                request = self.tls.wrap_socket(request, server_side=True)
                spoke = True
            self.finish_request(request, client_address)
        except OSError:   # it went away or never spoke TLS: logged below if its request never came
            pass
        except Exception:
            self.handle_error(request, client_address)
        finally:
            with LOCK:
                opened = OPEN.get(client_address)
            if opened is not None:
                record({"kind": "noRequest", "opened": opened, "handshake": spoke, "bytes": received(dup), "openFor": round(time.time() - opened, 3)})
                arrived(client_address)
            if dup is not None:
                os.close(dup)
            self.shutdown_request(request)


def arrived(client_address):
    """The connection's request is in the log (or was a question about the log): it is no longer waited for."""
    with LOCK:
        OPEN.pop(client_address, None)


class Handler(BaseHTTPRequestHandler):
    server_version = "HearthTapMatrixStub/1"

    def log_message(self, *args):
        pass

    def reply(self, code, obj, content_type="application/json"):
        data = obj if isinstance(obj, bytes) else (obj.encode() if isinstance(obj, str) else json.dumps(obj).encode())
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b""
        try:
            return raw, json.loads(raw) if raw else None
        except (ValueError, UnicodeDecodeError):
            return raw, None

    def note(self, raw, parsed):
        u = urlparse(self.path)
        headers = {k: ("<redacted>" if k.lower() in ("authorization", "cookie") else v)
                   for k, v in self.headers.items() if k.lower() in ("authorization", "x-hearth-install", "user-agent")}
        named = {"charger": charger(parsed)} if u.path.endswith("/phone/command") and isinstance(parsed, dict) else {}
        record({"kind": "request", "method": self.command, "path": u.path, "query": u.query,
                "body": parsed if parsed is not None else raw[:2000].decode("utf-8", "replace"),
                "headers": headers, **named})

    def do_GET(self):
        self.route("GET")

    def do_POST(self):
        self.route("POST")

    def do_PUT(self):
        self.route("PUT")

    def do_DELETE(self):
        self.route("DELETE")

    def route(self, method):
        u = urlparse(self.path)
        p = u.path
        raw, parsed = self.body() if method in ("POST", "PUT") else (b"", None)
        if p.startswith("/_stub/"):
            if p in ("/_stub/log", "/_stub/probe", "/_stub/held"):   # the question itself isn't a request that is missing
                arrived(self.client_address)
            self.control(method, p, u, parsed)
            return arrived(self.client_address)
        self.note(raw, parsed)
        arrived(self.client_address)
        with LOCK:
            ha_code = STATE["ha"]
        if ha_code != 200 and (p.startswith("/api/") or p == "/auth/token"):
            # Home Assistant signed out (401) or down (5xx): every HA and brain call says so. A refused renewal is Home Assistant's own
            # reply: from any other body Hearth reads "unavailable", never "Sign in" (#305, QA-186).
            if ha_code == 401 and p == "/auth/token":
                return self.reply(400, {"error": "invalid_grant"})
            return self.reply(ha_code, {"message": f"tap-matrix stub HA {ha_code}"})
        if method == "GET" and p.startswith("/api/") or p == "/api/template":
            hold_read()
        if method == "GET" and p.startswith("/api/states"):
            hold_late(p)
        ha = DATA["ha"]
        if p == "/api/":
            return self.reply(200, {"message": "API running."})
        if p == "/api/config":
            return self.reply(200, ha.get("config", {}))
        states = patched_states(ha.get("states", []))
        if p == "/api/states":
            return self.reply(200, states)
        if p.startswith("/api/states/"):
            eid = p[len("/api/states/"):]
            for s in states:
                if s.get("entity_id") == eid:
                    return self.reply(200, s)
            return self.reply(404, {"message": "Entity not found."})
        if p == "/api/template":
            tpl = (parsed or {}).get("template", "") if isinstance(parsed, dict) else ""
            t = ha.get("templates", {})
            if "_battery_range" in tpl:
                return self.reply(200, t.get("car", "{}"), "text/plain")
            if "states.light" in tpl:
                return self.reply(200, patched_lights(t.get("lights", "[]")), "text/plain")
            if "device_class == 'battery'" in tpl:
                return self.reply(200, t.get("battery", "{}"), "text/plain")
            return self.reply(200, "{}", "text/plain")
        if p.startswith("/api/logbook/"):
            return self.reply(200, ha.get("logbook", "[]"))
        if p.startswith("/api/services/"):
            after_service(".".join(p[len("/api/services/"):].split("/")[:2]))
            with LOCK:
                mode = STATE["serviceMode"]
            if mode.startswith("late"):
                time.sleep(SERVICE_LATE_S)
            if mode == "down":   # the home goes away with this command (QA-500): no read after it is answered either, until the next stage post
                with LOCK:
                    STATE["ha"] = 500
            if mode in ("fail", "late-fail", "down"):
                return self.reply(500, {"message": "tap-matrix stub service failure"})
            if mode == "refuse":   # Home Assistant's own "no": known not to have run
                self.reply(400, {"message": "tap-matrix stub refuses the service"})
                return record({"kind": "control", "answered": ".".join(p[len("/api/services/"):].split("/")[:2]), "code": 400})
            if mode == "hang":
                time.sleep(SERVICE_HANG_S)
            else:
                switch(*(p[len("/api/services/"):].split("/") + [""])[:2], parsed)
            return self.reply(200, [])
        if p == "/auth/token":
            return self.reply(200, {"access_token": "tap-matrix-stub-token", "expires_in": 1800, "token_type": "Bearer"})
        m = re.fullmatch(r"/api/hearth_brain/(sandbox|production)/phone/(.+)", p)
        if m:
            return self.brain(method, m.group(2), parsed)
        if p.startswith("/api/hearth_brain/"):
            return self.reply(404, {"message": "legacy brain route not in the stub"})
        return self.reply(200, {})

    def brain(self, method, endpoint, parsed):
        with LOCK:
            probe = STATE["probe"]
        if probe != 200:
            # The brain's own reasons where the phone reads them (HaBrain.brainReason).
            reason = {409: "not-bound", 501: "brain-too-old"}.get(probe, f"stub-{probe}")
            return self.reply(probe, {"error": reason})
        if endpoint == "link" and method == "GET":
            with LOCK:
                linked = STATE["link"] == "bound"
            return self.reply(200, LINK_BOUND if linked else {})
        if endpoint == "snapshot" and method == "GET":
            snap = current_snapshot()
            if snap is None:
                return self.reply(503, {"error": "no stage"})
            return self.reply(200, snap)
        with LOCK:
            linked, settings = STATE["link"] == "bound", copy.deepcopy(STATE["settings"])
        if linked and endpoint == "settings" and method == "PUT":
            refused = save_settings(parsed)
            if refused:
                return self.reply(400, {"error": refused})
            with LOCK:
                settings = copy.deepcopy(STATE["settings"])
            return self.reply(200, settings)   # the settings now in force, as the brain answers
        if linked and endpoint == "location/stations" and method == "GET":
            return self.reply(200, {"location": settings["location"], "checkedAt": now_iso(), "sharedCheckedAt": None, "sharedRead": 0,
                                    "stations": [dict(c, excluded=c["deviceId"] in settings["excludedChargers"], autoExcluded=False, includedShared=False)
                                                 for c in CHARGERS]})
        if endpoint == "command" and method == "POST":
            rid = (parsed or {}).get("requestId", "")
            with LOCK:
                mode = STATE["commandMode"]
                if mode == "hidden" and rid not in [r["id"] for r in STATE["kept"]]:
                    STATE["kept"].append({"id": rid, "outcome": "running", "command": (parsed or {}).get("command")})
            if mode in ("lost", "hidden"):
                lose(rid, (parsed or {}).get("command"), urlparse(self.path).path, (parsed or {}).get("minutes"))
                return self.reply(202, {"requestId": rid})
            row = {"id": rid, "outcome": "running", "command": (parsed or {}).get("command")}
            with LOCK:
                STATE["rows"].append(row)
                mode = STATE["commandMode"]
            threading.Thread(target=settle, args=(row, mode), daemon=True).start()
            return self.reply(202, {"requestId": rid})
        return self.reply(200, {})

    def control(self, method, p, u, parsed):
        if p == "/_stub/held":   # whether a read waits for its answer now, and since when: a tap "while the reload waits" is one only then
            with LOCK:
                return self.reply(200, {"held": time.time() < STATE["heldUntil"], "since": STATE["heldFrom"]})
        if p == "/_stub/log":
            since = int((parse_qs(u.query).get("since") or ["0"])[0])
            with LOCK:
                answer = {"seq": len(LOG), "stage": STATE["stage"], "entries": [e for e in LOG if e["seq"] > since], "waiting": len(OPEN)}
            return self.reply(200, answer)   # not under the lock: a reader that stalls must not stop the log
        if p == "/_stub/probe" and method == "POST":   # proof, after a case's wait, that the stub was taking requests
            record({"kind": "probe", "id": (parsed or {}).get("id")})
            return self.reply(200, {"ok": True})
        if p == "/_stub/blank-taps":   # with "card" only that card's; without, both (the check at a session's start)
            q = parse_qs(u.query)
            card, asking = (q.get("card") or [None])[0], (q.get("method") or [None])[0]
            return self.reply(200, {kind: blank_taps(key, asking) if kind in DATA["catchers"] else None
                                    for kind, key in (("widget", "widget.blankTaps"), ("chargePoint", "cp.widget.blankTaps")) if card in (None, kind)})
        if p == "/_stub/turns":   # Hearth's own count of the taps on a card's "Check again" (RefreshTurns); null: not read
            kind = (parse_qs(u.query).get("kind") or [""])[0]
            if not re.fullmatch(r"com\.rohit\.hearth\.[a-z]+", kind):
                return self.reply(400, {"error": "no such widget"})
            turns = blank_taps("widget.refreshTurns." + kind)
            return self.reply(200, {"turns": turns if isinstance(turns, int) else None})
        if p == "/_stub/tile-card":
            return self.reply(200, tile_card(parse_qs(u.query).get("size", [""])[0]))
        if p == "/_stub/card-due":
            # ChargePoint's card made overdue: its next read was due so many seconds ago. "widget": another card, whose time only its extension
            # keeps; it takes this one over (`WidgetDueSeam`, DEBUG) and then the value is gone.
            q = parse_qs(u.query)
            widget = (parsed or {}).get("widget") if method == "POST" else (q.get("widget") or [None])[0]
            if widget is not None and not re.fullmatch(r"com\.rohit\.hearth\.[a-z]+\|system[A-Z][A-Za-z]+", str(widget)):
                return self.reply(400, {"error": "no such widget"})
            key = "tapMatrix.widgetDue." + widget if widget else "cp.widget.nextReadAt"
            if method == "POST" and (parsed or {}).get("clear"):   # not taken over: gone before another tap meets it
                return self.reply(200, {"ok": True}) if widget and set_card_due(None, key) else self.reply(500, {"error": "not removed"})
            if method == "POST":
                return self.reply(200, {"ok": True}) if set_card_due(time.time() - float((parsed or {}).get("ago", 60)), key) else self.reply(500, {"error": "not set"})
            return self.reply(200, {"due": card_due(key, method=(q.get("method") or [None])[0])})
        if p == "/_stub/app-log":
            q = parse_qs(u.query)
            return self.reply(200, app_log(q.get("category", [""])[0], float(q.get("since", ["0"])[0])))
        if p == "/_stub/reset" and method == "POST":
            with LOCK:
                LOG.clear(); STATE["rows"] = []
            return self.reply(200, {"ok": True})
        if p == "/_stub/stage" and method == "POST":
            parsed = parsed or {}
            if "probe" in parsed:
                with LOCK:
                    STATE["probe"] = int(parsed["probe"])
                record({"kind": "control", "probe": STATE["probe"]})
                return self.reply(200, {"ok": True})
            wait = parsed.get("confirmAfter")   # absent: a switched entity reads so at once
            if wait is not None and (isinstance(wait, bool) or not isinstance(wait, (int, float)) or not 0 < wait <= LONGEST_CONFIRM):
                return self.reply(400, {"error": f"confirmAfter {wait!r} is not between 0 and {LONGEST_CONFIRM} s"})
            if parsed.get("times") not in (None, "steady", "every-read"):
                return self.reply(400, {"error": f"no times {parsed.get('times')}"})
            ends_in, ends_as = parsed.get("endsIn"), parsed.get("endsAs")
            if (ends_in is None) != (ends_as is None) or ends_in is not None and (isinstance(ends_in, bool) or not isinstance(ends_in, (int, float)) or not 1 <= ends_in <= 600
                                                                                  or not os.path.exists(os.path.join(DATA["dir"], "stages", f"{ends_as}.json"))):
                return self.reply(400, {"error": f"endsIn {ends_in!r} and endsAs {ends_as!r}: 1 to 600 seconds and a stage, both or neither"})
            if parsed.get("stopTarget") not in STOP_TARGETS:   # before anything is served: never another card than the one asked for
                return self.reply(400, {"error": f"no stopTarget {parsed.get('stopTarget')!r}"})
            if not load_stage(parsed.get("id", "")):
                return self.reply(404, {"error": f"no stage {parsed.get('id')}"})
            if parsed.get("stopTarget") == "with-charger" and not with_charger(STATE["snapshot"]):
                return self.reply(400, {"error": f"{parsed.get('id')} isn't a charging stage without a charger"})
            if parsed.get("home") not in (None, *MORE_LIGHTS):   # never the usual house under another's name
                return self.reply(400, {"error": f"no home {parsed.get('home')}"})
            if isinstance(parsed.get("ha"), int):
                with LOCK:
                    STATE["ha"] = parsed["ha"]
            with LOCK:   # every stage post sets these (absent = the demo house as is, services answer)
                STATE["haPatch"] = parsed.get("haPatch") if isinstance(parsed.get("haPatch"), dict) else {}
                STATE["serviceMode"] = parsed.get("serviceMode") if parsed.get("serviceMode") in ("ok", "fail", "refuse", "hang", "late", "late-fail", "down") else "ok"
                STATE["confirmAfter"] = wait or 0
                hold = parsed.get("readHold")
                STATE["readHold"], STATE["heldFrom"], STATE["heldUntil"] = hold if isinstance(hold, (int, float)) and 0 < hold <= 20 else 0, 0, 0
                STATE["times"] = parsed.get("times") or "steady"
                STATE["ends"], STATE["endsAs"] = math.ceil(time.time() + ends_in) if ends_in else None, ends_as   # whole seconds, as the brain's
                STATE["posts"] += 1
                STATE["home"] = parsed.get("home")
                STATE["lateReads"] = parsed.get("lateReads") if isinstance(parsed.get("lateReads"), dict) else None
                STATE["afterService"] = parsed.get("afterService") if isinstance(parsed.get("afterService"), dict) else {}
                STATE["goodnightAt"] = None
                STATE["after"] = parsed.get("after") if isinstance(parsed.get("after"), dict) else {}
                STATE["link"] = "bound" if parsed.get("link") == "bound" else None
                STATE["noSession"], STATE["withCharger"] = parsed.get("stopTarget") == "none", parsed.get("stopTarget") == "with-charger"
            fault = lock_tile_record(parsed.get("tileRecord") == "locked")
            if fault:
                return self.reply(500, {"error": fault})
            if parsed.get("commandMode") in ("ok", "fail", "slow", "hang", "lost", "hidden"):
                with LOCK:
                    STATE["commandMode"] = parsed["commandMode"]
            # What the card's keys can name: without a `target` the app gives a Live Activity's keys no origin (CpBrainCard.keyOrigin).
            shown = current_snapshot()
            record({"kind": "control", "stage": parsed.get("id"), "commandMode": STATE["commandMode"],
                    "names": {k: shown.get(k) for k in ("target", "stopTarget")}})
            return self.reply(200, {"ok": True, "stage": parsed.get("id"), **({"ends": STATE["ends"]} if ends_in else {})})
        if p == "/_stub/step-closed" and method == "POST":
            # The harness saw the earlier step closed: the next tap opens a new one, and its request is rightly a new one. Nothing else is forgotten.
            with LOCK:
                forgotten, STATE["lost"] = sorted(STATE["lost"]), {}
            record({"kind": "control", "stepClosed": forgotten})
            return self.reply(200, {"ok": True})
        if p == "/_stub/reveal" and method == "POST":
            # hidden: the brain did take the request, but its answer never came and no read showed it. From now on every read does: running, for good.
            with LOCK:
                kept, STATE["kept"] = STATE["kept"], []
                STATE["rows"] = STATE["rows"] + kept
            record({"kind": "control", "revealed": [r["id"] for r in kept]})
            return self.reply(200 if kept else 409, {"revealed": len(kept)})
        if p == "/_stub/alarm-record" and method == "POST":   # {"do": "clear"}, {"do": "write"} or {"do": "stands"}
            do = {"clear": clear_alarm_command, "write": seed_alarm_record, "stands": alarm_record_stands}.get((parsed or {}).get("do"))
            fault = do() if do else "clear, write or stands"
            return self.reply(500 if fault else 200, {"error": fault} if fault else {"ok": True})
        if p == "/_stub/said":
            q = parse_qs(u.query)
            said = app_said((q.get("category") or [""])[0], (q.get("words") or [""])[0], float((q.get("since") or ["0"])[0]))
            return self.reply(200, {"count": len(said), "at": said}) if said is not None else self.reply(500, {"error": "the Simulator's log can't be read"})
        if p == "/_stub/intents":
            q = parse_qs(u.query)
            found = app_intents((q.get("name") or [""])[0], float((q.get("since") or ["0"])[0]))
            return self.reply(200, {"intents": found}) if found is not None else self.reply(500, {"error": "Hearth's own records can't be read"})
        if p == "/_stub/push" and method == "POST":
            # A notification for the run's own Simulator (N-* rows): simctl push, on this host.
            udid = DATA.get("udid")
            if not udid or not isinstance(parsed, dict) or "aps" not in parsed:
                return self.reply(400, {"error": "no udid or no aps"})
            path = os.path.join(DATA["dir"], "push.json")
            json.dump(parsed, open(path, "w"))
            rc = subprocess.run(["xcrun", "simctl", "push", udid, "com.rohit.hearth", path], capture_output=True, text=True)
            record({"kind": "control", "push": parsed["aps"].get("alert"), "rc": rc.returncode})
            return self.reply(200 if rc.returncode == 0 else 500, {"ok": rc.returncode == 0, "err": rc.stderr[-300:]})
        if p == "/_stub/event" and method == "POST":
            record({"kind": "event", "event": parsed})
            if isinstance(parsed, dict) and parsed.get("kind") == "goodnight" and parsed.get("run") == "started":
                with LOCK:
                    STATE["goodnightAt"] = time.time()
            return self.reply(200, {"ok": True})
        if p == "/_stub/health":
            return self.reply(200, {"ok": True, "stage": STATE["stage"]})
        return self.reply(404, {"error": "no such control"})


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, required=True)
    ap.add_argument("--cert", required=True)
    ap.add_argument("--key", required=True)
    ap.add_argument("--data", required=True, help="the -tapMatrixExport folder (ha.json, stages/)")
    ap.add_argument("--log", help="JSONL request log")
    ap.add_argument("--stage", help="the first stage to serve")
    ap.add_argument("--catchers", default="", help="the cards of this build with a blank-tap count: widget, chargePoint")
    ap.add_argument("--udid", help="the run's Simulator (for /_stub/push)")
    args = ap.parse_args()
    DATA["dir"] = args.data
    DATA["udid"] = args.udid
    DATA["catchers"] = [c for c in args.catchers.split(",") if c]
    ha_path = os.path.join(args.data, "ha.json")
    DATA["ha"] = json.load(open(ha_path)) if os.path.exists(ha_path) else {}
    LOG_FILE["path"] = args.log
    if args.stage and not load_stage(args.stage):
        sys.exit(f"stub: no stage {args.stage}")
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(args.cert, args.key)
    server = StubServer(("127.0.0.1", args.port), Handler, tls=ctx)   # loopback only, by construction
    print(f"stub listening on https://127.0.0.1:{args.port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
