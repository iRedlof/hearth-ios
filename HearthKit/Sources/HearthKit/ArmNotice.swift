import Foundation

// "The alarm didn't arm" (QA-713). iOS holds a timed "Couldn't confirm the alarm armed" before the Arm
// is sent, so it comes even if iOS stops Hearth. What Hearth learns later takes it back or replaces it.

/// The notice an accepted Arm owes. Kept apart from the command, which a success clears and a Lock tap replaces.
public struct ArmNotice: Codable, Equatable, Sendable {
    public enum Decision: String, Codable, Sendable { case silent, wontArm, notSent }

    public let operationID: String
    public let entityID: String
    public private(set) var action: String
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
    /// Goodnight's: whether its run still goes on. nil: a card's Arm.
    public private(set) var goodnightRuns: Bool?
    /// Goodnight's: taken back from iOS, because the alarm read armed before this Goodnight's own Arm left. It is still owed: should
    /// somebody disarm and the run then fail, that is told.
    public private(set) var withdrawn: Bool?
    /// When the reading came that withdrew it: only a "disarmed" from after that brings it back.
    public private(set) var armedReadAt: Date?
    /// Goodnight's: somebody disarmed then, before its Arm left. An "armed" read before that says nothing any more.
    public private(set) var disarmedAt: Date?
    /// That Disarm still runs. It stores its own look before it sends, which still says armed.
    public private(set) var disarmRuns: Bool?
    /// Goodnight's: its Arm was held back, and this is what it says then.
    public private(set) var stop: GoodnightStop?

    init(_ operation: AlarmOperation, exitDelay: TimeInterval?) {
        operationID = operation.id; entityID = operation.entityID; action = operation.action
        startedAt = operation.startedAt
        dueAt = startedAt.addingTimeInterval(max(ArmNoticeText.after, (exitDelay ?? 0) + ArmNoticeText.afterExitDelay))
    }

    /// Goodnight's, from the start of its run: its Arm comes later, after the garages, lights and lock.
    init(goodnight id: String, entityID: String, action: String, startedAt: Date, exitDelay: TimeInterval?) {
        operationID = id; self.entityID = entityID; self.action = action
        self.startedAt = startedAt; goodnightRuns = true
        dueAt = startedAt.addingTimeInterval(GoodnightRuntime.armLimit
            + max(ArmNoticeText.after, (exitDelay ?? 0) + ArmNoticeText.afterExitDelay))
    }

    /// Its own for every Arm: an old one's late cancel never takes a newer one's.
    var isGoodnight: Bool { goodnightRuns != nil }
    public var id: String { (isGoodnight ? ArmNoticeText.goodnightPrefix : ArmNoticeText.idPrefix) + operationID }

