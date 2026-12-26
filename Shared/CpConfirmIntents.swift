import AppIntents
import WidgetKit
import HearthKit

// The in-widget two-step for the ChargePoint keys Android confirms (owner, 2026-12-11): the first
// tap opens the key's step on its own surface and sends nothing; only a tap on that step, within
// `CP_PENDING_CONFIRM_SECONDS`, sends the command, to the target captured at the first tap. The app
// never opens.
//
// Where each runs: everything on the widget's step (opening it, Cancel, and a choice) runs in the
// widget extension (`openAppWhenRun = false`), so the widget redraws at once; a choice hands its
// command off (`CpConfirmHandoff`) and the command finishes in that process. Every step that
// touches the Live Activity is a `LiveActivityIntent`: it runs in the app's process (launched in
// the background, with no UI), where `Activity.update` works.

// MARK: - Widget

/// A widget key's first tap: its confirm or choice step, in place of the card.
struct CpConfirmOpenIntent: AppIntent {
    static var title: LocalizedStringResource { "Ask before a ChargePoint command" }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Key") var kind: String
    @Parameter(title: "Rendered origin", default: "") var origin: String
    @Parameter(title: "Auto change", default: "") var autoMode: String

    init() {}
    init(_ request: CpConfirmRequest) {
        kind = request.kind.rawValue; origin = request.origin; autoMode = request.autoMode?.rawValue ?? ""
    }

    @MainActor func perform() async throws -> some IntentResult {
        let tapAt = Date()
        // WidgetKit draws the widget again once this returns: that draw is named for it (F-96).
        defer { CpPhoneLog.noteReload(.intentReturn) }
        // The step drawn first (as Cancel does); the diagnostics entry after it.
        guard let request = cpConfirmIntentRequest(kind: kind, origin: origin, autoMode: autoMode) else {
            await CpPhoneDiagnosticsIntentEnd.redrawThenRecord({ CpPendingConfirmStore.reloadWidget(.intent) }) {
                CpPhoneLog.intent("confirmOpen", surface: .widget, tapAt: tapAt, outcome: "failed", code: "unknownKey")
            }
            return .result()
        }
        let opened = CpPendingConfirmStore.open(request, on: .widget)
        await CpPhoneDiagnosticsIntentEnd.redrawThenRecord({ CpPendingConfirmStore.reloadWidget(.intent) }) {
            CpPhoneLog.intent("confirmOpen", surface: .widget, tapAt: tapAt, outcome: opened == nil ? "failed" : "done",
                              code: opened == nil ? "notOpened" : nil)
        }
        return .result()
    }
}

/// Cancel / Not yet on the widget's step: the card again, nothing sent.
struct CpConfirmCancelIntent: AppIntent {
    static var title: LocalizedStringResource { "Cancel a ChargePoint command" }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Step") var token: String

    init() {}
    init(token: String) { self.token = token }

    @MainActor func perform() async throws -> some IntentResult {
        let tapAt = Date()
        defer { CpPhoneLog.noteReload(.intentReturn) }
        _ = CpPendingConfirmStore.answer(.widget, token: token, answer: .cancel)
        await CpPhoneDiagnosticsIntentEnd.redrawThenRecord({ CpPendingConfirmStore.reloadWidget(.intent) }) {
            CpPhoneLog.intent("confirmCancel", surface: .widget, tapAt: tapAt)
        }
        return .result()
    }
}

// MARK: - Live Activity

/// A Live Activity key's first tap (Accept, Snooze, Leave): its step in the activity's key row.
struct CpLiveConfirmOpenIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Ask before a ChargePoint command" }
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Key") var kind: String
    @Parameter(title: "Rendered origin", default: "") var origin: String

    init() {}
    init(_ kind: CpConfirmKind, origin: String) { self.kind = kind.rawValue; self.origin = origin }

    @MainActor func perform() async throws -> some IntentResult {
        // QA-49: after this run's own work, the app's process ends an activity whose run is over;
        // held while a confirm step is open, so it never delays the step's next draw.
        defer { CpLiveWake.start(.confirmIntent) }
        let tapAt = Date()
        let asked = cpConfirmIntentRequest(kind: kind, origin: origin, autoMode: "")
        if let asked, await cpLiveTapHeld(asked.kind) {
            CpPhoneLog.intent("confirmOpen", surface: .liveActivity, tapAt: tapAt, outcome: "cancelled", code: "busy")
            return .result()
        }
        guard let asked, let record = CpPendingConfirmStore.open(asked, on: .liveActivity) else {
            CpPhoneLog.intent("confirmOpen", surface: .liveActivity, tapAt: tapAt, outcome: "failed", code: "notOpened")
            return .result()
        }
        // The step rides in the activity's content, stale at its expiry: it reverts by itself even
        // with this process suspended (`CpLiveContent.stepUntil`).
        await CpPhoneDiagnosticsIntentEnd.redrawThenRecord({ await CpLiveActivityController.drawStep(record) }) {
            CpPhoneLog.intent("confirmOpen", surface: .liveActivity, tapAt: tapAt)
        }
        return .result()
    }
}

