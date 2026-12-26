import Foundation

/// The one alert an Arm still owes (F-106x, QA-213, QA-233), kept for every process of Hearth's. "Couldn't
/// confirm the alarm armed" is with the system before the first send; the step, its retry or any later good
/// reading decides it instead. Whoever takes this record away tells the ending, so it is told once.
public struct ArmSafetyCheck: Codable, Equatable, Sendable {
    /// After the panel's own exit delay.
    static let slack: TimeInterval = 30
    /// For a panel that reports none, from the send.
    static let unknownDelay: TimeInterval = 120

    public let operationID: String
    public let entityID: String
    public let action: String
    /// When the first Arm was tapped, or its retry began: only later readings count.
    public let startedAt: Date
    public private(set) var noticeAt: Date
    private var delayKnown = false
    /// The retry has ended, so nothing more will be sent.
    var retryOver = false
    /// An Arm of this tap left the phone. One that never did is "wasn't sent", never "won't arm".
    fileprivate(set) var sent: Bool
    /// The first Arm's: no retry has begun. Only readings from after its send count.
    private(set) var first: Bool?
    private var sentAt: Date?
    /// The latest Arm of this tap left at this time.
    private var lastSentAt: Date?

    /// The first Arm's, before it is sent.
    init(first operation: AlarmOperation, now: Date) {
        self.init(operation, sent: operation.dispatchedAt != nil, after: nil, now: now)
        first = true
        sentAt = operation.dispatchedAt
    }

    /// The retry's. `earlier`: the first Arm's, whose alert this one moves, never to an earlier time.
    init(_ operation: AlarmOperation, sent: Bool, after earlier: ArmSafetyCheck?, now: Date) {
        self.sent = sent
        operationID = operation.id; entityID = operation.entityID; action = operation.action
        startedAt = now
        lastSentAt = operation.dispatchedAt
        noticeAt = now.addingTimeInterval(ArmSafetyText.cantConfirmAfter)
        if let earlier {
            noticeAt = max(noticeAt, earlier.noticeAt)
            delayKnown = earlier.delayKnown
            lastSentAt = earlier.lastSentAt ?? lastSentAt
        }
    }

    /// An Arm leaves, or may.
    mutating func leaves(now: Date) {
        sent = true
        lastSentAt = now
        if first == true {
            sentAt = now
            sends(now: now)
        }
    }

    /// It didn't leave after all (`leaves`): what was sent is as `before` it.
    mutating func stays(as before: ArmSafetyCheck) {
        sent = before.sent
        lastSentAt = before.lastSentAt
    }

    /// What to tell when the first Arm ended so. nil: nothing. Only a reading from after its tap, and not from the future, can say how the alarm is.
    func tells(_ ending: FirstArmEnding, _ reading: HaStateReading?, now: Date) -> ArmRetryEnding? {
        let seen = reading.flatMap { $0.checkedAt > startedAt && $0.checkedAt <= now.addingTimeInterval(widgetDispatchSkewTolerance) ? alarmObservation($0, entityID: entityID)?.state : nil }
        let panel = armEnding(seen, target: AlarmAction(rawValue: action)?.target ?? "")
        if ending == .left, sent, case .otherMode = panel { return panel }
        return [.armed, .left].contains(ending) || panel == .armed ? nil : .notArmed
    }

    /// When the Alarm widget should read, to settle it before its alert.
    var readAt: Date { noticeAt.addingTimeInterval(5 - Self.slack) }

    mutating func sends(now: Date) { noticeAt = max(noticeAt, now.addingTimeInterval(Self.unknownDelay)) }

