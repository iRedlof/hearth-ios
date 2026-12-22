import Foundation

/// The one alert a failed Arm still owes (F-106x, QA-213), kept for every process of Hearth's. "Couldn't
/// confirm the alarm armed" is with the system from the start; the retry or any later good reading
/// decides it instead. Whoever takes this record away tells the ending, so it is told once.
public struct ArmSafetyCheck: Codable, Equatable, Sendable {
    /// After the panel's own exit delay.
    static let slack: TimeInterval = 30
    /// For a panel that reports none, from the send.
    static let unknownDelay: TimeInterval = 120

    public let operationID: String
    public let entityID: String
    public let action: String
    /// When the retry began: only later readings count.
    public let startedAt: Date
    public private(set) var noticeAt: Date
    private var delayKnown = false
    /// The retry has ended, so nothing more will be sent.
    var retryOver = false
    /// An Arm of this tap left the phone. One that never did is "wasn't sent", never "won't arm".
    var sent: Bool

    init(_ operation: AlarmOperation, sent: Bool, now: Date) {
        self.sent = sent
        operationID = operation.id; entityID = operation.entityID; action = operation.action
        startedAt = now
        noticeAt = now.addingTimeInterval(ArmSafetyText.cantConfirmAfter)
    }

    /// When the Alarm widget should read, to settle it before its alert.
    var readAt: Date { noticeAt.addingTimeInterval(5 - Self.slack) }

    mutating func sends(now: Date) { noticeAt = max(noticeAt, now.addingTimeInterval(Self.unknownDelay)) }

    /// What `reading` says. A panel still arming only moves the alert, once, past its exit delay.
    mutating func settle(_ reading: HaStateReading, now: Date) -> ArmCheckResult {
        guard reading.checkedAt > startedAt, reading.checkedAt <= now.addingTimeInterval(widgetDispatchSkewTolerance),
              let target = AlarmAction(rawValue: action)?.target,
              let panel = alarmObservation(reading, entityID: entityID) else { return .waiting }
        let ending = armEnding(panel.state, target: target)
        switch ending {
        case .armed, .triggered: return .ended(ending)
        case .unknown: return .waiting
        case .stillArming:
            // Once it has shown, it is never shown again.
            guard now < noticeAt, !delayKnown, let delay = alarmExitDelay(reading.json) else { return .waiting }
            delayKnown = true
            let due = reading.checkedAt.addingTimeInterval(delay + Self.slack)
            guard due > noticeAt else { return .waiting }
            noticeAt = due
            return .postponed(due)
        case .notArmed, .otherMode:
            // The retry may still send. And a change after the alert was due may be someone's own.
            guard retryOver || now >= startedAt.addingTimeInterval(ArmSafetyText.cantConfirmAfter),
                  panel.lastChanged ?? reading.checkedAt <= noticeAt else { return .waiting }
            return .ended(ending)
        }
    }
}

public enum ArmCheckResult: Equatable, Sendable {
    case waiting
    /// Its alert is due later than it was.
    case postponed(Date)
    /// The caller tells this ending; nobody else will.
    case ended(ArmRetryEnding)
}

/// The panel's exit delay in seconds, if it reports one: `exit_delay`, else `delay`.
public func alarmExitDelay(_ json: String) -> TimeInterval? {
    let row = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    let attributes = row?["attributes"] as? [String: Any] ?? [:]
    return ["exit_delay", "delay"].lazy.compactMap { (attributes[$0] as? NSNumber)?.doubleValue }.first { $0 > 0 && $0 <= 600 }
}

extension HaStateStore {
    /// Before the failed Arm's step ends, so no other command can be in between. false: replaced already.
    /// `sent`: the failed Arm left the phone.
    public func beginArmCheck(expectedScope: String, operationID: String, sent: Bool, now: Date = .now) throws -> Bool {
        try transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, let operation = state.alarmOperation, operation.id == operationID,
                  AlarmAction(rawValue: operation.action)?.isArm == true else { return (false, false) }
            state.armCheck = ArmSafetyCheck(operation, sent: sent, now: now)
            return (true, true)
        }.value
    }

    /// The retry is about to send again: the new due time, if that is later.
    public func armCheckSends(expectedScope: String, operationID: String, now: Date = .now) throws -> Date? {
        try transactCommands { state -> (changed: Bool, value: Date?) in
            guard state.scope == expectedScope, let before = state.armCheck, before.operationID == operationID else { return (false, nil) }
            var check = before
            check.sends(now: now)
            state.armCheck = check
            return check == before ? (false, nil) : (true, check.noticeAt)
        }.value
    }

    /// Right before the retry's Arm leaves. false: the check is gone, so it may not.
    func armCheckLeaves(operationID: String) throws -> Bool {
        try transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.armCheck?.operationID == operationID else { return (false, false) }
            state.armCheck?.sent = true
            return (true, true)
        }.value
    }

    /// The retry ended without an answer: any later reading may give it. false: the check is gone.
    @discardableResult
    public func armCheckRetryOver(expectedScope: String, operationID: String) throws -> Bool {
        try transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, state.armCheck?.operationID == operationID else { return (false, false) }
            state.armCheck?.retryOver = true
            return (true, true)
        }.value
    }

    /// The retry knows the ending. The check: it is this caller's to tell, once. nil: it is gone.
    public func endArmCheck(expectedScope: String, operationID: String, armed: Bool) throws -> ArmSafetyCheck? {
        try transactCommands { state -> (changed: Bool, value: ArmSafetyCheck?) in
            guard state.scope == expectedScope, let check = state.armCheck, check.operationID == operationID else { return (false, nil) }
            state.end(check, armed: armed)
            return (true, check)
        }.value
    }

    /// Any good reading of the panel may settle it.
    public func settleArmCheck(expectedScope: String, reading: HaStateReading, now: Date = .now) throws -> (result: ArmCheckResult, check: ArmSafetyCheck?) {
        try transactCommands { state -> (changed: Bool, value: (ArmCheckResult, ArmSafetyCheck?)) in
            guard state.scope == expectedScope, let before = state.armCheck else { return (false, (.waiting, nil)) }
            var check = before
            let result = check.settle(reading, now: now)
            if case .ended(let ending) = result { state.end(check, armed: ending == .armed) } else { state.armCheck = check }
            return (state.armCheck != before, (result, before))
        }.value
    }

    /// Another Arm of Hearth's, not from the card, takes over (Goodnight's).
    public func dropArmCheck(expectedScope: String) throws {
        _ = try transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, state.armCheck != nil else { return (false, false) }
            state.armCheck = nil
            return (true, true)
        }
    }
}

private extension HaCommandState {
    /// Armed after all: the card's "Couldn't confirm" for that Arm goes too.
    mutating func end(_ check: ArmSafetyCheck, armed: Bool) {
        armCheck = nil
        guard armed, let operation = alarmOperation, operation.id == check.operationID, !operation.pending else { return }
        alarmOperation = nil
        alarmRevision = UUID().uuidString
    }
}