/// Cancel / Not yet on the activity's step.
struct CpLiveConfirmCancelIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Cancel a ChargePoint command" }
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Step") var token: String

    init() {}
    init(token: String) { self.token = token }

    @MainActor func perform() async throws -> some IntentResult {
        // QA-49: after this run's own work, the app's process ends an activity whose run is over;
        // held while a confirm step is open, so it never delays the step's next draw.
        defer { CpLiveWake.start(.confirmIntent) }
        let tapAt = Date()
        _ = CpPendingConfirmStore.answer(.liveActivity, token: token, answer: .cancel)
        await CpPhoneDiagnosticsIntentEnd.redrawThenRecord({ await CpLiveActivityController.drawStep(nil, closing: token) }) {
            CpPhoneLog.intent("confirmCancel", surface: .liveActivity, tapAt: tapAt)
        }
        return .result()
    }
}

// MARK: - The second tap

/// A choice on an open step (widget or Live Activity): spends the step, closes it, then sends the
/// command through the one command path (`CpWidgetOperation`) to the target captured at the first
/// tap, whose running state and outcome the card shows. Never from a locked phone: a widget can be
/// reachable while locked (Today View), so iOS asks for an unlock first, as Accept and Leave on the
/// Live Activity always have; on an unlocked phone the tap runs at once.
///
/// The Live Activity's step answers here, in the app's process (`Activity.update`). The widget's
/// step answers with `CpConfirmWidgetAnswerIntent`; this one still takes a widget answer drawn
/// before that existed.
struct CpConfirmAnswerIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Confirm a ChargePoint command" }
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @Parameter(title: "Surface") var surface: String
    @Parameter(title: "Step") var token: String
    @Parameter(title: "Answer") var answer: String

    init() {}
    init(_ surface: CpConfirmSurface, token: String, answer: CpConfirmAnswer) {
        self.surface = surface.rawValue; self.token = token; self.answer = answer.wire
    }

    @MainActor func perform() async throws -> some IntentResult {
        // QA-49: after this run's own work, the app's process ends an activity whose run is over;
        // held while a confirm step is open, so it never delays the step's next draw.
        defer { CpLiveWake.start(.confirmIntent) }
        if let surface = CpConfirmSurface(rawValue: surface) { await cpConfirmAnswer(surface, token: token, answer: answer) }
        return .result()
    }
}

/// A choice on the widget's step, answered in the widget extension (`openAppWhenRun = false`), as
/// its first tap and Cancel are. In the app's process (a `LiveActivityIntent`) the step stayed on
/// the widget until the whole command was done (owner, 2026-12-15); handed off there, it still
/// stayed about 6.5 s on the Simulator: about 3 s to launch the app in the background, then about 3
/// s before WidgetKit asked for the next timeline. Here WidgetKit asks at once.
struct CpConfirmWidgetAnswerIntent: AppIntent {
    static var title: LocalizedStringResource { "Confirm a ChargePoint command" }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @Parameter(title: "Step") var token: String
    @Parameter(title: "Answer") var answer: String

    init() {}
    init(token: String, answer: CpConfirmAnswer) { self.token = token; self.answer = answer.wire }

    @MainActor func perform() async throws -> some IntentResult {
        await cpConfirmAnswer(.widget, token: token, answer: answer)
        return .result()
    }
}

