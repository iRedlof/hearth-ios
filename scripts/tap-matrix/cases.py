#!/usr/bin/env python3
"""Compiles the tap matrix's executable cases (docs/tap-matrix/cases.json) from the intent table's
row ids. Every row is either a case (or several) here, or in NOT_AUTOMATED with its reason;
`--check` fails on a row in neither, a case naming an unknown row, or a stale cases.json.

Vocabulary (the harness's `Expect.outcome`):
  noop      nothing sent, nothing opens, the drawing is unchanged (clocks masked)
  reads     a brain / HA re-read only (a GET after the tap), nothing sent, nothing opens
  step      an in-widget / in-card step: one of `any` appears, nothing sent, nothing opens
  sends     `command` reaches the stub (brain command word, or an HA service "domain.service")
  closes    the step goes, nothing sent, nothing opens
  early     the step stays with "Tap again", nothing sent
  opensApp  Hearth comes forward on `screen` (the sheet's `screen.<kind>` id)
  opensUrl  Hearth is asked to open `url` (prefix): the hand-off (ChargePoint, Tesla, Safari)
  exception an iOS-imposed app-open (F-105 Q2/Q4): Hearth comes forward on `screen`

Targets: key <label> (a button), text (a static text), point (x, y fractions of the card),
blank (the sweep), discover (every button / text found, matched by `rules`), flow (taps in order),
url (a deep link opened by the system).
Standard library only; run with `python3 -I`.
"""
import json, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
DOCS = os.path.join(HERE, "..", "..", "docs", "tap-matrix")
sys.path.insert(0, HERE)
import table

SITE = "Harbor Garage"
STEP_ANY = ["Not yet", "Tap Accept now again to confirm", "Tap Accept again to confirm", "Snooze for how long?",
            "Tap Leave again to give up your place", "Tap Rejoin again to go back in line",
            "Tap Stop again to end charging", "Snooze for", "Leave the waitlist?", "Accept", "Stop charging?",
            "Rejoin the line now?"]


def expect(outcome, **kw):
    return dict(outcome=outcome, **kw)


def step(*words):
    """An in-widget / in-card step: EVERY word in `words` must be drawn after the tap (its caption and
    its answer keys), so a mis-wired key that opens another step fails (review item 4)."""
    assert words, "a step names its exact caption and answers"
    return expect("step", all=list(words))


# The one confirm pattern's steps, exactly as drawn (cpCardStepCaption + cpCardStepKeys):
ACCEPT_STEP = step("Tap Accept now again to confirm", "Not yet", "Accept now")
ACCEPT_STEP_OFF = step("Tap Accept again to confirm", "Not yet", "Accept")
SNOOZE_STEP = step("Snooze for how long?", "Not yet", "10 min", "30 min", "60 min")
LEAVE_STEP = step("Tap Leave again to give up your place", "Not yet", "Leave")
REJOIN_STEP = step("Tap Rejoin again to go back in line", "Not yet", "Rejoin")
STOP_STEP = step("Tap Stop again to end charging", "Not yet", "Stop")
DONE_STEP = step("Not yet", "I'm done")   # F-85: no step exists today; its words aren't decided yet


def key(label, nth=None):
    """A key by its label. Two keys with one label in one card are AMBIGUOUS (a failure) unless the
    case names which one (`nth`, in reading order)."""
    return {"kind": "key", "label": label} if nth is None else {"kind": "key", "label": label, "nth": nth}


def flow(*steps):
    return {"kind": "flow", "steps": list(steps)}


TAP = lambda label: {"tap": label}
WAIT = lambda s: {"wait": s}

# --- the ChargePoint card's shared targets on every run stage (rows 1a) ---------------------------
# `discover` taps every static text and every blank point the card draws, and maps each by `rules`
# (first match wins): a text the rules don't place is a failure (a drawn element with no row).
CARD_RULES = [
    {"match": "^Check again$", "type": "button", "row": "CPW-ALL-REFRESH", "expect": expect("reads")},
    {"match": "^Last check failed$", "row": "CPW-ALL-DOT", "expect": expect("reads")},
    {"match": "^" + SITE, "row": "CPW-ALL-SITE", "expect": expect("noop")},
    {"match": "^(Checked|Checking)", "row": "CPW-ALL-STAMP", "expect": expect("noop")},
    {"match": "^(Step \\d of 5|Not started)", "row": "CPW-ALL-TRACKER", "expect": expect("noop")},
    {"match": "…$", "type": "text", "row": "CPW-ALL-WORKING", "expect": expect("noop")},
    {"match": "^(Accept now|Accept|Snooze|Snooze now|Leave|Rejoin|Keep charging|Charge|I'm done|Stop|Open app|Check again|Sign in)$",
     "type": "text", "row": "CPW-ALL-OFFKEY", "expect": expect("noop")},
    {"match": "^(Tap |No answer yet|Couldn't|Snooze for how long)", "type": "text", "row": "CPW-ALL-CAPTION", "expect": expect("noop")},
    {"zone": "rail", "type": "text", "row": "CPW-ALL-RAIL", "expect": expect("noop")},
    {"zone": "body", "type": "text", "row": "CPW-ALL-BODY", "expect": expect("noop")},
    {"blank": True, "row": "CPW-ALL-BLANK", "expect": expect("noop")},
    {"edge": True, "row": "CPW-ALL-EDGE", "expect": expect("noop")},
]

