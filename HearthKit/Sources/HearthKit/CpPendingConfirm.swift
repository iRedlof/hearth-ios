import Foundation

// The in-widget two-step (owner, 2026-12-11): a ChargePoint key Android confirms no longer opens
// Hearth. Its first tap opens the key's confirm or choice step on the same surface (the home-screen
// widget, or the Live Activity), bound to the exact target the key was drawn with; only a second
// tap on that step, before it expires, sends the command, to that captured target. The step is an
// App Group record (one per surface) that the intents and the widget timeline agree on.

/// How long a confirm step stays on a surface before it reverts by itself.
public let CP_PENDING_CONFIRM_SECONDS: TimeInterval = 10

/// An answer this soon after its step opened is the first tap's own double tap (the step's button
/// drawn under the finger), never a choice: it is refused and the step stays open.
public let CP_PENDING_CONFIRM_MIN_ANSWER_SECONDS: TimeInterval = 0.7

/// Where a step was opened, and the only place it is drawn and answered.
public enum CpConfirmSurface: String, Codable, Sendable, CaseIterable {
    case widget
    case liveActivity
}

/// An opened step: the key's request (its kind and the exact origin it was drawn with), the sheet's
/// words for it as the card stood at the first tap, and its lifetime.
public struct CpPendingConfirm: Codable, Equatable, Sendable {
    public let surface: CpConfirmSurface
    public let kind: CpConfirmKind
    public let autoMode: CpDesiredAutoAction?
    /// The target captured at the first tap: what the second tap sends, whatever the card says by then.
    public let origin: String
    /// The first tap's identity. A step's buttons name it, so a replaced step's buttons send nothing.
    public let token: String
    public let content: CpConfirmContent
    public let openedAt: Date

    public var expiresAt: Date { openedAt.addingTimeInterval(CP_PENDING_CONFIRM_SECONDS) }

    public var request: CpConfirmRequest? { CpConfirmRequest(kind: kind, origin: origin, autoMode: autoMode) }

    /// The command its key stands for on the card ("accept", "leave", "join"…), as the keys name them.
    public var command: String {
        switch kind {
        case .unsnooze: return "unsnooze"
        default: return kind.rawValue
        }
    }
}

/// Opens `request`'s step on `surface`, with the sheet's words for `context` at `now`.
public func cpOpenPendingConfirm(_ request: CpConfirmRequest, surface: CpConfirmSurface, context: CpConfirmContext,
                                 token: String, now: Date) -> CpPendingConfirm {
    CpPendingConfirm(surface: surface, kind: request.kind, autoMode: request.autoMode, origin: request.origin,
                     token: token, content: cpConfirmContent(request, context: context, now: now), openedAt: now)
}

/// Nil unless `record` belongs to `surface` and is younger than its lifetime. `offered`: the keys the
/// surface shows now; a step whose key has gone (an offer turned into a hold) is not drawn. `shownOrigin`:
/// the target the surface's keys carry now; a step captured for another target (the card changed
/// under it) is not drawn. Nil skips either check.
public func cpPendingConfirmShown(_ record: CpPendingConfirm?, surface: CpConfirmSurface, now: Date,
                                  offered: Set<String>? = nil, shownOrigin: String? = nil) -> CpPendingConfirm? {
    guard let record, record.surface == surface, cpPendingConfirmLive(record, now: now) else { return nil }
    if let offered, !offered.contains(record.command), !(record.kind == .unsnooze && offered.contains("rejoin")) {
        return nil
    }
    if let shownOrigin, shownOrigin != record.origin { return nil }
    return record
}

func cpPendingConfirmLive(_ record: CpPendingConfirm, now: Date) -> Bool {
    let age = now.timeIntervalSince(record.openedAt)
    return age.isFinite && age >= 0 && age < CP_PENDING_CONFIRM_SECONDS && record.request != nil
}

// MARK: - Answers

/// A tap on an opened step: its Cancel (Not yet), or one of its choices.
public enum CpConfirmAnswer: Equatable, Sendable {
    case cancel
    case choose(CpConfirmStep)