/// The second tap's work on either surface (owner, 2026-12-15): the step stays and loads at once
/// (the tapped key reads "Joining…", nothing can be tapped), then the card comes back when Hearth
/// Brain confirms it, or the step shows the failure (or, past the wait, no answer) with Try again
/// and Cancel. The intent returns once the brain has the command (`CpConfirmHandoff`), since
/// WidgetKit draws nothing new until it does; the command runs on, and its end settles the step.
///
/// Exactly once (review, 2026-12-15): the request ids are made before anything is sent and kept on
/// the step; Try again after no answer reads the brain's row first (running: wait; ended: show it)
/// and re-sends only the same ids, which the brain never runs twice. Join + Auto is one `joinAuto`
/// on a brain that takes it. The phone's own ChargePoint (no brain) keeps the path it had: the step
/// closes and the command runs in the app's process.
@MainActor func cpConfirmAnswer(_ surface: CpConfirmSurface, token: String, answer wire: String) async {
    let tapAt = Date()
    // On the widget, WidgetKit draws it again once this returns, on every path (a tooSoon, a busy, a
    // cancel, a send): that draw is named for it, after any reload the run left before (F-96).
    defer { if surface == .widget { CpPhoneLog.noteReload(.intentReturn) } }
    let logSurface: CpPhoneDiagnosticWords.Surface = surface == .widget ? .widget : .liveActivity
    guard let answer = CpConfirmAnswer(wire: wire) else {
        return CpPhoneLog.intent("confirmAnswer", surface: logSurface, tapAt: tapAt, outcome: "failed", code: "unknownAnswer")
    }
    let brainMode = CpBrainModeCache.runsChargePoint
    let runId = UUID().uuidString
    var count = 1
    if case .choose(let step) = answer { count = cpConfirmRequestCount(step, joinAuto: CpBrainCommands.takesJoinAuto) }
    let requestIds = (0..<count).map { _ in CpBrainCommandRequest.newRequestId() }
    // Checked against the target the surface shows now: a card changed under the step sends nothing.
    // From the tap (`now: tapAt`): the run's start is its tap, the key its diagnostics share (F-96).
    let earlier = CpPendingConfirmStore.load(surface)
    let outcome = CpPendingConfirmStore.answer(surface, token: token, answer: answer, now: tapAt,
                                               shownOrigin: CpPendingConfirmStore.shownOrigin(surface), runId: runId,
                                               requestIds: requestIds, keepsStep: brainMode)
    // A tap while the choice runs (`busy`) leaves the step as drawn. A double tap (`tooSoon`)
    // leaves it open, its choices reading "Tap again", so the tap is seen to have been taken.
    if outcome == .tooSoon {
        await CpPhoneDiagnosticsIntentEnd.redrawThenRecord({
            switch surface {
            case .widget: CpPendingConfirmStore.reloadWidget(.intent)
            case .liveActivity: await CpLiveActivityController.drawEarlyTap(token: token)
            }
        }) {
            CpPhoneLog.intent("confirmAnswer", surface: logSurface, tapAt: tapAt, outcome: "cancelled", code: "tooSoon")
        }
        return
    }
    guard outcome != .busy else {
        return CpPhoneLog.intent("confirmAnswer", surface: logSurface, tapAt: tapAt, outcome: "cancelled", code: "busy")
    }
    let via: HaBrainCommandVia = surface == .widget ? .widget : .liveActivity
    guard let chosen = outcome.sends ?? outcome.retries else {
        // Cancel, expired, a changed card: the step closes.
        let why = switch outcome {
        case .expired: "expired"
        case .cardChanged: "cardChanged"
        case .cancelled: "cancel"
        default: "notCurrent"
        }
        await CpPhoneDiagnosticsIntentEnd.redrawThenRecord({ await cpConfirmRedraw(surface, token: token, wire: nil) }) {
            CpPhoneLog.intent("confirmAnswer", surface: logSurface, tapAt: tapAt, outcome: "cancelled", code: why)
        }
        return
    }
    // The run's intent returns (F-96): its entry, keyed by the tap.
    defer { CpPhoneLog.intent("confirmAnswer", surface: logSurface, tapAt: tapAt) }
    guard brainMode else {
        // The phone's own ChargePoint: the step closed; the card shows its run, as before.
        await cpConfirmRedraw(surface, token: token, wire: nil)
        await CpCardSource.send(chosen.step, origin: chosen.origin, via: via)
        return
    }
    await cpConfirmRedraw(surface, token: token, wire: wire)
    guard let sending = CpPendingConfirmStore.load(surface)?.sending, sending.runId == runId else { return }
    let first = CpBrainCommands.latestFeedback().flatMap { $0.requestId.lowercased() == earlier?.sending?.requestId.lowercased() ? $0 : nil }
    if chosen.step == .perform("stop"), let first { CpBrainCommands.triesStopAgain(first.requestId) }
    if outcome.retries != nil {
        let row = await CpBrainCommands.requestRow(sending.requestId)
        switch cpConfirmRetryStep(row.read ? row.outcome : nil) {
        case .wait:
            // Still running at the brain: loading again; its push, a read or the deadline settles it.
            return
        case .settled(let end):
            await cpConfirmSettle(surface, token: token, runId: runId, wire: wire, end: end, step: chosen.step,
                                  tapAt: tapAt)
            return
        case .resend:
            break
        }
    }
    var origin = chosen.origin
    if let earlier, cpLateTryIsLate(earlier, now: tapAt) {
        guard let checked = await cpConfirmLateOrigin(chosen.step, earlier: earlier, token: token, runId: runId, wire: wire) else { return }
        origin = checked
    } else if let tried = earlier?.sending {
        guard let named = cpStopAgainOrigin(chosen.step, origin: origin, failure: tried.failure, first: first) else {
            return await cpConfirmClose(surface, token: token)
        }
        origin = named
    }
    await CpConfirmHandoff.send(chosen.step, origin: origin, via: via, requestIds: sending.requestIds,
                                stillCurrent: { await MainActor.run { CpPendingConfirmStore.load(surface)?.sending?.runId == runId } },
                                ended: { result in
                                    await cpConfirmSettle(surface, token: token, runId: runId, wire: wire,
                                                          end: cpConfirmSendEnd(result: result), step: chosen.step,
                                                          tapAt: tapAt)
                                })
}

