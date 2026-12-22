import Foundation

/// A Disarm from the card within a minute of an Arm of Hearth's own (QA-206). It waits for that Arm's request
/// to end, 10 s at most, and is sent, once, even to a panel that reads disarmed: that may be from before the
/// Arm got there. Until a reading can tell, Goodnight's one notification waits to say so.
/// With no such Arm it changes nothing about the Disarm.
public final class CardDisarm: @unchecked Sendable {
    private static let interval: TimeInterval = 0.25

    private let store: HaStateStore
    private let alert: GoodnightAlert
    private let runs: GoodnightRunStore?
    private let home: String
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let lock = NSLock()
    private var last: String?
    private var metArm = false

    /// - Parameter home: the Home Assistant address, as Goodnight's check keeps it.
    public init(store: HaStateStore, alert: GoodnightAlert, runs: GoodnightRunStore?, home: String,
                now: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.store = store; self.alert = alert; self.runs = runs; self.home = home; self.now = now; self.sleep = sleep
    }

    /// Accepted by the store: no Arm of Hearth's leaves from here on.
    public func began() async { if let runs { await alert.disarmBegan(store: runs, now: now()) } }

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
        lock.withLock { metArm = true }
        if let runs { await alert.disarmFollows(arm, home: home, store: runs, now: now()) }
        return LateArm(mayLand: { [now] in arm.mayLand(now: now()) })
    }

    private func kept(_ entityID: String) -> HearthArm? {
        do { return try store.hearthArm(entityID) } catch { GoodnightAlert.log(error); return nil }
    }

    public func saw(_ reading: HaStateReading) {
        let state = alarmObservation(reading, entityID: reading.entityID)?.state
        lock.withLock { last = state }
    }

    /// Its request ended: only a reading from now on says how it went.
    public func sent() {
        lock.withLock { last = nil }
        if let runs { alert.disarmSent(store: runs, now: now()) }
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
        let (last, metArm) = lock.withLock { (self.last, self.metArm) }
        let end: GoodnightDisarm? = confirmed ? .off(now()) : last.flatMap { GoodnightDisarm.isOn($0) ? .on($0) : nil }
        await alert.disarmEnded(end, metArm: metArm, store: runs, now: now())
    }
}

/// An Arm of Hearth's own that the person's Disarm overtook, for `executeAlarmAction`.
public struct LateArm: Sendable {
    /// It may still arm a panel that reads disarmed now.
    let mayLand: @Sendable () -> Bool
}
