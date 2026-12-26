import Foundation

/// The one alert a Lock of the card's still owes (Safety alerts, QA-234), kept for every process of Hearth's.
/// "Couldn't confirm" is with the system before the Lock is sent. A reading taken after the send decides it
/// instead. Whoever takes this record away tells the ending, so it is told once.
public struct LockSafetyCheck: Codable, Equatable, Sendable {
    public let operationID: String
    public let entityID: String
    /// The lock's own name, for the alert.
    public let name: String
    public private(set) var noticeAt: Date
    /// The first Lock left at this time, or may have. nil: nothing was sent.
    private(set) var sentAt: Date?
    /// The latest one did.
    private var lastSentAt: Date?
    /// Nothing more will be sent.
    var over = false
    /// Where its alert is with iOS. nil: a record from before QA-492, `LockSafetyText.alertID`.
    private var place: String?
    var noticeID: String { place ?? LockSafetyText.alertID }
    /// At most one: the earlier Lock's, still owed until this one has left or the door reads locked (QA-492).
    private var before: [LockSafetyCheck]?
    var earlier: LockSafetyCheck? { before?.first }
    /// iOS didn't take its alert, so it never stands in for the earlier Lock's.
    private var refused: Bool?
    var taken: Bool { refused != true }

    init(_ operation: AlarmOperation, name: String, now: Date, noticeID: String = LockSafetyText.alertID, earlier: LockSafetyCheck? = nil, taken: Bool = true) {
        refused = taken ? nil : true
        operationID = operation.id; entityID = operation.entityID; self.name = name
        place = noticeID; before = earlier.map { [$0] }
        noticeAt = now.addingTimeInterval(LockSafetyText.cantConfirmAfter)
        sentAt = operation.dispatchedAt; lastSentAt = operation.dispatchedAt
    }

    /// When the Alarm widget should read, to settle it before its alert.
    var readAt: Date { noticeAt.addingTimeInterval(-25) }

    /// A Lock leaves: the alert comes after the longest wait that can follow it.
    mutating func sends(now: Date) {
        sentAt = sentAt ?? now
        lastSentAt = now
        noticeAt = max(noticeAt, now.addingTimeInterval(LockSafetyText.afterSend))
    }

    /// Whether nothing left the phone, also if it was stopped after its claim.
    func nothingLeft(_ ending: LockSafetyEnding) -> Bool { ending == .notSent || (ending == .unknown && sentAt == nil) }
    func waits(_ ending: LockSafetyEnding) -> Bool { ending == .unknown && sentAt != nil }

    /// It has left, or may have: the earlier Lock's alert is no longer owed, if iOS has this one's.
    mutating func left() { over = true; if taken { before = nil } }

    /// What stays owed while a newer Lock hasn't left: this one's alert, or what was told or owed before it if nothing left here.
    func owed(besides operationID: String, told: Bool) -> LockSafetyCheck? {
        if self.operationID == operationID || ((sentAt == nil || !taken) && (earlier != nil || told)) { return earlier }
        var own = self
        own.before = nil
        return own
    }

    /// This one or the earlier one, whichever has its alert under `id`.
    func with(_ id: String) -> LockSafetyCheck? { noticeID == id ? self : earlier.flatMap { $0.noticeID == id ? $0 : nil } }

    /// What `reading` says. nil: nothing yet.
    func ending(_ reading: HaStateReading, now: Date) -> LockSafetyEnding? {
        // Never sent, and past its alert: nothing will be now, so someone else locked it.
        guard reading.checkedAt > lastSentAt ?? noticeAt,
              reading.checkedAt <= now.addingTimeInterval(widgetDispatchSkewTolerance),
              let door = alarmObservation(reading, entityID: entityID) else { return nil }
        if door.state == LockAction.lock.target { return .locked }
        guard let lastSentAt else { return nil }
        // By when it was read, never by the time now: a kept reading may be from before the door locked. The step or its
        // repeat may still run, or Home Assistant may not have it yet.
        guard reading.checkedAt >= lastSentAt.addingTimeInterval(LockSafetyText.failedAfter), over || reading.checkedAt >= noticeAt else { return nil }
        switch door.state {
        case "jammed": return .didntLock
        // Changed since, or no telling: it may have locked, and someone opened it.
        case "unlocked", "open": return door.lastChanged.map { $0 <= lastSentAt } == true ? .didntLock : nil
        default: return nil
        }
    }
}