OPEN_CP = expect("opensUrl", url="chargepoint://")
# stage -> [(row, target, expect)]: the stage's keys (rows 1b), each a key tap on the stub-driven card
CP_KEYS = {
    "01-joined-no-place": [("CPW-01-LEAVE", key("Leave"), LEAVE_STEP)],
    "02-in-line": [("CPW-02-LEAVE", key("Leave"), LEAVE_STEP)],
    "02-in-line-long-levels": [("CPW-02-LEAVE", key("Leave"), LEAVE_STEP)],
    "03-in-line-auto-off": [("CPW-03-LEAVE", key("Leave"), LEAVE_STEP)],
    "04-offer": [("CPW-04-ACCEPT", key("Accept now"), ACCEPT_STEP), ("CPW-04-SNOOZE", key("Snooze"), SNOOZE_STEP)],
    "04-offer-check-failed": [("CPW-04-ACCEPT", key("Accept now"), ACCEPT_STEP), ("CPW-04-SNOOZE", key("Snooze"), SNOOZE_STEP)],
    "05-offer-auto-off": [("CPW-05-ACCEPT", key("Accept"), ACCEPT_STEP_OFF), ("CPW-05-SNOOZE", key("Snooze"), SNOOZE_STEP)],
    "06-offer-shared-busy": [("CPW-04-ACCEPT", key("Accept now"), ACCEPT_STEP), ("CPW-04-SNOOZE", key("Snooze"), SNOOZE_STEP)],
    "07-offer-no-snoozes": [("CPW-07-ACCEPT", key("Accept now"), ACCEPT_STEP), ("CPW-07-LEAVE", key("Leave"), LEAVE_STEP)],
    "08-offer-snoozes-unknown": [("CPW-08-ACCEPT", key("Accept now"), ACCEPT_STEP), ("CPW-08-SECOND", key("Snooze"), SNOOZE_STEP)],
    "09-offer-no-level": [("CPW-04-ACCEPT", key("Accept now"), ACCEPT_STEP), ("CPW-04-SNOOZE", key("Snooze"), SNOOZE_STEP)],
    "10-offer-excluded": [("CPW-10-SNOOZE", key("Snooze"), SNOOZE_STEP)],
    "18-offer-time-up": [("CPW-18-OPEN", key("Open app"), OPEN_CP), ("CPW-18-LEAVE", key("Leave"), LEAVE_STEP)],
    "19-snoozed": [("CPW-19-REJOIN", key("Rejoin"), REJOIN_STEP), ("CPW-19-LEAVE", key("Leave"), LEAVE_STEP)],
    "20-on-hold": [("CPW-20-OPEN", key("Open app"), OPEN_CP), ("CPW-20-SNOOZE", key("Snooze"), SNOOZE_STEP)],
    "21-not-charging": [("CPW-21-KEEP", key("Keep charging"), expect("sends", command="still")),
                        ("CPW-21-DONE", key("I'm done"), DONE_STEP)],
    "22-unplugged": [("CPW-22-KEEP", key("Keep charging"), expect("sends", command="still")),
                     ("CPW-22-DONE", key("I'm done"), DONE_STEP)],
    "23-charging": [("CPW-23-STOP", key("Stop"), STOP_STEP)],
    "24-charging-slowed": [("CPW-23-STOP", key("Stop"), STOP_STEP)],
    "25-charging-no-numbers": [("CPW-23-STOP", key("Stop"), STOP_STEP)],
    "26-charging-numbers-unavailable": [("CPW-23-STOP", key("Stop"), STOP_STEP)],
    "27-complete": [("CPW-27-OPEN", key("Open app"), OPEN_CP)],
    "28-overdue": [("CPW-28-OPEN", key("Open app"), OPEN_CP)],
}
# The step stages (11-17 and the in-line Leave ask), reached on the stub-driven card by their taps.
ANSWER = lambda first, then: flow(TAP(first), WAIT(1.6), TAP(then))
CP_FLOWS = {
    "04-offer": [
        ("CPW-11-ACCEPT", ANSWER("Accept now", "Accept now"), expect("sends", command="accept")),
        ("CPW-11-NOTYET", ANSWER("Accept now", "Not yet"), expect("closes")),
        ("CPW-11-EARLY", flow(TAP("Accept now"), WAIT(0.3), TAP("Accept now")), expect("early")),
        ("CPW-12-ACCEPT", flow(TAP("Accept now"), WAIT(0.3), TAP("Accept now"), WAIT(1.6), TAP("Accept now")),
         expect("sends", command="accept")),
        ("CPW-12-NOTYET", flow(TAP("Accept now"), WAIT(0.3), TAP("Accept now"), WAIT(1.0), TAP("Not yet")), expect("closes")),
        ("CPW-13-WORKING", flow(TAP("Accept now"), WAIT(1.6), TAP("Accept now"), WAIT(0.8), {"tapText": "…$"}), expect("noop")),
        ("CPW-16-NOTYET", ANSWER("Snooze", "Not yet"), expect("closes")),
        ("CPW-16-10", ANSWER("Snooze", "10 min"), expect("sends", command="snooze", minutes=10)),
        ("CPW-16-30", ANSWER("Snooze", "30 min"), expect("sends", command="snooze", minutes=30)),
        ("CPW-16-60", ANSWER("Snooze", "60 min"), expect("sends", command="snooze", minutes=60)),
    ],
    "07-offer-no-snoozes": [
        ("CPW-17-NOTYET", ANSWER("Leave", "Not yet"), expect("closes")),
        ("CPW-17-LEAVE", ANSWER("Leave", "Leave"), expect("sends", command="leave")),
    ],
    "02-in-line": [
        ("CPW-02A-NOTYET", ANSWER("Leave", "Not yet"), expect("closes")),
        ("CPW-02A-LEAVE", ANSWER("Leave", "Leave"), expect("sends", command="leave")),
    ],
    "23-charging": [("CPW-23-STOPANS", ANSWER("Stop", "Stop"), expect("sends", command="stop"))],
    "19-snoozed": [("CPW-X-REJOIN-STEP", ANSWER("Rejoin", "Rejoin"), expect("sends", command="unsnooze"))],
}
# Failed and unanswered answers: the stub's command modes.
CP_FAIL_FLOWS = {
    "fail": [("CPW-14-RETRY", flow(TAP("Accept now"), WAIT(1.6), TAP("Accept now"), WAIT(9), TAP("Accept now")),
              expect("sends", command="accept", count=2)),
             ("CPW-14-NOTYET", flow(TAP("Accept now"), WAIT(1.6), TAP("Accept now"), WAIT(9), TAP("Not yet")), expect("closes"))],
    "hang": [("CPW-15-RETRY", flow(TAP("Accept now"), WAIT(1.6), TAP("Accept now"), WAIT(30), TAP("Accept now")),
              expect("sends", command="accept", count=2)),
             ("CPW-15-NOTYET", flow(TAP("Accept now"), WAIT(1.6), TAP("Accept now"), WAIT(30), TAP("Not yet")), expect("closes"))],
}

