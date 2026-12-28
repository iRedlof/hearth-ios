import Foundation

// "The alarm didn't arm" (QA-713). iOS holds a timed "Couldn't confirm the alarm armed" before the Arm
// is sent, so it comes even if iOS stops Hearth. What Hearth learns later takes it back or replaces it.

/// The notice an accepted Arm owes. Kept apart from the command, which a success clears and a Lock tap replaces.
public struct ArmNotice: Codable, Equatable, Sendable {
    public enum Decision: String, Codable, Sendable { case silent, wontArm, notSent }

    public let operationID: String
    public let entityID: String
    public let action: String
    public let startedAt: Date
    public let dueAt: Date
    /// When the store let the Arm go; nil: it never left.
    public private(set) var sentAt: Date?
    /// The panel's last change as read before the send. Only the home's own times are compared, never with the phone's.
    public private(set) var changedBefore: Date?
    /// Written before iOS is told, so it is told once.
    public private(set) var decision: Decision?
    /// The panel as last read after the tap, when it was decided.
    public private(set) var seen: String?

    init(_ operation: AlarmOperation, exitDelay: TimeInterval?) {
        operationID = operation.id; entityID = operation.entityID; action = operation.action
        startedAt = operation.startedAt
        dueAt = startedAt.addingTimeInterval(max(ArmNoticeText.after, (exitDelay ?? 0) + ArmNoticeText.afterExitDelay))
    }

    /// Its own for every Arm: an old one's late cancel never takes a newer one's.
    public var id: String { ArmNoticeText.idPrefix + operationID }

    func sent(at date: Date, reading: HaStateReading?) -> ArmNotice {
        var next = self
        next.sentAt = date
        next.changedBefore = reading.flatMap { alarmObservation($0, entityID: entityID)?.lastChanged }
        return next
    }
    func deciding(_ decision: Decision, reading: HaStateReading? = nil) -> ArmNotice {
        guard self.decision == nil else { return self }
        var next = self
        next.decision = decision
        next.seen = reading.flatMap { $0.checkedAt > startedAt ? alarmObservation($0, entityID: entityID)?.state : nil }
        return next
    }
}

/// How the Arm's own run ended.
public enum ArmNoticeEnd: Sendable, Equatable {
    case confirmed
    /// Home Assistant said no.
    case refused
    /// Stopped by its dispatch deadline.
    case notSent
    /// Anything else: the last look decides, if it can.
    case open
}

public enum ArmNoticeText {
    public static let after: TimeInterval = 150
    static let afterExitDelay: TimeInterval = 45
    /// A slow panel gets this long after the send before "won't arm".
    static let settled: TimeInterval = 30
    /// The Arm waits at most this long for iOS to take the notice.
    public static let scheduleLimit: TimeInterval = 2
    /// The card's readings after the tap; the second comes once a stopped command has expired.
    static let firstReading: TimeInterval = 41, lastReading: TimeInterval = 91
    public static let idPrefix = "safety-arm-"

    public static let cantConfirm = (title: "Couldn't confirm the alarm armed", body: "Check the alarm.")

    public static func told(_ notice: ArmNotice) -> (title: String, body: String)? {
        switch notice.decision {
        case .wontArm:
            let modes = ["armHome": " (Home)", "armAway": " (Away)", "armNight": " (Night)"]
            return ("Home alarm won't arm" + (modes[notice.action] ?? ""), "Tap to check")
        case .notSent:
            // Armed in another mode already: never read as "not armed".
            let armed = notice.seen.flatMap { $0.hasPrefix("armed") ? statusFor($0).title : nil }
            return (alarmNotSentTitle(notice.action), armed.map { "The alarm is already on: \($0)." } ?? "Tap to check")
        case .silent, nil: return nil
        }
    }
}

/// The panel's exit delay in seconds, if it reports one.
func alarmExitDelay(_ json: String) -> TimeInterval? {
    guard let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
          let attributes = root["attributes"] as? [String: Any] else { return nil }
    return ["exit_delay", "delay"].lazy.compactMap { (attributes[$0] as? NSNumber)?.doubleValue }.first { $0 > 0 && $0 <= 600 }
}

