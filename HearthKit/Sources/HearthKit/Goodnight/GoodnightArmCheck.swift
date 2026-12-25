import Foundation

/// The one Arm a Goodnight sent, or found arming (`sentAt`: when it was found).
public struct GoodnightArm: Sendable, Equatable {
    let entityID: String
    /// The state asked for: `armed_night` or `armed_home`.
    let target: String
    let sentAt: Date
    /// The panel's own exit delay, if it reports one.
    var exitDelay: TimeInterval?
    /// The last reading that found it arming or armed, by when it was asked.
    var seenOn: SeenOn?
    struct SeenOn: Equatable, Sendable { let state: String; let at: Date }
    /// When the reading was asked that found the alarm off after this run's own Arm; nil for an Arm it only found.
    var seenOff: Date?
}

/// An alarm still arming when its Goodnight ended (QA-206). Its notice is scheduled for after the exit
/// delay; a reading of Hearth's before or after that decides it. Kept for every process of Hearth's.
public struct GoodnightArmCheck: Codable, Sendable, Equatable {
    /// Words agreed for the notice: it says only that nothing confirmed it.
    static let words = "Couldn't confirm the alarm armed"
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
    var noticeAt: Date
    /// What the doors didn't do, when nobody saw the run's answer.
    var untold: String?
    /// When that run ended.
    var untoldAt: Date?
    /// Its notice has been counted as shown.
    var shown = false
    /// The person's Disarm that came after this Arm: from then on "disarmed" is what is waited for.
    var disarm: GoodnightDisarm?

    init(_ arm: GoodnightArm, home: String, untold: String?, now: Date) {
        self.home = home; entityID = arm.entityID; target = arm.target; sentAt = arm.sentAt
        let due = arm.sentAt.addingTimeInterval(arm.exitDelay.map { $0 + Self.slack } ?? Self.unknownDelay)
        noticeAt = max(due, now.addingTimeInterval(Self.slack))
        self.untold = untold
        untoldAt = untold == nil ? nil : now
    }

    /// As it is told at `now`: long after the run a door is old news, and may be shut by then. Only the alarm is told.
    func told(_ now: Date) -> Self {
        guard now.timeIntervalSince(untoldAt ?? sentAt) > Self.tellsFor else { return self }
        var check = self
        check.untold = nil
        return check
    }

    /// The person's Disarm at `now` that no Goodnight tells about (QA-224). No Arm came before it, so whatever
    /// mode it is on in later is someone's newer Arm, unless it was on that way already.
    init(disarmOf entityID: String, home: String, now: Date) {
        self.home = home; self.entityID = entityID; target = ""; sentAt = now
        noticeAt = now.addingTimeInterval(GoodnightDisarm.cardHas)
        disarm = .asked
    }

    /// When a widget should read, to settle it before its notice.
    public var readAt: Date { noticeAt.addingTimeInterval(-Self.slack + 5) }

    func notice() -> GoodnightNotice {
        if let disarm {
            let notice = disarm.notice(target: target)
            return GoodnightNotice(title: notice.title, body: [notice.body, untold].compactMap { $0 }.joined(separator: " "))
        }
        guard let untold else { return .unconfirmed }
        return GoodnightNotice(title: GoodnightNotice.didntFinish, body: untold + " " + Self.words + ".")
    }

    /// A reading found it not as asked.
    func notice(notArmed line: String) -> GoodnightNotice {
        guard let untold else { return .later(line) }
        return GoodnightNotice(title: GoodnightNotice.didntFinish, body: untold + " " + line)
    }

    /// The person's Disarm ended with the alarm on, and the notification says so from now on. It is kept: the
    /// next reading that finds the alarm off takes the notification away.
    func stillOn(_ disarm: GoodnightDisarm, now: Date) -> Self {
        var check = self
        check.disarm = disarm
        check.noticeAt = now
        check.shown = true
        return check
    }

    /// From then on "disarmed" can't be a panel that hasn't shown the Arm yet.
    private var landedBy: Date { target.isEmpty ? sentAt : sentAt.addingTimeInterval(HearthArm.mayLandFor) }

    /// The person's Disarm began, or got further. Its notice leaves the card the time to confirm it.
    func disarming(_ disarm: GoodnightDisarm, now: Date) -> Self {
        var check = self
        if check.disarm == nil {
            check.noticeAt = max(noticeAt, now.addingTimeInterval(GoodnightDisarm.cardHas), landedBy.addingTimeInterval(Self.slack))
            check.shown = false
        }
        check.disarm = disarm
        return check
    }