    func sent(at date: Date, reading: HaStateReading?, action: String? = nil) -> ArmNotice {
        var next = self
        next.sentAt = date
        next.withdrawn = nil
        if let action { next.action = action }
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
    func withdrawing(armedReadAt: Date?) -> ArmNotice {
        var next = self
        next.withdrawn = true
        next.armedReadAt = armedReadAt
        return next
    }
    /// iOS gets it again, for its old time. `read`: the alarm's last reading, which may have brought it back.
    func plannedAgain(read: Date?) -> ArmNotice {
        var next = self
        next.withdrawn = nil
        if !isDisarmedSinceArmed { next.disarmedAt = read ?? disarmedAt }
        return next
    }
    /// So long after Goodnight's start a withdrawn one can still come back. Later somebody has only got up and disarmed.
    func canComeBack(at now: Date) -> Bool { now < startedAt.addingTimeInterval(GoodnightRuntime.followedFor) }
    /// A Disarm of the card's came after the "armed" that withdrew it.
    var isDisarmedSinceArmed: Bool { disarmedAt.map { $0 > armedReadAt ?? .distantPast } == true }
    /// Only a reading from after this says something about it.
    var countsFrom: Date { sentAt ?? disarmKnownAt ?? startedAt }
    /// From when on an "armed" means that somebody has armed again: from the Disarm's end on, and never while it runs.
    var disarmKnownAt: Date? { disarmRuns == true ? .distantFuture : disarmedAt }
    func disarmEnded(at end: Date?) -> ArmNotice {
        guard disarmRuns == true else { return self }
        var next = self
        next.disarmRuns = nil
        next.disarmedAt = [disarmedAt, end].compactMap { $0 }.max()
        return next
    }
    /// Goodnight's run is over. `leftAt`: when its Arm left, in case that couldn't be written then.
    func goodnightEnded(leftAt: Date?, action: String, stop: GoodnightStop? = nil) -> ArmNotice {
        var next = sentAt == nil ? leftAt.map { sent(at: $0, reading: nil, action: action) } ?? self : self
        next.goodnightRuns = false
        next.stop = stop
        return next
    }
    /// Goodnight still goes on, unless iOS stopped it: then this ends by itself.
    func runs(at now: Date) -> Bool { goodnightRuns == true && now < startedAt.addingTimeInterval(ArmNoticeText.goodnightRun) }
    /// A newer alarm command was accepted. A Goodnight that hasn't armed yet ends its notice itself, also
    /// when a Disarm stops it.
    func overtaken(at now: Date, byDisarm: Bool = false) -> ArmNotice {
        guard runs(at: now), sentAt == nil else { return deciding(.silent) }
        var next = self
        if byDisarm { next.disarmedAt = now; next.disarmRuns = true }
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
    /// Goodnight's Arm was held back because somebody disarmed, or nobody can say: an earlier "armed" means nothing then.
    case heldBack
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
    /// No card reading decides for so long after Goodnight's start, while its run goes on.
    static let goodnightRun: TimeInterval = 150
    public static let idPrefix = "safety-arm-"
    static let goodnightPrefix = idPrefix + "goodnight-"
    /// Only Goodnight's notice may come through a Focus: it is for the time when people sleep.
    public static func isTimeSensitive(_ id: String) -> Bool { id.hasPrefix(goodnightPrefix) }

    public static let cantConfirm = (title: "Couldn't confirm the alarm armed", body: "Check the alarm.")
    /// Goodnight's, planned before it has done anything: if iOS ends Hearth, nobody knows how far it came.
    static let cantConfirmGoodnight = (title: cantConfirm.title, body: "Check the alarm, doors and garage.")

    static func alreadyOn(_ state: String) -> String { "The alarm is already on: \(statusFor(state).title)." }

    public static func told(_ notice: ArmNotice) -> (title: String, body: String)? {
        switch notice.decision {
        case .wontArm:
            let modes = ["armHome": " (Home)", "armAway": " (Away)", "armNight": " (Night)"]
            return ("Home alarm won't arm" + (modes[notice.action] ?? ""), "Tap to check")
        case .notSent:
            if let stop = notice.stop, stop.isCertain { return (GoodnightStopText.title, stop.doors ?? GoodnightStopText.onlyAlarm) }
            if let doors = notice.stop?.doors { return (alarmNotSentTitle(notice.action), doors) }
            // Armed in another mode already: never read as "not armed".
            let armed = notice.seen.flatMap { $0.hasPrefix("armed") ? alreadyOn($0) : nil }
            return (alarmNotSentTitle(notice.action), armed ?? "Tap to check")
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

/// Seen last after an Arm, this owes no notice: armed as asked, arming, or going off.
func armSettled(_ state: String, asked: String?) -> Bool {
    state == asked || ["armed_custom_bypass", "arming", "triggered"].contains(state)
}

/// What a reading makes of the notice; nil: nothing certain, the timed one stays.
func armNoticeDecision(_ notice: ArmNotice, reading: HaStateReading?, now: Date) -> ArmNotice.Decision? {
    guard let reading, reading.checkedAt > notice.countsFrom,
          let panel = alarmObservation(reading, entityID: notice.entityID),
          let asked = AlarmAction(rawValue: notice.action)?.target else { return nil }
    // A Disarm stopped this Goodnight: that the alarm goes off doesn't say that it will be armed afterwards.
    if notice.stop?.isCertain == true, panel.state == "triggered" { return nil }
    // Another mode isn't what was asked for, and "pending" is an exit delay on some panels: neither settles it.
    // Goodnight's does: the house is armed.
    if armSettled(panel.state, asked: asked) || (notice.isGoodnight && panel.state.hasPrefix("armed")) { return .silent }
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
        // Goodnight's count from its Arm, and wait until a reading may decide.
        let from = notice.goodnightRuns == nil ? notice.startedAt : notice.sentAt ?? notice.startedAt
        let open = notice.runs(at: now) ? notice.startedAt.addingTimeInterval(ArmNoticeText.goodnightRun + 1) : now
        let first = max(from.addingTimeInterval(ArmNoticeText.firstReading), sure)
        let last = from.addingTimeInterval(ArmNoticeText.lastReading)
        return [first, last].map { max($0, open) }
    }
    return dates.filter { $0 > now }.min()
}

extension HaStateStore {
    /// Decides this Arm's notice at the end of its run. Returns it to the one caller that decided it. `seen`: the alarm as the run
    /// read it last, where the store doesn't know that. `offSeen`: when the run last read it disarmed. An Arm that was held back is judged only by
    /// a reading from after the Disarm, the run's or the card's. `panel`: the last reading of a run that was stopped.
    public func endArmNotice(operationID: String, _ end: ArmNoticeEnd, seen: HaStateReading? = nil, offSeen: Date? = nil,
                             panel: HaStateReading? = nil, now: Date = .now) throws -> ArmNotice? {
        var panelState: String?
        return try decideArmNotices(with: { readings, notices in
            if let panel {
                var newest = readings
                newest.take(panel)
                panelState = newest[panel.entityID].flatMap { alarmObservation($0, entityID: panel.entityID) }?.state
            }
            // Held back: the run's own last look may have been asked before that Disarm and answered after it.
            guard end == .heldBack else { readings.take(seen); return }
            let since = [offSeen, notices.first { $0.operationID == operationID }?.disarmKnownAt].compactMap { $0 }.max()
            readings = readings.filter { reading in since.map { reading.value.checkedAt > $0 } == true }
        }) { notice, readings, _ in
            guard notice.operationID == operationID else { return nil }
            if end == .confirmed { return .silent }
            let isOwed = now < notice.dueAt || notice.withdrawn == true
            // Armed again since then: the doors Goodnight didn't get to are still to be looked at.
            if let stop = notice.stop, stop.isCertain, stop.doors != nil, isOwed { return .notSent }
            // "Disarm was used" while the siren sounds or in the entry delay could be read as "it is off". The planned notice stays.
            if notice.stop?.isCertain == true, panelState == "triggered" || panelState == "pending" { return nil }
            if let seen = armNoticeDecision(notice, reading: readings[notice.entityID], now: now) { return seen }
            guard isOwed else { return nil }
            if end == .notSent || end == .heldBack || notice.sentAt == nil { return .notSent }
            return end == .refused ? .wontArm : nil
        }.first
    }

    /// Decides owed notices from the readings kept now, never while the Arm's own run still looks. Only once Goodnight's Arm has left
    /// does "armed" decide at once.
    /// `seen`: the alarm as a Goodnight's run has just read it; it counts for every notice.
    public func settleArmNotices(seen: HaStateReading? = nil, now: Date = .now) throws -> [ArmNotice] {
        try decideArmNotices(with: { readings, _ in readings.take(seen) }) { notice, readings, running in
            guard running != notice.operationID else { return nil }
            if notice.withdrawn == true, !notice.canComeBack(at: now) { return .silent }
            let reading = readings[notice.entityID]
            if notice.runs(at: now) { return notice.sentAt != nil && readsArmed(notice, reading) ? .silent : nil }
            return armNoticeDecision(notice, reading: reading, now: now)
        }
    }

    /// The notices of a Goodnight whose Arm hasn't left, while the alarm reads armed: iOS mustn't show them. They stay owed.
    func withdrawArmNotices(seen: HaStateReading? = nil, now: Date = .now) throws -> [ArmNotice] {
        try transactCommands { state -> (changed: Bool, value: [ArmNotice]) in
            var readings = state.readings
            readings.take(seen)
            let ids = Set(state.armNotices.filter { notice in
                notice.decision == nil && notice.withdrawn != true && notice.sentAt == nil && notice.runs(at: now)
                    && readsArmed(notice, readings[notice.entityID])
            }.map(\.id))
            guard !ids.isEmpty else { return (false, []) }
            state.armNotices = state.armNotices.map { ids.contains($0.id) ? $0.withdrawing(armedReadAt: readings[$0.entityID]?.checkedAt) : $0 }
            return (true, state.armNotices.filter { ids.contains($0.id) })
        }.value
    }

    /// Withdrawn ones that iOS has to have again: the alarm reads disarmed, or a Disarm of the card's began.
    func planArmNoticesAgain(now: Date = .now) throws -> [ArmNotice] {
        try transactCommands { state -> (changed: Bool, value: [ArmNotice]) in
            let ids = Set(state.armNotices.filter { notice in
                guard notice.decision == nil, notice.withdrawn == true, notice.canComeBack(at: now) else { return false }
                guard !notice.isDisarmedSinceArmed else { return true }
                return state.readings[notice.entityID].map { reading in
                    reading.checkedAt > max(notice.countsFrom, notice.armedReadAt ?? .distantPast)
                        && ["disarmed", "disarming"].contains(alarmObservation(reading, entityID: notice.entityID)?.state)
                } == true
            }.map(\.id))
            guard !ids.isEmpty else { return (false, []) }
            state.armNotices = state.armNotices.map { ids.contains($0.id) ? $0.plannedAgain(read: state.readings[$0.entityID]?.checkedAt) : $0 }
            return (true, state.armNotices.filter { ids.contains($0.id) })
        }.value
    }

    /// Goodnight begins: older notices go, also of a Goodnight that iOS may have stopped, its own is owed. false: the alarm is another one by now.
    func beginGoodnightNotice(_ id: String, entityID: String, action: String, startedAt: Date) throws -> Bool {
        try transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.config?.entityId == entityID else { return (false, false) }
            let delay = state.readings[entityID].flatMap { alarmExitDelay($0.json) }
            state.armNotices = state.armNotices.map { $0.isGoodnight ? $0.deciding(.silent) : $0.overtaken(at: startedAt) }
                + [ArmNotice(goodnight: id, entityID: entityID, action: action, startedAt: startedAt, exitDelay: delay)]
            state.goodnightStopped = nil        // the one before is no longer what matters
            return (true, true)
        }.value
    }

    func changeGoodnightNotice(_ id: String, _ change: (ArmNotice) -> ArmNotice) throws {
        _ = try transactCommands { state -> (changed: Bool, value: Bool) in
            let next = state.armNotices.map { $0.operationID == id && $0.decision == nil ? change($0) : $0 }
            guard next != state.armNotices else { return (false, false) }
            state.armNotices = next
            state.disarmRevisions = nil     // a Disarm from a card before Goodnight's Arm isn't meant for it
            return (true, true)
        }
    }

    /// Safety alerts were switched off. Goodnight's doesn't depend on them.
    public func silenceArmNotices() throws -> [ArmNotice] { try decideArmNotices { notice, _, _ in notice.isGoodnight ? nil : .silent } }

    /// iOS knows the decision: nothing is owed any more.
    public func dropArmNotice(_ operationID: String) throws {
        _ = try transactCommands { state -> (changed: Bool, value: Bool) in
            let kept = state.armNotices.filter { $0.operationID != operationID }
            guard kept.count != state.armNotices.count else { return (false, false) }
            state.armNotices = kept
            return (true, true)
        }
    }

    private func decideArmNotices(with change: (inout [String: HaStateReading], [ArmNotice]) -> Void = { _, _ in },
                                  _ decide: (ArmNotice, [String: HaStateReading], _ running: String?) -> ArmNotice.Decision?)
        throws -> [ArmNotice] {
        try transactCommands { state -> (changed: Bool, value: [ArmNotice]) in
            let running = state.alarmOperation.flatMap { $0.pending ? $0.id : nil }
            var readings = state.readings
            change(&readings, state.armNotices)
            let decided = state.armNotices.compactMap { notice -> ArmNotice? in
                guard notice.decision == nil, let decision = decide(notice, readings, running) else { return nil }
                return notice.deciding(decision, reading: readings[notice.entityID])
            }
            guard !decided.isEmpty else { return (false, []) }
            state.armNotices = state.armNotices.map { old in decided.first { $0.operationID == old.operationID } ?? old }
            return (true, decided)
        }.value
    }
}

extension [String: HaStateReading] {
    /// Takes `reading`, unless there is a newer one of the same device.
    fileprivate mutating func take(_ reading: HaStateReading?) {
        guard let reading, self[reading.entityID].map({ $0.checkedAt <= reading.checkedAt }) ?? true else { return }
        self[reading.entityID] = reading
    }
}

/// The alarm read armed, in any mode, after this notice's Arm left or, before that, after its Goodnight began or somebody disarmed.
private func readsArmed(_ notice: ArmNotice, _ reading: HaStateReading?) -> Bool {
    guard notice.isGoodnight, let reading, reading.checkedAt > notice.countsFrom else { return false }
    return alarmObservation(reading, entityID: notice.entityID)?.state.hasPrefix("armed") == true
}

/// Keeps iOS's notices in step with the store's.
public struct ArmNoticeKeeper: Sendable {
    /// Safety alerts. Goodnight's notice is told without them too.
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
            for again in try store.planArmNoticesAgain() { Task { await plan(again, store) } }       // no command waits for these
            guard let found = try owed(operationID, store) else { return }
            notice = found
        } catch { failed(error); return }
        await plan(notice, store)
    }

    /// Hands iOS the timed notice, and waits at most `limit` for it.
    private func plan(_ notice: ArmNotice, _ store: HaStateStore) async {
        let (taken, done) = AsyncStream.makeStream(of: Void.self)
        Task {
            do {
                let words = notice.isGoodnight ? ArmNoticeText.cantConfirmGoodnight : ArmNoticeText.cantConfirm
                try await add(notice.id, words.title, words.body,
                              max(1, notice.dueAt.timeIntervalSinceNow))
                // iOS may answer long after the Arm: by then it may not be owed any more. If the store can't say, it stays.
                let now = try owed(notice.operationID, store)
                if now == nil || now?.withdrawn == true { remove(notice.id, false) }
            } catch { failed(error) }
            done.finish()
        }
        let wait = Task { try await Task.sleep(for: .seconds(limit)); done.finish() }
        for await _ in taken {}
        wait.cancel()
    }

    /// Goodnight begins, nothing is asked or sent yet.
    func goodnightBegan(_ id: String, entityID: String, action: String, at start: Date, store: HaStateStore) async {
        do { guard try store.beginGoodnightNotice(id, entityID: entityID, action: action, startedAt: start) else { return } }
        catch { failed(error); return }
        await began(id, store: store)
    }

    /// Right before Goodnight's Arm leaves. It leaves also when only this can't be written.
    func goodnightSends(_ id: String, action: String, at date: Date, reading: HaStateReading?, store: HaStateStore) {
        do {
            let isWithdrawn = try owed(id, store)?.withdrawn == true
            try store.changeGoodnightNotice(id) { $0.sent(at: date, reading: reading, action: action) }
            if isWithdrawn { Task { await began(id, store: store) } }      // the Arm doesn't wait for it
        } catch { failed(error) }
    }

    /// `seen`: the alarm as the run read it last. `stop`: what it says if its Arm was held back. `panel`: the
    /// last reading of the whole run.
    func goodnightEnded(_ id: String, _ end: ArmNoticeEnd, action: String, leftAt: Date?, seen: HaStateReading? = nil,
                        offSeen: Date? = nil, stop: GoodnightStop? = nil, panel: HaStateReading? = nil, store: HaStateStore) async {
        do { try store.noteGoodnightStop(id, stop) } catch { failed(error) }        // only the card's line depends on it
        do { try store.changeGoodnightNotice(id) { $0.goodnightEnded(leftAt: leftAt, action: action, stop: stop) } } catch { failed(error); return }
        await ended(id, end, seen: leftAt == nil ? seen : nil, offSeen: offSeen, panel: panel, store: store)
        // It counts for another Goodnight's notice too.
        if let seen, AlarmState.fromJson(seen.json)?.state.hasPrefix("armed") == true { await settle(store, seen: seen) }
    }

    /// The Arm's run ended. One that armed may have done so while a Goodnight still goes on.
    public func ended(_ operationID: String, _ end: ArmNoticeEnd, seen: HaStateReading? = nil, offSeen: Date? = nil, panel: HaStateReading? = nil,
                      store: HaStateStore) async {
        do { if let notice = try store.endArmNotice(operationID: operationID, end, seen: seen, offSeen: offSeen, panel: panel) { await tell(notice, store) } } catch { failed(error) }
        if end == .confirmed { await settle(store) }
    }

    /// A card reading is in.
    public func settle(_ store: HaStateStore, seen: HaStateReading? = nil) async {
        clean(store)
        do {
            for notice in try store.settleArmNotices(seen: seen) { await tell(notice, store) }
            for notice in try store.withdrawArmNotices(seen: seen) { remove(notice.id, false) }
            for notice in try store.planArmNoticesAgain() { await plan(notice, store) }
        } catch { failed(error) }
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
            if let words = ArmNoticeText.told(notice), notice.isGoodnight || enabled() {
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
