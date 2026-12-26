# Hearth iOS tap matrix: the user-intent table

Status: **APPROVED** (Phase 1, 2026-12-20). The owner's rulings F-104, F-104a (no-open on EVERY widget) and F-105 (all 18 §Q answers) are applied. Bugs are filed as QA-94…QA-106, QA-109 and QA-110 (hearth-bug-list.md). QA-89 (the fix lane) covers the Home Screen ChargePoint widget. QA-109 covers the Live Activity and island; QA-110 covers I'm done's missing confirm.
Code read: `iRedlof/hearth-ios` origin/main @ `a4756484` (QA-73 PR 5), in the read-only worktree
`/Volumes/xHome/Github/hearth-ios-wt-tapmatrix`. The fix lane `fix/widget-taps-open-app` had not
committed when this was written, so "Today" describes main before that fix.

Rulings applied: F-103 above all, plus F-85, F-86a/b/c, F-88, F-91, F-98a, F-99/F-99a, F-101/F-101a,
and the confirm-step guard (allowedAt = openedAt + 1.0 s, early taps get "Tap again", Cancel is never guarded).

## How to read this table

Each row has a **stable ID**. The harness keys its results on the ID, and the coverage guard keys on
it too. A row whose Stage says "ALL …" is expanded by the harness into one test case per listed stage.

**Expected outcome**: what the user means by the tap. Only these words are used:
- **acts in place: sends `<command>`**: the brain (in tests, the loopback stub) receives exactly that
  command, the widget or card redraws (working, then result), and no app comes forward.
- **opens in-widget step X** (on the Live Activity, **in-card step X**): the card's key row turns
  into the question and its answers. Nothing is sent and no app comes forward.