    /// `notArmed`: not as asked; the sentence says how it was found. `disarmed`, `stillOn`: how the
    /// person's Disarm ended.
    enum Reading: Equatable { case waiting, armed, notArmed(String), disarmed, stillOn(String) }

    /// Only a reading made after the Arm counts, and only `disarmed` or another mode, soon enough, shows
    /// it didn't arm as asked.
    func settled(by reading: HaStateReading?, home: String, now: Date) -> Reading {
        guard let reading, home == self.home, reading.checkedAt > sentAt, reading.checkedAt <= now.addingTimeInterval(widgetDispatchSkewTolerance),
              let state = alarmObservation(reading, entityID: entityID)?.state else { return .waiting }
        if let disarm {
            if case .on(_, _, let at) = disarm { return state == "disarmed" && reading.checkedAt > at ? .disarmed : .waiting }
            // No send on record: iOS may have ended Hearth while it was on its way. With no Arm of Hearth's before it, off at any
            // time after the tap is then what the Disarm wanted (QA-409).
            let from = disarm.sentAt ?? (target.isEmpty ? sentAt : noticeAt)
            if state == "disarmed" { return reading.checkedAt > max(from, landedBy) ? .disarmed : .waiting }
            return GoodnightDisarm.isOn(state) && reading.checkedAt >= readAt && reading.checkedAt.timeIntervalSince(sentAt) <= Self.tellsFor
                ? .stillOn(state) : .waiting
        }
        if state == target { return .armed }
        guard reading.checkedAt.timeIntervalSince(sentAt) <= Self.tellsFor else { return .waiting }
        if state == "disarmed" { return .notArmed(GoodnightResult.isNotArmed) }
        return GoodnightResult.armedOther(state, asked: target).map { .notArmed($0) } ?? .waiting
    }
}

/// How far the card's Disarm after a Goodnight's Arm got.
enum GoodnightDisarm: Codable, Sendable, Equatable {
    case asked
    /// `before`: the alarm as last read before it went.
    case sent(Date, before: String?)
    /// Confirmed, or read in this state after it.
    case off(Date)
    /// Still on when read `at`; `before`: as read before the Disarm went.
    case on(String, before: String?, at: Date)

    /// The card has 90 s, and until they are over no other reading settles anything (`HaStateStore`): the one before the
    /// notice (`GoodnightArmCheck.readAt`) comes after them.
    static let cardHas: TimeInterval = 120

    var sentAt: Date? { if case .sent(let at, _) = self { at } else { nil } }
    var before: String? {
        switch self {
        case .sent(_, let before), .on(_, let before, _): before
        case .asked, .off: nil
        }
    }
    var isGoing: Bool { self == .asked || sentAt != nil }

    /// `state` says the alarm isn't disarmed.
    static func isOn(_ state: String) -> Bool { state.hasPrefix("armed_") || ["arming", "pending", "triggered"].contains(state) }

    /// What the notification says of a Disarm that isn't confirmed. `target`: what Hearth's own Arm asked for.
    /// Armed another way than that and than before the Disarm, someone armed it since: the Disarm didn't fail.
    func notice(target: String) -> GoodnightNotice {
        let failed = "Your Disarm didn't go through."
        var state: String?
        if case .on(let on, let before, _) = self {
            if on.hasPrefix("armed_"), on != target, on != before {
                return GoodnightNotice(title: "The alarm is armed", body: "Check the alarm.")
            }
            state = on
        }
        return switch state {
        case nil: GoodnightNotice(title: "Couldn't confirm the alarm is disarmed", body: "Check the alarm.")
        case "triggered": GoodnightNotice(title: "The alarm is going off", body: failed)
        case "arming": GoodnightNotice(title: "The alarm is still arming", body: failed + " Check the alarm.")
        default: GoodnightNotice(title: "The alarm is still armed", body: failed + " Check the alarm.")
        }
    }
}

/// The panel's exit delay in seconds. Some panels report it while arming; most don't.
func goodnightExitDelay(_ json: String) -> TimeInterval? {
    let row = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    let attributes = row?["attributes"] as? [String: Any] ?? [:]
    return ["exit_delay", "delay"].lazy.compactMap { (attributes[$0] as? NSNumber)?.doubleValue }
        .first { $0 > 0 && $0 <= GoodnightArmCheck.tellsFor }
}