# --- the Beacon card's states (section 2), on the stub (exported B-* stages and brain probes) ------
BEACON_RULES = [
    {"match": "^Check again$", "type": "button", "row": "CPB-ALL-REFRESH", "expect": expect("reads")},
    {"type": "text", "row": "CPB-ALL-TEXT", "expect": expect("noop")},
    {"blank": True, "row": "CPB-ALL-BLANK", "expect": expect("noop")},
    {"edge": True, "row": "CPB-ALL-EDGE", "expect": expect("noop")},
]
BEACON = {
    "B-idle": [("CPB-IDLE-JOIN", key("Join"), step("Join the waitlist?", "Cancel", "Auto-run", "Join")),
               ("CPB-IDLE-JOINAUTO", key("Join + Auto"), step("Start auto-run?", "Cancel", "Join & start auto")),
               ("CPB-JOINSTEP-CANCEL", ANSWER("Join", "Cancel"), expect("closes")),
               ("CPB-JOINSTEP-JOIN", ANSWER("Join", "Join"), expect("sends", command="join")),
               ("CPB-JOINSTEP-AUTORUN", ANSWER("Join", "Auto-run"), expect("sends", command="joinAuto")),
               ("CPB-AUTOSTEP-CANCEL", ANSWER("Join + Auto", "Cancel"), expect("closes")),
               ("CPB-AUTOSTEP-GO", ANSWER("Join + Auto", "Join & start auto"), expect("sends", command="joinAuto")),
               ("CPB-STEP-TEXT", flow(TAP("Join"), WAIT(1.0), {"tapText": "^Join the waitlist\\?$"}), expect("noop"))],
    "B-signed-out": [("CPB-SIGNEDOUT", key("Open Hearth Brain"), expect("opensUrl", url="hearth://brain-page"))],
    "B-setup": [("CPB-SETUP", key("Open Hearth Brain"), expect("opensUrl", url="hearth://brain-page"))],
}
BEACON_PROBES = {  # brain answers the phone turns into notice cards (CpBrainNotice)
    403: [("CPB-NOTALLOWED", key("Open"), OPEN_CP)],
    401: [("CPB-HASIGNIN", key("Open Hearth"), expect("opensApp", screen="sign-in"))],
}