public enum LockSafetyEnding: Equatable, Sendable {
    case locked
    /// A reading after the send shows it isn't locked.
    case didntLock
    /// Nor after the repeat.
    case wontLock
    /// Nothing left the phone: the card says so.
    case notSent
    /// Nothing says how it ended.
    case unknown
}

public struct LockSafetyAlert: Equatable, Sendable {
    public let title: String
    public let body: String
}

public enum LockSafetyText {
    /// From the tap: the step's 30 s window and 2 min.
    public static let cantConfirmAfter = WidgetProgressAction.lock.timing.deadline + garageCloseFollowUpFor
    /// From a send of the repeat, longer than all that can follow it.
    static let afterSend: TimeInterval = 120
    /// A door or panel that reads otherwise so long after the last send didn't do it.
    static let failedAfter = WidgetProgressAction.lock.timing.deadline
    /// How long a command waits for iOS to take the alert.
    public static let scheduleLimit = Duration.seconds(2)
    /// For every alert about the door not locking: a newer one replaces the older.
    public static let alertID = "safety-lock"
    /// For a Lock's while an earlier one's still has the other: that one stays until this Lock has left (QA-492).
    public static let secondID = "safety-lock-2"
    static func other(_ id: String) -> String { id == alertID ? secondID : alertID }

    public static func cantConfirm(_ name: String) -> LockSafetyAlert { LockSafetyAlert(title: "Couldn't confirm \(name) locked", body: "Check the door.") }
    public static func didntLock(_ name: String) -> LockSafetyAlert { LockSafetyAlert(title: "\(name) didn't lock", body: "Tap to check") }
    public static func wontLock(_ name: String) -> LockSafetyAlert { LockSafetyAlert(title: "\(name) won't lock", body: "Tap to check") }

    static func alert(_ ending: LockSafetyEnding, _ name: String) -> LockSafetyAlert? {
        switch ending {
        case .didntLock: didntLock(name)
        case .wontLock: wontLock(name)
        case .locked, .notSent, .unknown: nil
        }
    }
}

/// What Safety alerts have scheduled, by id: it goes when they are switched off. Not Goodnight's own notice, which
/// doesn't depend on them.
public func goesWithSafetyAlerts(_ identifier: String) -> Bool {
    [ArmSafetyText.alertID, LockSafetyText.alertID, LockSafetyText.secondID, GoodnightAlert.disarmID].contains(identifier) || identifier.hasPrefix(GarageSafetyText.unconfirmedPrefix)
}

/// Safety alerts show while Hearth is in the foreground too (their ids start "safety-").
public func houseSafetyAlertPresentsInForeground(_ identifier: String) -> Bool { identifier.hasPrefix("safety-") }

/// Runs `work` and waits for it, but no longer than `limit`: it then goes on by itself. An alert that iOS is slow
/// to take never holds a Lock, an Arm or a Disarm up.
public func waitAtMost(_ limit: Duration, _ work: @escaping @Sendable () async -> Void) async {
    let (ended, end) = AsyncStream<Void>.makeStream()
    Task { await work(); end.finish() }
    let timer = Task { try? await Task.sleep(for: limit); end.finish() }
    for await _ in ended {}
    timer.cancel()
}

extension AlarmOperation {
    /// A Lock whose check may still be saved: one that failed or wasn't answered still gets it, if iOS was slow.
    /// `told`: the lock's last told failure.
    func mayBeginLockCheck(told: ToldFailure?) -> Bool {
        stepAction == .lock && alertOver != true && told?.operationID != id && (pending || (dispatchedAt != nil && outcome != .notSent))
    }
}

/// Where the alert of Lock `operationID` goes: never where an earlier Lock's still is.
func lockNoticeID(_ operationID: String, _ check: LockSafetyCheck?, _ told: ToldFailure?) -> String {
    if let check, check.operationID == operationID { return check.noticeID }
    guard let kept = check?.owed(besides: operationID, told: told != nil)?.noticeID ?? told?.lockNoticeID else { return LockSafetyText.alertID }
    return LockSafetyText.other(kept)
}

extension HaCommandState {
    /// The door is locked, or its failure is told: that ends what an earlier Lock owed or told too.
    fileprivate mutating func end(_ check: LockSafetyCheck, _ ending: LockSafetyEnding, now: Date) {
        lockCheck = nil
        toldFailures?[check.entityID] = nil
        if LockSafetyText.alert(ending, check.name) != nil {
            told(check.operationID, check.entityID, target: LockAction.lock.target, now: now, noticeID: check.noticeID)
        }
    }

