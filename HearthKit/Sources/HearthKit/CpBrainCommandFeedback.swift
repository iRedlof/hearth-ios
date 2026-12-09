import Foundation

/// The command the card is showing in brain mode: running ("Accepting…"), or how it failed
/// ("Didn't accept" and why). Kept in the App Group beside the brain's answer, so the app, the
/// widget and the Live Activity's intents all draw the same feedback.
public struct CpBrainCommandFeedback: Codable, Sendable, Equatable {
    /// How long a failure stays on the card.
    public static let failureShownFor: TimeInterval = 5 * 60
    /// A command still running after this was lost with its process: it reads as the timeout.
    public static let pendingFor: TimeInterval = CpBrainCommandRun.ackWindow + 5

    public let scope: String
    /// The phone's name for the command (`CpBrainCommandRequest.feedbackName`).
    public let command: String
    public let requestId: String
    public let startedAt: Date
    /// Set when the command ended; nil while it runs.
    public let endedAt: Date?
    /// The failure line; nil while running or once done.
    public let failure: String?
    public let done: Bool

    /// How the brain's `requests` row says this command ended; self when it is not there or still
    /// running. A command the phone gave up on (a timeout, a lost answer) is settled this way. One
    /// that already ended any other way is final, so a later read never moves its time.
    func settled(by data: Data, at date: Date) -> CpBrainCommandFeedback {
        if endedAt != nil, failure != CpBrainCommandText.timeout { return self }
        return switch CpBrainRequestRow.outcome(of: requestId, in: data) {
        case nil, .running?: self
        case .finished?: ended(.done, at: date)
        case .ended(let note)?: ended(.failed(CpBrainRequestRow.ownerLine(note)), at: date)
        }
    }

    func ended(_ result: CpBrainCommandResult, at date: Date) -> CpBrainCommandFeedback {
        let failure: String? = if case .failed(let line) = result { line } else { nil }
        return CpBrainCommandFeedback(scope: scope, command: command, requestId: requestId, startedAt: startedAt,
                                      endedAt: date, failure: failure, done: result == .done)
    }

    /// The card with this command's state drawn on it, as the phone's own commands are
    /// (`cpApplyingOperation`); the card unchanged once the feedback has had its time.
    public func applied(to display: CpSnapshot, now: Date) -> CpSnapshot {
        if done { return display }
        if let failure, let endedAt {
            guard now.timeIntervalSince(endedAt) < Self.failureShownFor else { return display }
            return cpApplyingOperation(display, operation(error: failure), now: now)
        }
        let age = now.timeIntervalSince(startedAt)
        if age < Self.pendingFor { return cpApplyingOperation(display, operation(error: nil), now: now) }
        guard age < Self.pendingFor + Self.failureShownFor else { return display }
        return cpApplyingOperation(display, operation(error: CpBrainCommandText.timeout), now: now)
    }

    private func operation(error: String?) -> CpOperation {
        CpOperation(command: command, startedAt: startedAt, error: error, id: UUID(uuidString: requestId) ?? UUID())
    }
}

/// The App Group record of the last brain command (`CpBrainCommandFeedback`).
public struct CpBrainCommandFeedbackStore: Sendable {
    public static let recordName = "cp-brain-command"
    public static let maximumBytes = 8 * 1024

    private let storage: any CpBrainModeStorage

    public init(storage: any CpBrainModeStorage) { self.storage = storage }

    /// This account's last command, unless it is done; nil when there is none.
    public func current(scope: String) -> CpBrainCommandFeedback? {
        guard let data = try? storage.read(),
              let record = try? JSONDecoder().decode(CpBrainCommandFeedback.self, from: data),
              record.scope == scope, !record.done,
              record.startedAt.timeIntervalSinceReferenceDate.isFinite else { return nil }
        return record
    }

    /// A command is being sent: it takes the place of any earlier one.
    public func begin(scope: String, command: String, requestId: String, at date: Date) throws {
        let record = CpBrainCommandFeedback(scope: scope, command: command, requestId: requestId, startedAt: date,
                                            endedAt: nil, failure: nil, done: false)
        try storage.update { _ in try JSONEncoder().encode(record) }
    }

    /// Brings the showing command in line with a brain answer (`settled(by:at:)`): one the phone
    /// timed out on but the brain finished is cleared, and one it failed shows its note.
    public func reconcile(with data: Data, at date: Date) throws {
        try storage.update { stored in
            guard let stored, let record = try? JSONDecoder().decode(CpBrainCommandFeedback.self, from: stored),
                  !record.done else { return nil }
            let settled = record.settled(by: data, at: date)
            return settled == record ? nil : try JSONEncoder().encode(settled)
        }
    }

    /// A command ended. Only the command that is showing is changed; a later one keeps its place.
    public func finish(requestId: String, result: CpBrainCommandResult, at date: Date) throws {
        try storage.update { data in
            guard let data, let record = try? JSONDecoder().decode(CpBrainCommandFeedback.self, from: data),
                  record.requestId == requestId else { return nil }
            return try JSONEncoder().encode(record.ended(result, at: date))
        }
    }
}

/// The brain's card as Hearth on iPhone draws it in brain mode: its keys carry the brain origin
/// (so they are live, and go to the brain), keys and controls with no brain word are replaced,
/// and the running or failed command is drawn on it.
public enum CpBrainCard {
    /// `read`'s card for this account. A notice (no current view) is returned unchanged: it has
    /// nothing to act on.
    public static func actionable(_ read: CpBrainReadResult, scope: String, feedback: CpBrainCommandFeedback?,
                                  now: Date) -> CpSnapshot {
        guard read.failure == nil, read.state != nil else { return read.display }
        var display = read.display
        display.brainOrigin = CpBrainKeyOrigin(scope: scope, target: read.target).encoded
        // Stop has no brain word: the charger is managed in ChargePoint's own app.
        display.keys = display.keys.map { $0.command == "stop" ? CpKey(command: "open", label: cpOpenAppKeyLabel) : $0 }
        // The brain signs in to ChargePoint itself: never the phone's sign-in from the Auto pill.
        if display.autoControl == .signin { display.autoControl = .disabled }
        return feedback?.applied(to: display, now: now) ?? display
    }

    /// The origin a Live Activity drawn from `record` gives its keys; nil for an answer with no
    /// view, or with no offer named (its keys answer an offer, so without one they stay off).
    public static func keyOrigin(_ record: CpBrainViewRecord) -> String? {
        guard record.state != nil, let target = record.target else { return nil }
        return CpBrainKeyOrigin(scope: record.scope, target: target).encoded
    }
}

public extension CpSnapshot {
    /// Whether a key may be pressed as far as brain mode goes. Outside brain mode (no brain origin)
    /// always. In brain mode an offer key (accept, snooze, rejoin, still, done) needs the offer the
    /// card shows; without it the key stays off, as `CpCommandRoute` would refuse it.
    func brainKeyIsLive(_ command: String) -> Bool {
        guard let brainOrigin else { return true }
        guard let origin = CpBrainKeyOrigin.decode(brainOrigin) else { return false }
        guard let request = CpBrainCommandRequest.action(command), request.takesTarget else { return true }
        return origin.target != nil
    }
}
