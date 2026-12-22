import Foundation

/// The one Arm a Goodnight sent, or found arming (`sentAt`: when it was found).
public struct GoodnightArm: Sendable, Equatable {
    let entityID: String
    /// The state asked for: `armed_night` or `armed_home`.
    let target: String
    let sentAt: Date
    /// The panel's own exit delay, if it reports one.
    var exitDelay: TimeInterval?
}

/// An alarm still arming when its Goodnight ended (QA-206). Its notice is scheduled for after the exit
/// delay; a reading of Hearth's before or after that decides it. Kept for every process of Hearth's.
public struct GoodnightArmCheck: Codable, Sendable, Equatable {
    /// Words agreed for the notice: it says only that nothing confirmed it.
    static let words = "Couldn't confirm the alarm armed · Check again"
    static let slack: TimeInterval = 30
    static let unknownDelay: TimeInterval = 120
    /// A reading this long after the Arm can still show it didn't arm. Later, someone may have
    /// disarmed it since.
    static let tellsFor: TimeInterval = 600
    /// Older than this, no reading says anything about it.
    static let keptFor: TimeInterval = 12 * 3600

    /// The Home Assistant address, so another home's panel never settles it.
    let home: String
    let entityID: String
    let target: String
    let sentAt: Date
    let noticeAt: Date
    /// What else the run didn't do, when nobody saw its answer.
    var untold: String?
    /// Its notice has been counted as shown.
    var shown = false

    init(_ arm: GoodnightArm, home: String, untold: String?, now: Date) {
        self.home = home; entityID = arm.entityID; target = arm.target; sentAt = arm.sentAt
        let due = arm.sentAt.addingTimeInterval(arm.exitDelay.map { $0 + Self.slack } ?? Self.unknownDelay)
        noticeAt = max(due, now.addingTimeInterval(Self.slack))
        self.untold = untold
    }

    /// When a widget should read, to settle it before its notice.
    public var readAt: Date { noticeAt.addingTimeInterval(-Self.slack + 5) }

    func notice(_ words: String = Self.words) -> String { [untold, words].compactMap { $0 }.joined(separator: " ") }

    /// `notArmed`: not as asked; the sentence says how it was found.
    enum Reading: Equatable { case waiting, armed, notArmed(String) }

    /// Only a reading made after the Arm counts, and only `disarmed` or another mode, soon enough, shows
    /// it didn't arm as asked.
    func settled(by reading: HaStateReading?, home: String, now: Date) -> Reading {
        guard let reading, home == self.home, reading.checkedAt > sentAt, reading.checkedAt <= now.addingTimeInterval(widgetDispatchSkewTolerance),
              let state = alarmObservation(reading, entityID: entityID)?.state else { return .waiting }
        if state == target { return .armed }
        guard reading.checkedAt.timeIntervalSince(sentAt) <= Self.tellsFor else { return .waiting }
        if state == "disarmed" { return .notArmed(GoodnightResult.isNotArmed) }
        return GoodnightResult.armedOther(state, asked: target).map { .notArmed($0) } ?? .waiting
    }
}

/// The panel's exit delay in seconds. Some panels report it while arming; most don't.
func goodnightExitDelay(_ json: String) -> TimeInterval? {
    let row = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    let attributes = row?["attributes"] as? [String: Any] ?? [:]
    return ["exit_delay", "delay"].lazy.compactMap { (attributes[$0] as? NSNumber)?.doubleValue }
        .first { $0 > 0 && $0 <= GoodnightArmCheck.tellsFor }
}