    /// A Lock after `operationID` whose check may still be saved.
    func newerLock(than operationID: String) -> AlarmOperation? {
        alarmOperation.flatMap { $0.id != operationID && lockCheck?.operationID != $0.id && $0.mayBeginLockCheck(told: toldFailures?[$0.entityID]) ? $0 : nil }
    }
}

extension HaStateStore {
    /// As `ifNoArmAlertIsDue`, for a Lock's under `id`.
    func ifNoLockAlertHas(_ id: String, besides operationID: String, _ take: () -> Void) throws {
        _ = try transactCommands { state -> (changed: Bool, value: Void) in
            let newer = state.newerLock(than: operationID).map { lockNoticeID($0.id, state.lockCheck, state.toldFailures?[$0.entityID]) }
            if state.lockCheck?.with(id) == nil, newer != id { take() }
            return (false, ())
        }
    }

    /// false: the Lock is over or replaced already. One that failed or wasn't answered still gets it, if iOS was slow.
    /// `noticeID`: where its alert is. What an earlier Lock owes stays with it (QA-492).
    func beginLockCheck(expectedScope: String, operationID: String, name: String, noticeID: String, taken: Bool, now: Date) throws -> Bool {
        try transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, let operation = state.alarmOperation, operation.id == operationID,
                  operation.mayBeginLockCheck(told: state.toldFailures?[operation.entityID]) else { return (false, false) }
            let told = state.toldFailures?[operation.entityID]
            state.lockCheck = LockSafetyCheck(operation, name: name, now: now, noticeID: noticeID,
                                              earlier: state.lockCheck?.owed(besides: operationID, told: told != nil), taken: taken)
            if told?.lockNoticeID == noticeID { state.toldFailures?[operation.entityID] = nil }   // the new alert has its place
            return (true, true)
        }.value
    }

    /// The repeat is about to send: when its alert is due now. nil: the check is gone.
    func lockCheckSends(expectedScope: String, operationID: String, now: Date) throws -> LockSafetyCheck? {
        try transactCommands { state -> (changed: Bool, value: LockSafetyCheck?) in
            guard state.scope == expectedScope, state.lockCheck?.operationID == operationID else { return (false, nil) }
            state.lockCheck?.sends(now: now)
            return (true, state.lockCheck)
        }.value
    }

    /// The step ended. The check as it was: it is this caller's to tell. `nil`: gone. Without an answer it waits for a later
    /// reading (`waits`). If nothing left, what an earlier Lock owes or has told is as before this one (QA-492).
    func endLockCheck(expectedScope: String, operationID: String, _ ending: LockSafetyEnding, now: Date = .now) throws -> LockSafetyCheck? {
        try transactCommands { state -> (changed: Bool, value: LockSafetyCheck?) in
            guard state.scope == expectedScope, let check = state.lockCheck, check.operationID == operationID else { return (false, nil) }
            if check.waits(ending) {
                state.lockCheck?.left()
                if check.taken { state.toldFailures?[check.entityID] = nil }
            } else if check.nothingLeft(ending) { state.lockCheck = check.earlier } else { state.end(check, ending, now: now) }
            return (true, check)
        }.value
    }

    func settleLockCheck(expectedScope: String, reading: HaStateReading, now: Date) throws -> (LockSafetyEnding, LockSafetyCheck)? {
        try transactCommands { state -> (changed: Bool, value: (LockSafetyEnding, LockSafetyCheck)?) in
            guard state.scope == expectedScope, let check = state.lockCheck, state.newerLock(than: check.operationID) == nil,
                  // Its repeat still runs and tells its own ending: the door may only pass "locked".
                  !(state.alarmOperation?.id == check.operationID && alarmRetryActive(state.alarmOperation, now: now)),
                  let ending = check.ending(reading, now: now) else { return (false, nil) }
            state.end(check, ending, now: now)
            return (true, (ending, check))
        }.value
    }

    func dropLockCheck(expectedScope: String) throws {
        _ = try transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope else { return (false, false) }
            state.lockCheck = nil
            if let lock = state.config?.lockId { state.toldFailures?[lock] = nil }
            // Its check may come late, if iOS is slow.
            if state.alarmOperation?.stepAction == .lock { state.alarmOperation?.alertOver = true }
            return (true, true)
        }
    }
}