- **no-op**: nothing visible changes, nothing is sent, and the Home Screen or Lock Screen stays.
- **opens app at `<screen>`**: allowed **only** for an explicit Open app, sign-in or setup key.
- **opens ChargePoint app**: the explicit "Open app" key (`chargepoint://`, spoken "Open the
  ChargePoint app"). Today it goes by way of Hearth (`CpKeyRoute.openApp`: "by way of Hearth").

**Flag** column:
- `OK`: today's code matches the intent.
- `MISMATCH`: today's code differs from the intent. These are the bugs the gate must catch.
- `ASK`: the intent is genuinely ambiguous. These become owner questions, listed in §Q.
- `GAP`: the stage has no fixture yet, so the harness can't seed it. The fixture gets added in Phase 2.
- `PLATFORM`: iOS itself decides the outcome, so no code can meet F-103 here.
- `EXCEPTION`: an iOS-imposed app-open the owner accepted (F-105 Q2, Q4). The harness asserts the landing
  screen instead of a no-op.
- `MISMATCH (QA-nn)`: a bug, with its bug-list ID. `known-failing` in the gate until its fix lands.

**Today**: what main @a4756484 does, with a code anchor. `widgetURL` means the whole-widget
`.widgetURL(cpDetailsLink)` at `HearthWidgets/HearthWidgetBundle.swift:901` (home widget) or
`HearthWidgets/CpLiveActivityWidget.swift:18/32` (Live Activity and island). Any tap that isn't on a
control falls through to it and **opens Hearth at the ChargePoint details sheet**.

---

## 1. ChargePoint medium widget: run stages (the one card, `CpCardView`)

These are the stages in `CpCardStages/CpCardStageCatalog.swift` (`CpCardStageInputs.all` 01–28, plus
`extraStages`). The `levelStages` variants (`<stage>-<n>levels`) are layout-only and reuse the rows of
their base stage. Widget keys come from `cpCardCommands` → `widgetRoute` → `cpKeyRoute`
(HearthKit `CpCardMapping.swift`, `CpWidgetKeys.swift`). Brain mode is assumed, since that is how production runs.

### 1a. Targets on every run stage

The Stage column for all of these rows is: ALL run stages (01–28, 02-in-line-long-levels, 02-in-line-leave-asks, 02-in-line-6levels-leave-asks, 04-offer-check-failed, levelStages).

| ID | Target | Expected outcome | Today | Flag |
|---|---|---|---|---|
| CPW-ALL-REFRESH | ↻ (header, a11y "Check again") | acts in place: `CpWidgetRefreshIntent`, a brain re-read (plug check when due). The stamp reads "Checking", then the fresh card. No app comes forward. | `Button(intent: CpWidgetRefreshIntent())` CpCardView.swift:229; LiveActivityIntent, `openAppWhenRun=false`. **The owner saw it open the app in TF 101 (QA-89).** | OK (fixed on main: QA-89, #284; expected to pass) |
| CPW-ALL-SITE | Site name text ("Harbor Garage") | no-op | widgetURL → app, CP details | OK (fixed on main: QA-89, #284; expected to pass) |
| CPW-ALL-STAMP | "Checked 9:41 AM" / "Checking" stamp | no-op | widgetURL → app | OK (fixed on main: QA-89, #284; expected to pass) |
| CPW-ALL-DOT | Amber failed-check dot on ↻ (04-offer-check-failed) | the same as ↻ (it overlays the ↻ button) | overlay of the ↻ Button | OK (verify the hit area) |
| CPW-ALL-TRACKER | Progress tracker (5 circles) | no-op | widgetURL → app | OK (fixed on main: QA-89, #284; expected to pass) |
| CPW-ALL-RAIL | Orange rail: state word, countdown hero, place, unit lines, note, account, Auto dot | no-op (F-105 Q3: rail, site and account taps do nothing) | widgetURL → app (the code comment says "The site, the account and the rail open the ChargePoint details sheet (Android)") | OK (fixed on main: QA-89, #284; expected to pass) |
| CPW-ALL-BODY | Body text: levels rows / hero level + charger / status title / "Go to level" / port note / excluded warning | no-op | widgetURL → app | OK (fixed on main: QA-89, #284; expected to pass) |
| CPW-ALL-CAPTION | Caption over the keys ("Tap Accept now again to confirm", failure line) | no-op | widgetURL → app | OK (fixed on main: QA-89, #284; expected to pass) |
| CPW-ALL-BLANK | Every blank point not on a control: gaps between keys, padding, the empty body, the corners. The harness grid-sweeps them. | no-op | widgetURL → app | OK (fixed on main: QA-89, #284; expected to pass) |
| CPW-ALL-WORKING | The working key while a command runs, by that command's own word ("Accepting…", "Snoozing…", "Leaving…", "Rejoining…", "Stopping…", "Finishing…"; spinner) | no-op (busy; F-105 Q11: drawn inert, never falls through) | drawn as `BeaconPanelKey` with no Button (CpCardView.swift:350), so it falls through to widgetURL → app. `CpConfirmStepView` guards this case (its comment: "rather than falling through to the widget's link and opening the app"); the card doesn't. | OK (fixed on main: QA-89, #284; expected to pass) |
| CPW-ALL-OFFKEY | A key drawn "off" (no origin, or another command running: `CpKeyRoute.off`) | no-op (F-105 Q11) | `label()` with no Button (CpCardView.swift:421), so it falls through to widgetURL → app | OK (fixed on main: QA-89, #284; expected to pass) |
| CPW-ALL-EDGE | Every point 3 pt outside a key or the ↻, on a side that borders another element (the stamp beside the ↻, the caption or body text above the keys, the gap between two keys) | no-op (F-109b: an enlarged touch area never overlaps another element's text or touch area) | the hit areas match their drawn shapes in code (↻ 26 pt frame and circle; keys 34 pt, fill to frame); not measured live yet | NEW (measured by the harness) |

### 1b. Keys per run stage (widget)

| ID | Stage | Target (key label) | Expected outcome | Today | Flag |
|---|---|---|---|---|---|
| CPW-01-LEAVE | 01-joined-no-place | Leave | opens in-widget step "Leave the waitlist?" (Not yet / Leave) | `CpConfirmOpenIntent(.leave)` | OK |
| CPW-02-LEAVE | 02-in-line (+ long-levels, levelStages) | Leave | opens in-widget step "Leave the waitlist?" | same | OK |
| CPW-03-LEAVE | 03-in-line-auto-off | Leave | opens in-widget step "Leave the waitlist?". The message omits the auto-run sentence. | same | OK |
| CPW-02A-NOTYET | 02-in-line-leave-asks (+6levels) | Not yet | closes the step; the in-line card is back; nothing is sent | `CpConfirmCancelIntent` | OK |
| CPW-02A-LEAVE | 02-in-line-leave-asks (+6levels) | Leave (alert) | acts in place: sends `leave` (≥1.0 s after the step opened). Then "Leaving…", then the idle card. | `CpConfirmWidgetAnswerIntent` (brain) | OK |
| CPW-04-ACCEPT | 04-offer, 06, 09, 04-offer-check-failed | Accept now (Auto on, F-91) | opens in-widget step "Accept HBR7 - 14 P2?" (Not yet / Accept now) | `CpConfirmOpenIntent(.accept)` | OK |
| CPW-04-SNOOZE | 04-offer, 06, 09, 04-offer-check-failed | Snooze | opens in-widget step "Snooze for" (Not yet / 10 min / 30 min / 60 min) | `CpConfirmOpenIntent(.snooze)` | OK |
| CPW-05-ACCEPT | 05-offer-auto-off | Accept | opens in-widget step "Accept …?" | same | OK |
| CPW-05-SNOOZE | 05-offer-auto-off | Snooze | opens in-widget step "Snooze for" | same | OK |
| CPW-07-ACCEPT | 07-offer-no-snoozes (the owner's TF 101 card) | Accept now | opens in-widget step "Accept …?" | same | OK (the owner reported every tap opened the app, so verify it live) |
| CPW-07-LEAVE | 07-offer-no-snoozes | Leave | opens in-widget step "Leave the waitlist?" | `CpConfirmOpenIntent(.leave)` | OK (verify it live) |
| CPW-08-ACCEPT | 08-offer-snoozes-unknown | Accept now | opens in-widget step "Accept …?" | same | OK |
| CPW-08-SECOND | 08-offer-snoozes-unknown | second key | **Snooze**: opens in-widget step "Snooze for" (F-105 Q5; the brain refuses an impossible snooze gracefully) | Leave → leave step until QA-104 | OK (fixed on main: QA-104, #300; expected to pass) |
| CPW-10-SNOOZE | 10-offer-excluded | Snooze (the only key; no Accept) | opens in-widget step "Snooze for" | `[second]` only | OK |
| CPW-11-NOTYET | 11-accept-asks | Not yet | closes the step; nothing is sent | `CpConfirmCancelIntent` | OK |
| CPW-11-ACCEPT | 11-accept-asks | Accept now (answer) | acts in place: sends `accept` (≥1.0 s after open). Then "Accepting…", then the on-hold card. | `CpConfirmWidgetAnswerIntent` | OK |
| CPW-11-EARLY | 11-accept-asks, tapped <1.0 s after open | Accept now | no send. The caption reads "Tap again" and the step stays open. | `earlyTapAt` path | OK |
| CPW-12-ACCEPT | 12-accept-tap-again | Accept now | acts in place: sends `accept` | same | OK |
| CPW-12-NOTYET | 12-accept-tap-again | Not yet | closes the step; nothing is sent | same | OK |
| CPW-13-WORKING | 13-accepting | "Accepting…" key | no-op (see CPW-ALL-WORKING) | falls through to widgetURL → app | OK (fixed on main: QA-89, #284; expected to pass) |
| CPW-14-RETRY | 14-accept-failed | Accept now (retry) | acts in place: re-sends `accept` once | `CpConfirmWidgetAnswerIntent` | OK |
| CPW-14-NOTYET | 14-accept-failed | Not yet | closes the step; the offer card is back | `CpConfirmCancelIntent` | OK |
| CPW-15-RETRY | 15-no-answer | Accept now (retry) | acts in place: re-sends `accept` once. Accept is safe to repeat. | same | OK |
| CPW-15-NOTYET | 15-no-answer | Not yet | closes the step | same | OK |
| CPW-16-NOTYET | 16-snooze-asks | Not yet | closes the step | same | OK |
| CPW-16-10 / -30 / -60 | 16-snooze-asks | 10 min / 30 min / 60 min | acts in place: sends `snooze` with 10/30/60 minutes. Then "Snoozing…", then the snoozed card. | `CpConfirmWidgetAnswerIntent` | OK |
| CPW-17-NOTYET | 17-leave-asks | Not yet | closes the step | same | OK |
| CPW-17-LEAVE | 17-leave-asks | Leave (alert) | acts in place: sends `leave`. Then the idle card. | same | OK |
| CPW-18-OPEN | 18-offer-time-up | Open app | opens ChargePoint app **directly**; a Hearth hop only if iOS forces it (F-105 Q1) | `Link("chargepoint://")` | OK pending probe P7 (the Hearth hop is a bug if avoidable) |
| CPW-18-LEAVE | 18-offer-time-up | Leave | opens in-widget step "Leave the waitlist?" | `cpElapsedKeys` | OK |
| CPW-19-REJOIN | 19-snoozed | Rejoin | opens in-widget step "Rejoin the line now?" | `CpConfirmOpenIntent(.unsnooze)` | OK |
| CPW-19-LEAVE | 19-snoozed | Leave | opens in-widget step "Leave the waitlist?" | same | OK |
| CPW-20-OPEN | 20-on-hold | Open app | opens ChargePoint app directly (F-105 Q1) | Link | OK pending probe P7 |
| CPW-20-SNOOZE | 20-on-hold | Snooze | opens in-widget step "Snooze for" | confirm | OK |
| CPW-21-KEEP | 21-not-charging | Keep charging ("Charge" short form, F-88) | acts in place: sends `still` at once, no confirm (F-105 Q6: not destructive) | `CpCommandIntent("still")`: sent at once, no step | OK |
| CPW-21-DONE | 21-not-charging | I'm done | opens in-widget step ("I'm done always confirms", F-85 / F-105 Q6), then sends `done` | `CpCommandIntent("done")`: **sent at once, no confirm** | OK (fixed on main: QA-110, #284; expected to pass) |
| CPW-22-KEEP | 22-unplugged | Keep charging | acts in place: sends `still` at once (F-105 Q6) | sent at once | OK |
| CPW-22-DONE | 22-unplugged | I'm done | as CPW-21-DONE | sent at once | OK (fixed on main: QA-110, #284; expected to pass) |
| CPW-23-STOP | 23-charging, 24, 25, 26 | Stop | opens in-widget step "Stop charging?" (Not yet / Stop) | `CpConfirmOpenIntent(.stop)` | OK |
| CPW-23-STOPANS | the Stop step open | Stop (alert) | acts in place: sends `stop` | answer intent | GAP (no catalog stage with the Stop step open) |
| CPW-27-OPEN | 27-complete | Open app | opens ChargePoint app directly (F-105 Q1) | Link | OK pending probe P7 |
| CPW-28-OPEN | 28-overdue | Open app | opens ChargePoint app directly (F-105 Q1) | Link | OK pending probe P7 |

### 1c. Run states with no catalog stage yet (fixtures added in Phase 2)

| ID | State | Target | Expected outcome | Today | Flag |
|---|---|---|---|---|---|
| CPW-X-OFFERNODEADLINE-CHECK | Offer, deadline unknown (F-99) | Check again | acts in place: brain re-read (as ↻) | `.checkAgain` → `CpWidgetRefreshIntent` | GAP |
| CPW-X-OFFERNODEADLINE-LEAVE | the same | Leave | opens in-widget step "Leave the waitlist?" | confirm | GAP |
| CPW-X-SNOOZENOW | Offer or hold, Auto's snooze failed (F-99a) | Snooze now (first key) | opens in-widget step "Snooze for" | confirm | GAP |
| CPW-X-LAPSED-SIGNIN | Charging, sign-in lapsed (F-98a) | Sign in | opens app at the Hearth Brain page (brain mode, `hearth://brain-page` → HA /dashboard/brain) | `Link(cpBrainPageLink)` | GAP |
| CPW-X-LAPSED-OPEN | the same | Open app | opens ChargePoint app | Link | GAP |
| CPW-X-CANSTOPFALSE | Charging, canStop false (F-99a) | Open app | opens ChargePoint app | Link | GAP |
| CPW-X-HOLDUP-OPEN / -LEAVE | Hold time ran out | Open app / Leave | opens ChargePoint app / opens in-widget step Leave | `cpElapsedKeys` | GAP |
| CPW-X-SNOOZEUP-OPEN / -LEAVE | Snooze ended | Open app / Leave | as above | same | GAP |
| CPW-X-PROMPTUP-OPEN | Not charging / unplugged past the deadline (F-86c) | Open app (only key) | opens ChargePoint app | `cpAskingElapsedKeys` | GAP |
| CPW-X-LATEDONE | Keep charging / I'm done tapped just past the deadline (F-86c) | that key | not sent: "… wasn't sent · Check again", then a refresh. No app. | runtime | GAP |
| CPW-X-STOP-STEP | Stop step open: Not yet / Stop | each | closes the step / sends `stop` | intents | GAP (= CPW-23-STOPANS) |
| CPW-X-REJOIN-STEP | Rejoin step open: Not yet / Rejoin | each | closes the step / sends `rejoin` | intents | GAP |
| CPW-X-STALE-KEYS | Brain unreachable, the last card kept (stale + dot) | any key | the same as the live stage, but the runtime refuses a tap on a changed card: an in-place "not sent" message. Never the app. | `CpBrainNotice.checkFailed` | GAP |
| CPW-X-PENDING-LEAVE | In line, pending (before the waitlist opens; lineKind pending, hollow tracker) | Leave | opens in-widget step "Leave the waitlist?" | confirm | GAP |

## 2. ChargePoint medium widget: idle, sign-in, setup, notice and error cards (`CpBeaconView`, `CpConfirmStepView`)

These are drawn while `CpCardModel.widget` returns nil (HearthKit `CpCardMapping.swift:56`). Primary
keys come from `cpPrimaryKeyRoute` (`CpWidgetKeys.swift`) and the Auto pill from `cpAutoPillRoute`.

| ID | State | Target | Expected outcome | Today | Flag |
|---|---|---|---|---|---|
| CPB-ALL-REFRESH | ALL Beacon states below | ↻ (header) | acts in place: brain re-read | `BeaconFreshness.swift:57` `CpWidgetRefreshIntent` | OK (verify, see QA-89) |
| CPB-ALL-TEXT | ALL Beacon states | Site, account footer, hero ("78", "Sign in", "No answer"), rail lines, floors, setup sentence, "Checked" stamp | no-op | widgetURL → app, CP details | OK (fixed on main: QA-89, #284; expected to pass) |
| CPB-ALL-BLANK | ALL Beacon states | every blank point | no-op | widgetURL → app | OK (fixed on main: QA-89, #284; expected to pass) |
| CPB-ALL-EDGE | ALL Beacon states | Every point 3 pt outside a key or the Auto pill (62×22, drawn to its frame), toward the rail's state word or the body text | no-op (F-109b) | drawn-shape hit areas in code; not measured live yet | NEW (measured by the harness) |
| CPB-PLACEHOLDER | Placeholder skeleton (F-75, install time) | anywhere | no-op | widgetURL → app | OK (fixed on main: QA-89, #284; expected to pass) |
| CPB-IDLE-JOIN | Idle, not in line (waitlist open) | Join | opens in-widget step "Join the waitlist?" (Cancel / Auto-run / Join) | `CpConfirmOpenIntent(.join)` | OK |
| CPB-IDLE-JOINAUTO | Idle | Join + Auto | opens in-widget step "Start auto-run?" (Cancel / Join & start auto) | `cpJoinAutoKeyRoute` → confirm(.auto, .join) | OK |
| CPB-IDLE-PILL | Idle | Auto pill | opens in-widget step "Start auto-run?" | `cpAutoPillRoute` | OK |
| CPB-IDLE-OPEN | Idle with `showOpen` | Open app (narrow key) | opens ChargePoint app directly (F-105 Q1) | `openKey` Link | OK pending probe P7 |
| CPB-SOON-JOIN | Waitlist not open yet (the brain sends the idle card: iOS and the brain have no opens-later state) | Join | opens in-widget step "Join the waitlist?" (F-105 Q7, glimpse-82 2026-12-20: today's rule exists, so the "inert with Opens at <time>" branch never applies; ChargePoint takes a join before the line opens, and the card then shows "Pending" in line with Leave). Never the app. Re-rule if the brain ever sends an open time (coverage.py fails if CpWaitlist gains a case). | same | OK |
| CPB-PAUSED-PILL | In line with Auto paused (a resumable run) | Auto pill | opens in-widget step "Resume auto-run?" | confirm(.auto, .resume) | GAP (no fixture) |
| CPB-RUN-PILL | (Beacon with Auto on) | Auto pill | (F-105 Q8) no Auto control on the run card for now; Auto is set at Join. The Beacon pill keeps "Stop auto-run?" | confirm(.auto, .pause) | OK (no change; GAP fixture for the Beacon pill) |
| CPB-JOINSTEP-CANCEL | Join step open (`CpConfirmStepView`) | Cancel | closes the step | `CpConfirmCancelIntent` | OK |
| CPB-JOINSTEP-AUTORUN | Join step | Auto-run | acts in place: sends `joinAuto` (set Auto join). Then "Joining…", then the in-line card. | `CpConfirmWidgetAnswerIntent` | OK |
| CPB-JOINSTEP-JOIN | Join step | Join (quiet) | acts in place: sends `join` | same | OK |
| CPB-AUTOSTEP-GO | Auto step ("Start / Resume / Stop auto-run?") | Join & start auto / Resume auto / Stop auto | acts in place: sends `joinAuto` / `autoOn` / `autoOff` | same | OK |
| CPB-AUTOSTEP-CANCEL | Auto step | Cancel | closes the step | same | OK |
| CPB-STEP-LOADING | Any Beacon step after a choice ("Joining…", also for Auto-run, which joins first; "Enabling Auto…") | any key | no-op (busy); the step answers busy | Button(intent) that refuses (CpConfirmStepView.swift:150) | OK |
| CPB-STEP-STOPWORDS | "Stop auto" while it runs, and once it failed | the working key; Cancel | the step says what was asked: "Stopping Auto…", then "Couldn't stop Auto"; the working key does nothing, Cancel closes | "Enabling Auto…" and "Couldn't start Auto" (CpConfirmSending.swift, `.setAuto`) | OK (fixed on main: QA-209, #338; expected to pass) |
| CPB-STEP-FAILED | A step that failed or got no answer | Try again / Cancel | re-sends once / closes | intents | OK |
| CPB-STEP-TEXT | Any Beacon step | Eyebrow, title, message, the orange top bar, blank | no-op | widgetURL → app | OK (fixed on main: QA-89, #284; expected to pass) |
| CPB-ZERO-STEP | Join step with every charger excluded | Excluded chargers (choice) | opens app at Settings › ChargePoint › Excluded chargers (a setup key) | `Link(cpExcludedChargersLink)` | OK |
| CPB-SIGNEDOUT | ChargePoint signed out (brain mode) | Sign in | opens app at the Hearth Brain page (HA /dashboard/brain), accepted as an explicit labelled key (F-105 Q9) | `Link(cpBrainPageLink)` | OK |
| CPB-SIGNEDOUT-PHONE | ChargePoint signed out (phone mode, no brain) | Sign in | opens app at ChargePoint sign-in | `CpSetupIntent("signin")`, `openAppWhenRun=true` | OK |
| CPB-SIGNEDOUT-PILL | Signed out | Auto pill (`.signin`) | opens app at the same sign-in as the key | brainPage / CpSetupIntent | OK |
| CPB-SETUP | No location ("Set up") | Choose location / Set up | opens app at the Hearth Brain page (brain) / ChargePoint location (phone) | Link / CpSetupIntent("location") | OK |
| CPB-ZERO | Every charger excluded (brain 0.3.9) | Excluded chargers | opens app at Settings › ChargePoint › Excluded chargers | Link | OK |
| CPB-HASIGNIN | Home Assistant signed out | Open Hearth | opens app at Home (HA sign-in) | `Link(cpHearthHomeLink)` | OK |
| CPB-NOTLINKED | No account linked to this install | Open Hearth | opens app at Home → Settings setup | Link | OK |
| CPB-UNREACH | Brain unreachable, no earlier card ("No answer") | Open | opens ChargePoint app (explicit Open key, F-105 Q1). ↻ re-reads (F-104). | `.open` → Link chargepoint:// | OK |
| CPB-NOTALLOWED | Brain refused ("Not allowed") | Open | opens ChargePoint app (explicit Open key) | same | OK |
| CPB-UPDATE | "Update Hearth" / "Update Hearth Brain" | Open | Update Hearth → opens TestFlight / App Store; Update Hearth Brain → opens app at the Hearth Brain page. **Never** the ChargePoint app (F-105 Q10). | the ChargePoint app until QA-105 | OK (fixed on main: QA-105, #294 and #302; expected to pass) |
| CPB-WAITING | Brain hasn't read yet ("Waiting") | Open | opens ChargePoint app (explicit Open key) | same | OK |
| CPB-CHECKING | Home check card (`CpHomeCheck`) | Open | opens ChargePoint app (explicit Open key) | same | OK |

## 3. ChargePoint Lock Screen Live Activity (`CpLiveActivityWidget` → `CpCardView`, surface .liveActivity)

Keys come from the same `cpCardCommands`, then `liveAction` (HearthKit `CpCardMapping.swift`, end of file):
- Accept, Snooze and Leave → `liveAsk` (an in-card step).
- Open app → `chargepoint://`.
- Check again → `.check`.
- Every other key → `.openHearth`, a `Link(cpDetailsLink)` that **opens Hearth**. That covers Rejoin, Stop, Keep charging, I'm done and Sign in.
- With no origin (dropped past the payload budget), every key except Open app and Check again is `.inert`.

There is no ↻ on the Live Activity.

| ID | Stage | Target | Expected outcome | Today | Flag |
|---|---|---|---|---|---|
| LA-ALL-TEXT | ALL LA stages (01–28 + extras) | Site, stamp, rail, tracker, body, caption | no-op (stays on the Lock Screen) | widgetURL → app, CP details | OK (fixed on main: QA-109, #288; expected to pass) |
| LA-ALL-BLANK | ALL LA stages | every blank point | no-op | widgetURL → app | OK (fixed on main: QA-109, #288; expected to pass) |
| LA-ALL-EDGE | ALL LA stages | Points 3 pt outside the key row (above it, toward the caption and body) | no-op (F-109b) | drawn-shape hit areas in code; Lock Screen taps by position | NEW (measured by the harness) |
| LA-ALL-WORKING | 13-accepting, and the other commands | the working key, by that command's own word ("Accepting…", "Snoozing…", "Leaving…", "Rejoining…", "Stopping…", "Finishing…") | no-op | not a Button → widgetURL → app | OK (fixed on main: QA-109, #288; expected to pass) |
| LA-ALL-INERT | Any stage with no origin (budget-dropped) | Accept / Snooze / Leave / … | no-op: drawn inert, never falls through (F-105 Q11) | `.inert` → label only → widgetURL → app | OK (fixed on main: QA-109, #288; expected to pass) |
| LA-01-LEAVE | 01, 02, 03 (+ long-levels, levelStages) | Leave | opens in-card step "Tap Leave again to give up your place" (Not yet / Leave) | `CpLiveConfirmOpenIntent(.leave)` | OK |
| LA-02A-NOTYET / -LEAVE | 02-in-line-leave-asks (+6levels) | Not yet / Leave | closes the step / sends `leave` | `CpLiveConfirmCancelIntent` / `CpConfirmAnswerIntent(.liveActivity)` | OK |
| LA-04-ACCEPT | 04, 05, 06, 08, 09 | Accept now / Accept | opens in-card step "Tap Accept now again to confirm" | `liveAsk(.accept)` | OK |
| LA-04-SNOOZE | 04, 05, 06, 09 | Snooze | opens in-card step "Snooze for how long?" | `liveAsk(.snooze)` | OK |
| LA-X-SNOOZENOW | Offer or hold, Auto's snooze failed (F-99a) | Snooze now (first key) | opens in-card step "Snooze for how long?" (same command, arguments and step as LA-04-SNOOZE) | `liveAsk(.snooze)` | GAP |
| LA-07-LEAVE | 07 | Leave | opens in-card step Leave | `liveAsk(.leave)` | OK (08 draws Snooze: LA-08-SECOND) |
| LA-08-SECOND | 08-offer-snoozes-unknown | second key | **Snooze**: opens in-card step Snooze (F-105 Q5) | Leave until QA-104 | OK (fixed on main: QA-104, #300; expected to pass) |
| LA-10-SNOOZE | 10-offer-excluded | Snooze | opens in-card step Snooze | same | OK |
| LA-11-NOTYET / -ACCEPT / -EARLY | 11-accept-asks | Not yet / Accept now / Accept now <1 s | closes / sends `accept` / "Tap again" with nothing sent | answer and cancel intents | OK |
| LA-12-ACCEPT / -NOTYET | 12-accept-tap-again | the same | sends `accept` / closes | same | OK |
| LA-14-RETRY / -NOTYET | 14-accept-failed | Try again (Accept now) / Not yet | re-sends `accept` / closes | same | OK |
| LA-15-RETRY / -NOTYET | 15-no-answer | the same | the same | same | OK |
| LA-16-NOTYET / -10 / -30 / -60 | 16-snooze-asks | the same | closes / sends `snooze` 10/30/60 | same | OK |
| LA-17-NOTYET / -LEAVE | 17-leave-asks | the same | closes / sends `leave` | same | OK |
| LA-18-OPEN / -LEAVE | 18-offer-time-up | Open app / Leave | opens ChargePoint app / opens in-card step Leave | Link / liveAsk | OK |
| LA-19-REJOIN | 19-snoozed | Rejoin | opens in-card step "Tap Rejoin again to go back in line" (F-85), then sends `rejoin` | `.openHearth` → **opens Hearth at CP details** | OK (fixed on main: QA-109, #288; expected to pass) |
| LA-19-LEAVE | 19-snoozed | Leave | opens in-card step Leave | liveAsk | OK |
| LA-20-OPEN / -SNOOZE | 20-on-hold | Open app / Snooze | opens ChargePoint app / opens in-card step Snooze | Link / liveAsk | OK |
| LA-21-KEEP | 21-not-charging, 22-unplugged | Keep charging | acts in place: sends `still` at once (F-105 Q6). Tapped again before an answer: the same request, looked for at the brain first (QA-312). Never the app. | `.openHearth` → **opens Hearth** | OK (fixed on main: QA-109, #288; expected to pass) |
| LA-21-DONE | 21, 22 | I'm done | opens in-card step (F-85 "always needs the confirm"), then sends `done` | `.openHearth` → **opens Hearth** | OK (fixed on main: QA-109, #288; expected to pass) |
| LA-23-STOP | 23, 24, 25, 26 | Stop | opens in-card step "Tap Stop again to end charging", then sends `stop` | `.openHearth` → **opens Hearth** | OK (fixed on main: QA-109, #288; expected to pass) |
| LA-23-OPEN | Charging, no origin: the brain names no charger, or the activity's own was dropped (QA-520) | Open app, in Stop's place; no Stop is drawn | opens ChargePoint app | Stop drawn, its tap does nothing | NEW |
| LA-27-OPEN | 27-complete, 28-overdue | Open app | opens ChargePoint app directly (F-105 Q1) | Link | OK pending probe P7 |
| LA-X-OFFERNODEADLINE | Offer, deadline unknown | Check again / Leave | acts in place: a brain re-read / opens in-card step Leave | `.check` → `CpWidgetRefreshIntent`; liveAsk | GAP |
| LA-X-LAPSED-SIGNIN | Charging, sign-in lapsed | Sign in | opens app at the Hearth Brain page (F-105 Q9) | `.openHearth` → CP **details** sheet, not sign-in | OK (fixed on main: QA-109, #288; expected to pass) |
| LA-X-LAPSED-OPEN | the same | Open app | opens ChargePoint app | Link | GAP |
| LA-X-CANSTOPFALSE | Charging, canStop false | Open app | opens ChargePoint app | Link | GAP |
| LA-X-PROMPTUP | Not charging past the deadline | Open app | opens ChargePoint app | Link | GAP |
| LA-X-STALE | Step expired (stale activity reverts to keys) | the stage's keys | as the live stage | `cpLiveDrawn(stale:)` | GAP |

## 4. Dynamic Island

### 4a. Expanded (long-press)

Keys show only where `cpLiveIslandDrawsKeys` is true: any open step, or any phase other than in line
and charging (F-101a). In line and charging show the tracker and no keys. Which keys appear, and what
each does, follows the Live Activity rows above (F-101), so every LA-* key row has a matching island case.

| ID | Stage | Target | Expected outcome | Today | Flag |
|---|---|---|---|---|---|
| DI-X-ALL-TEXT | ALL stages | Mark, clock, leading and trailing text, time bar, lead line, port note, tracker | no-op (the island stays expanded or collapses; no app) | widgetURL → app | OK (fixed on main: QA-109, #288; expected to pass) |
| DI-X-ALL-BLANK | ALL stages | blank | no-op | widgetURL → app | OK (fixed on main: QA-109, #288; expected to pass) |
| DI-X-EDGE | ALL stages with keys | Points 3 pt outside each island key (its contentShape is its drawn rounded rectangle) | no-op (F-109b) | `contentShape(RoundedRectangle)` = the drawn key (CpLiveIslandViews.swift) | NEW (measured by the harness) |
| DI-X-KEYS | Stages with keys: 04–20 (offer, step, failed, snoozed, held), 21–22, 27–28 | each key | the same as the matching LA-* row (accept, snooze and leave steps; Open app; Rejoin, Keep, Done, Stop) | `CpLiveIslandCardKeys` → `CpCardKeyButton` | OK (fixed on main: QA-109, #288; expected to pass) |
| DI-X-INLINE | 01–03 | (no keys) | no-op anywhere | widgetURL → app | OK (fixed on main: QA-109, #288; expected to pass) |
| DI-X-CHARGING | 23–26 | (no keys; no Stop on the island, F-101a) | no-op anywhere | widgetURL → app | OK (fixed on main: QA-109, #288; expected to pass) |
| DI-X-WORKING | 13-accepting | the working word | no-op | not a Button → app | OK (fixed on main: QA-109, #288; expected to pass) |
| DI-X-TAPAGAIN | 12-accept-tap-again | "Tap again" caption, then the keys | as LA-12 | same | OK |

### 4b. Compact and minimal

| ID | Stage | Target | Expected outcome | Today | Flag |
|---|---|---|---|---|---|
| DI-C-TAP | ALL stages | Compact leading or trailing (mark, clock or place), minimal | **EXCEPTION (F-105 Q2, iOS-imposed):** opens app at the ChargePoint details sheet. The harness asserts the landing (`screen.cp-details`). | widgetURL(cpDetailsLink) | EXCEPTION (assert landing) |
| DI-C-LONGPRESS | ALL stages | long-press | expands the island (a system gesture); no app | system | OK |

## 5. ChargePoint surfaces not shipped on main

| ID | Surface | Target | Expected outcome | Today | Flag |
|---|---|---|---|---|---|
| CPS-ALL | ChargePoint **small** home widget (Train 3; `mock/small-cp-home` only) | every key, ↻ and blank | the same vocabulary as §1 | not in `WidgetPreviewKind.chargepoint.supportedFamilies` (`[.medium]`) | N/A. The guard fails the build the day the family appears without rows. |
| CPL-RECT / -CIRC / -INLINE | ChargePoint **Lock Screen accessories** (F-97: "follow once QA-52 is done"; a new HearthLockWidgets extension, F-74) | whole accessory | **EXCEPTION (F-105 Q4, iOS-imposed):** a tap opens app at the ChargePoint details sheet. The harness asserts the landing once these ship. | not shipped | EXCEPTION (not shipped) |

## 6. The other Home Screen widgets

**Scope.** F-103's text names the ChargePoint widget and Live Activity, but the gate brief applies it
to every widget. These rows use the broad reading. A row marked `MISMATCH*` is a mismatch under that
reading. Q12 asks the owner to confirm it.

**Blank-area behaviour today:**
- Car and Thermostat have a whole-widget `widgetURL`, so blank taps open their readings sheet.
- Alarm, Batteries, Activity, Lights, Quick and Favourites have none, so iOS opens Hearth **at its
  last screen**: whatever sheet was open, or Home on a cold launch (`HearthApp.swift`, no state restoration).

**Families** (`WidgetPreviewCatalog.swift:78`):
- Activity, Lights and Favourites: medium and large.
- Thermostat: medium, small, and on the Lock Screen rectangular and circular.
- All others: medium.

Every row below applies to every family the widget has.

### 6a. Targets every non-ChargePoint widget shares

| ID | Widget | Target | Expected outcome | Today | Flag |
|---|---|---|---|---|---|
| W-ALL-REFRESH | Car, Alarm, Thermostat (medium), Batteries, Activity, Lights, Quick, Favourites | ↻ | acts in place: `WidgetRefreshIntent(kind)`, a reload with no service call | `BeaconFreshness.swift:59` | OK |
| W-ALL-STAMP | every widget with a "Checked …" stamp (`BeaconFreshness`) | the stamp | no-op: a stamp is text, never a control; its waiting look (`.invalidatableContent`, ChargePoint only since #284) must not take or lose the tap | text, no catcher, so it falls through to the widget URL (non-ChargePoint widgets) | MISMATCH (QA-94) |
| W-THERMO-REFRESH-NOORIGIN | Thermostat medium with `evidence.origin == nil` | ↻ (drawn) | acts in place (re-read) | not a control, so it falls through to widgetURL → readings | MISMATCH (QA-94) |
| W-ALL-BLANK | Alarm, Batteries, Activity, Lights, Quick, Favourites | every blank point, header title, rail, row text | no-op | iOS opens Hearth at its last screen | MISMATCH (QA-94) |
| W-ALL-EDGE | every widget | Every point 3 pt outside a key, tile or ↻, toward neighbouring text | no-op (F-109b) | not measured live yet | NEW (measured by the harness) |
| W-CAR-BLANK | Car | rail, photo, charge bar, header, "Open · Details" | no-op (F-105 Q13). Readings are reached through the new "Readings ›" title link, W-CAR-TITLE. | widgetURL → Car readings | MISMATCH (QA-94) |
| W-THERMO-BLANK | Thermostat medium and small | rail, header, setpoint text, "Off / Choose a mode" well | no-op (F-105 Q13). Readings are reached through W-THERMO-TITLE. | widgetURL → Thermostat readings | MISMATCH (QA-94) |
| W-ALL-PLACEHOLDER | every widget's placeholder or skeleton | anywhere | no-op | no widgetURL (Car and Thermostat are `.inert`), so it opens Hearth at its last screen. Alarm ↻ is live even here (no `interactionsEnabled` gate). | MISMATCH (QA-94) |
| W-ALL-WORKING | every widget, an in-progress or held label ("Working…", "Locking…", "Opening… N s" with no Stop, "Still locking", a dimmed key) | that label | no-op (busy) | label only, so it falls through: Alarm → app last screen; compact Thermostat → readings | MISMATCH (QA-94) |
| W-ALL-DISABLED | Thermostat −/+ at its limit or stale; Lights pager ▲/▼ at the first or last page | the dimmed label (`UsableKey`, no Button) over the catcher | no-op | a `.disabled` Button(intent:) opened Hearth: 4 of 4 taps at a limit (2026-12-22); stale and the pager not measured | expected no-op since QA-223 |
| W-ALL-TAPTO | Car, Alarm, Thermostat "Tap to connect" / "Tap to choose" rails; Quick's "Tap to run" rail; compact Thermostat's "Tap to connect" message card | the rail words that promise a tap | no-op (F-104: whole-card taps never open setup), and the words must not promise a tap; the compact Thermostat gets a real setup key | Car and Thermostat → readings (wrong screen); Alarm → app last screen; compact Thermostat has no setup key at all | MISMATCH (QA-95) |
| W-ALL-SETUP | every widget: Connect / Sign in / Choose … / Open Settings (`BeaconPanelPrompt.swift:38`, the recovery keys) | the key | Sign in → opens app at **SignInView** (the label's effect); Connect → the HA page; Choose… / Open Settings → the widget's page (the Car "Open Settings" is an explicit labelled key and may open Settings, Android ruling) | `HaSetupIntent` (`openAppWhenRun`) → HA page or widget page. **Sign in lands on the HA page, not the sign-in sheet** (`HearthApp.swift:277`). | MISMATCH for Sign in (QA-96); OK for the rest |
| W-ALL-MORE | Favourites, Quick "+N more" | the key | no-op: "+N more" becomes text (F-104a) | `HaSetupIntent` → widget page | MISMATCH (QA-94) |

### 6b. Widget-specific controls

| ID | Widget · state | Target | Expected outcome | Today | Flag |
|---|---|---|---|---|---|
| W-CAR-TESLA | Car · normal, stale, warnings | Open Tesla | opens the Tesla app (explicit, like ChargePoint's Open app) | `Link("tesla://")`, by way of Hearth | OK |
| W-CAR-XXXL | Car · text ≥ xxxLarge | Readings / Details key | opens app at Car readings (an explicit key) | `Link(carReadingsURL)` | OK |
| W-CAR-XXXL-REFRESH | Car · text ≥ xxxLarge | (no ↻, no Open Tesla, no setup key in this layout) | ↻, Open Tesla and the setup key all survive the largest text sizes (F-105 Q15) | layout gap | MISMATCH (QA-97) |
| W-CAR-TITLE | Car · normal | "Readings ›" title link (new, F-104a) | opens app at Car readings | not built (whole-card widgetURL today) | MISMATCH (QA-94) |
| W-CAR-SETTINGS | Car · needs settings | Open Settings | opens app at the Car widget page (an explicit labelled key; Android ruling) | `HaSetupIntent` | OK |
| W-ALARM-ARM | Alarm · disarmed | Arm home / Arm away | acts in place: sends `alarm_arm_home` / `alarm_arm_away` (to the stub HA) | `AlarmControlIntent` | OK |
| W-ALARM-DISARM | Alarm · armed, triggered or pending | Disarm | acts in place: sends `alarm_disarm`. Device auth only when the phone is locked. Never the app. | `AlarmGatedIntent` (`.requiresAuthentication`) | OK |
| W-ALARM-RETRY | Alarm · "Didn't arm · Try again" | Try again | acts in place: re-sends the same mode once | same intent | OK |
| W-ALARM-DOOR | Alarm · Didn't arm, every open door was open before the Arm | the line under it: the open door ("Main open") or their number ("2 doors open") | nothing: a tap on the line does nothing, "Try again" sends the Arm once. If any open door opened after the Arm, or any door couldn't be read, there is no such line | `AlarmSnapshot.railDetailSpoken`, `openDoorsSince` | NEW (coordinator, 2026-12-23; not yet seen by the owner) |
| W-ALARM-CHECK | Alarm · unknown, not sent, unreachable | Check again | acts in place: re-read only | `WidgetRefreshIntent` | OK |
| W-ALARM-SAFETY-ARM | Alarm · disarmed, Safety alerts on, the panel never confirms | Arm home, tapped once | acts in place: sends `alarm_arm_home` exactly twice. The second comes from Hearth itself, 20 to 100 s after the first, and never a third. Then the card offers "Try again: Arm home". Watched until 100 s after the tap: Hearth looks ten times, 2 s apart, before it sends again; it may send until 90 s after the tap, and a request gives up after 10 s. The notification "Home alarm won't arm (Home)" is written down when it's seen, not yet judged; "Couldn't confirm the alarm armed" instead of it fails | `AlarmControlIntent`, then `runArmSafetyRetry` (#333) | NEW (coordinator, 2026-12-23; not yet seen by the owner) |
| W-ALARM-SAFETY-DISARM | Alarm · armed, Safety alerts on, the panel never confirms | Disarm, tapped once | acts in place: sends `alarm_disarm` exactly once; a Disarm is never sent again by itself. Then the card offers "Try again: Disarm". Watched until 100 s after the tap, as long as an Arm could still be sent again (W-ALARM-SAFETY-ARM) | `AlarmGatedIntent`; #333 sends only an Arm again | NEW (coordinator, 2026-12-23; not yet seen by the owner) |
| W-ALARM-NODOOR | Alarm · no door chosen | "No door selected" well | opens app at the Alarm widget page (setup) | `HaSetupIntent` | OK |
| W-LOCK-LOCK | Alarm door · unlocked | Lock | acts in place: `lock.lock` | `AlarmControlIntent("lock")` | OK |
| W-LOCK-UNLOCK | Alarm door · locked | Unlock | acts in place: `lock.unlock`, with device auth if locked | `AlarmGatedIntent` | OK |
| W-LOCK-CHECK | door · held, no answer | Check again | acts in place: re-read only, never re-sends | `LockCheckAgainIntent` | OK |
| W-LOCK-RETRY | door · held, failed | Try again | acts in place: re-sends once (Unlock with the jammed-retry flag) | intents | OK |
| W-GARAGE-OPEN | Garage · closed | Open | acts in place: `cover.open_cover`, with device auth | `DoorActionIntent` | OK |
| W-GARAGE-STOP | Garage · moving, has Stop | Stop | acts in place: `cover.stop_cover` | same | OK |
| W-GARAGE-DOUBLETAP | Garage · Open or Close tapped twice (0.3 to 0.5 s), or its Stop key tapped the moment it's drawn | the second tap | no-op: one `open_cover` or `close_cover`, never `stop_cover`. A Stop from 1 s after its key is drawn is a real one | the second tap could send Stop | MISMATCH (QA-252) |
| W-GARAGE-OLDCARD | Garage · Close tapped twice (0.4 s) on a card drawn before the garage shut | both taps | no-op: nothing sent; the row then says Shut with an Open key. That Open, tapped 1.5 s after it's drawn, sends one `open_cover` | the second tap could send Open | MISMATCH (QA-269) |
| W-ALARM-NEWKEY | Alarm card, panel, front door and garage · a key drawn in place of one that did something else (Check again tapped twice, home out of reach and back; a Lock or Close the house has done by now) | a tap in the new key's first second | no-op: it takes no tap for the first 1 s after it is drawn in place of a key that did something else. After that one tap sends its one command. Disarm and Stop are held back only by a tap in the same place less than 1 s before, or Disarm by the card's own Arm; while the alarm is going off Disarm always goes through | the second tap could send Disarm, Unlock or Open | MISMATCH (QA-273) |
| W-ALARM-DISARM-BACK | Alarm card, panel · a Disarm got no answer, and Check again has read the alarm since | Disarm, Check again, Arm home | Check again only reads. Still on: Disarm is back, and one tap on it sends one Disarm, also while the alarm is going off. Off: the Arm keys. Read failed: Check again stays. If the home reads off by the time Disarm is tapped, nothing is sent | before QA-500 the key stayed Check again although the alarm was on | OK |
| W-GARAGE-CLOSE | Garage · open | Close | acts in place: `cover.close_cover`, no auth (owner ruling) | `DoorCloseIntent` | OK |
| W-GARAGE-CHECK | Garage · held ("No answer…" / "wasn't sent · Check again") | Check again | acts in place: re-read only | `DoorCheckAgainIntent` | OK |
| W-ALARM-TITLE | Alarm | "Readings ›" title link, where a details page exists (F-104a) | opens app at the alarm's details | not built; Alarm has no details page today | GAP (needs a page first) |
| W-DOORS-RUN | (Android Doors routine Run / ×) | — | acts in place or via a confirm step; × dismisses (Android ruling) | no iOS Doors widget | N/A on iOS |
| W-THERMO-STEP | Thermostat medium and small · normal | − / + | acts in place: `climate.set_temperature`, coalesced after 0.8 s; "→ 71°" pending | `ClimateSetpointIntent` | OK |
| W-THERMO-SECOND | Thermostat medium · a change is running | − / + tapped again | no-op: while a change runs, the key isn't greyed; a second tap is refused by the app and sends nothing (coordinator's ruling 2026-12-22, not the owner's; the missing feedback is QA-231) | `ClimateSetpointIntent`; the store refuses a second operation | OK |
| W-THERMO-PICK | Thermostat medium · normal | Mode / Fan | opens in-widget step (the chip row turns into choices) | `ClimateInlinePickerIntent` | OK |
| W-THERMO-CHOICE | Thermostat medium · choices open | each option | acts in place: `set_hvac_mode` / `set_fan_mode` | `ClimateInlineChoiceIntent` | OK |
| W-THERMO-NEWCHOICE | Thermostat medium · Mode or Fan tapped twice, the row just open | a choice in the row's first second | no-op: nothing is sent and the row stays open. After that second a choice sends its one command (W-THERMO-CHOICE) | the second tap could send a choice | MISMATCH (QA-253) |
| W-THERMO-RESUME | Thermostat medium | Resume | acts in place: `button.press` on the resume button | `ClimateSetpointIntent("resume")` | OK |
| W-THERMO-MODEKEY | Thermostat small | Heat / Cool / Off | acts in place: `set_hvac_mode` | `ClimateModeIntent` | OK |
| W-THERMO-LITKEY | Thermostat small · the lit (current) mode key | that key | no-op | not a button → readings | MISMATCH (QA-94) |
| W-THERMO-XXXL | Thermostat medium · text ≥ xxxLarge | Open key / chevron | opens app at Thermostat readings (explicit) | `Link` | OK |
| W-THERMO-TITLE | Thermostat medium and small | "Readings ›" title link (new, F-104a) | opens app at Thermostat readings | not built (whole-card widgetURL today) | MISMATCH (QA-94) |
| W-THERMO-FAILED | Thermostat · "Update failed · Try again" (ClimateOperation.swift:64) | the words "Try again" | if it's a key: re-sends once (F-62); as text: no-op. Android's "Check" key reads in place; iOS has no Check key. | rail text → readings | MISMATCH (QA-94) |
| W-LIGHTS-TILE | Lights · normal | a light tile | acts in place: explicit `light.turn_on` / `turn_off` (F-65) | `LightToggleIntent` | OK |
| W-LIGHTS-TILE-PENDING | Lights · "Turning on…" | the same tile | no-op: a tap while pending is ignored (F-105 Q16) | **sends the same direction again** | MISMATCH (QA-98) |
| W-LIGHTS-UNAVAIL | Lights · unreachable | an "Unavailable" tile | no-op | label → app last screen | MISMATCH (QA-94) |
| W-LIGHTS-PAGE | Lights · several pages | ▲ / ▼ | acts in place: page change (no HA call) | `LightsPageIntent` | OK |
| W-LIGHTS-TITLE | Lights | "Lights ›" title | opens app at All Lights (an explicit labelled "›" link, F-104a) | `Link(hearth://lights)` | OK |
| W-FAV-TILE | Favourites · normal | a tile | acts in place: `<domain>.turn_on` / `turn_off` | `FavToggleIntent` | OK |
| W-QUICK-TILE | Quick · normal | a tile | acts in place: `script.turn_on`; F-61 "Didn't run" / "Not confirmed" | `QuickRunIntent` | OK |
| W-TILE-RUNNING | Quick / Favourites · "Running…", "Turning on…" | the same tile, or a double tap | no-op: ONE call for two taps, even when the first already ended, and for one script on both widgets; a script's "Running…" stays up at least 3 s, and 3 s after its end is first drawn (QA-270; those 3 s are not proven here for a script that succeeded, only in W-TILE-UNCONFIRMED) | `TileRunRuntime` single-use token (#307) | OK |
| W-TILE-NOTRUN | Quick / Favourites · "Didn't run · Try again" / "Not sent · Try again" (F-64, F-65) | the tile | acts in place: sends exactly one, the same direction as the failed tap; a switch that already reads as asked is drawn plain | `TileRunRuntime` (#307) | OK |
| W-TILE-UNCONFIRMED | Quick / Favourites · "Not confirmed" (script) / "No answer · Check again" (switch) | the tile | script: 3 s after it is first drawn a tap runs it once, before that nothing (QA-270); switch: re-read only, sends nothing | `TileRunRuntime` (#307) | OK |
| W-TILE-MOVED | Quick / Favourites · a tile that moved, grew or came back, its first 3 s | that tile, its middle and edges | no-op: nothing is sent, by it or by a tile beside, above or below it; after the 3 s the same tap runs it. Tapped on Favourites, medium and large; Quick draws its tiles with the same view | a catcher of the widget takes the tap: the tile's own (#304) or the card's, which the case can't tell apart | OK |
| W-TILE-UNAVAIL | Favourites, Quick · unreachable | an "Unavailable" tile | no-op | label → app last screen | MISMATCH (QA-94) |
| W-ACTIVITY-ROWS | Activity · normal | rows, rail, "+N more" | no-op (read-only widget) | app last screen | MISMATCH (QA-94) |
| W-BATTERY-ROWS | Batteries · normal | rows, rail | no-op | app last screen | MISMATCH (QA-94) |

### 6c. Thermostat on the Lock Screen (the only accessories shipped)

| ID | Accessory | Target | Expected outcome | Today | Flag |
|---|---|---|---|---|---|
| W-THERMO-LOCKRECT | accessoryRectangular | anywhere | **EXCEPTION (F-105 Q4, iOS-imposed):** opens app at Thermostat readings. The harness asserts the landing (`screen.thermostat-readings`). | `widgetURL` HearthWidgetBundle.swift:613 | EXCEPTION (assert landing) |
| W-THERMO-LOCKCIRC | accessoryCircular | anywhere | **EXCEPTION (F-105 Q4):** opens app at Thermostat readings, landing asserted | the same | EXCEPTION (assert landing) |

### 6d. DEBUG-only widgets (not in Release)

| ID | Widget | Target | Expected outcome | Today | Flag |
|---|---|---|---|---|---|
| W-DBG-READABLE | ReadableConceptWidget | anywhere | no-op | `allowsHitTesting(false)` → app last screen | N/A (DEBUG). Excluded from the gate. |
| W-DBG-CARPROBE | CarReadingsRouteProbeWidget A/B | the same as Car | as the Car rows (its ↻ reloads the **Car** kind, not its own) | — | N/A (DEBUG) |

### 6e. Beside a key (QA-177)

A tap beside a key that sends must never send that key's command. On main a tap on the small
Thermostat's "68°", about 7 pt above the "+" key, raised the temperature. iOS seems to enlarge a widget
button's touch area when nothing else takes the tap; Apple's documentation doesn't say so. #290 puts a
control under every card. A reading is tapped at its point closest to the key, not at its centre.
Rulings: the coordinator, 2026-12-22, on QA-177 and F-109b. Full matrix only: no scoped gate names these rows.

| ID | Widget · state | Target | Expected outcome | Today | Flag |
|---|---|---|---|---|---|
| W-NEAR-LOCK | Alarm · locked and unlocked, with and without a garage | the front door's name and status, at the point closest to Unlock / Lock | no-op | the key's enlarged touch area may take it; else iOS opens Hearth | NEW (QA-177; passes with #290) |
| W-NEAR-GARAGE | Alarm · garage closed, open and moving | the garage's name and status, at the point closest to Open / Close / Stop | no-op | the same | NEW (QA-177; passes with #290) |
| W-NEAR-ARM | Alarm · disarmed and armed | the lowest door text, at the point closest to Arm home / Arm away / Disarm | no-op | the same | NEW (QA-177; passes with #290) |
| W-NEAR-BUSY | Thermostat small | the lit mode key (inert), at its edge closest to the next mode key | no-op | the same; else widgetURL → readings | NEW (QA-177; passes with #290) |
| W-NEAR-THERMO-S | Thermostat small | the room readings ("68°", "Bedroom", "Hallway"), at the point closest to − / + | opens app at Thermostat readings (F-105 Q13) and sends no climate command | "68°" sent `climate.set_temperature` (run 2089f73f) | NEW (QA-177; passes with #290) |
| W-NEAR-THERMO-SET | Thermostat small and medium | the setpoint's label and value, at the point closest to −, + and Mode / Fan / Resume | no-op | the key's enlarged touch area may take it; else widgetURL → readings | NEW (QA-177; passes with #290) |
| W-NEAR-TILE | Favourites, Quick · one tile unavailable | the "Unavailable" tile, at the point closest to each live tile | no-op | the same; else iOS opens Hearth | NEW (QA-177; passes with #290) |
| W-NEAR-STAMP | every widget and size with a "Checked" stamp, at rest and while its own reload waits | "Checked" and its time, at the point closest to each key or tile within 20 pt; while the reload waits, the middle of the time's lower edge | no-op | on the medium Lights a tap on the time, 11.8 pt above "Porch", sent `light.turn_off` 3 of 3; 4, 8 and 12 pt above too, 16 and 20 pt opened Hearth (probe on b5de2d82, 2026-12-22) | NEW (QA-177; passes with #290) |
| W-NEAR-TEXT | every widget and size | every other text (title, rail, row, notice) at the point closest to each key or tile within 20 pt | no-op | the same reach | NEW (QA-177; passes with #290) |
| W-NEAR-WORKING | Alarm · "Locking…" or "Working…" beside a live garage key | the inert label, at the point closest to the live key | no-op (busy): only the first command was ever sent | the live key's enlarged touch area may take it | NEW (QA-177; passes with #290) |
| W-NEAR-MOVING | Alarm · while Hearth's own garage or front door command runs, disarmed and armed | the garage row's bottom edge, the place under each door's words where its running seconds were, the word "Locking…" or "Unlocking…" and the place before it where its ring was, and the word "Opening…" or "Closing…" of a garage that can't stop, about every 3 to 8 pt | no-op: only the first command is ever sent, no app opens | while a bar and seconds moved there, a tap on them armed the home (2026-12-23); bar, seconds and that ring are gone | NEW (QA-177; passes with #290) |
| W-NEAR-SWEEP | every widget and size · each key and tile that sends | points outside the key, on each side that is free card: 7 pt in every run; 2, 7, 11 and 15 pt in the proof (2 pt is the middle of the 4 pt between two safety keys) | no-op | not measured | NEW (QA-177; measured by the harness) |
| W-NEAR-EDGE | every widget and size · each key and tile that sends | points 2 pt inside the key's edges | acts in place: the key's own command, once (F-109b: a key never works in less than it draws) | not measured | NEW (QA-177; measured by the harness) |

## 7. Deep links: where an allowed app-open must land

Every "opens app at <screen>" row above is only correct if the link lands where it says. These rows
check the landing, by firing the URL with `XCUIDevice.shared.system.open(url)` and through the real key.

| ID | URL / trigger | Expected landing | Today (`HearthApp.swift` onOpenURL :212) | Flag |
|---|---|---|---|---|
| DL-CPOPEN | `chargepoint://` (Open app) | the ChargePoint app opens **directly**; a Hearth hop only if iOS forces it (F-105 Q1); App Store if it isn't installed | Hearth comes forward first and hands it on (`openFirst([url, App Store])`, :214). There's a visible hop through Hearth. | probe P7 → MISMATCH if the hop is avoidable |
| DL-TESLA | `tesla://` (Open Tesla) | the Tesla app opens directly (F-105 Q1) | the same hop through Hearth | probe P7 |
| DL-DETAILS | `hearth://chargepoint-details` | the ChargePoint details sheet | :230, `CpDetailsSheet`. With no cached view, even in brain mode, it says "ChargePoint isn't set up on this iPhone yet." | MISMATCH (QA-101) |
| DL-EXCLUDED | `hearth://chargepoint-excluded` | Settings › ChargePoint › Excluded chargers | brain mode: it pushes only if bound with the list loaded; phone mode: the route is ignored and the plain page shows | MISMATCH (QA-101) |
| DL-BRAIN | `hearth://brain-page` | HA `/dashboard/brain` (Safari); with no Home Assistant address, Settings › Home Assistant, or the first-screen sign-in stays (#298) | :243 opens it from the stored config. With no config, **nothing happened** (Hearth came forward with no feedback) until #298. | MISMATCH (QA-101) |
| DL-HOME | `hearth://home` (Open Hearth, the HA sign-in and not-linked cards) | Home Assistant connected (not linked): Settings › ChargePoint. Refused the saved sign-in: the sign-in sheet. None saved: Settings › Home Assistant. On the first-screen sign-in: stays (#298) | matched nothing until #298; Hearth came forward on its last screen | MISMATCH (QA-101) |
| DL-LIGHTS | `hearth://lights` | All Lights | :224 | OK |
| DL-THERMO | `hearth://thermostat-readings/<id>` and `/unavailable` | Thermostat readings | :247. The unavailable text says "Open Hearth's **Live tab**", a tab that no longer exists (`Shared/ThermostatNavigation.swift:53`). | MISMATCH (QA-102) |
| DL-CAR | `hearth://car-readings/<id>` and `/unavailable` | Car readings | :251 | OK |
| DL-HASETUP | `HaSetupIntent` (widget setup keys) | Sign in → the sign-in sheet; Connect → the HA page; Choose / Open Settings → the widget page, scrolled to Uses | `.signIn` → the HA page (:277) | MISMATCH (QA-96) |
| DL-CPSETUP | `CpSetupIntent` (phone-mode Sign in / Choose location) | the ChargePoint sign-in / location | :193, the ChargePoint page with a route (phone mode only) | OK |
| DL-CONFIRM | `hearth://chargepoint/<kind>?origin=…` (legacy, no widget emits it now) | the confirm sheet. A choice sends; a refused or failed send **says why** in an alert; done says nothing, the card shows it (#298) | `CpConfirmSheet`. The send result was thrown away until #298, so there was no feedback. | MISMATCH (QA-101, legacy) |

## 8. The app's main screens and sheets

These rows cover the app's own taps, written from the user's intent. In-app taps are XCUITest-native. Real
devices are never actuated: the stub HA and stub brain answer every call.

| ID | Screen · state | Target | Expected outcome | Today | Flag |
|---|---|---|---|---|---|
| APP-SIGNIN-GO | SignInView (HA not ready) | Sign in / a discovered server | HA web sign-in (`ASWebAuthenticationSession`); on success Home, plus device picks if a slot is open | as expected | OK (the web auth itself can't be automated: substitute in plan §6) |
| APP-HOME-PULL | Home | pull to refresh | brain plug refresh + reload | as expected | OK |
| APP-HOME-BANNER | Home · HA needs sign-in | SignInBanner | the HA sign-in | → the HA page (one tap short) | MISMATCH (QA-96) |
| APP-HOME-GETSTARTED | Home · first run | Get-started: the current step's key ("Connect", "Choose", "How"), at the right end of its row | only the current step's key acts by touch; VoiceOver reads the row as one button that does the same (F-104, #297; wording by the coordinator, 2026-12-22). It opens the HA page / device picks / the how-to | every step had a key until #297 | MISMATCH (QA-103) |
| APP-HOME-GETSTARTED-ROW | Home · first run | Get-started: the current step's row, away from its key | no-op: nothing is sent and no page opens (F-104, #297; the coordinator, 2026-12-22) | as expected (the practice run of 2026-12-22) | NEW (coordinator, 2026-12-22) |
| APP-HOME-ADD | Home | "+" and the strip's Add tile | AddWidgetGallery | as expected | OK |
| APP-HOME-STRIP | Home | a strip tile | that widget's page | as expected | OK |
| APP-HOME-STRIP-LIGHTS | Home · Your widgets | the Lights tile, after a sideways scroll when it's off the screen | the Lights widget's own page; nothing is sent to Home Assistant | as expected | OK |
| APP-HOME-STRIP-ACTIVITY | Home · Your widgets | the Activity tile, after a sideways scroll when it's off the screen | the Activity widget's own page; nothing is sent to Home Assistant | as expected | OK |
| APP-HOME-STRIP-CAR | Home · Your widgets | the Car tile, after a sideways scroll when it's off the screen | the Car widget's own page; nothing is sent to Home Assistant | as expected | OK |
| APP-HOME-STRIP-THERMOSTAT | Home · Your widgets | the Thermostat tile, after a sideways scroll when it's off the screen | the Thermostat widget's own page; nothing is sent to Home Assistant | as expected | OK |
| APP-HOME-STRIP-QUICK | Home · Your widgets | the Quick actions tile, after a sideways scroll when it's off the screen | the Quick actions widget's own page; nothing is sent to Home Assistant | as expected | OK |
| APP-HOME-STRIP-FAVOURITES | Home · Your widgets | the Favourites tile, after a sideways scroll when it's off the screen | the Favourites widget's own page; nothing is sent to Home Assistant | as expected | OK |
| APP-HOME-STRIP-BATTERIES | Home · Your widgets | the Batteries tile, after a sideways scroll when it's off the screen | the Batteries widget's own page; nothing is sent to Home Assistant | as expected | OK |
| APP-HOME-STRIP-CHARGEPOINT | Home · Your widgets | the ChargePoint tile, after a sideways scroll when it's off the screen | the ChargePoint widget's own page; nothing is sent to Home Assistant | as expected | OK |
| APP-HOME-STRIP-ADD | Home · Your widgets | the Add tile at the row's end | "Add a widget"; nothing is sent to Home Assistant | as expected | OK |
| APP-SHEETS | every sheet Hearth presents (`HearthSheet`, wrapped in one Group with its `screen.<kind>` identifier by #286) | open each once | it lands on that sheet: its identifier and its own title drawn | as expected | OK |
| APP-HOME-CONN | Home · Connections | HA row / ChargePoint row | the HA page / the ChargePoint page | as expected | OK |
| APP-HOME-EVERYDAY | Home · Every day | Goodnight, Routines, Leave-by, Travel days, Safety alerts | inert (dimmed rows do nothing) until HA is set up (F-105 Q17) | dimmed but tappable | MISMATCH (QA-99) |
| APP-HOME-LOOK | Home · Look | Card style | CardStylePage | as expected | OK |
| APP-HOME-UPDATE | Home footer (TestFlight build) | Check for updates | the TestFlight link | as expected | OK |
| APP-HOME-TOAST | any toast | OK | dismisses it | as expected | OK |
| APP-HA-* | HomeAssistantPage | Web address, sign-in row, Sign out (asks first), hero key (Check connection / Sign in again / Connect / Try again) | each does what its words say; Sign out asks first | as expected | OK |
| APP-CP-HELP | ChargePointPage | ? help | CpHelpSheet (Copy diagnostics, Share) | as expected | OK |
| APP-CP-BRAINPAGE | ChargePointPage · brain mode | Hearth Brain page | Safari at HA /dashboard/brain | as expected | OK |
| APP-CP-OPENCP | ChargePointPage · brain unreachable | Open ChargePoint app | the ChargePoint app | as expected | OK |
| APP-CP-PHONE-* | ChargePointPage · phone mode | Sign in, Sign in again, Place, Account (sign out), Auto switch, Commute, Alerts, Accept offers, Faster offers, Shortcut guide, the plug-holds-snooze switch, Open Settings (Live Activities off) | each opens its sheet or performs it (the Auto switch sends `auto…` to the stub) | as expected; **CpSignInView refuses in Debug and on the Simulator** | OK (sign-in web flow: substitute) |
| APP-CPB-* | CpBrainAccountSection · unbound / bound / failed / paused | Set up, Pick, Sign-in, Place, Avoid shared, Excluded chargers (per-charger switches), Watch-only (turning off asks first), Auto switch, Accept offers, Alerts, Retry | each opens its sheet or sends its brain call to the stub | as expected | OK |
| APP-CPDETAILS | CpDetailsSheet | ChargePoint settings | the ChargePoint page | as expected | OK |
| APP-WIDGETPAGE-* | WidgetPage (each kind) | rename, Add / Remove, every Uses row → its picker, hidden lights, the ChargePoint rows, Disarm & unlock switch (biometric), Goodnight key, Card style | each opens its picker or sheet | as expected | OK |
| APP-WIDGETPAGE-SAFETY | WidgetPage (Home alarm) · Safety | the "Disarm & unlock" switch itself | it moves, and what it shows is what is saved: the page left and opened again shows the same (the coordinator, 2026-12-22, on QA-340) | read in the code: no Disarm or Unlock on iPhone reads this setting; and the switch moves by itself, only the row around it saves | MISMATCH (QA-340): the setting has no effect |
| APP-WIDGETPAGE-SAFETY-WORDS | WidgetPage (Home alarm) · Safety | the words of the "Disarm & unlock" row | what the switch shows is what is saved, whether or not the words act (the coordinator, 2026-12-22, on QA-340) | read in the code: as expected | NEW (QA-340) |
| APP-SWITCH-SAFETYALERTS | SafetyAlertsPage | the "Safety alerts" switch, on and off again | it moves, and the page left and opened again shows the same; nothing is sent (the coordinator, 2026-12-22) | read in the code: as expected | NEW (coordinator, not owner-approved) |
| APP-SWITCH-GOODNIGHT | GoodnightPage | the "Goodnight key" switch, both ways | it moves, and the page left and opened again shows the same; nothing is sent (the coordinator, 2026-12-22) | read in the code: as expected | NEW (coordinator, not owner-approved) |
| APP-SWITCH-CP-AUTO | CpBrainAccountSection · linked, in line | the "Auto-waitlist" switch, off and on | sends `autoOff` / `autoOn` once and nothing else; the page opened again shows what the brain then says (the coordinator, 2026-12-22) | read in the code: as expected | NEW (coordinator, not owner-approved) |
| APP-SWITCH-LEAVEBY | LeaveByPage | the "Leave-by" switch, the calendar allowed; then off | asks for the calendar, goes on, and stays on when opened again; nothing is sent (the coordinator, 2026-12-22) | read in the code: as expected | NEW (coordinator, not owner-approved) |
| APP-SWITCH-LEAVEBY-REFUSED | LeaveByPage | the "Leave-by" switch, the calendar refused | stays off, also when opened again, and says "Needs calendar access"; nothing is sent (the coordinator, 2026-12-22) | read in the code: as expected | NEW (coordinator, not owner-approved) |
| APP-SWITCH-CP-ALERTS | CpBrainAlertsPage · linked | each of the five alerts' switches | saves that one alert in the brain, once and with the right value; the page opened again shows it (the coordinator, 2026-12-22) | read in the code: as expected | NEW (coordinator, not owner-approved) |
| APP-SWITCH-CP-AVOIDSHARED | CpBrainAccountSection · linked | the "Avoid shared chargers" switch | saves it in the brain, once and with the right value; the page opened again shows it (the coordinator, 2026-12-22) | read in the code: as expected | NEW (coordinator, not owner-approved) |
| APP-SWITCH-COMMUTE | MorningCommutePage | the "Auto-join on my commute" switch, both ways | it moves, and the page left and opened again shows the same; nothing is sent (the coordinator, 2026-12-22) | read in the code: as expected | NEW (coordinator, not owner-approved) |
| APP-SWITCH-COMMUTE-CHECK | MorningCommutePage · Hearth Brain runs ChargePoint | the "Check before I leave" switch | off limits: the tap moves and sends nothing (the coordinator, 2026-12-22) | read in the code: as expected | NEW (coordinator, not owner-approved) |
| APP-SWITCH-COMMUTE-DAY | CommuteDaysPage | the "Friday" switch, off and on again (one day stands for the seven) | it moves, and the page left and opened again shows the same; nothing is sent (the coordinator, 2026-12-22) | read in the code: as expected | NEW (coordinator, not owner-approved) |
| APP-SWITCH-COMMUTE-DAYS | CommuteDaysPage | the switches of the six other days, off and on | each moves, and the page left and opened again shows the same; nothing is sent (the coordinator, 2026-12-22) | read in the code: as expected | NEW (coordinator, not owner-approved) |
| APP-SWITCH-COMMUTE-LASTDAY | CommuteDaysPage · only Friday left | the switch of the last day left on | stays on, also when opened again: at least one morning; nothing is sent (the coordinator, 2026-12-22) | read in the code: as expected | NEW (coordinator, not owner-approved) |
| APP-SWITCH-ROUTINES | RoutinesPage · nothing learned yet | the "Learn my routines" switch, both ways | it moves, and the page left and opened again shows the same; nothing is sent (the coordinator, 2026-12-22) | read in the code: as expected | NEW (coordinator, not owner-approved) |
| APP-SWITCH-ROUTINES-CANCEL | RoutinesPage · one routine learned | the "Learn my routines" switch, then Cancel | asks "Forget 1 routine?" with the switch still on; Cancel keeps it on, and the page opened again still shows what was learned; nothing is sent (the coordinator, 2026-12-22) | read in the code: as expected | NEW (coordinator, not owner-approved) |
| APP-SWITCH-ROUTINES-FORGET | RoutinesPage · one routine learned | the "Learn my routines" switch, then "Turn off" | asks "Forget 1 routine?" with the switch still on; "Turn off" turns it off, also when opened again; turned on again it says "Learning...", so what was learned is gone; nothing is sent (the coordinator, 2026-12-22) | read in the code: as expected | NEW (coordinator, not owner-approved) |
| APP-SWITCH-SMALLPRINT | CardStylePage · all cards | the "Show “Checked” time" switch, both ways | it moves, and the page left and opened again shows the same; nothing is sent (the coordinator, 2026-12-22) | read in the code: as expected | NEW (coordinator, not owner-approved) |
| APP-SWITCH-TRAVEL | TravelDaysPage | the "Travel days" switch, the calendar allowed; then off | asks for the calendar, goes on, and stays on when opened again; nothing is sent (the coordinator, 2026-12-22) | read in the code: as expected | NEW (coordinator, not owner-approved) |
| APP-SWITCH-TRAVEL-REFUSED | TravelDaysPage | the "Travel days" switch, the calendar refused | stays off, also when opened again, and says "Needs calendar access"; nothing is sent (the coordinator, 2026-12-22) | read in the code: as expected | NEW (coordinator, not owner-approved) |
| APP-NOTIFY-ASK-REFUSED | SafetyAlertsPage | the "Safety alerts" switch on a phone never asked about notifications, answered "Don’t Allow" | iOS asks once; the switch goes on and stays on when opened again, and the page says "Notifications are off for Hearth"; nothing is sent (the coordinator, 2026-12-22) | read in the code: as expected | NEW (coordinator, not owner-approved) |
| APP-NOTIFY-REFUSED | SafetyAlertsPage | the same switch off and on again, notifications refused before | nothing is asked again; it stays on when opened again, and the page says "Notifications are off for Hearth"; nothing is sent (the coordinator, 2026-12-22) | read in the code: as expected | NEW (coordinator, not owner-approved) |
| APP-NOTIFY-TURNON | SafetyAlertsPage | the banner's "Turn on", notifications refused | iOS Settings comes to the front; nothing is sent, and nothing in Settings is touched (the coordinator, 2026-12-22) | read in the code: as expected | NEW (coordinator, not owner-approved) |
| APP-GALLERY | AddWidgetGallery | a tile / Connect | the widget page / the HA page | as expected | OK |
| APP-CARDSTYLE | CardStylePage | chips, pickers, switch, swatches | the preview changes and the widgets reload | as expected | OK |
| APP-LIGHTS | AllLightsScreen | All off, per-row switch and brightness, the Hidden section | acts: explicit turn_on / turn_off to the stub HA | as expected | OK |
| APP-HIDDEN | HiddenLightsPage | per-light switch | local visibility only, never a service call | as expected | OK |
| APP-THERMO | ThermostatControlsScreen | Lower / Raise, Mode / Fan picker, Resume, Refresh, Sign in again | act on the stub HA; Sign in again → SignInView, then back to the thermostat | as expected | OK |
| APP-THERMO-SETTINGS | ThermostatControlsScreen | Open Settings | the Thermostat widget page | **dismisses to Home** (:345) | MISMATCH (QA-102) |
| APP-CAR | CarReadingsScreen | Refresh, Open Tesla, Refresh widget, Sign in again, Connect Home Assistant, Widget settings | each as its words; Open Tesla → the Tesla app or a failure alert | as expected | OK |
| APP-EVERYDAY-* | Goodnight, Routines, Leave-by, Travel days, Safety alerts, Morning commute, ChargePoint alerts | switches (with permission asks), pickers, confirms | each as its words | as expected | OK |
| APP-PICKS | DevicePicksSheet | toggles, Use these / Done / Skip / Try again | as its words; the sheet can't be swiped away | as expected | OK |
| APP-TEXT-DISCARD | Rename (one of the seven edit sheets of #295) with the text changed | Cancel | closes, saves nothing and never asks (A10; coordinator ruling 2026-12-22) | as expected | MISMATCH (QA-103) |
| APP-TEXT-DISCARD-ASK | Rename with the text changed | swipe down | asks "Discard changes?" (A10, #295) | dropped it with no prompt until #295 | MISMATCH (QA-121) |
| APP-TEXT-DISCARD-YES | Rename · "Discard changes?" | Discard | closes and saves nothing; the page keeps the saved name | no prompt until #295 | MISMATCH (QA-121) |
| APP-TEXT-DISCARD-KEEP | Rename · "Discard changes?" | Keep editing | the question goes, the sheet and the typed text stay | no prompt until #295 | MISMATCH (QA-121) |
| APP-EDIT-CANCEL | the six other edit sheets of #295 (Hours, Arm mode, Keep on, Web address, Accept offers, ChargePoint sign-in) with one change | Cancel | closes, saves nothing and never asks (A10; coordinator ruling 2026-12-22) | as expected, read in the code | OK |
| APP-EDIT-DISCARD | the same six sheets with one change | swipe down, then Discard | asks "Discard changes?", then closes and saves nothing (A10, #295) | as expected, read in the code | OK |
| APP-WIDGET-REMOVE | WidgetPage | "Remove from home screen" | the label matches the effect: it's a how-to, so label it as help (mirror of Android QA-93) | opens a how-to sheet | MISMATCH (QA-103) |
| APP-GOODNIGHT-ADDALARM | GoodnightPage · no Alarm widget | "Add Alarm" | the Alarm widget's page at its Uses; the Home Assistant page first while it isn't connected (#301) | always the HA page until #301 | MISMATCH (QA-103) |
| APP-CPEXCLUDED-BACK | CpExcludedChargersPage with unsaved switches | Back | asks "Discard changes?": Discard leaves, Keep editing stays (#301) | dropped them silently until #301 | MISMATCH (QA-103) |
| APP-LABELS | every app button | each | its label matches its effect (Android ruling, F-104) | covered row by row above | — |
| N-CP-BRAIN | a Hearth Brain ChargePoint alert | body tap | opens app at the ChargePoint details sheet (the relevant card, F-104, F-107, #292) | the ChargePoint page until #292; now `CpDetailsRequest` | OK |
| N-CP-LOCAL | a phone-made ChargePoint notification (phone mode; its thread is "cp", set by `CpNotify.post`) | body tap | opens app at the ChargePoint details sheet (#292) | no content target until #292 → last screen | MISMATCH (QA-106) |
| N-SAFETY | a safety alert (lock, garage) | body tap | opens Hearth. iOS has no "Open Hearth" action, so Android QA-92's mislabel doesn't exist here. | Hearth opens | OK |
| N-GOODNIGHT | Goodnight's notices, three of them: its own (it may not have finished, or what it didn't do), its garage's (it didn't close, or that can't be confirmed) and a Disarm's that didn't go through (#336) | body tap | opens app at the Alarm page, also with Hearth ended and over another page of Hearth; the page reads the alarm, the front door, the garage and the chosen doors again. The notice doesn't come back, and nothing is sent. When only lights weren't done, that page doesn't show them. | the Alarm page (`AlarmPageRequest`) | OK (new 2026-12-23, not yet seen by the owner) |

---

## Q. Owner answers (F-105, F-104a, 2026-12-20)

| Q | Ruling | Rows | Result |
|---|---|---|---|
| 1 | Open app opens ChargePoint directly where iOS allows it; a Hearth hop only if forced | *-OPEN, DL-CPOPEN, DL-TESLA | Probe P7 decides; a needless hop becomes a bug |
| 2 | Compact and minimal island taps open the app: a platform exception, landing on CP details | DI-C-TAP | EXCEPTION, landing asserted |
| 3 | Rail, site and account do nothing | CPW-ALL-RAIL | MISMATCH (QA-89) |
| 4 | Lock Screen accessory taps open the app: a platform exception, landing on the card or readings | CPL-*, W-THERMO-LOCK* | EXCEPTION, landing asserted |
| 5 | An unknown snooze count shows Snooze, never Leave | CPW-08-SECOND, LA-08-SECOND | OK (fixed on main: QA-104, #300; expected to pass) |
| 6 | Keep charging: no confirm. I'm done always confirms | CPW-21/22-KEEP OK; CPW-21/22-DONE | MISMATCH (QA-110) |
| 7 | Join before opening keeps today's rule (it joins as Pending); never the app | CPB-SOON-JOIN, CPW-X-PENDING-LEAVE | OK, plus a fixture gap |
| 8 | No Auto control on the run card for now | CPB-RUN-PILL | OK |
| 9 | Brain-mode Sign in → the Hearth Brain page is accepted | CPB-SIGNEDOUT, LA-X-LAPSED-SIGNIN | OK on the widget; MISMATCH on the LA (lands on details) |
| 10 | Update Hearth → TestFlight / App Store; Update Brain → the brain page; never ChargePoint | CPB-UPDATE | OK (fixed on main: QA-105, #294 and #302; expected to pass) |
| 11 | A key with no origin is drawn inert and never falls through | LA-ALL-INERT (QA-109), CPW-ALL-OFFKEY (QA-89) | MISMATCH |
| 12 | No-open applies to EVERY widget (F-104a) | all former MISMATCH* rows | MISMATCH (QA-94) |
| 13 | No whole-card readings tap; an explicit "Readings ›" title link instead | W-CAR/THERMO-BLANK, W-*-TITLE | MISMATCH (QA-94) |
| 14 | "Lights ›" stays as an explicit link; "+N more" becomes text | W-LIGHTS-TITLE OK; W-ALL-MORE | MISMATCH (QA-94) |
| 15 | Keys survive the largest text sizes | W-CAR-XXXL-REFRESH | MISMATCH (QA-97) |
| 16 | A tap while "Turning on…" is ignored | W-LIGHTS-TILE-PENDING | MISMATCH (QA-98) |
| 17 | Dimmed every-day rows are inert | APP-HOME-EVERYDAY | MISMATCH (QA-99) |
| 18 | The house confirm must send | none: the row went with the screen | REMOVED (QA-100, #303): nothing in the app could open it. It returns only with a real way in and a Confirm that sends; test_cases.sh refuses its return without a row |

Android rulings mirrored where iOS has the target:
- **Leave beside Rejoin:** in-widget confirm (CPW-19-LEAVE, LA-19-LEAVE). OK.
- **Car "Open Settings":** may open Settings (W-CAR-SETTINGS). OK.
- **Thermostat "Check":** reads in place. iOS has no Check key, so W-THERMO-FAILED is the analogue: MISMATCH (QA-94).
- **Doors routine Run:** N/A on iOS (W-DOORS-RUN).
- **Notification "Open Hearth":** iOS has no notification actions (N-SAFETY). A phone-made ChargePoint notification had no content target until #292 (N-CP-LOCAL): QA-106.
- **Labels match their effect:** APP-WIDGET-REMOVE, APP-GOODNIGHT-ADDALARM, APP-CPEXCLUDED-BACK and APP-TEXT-DISCARD are MISMATCH (QA-103).

## Counts (after the rulings)

These were computed from this file by parsing its tables. A cell such as `CPW-16-10 / -30 / -60` counts as 3 row IDs. Flags can overlap (e.g. "MISMATCH … / GAP").

| Section | Table rows | Row IDs | OK | MISMATCH (bug) | EXCEPTION | GAP | Probe-decided | N/A |
|---|---|---|---|---|---|---|---|---|
| 1 CP widget, run card | 67 | 71 | 41 | 13 | 0 | 17 | 0 | 0 |
| 2 CP widget, Beacon | 32 | 32 | 27 | 4 | 0 | 2 | 0 | 0 |
| 3 Live Activity | 31 | 43 | 29 | 9 | 0 | 6 | 0 | 0 |
| 4 Dynamic Island | 9 | 9 | 2 | 6 | 1 | 0 | 1 | 0 |
| 5 Unshipped CP | 2 | 4 | 0 | 0 | 3 | 0 | 0 | 1 |
| 6 Other widgets | 54 | 54 | 28 | 19 | 2 | 1 | 1 | 3 |
| 7 Deep links | 12 | 12 | 3 | 8 | 0 | 0 | 2 | 0 |
| 8 App + notifications | 40 | 40 | 27 | 12 | 0 | 0 | 0 | 0 |
| **Total** | **247** | **265** | **157** | **71** | **6** | **26** | **4** | **4** |

No ASK rows remain.

The harness expands each `ALL …` row into one case per stage and family. That comes to roughly
**800 test cases** (an estimate, not a count):

| Source | Cases |
|---|---|
| CP widget run card: 11 shared targets × 32 card stages | 352 |
| CP widget Beacon: 3 shared targets × ~14 states | ~42 |
| Live Activity: 4 shared targets × 32 stages | 128 |
| Dynamic Island: 3 rows × 32 stages | 96 |
| Other widgets: shared rows × 9 widget-families | ~35 |
| The per-key rows | ~170 |

Every "blank" case is itself a sweep of several tap points.