    /// What `reading` says. A panel still arming only moves the alert, once, past its exit delay.
    mutating func settle(_ reading: HaStateReading, now: Date) -> ArmCheckResult {
        // Never sent, and past its alert: nothing will be now, so someone else armed it.
        let neverSent = first == true && sentAt == nil
        let since = first == true ? sentAt ?? noticeAt : max(startedAt, lastSentAt ?? startedAt)   // the retry's own send
        guard reading.checkedAt > since, reading.checkedAt <= now.addingTimeInterval(widgetDispatchSkewTolerance),
              let target = AlarmAction(rawValue: action)?.target,
              let panel = alarmObservation(reading, entityID: entityID) else { return .waiting }
        let ending = armEnding(panel.state, target: target)
        if neverSent, ending != .armed { return .waiting }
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
            // By when it was read, never by the time now: a kept reading may be from before the panel answered. The
            // retry may still send. And a change after the alert was due may be someone's own.
            guard retryOver || reading.checkedAt >= startedAt.addingTimeInterval(ArmSafetyText.cantConfirmAfter),
                  lastSentAt.map({ reading.checkedAt >= $0.addingTimeInterval(LockSafetyText.failedAfter) }) ?? true,
                  panel.lastChanged ?? reading.checkedAt <= noticeAt else { return .waiting }
            // Changed since the first Arm: it may have armed, and someone turned it off.
            if first == true, ending == .notArmed, panel.lastChanged ?? reading.checkedAt > since { return .waiting }
            return .ended(ending)
        }
    }
}

/// How the first Arm's own step ended, for its alert.
public enum FirstArmEnding: Equatable, Sendable {
    case armed
    /// Home Assistant refused it, and the panel read as off after that.
    case refused
    /// It changed nothing, and the panel isn't off: the card says how it is.
    case left
    /// Nothing left the phone: the card says so.
    case notSent
    /// No answer, or an error on the way.
    case unknown