# --- the Live Activity (section 3) and the island (section 4), on the stub (the app starts it) ----
LA_RULES = [
    {"match": "^" + SITE, "type": "text", "row": "LA-ALL-TEXT", "expect": expect("noop")},
    {"match": "…$", "type": "text", "row": "LA-ALL-WORKING", "expect": expect("noop")},
    {"type": "text", "row": "LA-ALL-TEXT", "expect": expect("noop")},
    {"blank": True, "row": "LA-ALL-BLANK", "expect": expect("noop")},
    {"edge": True, "row": "LA-ALL-EDGE", "expect": expect("noop")},
]
LA_KEYS = {
    "02-in-line": [("LA-01-LEAVE", key("Leave"), LEAVE_STEP),
                   ("LA-02A-LEAVE", ANSWER("Leave", "Leave"), expect("sends", command="leave")),
                   ("LA-02A-NOTYET", ANSWER("Leave", "Not yet"), expect("closes"))],
    "04-offer": [("LA-04-ACCEPT", key("Accept now"), ACCEPT_STEP),
                 ("LA-04-SNOOZE", key("Snooze"), SNOOZE_STEP),
                 ("LA-11-ACCEPT", ANSWER("Accept now", "Accept now"), expect("sends", command="accept")),
                 ("LA-11-NOTYET", ANSWER("Accept now", "Not yet"), expect("closes")),
                 ("LA-11-EARLY", flow(TAP("Accept now"), WAIT(0.3), TAP("Accept now")), expect("early")),
                 ("LA-16-10", ANSWER("Snooze", "10 min"), expect("sends", command="snooze", minutes=10)),
                 ("LA-16-30", ANSWER("Snooze", "30 min"), expect("sends", command="snooze", minutes=30)),
                 ("LA-16-60", ANSWER("Snooze", "60 min"), expect("sends", command="snooze", minutes=60)),
                 ("LA-12-ACCEPT", flow(TAP("Accept now"), WAIT(0.3), TAP("Accept now"), WAIT(1.6), TAP("Accept now")),
                  expect("sends", command="accept")),
                 ("LA-12-NOTYET", flow(TAP("Accept now"), WAIT(0.3), TAP("Accept now"), WAIT(1.0), TAP("Not yet")), expect("closes")),
                 ("LA-16-NOTYET", ANSWER("Snooze", "Not yet"), expect("closes"))],
    "07-offer-no-snoozes": [("LA-07-LEAVE", key("Leave"), LEAVE_STEP),
                            ("LA-17-LEAVE", ANSWER("Leave", "Leave"), expect("sends", command="leave")),
                            ("LA-17-NOTYET", ANSWER("Leave", "Not yet"), expect("closes"))],
    "08-offer-snoozes-unknown": [("LA-08-SECOND", key("Snooze"), SNOOZE_STEP)],
    "10-offer-excluded": [("LA-10-SNOOZE", key("Snooze"), SNOOZE_STEP)],
    "18-offer-time-up": [("LA-18-OPEN", key("Open app"), OPEN_CP), ("LA-18-LEAVE", key("Leave"), LEAVE_STEP)],
    "19-snoozed": [("LA-19-REJOIN", key("Rejoin"), REJOIN_STEP),
                   ("LA-19-LEAVE", key("Leave"), LEAVE_STEP)],
    "20-on-hold": [("LA-20-OPEN", key("Open app"), OPEN_CP), ("LA-20-SNOOZE", key("Snooze"), SNOOZE_STEP)],
    "21-not-charging": [("LA-21-KEEP", key("Keep charging"), expect("sends", command="still")),
                        ("LA-21-DONE", key("I'm done"), DONE_STEP)],
    "23-charging": [("LA-23-STOP", key("Stop"), STOP_STEP)],
    "27-complete": [("LA-27-OPEN", key("Open app"), OPEN_CP)],
}
LA_FAIL = {
    "fail": [("LA-14-RETRY", flow(TAP("Accept now"), WAIT(1.6), TAP("Accept now"), WAIT(9), TAP("Accept now")),
              expect("sends", command="accept", count=2)),
             ("LA-14-NOTYET", flow(TAP("Accept now"), WAIT(1.6), TAP("Accept now"), WAIT(9), TAP("Not yet")), expect("closes"))],
    "hang": [("LA-15-RETRY", flow(TAP("Accept now"), WAIT(1.6), TAP("Accept now"), WAIT(30), TAP("Accept now")),
              expect("sends", command="accept", count=2)),
             ("LA-15-NOTYET", flow(TAP("Accept now"), WAIT(1.6), TAP("Accept now"), WAIT(30), TAP("Not yet")), expect("closes"))],
}
# The Lock Screen card's key row per stage, in order (the one key rule, cpCardCommands): the engine
# taps by position because the Lock Screen exposes no labels (probe P2).
LA_STAGE_KEYS = {
    "02-in-line": ["Leave"], "04-offer": ["Accept now", "Snooze"], "07-offer-no-snoozes": ["Accept now", "Leave"],
    "08-offer-snoozes-unknown": ["Accept now", "Leave"], "10-offer-excluded": ["Snooze"],
    "18-offer-time-up": ["Open app", "Leave"], "19-snoozed": ["Rejoin", "Leave"], "20-on-hold": ["Open app", "Snooze"],
    "21-not-charging": ["Keep charging", "I'm done"], "23-charging": ["Stop"], "27-complete": ["Open app"],
}
ISLAND_RULES = [
    {"type": "text", "row": "DI-X-ALL-TEXT", "expect": expect("noop")},
    {"blank": True, "row": "DI-X-ALL-BLANK", "expect": expect("noop")},
    {"edge": True, "row": "DI-X-EDGE", "expect": expect("noop")},
]
ISLAND = {  # expanded: the stages whose island differs (keys or none)
    "02-in-line": [("DI-X-INLINE", {"kind": "point", "x": 0.5, "y": 0.6}, expect("noop"))],
    "04-offer": [("DI-X-KEYS", key("Accept now"), ACCEPT_STEP)],
    "19-snoozed": [("DI-X-KEYS", key("Rejoin"), REJOIN_STEP)],
    "23-charging": [("DI-X-CHARGING", {"kind": "point", "x": 0.5, "y": 0.6}, expect("noop"))],
}

