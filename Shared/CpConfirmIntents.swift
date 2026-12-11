import AppIntents
import WidgetKit
import HearthKit

// The in-widget two-step for the ChargePoint keys Android confirms (owner, 2026-12-11): the first
// tap opens the key's step on its own surface and sends nothing; only a tap on that step, within
// `CP_PENDING_CONFIRM_SECONDS`, sends the command, to the target captured at the first tap. The app
// never opens.
//
// Where each runs: opening and cancelling the widget's step only write the App Group record, so
// they run in the widget extension (`openAppWhenRun = false`) and redraw at once. Every step that
// touches the Live Activity, and every answer that sends a command, is a `LiveActivityIntent`: it
// runs in the app's process (launched in the background, with no UI), where `Activity.update`
// works and a Hearth Brain command may wait for its outcome (`CpBrainCommands.send`).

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
        guard let surface = CpConfirmSurface(rawValue: surface), let answer = CpConfirmAnswer(wire: answer) else {
            return .result()
        }
        // Checked against the target the surface shows now: a card changed under the step sends nothing.
        let outcome = CpPendingConfirmStore.answer(surface, token: token, answer: answer,
                                                   shownOrigin: CpPendingConfirmStore.shownOrigin(surface))
        // A double tap (`tooSoon`) leaves the step as it is drawn. Otherwise the step closes first,
        // so the surface shows the card (then the command running on it), not an answered step.
        if outcome != .tooSoon {
            switch surface {
            case .widget: CpPendingConfirmStore.reloadWidget()
            case .liveActivity: await CpLiveActivityController.drawStep(nil, closing: token)
            }
        }
        if let sent = outcome.sends {
            await CpCardSource.send(sent.step, origin: sent.origin, via: surface == .widget ? .widget : .liveActivity)
        }
        return .result()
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
