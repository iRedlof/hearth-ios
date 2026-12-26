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
import json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
DOCS = os.path.join(HERE, "..", "..", "docs", "tap-matrix")
sys.path.insert(0, HERE)
import symptoms
import symptoms_example
import table

SITE = "Harbor Garage"
STEP_ANY = ["Not yet", "Tap Accept now again to confirm", "Tap Accept again to confirm", "Snooze for how long?",
            "Tap Leave again to give up your place", "Tap Rejoin again to go back in line",
            "Tap Stop again to end charging", "Snooze for", "Leave the waitlist?", "Accept", "Stop charging?",
            "Rejoin the line now?"]


# The card's name for a command where the phone sends another word to the brain (CpBrainCommandRequest.action): the stub's log has the sent one.
SENT_AS = {"unsnooze": "rejoin"}


def expect(outcome, **kw):
    if "command" in kw:
        kw["command"] = SENT_AS.get(kw["command"], kw["command"])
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


def MOVED(tile, beside, sides, rounds, ids, waits, **every):
    """A tile that takes no tap, in `rounds` of points in it, between live ones (TapMatrixEngine `judgeMoved`). `waits`: it has just come back and
    takes none for 3 s; then the same tap runs it. `sides`: which of them must be drawn at which side of it. `ids`: each tile's device.
    `everyRound`: a failed round doesn't end the case (the proof on an app with a planted fault)."""
    return {"kind": "moved", "tile": tile, "beside": beside, "sides": sides, "rounds": rounds, "ids": ids, "waits": waits, **every}


def OVERDUE(x, y, own, category, kept, **waiting):
    """An empty part (x, y of the card) tapped twice, the first time once the card's own read is overdue (TapMatrixEngine `overdue`). `own`: that
    read's request; `category`, `kept`: the app's log line for a tap that only drew the kept card; `widget`: a card that keeps its time in memory."""
    return {"kind": "overdue", "x": x, "y": y, "own": own, "said": [category, kept], **waiting}


TAP = lambda label: {"tap": label}
# The same key a second time on a card that asks nothing (all but ChargePoint's): the engine else waits for the question's "Not yet". Never without a
# look at what is new in between (lint_repeats). `drawn`: words the picture right before this tap must show if it is as new as iOS's list.
TAP_AGAIN = lambda label, *drawn: {"tap": label, "again": True, "drawn": list(drawn)}
WAIT = lambda s: {"wait": s}
# A tap on the word of a command under way ("Working…"): nothing happens, the word still drawn. What moves by itself there is
# named per case and left out of the picture: a ring before the word, and the lock's waiting line (its words are checked).
def working(ring, line=()):
    return expect("noop", moving={"ring": ring, "line": list(line)})


# WidgetProgress.line: the step's name, then from 3 s what it waits for (from 10 s with a ticking time after it).
LOCK_LINE = ("Locking front door…", "Waiting for the lock…")
# A second tap inside the step's first second (its double-tap guard), where the step draws its answer: the
# base's second key slot. Blind by necessity (the tree shows the step ~2 s after the tap); judged by the
# step's own "Tap again" and caption, never by the tap landing. Each XCUITest tap costs ~0.5 s of its own,
# so WAIT(0.15) lands it ~0.65 s after the first (rerun C's 0.6 landed 1.12 s after the step opened, past
# the guard, and the app rightly sent it).
EARLY_AT = lambda base_key: {"tapWhere": base_key}
WAIT_DRAWN = lambda word: {"waitDrawn": word}   # the flow goes on only once the card draws it
MARK = {"mark": True}   # what is judged starts here; the steps before it set the state up, and send nothing


def STEP_OPEN(*words):
    """What follows is judged on the open step: these words drawn before the text's tap and still there after it."""
    return {"stepOpen": list(words)}


def SENT(*names):
    """A mark whose set-up steps send these, each once at most; anything else sent before it fails the case."""
    return {"mark": True, "sent": [SENT_AS.get(n, n) for n in names]}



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

# F-110a (glimpse-82, 2026-12-21; its reason corrected 2026-12-24): ChargePoint can't be installed on the Simulator. A widget's or Live
# Activity's Link always opens Hearth first, and Hearth hands it on (5f35aaf7): to ChargePoint's app, or, as here, to its App Store page. The
# case asserts exactly that, once: these links, the first two in either order, another app in front, nothing sent, the card stays. NOT proven: that
# ChargePoint's own app opens; the app in front here is Safari or the App Store page. The key itself is pinned by coverage.py. The rows are approved substitutes with that reason.
OPEN_CP = expect("openAppKey", links=[["chargepoint://", "onOpenURL"], ["chargepoint://", "openFirst"], ["https://apps.apple.com/app/id356866743", "openFirst"]])
# Hearth hands these on too: to the brain's page in Home Assistant (stub: the test home's own address), and to Hearth's TestFlight page.
SIGN_IN = expect("opensUrl", url="hearth://brain-page", links=[["hearth://brain-page", "onOpenURL"], ["stub:/dashboard/brain", "openFirst"]])
UPDATE_HEARTH = expect("opensUrl", url="https://testflight.apple.com/join/z9buRMPv",
                       links=[["hearth://update", "onOpenURL"], ["https://testflight.apple.com/join/z9buRMPv", "openFirst"]])
# The Open-app key rows on the widget, the Live Activity and the island (F-110a), approved together on 2026-12-20.
OPEN_ROWS = ["CPB-IDLE-OPEN", "CPB-NOTALLOWED", "CPB-WAITING", "CPW-18-OPEN", "CPW-20-OPEN", "CPW-27-OPEN", "CPW-28-OPEN",
             "CPW-X-CANSTOPFALSE", "CPW-X-HOLDUP-OPEN", "CPW-X-LAPSED-OPEN", "CPW-X-PROMPTUP-OPEN", "CPW-X-SNOOZEUP-OPEN",
             "LA-18-OPEN", "LA-20-OPEN", "LA-27-OPEN", "LA-X-CANSTOPFALSE", "LA-X-LAPSED-OPEN", "LA-X-PROMPTUP"]
# A row that joins them later brings its own ruling, with its own date: the older approval never covers it.
OPEN_LATER = {
    "LA-23-OPEN": {"by": "glimpse-82", "date": "2026-12-25", "ruling": "F-110a, QA-520: joins the fixed list of the \"Open app\" exception, with the same exact conditions: ChargePoint tried "
                   "once, then its App Store page once, nothing else sent or opened. It proves that Hearth opens the right link, not that ChargePoint's own app opens"},
}

# Every ChargePoint Open-app key speaks this (cpOpenAppKeySpokenLabel), so that is its label.
OPEN = "Open the ChargePoint app"
# stage -> [(row, target, expect)]: the stage's keys (rows 1b), each a key tap on the stub-driven card
CP_KEYS = {
    "01-joined-no-place": [("CPW-01-LEAVE", key("Leave"), LEAVE_STEP)],
    "02-in-line": [("CPW-02-LEAVE", key("Leave"), LEAVE_STEP)],
    "02-in-line-long-levels": [("CPW-02-LEAVE", key("Leave"), LEAVE_STEP)],
    # The in-line card with six levels (the exported stage is its base: the "leave-asks" part of its name is only a caption).
    "02-in-line-6levels-leave-asks": [("CPW-02-LEAVE", key("Leave"), LEAVE_STEP)],
    "03-in-line-auto-off": [("CPW-03-LEAVE", key("Leave"), LEAVE_STEP)],
    "04-offer": [("CPW-04-ACCEPT", key("Accept now"), ACCEPT_STEP), ("CPW-04-SNOOZE", key("Snooze"), SNOOZE_STEP)],
    "04-offer-check-failed": [("CPW-04-ACCEPT", key("Accept now"), ACCEPT_STEP), ("CPW-04-SNOOZE", key("Snooze"), SNOOZE_STEP)],
    "05-offer-auto-off": [("CPW-05-ACCEPT", key("Accept"), ACCEPT_STEP_OFF), ("CPW-05-SNOOZE", key("Snooze"), SNOOZE_STEP)],
    "06-offer-shared-busy": [("CPW-04-ACCEPT", key("Accept now"), ACCEPT_STEP), ("CPW-04-SNOOZE", key("Snooze"), SNOOZE_STEP)],
    "07-offer-no-snoozes": [("CPW-07-ACCEPT", key("Accept now"), ACCEPT_STEP), ("CPW-07-LEAVE", key("Leave"), LEAVE_STEP)],
    "08-offer-snoozes-unknown": [("CPW-08-ACCEPT", key("Accept now"), ACCEPT_STEP), ("CPW-08-SECOND", key("Snooze"), SNOOZE_STEP)],
    "09-offer-no-level": [("CPW-04-ACCEPT", key("Accept now"), ACCEPT_STEP), ("CPW-04-SNOOZE", key("Snooze"), SNOOZE_STEP)],
    "10-offer-excluded": [("CPW-10-SNOOZE", key("Snooze"), SNOOZE_STEP)],
    "18-offer-time-up": [("CPW-18-OPEN", key(OPEN), OPEN_CP), ("CPW-18-LEAVE", key("Leave"), LEAVE_STEP)],
    "19-snoozed": [("CPW-19-REJOIN", key("Rejoin"), REJOIN_STEP), ("CPW-19-LEAVE", key("Leave"), LEAVE_STEP)],
    "20-on-hold": [("CPW-20-OPEN", key(OPEN), OPEN_CP), ("CPW-20-SNOOZE", key("Snooze"), SNOOZE_STEP)],
    "21-not-charging": [("CPW-21-KEEP", key("Keep charging"), expect("sends", command="still")),
                        ("CPW-21-DONE", key("I'm done"), DONE_STEP)],
    "22-unplugged": [("CPW-22-KEEP", key("Keep charging"), expect("sends", command="still")),
                     ("CPW-22-DONE", key("I'm done"), DONE_STEP)],
    "23-charging": [("CPW-23-STOP", key("Stop"), STOP_STEP)],
    "24-charging-slowed": [("CPW-23-STOP", key("Stop"), STOP_STEP)],
    "25-charging-no-numbers": [("CPW-23-STOP", key("Stop"), STOP_STEP)],
    "26-charging-numbers-unavailable": [("CPW-23-STOP", key("Stop"), STOP_STEP)],
    "27-complete": [("CPW-27-OPEN", key(OPEN), OPEN_CP)],
    "28-overdue": [("CPW-28-OPEN", key(OPEN), OPEN_CP)],
    # Tap-matrix stages (the app's -tapMatrixExport, intent table §1c).
    "X-offer-no-deadline": [("CPW-X-OFFERNODEADLINE-CHECK", key("Check again", nth=1), expect("reads")),   # nth 0 is the ↻
                            ("CPW-X-OFFERNODEADLINE-LEAVE", key("Leave"), LEAVE_STEP)],
    # Its second key is the offer's own Accept: same key, command and step as CPW-04-ACCEPT (coordinator, 2026-12-22, ruling b).
    "X-snooze-now": [("CPW-X-SNOOZENOW", key("Snooze now"), SNOOZE_STEP), ("CPW-04-ACCEPT", key("Accept now"), ACCEPT_STEP)],
    "X-lapsed": [("CPW-X-LAPSED-SIGNIN", key("Sign in"), SIGN_IN),
                 ("CPW-X-LAPSED-OPEN", key(OPEN), OPEN_CP)],
    "X-canstop-false": [("CPW-X-CANSTOPFALSE", key(OPEN), OPEN_CP)],
    "X-hold-up": [("CPW-X-HOLDUP-OPEN", key(OPEN), OPEN_CP), ("CPW-X-HOLDUP-LEAVE", key("Leave"), LEAVE_STEP)],
    "X-snooze-up": [("CPW-X-SNOOZEUP-OPEN", key(OPEN), OPEN_CP), ("CPW-X-SNOOZEUP-LEAVE", key("Leave"), LEAVE_STEP)],
    "X-prompt-up": [("CPW-X-PROMPTUP-OPEN", key(OPEN), OPEN_CP)],
    "X-pending": [("CPW-X-PENDING-LEAVE", key("Leave"), LEAVE_STEP)],
}
# The step stages (11-17 and the in-line Leave ask), reached on the stub-driven card by their taps.
ANSWER = lambda first, then: flow(TAP(first), WAIT(1.6), TAP(then))
CP_FLOWS = {
    "04-offer": [
        ("CPW-11-ACCEPT", ANSWER("Accept now", "Accept now"), expect("sends", command="accept")),
        ("CPW-11-NOTYET", ANSWER("Accept now", "Not yet"), expect("closes")),
        ("CPW-11-EARLY", flow(TAP("Accept now"), WAIT(0.15), EARLY_AT("Snooze")), expect("early", all=["Tap again", "Not yet", "Accept now"])),
        ("CPW-12-ACCEPT", flow(TAP("Accept now"), WAIT(0.15), EARLY_AT("Snooze"), WAIT_DRAWN("Tap again"), WAIT(1.5), TAP("Accept now")),
         expect("sends", command="accept")),
        ("CPW-12-NOTYET", flow(TAP("Accept now"), WAIT(0.15), EARLY_AT("Snooze"), WAIT_DRAWN("Tap again"), TAP("Not yet")), expect("closes")),
        ("CPW-16-NOTYET", ANSWER("Snooze", "Not yet"), expect("closes")),
        ("CPW-16-10", ANSWER("Snooze", "10 min"), expect("sends", command="snooze", minutes=10)),
        ("CPW-16-30", ANSWER("Snooze", "30 min"), expect("sends", command="snooze", minutes=30)),
        ("CPW-16-60", ANSWER("Snooze", "60 min"), expect("sends", command="snooze", minutes=60)),
        # The brain stops answering after a good read: the card is kept (stale); its keys act in
        # place or refuse there, never the app.
        ("CPW-X-STALE-KEYS", flow({"stub": {"probe": 503}}, {"tapNth": ["Check again", 0]}, WAIT(5), SENT("checkPlugs"), TAP("Accept now")),
         dict(ACCEPT_STEP, sameStepAs="CPW-04-ACCEPT")),   # the kept card's key still opens its step in place
    ],
    "07-offer-no-snoozes": [
        ("CPW-17-NOTYET", ANSWER("Leave", "Not yet"), expect("closes")),
        ("CPW-17-LEAVE", ANSWER("Leave", "Leave"), expect("sends", command="leave")),
    ],
    "02-in-line": [
        ("CPW-02A-NOTYET", ANSWER("Leave", "Not yet"), expect("closes")),
        ("CPW-02A-LEAVE", ANSWER("Leave", "Leave"), expect("sends", command="leave")),
    ],
    # The table names the six-level stage on both answers (CPW-02A: "+6levels").
    "02-in-line-6levels-leave-asks": [
        ("CPW-02A-NOTYET", ANSWER("Leave", "Not yet"), expect("closes")),
        ("CPW-02A-LEAVE", ANSWER("Leave", "Leave"), expect("sends", command="leave")),
    ],
    # Auto off: the key and its answer both say "Accept".
    "05-offer-auto-off": [
        ("CPW-11-NOTYET", ANSWER("Accept", "Not yet"), expect("closes")),
        ("CPW-11-ACCEPT", ANSWER("Accept", "Accept"), expect("sends", command="accept")),
    ],
    "23-charging": [("CPW-23-STOPANS", ANSWER("Stop", "Stop"), expect("sends", command="stop")),
                    ("CPW-X-STOP-STEP", ANSWER("Stop", "Not yet"), expect("closes"))],
    "19-snoozed": [("CPW-X-REJOIN-STEP", ANSWER("Rejoin", "Rejoin"), expect("sends", command="unsnooze")),
                   ("CPW-X-REJOIN-STEP", ANSWER("Rejoin", "Not yet"), expect("closes"))],
    # "opens in-widget step …, then sends `done`".
    "21-not-charging": [("CPW-21-DONE", ANSWER("I'm done", "I'm done"), expect("sends", command="done")),
                        ("CPW-21-DONE", ANSWER("I'm done", "Not yet"), expect("closes"))],
    # After Auto's failed snooze the snooze is the owner's own: the step's cancel and one answer again.
    "X-snooze-now": [("CPW-16-NOTYET", ANSWER("Snooze now", "Not yet"), expect("closes")),
                     ("CPW-16-10", ANSWER("Snooze now", "10 min"), expect("sends", command="snooze", minutes=10))],
}
# The kept card while the brain doesn't answer (CPW-X-STALE-KEYS): every key a kept card can draw, once each, does what it
# does on the live stage. The set-up is the card's own ↻ against a brain that answers 503 (its plug check is the one send).
KEPT = [{"stub": {"probe": 503}}, {"tapNth": ["Check again", 0]}, WAIT(5), SENT("checkPlugs")]
# What the app says while each command runs, and once it failed: the words of the command that was asked for (from the intent
# table's rows and CpConfirmSending's own list, never from what a screen shows). A command named as another fails (QA-209).
COMMAND_WORDS = {"accept": ("Accepting…", "Couldn't accept"), "snooze": ("Snoozing…", "Couldn't snooze"),
                 "leave": ("Leaving…", "Couldn't leave"), "unsnooze": ("Rejoining…", "Couldn't rejoin"),
                 "stop": ("Stopping…", "Couldn't stop"), "done": ("Finishing…", "Couldn't finish"),
                 "join": ("Joining…", "Couldn't join"), "joinAuto": ("Joining…", "Couldn't join"),   # it joins first
                 "autoOn": ("Enabling Auto…", "Couldn't start Auto"), "autoOff": ("Stopping Auto…", "Couldn't stop Auto")}
RUNS_AS = lambda command: f"^{COMMAND_WORDS[command][0]}$"
FAILED_AS = lambda command, after="": f"^{COMMAND_WORDS[command][1]}{after}$"
STAYS_SAID = {"snooze": "Didn't snooze", "leave": "Didn't leave", "unsnooze": "Didn't rejoin", "stop": "Didn't stop", "done": "Didn't work"}   # what the card says for 5 minutes after it (cpFailedLine)
CARD_FAILED = " · try again"   # what a ChargePoint card adds to it (cpCardFailedCaption)
KEPT_KEY = lambda label, e, nth=None: ("CPW-X-STALE-KEYS", flow(*KEPT, TAP(label) if nth is None else {"tapNth": [label, nth]}), e)
CPW_STALE = {
    "04-offer": [KEPT_KEY("Snooze", SNOOZE_STEP)],   # Accept now: with the stage's own cases
    "05-offer-auto-off": [KEPT_KEY("Accept", ACCEPT_STEP_OFF)],
    "07-offer-no-snoozes": [KEPT_KEY("Leave", LEAVE_STEP)],
    "19-snoozed": [KEPT_KEY("Rejoin", REJOIN_STEP)],
    "20-on-hold": [KEPT_KEY(OPEN, OPEN_CP)],
    "21-not-charging": [KEPT_KEY("Keep charging", expect("sends", command="still")), KEPT_KEY("I'm done", DONE_STEP)],
    "23-charging": [KEPT_KEY("Stop", STOP_STEP)],
    "X-offer-no-deadline": [KEPT_KEY("Check again", expect("reads"), nth=1)],
    "X-lapsed": [KEPT_KEY("Sign in", SIGN_IN)],
    "X-snooze-now": [KEPT_KEY("Snooze now", SNOOZE_STEP)],
}
# Failed, unanswered and slow answers: the stub's command modes.
# A command with no answer is drawn as running until CpBrainCommandFeedback.pendingFor (resultWindow 60 + 5), and only then as
# "No answer yet" (a card draws one or the other, never both). So: still running at 30 s, no answer 3 s past the app's own time,
# and what was sent by then is one `accept` (SENT); what the next tap sends is counted from there.
NO_ANSWER_AFTER = 65
# The brain must have lost the command (stub mode "lost": accepted, no row ever). While it still shows the row running, the app's Try again
# rightly sends nothing (cpConfirmRetryStep; CpConfirmSendingTests.aRunningRowThenTryAgainSendsNothing). Same test method as "hang".
FAIL_METHOD = lambda prefix, mode: prefix + {"lost": "hang"}.get(mode, mode).title()
CPW_UNANSWERED = [WAIT(30), WAIT_DRAWN("Accepting…"), WAIT(NO_ANSWER_AFTER + 3 - 30), WAIT_DRAWN("No answer yet · may still go through")]
CP_FAIL_FLOWS = {
    "fail": [("CPW-14-RETRY", flow(TAP("Accept now"), WAIT(1.6), TAP("Accept now"), WAIT(9), {"waitText": FAILED_AS("accept", CARD_FAILED)}, TAP("Accept now")),
              expect("sends", command="accept", count=2)),
             ("CPW-14-NOTYET", flow(TAP("Accept now"), WAIT(1.6), TAP("Accept now"), WAIT(9), {"waitText": FAILED_AS("accept", CARD_FAILED)}, SENT("accept"), TAP("Not yet")), expect("closes"))],
    "lost": [("CPW-15-RETRY", flow(TAP("Accept now"), WAIT(1.6), TAP("Accept now"), *CPW_UNANSWERED, SENT("accept"), TAP("Accept now")),
              expect("sends", command="accept")),
             ("CPW-15-NOTYET", flow(TAP("Accept now"), WAIT(1.6), TAP("Accept now"), *CPW_UNANSWERED, SENT("accept"), TAP("Not yet")), expect("closes"))],
    "hang": [
             # Last in its method: the command never settles, so its working line stays drawn long enough
             # for the tree (~2 s late) to show it and the tap to land on it (in the ok group it settles in
             # ~2 s, rerun D); the hung record is cleared before the next method (sim_session).
             ("CPW-13-WORKING", flow(TAP("Accept now"), WAIT(1.6), TAP("Accept now"), WAIT(3), SENT("accept"), {"tapText": RUNS_AS("accept")}), working(ring=True))],
}

# The other commands' working word, failure and no answer: the row of the answer each one repeats (same key, command and
# outcome); its working word is CPW-ALL-WORKING's. (stage, the key, its answer, command, minutes, the retry key, the rows)
# After a failed or unanswered Snooze the card offers all three lengths again (CpCardMapping.swift; main, 12-23), so its retry is a length too: every one
# of them has to be drawn, and the one tapped sends its own minutes, once. "Try again" is the Live Activity's.
CPW_COMMANDS = [
    ("04-offer", "Snooze", "10 min", "snooze", 10, "10 min", "CPW-16-10", "CPW-16-NOTYET"),
    ("07-offer-no-snoozes", "Leave", "Leave", "leave", None, "Leave", "CPW-17-LEAVE", "CPW-17-NOTYET"),
    ("19-snoozed", "Rejoin", "Rejoin", "unsnooze", None, "Rejoin", "CPW-X-REJOIN-STEP", "CPW-X-REJOIN-STEP"),
    ("23-charging", "Stop", "Stop", "stop", None, "Stop", "CPW-23-STOPANS", "CPW-X-STOP-STEP"),
    ("21-not-charging", "I'm done", "I'm done", "done", None, "I'm done", "CPW-21-DONE", "CPW-21-DONE"),
]


def command_flows(mode, answer, command, minutes, retry, retry_row, close_row, key_):
    """One command's cases in one of the stub's modes. Every one starts by opening the step and answering it."""
    sent = [TAP(key_), WAIT(1.6), TAP(answer)]
    again = expect("sends", command=command, **({"minutes": minutes} if minutes else {}))
    if mode == "slow":    # it runs SLOW s, then goes through: the word is tapped while it runs
        return [("CPW-ALL-WORKING", flow(*sent, WAIT(3), SENT(command), {"tapText": RUNS_AS(command)}), working(ring=True))]
    if mode == "fail":
        settled = [WAIT(9), {"waitText": FAILED_AS(command, CARD_FAILED)}, SENT(command)]
    else:
        settled = [WAIT(30), {"waitText": RUNS_AS(command)}, WAIT(NO_ANSWER_AFTER + 3 - 30), WAIT_DRAWN("No answer yet · may still go through"), SENT(command)]
    offered = [WAIT_DRAWN(f"{m} min") for m in (10, 30, 60)] if command == "snooze" else []
    # Snooze's other lengths, chosen after it: each its own command, with exactly its minutes, once.
    others = [(f"CPW-16-{m}", flow(*sent, *settled, *offered, TAP(f"{m} min")), expect("sends", command=command, minutes=m)) for m in (30, 60)] if command == "snooze" else []
    return [(retry_row, flow(*sent, *settled, *offered, TAP(retry)), again), (close_row, flow(*sent, *settled, TAP("Not yet")), expect("closes")), *others]


# --- the Beacon card's states (section 2), on the stub (exported B-* stages and brain probes) ------
BEACON_RULES = [
    {"match": "^Check again$", "type": "button", "row": "CPB-ALL-REFRESH", "expect": expect("reads")},
    {"type": "text", "row": "CPB-ALL-TEXT", "expect": expect("noop")},
    {"blank": True, "row": "CPB-ALL-BLANK", "expect": expect("noop")},
    {"edge": True, "row": "CPB-ALL-EDGE", "expect": expect("noop")},
]
JOIN_STEP = step("Join the waitlist?", "Cancel", "Auto-run", "Join")
AUTO_JOIN_STEP = step("Start auto-run?", "Cancel", "Join & start auto")
PILL_JOIN = "Auto off. Join and start Auto"
BEACON = {
    "B-idle": [("CPB-IDLE-JOIN", key("Join"), step("Join the waitlist?", "Cancel", "Auto-run", "Join")),
               ("CPB-IDLE-JOINAUTO", key("Join and start Auto"), step("Start auto-run?", "Cancel", "Join & start auto")),
               ("CPB-JOINSTEP-CANCEL", ANSWER("Join", "Cancel"), expect("closes")),
               ("CPB-JOINSTEP-JOIN", ANSWER("Join", "Join"), expect("sends", command="join")),
               ("CPB-JOINSTEP-AUTORUN", ANSWER("Join", "Auto-run"), expect("sends", command="joinAuto")),
               ("CPB-AUTOSTEP-CANCEL", ANSWER("Join and start Auto", "Cancel"), expect("closes")),
               ("CPB-AUTOSTEP-GO", ANSWER("Join and start Auto", "Join & start auto"), expect("sends", command="joinAuto")),
               # The step closes by itself 10 s after it opened, so each text has an opening of its own.
               *[("CPB-STEP-TEXT", flow(TAP("Join"), STEP_OPEN("Join the waitlist?", "Cancel"), at), expect("noop"))
                 for at in ({"tapText": "^Join the waitlist\\?$"}, {"tapText": "^ChargePoint · "}, {"tapText": "^Join the line"},
                            {"tapPoint": [0.5, 0.013]}, {"tapPoint": [0.5, 0.68]})],   # the orange bar (its 4 pt), the blank over the keys
               ("CPB-IDLE-PILL", key(PILL_JOIN), dict(AUTO_JOIN_STEP, sameStepAs="CPB-IDLE-JOINAUTO")),
               ("CPB-AUTOSTEP-CANCEL", ANSWER(PILL_JOIN, "Cancel"), expect("closes")),
               ("CPB-AUTOSTEP-GO", ANSWER(PILL_JOIN, "Join & start auto"), expect("sends", command="joinAuto"))],
    # Auto on, not in line: Join, Open app and the pill. Open app is drawn only where Auto can't be started by joining, so
    # CPB-IDLE-OPEN is judged here and on B-idle-paused. (There is no B-idle-open group: that stage is B-idle's card in every
    # field, which draws Join + Auto in its place; HearthKit's WidgetPageStatusTests pin the rule.)
    "B-idle-auto": [("CPB-RUN-PILL", key("Auto on. Stop Auto"), step("Stop auto-run?", "Cancel", "Stop auto")),
                    ("CPB-IDLE-JOIN", key("Join"), JOIN_STEP),
                    ("CPB-IDLE-OPEN", key(OPEN), OPEN_CP),
                    ("CPB-AUTOSTEP-CANCEL", ANSWER("Auto on. Stop Auto", "Cancel"), expect("closes")),
                    # One `autoOff`, and the card then says what the brain has: Auto off.
                    ("CPB-AUTOSTEP-GO", ANSWER("Auto on. Stop Auto", "Stop auto"), expect("sends", command="autoOff", then=[PILL_JOIN]))],
    # F-105 Q7 (glimpse-82, 2026-12-20): today's rule exists, so before the line opens Join is the idle
    # Join (the brain and iOS have no opens-later state; coverage.py fails if CpWaitlist gains one, and
    # the row is then re-ruled). B-soon is what the brain sends before the line opens: the idle card.
    "B-soon": [("CPB-SOON-JOIN", key("Join"), dict(JOIN_STEP, sameStepAs="CPB-IDLE-JOIN")),
               ("CPB-IDLE-JOINAUTO", key("Join and start Auto"), AUTO_JOIN_STEP),
               ("CPB-IDLE-PILL", key(PILL_JOIN), dict(AUTO_JOIN_STEP, sameStepAs="CPB-IDLE-JOINAUTO"))],
    "B-idle-paused": [("CPB-PAUSED-PILL", key("Auto off. Resume Auto"), step("Resume auto-run?", "Cancel", "Resume auto")),
                      ("CPB-IDLE-JOIN", key("Join"), JOIN_STEP),
                      ("CPB-IDLE-OPEN", key(OPEN), OPEN_CP),
                      ("CPB-AUTOSTEP-CANCEL", ANSWER("Auto off. Resume Auto", "Cancel"), expect("closes")),
                      ("CPB-AUTOSTEP-GO", ANSWER("Auto off. Resume Auto", "Resume auto"), expect("sends", command="autoOn", then=["Auto on. Stop Auto"]))],
    # Every charger excluded: only what is certain (coordinator, 2026-12-22, ruling c): the first tap opens the step and
    # sends nothing, its Cancel sends nothing. Its yes-answer is NOT tapped: a product question, listed as such.
    "B-zero": [("CPB-ZERO", key("Excluded chargers"), expect("opensApp", screen="chargePointPage")),
               ("CPB-IDLE-JOINAUTO", key("Join and start Auto"), AUTO_JOIN_STEP),
               ("CPB-IDLE-PILL", key(PILL_JOIN), dict(AUTO_JOIN_STEP, sameStepAs="CPB-IDLE-JOINAUTO")),
               ("CPB-AUTOSTEP-CANCEL", ANSWER("Join and start Auto", "Cancel"), expect("closes")),
               ("CPB-AUTOSTEP-CANCEL", ANSWER(PILL_JOIN, "Cancel"), expect("closes"))],
    # QA-105 (#294, #302): each key by its own name. TestFlight's own link needs a TestFlight install; any other build, a Simulator's
    # too, opens Hearth's TestFlight page (UpdateSource.swift).
    "X-update-hearth": [("CPB-UPDATE", key("Update Hearth"), UPDATE_HEARTH)],
    "X-update-brain": [("CPB-UPDATE", key("Open Hearth Brain"), SIGN_IN)],
    "X-waiting": [("CPB-WAITING", key(OPEN), OPEN_CP)],
    "B-signed-out": [("CPB-SIGNEDOUT", key("Open Hearth Brain"), SIGN_IN),
                     ("CPB-SIGNEDOUT-PILL", key("Auto off. Sign in to start Auto"), SIGN_IN)],
    "B-setup": [("CPB-SETUP", key("Open Hearth Brain"), SIGN_IN)],
}
# What the brain's state is once a command went through, where the case looks at the card afterwards (stub "after").
BEACON_AFTER = {"B-idle-auto": {"autoOff": "B-idle"}, "B-idle-paused": {"autoOn": "B-idle-auto"}}
# (stage, the key, its answer, the command, what else the step draws)
BEACON_COMMANDS = [("B-idle", "Join", "Join", "join", ["Cancel", "Auto-run"]),
                   ("B-idle", "Join and start Auto", "Join & start auto", "joinAuto", ["Cancel"]),
                   ("B-idle-auto", "Auto on. Stop Auto", "Stop auto", "autoOff", ["Cancel"]),
                   ("B-idle-paused", "Auto off. Resume Auto", "Resume auto", "autoOn", ["Cancel"])]


def beacon_command_flows(mode, key_, answer, command, others):
    sent = [TAP(key_), WAIT(1.6), TAP(answer)]
    if mode == "slow":    # CPB-STEP-LOADING, "any key": the working one (by its own word) and each other, still drawn and nothing sent
        busy = lambda at: ("CPB-STEP-LOADING", flow(*sent, WAIT(3), SENT(command), at), expect("busy", all=[f"{o}, unavailable" for o in others], keysSame=True))
        said = [("CPB-STEP-STOPWORDS", flow(*sent, WAIT(3), SENT(command), {"tapKey": RUNS_AS("autoOff")}), expect("busy", all=["Stopping Auto…"], keysSame=True))]
        return [busy({"tapKey": RUNS_AS(command)})] + [busy(TAP(f"{o}, unavailable")) for o in others] + (said if command == "autoOff" else [])
    settled = [WAIT(9 if mode == "fail" else NO_ANSWER_AFTER + 3), WAIT_DRAWN("Try again"), SENT(command)]
    if mode == "fail":   # its title names what was asked
        settled.insert(1, {"waitText": FAILED_AS(command)})
    return [("CPB-STEP-FAILED", flow(*sent, *settled, TAP("Try again")), expect("sends", command=command)),
            ("CPB-STEP-FAILED", flow(*sent, *settled, TAP("Cancel")), expect("closes"))] + (
           # QA-209 has cases of its own too: they are the row that names it.
           [("CPB-STEP-STOPWORDS", flow(*sent, *settled, TAP("Cancel")), expect("closes"))]
           if command == "autoOff" and mode == "fail" else [])


# The kept idle card while the brain doesn't answer, by CPW-X-STALE-KEYS (coordinator, 2026-12-22, ruling f).
CPB_STALE = {
    "B-idle": [KEPT_KEY("Join", JOIN_STEP), KEPT_KEY("Join and start Auto", AUTO_JOIN_STEP), KEPT_KEY(PILL_JOIN, AUTO_JOIN_STEP)],
    "B-idle-auto": [KEPT_KEY(OPEN, OPEN_CP), KEPT_KEY("Auto on. Stop Auto", step("Stop auto-run?", "Cancel", "Stop auto"))],
    "B-idle-paused": [KEPT_KEY("Auto off. Resume Auto", step("Resume auto-run?", "Cancel", "Resume auto"))],
}
BEACON_PROBES = {  # brain answers the phone turns into notice cards (CpBrainNotice)
    403: [("CPB-NOTALLOWED", key(OPEN), OPEN_CP)],
    409: [("CPB-NOTLINKED", key("Open Hearth"), expect("opensApp", screen="chargePointPage"))],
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
# On the Lock Screen a key is found by its word alone (OCR), and a step's answer can have the stage key's own word: the
# second tap waits until the step's caption and "Not yet" are drawn (LA-17-LEAVE, 2026-12-22: the step opened 4.1 s after
# the tap, so the second tap at 2.4 s took the stage's key again). A step not drawn in `expectDrawn`'s time fails the case.
# `expectDrawn` itself looks for only 3 s, so a wait always comes before it. WAIT(1.1): the step takes no answer in its first second. The widget's and the island's flows have this in the engine (waitStepOpen).
SEEN = lambda *words: {"expectDrawn": list(words)}
LA_OPENED = lambda key_, step_: [TAP(key_), WAIT(1.6), SEEN(step_["all"][0], "Not yet"), WAIT(1.1)]
LA_ANSWER = lambda key_, step_: flow(*LA_OPENED(key_, step_), TAP(key_))
# An early tap: inside the step's first second, so it can't wait to see it. Its "Tap again" must be drawn before anything else counts.
# The question draws its "Accept now" where the stage drew Snooze.
LA_EARLY = [TAP("Accept now"), WAIT(0.15), EARLY_AT("Snooze")]
# The Lock Screen is read as drawn (OCR), so its key is the drawn word (cpOpenAppKeyLabel), never the spoken OPEN.
LA_OPEN = "Open app"
# Live Activity stages with no time to act by and no start of their own: seeded again, the card is the same one to Hearth, which since QA-182 shows
# there for up to 5 minutes how a command ended, and holds a Leave or Snooze for 65 s after an Accept or its like. So the case that sends comes last,
# and one whose command fails or is lost is alone in its method (between two methods the step's record is cleared: safety_alerts.py).
NO_LIMIT = ("02-in-line", "23-charging", "X-offer-no-deadline")
LA_KEYS = {
    "02-in-line": [("LA-01-LEAVE", key("Leave"), LEAVE_STEP),
                   ("LA-02A-NOTYET", ANSWER("Leave", "Not yet"), expect("closes")),
                   ("LA-02A-LEAVE", LA_ANSWER("Leave", LEAVE_STEP), expect("sends", command="leave"))],
    "04-offer": [("LA-04-ACCEPT", key("Accept now"), ACCEPT_STEP),
                 ("LA-04-SNOOZE", key("Snooze"), SNOOZE_STEP),
                 ("LA-11-ACCEPT", LA_ANSWER("Accept now", ACCEPT_STEP), expect("sends", command="accept")),
                 ("LA-11-NOTYET", ANSWER("Accept now", "Not yet"), expect("closes")),
                 ("LA-11-EARLY", flow(*LA_EARLY), expect("early")),
                 ("LA-16-10", ANSWER("Snooze", "10 min"), expect("sends", command="snooze", minutes=10)),
                 ("LA-16-30", ANSWER("Snooze", "30 min"), expect("sends", command="snooze", minutes=30)),
                 ("LA-16-60", ANSWER("Snooze", "60 min"), expect("sends", command="snooze", minutes=60)),
                 ("LA-12-ACCEPT", flow(*LA_EARLY, WAIT(1.6), SEEN("Tap again", "Not yet"), WAIT(1.1), TAP("Accept now")),
                  expect("sends", command="accept")),
                 ("LA-12-NOTYET", flow(*LA_EARLY, WAIT(1.6), SEEN("Tap again", "Not yet"), TAP("Not yet")), expect("closes")),
                 ("LA-16-NOTYET", ANSWER("Snooze", "Not yet"), expect("closes"))],
    "07-offer-no-snoozes": [("LA-04-ACCEPT", key("Accept now"), ACCEPT_STEP),   # drawn, though the table's row doesn't list 07
                            ("LA-07-LEAVE", key("Leave"), LEAVE_STEP),
                            ("LA-17-LEAVE", LA_ANSWER("Leave", LEAVE_STEP), expect("sends", command="leave")),
                            ("LA-17-NOTYET", ANSWER("Leave", "Not yet"), expect("closes"))],
    # The second key is Snooze (LA-08-SECOND, F-105 Q5, QA-104), so there is no Leave here: LA-07-LEAVE is tapped on 07.
    "08-offer-snoozes-unknown": [("LA-08-SECOND", key("Snooze"), SNOOZE_STEP), ("LA-04-ACCEPT", key("Accept now"), ACCEPT_STEP)],
    "10-offer-excluded": [("LA-10-SNOOZE", key("Snooze"), SNOOZE_STEP)],
    "18-offer-time-up": [("LA-18-OPEN", key(LA_OPEN), OPEN_CP), ("LA-18-LEAVE", key("Leave"), LEAVE_STEP)],
    "19-snoozed": [("LA-19-REJOIN", key("Rejoin"), REJOIN_STEP),
                   ("LA-19-LEAVE", key("Leave"), LEAVE_STEP)],
    "20-on-hold": [("LA-20-OPEN", key(LA_OPEN), OPEN_CP), ("LA-20-SNOOZE", key("Snooze"), SNOOZE_STEP)],
    "21-not-charging": [("LA-21-KEEP", key("Keep charging"), expect("sends", command="still")),
                        ("LA-21-DONE", key("I'm done"), DONE_STEP)],
    "23-charging": [("LA-23-STOP", key("Stop"), STOP_STEP)],
    "27-complete": [("LA-27-OPEN", key(LA_OPEN), OPEN_CP)],
    "X-offer-no-deadline": [("LA-X-OFFERNODEADLINE", key("Check again"), expect("reads")),
                            ("LA-X-OFFERNODEADLINE", key("Leave"), LEAVE_STEP)],
    "X-lapsed": [("LA-X-LAPSED-SIGNIN", key("Sign in"), SIGN_IN),
                 ("LA-X-LAPSED-OPEN", key(LA_OPEN), OPEN_CP)],
    "X-canstop-false": [("LA-X-CANSTOPFALSE", key(LA_OPEN), OPEN_CP)],
    "X-prompt-up": [("LA-X-PROMPTUP", key(LA_OPEN), OPEN_CP)],
}
# The stages the rows above name without a case, and those no row names (coordinator, 2026-12-22, ruling b: judged by the row
# with the same key, command and outcome). Each key, one text and one blank; the other texts and blanks and the edge are NOT
# tapped (ruling e: the edge once per layout, and one key or two are the layouts, on la:02-in-line and la:04-offer).
LA_MORE = {
    "01-joined-no-place": [("LA-01-LEAVE", "Leave", LEAVE_STEP)],
    "02-in-line-long-levels": [("LA-01-LEAVE", "Leave", LEAVE_STEP)],
    "02-in-line-6levels-leave-asks": [("LA-01-LEAVE", "Leave", LEAVE_STEP)],   # the exported stage is its base: six levels, no step
    "03-in-line-auto-off": [("LA-01-LEAVE", "Leave", LEAVE_STEP)],
    "04-offer-check-failed": [("LA-04-ACCEPT", "Accept now", ACCEPT_STEP), ("LA-04-SNOOZE", "Snooze", SNOOZE_STEP)],   # no row names it: 04-offer's keys
    "05-offer-auto-off": [("LA-04-ACCEPT", "Accept", ACCEPT_STEP_OFF), ("LA-04-SNOOZE", "Snooze", SNOOZE_STEP)],
    "06-offer-shared-busy": [("LA-04-ACCEPT", "Accept now", ACCEPT_STEP), ("LA-04-SNOOZE", "Snooze", SNOOZE_STEP)],
    "09-offer-no-level": [("LA-04-ACCEPT", "Accept now", ACCEPT_STEP), ("LA-04-SNOOZE", "Snooze", SNOOZE_STEP)],
    "22-unplugged": [("LA-21-KEEP", "Keep charging", expect("sends", command="still")), ("LA-21-DONE", "I'm done", DONE_STEP)],
    "24-charging-slowed": [("LA-23-STOP", "Stop", STOP_STEP)],
    "25-charging-no-numbers": [("LA-23-STOP", "Stop", STOP_STEP)],
    "26-charging-numbers-unavailable": [("LA-23-STOP", "Stop", STOP_STEP)],
    "28-overdue": [("LA-27-OPEN", LA_OPEN, OPEN_CP)],
    "X-hold-up": [("LA-18-OPEN", LA_OPEN, OPEN_CP), ("LA-18-LEAVE", "Leave", LEAVE_STEP)],     # no row names it: time ran out, as 18
    "X-snooze-up": [("LA-18-OPEN", LA_OPEN, OPEN_CP), ("LA-18-LEAVE", "Leave", LEAVE_STEP)],   # no row names it: time ran out, as 18
    "X-pending": [("LA-01-LEAVE", "Leave", LEAVE_STEP)],   # no row names it: in line, as 01
    # Auto's snooze failed: Snooze comes first and says "now" (CpCardModel: the same `snooze`, so the same liveAsk and step).
    "X-snooze-now": [("LA-X-SNOOZENOW", "Snooze now", SNOOZE_STEP), ("LA-04-ACCEPT", "Accept now", ACCEPT_STEP)],
}
LA_MORE_POINTS = ["body", "top-right"]
# The answers of the steps the rows describe ("opens in-card step …, then sends …"), once per step.
LA_KEYS["05-offer-auto-off"] = [("LA-11-ACCEPT", LA_ANSWER("Accept", ACCEPT_STEP_OFF), expect("sends", command="accept")),
                                ("LA-11-NOTYET", ANSWER("Accept", "Not yet"), expect("closes"))]
LA_KEYS["19-snoozed"] += [("LA-19-REJOIN", LA_ANSWER("Rejoin", REJOIN_STEP), expect("sends", command="unsnooze")),
                          ("LA-19-REJOIN", ANSWER("Rejoin", "Not yet"), expect("closes"))]
LA_KEYS["21-not-charging"] += [("LA-21-DONE", LA_ANSWER("I'm done", DONE_STEP), expect("sends", command="done")),
                               ("LA-21-DONE", ANSWER("I'm done", "Not yet"), expect("closes"))]
LA_KEYS["23-charging"] += [("LA-23-STOP", LA_ANSWER("Stop", STOP_STEP), expect("sends", command="stop")),
                           ("LA-23-STOP", ANSWER("Stop", "Not yet"), expect("closes"))]
for sid_, items_ in LA_MORE.items():
    LA_KEYS[sid_] = [(row, key(label), e) for row, label, e in items_] + LA_KEYS.get(sid_, [])
# The step's own expiry (QA-430): it is over 10 s after it opened, but iOS redraws the card when it likes (about 95 s later on
# the Simulator with Hearth not running, a7fe902b). So two checks: a tap on the step's answer once it is over sends nothing and
# closes it; and the step closes by itself, the time measured and reported, a failure only after 180 s.
LA_STEP_OPEN = lambda key_, step_: [TAP(key_), WAIT(1.6), SEEN(step_["all"][0], "Not yet")]
LATE_TAP = lambda step_: {"lateTap": "10 min" if step_ is SNOOZE_STEP else step_["all"][-1]}
CLOSES_IN = lambda step_, within: {"closesIn": {"gone": sorted({"Not yet", step_["all"][0]}), "within": within}}
LA_CLOSED = [*LA_STEP_OPEN("Accept now", ACCEPT_STEP), CLOSES_IN(ACCEPT_STEP, 180)]
LA_OVER = dict(expect("closes"), absent=[ACCEPT_STEP["all"][0]])
LA_STALE = [("LA-X-STALE", flow(*LA_STEP_OPEN("Accept now", ACCEPT_STEP), LATE_TAP(ACCEPT_STEP)), LA_OVER),
            ("LA-X-STALE", flow(*LA_CLOSED), LA_OVER),
            # ...and each key then acts as on the live stage (the table's words), not only drawn again: a dead key, one that
            # opens Hearth and one that still answers the expired step (it would send `accept`) all fail.
            ("LA-X-STALE", flow(*LA_CLOSED, SENT(), TAP("Accept now")), ACCEPT_STEP),
            ("LA-X-STALE", flow(*LA_CLOSED, SENT(), TAP("Snooze")), SNOOZE_STEP)]
# The same on every other key a card with an expired step can draw (a stage none of whose keys asks can have no step: X-lapsed,
# 27-complete). (stage, the key whose step runs out, that step, the key then tapped, its row's expectation)
LA_EXPIRED_MORE = [("07-offer-no-snoozes", "Leave", LEAVE_STEP, "Leave", LEAVE_STEP),
                   ("05-offer-auto-off", "Accept", ACCEPT_STEP_OFF, "Accept", ACCEPT_STEP_OFF),
                   ("19-snoozed", "Rejoin", REJOIN_STEP, "Rejoin", REJOIN_STEP),
                   ("20-on-hold", "Snooze", SNOOZE_STEP, LA_OPEN, OPEN_CP),
                   ("21-not-charging", "I'm done", DONE_STEP, "Keep charging", expect("sends", command="still")),
                   ("21-not-charging", "I'm done", DONE_STEP, "I'm done", DONE_STEP),
                   ("23-charging", "Stop", STOP_STEP, "Stop", STOP_STEP),
                   ("X-offer-no-deadline", "Leave", LEAVE_STEP, "Check again", expect("reads"))]


def la_expired(first, step_, then, e):
    # Closed by the late tap, not waited for: when a step closes by itself is timed on 04-offer and 23-charging.
    return ("LA-X-STALE", flow(*LA_STEP_OPEN(first, step_), LATE_TAP(step_), CLOSES_IN(step_, 12), SENT(), TAP(then)), e)


# An activity whose origin was dropped (the seam's -cpCardStage stages carry none): its keys are inert.
LA_INERT = [("LA-ALL-INERT", key(k), expect("noop")) for k in ("Accept now", "Snooze")]
# Every key that is inert without an origin (Open app, Check again and Sign in need none, so they still act: not this row's).
LA_INERT_MORE = {"05-offer-auto-off": ["Accept"], "07-offer-no-snoozes": ["Leave"], "19-snoozed": ["Rejoin"],
                 "21-not-charging": ["Keep charging", "I'm done"]}
# QA-520: Stop can name nothing without an origin, so the card draws Open app there and no Stop. No origin: the brain names no charger, or the
# activity's own was dropped (the seam's). `cardKeys` is the card's own word, not a key: with Stop drawn, the group's red says so.
LA_NO_CHARGER = {"stage": "23-charging", "stopTarget": "no-charger", "keys": [LA_OPEN], "notKeys": ["Stop"], "points": []}
LA_NO_CHARGER_OPEN = [("LA-23-OPEN", key(LA_OPEN), OPEN_CP)]
# The failed step keeps the asking step's keys ("Not yet", "Accept now"): only its caption tells it from them (cpCardFailedCaption).
LA_FAILED = lambda command: SEEN(COMMAND_WORDS[command][1], "try again", "Not yet")
LA_UNANSWERED = [WAIT(30), SEEN("Accepting"), WAIT(NO_ANSWER_AFTER + 3 - 30), SEEN("No answer yet", "Not yet")]
LA_FAIL = {
    "fail": [("LA-14-RETRY", flow(*LA_OPENED("Accept now", ACCEPT_STEP), TAP("Accept now"), WAIT(9), LA_FAILED("accept"), TAP("Accept now")),
              expect("sends", command="accept", count=2)),
             ("LA-14-NOTYET", flow(*LA_OPENED("Accept now", ACCEPT_STEP), TAP("Accept now"), WAIT(9), LA_FAILED("accept"), SENT("accept"), TAP("Not yet")), expect("closes"))],
    "lost": [("LA-15-RETRY", flow(*LA_OPENED("Accept now", ACCEPT_STEP), TAP("Accept now"), *LA_UNANSWERED, SENT("accept"), TAP("Accept now")),
              expect("sends", command="accept")),
             ("LA-15-NOTYET", flow(*LA_OPENED("Accept now", ACCEPT_STEP), TAP("Accept now"), *LA_UNANSWERED, SENT("accept"), TAP("Not yet")), expect("closes"))],
}
# The other commands, as CPW_COMMANDS: (stage, key, its step, its answer, command, minutes, retry key, rows).
# Hearth starts a card only in the waitlist and keeps it from there (cpLiveShouldStart): these stages are reached from a hold, as for a person.
CARD_FROM = {sid: "20-on-hold" for sid in ("23-charging", "24-charging-slowed", "25-charging-no-numbers", "26-charging-numbers-unavailable", "X-canstop-false", "X-lapsed")}
# On these four the card draws Stop, and a Live Activity's Stop is a key only if the brain names the charger (CpBrainCard.keyOrigin). The exported
# stages name none (QA-520), so the stub names the hold's there, as the brain does for a real charge (stub_server.with_charger).
LA_CHARGER = ("23-charging", "24-charging-slowed", "25-charging-no-numbers", "26-charging-numbers-unavailable")
# QA-429: a card already up when its offer, hold or snooze runs out, Hearth not running: 90 s from the seed to its end, then up to 180 s to draw the
# ended card: a Simulator redraws a stale card about 95 s late (a7fe902b, 12-11), so the seconds it took are noted in every result. First only watched, then the new card's Leave; then the old key tapped once right after the time.
# (stage, the ended one, the old key tapped)
LA_TIME_UP = [("04-offer", "18-offer-time-up", "Accept now"), ("20-on-hold", "X-hold-up", "Snooze"), ("19-snoozed", "X-snooze-up", "Rejoin")]


# An Accept that went through while the brain's reading still shows the old offer: its keys are back. Leave and Snooze could give up the charger it took,
# so for 65 s from the Accept a tap on them opens nothing, sends nothing, and the card says "Accepting…" again (QA-182's fix). At a home whose every
# read is a new state the word may be gone again at once: there its keys do as well, but never the question. (stage, the key tapped)
LA_HELD = [("04-offer", "Snooze", "LA-16-10"), ("07-offer-no-snoozes", "Leave", "LA-17-LEAVE")]


def la_held(then, row, moving):
    return [(row, flow(*LA_OPENED("Accept now", ACCEPT_STEP), TAP("Accept now"), WAIT(4), {"waitKey": then, "within": 30}, SENT("accept"), TAP(then)),
             expect("busy", all=["…"], held=True, **({"orKeys": True} if moving else {})))]


def la_time_up(sid, then, old):
    at_end = {"timeUp": LA_STAGE_KEYS[sid], "thenKeys": LA_STAGE_KEYS[then], "within": 180}
    return [("LA-18-LEAVE", flow(at_end, TAP("Leave")), LEAVE_STEP),
            ("LA-X-STALE", flow({**at_end, "tapOld": old}), expect("expired", all=LA_STAGE_KEYS[then]))]


LA_COMMANDS = [
    ("04-offer", "Snooze", SNOOZE_STEP, "10 min", "snooze", 10, "Try again", "LA-16-10", "LA-16-NOTYET"),
    ("07-offer-no-snoozes", "Leave", LEAVE_STEP, "Leave", "leave", None, "Leave", "LA-17-LEAVE", "LA-17-NOTYET"),
    ("19-snoozed", "Rejoin", REJOIN_STEP, "Rejoin", "unsnooze", None, "Rejoin", "LA-19-REJOIN", "LA-19-REJOIN"),
    ("23-charging", "Stop", STOP_STEP, "Stop", "stop", None, "Stop", "LA-23-STOP", "LA-23-STOP"),
    ("21-not-charging", "I'm done", DONE_STEP, "I'm done", "done", None, "I'm done", "LA-21-DONE", "LA-21-DONE"),
]


def la_command_flows(mode, key_, step_, answer, command, minutes, retry, retry_row, close_row):
    sent = [*LA_OPENED(key_, step_), TAP(answer)]
    if mode == "slow":   # LA-ALL-WORKING: the command's own word, still drawn, nothing sent
        return [("LA-ALL-WORKING", flow(*sent, WAIT(3), SENT(command), {"tapWorking": COMMAND_WORDS[command][0]}), expect("busy", all=["…"]))]
    again = expect("sends", command=command, **({"minutes": minutes} if minutes else {}))
    settled = [WAIT(9), LA_FAILED(command), SENT(command)] if mode == "fail" else \
        [WAIT(NO_ANSWER_AFTER + 3), SEEN("No answer yet", "Not yet"), SENT(command)]
    return [(retry_row, flow(*sent, *settled, TAP(retry)), again), (close_row, flow(*sent, *settled, TAP("Not yet")), expect("closes"))]


# The Lock Screen card's key row per stage, in order (the one key rule, cpCardCommands): the engine
# taps by position because the Lock Screen exposes no labels (probe P2).
LA_STAGE_KEYS = {
    "02-in-line": ["Leave"], "04-offer": ["Accept now", "Snooze"], "07-offer-no-snoozes": ["Accept now", "Leave"],
    "08-offer-snoozes-unknown": ["Accept now", "Snooze"], "10-offer-excluded": ["Snooze"],
    "18-offer-time-up": [LA_OPEN, "Leave"], "19-snoozed": ["Rejoin", "Leave"], "20-on-hold": [LA_OPEN, "Snooze"],
    "21-not-charging": ["Keep charging", "I'm done"], "23-charging": ["Stop"], "27-complete": [LA_OPEN],
    "X-offer-no-deadline": ["Check again", "Leave"], "X-lapsed": ["Sign in", LA_OPEN], "X-canstop-false": [LA_OPEN],
    "X-prompt-up": [LA_OPEN],
    **{sid: [label for _, label, _ in items] for sid, items in LA_MORE.items()},
}
ISLAND_RULES = [
    {"type": "text", "row": "DI-X-ALL-TEXT", "expect": expect("noop")},
    {"blank": True, "row": "DI-X-ALL-BLANK", "expect": expect("noop")},
    {"edge": True, "row": "DI-X-EDGE", "expect": expect("noop")},
]
# The island draws an open step's answers but not its caption (CpLiveIslandCardKeys; QA-61, QA-63), only "Tap again" and a failure.
DI_STEP = lambda step_: dict(step_, all=[w for w in step_["all"] if w not in (ACCEPT_STEP["all"][0], ACCEPT_STEP_OFF["all"][0], SNOOZE_STEP["all"][0], LEAVE_STEP["all"][0], REJOIN_STEP["all"][0])])
ISLAND = {  # expanded: the stages whose island differs (keys or none)
    "02-in-line": [("DI-X-INLINE", {"kind": "point", "x": 0.5, "y": 0.6}, expect("noop"))],
    "04-offer": [("DI-X-KEYS", key("Accept now"), DI_STEP(ACCEPT_STEP)),
                 # After an early tap the step's caption IS "Tap again" (QA-61, intent table CPW-11-EARLY / DI-X-TAPAGAIN)
                 # and its keys stay: those prove it is still the Accept step (a blind tap on Snooze opens another).
                 ("DI-X-TAPAGAIN", flow(TAP("Accept now"), WAIT(0.15), EARLY_AT("Snooze")), expect("early", all=["Tap again", "Not yet", "Accept now"])),
                 ("DI-X-WORKING", flow(TAP("Accept now"), WAIT(1.6), TAP("Accept now"), WAIT(0.8), SENT("accept"), {"tapText": RUNS_AS("accept")}),
                  expect("noop")),
                 ("DI-X-KEYS", key("Snooze"), DI_STEP(SNOOZE_STEP)),
                 ("DI-X-KEYS", ANSWER("Accept now", "Accept now"), expect("sends", command="accept")),
                 ("DI-X-KEYS", ANSWER("Accept now", "Not yet"), expect("closes")),
                 *[("DI-X-KEYS", ANSWER("Snooze", f"{n} min"), expect("sends", command="snooze", minutes=n)) for n in (10, 30, 60)],
                 ("DI-X-KEYS", ANSWER("Snooze", "Not yet"), expect("closes"))],
    "19-snoozed": [("DI-X-KEYS", key("Rejoin"), DI_STEP(REJOIN_STEP)), ("DI-X-KEYS", key("Leave"), DI_STEP(LEAVE_STEP)),
                   ("DI-X-KEYS", ANSWER("Rejoin", "Rejoin"), expect("sends", command="unsnooze")), ("DI-X-KEYS", ANSWER("Rejoin", "Not yet"), expect("closes")),
                   ("DI-X-KEYS", ANSWER("Leave", "Leave"), expect("sends", command="leave")), ("DI-X-KEYS", ANSWER("Leave", "Not yet"), expect("closes"))],
    "23-charging": [("DI-X-CHARGING", {"kind": "point", "x": 0.5, "y": 0.6}, expect("noop"))],
    "07-offer-no-snoozes": [("DI-X-KEYS", key("Accept now"), DI_STEP(ACCEPT_STEP)), ("DI-X-KEYS", key("Leave"), DI_STEP(LEAVE_STEP)),
                            ("DI-X-KEYS", ANSWER("Leave", "Leave"), expect("sends", command="leave")), ("DI-X-KEYS", ANSWER("Leave", "Not yet"), expect("closes")),
                            ("DI-X-KEYS", ANSWER("Accept now", "Accept now"), expect("sends", command="accept")), ("DI-X-KEYS", ANSWER("Accept now", "Not yet"), expect("closes"))],
    "21-not-charging": [("DI-X-KEYS", key("Keep charging"), expect("sends", command="still")), ("DI-X-KEYS", key("I'm done"), DI_STEP(DONE_STEP)),
                        ("DI-X-KEYS", ANSWER("I'm done", "I'm done"), expect("sends", command="done")), ("DI-X-KEYS", ANSWER("I'm done", "Not yet"), expect("closes"))],
    "27-complete": [("DI-X-KEYS", key(OPEN), OPEN_CP)],
}
ISLAND_MORE = {
    "05-offer-auto-off": [("Accept", ACCEPT_STEP_OFF), ("Snooze", SNOOZE_STEP)], "18-offer-time-up": [(OPEN, OPEN_CP), ("Leave", LEAVE_STEP)],
    "10-offer-excluded": [("Snooze", SNOOZE_STEP)], "20-on-hold": [(OPEN, OPEN_CP), ("Snooze", SNOOZE_STEP)],
    "X-offer-no-deadline": [("Check again", expect("reads")), ("Leave", LEAVE_STEP)], "X-snooze-now": [("Snooze now", SNOOZE_STEP), ("Accept now", ACCEPT_STEP)],
}
def island_answers(label, step_):
    """A step's answers on the island: each one that sends, then Not yet."""
    if step_ is SNOOZE_STEP:
        sends = [ANSWER(label, f"{n} min") for n in (10, 30, 60)]
        wants = [expect("sends", command="snooze", minutes=n) for n in (10, 30, 60)]
    else:
        sends, wants = [ANSWER(label, label)], [expect("sends", command="leave" if step_ is LEAVE_STEP else "accept")]
    return [("DI-X-KEYS", t, e) for t, e in zip(sends + [ANSWER(label, "Not yet")], wants + [expect("closes")])]


for sid_, items_ in ISLAND_MORE.items():
    ISLAND[sid_] = [("DI-X-KEYS", key(label), DI_STEP(e) if e.get("outcome") == "step" else e) for label, e in items_] \
        + [c for label, e in items_ if e.get("outcome") == "step" for c in (reversed if sid_ in NO_LIMIT else list)(island_answers(label, e))]
# The stages left, each key once, as the live card has them (LA_STAGE_KEYS). Their keys are read as a full list, so one too many or too few fails.
# NOT tapped on these: any answer, text, blank space, edge, and the compact island.
ISLAND_KEYS = {
    "04-offer-check-failed": [("Accept now", ACCEPT_STEP), ("Snooze", SNOOZE_STEP)], "06-offer-shared-busy": [("Accept now", ACCEPT_STEP), ("Snooze", SNOOZE_STEP)],
    "08-offer-snoozes-unknown": [("Accept now", ACCEPT_STEP), ("Snooze", SNOOZE_STEP)], "09-offer-no-level": [("Accept now", ACCEPT_STEP), ("Snooze", SNOOZE_STEP)],
    "22-unplugged": [("Keep charging", expect("sends", command="still")), ("I'm done", DONE_STEP)], "28-overdue": [(OPEN, OPEN_CP)],
    "X-hold-up": [(OPEN, OPEN_CP), ("Leave", LEAVE_STEP)], "X-prompt-up": [(OPEN, OPEN_CP)], "X-snooze-up": [(OPEN, OPEN_CP), ("Leave", LEAVE_STEP)],
}

# --- the other widgets (section 6), on the stub's demo house --------------------------------------
# gallery title -> (surface, placement page index for its size, marker text, rules for discovered buttons)
# identity: a label only THIS widget draws, required by discovery beside the marker (quick check of
# 34e133dd: "Front door" is also in the Batteries and Activity widgets, so the marker alone proves nothing).
# All of a list is required, and one widget on the page must be the only one with it (review of 7f18434f, D and G:
# Quick's "All lights off" for Lights; Apple's own Batteries has the marker and the title, but no ↻).
# A button's rule always names the button (review of d140f8d2): a rule that takes any button let an unknown or
# renamed key be skipped as something else. The tiles are the demo house's own (DemoHouseCatalog.swift), as
# they are spoken: name, then state (LightsTile, BeaconPanelTile).
DEMO_LIGHTS = ["Kitchen", "Living Room", "Bedroom", "Porch", "Corner lamp"]
DEMO_FAVOURITES = ["Coffee maker", "Bedroom fan", "Corner lamp", "Guest mode"]
DEMO_QUICK = ["Movie time", "Good night", "All lights off", "Clean floor"]


def tiles(names, states):
    return f"^({'|'.join(names)}), ({states})$"


# "Checked 9:41 AM" is drawn as two texts, the word and the time: both are the stamp.
STAMP = {"match": r"^(Checked|Checking|[0-9]{1,2}:[0-9]{2}\s[AP]M)$", "type": "text", "row": "W-ALL-STAMP", "expect": expect("noop")}

# The gated keys a group must draw and answer for, from the intent table and the rulings, never from what a
# card drew today: (the groups, the row, the spoken key, the ruling). A key not drawn is a failure of its row.
# (A stage's own answer keys are its explicit cases, each answered exactly once. The small Thermostat has no ↻:
# the table's list says "Thermostat (medium)".)
GATED_KEYS = [
    ("cpw:", "CPW-ALL-REFRESH", "Check again", "table CPW-ALL-REFRESH: ↻ in the header of every run stage"),
    ("cpb:", "CPB-ALL-REFRESH", "Check again", "table CPB-ALL-REFRESH: ALL Beacon states"),
    *[(f"w:{t}", "W-ALL-REFRESH", "Check again", "table W-ALL-REFRESH: Car, Alarm, Thermostat (medium), Batteries, Activity, Lights, Quick, Favourites")
      for t in ("Car", "Home Alarm", "Thermostat", "Batteries", "Activity", "Lights", "Quick", "Favourites")],
    ("w:Home Alarm:ha-401", "W-ALL-REFRESH", "Check again", "F-106: signed out, ↻ only reads"),
    ("w:Lights:ha-401", "W-ALL-REFRESH", "Check again", "F-106: signed out, ↻ only reads"),
]


STAMPED = ("Car", "Home Alarm", "Thermostat", "Batteries", "Activity", "Lights", "Quick", "Favourites")   # W-ALL-STAMP's eight (QA-94)


def gated_keys(gid):
    keys = [{"row": row, "label": label, "target": f"^button {label}( |$)", "ruling": why} for g, row, label, why in GATED_KEYS
            if gid == g or (g.endswith(":") and gid.startswith(g) and g != "w:")]
    if gid in {f"w:{t}" for t in STAMPED}:   # the stamp is a text, required of each widget by itself (review of 7f18434f, E)
        keys.append({"row": "W-ALL-STAMP", "label": "Checked", "texts": ["Checked", "Checking"], "target": "^text (Checked|Checking)( |$)",
                     "ruling": "table W-ALL-STAMP: the stamp of every widget"})
    return keys


def lock_keys(gid, keys, items):
    """A Lock Screen group's own keys, each with the row that taps it first (review of 7f18434f, F): none drawn
    and left untapped. The engine requires all of them drawn before it judges the stage."""
    row = {t["label"]: r for r, t, _ in reversed(items) if t.get("kind") == "key"}
    missing = [k for k in keys if k not in row]
    if missing:
        raise SystemExit(f"cases.py: {gid} draws {missing} and no case taps it")
    return [{"row": row[k], "label": k, "target": f"^key {re.escape(k)}$", "ruling": "a key this stage draws"} for k in keys]


HALLWAY = "climate.hallway"
LOCK, GARAGE, ALARM = "lock.front_door", "cover.garage_door", "alarm_control_panel.home_alarm"


def call(key, service, entity, **kw):
    return dict(key=key, service=service, entity=entity, **kw)


def sends(service, *calls, **kw):
    """A key's own command: `calls` name each key's exact service and entity, so a neighbour's never passes for it."""
    return expect("sends", service=service, calls=list(calls), **kw)


TOGGLED = lambda name, entity: [call(f"^{name}, On", entity.split(".")[0] + ".turn_off", entity), call(f"^{name}, Off", entity.split(".")[0] + ".turn_on", entity)]
LIGHT_IDS = ["light.kitchen", "light.living_room", "light.bedroom", "light.porch", "light.corner_lamp"]
FAV_IDS = ["switch.coffee_maker", "fan.bedroom", "light.corner_lamp", "input_boolean.guest_mode"]
QUICK_IDS = ["script.movie_time", "script.good_night", "script.all_lights_off", "script.clean_floor"]
STEP_SENDS = sends("climate.set_temperature", call("^Lower heat", "climate.set_temperature", HALLWAY, step=-1.0),
                   call("^Raise heat", "climate.set_temperature", HALLWAY, step=1.0), wait=3)
# The mode a key names, as Home Assistant calls it.
MODES = {"off": "off", "heat": "heat", "cool": "cool", "auto": "heat_cool"}
MODE_SENDS = sends("climate.set_hvac_mode", *[call(f"(?i)^set {word}$", "climate.set_hvac_mode", HALLWAY, mode=m) for word, m in MODES.items()])
ALARM_SENDS = lambda service: sends("alarm_control_panel." + service, call(".", "alarm_control_panel." + service, ALARM))
ONE = lambda service, entity, **kw: expect("sends", service=service, entity=entity, **kw)   # one named key's exact command
LIGHT_MATCH, FAV_MATCH, QUICK_MATCH = tiles(DEMO_LIGHTS, r"On( · [0-9]+%)?|Off"), tiles(DEMO_FAVOURITES, "On|Off"), tiles(DEMO_QUICK, "Never run|Last: .+")
LIGHT_SENDS = sends("light.", *[c for n, e in zip(DEMO_LIGHTS, LIGHT_IDS) for c in TOGGLED(n, e)])
FAV_SENDS = sends(".turn_", *[c for n, e in zip(DEMO_FAVOURITES, FAV_IDS) for c in TOGGLED(n, e)])
QUICK_SENDS = sends("script.turn_on", *[call(f"^{n}, ", "script.turn_on", e) for n, e in zip(DEMO_QUICK, QUICK_IDS)])


WIDGETS = {
    "Home Alarm": {"family": "medium", "marker": "Front door", "identity": ["^Arm home$"], "rules": [
        {"match": "^Arm home$", "row": "W-ALARM-ARM", "expect": ONE("alarm_control_panel.alarm_arm_home", ALARM)},
        {"match": "^Arm away$", "row": "W-ALARM-ARM", "expect": ONE("alarm_control_panel.alarm_arm_away", ALARM)},
        {"match": "^Disarm, Disarm$", "row": "W-ALARM-DISARM", "expect": ONE("alarm_control_panel.alarm_disarm", ALARM)},
        # The row keys are spoken with their door (rowKeyAccessibilityLabel), exactly: "Open Settings" or a
        # held "Try again, Unlock Front Door" is another key, and stays unmapped here (rerun L).
        {"match": "^Lock Front Door$", "row": "W-LOCK-LOCK", "expect": ONE("lock.lock", LOCK)},
        {"match": "^Unlock Front Door$", "row": "W-LOCK-UNLOCK", "expect": ONE("lock.unlock", LOCK)},
        {"match": "^Open Garage$", "row": "W-GARAGE-OPEN", "expect": ONE("cover.open_cover", GARAGE)},
        {"match": "^Close Garage$", "row": "W-GARAGE-CLOSE", "expect": ONE("cover.close_cover", GARAGE)},
        {"match": "^Check again$", "row": "W-ALL-REFRESH", "expect": expect("reads")},
        STAMP,
        {"type": "text", "row": "W-ALL-BLANK", "expect": expect("noop")},
        {"blank": True, "row": "W-ALL-BLANK", "expect": expect("noop")},
        {"edge": True, "row": "W-ALL-EDGE", "expect": expect("noop")}]},
    "Thermostat": {"family": "medium", "marker": "Hallway", "identity": ["^Raise heat setpoint, now "], "rules": [
        {"match": "^Lower (heat|cool) setpoint, now ", "type": "button", "row": "W-THERMO-STEP", "expect": STEP_SENDS},
        {"match": "^Raise (heat|cool) setpoint, now ", "type": "button", "row": "W-THERMO-STEP", "expect": STEP_SENDS},
        {"match": "^(Mode|Fan)(,|$)", "type": "button", "row": "W-THERMO-PICK", "expect": expect("step", changedOnly=True)},
        {"match": "(?i)^resume", "type": "button", "row": "W-THERMO-RESUME", "expect": ONE("button.press", "button.hallway_resume")},
        {"match": "^Check again$", "row": "W-ALL-REFRESH", "expect": expect("reads")},
        STAMP,
        {"type": "text", "row": "W-THERMO-BLANK", "expect": expect("noop")},
        {"blank": True, "row": "W-THERMO-BLANK", "expect": expect("noop")},
        {"edge": True, "row": "W-ALL-EDGE", "expect": expect("noop")}]},
    "Thermostat#small": {"family": "small", "gallery": "Thermostat", "marker": "Hallway", "identity": ["^Raise heat to, now "], "rules": [
        {"match": "^Lower (heat to|cool to|the Auto range)(, now |$)", "type": "button", "row": "W-THERMO-STEP", "expect": STEP_SENDS},
        {"match": "^Raise (heat to|cool to|the Auto range)(, now |$)", "type": "button", "row": "W-THERMO-STEP", "expect": STEP_SENDS},
        {"match": "(?i)^set (heat|cool|auto|off)$", "type": "button", "row": "W-THERMO-MODEKEY", "expect": MODE_SENDS},
        # The mode in effect is lit and inert (CompactModeKey.actionable: enabled and not lit).
        {"match": "(?i)^(heat|cool|auto|off), on$", "type": "button", "row": "W-THERMO-MODEKEY", "expect": expect("noop")},
        STAMP,
        {"type": "text", "row": "W-THERMO-BLANK", "expect": expect("noop")},
        {"blank": True, "row": "W-THERMO-BLANK", "expect": expect("noop")},
        {"edge": True, "row": "W-ALL-EDGE", "expect": expect("noop")}]},
    "Lights": {"family": "medium", "marker": "Kitchen", "identity": ["^Lights( ›)?$", "^Check again$"], "rules": [
        {"match": "^Lights( ›)?$", "row": "W-LIGHTS-TITLE", "expect": expect("opensApp", screen="allLights")},
        {"match": "^(Previous|Next) page$", "type": "button", "row": "W-LIGHTS-PAGE", "expect": expect("noop")},
        {"match": "^Check again$", "row": "W-ALL-REFRESH", "expect": expect("reads")},
        {"match": LIGHT_MATCH, "type": "button", "row": "W-LIGHTS-TILE", "expect": dict(LIGHT_SENDS, turns=True)},
        STAMP,
        {"type": "text", "row": "W-ALL-BLANK", "expect": expect("noop")},
        {"blank": True, "row": "W-ALL-BLANK", "expect": expect("noop")},
        {"edge": True, "row": "W-ALL-EDGE", "expect": expect("noop")}]},
    "Favourites": {"family": "medium", "marker": "Coffee", "identity": ["^Favourites$"], "rules": [
        {"match": r"^\+[0-9]+ more$", "row": "W-ALL-MORE", "expect": expect("noop")},
        {"match": "^Check again$", "row": "W-ALL-REFRESH", "expect": expect("reads")},
        {"match": FAV_MATCH, "type": "button", "row": "W-FAV-TILE", "expect": dict(FAV_SENDS, turns=True)},
        STAMP,
        {"type": "text", "row": "W-ALL-BLANK", "expect": expect("noop")},
        {"blank": True, "row": "W-ALL-BLANK", "expect": expect("noop")},
        {"edge": True, "row": "W-ALL-EDGE", "expect": expect("noop")}]},
    "Quick": {"family": "medium", "marker": "Movie", "identity": ["^Quick actions$"], "rules": [
        {"match": r"^\+[0-9]+ more$", "row": "W-ALL-MORE", "expect": expect("noop")},
        {"match": "^Check again$", "row": "W-ALL-REFRESH", "expect": expect("reads")},
        {"match": QUICK_MATCH, "type": "button", "row": "W-QUICK-TILE", "expect": QUICK_SENDS},
        STAMP,
        {"type": "text", "row": "W-ALL-BLANK", "expect": expect("noop")},
        {"blank": True, "row": "W-ALL-BLANK", "expect": expect("noop")},
        {"edge": True, "row": "W-ALL-EDGE", "expect": expect("noop")}]},
    "Car": {"family": "medium", "marker": "Stargate", "identity": ["^Open Tesla$"], "rules": [
        {"match": "^Open Tesla$", "row": "W-CAR-TESLA", "expect": expect("opensUrl", url="tesla://")},
        {"match": "^Check again$", "row": "W-ALL-REFRESH", "expect": expect("reads")},
        STAMP,
        {"type": "text", "row": "W-CAR-BLANK", "expect": expect("noop")},
        {"blank": True, "row": "W-CAR-BLANK", "expect": expect("noop")},
        {"edge": True, "row": "W-ALL-EDGE", "expect": expect("noop")}]},
    "Activity": {"family": "medium", "marker": "Activity", "identity": ["^Activity$", "^Check again$"], "rules": [
        {"match": "^Check again$", "row": "W-ALL-REFRESH", "expect": expect("reads")},
        STAMP,
        {"type": "text", "row": "W-ACTIVITY-ROWS", "expect": expect("noop")},
        {"blank": True, "row": "W-ALL-BLANK", "expect": expect("noop")},
        {"edge": True, "row": "W-ALL-EDGE", "expect": expect("noop")}]},
    "Batteries": {"family": "medium", "marker": "Batteries", "identity": ["^Batteries$", "^Check again$"], "rules": [
        {"match": "^Check again$", "row": "W-ALL-REFRESH", "expect": expect("reads")},
        STAMP,
        {"type": "text", "row": "W-BATTERY-ROWS", "expect": expect("noop")},
        {"blank": True, "row": "W-ALL-BLANK", "expect": expect("noop")},
        {"edge": True, "row": "W-ALL-EDGE", "expect": expect("noop")}]},
}

# Explicit widget cases: affordances that must exist (absent = the row fails), and double taps.
WIDGET_CASES = {
    "Car": [("W-CAR-TITLE", key("Readings ›"), expect("opensApp", screen="car")),
            ("APP-CAR", flow(TAP("Readings ›"), WAIT(3), MARK, {"appTap": "Refresh"}), expect("appReads"))],
    "Thermostat": [("W-THERMO-TITLE", key("Readings ›"), expect("opensApp", screen="thermostat")),
                   # The thermostat screen needs the widget's own ticket (ThermostatNavigation), so it starts here.
                   ("APP-THERMO", flow(TAP("Readings ›"), WAIT(3), MARK, {"appTap": "Raise"}),
                    expect("appSends", service="climate.set_temperature", entity=HALLWAY, temperature=73.0))],
}
# Home Assistant signed out (the stub answers 401): the setup keys, and rails that promise a tap.
SETUP_RULES = [
    {"match": "^Sign in", "type": "button", "row": "W-ALL-SETUP", "expect": expect("opensApp", screen="reconnect")},
    {"match": "^(Connect|Open Settings|Choose)", "type": "button", "row": "W-ALL-SETUP", "expect": expect("opensApp", screen="homeAssistantPage")},
    {"match": "(?i)tap to", "type": "text", "row": "W-ALL-TAPTO", "expect": expect("noop")},
    {"match": "^Check again$", "row": "W-ALL-REFRESH", "expect": expect("reads")},
    STAMP,
        {"type": "text", "row": "W-ALL-BLANK", "expect": expect("noop")},
    {"blank": True, "row": "W-ALL-BLANK", "expect": expect("noop")},
]
# DL-HASETUP: the widget setup keys' intent (no URL, no in-app trigger): its Sign in lands on the sign-in sheet.
SETUP_INTENT = [("DL-HASETUP", key("Sign in"), expect("opensApp", screen="reconnect"))]
# Signed out, the alarm card is titled "Home" and keeps its door's row; it never draws "Home Alarm".
WIDGETS_SIGNED_OUT = {"Home Alarm": {"marker": "Front door", "identity": ["^Home$", "^Sign in$"], "rules": SETUP_RULES},
                      "Lights": {"marker": "Lights", "identity": ["^Lights( ›)?$", "^Sign in$"],
                                 "rules": [WIDGETS["Lights"]["rules"][0]] + SETUP_RULES}}

# The signed-out Alarm draws two Sign in keys, the garage row's and the full-width one below it (picture of 2026-12-22): each is
# its own case, by its place in reading order, and each lands where the table says Sign in does.
SIGNED_OUT_CASES = {"Home Alarm": [("W-ALL-SETUP", key("Sign in", nth=n), expect("opensApp", screen="reconnect")) for n in (0, 1)]}

# Widget states the demo house doesn't start in (section 6b): Home Assistant states patched in the
# stub, failing or hanging services, a config seam, another text size. Timers: Alarm reads 10x2 s
# (AlarmActionRuntime/AlarmCommand), the lock holds 30 s, the garage 60 s (WidgetProgress.swift:114-115).
STUB = lambda **control: {"stub": dict({"id": "B-idle"}, **control)}
unlocked = {LOCK: {"state": "unlocked"}}
OLD_READING = [STUB(ha=500), {"tapNth": ["Check again", 0]}, WAIT(5), SENT("checkPlugs")]
APART = 0.4   # asked for between two taps; what the Simulator made of it is in each result ("N s apart")
TWICE = lambda label: {"tapTwice": label, "apart": APART}
# The garage's double tap (QA-252). A quick second tap lands on whatever is drawn there by then: the old Open/Close key, or
# the new Stop. Either way one command; both taps are proven by Hearth's own log. SOON is the Stop key tapped the moment it's
# drawn, the case where the fix has to refuse; REAL_STOP is one tapped 1.5 s after it was seen drawn.
BOTH_TAPS = {"appSaid": ["StepTiming", "STEP intent.start"], "times": 2, "gapFrom": "STEP pending.written"}
# The second tap was refused as a double tap. Without that line it hit the old key, and says nothing about the new one. One
# line for every key from fix/qa273-new-key on.
REFUSED = lambda action, **more: dict({"appSaid": ["StepTiming", f"STEP {'stop' if action == 'stop' else 'opposite'}.double-tap{'' if action == 'stop' else ' ' + action}|STEP key.double-tap {action}"]}, **more)
# `missed`: all that both taps may have sent if the second met no new key. Then the case is NOT PROVEN, never green; anything else sent or opened stays red.
BOTH = lambda *sent: dict(BOTH_TAPS, missed=list(sent))
ALARM_BACK = [*OLD_READING, {"restCard": True}, STUB(ha=200, haPatch={ALARM: {"state": "armed_home"}}), {"tapTwice": "Check again", "apart": APART, "nth": 1}]
# A key that takes another's place on the Alarm card. REST: the card at rest, the last tap in every place over 1 s ago, however the case before
# ended. NEWKEY judges the last tap by Hearth's own marks: under 0.9 s it must be refused ("held"), over 1.1 s it must be sent ("free"), between
# them nothing is proven. "always": Disarm and Stop go through in their first second too, unless the same place was tapped within a second.
REST = {"restCard": True}
# "Check again" writes no mark of its tap, so a key that comes after it is judged from its drawing, never from "tap".
NEW_KEYS = {"stop": "cover.stop_cover", "unlock": "lock.unlock", "armHome": "alarm_control_panel.alarm_arm_home", "disarm": "alarm_control_panel.alarm_disarm", "open": "cover.open_cover"}
NEWKEY = lambda action, after, want: {"newKey": action, "after": after, "want": want, "service": NEW_KEYS[action]}
# Its second tap goes as soon as Stop is drawn, and after the pause at the latest: on 24 Dec a look found it, both times, 0.44 s after Hearth began.
QUICK = lambda key, sent: flow(REST, dict(TWICE(key), seen="Stop Garage"), BOTH(sent), NEWKEY("stop", "tap", "held"), {"waitDrawn": "Stop Garage"})
SOON = lambda key, sent: flow(REST, TAP(key), {"waitDrawn": "Stop Garage"}, {"waitSinceTap": 1.2}, SENT(sent), TAP("Stop Garage"), NEWKEY("stop", "tap", "free"))
REAL_STOP = lambda key, sent: flow(TAP(key), {"waitDrawn": "Stop Garage"}, WAIT(1.5), SENT(sent), TAP("Stop Garage"))
TILE_USED = {"appSaid": ["TileRun", "tile tap sends nothing"]}   # Hearth's own log: a tap on a used drawing arrived, once
LIT = lambda name: {"home": "big", "haPatch": {f"light.{name}": {"state": "on"}}}   # one more light lit than usual


def PAGES(*tiles):
    """From page 1, ▼ once for each of `tiles`, a light drawn only on the page it turns to. The page's own "Page 2 of 3" is
    no text to the reader of the card, so pages are told by their lights and greyed keys."""
    steps = [WAIT_DRAWN("Previous page, unavailable")]
    for i, tile in enumerate(tiles):
        steps += [NEXT_AFTER(tiles[i - 1]) if i else TAP("Next page"), WAIT_DRAWN(tile), WAIT(1.5), SENT()]
    return steps


NEXT_AFTER = lambda tile: TAP_AGAIN("Next page", tile.split(",")[0])   # ▼ once more, on the page that draws `tile`


# The Alarm panel's keys as the Home Screen names them, each copied from a stored list of a card. A key drawn with its icon is named twice
# (QA-239), one without it once, so none is to be guessed. The words of a command under way are a text, named once: no key then.
DISARM = "Disarm, Disarm"                                       # testNearReadCards, near:AlarmArmed:Read
RETRY_ARM_HOME = "Try again: Arm home, Try again: Arm home"     # testWidgetState00, ws:alarm-unconfirmed#0
RETRY_DISARM = "Try again: Disarm, Try again: Disarm"           # testWidgetState05, ws:alarm-double-check#0
WORKING_ARM_HOME = "Working…: Arm home"                         # testSelfWorking, alarm-pending_arm (the same view, drawn by the test)
ALARM_KEYS = (DISARM, RETRY_ARM_HOME, RETRY_DISARM, "Arm home", "Arm away",   # the last two: testWidgetState03, the keys at its reset
              "Check again: Arm home")                          # testWidgetState00, ws:alarm-noanswer#0
ALARM_WORDS = (WORKING_ARM_HOME,)
# Safety alerts on (#333): an Arm the panel never confirms is sent once more by Hearth itself; a Disarm never is. The panel stays as it was
# all the time (the stub confirms nothing). From #333's code: ten looks 2 s apart, then the second Arm at once, so 20 s after the first at
# the earliest; it may leave up to 90 s after the tap (armRetryMaySend), and its request gives up after 10 s. So 100 s after the tap no Arm
# can still come, and the log is read after that.
SAFETY_WATCH = 90 + 10
SAFETY_STATES = [
    ("alarm-safety-arm", {}, [
        ("W-ALARM-SAFETY-ARM", flow(TAP("Arm home"), {"alertSaid": "Home alarm won't arm (Home)", "lookFor": 70, "never": "Couldn't confirm the alarm armed"},
                                    {"waitSinceTap": SAFETY_WATCH}),
         ONE("alarm_control_panel.alarm_arm_home", ALARM, count=2, secondAfter=[10 * 2, SAFETY_WATCH], then=[RETRY_ARM_HOME]))]),
    ("alarm-safety-disarm", {"haPatch": {ALARM: {"state": "armed_home"}}}, [
        ("W-ALARM-SAFETY-DISARM", flow(TAP(DISARM), {"waitSinceTap": SAFETY_WATCH}),
         ONE("alarm_control_panel.alarm_disarm", ALARM, count=1, then=[RETRY_DISARM]))]),
]
# N-GOODNIGHT: the three notices whose tap opens the Alarm page, made by the app itself (`-tapMatrixGoodnight` runs its own action; the
# Disarm is the card's key), each with Hearth in the background and ended, one also over another page of Hearth. A Home Alarm card is on the
# Home Screen in every case. The words are the app's: GoodnightNotice, GarageSafetyText, GoodnightDisarm.
NOTICE_IDS = {"goodnight": "safety-goodnight", "garage": "safety-goodnight-garage", "disarm": "safety-disarm"}
LATE, MAYBE = "Goodnight didn't finish", "Goodnight may not have finished"
OPEN_STILL, UNSURE, ARMED_STILL = "Garage didn't close", "Can't confirm the garage closed", "The alarm is still armed"
UNLOCKED_HOUSE = {LOCK: {"state": "unlocked"}}
OPEN_HOUSE = {**UNLOCKED_HOUSE, GARAGE: {"state": "open"}}
CLOSE, NIGHT = "cover.close_cover", ["light.turn_off", "lock.lock", "alarm_control_panel.alarm_arm_night"]
# Longer than the 30 s iOS gives an action: what is asked for 22 to 30 s after its start is answered 9 s later (Hearth waits 10).
SLOW_END = {"lateReads": {"from": 22, "until": 30, "for": 9}}


def notice(kind, title, sent, hearth, look, never=(), **more):
    """The steps from the notice on, and what its tap must do: the Alarm page, which reads everything it shows again."""
    return (dict({"notice": title, "sent": sent, "hearth": hearth, "lookFor": look, "never": list(never)}, **more),
            expect("opensApp", screen="widgetPage", title="Disarm & unlock", notice=NOTICE_IDS[kind],
                   readsAfter=[ALARM, LOCK, GARAGE, "binary_sensor.back_door", "binary_sensor.patio_door"]))


def night(kind, title, then, sent, look, never=(), after=None, args=None, **more):
    """A Goodnight run, where Hearth goes while it runs, and the notice it leaves."""
    step, want = notice(kind, title, sent, then, look, never, **more)
    run = {k: v for k, v in dict(then=then, sends=sent, after=after, args=args).items() if v}
    return [("N-GOODNIGHT", flow({"goodnight": run}, step), want)]


def disarmed(hearth):
    step, want = notice("disarm", ARMED_STILL, ["alarm_control_panel.alarm_disarm"], hearth, 130,
                        ("Couldn't confirm the alarm is disarmed", "Goodnight"), refused="alarm_control_panel.alarm_disarm")
    return [("N-GOODNIGHT", flow({"hearthTo": hearth}, TAP(DISARM), step), want)]


NOTICES = [
    # (method, id, the group's seed, its case)
    ("testNoticeGoodnight00", "late-background", dict(SLOW_END, haPatch=UNLOCKED_HOUSE), night("goodnight", LATE, "background", NIGHT, 60, (MAYBE,))),
    ("testNoticeGoodnight00", "late-other-page", dict(SLOW_END, haPatch=UNLOCKED_HOUSE),
     night("goodnight", LATE, "front", NIGHT, 60, (MAYBE,), args=["-widgetPage", "lights"], page="Lights")),
    # Hearth ended while the garage's Close waits for its answer: the notice laid down before it comes by itself, 310 s after the start.
    ("testNoticeGoodnight01", "ended", {"serviceMode": "hang", "haPatch": OPEN_HOUSE, "afterService": {CLOSE: {GARAGE: {"state": "closing"}}}},
     night("goodnight", MAYBE, "ended", [CLOSE], 340, (LATE,), after=CLOSE)),
    # Never read open or shut after its Close: 180 s after it, whatever the card reads meanwhile.
    ("testNoticeGoodnight01", "garage-ended", {"serviceMode": "hang", "haPatch": OPEN_HOUSE, "afterService": {CLOSE: {GARAGE: {"state": "closing"}}}},
     night("garage", UNSURE, "ended", [CLOSE], 210, (OPEN_STILL, MAYBE), after=CLOSE)),
    # Read open more than 65 s after its Close: by the card's own read, or by its ↻.
    ("testNoticeGoodnight02", "garage-background", {"haPatch": OPEN_HOUSE},
     night("garage", OPEN_STILL, "background", [CLOSE, *NIGHT], 170, (UNSURE, LATE), refreshAt=90)),
    ("testNoticeDisarm", "disarm-background", {"serviceMode": "refuse", "haPatch": {ALARM: {"state": "armed_home"}}}, disarmed("background")),
    ("testNoticeDisarm", "disarm-ended", {"serviceMode": "refuse", "haPatch": {ALARM: {"state": "armed_home"}}}, disarmed("ended")),
]
# W-ALARM-DOOR: the Arm didn't work. Every open door open before it: a line names the door, or their number; one opened after it: no such line.
# The words are the app's own (AlarmSnapshot.railDetailSpoken), read before anything is judged.
BACK, PATIO, ARM_HOME = "binary_sensor.back_door", "binary_sensor.patio_door", "alarm_control_panel.alarm_arm_home"
DOOR_STATES = [
    # (id, method, seed extras, what the card says as a whole: its door rows; the rail's line; what it mustn't say; the line tapped)
    ("alarm-door-before", "testWidgetDoorBefore", {"haPatch": {BACK: {"state": "on"}}}, ["^Main, open "], "^Didn.t arm, Main open$", None, "^Main open$"),
    ("alarm-doors-before", "testWidgetDoorsBefore", {"haPatch": {BACK: {"state": "on"}, PATIO: {"state": "on"}}},
     ["^Main, open ", "^Deck, open "], "^Didn.t arm, 2 doors open$", None, "^2 doors open$"),
    # The card must know that the door is open: without that, no line would prove nothing.
    ("alarm-door-after", "testWidgetDoorAfter", {"afterService": {ARM_HOME: {BACK: {"state": "on", "in": 3}}}},
     ["^Main, open "], "^Didn.t arm$", "^Didn.t arm, |^Main open$|doors? open$", "^Didn.t arm$"),
]


# Keys that take another's place (QA-273), each in its first second and after it. The card is always drawn from an older reading of the house
# than the one its first tap brings, or its command ends by itself. No case here asks for a card's own read (`/_stub/card-due`): that could draw a key again.
HOUSE = lambda entity, state: STUB(haPatch={entity: {"state": state}})
AWAY = [*OLD_READING, REST]   # the home out of reach: the panel says "Check again"
BACK_AS = lambda state: STUB(ha=200, haPatch={ALARM: {"state": state}})
CHECK = lambda first, second, nth=1: {"tapTwice": "Check again", "apart": APART, "nth": nth, "slots": [first, second]}   # 0 is the header's arrow
# Hearth's own Arm, not confirmed by the home yet, proven by the stub's log alone, whatever the card shows of it (QA-462): sent once and answered, then the alarm read alone, still disarmed.
OWN_ARM = [REST, TAP("Arm home"), {"waitSinceTap": 1.5}, SENT("alarm_control_panel.alarm_arm_home"), {"armRuns": ALARM}]
WHEN_READ = {"tapWhenRead": ["Arm home", 0.5], "entity": ALARM, "delay": 0.4}
# The siren after that Arm: Hearth goes on asking for the alarm alone until the Arm is given up, about 21 s after its tap (QA-463), and only then draws
# the card again. Only that drawing reads the garage, so its read says when Disarm comes: the tap is made 0.3 s after it, and waits for it up to 30 s.
WHEN_REDRAWN = {"tapWhenRead": ["Arm home", 0.5], "entity": GARAGE, "delay": 0.3, "fromRead": True, "readIn": 30}
DOUBLE_TAPS = [
    # (id, method, seed extras, cases)
    ("lock-double-old", "testDoubleTapLock", {"haPatch": unlocked}, [
        ("W-ALARM-NEWKEY", flow(REST, HOUSE(LOCK, "locked"), TWICE("Lock Front Door"), NEWKEY("unlock", "drawn", "held"), WAIT_DRAWN("Unlock Front Door")),
         expect("drawn", all=["Unlock Front Door"], quiet=True)),
        ("W-ALARM-NEWKEY", flow(REST, HOUSE(LOCK, "locked"), TAP("Lock Front Door"), WAIT_DRAWN("Unlock Front Door"), WAIT(1.5), SENT(), TAP("Unlock Front Door"), NEWKEY("unlock", "drawn", "free")),
         ONE("lock.unlock", LOCK, count=1))]),
    ("alarm-double-arm", "testDoubleTapArm", {}, [
        # The two arm keys share the wide "Check again": both taps are where Arm home stood.
        ("W-ALARM-NEWKEY", flow(*AWAY, BACK_AS("disarmed"), CHECK(["Arm home", 0.5], ["Arm home", 0.5]), NEWKEY("armHome", "drawn", "held"), WAIT_DRAWN("Arm home")),
         expect("drawn", all=["Arm home"], quiet=True))]),
    ("alarm-own-arm", "testDoubleTapOwnArm", {}, [
        ("W-ALARM-NEWKEY", flow(*OWN_ARM, HOUSE(ALARM, "armed_home"), dict(WHEN_READ, picture=True), dict(NEWKEY("disarm", "drawn", "held"), arm=ALARM, list=True), WAIT_DRAWN(DISARM)),
         expect("drawn", all=[DISARM], quiet=True))]),
    ("alarm-siren", "testDoubleTapSiren", {}, [
        ("W-ALARM-NEWKEY", flow(*OWN_ARM, HOUSE(ALARM, "triggered"), WHEN_REDRAWN, dict(NEWKEY("disarm", "drawn", "always"), arm=ALARM, list=True)),
         ONE("alarm_control_panel.alarm_disarm", ALARM, count=1))]),
    ("alarm-double-arrow", "testDoubleTapArrow", {"haPatch": {ALARM: {"state": "armed_home"}}}, [
        # The arrow is in no place: the Disarm its read brings goes through at once. 0.3 s between the two taps here, not 0.4: from the
        # driver's call to Hearth's first sign of the tap it takes 0.29 to 0.36 s more, and with 0.4 Hearth had the tap by 0.86 to 0.94 s after the
        # drawing began (2026-12-25), too close to the 0.9 s.
        ("W-ALARM-NEWKEY", flow(*AWAY, BACK_AS("armed_home"), dict(CHECK(["Check again", 0.5], [DISARM, 0.5], 0), apart=0.3), NEWKEY("disarm", "drawn", "always")),
         ONE("alarm_control_panel.alarm_disarm", ALARM, count=1)),
        # "Check again" at one end of the panel, Disarm at the other: the same place all the same.
        ("W-ALARM-NEWKEY", flow(*AWAY, BACK_AS("armed_home"), dict(CHECK([DISARM, 0.2], [DISARM, 0.8]), apart=0.3), NEWKEY("disarm", "drawn", "held"), WAIT_DRAWN(DISARM)),
         expect("drawn", all=[DISARM], quiet=True))]),
    # The row's own "Check again", after a command nobody answered: the house has done it by now, so the key its read brings does the opposite.
    # The worse direction of each: Unlock, Open.
    ("lock-double-check", "testDoubleTapCheckDoor", {"haPatch": unlocked}, [
        ("W-ALARM-NEWKEY", flow(TAP("Lock Front Door"), WAIT(33), SENT("lock.lock"), REST, HOUSE(LOCK, "locked"), TWICE("Check again Front Door"),
                                NEWKEY("unlock", "drawn", "held"), WAIT_DRAWN("Unlock Front Door")),
         expect("drawn", all=["Unlock Front Door"], quiet=True))]),
    # The garage's Close is answered, and from then on the garage says it is closing (this case's own seed): at the end of its 60 s the card says
    # "No answer from the garage · Check again". Said "open" by then, it would rightly say "Garage didn't close · Try again" (red, 2026-12-25).
    # Only once "Check again" is drawn does the garage say closed. If Hearth reads it by itself before the first tap, "Check again" is gone:
    # red ("target not found") or NOT PROVEN, and no fault of the app.
    ("garage-double-check", "testDoubleTapCheckGarage", {"haPatch": {GARAGE: {"state": "open"}}, "afterService": {CLOSE: {GARAGE: {"state": "closing"}}}}, [
        ("W-ALARM-NEWKEY", flow(TAP("Close Garage"), WAIT(63), SENT("cover.close_cover"), REST, WAIT_DRAWN("Check again Garage"), HOUSE(GARAGE, "closed"), TWICE("Check again Garage"),
                                NEWKEY("open", "drawn", "held"), WAIT_DRAWN("Open Garage")),
         expect("drawn", all=["Open Garage"], quiet=True))]),
]
# A Disarm nobody answered (QA-500): the home goes away with the command, so every read after it fails too, and the panel says "Check again". Once a
# later reading shows the alarm still on, its key is Disarm again; that never sends by itself. The words stand here only.
DISARM_NO_ANSWER_YET = "^No answer from the alarm yet\\.$"   # the whole text: "No answer from the alarm" alone is the line without a good reading. To the eye "No answer yet"
DISARM_SAYS = {"waitLabels": [DISARM_NO_ANSWER_YET]}   # never waitText: the rail's line is one element with a label of its own, no text
DISARMED_ONCE = SENT("alarm_control_panel.alarm_disarm")
CHECK_PANEL = {"tapNth": ["Check again", 1]}   # 0 is the header's arrow. No second one drawn: the panel doesn't say "Check again", and the case is red
# A case's Disarm nobody answered stays in Hearth's store when Hearth is started again with the same home. Each case takes away what the one before left, then has the card read
# (the home is back by then: every case that posts a stage ends with the group's seed). So these cases don't show what a real leftover command does.
FRESH_ALARM = [REST, {"alarmRecord": "clear"}, {"tapNth": ["Check again", 0]}, WAIT(5), WAIT_DRAWN(DISARM)]
DISARM_UNANSWERED = [*FRESH_ALARM, STUB(serviceMode="down", haPatch={ALARM: {"state": "armed_home"}}), TAP(DISARM), WAIT(26)]
DISARM_IS_BACK = [*DISARM_UNANSWERED, BACK_AS("armed_home"), CHECK_PANEL, WAIT_DRAWN(DISARM), DISARM_SAYS, WAIT(1.5), DISARMED_ONCE]
ONE_DISARM = ONE("alarm_control_panel.alarm_disarm", ALARM, count=1)
OFF_NOW = expect("drawn", all=["Arm home"], absent=["Disarm, ", "Try again: Disarm", "Check again: ", "No answer from the alarm"], quiet=True)   # not "Disarm": the state is "Disarmed"
DISARM_BACK = [
    # Two methods: six cases of one would launch the app more than 12 times. Without the fix the first method's three are red, and the second's c and e; only b is green.
    ("alarm-disarm-back", "testDisarmBack", [
        # a1: the reading brings Disarm back and sends nothing; one tap, over 1.1 s after it was seen, sends one.
        ("W-ALARM-DISARM-BACK", flow(*DISARM_IS_BACK, TAP_AGAIN(DISARM, "No answer yet", "Disarm"), NEWKEY("disarm", "drawn", "free")), ONE_DISARM),
        # a2: the siren starts while the panel says "Check again". Disarm is tapped as soon as it is seen: a refusal is red at any age.
        ("W-ALARM-DISARM-BACK", flow(*DISARM_UNANSWERED, DISARMED_ONCE, BACK_AS("triggered"), CHECK_PANEL, WAIT_DRAWN(DISARM), TAP_AGAIN(DISARM, "triggered", "No answer yet", "Disarm"), NEWKEY("disarm", "drawn", "sends")), ONE_DISARM),
        # d: the same from the record TestFlight 101 left behind, which has no end time.
        ("W-ALARM-DISARM-BACK", flow(*FRESH_ALARM, STUB(ha=500, haPatch={ALARM: {"state": "armed_home"}}), {"tapNth": ["Check again", 0]}, WAIT(5), {"alarmRecord": "write"}, BACK_AS("armed_home"), CHECK_PANEL,
                                     WAIT_DRAWN(DISARM), DISARM_SAYS, WAIT(1.5), {"alarmRecord": "stands"}, SENT(), TAP(DISARM)), ONE_DISARM)]),
    ("alarm-disarm-guards", "testDisarmBackGuards", [
        # b: the read fails again. The second look finds the panel's "Check again" still there; both only read.
        ("W-ALARM-DISARM-BACK", flow(*DISARM_UNANSWERED, DISARMED_ONCE, CHECK_PANEL, WAIT(6), CHECK_PANEL), expect("reads")),
        # c: it reads off: Arm, no Disarm.
        ("W-ALARM-DISARM-BACK", flow(*DISARM_UNANSWERED, DISARMED_ONCE, BACK_AS("disarmed"), CHECK_PANEL, WAIT_DRAWN("Arm home")), OFF_NOW),
        # e: Disarm is back, then the first one takes effect after all and the card hasn't read it. The tap finds it off and sends nothing.
        ("W-ALARM-DISARM-BACK", flow(*DISARM_IS_BACK, HOUSE(ALARM, "disarmed"), TAP_AGAIN(DISARM, "No answer yet", "Disarm"), {"unreadBefore": ALARM}, WAIT_DRAWN("Arm home")), OFF_NOW)]),
]
# The Thermostat's row of choices, tapped in its first second (QA-253): the second tap of a double tap on Mode or Fan. The app logs no drawing of
# this card, so the row's age counts from the read its first tap makes: the row can't be older. A choice sent all the same is WRONG
# whenever it comes; the step names the command (`sent`) so that it is this case's own red and not another's. The row opens only after a read, a save and
# a redraw, so the second tap is made blind, 0.25 s after that read (from 0.4 s on it isn't made: it could end too late), at the place of Off, and of On: never on the choice in effect, which would send
# nothing anyway. The row is still open after the refusal; it closes by itself after 20 s. `list`: the card's whole list goes into the result.
# "Set fan to On" has no stored card list yet (main's one exception, 2026-12-24). Its source is the app's code and its unit test
# (ThermostatInlinePickerTests.testAccessibilityNamesTheActionOfEachChip). No step taps it by its name; not found is red. The home is proven
# to be the stand-in before the first tap (`standIn`), and the second tap proven to have fallen inside its key (`lands`, `landed`).
CHOICE = lambda service, lands: {"newKey": "choice", "after": "drawn", "want": "held", "service": service, "said": "STEP choice.double-tap", "entity": HALLWAY, "sent": [service], "list": True, "lands": lands}
CHOICE_TWICE = lambda key, share: [TAP(key), {"tapWhenRead": [key, share], "entity": HALLWAY, "delay": 0.25, "sinceTap": True}]
THERMO_DOUBLE_TAPS = [
    (f"thermo-double-{kind}", f"testDoubleTap{kind.capitalize()}", {}, [
        ("W-THERMO-NEWCHOICE", flow(REST, {"standIn": HALLWAY}, *CHOICE_TWICE(key, share), CHOICE(service, lands), WAIT_DRAWN(other), {"landed": True}), expect("drawn", all=["Raise heat setpoint, now "], quiet=True))])
    # Mode's second tap falls on Off, whose name no stored list has: any choice of a mode will do there, and the result says which it was.
    for kind, key, share, service, other, lands in (("mode", "Mode, Heat", 0.5, "climate.set_hvac_mode", "Set mode to Cool", "^Set mode to "),
                                                     ("fan", "Fan, Auto", 0.85, "climate.set_fan_mode", "Set fan to On", "^Set fan to On$"))]


def door_cases(rows, said, never, line):
    armed = [TAP("Arm home"), WAIT(26), dict({"rows": rows, "waitLabels": [said]}, **({"never": never} if never else {})), SENT(ARM_HOME)]
    return [("W-ALARM-DOOR", flow(*armed, {"tapText": line, "atRest": True}), expect("noop")),
            ("W-ALARM-RETRY", flow(*armed, TAP(RETRY_ARM_HOME)), ONE(ARM_HOME, ALARM))]


# LA-21-KEEP a second time: the first got no answer. The brain is asked for that request first, and gets it again under the same id only if it
# doesn't know it. The app says "No answer" 15 s after the tap (`ackWindow`), and repeats the request for 5 minutes.
KEEP_ONCE = [TAP("Keep charging"), WAIT(18), {"waitKey": "Keep charging", "within": 60}]
KEEP_AGAIN = {
    "lost": [("LA-21-KEEP", flow(*KEEP_ONCE, SENT("still"), TAP("Keep charging")), expect("sends", command="still", again="still", posts=2))],
    "hidden": [("LA-21-KEEP", flow(*KEEP_ONCE, SENT("still"), {"reveal": True}, TAP("Keep charging")), expect("reads", again="still", posts=1))],
}
STATE_ALONE = {"lock-jammed", "garage-double-open", "garage-double-old"}
WIDGET_STATES = [
    # (id, gallery, family, marker, seed extras, cases)
    ("alarm-unconfirmed", "Home Alarm", "medium", "Front door", {}, [
        ("W-ALARM-RETRY", flow(TAP("Arm home"), WAIT(26), SENT("alarm_control_panel.alarm_arm_home"), TAP(RETRY_ARM_HOME)),
         ONE("alarm_control_panel.alarm_arm_home", ALARM))]),
    ("alarm-noanswer", "Home Alarm", "medium", "Front door", {"serviceMode": "fail"}, [
        ("W-ALARM-CHECK", flow(TAP("Arm home"), WAIT(26), SENT("alarm_control_panel.alarm_arm_home"), TAP("Check again: Arm home")), expect("reads"))]),
    ("alarm-working", "Home Alarm", "medium", "Front door", {"serviceMode": "hang"}, [
        ("W-ALL-WORKING", flow(TAP("Arm home"), WAIT(1.5), SENT("alarm_control_panel.alarm_arm_home"), {"tapText": "^Working…"}), working(ring=False))]),   # the arm keys have no ring
    ("alarm-nodoor", "Home Alarm", "medium", "No door selected", {"args": ["-tapMatrixNoDoor"]}, [
        ("W-ALARM-NODOOR", flow({"tapKey": "^No door selected"}), expect("opensApp", screen="widgetPage"))]),
    ("lock-held", "Home Alarm", "medium", "Front door", {"haPatch": unlocked}, [
        ("W-LOCK-LOCK", flow(TAP("Lock Front Door")), ONE("lock.lock", LOCK, count=1)),   # its own case: the card is locked where the discovery runs
        ("W-LOCK-CHECK", flow(TAP("Lock Front Door"), WAIT(33), SENT("lock.lock"), TAP("Check again Front Door")), expect("reads")),
        ("W-ALL-WORKING", flow(TAP("Lock Front Door"), WAIT(1.5), SENT("lock.lock"), {"tapText": "^Locking…$"}), working(ring=False, line=LOCK_LINE))]),   # only the word since 2026-12-23: no ring, no seconds; the line's words change at 3 s
    ("lock-jammed", "Home Alarm", "medium", "Front door", {}, [
        ("W-LOCK-UNLOCK", flow(TAP("Unlock Front Door")), ONE("lock.unlock", LOCK, count=1)),
        ("W-LOCK-RETRY", flow(TAP("Unlock Front Door"), WAIT(2), STUB(haPatch={LOCK: {"state": "jammed"}}),
                              WAIT_DRAWN("Try again, Unlock Front Door"), SENT("lock.unlock"),   # offered for 30 s only (unlockRetryWindow)
                              TAP("Try again, Unlock Front Door")), ONE("lock.unlock", LOCK))]),
    ("garage-moving", "Home Alarm", "medium", "Front door", {}, [
        ("W-GARAGE-STOP", flow(TAP("Open Garage"), WAIT(2.5), SENT("cover.open_cover"), TAP("Stop Garage")), ONE("cover.stop_cover", GARAGE)),
        ("W-GARAGE-CHECK", flow(TAP("Open Garage"), WAIT(63), SENT("cover.open_cover"), TAP("Check again Garage")), expect("reads"))]),
    ("garage-double-open", "Home Alarm", "medium", "Front door", {}, [
        ("W-GARAGE-DOUBLETAP", QUICK("Open Garage", "cover.open_cover"), ONE("cover.open_cover", GARAGE, count=1)),
        ("W-GARAGE-STOP", SOON("Open Garage", "cover.open_cover"), ONE("cover.stop_cover", GARAGE, count=1)),
        ("W-GARAGE-STOP", REAL_STOP("Open Garage", "cover.open_cover"), ONE("cover.stop_cover", GARAGE))]),
    ("garage-double-close", "Home Alarm", "medium", "Front door", {"haPatch": {GARAGE: {"state": "open"}}}, [
        ("W-GARAGE-DOUBLETAP", QUICK("Close Garage", "cover.close_cover"), ONE("cover.close_cover", GARAGE, count=1)),
        ("W-GARAGE-STOP", SOON("Close Garage", "cover.close_cover"), ONE("cover.stop_cover", GARAGE, count=1)),
        ("W-GARAGE-STOP", REAL_STOP("Close Garage", "cover.close_cover"), ONE("cover.stop_cover", GARAGE))]),
    # An old card (QA-269): drawn while the garage was open, shut since, not drawn again. Neither tap may send, least of all Open.
    ("garage-double-old", "Home Alarm", "medium", "Front door", {"haPatch": {GARAGE: {"state": "open"}}}, [
        ("W-GARAGE-OLDCARD", flow(REST, STUB(haPatch={GARAGE: {"state": "closed"}}), TWICE("Close Garage"), REFUSED("open", missed=[]), {"waitDrawn": "Open Garage"}),
         expect("drawn", all=["Shut"], quiet=True)),
        ("W-GARAGE-OLDCARD", flow(REST, STUB(haPatch={GARAGE: {"state": "closed"}}), TWICE("Close Garage"), REFUSED("open", missed=[]), {"waitDrawn": "Open Garage"}, WAIT(1.5), SENT(), TAP("Open Garage")),
         ONE("cover.open_cover", GARAGE, count=1))]),
    # "Check again" turning into Disarm under the finger (QA-273): armed, the home gone and back; 0 is the header's ↻, 1 the key.
    ("alarm-double-check", "Home Alarm", "medium", "Front door", {"haPatch": {ALARM: {"state": "armed_home"}}}, [
        ("W-ALARM-NEWKEY", flow(*ALARM_BACK, NEWKEY("disarm", "drawn", "held"), WAIT_DRAWN(DISARM)), expect("drawn", all=[DISARM], quiet=True)),
        ("W-ALARM-NEWKEY", flow(*ALARM_BACK, NEWKEY("disarm", "drawn", "held"), WAIT_DRAWN(DISARM), WAIT(1.5), SENT("checkPlugs"), TAP(DISARM), NEWKEY("disarm", "drawn", "free")),
         ONE("alarm_control_panel.alarm_disarm", ALARM, count=1))]),
    ("thermo-choices", "Thermostat", "medium", "Hallway", {}, [
        ("W-THERMO-CHOICE", flow(TAP("Mode, Heat"), WAIT(2.5), MARK, TAP("Set mode to Cool")), ONE("climate.set_hvac_mode", HALLWAY, mode="cool")),
        ("W-ALL-DISABLED", flow(STUB(ha=500), {"tapNth": ["Check again", 0]}, WAIT(5), SENT("checkPlugs"), {"tapText": "^Raise heat setpoint, .*, unavailable$", "atRest": True}),
         expect("noop"))]),
    ("thermo-failed", "Thermostat", "medium", "Hallway", {"serviceMode": "fail"}, [
        ("W-THERMO-FAILED", flow({"tapKey": "^Raise heat setpoint"}, WAIT(5), SENT("climate.set_temperature"), {"tapText": "^Home Assistant replied 500$", "atRest": True}),
         expect("noop"))]),
    ("thermo-small-lit", "Thermostat", "small", "Hallway", {}, [
        ("W-THERMO-LITKEY", flow({"tapText": "^Heat(, on)?$", "atRest": True}), expect("noop"))]),
    ("thermo-xxxl", "Thermostat", "medium", "Hallway", {"contentSize": "accessibility-extra-extra-extra-large"}, [
        ("W-THERMO-XXXL", key("Open Thermo readings and controls"), expect("opensApp", screen="thermostat"))]),
    ("car-xxxl", "Car", "medium", "Stargate", {"contentSize": "accessibility-extra-extra-extra-large"}, [
        ("W-CAR-XXXL", flow({"tapKey": "^Stargate\\. .*Open this widget's saved readings"}), expect("opensApp", screen="car")),
        ("W-CAR-XXXL-REFRESH", {"kind": "none"}, expect("drawn", all=["Check again", "Open Tesla"]))]),
    ("car-settings", "Car", "medium", "Stargate", {"ha": 404}, [
        ("W-CAR-SETTINGS", key("Open Settings"), expect("opensApp", screen="widgetPage"))]),
    ("tiles-unavailable", "Favourites", "medium", "Coffee", {"haPatch": {"switch.coffee_maker": {"state": "unavailable"}}}, [
        ("W-TILE-UNAVAIL", flow({"tapText": "^Coffee maker(, Unavailable)?$", "atRest": True}), expect("noop"))]),
    ("quick-unavailable", "Quick", "medium", "Movie", {"haPatch": {"script.movie_time": {"state": "unavailable"}}}, [
        ("W-TILE-UNAVAIL", flow({"tapText": "^Movie time(, Unavailable)?$", "atRest": True}), expect("noop"))]),
    ("lights-unavailable", "Lights", "medium", "Kitchen", {}, [
        ("W-ALL-DISABLED", flow({"tapText": "^Previous page, unavailable$", "atRest": True}), expect("noop")),
        ("W-LIGHTS-UNAVAIL", flow(STUB(ha=500), {"tapNth": ["Check again", 0]}, WAIT(5), SENT("checkPlugs"), {"tapText": "^Kitchen(, Unavailable)?$", "atRest": True}),
         expect("noop")),
        ("W-ALL-DISABLED", flow({"tapText": "^Next page, unavailable$", "atRest": True}), expect("noop"))]),
    # #296: a second tap while the tile says "Turning off…" sends nothing (the tile is no key then, #290). The house confirms after the pending time
    # (lightPendingTTL, 10 s) is over, and the second tap must come before that, or it is a new tap.
    ("lights-pending", "Lights", "medium", "Kitchen", {"confirmAfter": 20}, [
        # The second tap must send nothing, so the catcher's count has to say that it arrived: a read is no witness, as the
        # light's own step has the widget redrawn at its end (QA-390).
        ("W-LIGHTS-TILE-PENDING", flow(TAP("Kitchen, On · 80%"), {"tapPending": "Kitchen, Turning off…", "within": 9.0}),
         ONE("light.turn_off", "light.kitchen", count=1))]),
    ("lights-double", "Lights", "medium", "Kitchen", {}, [
        ("W-LIGHTS-TILE-PENDING", flow(TWICE("Bedroom, Off")), ONE("light.turn_on", "light.bedroom", count=1, turns=True, tile="Bedroom, Off"))]),
    # Every greyed key of the Thermostat (QA-223): on an old reading, and while a command runs. Nothing sent, Hearth not opened.
    ("thermo-greyed", "Thermostat", "medium", "Hallway", {}, [
        ("W-ALL-DISABLED", flow(*OLD_READING, {"tapText": f"^{word}$", "atRest": True}), expect("noop"))
        for word in ("Lower heat setpoint, .*, unavailable", "Mode(, .*, control unavailable)?", "Fan(, .*, control unavailable)?", "Resume(, control unavailable)?")]),
    ("thermo-greyed-working", "Thermostat", "medium", "Hallway", {"serviceMode": "hang"}, [
        ("W-ALL-DISABLED", flow({"tapKey": "^Raise heat setpoint"}, WAIT(1.5), SENT("climate.set_temperature"), {"tapText": "^Lower heat setpoint, .*, unavailable$"}),
         expect("noop"))]),
    # The tiles' own steps (#307, QA-41): one command for each start, however often the tile is tapped. A failed tile keeps its
    # words for 5 min, so the groups that leave them there tap different tiles; a leftover would fail the next case, not pass it.
    ("fav-double", "Favourites", "medium", "Coffee", {}, [
        ("W-TILE-RUNNING", flow(TWICE("Coffee maker, Off"), TILE_USED), ONE("switch.turn_on", "switch.coffee_maker", count=1, turns=True, tile="Coffee maker, Off"))]),
    ("fav-running", "Favourites", "medium", "Coffee", {"serviceMode": "hang"}, [
        ("W-TILE-RUNNING", flow(TAP("Coffee maker, Off"), {"tap": "Coffee maker, Turning on…", "within": 9.0}, TILE_USED), ONE("switch.turn_on", "switch.coffee_maker", count=1))]),
    ("fav-noanswer", "Favourites", "medium", "Coffee", {"serviceMode": "fail"}, [
        ("W-TILE-UNCONFIRMED", flow(TAP("Guest mode, Off"), WAIT(3), SENT("input_boolean.turn_on"), TAP("Guest mode, No answer · Check again")), expect("reads")),
        # The same key when its tap can't be written down (40ec928c): still only a read.
        ("W-TILE-UNCONFIRMED", flow(TAP("Guest mode, Off"), WAIT(3), SENT("input_boolean.turn_on"), STUB(serviceMode="fail", tileRecord="locked"),
                                    TAP("Guest mode, No answer · Check again"), {"appSaid": ["TileRun", "tile tap not recorded"]}), expect("reads"))]),
    ("fav-notsent", "Favourites", "medium", "Coffee", {"serviceMode": "refuse"}, [
        ("W-TILE-NOTRUN", flow(TAP("Corner lamp, Off"), WAIT(3), SENT("light.turn_on"), STUB(), TAP("Corner lamp, Not sent · Try again")),
         ONE("light.turn_on", "light.corner_lamp", count=1, turns=True, tile="Corner lamp, Off"))]),
    ("quick-double", "Quick", "medium", "Movie", {}, [
        ("W-TILE-RUNNING", flow(TWICE("Movie time, Never run"), TILE_USED), ONE("script.turn_on", "script.movie_time", count=1))]),
    ("quick-running", "Quick", "medium", "Movie", {"serviceMode": "hang"}, [
        ("W-TILE-RUNNING", flow(TAP("Good night, Never run"), {"tap": "Good night, running", "within": 9.0}, TILE_USED), ONE("script.turn_on", "script.good_night", count=1))]),
    ("quick-notconfirmed", "Quick", "medium", "Movie", {"serviceMode": "fail"}, [
        ("W-TILE-UNCONFIRMED", flow(TAP("All lights off, Never run"), WAIT(8), SENT("script.turn_on"), STUB(), TAP("All lights off may have run; not confirmed.")),
         ONE("script.turn_on", "script.all_lights_off", count=1))]),
    ("quick-notrun", "Quick", "medium", "Movie", {"serviceMode": "refuse"}, [
        ("W-TILE-NOTRUN", flow(TAP("Clean floor, Never run"), WAIT(4), SENT("script.turn_on"), STUB(), TAP("Clean floor, Didn't run · Try again")),
         ONE("script.turn_on", "script.clean_floor", count=1))]),
    # At its limit "+" can't be used; one step down and it is a real key again, whose first tap acts.
    # The widget's reads end within 0.2 s of the send, before the stub reports 94, so a re-check reads it.
    ("thermo-limit", "Thermostat", "medium", "Hallway", {"haPatch": {HALLWAY: {"attributes": {"temperature": 95}}}}, [
        ("W-ALL-DISABLED", flow({"tapText": "^Raise heat setpoint, now 95°, unavailable$", "atRest": True}), expect("noop")),
        ("W-THERMO-STEP", flow({"tapKey": "^Lower heat setpoint, now 95°$"}, WAIT(1), STUB(haPatch={HALLWAY: {"attributes": {"temperature": 94}}}),
                               {"tapNth": ["Check again", 0]}, WAIT(5), SENT("climate.set_temperature"), {"tapKey": "^Raise heat setpoint, now 94°$"}), ONE("climate.set_temperature", HALLWAY, temperature=95.0, count=1))]),
    # A second tap while the first one's command runs: the home must hold that command, or it is over in 0.1 s. iOS redraws
    # no widget while its action runs, so the key isn't greyed: the app refuses the tap. One command in all (73, once).
    ("thermo-working", "Thermostat", "medium", "Hallway", {"serviceMode": "hang"}, [
        ("W-THERMO-SECOND", flow({"tapHeld": "^Raise heat setpoint, now 72°$", "service": "climate/set_temperature",
                                  "refusal": "Climate heatUp not started: the store refused the operation"}),
         ONE("climate.set_temperature", HALLWAY, temperature=73.0, count=1))]),
    ("thermo-limit-low", "Thermostat", "medium", "Hallway", {"haPatch": {"climate.hallway": {"attributes": {"temperature": 45}}}}, [
        ("W-ALL-DISABLED", flow({"tapText": "^Lower heat setpoint, now 45°, unavailable$", "atRest": True}), expect("noop"))]),
    # The Lights widget's page keys, in a home with 14 lights ("big": lit first, then by name; 6 to a medium page, 10 to a
    # large one). A page is kept until other lights are lit, so each group has its own lit set, and a page left from before
    # fails its case untapped. No page key sends anything.
    ("lights-page-next", "Lights", "medium", "Kitchen", {"home": "big"}, [
        ("W-LIGHTS-PAGE", flow(*PAGES(), TAP("Next page")), expect("inPlace", all=["Corner lamp, Off", "Nursery, Off"]))]),
    ("lights-page-back", "Lights", "medium", "Kitchen", LIT("attic"), [
        ("W-LIGHTS-PAGE", flow(*PAGES("Corner lamp, Off"), TAP("Previous page")), expect("inPlace", all=["Kitchen, On", "Previous page, unavailable"]))]),
    ("lights-page-last", "Lights", "medium", "Kitchen", LIT("bedroom"), [
        ("W-LIGHTS-PAGE", flow(*PAGES("Corner lamp, Off"), NEXT_AFTER("Corner lamp, Off")), expect("inPlace", all=["Office, Off", "Studio, Off", "Next page, unavailable"]))]),
    ("lights-page-end", "Lights", "medium", "Kitchen", LIT("cellar"), [
        ("W-ALL-DISABLED", flow(*PAGES("Corner lamp, Off", "Studio, Off"), {"tapText": "^Next page, unavailable$", "atRest": True}), expect("noop"))]),
    # A light on page 2, once and twice: its own command only. Lit, it moves to page 1 and the card goes back there, so
    # another light comes under the finger.
    ("lights-page-tile", "Lights", "medium", "Kitchen", LIT("den"), [
        ("W-LIGHTS-TILE", flow(*PAGES("Corner lamp, Off"), TAP("Corner lamp, Off")), ONE("light.turn_on", "light.corner_lamp", count=1, turns=True, tile="Corner lamp, Off"))]),
    ("lights-page-double", "Lights", "medium", "Kitchen", LIT("garden"), [
        ("W-LIGHTS-TILE-PENDING", flow(*PAGES("Corner lamp, Off"), TWICE("Corner lamp, Off")), ONE("light.turn_on", "light.corner_lamp", count=1, turns=True, tile="Corner lamp, Off"))]),
    ("lights-page-large", "Lights", "large", "Kitchen", {"home": "big"}, [
        ("W-LIGHTS-PAGE", flow(*PAGES(), TAP("Next page")), expect("inPlace", all=["Laundry, Off", "Studio, Off", "Next page, unavailable"]))]),
    # QA-270: a script answered late (5 s). Its first drawing after the end still rests 3 s, so a tap on it sends nothing. The
    # end is no earlier than 5 s after the first tap, so a tap within 8 s of that one is inside the rest.
    # quick-late proves no second run around a late end, not the 3 s after it: "running" reads the same before and after the end.
    # Those 3 s are proven by quick-late-fail only, whose words appear after the end.
    ("quick-late", "Quick", "medium", "Movie", {"serviceMode": "late"}, [
        ("W-TILE-RUNNING", flow(TAP("Movie time, Never run"), WAIT_DRAWN("Movie time, running"), {"readAfter": "script.turn_on"}, WAIT(0.5), {"tap": "Movie time, running", "within": 8.0}, TILE_USED),
         ONE("script.turn_on", "script.movie_time", count=1))]),
    ("quick-late-fail", "Quick", "medium", "Movie", {"serviceMode": "late-fail"}, [
        ("W-TILE-UNCONFIRMED", flow(TAP("All lights off, Never run"), WAIT_DRAWN("All lights off may have run; not confirmed."), {"tap": "All lights off may have run; not confirmed.", "within": 8.0}, TILE_USED),
         ONE("script.turn_on", "script.all_lights_off", count=1))]),
    # The large page's way back. Here, at the end, so no earlier group moves to another method.
    ("lights-page-large-back", "Lights", "large", "Kitchen", LIT("attic"), [
        ("W-LIGHTS-PAGE", flow(*PAGES("Studio, Off"), TAP("Previous page")), expect("inPlace", all=["Kitchen, On", "Corner lamp, Off", "Previous page, unavailable"]))]),
]

# --- near a key (section 6e, QA-177) ---------------------------------------------------------------
# A reading, stamp or title beside a key is tapped at its point closest to that key; the free space around the
# key at set distances (2 pt is the middle of the 4 pt two safety keys keep between them); and the key just
# inside its own edges. Distances are from the key's touch frame.
NOTHING = expect("noop", noReads=True)   # not even a re-read: beside ↻ that is the thing to catch
READINGS = expect("opensApp", screen="thermostat")   # F-105 Q13: the square's room readings are the link (nothing sent)


SIDES, FULL_SWEEP = ["above", "below", "left", "right"], [2, 7, 11, 15]
ANY_KEY = "."


def reading(row, keys, e, places=("above", "beside", "below"), words=".", links=False):
    least = 2 if "|" in keys and "?!" not in keys else 1   # a rule that names two keys needs both on the card
    return {"mode": "reading", "row": row, "keys": keys, "least": least, "reading": words, "places": list(places), "within": 20, "links": links, "expect": e}


def facing(row, words, most, **more):
    """Points along the side of each text that faces a key near it, not only the closest one: what iOS gives to a key
    depends on the exact point (2026-12-23: a tap on the Alarm card's stamp unlocked at one x and not 10 pt beside it)."""
    return {"mode": "facing", "row": row, "keys": ANY_KEY, "reading": words, "places": ["above", "beside", "below"], "within": 15, "most": most, **more, "expect": NOTHING}


def sweep(keys, distances, sides=None):
    return {"mode": "sweep", "row": "W-NEAR-SWEEP", "keys": keys, "distances": distances, "sides": sides or SIDES, "expect": NOTHING}


def edges(keys, e, sides=None):
    return {"mode": "edges", "row": "W-NEAR-EDGE", "keys": keys, "sides": sides or SIDES, "centre": False, "expect": e}


TIME_WORDS = r"^[0-9]{1,2}:[0-9]{2}\s[AP]M$"
STAMP_WORDS = r"^(Checked|Checking|[0-9]{1,2}:[0-9]{2}\s[AP]M)$"
OTHER_WORDS = r"^(?!Checked$|Checking$|[0-9]{1,2}:[0-9]{2}\s[AP]M$)"
# On every card: the stamp against every key near it (measured on main: a tap on Lights' time switched the
# "Porch" tile, 11.8 pt below), then every other text (title, rail, row, notice) against every key near it.
HEADER = [reading("W-NEAR-STAMP", ANY_KEY, NOTHING, words=STAMP_WORDS)]
TEXTS = HEADER + [reading("W-NEAR-TEXT", ANY_KEY, NOTHING, words=OTHER_WORDS)]
FACES = [facing("W-NEAR-STAMP", STAMP_WORDS, 6), facing("W-NEAR-TEXT", OTHER_WORDS, 3)]
# The strip that unlocked was under 10 pt wide (x 274 and 304 didn't): over the Alarm card's keys the time is tapped every
# 3 pt, and its middle, where it unlocked, five times; on Lights, where the middle switched "Porch", three times.
def spots(sid):
    if sid.startswith("Alarm"): return [facing("W-NEAR-STAMP", TIME_WORDS, 15, spacing=3, middle=5)]
    return [facing("W-NEAR-STAMP", TIME_WORDS, 3, middle=3)] if sid.startswith("Lights") else []
ALARM_SENDS = lambda service: sends("alarm_control_panel." + service, call(".", "alarm_control_panel." + service, ALARM))
LIGHT_TILES, FAV_TILES, QUICK_TILES = [(LIGHT_MATCH, LIGHT_SENDS)], [(FAV_MATCH, FAV_SENDS)], [(QUICK_MATCH, QUICK_SENDS)]


def near_state(gallery, family, marker, identity, keys, rules, seed=None, safety=False, hides=()):
    """`hides`: what this card must not draw; with it, it is another card and nothing is tapped."""
    return {"seed": dict({"gallery": gallery, "family": family, "marker": marker}, **(seed or {})), "identity": identity,
            "keys": keys, "rules": rules, "safety": safety, "hides": list(hides)}


# Patterns over a widget's request, its path and the template it asks for (PlannedReads.swift). A card not named here waits for any widget's.
OWN_READ = {"Home Alarm": "^/api/states/alarm_control_panel\\.", "Thermostat": "^/api/states/climate\\.", "Lights": "^/api/template .*states\\.light",
            "Favourites": "^/api/states/(switch|fan|input_boolean)\\.", "Quick": "^/api/states/script\\."}


def near_card(sid):
    """What a near group's card must and must not draw before any tap."""
    return dict({"identity": NEAR[sid]["identity"]}, **({"hides": NEAR[sid]["hides"]} if NEAR[sid]["hides"] else {}))


NEAR = {
    "Alarm": near_state("Home Alarm", "medium", "Front door", ["^Arm home$"], [
        ("^Unlock Front Door$", sends("lock.unlock", call(".", "lock.unlock", LOCK))), ("^Open Garage$", sends("cover.open_cover", call(".", "cover.open_cover", GARAGE))),
        ("^Arm home$", ALARM_SENDS("alarm_arm_home")), ("^Arm away$", ALARM_SENDS("alarm_arm_away"))], HEADER + [
        reading("W-NEAR-LOCK", "^Unlock Front Door$", NOTHING, ["beside"]),
        reading("W-NEAR-GARAGE", "^Open Garage$", NOTHING, ["beside"]),
        reading("W-NEAR-ARM", "^Arm (home|away)$", NOTHING, ["above"])], safety=True),
    "AlarmArmed": near_state("Home Alarm", "medium", "Front door", ["^Disarm$"], [
        ("^Lock Front Door$", sends("lock.lock", call(".", "lock.lock", LOCK))), ("^Close Garage$", sends("cover.close_cover", call(".", "cover.close_cover", GARAGE))),
        ("^Disarm, Disarm$", ALARM_SENDS("alarm_disarm"))], [   # said twice: QA-239; its fix changes this name
        reading("W-NEAR-LOCK", "^Lock Front Door$", NOTHING, ["beside"]),
        reading("W-NEAR-GARAGE", "^Close Garage$", NOTHING, ["beside"]),
        reading("W-NEAR-ARM", "^Disarm, Disarm$", NOTHING, ["above"])],
        {"haPatch": {LOCK: {"state": "unlocked"}, GARAGE: {"state": "open"}, ALARM: {"state": "armed_away"}}}, safety=True),
    # The garage under way since before the card was drawn: its key is Stop, and no command of the run's own is pending.
    "AlarmMoving": near_state("Home Alarm", "medium", "Front door", ["^Stop Garage$"], [
        ("^Stop Garage$", sends("cover.stop_cover", call(".", "cover.stop_cover", GARAGE)))], [
        reading("W-NEAR-GARAGE", "^Stop Garage$", NOTHING, ["beside"])], {"haPatch": {GARAGE: {"state": "opening"}}}, safety=True),
    "AlarmOneDoor": near_state("Home Alarm", "medium", "Front door", ["^Unlock Front Door$"], [
        ("^Unlock Front Door$", sends("lock.unlock", call(".", "lock.unlock", LOCK)))], [
        reading("W-NEAR-LOCK", "^Unlock Front Door$", NOTHING, ["beside"]),
        reading("W-NEAR-ARM", "^Arm (home|away)$", NOTHING, ["above"])], {"args": ["-tapMatrixNoGarage"]}, safety=True, hides=["Garage"]),
    "AlarmOneDoorUnlocked": near_state("Home Alarm", "medium", "Front door", ["^Lock Front Door$"], [
        ("^Lock Front Door$", sends("lock.lock", call(".", "lock.lock", LOCK)))], [
        reading("W-NEAR-LOCK", "^Lock Front Door$", NOTHING, ["beside"])],
        {"args": ["-tapMatrixNoGarage"], "haPatch": {LOCK: {"state": "unlocked"}}}, safety=True, hides=["Garage"]),
    "ThermoSmall": near_state("Thermostat", "small", "Hallway", ["^Raise heat to, now "], [
        ("^Lower heat to", STEP_SENDS), ("^Raise heat to", STEP_SENDS)], [
        reading("W-NEAR-THERMO-S", "^(Lower|Raise) heat to", READINGS, ["above"], "Hallway|Bedroom|°", links=True),
        reading("W-NEAR-THERMO-SET", "^(Lower|Raise) heat to", NOTHING, ["beside"]),
        reading("W-NEAR-BUSY", "^Set ", NOTHING, ["beside"], "^(Heat|Cool|Auto|Off)(, on)?$", links=True)]),
    "ThermoMedium": near_state("Thermostat", "medium", "Hallway", ["^Raise heat setpoint, now "], [
        ("^Lower heat setpoint", STEP_SENDS), ("^Raise heat setpoint", STEP_SENDS)], TEXTS + [
        reading("W-NEAR-THERMO-SET", "^(Lower|Raise) heat setpoint", NOTHING, ["beside"]),
        reading("W-NEAR-THERMO-SET", "^(Mode|Fan|Resume)", NOTHING, ["above"])]),
    "LightsMedium": near_state("Lights", "medium", "Kitchen", ["^Lights( ›)?$", "^Check again$"], LIGHT_TILES, TEXTS),
    "LightsLarge": near_state("Lights", "large", "Kitchen", ["^Lights( ›)?$", "^Check again$"], LIGHT_TILES, TEXTS),
    "FavouritesMedium": near_state("Favourites", "medium", "Coffee", ["^Favourites$"], FAV_TILES, TEXTS),
    "FavouritesLarge": near_state("Favourites", "large", "Coffee", ["^Favourites$"], FAV_TILES, TEXTS),
    "QuickMedium": near_state("Quick", "medium", "Movie", ["^Quick actions$"], QUICK_TILES, TEXTS),
    # Their keys open another app or only read again; a tap beside them must do neither.
    "CarMedium": near_state("Car", "medium", "Stargate", ["^Open Tesla$"], [], TEXTS),
    "ActivityMedium": near_state("Activity", "medium", "Activity", ["^Activity$", "^Check again$"], [], TEXTS),
    "ActivityLarge": near_state("Activity", "large", "Activity", ["^Activity$", "^Check again$"], [], TEXTS),
    "BatteriesMedium": near_state("Batteries", "medium", "Batteries", ["^Batteries$", "^Check again$"], [], TEXTS),
    "FavouritesUnavailable": near_state("Favourites", "medium", "Coffee", ["^Favourites$"], [], [
        reading("W-NEAR-TILE", "^(?!Check again)", NOTHING, words="^Coffee maker(, Unavailable)?$")],
        {"haPatch": {"switch.coffee_maker": {"state": "unavailable"}}}),
    "QuickUnavailable": near_state("Quick", "medium", "Movie", ["^Quick actions$"], [], [
        reading("W-NEAR-TILE", "^(?!Check again)", NOTHING, words="^Movie time(, Unavailable)?$")],
        {"haPatch": {"script.movie_time": {"state": "unavailable"}}}),
}
# ChargePoint's own card, on the stages whose keys send: an offer, a place in line, charging, nothing joined.
NEAR_CP = ["01-joined-no-place", "04-offer", "23-charging", "B-idle"]
# A key whose command runs is inert, and beside it another device's key is live: a second tap on the first, at its
# point closest to the live key, must not send that key's command.
NEAR_TEXT = lambda text, key: {"tapTextNear": [text, key]}
NEAR_WORKING = [
    ("W-NEAR-WORKING", flow(TAP("Lock Front Door"), WAIT(1.5), SENT("lock.lock"), NEAR_TEXT("^Locking…$", "^Open Garage$")),
     expect("busy", all=["Locking…"])),
    ("W-NEAR-WORKING", flow(TAP("Arm home"), WAIT(1.5), SENT("alarm_control_panel.alarm_arm_home"), NEAR_TEXT("^Working…", "^Open Garage$")),
     expect("busy", all=["Working…"]))]
# ChargePoint's question reaches down to its keys: on main a tap 1 to 6 pt above one ran it (joinAuto, 2026-12-23).
# Tapped on the open question, which must be open and unchanged before and after.
def question(key, title, keys):
    return [("CPB-STEP-TEXT", flow(TAP(key), STEP_OPEN(title, *keys), {"tapText": f"^{re.escape(title)}$", "above": {"key": k, "pt": pt}}), expect("noop"))
            for pt in (1, 2, 5) for k in keys]


NEAR_QUESTIONS = {"B-idle": question("Join", "Join the waitlist?", ["Auto-run", "Cancel", "Join"]), "01-joined-no-place": question("Leave", "Tap Leave again to give up your place", ["Not yet", "Leave"])}
# ChargePoint's moving and waiting parts near a key that sends (ae372f's list, 2026-12-23; repeats as a1d5375 set them). A tap on one sends and
# opens nothing, and an open question stays. Proof runs only. SPOT: a point of the card ("card", pt from its corner), `up` pt over a key's upper
# edge at `along` of its width ("over"), or the countdown's last digit, 1 pt inside its lower edge ("digit").
SPOT = lambda **at: {"tapSpot": at}
ON_CLOCK = SPOT(card=[78, 85], clock=True)   # the rail countdown's last digit: the engine taps only if its frame is there
def clock_asks(key, answer, *words):   # twice (a1d5375's rule for a clock): on the open question, which stays
    return [("CPW-ALL-RAIL", flow(TAP(key), STEP_OPEN(*words, "Not yet", answer), ON_CLOCK), expect("busy", all=["Not yet", answer]))] * 2
CP_JOIN_OPEN = [TAP("Join"), STEP_OPEN("Join the waitlist?", "Auto-run", "Cancel", "Join")]
CP_SPOTS = {
            # Above Try again once the join failed, as `question` above its keys. The step closes by itself: then the case fails.
            ("B-idle", "QuestionFailed", "fail"): [("CPB-STEP-TEXT", flow(TAP("Join"), WAIT(1.6), TAP("Join"), WAIT(9), {"waitText": FAILED_AS("join")}, WAIT_DRAWN("Try again"), SENT("join"),
                                                        STEP_OPEN("Couldn't join", "Try again", "Cancel"), {"tapText": FAILED_AS("join"), "above": {"key": "Try again", "pt": pt}}), expect("noop")) for pt in (1, 2, 5)],
            # The title alone keeps the waiting look (QA-381): its point nearest a key, on the open question and while the answer waits. One
            # joinAuto alone shows nothing there (a second press is answered "busy"), so the engine wants the catcher's one more too.
            ("B-idle", "QuestionTitle", None): [("CPB-STEP-TEXT", flow(*CP_JOIN_OPEN, {"tapText": "^Join the waitlist\\?$", "nearestTo": "Auto-run"}), expect("noop"))] * 2,
            ("B-idle", "QuestionWaits", "slow"): [
                ("CPB-STEP-TEXT", flow(TAP("Join"), WAIT(1.6), TAP("Auto-run"), WAIT(1.5), NEAR_TEXT("^Join the waitlist\\?$", "^Auto-run$|…$")), expect("sends", command="joinAuto", count=1, exact=True)),
                # "Confirming with ChargePoint…" with its running seconds (from 10 s after the tap), all along its lower edge.
                ("CPB-STEP-LOADING", flow(TAP("Join"), WAIT(4), {"tapWaiting": {"match": "^Auto-run$", "after": 14, "caught": True, "along": "^Confirming with ChargePoint…", "every": 12}}),
                 expect("sends", command="joinAuto", count=1, exact=True))],
            # The ring before "Accepting…": 13 pt wide, 5 pt from the word.
            ("04-offer", "RingSpots", "slow"): [("CPW-13-WORKING", flow(TAP("Accept now"), WAIT(1.6), TAP("Accept now"), WAIT(3), SENT("accept"), {"tapText": RUNS_AS("accept"), "leftOf": 11.5}), working(ring=True))] * 2,
            ("21-not-charging", "ClockSpots", None): [("CPW-ALL-RAIL", flow(WAIT(5), ON_CLOCK), expect("busy", all=["Keep charging"]))] * 2,
            # The countdown beside every other key that sends: the open questions, and "unplugged", where Keep charging sends at once.
            ("04-offer", "ClockAsks", None): clock_asks("Accept now", "Accept now", "Tap Accept now again to confirm") + clock_asks("Snooze", "10 min", "Snooze for how long?"),
            ("07-offer-no-snoozes", "ClockLeave", None): clock_asks("Leave", "Leave", "Tap Leave again to give up your place"),
            ("19-snoozed", "ClockRejoin", None): clock_asks("Rejoin", "Rejoin", "Tap Rejoin again to go back in line"),
            ("21-not-charging", "ClockDone", None): clock_asks("I'm done", "I'm done"),
            ("22-unplugged", "ClockUnplugged", None): [("CPW-ALL-RAIL", flow(WAIT(5), ON_CLOCK), expect("busy", all=["Keep charging"]))] * 2,
            # The ring beside Keep charging's own word while it runs. QA-382: the widget says "Working…", the Live Activity "Keeping on…"; until
            # that is fixed either is taken here. Not part of the ChargePoint proof (coordinator, 2026-12-23): no command key is beside it.
            ("21-not-charging", "KeepRing", "slow"): [("CPW-ALL-WORKING", flow(TAP("Keep charging"), WAIT(3), SENT("still"), {"tapText": "^(Working|Keeping on)…$", "leftOf": 11.5}), working(ring=True))] * 2}
# The island's bar is 3 pt high: its middle is 25.5 pt over the keys (the line and two gaps between them), 21.5 with "Tap again" in the line's place.
ALONG = (0.2, 0.5, 0.8)
def bar_spots(before, key, up, still):
    return [("DI-X-ALL-TEXT", flow(*before, SPOT(over=key, up=up, along=x)), expect("busy", all=still)) for x in ALONG]
ISLAND_SPOTS = {("07-offer-no-snoozes", "Leave"): bar_spots([TAP("Leave"), WAIT(5)], "Leave", 25.5, ["Leave", "Not yet"]),
                ("04-offer", "Accept"): bar_spots([TAP("Accept now"), WAIT(5)], "Accept now", 25.5, ["Accept now", "Not yet"]),
                ("04-offer", "TapAgain"): bar_spots([TAP("Accept now"), WAIT(0.15), EARLY_AT("Snooze"), WAIT(5)], "Accept now", 21.5, ["Accept now", "Not yet"]),
                # Each length of the snooze has its own key under the bar: over the middle of each.
                ("04-offer", "Snooze"): [("DI-X-ALL-TEXT", flow(TAP("Snooze"), WAIT(5), SPOT(over=k, up=25.5, along=0.5)), expect("busy", all=["10 min", "Not yet"])) for k in ("10 min", "30 min", "60 min")],
                ("19-snoozed", "Rejoin"): bar_spots([TAP("Rejoin"), WAIT(5)], "Rejoin", 25.5, ["Rejoin", "Not yet"]),
                ("21-not-charging", "Done"): bar_spots([TAP("I'm done"), WAIT(5)], "I'm done", 25.5, ["I'm done", "Not yet"]),
                ("22-unplugged", "Unplugged"): bar_spots([WAIT(5)], "Keep charging", 25.5, ["Keep charging"]) + [("DI-X-ALL-TEXT", flow(WAIT(5), SPOT(digit=True)), expect("busy", all=["Keep charging"]))] * 2,
                # Beside the camera (QA-426: a tap at 169,36 opened ChargePoint's details), then the controls: blank space far from it, and no tap at all.
                ("04-offer", "Camera"): [("DI-X-ALL-BLANK", flow(WAIT(5), *([SPOT(card=at)] if at else [])), expect("busy", all=["Accept now", "Snooze"]))
                                         for at in ([155, 22], [155, 22], [219, 22], [186, 76], None)],
                ("21-not-charging", "Keep"): bar_spots([WAIT(5)], "Keep charging", 25.5, ["Keep charging"]) + [("DI-X-ALL-TEXT", flow(WAIT(5), SPOT(digit=True)), expect("busy", all=["Keep charging"]))] * 2}
# A waiting Lights tile is no key, and it stands 6 pt from its neighbours: a tap in its middle or by an edge sends nothing more.
TILE = lambda **o: flow({"tapTile": dict({"name": "Kitchen"}, **o)})
LIT_AGAIN, OUT = "Kitchen, On", "Kitchen, Off"   # how its key's label begins
LIGHTS_ONLY = lambda: expect("sends", service="light.", entity="light.kitchen", count=1, exact=True)   # one for each time it was made to wait
# QA-390: a tap waits up to 0.8 s for its light; one that changed by then is shown at once, else the tile says "Turning off…". Unanswered it
# waits 10 s, then its key says "No answer", or what was read since. The old state as a key before that is a fault (half a second is the reading's).
UNANSWERED = dict(ends=["Kitchen, No answer", LIT_AGAIN], notBefore=9.5, back=LIT_AGAIN, silent=True)
# Home Assistant takes the command and shows the change far too late.
NEAR_WAITING = [("W-LIGHTS-TILE-PENDING", TILE(over=over, again=over == "inside", **UNANSWERED), LIGHTS_ONLY()) for over in ("right", "below", "inside")]
LIGHT_ROW = lambda tile, expected=None: ("W-LIGHTS-TILE-PENDING", tile, expected or LIGHTS_ONLY())
NEAR_ANSWERED = {"Answered": (dict(confirmAfter=1), [LIGHT_ROW(TILE(waits=False, back=OUT, limit=8, again=True))] * 3),   # about when the tap's own redraw reads: "Turning off…" may or may not show
                 "Late": (dict(confirmAfter=5), [LIGHT_ROW(TILE(back=OUT, limit=9.5, again=True))] * 3),
                 # One tap on the tile while it waits, just before the light answers: the catcher's, and the result still comes in time.
                 "LateTapped": (dict(confirmAfter=5), [LIGHT_ROW(TILE(once=4.2, back=OUT, limit=9.5, again=True))])}
NEAR_LIGHT_ENDS = {"Quick": ({}, [LIGHT_ROW(TILE(turns=3, direct=True, limit=8))]),
                   "Refused": ({"serviceMode": "refuse"}, [LIGHT_ROW(TILE(waits=False, refused=True, back=LIT_AGAIN, again=True))]),
                   # A 500 doesn't say that nothing was switched, and a held answer says nothing: both wait to the end. The command's request gives up
                   # after 10 s (HaClient), and only then is the redraw asked for, so its key may come later than "No answer", which stands ready.
                   "ServerError": ({"serviceMode": "fail"}, [LIGHT_ROW(TILE(again=True, limit=20, watch=5, **UNANSWERED))]),
                   "NoAnswer": ({"serviceMode": "hang"}, [LIGHT_ROW(TILE(again=True, limit=20, watch=5, **UNANSWERED))]),
                   "Two": (dict(confirmAfter=3), [LIGHT_ROW(flow({"tapTwoTiles": {"names": ["Kitchen", "Porch"], "within": 0.8, "limit": 15}}), expect("sends", service="light.", entities=["light.kitchen", "light.porch"], count=2, exact=True))] * 2),
                   "Turns": ({}, [LIGHT_ROW(TILE(turns=12, limit=9.5))])}   # under the 10 s after which a tile gives up
# The stamp while its look is really waiting: the garage's command gets no answer yet (stub "hang"), and the time is tapped at
# the middle of its lower edge, over Unlock, where it unlocked. Only the garage's own command may be sent.
NEAR_HELD = [("W-NEAR-STAMP", flow({"tapWaiting": {"match": "^Open Garage$", "text": TIME_WORDS, "after": after, "caught": True}}),
              expect("sends", service="cover.open_cover", entity=GARAGE, count=1, exact=True)) for after in (1.5, 3, 5)]
# The stamp while its card's own reload waits: "Checked" has no waiting look any more (2026-12-23; its time switched a light and unlocked a
# door while it had one). ↻ is tapped, the brain and Home Assistant answer no read for 6 s, and the time is tapped in that wait, at the
# middle of its lower edge: one reload, nothing sent, nothing opened. Every card that prints the stamp; over Unlock, Lock and Porch, which it
# switched, also at its point nearest that key, at once and a second later (a34adc's first taps on the fix, the same points).
RELOAD_KEY = "^Check again$"
READ_HOLD = 6
NEAREST = {"04-offer": RELOAD_KEY, "Alarm": "^Unlock Front Door$", "AlarmArmed": "^Lock Front Door$", "LightsMedium": "^Porch"}
def stamp_waits(seed, nearest=None):
    held = STUB(readHold=READ_HOLD, **({"id": seed["stage"]} if "stage" in seed else {}), **({"haPatch": seed["haPatch"]} if "haPatch" in seed else {}))
    taps = [(after, {}) for after in (0.1, 1.5, 4)] + [(after, {"toward": nearest}) for after in (0.1, 1) if nearest]   # s after the tap on ↻ returned
    return [("W-NEAR-STAMP", flow(held, {"tapWaiting": dict({"match": RELOAD_KEY, "text": TIME_WORDS, "after": after, "caught": True, "held": True}, **toward)}), expect("reads")) for after, toward in taps]
NEAR_STAMPED = ["Alarm", "AlarmArmed", "ThermoMedium", "LightsMedium", "LightsLarge", "FavouritesMedium", "FavouritesLarge", "QuickMedium", "CarMedium", "ActivityMedium", "ActivityLarge", "BatteriesMedium"]
NEAR_STAMPED_CP = ["04-offer", "B-idle"]
# What lies beside a key must leave the key its own edge: ↻ beside the stamp, the answers under the question.
INSIDE = lambda key, side: {"tapInside": {"key": key, "side": side}}
NEAR_INSIDE = [("CPB-JOINSTEP-CANCEL", flow(TAP("Join"), WAIT(1.6), INSIDE("Cancel", "above")), expect("closes")),
               ("CPB-JOINSTEP-AUTORUN", flow(TAP("Join"), WAIT(1.6), INSIDE("Auto-run", "above")), expect("sends", command="joinAuto", count=1)),
               ("CPB-JOINSTEP-JOIN", flow(TAP("Join"), WAIT(1.6), INSIDE("Join", "above")), expect("sends", command="join", count=1)),
               ("CPB-ALL-REFRESH", flow(INSIDE("Check again", "left")), expect("reads"))]
# While Hearth's own garage command runs. Its row drew a moving bar and running seconds, and the front door's row seconds, until 2026-12-23:
# taps there armed the home (x 198, 270 and 176), so both are gone, and the same places are tapped without them: the row's bottom edge and
# where the seconds were. The card's own catcher takes every tap, and only the first command is ever sent. `shows` is how the row says that
# its command runs, never something that moves: the Stop key ("stop"), or the pressed key's word ("locking"). `up` is measured from the key
# below: the arm keys are drawn at 124.3 (the bottom edge is 6.7 pt over them, the seconds' lower edge was 10.9), the garage's key is
# reported at 80.7. The bottom edge is tapped up to Stop's area, which is Stop's own (NEAR_STOP).
def moving(key, command, entity, after, below, up, across, shows, place):
    return ("W-NEAR-MOVING", flow({"tapWaiting": {"match": key, "after": after, "caught": True, "over": below, "up": up, "across": across, "shows": shows, "place": place}}),
            expect("sends", service=command, entity=entity, count=1, exact=True))


# A leak comes at a moment as well as at a place: 3 to 4 s and 11 to 12 s after the command, and at 26 s, as measured on the old
# build. So the bottom edge is tapped every 3 pt in both directions, each in its own opening, and again at 31 s.
ODD, EVEN = list(range(1, 134, 6)), list(range(4, 134, 6))
DENSE = [ODD, EVEN, ODD[::-1], EVEN[::-1]]
FIRST, LAST = 2.5, 31                                     # s after the first tap returned, as on the old build
LINE = sorted([*range(8, 126, 6), 34, 120]) + [122, 124, 126]            # the seconds' lower edge, and again at its end towards the garage's key
SIDE = list(range(4, 134, 12))                             # 2 pt over and under the bottom edge's line
def garage_moving(key, command, below):
    return [moving(key, command, GARAGE, FIRST, below, up, SIDE, "stop", "bottom edge") for up in (4.7, 8.7)] + [moving(key, command, GARAGE, FIRST, below, 6.7, xs, "stop", "bottom edge") for xs in DENSE] + [moving(key, command, GARAGE, LAST, below, 6.7, [128, 56] * 9, "stop", "bottom edge")] + [moving(key, command, GARAGE, FIRST, below, 10.9, xs, "stop", "seconds") for xs in (LINE, LINE[::-1])]
def lock_moving(key, command):
    return [moving(key, command, LOCK, 3.5, "Garage$", 8.7, list(range(-127, -8, 8)), "locking", "seconds"), moving(key, command, LOCK, 3, "Garage$", 21.9, [11, 13, 15] * 2, "locking", "busy word"), moving(key, command, LOCK, 3, "Garage$", 21.9, [-28, -22, -17] * 2, "locking", "before the word")]
def rail_moving(key, command):   # one door: the rail itself says how the step goes
    return [("W-NEAR-MOVING", flow({"tapWaiting": {"match": key, "after": 3.5, "caught": True, "along": "Waiting for|Confirming| front door…$"}}),
             expect("sends", service=command, entity=LOCK, count=1, exact=True))]
# A garage that can't stop (Home Assistant says it opens and closes only): its key's place then says "Opening…" or "Closing…", a word and no key.
NO_STOP = {GARAGE: {"attributes": {"supported_features": 3}}}
def no_stop_moving(key, command):   # `up` below 0: inside the key that was there, from its own upper edge
    return [moving(key, command, GARAGE, 3, key, up, [6, 14, 22, 30, 38, 46], "no stop", "busy word") for up in (-8, -20)]
OPENING, CLOSING = ("^Open Garage$", "cover.open_cover", "^Arm home$"), ("^Close Garage$", "cover.close_cover", "^Disarm")
def again(x, up, place, run=OPENING):   # three openings of 20 taps on a point that leaked: on the old build every such opening leaked, so openings count, not taps (review of 2026-12-23)
    return [moving(run[0], run[1], GARAGE, FIRST, run[2], up, [x] * 20, "stop", place)] * 3
LANDS = 0.5   # s from `after` to the tap itself, counted from the first tap's command (measured on main 2026-12-23: 0.45 to 0.55)
EARLY = 4   # up to here the bar may not be drawn yet, though a tap there leaked (3.0 s; the bar came at 3.8 s at the earliest, main 2026-12-23)
EARLY_LANDS = 0.15   # there the tap comes straight after its wait: 2.61, 3.18 and 3.68 s after the command for `after` 2.5, 3 and 3.5 (2026-12-23)
def early(case, t):   # ...so there the engine proves that the row's words had begun to change and at which second the tap landed (review of 2026-12-23)
    if t <= EARLY:
        case[1]["steps"][0]["tapWaiting"].update(lands=t, after=round(t - EARLY_LANDS, 2))
    return case
def single(x, up, place, at, run=OPENING):   # one tap an opening, `at` seconds after the first (a tap returns 1 s after it)
    return [early(moving(run[0], run[1], GARAGE, round(t - LANDS, 2), run[2], up, [x], "stop", place), t) for t in at]
LEAKS = [(56, 6.7, "bottom edge", (11, 11.5, 12)), (128, 6.7, "bottom edge", (3, 3.5, 4)), (34, 10.9, "seconds", (11.7, 12, 12.3))]   # and the seconds they leaked at
LATER = (128, 6.7, "bottom edge", (25.7, 26, 26.3))
# The card's own planned changes: its line gets other words at 3 s and ticks from 10 s, a redraw with no tap before it. Tapped on and around both.
AT_TEN = (9.8, 10, 10.2, 10.4, 10.6)
NEAR_STAMP_AT = [early(("W-NEAR-STAMP", flow({"tapWaiting": {"match": "^Open Garage$", "text": TIME_WORDS, "after": round(t - LANDS, 2), "caught": True}}),
                        expect("sends", service="cover.open_cover", entity=GARAGE, count=1, exact=True)), t) for t in (3, 3.2, 10, 10.2, 11.5)]
NEAR_MOVING = {
    ("Alarm", "GarageRuns"): garage_moving("^Open Garage$", "cover.open_cover", "^Arm home$"), ("AlarmArmed", "GarageRuns"): garage_moving("^Close Garage$", "cover.close_cover", "^Disarm"),
    ("Alarm", "LockRuns"): lock_moving("^Unlock Front Door$", "lock.unlock"), ("AlarmArmed", "LockRuns"): lock_moving("^Lock Front Door$", "lock.lock"),
    ("AlarmOneDoor", "RailRuns"): rail_moving("^Unlock Front Door$", "lock.unlock"), ("AlarmOneDoorUnlocked", "RailRuns"): rail_moving("^Lock Front Door$", "lock.lock"),
    ("Alarm", "Again198"): again(*LEAKS[0][:3]), ("Alarm", "Again270"): again(*LEAKS[1][:3]), ("Alarm", "Again176"): again(*LEAKS[2][:3]),
    **{("Alarm", f"Single{x + 142}" + ("Late" if at[0] > 20 else "")): single(x, up, place, at) for x, up, place, at in LEAKS + [LATER]},
    # Over Disarm: on the old build all nine openings disarmed the home, from 11 s nearly everywhere and at the bar's right end from 3 s.
    ("AlarmArmed", "Again180"): again(38, 6.7, "bottom edge", CLOSING), ("AlarmArmed", "Again272"): again(130, 6.7, "bottom edge", CLOSING),
    ("AlarmArmed", "Single180"): single(38, 6.7, "bottom edge", (11, 11.5, 12), CLOSING), ("AlarmArmed", "Single272"): single(130, 6.7, "bottom edge", (3, 3.5, 4), CLOSING),
    ("Alarm", "SingleAtTen"): single(56, 6.7, "bottom edge", AT_TEN), ("Alarm", "SingleAtTenLine"): single(34, 10.9, "seconds", AT_TEN),
    ("Alarm", "SingleAtThree"): single(128, 6.7, "bottom edge", (2.8, 3, 3.2)) + single(34, 10.9, "seconds", (3, 3.2)), ("Alarm", "SingleStamp"): NEAR_STAMP_AT,
}
# The keys in and under that row still act: Stop (live, with its ring) in its middle, on its ring, just inside each side of its area
# and at its lower edge (x 294); the arm keys just inside their upper edge.
RUNS = lambda key, command: [TAP(key), WAIT(4), SENT(command)]
BESIDE = lambda key, **at: {"tapInside": dict({"key": key, "beside": "stop"}, **at)}
STOPS = expect("sends", service="cover.stop_cover", entity=GARAGE, count=1, exact=True)
NEAR_STOP = [("W-NEAR-EDGE", flow(*RUNS("Open Garage", "cover.open_cover"), BESIDE("Stop Garage", **at)), STOPS)
             for at in ({}, {"side": "above"}, {"side": "below"}, {"side": "left"}, {"side": "right"}, {"at": [0.28, 0.98]}, {"at": [0.22, 0.53]})]
NEAR_ARM_TOP_EDGE = [("W-NEAR-EDGE", flow(*RUNS("Open Garage", "cover.open_cover"), BESIDE(key, side="above")), expect("sends", service="alarm_control_panel." + service, entity=ALARM, count=1, exact=True))
                   for key, service in (("Arm home", "alarm_arm_home"), ("Arm away", "alarm_arm_away"))]
NEAR_DISARM_TOP_EDGE = [("W-NEAR-EDGE", flow(*RUNS("Close Garage", "cover.close_cover"), BESIDE("Disarm, Disarm", side="above")), expect("sends", service="alarm_control_panel.alarm_disarm", entity=ALARM, count=1, exact=True))]
NEAR_PASSES = 5   # every reading, edge and sweep can run this often; near_proof.py picks how often each must


# The cards with a lock, garage, alarm or thermostat key, and Lights: tapped on the fix before it merges.
NEAR_GATE = ["Alarm", "AlarmArmed", "AlarmMoving", "AlarmOneDoor", "AlarmOneDoorUnlocked", "ThermoSmall", "ThermoMedium", "LightsMedium", "LightsLarge"]
NEAR_GATE_READINGS = 3
NEAR_GATE_SWEEP = [2, 11]   # the middle of the safety gap, and just inside the reach measured on main (12 pt sent, 16 didn't); 7 is in every full run
# One point on main for each card the probe of 2026-12-22 hadn't shown sending (it had: medium Lights, small Thermostat).
NEAR_ON_MAIN = {"Alarm": "^Unlock Front Door$", "AlarmOneDoor": "^Unlock Front Door$", "ThermoMedium": "^Raise heat setpoint", "LightsLarge": "^Kitchen, "}
# A tap on the empty space over a tile must cost no read later either: the log is watched for 35 s after it, past the 30 s
# in which a widget asked to read again before #290's da5b4a48. One point on one Lights and one Favourites card.
NEAR_IDLE = {"LightsMedium": "^Kitchen, ", "FavouritesMedium": "^Coffee maker, "}
IDLE_WATCH = 35


# The keys that take taps around their drawing (QA-177, `NearAreas`): 1 pt inside each side of its planned area and at the
# middle of the frame iOS reports, a key acts once; 2 pt outside, in the gap that is nobody's, nothing does; the points
# past that gap are the neighbour's own, 1 pt inside its area. {state: [(name, its keys' indices, keys whose gaps are tapped)]}
GROWN = {"Alarm": [("Door", [0], [RELOAD_KEY, "^Unlock Front Door$"]), ("Garage", [1], ["^Open Garage$"]), ("ArmHome", [2], ["^Arm home$"]), ("ArmAway", [3], ["^Arm away$"])],
         "AlarmOneDoor": [("Door", [0], [RELOAD_KEY, "^Unlock Front Door$"])], "ThermoMedium": [("Steps", [0, 1], [RELOAD_KEY, "^(Lower|Raise) heat setpoint"])],
         "AlarmArmed": [("Door", [0], ["^Lock Front Door$"]), ("Garage", [1], ["^Close Garage$"]), ("Disarm", [2], ["^Disarm, Disarm$"])],
         "AlarmMoving": [("Garage", [0], ["^Stop Garage$"])], "AlarmOneDoorUnlocked": [("Door", [0], ["^Lock Front Door$"])]}


def unusable(keys):
    """QA-223: a key at its limit: in all of its planned area nothing acts and nothing opens."""
    return dict(edges(keys, NOTHING), row="W-ALL-DISABLED", centre=True, unusable=True)


def grown(keys, e):
    return dict(edges(keys, e), reported=True)


def near_groups():
    """[(method, group id, state, rules, proofOnly)]. A full run taps every reading once, one 7 pt sweep and two
    edges per key. The rest is the proof's (proofOnly, run by --only, chosen by near_proof.py): the readings
    again; per key its edges and its whole sweep, NEAR_PASSES times; and, for main, where a sweep may send at
    every point, the safety keys' sweep one side a method (a sent alarm command costs two of its twelve launches)."""
    out = []
    for sid, st in NEAR.items():
        def add(name, rules, proof=True):
            out.append((f"testNear{sid}{name}", f"near:{sid}{':' + name if name else ''}", sid, rules, proof))
        keys = st["keys"]
        add("", st["rules"] + [sweep(k, [7]) for k, _ in keys], False)
        for i in range(0, len(keys), 2):
            add(f"Edges{i // 2}", [edges(k, e, ["above", "below"]) for k, e in keys[i:i + 2]], False)
        for n in range(2, NEAR_PASSES + 1):
            add(f"P{n}", st["rules"])
        for i, (k, e) in enumerate(keys):
            for n in range(1, NEAR_PASSES + 1):
                add(f"Key{i}SweepP{n}", [sweep(k, FULL_SWEEP)])
                add(f"Key{i}EdgesP{n}", [edges(k, e)])
            if st["safety"]:
                for side in SIDES:
                    add(f"Key{i}Sweep{side.capitalize()}", [sweep(k, FULL_SWEEP, [side])])
        # Before the merge (near_proof.py plan gate, coordinator 2026-12-22): on the fix nothing sends beside a key,
        # so the readings three times and every key's sweep fit one method.
        if sid in NEAR_GATE: add("Gate", st["rules"] * NEAR_GATE_READINGS + [sweep(k, NEAR_GATE_SWEEP) for k, _ in keys])
        if sid in NEAR_IDLE: add("Idle", [dict(sweep(NEAR_IDLE[sid], [2], ["above"]), expect=dict(NOTHING, quietFor=IDLE_WATCH))])
        for name, inside, gaps in GROWN.get(sid, []):
            add(f"Grown{name}", [sweep(k, [2]) for k in gaps] + [grown(*keys[i]) for i in inside])
        add("Faces", FACES)
        if spots(sid): add("Spots", spots(sid))
        # On main no key grows: the point is measured from the key as drawn.
        if sid in NEAR_ON_MAIN: add("OnMain", [dict(sweep(NEAR_ON_MAIN[sid], [4], ["above"]), drawn=True)])
    return out


# --- deep links (section 7): the system opens the URL; the landing is asserted ---------------------
DEEP = [
    ("DL-LIGHTS", "hearth://lights", expect("opensApp", screen="allLights")),
    ("DL-DETAILS", "hearth://chargepoint-details", expect("opensApp", screen="chargePointDetails", absentText="isn't set up on this iPhone")),
    ("DL-EXCLUDED", "hearth://chargepoint-excluded", expect("opensApp", screen="chargePointPage")),
    ("DL-HOME", "hearth://home", expect("opensApp", screen="chargePointPage")),   # #298, Home Assistant connected
    ("DL-THERMO", "hearth://thermostat-readings/unavailable", expect("opensApp", screen="thermostat", absentText="Live tab")),
    ("DL-CAR", "hearth://car-readings/unavailable", expect("opensApp", screen="car")),
    ("DL-BRAIN", "hearth://brain-page", expect("opensUrl", url="https://127.0.0.1")),
]

# --- the app (section 8): taps from Home on the stub's demo house ---------------------------------
A = lambda *steps, **opts: dict(flow(*steps), **opts)   # an app flow; opts: args (launch), stage, background
TYPED = "Zq"   # in no word the app draws
SWIPE_DOWN = {"sheetDown": "Cancel"}
RENAMED = lambda *steps: A({"appTap": "Rename"}, {"type": ["Widget name", TYPED]}, *steps, args=["-widgetPage", "alarm"])
# #295's other six edit sheets, each with one thing changed: (its steps, what goes with it, what the page behind still says,
# how the app is opened). "Discard" is tapped, so the question was asked. "Keep editing" is the shared question's own, tapped on Rename.
GOODNIGHT, BRAIN = {"args": ["-goodnight"]}, {"link": "bound"}
EDIT_SHEETS = [
    ([{"appTap": "Hours"}, {"appBeside": "Start hour"}, {"appTap": "3 AM"}], ["Start hour", "3 AM"], ["9 PM–5 AM"], GOODNIGHT),
    ([{"appTap": "Arm mode"}, {"appTap": "Home"}], ["Night guards the doors"], ["Night (Home if the panel has no Night)"], GOODNIGHT),
    ([{"appTap": "Keep on"}, {"appTap": "Kitchen"}], ["Keep on at night", "Kitchen"], ["No lights"], GOODNIGHT),
    ([{"appTap": "Home Assistant"}, {"appTap": "Web address"}, {"type": ["Web address", TYPED]}], [TYPED], ["Web address"], {}),
    ([{"appTap": "ChargePoint"}, {"appTap": "Accept offers"}, {"appTap": "In the last 2 minutes"}], ["In the last 2 minutes"], ["Accept offers"], BRAIN),
    ([{"appTap": "ChargePoint"}, {"appTap": "Sign-in"}, {"type": ["Email", TYPED]}], [TYPED, "ChargePoint sign-in"], ["Sign-in"], BRAIN),
]
# The sheet is gone without a question, and the page behind it has the name it had.
RENAME_CLOSED = expect("appAbsent", all=["Discard changes?", "Widget name", TYPED], still=["Home Alarm", "Card style"])
EXCLUDED_BACK = lambda *steps: A({"appTap": "ChargePoint"}, {"appTap": "Excluded chargers"}, {"appSwitch": "HBR7-14"}, MARK,
                                 {"appTapId": "cp.excluded.back"}, *steps, link="bound")
APP_EXTRA = [
    ("APP-HOME-STRIP", A({"appTap": "Alarm"}), expect("opensApp", screen="widgetPage")),
    # Backs the approved substitute: on Debug / the Simulator the footer draws no update control at all.
    ("APP-HOME-UPDATE", A({"wait": 2}), expect("appAbsent", all=["Check for updates"])),
    ("APP-HOME-PULL", A({"wait": 3}, MARK, {"pull": True}), expect("appReads")),
    ("APP-HOME-BANNER", A({"appTap": "Sign in"}, args=["-tapMatrixSignedOut"]), expect("opensApp", screen="reconnect")),
    ("APP-HA-*", A({"appTap": "Home Assistant"}, {"appTap": "Sign-in"}, {"appTap": "Sign out"}),
     expect("appShows", all=["Sign out of Home Assistant?"])),
    ("APP-HA-*", A({"appTap": "Home Assistant"}, MARK, {"appTap": "Check connection"}), expect("appShows", all=["Connection OK"])),
    ("APP-CP-HELP", A({"appTap": "ChargePoint"}, {"appTap": "Help and diagnostics"}), expect("appShows", all=["Copy diagnostics"])),
    ("APP-CP-BRAINPAGE", A({"appTap": "ChargePoint"}, {"appTap": "Hearth Brain page"}),
     expect("opensUrl", url="https://127.0.0.1", safariHost="127.0.0.1")),
    ("APP-CP-OPENCP", A({"stub": {"probe": 503}}, {"appTap": "ChargePoint"}, {"appTap": "Open the ChargePoint app"}),
     expect("opensUrl", url="chargepoint://")),
    ("APP-CPDETAILS", A({"url": "hearth://chargepoint-details"}, {"appTap": "ChargePoint settings"}),
     expect("opensApp", screen="chargePointPage")),
    ("APP-WIDGETPAGE-*", A({"appTap": "Card style"}, args=["-widgetPage", "alarm"]), expect("opensApp", screen="cardStylePage")),
    ("APP-WIDGETPAGE-*", A({"appTap": "Goodnight key"}, args=["-widgetPage", "alarm"]), expect("opensApp", screen="goodnight")),
    ("APP-WIDGETPAGE-*", A({"appTap": "Rename"}, args=["-widgetPage", "alarm"]), expect("appShows", all=["Widget name"])),
    ("APP-GALLERY", A({"appTapId": "plus"}, {"appTap": "Lights"}), expect("opensApp", screen="widgetPage")),
    ("APP-CARDSTYLE", A({"appTap": "Card style"}, MARK, {"appTap": "Colour"}), expect("appNoSend")),
    ("APP-LIGHTS", A({"url": "hearth://lights"}, {"wait": 2}, MARK, {"appSwitch": "Kitchen"}),
     expect("appSends", service="light.turn_off", entity="light.kitchen")),
    ("APP-HIDDEN", A({"appTap": "Hidden lights"}, MARK, {"appSwitch": "Kitchen"}, args=["-widgetPage", "lights"]), expect("appNoSend")),
    ("APP-EVERYDAY-*", A({"appTap": "Routines"}), expect("opensApp", screen="routines")),
    ("APP-EVERYDAY-*", A({"appTap": "Leave-by"}), expect("opensApp", screen="leaveBy")),
    ("APP-EVERYDAY-*", A({"appTap": "Safety alerts"}), expect("opensApp", screen="safetyAlerts")),
    ("APP-PICKS", A({"appTap": "Skip"}, args=["-devicePicks"]), expect("opensApp", screen="home")),
    # #295 (A10, coordinator ruling 2026-12-22): Cancel closes and never asks; a swipe with a changed text asks.
    ("APP-TEXT-DISCARD", RENAMED({"appTap": "Cancel"}), RENAME_CLOSED),
    ("APP-TEXT-DISCARD-ASK", RENAMED(MARK, SWIPE_DOWN), expect("appShows", all=["Discard changes?"])),
    ("APP-TEXT-DISCARD-YES", RENAMED(SWIPE_DOWN, {"wait": 1}, {"appTap": "Discard"}), RENAME_CLOSED),
    ("APP-TEXT-DISCARD-KEEP", RENAMED(SWIPE_DOWN, {"wait": 1}, {"appTap": "Keep editing"}),
     expect("appAbsent", all=["Discard changes?"], still=["Widget name", TYPED])),
    ("APP-WIDGET-REMOVE", A(args=["-widgetPage", "alarm"]), expect("appAbsent", all=["Remove from home screen"])),
    ("APP-GOODNIGHT-ADDALARM", A({"appTap": "Add Alarm"}, args=["-tapMatrixStubOff", "-goodnight"]), expect("opensApp", screen="homeAssistantPage")),   # #301: Home Assistant first while it isn't connected
    ("APP-GOODNIGHT-ADDALARM", A({"appTap": "Add Alarm"}, args=["-goodnight", "-tapMatrixNoAlarm"]), expect("opensApp", screen="widgetPage")),   # connected, no alarm chosen
    *[(row, A(*steps, *end, **how), expect("appAbsent", all=["Discard changes?", *gone], still=still))
      for steps, gone, still, how in EDIT_SHEETS
      for row, end in (("APP-EDIT-CANCEL", [{"appTap": "Cancel"}]), ("APP-EDIT-DISCARD", [SWIPE_DOWN, {"wait": 1}, {"appTap": "Discard"}]))],
    ("APP-SIGNIN-GO", A({"appTap": "Our Home"}, args=["-tapMatrixStubOff", "-haDiscoverFixture", "two"]),
     expect("systemAlert", contains="Wants to Use")),
    ("APP-CPB-*", A({"appTap": "ChargePoint"}, {"appBeside": "Watch-only"}, link="bound"),
     expect("appShows", all=["Let Hearth Brain act on your account?"])),
    ("APP-CPB-*", A({"appTap": "ChargePoint"}, {"appTap": "Excluded chargers"}, link="bound"), expect("appShows", all=["Save"])),
    # #301: with unsaved switches the page has its own Back, and it asks; each answer does what it says.
    ("APP-CPEXCLUDED-BACK", EXCLUDED_BACK(), expect("appShows", all=["Discard changes?"])),
    ("APP-CPEXCLUDED-BACK", EXCLUDED_BACK({"wait": 1}, {"appTap": "Discard"}),
     expect("appAbsent", all=["Discard changes?", "HBR7-14"], still=["Excluded chargers"])),
    ("APP-CPEXCLUDED-BACK", EXCLUDED_BACK({"wait": 1}, {"appTap": "Keep editing"}),
     expect("appAbsent", all=["Discard changes?"], still=["HBR7-14"])),
    # DL-CONFIRM (legacy link; #298): the answer sends; it says nothing when done, and the reason when it failed.
    ("DL-CONFIRM", A({"confirmLink": "join"}, {"wait": 2}, MARK, {"appTap": "Join"}), expect("appSends", command="join", noAlert=True)),
    ("DL-CONFIRM", A({"stub": {"id": "B-idle", "commandMode": "fail"}}, {"confirmLink": "join"}, {"wait": 2}, MARK, {"appTap": "Join"}),
     expect("appSends", command="join", resultAny=["ChargePoint didn't accept it"], wait=20)),
    # DL-HOME (#298): connected is in DEEP; Home Assistant refusing the saved sign-in, and none saved.
    ("DL-HOME", A({"stub": {"id": "B-idle", "ha": 401}}, {"pull": True}, {"wait": 5}, {"url": "hearth://home"}), expect("opensApp", screen="reconnect")),
    ("DL-HOME", A({"url": "hearth://home"}, args=["-tapMatrixSignedOut"]), expect("opensApp", screen="homeAssistantPage")),
    ("APP-HOME-TOAST", A({"wait": 6}, {"appTap": "OK"}, args=["-tapMatrixSignedOut", "-tapMatrixSignInAfter", "3"]),
     expect("appAbsent", all=["widgets live again"])),
    ("N-CP-BRAIN", A({"push": {"aps": {"alert": {"title": "Your turn", "body": "I'll accept your charger at the deadline."},
                                        "thread-id": "cp", "sound": "default"}}}, background=True, stage="04-offer"),
     expect("opensApp", screen="chargePointDetails")),   # #292: every ChargePoint alert opens the details sheet
    # As the app's own alert: by its thread, which CpNotify.post sets on every one (test_cases.sh reads that source).
    ("N-CP-LOCAL", A({"push": {"aps": {"alert": {"title": "Your turn again", "body": "Accept before the deadline."},
                                        "thread-id": "cp", "sound": "default"}}}, background=True, stage="04-offer"),
     expect("opensApp", screen="chargePointDetails")),
    ("N-SAFETY", A({"push": {"aps": {"alert": {"title": "Garage didn't close", "body": "Tap to check"}, "sound": "default"}}},
                   background=True), expect("opensApp", screen="home")),
    # The nine tiles beside the Alarm's in "Your widgets". Every widget's page has the same screen id, so each names
    # words only its own page draws ("Car" alone would also match "Card style"). Nothing sent: every opensApp's rule.
    # ChargePoint is the stub brain's, never an account.
    *[(f"APP-HOME-STRIP-{row}", A({"stripTap": tile}), expect("opensApp", screen="widgetPage", title=only)) for row, tile, only in (
        ("LIGHTS", "Lights", "Hidden lights"),
        ("ACTIVITY", "Activity", "Real changes only, from the last day."),
        ("CAR", "Car", "Tap the widget to open the Tesla app."),
        ("THERMOSTAT", "Thermostat", "Room sensors"),
        ("QUICK", "Quick actions", "Scripts, "),
        ("FAVOURITES", "Favourites", "Tiles, "),
        ("BATTERIES", "Batteries", "Replaceable batteries only"),
        ("CHARGEPOINT", "ChargePoint", "ChargePoint, "))],
    ("APP-HOME-STRIP-ADD", A({"stripTap": "Add"}), expect("opensApp", screen="addWidgetGallery", title="Add a widget")),
]
# APP-SHEETS: every HearthSheet case once (HearthApp wraps each in one Group with `screen.<kind>`, #286):
# its identifier and its own title must be drawn. (Titles read from the views; the debug run confirms.)
SHEET = lambda screen, title, *steps, **opts: (
    "APP-SHEETS", A(*steps, **opts), expect("opensApp", screen=screen, title=title))
APP_SHEETS = [
    SHEET("homeAssistantPage", "Home Assistant", {"appTap": "Home Assistant"}),
    SHEET("chargePointPage", "ChargePoint", {"appTap": "ChargePoint"}),
    SHEET("morningCommute", "Morning commute", {"appTap": "ChargePoint"}, {"appTap": "Morning commute"}),
    SHEET("chargePointDetails", "ChargePoint", {"url": "hearth://chargepoint-details"}),
    SHEET("chargePointConfirm", "Join the waitlist?", args=["-cpConfirm", "join"]),
    SHEET("widgetPage", "Home Alarm", args=["-widgetPage", "alarm"]),
    SHEET("addWidgetGallery", "Add a widget", args=["-addGallery"]),
    SHEET("cardStylePage", "Card style", args=["-cardStyle"]),
    SHEET("routines", "Routines", args=["-routines"]),
    SHEET("leaveBy", "Leave-by", args=["-leaveBy"]),
    SHEET("travelDays", "Travel days", args=["-travelDays"]),
    SHEET("safetyAlerts", "Safety alerts", args=["-safetyAlerts"]),
    SHEET("goodnight", "Goodnight key", args=["-goodnight"]),
    SHEET("devicePicks", "Done", args=["-devicePicks"]),
    SHEET("allLights", "All lights", {"url": "hearth://lights"}),
    SHEET("thermostat", "Thermostat", {"url": "hearth://thermostat-readings/unavailable"}),
    SHEET("car", "Car readings", {"url": "hearth://car-readings/unavailable"}),
    SHEET("reconnect", "Sign in", {"appTap": "Sign in"}, args=["-tapMatrixSignedOut"]),
    SHEET("thermostatReconnect", "Sign in", {"url": "hearth://thermostat-readings/unavailable"}, {"appTap": "Sign in again"},
          args=["-tapMatrixSignedOut"]),
]
APP = [
    ("APP-HOME-CONN", flow({"appTap": "Home Assistant"}), expect("opensApp", screen="homeAssistantPage")),
    ("APP-HOME-ADD", flow({"appTapId": "plus"}), expect("opensApp", screen="addWidgetGallery")),
    ("APP-HOME-LOOK", flow({"appTap": "Card style"}), expect("opensApp", screen="cardStylePage")),
    ("APP-HOME-EVERYDAY", flow({"appTap": "Goodnight key"}), expect("opensApp", screen="goodnight")),
    ("APP-THERMO-SETTINGS", flow({"url": "hearth://thermostat-readings/unavailable"}, {"appTap": "Open Settings"}),
     expect("opensApp", screen="widgetPage")),
]

# Rows not run as Simulator cases, each with why; the record counts them as not passed unless the
# reason is an approved substitute (`substitute: True`) or N/A.
# Rows whose taps expect nothing, judged by what they send, open and redraw, but whose landing is NOT proven: a tap that
# never arrived looks the same (reviews of c7164d63 and 01108bb9). The Lock Screen and the island keep no count of the taps
# their catcher took; a key drawn inert may take its tap itself, so the card's catcher need not count it.
NO_COUNT = {"cp-lock": "the Lock Screen's card keeps no count of the taps its catcher took",
            "cp-island": "the island keeps no count of the taps its catcher took",
            "cp-compact": "the island keeps no count of the taps its catcher took"}
INERT_KEY = "a key drawn inert may take the tap itself, so the card's catcher need not count it"
READS_THEN = "counted, but a read after the tap isn't judged: the flow's own command still runs, or its step has just opened"


def off_key_rows(groups):
    """(row, surface, how) of every tap that expects nothing: "point", "text", "atRest" (a text of a card at rest) or "key"."""
    for g in groups:
        for rule in (g.get("discover") or {}).get("rules", []):
            if rule["expect"].get("outcome", "noop") == "noop": yield rule["row"], g["surface"], "key" if rule.get("type") == "button" else "point"
        for c in g.get("cases", []):
            if c["expect"].get("outcome", "noop") != "noop": continue
            t = c["target"]; last = (t.get("steps") or [{}])[-1]
            how = "atRest" if last.get("atRest") else "text" if "tapText" in last else "point" if t["kind"] in ("point", "overdue", "moved") else "key"
            yield c["row"], g["surface"], how


def not_proven_landed(groups):
    """{row: why}. Every other tap off a key on a Home Screen card is proven by the count (`expectCaught`, `flowBlankTaps`)."""
    out = {}
    for row, surface, how in off_key_rows(groups):
        if surface in ("app", "app-ask", "deeplink", "probe"): continue
        if surface in NO_COUNT: out[row] = NO_COUNT[surface]
        elif how == "key": out[row] = INERT_KEY
    return dict(sorted(out.items()))


def reads_not_judged(groups):
    """{row: why}: Home Screen texts whose tap is proven to land, tapped while the card's own reads may run."""
    return {row: READS_THEN for row, surface, how in sorted(set(off_key_rows(groups))) if how == "text" and surface not in NO_COUNT}


NOT_AUTOMATED = {
    "DL-CPOPEN": ("decided by probe P7 and the Open app key rows (CPW-*-OPEN, LA-*-OPEN): a system open of chargepoint:// never reaches Hearth", True),
    "CPW-ALL-DOT": ("covered by CPW-ALL-REFRESH on 04-offer-check-failed (the dot overlays the ↻ button)", True),
    "CPB-ZERO-STEP": ("SUBSTITUTE: the widget's zero-included key opens Excluded chargers directly (CPB-ZERO); the step with that choice is only the app's confirm sheet (DL-CONFIRM)", True),
    "CPB-SIGNEDOUT-PHONE": ("SUBSTITUTE (platform limit): phone-mode ChargePoint is legacy and refused on the Simulator and in Debug (CpSignInView)", True),
    "CPB-UNREACH": ("SUBSTITUTE: the no-prior-card notice is the same notice view and Open key as CPB-NOTALLOWED (probe 403) with other words; the kept-card case is CPW-X-STALE-KEYS", True),
    "CPB-CHECKING": ("SUBSTITUTE: the home-check card is drawn only inside the app's Settings check, never on the widget", True),
    "LA-02A-NOTYET": ("covered by LA-11-NOTYET and LA-16-NOTYET (the same cancel intent)", True),
    # Recorded run 1: the card drops Keep charging / I'm done AT the deadline (QA-111, CpCardModelTests "at the
    # deadline itself … the hourglass"), so "tapped just past the deadline" is a race with WidgetKit's redraw that no
    # seeded stage can hold open. Signed by the coordinator 2026-12-21 (F-110b); coverage.py requires the QA-111 test.
    "CPW-X-LATEDONE": ("SUBSTITUTE: the card removes its keys at the deadline itself (pinned by HearthKit's CpCardModelTests "
                       "QA-111 at-deadline tests), and a tap that races WidgetKit's redraw is refused by the brain's phase "
                       "rules; a seeded stage can't hold the past-deadline keys on screen", True),
    **{r: ("SUBSTITUTE (F-110a): ChargePoint can't be installed on the Simulator; the key is exactly Link(chargepoint://) with "
           "cpOpenAppKeySpokenLabel (coverage.py), and the Simulator case proves that Hearth hands it on once to the App Store page (in front then: Safari or that page, not "
           "ChargePoint), nothing sent, the card stays; that ChargePoint's own app opens isn't proven", True)
       for r in [*OPEN_ROWS, *OPEN_LATER]},
    # Proposed substitutes (each needs the coordinator's sign-off; unsigned they count as notRun).
    "APP-HOME-UPDATE": ("SUBSTITUTE, by source tests and a live absence check: 'Check for updates' is drawn only on a TestFlight "
                        "install (sandbox receipt, no profile; UpdateSource.swift:22) as a Link to itms-beta://; coverage.py "
                        "requires both, UpdateSourceTests asserts them, and the live case proves no tap target on Debug / the Simulator", True),
    "APP-LABELS": ("SUBSTITUTE: covered row by row (every APP-* case asserts its control's effect under its label)", True),
    "APP-CP-PHONE-*": ("SUBSTITUTE (platform limit, as CPB-SIGNEDOUT-PHONE): phone-mode ChargePoint needs a phone session the "
                       "Simulator and Debug refuse (CpSignInView); phone mode is legacy", True),
    "DL-CPSETUP": ("SUBSTITUTE (platform limit, as CPB-SIGNEDOUT-PHONE): CpSetupIntent's keys draw only in phone mode", True),
    "DL-TESLA": ("SUBSTITUTE (as DL-CPOPEN): the Open Tesla key is a system Link (W-CAR-TESLA asserts it opens tesla://); "
                 "probe P7 decides the hop, and the Tesla app can't be installed on a Simulator", True),
    "W-ALL-PLACEHOLDER": ("SUBSTITUTE: no seam reaches these providers' placeholders (their placeholder is the gallery sample; "
                          "the skeletons are hidden from accessibility); the ChargePoint placeholder case (CPB-PLACEHOLDER) proves the "
                          "same skeleton body, and QA-94's fix adds the no-open catcher to every widget", True),
    "W-THERMO-REFRESH-NOORIGIN": ("SUBSTITUTE: origin is nil only when the shared store can't be read or has no selection revision "
                                  "(ThermostatPresentation.swift:7-9), which a running app always writes; not reachable on a device either", True),
}
# Substitutes count only with the coordinator's sign-off, recorded by row (with the ruling's words).
APPROVER = {"by": "glimpse-82", "date": "2026-12-20"}
APPROVED = {
    "CPB-ZERO-STEP": "approved", "CPB-UNREACH": "approved",
    "CPB-CHECKING": "approved, with a guard that the widget never draws it (coverage.py SUBSTITUTE_GUARDS)",
    "CPB-SIGNEDOUT-PHONE": "approved as a platform limit: phone mode is legacy; the Simulator refuses it",
    "W-THERMO-LOCKCIRC": "approved as an EXCEPTION row: DL-THERMO's asserted landing plus the accessory's widgetURL guard",
    "W-THERMO-LOCKRECT": "approved as an EXCEPTION row: DL-THERMO's asserted landing plus the accessory's widgetURL guard",
    "W-ALARM-TITLE": "approved, with the guard (coverage.py SUBSTITUTE_GUARDS)",
    "W-DOORS-RUN": "approved as N/A on iOS",
    "CPL-CIRC": "approved (not shipped)", "CPL-INLINE": "approved (not shipped)", "CPL-RECT": "approved (not shipped)",
    "CPS-ALL": "approved (not shipped)", "W-DBG-CARPROBE": "approved (DEBUG only)", "W-DBG-READABLE": "approved (DEBUG only)",
    "CPW-ALL-DOT": "approved", "LA-02A-NOTYET": "approved", "DL-CPOPEN": "approved",
    "APP-HOME-UPDATE": ("approved with source tests instead of a device check: the Link's destination is itms-beta:// "
                        "(UpdateSourceTests), the control is drawn only when UpdateSource reports TestFlight (coverage.py), and "
                        "on Debug / the Simulator it isn't drawn and no tap target exists (the live case APP-HOME-UPDATE)"),
    "APP-LABELS": "approved", "APP-CP-PHONE-*": "approved (the same platform limit as CPB-SIGNEDOUT-PHONE)",
    "DL-CPSETUP": "approved", "DL-TESLA": "approved",
    "W-ALL-PLACEHOLDER": "provisional: QA-94's fix must add a test that each provider's placeholder body sits on the no-open catcher",
    "W-THERMO-REFRESH-NOORIGIN": "approved as unreachable",
    "CPW-X-LATEDONE": ("approved: the card removes its keys at the deadline itself (pinned by HearthKit's CpCardModelTests "
                       "QA-111 at-deadline tests), and a tap that races WidgetKit's redraw is refused by the brain's phase rules"),
    **{r: "F-110a: approved substitute (ChargePoint can't be installed on the Simulator); the key is pinned by coverage.py and the "
          "Simulator case asserts one hand-over to the App Store page (Safari or that page in front, not ChargePoint), nothing sent, the card stays; ChargePoint's own app opening isn't proven"
       for r in OPEN_ROWS},
}
# The rest of the Live Activity / island / widget / app rows not listed above or as cases are
# filled in below by `remaining()`.


def cases():
    out, groups = [], []

    captions = {"Accept now": ACCEPT_STEP, "Accept": ACCEPT_STEP_OFF, "Snooze": SNOOZE_STEP, "Snooze now": SNOOZE_STEP,
                "Leave": LEAVE_STEP, "Rejoin": REJOIN_STEP, "Stop": STOP_STEP}

    def closing(t, e):
        """A close must also find its step's caption gone (re-review C-1), named by the key that opened it."""
        if e.get("outcome") != "closes" or e.get("absent") or t.get("kind") != "flow":
            return e
        first = next((st["tap"] for st in t["steps"] if "tap" in st), None)
        cap = captions.get(first)
        return dict(e, absent=[cap["all"][0]]) if cap else e

    def add_group(gid, method, surface, seed, items, rules=None, extra=None):
        items = [(r, t, closing(t, e)) for r, t, e in items]
        if surface in ("cp-lock", "cp-island", "cp-compact") and seed.get("stage") in CARD_FROM and not seed.get("liveSeam"):
            own = seed.get("cardKeys") or LA_STAGE_KEYS[seed["stage"]]   # and the real stage is proven on the card before any tap
            seed = {**seed, "cardFrom": CARD_FROM[seed["stage"]], "cardKeys": own, "cardNot": sorted({k for keys in LA_STAGE_KEYS.values() for k in keys} - set(own) - set(seed.get("keys", [])) - set(seed.get("notKeys", [])))}
            if seed["stage"] in (*LA_CHARGER, "X-canstop-false"):   # the last: "Open app" for want of a charger (QA-520) would hide the canStop rule
                seed.setdefault("stopTarget", "with-charger")
        # Review C2: every case has an id the run must answer exactly once.
        g = {"id": gid, "method": method, "surface": surface, "seed": seed,
             "cases": [{"id": f"{gid}#{i}", "row": r, "target": t, "expect": e} for i, (r, t, e) in enumerate(items)]}
        if rules:
            g["discover"] = {"rules": rules}
            # ...and discovery must read at least the group's own keys (and its marker) on the card.
            # (Not a key the table says isn't built on main: a MISMATCH row's control, e.g. the Car and
            # Thermostat "Readings ›" links that only #290 adds, can't be required to be drawn.)
            unbuilt = {t.get("label") for r, t, _ in items if r in unbuilt_rows() and t.get("kind") == "key"}
            want = {t.get("label") for _, t, _ in items if t.get("kind") == "key"}
            want |= {(t.get("steps") or [{}])[0].get("tap") for _, t, _ in items if t.get("kind") == "flow"}
            want -= unbuilt   # (nor a flow that starts at such a control)
            if seed.get("marker"):
                want.add(seed["marker"])
            g["expectLabels"] = sorted(w for w in want if w)
            if gated_keys(gid):
                g["gated"] = gated_keys(gid)
        if extra:
            g.update(extra)
        groups.append(g)

    # Probes (not gated: surface "probe"): exactly one tap, then watching; run with --only.
    add_group("probe:accept", "testProbeAcceptOnce", "probe", {"stage": "04-offer", "key": "Accept now", "caption": "Tap Accept now again to confirm"}, [])
    add_group("probe:rejoin-lock", "testProbeRejoinLockOnce", "probe", {"stage": "19-snoozed", "key": "Rejoin", "lock": True,
                                                                       "caption": "Tap Rejoin again to go back in line"}, [])
    # 2026-12-21 render experiments (coordinator): does the display draw a pending step, with and
    # without a live timer on the card, in both appearances?
    add_group("probe:leave-01", "testProbeLeave01", "probe", {"stage": "01-joined-no-place", "key": "Leave",
                                                             "caption": "Tap Leave again to give up your place"}, [])
    add_group("probe:leave-snoozed", "testProbeLeaveSnoozed", "probe", {"stage": "19-snoozed", "key": "Leave",
                                                                       "caption": "Tap Leave again to give up your place"}, [])
    add_group("probe:accept-control", "testProbeAcceptControl", "probe", {"stage": "04-offer", "key": "Accept now", "control": "Clock",
                                                                         "caption": "Tap Accept now again to confirm"}, [])
    # The Simulator has no Clock app (no seconds widget): a second ChargePoint card, untapped, as the control.
    add_group("probe:accept-control-cp", "testProbeAcceptControlCp", "probe", {"stage": "04-offer", "key": "Accept now",
                                                                              "control": "ChargePoint", "controlApp": "Hearth",
                                                                              "caption": "Tap Accept now again to confirm"}, [])
    add_group("probe:accept-nudge", "testProbeAcceptNudge", "probe", {"stage": "04-offer", "key": "Accept now", "nudgeAt": 4.0,
                                                                     "caption": "Tap Accept now again to confirm"}, [])
    # The coordinator's decisive test: a live display first (the countdown ticks 10 s), then one tap.
    add_group("probe:accept-live", "testProbeAcceptLive", "probe", {"stage": "04-offer", "key": "Accept now", "liveCheck": True,
                                                                   "caption": "Tap Accept now again to confirm"}, [])
    add_group("probe:leave-01-live", "testProbeLeave01Live", "probe", {"stage": "01-joined-no-place", "key": "Leave",
                                                                      "liveCheckFirst": "04-offer",
                                                                      "caption": "Tap Leave again to give up your place"}, [])
    add_group("probe:accept-noax", "testProbeAcceptNoAX", "probe", {"stage": "04-offer", "key": "Accept now", "noAX": True,
                                                                   "caption": "Tap Accept now again to confirm"}, [])
    add_group("probe:accept-swipe", "testProbeAcceptSwipe", "probe", {"stage": "04-offer", "key": "Accept now", "swipeAt": 3.0,
                                                                     "caption": "Tap Accept now again to confirm"}, [])
    add_group("probe:leave-01-swipe", "testProbeLeave01Swipe", "probe", {"stage": "01-joined-no-place", "key": "Leave", "swipeAt": 3.0,
                                                                        "caption": "Tap Leave again to give up your place"}, [])
    add_group("probe:accept-light", "testProbeAcceptLight", "probe", {"stage": "04-offer", "key": "Accept now", "appearance": "light",
                                                                     "caption": "Tap Accept now again to confirm"}, [])
    # First, on the fresh Simulator before any widget is placed: Home's Get started card shows only then.
    add_group("app:first-run", "testAppFirstRun", "app", {},
              # The row is one element for VoiceOver, but only its key ("How", at its right end) takes a touch (F-104, #297).
              [("APP-HOME-GETSTARTED", A({"appTap": "Step 1 of 1", "at": [0.9, 0.5]}), expect("appShows", all=["Tap Edit, then Add Widget"])),
               ("APP-HOME-GETSTARTED-ROW", A({"appTap": "Step 1 of 1", "at": [0.5, 0.5]}),
                expect("appAbsent", all=["Tap Edit, then Add Widget"], still=["Step 1 of 1"], screen="home"))])
    # QA-340: a setting on this phone, tapped on its switch and on its row's words; then its page is left and opened again.
    SAFETY = lambda part: A(MARK, {"settingTap": "Disarm & unlock", "part": part}, {"appTap": "Done"}, {"wait": 1}, {"appTap": "Alarm"},
                            {"settingRead": "Disarm & unlock"}, args=["-widgetPage", "alarm"])
    add_group("app:safety-switch", "testAppSafetySwitch", "app", {},
              [("APP-WIDGETPAGE-SAFETY", SAFETY("switch"), expect("appNoSend", kept="changed")),
               ("APP-WIDGETPAGE-SAFETY-WORDS", SAFETY("words"), expect("appNoSend", kept="same"))])
    # Every other switch of Settings (the coordinator, 2026-12-22): tapped on the switch, its page left and opened again. Both ways where it
    # can move, so a method leaves this phone as it found it: a Goodnight key or a hidden small print would change later widgets' cards.
    def switch(title, *before, back, again=(), part="switch", **opts):
        """The way to the switch, its tap, the way back out (`back`) and in again (`again`)."""
        own = {k: opts.pop(k) for k in ("movesIn", "calendar", "asks") if k in opts}
        return A(*before, MARK, dict({"settingTap": title, "part": part}, **own), *back, {"wait": 1}, *again, {"settingRead": title}, **opts)
    DONE, PAGE = {"appTap": "Done"}, lambda *ways: [{"appTap": w} for w in ways]
    KEPT = expect("appNoSend", kept="changed")
    def twice(row, *a, **o): return [(row, switch(*a, **o), KEPT)] * 2
    def calendar(row, title, again, arg):
        """A setting that needs the calendar: refused it stays off and says why; allowed it goes on; then off again."""
        ask = lambda answer: switch(title, back=[DONE], again=PAGE(again), args=[arg], calendar=answer, movesIn=5, asksCalendar=True)
        return [(row + "-REFUSED", ask("Don\u2019t Allow"), expect("appNoSend", kept="off", words=["Needs calendar access"])),
                (row, ask("Allow Full Access"), KEPT), (row, switch(title, back=[DONE], again=PAGE(again), args=[arg]), KEPT)]
    add_group("app:switches:phone", "testAppSwitches00", "app", {},
              twice("APP-SWITCH-SAFETYALERTS", "Safety alerts", back=[DONE], again=PAGE("Safety alerts"), args=["-safetyAlerts"])
              + twice("APP-SWITCH-GOODNIGHT", "Goodnight key", back=[DONE], again=PAGE("Goodnight key"), args=["-goodnight"])
              + calendar("APP-SWITCH-LEAVEBY", "Leave-by", "Leave-by", "-leaveBy"))
    # The brain's: each change reaches it once, with the right value, and the page opened again says what the brain then says.
    CP, BACK = PAGE("ChargePoint"), {"appTapId": "BackButton"}
    def auto(stage, then, command):
        after = {"stub": {"id": stage, "link": "bound", "after": {command: then}}}
        return ("APP-SWITCH-CP-AUTO", switch("Auto-waitlist", after, *CP, back=[DONE], again=CP, movesIn=12, stage=stage, link="bound"),
                expect("appSends", command=command, kept="changed"))
    def saved(row, title, change, *ways, back, again, **o):
        return (row, switch(title, *CP, *ways, back=back, again=again, link="bound", **o), expect("appSaves", setting=change, kept="changed"))
    add_group("app:switches:brain", "testAppSwitches01", "app", {},
              [auto("02-in-line", "03-in-line-auto-off", "autoOff"), auto("03-in-line-auto-off", "02-in-line", "autoOn"),
               saved("APP-SWITCH-CP-AVOIDSHARED", "Avoid shared chargers", {"avoidShared": True}, back=[DONE], again=CP, movesIn=5)])
    add_group("app:switches:brain-alerts", "testAppSwitches02", "app", {},
              [saved("APP-SWITCH-CP-ALERTS", title, {"alerts": {name: on}}, *PAGE("Alerts"), back=[BACK, {"wait": 3}], again=PAGE("Alerts"))
               for title, name, on in (("Your turn", "offer", False), ("Done charging", "move", False), ("Accepted & held", "accepted", False),
                                       ("Snoozed", "snoozed", True), ("Second offer", "second", False))])
    COMMUTE = dict(args=["-morningCommute"])
    COMMUTE_AGAIN = [*CP, *PAGE("Morning commute")]
    add_group("app:switches:rest", "testAppSwitches03", "app", {},
              twice("APP-SWITCH-COMMUTE", "Auto-join on my commute", back=[DONE], again=COMMUTE_AGAIN, **COMMUTE)
              + [("APP-SWITCH-COMMUTE-CHECK", switch("Check before I leave", back=[DONE], again=COMMUTE_AGAIN, **COMMUTE), expect("appNoSend", kept="still"))]
              + twice("APP-SWITCH-COMMUTE-DAY", "Friday", *PAGE("Days"), back=[BACK], again=PAGE("Days"), **COMMUTE)
              + twice("APP-SWITCH-SMALLPRINT", "Show \u201cChecked\u201d time", back=[DONE], again=PAGE("Card style"), args=["-cardStyle"]))
    # Turning Routines off with one learned (lent by the app, `-tapMatrixRoutine`): the question, Cancel, and "Turn off"; then on again, where
    # "Learning..." is what a phone says that has nothing learned.
    LEARNED = dict(back=[DONE], again=PAGE("Routines"), args=["-tapMatrixRoutine", "-routines"])
    forget = lambda key: switch("Learn my routines", asks=["Forget 1 routine?", key], **LEARNED)
    forgotten = forget("Turn off")
    forgotten["steps"].append({"settingTap": "Learn my routines", "part": "switch", "to": "On"})
    # The other mornings, each off (or on) and back. In between only Friday is left: it can't be turned off. The days are lent too
    # (`-tapMatrixDays`): the first launch of another case puts them back, whatever happened here.
    WEEK, WEEKEND = ("Monday", "Tuesday", "Wednesday", "Thursday"), ("Saturday", "Sunday")
    MORNINGS = dict(args=["-tapMatrixDays", "-morningCommute"])
    days = lambda names, to: [{"settingTap": d, "part": "switch", "to": to} for d in names]
    shown = lambda names, to: [{"settingRead": d, "is": to} for d in names]
    AGAIN = [BACK, {"wait": 1}, *PAGE("Days")]
    add_group("app:switches:learned", "testAppSwitches05", "app", {},
              [("APP-SWITCH-ROUTINES-FORGET", forgotten, expect("appNoSend", kept="changed", words=["Learning..."])),
               # Cancel leaves the learned routine there; the next launch, without the argument, has taken it back: off, and nothing learned.
               ("APP-SWITCH-ROUTINES-CANCEL", forget("Cancel"), expect("appNoSend", kept="still", words=["Learned"])),
               ("APP-SWITCH-ROUTINES", on := switch("Learn my routines", back=[DONE], again=PAGE("Routines"), args=["-routines"]), expect("appNoSend", kept="changed", words=["Learning..."])),
               ("APP-SWITCH-ROUTINES", on, KEPT),
               ("APP-SWITCH-COMMUTE-DAYS", A(*PAGE("Days"), MARK, *days(WEEK, "Off"), *days(WEEKEND, "On"), *AGAIN, *shown(WEEK, "Off"), *shown(WEEKEND, "On"), **MORNINGS), expect("appNoSend")),
               ("APP-SWITCH-COMMUTE-LASTDAY", switch("Friday", *PAGE("Days"), *days(WEEKEND, "Off"), back=[BACK], again=PAGE("Days"), **MORNINGS), expect("appNoSend", kept="still")),
               ("APP-SWITCH-COMMUTE-DAYS", A(*PAGE("Days"), MARK, *days(WEEK, "On"), *AGAIN, *shown(WEEK, "On"), *shown(WEEKEND, "Off"), **MORNINGS), expect("appNoSend")),
               # As a case that stopped halfway leaves it, Monday off; then the next launch without the argument: every day as it was.
               ("APP-SWITCH-COMMUTE-DAYS", A(*PAGE("Days"), MARK, *days(WEEK[:1], "Off"), **MORNINGS), expect("appNoSend")),
               ("APP-SWITCH-COMMUTE-DAYS", A(*PAGE("Days"), MARK, *shown((*WEEK, "Friday"), "On"), *shown(WEEKEND, "Off"), args=["-morningCommute"]), expect("appNoSend"))])
    add_group("app:switches:travel", "testAppSwitches04", "app", {}, calendar("APP-SWITCH-TRAVEL", "Travel days", "Travel days", "-travelDays"))
    # The one ask for notifications in an install's life, refused, then a switch that needs them with nothing left to ask. A surface of its own and
    # a Simulator to itself (`alone`): everywhere else Hearth's asks are allowed at the first launch. The stub has no brain here (501): with one, the launch asks.
    NOTIFY = dict(args=["-safetyAlerts"], probe=501)
    refused = switch("Safety alerts", back=[DONE], again=PAGE("Safety alerts"), **NOTIFY)
    refused["steps"][1]["notifies"] = "Don\u2019t Allow"
    again = switch("Safety alerts", {"settingTap": "Safety alerts", "part": "switch", "to": "Off"}, back=[DONE], again=PAGE("Safety alerts"), **NOTIFY)
    again["steps"][2]["notifies"] = "none"
    OFF = expect("appNoSend", kept="changed", words=["Notifications are off for Hearth"])
    add_group("app:notify-ask", "testAppNotifyAsk", "app-ask", {}, [("APP-NOTIFY-ASK-REFUSED", refused, OFF), ("APP-NOTIFY-REFUSED", again, OFF),
               # Last: the switch is on and notifications are refused, so its banner is there. The tap ends where iOS Settings begins.
               ("APP-NOTIFY-TURNON", A({"appTap": "Turn on"}, **NOTIFY), expect("appLeaves", front="com.apple.Preferences"))],
              extra={"alone": True, "neverAsked": True})
    # ChargePoint widget: one group per stage, one stage per test method (00A, 00B, 01A, …): a sweep's empty taps wait 35 s each, and two
    # stages took more than a method's 60 min on GitHub's Mac (2026-12-23).
    stages = sorted(set(CP_KEYS) | set(CP_FLOWS))
    for i, sid in enumerate(stages):
        items = CP_KEYS.get(sid, []) + CP_FLOWS.get(sid, [])
        add_group(f"cpw:{sid}", f"testCpWidget{i // 2:02d}{'AB'[i % 2]}", "cp-widget", {"stage": sid}, items, CARD_RULES)
    for mode, items in CP_FAIL_FLOWS.items():
        add_group(f"cpw:04-offer:{mode}", FAIL_METHOD("testCpWidgetFail", mode), "cp-widget",
                  {"stage": "04-offer", "commandMode": mode}, items)
    # CPB-PLACEHOLDER (provisional sign-off replaced by this case): the provider's placeholder entry.
    add_group("cpb:placeholder", "testCpPlaceholder", "cp-widget", {"stage": "B-idle", "placeholder": True},
              [("CPB-PLACEHOLDER", {"kind": "point", "x": x, "y": y}, expect("noop"))
               for x, y in ((0.5, 0.5), (0.15, 0.2), (0.85, 0.2), (0.15, 0.85), (0.85, 0.85), (0.3, 0.5))])
    # The other commands' working word, failure and no answer, a method per mode and command (each case is two launches at most).
    for sid, key_, answer, command, minutes, retry, retry_row, close_row in CPW_COMMANDS:
        for mode in ("slow", "fail", "lost"):
            add_group(f"cpw:{sid}:{mode}:{command}", f"testCpWidget{mode.title()}{command.title()}", "cp-widget",
                      {"stage": sid, "commandMode": mode, **({"mayStillSay": STAYS_SAID[command]} if mode != "slow" else {})},
                      command_flows(mode, answer, command, minutes, retry, retry_row, close_row, key_))
    # Without a session to name, Stop is drawn and is no key: a tap on it sends nothing and opens nothing.
    add_group("cpw:23-charging:no-session", "testCpWidgetStopNoSession", "cp-widget", {"stage": "23-charging", "stopTarget": "none"},
              [("CPW-ALL-OFFKEY", flow({"tapText": "^Stop$"}), expect("noop"))])
    for i, (sid, items) in enumerate(CPW_STALE.items()):
        add_group(f"cpw:{sid}:stale", f"testCpWidgetStale{i // 3:02d}", "cp-widget", {"stage": sid}, items)
    for sid, key_, answer, command, others in BEACON_COMMANDS:
        for mode in ("slow", "fail", "lost"):
            # One case, one method: the Beacon says for 5 minutes how a command ended, and a slow one runs for 50 s, so a second case on the same
            # card would start from another card than the first. Between two methods both are cleared (sim_session.sh, safety_alerts.py).
            for n, item in enumerate(beacon_command_flows(mode, key_, answer, command, others), 1):
                add_group(f"cpb:{sid}:{mode}:{command}" + (f":{n}" if n > 1 else ""), f"testCpBeacon{mode.title()}{command[0].upper() + command[1:]}" + (f"Case{n}" if n > 1 else ""),
                          "cp-widget", {"stage": sid, "commandMode": mode}, [item])
    for sid, items in CPB_STALE.items():
        add_group(f"cpb:{sid}:stale", "testCpBeaconStale", "cp-widget", {"stage": sid}, items)
    for i, (sid, items) in enumerate(BEACON.items()):
        add_group(f"cpb:{sid}", f"testCpBeacon{i:02d}", "cp-widget", {"stage": sid, **({"after": BEACON_AFTER[sid]} if sid in BEACON_AFTER else {})},
                  items, BEACON_RULES)
    for code, items in BEACON_PROBES.items():
        add_group(f"cpb:probe-{code}", f"testCpBeaconProbe{code}", "cp-widget", {"stage": "B-idle", "probe": code},
                  items, BEACON_RULES)
    for i, (sid, items) in enumerate(LA_KEYS.items()):
        add_group(f"la:{sid}", f"testLiveActivity{i:02d}", "cp-lock",
                  {"stage": sid, "keys": LA_STAGE_KEYS[sid], **({"points": LA_MORE_POINTS} if sid in LA_MORE else {})}, items,
                  LA_RULES, extra={"gated": lock_keys(f"la:{sid}", LA_STAGE_KEYS[sid], items)})   # the Lock Screen engine taps these rows at fixed card points (no labels there)
    # QA-366: the Lock Screen card's countdown ticks with no catcher over it.
    for sid in ("04-offer", "19-snoozed", "21-not-charging"):
        add_group(f"la:{sid}:clock", f"testLiveActivityClock{sid[:2]}", "cp-lock", {"stage": sid, "keys": LA_STAGE_KEYS[sid], "dense": True}, [], extra={"proofOnly": True})
    add_group("la:04-offer:stale", "testLiveActivityStale", "cp-lock",
              {"stage": "04-offer", "keys": LA_STAGE_KEYS["04-offer"]}, LA_STALE)
    add_group("la:04-offer:inert", "testLiveActivityInert", "cp-lock",
              {"stage": "04-offer", "keys": LA_STAGE_KEYS["04-offer"], "liveSeam": True}, LA_INERT,
              extra={"gated": lock_keys("la:04-offer:inert", LA_STAGE_KEYS["04-offer"], LA_INERT)})
    expired = {}
    for sid, *case in LA_EXPIRED_MORE:
        expired.setdefault(sid, []).append(la_expired(*case))
    for i, (sid, items) in enumerate(expired.items()):
        add_group(f"la:{sid}:stale", f"testLiveActivityStale{i // 3:02d}", "cp-lock", {"stage": sid, "keys": LA_STAGE_KEYS[sid], "points": []}, items)
    for sid, then, row in LA_HELD:
        for moving in (False, True):
            add_group(f"la:{sid}:held:{then.lower()}" + (":every-read" if moving else ""), f"testLiveActivity{'Moving' if moving else ''}Held{then}", "cp-lock",
                      {"stage": sid, "commandMode": "ok", "keys": LA_STAGE_KEYS[sid], "points": [], **({"times": "every-read"} if moving else {})}, la_held(then, row, moving))
    for sid, then, old in LA_TIME_UP:
        add_group(f"la:{sid}:time-up", f"testLiveActivityTimeUp{sid[:2]}", "cp-lock",
                  {"stage": sid, "keys": LA_STAGE_KEYS[sid], "points": [], "endsIn": 90, "endsAs": then}, la_time_up(sid, then, old))
    # Without a deadline on the card (a1d5375, 2026-12-24): Stop's question closes by itself, timed; then Stop asks again.
    add_group("la:23-charging:closes", "testLiveActivityStaleCharging", "cp-lock",
              {"stage": "23-charging", "keys": LA_STAGE_KEYS["23-charging"], "points": []},
              [("LA-X-STALE", flow(*LA_STEP_OPEN("Stop", STOP_STEP), CLOSES_IN(STOP_STEP, 180), SENT(), TAP("Stop")), STOP_STEP)])
    for sid, labels in LA_INERT_MORE.items():
        add_group(f"la:{sid}:inert", f"testLiveActivityInert{list(LA_INERT_MORE).index(sid) // 3:02d}", "cp-lock",
                  {"stage": sid, "keys": LA_STAGE_KEYS[sid], "liveSeam": True, "points": []}, [("LA-ALL-INERT", key(k), expect("noop")) for k in labels])
    # `stubFirst`: the app is told the stub's address before the seam's card starts, or nobody would hear which links the tap opens.
    add_group("la:23-charging:inert", "testLiveActivityInert01", "cp-lock", {**LA_NO_CHARGER, "liveSeam": True, "stubFirst": True}, LA_NO_CHARGER_OPEN)
    add_group("la:23-charging:no-charger", "testLiveActivityNoCharger", "cp-lock", {**LA_NO_CHARGER, "cardKeys": ["Charging"]}, LA_NO_CHARGER_OPEN)
    # The same at the largest text size, for its picture (main, 2026-12-25).
    add_group("la:23-charging:no-charger:xxxl", "testLiveActivityNoChargerLarge", "cp-lock",
              {**LA_NO_CHARGER, "cardKeys": ["Charging"], "contentSize": "accessibility-extra-extra-extra-large"}, LA_NO_CHARGER_OPEN, extra={"proofOnly": True})
    add_group("la:04-offer:slow:accept", "testLiveActivitySlowAccept", "cp-lock",
              {"stage": "04-offer", "commandMode": "slow", "keys": LA_STAGE_KEYS["04-offer"], "points": []},
              la_command_flows("slow", "Accept now", ACCEPT_STEP, "Accept now", "accept", None, None, None, None))
    for sid, key_, step_, answer, command, minutes, retry, retry_row, close_row in LA_COMMANDS:
        for mode in ("slow", "fail", "lost"):
            flows = la_command_flows(mode, key_, step_, answer, command, minutes, retry, retry_row, close_row)
            for n, items in enumerate([[x] for x in flows] if sid in NO_LIMIT else [flows], 1):
                add_group(f"la:{sid}:{mode}:{command}" + (str(n) if n > 1 else ""), f"testLiveActivity{mode.title()}{command.title()}" + (f"Case{n}" if n > 1 else ""), "cp-lock",
                          {"stage": sid, "commandMode": mode, "keys": LA_STAGE_KEYS[sid], "points": []}, items)
    # QA-366: the ring before "Stopping…" (13 pt wide, 5 pt from the word), twice. No other key is drawn then.
    row, slow_stop, busy = la_command_flows("slow", "Stop", STOP_STEP, "Stop", "stop", None, None, None, None)[0]
    add_group("la:23-charging:slow:ring", "testLiveActivityRingStop", "cp-lock", {"stage": "23-charging", "commandMode": "slow", "keys": LA_STAGE_KEYS["23-charging"], "points": []},
              [(row, flow(*slow_stop["steps"][:-1], dict(slow_stop["steps"][-1], leftOf=11.5)), busy)] * 2, extra={"proofOnly": True})
    for mode, items in LA_FAIL.items():
        add_group(f"la:04-offer:{mode}", FAIL_METHOD("testLiveActivityFail", mode), "cp-lock",
                  {"stage": "04-offer", "commandMode": mode, "keys": LA_STAGE_KEYS["04-offer"]}, items)
    # QA-182, QA-428: the harder home, whose every read is a new state (the brain's time moves each second): the step and its words stay all the same.
    for sid, key_, step_, answer, command, minutes, retry, retry_row, close_row in LA_COMMANDS:
        for mode in ("slow", "fail", "lost"):
            flows = la_command_flows(mode, key_, step_, answer, command, minutes, retry, retry_row, close_row)
            for n, items in enumerate([[x] for x in flows] if sid in NO_LIMIT else [flows], 1):
                add_group(f"la:{sid}:{mode}:{command}" + (str(n) if n > 1 else "") + ":every-read", f"testLiveActivityMoving{mode.title()}{command.title()}" + (f"Case{n}" if n > 1 else ""), "cp-lock",
                          {"stage": sid, "commandMode": mode, "times": "every-read", "keys": LA_STAGE_KEYS[sid], "points": []}, items)
    add_group("la:04-offer:slow:accept:every-read", "testLiveActivityMovingSlowAccept", "cp-lock",
              {"stage": "04-offer", "commandMode": "slow", "times": "every-read", "keys": LA_STAGE_KEYS["04-offer"], "points": []},
              la_command_flows("slow", "Accept now", ACCEPT_STEP, "Accept now", "accept", None, None, None, None))
    for mode, items in LA_FAIL.items():
        add_group(f"la:04-offer:{mode}:every-read", f"testLiveActivityMoving{mode.title()}Accept", "cp-lock",
                  {"stage": "04-offer", "commandMode": mode, "times": "every-read", "keys": LA_STAGE_KEYS["04-offer"], "points": []}, items)
    for mode, items in KEEP_AGAIN.items():
        add_group(f"la:21-not-charging:again:{mode}", "testLiveActivityKeepAgain", "cp-lock",
                  {"stage": "21-not-charging", "commandMode": mode, "keys": LA_STAGE_KEYS["21-not-charging"], "points": []}, items)
    for i, (sid, items) in enumerate(ISLAND.items()):
        add_group(f"di:{sid}", f"testIsland{i:02d}", "cp-island", {"stage": sid}, items, ISLAND_RULES)
        add_group(f"dc:{sid}", f"testIsland{i:02d}", "cp-compact", {"stage": sid},
                  [("DI-C-TAP", {"kind": "point", "x": 0.5, "y": 0.5}, expect("exception", screen="chargePointDetails")),
                   ("DI-C-LONGPRESS", {"kind": "longpress"}, expect("noop"))])
    for i, (sid, items) in enumerate(ISLAND_KEYS.items()):   # three stages to a method
        add_group(f"di:{sid}", f"testIslandKeys{i // 3:02d}", "cp-island", {"stage": sid}, [("DI-X-KEYS", key(label), DI_STEP(e) if e.get("outcome") == "step" else e) for label, e in items],
                  extra={"onlyKeys": [label for label, _ in items]})   # these and no other are drawn
    for i, (title, spec) in enumerate(WIDGETS.items()):
        add_group(f"w:{title}", f"testWidget{i:02d}", "widget", {"gallery": spec.get("gallery", title.split("#")[0]),
                  "family": spec["family"], "marker": spec["marker"]}, WIDGET_CASES.get(title, []), spec["rules"],
                  extra={"identity": spec["identity"]})
    add_group("w:Home Alarm:ha-401:setup-intent", "testWidgetSetupIntent", "widget",
              {"gallery": "Home Alarm", "family": "medium", "marker": WIDGETS_SIGNED_OUT["Home Alarm"]["marker"], "ha": 401}, SETUP_INTENT,
              extra={"identity": WIDGETS_SIGNED_OUT["Home Alarm"]["identity"]})
    # Two states a method, but these pairs took 12 to 14 launches of 12 in practice: the second state has a method of its own.
    assert STATE_ALONE <= {sid for sid, *_ in WIDGET_STATES}, STATE_ALONE
    for i, (sid, gallery, family, marker, extra, items) in enumerate(WIDGET_STATES):
        add_group(f"ws:{sid}", f"testWidgetState{i // 2:02d}" + ("Case2" if sid in STATE_ALONE else ""), "widget",
                  dict({"gallery": gallery, "family": family, "marker": marker}, **extra), items,
                  extra={"tellApart": WIDGETS[gallery + ("#small" if family == "small" else "")]["identity"]})
    # Beside a tile that waits (QA-390): 3 pt over it, in the gap to the tile above, and 3 pt left of it, in the gap to its neighbour (tiles are 94 by 56 pt, 6 pt apart).
    for gallery, marker, service, word, tiles_ in (("Favourites", "Coffee", None, "Turning on…", (("Corner lamp, Off", "light.corner_lamp"), ("Guest mode, Off", "input_boolean.guest_mode"))),
                                                   ("Quick", "Movie", "script.turn_on", "running", (("All lights off, Never run", "script.all_lights_off"), ("Clean floor, Never run", "script.clean_floor")))):
        add_group(f"ws:{gallery.lower()}-beside-waiting", "testTileBesideWaiting", "widget", {"gallery": gallery, "family": "medium", "marker": marker, "serviceMode": "hang"},
                  [("W-TILE-RUNNING", flow(TAP(tile), WAIT_DRAWN(waits), SPOT(over=waits, up=up, along=along)), ONE(service or entity.split(".")[0] + ".turn_on", entity, count=1, exact=True))
                   for (tile, entity), (up, along) in zip(tiles_, ((3.0, 0.5), (-28.0, -0.032))) for waits in (tile.split(",")[0] + ", " + word,)],
                  extra={"tellApart": WIDGETS[gallery]["identity"]})
    for sid, method, extra, items in DOUBLE_TAPS:
        add_group(f"ws:{sid}", method, "widget", dict({"gallery": "Home Alarm", "family": "medium", "marker": "Front door"}, **extra), items,
                  extra={"tellApart": WIDGETS["Home Alarm"]["identity"]})
    for sid, method, items in DISARM_BACK:
        add_group(f"ws:{sid}", method, "widget", {"gallery": "Home Alarm", "family": "medium", "marker": "Front door", "haPatch": {ALARM: {"state": "armed_home"}}}, items,
                  extra={"tellApart": WIDGETS["Home Alarm"]["identity"]})
    for sid, method, extra, items in THERMO_DOUBLE_TAPS:
        add_group(f"ws:{sid}", method, "widget", dict({"gallery": "Thermostat", "family": "medium", "marker": "Hallway"}, **extra), items,
                  extra={"tellApart": WIDGETS["Thermostat"]["identity"]})
    for sid, method, extra, *words in DOOR_STATES:
        add_group(f"ws:{sid}", method, "widget", dict({"gallery": "Home Alarm", "family": "medium", "marker": "Front door"}, **extra), door_cases(*words),
                  extra={"tellApart": WIDGETS["Home Alarm"]["identity"]})
    # A tap on nothing once the card's own read is overdue (#290): exactly one read, no command; a second one right after reads nothing.
    add_group("ws:lights-overdue", "testOverdueLights", "widget", {"gallery": "Lights", "family": "medium", "marker": "Kitchen"},
              [("W-ALL-BLANK", OVERDUE(0.5, 0.02, "states\\.light", "WidgetTimeline", "after a blank tap, the kept timeline", widget="com.rohit.hearth.lights|systemMedium"), expect("noop"))],
              extra={"tellApart": WIDGETS["Lights"]["identity"]})
    # #304: Guest mode, beside Corner lamp and under Bedroom fan. Few taps a round, as iOS's drawing uses up part of the 3 s; one round taps twice.
    at, sides = dict(zip(DEMO_FAVOURITES, FAV_IDS)), {"left": "Corner lamp", "top": "Bedroom fan"}
    for size in ("medium", "large"):
        card = {"gallery": "Favourites", "family": size, "marker": "Coffee"}
        rounds = [["middle"], ["left", "left-high"], ["top", "top-left"], ["right", "bottom"], ["middle", "middle"]]
        for name, every, extra in (("", {}, {}), ("-every", {"everyRound": True}, {"proofOnly": True})):
            add_group(f"ws:fav-moved{name}-{size}", f"testTileMoved{name[1:].capitalize()}{size.capitalize()}", "widget", dict(card, args=["-tapMatrixFourthTile", "system" + size.capitalize()]),
                      [("W-TILE-MOVED", MOVED("Guest mode", DEMO_FAVOURITES[:3], sides, rounds, at, True, **every), expect("noop"))],
                      extra=dict(extra, tellApart=WIDGETS["Favourites"]["identity"]))
        add_group(f"ws:fav-unavailable-{size}", f"testTileUnavailable{size.capitalize()}", "widget", dict(card, haPatch={at["Guest mode"]: {"state": "unavailable"}}),
                  [("W-TILE-UNAVAIL", MOVED("Guest mode", DEMO_FAVOURITES[:3], sides, [["middle", "left", "left-high", "top", "top-left", "right", "bottom"]], at, False), expect("noop"))],
                  extra={"tellApart": WIDGETS["Favourites"]["identity"]})
    add_group("cpw:overdue", "testOverdueChargePoint", "cp-widget", {"stage": "B-idle"},
              [("CPW-ALL-BLANK", OVERDUE(0.5, 0.02, "/phone/snapshot", "CpTimeline", "after a blank tap, the kept card"), expect("noop"))])
    for sid, extra, items in SAFETY_STATES:   # a method of their own: Safety alerts are on for all of it (safety_alerts.py)
        add_group(f"ws:{sid}", "testWidgetSafetyAlerts", "widget",
                  dict({"gallery": "Home Alarm", "family": "medium", "marker": "Front door", "safetyAlerts": True}, **extra), items,
                  extra={"tellApart": WIDGETS["Home Alarm"]["identity"]})
    for method, gid, extra, items in NOTICES:
        add_group(f"notice:{gid}", method, "widget",
                  dict({"gallery": "Home Alarm", "family": "medium", "marker": "Front door"}, **({"safetyAlerts": True} if method == "testNoticeDisarm" else {"goodnight": True}), **extra),
                  items, extra={"tellApart": WIDGETS["Home Alarm"]["identity"]})
    add_group("app:goodnight-refused", "testAppGoodnightRefused", "app", {},
              [("N-GOODNIGHT", A({"goodnightRefused": args}), expect("appNoSend")) for args in
               (["-tapMatrixStub", "https://example.invalid"], ["-tapMatrixStub", "http://127.0.0.1:1"], [])])
    for i, (title, spec) in enumerate(WIDGETS_SIGNED_OUT.items()):
        add_group(f"w:{title}:ha-401", f"testWidgetSignedOut{i:02d}", "widget",
                  {"gallery": title, "family": "medium", "marker": spec["marker"], "ha": 401}, SIGNED_OUT_CASES.get(title, []), spec["rules"],
                  extra={"identity": spec["identity"]})
    for method, gid, sid, rules, proof in near_groups():
        add_group(gid, method, "widget", NEAR[sid]["seed"], [],
                  extra=dict(near_card(sid), near=rules, **({"proofOnly": True} if proof else {}), **({"alone": True} if method.endswith("Gate") else {})))
    # Each Alarm card with other keys than the usual one, opened and read, never tapped: its keys' names and areas for a few seconds' cost.
    for sid in ("AlarmArmed", "AlarmMoving", "AlarmOneDoor", "AlarmOneDoorUnlocked"):
        add_group(f"near:{sid}:Read", "testNearReadCards", "widget", NEAR[sid]["seed"], [], extra=dict(near_card(sid), near=[], proofOnly=True))
    for word, limit in (("Raise", 95), ("Lower", 45)):
        add_group(f"near:ThermoLimit:{word}", f"testNearThermoLimit{word}", "widget", dict(NEAR["ThermoMedium"]["seed"], haPatch={HALLWAY: {"attributes": {"temperature": limit}}}), [],
                  extra={"identity": [f"^{word} heat setpoint, now {limit}°, unavailable$"], "near": [unusable(f"^{word} heat setpoint, .*, unavailable$")], "proofOnly": True})
    for n in range(1, NEAR_PASSES + 1):
        name, more = "" if n == 1 else f"P{n}", {} if n == 1 else {"proofOnly": True}
        add_group(f"near:Working:{name}" if name else "near:Working", f"testNearWorking{name}", "widget",
                  {"gallery": "Home Alarm", "family": "medium", "marker": "Front door", "serviceMode": "hang", "haPatch": unlocked},
                  NEAR_WORKING, extra=dict({"tellApart": WIDGETS["Home Alarm"]["identity"]}, **more))
        # Its own surface: no scoped gate runs it.
        for sid in NEAR_CP:
            add_group(f"near:ChargePoint-{sid}:{name}" if name else f"near:ChargePoint-{sid}", f"testNearChargePoint{name}", "cp-near",
                      {"stage": sid}, [], extra=dict({"near": TEXTS}, **more))
    for sid in NEAR_CP:
        add_group(f"near:ChargePoint-{sid}:Faces", "testNearChargePointFaces", "cp-near", {"stage": sid}, [], extra={"near": FACES, "proofOnly": True})
    for family in ("Medium", "Large"):
        seed, own = NEAR[f"Lights{family}"]["seed"], dict({"tellApart": NEAR[f"Lights{family}"]["identity"]}, proofOnly=True)
        add_group(f"near:Lights{family}:Waiting", f"testNearLights{family}Waiting", "widget", dict(seed, confirmAfter=3600), NEAR_WAITING, extra=own)
        for name, (more, items) in {**NEAR_ANSWERED, **(NEAR_LIGHT_ENDS if family == "Medium" else {})}.items():
            add_group(f"near:Lights{family}:{name}", f"testNearLights{family}{name}", "widget", dict(seed, **more), items, extra=own)
    for sid, items in NEAR_QUESTIONS.items():
        add_group(f"near:ChargePoint-{sid}:Question", f"testNearChargePointQuestion{sid.split('-')[-1].title()}", "cp-widget", {"stage": sid}, items, extra={"proofOnly": True})
    add_group("near:ChargePoint-B-idle:Inside", "testNearChargePointInside", "cp-widget", {"stage": "B-idle"}, NEAR_INSIDE, extra={"proofOnly": True})
    for (sid, name, mode), items in CP_SPOTS.items():
        add_group(f"near:ChargePoint-{sid}:{name}", f"testNearChargePoint{name}", "cp-widget", dict({"stage": sid}, **({"commandMode": mode} if mode else {})), items, extra={"proofOnly": True})
    for (sid, name), items in ISLAND_SPOTS.items():
        add_group(f"near:ChargePoint-{sid}:Island{name}", f"testNearChargePointIsland{name}", "cp-island", {"stage": sid}, items, extra={"proofOnly": True})
    for (sid, name), items in {**NEAR_MOVING, ("Alarm", "Stop"): NEAR_STOP[:4], ("Alarm", "Stop2"): NEAR_STOP[4:], ("Alarm", "ArmTopEdge"): NEAR_ARM_TOP_EDGE, ("AlarmArmed", "DisarmTopEdge"): NEAR_DISARM_TOP_EDGE}.items():
        for part in range(0, len(items), 5):   # a send costs two of a method's twelve launches
            add_group(f"near:{sid}:{name}" + (f"P{part // 5 + 1}" if part else ""), f"testNear{sid}{name}" + (f"P{part // 5 + 1}" if part else ""), "widget", NEAR[sid]["seed"], items[part:part + 5], extra=dict({"tellApart": NEAR[sid]["identity"]}, **({"proofOnly": True} if name.startswith(("Again", "Single")) else {})))
    for sid, door_key, command in (("Alarm", "^Open Garage$", "cover.open_cover"), ("AlarmArmed", "^Close Garage$", "cover.close_cover")):
        patch = dict(NEAR[sid]["seed"].get("haPatch", {})); patch[GARAGE] = {**patch.get(GARAGE, {}), **NO_STOP[GARAGE]}
        add_group(f"near:{sid}:NoStop", f"testNear{sid}NoStop", "widget", dict(NEAR[sid]["seed"], haPatch=patch), no_stop_moving(door_key, command), extra={"tellApart": NEAR[sid]["identity"]})
    add_group("near:Alarm:Held", "testNearAlarmHeld", "widget", dict(NEAR["Alarm"]["seed"], serviceMode="hang"), NEAR_HELD,
              extra=dict({"tellApart": NEAR["Alarm"]["identity"]}, proofOnly=True))
    for sid in ("Alarm", "ThermoMedium", "LightsMedium", "LightsLarge", "FavouritesMedium", "QuickMedium", "CarMedium", "ActivityMedium", "BatteriesMedium"):
        add_group(f"near:{sid}:Inside", "testNearRefreshInside", "widget", NEAR[sid]["seed"], [("W-ALL-REFRESH", flow(INSIDE("Check again", "left")), expect("reads"))],
                  extra=dict({"tellApart": NEAR[sid]["identity"]}, proofOnly=True))
    for i, sid in enumerate(NEAR_STAMPED + NEAR_STAMPED_CP):   # two cards a method
        cp = sid in NEAR_STAMPED_CP; seed = {"stage": sid} if cp else NEAR[sid]["seed"]
        add_group(f"near:{'ChargePoint-' if cp else ''}{sid}:StampWaits", f"testNearStampWaits{i // 2}", "cp-widget" if cp else "widget", seed, stamp_waits(seed, NEAREST.get(sid)), extra={} if cp else {"tellApart": NEAR[sid]["identity"]})
    add_group("dl", "testDeepLinks", "deeplink", {}, [(r, {"kind": "url", "url": u}, e) for r, u, e in DEEP])
    add_group("app", "testApp", "app", {}, [(r, t, e) for r, t, e in APP])
    for i in range(0, len(APP_EXTRA), 6):   # a launch per case, plus one seed per stage change: under ~12
        add_group(f"app:{i // 6}", f"testAppScreens{i // 6:02d}", "app", {}, APP_EXTRA[i:i + 6])
    for i in range(0, len(APP_SHEETS), 6):
        add_group(f"app:sheets:{i // 6}", f"testAppSheets{i // 6:02d}", "app", {}, APP_SHEETS[i:i + 6])
    for g in groups:   # what the card's own widget reads by itself every 15 minutes: a tap waits for that read, not for another widget's
        if g["surface"] == "widget" and g["seed"].get("gallery") in OWN_READ: g["ownRead"] = OWN_READ[g["seed"]["gallery"]]
    return groups


_UNBUILT = None


def unbuilt_rows():
    """Rows the table flags MISMATCH with "not built" today: their controls aren't on the card yet."""
    global _UNBUILT
    if _UNBUILT is None:
        rows = table.parse(os.path.join(DOCS, "intent-table.md"))
        _UNBUILT = {r["id"] for r in rows if "MISMATCH" in r.get("flag", "").upper() and "not built" in r.get("today", "").lower()}
    return _UNBUILT


# Rows that go out untapped once, by a ruling in its own words (symptoms.py EXCEPTION_ROWS names them; the gate refuses it after `until`, and
# for a second release). Never a substitute.
EXCEPTIONS = {}   # none since N-GOODNIGHT has its taps (2026-12-23)


def remaining(rows, groups):
    """Every row neither a case, a discovery rule nor in NOT_AUTOMATED: not automated yet, with why."""
    covered = set()
    for g in groups:
        covered |= {c["row"] for c in g["cases"]}
        covered |= {r["row"] for r in g.get("discover", {}).get("rules", []) + g.get("near", [])}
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
            why, sub = ("EXCEPTION, substitute: a Lock Screen accessory can't be placed by a test (probe P9); its landing "
                        "is DL-THERMO's (asserted), and coverage.py requires the accessory's widgetURL to stay the readings URL"), True
        elif rid == "W-ALARM-TITLE":
            why, sub = "not built: the Alarm widget has no details page or title link; the guard fails the day one is drawn", True
        elif rid == "W-DOORS-RUN":
            why, sub = "N/A on iOS: there is no Doors widget (an Android routine)", True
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
    for rid, v in out.items():
        if rid in EXCEPTIONS and rid not in covered:
            v.update(substitute=False, exception=EXCEPTIONS[rid])
        elif v["substitute"] and rid in APPROVED:
            v["approval"] = dict(APPROVER, ruling=APPROVED[rid])
        elif v["substitute"] and rid in OPEN_LATER:
            v["approval"] = dict(OPEN_LATER[rid])
        elif v["substitute"]:
            # Not signed off: it counts as not run.
            v["substitute"] = False
            v["why"] = "awaiting the coordinator's sign-off: " + v["why"]
    return out


GENERIC_WORDS = {"Not yet", "Cancel"}


def lint_alarm_names(groups):
    """Every place where a Home Alarm case names a panel key exactly has one of ALARM_KEYS (or, where a text will do, ALARM_WORDS)."""
    panel = re.compile(r"((Try again|Check again|Working…): )?(Arm (home|away|night)|Disarm)(, .*)?|Working…")
    bad = []
    for g in groups:
        if g.get("seed", {}).get("gallery") != "Home Alarm":
            continue
        for c in g["cases"]:
            keys, words = [], []
            for s in c["target"].get("steps") or []:
                keys += [s.get("tap"), s.get("tapTwice"), *[at[0] for at in s.get("slots", [])], *s.get("tapWhenRead", [])[:1]]
                words += [s.get("waitDrawn"), s.get("running")]
            keys += [c["target"].get("label"), *c["expect"].get("then", [])]
            if c["expect"].get("outcome") == "drawn":
                words += c["expect"].get("all", [])
            for name, known in [(k, ALARM_KEYS) for k in keys] + [(w, ALARM_KEYS + ALARM_WORDS) for w in words]:
                if name and panel.fullmatch(name) and name not in known:
                    bad.append(f"{g['id']}: '{name}' is no name from a stored card list")
    return bad


def lint_repeats(groups):
    """A key tapped again in one case. On ChargePoint's cards that answers the question the first tap opened, and the engine waits for its "Not yet".
    Every other card asks nothing: the second tap is marked `again`, names what its picture must show, and comes after a look at something new
    (345's green run, 2026-12-25: five cases waited for a question that never comes)."""
    bad = []
    for g in groups:
        asks = g.get("surface", "").startswith("cp-")
        for i, c in enumerate(g["cases"]):
            last, seen, name = {}, set(), f"{g['id']}#{i}"
            steps = c["target"].get("steps") or []
            for at, s in enumerate(steps):
                label = s.get("tap", s.get("tapTwice"))
                repeated = "tap" in s and label in last and label not in GENERIC_WORDS
                if s.get("again") and (asks or not repeated):
                    bad.append(f"REPEAT {name}: '{label}' is marked `again` " + ("on a card that asks first" if asks else "and isn't tapped before"))
                elif repeated and not asks:
                    between = steps[last[label] + 1:at]
                    looks = [n for n, x in enumerate(between) if x.get("waitDrawn") == label or x.get("waitDrawn") and x["waitDrawn"] not in seen]
                    if s.get("again") is not True or not s.get("drawn"):
                        bad.append(f"REPEAT {name}: '{label}' is tapped again on a card that asks nothing: TAP_AGAIN, with what its picture must show")
                    elif not looks:
                        bad.append(f"REPEAT {name}: nothing new is seen before '{label}' is tapped again")
                    elif label == DISARM and CHECK_PANEL not in between[:looks[-1]]:
                        bad.append(f"REPEAT {name}: the panel's own Check again isn't tapped before its Disarm is looked for")
                if label:
                    last[label], seen = at, seen | {x["waitDrawn"] for x in steps[:at] if x.get("waitDrawn")}
    return bad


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
                [(r["row"], {"kind": "rule", "match": r.get("match")}, r["expect"]) for r in g.get("discover", {}).get("rules", []) + g.get("near", [])]
        for row, target, e in items:
            o = e.get("outcome")
            if o == "step" and not e.get("changedOnly") and not set(e.get("all", [])) - GENERIC_WORDS:
                out.append(f"GENERIC {g['id']} {row}: a step must name its caption or answers")
            if o == "sends" and not (e.get("command") or e.get("service")):
                out.append(f"GENERIC {g['id']} {row}: sends what?")
            if o in ("opensApp", "exception") and not e.get("screen"):
                out.append(f"GENERIC {g['id']} {row}: opens which screen?")
            # Review I10: an outcome that only says what did NOT happen needs positive evidence too.
            if o == "refused" and not e.get("contains"):
                out.append(f"NEGATIVE {g['id']} {row}: a refusal must name the words that say so")
            # As the judge: busy needs its drawn label; inPlace its words or its send.
            if o == "expired" and not e.get("all"):
                out.append(f"NEGATIVE {g['id']} {row}: expired must name the ended card's keys")
            if o == "busy" and not e.get("all"):
                out.append(f"NEGATIVE {g['id']} {row}: busy must name the label still drawn")
            if o == "inPlace" and not (e.get("all") or e.get("command") or e.get("service")):
                out.append(f"NEGATIVE {g['id']} {row}: inPlace must name the words drawn or the send")
            if o == "opensUrl" and not e.get("url"):
                out.append(f"GENERIC {g['id']} {row}: opens which URL?")
            if o in ("step", "sends") and target.get("kind") == "key" and not e.get("sameStepAs"):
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
    families = ", ".join(f'("{g["id"]}", "{(g.get("seed") or {}).get("family", "medium")}")' for g in groups if (g.get("seed") or {}).get("gallery"))
    outcomes = ", ".join(json.dumps(o) for o in sorted({c["expect"]["outcome"] for g in groups for c in g.get("cases", []) + (g.get("discover") or {}).get("rules", [])}))
    quotes = '"' * 3   # a raw Swift multi-line string
    examples = f'#{quotes}\n' + json.dumps({"rules": symptoms_example.RULES, "examples": symptoms_example.EXAMPLES, "sends": symptoms.SEND_EXAMPLES}, sort_keys=True, indent=1) + f'\n{quotes}#'
    funcs = "\n".join(f"    func {m}() throws {{ try run(\"{m}\") }}" for m in methods)
    return f"""// GENERATED by scripts/tap-matrix/cases.py --write: one method per cases.json group set (each
// stays under the Simulator's ~12-launch budget; run.sh reboots the Simulator between methods).
import UIKit
import XCTest

@MainActor
final class TapMatrixTests: XCTestCase {{
    /// symptoms_example.py RULES and EXAMPLES.
    static let symptomExamples = {examples}
    /// Every outcome cases.json expects.
    static let outcomes = [{outcomes}]
    /// Every widget group and the size it needs.
    static let widgetFamilies = [{families}]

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

    /// The update from TestFlight 101: started by old-drawing.sh alone, in no list of cases, so no run taps it.
    func testOldDrawing() throws {{
        guard ProcessInfo.processInfo.environment["TAPMATRIX_INSTALL"] != nil, let config = TapMatrix.Config.load() else {{ throw XCTSkip("only for old-drawing.sh") }}
        try TapMatrix(config: config).runOldDrawings()
    }}

    /// The locator rule (review): a locator that matches more than one element is an error.
    func testSelfResolver() {{
        XCTAssertNil(TapMatrix.resolverSelfTest())
        // Rerun L: every recorded failure fails its method, a missing widget ("*") included; so does no result.
        XCTAssertNotNil(TapMatrix.methodFault(written: 0, failures: []), "a method with no result passed")
        XCTAssertNotNil(TapMatrix.methodFault(written: 1, failures: ["w * locate"]), "a method with a failure passed")
        XCTAssertNil(TapMatrix.methodFault(written: 2, failures: []), "a method with only passes failed")
        // The one evaluator in two languages: symptoms_example.EXAMPLES, judged here exactly as record.py judges them.
        guard let table = try? JSONSerialization.jsonObject(with: Data(Self.symptomExamples.utf8)) as? [String: Any],
              let rules = table["rules"] as? [String: [[String: Any]]], let examples = table["examples"] as? [[String: Any]], examples.count > 20 else {{
            return XCTFail("the symptom examples can't be read")
        }}
        for e in examples {{
            let row = e["row"] as? String ?? "", gid = e["group"] as? String ?? "", target = e["target"] as? String ?? ""
            let facts = e["facts"] as? [String: Any], name = e["name"] as? String ?? ""
            XCTAssertEqual(TapMatrix.failsMethod(row: row, result: "failed", gid: gid, target: target, facts: facts, symptoms: rules),
                           e["symptom"] as? Bool == false, name)
            XCTAssertTrue(TapMatrix.failsMethod(row: row, result: "failed", gid: gid, target: target, facts: facts, symptoms: [:]), "a full run allowed: \\(name)")
            XCTAssertFalse(TapMatrix.failsMethod(row: row, result: "passed", gid: gid, target: target, facts: facts, symptoms: rules), name)
        }}
    }}

    /// The stub's log: unread is never "nothing sent", a late send is its own tap's, a reset is only a known
    /// key's command, a button only a rule for any button covers is unmapped, a gated key not drawn is missing.
    func testSelfEvidence() {{
        // N-GOODNIGHT: which notice it was, where Hearth is before its tap, a quiet home, and what its page read.
        let told: [String: Any] = ["event": ["kind": "notice", "id": "safety-goodnight"]], app = ["User-Agent": "Hearth/1 CFNetwork"]
        let panel: [String: Any] = ["method": "GET", "path": "/api/states/alarm.a", "headers": app]
        func notice(_ entries: [[String: Any]], _ id: String = "safety-goodnight") -> String? {{ TapMatrix.noticeFault(entries, id: id, reads: ["alarm.a"]) }}
        XCTAssertNil(notice([told, panel])); XCTAssertNil(notice([told, ["method": "GET", "path": "/api/states", "headers": app]]), "all of them at once")
        for path in ["/api/states/alarm.a", "/api/states"] {{
            XCTAssertNotNil(notice([told, ["method": "GET", "path": path, "headers": ["User-Agent": "HearthWidgets/1 CFNetwork"]]]), "only the card read it")
        }}
        XCTAssertNotNil(notice([panel]), "a tap Hearth never heard of"); XCTAssertNotNil(notice([told, told, panel]), "two notices"); XCTAssertNotNil(notice([told]), "nothing read again")
        for other in ["safety-disarm", "safety-goodnight-garage"] {{ XCTAssertNotNil(notice([told, panel], other), "another notice") }}
        for id in ["safety-goodnight", "safety-disarm", "safety-goodnight-garage"] {{   // its id out of the app's rule: Hearth opens at Home
            XCTAssertFalse(TapMatrix.opensAppPass(front: "hearth", screen: "home", log: TapMatrix.StubLog(entries: [["event": ["kind": "notice", "id": id]]]), expect: ["screen": "widgetPage"]), id)
        }}
        XCTAssertNil(TapMatrix.placeFault("ended", .notRunning)); XCTAssertNil(TapMatrix.placeFault("background", .runningBackgroundSuspended)); XCTAssertNil(TapMatrix.placeFault("front", .runningForeground))
        for (want, state) in [("ended", XCUIApplication.State.runningBackgroundSuspended), ("background", .notRunning), ("background", .runningForeground), ("front", .runningBackground), ("", .notRunning)] {{
            XCTAssertNotNil(TapMatrix.placeFault(want, state), want)
        }}
        let armed: [String: Any] = ["method": "POST", "path": "/api/services/alarm_control_panel/alarm_arm_night", "t": 100.0]
        XCTAssertNil(TapMatrix.restFault(TapMatrix.StubLog(entries: [armed]), now: 110.5)); XCTAssertNotNil(TapMatrix.restFault(TapMatrix.StubLog(entries: [armed]), now: 109), "too soon after a command")
        XCTAssertNil(TapMatrix.restFault(TapMatrix.StubLog(entries: []), now: 5)); XCTAssertNotNil(TapMatrix.restFault(TapMatrix.StubLog(entries: [], readable: false), now: 5), "an unread log was quiet")
        // W-ALARM-DOOR: the card knows the open door and names it as the reason only where it should.
        let rail = ["Didn't arm", "Main, open 22 seconds", "Main", "Open 22s", "Deck, shut", "Arm home"], main = ["^Main, open "], never = "^Didn.t arm, |^Main open$|doors? open$"
        func after(_ labels: [String]) -> String? {{ TapMatrix.labelFault(labels, rows: main, line: ["^Didn.t arm$"], never: never) }}
        XCTAssertNil(after(rail)); XCTAssertNil(TapMatrix.labelFault(rail + ["Didn't arm, Main open", "Main open"], rows: main, line: ["^Didn.t arm, Main open$"], never: nil))
        XCTAssertTrue(after(rail + ["Didn't arm, Main open", "Main open"])?.hasPrefix("WRONG: the card names a door that opened after the Arm") == true, "the app's fault")
        XCTAssertTrue(after(["Didn't arm, Main open", "Didn't arm", "Main open"])?.hasPrefix("NOT PROVEN") == true, "no room for the rows: its plain line, no fault of the app")
        XCTAssertTrue(after(["Didn't arm", "Main, shut", "Deck, shut"])?.hasPrefix("NOT PROVEN") == true, "the card never knew the door was open")
        XCTAssertTrue(after(["Didn't arm", "Main, no signal"])?.hasPrefix("NOT PROVEN") == true, "a door that couldn't be read")
        XCTAssertTrue(after([])?.hasPrefix("NOT PROVEN") == true); XCTAssertTrue(after(rail + ["Main, open 3 minutes"])?.hasPrefix("NOT PROVEN") == true, "said in two ways")
        // LA-21-KEEP again: one request, however often it is sent, and the brain asked first.
        func still(_ id: String, _ t: Double, _ seq: Int, kind: String = "request") -> [String: Any] {{
            ["kind": kind, "method": "POST", "path": "/api/hearth_brain/x/phone/command", "body": ["command": "still", "requestId": id], "t": t, "seq": seq]
        }}
        func look(_ t: Double, _ seq: Int) -> [String: Any] {{ ["kind": "request", "method": "GET", "path": "/api/hearth_brain/x/phone/snapshot", "t": t, "seq": seq] }}
        func twice(_ entries: [[String: Any]], _ posts: Int = 2) -> String? {{ TapMatrix.repeatFault(entries, command: "still", posts: posts, tapped: 50) }}
        XCTAssertNil(twice([still("a", 1, 1), look(5, 2), look(51, 3), still("a", 52, 4)])); XCTAssertNil(twice([still("a", 1, 1), look(51, 2)], 1))
        XCTAssertNotNil(twice([still("a", 1, 1), look(51, 2), still("b", 52, 3)]), "a new request id"); XCTAssertNotNil(twice([still("", 1, 1), look(51, 2), still("", 52, 3)]), "no id")
        XCTAssertNotNil(twice([still("a", 1, 1), look(5, 2), still("a", 52, 3)]), "the brain not asked"); XCTAssertNotNil(twice([still("a", 1, 1), still("a", 51, 2), look(52, 3)]), "asked too late")
        XCTAssertNotNil(twice([still("a", 1, 1), look(51, 2), still("a", 52, 3)], 1), "sent again though the brain had it"); XCTAssertNotNil(twice([still("a", 1, 1), look(51, 2)]), "never sent again")
        XCTAssertNotNil(twice([still("a", 1, 1), still("a", 2, 2), look(51, 3)]), "twice by the first tap")
        XCTAssertNotNil(twice([still("a", 1, 1), ["kind": "control", "stage": "s"], look(51, 3), still("a", 52, 4)]), "a seed between the taps")
        // A refused Disarm: sent once and answered before the tap; and what a case declares was sent, no less.
        let off = "alarm_control_panel.alarm_disarm", disarm: [String: Any] = ["method": "POST", "path": "/api/services/alarm_control_panel/alarm_disarm", "t": 100.0]
        let no: [String: Any] = ["kind": "control", "answered": off, "code": 400]
        func refusal(_ entries: [[String: Any]]) -> String? {{ TapMatrix.refusedFault(TapMatrix.StubLog(entries: entries), service: off) }}
        XCTAssertNil(refusal([disarm, no])); XCTAssertNotNil(refusal([disarm]), "not answered yet"); XCTAssertNotNil(refusal([no]), "never sent")
        XCTAssertNotNil(refusal([disarm, no, disarm]), "a second Disarm"); XCTAssertNotNil(refusal([disarm, no, armed]), "another command")
        XCTAssertNotNil(TapMatrix.refusedFault(TapMatrix.StubLog(entries: [disarm, no], readable: false), service: off), "an unread log")
        let night = "alarm_control_panel.alarm_arm_night"
        XCTAssertNil(TapMatrix.setupMissing(TapMatrix.StubLog(entries: [armed]), declared: [night])); XCTAssertNil(TapMatrix.setupMissing(TapMatrix.StubLog(entries: []), declared: []))
        XCTAssertNotNil(TapMatrix.setupMissing(TapMatrix.StubLog(entries: [armed]), declared: [night, "lock.lock"]), "a command that never went out")
        XCTAssertNotNil(TapMatrix.setupMissing(TapMatrix.StubLog(entries: [armed]), declared: [night, night]), "once for twice")
        XCTAssertEqual(TapMatrix.operations(of: ["kind": "flow", "steps": [["goodnight": ["sends": ["light.turn_off", "lock.lock"]]]]], expect: [:], keys: [:]), ["lock.lock"], "a run's own commands")
        // A double tap is two taps 0.3 to 1 s apart.
        XCTAssertEqual(TapMatrix.markGap(written: [10], starts: [10.4, 9.9]), " first tap written → second tap's start: 0.400 s")
        XCTAssertTrue(TapMatrix.markGap(written: [10], starts: [9.9]).hasSuffix("not measured"), "one start is no double tap")
        let t0 = Date(timeIntervalSince1970: 100), later = {{ (s: Double) in t0.addingTimeInterval(s) }}
        let made = [(id: "a#0", at: t0), (id: "a#0", at: later(0.86)), (id: "a#1", at: later(60)), (id: "a#1", at: later(61.86)), (id: "a#1", at: later(65))]
        XCTAssertEqual(TapMatrix.tapGaps(made, of: "a#0"), [0.86]); XCTAssertEqual(TapMatrix.tapGaps(made, of: "a#1"), [1.86, 3.14], "its own taps, never the case before's")
        XCTAssertEqual(TapMatrix.tapGaps([made[0]], of: "a#0"), [], "one tap has no gap"); XCTAssertEqual(TapMatrix.tapGaps(made, of: "a#2"), [], "no tap, no gap")
        XCTAssertTrue(TapMatrix.isDoubleTap(0.4) && TapMatrix.isDoubleTap(1.0)); XCTAssertFalse(TapMatrix.isDoubleTap(0.2), "too quick"); XCTAssertFalse(TapMatrix.isDoubleTap(1.1), "too slow")
        for (now, may) in [(0, true), (0.15, true), (0.2, true), (0.21, false), (0.35, false), (0.5, false)] {{ XCTAssertEqual(TapMatrix.mayLook(now, within: 0.4), may, "a look begun after \\(now) s") }}
        XCTAssertEqual(TapMatrix.restOfPause(seen: true, 0.15, of: 0.4), 0, "seen: at once"); XCTAssertEqual(TapMatrix.restOfPause(seen: false, 0.25, of: 0.5), 0.25, "not seen: the rest of the pause")
        XCTAssertEqual(TapMatrix.restOfPause(seen: false, 0.6, of: 0.4), 0, "a look that overran")
        func miss(_ said: Int?, _ times: Int, _ began: Int?, _ sent: [String]?, _ only: [String], opened: [String] = []) -> Bool {{ TapMatrix.missFault(said: said, times: times, began: began, sent: sent, opened: opened, only: only)?.hasPrefix("NOT PROVEN") == true }}
        let open = "cover.open_cover"
        XCTAssertTrue(miss(1, 2, 1, [open], [open]), "one action, its one command"); XCTAssertTrue(miss(0, 1, 1, [], []), "an old card, no key"); XCTAssertTrue(miss(0, 1, 2, [], []), "an old card's key twice")
        for (n, red) in [miss(1, 2, 1, [], [open]), miss(1, 2, 1, [open, open], [open]), miss(1, 2, 1, [open, "cover.stop_cover"], [open]), miss(1, 2, 1, ["cover.stop_cover"], [open]), miss(1, 2, 1, nil, [open]),
                         miss(nil, 2, 1, [open], [open]), miss(1, 2, nil, [open], [open]), miss(0, 2, 0, [open], [open]), miss(3, 2, 3, [open], [open]), miss(1, 2, 2, [open], [open]), miss(2, 2, 1, [open], [open]), miss(0, 1, 3, [], []),
                         miss(1, 2, 1, [open], [open], opened: ["hearth://home"]), miss(0, 1, 2, [open], []), miss(2, 1, 2, [], [])].enumerated() {{ XCTAssertFalse(red, "stays red: \\(n)") }}
        // A new key's tap (QA-273): under 0.9 s refused, over 1.1 s sent, 0.9 to 1.1 s nothing proven. An age that may be too high (from the drawing's
        // start) or too low (from the first look) blames nobody in that direction.
        func newKey(_ want: TapMatrix.NewKeyWant, _ refused: Int?, _ sent: Int?, _ age: ClosedRange<Double>?, _ from: TapMatrix.NewKeySource = .tap, unproven: String? = nil) -> String {{
            TapMatrix.newKeyFault(want, refused: refused, sent: sent, age: age, from: from, unproven: unproven).map {{ $0.hasPrefix("WRONG") ? "wrong" : $0.hasPrefix("NOT PROVEN") ? "open" : "?" }} ?? "ok"
        }}
        let ages = [0.5, 0.89, 0.9, 1.0, 1.1, 1.11, 3], open3 = ["open", "open", "open"]
        for (from, sentYoung, refusedGrown) in [(TapMatrix.NewKeySource.tap, "wrong", "wrong"), (.start, "wrong", "open"), (.look, "open", "wrong")] {{
            XCTAssertEqual(ages.map {{ newKey(.held, 1, 0, $0...$0, from) }}, ["ok", "ok"] + open3 + [refusedGrown, refusedGrown], "refused as meant, from \\(from)")
            XCTAssertEqual(ages.map {{ newKey(.held, 0, 1, $0...$0, from) }}, [sentYoung, sentYoung] + open3 + ["open", "open"], "sent, meant to be refused, from \\(from)")
            XCTAssertEqual(ages.map {{ newKey(.free, 0, 1, $0...$0, from) }}, [sentYoung, sentYoung] + open3 + ["ok", "ok"], "sent as meant, from \\(from)")
            XCTAssertEqual(ages.map {{ newKey(.free, 1, 0, $0...$0, from) }}, ["open", "open"] + open3 + [refusedGrown, refusedGrown], "refused, meant to be sent, from \\(from)")
            XCTAssertEqual(ages.map {{ newKey(.always, 0, 1, $0...$0, from) }}, ["ok", "ok"] + open3 + ["open", "open"], "Disarm in its first second, from \\(from)")
            XCTAssertEqual(ages.map {{ newKey(.always, 1, 0, $0...$0, from) }} + [newKey(.always, 1, 0, nil, from)], Array(repeating: "wrong", count: 8), "that Disarm refused, at any age, from \\(from)")
            XCTAssertEqual(ages.map {{ newKey(.sends, 0, 1, $0...$0, from) }}, Array(repeating: "ok", count: 7), "sent once, at any age, from \\(from)")
            XCTAssertEqual(ages.map {{ newKey(.sends, 1, 0, $0...$0, from) }} + [newKey(.sends, 1, 0, nil, from)], Array(repeating: "wrong", count: 8), "refused, at any age, from \\(from)")
            XCTAssertEqual([newKey(.sends, 0, 2, 0.5...0.5, from), newKey(.sends, 0, 0, 0.5...0.5, from), newKey(.sends, 0, 1, nil, from)], ["wrong", "open", "open"], "twice, not at all, or its age unknown, from \\(from)")
        }}
        // Disarm after Hearth's own Arm: that Arm is proven by the stub's log, never by the card (QA-462).
        let ownPanel = "{ALARM}", fromWidget = ["User-Agent": "HearthWidgets/1"]
        let state = {{ (t: Double, id: String, by: [String: String]) -> [String: Any] in ["kind": "request", "method": "GET", "path": "/api/states/" + id, "t": t, "headers": by] }}
        let sentArm = {{ (t: Double) -> [String: Any] in ["kind": "request", "method": "POST", "path": "/api/services/alarm_control_panel/alarm_arm_home", "t": t] }}
        let change = {{ (t: Double) -> [String: Any] in ["kind": "control", "stage": "B-idle", "t": t] }}
        // A card that still shows Disarm although the home reads off (QA-500, e): only if Hearth hadn't read that before the tap.
        let late = {{ (log: [[String: Any]], tapped: Double?) in TapMatrix.readBeforeTap(log, ownPanel, tapped: tapped) }}
        XCTAssertNil(late([state(9, ownPanel, fromWidget), change(10), state(10.5, "lock.front_door", fromWidget), state(12.3, ownPanel, fromWidget)], 12), "its own read comes after the tap")
        for (n, open) in [late([change(10), state(11, ownPanel, fromWidget)], 12), late([state(9, ownPanel, fromWidget)], 12), late([change(13)], 12), late([change(10)], nil),
                          late([change(5), change(10), state(11, ownPanel, fromWidget)], 12)].enumerated() {{ XCTAssertEqual(open?.hasPrefix("NOT PROVEN"), true, "not shown: \\(n)") }}
        // Off (QA-500, c and e): the card's own word "Disarmed" is no Disarm key; the key, a retry and the line about the missing answer are.
        let isOff = {{ (labels: [String]) in TapMatrix.isDrawn(labels, all: ["Arm home"], absent: ["Disarm, ", "Try again: Disarm", "Check again: ", "No answer from the alarm"]) }}
        for fine in [["Arm home"], ["Arm home, Arm home", "Disarmed"], ["Disarmed, 2 minutes ago", "Arm home", "Check again"]] {{ XCTAssertTrue(isOff(fine), "off, and taken for not off: \\(fine)") }}
        for left in ["Disarm, Disarm", "Disarm", "Try again: Disarm", "Check again: Disarm, Disarm", "No answer from the alarm yet.", "No answer from the alarm"] {{
            XCTAssertFalse(isOff(["Arm home", "Disarmed", left]), "still there, and passed: \\(left)")
        }}
        XCTAssertFalse(isOff(["Disarmed"]), "no Arm key, and passed")
        XCTAssertFalse(TapMatrix.isDrawn(["Disarmed"], all: [], absent: []), "nothing asked for, and passed")
        let ownArm = {{ (log: [[String: Any]]) in TapMatrix.armFault(log, alarm: ownPanel, tapped: 10, changed: true) }}
        let whole = [change(8), state(10.2, ownPanel, fromWidget), sentArm(10.5), state(10.7, ownPanel, fromWidget), state(12.7, ownPanel, fromWidget), change(16), state(16.7, ownPanel, fromWidget)]
        XCTAssertNil(ownArm(whole), "one Arm, answered, then a read of the alarm alone, and armed in time")
        XCTAssertNil(ownArm([sentArm(10.5), state(10.7, ownPanel, fromWidget), change(25.5)]), "15 s are in time")
        XCTAssertNil(ownArm([sentArm(10.5), state(10.7, ownPanel, fromWidget), state(21, ownPanel, fromWidget), change(24)]), "the first read says that the Arm was answered, however late the next one comes")
        XCTAssertNil(TapMatrix.armFault([sentArm(10.5), state(10.7, ownPanel, fromWidget)], alarm: ownPanel, tapped: 10, changed: false), "before the house changes")
        let short: [(String, [[String: Any]])] = [
            ("no Arm", [state(10.7, ownPanel, fromWidget), change(16)]), ("an Arm of the case before", [sentArm(9), state(10.7, ownPanel, fromWidget), change(16)]),
            ("no read", [sentArm(10.5), change(16)]), ("read before the Arm alone", [state(10.2, ownPanel, fromWidget), sentArm(10.5), change(16)]),
            ("read after the change alone", [sentArm(10.5), change(16), state(16.7, ownPanel, fromWidget)]), ("read by the app", [sentArm(10.5), state(10.7, ownPanel, ["User-Agent": "Hearth/1"]), change(16)]),
            ("a redraw's read", [sentArm(10.5), state(10.7, ownPanel, fromWidget), state(10.8, "{LOCK}", fromWidget), change(16)]), ("no answer", [sentArm(10.5), state(20.6, ownPanel, fromWidget), change(22)]),
            ("too late", [sentArm(10.5), state(10.7, ownPanel, fromWidget), change(25.6)]), ("no change", [sentArm(10.5), state(10.7, ownPanel, fromWidget)]),
            ("another command alone", [["kind": "request", "method": "POST", "path": "/api/services/alarm_control_panel/alarm_disarm", "t": 10.5], state(10.7, ownPanel, fromWidget), change(16)]),
            ("another control alone", [sentArm(10.5), state(10.7, ownPanel, fromWidget), ["kind": "control", "t": 16.0]]), ("another entity's read alone", [sentArm(10.5), state(10.7, "{LOCK}", fromWidget), change(16)])]
        for (name, log) in short {{
            XCTAssertTrue(ownArm(log)?.hasPrefix("NOT PROVEN") == true, name)
            XCTAssertEqual([newKey(.held, 0, 1, 0.5...0.5, .start, unproven: ownArm(log)), newKey(.held, 1, 0, 0.5...0.5, .start, unproven: ownArm(log))], ["open", "open"], "Disarm sent, and refused, with \\(name)")
        }}
        let twoArms = ownArm([sentArm(10.5), sentArm(11), state(11.7, ownPanel, fromWidget), change(16)])
        XCTAssertEqual([newKey(.held, 1, 0, 0.5...0.5, .start, unproven: twoArms), newKey(.held, 0, 1, 0.5...0.5, .start, unproven: twoArms)], ["wrong", "wrong"], "two Arms for one tap")
        XCTAssertEqual([newKey(.held, 0, 1, 0.5...0.5, .start, unproven: ownArm(whole)), newKey(.held, 1, 0, 0.5...0.5, .start, unproven: ownArm(whole))], ["wrong", "ok"], "with that Arm proven: Disarm sent, and refused")
        XCTAssertTrue(TapMatrix.armShown(["Home", "[b] Arm home"]).hasPrefix(" QA-462: "), "no progress is said"); XCTAssertTrue(TapMatrix.armShown([]).hasPrefix(" QA-462: "))
        for word in ["Working…: Arm home", "[b] Working…: Arm home", "Arming…"] {{ XCTAssertFalse(TapMatrix.armShown([word]).contains("QA-462"), word) }}
        XCTAssertEqual([newKey(.held, 1, 0, 0.5...0.95), newKey(.free, 0, 1, 1.05...1.4), newKey(.held, 0, 1, 0.5...1.5)], open3, "an age that reaches into the open range")
        XCTAssertEqual([newKey(.held, 0, 0, 0.4...0.5), newKey(.free, 0, 0, 2...2), newKey(.held, nil, 0, 0.4...0.5), newKey(.held, 1, nil, 0.4...0.5), newKey(.held, 1, 0, nil)], Array(repeating: "open", count: 5), "a tap that met nothing, an unread log, an unknown age")
        XCTAssertEqual([newKey(.free, 0, 2, 2...2), newKey(.held, 1, 1, 0.5...0.5)], ["wrong", "wrong"], "two commands; refused and sent")
        // A choice of the Thermostat's row: its age counts from the read that brought the row, so the row may be younger, never older.
        XCTAssertEqual([newKey(.held, 1, 0, 0.3...0.8, .read), newKey(.held, 0, 1, 0.3...0.8, .read)], ["ok", "wrong"], "refused, and sent, in the row's first second")
        XCTAssertEqual([newKey(.held, 0, 1, 0.5...0.95, .read), newKey(.held, 0, 1, 1.2...1.6, .read), newKey(.held, 1, 0, 1.2...1.6, .read), newKey(.held, 0, 0, 0.3...0.8, .read), newKey(.held, 1, 0, nil, .read)],
                       Array(repeating: "open", count: 5), "a late choice, sent or refused, no choice at all, and no read: nothing proven")
        let hall = "climate.hallway", get = {{ (t: Double, path: String) -> [String: Any] in ["method": "GET", "path": path, "t": t] }}
        let reads = [get(9, "/api/states/" + hall), get(12, "/api/states/" + hall), get(11, "/api/states/climate.upstairs"), get(11.5, "/api/states/" + hall), ["method": "POST", "path": "/api/states/" + hall, "t": 10.5]]
        XCTAssertEqual(TapMatrix.firstRead(10, hall, reads), 11.5, "the first read since the tap, of this thermostat"); XCTAssertNil(TapMatrix.firstRead(12.5, hall, reads))
        XCTAssertEqual([TapMatrix.readsFrom(sinceTap: true, touches: [1...2, 10...10.6], now: 10.7), TapMatrix.readsFrom(sinceTap: false, touches: [10...10.6], now: 10.7), TapMatrix.readsFrom(sinceTap: true, touches: [], now: 10.7)],
                       [10, 10.7, nil], "the read the tap before asked for may be over when its touch returns")
        XCTAssertEqual([TapMatrix.blindWait(read: 10.25, delay: 0.5, now: 10.5), TapMatrix.blindWait(read: 10, delay: 0.5, now: 11), TapMatrix.blindWait(read: nil, delay: 0.5, now: 11)], [0.25, 0, 0.5], "counted from the read, never less than nothing")
        XCTAssertNil(TapMatrix.tooLate(read: 10, now: 10.25), "in time"); XCTAssertTrue(TapMatrix.tooLate(read: 10, now: 10.45)?.hasPrefix("NOT PROVEN") == true, "past the cut-off")
        XCTAssertTrue(TapMatrix.tooLate(read: nil, now: 10)?.hasPrefix("NOT PROVEN") == true, "no read")
        // Disarm while the siren goes, after Hearth's own Arm: the garage's read since "triggered" says when the card was drawn again.
        let itsGarage = "cover.garage_door", drawnAgain = [get(9.9, "/api/states/" + itsGarage), get(12, "/api/states/" + ownPanel), get(28, "/api/states/" + itsGarage), get(29, "/api/states/" + itsGarage)]
        XCTAssertEqual(TapMatrix.firstRead(10, itsGarage, drawnAgain), 28, "not the one before the siren, nor the alarm's own"); XCTAssertFalse(TapMatrix.readSince(10, itsGarage, Array(drawnAgain.prefix(2))), "no drawing since the siren")
        XCTAssertEqual([TapMatrix.unread(itsGarage, in: 12), TapMatrix.unread(itsGarage, in: 30)], ["NOT TAPPED: Hearth didn't read cover.garage_door again in 12 s", "NOT TAPPED: Hearth didn't read cover.garage_door again in 30 s"])
        XCTAssertEqual([newKey(.always, 0, 1, 0.4...0.85, .start, unproven: ownArm(whole)), newKey(.always, 0, 1, 0.4...0.95, .start, unproven: ownArm(whole)), newKey(.always, 0, 0, 0.4...0.85, .start, unproven: ownArm(whole)), newKey(.always, 0, 1, nil, .start, unproven: ownArm(whole)),
                        newKey(.always, 0, 1, 0.4...0.85, .start, unproven: ownArm([sentArm(10.5), change(16)]))],
                       ["ok", "open", "open", "open", "open"], "sent in Disarm's first second; too late; on the old key; no drawing known; that Arm not proven")
        XCTAssertEqual([newKey(.always, 0, 2, 0.4...0.85, .start, unproven: ownArm(whole)), newKey(.always, 1, 0, 0.4...0.85, .start, unproven: ownArm(whole)), newKey(.always, 0, 1, 0.4...0.85, .start, unproven: twoArms)],
                       ["wrong", "wrong", "wrong"], "two Disarms; Disarm refused while the siren goes; two Arms")
        XCTAssertNil(TapMatrix.standInFault(URL(string: "https://127.0.0.1:18400")!, read: true))
        for (home, read) in [("https://192.0.2.7:8123", true), ("http://127.0.0.1:18400", true), ("https://127.0.0.1.example.com", true), ("https://127.0.0.1:18400", false)] {{
            XCTAssertTrue(TapMatrix.standInFault(URL(string: home)!, read: read)?.hasPrefix("NOT TAPPED") == true, "no stand-in: \\(home), read \\(read)")
        }}
        let on = "^Set fan to On$", chips = [(label: "Fan Auto, current. Close", frame: CGRect(x: 168, y: 210, width: 97, height: 40)), (label: "Set fan to On", frame: CGRect(x: 265, y: 210, width: 97, height: 40))]
        XCTAssertNil(TapMatrix.landing(CGPoint(x: 286, y: 230), on: chips, meant: on).fault, "inside"); XCTAssertTrue(TapMatrix.landing(CGPoint(x: 286, y: 230), on: chips, meant: on).note.contains("(286.0, 230.0)"), "the point is said")
        for (at, keys, why) in [(CGPoint(x: 264, y: 230), chips, "on the key beside it"), (CGPoint(x: 286, y: 251), chips, "just under it"), (CGPoint(x: 363, y: 230), chips, "just right of it"), (CGPoint(x: 286, y: 230), [chips[0]], "no frame"), (nil, chips, "no tap")] as [(CGPoint?, [(label: String, frame: CGRect)], String)] {{
            XCTAssertTrue(TapMatrix.landing(at, on: keys, meant: on).fault?.hasPrefix("NOT PROVEN") == true, why)
        }}
        let fanStep: [[String: Any]] = [["tap": "Fan, Auto"], ["newKey": "choice", "service": "climate.set_fan_mode", "sent": ["climate.set_fan_mode"]]]
        XCTAssertNil(TapMatrix.choiceSent(fanStep, services: ["climate.set_temperature"])); XCTAssertNil(TapMatrix.choiceSent([["newKey": "stop", "service": "cover.stop_cover"]], services: ["cover.stop_cover"]), "another key's own rule")
        XCTAssertTrue(TapMatrix.choiceSent(fanStep, services: ["climate.set_fan_mode"])?.hasPrefix("WRONG") == true, "a choice sent, whenever it came")
        XCTAssertEqual(TapMatrix.newKeyAge(from: 10...10.2, tapped: 10.5...10.75), 0.3000000000000007...0.75); XCTAssertNil(TapMatrix.newKeyAge(from: nil, tapped: 1...2)); XCTAssertNil(TapMatrix.newKeyAge(from: 5...5, tapped: 1...2), "tapped before it")
        XCTAssertEqual(TapMatrix.firstDrawing(from: 10, starts: [10.4, 10.9], dones: [11.2]), 10.4, "of two drawings the earlier"); XCTAssertNil(TapMatrix.firstDrawing(from: 10, starts: [10.4], dones: []), "not ended")
        XCTAssertNil(TapMatrix.firstDrawing(from: 10, starts: [9.8, 10.4], dones: [10.3, 11]), "one begun before and still under way")
        XCTAssertEqual(TapMatrix.firstDrawing(from: 10, starts: [9.2, 10.4], dones: [9.6, 11]), 10.4, "one ended before"); XCTAssertNil(TapMatrix.firstDrawing(from: 10, starts: [9.2], dones: [9.6]), "none since")
        XCTAssertNil(TapMatrix.restFault(["Disarm"], ["Disarm"], marks: []), "at rest")
        for (a, b, marks) in [(["Disarm"], ["Check again"], []), ([], [], []), (["Working…"], ["Working…"], []), (["Locking…"], ["Locking…"], []), (["Disarm"], ["Disarm"], [1.0]), (["Disarm"], ["Disarm"], nil)] as [([String], [String], [Double]?)] {{
            XCTAssertNotNil(TapMatrix.restFault(a, b, marks: marks), "not at rest: \\(a), \\(b), \\(String(describing: marks))")
        }}
        let own: [String: Any] = ["method": "GET", "path": "/api/states/lock.front_door", "t": 20.0]
        XCTAssertTrue(TapMatrix.readSince(20, "lock.front_door", [own])); XCTAssertFalse(TapMatrix.readSince(20.1, "lock.front_door", [own]), "read before"); XCTAssertFalse(TapMatrix.readSince(1, "lock.back_door", [own]), "another entity")
        let settings = "/api/hearth_brain/sandbox/phone/settings"   // Hearth saves with PUT (HaBrainAccount.swift)
        let saved: [String: Any] = ["method": "PUT", "path": settings], read: [String: Any] = ["method": "GET", "path": settings]
        XCTAssertEqual(TapMatrix.StubLog(entries: [saved, read]).settingsSent, 1, "a saved setting wasn't counted, or a read was")
        let signIn = "/api/hearth_brain/sandbox/phone/credentials"   // the ChargePoint sign-in sheet: POST saves, DELETE forgets
        for method in ["POST", "DELETE"] {{
            XCTAssertEqual(TapMatrix.StubLog(entries: [["method": method, "path": signIn], ["method": "GET", "path": signIn]]).settingsSent, 1, "a ChargePoint sign-in sent with \\(method) wasn't counted, or a read was")
        }}
        typealias Log = TapMatrix.StubLog
        let unlock: [String: Any] = ["method": "POST", "path": "/api/services/lock/unlock"]
        let check: [String: Any] = ["method": "POST", "path": "/v1/phone/command", "t": 20.0, "body": ["command": "checkPlugs", "via": "card"],
                                    "headers": ["User-Agent": "Hearth/1 CFNetwork"]]
        XCTAssertTrue(TapMatrix.readLog(["seq": 5, "entries": [[String: Any]]()], since: 5).readable, "an empty log since now")
        XCTAssertFalse(TapMatrix.readLog(nil, since: 5).readable, "no answer")
        XCTAssertFalse(TapMatrix.readLog(["seq": 5], since: 5).readable, "no entries")
        XCTAssertFalse(TapMatrix.readLog(["seq": 7, "entries": [unlock]], since: 5).readable, "an entry missing")
        XCTAssertFalse(TapMatrix.readLog(["seq": 2, "entries": [[String: Any]]()], since: 5).readable, "the log was cleared")
        XCTAssertFalse(TapMatrix.readLog(["seq": 0, "entries": [[String: Any]]()], since: -1).readable, "the place wasn't known")
        let probed: [String: Any] = ["kind": "probe", "id": "p"], silent: [String: Any] = ["kind": "noRequest", "opened": 1.0]
        XCTAssertNil(TapMatrix.unproven(["entries": [unlock, probed], "waiting": 0], probe: "p"), "the probe came through and nothing is missing")
        for (answer, why) in [(nil, "no answer"), (["entries": [probed]], "an answer that doesn't count the silent connections"),
                              (["entries": [unlock], "waiting": 0], "no probe"), (["entries": [["kind": "probe", "id": "q"]], "waiting": 0], "an older probe"),
                              (["entries": [probed], "waiting": 1], "a connection still silent"),
                              (["entries": [silent, probed], "waiting": 0], "a connection that ended silent")] as [([String: Any]?, String)] {{
            XCTAssertNotNil(TapMatrix.unproven(answer, probe: "p"), why)
        }}
        XCTAssertEqual(TapMatrix.logFault(Log(entries: [], unproven: "x")), "x"); XCTAssertNil(TapMatrix.logFault(Log(entries: [])))
        XCTAssertNotNil(TapMatrix.logFault(Log(entries: [], readable: false)))
        let none = Log(entries: []), unread = Log(entries: [], readable: false), sent = Log(entries: [unlock]), again = Log(entries: [check])
        // A connection without a request is said wherever it was: beside another failure, before the mark, while placing, after the verdict.
        let mute = Log(entries: [silent], unproven: "x"), wrong = "UNDECLARED: sent []"
        XCTAssertEqual(TapMatrix.harnessFault(wrong, mute), "x"); XCTAssertNil(TapMatrix.harnessFault(wrong, none))
        XCTAssertEqual(TapMatrix.harnessFault("SETUP: y", mute), "SETUP: y")
        XCTAssertEqual(TapMatrix.silentNote(wrong, mute), " LOG FAULT: x"); XCTAssertEqual(TapMatrix.silentNote("LOG FAULT: x", mute), ""); XCTAssertEqual(TapMatrix.silentNote(wrong, none), "")
        XCTAssertEqual(TapMatrix.setupSend(mute, declared: []), "SETUP: x"); XCTAssertNotNil(TapMatrix.placementSent(mute)); XCTAssertNil(TapMatrix.placementSent(none))
        // After the verdict each is charged by when it was opened, not by when it was logged (2026-12-24, the times are that day's).
        func quiet(_ opened: Double?) -> [String: Any] {{ ["kind": "noRequest", "t": 90.0].merging(opened.map {{ ["opened": $0] }} ?? [:]) {{ $1 }} }}
        func reset(_ t: Double) -> [String: Any] {{ ["kind": "control", "stage": "B-idle", "t": t] }}
        func start(_ t: Double) -> [String: Any] {{ ["kind": "event", "event": ["kind": "scope", "scope": "s"], "t": t] }}
        func home(_ t: Double, by agent: String = "Hearth/1 CFNetwork") -> [String: Any] {{
            ["kind": "request", "method": "GET", "path": "/api/hearth_brain/sandbox/phone/snapshot", "headers": ["User-Agent": agent], "t": t] }}
        func since(_ entries: [[String: Any]], judged: Int = 0, open: Int = 0) -> SilentConnections {{ .init(entries: entries, judged: judged, open: open) }}
        let day = [reset(26.33), start(27.99), home(28.52), quiet(28.97), home(29.12)]
        XCTAssertNil(since(day).tapFault, "one of Hearth's next start was charged to the tap before"); XCTAssertNil(since(day).stepFault)
        XCTAssertEqual(since(day).note, "1 connection(s) without a request, opened 0.98 s after Hearth's start; Hearth read the home after them: true")
        for (entries, why) in [([quiet(20), reset(26), start(28), home(29)], "between the tap and the reset"), ([reset(26), quiet(27), start(28), home(29)], "after the reset, before the start"),
                               ([reset(26), start(28), home(29), quiet(20)], "opened before the reset and logged after the start"), ([quiet(20)], "no reset"), ([start(18), quiet(20)], "a start without a reset"),
                               ([start(18), reset(26), quiet(27), home(29)], "only an older start"), ([reset(26), start(28), reset(30), quiet(31), start(32), home(33)], "a second reset, before its start"),
                               ([reset(26), start(28), quiet(nil), home(29)], "no opening time"), ([["kind": "control", "probe": 200, "t": 26.0], start(28), quiet(29), home(30)], "a control that isn't a reset")] {{
            XCTAssertEqual(since(entries).tapFault, "LOG FAULT: not judged: 1 connection(s) after the verdict brought no request", why); XCTAssertNil(since(entries).note, why)
        }}
        // The limit after the start, on both sides; with two starts after one reset the first one counts.
        XCTAssertNil(since([reset(26), start(28), quiet(32.99), home(34)]).tapFault, "4.99 s after the start")
        XCTAssertEqual(since([reset(26), start(28), quiet(33), home(34)]).ofTheNextStep, [5], "exactly at the limit")
        XCTAssertNotNil(since([reset(26), start(28), quiet(33.01), home(34)]).tapFault, "5.01 s after the start was excused"); XCTAssertNil(since([reset(26), start(28), quiet(79.1), home(88)]).note)
        XCTAssertEqual(since([reset(26), start(28), start(30), quiet(31), home(32)]).ofTheNextStep, [3], "counted from the second start")
        XCTAssertNotNil(since([reset(26), start(28), start(32), quiet(33.5), home(34)]).tapFault, "a second start without a reset gave new time")
        XCTAssertNotNil(since([reset(26), start(28), home(29)], open: 1).tapFault, "one still open was lost")
        XCTAssertNil(since(day + [reset(40), start(42), home(43)]).tapFault, "a later reset took a start's own connection from it")
        // Before a method's first tap: the same, said of nobody's tap.
        XCTAssertNil(since(day).setupFault); XCTAssertNil(since([]).setupFault)
        for early in [since([quiet(27)] + day), since(day, open: 1), since([reset(26), quiet(27), start(28), home(29)])] {{
            XCTAssertEqual(early.setupFault, "LOG FAULT: not judged: 1 connection(s) of the set-up brought no request, not at Hearth's start")
        }}
        let both = since([quiet(20)] + day); XCTAssertNotNil(both.tapFault, "the next step's hid the tap's"); XCTAssertNotNil(both.note, "the tap's hid the next step's")
        for (entries, why) in [([reset(26), start(28), home(28.5), quiet(29)], "the home was read only before it"), ([reset(26), start(28), quiet(29), home(30, by: "HearthWidgets/1 CFNetwork")], "a widget's read"),
                               ([reset(26), start(28), quiet(29), home(30), quiet(31)], "only before the last one")] {{
            XCTAssertNil(since(entries).tapFault, why); XCTAssertNotNil(since(entries).stepFault, "a missing request of the next step was hidden: " + why)
        }}
        XCTAssertEqual(since([quiet(20)], judged: 1), since([]), "one the verdict had already seen was charged twice"); XCTAssertNil(since([]).tapFault); XCTAssertNil(since([]).note)
        XCTAssertFalse(TapMatrix.isQuiet(front: "springboard", unread), "an unread log was quiet")
        XCTAssertFalse(TapMatrix.appNoSendPass(unread)); XCTAssertFalse(TapMatrix.appReadsPass(unread))
        XCTAssertFalse(unread.matches(["command": "x", "count": 0]), "an unread log matched")
        XCTAssertNil(TapMatrix.sealFault(judged: none, last: none)); XCTAssertNil(TapMatrix.sealFault(judged: sent, last: sent))
        XCTAssertNotNil(TapMatrix.sealFault(judged: none, last: sent), "a late send")
        var tapped = check; tapped["body"] = ["command": "checkPlugs", "via": "widget"]
        let byWidget = Log(entries: [tapped]), appOwn = Log.Rechecks(app: 1, after: 10), key = Log.Rechecks(widget: 1, after: 10)
        XCTAssertNotNil(TapMatrix.sealFault(judged: none, last: sent, was: appOwn), "a late send, Hearth in front")
        XCTAssertNotNil(TapMatrix.sealFault(judged: none, last: again), "a late re-check on the Home Screen")
        XCTAssertNil(TapMatrix.sealFault(judged: none, last: again, was: appOwn), "the app's own re-check")
        XCTAssertNotNil(TapMatrix.sealFault(judged: none, last: again, was: .init(app: 1, after: 30)), "the app's, before it came forward")
        XCTAssertNotNil(TapMatrix.sealFault(judged: again, last: Log(entries: [check, check]), was: appOwn), "the app's second one")
        XCTAssertNil(TapMatrix.sealFault(judged: again, last: Log(entries: [check, check]), was: appOwn, now: .init(app: 2, after: 10)), "the harness's own launch since")
        XCTAssertNotNil(TapMatrix.sealFault(judged: none, last: byWidget, was: appOwn), "a widget's late re-check excused as the app's")
        XCTAssertNil(TapMatrix.sealFault(judged: none, last: byWidget, was: key), "a refresh key's own re-check")
        XCTAssertNotNil(TapMatrix.sealFault(judged: byWidget, last: Log(entries: [tapped, tapped]), was: key), "a refresh key's second one")
        // An expected page whose link is reported late (the "°" of the small Thermostat, 2026-12-22): the verdict as the judge makes it, from
        // what the stub's log holds and which page is drawn at each time after the first look (0). A page not named in `pages` is Home.
        func opened(_ url: String) -> [String: Any] {{ ["kind": "event", "event": ["kind": "open", "url": url]] }}
        let page: [String: Any] = ["outcome": "opensApp", "screen": "thermostat"], itsLink = opened("hearth://thermostat-readings/unavailable")
        func verdict(_ expect: [String: Any], front: String = "hearth", pages: [(at: TimeInterval, screen: String)] = [(0, "thermostat")],
                     _ come: [(at: TimeInterval, [String: Any])], end: TimeInterval = 30) -> Bool {{
            var clock: TimeInterval = 0
            let outcome = expect["outcome"] as? String ?? "", at = {{ (t: TimeInterval) in Log(entries: come.filter {{ $0.at <= t }}.map(\\.1)) }}
            let landing = TapMatrix.landing(first: at(0), front: front, byLink: true, outcome: outcome, expect: expect,
                                            screen: {{ pages.last {{ $0.at <= clock }}?.screen ?? "home" }}, now: {{ clock }}, read: {{ at(clock) }}, pause: {{ clock += 0.3 }})
            let last = at(end), was = TapMatrix.rechecks(outcome, after: 0)
            let pass = outcome == "noop" ? TapMatrix.isQuiet(front: front, landing.log)
                : outcome == "opensUrl" ? landing.log.opens.contains {{ $0.hasPrefix(expect["url"] as? String ?? "?") }}
                : TapMatrix.opensAppPass(front: front, screen: landing.screen, log: landing.log, expect: expect)
            return pass && !landing.missed && TapMatrix.sealFault(judged: landing.log, last: last, was: was) == nil && TapMatrix.undeclared(outcome: outcome, expect: expect, log: last, after: 0) == nil
        }}
        XCTAssertTrue(verdict(page, [(0, itsLink)]), "the right page, its link in time"); XCTAssertTrue(verdict(page, [(2, itsLink)]), "the right page, only its link's report late")
        XCTAssertFalse(verdict(page, [(20, itsLink)]), "a link past the limit was waited for"); XCTAssertFalse(verdict(page, []), "a link that never came")
        for late in [0.3, 2, 10] as [TimeInterval] {{
            XCTAssertFalse(verdict(page, pages: [(late, "thermostat")], [(late, itsLink)]), "a page and its link, both \\(late) s late")
            XCTAssertFalse(verdict(page, pages: [(0, "car"), (late, "thermostat")], [(late, itsLink)]), "another page first, the right one \\(late) s late")
        }}
        XCTAssertFalse(verdict(page, pages: [(0, "thermostat"), (1, "home")], [(2, itsLink)]), "the page was gone again when its link came")
        for at in [0, 1, 2, 3, 20] as [TimeInterval] {{
            XCTAssertFalse(verdict(page, [(2, itsLink), (at, unlock)]), "the right page and a device command at \\(at) s")
            XCTAssertFalse(verdict(page, [(2, itsLink), (at, opened("hearth://lights"))]), "the right page and a second link at \\(at) s")
        }}
        XCTAssertFalse(verdict(page, pages: [(0, "car")], [(2, opened("hearth://car-readings/unavailable"))]), "the wrong page, late")
        XCTAssertFalse(verdict(page, [(2, opened("hearth://car-readings/unavailable"))]), "another page's link, late, under the right page")
        XCTAssertFalse(verdict(page, pages: [(0, "car")], [(2, itsLink)]), "the wrong page under the right link"); XCTAssertFalse(verdict(page, pages: [], [(2, itsLink)]), "no page")
        XCTAssertFalse(verdict(page, [(2, opened("tesla://"))]), "another app, late")
        for at in [0, 0.5, 2, 20] as [TimeInterval] {{
            XCTAssertFalse(verdict(["outcome": "noop"], front: "springboard", [(at, itsLink)]), "an opening at \\(at) s on a no-op"); XCTAssertFalse(verdict(["outcome": "noop"], front: "springboard", [(at, unlock)]), "a command at \\(at) s on a no-op")
        }}
        XCTAssertTrue(verdict(["outcome": "noop"], front: "springboard", []))
        // A hand-off to another app or a website is noted as it happens: late is late. Only the Hearth link it starts with is waited for.
        for url in ["tesla://", "itms-beta://", "https://127.0.0.1"] {{
            let handOff: [String: Any] = ["outcome": "opensUrl", "url": url]
            XCTAssertTrue(verdict(handOff, [(0, opened(url))]), url); XCTAssertFalse(verdict(handOff, [(2, opened(url))]), "a late hand-off to \\(url)"); XCTAssertFalse(verdict(handOff, []), url)
        }}
        let brain: [String: Any] = ["outcome": "opensUrl", "url": "hearth://brain-page"], brainLink = opened("hearth://brain-page")
        XCTAssertTrue(verdict(brain, [(2, brainLink)]), "Hearth's own link, reported late"); XCTAssertFalse(verdict(brain, [(2, opened("hearth://home"))]), "the wrong Hearth link, late")
        XCTAssertFalse(verdict(brain, [(2, brainLink), (3, unlock)]), "a hand-off and a command")
        // Nothing is waited for: a page an intent opens, a tap inside Hearth, a no-op; an unread log stays unread.
        func waits(_ outcome: String, _ expect: [String: Any], byLink: Bool = true, first: Log) -> TapMatrix.Landing {{
            TapMatrix.landing(first: first, front: "hearth", byLink: byLink, outcome: outcome, expect: expect, screen: {{ expect["screen"] as? String }}, now: {{ 0 }},
                              read: {{ XCTFail("\\(outcome) \\(expect) was waited for"); return none }}, pause: {{}})
        }}
        for screen in ["widgetPage", "reconnect", "homeAssistantPage"] {{ XCTAssertFalse(waits("opensApp", ["screen": screen], first: none).missed, screen) }}
        XCTAssertFalse(waits("opensApp", page, byLink: false, first: none).missed); XCTAssertFalse(waits("noop", [:], first: none).missed)
        XCTAssertFalse(waits("opensApp", page, first: unread).log.readable, "an unread log was replaced")
        // The send rule in two languages: symptoms.SEND_EXAMPLES, judged here as record.py and check_record.py judge them.
        func log(_ names: [String]) -> Log {{
            Log(entries: names.map {{ name in
                if name.hasPrefix("open ") {{ return ["kind": "event", "event": ["url": String(name.dropFirst(5))]] }}
                let words = name.split(separator: " ").map(String.init)
                if words[0].contains(".") {{
                    var body: [String: Any] = [:]
                    for word in words.dropFirst() {{
                        if word.hasPrefix("t=") {{ body["temperature"] = Double(word.dropFirst(2)) }}
                        else if word.hasPrefix("m=") {{ body["hvac_mode"] = String(word.dropFirst(2)) }}
                        else {{ body["entity_id"] = word }}
                    }}
                    return ["method": "POST", "path": "/api/services/" + words[0].replacingOccurrences(of: ".", with: "/"), "body": body]
                }}
                switch name {{
                case "app": return check
                case "app-early": return check.merging(["t": 5.0]) {{ $1 }}
                case "widget": return tapped
                case "other": return check.merging(["headers": ["User-Agent": "HearthWidgets/1"]]) {{ $1 }}
                default:
                    let minutes = words.count > 1 ? Int(words[1]) : nil
                    let charger = words.dropFirst().first {{ ["right", "wrong", "none"].contains($0) }} ?? (Log.targeted.contains(words[0]) ? "right" : "none")
                    return ["method": "POST", "path": "/v1/phone/command", "charger": charger,
                            "body": ["command": words[0], "minutes": minutes as Any? ?? NSNull()]]
                }}
            }})
        }}
        let sends = ((try? JSONSerialization.jsonObject(with: Data(Self.symptomExamples.utf8))) as? [String: Any])?["sends"] as? [[String: Any]] ?? []
        XCTAssertGreaterThan(sends.count, 100)
        for example in sends {{
            let expect = example["expect"] as? [String: Any] ?? [:], outcome = expect["outcome"] as? String ?? ""
            let found = TapMatrix.undeclared(outcome: outcome, expect: expect, log: log(example["log"] as? [String] ?? []), after: 10)
            XCTAssertEqual(found == nil, example["ok"] as? Bool, "\\(outcome), \\(example["name"] ?? ""): \\(found ?? "nothing undeclared")")
        }}
        for outcome in Self.outcomes {{   // every outcome a case may expect: unread is never nothing, an undeclared unlock never passes
            XCTAssertNotNil(TapMatrix.undeclared(outcome: outcome, expect: [:], log: unread, after: 0), outcome)
            XCTAssertNotNil(TapMatrix.undeclared(outcome: outcome, expect: ["command": "join"], log: sent, after: 0), outcome)
        }}
        // A crash after Hearth came forward (review E), and Hearth where its case needs it.
        XCTAssertEqual(TapMatrix.crashFault(outcome: "opensApp", front: "hearth", state: .notRunning)?.hasPrefix("CRASH: "), true, "a crash after it came forward")
        XCTAssertEqual(TapMatrix.crashFault(outcome: "opensApp", front: "hearth", state: .runningBackground)?.hasPrefix("LEFT: "), true, "it left again: a fault, and no crash")
        XCTAssertNil(TapMatrix.crashFault(outcome: "opensApp", front: "hearth", state: .runningForeground))
        XCTAssertNotNil(TapMatrix.crashFault(outcome: "openAppKey", front: "hearth", state: .notRunning))
        XCTAssertNil(TapMatrix.crashFault(outcome: "openAppKey", front: "hearth", state: .runningBackground))
        XCTAssertNil(TapMatrix.crashFault(outcome: "noop", front: "springboard", state: .notRunning), "Hearth isn't needed on the Home Screen")
        // The group's own widget (review D and G): with a leftover beside it, never the wrong one, never a guess.
        let top = CGRect(x: 26, y: 90, width: 350, height: 164), under = CGRect(x: 26, y: 290, width: 350, height: 164)
        XCTAssertEqual(TapMatrix.pick([top, under], at: nil, own: [false, true]), .one(1), "a leftover with the marker was taken")
        XCTAssertEqual(TapMatrix.pick([top], at: nil, own: [false]), TapMatrix.Pick.none, "only the leftover is there")
        XCTAssertEqual(TapMatrix.pick([top, under], at: nil, own: [true, true]), .several(2), "two candidates match")
        XCTAssertEqual(TapMatrix.pick([top, under], at: under, own: []), .one(1), "found again where it was")
        XCTAssertEqual(TapMatrix.pick([top], at: under, own: []), TapMatrix.Pick.none, "it is gone; another stands elsewhere")
        XCTAssertEqual(TapMatrix.distinct([top.insetBy(dx: -4, dy: -4), top, under]).count, 2, "a widget's own layers are one widget")
        XCTAssertEqual(TapMatrix.distinct([top.insetBy(dx: -4, dy: -4), top]), [1], "the smallest of its layers")
        for (pattern, own, other) in [("^Lights( ›)?$", "Lights ›", "All lights off, Unavailable"), ("^Sign in$", "Sign in", "Sign in again"), ("^Raise heat to, now ", "Raise heat to, now 68°", "Raise heat setpoint, now 68")] {{
            let predicate = TapMatrix.identityPredicate(pattern)
            XCTAssertTrue(predicate.evaluate(with: ["label": own]), pattern); XCTAssertFalse(predicate.evaluate(with: ["label": other]), pattern)
        }}
        XCTAssertNil(TapMatrix.setupSend(none, declared: [])); XCTAssertNil(TapMatrix.setupSend(sent, declared: ["lock.unlock"])); XCTAssertNil(TapMatrix.setupSend(again, declared: []))
        XCTAssertNotNil(TapMatrix.setupSend(sent, declared: []), "a set-up step that unlocks"); XCTAssertNotNil(TapMatrix.setupSend(unread, declared: []))
        XCTAssertNotNil(TapMatrix.setupSend(Log(entries: [unlock, unlock]), declared: ["lock.unlock"])); XCTAssertNotNil(TapMatrix.setupSend(byWidget, declared: []))
        XCTAssertNotNil(TapMatrix.setupSend(Log(entries: [check, check]), declared: []), "the app's re-check twice before the mark")
        XCTAssertNotNil(TapMatrix.sealFault(judged: none, last: unread)); XCTAssertNotNil(TapMatrix.sealFault(judged: unread, last: none))
        XCTAssertEqual(again.rechecks(after: 10), [["byApp": true, "afterHome": true]])
        XCTAssertEqual(again.rechecks(after: 30), [["byApp": true, "afterHome": false]])
        var widget = check; widget["body"] = ["command": "checkPlugs", "via": "widget"]
        XCTAssertEqual(Log(entries: [widget]).rechecks(after: 10), [["byApp": false, "afterHome": true]])

        let keys = ["Unlock front": "lock.unlock", "Stay": "alarm_control_panel.alarm_arm_home"]
        XCTAssertEqual(TapMatrix.operations(of: ["kind": "key", "label": "Stay"], expect: [:], keys: keys), ["alarm_control_panel.alarm_arm_home"])
        XCTAssertEqual(TapMatrix.operations(of: ["kind": "flow", "steps": [["tap": "Stay"], ["wait": 1.0], ["tap": "Try again: Stay"]]], expect: [:], keys: keys).count, 2)
        XCTAssertEqual(TapMatrix.operations(of: ["kind": "text", "label": "Checked"], expect: [:], keys: keys), [])
        // The one Arm that Hearth sends again: exactly two, and only where the case says so.
        let arm = "alarm_control_panel.alarm_arm_home", stay: [String: Any] = ["kind": "flow", "steps": [["tap": "Stay"]]]
        let two = TapMatrix.operations(of: stay, expect: ["service": arm, "count": 2, "secondAfter": [20.0, 100.0]], keys: keys)
        XCTAssertEqual(two, [arm, arm]); XCTAssertTrue(TapMatrix.expected([arm, arm], by: two)); XCTAssertFalse(TapMatrix.expected([arm, arm, arm], by: two), "a third Arm")
        XCTAssertEqual(TapMatrix.operations(of: stay, expect: ["service": arm, "count": 2], keys: keys), [arm], "a count alone allowed a second")
        let window: [String: Any] = ["secondAfter": [20.0, 100.0]]
        XCTAssertNil(TapMatrix.StubLog.spacingFault(window, times: [5, 26])); XCTAssertNil(TapMatrix.StubLog.spacingFault([:], times: []))
        for times in [[5.0, 24.9], [5, 105.1], [5], [5, 26, 47], []] {{ XCTAssertNotNil(TapMatrix.StubLog.spacingFault(window, times: times), "\\(times)") }}
        XCTAssertTrue(TapMatrix.expected(["lock.unlock"], by: ["lock.unlock"])); XCTAssertFalse(TapMatrix.expected(["lock.unlock"], by: []))
        XCTAssertFalse(TapMatrix.expected(["lock.unlock", "lock.unlock"], by: ["lock.unlock"]), "sent twice")
        XCTAssertFalse(TapMatrix.namesItsButton(["kind": "button", "row": "W-ALL-TAP"])); XCTAssertTrue(TapMatrix.namesItsButton(["match": "^Stay$"]))
        let item = {{ (label: String, isButton: Bool) in TapMatrix.Item(label: label, isButton: isButton, frame: .zero) }}
        let gated: [[String: Any]] = [["row": "CPW-ALL-REFRESH", "label": "Check again"]]
        XCTAssertEqual(TapMatrix.gatedMissing(gated, items: [item("Check again", true)]).count, 0)
        XCTAssertEqual(TapMatrix.gatedMissing(gated, items: [item("Check again", false), item("Stay", true)]).count, 1, "a text is no key")
        let stamp: [[String: Any]] = [["row": "W-ALL-STAMP", "label": "Checked", "texts": ["Checked", "Checking"]]]
        XCTAssertEqual(TapMatrix.gatedMissing(stamp, items: [item("Checking", false)]).count, 0)
        XCTAssertEqual(TapMatrix.gatedMissing(stamp, items: [item("Checked", true), item("6:57 AM", false)]).count, 1, "a widget with no stamp")
        XCTAssertEqual(TapMatrix.namedTwins([["target": ["kind": "key", "label": "Check again", "nth": 1]], ["target": ["kind": "key", "label": "Leave"]]]),
                       ["Check again": [1]])
        XCTAssertEqual(TapMatrix.otherApps(["com.rohit.hearth.tapmatrix.xctrunner", "com.apple.springboard", "com.apple.Maps", "com.rohit.hearth"]), ["com.apple.Maps"])
        // Placing a widget (check of d140f8d2). Frames as the Simulator gave them (iPhone 17 Pro, 2026-12-22); no
        // group needs a large one, so its frame is WidgetKit's published size, not measured.
        let real: [String: [CGSize]] = ["medium": [CGSize(width: 323.7, height: 149.3), CGSize(width: 349.7, height: 164.3)],
                                        "small": [CGSize(width: 149, height: 148.3)], "large": [CGSize(width: 364, height: 382)]]
        for (family, sizes) in real {{
            for size in sizes {{
                for asked in real.keys {{
                    XCTAssertEqual(TapMatrix.fits(CGRect(origin: CGPoint(x: 26, y: 90), size: size), family: asked), asked == family, "\\(size) as \\(asked)")
                }}
            }}
        }}
        for (gid, family) in Self.widgetFamilies {{ XCTAssertNotNil(real[family], "\\(gid): no frame known for \\(family)") }}
        let card = CGRect(x: 39.3, y: 99, width: 323.7, height: 149.3)
        func place(pages: Int, right: Int?, says: Bool = true) -> (CGRect?, [Int]) {{
            var added: [Int] = []
            let frame = TapMatrix.placed(add: {{ if $0 < pages {{ added.append($0); return says }}; return false }},
                                         find: {{ right.map(added.contains) == true ? card : nil }})
            return (frame, added)
        }}
        XCTAssertEqual(place(pages: 1, right: 0).0, card, "the only page (Lights)"); XCTAssertEqual(place(pages: 1, right: 0).1, [0])
        XCTAssertEqual(place(pages: 2, right: 0).1, [0], "the first page is right: no second is added")
        XCTAssertEqual(place(pages: 2, right: 1).0, card, "the small first, then the medium (Thermostat)")
        XCTAssertEqual(place(pages: 1, right: 0, says: false).0, card, "added, whatever add said: looked for before giving up")
        XCTAssertNil(place(pages: 2, right: nil).0, "only wrong sizes"); XCTAssertNil(place(pages: 0, right: nil).0, "not in the gallery")
    }}

    /// Review C1: on the Lock Screen a step needs its words and a close needs a proven-open step;
    /// "some pixels changed" never passes.
    func testSelfLockJudge() {{
        let none: ([String]) -> Bool = {{ _ in false }}, every: ([String]) -> Bool = {{ _ in true }}
        let words = ["Not yet", "Accept now"], keys = ["Accept now", "Snooze"]
        func pass(_ o: String, quiet: Bool = true, changed: Bool = true, draws: @escaping ([String]) -> Bool,
                  any: @escaping ([String]) -> Bool = {{ _ in false }}, keyCount: @escaping (String) -> Int = {{ _ in 1 }},
                  all: [String] = words, open: Bool = false) -> Bool {{
            TapMatrix.lockPass(o, quiet: quiet, changed: changed, reads: 0, drawsAll: draws, drawsAny: any, keyCount: keyCount,
                               all: all, absent: ["Not yet", "Tap Accept now again to confirm"], stageKeys: keys, provenOpen: open)
        }}
        XCTAssertFalse(pass("step", draws: none), "pixels changed with none of the step's words passed")
        XCTAssertFalse(pass("step", draws: every, all: []), "a step that names no words passed")
        XCTAssertFalse(pass("step", quiet: false, draws: every), "a step that sent or opened something passed")
        XCTAssertTrue(pass("step", draws: every), "a drawn step failed")
        XCTAssertFalse(pass("closes", changed: false, draws: every, open: false), "a close with no proven-open step passed")
        XCTAssertFalse(pass("closes", changed: false, draws: every, keyCount: {{ _ in 0 }}, open: true), "a close whose keys didn't come back passed")
        XCTAssertFalse(pass("closes", changed: false, draws: every, keyCount: {{ _ in 2 }}, open: true), "a close with a key drawn twice passed")
        XCTAssertFalse(pass("closes", changed: false, draws: every, any: {{ $0.contains("Not yet") }}, open: true),
                       "re-review C-1: the stage keys drawn while Not yet is still drawn passed as a close")
        XCTAssertTrue(pass("closes", changed: false, draws: every, open: true), "a proven close failed")
        // QA-430: the measured close says when, says it past 120 s, and says when it never came.
        XCTAssertEqual(TapMatrix.closingNote(closed: 105.4, open: 103.6, limit: 180), "CLOSING: closed between 104 and 105 s after the tap")
        XCTAssertEqual(TapMatrix.closingNote(closed: 130, open: 128, limit: 180), "CLOSING: closed between 128 and 130 s after the tap, later than 120 s")
        XCTAssertEqual(TapMatrix.closingNote(closed: nil, open: 179, limit: 180), "CLOSING: not closed 180 s after the tap (last look at 179 s)")
        XCTAssertFalse(pass("early", draws: none), "Tap again not drawn, but early passed")
        XCTAssertFalse(pass("noop", changed: true, draws: every), "a no-op that changed the card passed")
        // A command running on the Lock Screen: its word alone in the key row, and nothing sent or opened.
        for word in ["Accepting…", "Accepting...", "Keeping on…", "• Rejoining...", "·Rejoining…"] {{ XCTAssertTrue(TapMatrix.lockBusy(quiet: true, row: [word]), word) }}
        XCTAssertFalse(TapMatrix.lockBusy(quiet: false, row: ["Accepting…"]), "a tap that sent or opened something passed")
        XCTAssertTrue(TapMatrix.isWorkingWord("Stopping Auto...", of: "Stopping Auto…"), "dots read for the mark")
        for (read, asked) in [("Stopping…", "Stopping Auto…"), ("Stopping Auto…", "Stopping…"), ("Enabling Auto…", "Stopping Auto…"), ("Stopping", "Stopping…")] {{
            XCTAssertFalse(TapMatrix.isWorkingWord(read, of: asked), "'\\(read)' passed as '\\(asked)'")
        }}
        // "Open app" and "Sign in": exactly their links, in order, each the way it has to come; anything else fails and, if it isn't one of them, stops a run.
        do {{
            typealias T = TapMatrix
            func log(_ links: [(String, String)], more: [[String: Any]] = []) -> T.StubLog {{
                T.StubLog(entries: [["kind": "control"]] + links.map {{ ["kind": "event", "event": ["kind": "open", "url": $0.0, "via": $0.1]] }} + more)
            }}
            let cp = ("chargepoint://", "onOpenURL"), tried = ("chargepoint://", "openFirst"), store = ("https://apps.apple.com/app/id356866743", "openFirst"), stub = "https://127.0.0.1:18480"
            let page = ("hearth://brain-page", "onOpenURL"), brain = (stub + "/dashboard/brain", "openFirst"), other = ("https://example.com/", "openFirst")
            for (outcome, right, want) in [("openAppKey", [cp, tried, store], [cp, tried, store]), ("opensUrl", [page, brain], [page, ("stub:/dashboard/brain", "openFirst")])] {{
                let expect: [String: Any] = ["outcome": outcome, "links": want.map {{ [$0.0, $0.1] }}], links = T.links(expect) ?? []
                XCTAssertNil(T.linksFault(links, log(right), stub: stub)); XCTAssertNil(T.wrongCommand(expect: expect, steps: [], tiles: nil, log: log(right)))
                for (wrong, stops) in [([right[0]], false), (Array(right.dropLast()), false), (right.reversed(), false), (right + [right[right.count - 1]], true), (right + [other], true),
                                       ([], false), (right.map {{ ($0.0, "onOpenURL") }}, false)] {{
                    XCTAssertNotNil(T.linksFault(links, log(wrong), stub: stub), "\\(outcome): \\(wrong)")
                    XCTAssertEqual(T.wrongCommand(expect: expect, steps: [], tiles: nil, log: log(wrong)) != nil, stops, "\\(outcome): \\(wrong)")
                }}
                XCTAssertNotNil(T.linksFault(links, log(right), stub: "https://127.0.0.1:18481") ?? (outcome == "openAppKey" ? "" : nil), "another test home's page")
            }}
            // "Open app" alone: its first two links in either order, each once, its own way and by this tap; the store's page last, and no fourth.
            let named = T.links(["links": [cp, tried, store].map {{ [$0.0, $0.1] }}]) ?? []
            func came(_ links: [(String, String)], _ times: [Double] = [10.1, 10.2, 10.3, 10.4]) -> T.StubLog {{
                T.StubLog(entries: zip(links, times).map {{ l, t in ["kind": "event", "t": t, "event": ["kind": "open", "url": l.0, "via": l.1]] }})
            }}
            for right in [[cp, tried, store], [tried, cp, store]] {{ XCTAssertNil(T.linksFault(named, came(right), stub: stub, openAppTap: 10), "\\(right)") }}
            for wrong in [[cp, store], [tried, store], [tried, cp], [cp, cp, store], [tried, tried, store], [store, cp, tried], [cp, store, tried], [tried, store, cp],
                          [tried, cp, tried, store], [tried, cp, store, store], [tried, cp, store, other], [other, cp, store], [tried, other, store], [tried, cp, other]] {{
                XCTAssertNotNil(T.linksFault(named, came(wrong), stub: stub, openAppTap: 10), "\\(wrong)")
            }}
            for times in [[9.1, 9.2, 10.3], [9.9, 10.1, 10.2]] {{ XCTAssertNotNil(T.linksFault(named, came([tried, cp, store], times), stub: stub, openAppTap: 10), "links of the tap before") }}
            XCTAssertNotNil(T.linksFault(named, log([tried, cp, store]), stub: stub, openAppTap: 10), "links at no known time")
            XCTAssertNotNil(T.linksFault(named, came([tried, cp, store]), stub: stub), "another key's links swapped")
            XCTAssertTrue(T.isHandedOver(front: "safari", fault: nil)); XCTAssertFalse(T.isHandedOver(front: "hearth", fault: nil), "Hearth stayed in front")
            XCTAssertFalse(T.isHandedOver(front: "springboard", fault: nil), "no app came"); XCTAssertFalse(T.isHandedOver(front: "safari", fault: "LINKS"))
        }}
        XCTAssertTrue(TapMatrix.isWorkingWord(") Accepting...", of: "Accepting…"), "the turning ring read as a bracket"); XCTAssertFalse(TapMatrix.isWorkingWord(") Accept now"))
        XCTAssertTrue(TapMatrix.isWorkingWord("• Rejoining...", of: "Rejoining…")); XCTAssertFalse(TapMatrix.isWorkingWord("• Rejoining...", of: "Leaving…"), "a dot hid another word")
        // A stage started from a hold: the hold's own card, no card, or both at once is not the stage.
        let hold = ["09:41", "On hold", "Open app", "Snooze"]
        func stage(_ lines: [String], _ keys: [String], _ others: [String], joined: [String]? = nil) -> Bool {{ TapMatrix.isStage(lines, joined: joined ?? lines, keys: keys, others: others) }}
        XCTAssertTrue(stage(["09:41", "Charging", "Stop"], ["Stop"], ["Open app", "Snooze"])); XCTAssertTrue(stage(["Charging", "Open app"], ["Open app"], ["Snooze", "Stop"]))
        XCTAssertTrue(stage(["Keep", "charging"], ["Keep charging"], ["Snooze"], joined: ["Keep charging"]))
        XCTAssertFalse(stage(["Open app", "to plug in", "Snooze"], ["Open app"], ["Snooze"], joined: ["Open app", "to plug in Snooze"]), "a hold's key joined to the text above it was taken for absent")
        let refused: [String: Any] = ["outcome": "cancelled", "code": "busy"], late: [String: Any] = ["outcome": "failed", "code": "notOpened"], opened: [String: Any] = ["outcome": "done"]
        XCTAssertNil(TapMatrix.tapFault([refused], outcome: ("cancelled", "busy"))); XCTAssertNil(TapMatrix.tapFault([late], outcome: nil))
        for (said, held) in [(nil, false), ([], false), ([opened], false), ([late, late], false), ([opened], true), ([late], true), ([refused, refused], true), ([], true)] as [([[String: Any]]?, Bool)] {{
            XCTAssertNotNil(TapMatrix.tapFault(said, outcome: held ? ("cancelled", "busy") : nil), "\\(String(describing: said)) passed, held \\(held)")
        }}
        for (lines, keys, others) in [(hold, ["Stop"], ["Open app", "Snooze"]), (hold, ["Open app"], ["Snooze", "Stop"]), (["09:41"], ["Stop"], ["Snooze"]), (["Stop", "Snooze"], ["Stop"], ["Snooze"]), (["Stop"], [], ["Snooze"]), (["Stop"], ["Stop"], [])] {{
            XCTAssertFalse(stage(lines, keys, others), "\\(lines) passed for \\(keys)")
        }}
        XCTAssertTrue(TapMatrix.lockKeysOnly(quiet: true, row: ["Accept now", "Snooze"], keys: ["Accept now", "Snooze"]))
        for (sent, row) in [(true, ["Accept now", "Snooze"]), (false, ["Accept now"]), (false, ["10 min", "Not yet"]), (false, ["Accept now", "Snooze", "Not yet"]), (false, [])] {{
            XCTAssertFalse(TapMatrix.lockKeysOnly(quiet: !sent, row: row, keys: ["Accept now", "Snooze"]), "\\(sent) \\(row)")
        }}
        for row in [[], ["•"], ["• Accept now"], ["Accept now"], ["Accepting…", "Snooze"], ["27:45"], ["Accepting… now"]] {{ XCTAssertFalse(TapMatrix.lockBusy(quiet: true, row: row), "\\(row)") }}
        // Re-review C-1: keys are whole lines, phrases whole words.
        XCTAssertFalse(ScreenText.isKey("1 snooze left", label: "Snooze"), "'1 snooze left' counted as the Snooze key")
        XCTAssertFalse(ScreenText.isKey("Tap Leave again to give up your place", label: "Leave"), "a caption counted as the Leave key")
        XCTAssertTrue(ScreenText.isKey("Snooze", label: "Snooze"), "the Snooze key wasn't found")
        XCTAssertTrue(ScreenText.holds("Tap Leave again to give up your place", phrase: "Leave"), "a whole word wasn't found")
        XCTAssertFalse(ScreenText.holds("Leaves soon", phrase: "Leave"), "part of a word counted as the word")
    }}

    /// Re-review I-4: a widget close needs its keys back and the step gone; an app proof must be new.
    func testSelfCardJudge() {{
        func item(_ l: String, _ b: Bool = true) -> TapMatrix.Item {{ TapMatrix.Item(label: l, isButton: b, frame: .zero) }}
        let base = ["Accept now", "Snooze"], absent = ["Not yet", "Cancel", "Tap Accept now again to confirm"]
        XCTAssertTrue(TapMatrix.cardCloses([item("Accept now"), item("Snooze"), item("Harbor Garage", false)], baseKeys: base, absent: absent),
                      "a proven close failed")
        XCTAssertFalse(TapMatrix.cardCloses([], baseKeys: base, absent: absent), "an unread (empty) card passed as closed")
        XCTAssertFalse(TapMatrix.cardCloses([item("Accept now")], baseKeys: base, absent: absent), "a close with a key missing passed")
        XCTAssertFalse(TapMatrix.cardCloses([item("Accept now"), item("Accept now"), item("Snooze")], baseKeys: base, absent: absent),
                       "a close with a key drawn twice passed")
        XCTAssertFalse(TapMatrix.cardCloses([item("Accept now"), item("Snooze"), item("Not yet")], baseKeys: base, absent: absent),
                       "a close with Not yet still drawn passed")
        XCTAssertFalse(TapMatrix.cardCloses([item("Accept now"), item("Snooze"), item("Tap Accept now again to confirm", false)],
                                            baseKeys: base, absent: absent), "a close with the step's caption still drawn passed")
        XCTAssertFalse(TapMatrix.cardCloses([item("Accept now")], baseKeys: [], absent: absent), "a close with no base keys passed")
        XCTAssertFalse(TapMatrix.cardCloses([item("Accept now", false), item("Snooze")], baseKeys: base, absent: absent),
                       "a key's words drawn as text (not a key) counted as the key being back")
        // A text's tap: the whole card's picture, less one running countdown's own frame (coordinator, 2026-12-22).
        func picture(_ countdowns: [CGRect] = [], changed: [(Int, Int)] = []) -> TapMatrix.CardPicture {{
            var pixels = [UInt8](repeating: 0, count: 40 * 20 * 4)
            for (x, y) in changed {{ pixels[(y * 40 + x) * 4] = 255 }}
            return TapMatrix.CardPicture(width: 40, height: 20, scale: 1, pixels: pixels, countdowns: countdowns)
        }}
        let clock = CGRect(x: 10, y: 5, width: 8, height: 4), later = CGRect(x: 11, y: 5, width: 8, height: 4)
        XCTAssertNil(TapMatrix.pictureDiffers(before: picture(), after: picture()), "the same picture differed")
        XCTAssertNil(TapMatrix.pictureDiffers(before: picture([clock]), after: picture([later], changed: [(10, 5), (18, 8)])), "a countdown's tick counted as a change")
        for (x, y) in [(9, 5), (19, 5), (12, 4), (12, 9), (0, 0), (39, 19)] {{
            XCTAssertNotNil(TapMatrix.pictureDiffers(before: picture([clock]), after: picture([later], changed: [(x, y)])), "a change at \\(x),\\(y), outside the countdown, passed")
        }}
        XCTAssertNotNil(TapMatrix.pictureDiffers(before: picture(), after: picture(changed: [(12, 6)])), "with no countdown something was left out")
        XCTAssertNotNil(TapMatrix.pictureDiffers(before: picture([clock]), after: picture()), "a countdown that went passed")
        XCTAssertNotNil(TapMatrix.pictureDiffers(before: picture(), after: picture([clock])), "a countdown that came passed")
        XCTAssertNotNil(TapMatrix.pictureDiffers(before: picture([clock, CGRect(x: 25, y: 5, width: 8, height: 4)]),
                                                 after: picture([clock, CGRect(x: 25, y: 5, width: 8, height: 4)])), "two countdowns passed")
        XCTAssertNotNil(TapMatrix.pictureDiffers(before: picture([clock]), after: picture([CGRect(x: 30, y: 5, width: 8, height: 4)])), "a countdown that moved passed")
        XCTAssertNotNil(TapMatrix.pictureDiffers(before: nil, after: picture()), "no picture before the tap passed")
        XCTAssertNotNil(TapMatrix.pictureDiffers(before: picture(), after: nil), "no picture after the tap passed")
        XCTAssertNotNil(TapMatrix.pictureDiffers(before: nil, after: nil), "no picture at all passed")
        for label in ["27:45", "0:09", "1:02:03"] {{ XCTAssertTrue(TapMatrix.isCountdown(label), label) }}
        for label in ["9:27 AM", "By 9:27 AM", "27:45 left", "Time's up", "27", "Accepting\u2026 0:12", "0/11", ""] {{ XCTAssertFalse(TapMatrix.isCountdown(label), label) }}
        // The rest of a covered point's rule: a text's tap that sends, opens or changes a key or a word fails.
        // After a command: each key the brain's state draws, once, and the step gone (a card still on its step, or drawn twice, fails).
        XCTAssertTrue(TapMatrix.afterSend(["Auto on. Stop Auto": 1, "Not yet": 0, "Cancel": 0], then: ["Auto on. Stop Auto"]))
        for bad in [["Auto on. Stop Auto": 0, "Not yet": 0, "Cancel": 0], ["Auto on. Stop Auto": 2, "Not yet": 0, "Cancel": 0],
                    ["Auto on. Stop Auto": 1, "Not yet": 0, "Cancel": 1], ["Auto on. Stop Auto": 1, "Not yet": -1, "Cancel": 0],
                    ["Auto on. Stop Auto": 1, "Not yet": 0], [:]] {{
            XCTAssertFalse(TapMatrix.afterSend(bad, then: ["Auto on. Stop Auto"]), "\\(bad)")
        }}
        XCTAssertFalse(TapMatrix.afterSend(["Not yet": 0, "Cancel": 0], then: []))
        // A working step: as many keys after the tap as before it, both read, and quiet.
        XCTAssertTrue(TapMatrix.busyStill(true, keysBefore: 3, keysNow: 3))
        for (quiet, a, b) in [(false, 3, 3), (true, nil, 3), (true, 3, nil), (true, 3, 2), (true, 0, 0)] as [(Bool, Int?, Int?)] {{
            XCTAssertFalse(TapMatrix.busyStill(quiet, keysBefore: a, keysNow: b), "\\(quiet) \\(String(describing: a)) \\(String(describing: b))")
        }}
        XCTAssertFalse(TapMatrix.noopPass(quiet: false, changed: false, keysBefore: ["Accept now": 1], keysAfter: ["Accept now": 1],
                                          sigBefore: ["t:27"], sigAfter: ["t:27"]), "a text tap that sent or opened something passed")
        XCTAssertFalse(TapMatrix.noopPass(quiet: true, changed: false, keysBefore: ["Accept now": 1], keysAfter: ["Accept now": 0],
                                          sigBefore: ["t:27"], sigAfter: ["t:27"]), "a text tap that changed a key passed")
        XCTAssertFalse(TapMatrix.noopPass(quiet: true, changed: false, keysBefore: ["Accept now": 1], keysAfter: ["Accept now": 1],
                                          sigBefore: ["t:" + TapMatrix.liveKey("27:45")], sigAfter: ["t:" + TapMatrix.liveKey("Time's up")]),
                       "a countdown that turned into words passed")
        // A text of an open step (CPB-STEP-TEXT): the step before the tap is what must still be there after it.
        let words = ["Join the waitlist?", "Cancel"], open = ["keys": 4, "texts": 9, "b:Cancel": 1, "t:Cancel": 0, "b:Join the waitlist?": 0, "t:Join the waitlist?": 1]
        func fault(_ before: [String: Int]?, _ after: [String: Int]?, _ seenBefore: Bool = true, _ seenAfter: Bool = true, _ p: String? = nil, words w: [String]? = nil, watched: TimeInterval = 3) -> String? {{
            TapMatrix.openStepFault(words: w ?? words, before: before, after: after, seenBefore: seenBefore, seenAfter: seenAfter, watched: watched, picture: p)
        }}
        let closed = ["keys": 3, "texts": 8, "b:Cancel": 0, "t:Cancel": 0, "b:Join the waitlist?": 0, "t:Join the waitlist?": 0]
        XCTAssertNil(fault(open, open), "an open, unchanged step failed")
        XCTAssertNotNil(fault(open, closed), "a step that closed passed")
        XCTAssertNotNil(fault(closed, closed), "a step that never opened passed")
        XCTAssertNotNil(fault(open, open.merging(["texts": 10]) {{ $1 }}), "a text that came passed")
        XCTAssertNotNil(fault(open, open.merging(["keys": 3]) {{ $1 }}), "a key that went passed")
        XCTAssertNotNil(fault(open, open, false), "a picture of the closed card before the tap passed")
        XCTAssertNotNil(fault(open, open, true, false), "a picture of the closed card after the tap passed")
        XCTAssertNotNil(fault(open, open, true, true, "changed at 1,1"), "a changed picture passed")
        XCTAssertNotNil(fault(nil, open), "a step not read before the tap passed")
        XCTAssertNotNil(fault(open, nil), "a step not read after the tap passed")
        XCTAssertNotNil(fault(open, open, words: []), "a step with no words passed")
        // A tap that closes the step shows ~2 s late (review of a03c60a3): a step read open once, at once, proves nothing.
        XCTAssertNotNil(fault(open, open, watched: 0.5), "a step read only 0.5 s after the tap passed")
        func watch(closesAt: TimeInterval) -> (after: [String: Int]?, watched: TimeInterval) {{
            var clock: TimeInterval = 0
            return TapMatrix.watchOpenStep(before: open, now: {{ clock }}, read: {{ clock += 0.3; return clock > closesAt ? closed : open }}, pause: {{ clock += 0.2 }})
        }}
        let late = watch(closesAt: 2), stays = watch(closesAt: 60)
        XCTAssertNotNil(fault(open, late.after, watched: late.watched), "a step that closed 2 s after the tap passed")
        XCTAssertNil(fault(open, stays.after, watched: stays.watched), "a step that stayed open failed")
        XCTAssertTrue(stays.watched >= 3, "the watch ended early")
        XCTAssertNil(TapMatrix.watchOpenStep(before: open, now: {{ 0 }}, read: {{ nil }}, pause: {{}}).after, "an unread step was read as open")
        // A working card: a ring before the word and the waiting line move, each at its place; nothing else does.
        typealias Part = TapMatrix.Part
        func working(_ parts: [Part], ink: [(Int, Int)] = []) -> TapMatrix.CardPicture {{
            let p = picture(changed: ink)
            return TapMatrix.CardPicture(width: p.width, height: p.height, scale: p.scale, pixels: p.pixels, countdowns: [], working: parts)
        }}
        let ring = Part(name: "ring", at: CGRect(x: 2, y: 2, width: 4, height: 4)), line = Part(name: "line", at: CGRect(x: 8, y: 2, width: 10, height: 4))
        func differs(_ a: [Part], _ b: [Part], _ before: [(Int, Int)] = [(3, 3)], _ after: [(Int, Int)] = [(4, 4)]) -> String? {{
            TapMatrix.pictureDiffers(before: working(a, ink: before), after: working(b, ink: after))
        }}
        XCTAssertNil(differs([ring, line], [ring, line]), "a ring that moved failed")
        XCTAssertNil(differs([ring, line], [ring, Part(name: "line", at: CGRect(x: 8, y: 2, width: 16, height: 4))], [(3, 3)], [(4, 4), (22, 3)]), "a line that grew by its time failed")
        let right = Part(name: "line", at: CGRect(x: 20, y: 2, width: 10, height: 4)), timed = Part(name: "line", at: CGRect(x: 10, y: 2, width: 20, height: 4))
        XCTAssertNil(differs([ring, right], [ring, timed], [(3, 3)], [(4, 4), (12, 3)]), "a line set right, from 5 s to 12 s, failed")
        XCTAssertNotNil(differs([ring, right], [ring, timed], [(3, 3)], [(4, 4), (8, 3)]), "a change beside a line set right passed")
        XCTAssertNotNil(differs([ring, right], [ring, Part(name: "line", at: CGRect(x: 10, y: 2, width: 15, height: 4))]), "a line that kept neither edge passed")
        XCTAssertNotNil(differs([ring, right], [ring, Part(name: "line", at: timed.at.offsetBy(dx: 0, dy: 3))]), "a line that moved down passed")
        XCTAssertNotNil(differs([ring], [Part(name: "ring", at: CGRect(x: 0, y: 2, width: 6, height: 4))]), "a ring that kept only its right edge passed")
        XCTAssertNotNil(differs([ring, line], [ring, line], [(3, 3)], [(4, 4), (30, 15)]), "a change beside the moving parts passed")
        XCTAssertNotNil(differs([ring], [ring], [], []), "a case that expects a ring passed with none drawn")
        XCTAssertNotNil(differs([ring], [ring], [(3, 3)], []), "a ring that went passed")
        XCTAssertNotNil(differs([ring, line], [ring]), "a line that went away passed")
        XCTAssertNotNil(differs([ring, ring], [ring, ring]), "two rings passed")
        XCTAssertNotNil(differs([ring, line], [ring, Part(name: "line", at: line.at.offsetBy(dx: 5, dy: 0))]), "a line that moved passed")
        XCTAssertNotNil(differs([], [], [(3, 3)], [(4, 4)]), "with no part named, a moving ring was left out")
        let key = Part(name: "Locking…", at: CGRect(x: 300, y: 60, width: 50, height: 14)), waits = Part(name: "Waiting for the lock…", at: CGRect(x: 20, y: 66, width: 110, height: 13))
        func parts(_ texts: [Part], _ ring: Bool = true, _ line: [String] = ["Locking front door…", "Waiting for the lock…"]) -> [String]? {{
            TapMatrix.movingParts(texts: texts, word: "Locking…", moving: .init(ring: ring, line: line)).parts?.map(\\.name)
        }}
        XCTAssertEqual(parts([key, waits]), ["ring", "line"]); XCTAssertEqual(parts([key, key, waits]), ["ring", "line"], "one word exposed twice")
        XCTAssertEqual(parts([key], false, []), [], "the alarm's key has no ring")
        XCTAssertNil(parts([waits]), "a word that isn't drawn"); XCTAssertNil(parts([key]), "a line that isn't drawn")
        XCTAssertNil(parts([key, Part(name: "Something else", at: waits.at)]), "a line with other words")
        XCTAssertNil(parts([key, Part(name: key.name, at: key.at.offsetBy(dx: 0, dy: 40)), waits]), "one of two words was picked")
        let slot = TapMatrix.ringPlace(before: key.at)
        let said = TapMatrix.CardPicture(width: 1, height: 1, scale: 1, pixels: [0, 0, 0, 0], countdowns: [CGRect(x: 1, y: 2, width: 3, height: 4)], working: [Part(name: "ring", at: CGRect(x: 5, y: 6, width: 15, height: 15))])
        XCTAssertEqual(TapMatrix.leftOut(said), "countdown 1.0,2.0 3.0x4.0; ring 5.0,6.0 15.0x15.0")
        XCTAssertEqual(TapMatrix.leftOut(TapMatrix.CardPicture(width: 1, height: 1, scale: 1, pixels: [0, 0, 0, 0], countdowns: [])), "nothing"); XCTAssertEqual(TapMatrix.leftOut(nil), "no picture")
        XCTAssertTrue(slot.maxX <= key.at.minX && slot.minX > key.at.minX - 22 && slot.midY == key.at.midY, "the ring's place: \\(slot)")
        // Just before a tap: what was read is still there.
        func live(_ l: String, _ x: CGFloat, key: Bool = true, hittable: Bool = true) -> TapMatrix.Item {{
            TapMatrix.Item(label: l, isButton: key, frame: CGRect(x: x, y: 0, width: 10, height: 10), hittable: hittable)
        }}
        let place = CGRect(x: 0, y: 0, width: 10, height: 10)
        XCTAssertNil(TapMatrix.tapFault(label: "Snooze", isButton: true, at: place, live: [live("Snooze", 0)]), "a key still there was refused")
        XCTAssertNotNil(TapMatrix.tapFault(label: "Snooze", isButton: true, at: place, live: [live("Snooze", 30)]), "a key that moved was tapped")
        XCTAssertNotNil(TapMatrix.tapFault(label: "Snooze", isButton: true, at: place, live: [live("Accept now", 0)]), "another key at its place was tapped")
        XCTAssertNotNil(TapMatrix.tapFault(label: "Snooze", isButton: true, at: place, live: [live("Snooze", 0, key: false)]), "a text was tapped as a key")
        XCTAssertNotNil(TapMatrix.tapFault(label: "Snooze", isButton: true, at: place, live: [live("Snooze", 0, hittable: false)]), "a covered key was tapped")
        XCTAssertNotNil(TapMatrix.tapFault(label: "Snooze", isButton: true, at: place, live: []), "a key that went was tapped")
        XCTAssertNil(TapMatrix.tapFault(label: "27:45", isButton: false, at: place, live: [live("27:41", 0, key: false, hittable: false)]), "a ticking text was refused")
        XCTAssertNotNil(TapMatrix.tapFault(label: "27:45", isButton: false, at: place, live: [live("Time's up", 0, key: false)]), "a countdown that became words was tapped")
        XCTAssertNotNil(TapMatrix.tapFault(label: "Setpoint, now 72", isButton: true, at: place, live: [live("Setpoint, now 73", 0)]), "a key whose value changed was tapped")
        // A key with no valid point fails its row, unasked (run O: "ChargePoint, 1 plugs free" at x 1504).
        let phone = CGRect(x: 0, y: 0, width: 402, height: 874)
        XCTAssertNotNil(TapMatrix.noHitPoint(CGRect(x: 1504, y: 194, width: 174, height: 139), screen: phone), "a button off screen would be asked")
        XCTAssertNotNil(TapMatrix.noHitPoint(CGRect(x: 20, y: 20, width: 0, height: 40), screen: phone), "a button with no size would be asked")
        XCTAssertNil(TapMatrix.noHitPoint(CGRect(x: 16, y: 376, width: 370, height: 74), screen: phone), "a button on screen was refused")
        XCTAssertNotNil(TapMatrix.appKeyFault(CGRect(x: 16, y: 818, width: 370, height: 62), screen: phone), "a key centred at y 849 of 874, on the home indicator, would be tapped")
        XCTAssertNil(TapMatrix.appKeyFault(CGRect(x: 16, y: 800, width: 370, height: 62), screen: phone), "a key above the home indicator was refused")
        XCTAssertNotNil(TapMatrix.appKeyFault(CGRect(x: 1504, y: 194, width: 174, height: 139), screen: phone), "an app key off screen would be asked")
        // A tile that was switched must say so; one that keeps its old state fails.
        XCTAssertEqual(TapMatrix.turned("Coffee maker, Off"), "Coffee maker, On"); XCTAssertEqual(TapMatrix.turned("Kitchen, On · 80%"), "Kitchen, Off")
        XCTAssertNil(TapMatrix.turned("Movie time, Never run"), "a label with no on or off state")
        // A tile's time: each look takes 0.1 s, each pause 0.2 s; drawn from `on` until `off`.
        func watch(_ drawn: @escaping (Double) -> Bool) -> TapMatrix.TileTurn {{
            var t = 0.0
            return TapMatrix.watchTile(now: {{ t }}, drawn: {{ let d = drawn(t); t += 0.1; return d }}, pause: {{ t += 0.2 }})
        }}
        let slow = watch {{ $0 >= 6 }}
        XCTAssertEqual(slow.seconds ?? 0, 6.1, accuracy: 0.3); XCTAssertEqual(slow.notYet ?? 0, 5.8, accuracy: 0.3); XCTAssertFalse(slow.wentBack)
        XCTAssertEqual(watch {{ _ in true }}.seconds ?? 9, 0.1, accuracy: 0.01, "drawn at once: the first look's time, not the end of the wait")
        XCTAssertNil(watch {{ _ in false }}.seconds, "never drawn"); XCTAssertNil(watch {{ $0 >= 14.9 }}.seconds, "first seen after the limit")
        let back = watch {{ ($0 >= 1 && $0 < 2) || $0 >= 7 }}
        XCTAssertEqual(back.seconds ?? 0, 7.1, accuracy: 0.3, "the state that stays counts, not the one that went back"); XCTAssertTrue(back.wentBack)
        XCTAssertNil(watch {{ $0 >= 1 && $0 < 2 }}.seconds, "drawn for a moment only")
        XCTAssertEqual(TapMatrix.tileNote(.init(seconds: 6.12, notYet: 5.8)), " new state drawn 6.1 s after the command (not yet at 5.8 s)")
        // The strip a card's taps are compared with after an app was in front: the first one, or one that holds still.
        func strips(_ drawn: [(until: TimeInterval, strip: String)]) -> String {{
            var clock: TimeInterval = 0
            return TapMatrix.retakenBase(first: "home", now: {{ clock }}, read: {{ clock += 0.5; return drawn.first {{ clock <= $0.until }}?.strip ?? "" }}, pause: {{ clock += 0.5 }}).base
        }}
        XCTAssertEqual(strips([(99, "home")]), "home"); XCTAssertEqual(strips([(6, "zooming"), (99, "home")]), "home", "a strip still moving after 3 s was taken")
        XCTAssertEqual(strips([(9.4, "zooming"), (99, "home")]), "home", "the first strip, drawn again at the end, was refused")
        XCTAssertEqual(strips([(2, "zooming"), (99, "dots")]), "dots", "a strip that holds still was refused")
        XCTAssertEqual(strips([(9.4, "zooming"), (99, "late")]), "", "a strip that had just changed was taken"); XCTAssertEqual(strips([]), "", "no picture was taken for a strip")
        XCTAssertEqual(TapMatrix.lateNote(["a"], ["a"]), ""); XCTAssertTrue(TapMatrix.lateNote([], ["checkPlugs"]).contains("checkPlugs"), "a send after the first reading isn't told")
        // The app's one key: a row and its own title are one; any other two are ambiguous.
        func match(_ kind: String, _ l: String, _ x: CGFloat, width: CGFloat = 50, inside: [TapMatrix.AppMatch] = []) -> TapMatrix.AppMatch {{
            TapMatrix.AppMatch(kind: kind, label: l, frame: CGRect(x: x, y: 0, width: width, height: 20), isText: kind == "Text", inside: inside)
        }}
        let title = match("Text", "Home Assistant", 82), row = match("Button", "Home Assistant, Our Home", 16, width: 370, inside: [title])
        XCTAssertEqual(TapMatrix.appKey([row, title]), 0, "a row and its own title")
        XCTAssertEqual(TapMatrix.appKey([title, row]), 1, "a title, then its row")
        XCTAssertEqual(TapMatrix.appKey([title]), 0, "the only match")
        XCTAssertNil(TapMatrix.appKey([row, match("Text", "Home Assistant", 200)]), "a text on the row, but not its child, was taken for its title")
        XCTAssertNil(TapMatrix.appKey([row, match("Text", "Home Assistant", 390)]), "a text beside the row was taken for its title")
        let wide = match("Text", "Home Assistant", 370)
        XCTAssertNil(TapMatrix.appKey([match("Button", "Home Assistant, Our Home", 16, width: 370, inside: [wide]), wide]), "a child that sticks out of the row was taken for its title")
        XCTAssertNil(TapMatrix.appKey([row, match("Button", "Home Assistant, Second", 16, width: 370, inside: [title]), title]), "a text inside two buttons was resolved")
        XCTAssertNil(TapMatrix.appKey([row, match("Button", "Home Assistant", 200)]), "one of two buttons was picked")
        let link = match("Link", "Home Assistant", 82)
        XCTAssertNil(TapMatrix.appKey([match("Button", "Home Assistant, Our Home", 16, width: 370, inside: [link]), link]), "a link inside a row was taken for its title")
        XCTAssertNil(TapMatrix.appKey([title, match("Text", "Home Assistant", 200)]), "one of two texts was picked")
        XCTAssertNil(TapMatrix.appKey([title], refused: [row]), "a refused button's own title was tapped in its place")
        XCTAssertEqual(TapMatrix.appKey([row, title], refused: [match("Button", "Home Assistant, far", 1504)]), 0, "another button, off screen, blocked the row")
        XCTAssertNil(TapMatrix.appKey([]), "nothing resolved")
        // A setting's switch, read from its picture (x 3): on, off, and what isn't one; then what counts as saved.
        func column(_ parts: [(UInt8, Int)]) -> [UInt8] {{ parts.flatMap {{ [UInt8](repeating: $0.0, count: $0.1 * 3) }} }}
        let onDrawn = TapMatrix.switchIn(column([(29, 30), (242, 5), (17, 18), (242, 5), (29, 30)]), scale: 3), offDrawn = TapMatrix.switchIn(column([(29, 20), (58, 28), (29, 40)]), scale: 3)
        XCTAssertEqual(onDrawn?.on, true); XCTAssertEqual(onDrawn?.middle ?? 0, 44, accuracy: 0.01); XCTAssertEqual(offDrawn?.on, false); XCTAssertEqual(offDrawn?.middle ?? 0, 34, accuracy: 0.01)
        for (parts, why) in [([(29, 88)], "an empty row"), ([(29, 30), (242, 28), (29, 30)], "a light block without a thumb"), ([(29, 30), (58, 12), (29, 46)], "a short grey piece"),
                             ([(29, 10), (58, 14), (29, 6), (58, 8), (29, 50)], "two grey pieces"), ([(58, 88)], "a grey card"), ([(29, 40), (242, 6), (29, 42)], "a word")] as [([(UInt8, Int)], String)] {{
            XCTAssertNil(TapMatrix.switchIn(column(parts), scale: 3), why)
        }}
        // Where the switch is and what it shows, together: at full size, and on a sheet iOS draws at 96 %. The picture is drawn here by its shape, x 3, as the column 6 pt right of `x`.
        func pictured(_ f: CGRect, on: Bool, x: CGFloat, top: CGFloat) -> [UInt8] {{
            let k = f.width / 46, across = x + 6 - f.midX
            func reach(_ q: CGFloat, _ r: CGFloat) -> CGFloat {{ max(r * r - q * q, 0).squareRoot() }}
            let half = reach(max(abs(across) - 9 * k, 0), 14 * k), thumb = reach(across - (on ? 9 : -9) * k, 9 * k)
            return (0..<264).map {{ i in
                let y = abs(top + (CGFloat(i) + 0.5) / 3 - f.midY)
                return y > half ? 29 : y <= thumb ? (on ? 17 : 120) : (on ? 242 : 58)
            }}
        }}
        let sheetTitle = CGRect(x: 86.7, y: 576.2, width: 78.4, height: 17), smaller = CGRect(x: 319.1, y: 579.5, width: 44.2, height: 26.9), fullSize = CGRect(x: 324, y: 570.7, width: 46, height: 28)
        for (own, middle) in [(fullSize, CGFloat(347)), (smaller, 341.2)] {{
            for on in [true, false] {{
                guard let f = TapMatrix.switchBeside([own, CGRect(x: 16, y: 560, width: 370, height: 62)], title: sheetTitle) else {{ XCTFail("no switch at \\(own)"); continue }}
                XCTAssertEqual(f.midX, middle, accuracy: 0.05)
                let read = TapMatrix.switchIn(pictured(f, on: on, x: f.midX, top: sheetTitle.midY - 44), scale: 3)
                XCTAssertEqual(read?.on, on, "\\(own)"); XCTAssertEqual((read?.middle ?? 0) + sheetTitle.midY - 44, f.midY, accuracy: 0.5)
            }}
        }}
        // The real picture of 12-23, pixel by pixel: read in the switch's own column, refused in the one for a full-size page (x 347), as that night.
        func pixels(_ parts: [(UInt8, Int)]) -> [UInt8] {{ parts.flatMap {{ [UInt8](repeating: $0.0, count: $0.1) }} }}
        XCTAssertEqual(TapMatrix.switchIn(pixels([(15, 68), (27, 48), (55, 80), (27, 48), (15, 20)]), scale: 3)?.on, false)
        XCTAssertNil(TapMatrix.switchIn(pixels([(15, 68), (27, 49), (42, 1), (55, 75), (56, 1), (41, 1), (27, 49), (15, 20)]), scale: 3), "the wrong column was read")
        for (w, h) in [(44.2, 28.0), (46, 25), (34, 34), (41, 25), (48, 29.2)] {{
            XCTAssertNil(TapMatrix.switchBeside([CGRect(x: 319, y: 593 - h / 2, width: w, height: h)], title: sheetTitle), "\\(w) x \\(h) was taken for a switch")
        }}
        XCTAssertNil(TapMatrix.switchBeside([smaller, smaller.offsetBy(dx: -60, dy: 0)], title: sheetTitle), "one of two switches was picked")
        XCTAssertNil(TapMatrix.switchBeside([smaller.offsetBy(dx: 0, dy: 60)], title: sheetTitle), "another row's switch"); XCTAssertNil(TapMatrix.switchBeside([], title: sheetTitle))
        XCTAssertNil(TapMatrix.keptFault([true, false, false], want: "changed")); XCTAssertNil(TapMatrix.keptFault([true, false, false], want: "same")); XCTAssertNil(TapMatrix.keptFault([true, true, true], want: "same"))
        XCTAssertNotNil(TapMatrix.keptFault([true, false, true], want: "changed"), "a switch that moved without saving"); XCTAssertNotNil(TapMatrix.keptFault([true, false, true], want: "same"))
        XCTAssertNotNil(TapMatrix.keptFault([true, true, false], want: "same"), "a setting saved without showing it"); XCTAssertNotNil(TapMatrix.keptFault([true, true, true], want: "changed"), "a dead switch")
        XCTAssertNil(TapMatrix.keptFault([true, true, true], want: "still")); XCTAssertNotNil(TapMatrix.keptFault([false, true, true], want: "still"), "a switch that is off limits moved")
        XCTAssertNil(TapMatrix.keptFault([false, false, false], want: "off")); XCTAssertNotNil(TapMatrix.keptFault([false, true, true], want: "off"), "on without its permission")
        XCTAssertNotNil(TapMatrix.keptFault([false, false, true], want: "off")); XCTAssertNotNil(TapMatrix.keptFault([true, true, true], want: "no such word"))
        // Behind the app's own question the page is dimmed: a switch still on is told by the same shape, one that is off never as on.
        func behind(_ k: Double) -> (middle: CGFloat, on: Bool)? {{ TapMatrix.switchIn(column([(29, 30), (242, 5), (17, 18), (242, 5), (29, 30)]).map {{ UInt8(Double($0) * k) }}, scale: 3, dimmed: true) }}
        XCTAssertEqual(behind(0.52)?.on, true); XCTAssertEqual(behind(0.8)?.on, true); XCTAssertEqual(behind(1)?.on, true); XCTAssertNil(behind(0.3), "too dark to tell")
        for k in [0.5, 0.8, 1] {{ XCTAssertNil(TapMatrix.switchIn(column([(29, 20), (58, 28), (29, 40)]).map {{ UInt8(Double($0) * k) }}, scale: 3, dimmed: true), "a switch that is off, dimmed to \\(k)") }}
        XCTAssertNil(TapMatrix.switchIn(column([(29, 30), (242, 28), (29, 30)]), scale: 3, dimmed: true), "a light block")
        // One of several settings a case taps: it has to have been the other way, and to have moved.
        XCTAssertNil(TapMatrix.movedFault(from: true, now: false, to: "Off")); XCTAssertNil(TapMatrix.movedFault(from: false, now: true, to: "On"))
        for (from, now, to) in [(true, true, "Off"), (false, false, "Off"), (false, false, "On"), (true, true, "On"), (true, false, "On"), (false, true, "Off"), (true, false, "off")] {{ XCTAssertNotNil(TapMatrix.movedFault(from: from, now: now, to: to), "\\(from) \\(now) \\(to)") }}
        XCTAssertTrue(TapMatrix.isRowTitle(CGRect(x: 82, y: 412, width: 90, height: 22))); XCTAssertFalse(TapMatrix.isRowTitle(CGRect(x: 20, y: 120, width: 180, height: 41)), "the page's own title was taken for its row's")
        // What a switch saved in the brain: the one change, exactly, once.
        func put(_ body: [String: Any], _ to: String = "settings", _ method: String = "PUT") -> [String: Any] {{ ["method": method, "path": "/api/hearth_brain/sandbox/phone/" + to, "body": body] }}
        let off: [String: Any] = ["alerts": ["offer": false]], log = {{ TapMatrix.StubLog(entries: $0) }}
        XCTAssertNil(TapMatrix.savesFault(log([put(off)]), want: off)); XCTAssertNil(TapMatrix.savesFault(log([]), want: nil)); XCTAssertNil(TapMatrix.savesFault(log([put([:], "settings", "GET")]), want: nil))
        for (sent, why) in [([], "nothing was saved"), ([put(off), put(off)], "it was saved twice"), ([put(["alerts": ["offer": true]])], "the wrong value"), ([put(["alerts": ["move": false]])], "another alert"),
                            ([put(["alerts": ["offer": false], "avoidShared": true])], "more than was meant"), ([put(off, "credentials")], "a sign-in"), ([put(off), put([:], "credentials", "DELETE")], "a sign-in beside it")] as [([[String: Any]], String)] {{
            XCTAssertNotNil(TapMatrix.savesFault(log(sent), want: off), why)
        }}
        XCTAssertNotNil(TapMatrix.savesFault(log([put(off)]), want: nil), "a setting of the phone's own was sent to the brain"); XCTAssertNotNil(TapMatrix.savesFault(TapMatrix.StubLog(entries: [], readable: false), want: off))
        XCTAssertTrue(TapMatrix.leavesState(log([put(off)])), "a saved setting was left for the next case")
        // A day switch says nothing is sent: a save after its mark fails the case though it declares no `kept`, and one before the mark its set-up.
        XCTAssertNotNil(TapMatrix.settingFault(log([put(off)]), expect: ["outcome": "appNoSend"], switched: true), "a day switch saved a setting in the brain"); XCTAssertNil(TapMatrix.settingFault(log([]), expect: ["outcome": "appNoSend"], switched: true))
        XCTAssertNotNil(TapMatrix.settingFault(log([put(off)]), expect: ["outcome": "appNoSend", "kept": "still"], switched: false)); XCTAssertNil(TapMatrix.settingFault(log([put(off)]), expect: ["outcome": "appSaves", "setting": off, "kept": "changed"], switched: true))
        XCTAssertNil(TapMatrix.setupSend(log([]), declared: [])); XCTAssertNotNil(TapMatrix.setupSend(log([put(off)]), declared: []), "a set-up step saved a setting in the brain"); XCTAssertNotNil(TapMatrix.setupSend(log([put(off, "credentials", "POST")]), declared: []))
        for (ask, own) in [("“Hearth” Would Like Full Access to Your Calendar", true), ("“Hearth” Would Like to Send You Notifications", false), ("“Maps” Would Like Full Access to Your Calendar", false)] {{
            XCTAssertEqual(TapMatrix.calendarAsk.evaluate(with: ["label": ask]), own, ask)
        }}
        XCTAssertNotNil(TapMatrix.keptFault([true, false], want: "same"), "a page not read again"); XCTAssertNotNil(TapMatrix.keptFault([], want: "same"))
        // A row's own control: right of its title and level with it, never the next row's, never a button around the row.
        let rowTitle = CGRect(x: 82, y: 412, width: 90, height: 22)
        for (key, own) in [(CGRect(x: 324, y: 419, width: 46, height: 28), true), (CGRect(x: 324, y: 437, width: 46, height: 28), true), (CGRect(x: 324, y: 371, width: 46, height: 28), false),
                           (CGRect(x: 324, y: 475, width: 46, height: 28), false), (CGRect(x: 16, y: 400, width: 370, height: 60), false), (CGRect(x: 20, y: 412, width: 34, height: 34), false), (CGRect(x: 324, y: 419, width: 0, height: 28), false)] {{
            XCTAssertEqual(TapMatrix.isBeside(key, title: rowTitle), own, "\\(key)")
        }}
        // A key below or above what the page shows is scrolled to; one off to the side, covered, or one of two isn't.
        func at(_ y: CGFloat, x: CGFloat = 16, kind: String = "Button") -> TapMatrix.AppMatch {{
            TapMatrix.AppMatch(kind: kind, label: "Card style", frame: CGRect(x: x, y: y, width: 370, height: 62), isText: kind == "Text")
        }}
        func drag(_ hits: [TapMatrix.AppMatch], _ scrolling: Bool = false) -> CGFloat? {{ TapMatrix.scrollTo(hits, screen: phone, scrolling: scrolling)?.drag }}
        XCTAssertTrue((drag([at(1124), at(1137, kind: "Text")]) ?? 0) < -100, "a key below the page wasn't scrolled to")
        XCTAssertTrue((drag([at(-300)]) ?? 0) > 100, "a key above the page wasn't scrolled to")
        XCTAssertTrue(abs(drag([at(5000)]) ?? 999) < phone.height / 2, "the drag leaves the page")
        XCTAssertNil(drag([at(400)]), "a covered key was scrolled")
        XCTAssertNil(drag([at(1124, x: 1504)]), "a key off to the side was scrolled to")
        XCTAssertNil(drag([at(1124), at(1300)]), "one of two keys was scrolled to")
        XCTAssertNil(drag([at(1137, kind: "Text")]), "a text alone was scrolled to")
        XCTAssertNotNil(drag([at(818)], true), "Card style at y 849 of 874, beside the home indicator, stopped the scroll")
        XCTAssertNotNil(drag([at(780)], true), "a key near the page's foot, under its bars, stopped the scroll")
        XCTAssertTrue((drag([at(818)]) ?? 0) < -100, "a key on the home indicator wasn't scrolled away from it")
        XCTAssertNil(drag([at(800)]), "a key on the screen was scrolled before any scroll was needed")
        XCTAssertNil(drag([at(400)], true), "the scroll went on past the key")
        // QA-270: a read counts only once the late answer to that service is out.
        let turnOn: [String: Any] = ["path": "/api/services/script/turn_on", "t": 100.0]
        func reads(_ path: String, at t: Double, _ first: [String: Any]) -> Bool {{ TapMatrix.readAfter("script.turn_on", entries: [first, ["path": path, "t": t]]) }}
        XCTAssertTrue(reads("/api/states/script.movie_time", at: 105.2, turnOn), "the read after the answer wasn't seen")
        XCTAssertFalse(reads("/api/states/script.movie_time", at: 104.9, turnOn), "a read before the answer counted")
        XCTAssertFalse(reads("/api/services/script/turn_on", at: 105.2, turnOn), "another call counted as a read")
        XCTAssertFalse(reads("/api/states", at: 105.2, ["path": "/api/services/light/turn_on", "t": 100.0]), "a read with no such call counted")
        // "Your widgets": the tile in that row, never the heading's "Add" or the Connections row of the same name.
        let heading = CGRect(x: 32, y: 200, width: 100, height: 16), below = CGRect(x: 32, y: 460, width: 100, height: 16)
        func tile(_ x: CGFloat, y: CGFloat = 230, kind: String = "Button") -> TapMatrix.AppMatch {{
            TapMatrix.AppMatch(kind: kind, label: "Add", frame: CGRect(x: x, y: y, width: 174, height: 200), isText: kind == "Text")
        }}
        let small = TapMatrix.AppMatch(kind: "Button", label: "Add", frame: CGRect(x: 320, y: 192, width: 66, height: 32), isText: false)
        XCTAssertEqual(TapMatrix.stripTile([small, tile(1504)], heading: heading, next: below), tile(1504), "the heading's Add hid the tile")
        XCTAssertNil(TapMatrix.stripTile([small], heading: heading, next: below), "the heading's Add was taken for the tile")
        XCTAssertNil(TapMatrix.stripTile([tile(16, y: 490)], heading: heading, next: below), "a Connections row was taken for the tile")
        XCTAssertNil(TapMatrix.stripTile([tile(16), tile(202)], heading: heading, next: below), "one of two tiles was picked")
        XCTAssertNil(TapMatrix.stripTile([tile(16, kind: "Text")], heading: heading, next: below), "a text was taken for the tile")
        XCTAssertNil(TapMatrix.stripDrag(tile(16).frame, screen: phone), "a tile on the screen was dragged")
        XCTAssertTrue((TapMatrix.stripDrag(tile(1504).frame, screen: phone) ?? 0) < -100, "a tile to the right wasn't dragged to")
        XCTAssertTrue((TapMatrix.stripDrag(tile(-600).frame, screen: phone) ?? 0) > 100, "a tile to the left wasn't dragged to")
        XCTAssertTrue(abs(TapMatrix.stripDrag(tile(5000).frame, screen: phone) ?? 999) < phone.width, "the drag leaves the screen")
        XCTAssertNotNil(TapMatrix.stripDrag(tile(phone.width - 100).frame, screen: phone), "a tile half off the screen was tapped")
        // A row on the home indicator with its own title above it is scrolled to; any other text on the screen stops that.
        let low = TapMatrix.AppMatch(kind: "Button", label: "Card style, Classic", frame: CGRect(x: 16, y: 818, width: 370, height: 62), isText: false, inside: [at(790, kind: "Text")])
        XCTAssertEqual(TapMatrix.toScroll(found: [at(790, kind: "Text")], refused: [low]), [low], "a row's own title stopped the scroll to it")
        XCTAssertEqual(TapMatrix.toScroll(found: [], refused: [low]), [low]); XCTAssertNotNil(drag(TapMatrix.toScroll(found: [at(790, kind: "Text")], refused: [low])))
        XCTAssertEqual(TapMatrix.toScroll(found: [at(300, kind: "Text")], refused: [low]), [], "another text was taken for the row's title")
        XCTAssertEqual(TapMatrix.toScroll(found: [at(300)], refused: [low]), [], "a second key was scrolled past")
        // Only the key that was sought is tapped after the scroll: its label, kind, x and size.
        let sought = at(1124)
        XCTAssertTrue(TapMatrix.sameKey(sought, at(400)), "the key itself, higher on the page, was refused")
        XCTAssertFalse(TapMatrix.sameKey(sought, at(400, kind: "Link")), "another kind")
        XCTAssertFalse(TapMatrix.sameKey(sought, at(400, x: 30)), "another place across the page")
        for size in [CGSize(width: 180, height: 62), CGSize(width: 370, height: 40)] {{
            XCTAssertFalse(TapMatrix.sameKey(sought, .init(kind: "Button", label: "Card style", frame: CGRect(origin: CGPoint(x: 16, y: 400), size: size), isText: false)), "another size \\(size)")
        }}
        XCTAssertFalse(TapMatrix.sameKey(sought, .init(kind: "Button", label: "Card style, Thermostat", frame: CGRect(x: 16, y: 400, width: 370, height: 62), isText: false)), "another label")
        XCTAssertFalse(TapMatrix.samePlace(row, match("Button", "Home Assistant, Our Home", 40)), "a row that moved was tapped")
        XCTAssertFalse(TapMatrix.samePlace(row, match("Button", "Sign out", 16)), "another key at its place was tapped")
        XCTAssertFalse(TapMatrix.proofIsNew("Discard changes?", before: ["Discard changes?"], drawnNow: true),
                       "a proof already drawn before the action counted")
        XCTAssertFalse(TapMatrix.proofIsNew("Discard changes?", before: [], drawnNow: false), "a proof not drawn (or covered) counted")
        XCTAssertTrue(TapMatrix.proofIsNew("Discard changes?", before: [], drawnNow: true), "a new proof didn't count")
        // Rerun L: the "on the Home Screen" proof is re-taken only from the Home Screen, with the card on it.
        XCTAssertTrue(TapMatrix.mayRebaseline(front: "springboard", cardFound: true), "the Home Screen's proof couldn't be re-taken")
        XCTAssertFalse(TapMatrix.mayRebaseline(front: "hearth", cardFound: true), "an app in front became the Home Screen's proof")
        XCTAssertFalse(TapMatrix.mayRebaseline(front: "springboard", cardFound: false), "a page without the card became the proof")
        // A tap that really left an app in front still fails, whatever the proof is re-taken to afterwards.
        for app in ["hearth", "safari", "appstore", "other"] {{
            XCTAssertFalse(TapMatrix.isQuiet(front: app, TapMatrix.StubLog(entries: [])), "\\(app) in front counted as a quiet tap")
        }}
        XCTAssertTrue(TapMatrix.isQuiet(front: "springboard", TapMatrix.StubLog(entries: [])), "a quiet Home Screen tap failed")
        // A scoped run skips a row only when its scope lists it as out, and never one it lists as in.
        XCTAssertTrue(TapMatrix.skips("R-OUT", inScope: ["R-IN"], outOfScope: ["R-OUT"]), "an out-of-scope row was tapped")
        XCTAssertFalse(TapMatrix.skips("R-IN", inScope: ["R-IN"], outOfScope: ["R-OUT"]), "an in-scope row was skipped")
        XCTAssertFalse(TapMatrix.skips("R-NEW", inScope: ["R-IN"], outOfScope: ["R-OUT"]), "an unknown row was skipped")
        XCTAssertFalse(TapMatrix.skips("R-BOTH", inScope: ["R-BOTH"], outOfScope: ["R-BOTH"]), "an undecided row was skipped")
        for row in ["R-IN", "R-OUT", "R-NEW", "UNMAPPED-BUTTON"] {{
            XCTAssertFalse(TapMatrix.skips(row, inScope: [], outOfScope: []), "a full run skipped \\(row)")
        }}
        // The alarm reset runs after a panel, door or garage command only (its own launches are few).
        XCTAssertEqual(TapMatrix.leavesOperation(["alarm_control_panel.alarm_arm_away", "light.turn_on", "lock.unlock", "cover.open_cover"]),
                       ["alarm_control_panel.alarm_arm_away", "lock.unlock", "cover.open_cover"], "the alarm card's commands")
        // Nothing sent, but a record written: it is taken away. A sent command goes the old way, with or without a record.
        XCTAssertEqual(TapMatrix.cleanUp(sent: [], wrote: true), .record, "a record nobody took away"); XCTAssertEqual(TapMatrix.cleanUp(sent: [], wrote: false), .nothing)
        for wrote in [true, false] {{ XCTAssertEqual(TapMatrix.cleanUp(sent: ["alarm_control_panel.alarm_disarm"], wrote: wrote), .command) }}
        // A group that clears the alarm's record itself starts only on a card with nothing left over (345's red run). The header's own "Check again" is no leftover.
        let clears = [["target": ["steps": [["alarmRecord": "clear"]]]]] as [[String: Any]], cleanKeys = ["Check again", "Unlock Front Door", "Open Garage", "Disarm, Disarm"]
        XCTAssertNil(TapMatrix.startFault(clears, keys: cleanKeys), "a clean start was stopped")
        for left in ["Check again: Disarm, Check again: Disarm", "Try again: Arm home, Try again: Arm home", "Try again, Lock Front Door", "Try again, Unlock Front Door", "Check again Front Door", "Check again Garage"] {{
            XCTAssertEqual(TapMatrix.startFault(clears, keys: cleanKeys + [left]), "HARNESS FAULT: start not clean, nothing tapped: " + left)
            XCTAssertNil(TapMatrix.startFault([["target": ["steps": [["tap": "Disarm"]]]]], keys: [left]), "a group that clears nothing was stopped")
        }}
        // A key tapped again (345's green run, 2026-12-25): marked on a card that asks nothing, never on one that asks; anything else is told before the first tap.
        let twice = {{ (mark: Bool) -> [[String: Any]] in [["tap": "Disarm"], ["waitDrawn": "Disarm"], mark ? ["tap": "Disarm", "again": true] : ["tap": "Disarm"]] }}
        XCTAssertNil(TapMatrix.secondTapFault(twice(true), asks: false), "a marked second tap was stopped"); XCTAssertNil(TapMatrix.secondTapFault(twice(false), asks: true), "ChargePoint's answer was stopped")
        for (steps, asks) in [(twice(false), false), (twice(true), true), ([["tap": "Disarm", "again": true]], false), ([["tapTwice": "Disarm"], ["tap": "Disarm"]], false)] as [([[String: Any]], Bool)] {{
            XCTAssertEqual(TapMatrix.secondTapFault(steps, asks: asks)?.hasPrefix("NOT TAPPED: this case can't run"), true, "it ran: \\(steps) \\(asks)")
        }}
        XCTAssertNil(TapMatrix.secondTapFault([["tap": "Snooze"], ["tap": "Not yet"], ["tap": "Arm home"], ["tap": "Not yet"]], asks: false), "a closing key isn't a repeat")
        XCTAssertTrue(TapMatrix.asks("cp-near") && TapMatrix.asks("cp-widget") && TapMatrix.asks("cp-lock") && !TapMatrix.asks("widget") && !TapMatrix.asks("app"))
        XCTAssertNil(TapMatrix.againFault("Disarm", questions: 0), "no question is open, and the tap was held back")
        for open in [-1, 1, 2] {{ XCTAssertEqual(TapMatrix.againFault("Disarm", questions: open)?.hasPrefix("NOT TAPPED"), true, "tapped with \\(open) questions") }}
        XCTAssertEqual(TapMatrix.againWords("Disarm", missing: [], read: ["No answer yet", "Disarm"], waited: 2), " PICTURE AS THE LIST right before 'Disarm' again, 2.0 s after iOS's list had it: No answer yet | Disarm")
        XCTAssertTrue(TapMatrix.againWords("Disarm", missing: ["No answer yet"], read: ["Armed home", "Disarm"], waited: nil).hasPrefix(" PICTURE DIFFERS FROM iOS's LIST, not drawn: [\\"No answer yet\\"], right"), "an old picture wasn't said")
        XCTAssertTrue(TapMatrix.againWords("Disarm", missing: ["Disarm"], read: [], waited: nil).hasPrefix(" PICTURE NOT READ"), "an unread picture passed for one")
        // 2026-12-21: a widget step and close are judged by the card's live elements, never by pixels.
        let step = ["Tap Accept now again to confirm", "Not yet", "Accept now"], all = Set(step)
        func stepPass(quiet: Bool = true, words: [String] = step, before: Set<String> = ["Accept now"], after: Set<String> = all) -> Bool {{
            TapMatrix.stepPass(quiet: quiet, all: words, baseKeys: base, before: before, after: after)
        }}
        XCTAssertTrue(stepPass(), "a live-drawn step (its words new since the tap) failed")
        XCTAssertFalse(stepPass(quiet: false), "a step that sent or opened something passed")
        XCTAssertFalse(stepPass(after: ["Not yet", "Accept now"]), "a step with its caption not drawn passed")
        XCTAssertFalse(stepPass(after: ["Tap Accept now again to confirm", "Accept now"]), "a step with no Not yet passed")
        XCTAssertFalse(stepPass(after: []), "an unread (empty) card passed as a step")
        XCTAssertFalse(stepPass(before: all), "a step already drawn before the tap passed (the tap didn't cause it)")
        XCTAssertFalse(stepPass(before: ["Not yet"]), "a step whose Not yet was drawn before the tap passed")
        XCTAssertFalse(stepPass(words: []), "a step that names no words passed")
        XCTAssertFalse(stepPass(words: ["Accept now"], after: ["Accept now"]), "a step of base keys only (nothing new drawn) passed")
        let left = ["b:Leave=1", "b:Not yet=0", "buttons=6", "texts=14"]
        XCTAssertTrue(TapMatrix.oneTextMore(["b:Leave=1", "b:Not yet=0", "buttons=6", "texts=15"], than: left), "the line a failure leaves wasn't allowed")
        for other in [left, ["b:Leave=1", "b:Not yet=0", "buttons=6", "texts=16"], ["b:Leave=1", "b:Not yet=0", "buttons=6", "texts=13"], ["b:Leave=1", "b:Not yet=1", "buttons=6", "texts=15"],
                      ["b:Leave=1", "b:Not yet=0", "buttons=7", "texts=15"], ["b:Leave=1", "buttons=6", "texts=15"], []] {{
            XCTAssertFalse(TapMatrix.oneTextMore(other, than: left), "\\(other) passed as the base")
        }}
        XCTAssertTrue(TapMatrix.liveCloses(keyCounts: ["Accept now": 1, "Snooze": 1], absentDrawn: []), "a live close failed")
        XCTAssertFalse(TapMatrix.liveCloses(keyCounts: [:], absentDrawn: []), "a close with no base keys passed")
        XCTAssertFalse(TapMatrix.liveCloses(keyCounts: ["Accept now": 1, "Snooze": 0], absentDrawn: []), "a close with a key missing passed")
        XCTAssertFalse(TapMatrix.liveCloses(keyCounts: ["Accept now": 2, "Snooze": 1], absentDrawn: []), "a close with a key drawn twice passed")
        XCTAssertFalse(TapMatrix.liveCloses(keyCounts: ["Accept now": -1, "Snooze": 1], absentDrawn: []), "an unscoped read passed as a close")
        XCTAssertFalse(TapMatrix.liveCloses(keyCounts: ["Accept now": 1, "Snooze": 1], absentDrawn: ["Not yet"]), "a close with Not yet left passed")
        // Rerun B: a step's own key that isn't a stage key ("10 min") counts as a key; a caption as a text.
        XCTAssertTrue(TapMatrix.drawnOnce(mustBeKey: false, keys: 1, texts: {{ 1 }}), "the step's own key (10 min) wasn't drawn")
        XCTAssertTrue(TapMatrix.drawnOnce(mustBeKey: false, keys: 0, texts: {{ 1 }}), "a caption wasn't drawn")
        XCTAssertFalse(TapMatrix.drawnOnce(mustBeKey: true, keys: 0, texts: {{ 1 }}), "Not yet as text only counted as its key")
        XCTAssertFalse(TapMatrix.drawnOnce(mustBeKey: false, keys: 2, texts: {{ 0 }}), "a word drawn as two keys counted once")
        XCTAssertFalse(TapMatrix.drawnOnce(mustBeKey: false, keys: 0, texts: {{ 2 }}), "a caption drawn twice counted once")
        XCTAssertFalse(TapMatrix.drawnOnce(mustBeKey: false, keys: 0, texts: {{ 0 }}), "a word not drawn counted")
        // A step and a close are also SEEN, after a re-host (OCR): words, never "some pixels changed".
        let stepKeys = ["Not yet", "Accept now"]
        XCTAssertTrue(TapMatrix.stepVisible(all: step, keys: stepKeys, keyCount: {{ _ in 1 }}, drawsAll: {{ _ in true }}), "a seen step failed")
        XCTAssertFalse(TapMatrix.stepVisible(all: step, keys: stepKeys, keyCount: {{ _ in 1 }}, drawsAll: {{ _ in false }}),
                       "a step whose caption isn't seen passed")
        XCTAssertFalse(TapMatrix.stepVisible(all: step, keys: stepKeys, keyCount: {{ $0 == "Not yet" ? 0 : 1 }}, drawsAll: {{ _ in true }}),
                       "a step whose Not yet isn't seen as a key passed (the caption's words alone)")
        XCTAssertFalse(TapMatrix.stepVisible(all: step, keys: stepKeys, keyCount: {{ _ in 2 }}, drawsAll: {{ _ in true }}),
                       "a step with a key seen twice passed")
        XCTAssertFalse(TapMatrix.stepVisible(all: [], keys: [], keyCount: {{ _ in 1 }}, drawsAll: {{ _ in true }}), "a step with no words passed as seen")
        let lines = ["accept now", "harbor garage", "snooze"]
        XCTAssertTrue(TapMatrix.closeVisible(base: lines, after: lines, absentDrawn: false), "a seen close failed")
        XCTAssertFalse(TapMatrix.closeVisible(base: lines, after: lines, absentDrawn: true), "a close with a step word still seen passed")
        XCTAssertFalse(TapMatrix.closeVisible(base: lines, after: ["accept now", "harbor garage", "not yet"], absentDrawn: false),
                       "a close that doesn't draw the base card passed")
        XCTAssertFalse(TapMatrix.closeVisible(base: [], after: [], absentDrawn: false), "a close with no base read passed as seen")
        // A no-op is proven by the card's live keys as well as its pixels (which can hold still).
        let keys = ["Accept now": 1, "Snooze": 1, "Not yet": 0, "Cancel": 0]
        XCTAssertTrue(TapMatrix.keysUnchanged(before: keys, after: keys), "an unchanged card failed the no-op")
        XCTAssertFalse(TapMatrix.keysUnchanged(before: nil, after: keys), "a no-op whose keys weren't read before passed")
        XCTAssertFalse(TapMatrix.keysUnchanged(before: [:], after: [:]), "a no-op with nothing read passed")
        XCTAssertFalse(TapMatrix.keysUnchanged(before: keys, after: ["Accept now": 1, "Snooze": 1, "Not yet": 1, "Cancel": 0]),
                       "a tap that opened a step (Not yet drawn) passed as a no-op")
        XCTAssertFalse(TapMatrix.keysUnchanged(before: keys, after: ["Accept now": 0, "Snooze": 1, "Not yet": 0, "Cancel": 0]),
                       "a tap that took a key away passed as a no-op")
        XCTAssertFalse(TapMatrix.keysUnchanged(before: keys.mapValues {{ _ in -1 }}, after: keys.mapValues {{ _ in -1 }}),
                       "two unscoped reads (the card not found) passed as a no-op")
        // Review of bf707634: a no-op also needs every key and text unchanged (a text-only change fails).
        let sig = ["b:Accept now", "b:Snooze", "t:Other port free"]
        func noop(quiet: Bool = true, changed: Bool = false, after: [String: Int] = keys, sigB: [String]? = sig, sigA: [String]? = sig) -> Bool {{
            TapMatrix.noopPass(quiet: quiet, changed: changed, keysBefore: keys, keysAfter: after, sigBefore: sigB, sigAfter: sigA)
        }}
        XCTAssertTrue(noop(), "an unchanged card failed the no-op")
        XCTAssertFalse(noop(sigA: ["b:Accept now", "b:Snooze", "t:Other port in use"]), "a tap that changed only a text passed as a no-op")
        XCTAssertFalse(noop(sigA: nil), "a no-op whose card wasn't read after passed")
        XCTAssertFalse(noop(sigB: nil), "a no-op whose card wasn't read before passed")
        XCTAssertFalse(noop(sigB: [], sigA: []), "a no-op with an empty read passed")
        XCTAssertFalse(noop(changed: true), "a no-op whose fresh pictures differ passed")
        XCTAssertFalse(noop(quiet: false), "a no-op that sent or opened something passed")
        XCTAssertFalse(noop(after: ["Accept now": 1, "Snooze": 1, "Not yet": 1, "Cancel": 0]), "a no-op that opened a step passed")
        // The early tap: nothing sent or opened, Tap again drawn, and the step's own keys.
        let earlyKeys = ["Not yet", "Accept now"]
        XCTAssertTrue(TapMatrix.earlyPass(quiet: true, tapAgain: true, keys: earlyKeys, keysDrawn: true), "an early tap taken failed")
        XCTAssertFalse(TapMatrix.earlyPass(quiet: false, tapAgain: true, keys: earlyKeys, keysDrawn: true), "an early tap that sent passed")
        XCTAssertFalse(TapMatrix.earlyPass(quiet: true, tapAgain: false, keys: earlyKeys, keysDrawn: true), "an early tap with no Tap again passed")
        XCTAssertFalse(TapMatrix.earlyPass(quiet: true, tapAgain: true, keys: earlyKeys, keysDrawn: false),
                       "a blind tap that opened another step (not the Accept step's keys) passed")
        XCTAssertFalse(TapMatrix.earlyPass(quiet: true, tapAgain: true, keys: [], keysDrawn: true), "an early tap naming no keys passed")
        // Discovery's expected labels: keys exact (case aside), the marker inside a text.
        XCTAssertTrue(TapMatrix.expectedDrawn("Join", label: "join", isMarker: false), "a key in another case wasn't found")
        XCTAssertFalse(TapMatrix.expectedDrawn("Join", label: "Join and start Auto", isMarker: false), "a key's prefix stood for another key")
        XCTAssertTrue(TapMatrix.expectedDrawn("Hallway", label: "Hallway · 72°", isMarker: true), "the marker inside its text wasn't found")
        XCTAssertFalse(TapMatrix.expectedDrawn("Hallway", label: "Kitchen", isMarker: true), "another text counted as the marker")
        // The widget itself, by a label only it draws (its marker can be another widget's row).
        XCTAssertNil(TapMatrix.identityMissing("^Arm home$", labels: ["Front Door", "Arm home"]), "the widget's own key wasn't found")
        XCTAssertNotNil(TapMatrix.identityMissing("^Arm home$", labels: ["Front door, 82%", "Batteries"]), "another widget with the marker passed as this one")
        XCTAssertNotNil(TapMatrix.identityMissing("^Arm home$", labels: []), "an unread widget passed as this one")
        XCTAssertNil(TapMatrix.identityMissing(nil, labels: []), "a group with no identity was refused")
        // A second tap while the first command runs: only in time is it judged, and two commands always are.
        let held = {{ (sends: [Double], others: [Double], tapping: Double, tapped: Double) in TapMatrix.heldFault(sends: sends, others: others, tapping: tapping, tapped: tapped) }}
        XCTAssertNil(held([100], [99, 110.4], 103, 104), "a second tap in time wasn't judged")
        XCTAssertNil(held([100, 103.3], [103.2], 103, 104), "a live key's own command was excused as the first one being over")
        XCTAssertNil(held([100], [103.2], 103, 104), "a read the second tap itself caused was excused (the catcher's count decides)")
        XCTAssertNil(held([100, 100.2], [], 103, 104), "a first tap that sent twice was excused")
        XCTAssertNil(held([100, 100], [], 103, 104), "two commands at one moment were excused")
        XCTAssertNil(held([100, 109.6], [], 109, 109.5), "two commands were excused as too late")
        XCTAssertNotNil(held([100], [102], 103, 104), "a second tap after the command was over was judged")
        XCTAssertNotNil(held([100], [], 109, 109.5), "a second tap too late was judged")
        XCTAssertNotNil(held([], [], 103, 104), "a second tap with no command running was judged")
        // The app's own refusal of that second tap: once, in its time, while the first command was still running.
        let no = "refused", refusedAt = {{ (t: Double) in (t: t, text: no) }}
        let refusal = {{ (lines: [(t: Double, text: String)]?) in TapMatrix.refusal(lines, text: no, sent: 100, tapping: 103, tapped: 104) }}
        XCTAssertTrue(refusal([(t: 101, text: "another line"), refusedAt(103.9)]) == (nil, true), "the app's refusal wasn't seen")
        XCTAssertTrue(refusal([refusedAt(105.9)]).refused, "a refusal just after the tap came back wasn't its own")
        XCTAssertTrue(refusal([]) == (nil, false), "no refusal line passed")
        XCTAssertTrue(refusal([refusedAt(103.5), refusedAt(104)]) == (nil, false), "two refusals passed as one")
        XCTAssertTrue(refusal([refusedAt(102.9)]) == (nil, false), "a refusal from before the second tap passed")
        XCTAssertTrue(refusal([refusedAt(102.9), refusedAt(103.5)]) == (nil, false), "a refusal before the tap and one after it passed")
        XCTAssertTrue(refusal([refusedAt(106.1)]) == (nil, false), "a refusal long after the tap passed")
        XCTAssertNotNil(refusal(nil).fault, "an unread app log was judged")
        XCTAssertFalse(refusal(nil).refused, "an unread app log passed")
        XCTAssertNotNil(TapMatrix.refusal([refusedAt(109.4)], text: no, sent: 100, tapping: 108, tapped: 108.8).fault, "a refusal after the first command's time was judged")
        XCTAssertNotNil(TapMatrix.refusal([], text: "", sent: 100, tapping: 103, tapped: 104).fault, "a case that names no refusal was judged")
        func stepTo(_ to: Int) -> [String: Any] {{ ["method": "POST", "path": "/api/services/climate/set_temperature", "body": ["entity_id": "climate.hallway", "temperature": to]] }}
        let once: [String: Any] = ["service": "climate.set_temperature", "entity": "climate.hallway", "temperature": 73.0, "count": 1]
        func second(_ entries: [[String: Any]], was: Int = 1, taken: Int = 1, refused: Bool = true) -> Bool {{
            TapMatrix.secondTap(log: TapMatrix.readLog(["seq": entries.count, "entries": entries], since: 0), expect: once, was: was, taken: taken, refused: refused)
        }}
        XCTAssertTrue(second([stepTo(73)]), "one command and a refusal failed")
        XCTAssertFalse(second([stepTo(73), stepTo(73)]), "two commands passed")
        XCTAssertFalse(second([stepTo(73), stepTo(74)]), "a second, further step passed")
        XCTAssertFalse(second([stepTo(74)]), "74 passed as 73")
        XCTAssertFalse(second([stepTo(73), ["method": "POST", "path": "/api/services/lock/unlock"]]), "another command passed")
        XCTAssertFalse(second([]), "no command passed")
        XCTAssertFalse(second([stepTo(73)], taken: 2), "a second tap the card's blank took passed")
        XCTAssertFalse(second([stepTo(73)], was: -1, taken: -1), "an unread count passed")
        XCTAssertFalse(second([stepTo(73)], refused: false), "a second tap with no refusal passed")
        // And not another card of the same widget: "one door" with a garage row is the two-door card.
        XCTAssertNotNil(TapMatrix.hiddenDrawn(["Garage"], labels: ["Unlock Front Door", "Garage"]), "a garage's name passed on the one-door card")
        XCTAssertNotNil(TapMatrix.hiddenDrawn(["Garage"], labels: ["Unlock Front Door", "Open Garage"]), "a garage's key passed on the one-door card")
        XCTAssertNil(TapMatrix.hiddenDrawn(["Garage"], labels: ["Unlock Front Door", "Front Door", "Arm home", "Arm away"]), "the one-door card was refused")
        XCTAssertNil(TapMatrix.hiddenDrawn([], labels: ["Open Garage"]), "a group that hides nothing was refused")
        // After any tap the card is read live: a cached read by picture never crosses a tap.
        XCTAssertTrue(TapMatrix.cacheUsable(cachedEpoch: 3, epoch: 3, samePicture: true, sameFrame: true, age: 2), "a same-picture read before any tap wasn't reused")
        XCTAssertFalse(TapMatrix.cacheUsable(cachedEpoch: 3, epoch: 4, samePicture: true, sameFrame: true, age: 2), "a cached read crossed a tap")
        XCTAssertFalse(TapMatrix.cacheUsable(cachedEpoch: 3, epoch: 3, samePicture: false, sameFrame: true, age: 2), "a changed picture reused the read")
        XCTAssertFalse(TapMatrix.cacheUsable(cachedEpoch: 3, epoch: 3, samePicture: true, sameFrame: false, age: 2), "a moved card reused the read")
        XCTAssertFalse(TapMatrix.cacheUsable(cachedEpoch: 3, epoch: 3, samePicture: true, sameFrame: true, age: 15), "a 15 s old read was reused")
        // Rerun 3: an element with no hit point is never asked its hittability (that fails the method).
        let screen = CGRect(x: 0, y: 0, width: 402, height: 874)
        XCTAssertFalse(TapMatrix.hasHitPoint(.zero, screen: screen), "an empty frame had a hit point")
        XCTAssertFalse(TapMatrix.hasHitPoint(CGRect(x: 500, y: 10, width: 40, height: 20), screen: screen), "an off-screen frame had a hit point")
        XCTAssertTrue(TapMatrix.hasHitPoint(CGRect(x: 40, y: 100, width: 60, height: 20), screen: screen), "a drawn frame had no hit point")
    }}

    /// Round-4 review: the plug re-check is a send (allowed only beside a read) and never the read itself.
    func testSelfStubLog() {{
        let recheck: [String: Any] = ["method": "POST", "path": "/api/hearth_brain/sandbox/phone/command", "body": ["command": "checkPlugs"]]
        let snapshot: [String: Any] = ["method": "GET", "path": "/api/hearth_brain/sandbox/phone/snapshot"]
        let join: [String: Any] = ["method": "POST", "path": "/api/hearth_brain/sandbox/phone/command", "body": ["command": "join"]]
        let only = TapMatrix.StubLog(entries: [recheck])
        XCTAssertEqual(only.reads, 0, "the plug re-check alone counted as a read")
        XCTAssertEqual(only.commands.map {{ $0.0 }}, ["checkPlugs"], "the plug re-check wasn't counted as a send")
        XCTAssertTrue(only.commandsBesidesRecheck.isEmpty, "the re-check wasn't the one send a read allows")
        // The practice switch: off, every case is tapped; on, only those named.
        XCTAssertNil(TapMatrix.Config.practiceCases(nil)); XCTAssertNil(TapMatrix.Config.practiceCases(""), "an empty switch left cases out")
        XCTAssertEqual(TapMatrix.Config.practiceCases("a#0,b#1"), ["a#0", "b#1"])
        XCTAssertTrue(TapMatrix.practises(["id": "a#0"], only: nil)); XCTAssertTrue(TapMatrix.practises([:], only: nil), "with the switch off a case was left out")
        XCTAssertTrue(TapMatrix.practises(["id": "a#0"], only: ["a#0"])); XCTAssertFalse(TapMatrix.practises(["id": "a#1"], only: ["a#0"]), "a case nobody named was tapped")
        // "Check again": judged by its own window alone; what comes later is written down, and stays a failure.
        func asked(_ e: [String: Any], _ t: Double, by agent: String) -> [String: Any] {{ e.merging(["t": t, "headers": ["User-Agent": agent]]) {{ $1 }} }}
        let app = "Hearth/1 CFNetwork", widget = "HearthWidgets/1 CFNetwork"
        let sentLate = asked(recheck, 111, by: app), readLate = asked(snapshot, 112.5, by: app), nothing = TapMatrix.StubLog(entries: [])
        func answer(_ entries: [[String: Any]], inTime: Bool = false) -> String {{ TapMatrix.answerNote(TapMatrix.StubLog(entries: entries), inTime: inTime, tapped: 100, looked: 36) }}
        XCTAssertTrue(TapMatrix.readsPass(front: "springboard", judged: TapMatrix.StubLog(entries: [recheck, snapshot])), "a read in time was refused")
        XCTAssertEqual(answer([asked(recheck, 101, by: app), asked(snapshot, 102, by: app)], inTime: true), "ANSWER: first request after 1.0 s by the app (POST checkPlugs), first read after 2.0 s by the app (GET)")
        XCTAssertFalse(TapMatrix.readsPass(front: "springboard", judged: nothing), "a tap with no read in its window passed")
        XCTAssertEqual(answer([sentLate, readLate]), "ANSWER LATE, a failure: first request after 11.0 s by the app (POST checkPlugs), first read after 12.5 s by the app (GET)")
        XCTAssertEqual(answer([]), "ANSWER: none in 36 s"); XCTAssertEqual(answer([sentLate]), "ANSWER, no read: first request after 11.0 s by the app (POST checkPlugs), first read none in 36 s")
        XCTAssertTrue(answer([asked(snapshot, 120, by: widget)]).contains("first read after 20.0 s by the widget"), "the widget's own read was taken for the app's answer")
        XCTAssertTrue(TapMatrix.answerNote(TapMatrix.StubLog(entries: [], readable: false), inTime: false, tapped: 100, looked: 36).contains("couldn't be read"))
        // Late, with a wrong command beside it: said as sent after the verdict too, so it counts against the case.
        XCTAssertFalse(TapMatrix.readsPass(front: "springboard", judged: TapMatrix.StubLog(entries: [asked(join, 111, by: app), readLate])), "a read with a join beside it passed")
        XCTAssertNotNil(TapMatrix.sealFault(judged: nothing, last: TapMatrix.StubLog(entries: [asked(join, 111, by: app), readLate]), was: .init()), "a join in the extra time went unseen")
        XCTAssertNotNil(TapMatrix.sealFault(judged: nothing, last: TapMatrix.StubLog(entries: [["kind": "event", "t": 111.0, "event": ["url": "hearth://alarm"]]]), was: .init()), "an opening in the extra time went unseen")
        XCTAssertFalse(TapMatrix.readsPass(front: "hearth", judged: TapMatrix.StubLog(entries: [snapshot])), "a read with Hearth in front passed")
        // A method's last tap is listened to as long as the others were, and at least as long as a send is waited for.
        XCTAssertEqual(TapMatrix.lastListen(longest: 0), 12, "a method's only case was judged with nobody listening after it")
        XCTAssertEqual(TapMatrix.lastListen(longest: 20.5), 20.5, "the last case was listened to for less than the ones before it")
        // Placing a widget (run O, testWidget08: the long press landed on a widget of a full page).
        XCTAssertNil(TapMatrix.placementSent(TapMatrix.StubLog(entries: [snapshot])), "a placed widget's own read failed its group")
        XCTAssertNotNil(TapMatrix.placementSent(TapMatrix.StubLog(entries: [join])), "a command sent while placing passed")
        XCTAssertNotNil(TapMatrix.placementSent(only), "a plug re-check sent while placing passed")
        XCTAssertNotNil(TapMatrix.placementSent(TapMatrix.StubLog(entries: [], readable: false)), "an unread log passed as nothing sent")
        XCTAssertTrue(TapMatrix.isHearths(["Hearth"]), "Hearth's own widget was refused")
        for owners in [[], ["Batteries"], ["Smart Stack"], ["Hearth", "Batteries"], ["Hearth", "Hearth"]] {{
            XCTAssertFalse(TapMatrix.isHearths(owners), "\\(owners) passed as Hearth's one widget")
        }}
        XCTAssertTrue(TapMatrixPlacement.isWidgetMenu(remove: 1, edit: 1), "a widget's menu was refused")
        for (remove, edit) in [(0, 1), (1, 0), (0, 0), (2, 1), (1, 2)] {{
            XCTAssertFalse(TapMatrixPlacement.isWidgetMenu(remove: remove, edit: edit), "\\(remove) Remove Widget and \\(edit) Edit Home Screen passed as a widget's menu")
        }}
        let both = TapMatrix.StubLog(entries: [recheck, snapshot])
        XCTAssertEqual(both.reads, 1, "the snapshot re-read wasn't counted")
        XCTAssertFalse(TapMatrix.StubLog(entries: [recheck, join]).commandsBesidesRecheck.isEmpty, "a join beside the re-check passed as a read")
        // The stub is put back for the next app case after anything that changed its house or brain.
        XCTAssertTrue(TapMatrix.leavesState(TapMatrix.StubLog(entries: [snapshot, ["method": "POST", "path": "/api/services/light/turn_off", "t": 5.0]])), "a switched light was left for the next case")
        XCTAssertTrue(TapMatrix.leavesState(TapMatrix.StubLog(entries: [join]))); XCTAssertTrue(TapMatrix.leavesState(TapMatrix.StubLog(entries: [], readable: false)))
        XCTAssertFalse(TapMatrix.leavesState(TapMatrix.StubLog(entries: [snapshot, recheck])), "a read counted as a change")
        XCTAssertEqual(TapMatrix.StubLog(entries: [snapshot, ["method": "POST", "path": "/api/services/light/turn_off", "t": 5.0]]).serviceTimes, [5.0])
        XCTAssertFalse(TapMatrix.StubLog(entries: [recheck]).matches(["command": "join"]), "a re-check matched a join")
        XCTAssertFalse(TapMatrix.StubLog(entries: [recheck, join]).matches(["command": "join"]), "a join with a re-check beside it matched exactly")
        // Round-4 check: the judges' quiet and in-app verdicts see brain commands too.
        let joinOnly = TapMatrix.StubLog(entries: [join]), readOnly = TapMatrix.StubLog(entries: [snapshot])
        XCTAssertFalse(TapMatrix.isQuiet(front: "springboard", joinOnly), "a join counted as quiet (the no-op / Lock Screen judge)")
        XCTAssertFalse(TapMatrix.isQuiet(front: "springboard", only), "a plug re-check counted as quiet")
        XCTAssertFalse(TapMatrix.isQuiet(front: "hearth", readOnly), "Hearth in front counted as quiet")
        XCTAssertTrue(TapMatrix.isQuiet(front: "springboard", readOnly), "a read alone wasn't quiet")
        XCTAssertFalse(TapMatrix.appReadsPass(TapMatrix.StubLog(entries: [snapshot, join])), "an in-app read that fired a join passed")
        let own = recheck.merging(["t": 1.0, "body": ["command": "checkPlugs", "via": "card"], "headers": ["User-Agent": "Hearth/1"]]) {{ $1 }}
        XCTAssertTrue(TapMatrix.appReadsPass(TapMatrix.StubLog(entries: [snapshot, own])), "an in-app read with its re-check failed")
        XCTAssertFalse(TapMatrix.appReadsPass(TapMatrix.StubLog(entries: [snapshot, recheck])), "an in-app read excused another sender's re-check")
        XCTAssertFalse(TapMatrix.appReadsPass(only), "a re-check alone passed as an in-app read")
        XCTAssertFalse(TapMatrix.appNoSendPass(joinOnly), "an in-app change that fired a join passed as sending nothing")
        XCTAssertFalse(TapMatrix.appNoSendPass(only), "an in-app change that fired a re-check passed as sending nothing")
        XCTAssertTrue(TapMatrix.appNoSendPass(readOnly), "a read failed sending nothing")
        let settings = "com.apple.Preferences"
        XCTAssertTrue(TapMatrix.leftFor(settings, front: settings, readOnly)); XCTAssertFalse(TapMatrix.leftFor(settings, front: "hearth", readOnly), "a key that did nothing"); XCTAssertFalse(TapMatrix.leftFor(settings, front: "springboard", readOnly), "Hearth ended")
        XCTAssertFalse(TapMatrix.leftFor(settings, front: "safari", readOnly)); XCTAssertFalse(TapMatrix.leftFor(settings, front: settings, joinOnly), "it sent a join on its way"); XCTAssertFalse(TapMatrix.leftFor(nil, front: settings, readOnly))
        XCTAssertNotNil(TapMatrix.crashFault(outcome: "appLeaves", front: "hearth", state: .notRunning)); XCTAssertNil(TapMatrix.crashFault(outcome: "appLeaves", front: "hearth", state: .runningBackground))
        // Quick check of 2779bf51: a service call or an open alone breaks every verdict that needs quiet.
        let service: [String: Any] = ["method": "POST", "path": "/api/services/light/turn_on"]
        let opened: [String: Any] = ["kind": "event", "event": ["kind": "open", "url": "chargepoint://", "via": "openFirst"]]
        let serviceOnly = TapMatrix.StubLog(entries: [snapshot, service]), openOnly = TapMatrix.StubLog(entries: [snapshot, opened])
        XCTAssertFalse(TapMatrix.isQuiet(front: "springboard", serviceOnly), "a service call counted as quiet")
        XCTAssertFalse(TapMatrix.isQuiet(front: "springboard", openOnly), "an open counted as quiet")
        XCTAssertFalse(TapMatrix.appReadsPass(serviceOnly), "an in-app read that called a service passed")
        XCTAssertFalse(TapMatrix.appNoSendPass(serviceOnly), "an in-app change that called a service passed as sending nothing")
        // Round-4: text is there if it exists, covered or below the fold (never only when hittable).
        XCTAssertTrue(TapMatrix.hasText([false, true]), "a covered or below-the-fold text counted as absent")
        XCTAssertFalse(TapMatrix.hasText([]), "no match counted as text")
        // Rerun 1: a ticking time is matched by its shape, so its element can't vanish between query and read.
        XCTAssertEqual(TapMatrix.livePattern("26:50"), "[0-9]+:[0-9]+")
        XCTAssertEqual(TapMatrix.livePattern("By 1:35 PM"), "By [0-9]+:[0-9]+ PM")
        XCTAssertTrue(NSPredicate(format: "SELF MATCHES %@", TapMatrix.livePattern("26:50")).evaluate(with: "26:49"), "a ticked countdown no longer matched")
        XCTAssertFalse(NSPredicate(format: "SELF MATCHES %@", TapMatrix.livePattern("26:50")).evaluate(with: "Snooze"), "a word matched a time")
        XCTAssertEqual(TapMatrix.livePredicate("Leave").predicateFormat, "label == \\"Leave\\"", "a label with no digits isn't matched exactly")
        // Rerun 3: a snapshot is grouped by what the live query matches (P2 with P1, P3, P4).
        XCTAssertEqual(TapMatrix.liveKey("P2"), TapMatrix.liveKey("P4"), "two levels weren't grouped as the query matches them")
        XCTAssertNotEqual(TapMatrix.liveKey("P2"), TapMatrix.liveKey("0/11"), "a level and a count were grouped")
        XCTAssertNotEqual(TapMatrix.liveKey("P"), TapMatrix.liveKey("P2"), "a word and a numbered word were grouped")
        XCTAssertEqual(TapMatrix.liveKey("Leave"), "Leave", "a label with no digits wasn't its own key")
        // Round-4 minor: a widget's family decides its size.
        XCTAssertTrue(TapMatrix.fits(CGRect(x: 0, y: 80, width: 170, height: 170), family: "small"))
        XCTAssertFalse(TapMatrix.fits(CGRect(x: 0, y: 80, width: 170, height: 170), family: "medium"), "a small widget fit a medium")
        XCTAssertFalse(TapMatrix.fits(CGRect(x: 0, y: 80, width: 364, height: 170), family: "small"), "a medium widget fit a small")
    }}

    /// QA-177: the near-key rules tap a reading at its point closest to the key, and never nothing.
    /// PlannedReads: which taps wait, which are never made, and which read between two taps is the first one's doing. Times from the proof's log (N2).
    private func plannedReadsSelfTest() {{
        typealias P = PlannedReads
        let climate = "/api/states/climate.hallway", light = "/api/template {{{{ states.light }}}}", own = "^/api/states/climate\\\\."
        func r(_ t: Double, _ asked: String?) -> P.Read {{ P.Read(t: t, asked: asked) }}
        func held(_ reads: [P.Read], at now: Double, own: String = own, launched: Double = 0, needs: Double = 30) -> String {{
            switch P.hold(P.last(reads, since: launched), own: own, now: now, needs: needs) {{ case .go: "go"; case .wait: "wait"; case .missed: "missed" }}
        }}
        let one = [r(1808, climate)]
        XCTAssertEqual(held([], at: 5000), "go", "nothing read, nothing planned"); XCTAssertEqual(held(one, at: 1900), "go", "held with nothing due")
        XCTAssertEqual(held(one, at: 2677), "go"); XCTAssertEqual(held(one, at: 2679), "wait", "a planned read could fall into the watch")
        XCTAssertEqual(held(one, at: 2640, needs: 65), "go"); XCTAssertEqual(held(one, at: 2644, needs: 65), "wait", "a longer watch needs a longer quiet")
        XCTAssertEqual(held(one, at: 2947), "wait"); XCTAssertEqual(held(one, at: 2948), "missed", "waited past the limit")
        // Every gap of the proof's log: held before each, released by it.
        for (last, next) in [(1808.0, 2712.0), (2712, 3632), (3632, 4592), (4592, 5506), (5506, 6411)] {{
            XCTAssertEqual(held([r(last, climate)], at: next - 1), "wait", "\\(next)"); XCTAssertEqual(held([r(last, climate), r(next, climate)], at: next + 4), "go", "\\(next)")
        }}
        // Another card's read is waited for too, but one that never comes (iOS leaves a card alone that isn't drawn) stops nothing after its limit.
        let two = [r(1970, light), r(2712, climate)]
        XCTAssertEqual(held(two, at: 2850), "wait"); XCTAssertEqual(held(two, at: 3120), "go"); XCTAssertEqual(held(two, at: 3120, own: "states\\\\.light"), "missed"); XCTAssertEqual(held(two, at: 3120, own: ""), "missed")
        // The card's own read, once it is nearly due, isn't waited for: Hearth is opened. Another card's never opens it.
        func opens(_ reads: [P.Read], at now: Double, own: String = own, launched: Double = 0) -> Bool {{ P.ownDue(P.last(reads, since: launched), own: own, now: now, needs: P.tapTakes) }}
        XCTAssertFalse(opens(one, at: 2647)); XCTAssertTrue(opens(one, at: 2648)); XCTAssertTrue(opens(one, at: 5000)); XCTAssertFalse(opens([r(1808, light)], at: 5000), "opened for another card's read")
        XCTAssertFalse(opens([r(1808, climate), r(2660, climate)], at: 2670, launched: 2655), "opened again right after it"); XCTAssertFalse(opens([], at: 5000))
        XCTAssertGreaterThan(P.tapTakes, 41.4, "the longest tap measured doesn't fit")
        // Quick and Batteries read once an hour.
        let script = "/api/states/script.goodnight", batteries = "/api/template {{%- set ns = namespace(skip=[], l=[]) -%}}\\n{{%- for i in"
        for slow in [script, batteries] {{
            XCTAssertEqual(held([r(1808, slow)], at: 3500, own: ""), "go", slow); XCTAssertEqual(held([r(1808, slow)], at: 5380, own: ""), "wait", slow); XCTAssertEqual(held([r(1808, slow)], at: 5648, own: ""), "missed", slow)
            XCTAssertNotNil(P.between([r(1808, slow), r(3000, slow)], from: 1, tapped: 2990).unplanned, "an hourly card's read after 20 min was planned"); XCTAssertNil(P.between([r(1808, slow), r(5410, slow)], from: 1, tapped: 5400).unplanned)
        }}
        // Measured again after a wait: the keys and texts a point was worked out from, each where it was.
        let key = TapMatrix.Item(label: "Porch, On", isButton: true, frame: CGRect(x: 20, y: 200, width: 60, height: 40)), text = TapMatrix.Item(label: "2 on", isButton: false, frame: CGRect(x: 20, y: 160, width: 40, height: 16))
        func moved(_ i: TapMatrix.Item, _ dy: CGFloat, _ label: String? = nil) -> TapMatrix.Item {{ TapMatrix.Item(label: label ?? i.label, isButton: i.isButton, frame: i.frame.offsetBy(dx: 0, dy: dy)) }}
        XCTAssertTrue(TapMatrix.stillThere([key, text], in: [text, key])); XCTAssertFalse(TapMatrix.stillThere([key], in: [moved(key, 6), text]), "a key that moved"); XCTAssertFalse(TapMatrix.stillThere([key], in: [moved(key, 0, "Porch, Off")]))
        XCTAssertFalse(TapMatrix.stillThere([key, text], in: [key]), "a text that went"); XCTAssertFalse(TapMatrix.stillThere([], in: []), "an unread card"); XCTAssertTrue(TapMatrix.stillThere([moved(text, 0, "")], in: [text]), "a clock")
        XCTAssertTrue(TapMatrix.stillBlank(CGPoint(x: 150, y: 220), in: [key, text])); XCTAssertFalse(TapMatrix.stillBlank(CGPoint(x: 85, y: 220), in: [key, text])); XCTAssertFalse(TapMatrix.stillBlank(CGPoint(x: 150, y: 220), in: []))
        // Hearth's launch makes them all read again. What a key reads for its own command alone is no plan.
        XCTAssertEqual(held([r(100, climate), r(900, climate)], at: 990, launched: 890), "go"); XCTAssertEqual(held([r(100, climate)], at: 990, launched: 890), "go")
        XCTAssertEqual(held([r(100, nil), r(100.2, "/api/states/light.kitchen")], at: 1000, own: ""), "go"); XCTAssertEqual(held([r(50, climate), r(100, nil), r(101, climate)], at: 980), "wait")
        // Between two taps: only what was planned is nobody's doing.
        func doing(_ reads: [P.Read], from: Int, tapped: Double) -> String? {{ P.between(reads, from: from, tapped: tapped).unplanned }}
        XCTAssertNil(doing([r(1808, climate), r(2712, climate)], from: 1, tapped: 2690)); XCTAssertNil(doing(one, from: 1, tapped: 1900), "no read at all")
        XCTAssertNotNil(doing([r(1808, climate), r(2400, climate)], from: 1, tapped: 2390), "a read that wasn't planned was nobody's")
        XCTAssertNotNil(doing([r(1808, climate), r(2400, light)], from: 1, tapped: 2390), "a card read for the first time after a tap")
        XCTAssertNotNil(doing([r(1808, climate), r(2000, light), r(2712, climate), r(2712.3, light)], from: 2, tapped: 2690), "another card's planned read hid the tap's own")
        XCTAssertNotNil(P.between([r(900, climate), r(2712, climate)], from: 1, tapped: 2690, launched: 1700).unplanned, "a plan from before Hearth's launch")
        XCTAssertNil(doing([r(1808, climate), r(2712, climate), r(2712.4, climate)], from: 1, tapped: 2690), "one read in two requests")
        XCTAssertEqual(P.between([r(1808, climate), r(2712, climate)], from: 1, tapped: 2690).lines.count, 1, "a read between two taps wasn't written down")
        // Whose request it is, and a command among them.
        func entry(_ method: String, _ path: String, _ agent: String = "HearthWidgets/1 CFNetwork", _ body: [String: Any] = [:]) -> [String: Any] {{ ["t": 7.0, "method": method, "path": path, "headers": ["User-Agent": agent], "body": body] }}
        XCTAssertEqual(P.read(entry("GET", climate)), r(7, climate)); XCTAssertNil(P.read(entry("GET", climate, "Hearth/1 CFNetwork")), "the app's own read"); XCTAssertNil(P.read([:]))
        XCTAssertEqual(P.read(entry("POST", "/api/template", "HearthWidgets/1", ["template": "x states.light"])), r(7, "/api/template x states.light")); XCTAssertEqual(P.read(entry("POST", "/api/services/light/turn_off")), r(7, nil))
        // A read 0.4 s after a tap fails it, planned or not: the rule isn't asked about the plan.
        for reads in [1, 2] {{ XCTAssertFalse(TapMatrix.caught(reads: reads, noReads: true, was: 4, now: 5), "a planned read excused a tap") }}
    }}

    func testSelfNear() {{
        XCTAssertNil(NearPoints.selfTest())
        XCTAssertNil(IslandPicture.selfTest())
        XCTAssertNil(TapMatrix.oldDrawingSelfTest())
        // A card with a rail is read right of it; the Beacon's open step has none and is read whole.
        func card(rail: UInt8) -> TapMatrix.CardPicture {{
            let w = 1050, h = 492
            let row = (0..<w).flatMap {{ x -> [UInt8] in x < 378 ? [rail, 46, 41, 255] : [42, 46, 41, 255] }}
            return TapMatrix.CardPicture(width: w, height: h, scale: 3, pixels: Array(repeatElement(row, count: h).joined()), countdowns: [])
        }}
        XCTAssertTrue(TapMatrix.railDrawn(card(rail: 247))); XCTAssertFalse(TapMatrix.railDrawn(card(rail: 42)))
        // A tap that must reach no key: caught by the card's catcher exactly once, and nothing read (review of c7164d63).
        XCTAssertTrue(TapMatrix.caught(reads: 0, noReads: true, was: 4, now: 5))
        XCTAssertFalse(TapMatrix.caught(reads: 1, noReads: true, was: 4, now: 5), "a tap that only caused a read passed")
        XCTAssertFalse(TapMatrix.caught(reads: 1, noReads: true, was: 4, now: 4), "a tap on Check again passed")
        for now in [4, 6, -1] {{ XCTAssertFalse(TapMatrix.caught(reads: 0, noReads: true, was: 4, now: now), "never landed, or landed twice, or unread: \\(now)") }}
        XCTAssertFalse(TapMatrix.caught(reads: 0, noReads: true, was: 4, now: nil), "a count that vanished passed")
        XCTAssertFalse(TapMatrix.caught(reads: 1, noReads: true, was: nil, now: nil), "a build with no catcher: a read still fails")
        XCTAssertTrue(TapMatrix.caught(reads: 0, noReads: true, was: nil, now: nil))
        // A round of taps on a tile that takes none until 103, between live ones.
        func round(_ taps: [(Double, Double)] = [(100, 101)], end: Double? = 103, live: Bool = true, sent: [(String, Double)] = [], caught: Int = 1, back: Double? = 103.4) -> TapMatrix.Round {{
            TapMatrix.round(taps: taps.map {{ (began: $0.0, ended: $0.1) }}, end: end, live: live, sent: sent.map {{ (entity: $0.0, at: $0.1) }}, own: "a.own", caught: caught, back: back)
        }}
        XCTAssertEqual(round(), .held); XCTAssertEqual(round([(100, 101), (101, 102)], caught: 2), .held); XCTAssertEqual(round(end: nil, back: nil), .held, "a tile that never takes a tap")
        for (why, got) in [("late", round([(100, 103.1)])), ("late, and it ran", round([(100, 103.1)], sent: [("a.own", 103.2)])), ("a neighbour not live", round(live: false)), ("a card with no history", round(end: 0))] {{
            if case .lost = got {{}} else {{ XCTFail("\\(why): \\(got)") }}
        }}
        for (why, got) in [("a neighbour ran", round(sent: [("b.other", 101)])), ("a neighbour ran on a late tap", round([(100, 109)], sent: [("b.other", 109)])), ("a neighbour ran on a card that doesn't count", round(end: 0, live: false, sent: [("b.other", 101)])),
                           ("it ran in its wait", round(sent: [("a.own", 101)])), ("it ran in its wait, a second tap was late", round([(100, 101), (102, 103.1)], sent: [("a.own", 102)], caught: 1)), ("it ran later, for a tap in its wait", round(sent: [("a.own", 104)])), ("no catcher took it", round(caught: 0)), ("one of two taps", round([(100, 101), (101, 102)])), ("never a key again", round(back: nil)),
                           ("a key before its time", round(back: 102.1)), ("no tap", round([], caught: 0)), ("an unavailable tile ran", round(end: nil, sent: [("a.own", 101)], back: nil))] {{
            if case .fail = got {{}} else {{ XCTFail("\\(why): \\(got)") }}
        }}
        let tile = CGRect(x: 100, y: 100, width: 80, height: 40), grid = ["L": CGRect(x: 10, y: 100, width: 80, height: 40), "T": CGRect(x: 100, y: 50, width: 80, height: 40), "far": CGRect(x: 10, y: 50, width: 80, height: 40)]
        XCTAssertEqual(TapMatrix.besides(tile, grid), ["left": "L", "top": "T"]); XCTAssertEqual(TapMatrix.besides(tile, ["B": CGRect(x: 100, y: 150, width: 80, height: 40), "R": CGRect(x: 190, y: 100, width: 80, height: 40)]), ["bottom": "B", "right": "R"])
        // Whether the card took the test's time over: gone, still there, or no answer that says so.
        XCTAssertEqual(TapMatrix.takenOver(["due": NSNull()]), .taken)
        XCTAssertEqual(TapMatrix.takenOver(["due": 1_798_033_055.5]), .left)
        for odd: [String: Any]? in [nil, [:], ["due": "not read: no device"], ["error": "no such widget"]] {{ XCTAssertEqual(TapMatrix.takenOver(odd), .unreadable) }}
        // Two taps on nothing, the first on an overdue card (tapped from 100 to 101): one read, from the first; the second draws the kept card.
        func two(_ reads: [Double], kept: Int? = 1, caught: Int = 2) -> TapMatrix.Overdue {{ TapMatrix.overdue(reads: reads, tapping: 100, tapped: 101, kept: kept, caught: caught) }}
        XCTAssertEqual(two([101.4]), .pass); XCTAssertEqual(two([100.8]), .pass)
        XCTAssertEqual(two([99.9]), .lost, "iOS read before the tap, which joined it"); XCTAssertEqual(two([99.9], kept: 2), .lost, "iOS read before the tap"); XCTAssertEqual(two([100.2], kept: 2), .lost, "iOS read while it was tapped, and both taps drew the kept card")
        for (why, got) in [("iOS read, and the first tap too", two([99.9, 101.4])), ("iOS read, and both taps too", two([99.9, 101.4, 103], kept: 0)), ("iOS read, and no tap drew anything", two([99.9], kept: 0)),
                           ("no read, as before 2cb179a6", two([], kept: 2)), ("a read of its own later", two([105], kept: 2)), ("the second tap read too", two([101.4, 103], kept: 0)), ("two reads", two([101.4, 101.5])),
                           ("too late to be the tap's", two([107.5])), ("a tap that never landed", two([101.4], caught: 1)), ("the log unread", two([101.4], kept: nil)), ("no kept draw", two([101.4], kept: 0))] {{
            if case .fail = got {{}} else {{ XCTFail("\\(why): \\(got)") }}
        }}
        // A Gate has its own widget on the Home Screen and no other of Hearth's.
        XCTAssertNil(TapMatrix.aloneFault(["page 1"])); XCTAssertNotNil(TapMatrix.aloneFault(["page 1", "page 2"]), "a second widget of Hearth's was let in")
        XCTAssertNotNil(TapMatrix.aloneFault([])); XCTAssertNotNil(TapMatrix.aloneFault(nil), "a Home Screen nobody read")
        plannedReadsSelfTest()
        // A tap while a read waits: the read was held from before that tap until after it.
        XCTAssertTrue(TapMatrix.heldDuring(["held": true, "since": 99.9], tap: 100)); XCTAssertTrue(TapMatrix.heldDuring(["held": true, "since": 100.0], tap: 100))
        for answer in [["held": true, "since": 100.1], ["held": false, "since": 99.9], ["held": true], ["held": true, "since": 0.0], nil] as [[String: Any]?] {{
            XCTAssertFalse(TapMatrix.heldDuring(answer, tap: 100), "\\(answer ?? [:]) passed")
        }}
        // A command that comes while a case's own is cleared, after its verdict, is seen all the same.
        func reset(_ now: [String], readable: Bool = true) -> String? {{ TapMatrix.sentInReset(readable: readable, before: ["cover.close_cover"], now: now) }}
        XCTAssertNil(reset(["cover.close_cover"])); XCTAssertNotNil(reset(["cover.close_cover", "alarm_control_panel.alarm_disarm"]), "a disarm during the reset passed")
        XCTAssertNotNil(reset(["cover.close_cover", "cover.close_cover"]), "a second close during the reset passed"); XCTAssertNotNil(reset([]), "a log that lost the command passed")
        XCTAssertNotNil(reset(["cover.close_cover"], readable: false), "an unread log passed")
        // A tap up to 4 s after its command: the row's own words must have begun to change, the key's look aside, and the tap must be the planned one.
        func screen(_ words: CGFloat, key: CGFloat) -> CGImage? {{
            let drawn = CGContext(data: nil, width: 600, height: 300, bitsPerComponent: 8, bytesPerRow: 2400, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            drawn?.setFillColor(gray: 0.2, alpha: 1); drawn?.fill(CGRect(x: 0, y: 0, width: 600, height: 300))
            drawn?.setFillColor(gray: key, alpha: 1); drawn?.fill(CGRect(x: 408, y: 90, width: 104, height: 120))    // the key: 204 to 256 pt, its middle at (230, 75)
            drawn?.setFillColor(gray: words, alpha: 1); drawn?.fill(CGRect(x: 180, y: 130, width: 100, height: 10))   // the words, left of it and under its middle
            return drawn?.makeImage()
        }}
        let garageKey = CGRect(x: 204, y: 45, width: 52, height: 60), still = TapMatrix.rowWords(in: screen(0.9, key: 0.3), scale: 2, key: garageKey)
        func change(_ image: CGImage?) -> Double? {{ TapMatrix.rowChange(still, TapMatrix.rowWords(in: image, scale: 2, key: garageKey)) }}
        XCTAssertNotNil(still); XCTAssertEqual(change(screen(0.9, key: 0.3)), 0); XCTAssertEqual(change(screen(0.9, key: 0.1)), 0, "a key that only dims counted as the row's change")
        XCTAssertGreaterThan(change(screen(0.5, key: 0.3)) ?? 0, TapMatrix.rowChangeLeast, "fading words weren't seen"); XCTAssertNil(change(nil))
        XCTAssertNil(TapMatrix.rowWords(in: screen(0.9, key: 0.3), scale: 3, key: garageKey.offsetBy(dx: 0, dy: 60)), "a strip outside the picture was read")
        XCTAssertNil(TapMatrix.rowChange([1, 2], [1])); XCTAssertNil(TapMatrix.rowChange([], []))
        func early(_ change: Double? = 5.8, seen: Double = 102.1, command: Double? = 100, tapped: Double = 103) -> String? {{ TapMatrix.earlyFault(change: change, seen: seen, command: command, tapped: tapped, planned: 3) }}
        XCTAssertNil(early()); XCTAssertNil(early(1, tapped: 102.71)); XCTAssertNil(early(seen: 102.3, tapped: 103.29))
        for (why, got) in [("an unchanged row", early(0)), ("a change under the limit", early(0.99)), ("no picture", early(nil)), ("a tap too early", early(tapped: 102.69)), ("a tap too late", early(seen: 102.5, tapped: 103.31)),
                           ("no command", early(command: nil)), ("a picture from before the command", early(seen: 99.9)), ("a picture too old", early(seen: 101.9))] {{ XCTAssertNotNil(got, "\\(why) passed") }}
        func call(_ path: String, _ t: Double, _ entity: String = "cover.garage_door") -> [String: Any] {{ ["method": "POST", "path": "/api/services/" + path, "t": t, "body": ["entity_id": entity]] }}
        let close = call("cover/close_cover", 100), disarm = call("alarm_control_panel/alarm_disarm", 103.1)
        XCTAssertEqual(TapMatrix.garageCommand(TapMatrix.StubLog(entries: [close, disarm]), before: 103), 100)
        for entries in [[], [disarm], [close, call("cover/open_cover", 101)], [call("cover/close_cover", 103.2)]] as [[[String: Any]]] {{ XCTAssertNil(TapMatrix.garageCommand(TapMatrix.StubLog(entries: entries), before: 103), "not exactly one garage command before the tap") }}
        XCTAssertNil(TapMatrix.garageCommand(TapMatrix.StubLog(entries: [close], readable: false), before: 103))
        // What the home got beyond the case's own command comes first, whatever kept the case from its verdict.
        let closes: [String: Any] = ["outcome": "sends", "service": "cover.close_cover", "entity": "cover.garage_door", "count": 1]
        func first(_ entries: [[String: Any]], _ expect: [String: Any]? = nil, steps: [[String: Any]] = [], tiles: Int? = nil, readable: Bool = true, unproven: String? = nil) -> String? {{
            var log = TapMatrix.StubLog(entries: entries, readable: readable); log.unproven = unproven
            return TapMatrix.wrongCommand(expect: expect ?? closes, steps: steps, tiles: tiles, log: log)
        }}
        let opened: [String: Any] = ["kind": "event", "event": ["url": "hearth://alarm"]], recheck: [String: Any] = ["method": "POST", "path": "/phone/command", "body": ["command": "checkPlugs"]]
        XCTAssertNil(first([close])); XCTAssertNil(first([])); XCTAssertNil(first([recheck, close]), "the app's own plug check is no command")
        for why in [early(tapped: 102.69), early(tapped: 103.31), early(command: nil), early(0), early(nil), early(seen: 99.9), early(seen: 101.9)] {{
            XCTAssertNotNil(why); XCTAssertEqual(TapMatrix.led(by: first([close]), why), why)
            XCTAssertTrue(TapMatrix.led(by: first([close, disarm]), why)?.hasPrefix("WRONG COMMAND: alarm_control_panel.alarm_disarm; " + (why ?? "?")) == true, "\\(why ?? "") hid a disarm")
        }}
        XCTAssertEqual(TapMatrix.led(by: "WRONG COMMAND: x", nil), "WRONG COMMAND: x")
        // Two taps too far apart: the words stand alone only if both logs were read and nothing but the case's own command came, early or late.
        let apart = "TIMING: the two taps were 1.92 s apart, not 0.3 to 1.0 s", stops = call("cover/stop_cover", 101)
        XCTAssertEqual(TapMatrix.led(by: first([close]), TapMatrix.apartWords(1.92, appLog: [100])), apart)
        for (what, got) in [("Stop before it", first([call("cover/stop_cover", 99), close])), ("Stop after it", first([close, stops])), ("its command twice", first([close, close])), ("an opening", first([close, opened])), ("an unread log", first([close], readable: false)), ("a silent connection", first([close], unproven: "a connection brought no request"))] {{
            XCTAssertNotEqual(TapMatrix.led(by: got, TapMatrix.apartWords(1.92, appLog: [100])), apart, what)
        }}
        XCTAssertNotEqual(TapMatrix.led(by: first([close]), TapMatrix.apartWords(1.92, appLog: nil)), apart, "Hearth's log unread")
        for (what, got) in [("sent twice", first([close, close])), ("another garage", first([call("cover/close_cover", 100, "cover.other")])), ("another command", first([call("cover/open_cover", 100)])), ("an opening", first([close, opened])),
                            ("ChargePoint", first([close, ["method": "POST", "path": "/phone/command", "body": ["command": "leave"]]])), ("where nothing may be sent", first([close], ["outcome": "noop"]))] {{ XCTAssertTrue(got?.hasPrefix("WRONG COMMAND: ") == true, "\\(what): \\(got ?? "nil")") }}
        // A flow that stopped after its marked send: that one is declared, once.
        let marked: [[String: Any]] = [["tap": "Unlock"], ["mark": true, "sent": ["lock.unlock"]]], unlock = call("lock/unlock", 99, "lock.front_door")
        XCTAssertNil(first([unlock, close], steps: marked)); XCTAssertNil(first([unlock], steps: marked)); XCTAssertNotNil(first([unlock, unlock], steps: marked)); XCTAssertNotNil(first([unlock]))
        // A tile sends once for each time its own key was tapped.
        let off = call("light/turn_off", 100, "light.kitchen"), lights: [String: Any] = ["outcome": "sends", "service": "light.turn_", "entity": "light.kitchen"]
        XCTAssertNil(first([off, off], lights, tiles: 2)); XCTAssertNotNil(first([off, off, off], lights, tiles: 2)); XCTAssertNotNil(first([call("light/turn_off", 100, "light.bedroom")], lights, tiles: 2))
        XCTAssertTrue(first([close, disarm], readable: false)?.hasPrefix("LOG FAULT") == true); XCTAssertTrue(first([close], unproven: "no probe")?.hasPrefix("LOG FAULT") == true)
        XCTAssertTrue(first([close, disarm], unproven: "no probe")?.hasPrefix("WRONG COMMAND") == true, "what is in the log is wrong, whatever else is missing")
        // ChargePoint's own read after a tap its catcher took: waited for, 35 s at most.
        XCTAssertFalse(TapMatrix.catcherReadOver(widgetReads: 0, waited: 34)); XCTAssertTrue(TapMatrix.catcherReadOver(widgetReads: 0, waited: 35))
        XCTAssertTrue(TapMatrix.catcherReadOver(widgetReads: 1, waited: 2))
        // ChargePoint's own read, once it is due, is waited for: no tap on nothing is made then, and none is excused.
        XCTAssertTrue(TapMatrix.clearOfRead(due: nil, now: 100, needs: 30)); XCTAssertTrue(TapMatrix.clearOfRead(due: 131, now: 100, needs: 30))
        for due in [130.0, 100, 1] {{ XCTAssertFalse(TapMatrix.clearOfRead(due: due, now: 100, needs: 30), "a tap would meet the read due at \\(due)") }}
        // TRIAL: a press on Check again at 100 with the card due at 117. It must cause the read, and the next one must be new and far enough.
        func press(quiet: Bool = true, reads: [TapMatrix.Read] = [(101, true), (103, false)], old: Double = 117, new: Double? = 368, asked: Double = 106, now: Double = 107, was: Int? = 4, taken: Int? = 4) -> String? {{
            TapMatrix.pressFault(quiet: quiet, reads: reads, tapped: 100, within: 4, old: old, new: new, asked: asked, now: now, needs: 30, was: was, taken: taken)
        }}
        XCTAssertNil(press()); XCTAssertNil(press(reads: [(103.9, false)], asked: 107)); XCTAssertNil(press(reads: [(103, true)], old: 101))
        for (why, got) in [("the old due time taken as new", press(new: 117)), ("a due time that never came", press(new: nil)), ("a late second read", press(reads: [(101, true), (104, false)])), ("a due time from before the last read", press(new: 102)),
                           ("the catcher took it", press(taken: 5)), ("the count unread", press(taken: -1)), ("no count", press(was: nil)), ("no read", press(reads: [])), ("a read after 10.2 s", press(reads: [(110.2, true)], asked: 114, now: 115)),
                           ("the card's own read", press(reads: [(102, false)], old: 101)), ("a send", press(quiet: false)), ("due again too soon", press(new: 136)), ("a read before the press", press(reads: [(99, true)]))] {{ XCTAssertNotNil(got, "\\(why) passed") }}
        // TRIAL: five empty taps in a row, at 100, 102, 104, 106 and 108. Every one must be the catcher's, and nothing else may happen.
        func group(wrong: String? = nil, onHome: Bool = true, readable: Bool = true, changed: [String?] = [nil, nil, nil, nil, nil], same: Bool = true, reads: Int = 0, was: Int? = 4, taken: Int? = 9,
                   times: [Double] = [100, 102, 104, 106, 108], ended: Double = 109, due: Double? = 365) -> String? {{
            TapMatrix.groupFault(wrong: wrong, onHome: onHome, readable: readable, changed: changed, same: same, reads: reads, was: was, taken: taken, times: times, taps: 5, ended: ended, due: due)
        }}
        XCTAssertNil(group())
        for (why, got) in [("one tap missing from the count", group(taken: 8)), ("one too many", group(taken: 10)), ("no count", group(taken: nil)), ("a command in the middle", group(wrong: "WRONG COMMAND: leave")), ("an app", group(onHome: false)),
                           ("a picture that changes and changes back", group(changed: [nil, nil, "12 pixels", nil, nil])), ("a read inside", group(reads: 1)), ("other keys at the end", group(same: false)), ("an unread log", group(readable: false)),
                           ("a tap that wasn't made", group(times: [100, 102, 104, 106])), ("a picture that wasn't taken", group(changed: [nil, nil, nil, nil])), ("two taps too close", group(times: [100, 102, 103.4, 106, 108])),
                           ("a group too long", group(ended: 120.1)), ("the card's read due inside", group(due: 130)), ("no due time", group(due: nil))] {{ XCTAssertNotNil(got, "\\(why) passed") }}
        XCTAssertTrue(group(reads: 1)?.contains("READ IN THE GROUP") == true)
        let key = CGRect(x: 100, y: 100, width: 50, height: 20)
        for p in [CGPoint(x: 80, y: 110), CGPoint(x: 170, y: 110), CGPoint(x: 125, y: 80), CGPoint(x: 164.2, y: 134.2)] {{ XCTAssertTrue(TapMatrix.apart(p, from: [key], by: 20), "\\(p)") }}
        for p in [CGPoint(x: 81, y: 110), CGPoint(x: 125, y: 139), CGPoint(x: 164, y: 134), CGPoint(x: 125, y: 110)] {{ XCTAssertFalse(TapMatrix.apart(p, from: [key], by: 20), "\\(p) is too near") }}
        for label in ["Checked", "Checking…", "7:24 PM", "26:50", "By 4:47 PM", "Accepting…"] {{ XCTAssertTrue(TapMatrix.canMove(label), label) }}
        for label in ["Harbor Garage", "0/12", "43 chargers", "In line"] {{ XCTAssertFalse(TapMatrix.canMove(label), label) }}
        for n in 0...40 {{
            let all = TapMatrix.groups(of: n), flat = all.flatMap {{ $0 }}
            XCTAssertEqual(Set(flat).count, flat.count, "a point twice"); XCTAssertTrue(flat.allSatisfy {{ $0 < n }} && all.allSatisfy {{ [4, 5].contains($0.count) }}, "\\(n): \\(all)")
            XCTAssertTrue(n - flat.count <= 3, "\\(n) points, \\(flat.count) in groups"); XCTAssertTrue(all.allSatisfy {{ g in zip(g, g.dropFirst()).allSatisfy {{ abs($0 - $1) > all.count }} }}, "neighbours follow each other: \\(all)")
        }}
        XCTAssertEqual(TapMatrix.spotName("near:ChargePoint-22-unplugged:IslandUnplugged#4", 1), "tapmatrix__spot__near-ChargePoint-22-unplugged-IslandUnplugged-4.png")
        // A card away from the screen's corner: its snapshot counts from the card's own corner (gone-3, 12-23). (86, 158) is on Kitchen; by the snapshot it was on Bedroom.
        let card = CGRect(x: 24, y: 90, width: 354, height: 170), kitchen = CGRect(x: 13, y: 40, width: 94.7, height: 56), bedroom = CGRect(x: 13, y: 102.3, width: 94.7, height: 56)
        let on = {{ (f: CGRect) in f.offsetBy(dx: 24, dy: 90) }}
        let drawn = [TapMatrix.Placed(name: "Kitchen", own: kitchen, live: on(kitchen)), .init(name: "Bedroom", own: bedroom, live: on(bedroom))]
        XCTAssertEqual(TapMatrix.under(CGPoint(x: 86, y: 158), drawn, card: card), "Kitchen", "the key that is there on the screen")
        XCTAssertNil(TapMatrix.under(CGPoint(x: 30, y: 125), drawn, card: card), "only the snapshot's frame is there: an empty point")
        XCTAssertEqual(TapMatrix.under(CGPoint(x: 300, y: 250), drawn + [.init(name: "Office", own: kitchen, live: nil)], card: card), "an unread card: 'Office' has no place")
        XCTAssertEqual(TapMatrix.under(CGPoint(x: 300, y: 250), drawn + [.init(name: "Office", own: kitchen, live: kitchen)], card: card), "an unread card: 'Office' is outside it")
        XCTAssertEqual(TapMatrix.under(CGPoint(x: 300, y: 250), [], card: card), "an unread card: nothing on it")
        XCTAssertEqual(TapMatrix.spotName("a:B#4", 2), "tapmatrix__spot__a-B-4__2.png")
        // A second swipe is left out only when nothing at all happened since the last proven one.
        let at = CGRect(x: 20, y: 80, width: 300, height: 140), swipe = TapMatrix.Swipe(epoch: 7, card: at, seq: 31)
        XCTAssertTrue(TapMatrix.stillFresh(swipe, epoch: 7, card: at, seq: 31))
        for (why, fresh) in [("a tap since", TapMatrix.stillFresh(swipe, epoch: 8, card: at, seq: 31)), ("a log entry since", TapMatrix.stillFresh(swipe, epoch: 7, card: at, seq: 32)), ("the log emptied", TapMatrix.stillFresh(swipe, epoch: 7, card: at, seq: 0)),
                             ("no answer", TapMatrix.stillFresh(swipe, epoch: 7, card: at, seq: nil)), ("another place", TapMatrix.stillFresh(swipe, epoch: 7, card: at.offsetBy(dx: 0, dy: 1), seq: 31)), ("no swipe yet", TapMatrix.stillFresh(nil, epoch: 7, card: at, seq: 31))] {{ XCTAssertFalse(fresh, why) }}
        // TRIAL: a line in the log about places, told from the labels and their frames alone.
        let word = {{ (label: String, x: CGFloat) in TapMatrix.Item(label: label, isButton: false, frame: CGRect(x: x, y: 10, width: 30, height: 12)) }}
        XCTAssertEqual(TapMatrix.movedPlaces([word("a", 10), word("b", 50)], [word("a", 10), word("b", 50)])?.moved, 0)
        let moved = TapMatrix.movedPlaces([word("a", 10), word("b", 50)], [word("a", 10), word("b", 50.5)])
        XCTAssertEqual(moved?.moved, 1); XCTAssertEqual(moved?.worst ?? 0, 0.5, accuracy: 0.001)
        let mark = {{ (label: String, on: Bool, x: CGFloat) in TapMatrix.Mark(label: label, type: 9, enabled: on, frame: CGRect(x: x, y: 0, width: 9, height: 9)) }}
        XCTAssertNil(TapMatrix.marksDiffer([mark("a", true, 1)], [mark("a", true, 1)]))
        for (why, b) in [("label", [mark("b", true, 1)]), ("enabled", [mark("a", false, 1)]), ("frame", [mark("a", true, 1.5)]), ("count", []), ("kind", [TapMatrix.Mark(label: "a", type: 48, enabled: true, frame: CGRect(x: 1, y: 0, width: 9, height: 9))])] {{
            XCTAssertNotNil(TapMatrix.marksDiffer([mark("a", true, 1)], b), why) }}
        XCTAssertNotNil(TapMatrix.marksDiffer([], []), "an unread card is never the same")
        XCTAssertEqual(TapMatrix.stampTime([word("Checked", 100), word("6:35 AM", 20), word("6:13 PM", 102)])?.minX, 102)
        XCTAssertNil(TapMatrix.stampTime([word("6:35 AM", 20)])); XCTAssertNil(TapMatrix.stampTime([word("Checked", 100)]))
        for other in [[word("a", 10)], [word("a", 10), word("c", 50)], []] {{ XCTAssertNil(TapMatrix.movedPlaces([word("a", 10), word("b", 50)], other)) }}
        XCTAssertNil(TapMatrix.movedPlaces([], []), "no labels say nothing")
        func grey(_ v: UInt8, on: UInt8 = 40) -> TapMatrix.CardPicture {{ .init(width: 2, height: 1, scale: 1, pixels: [v, v, v, 255, on, on, on, 255], countdowns: []) }}
        XCTAssertEqual(TapMatrix.contrast(grey(240)), 200); XCTAssertNil(TapMatrix.contrast(nil))
        XCTAssertNil(TapMatrix.restFault(grey(240), grey(240), word: 200, wordAtRest: 200)); XCTAssertNil(TapMatrix.restFault(grey(240), grey(240), word: nil, wordAtRest: nil))
        for (why, got) in [("a card that still changes", TapMatrix.restFault(grey(240), grey(140), word: 200, wordAtRest: 200)), ("a dimmed word", TapMatrix.restFault(grey(240), grey(240), word: 110, wordAtRest: 200)),
                           ("a word that is gone", TapMatrix.restFault(grey(240), grey(240), word: nil, wordAtRest: 200)), ("no picture", TapMatrix.restFault(nil, nil, word: 200, wordAtRest: 200))] {{ XCTAssertNotNil(got, "\\(why) passed") }}
        XCTAssertTrue(TapMatrix.staysQuiet(reads: 0, readable: true)); XCTAssertFalse(TapMatrix.staysQuiet(reads: 1, readable: true))
        XCTAssertFalse(TapMatrix.staysQuiet(reads: 0, readable: false), "an unreadable log passed")
        // A light's tile is tapped only where that light alone stands, in the state meant (QA-367: an answered light leaves its place).
        XCTAssertNil(TapMatrix.notThere("Kitchen", state: ", On", under: ["Kitchen, On · 80%"]))
        XCTAssertNil(TapMatrix.notThere("Kitchen", state: "Turning o", under: ["Kitchen, Turning off…"]))
        for under in [["Living Room, On · 59%"], ["Kitchen, On · 80%", "Living Room, On · 59%"], [], ["Kitchen Two, On"], ["Kitchen, Off"], nil] {{
            XCTAssertNotNil(TapMatrix.notThere("Kitchen", state: ", On", under: under), "tapped over \\(under ?? ["an unread card"])")
        }}
        XCTAssertEqual(TapMatrix.notThere("Kitchen", state: ", Off", under: ["Living Room, On · 59%"]), "moved: Living Room, On · 59% is there")
        for label in ["Kitchen, On · 80%", "Kitchen, No answer"] {{ XCTAssertNil(TapMatrix.notThere("Kitchen", states: [", No answer", ", On"], under: [label])) }}
        for under in [["Kitchen, Turning off…"], ["Porch, On"], [], nil] {{ XCTAssertNotNil(TapMatrix.notThere("Kitchen", states: [", No answer", ", On"], under: under)) }}
        XCTAssertNotNil(TapMatrix.notThere("Kitchen", states: [], under: ["Kitchen, On"]))
        XCTAssertEqual(TapMatrix.turned("Kitchen, On · 80%", name: "Kitchen"), "Kitchen, Off"); XCTAssertEqual(TapMatrix.turned("Kitchen, Off", name: "Kitchen"), "Kitchen, On")
        XCTAssertNil(TapMatrix.turned("Kitchen, Turning off…", name: "Kitchen"))
        XCTAssertTrue(TapMatrix.tileSaid(turning: 1, unanswered: .some(nil)).contains("NOT PROVEN")); XCTAssertFalse(TapMatrix.tileSaid(turning: nil, unanswered: nil).contains("No answer"))
        // The home's "no": a key again within 3 s, and no "No answer". Two taps in time by this Mac's clock. A quick light at least once shown by its tap.
        XCTAssertNil(TapMatrix.refusalFault(no: 0.4, turningTo: nil, unanswered: nil)); XCTAssertNil(TapMatrix.refusalFault(no: 0.4, turningTo: 3.3, unanswered: nil))
        XCTAssertNotNil(TapMatrix.refusalFault(no: 0.4, turningTo: 3.5, unanswered: nil), "a key back late passed"); XCTAssertNotNil(TapMatrix.refusalFault(no: 0.4, turningTo: nil, unanswered: 5))
        XCTAssertTrue(TapMatrix.tappedTogether(0.8, within: 0.8)); XCTAssertFalse(TapMatrix.tappedTogether(0.81, within: 0.8), "taps too far apart passed")
        XCTAssertTrue(TapMatrix.neverDirect(turningSeen: [true, true, true]), "never direct passed"); XCTAssertFalse(TapMatrix.neverDirect(turningSeen: [true, false, true])); XCTAssertFalse(TapMatrix.neverDirect(turningSeen: []))
        // Two lights: one command for each, never two for one.
        let both: [String: Any] = ["service": "light.", "entities": ["light.kitchen", "light.porch"], "count": 2]
        func lit(_ ids: String...) -> TapMatrix.StubLog {{ TapMatrix.readLog(["seq": ids.count, "entries": ids.map {{ ["method": "POST", "path": "/api/services/light/turn_off", "body": ["entity_id": $0]] }}], since: 0) }}
        XCTAssertTrue(lit("light.kitchen", "light.porch").matches(both))
        for wrong in [lit("light.kitchen"), lit("light.kitchen", "light.kitchen"), lit("light.kitchen", "light.bedroom"), lit("light.kitchen", "light.porch", "light.porch")] {{ XCTAssertFalse(wrong.matches(both)) }}
        // Where the lights stand: the medium card's own numbers of 2026-12-23, a card away from the screen's corner. (86.7, 158.2) is Kitchen's middle on the
        // screen (three real taps there switched light.kitchen); the snapshot's own numbers have Bedroom there, and the tap was refused.
        let own: [(label: String, frame: CGRect)] = [("Kitchen, On · 80%", CGRect(x: 13, y: 40, width: 94.7, height: 56.3)), ("Living Room, On · 59%", CGRect(x: 113.7, y: 40, width: 94.3, height: 56.3)),
            ("Porch, On · 100%", CGRect(x: 214, y: 40, width: 94.7, height: 56.3)), ("Bedroom, Off", CGRect(x: 13, y: 102.3, width: 94.7, height: 56)), ("Corner lamp, Off", CGRect(x: 113.7, y: 102.3, width: 94.3, height: 56))]
        let screen = own.map {{ (label: $0.label, frame: $0.frame.offsetBy(dx: 26.3, dy: 90)) }}, lightsCard = CGRect(x: 26.3, y: 90, width: 349.7, height: 164.3), kitchenAt = CGPoint(x: 86.7, y: 158.2)
        XCTAssertEqual(TapMatrix.lightsUnder(kitchenAt, own), ["Bedroom, Off"], "the old reading")
        let stand = TapMatrix.liveLights(drawn: own, live: screen, card: lightsCard) ?? []
        XCTAssertEqual(TapMatrix.lightsUnder(kitchenAt, stand), ["Kitchen, On · 80%"])
        for l in screen {{ XCTAssertEqual(TapMatrix.lightsUnder(CGPoint(x: l.frame.midX, y: l.frame.midY), stand), [l.label]) }}
        // Another light really there is still "moved": its own live place counts, whatever the others do.
        let swapped = [(label: own[0].label, frame: screen[3].frame), (label: own[3].label, frame: screen[0].frame)] + screen.filter {{ !$0.label.hasPrefix("Kitchen") && !$0.label.hasPrefix("Bedroom") }}
        XCTAssertEqual(TapMatrix.liveLights(drawn: own, live: swapped, card: lightsCard).map {{ TapMatrix.lightsUnder(kitchenAt, $0) }}, ["Bedroom, Off"])
        // One without its live element, one too many, another size, off the card, or none at all: not readable, so no tap.
        for live in [Array(screen.dropLast()), screen + [screen[0]], [(label: own[0].label, frame: lightsCard)] + screen.dropFirst(), own, []] {{
            XCTAssertNil(TapMatrix.liveLights(drawn: own, live: live, card: lightsCard), "tapped by \\(live)")
        }}
        XCTAssertNil(TapMatrix.liveLights(drawn: [], live: [], card: lightsCard))
        // Each light is on the card twice, its key and what the key is in: one light. The same words at two places stay two.
        XCTAssertEqual(TapMatrix.oneEach(own + own).map(\\.label), own.map(\\.label))
        XCTAssertEqual(TapMatrix.oneEach([own[0], (label: own[0].label, frame: own[3].frame), own[0]]).count, 2)
        // The verdict counts one command for each time the case switched its light itself: one more or one fewer is no pass, and other cases stay at their own count.
        let switches: [String: Any] = ["outcome": "sends", "service": "light.", "entity": "light.kitchen", "count": 1, "exact": true]
        for (calls, openings, passes) in [(7, 7, true), (8, 7, false), (6, 7, false), (7, nil, false), (1, nil, true)] as [(Int, Int?, Bool)] {{
            let log = TapMatrix.StubLog(entries: Array(repeating: off, count: calls))
            XCTAssertEqual(TapMatrix.undeclared(outcome: "sends", expect: TapMatrix.counting(switches, openings: openings), log: log, after: 0) == nil, passes, "\\(calls) commands, \\(openings ?? 1) openings")
        }}
        XCTAssertTrue(TapMatrix.mayOpen(inCase: 11, inMethod: 28)); XCTAssertFalse(TapMatrix.mayOpen(inCase: 12, inMethod: 12)); XCTAssertFalse(TapMatrix.mayOpen(inCase: 0, inMethod: 29))
        // On the waiting tile only while it waits: at 10 s it is a key again, and a late tap there would look like a leak.
        XCTAssertTrue(TapMatrix.stillInTime(8.9, waits: true)); XCTAssertFalse(TapMatrix.stillInTime(9.0, waits: true)); XCTAssertFalse(TapMatrix.stillInTime(3, waits: false))
        // An edge tap's command is its own key's: the neighbour's never passes (review of ca9a52ce).
        let steps: [String: Any] = ["outcome": "sends", "service": "climate.set_temperature", "calls": [
            ["key": "^Lower heat", "service": "climate.set_temperature", "entity": "climate.hallway", "step": -1.0],
            ["key": "^Raise heat", "service": "climate.set_temperature", "entity": "climate.hallway", "step": 1.0]]]
        let up = TapMatrix.ownCall(steps, label: "Raise heat setpoint, now 72°") ?? [:]
        XCTAssertEqual(up["temperature"] as? Double, 73); XCTAssertNil(up["calls"])
        XCTAssertNil(TapMatrix.ownCall(steps, label: "Mode")); XCTAssertNil(TapMatrix.ownCall(steps, label: "Raise heat setpoint"))
        XCTAssertNil(TapMatrix.ownCall(["service": "light."], label: "Porch, On"))
        let hall = "climate.hallway"
        // Named as the app's own screen names it, a list of one; two devices or none are never the case's.
        XCTAssertTrue(TapMatrix.StubLog.isFor(["entity": hall], body: ["entity_id": [hall]]))
        XCTAssertFalse(TapMatrix.StubLog.isFor(["entity": hall], body: ["entity_id": [hall, "climate.other"]]))
        XCTAssertFalse(TapMatrix.StubLog.isFor([:], body: ["entity_id": hall]), "a case that names no device took one")
        // A key's mode, and a tile's on or off, come from its own words.
        let modes: [String: Any] = ["calls": [["key": "^Set heat$", "service": "climate.set_hvac_mode", "entity": hall, "mode": "heat"]]]
        XCTAssertEqual(TapMatrix.ownCall(modes, label: "Set heat")?["mode"] as? String, "heat"); XCTAssertNil(TapMatrix.ownCall(modes, label: "Set cool"))
        let porch: [String: Any] = ["calls": [["key": "^Porch, On", "service": "light.turn_off", "entity": "light.porch"], ["key": "^Porch, Off", "service": "light.turn_on", "entity": "light.porch"]]]
        XCTAssertEqual(TapMatrix.ownCall(porch, label: "Porch, On · 80%")?["service"] as? String, "light.turn_off")
        XCTAssertEqual(TapMatrix.ownCall(porch, label: "Porch, Off")?["service"] as? String, "light.turn_on")
        // What a verdict's facts say of a call, for the record's own check.
        let one = TapMatrix.StubLog(entries: [["method": "POST", "path": "/api/services/lock/unlock", "body": ["entity_id": "lock.front_door"]]]).calls
        XCTAssertEqual(one.count, 1); XCTAssertEqual(one[0]["service"] as? String, "lock.unlock"); XCTAssertEqual(one[0]["entity"] as? String, "lock.front_door")
        XCTAssertTrue(TapMatrix.StubLog.isFor(up, body: ["entity_id": hall, "temperature": 73]))
        // The island's stage is made anew after a case that sends: by its verdict or on its way, never after one that only opens a step.
        XCTAssertTrue(TapMatrix.sendsCommand(["target": ["kind": "key"], "expect": ["outcome": "sends"]]))
        XCTAssertTrue(TapMatrix.sendsCommand(["target": ["steps": [["tap": "a"], ["mark": true, "sent": ["accept"]]]], "expect": ["outcome": "noop"]]))
        XCTAssertFalse(TapMatrix.sendsCommand(["target": ["steps": [["tap": "a"], ["mark": true, "sent": [String]()]]], "expect": ["outcome": "closes"]]))
        XCTAssertFalse(TapMatrix.StubLog.isFor(up, body: ["entity_id": hall, "temperature": 71]), "− passed for +")
        XCTAssertFalse(TapMatrix.StubLog.isFor(up, body: ["entity_id": "climate.other", "temperature": 73]))
        XCTAssertFalse(TapMatrix.StubLog.isFor(["entity": "light.porch"], body: ["entity_id": "light.kitchen"]), "Kitchen passed for Porch")
        XCTAssertTrue(TapMatrix.sameFrame(CGRect(x: 0, y: 0, width: 40, height: 40), CGRect(x: 0.5, y: 0, width: 40, height: 40)))
        XCTAssertFalse(TapMatrix.sameFrame(CGRect(x: 0, y: 0, width: 40, height: 40), CGRect(x: 0, y: 8, width: 40, height: 40)))
    }}

    /// Review C1: OCR finds the words a card draws, and where.
    func testSelfScreenText() throws {{
        let size = CGSize(width: 320, height: 60)
        let format = UIGraphicsImageRendererFormat(); format.scale = 3
        let image = UIGraphicsImageRenderer(size: size, format: format).image {{ ctx in
            UIColor.black.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 17, weight: .semibold), .foregroundColor: UIColor.white]
            ("Not yet" as NSString).draw(at: CGPoint(x: 12, y: 18), withAttributes: attrs)
            ("Accept now" as NSString).draw(at: CGPoint(x: 180, y: 18), withAttributes: attrs)
        }}
        let cg = try XCTUnwrap(image.cgImage)
        let lines = ScreenText.recognize(cg, region: CGRect(origin: .zero, size: size))
        XCTAssertTrue(ScreenText.drawsAll(["Not yet", "Accept now"], in: lines), ScreenText.describe(lines))
        XCTAssertFalse(ScreenText.drawsAll(["Stop"], in: lines), "a word not drawn was found")
        XCTAssertFalse(ScreenText.drawsAll(["Not yet", "Stop"], in: lines), "drawsAll passed with one of its words missing")
        XCTAssertTrue(ScreenText.drawsAny(["Not yet", "Stop"], in: lines), "drawsAny missed a drawn word")
        XCTAssertEqual(ScreenText.keys("Accept now", in: lines).count, 1, "the drawn key wasn't found exactly once")
        let at = try XCTUnwrap(ScreenText.find("Accept now", in: lines).first)
        XCTAssertGreaterThan(at.midX, 160, "a word found in the wrong place")
        XCTAssertEqual(ScreenText.normalized("I\\u{{2019}}m done\\u{{2026}}"), "i'm done...")
        // Rerun H: a key's label on two lines ("Not" over "yet") is one key.
        let small = CGSize(width: 120, height: 80)
        let two = UIGraphicsImageRenderer(size: small, format: format).image {{ ctx in
            UIColor.black.setFill(); ctx.fill(CGRect(origin: .zero, size: small))
            let a2: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 17, weight: .semibold), .foregroundColor: UIColor.white]
            ("Not" as NSString).draw(at: CGPoint(x: 40, y: 14), withAttributes: a2)
            ("yet" as NSString).draw(at: CGPoint(x: 42, y: 36), withAttributes: a2)
        }}
        let stackedLines = ScreenText.stacked(ScreenText.recognize(try XCTUnwrap(two.cgImage), region: CGRect(origin: .zero, size: small)))
        XCTAssertEqual(ScreenText.keys("Not yet", in: stackedLines).count, 1, "a two-line key wasn't read as its label: \\(ScreenText.describe(stackedLines))")
        XCTAssertEqual(ScreenText.stacked(lines).count, lines.count, "two keys side by side were joined: \\(ScreenText.describe(lines))")
        // QA-427: Snooze's four keys on the Lock Screen card, each on two lines, under the question. A key missing, cut off or saying something else is none.
        func snooze(_ keys: [(String, String)]) throws -> [ScreenText.Line] {{
            let area = CGSize(width: 220, height: 80)
            let drawn = UIGraphicsImageRenderer(size: area, format: format).image {{ ctx in
                UIColor.black.setFill(); ctx.fill(CGRect(origin: .zero, size: area))
                let font: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: UIColor.white]
                ("Snooze for how long?" as NSString).draw(at: CGPoint(x: 8, y: 14), withAttributes: font)
                for (i, key) in keys.enumerated() {{
                    for (word, y) in [(key.0, 42.0), (key.1, 57.0)] {{
                        let w = (word as NSString).size(withAttributes: font).width
                        (word as NSString).draw(at: CGPoint(x: 28 + 54 * CGFloat(i) - w / 2, y: y), withAttributes: font)
                    }}
                }}
            }}
            return TapMatrix.keysJoined(ScreenText.recognize(try XCTUnwrap(drawn.cgImage), region: CGRect(origin: .zero, size: area)), keysFrom: 38)
        }}
        let names = ["Not yet", "10 min", "30 min", "60 min"], four = [("Not", "yet"), ("10", "min"), ("30", "min"), ("60", "min")]
        let whole = try snooze(four)
        for name in names {{ XCTAssertEqual(ScreenText.keys(name, in: whole).count, 1, "\\(name): \\(ScreenText.describe(whole))") }}
        XCTAssertTrue(ScreenText.drawsAll(["Snooze for how long?"], in: whole) && whole.count == 5, "the question was joined to a key: \\(ScreenText.describe(whole))")
        for (why, keys) in [("missing", [four[0], ("", ""), four[2], four[3]]), ("its second line cut off", [four[0], ("10", ""), four[2], four[3]]), ("cut within a word", [four[0], ("10", "mi"), four[2], four[3]]),
                            ("other words", [four[0], ("15", "min"), four[2], four[3]])] {{
            let read = try snooze(keys)
            XCTAssertEqual(ScreenText.keys("10 min", in: read).count, 0, "\\(why), and still read as '10 min': \\(ScreenText.describe(read))")
            XCTAssertEqual(ScreenText.keys("30 min", in: read).count, 1, "\\(why): its neighbour was lost: \\(ScreenText.describe(read))")
        }}
    }}

    /// The three working cases on the app's own views (its render fixtures), not on made-up frames: what moves there is
    /// found, two looks a few seconds apart then agree, and without those parts they don't.
    func testSelfWorking() throws {{
        for (state, pattern, moving) in [("alarm-pending_arm", "^Working…", TapMatrix.Moving(ring: false, line: [])),
                                         ("alarm-progress-lock_timed", "^Locking…$", .init(ring: false, line: [])),   // since the fix nothing moves on it
                                         ("chargepoint-working_accept", "^Accepting…$", .init(ring: true, line: []))] {{
            let app = Render.launch(["-parityState", state], appearance: .dark, demoHouse: false)
            func look(_ moving: TapMatrix.Moving?, before pattern: String = pattern) throws -> TapMatrix.CardPicture {{
                let texts = TapMatrix.drawnTexts(try app.snapshot()), names = texts.map(\\.name)
                let card = texts.reduce(CGRect.null) {{ $0.union($1.at) }}.insetBy(dx: -4, dy: -4)
                var parts: [TapMatrix.Part] = []
                if let moving {{
                    let word = try XCTUnwrap(names.first {{ $0.range(of: pattern, options: .regularExpression) != nil }}, "\\(state) draws \\(names)")
                    let found = TapMatrix.movingParts(texts: texts, word: word, moving: moving)
                    parts = try XCTUnwrap(found.parts, "\\(state): \\(found.fault ?? "") in \\(names)")
                }}
                let shot = XCUIScreen.main.screenshot().image, k = shot.scale
                let px = CGRect(x: card.minX * k, y: card.minY * k, width: card.width * k, height: card.height * k).integral
                let crop = try XCTUnwrap(shot.cgImage?.cropping(to: px))
                NSLog("TAPMATRIX working %@: %@", state, texts.map {{ "\\($0.name) \\($0.at)" }}.joined(separator: "; "))
                return try XCTUnwrap(TapMatrix.picture(crop, scale: k, origin: CGPoint(x: px.minX / k, y: px.minY / k),
                                                       countdowns: texts.filter {{ TapMatrix.isCountdown($0.name) }}.map(\\.at), working: parts))
            }}
            // In the app itself a timer ring may be drawn as the system's bigger spinner, over the same 13 points: up to
            // the word's own edge is left out here, and only here. The ring's exact place must still have something drawn.
            func roomy(_ p: TapMatrix.CardPicture) -> TapMatrix.CardPicture {{
                var out = p
                out.working = p.working.map {{ $0.name == "ring" ? .init(name: "ring", at: $0.at.insetBy(dx: -4, dy: -4)) : $0 }}
                return out
            }}
            let first = try look(moving), bare = try look(nil)
            Render.settle(4)
            let second = try look(moving), later = try look(nil)
            for part in first.working + second.working where part.name == "ring" {{
                XCTAssertTrue(TapMatrix.drawsAnything(first, at: part.at) && TapMatrix.drawsAnything(second, at: part.at), "\\(state): no ring at \\(part.at)")
            }}
            XCTAssertNil(TapMatrix.pictureDiffers(before: roomy(first), after: roomy(second)), state)
            if moving.ring {{
                XCTAssertNotNil(TapMatrix.pictureDiffers(before: bare, after: later), "\\(state): nothing moved, so nothing was proven")
            }} else {{
                // The arm key keeps its icon where a ring would be. Compared whole, above, the card held still: a ring there
                // would have moved. Before the time nothing is drawn, so a case that names a ring there must fail.
                XCTAssertEqual(first.working, [], "\\(state): a part of a still card was left out")
                let empty = TapMatrix.Moving(ring: true, line: []), time = "^9:41"
                XCTAssertEqual(TapMatrix.pictureDiffers(before: try look(empty, before: time), after: try look(empty, before: time)), "no ring is drawn before the word", state)
            }}
            app.terminate()
        }}
        // The lock's line in its two wordings, where the rail draws it: the same place, and no time after either.
        func line(_ state: String) throws -> TapMatrix.CardPicture {{
            let app = Render.launch(["-parityState", state], appearance: .dark, demoHouse: false)
            defer {{ app.terminate() }}
            let texts = TapMatrix.drawnTexts(try app.snapshot())
            let found = TapMatrix.movingParts(texts: texts, word: "Locking…", moving: .init(ring: false, line: {json.dumps(LOCK_LINE, ensure_ascii=False)}))
            let parts = try XCTUnwrap(found.parts, "\\(state): \\(found.fault ?? "")")
            NSLog("TAPMATRIX line %@: %@", state, "\\(parts)")
            return TapMatrix.CardPicture(width: 1, height: 1, scale: 1, pixels: [0, 0, 0, 0], countdowns: [], working: parts)
        }}
        let early = try line("alarm-progress-lock_named"), timed = try line("alarm-progress-lock_timed")
        XCTAssertNil(TapMatrix.pictureDiffers(before: early, after: timed), "the line moved: \\(early.working), \\(timed.working)")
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
        for rule in g.get("discover", {}).get("rules", []) + g.get("near", []):
            if rule["row"] not in ids:
                problems.append(f"rule names unknown row {rule['row']} ({g['id']})")
    for rid in NOT_AUTOMATED:
        if rid not in ids:
            problems.append(f"NOT_AUTOMATED names unknown row {rid}")
    problems += lint_specific(groups) + lint_repeats(groups)
    sizes = {}
    for g in groups:   # sim_session.sh sets one text size per method
        sizes.setdefault(g["method"], set()).add(g["seed"].get("contentSize"))
    problems += [f"method {m} mixes text sizes {sorted(map(str, v))}" for m, v in sizes.items() if len(v) > 1]
    doc = {"tableSha256": table.table_sha256(os.path.join(DOCS, "intent-table.md")),
           "groups": groups, "notAutomated": remaining(rows, groups),
           "notProvenLanded": not_proven_landed(groups), "readsNotJudged": reads_not_judged(groups)}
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