# --- the other widgets (section 6), on the stub's demo house --------------------------------------
# gallery title -> (surface, placement page index for its size, marker text, rules for discovered buttons)
WIDGETS = {
    "Home Alarm": {"family": "medium", "marker": "Front door", "rules": [
        {"match": "^Arm home$", "row": "W-ALARM-ARM", "expect": expect("sends", service="alarm_control_panel.alarm_arm_home")},
        {"match": "^Arm away$", "row": "W-ALARM-ARM", "expect": expect("sends", service="alarm_control_panel.alarm_arm_away")},
        {"match": "^Disarm$", "row": "W-ALARM-DISARM", "expect": expect("sends", service="alarm_control_panel.alarm_disarm")},
        {"match": "^Lock$", "row": "W-LOCK-LOCK", "expect": expect("sends", service="lock.lock")},
        {"match": "^Unlock$", "row": "W-LOCK-UNLOCK", "expect": expect("sends", service="lock.unlock")},
        {"match": "^Open$", "row": "W-GARAGE-OPEN", "expect": expect("sends", service="cover.open_cover")},
        {"match": "^Close$", "row": "W-GARAGE-CLOSE", "expect": expect("sends", service="cover.close_cover")},
        {"match": "^Check again$", "row": "W-ALL-REFRESH", "expect": expect("reads")},
        {"type": "text", "row": "W-ALL-BLANK", "expect": expect("noop")},
        {"blank": True, "row": "W-ALL-BLANK", "expect": expect("noop")},
        {"edge": True, "row": "W-ALL-EDGE", "expect": expect("noop")}]},
    "Thermostat": {"family": "medium", "marker": "Hallway", "rules": [
        {"match": "(?i)(lower|down|−|-)", "type": "button", "row": "W-THERMO-STEP", "expect": expect("sends", service="climate.set_temperature", wait=3)},
        {"match": "(?i)(raise|up|\\+)", "type": "button", "row": "W-THERMO-STEP", "expect": expect("sends", service="climate.set_temperature", wait=3)},
        {"match": "(?i)^(mode|fan)", "type": "button", "row": "W-THERMO-PICK", "expect": expect("step", changedOnly=True)},
        {"match": "(?i)^resume", "type": "button", "row": "W-THERMO-RESUME", "expect": expect("sends", service="button.press")},
        {"match": "^Check again$", "row": "W-ALL-REFRESH", "expect": expect("reads")},
        {"type": "text", "row": "W-THERMO-BLANK", "expect": expect("noop")},
        {"blank": True, "row": "W-THERMO-BLANK", "expect": expect("noop")},
        {"edge": True, "row": "W-ALL-EDGE", "expect": expect("noop")}]},
    "Thermostat#small": {"family": "small", "gallery": "Thermostat", "marker": "Hallway", "rules": [
        {"match": "(?i)(lower|down|−|-)", "type": "button", "row": "W-THERMO-STEP", "expect": expect("sends", service="climate.set_temperature", wait=3)},
        {"match": "(?i)(raise|up|\\+)", "type": "button", "row": "W-THERMO-STEP", "expect": expect("sends", service="climate.set_temperature", wait=3)},
        {"match": "(?i)^(heat|cool|off)$", "type": "button", "row": "W-THERMO-MODEKEY", "expect": expect("sends", service="climate.set_hvac_mode")},
        {"type": "text", "row": "W-THERMO-BLANK", "expect": expect("noop")},
        {"blank": True, "row": "W-THERMO-BLANK", "expect": expect("noop")},
        {"edge": True, "row": "W-ALL-EDGE", "expect": expect("noop")}]},
    "Lights": {"family": "medium", "marker": "Kitchen", "rules": [
        {"match": "^Lights", "row": "W-LIGHTS-TITLE", "expect": expect("opensApp", screen="allLights")},
        {"match": "(?i)(previous|next|page|▲|▼)", "type": "button", "row": "W-LIGHTS-PAGE", "expect": expect("noop")},
        {"match": "^Check again$", "row": "W-ALL-REFRESH", "expect": expect("reads")},
        {"type": "button", "row": "W-LIGHTS-TILE", "expect": expect("sends", service="light.")},
        {"type": "text", "row": "W-ALL-BLANK", "expect": expect("noop")},
        {"blank": True, "row": "W-ALL-BLANK", "expect": expect("noop")},
        {"edge": True, "row": "W-ALL-EDGE", "expect": expect("noop")}]},
    "Favourites": {"family": "medium", "marker": "Coffee", "rules": [
        {"match": "more$", "row": "W-ALL-MORE", "expect": expect("noop")},
        {"match": "^Check again$", "row": "W-ALL-REFRESH", "expect": expect("reads")},
        {"type": "button", "row": "W-FAV-TILE", "expect": expect("sends", service=".turn_")},
        {"type": "text", "row": "W-ALL-BLANK", "expect": expect("noop")},
        {"blank": True, "row": "W-ALL-BLANK", "expect": expect("noop")},
        {"edge": True, "row": "W-ALL-EDGE", "expect": expect("noop")}]},
    "Quick": {"family": "medium", "marker": "Movie", "rules": [
        {"match": "more$", "row": "W-ALL-MORE", "expect": expect("noop")},
        {"match": "^Check again$", "row": "W-ALL-REFRESH", "expect": expect("reads")},
        {"type": "button", "row": "W-QUICK-TILE", "expect": expect("sends", service="script.turn_on")},
        {"type": "text", "row": "W-ALL-BLANK", "expect": expect("noop")},
        {"blank": True, "row": "W-ALL-BLANK", "expect": expect("noop")},
        {"edge": True, "row": "W-ALL-EDGE", "expect": expect("noop")}]},
    "Car": {"family": "medium", "marker": None, "rules": [
        {"match": "Tesla", "row": "W-CAR-TESLA", "expect": expect("opensUrl", url="tesla://")},
        {"match": "^Check again$", "row": "W-ALL-REFRESH", "expect": expect("reads")},
        {"type": "text", "row": "W-CAR-BLANK", "expect": expect("noop")},
        {"blank": True, "row": "W-CAR-BLANK", "expect": expect("noop")},
        {"edge": True, "row": "W-ALL-EDGE", "expect": expect("noop")}]},
    "Activity": {"family": "medium", "marker": None, "rules": [
        {"match": "^Check again$", "row": "W-ALL-REFRESH", "expect": expect("reads")},
        {"type": "text", "row": "W-ACTIVITY-ROWS", "expect": expect("noop")},
        {"blank": True, "row": "W-ALL-BLANK", "expect": expect("noop")},
        {"edge": True, "row": "W-ALL-EDGE", "expect": expect("noop")}]},
    "Batteries": {"family": "medium", "marker": None, "rules": [
        {"match": "^Check again$", "row": "W-ALL-REFRESH", "expect": expect("reads")},
        {"type": "text", "row": "W-BATTERY-ROWS", "expect": expect("noop")},
        {"blank": True, "row": "W-ALL-BLANK", "expect": expect("noop")},
        {"edge": True, "row": "W-ALL-EDGE", "expect": expect("noop")}]},
}