/// Home Assistant's no to an Arm. A 401 or 408 proves nothing: an Arm may still have landed.
public func armRefused(_ error: Error) -> Bool {
    guard case .refused = widgetSendFailure(error), let code = (error as? HaError)?.code else { return false }
    return code != 401 && code != 408
}

/// What a reading makes of the notice; nil: nothing certain, the timed one stays.
func armNoticeDecision(_ notice: ArmNotice, reading: HaStateReading?, now: Date) -> ArmNotice.Decision? {
    guard let reading, reading.checkedAt > notice.sentAt ?? notice.startedAt,
          let panel = alarmObservation(reading, entityID: notice.entityID),
          let asked = AlarmAction(rawValue: notice.action)?.target else { return nil }
    // Another mode isn't what was asked for, and "pending" is an exit delay on some panels: neither settles it.
    if [asked, "armed_custom_bypass", "arming", "triggered"].contains(panel.state) { return .silent }
    // Once it was due it has been told. A panel that has changed since may have been arming, or someone was at the keypad.
    guard now < notice.dueAt, panel.state == "disarmed", let sent = notice.sentAt,
          reading.checkedAt.timeIntervalSince(sent) >= ArmNoticeText.settled,
          let before = notice.changedBefore, panel.lastChanged == before else { return nil }
    return .wontArm
}

/// When the card should read again for an owed notice; nil: no more.
func armNoticeReadAt(_ notices: [ArmNotice], now: Date) -> Date? {
    let owed = notices.filter { $0.decision == nil && now < $0.dueAt }
    let dates = owed.flatMap { (notice: ArmNotice) -> [Date] in
        // After a late send the first one waits, so that it can already say "won't arm".
        let sure = (notice.sentAt ?? notice.startedAt).addingTimeInterval(ArmNoticeText.settled + 1)
        let first = max(notice.startedAt.addingTimeInterval(ArmNoticeText.firstReading), sure)
        return [first, notice.startedAt.addingTimeInterval(ArmNoticeText.lastReading)]
    }
    return dates.filter { $0 > now }.min()
}

extension HaStateStore {
    /// Decides this Arm's notice at the end of its run. Returns it to the one caller that decided it.
    public func endArmNotice(operationID: String, _ end: ArmNoticeEnd, now: Date = .now) throws -> ArmNotice? {
        try decideArmNotices { notice, readings, _ in
            guard notice.operationID == operationID else { return nil }
            if end == .confirmed { return .silent }
            if let seen = armNoticeDecision(notice, reading: readings[notice.entityID], now: now) { return seen }
            guard now < notice.dueAt else { return nil }
            if end == .notSent || notice.sentAt == nil { return .notSent }
            return end == .refused ? .wontArm : nil
        }.first
    }

    /// Decides owed notices from the readings kept now, never while the Arm's own run still looks.
    public func settleArmNotices(now: Date = .now) throws -> [ArmNotice] {
        try decideArmNotices { notice, readings, running in
            running == notice.operationID ? nil : armNoticeDecision(notice, reading: readings[notice.entityID], now: now)
        }
    }

    /// Safety alerts were switched off.
    public func silenceArmNotices() throws -> [ArmNotice] { try decideArmNotices { _, _, _ in .silent } }

    /// iOS knows the decision: nothing is owed any more.
    public func dropArmNotice(_ operationID: String) throws {
        _ = try transactCommands { state -> (changed: Bool, value: Bool) in
            let kept = state.armNotices.filter { $0.operationID != operationID }
            guard kept.count != state.armNotices.count else { return (false, false) }
            state.armNotices = kept
            return (true, true)
        }
    }

    private func decideArmNotices(_ decide: (ArmNotice, [String: HaStateReading], _ running: String?) -> ArmNotice.Decision?)
        throws -> [ArmNotice] {
        try transactCommands { state -> (changed: Bool, value: [ArmNotice]) in
            let running = state.alarmOperation.flatMap { $0.pending ? $0.id : nil }
            let decided = state.armNotices.compactMap { notice -> ArmNotice? in
                guard notice.decision == nil, let decision = decide(notice, state.readings, running) else { return nil }
                return notice.deciding(decision, reading: state.readings[notice.entityID])
            }
            guard !decided.isEmpty else { return (false, []) }
            state.armNotices = state.armNotices.map { old in decided.first { $0.operationID == old.operationID } ?? old }
            return (true, decided)
        }.value
    }
}

