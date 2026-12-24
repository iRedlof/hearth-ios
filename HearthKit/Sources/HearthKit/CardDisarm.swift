import Foundation

/// A Disarm from the card within a minute of an Arm of Hearth's own (QA-206). It waits for that Arm's request
/// to end, 10 s at most, and is sent, once, even to a panel that reads disarmed: that may be from before the
/// Arm got there. Until a reading can tell, Goodnight's one notification waits to say so.
/// With no such Arm it changes nothing about the Disarm. The same words come in a notification of its own if it fails or
/// iOS ends Hearth first (QA-224). That one goes only once a Goodnight has a check that tells it: iOS may end a run that
/// was going to.
/// The command never waits for a notification (QA-398). Known limit: if iOS stops Hearth after the Disarm left and before
/// iOS took its notification, a Disarm that failed is told only by the next reading, and an older one of Goodnight's may
/// show until then.
public final class CardDisarm: @unchecked Sendable {
    private static let interval: TimeInterval = 0.25

    private let store: HaStateStore
    private let alert: GoodnightAlert
    private let runs: GoodnightRunStore?
    private let home: String
    private let alone: Alone?
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let lock = NSLock()
    private var last: String?
    /// As last read before it went.
    private var first: String?
    private var gone = false
    private var metArm: HearthArm?
    /// Its own check, as put on record.
    private var own: GoodnightArmCheck?

    /// How long the Disarm's end waits for the notifications from before it, all together and from the tap on, so that none
    /// comes over the last one. The Disarm itself waits for none of them.
    var alertsHave = Duration.seconds(2)
    private var tappedAt: ContinuousClock.Instant?
    private var alerts: [Task<Void, Never>] = []

    /// Where a Disarm is told unless a Goodnight tells it: a notification and a record of its own.
    public struct Alone: Sendable {
        let entityID: String
        let alert: GoodnightAlert
        let runs: GoodnightRunStore
        public init(entityID: String, alert: GoodnightAlert, runs: GoodnightRunStore) {
            self.entityID = entityID; self.alert = alert; self.runs = runs
        }
    }

    /// - Parameters:
    ///   - home: the Home Assistant address, as Goodnight's check keeps it.
    ///   - safetyAlerts: the person's switch. Off, the Disarm has no notification of its own, as the card's other
    ///     alerts; the card says that it failed, and Goodnight's notification stays.
    public init(store: HaStateStore, alert: GoodnightAlert, runs: GoodnightRunStore?, home: String, alone: Alone? = nil, safetyAlerts: Bool = true,
                now: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.store = store; self.alert = alert; self.runs = runs; self.home = home; self.alone = safetyAlerts ? alone : nil; self.now = now; self.sleep = sleep
    }

    /// Accepted by the store: no Arm of Hearth's leaves from here on.
    public func began() {
        let own = alone.flatMap { $0.alert.recordDisarm($0.entityID, home: home, store: $0.runs, now: now()) }
        lock.withLock { self.own = own; tappedAt = .now }
        let goodnights = runs.map { alert.disarmBegan(store: $0, now: now()) } ?? .init()
        show(goodnights)
        if let alone, let own, !goodnights.tells { put { [now] in await alone.alert.schedule(own, alone.runs, now: now()) } }
    }

    /// A Goodnight's: the Disarm's own goes once iOS has that one, or has been given its time.
    private func show(_ goodnights: GoodnightAlert.Recorded) {
        let own = lock.withLock { self.own }
        put { [alone, now] in
            await goodnights.show()
            if goodnights.tells, let alone, let own { await alone.alert.superseded(own, store: alone.runs, now: now()) }
        }
    }

    private func put(_ work: @escaping @Sendable () async -> Void) {
        let task = Task { await work() }
        lock.withLock { alerts.append(task) }
    }