/// A Try again after the step's 5 minutes (QA-416, `cpLateTryCheck`): the brain read first, then the origin to send with; nil
/// when nothing may be sent. Another offer or session, or one already done, closes the step onto the card as read; a brain
/// that could not be read puts the step back as it was. The step is this run's already, so a second tap finds it busy.
@MainActor private func cpConfirmLateOrigin(_ step: CpConfirmStep, earlier: CpPendingConfirm, token: String, runId: String,
                                            wire: String) async -> String? {
    let before = CpBrainCommands.latestFeedback()
    let read = await CpBrainViewCache.read()
    guard CpPendingConfirmStore.load(.liveActivity)?.sending?.runId == runId else { return nil }
    let id = earlier.sending?.requestId.lowercased()
    func first(_ feedback: CpBrainCommandFeedback?) -> CpBrainCommandFeedback? { feedback?.requestId.lowercased() == id ? feedback : nil }
    let check = cpLateTryCheck(step, origin: earlier.origin, sentStop: first(before)?.sentStop,
                               done: first(CpBrainCommands.latestFeedback())?.done == true,
                               reading: read?.failure == nil ? read?.record : nil)
    switch check {
    case .same(let origin): return origin
    case .gone: await cpConfirmClose(.liveActivity, token: token)
    case .unread:
        // The step as it was before the tap, so the next one is taken again.
        do { try CpPendingConfirmStore.save(earlier) } catch { CpPendingConfirmStore.clear(.liveActivity) }
        await CpLiveActivityController.drawFailed(answer: wire, token: token, line: CpBrainCommandText.timeout)
    }
    return nil
}

/// The step closed onto the card as it is now, nothing said about a failure. A newer step is left open.
@MainActor private func cpConfirmClose(_ surface: CpConfirmSurface, token: String) async {
    if CpPendingConfirmStore.load(surface)?.token == token { CpPendingConfirmStore.clear(surface) }
    switch surface {
    case .widget: CpPendingConfirmStore.reloadWidget(.intent)
    case .liveActivity:
        await CpLiveActivityController.drawStep(nil, closing: token)
        await CpLiveActivityController.syncFromStore()
    }
}

/// The step drawn again: loading (`wire`, the choice) or closed (nil).
@MainActor private func cpConfirmRedraw(_ surface: CpConfirmSurface, token: String, wire: String?) async {
    switch surface {
    case .widget: CpPendingConfirmStore.reloadWidget(.intent)
    case .liveActivity:
        if let wire, let until = CpPendingConfirmStore.load(.liveActivity)?.sending?.deadline {
            await CpLiveActivityController.drawWorking(answer: wire, token: token, until: until)
        } else {
            await CpLiveActivityController.drawStep(nil, closing: token)
        }
    }
}