    public init(_ error: any Error) {
        // It never proves that nothing was done (QA-193).
        if haAnswered401(error) { self = .unknown; return }
        self = switch widgetSendFailure(error) {
        case .notSent: .notSent
        case .refused: .refused
        case .refusedNotSent, .deliveryUnknown: .unknown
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

extension AlarmOperation {
    /// An Arm whose first check may still be saved. Also after its end, if iOS was slow: it was sent, and nothing else
    /// tells how it went. `told`: the panel's last told failure.
    func mayBeginFirstCheck(told: ToldFailure?) -> Bool {
        guard AlarmAction(rawValue: action)?.isArm == true, alertOver != true, told?.operationID != id else { return false }
        return pending || sendUncertain == true || (dispatchedAt != nil && notSent != true && left == nil)
    }
}

extension HaStateStore {
    /// Runs `cancel` unless an Arm's alert is still to come or a newer Arm may be putting its own up. The record stays locked
    /// meanwhile, so one that begins now schedules its alert after that (QA-478). `cancel` only asks iOS and doesn't wait.
    func ifNoArmAlertIsDue(besides operationID: String, _ cancel: () -> Void) throws {
        _ = try transactCommands { state -> (changed: Bool, value: Void) in
            let newer = state.alarmOperation.map { $0.id != operationID && $0.mayBeginFirstCheck(told: state.toldFailures?[$0.entityID]) } ?? false
            if state.armCheck == nil, !newer { cancel() }
            return (false, ())
        }
    }

    /// Before the first Arm is sent. false: it is over or replaced already.
    func beginFirstArmCheck(expectedScope: String, operationID: String, now: Date) throws -> Bool {
        try transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, let operation = state.alarmOperation, operation.id == operationID,
                  state.armCheck == nil, operation.mayBeginFirstCheck(told: state.toldFailures?[operation.entityID]) else { return (false, false) }
            state.armCheck = ArmSafetyCheck(first: operation, now: now)
            return (true, true)
        }.value
    }

    /// The first Arm ended. The check: this caller's to tell, with what (`tells`). nil: gone, the retry's, or it waits for
    /// a later reading.
    func endFirstArmCheck(expectedScope: String, operationID: String, _ ending: FirstArmEnding, now: Date = .now) throws -> (check: ArmSafetyCheck, tells: ArmRetryEnding?)? {
        try transactCommands { state -> (changed: Bool, value: (check: ArmSafetyCheck, tells: ArmRetryEnding?)?) in
            guard state.scope == expectedScope, var check = state.armCheck, check.operationID == operationID, check.first == true,
                  !(ending == .unknown && check.sent) else { return (false, nil) }
            if ending == .notSent { check.sent = false }   // its time ran out right at the send
            let tells = check.tells(ending, state.readings[check.entityID], now: now)
            state.end(check, armed: ending == .armed, toldAt: tells == nil ? nil : now)
            return (true, (check, tells))
        }.value
    }

    /// Before the failed Arm's step ends, so no other command can be in between. false: replaced already.
    /// `sent`: the failed Arm left the phone. `first`: its own check was begun before it. Gone, a Goodnight that arms
    /// took it, or a reading settled it.
    public func beginArmCheck(expectedScope: String, operationID: String, sent: Bool, first: Bool = false, now: Date = .now) throws -> Bool {
        try transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, let operation = state.alarmOperation, operation.id == operationID, operation.alertOver != true,
                  AlarmAction(rawValue: operation.action)?.isArm == true else { return (false, false) }
            let earlier = state.armCheck.flatMap { $0.operationID == operationID ? $0 : nil }
            guard !first || earlier != nil else { return (false, false) }
            state.armCheck = ArmSafetyCheck(operation, sent: sent, after: earlier, now: now)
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

    /// Right before the retry's Arm leaves: the check as it was. nil: it is gone, so the Arm may not.
    func armCheckLeaves(operationID: String, now: Date = .now) throws -> ArmSafetyCheck? {
        try transactCommands { state -> (changed: Bool, value: ArmSafetyCheck?) in
            guard let before = state.armCheck, before.operationID == operationID else { return (false, nil) }
            state.armCheck?.leaves(now: now)
            return (true, before)
        }.value
    }

    /// It didn't leave after all, as its time ran out right then (QA-395).
    func armCheckStays(as before: ArmSafetyCheck) throws {
        _ = try transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.armCheck?.operationID == before.operationID else { return (false, false) }
            state.armCheck?.stays(as: before)
            return (true, true)
        }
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
    public func endArmCheck(expectedScope: String, operationID: String, armed: Bool, now: Date = .now) throws -> ArmSafetyCheck? {
        try transactCommands { state -> (changed: Bool, value: ArmSafetyCheck?) in
            guard state.scope == expectedScope, let check = state.armCheck, check.operationID == operationID else { return (false, nil) }
            state.end(check, armed: armed, toldAt: armed ? nil : now)
            return (true, check)
        }.value
    }

    /// Any good reading of the panel may settle it.
    public func settleArmCheck(expectedScope: String, reading: HaStateReading, now: Date = .now) throws -> (result: ArmCheckResult, check: ArmSafetyCheck?) {
        try transactCommands { state -> (changed: Bool, value: (ArmCheckResult, ArmSafetyCheck?)) in
            guard state.scope == expectedScope, let before = state.armCheck else { return (false, (.waiting, nil)) }
            var check = before
            let result = check.settle(reading, now: now)
            if case .ended(let ending) = result {
                state.end(check, armed: ending == .armed, toldAt: ending == .armed ? nil : now)
                // Its step may still be closing. Kept, this reading takes the words it ends with (QA-394).
                if ending == .armed { state.keep(reading) }
            } else { state.armCheck = check }
            return (state.armCheck != before, (result, before))
        }.value
    }

    /// Another Arm of Hearth's, not from the card, takes over (Goodnight's).
    public func dropArmCheck(expectedScope: String) throws {
        _ = try transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope else { return (false, false) }
            state.armCheck = nil
            if let panel = state.config?.entityId { state.toldFailures?[panel] = nil }
            // Its check may come late, if iOS is slow.
            if let action = state.alarmOperation?.action, AlarmAction(rawValue: action)?.isArm == true { state.alarmOperation?.alertOver = true }
            return (true, true)
        }
    }
}

private extension HaCommandState {
    /// Armed after all: the card's "Couldn't confirm" for that Arm goes too.
    mutating func end(_ check: ArmSafetyCheck, armed: Bool, toldAt: Date?) {
        armCheck = nil
        if let toldAt { told(check.operationID, check.entityID, target: AlarmAction(rawValue: check.action)?.target, now: toldAt) }
        guard armed, let operation = alarmOperation, operation.id == check.operationID, !operation.pending else { return }
        alarmOperation = nil
        alarmRevision = UUID().uuidString
    }
}