    private func alertsTaken() async {
        let (tappedAt, alerts) = lock.withLock { (self.tappedAt, self.alerts) }
        guard let tappedAt else { return }
        let left = alertsHave - tappedAt.duration(to: .now)
        if left > .zero { await waitAtMost(left) { for alert in alerts { await alert.value } } }
    }

    /// Waits for Hearth's own Arm to end. nil: none can still arm the panel, so the Disarm goes as always.
    public func lateArm(_ entityID: String) async throws -> LateArm? {
        for given in lock.withLock({ self.alerts }) { await given.value }
        // Counted too: a clock set back while it waits can't make it longer.
        let most = Int(HearthArm.expires / Self.interval)
        var looks = most
        while looks > 0, kept(entityID)?.onItsWay(now: now()) == true {
            looks -= 1
            try await sleep(Self.interval)
        }
        // One it waited for counts whatever the clock says now.
        guard let arm = kept(entityID), arm.mayLand(now: now()) || (looks < most && arm.ending != .refused) else { return nil }
        lock.withLock { metArm = arm }
        // Told by the Goodnight's own check now, or by the Disarm's with the time that Arm may still take.
        let goodnights = runs.map { alert.disarmFollows(arm, home: home, store: $0, now: now()) } ?? .init()
        show(goodnights)
        if let alone, !goodnights.tells { put(alone.alert.disarmFollows(arm, home: home, alone: true, store: alone.runs, now: now()).show) }
        return LateArm(mayLand: { [now] in arm.mayLand(now: now()) })
    }

    private func kept(_ entityID: String) -> HearthArm? {
        do { return try store.hearthArm(entityID) } catch { GoodnightAlert.log(error); return nil }
    }

    public func saw(_ reading: HaStateReading) {
        let state = alarmObservation(reading, entityID: reading.entityID)?.state
        lock.withLock {
            last = state
            if !gone { first = state }
        }
    }

    /// Its request ended: only a reading from now on says how it went.
    public func sent() {
        let before = lock.withLock { last = nil; gone = true; return first }
        if let runs { alert.disarmSent(before: before, store: runs, now: now()) }
        if let alone { alone.alert.disarmSent(before: before, store: alone.runs, now: now()) }
    }

    /// Its request left and failed. Unless Home Assistant plainly refused it, it may have worked: after a 401, no
    /// answer, or when it was cancelled. Then the reading from before it says nothing now.
    public func failed(_ error: any Error) {
        if case .refused = widgetSendFailure(error), !haAnswered401(error) { return }
        sent()
    }

    /// The last reading says disarmed, and it wasn't enough to confirm it: it didn't fail either.
    public var readsDisarmed: Bool { lock.withLock { last == AlarmAction.disarm.target } }

    public func ended(confirmed: Bool) async {
        let (last, before, arm, recorded) = lock.withLock { (self.last, self.first, self.metArm, self.own != nil) }
        let end: GoodnightDisarm? = confirmed ? .off(now())
            : last.flatMap { GoodnightDisarm.isOn($0) ? .on($0, before: before, at: now()) : nil }
        // On record at once: a Goodnight that ends while the last notification waits its turn tells this, not that it failed to arm.
        if let end, let runs { alert.disarmRead(end, store: runs) }
        await alertsTaken()
        let teller = await alert.disarmEnded(end, after: recorded ? nil : arm, store: runs, now: now())
        guard let alone else { return }
        switch (end, teller) {
        case (.off, _), (_, .nobody): await alone.alert.disarmEnded(end, after: nil, store: alone.runs, now: now())
        case (_, .told): await alone.alert.superseded(store: alone.runs, now: now())
        case (_, .runGoing): await alone.alert.disarmWaits(end, store: alone.runs, now: now())
        }
    }
}

/// An Arm of Hearth's own that the person's Disarm overtook, for `executeAlarmAction`.
public struct LateArm: Sendable {
    /// It may still arm a panel that reads disarmed now.
    let mayLand: @Sendable () -> Bool
}
