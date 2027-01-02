import Foundation

/// The last Goodnight, for its page: whether the alarm is armed afterwards (QA-986). Safety alerts' notices are kept elsewhere.
public struct GoodnightLastRun: Codable, Equatable, Sendable {
    public let startedAt: Date
    /// What it said at its end, if its Arm surely wasn't sent or was refused.
    public let unarmed: String?
    /// It ended, and its Arm left, but nobody saw the alarm armed: it may be on.
    public let unconfirmed: Bool

    /// A Disarm stopped it: what it left, each until that is done.
    public private(set) var left: GoodnightLeft?

    /// Without more it still runs, or iOS stopped it.
    public init(startedAt: Date, unarmed: String? = nil, unconfirmed: Bool = false, left: GoodnightLeft? = nil) {
        self.startedAt = startedAt; self.unarmed = unarmed; self.unconfirmed = unconfirmed; self.left = left
    }

    /// The page shows it at most this long.
    static let shownFor: TimeInterval = 24 * 60 * 60

    /// What is left of the note once the alarm was read; nil: nothing. An alarm armed by hand doesn't lock a door.
    func afterAlarm(_ reading: HaStateReading, entityID: String) -> GoodnightLastRun? {
        guard isCleared(by: reading, entityID: entityID) else { return self }
        return left.flatMap { keeping($0.alarmArmed) }
    }

    /// The same once doors were read.
    func afterDoors(_ read: (_ id: String) -> (state: String, at: Date)?) -> GoodnightLastRun? {
        guard let left else { return self }
        return keeping(left.afterDoors(read))
    }

    private func keeping(_ left: GoodnightLeft) -> GoodnightLastRun? {
        guard !left.isDone else { return nil }
        var next = self
        next.left = left
        return next
    }

    /// The alarm read armed, in any mode, soon after the start ends the note. Later it stays: that the house stood open must not be
    /// wiped out by somebody who arms when they leave in the morning.
    func isCleared(by reading: HaStateReading, entityID: String) -> Bool {
        let after = reading.checkedAt.timeIntervalSince(startedAt)
        return after > 0 && after < GoodnightRuntime.followedFor && alarmObservation(reading, entityID: entityID)?.state.hasPrefix("armed") == true
    }

    /// What the page says; nil: nothing. `time`: how a time is written.
    public func note(now: Date, time: (Date) -> String) -> (title: String, detail: String)? {
        let age = now.timeIntervalSince(startedAt)
        guard age >= 0, age < Self.shownFor else { return nil }
        if let left { return (GoodnightStopText.title, time(startedAt) + " · " + left.words) }
        if let unarmed { return ("Goodnight didn't arm", time(startedAt) + " · " + unarmed) }
        // Without an end it is still running, for all anybody knows.
        guard unconfirmed || age >= ArmNoticeText.goodnightRun else { return nil }
        return (ArmNoticeText.cantConfirm.title, time(startedAt) + " · " + ArmNoticeText.cantConfirm.body)
    }
}

extension GoodnightResult {
    /// For the page; nil: nothing to note, the alarm is on or arming, or there is none. `home`: whose lock it was.
    public func lastRun(startedAt: Date, home: HaConfig? = nil, endedAt: Date = .now) -> GoodnightLastRun? {
        switch arm {
        case .stopped: GoodnightLastRun(startedAt: startedAt, unarmed: closing, left: GoodnightLeft(self, home: home, endedAt: endedAt))
        case .noAlarm, .armed, .arming, .already: nil
        case .unknown: lastReadArmed ? nil : GoodnightLastRun(startedAt: startedAt, unconfirmed: true)
        case .refused, .notSent, .unsure: GoodnightLastRun(startedAt: startedAt, unarmed: closing)
        }
    }
}