# Explicit widget cases: affordances that must exist (absent = the row fails), and double taps.
WIDGET_CASES = {
    "Car": [("W-CAR-TITLE", key("Readings ›"), expect("opensApp", screen="car"))],
    "Thermostat": [("W-THERMO-TITLE", key("Readings ›"), expect("opensApp", screen="thermostat"))],
    "Lights": [("W-LIGHTS-TILE-PENDING", flow(TAP("Kitchen"), WAIT(0.4), TAP("Kitchen")),
                expect("sends", service="light.", count=1, exact=True))],
}
# Home Assistant signed out (the stub answers 401): the setup keys, and rails that promise a tap.
SETUP_RULES = [
    {"match": "^Sign in", "type": "button", "row": "W-ALL-SETUP", "expect": expect("opensApp", screen="reconnect")},
    {"match": "^(Connect|Open Settings|Choose)", "type": "button", "row": "W-ALL-SETUP", "expect": expect("opensApp", screen="homeAssistantPage")},
    {"match": "(?i)tap to", "type": "text", "row": "W-ALL-TAPTO", "expect": expect("noop")},
    {"match": "^Check again$", "row": "W-ALL-REFRESH", "expect": expect("reads")},
    {"type": "text", "row": "W-ALL-BLANK", "expect": expect("noop")},
    {"blank": True, "row": "W-ALL-BLANK", "expect": expect("noop")},
]
WIDGETS_SIGNED_OUT = {"Home Alarm": {"marker": "Home Alarm", "rules": SETUP_RULES},
                      "Lights": {"marker": "Lights", "rules": SETUP_RULES}}

# --- deep links (section 7): the system opens the URL; the landing is asserted ---------------------
DEEP = [
    ("DL-LIGHTS", "hearth://lights", expect("opensApp", screen="allLights")),
    ("DL-DETAILS", "hearth://chargepoint-details", expect("opensApp", screen="chargePointDetails", absentText="isn't set up on this iPhone")),
    ("DL-EXCLUDED", "hearth://chargepoint-excluded", expect("opensApp", screen="chargePointPage")),
    ("DL-HOME", "hearth://home", expect("opensApp", screen="home")),
    ("DL-THERMO", "hearth://thermostat-readings/unavailable", expect("opensApp", screen="thermostat", absentText="Live tab")),
    ("DL-CAR", "hearth://car-readings/unavailable", expect("opensApp", screen="car")),
    ("DL-BRAIN", "hearth://brain-page", expect("opensUrl", url="https://127.0.0.1")),
]

# --- the app (section 8): taps from Home on the stub's demo house ---------------------------------
APP = [
    ("APP-HOME-CONN", flow({"appTap": "Home Assistant"}), expect("opensApp", screen="homeAssistantPage")),
    ("APP-HOME-ADD", flow({"appTapId": "plus"}), expect("opensApp", screen="addWidgetGallery")),
    ("APP-HOME-LOOK", flow({"appTap": "Card style"}), expect("opensApp", screen="cardStylePage")),
    ("APP-HOME-EVERYDAY", flow({"appTap": "Goodnight"}), expect("opensApp", screen="goodnight")),
    ("APP-THERMO-SETTINGS", flow({"url": "hearth://thermostat-readings/unavailable"}, {"appTap": "Open Settings"}),
     expect("opensApp", screen="widgetPage")),
]

# Rows not run as Simulator cases, each with why; the record counts them as not passed unless the
# reason is an approved substitute (`substitute: True`) or N/A.
NOT_AUTOMATED = {
    "DL-CPOPEN": ("decided by probe P7 and the Open app key rows (CPW-*-OPEN, LA-*-OPEN): a system open of chargepoint:// never reaches Hearth", True),
    "CPW-ALL-DOT": ("covered by CPW-ALL-REFRESH on 04-offer-check-failed (the dot overlays the ↻ button)", True),
    "CPW-X-OFFERNODEADLINE-CHECK": ("GAP: needs a catalog stage (offer with no deadline)", False),
    "CPW-X-OFFERNODEADLINE-LEAVE": ("GAP: needs a catalog stage (offer with no deadline)", False),
    "CPW-X-SNOOZENOW": ("GAP: needs a catalog stage (Auto's snooze failed)", False),
    "CPW-X-LAPSED-SIGNIN": ("GAP: needs a catalog stage (sign-in lapsed)", False),
    "CPW-X-LAPSED-OPEN": ("GAP: needs a catalog stage (sign-in lapsed)", False),
    "CPW-X-CANSTOPFALSE": ("GAP: needs a catalog stage (canStop false)", False),
    "CPW-X-HOLDUP-OPEN": ("GAP: needs a catalog stage (hold time ran out)", False),
    "CPW-X-HOLDUP-LEAVE": ("GAP: needs a catalog stage (hold time ran out)", False),
    "CPW-X-SNOOZEUP-OPEN": ("GAP: needs a catalog stage (snooze ended)", False),
    "CPW-X-SNOOZEUP-LEAVE": ("GAP: needs a catalog stage (snooze ended)", False),
    "CPW-X-PROMPTUP-OPEN": ("GAP: needs a catalog stage (prompt past its deadline)", False),
    "CPW-X-LATEDONE": ("GAP: needs a timed stage crossing its deadline mid-test", False),
    "CPW-X-STOP-STEP": ("covered by CPW-23-STOPANS (the same Stop step)", True),
    "CPW-X-STALE-KEYS": ("GAP: needs the stub's unreachable-after-a-card mode", False),
    "CPW-X-PENDING-LEAVE": ("GAP: needs a catalog stage (in line, pending)", False),
    "CPB-PLACEHOLDER": ("WidgetKit draws the placeholder only at install, before the first entry: not reachable on demand", False),
    "CPB-SOON-JOIN": ("GAP: needs a Beacon stage (waitlist opens later)", False),
    "CPB-PAUSED-PILL": ("GAP: needs a Beacon stage (Auto paused)", False),
    "CPB-RUN-PILL": ("GAP: needs a Beacon stage (Auto on, Beacon card)", False),
    "CPB-IDLE-PILL": ("GAP: the Auto pill has no accessibility label to target yet (\"Auto off. Join and start Auto\" is set; verify in run)", False),
    "CPB-IDLE-OPEN": ("GAP: needs a Beacon stage with showOpen", False),
    "CPB-STEP-LOADING": ("GAP: needs the stub's slow-command mode on the Join step", False),
    "CPB-STEP-FAILED": ("GAP: needs the stub's failing-command mode on the Join step", False),
    "CPB-ZERO-STEP": ("GAP: needs a Beacon stage (every charger excluded)", False),
    "CPB-SIGNEDOUT-PHONE": ("phone-mode ChargePoint is refused on the Simulator and in Debug (CpSignInView)", False),
    "CPB-SIGNEDOUT-PILL": ("GAP: needs the pill's sign-in route on the signed-out Beacon stage", False),
    "CPB-ZERO": ("GAP: needs a Beacon stage (every charger excluded)", False),
    "CPB-NOTLINKED": ("GAP: needs the stub's 409 not-bound mode", False),
    "CPB-UNREACH": ("GAP: needs the stub's 503 with no prior card", False),
    "CPB-UPDATE": ("GAP: needs the stub's brain-too-old (501) mode", False),
    "CPB-WAITING": ("GAP: needs the stub's not-read-yet snapshot", False),
    "CPB-CHECKING": ("GAP: the home-check card shows only while Settings checks", False),
    "LA-02A-NOTYET": ("covered by LA-11-NOTYET and LA-16-NOTYET (the same cancel intent)", True),
}
# The rest of the Live Activity / island / widget / app rows not listed above or as cases are
# filled in below by `remaining()`.


