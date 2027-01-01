import Foundation

/// So long after a Disarm's end the card reads the alarm once more. If the home never answered the card's own Arm before it, "Disarmed" also turns old without that reading (`LateArm`).
let lateArmReadAfter: TimeInterval = 12
/// If that reading failed or didn't come: once more, so long after it was due.
let lateArmSecondRead: TimeInterval = 18
/// Without it so long after it was due, "Disarmed" is drawn as old.
let lateArmOldAfter: TimeInterval = 8
/// It can come at most so long after its send, as long as an alarm that is arming is followed.
let lateArmCounts = alarmArmingReadsFor
/// Behind an Arm of the card's own the entry delay runs: so long after that Arm's end the alarm is read again, once for a siren
/// that starts soon, once for one at the end of a delay of a minute.
let entryDelayReads: [TimeInterval] = [15, 65]
/// iOS may ask for a reading a little early; it still counts.
private let lateArmSlack: TimeInterval = 2

/// An Arm the home never answered: it may still arrive, also after a Disarm. Kept until an Arm is answered, the next one
/// begins, or a Disarm begins when it is over (`lateArmIsOver`). Nothing is ever sent because of it; it only asks for a reading.
public struct LateArm: Codable, Sendable, Equatable {
    /// When that Arm was sent.
    let sentAt: Date
    /// When the reading is due. nil until a Disarm has ended.
    private(set) var readAt: Date?

    /// What stands after `operation` ended at `now`. `answered`: the home has answered it, or it never went out.
    static func after(_ operation: AlarmOperation, answered: Bool, at now: Date, _ before: LateArm?) -> LateArm? {
        guard let action = AlarmAction(rawValue: operation.action) else { return before }
        if action.isArm { return answered ? nil : LateArm(sentAt: operation.dispatchedAt ?? operation.startedAt) }
        return before.map { LateArm(sentAt: $0.sentAt, readAt: now.addingTimeInterval(lateArmReadAfter)) }
    }
}

extension HaStoreSnapshot {
    /// When the reading is or was due that must show whether the late Arm came. nil: none is needed, or one has come. An alarm
    /// that no longer reads "disarmed" needs none: the card says so already.
    private var lateArmDue: Date? {
        guard alarmOperation?.pending != true, let due = lateArm?.readAt, let id = config?.entityId, let reading = readings[id],
              alarmObservation(reading, entityID: id)?.state == AlarmAction.disarm.target,
              reading.checkedAt < due.addingTimeInterval(-lateArmSlack) else { return nil }
        return due
    }

    /// It can't come any more: too long ago, or the reading that was due has come and says how the alarm is. The siren
    /// and the entry delay don't say whether that Arm came.
    func lateArmIsOver(at now: Date) -> Bool {
        guard let late = lateArm else { return false }
        if abs(now.timeIntervalSince(late.sentAt)) > lateArmCounts { return true }
        guard let due = late.readAt, let id = config?.entityId, let reading = readings[id],
              let panel = alarmObservation(reading, entityID: id) else { return false }
        return reading.checkedAt >= due.addingTimeInterval(-lateArmSlack) && !["unavailable", "unknown", "triggered", "pending"].contains(panel.state)
    }

    /// The next reading while the entry delay runs shortly after the end of the card's Arm: nothing else would show the siren soon.
    func entryDelayRead(after now: Date) -> Date? {
        guard alarmOperation == nil, let ended = alarmEndedAt, now >= ended.addingTimeInterval(-lateArmSlack), let id = config?.entityId,
              readings[id].flatMap({ alarmObservation($0, entityID: id) })?.state == "pending" else { return nil }
        return entryDelayReads.map(ended.addingTimeInterval).first { $0 > now.addingTimeInterval(lateArmSlack) }
    }

    /// The next of its at most two readings. None far ahead (a clock set back).
    func lateArmRead(after now: Date) -> Date? {
        guard let due = lateArmDue, due.timeIntervalSince(now) <= lateArmReadAfter else { return nil }
        return [due, due.addingTimeInterval(lateArmSecondRead)].first { $0 > now.addingTimeInterval(lateArmSlack) }
    }

    /// The one more reading after any Disarm of the card's that ended as done, while the card says "Disarmed". iOS may bring it later.
    func disarmedRead(after now: Date) -> Date? {
        guard alarmOperation == nil, let ended = alarmEndedAt, lastEndIsDisarm(self), let id = config?.entityId, let reading = readings[id] else { return nil }
        let due = ended.addingTimeInterval(lateArmReadAfter)
        guard due.timeIntervalSince(now) <= lateArmReadAfter, due > now.addingTimeInterval(lateArmSlack),
              reading.checkedAt < due.addingTimeInterval(-lateArmSlack) else { return nil }
        return due
    }

    /// From then on "Disarmed" is drawn as old, until a reading comes.
    var lateArmOldAt: Date? { lateArmDue?.addingTimeInterval(lateArmOldAfter) }
}
