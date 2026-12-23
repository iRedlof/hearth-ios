import Foundation

/// A Disarm from the card within a minute of an Arm of Hearth's own (QA-206). It waits for that Arm's request
/// to end, 10 s at most, and is sent, once, even to a panel that reads disarmed: that may be from before the
/// Arm got there. Until a reading can tell, Goodnight's one notification waits to say so.
/// With no such Arm it changes nothing about the Disarm, and the same words come in a notification of its own if it
/// fails or iOS ends Hearth first (QA-224).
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
    /// `alone` tells how it ends, not Goodnight.
    private var isAlone = false

    /// Where a Disarm that no Goodnight tells about is told: a notification and a record of its own.
    public struct Alone: Sendable {
        let entityID: String
        let alert: GoodnightAlert
        let runs: GoodnightRunStore
        public init(entityID: String, alert: GoodnightAlert, runs: GoodnightRunStore) {
            self.entityID = entityID; self.alert = alert; self.runs = runs
        }
    }

    /// - Parameter home: the Home Assistant address, as Goodnight's check keeps it.
    public init(store: HaStateStore, alert: GoodnightAlert, runs: GoodnightRunStore?, home: String, alone: Alone? = nil,
                now: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.store = store; self.alert = alert; self.runs = runs; self.home = home; self.alone = alone; self.now = now; self.sleep = sleep
    }

    /// Accepted by the store: no Arm of Hearth's leaves from here on.
    public func began() async {
        if let runs { await alert.disarmBegan(store: runs, now: now()) }
        guard let alone, !goodnightTells else { return }
        lock.withLock { isAlone = true }
        await alone.alert.disarmAlone(alone.entityID, home: home, store: alone.runs, now: now())
    }

    /// Not readable, it doesn't: two notifications are better than none.
    private var goodnightTells: Bool {
        do { return try runs?.tellsDisarm(now: now()) ?? false } catch { GoodnightAlert.log(error); return false }
    }

    /// Waits for Hearth's own Arm to end. nil: none can still arm the panel, so the Disarm goes as always.
    public func lateArm(_ entityID: String) async throws -> LateArm? {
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
        if let runs { await alert.disarmFollows(arm, home: home, store: runs, now: now()) }
        if let alone, lock.withLock({ isAlone }) {
            // Told by the Goodnight's own check now, or here with the time that Arm may still take.
            await alone.alert.superseded(store: alone.runs, now: now())
            if goodnightTells { lock.withLock { isAlone = false } }
            else { await alone.alert.disarmFollows(arm, home: home, store: alone.runs, now: now()) }
        }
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

    /// Its request left and failed. After a 401 it may have worked, so the reading from before it says nothing now.
    public func failed(_ error: any Error) { if haAnswered401(error) { sent() } }

    /// The last reading says disarmed, and it wasn't enough to confirm it: it didn't fail either.
    public var readsDisarmed: Bool { lock.withLock { last == AlarmAction.disarm.target } }

    public func ended(confirmed: Bool) async {
        let (last, before, arm) = lock.withLock { (self.last, self.first, self.metArm) }
        let end: GoodnightDisarm? = confirmed ? .off(now())
            : last.flatMap { GoodnightDisarm.isOn($0) ? .on($0, before: before, at: now()) : nil }
        let isAlone = lock.withLock { self.isAlone }
        await alert.disarmEnded(end, after: isAlone ? nil : arm, store: runs, now: now())
        if let alone, isAlone { await alone.alert.disarmEnded(end, after: arm, store: alone.runs, now: now()) }
    }
}

/// An Arm of Hearth's own that the person's Disarm overtook, for `executeAlarmAction`.
public struct LateArm: Sendable {
    /// It may still arm a panel that reads disarmed now.
    let mayLand: @Sendable () -> Bool
}
