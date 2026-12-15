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
        defer { CpPendingConfirmStore.reloadWidget() }
        guard let request = cpConfirmIntentRequest(kind: kind, origin: origin, autoMode: autoMode) else { return .result() }
        _ = CpPendingConfirmStore.open(request, on: .widget)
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
        _ = CpPendingConfirmStore.answer(.widget, token: token, answer: .cancel)
        CpPendingConfirmStore.reloadWidget()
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
        guard let request = cpConfirmIntentRequest(kind: kind, origin: origin, autoMode: ""),
              let record = CpPendingConfirmStore.open(request, on: .liveActivity) else { return .result() }
        // The step rides in the activity's content, stale at its expiry: it reverts by itself even
        // with this process suspended (`CpLiveContent.stepUntil`).
        await CpLiveActivityController.drawStep(record)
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
        _ = CpPendingConfirmStore.answer(.liveActivity, token: token, answer: .cancel)
        await CpLiveActivityController.drawStep(nil, closing: token)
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
/// Brain confirms it, or the step shows the failure with Try again and Cancel. The intent returns
/// once the brain has the command (`CpConfirmHandoff`), since WidgetKit draws nothing new until it
/// does; the command runs on, and its end settles the step.
@MainActor func cpConfirmAnswer(_ surface: CpConfirmSurface, token: String, answer wire: String) async {
    guard let answer = CpConfirmAnswer(wire: wire) else { return }
    let runId = UUID().uuidString
    // Checked against the target the surface shows now: a card changed under the step sends nothing.
    let outcome = CpPendingConfirmStore.answer(surface, token: token, answer: answer,
                                               shownOrigin: CpPendingConfirmStore.shownOrigin(surface), runId: runId)
    // A double tap (`tooSoon`) or a tap while the choice runs (`busy`) leaves the step as drawn.
    // A send draws the step loading (on the Live Activity, its key's running word); any other
    // answer closes it.
    guard outcome != .tooSoon, outcome != .busy else { return }
    switch (surface, outcome.sends?.step) {
    case (.widget, _): CpPendingConfirmStore.reloadWidget()
    case (.liveActivity, .perform(let name, _)?):
        await CpLiveActivityController.drawWorking(name, origin: outcome.sends?.origin ?? "", token: token)
    case (.liveActivity, _): await CpLiveActivityController.drawStep(nil, closing: token)
    }
    guard let sent = outcome.sends else { return }
    await CpConfirmHandoff.send(sent.step, origin: sent.origin, via: surface == .widget ? .widget : .liveActivity) {
        // The run's own end: done closes the step (the card is already the brain's), a failure
        // stays on it.
        let end = CpPendingConfirmStore.finish(surface, token: token, runId: runId)
        switch surface {
        case .widget: CpPendingConfirmStore.reloadWidget()
        case .liveActivity:
            if case .failed? = end { await CpLiveActivityController.drawFailed(answer: wire, token: token) }
        }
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