def cases():
    out, groups = [], []

    def add_group(gid, method, surface, seed, items, rules=None, extra=None):
        g = {"id": gid, "method": method, "surface": surface, "seed": seed,
             "cases": [{"row": r, "target": t, "expect": e} for r, t, e in items]}
        if rules:
            g["discover"] = {"rules": rules}
        if extra:
            g.update(extra)
        groups.append(g)

    # ChargePoint widget: one group per stage; two stages per test method (each seed is a launch).
    stages = sorted(set(CP_KEYS) | set(CP_FLOWS))
    for i, sid in enumerate(stages):
        items = CP_KEYS.get(sid, []) + CP_FLOWS.get(sid, [])
        add_group(f"cpw:{sid}", f"testCpWidget{i // 2:02d}", "cp-widget", {"stage": sid}, items, CARD_RULES)
    for mode, items in CP_FAIL_FLOWS.items():
        add_group(f"cpw:04-offer:{mode}", f"testCpWidgetFail{mode.title()}", "cp-widget",
                  {"stage": "04-offer", "commandMode": mode}, items)
    for i, (sid, items) in enumerate(BEACON.items()):
        add_group(f"cpb:{sid}", f"testCpBeacon{i:02d}", "cp-widget", {"stage": sid}, items, BEACON_RULES)
    for code, items in BEACON_PROBES.items():
        add_group(f"cpb:probe-{code}", f"testCpBeaconProbe{code}", "cp-widget", {"stage": "B-idle", "probe": code},
                  items, BEACON_RULES)
    for i, (sid, items) in enumerate(LA_KEYS.items()):
        add_group(f"la:{sid}", f"testLiveActivity{i:02d}", "cp-lock", {"stage": sid, "keys": LA_STAGE_KEYS[sid]}, items,
                  LA_RULES)   # the Lock Screen engine taps these rows at fixed card points (no labels there)
    for mode, items in LA_FAIL.items():
        add_group(f"la:04-offer:{mode}", f"testLiveActivityFail{mode.title()}", "cp-lock",
                  {"stage": "04-offer", "commandMode": mode, "keys": LA_STAGE_KEYS["04-offer"]}, items)
    for i, (sid, items) in enumerate(ISLAND.items()):
        add_group(f"di:{sid}", f"testIsland{i:02d}", "cp-island", {"stage": sid}, items, ISLAND_RULES)
        add_group(f"dc:{sid}", f"testIsland{i:02d}", "cp-compact", {"stage": sid},
                  [("DI-C-TAP", {"kind": "point", "x": 0.5, "y": 0.5}, expect("exception", screen="chargePointDetails")),
                   ("DI-C-LONGPRESS", {"kind": "longpress"}, expect("noop"))])
    for i, (title, spec) in enumerate(WIDGETS.items()):
        add_group(f"w:{title}", f"testWidget{i:02d}", "widget", {"gallery": spec.get("gallery", title.split("#")[0]),
                  "family": spec["family"], "marker": spec["marker"]}, WIDGET_CASES.get(title, []), spec["rules"])
    for i, (title, spec) in enumerate(WIDGETS_SIGNED_OUT.items()):
        add_group(f"w:{title}:ha-401", f"testWidgetSignedOut{i:02d}", "widget",
                  {"gallery": title, "family": "medium", "marker": spec["marker"], "ha": 401}, [], spec["rules"])
    add_group("dl", "testDeepLinks", "deeplink", {}, [(r, {"kind": "url", "url": u}, e) for r, u, e in DEEP])
    add_group("app", "testApp", "app", {}, [(r, t, e) for r, t, e in APP])
    return groups