    /// The intent parameter's words: "cancel", "perform:<command>[:<minutes>]", "auto:<mode>".
    public var wire: String {
        switch self {
        case .cancel: return "cancel"
        case .choose(.perform(let name, let minutes)): return (["perform", name] + (minutes.map { [String($0)] } ?? [])).joined(separator: ":")
        case .choose(.setAuto(let mode)): return "auto:" + mode.rawValue
        case .choose(.openExcludedChargers): return "open:excludedChargers"
        }
    }

    public init?(wire: String) {
        let parts = wire.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        switch (parts.first, parts.count) {
        case ("cancel", 1): self = .cancel
        case ("perform", 2) where !parts[1].isEmpty: self = .choose(.perform(parts[1]))
        case ("perform", 3) where !parts[1].isEmpty:
            guard let minutes = Int(parts[2]) else { return nil }
            self = .choose(.perform(parts[1], snoozeMinutes: minutes))
        case ("open", 2) where parts[1] == "excludedChargers": self = .choose(.openExcludedChargers)
        case ("auto", 2):
            guard let mode = CpDesiredAutoAction(rawValue: parts[1]) else { return nil }
            self = .choose(.setAuto(mode))
        default: return nil
        }
    }
}

/// What a tap on a step does.
public enum CpPendingConfirmOutcome: Equatable, Sendable {
    /// Send `step` to the target captured at the first tap.
    case send(CpConfirmStep, origin: String)
    /// Cancel / Not yet: the step closes, nothing is sent.
    case cancelled
    /// The step ran out: it closes, nothing is sent.
    case expired
    /// No step of this surface with this identity offers that answer: nothing is sent, and a newer
    /// step (another first tap since) is left open.
    case notCurrent
    /// Within `CP_PENDING_CONFIRM_MIN_ANSWER_SECONDS` of the first tap: its double tap. Nothing is
    /// sent and the step stays open for a real choice.
    case tooSoon
    /// The surface's keys now carry another target than the one captured: the card changed under
    /// the step. It closes, nothing is sent.
    case cardChanged

    /// The step is cleared before anything is sent, so a repeated tap cannot repeat it.
    public var spendsRecord: Bool { self != .notCurrent && self != .tooSoon }

    public var sends: (step: CpConfirmStep, origin: String)? {
        if case .send(let step, let origin) = self { return (step, origin) }
        return nil
    }
}

/// The second tap. Only an answer naming the open step of this surface, given after its double-tap
/// guard and within its lifetime, among the choices it offers, while the surface still shows the
/// captured target (`shownOrigin`; nil: not checked), sends anything, and always to that target.
public func cpPendingConfirmAnswer(_ record: CpPendingConfirm?, surface: CpConfirmSurface, token: String,
                                   answer: CpConfirmAnswer, now: Date,
                                   shownOrigin: String? = nil) -> CpPendingConfirmOutcome {
    guard let record, record.surface == surface, !token.isEmpty, record.token == token else { return .notCurrent }
    guard cpPendingConfirmLive(record, now: now) else { return .expired }
    if case .choose = answer, now.timeIntervalSince(record.openedAt) < CP_PENDING_CONFIRM_MIN_ANSWER_SECONDS {
        return .tooSoon
    }
    if let shownOrigin, shownOrigin != record.origin { return .cardChanged }
    switch answer {
    case .cancel: return .cancelled
    case .choose(let step):
        guard record.content.choices.contains(where: { $0.step == step }) else { return .notCurrent }
        return .send(step, origin: record.origin)
    }
}

// MARK: - Buttons

