import Foundation

/// So long after a Disarm's end the card reads the alarm once more, if the home never answered the Arm before it.
let lateArmReadAfter: TimeInterval = 12
/// If that reading failed or didn't come: once more, so long after it was due.
let lateArmSecondRead: TimeInterval = 18
/// Without it so long after it was due, "Disarmed" is drawn as old.
let lateArmOldAfter: TimeInterval = 8
/// iOS may ask for a reading a little early; it still counts.
private let lateArmSlack: TimeInterval = 2

/// An Arm the home never answered: it may still arrive, also after a Disarm. Kept until an Arm is answered or the next one
/// begins. Nothing is ever sent because of it; it only asks for a reading.
public struct LateArm: Codable, Sendable, Equatable {
    /// When the reading is due. nil until a Disarm has ended.
    private(set) var readAt: Date?

    /// What stands after `operation` ended at `now`. `answered`: the home has answered it, or it never went out.
    static func after(_ operation: AlarmOperation, answered: Bool, at now: Date, _ before: LateArm?) -> LateArm? {
        guard let action = AlarmAction(rawValue: operation.action) else { return before }
        if action.isArm { return answered ? nil : LateArm() }
        return before.map { _ in LateArm(readAt: now.addingTimeInterval(lateArmReadAfter)) }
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

    /// The next of its at most two readings. None far ahead (a clock set back).
    func lateArmRead(after now: Date) -> Date? {
        guard let due = lateArmDue, due.timeIntervalSince(now) <= lateArmReadAfter else { return nil }
        return [due, due.addingTimeInterval(lateArmSecondRead)].first { $0 > now.addingTimeInterval(lateArmSlack) }
    }

    /// From then on "Disarmed" is drawn as old, until a reading comes.
    var lateArmOldAt: Date? { lateArmDue?.addingTimeInterval(lateArmOldAfter) }
}
