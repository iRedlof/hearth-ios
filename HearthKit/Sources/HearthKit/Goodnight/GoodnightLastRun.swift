import Foundation

/// The last Goodnight, for its page: whether the alarm is armed afterwards (QA-986). Safety alerts' notices are kept elsewhere.
public struct GoodnightLastRun: Codable, Equatable, Sendable {
    public let startedAt: Date
    /// What it said at its end, if its Arm surely wasn't sent or was refused.
    public let unarmed: String?
    /// It ended, and its Arm left, but nobody saw the alarm armed: it may be on.
    public let unconfirmed: Bool

    /// Without more it still runs, or iOS stopped it.
    public init(startedAt: Date, unarmed: String? = nil, unconfirmed: Bool = false) {
        self.startedAt = startedAt; self.unarmed = unarmed; self.unconfirmed = unconfirmed
    }

    /// The page shows it at most this long.
    static let shownFor: TimeInterval = 24 * 60 * 60

    /// The alarm read armed, in any mode, so soon after the start ends the note. Later it stays: that the house stood open must not be
    /// wiped out by somebody who arms when they leave in the morning.
    static let armedClearsFor: TimeInterval = 30 * 60

    func isCleared(by reading: HaStateReading, entityID: String) -> Bool {
        let after = reading.checkedAt.timeIntervalSince(startedAt)
        return after > 0 && after < Self.armedClearsFor && alarmObservation(reading, entityID: entityID)?.state.hasPrefix("armed") == true
    }

    /// What the page says; nil: nothing. `time`: how a time is written.
    public func note(now: Date, time: (Date) -> String) -> (title: String, detail: String)? {
        let age = now.timeIntervalSince(startedAt)
        guard age >= 0, age < Self.shownFor else { return nil }
        if let unarmed { return ("Goodnight didn't arm", time(startedAt) + " · " + unarmed) }
        // Without an end it is still running, for all anybody knows.
        guard unconfirmed || age >= ArmNoticeText.goodnightRun else { return nil }
        return (ArmNoticeText.cantConfirm.title, time(startedAt) + " · " + ArmNoticeText.cantConfirm.body)
    }
}

extension GoodnightResult {
    /// For the page; nil: nothing to note, the alarm is on or arming, or there is none.
    public func lastRun(startedAt: Date) -> GoodnightLastRun? {
        switch arm {
        case .noAlarm, .armed, .arming, .already: nil
        case .unknown: lastReadArmed ? nil : GoodnightLastRun(startedAt: startedAt, unconfirmed: true)
        case .refused, .notSent, .stopped, .unsure: GoodnightLastRun(startedAt: startedAt, unarmed: closing)
        }
    }
}