/// A run's end on its step: done closes it (the card is the brain's), a failure stays on it, not
/// known keeps it loading until its deadline shows no answer (on the Live Activity, the stale
/// working step draws it: `cpLiveDrawn`).
/// The run's own end is recorded (F-96: `confirm.<command>`, keyed by its tap), and on the widget the
/// redraw it asks for is the phone's own wait's (`ownWait`), never taken for the brain's push.
@MainActor private func cpConfirmSettle(_ surface: CpConfirmSurface, token: String, runId: String, wire: String,
                                        end: CpConfirmSendEnd, step: CpConfirmStep, tapAt: Date) async {
    let settled = CpPendingConfirmStore.finish(surface, token: token, runId: runId, end: end)
    CpPhoneLog.confirmEnded(step, end: end, surface: surface == .widget ? .widget : .liveActivity, tapAt: tapAt)
    switch surface {
    case .widget: CpPendingConfirmStore.reloadWidget(.ownWait)
    case .liveActivity:
        switch settled {
        case .failed(let line)?:
            // A Stop tried again whose session is over: nothing failed, the step closes (QA-416).
            if CpPendingConfirmStore.load(surface).flatMap({ CpPendingConfirmStore.phase($0) }) == .done {
                await cpConfirmClose(surface, token: token)
            } else {
                await CpLiveActivityController.drawFailed(answer: wire, token: token, line: line)
            }
        // Not known: it still loads, also where a newer state took its step away meanwhile (QA-182).
        case .unsettled?: await CpLiveActivityController.drawRun(token: token)
        case .done?, nil: break
        }
    }
}

/// A first tap on a Live Activity key while a command it must wait for runs (QA-428,
/// `cpLiveTapWaits`): the running step is drawn again at once, then the brain is asked how that
/// command stands, unless it is known to have gone through. True: nothing opens.
@MainActor private func cpLiveTapHeld(_ kind: CpConfirmKind) async -> Bool {
    guard CpBrainModeCache.runsChargePoint, let record = CpPendingConfirmStore.load(.liveActivity), let sending = record.sending,
          cpLiveTapWaits(record, kind: kind, on: CpLiveActivityController.shownContent,
                         feedback: CpBrainCommands.latestFeedback(), corrected: CpBrainViewCache.current()?.corrected,
                         now: Date()) else { return false }
    await CpLiveActivityController.drawRun(token: record.token, held: true)
    let phase = CpPendingConfirmStore.phase(record)
    let done = phase == .done || phase == .finding
    let row: CpBrainRequestRow.Outcome? = if done { .finished } else { await cpLiveRunningRow(sending.requestId) }
    // The run it asked about must still be the step's: a tap or a Try again since owns it now.
    guard let now = CpPendingConfirmStore.load(.liveActivity), now.token == record.token,
          now.sending?.runId == sending.runId else { return true }
    switch cpLiveWaitingTap(row) {
    case .open:
        return false
    case .readCard:
        if !done { CpPendingConfirmStore.finish(.liveActivity, token: record.token, runId: sending.runId, end: .done) }
        _ = await CpBrainViewCache.read()
        await CpLiveActivityController.syncFromStore()
        return true
    case .wait:
        return true
    }
}

/// The brain's row of a running request, asked for at most `cpLiveRowWait`; nil: none, or not read.
private func cpLiveRunningRow(_ requestId: String) async -> CpBrainRequestRow.Outcome? {
    await withTaskGroup(of: CpBrainRequestRow.Outcome?.self) { group in
        group.addTask { await CpBrainCommands.requestRow(requestId).outcome }
        group.addTask {
            await CpBrainCommandRun.realSleep(cpLiveRowWait)
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}

/// The request a key's intent carries; nil for anything a key never sends.
func cpConfirmIntentRequest(kind: String, origin: String, autoMode: String) -> CpConfirmRequest? {
    guard let kind = CpConfirmKind(rawValue: kind) else { return nil }
    let mode: CpDesiredAutoAction?
    if autoMode.isEmpty { mode = nil } else {
        guard let parsed = CpDesiredAutoAction(rawValue: autoMode) else { return nil }
        mode = parsed
    }
    return CpConfirmRequest(kind: kind, origin: origin, autoMode: mode)
}