/// Keeps iOS's notices in step with the store's.
public struct ArmNoticeKeeper: Sendable {
    let enabled: @Sendable () -> Bool
    /// Hands iOS a notice, now or in so many seconds, and returns once iOS has it.
    let add: @Sendable (_ id: String, _ title: String, _ body: String, _ after: TimeInterval?) async throws -> Void
    /// Takes back a waiting notice; `shown`: one already on the screen too.
    let remove: @Sendable (_ id: String, _ shown: Bool) -> Void
    let failed: @Sendable (Error) -> Void
    let limit: TimeInterval

    public init(enabled: @escaping @Sendable () -> Bool,
                add: @escaping @Sendable (_ id: String, _ title: String, _ body: String, _ after: TimeInterval?) async throws -> Void,
                remove: @escaping @Sendable (_ id: String, _ shown: Bool) -> Void,
                failed: @escaping @Sendable (Error) -> Void, limit: TimeInterval = ArmNoticeText.scheduleLimit) {
        self.enabled = enabled; self.add = add; self.remove = remove; self.failed = failed; self.limit = limit
    }

    /// An alarm command was accepted, nothing is sent yet: older notices go, this Arm's is handed to iOS.
    public func began(_ operationID: String, store: HaStateStore) async {
        clean(store)
        let notice: ArmNotice
        do {
            guard let found = try owed(operationID, store) else { return }
            notice = found
        } catch { failed(error); return }
        let (taken, done) = AsyncStream.makeStream(of: Void.self)
        Task {
            do {
                try await add(notice.id, ArmNoticeText.cantConfirm.title, ArmNoticeText.cantConfirm.body,
                              max(1, notice.dueAt.timeIntervalSinceNow))
                // iOS may answer long after the Arm: by then it may not be owed any more. If the store can't say, it stays.
                if try owed(operationID, store) == nil { remove(notice.id, false) }
            } catch { failed(error) }
            done.finish()
        }
        let wait = Task { try await Task.sleep(for: .seconds(limit)); done.finish() }
        for await _ in taken {}
        wait.cancel()
    }

    /// The Arm's run ended.
    public func ended(_ operationID: String, _ end: ArmNoticeEnd, store: HaStateStore) async {
        do { if let notice = try store.endArmNotice(operationID: operationID, end) { await tell(notice, store) } } catch { failed(error) }
    }

    /// A card reading is in.
    public func settle(_ store: HaStateStore) async {
        clean(store)
        do { for notice in try store.settleArmNotices() { await tell(notice, store) } } catch { failed(error) }
    }

    public func switchedOff(_ store: HaStateStore) {
        do { _ = try store.silenceArmNotices() } catch { failed(error) }
        clean(store)
    }

    /// Finishes what an earlier process decided. One that was to be told keeps its timed notice: one too many, never none.
    public func clean(_ store: HaStateStore) {
        do {
            for notice in try store.snapshot().armNotices where notice.decision != nil {
                if notice.decision == .silent { remove(notice.id, true) }
                try store.dropArmNotice(notice.operationID)
            }
        } catch { failed(error) }
    }

    private func tell(_ notice: ArmNotice, _ store: HaStateStore) async {
        do {
            if let words = ArmNoticeText.told(notice), enabled() {
                // Shown first: showing one doesn't take back the waiting one with its id (QA-478).
                try await add(notice.id, words.title, words.body, nil)
                remove(notice.id, false)
            } else { remove(notice.id, true) }
            try store.dropArmNotice(notice.operationID)
        } catch { failed(error) }
    }

    private func owed(_ operationID: String, _ store: HaStateStore) throws -> ArmNotice? {
        try store.snapshot().armNotices.first { $0.operationID == operationID && $0.decision == nil }
    }
}