/// One button of a drawn step.
public struct CpPendingConfirmButton: Equatable, Sendable {
    public let title: String
    public let answer: CpConfirmAnswer
    /// Android's dangerous button (Leave, Stop).
    public let destructive: Bool
    /// A choice drawn as the plain grey key (Join's "Join" beside "Auto-run").
    public let quiet: Bool
    /// An answer that sends something (Cancel / Not yet only close the step).
    public var isChoice: Bool { answer != .cancel }
    /// The key drawn in ChargePoint's orange: a choice that is neither quiet nor destructive (Leave
    /// and Stop are plain in the alert colour; Cancel / Not yet and a quiet choice are plain).
    public var isPrimary: Bool { isChoice && !quiet && !destructive }
}

/// The sheet's buttons in the sheet's order: Join's and Snooze's options then Cancel, else Cancel
/// (Not yet) beside the confirming button.
public func cpPendingConfirmButtons(_ content: CpConfirmContent) -> [CpPendingConfirmButton] {
    let cancel = CpPendingConfirmButton(title: content.cancelTitle, answer: .cancel, destructive: false, quiet: false)
    let choices = content.choices.map {
        CpPendingConfirmButton(title: $0.title, answer: .choose($0.step), destructive: $0.destructive, quiet: $0.quiet)
    }
    return content.listsChoices ? choices + [cancel] : [cancel] + choices
}

// MARK: - The record's store

/// The App Group record of one surface's step, read, checked and cleared in one place: what the
/// intents and the widget timeline use (`CpPendingConfirmStore` gives it the App Group defaults).
public struct CpPendingConfirmBook: Sendable {
    public let load: @Sendable (CpConfirmSurface) -> CpPendingConfirm?
    public let save: @Sendable (CpPendingConfirm) throws -> Void
    public let clear: @Sendable (CpConfirmSurface) -> Void

    public init(load: @escaping @Sendable (CpConfirmSurface) -> CpPendingConfirm?,
                save: @escaping @Sendable (CpPendingConfirm) throws -> Void,
                clear: @escaping @Sendable (CpConfirmSurface) -> Void) {
        self.load = load; self.save = save; self.clear = clear
    }

    /// The step to draw on `surface`; a step that has run out or whose target changed is closed.
    public func shown(_ surface: CpConfirmSurface, now: Date, offered: Set<String>? = nil,
                      shownOrigin: String? = nil) -> CpPendingConfirm? {
        guard let record = load(surface) else { return nil }
        if let live = cpPendingConfirmShown(record, surface: surface, now: now, offered: offered, shownOrigin: shownOrigin) {
            return live
        }
        if !cpPendingConfirmLive(record, now: now) || (shownOrigin.map { $0 != record.origin } ?? false) { clear(surface) }
        return nil
    }

    /// A tap on `surface`'s step: read, checked, and cleared before anything is sent when it is spent.
    public func answer(_ surface: CpConfirmSurface, token: String, answer: CpConfirmAnswer, now: Date,
                       shownOrigin: String? = nil) -> CpPendingConfirmOutcome {
        let outcome = cpPendingConfirmAnswer(load(surface), surface: surface, token: token, answer: answer, now: now,
                                             shownOrigin: shownOrigin)
        if outcome.spendsRecord { clear(surface) }
        return outcome
    }
}

// MARK: - The Live Activity's step

/// The buttons of the step `content` carries (`CpLiveContent.pendingStep`), with its token; nil when
/// it carries none, or one the activity cannot ask (no origin, an unknown key). The words are the
/// sheet's; only the buttons are drawn.
public func cpLiveStepButtons(_ content: CpLiveContent) -> (token: String, buttons: [CpPendingConfirmButton])? {
    guard let step = content.pendingStep, let kind = CpConfirmKind(rawValue: step.kind),
          [.accept, .snooze, .leave].contains(kind),
          let request = CpConfirmRequest(kind: kind, origin: content.origin, autoMode: nil) else { return nil }
    let words = cpConfirmContent(request, context: CpConfirmContext(site: content.site, address: "", chargers: 0,
                                 snoozesLeft: content.snoozesLeft, autoArmed: content.autoOn, charger: content.charger),
                                 now: Date(timeIntervalSince1970: 0))
    return (step.token, cpPendingConfirmButtons(words))
}