def remaining(rows, groups):
    """Every row neither a case, a discovery rule nor in NOT_AUTOMATED: not automated yet, with why."""
    covered = set()
    for g in groups:
        covered |= {c["row"] for c in g["cases"]}
        covered |= {r["row"] for r in g.get("discover", {}).get("rules", [])}
    out = {}
    for r in rows:
        rid = r["id"]
        if rid in covered or (rid in NOT_AUTOMATED and NOT_AUTOMATED[rid][0]):
            continue
        sec = r["section"]
        if sec.startswith("5."):
            why, sub = "the surface is not shipped (N/A until it is; the guard fails the day it appears)", True
        elif rid.startswith("W-DBG"):
            why, sub = "DEBUG-only widget, not in Release", True
        elif rid in ("W-THERMO-LOCKRECT", "W-THERMO-LOCKCIRC"):
            why, sub = "Lock Screen accessory: run by the accessory case when probe P9 can place one; else substitute", False
        elif rid.startswith(("APP-", "N-")):
            why, sub = "an app screen or notification row: needs its flow in APP (not written yet)", False
        elif rid.startswith(("LA-", "DI-")):
            why, sub = "a Live Activity / island row with no stage case yet", False
        else:
            why, sub = "no case yet", False
        out[rid] = {"why": why, "substitute": sub}
    for rid, (why, sub) in NOT_AUTOMATED.items():
        if why:
            out[rid] = {"why": why, "substitute": sub}
    return out


GENERIC_WORDS = {"Not yet", "Cancel"}


def lint_specific(groups):
    """Review item 4: every expectation is specific enough that a mis-wired target fails.
    - step: names its caption or an answer beyond "Not yet" / "Cancel" (or is a pixel-only change
      on a surface with no words, marked changedOnly);
    - sends: names a command or a service; opensApp / exception: a screen; opensUrl: a URL;
    - within one group, two keys may not share one step / sends expectation (a swapped wiring
      would pass both)."""
    out = []
    for g in groups:
        seen = {}
        items = [(c["row"], c["target"], c["expect"]) for c in g["cases"]] + \
                [(r["row"], {"kind": "rule", "match": r.get("match")}, r["expect"]) for r in g.get("discover", {}).get("rules", [])]
        for row, target, e in items:
            o = e.get("outcome")
            if o == "step" and not e.get("changedOnly") and not set(e.get("all", [])) - GENERIC_WORDS:
                out.append(f"GENERIC {g['id']} {row}: a step must name its caption or answers")
            if o == "sends" and not (e.get("command") or e.get("service")):
                out.append(f"GENERIC {g['id']} {row}: sends what?")
            if o in ("opensApp", "exception") and not e.get("screen"):
                out.append(f"GENERIC {g['id']} {row}: opens which screen?")
            if o == "opensUrl" and not e.get("url"):
                out.append(f"GENERIC {g['id']} {row}: opens which URL?")
            if o in ("step", "sends") and target.get("kind") == "key":
                k = json.dumps(e, sort_keys=True)
                if k in seen and seen[k][1] != target.get("label"):
                    out.append(f"SHARED {g['id']}: {row} ({target.get('label')}) and {seen[k][0]} ({seen[k][1]}) share one assertion")
                seen.setdefault(k, (row, target.get("label")))
    return out


def swift_tests(groups):
    methods = []
    for g in groups:
        if g["method"] not in methods:
            methods.append(g["method"])
    funcs = "\n".join(f"    func {m}() throws {{ try run(\"{m}\") }}" for m in methods)
    return f"""// GENERATED by scripts/tap-matrix/cases.py --write: one method per cases.json group set (each
// stays under the Simulator's ~12-launch budget; run.sh reboots the Simulator between methods).
import XCTest

@MainActor
final class TapMatrixTests: XCTestCase {{
    override func setUp() {{
        continueAfterFailure = true
        Render.beginTest()
    }}

    private func run(_ method: String) throws {{
        guard let config = TapMatrix.Config.load() else {{
            throw XCTSkip("Set TAPMATRIX_STUB and TAPMATRIX_CASES (scripts/tap-matrix/run.sh does)")
        }}
        try TapMatrix(config: config).run(method: method)
    }}

    /// The locator rule (review): a locator that matches more than one element is an error.
    func testResolverRefusesAmbiguity() {{
        XCTAssertNil(TapMatrix.resolverSelfTest())
    }}

{funcs}
}}
"""


def main():
    rows = table.parse(os.path.join(DOCS, "intent-table.md"))
    ids = {r["id"] for r in rows}
    groups = cases()
    problems = []
    for g in groups:
        for c in g["cases"]:
            if c["row"] not in ids:
                problems.append(f"case names unknown row {c['row']} ({g['id']})")
        for rule in g.get("discover", {}).get("rules", []):
            if rule["row"] not in ids:
                problems.append(f"rule names unknown row {rule['row']} ({g['id']})")
    for rid in NOT_AUTOMATED:
        if rid not in ids:
            problems.append(f"NOT_AUTOMATED names unknown row {rid}")
    problems += lint_specific(groups)
    doc = {"tableSha256": table.table_sha256(os.path.join(DOCS, "intent-table.md")),
           "groups": groups, "notAutomated": remaining(rows, groups)}
    body = json.dumps(doc, indent=1, ensure_ascii=False, sort_keys=True) + "\n"
    path = os.path.join(DOCS, "cases.json")
    swift_path = os.path.join(HERE, "..", "..", "HearthTapMatrixTests", "TapMatrixTests.swift")
    swift = swift_tests(groups)
    if "--write" in sys.argv:
        open(path, "w", encoding="utf-8").write(body)
        open(swift_path, "w", encoding="utf-8").write(swift)
    elif "--check" in sys.argv:
        if not os.path.exists(path) or open(path, encoding="utf-8").read() != body:
            problems.append("cases.json is stale: run scripts/tap-matrix/cases.py --write")
        if not os.path.exists(swift_path) or open(swift_path, encoding="utf-8").read() != swift:
            problems.append("TapMatrixTests.swift is stale: run scripts/tap-matrix/cases.py --write")
    n_cases = sum(len(g["cases"]) for g in groups)
    print(f"cases: {len(groups)} groups, {n_cases} explicit cases (+ discovery), "
          f"{len(doc['notAutomated'])} rows not automated")
    for p in problems:
        print("FAIL:", p)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
