import Foundation

/// A Disarm from the card while an Arm of Hearth's own may be on its way (QA-206). It waits for that
/// request to end, 10 s at most, is sent even to a panel that reads disarmed, and is confirmed only by a
/// reading after both. If the panel stays armed, or nothing says, Goodnight's one notification tells it.
/// With no such Arm it changes nothing about the Disarm.
public final class CardDisarm: @unchecked Sendable {
    private static let interval: TimeInterval = 0.25

    private let store: HaStateStore
    private let alert: GoodnightAlert
    private let runs: GoodnightRunStore?
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let lock = NSLock()
    private var last: String?
    private var metArm = false

    public init(store: HaStateStore, alert: GoodnightAlert, runs: GoodnightRunStore?, now: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.store = store; self.alert = alert; self.runs = runs; self.now = now; self.sleep = sleep
    }

    /// Accepted by the store: no Arm of Hearth's leaves from here on.
    public func began() async { if let runs { await alert.disarmBegan(store: runs, now: now()) } }

    /// Waits for Hearth's own Arm to end. nil: none is on its way or lost, so the Disarm goes as always.
    /// `again` sends the Disarm a second time.
    public func lateArm(_ entityID: String, again: @escaping @Sendable (AlarmCommand) async throws -> Void) async throws -> LateArm? {
        guard var arm = kept(entityID) else { return nil }
        if arm.onItsWay(now: now()) {
            // Counted too: a clock set back while it waits can't make it longer.
            var looks = Int(HearthArm.expires / Self.interval)
            while looks > 0, arm.onItsWay(now: now()) {
                looks -= 1
                try await sleep(Self.interval)
                guard let later = kept(entityID) else { return nil }        // it never left
                arm = later
            }
            if arm.ending == .refused { return nil }
        } else if !arm.isLost(now: now()) { return nil }
        lock.withLock { metArm = true }
        return LateArm(isOver: { [self] in kept(entityID)?.isOver(now: now()) ?? true },
                       again: { [self] in try await again($0); sent() })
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

    public func ended(confirmed: Bool) async {
        let (last, metArm) = lock.withLock { (self.last, self.metArm) }
        let end: GoodnightDisarm? = confirmed ? .off(now()) : last.flatMap { GoodnightDisarm.isOn($0) ? .on($0) : nil }
        await alert.disarmEnded(end, metArm: metArm, store: runs, now: now())
    }
}

/// An Arm of Hearth's own that the person's Disarm overtook, for `executeAlarmAction`.
public struct LateArm: Sendable {
    /// Its request has ended: a reading that starts now is newer.
    let isOver: @Sendable () -> Bool
    let again: @Sendable (AlarmCommand) async throws -> Void
}
