import Foundation

/// A tap on a Disarm that rests reads the alarm at most this long, so that its request can still be at the home 2.5 s after the tap.
public let disarmTapReadLimit: TimeInterval = 1.5

/// What a tap on one of the alarm's keys began.
public struct AlarmTap: Sendable {
    public let started: HaStoreSnapshot
    /// Its Disarm rested, and the alarm as this tap read it ended that.
    public let byReading: Bool
}

/// Whether the alarm as a tap has just read it (`state`) makes that tap on a resting Disarm the Disarm. "pending" only if the
/// reading before said armed (`lastRead`): then it is the entry delay. Some panels say "pending" for their exit delay too, and a
/// second tap on Arm must not turn that off.
func endsDisarmRest(_ state: String, lastRead: String?) -> Bool {
    state == "triggered" || (state == "pending" && lastRead?.hasPrefix("armed_") == true)
}

extension HaStateStore {
    /// Begins the tapped command; nil: nothing is sent. A tap on a Disarm that rests (`disarmRests`) reads the alarm once. Only if
    /// the answer to this very reading says entry delay or triggered (`endsDisarmRest`) does the same tap become the Disarm: the card
    /// may not know it yet. Any other state, no answer within `limit`, the action cancelled, or anything of the alarm begun or changed meanwhile:
    /// nothing is sent and nothing is written. The step then looks at the alarm once more before it sends, as after every tap.
    public func beginAlarmTap(expectedScope: String, expectedRevision: String, entityID: String, action: String, owesNotice: Bool = false,
                              limit: TimeInterval = disarmTapReadLimit, now: @Sendable () -> Date = { .now },
                              read: @escaping @Sendable () async throws -> HaStateReading) async throws -> AlarmTap? {
        if let started = try beginAlarmOperation(expectedScope: expectedScope, expectedRevision: expectedRevision, entityID: entityID,
                                                 action: action, owesNotice: owesNotice, now: now()) {
            return AlarmTap(started: started, byReading: false)
        }
        guard action == AlarmAction.disarm.rawValue else { return nil }
        let before = try snapshot()
        guard before.scope == expectedScope, before.config?.entityId == entityID, before.disarmRests(at: now()) else { return nil }
        let answer = await withinTimeLimit(limit) { try? await read() }      // a failed reading is no answer: nothing is sent
        let lastRead = before.readings[entityID].flatMap { alarmObservation($0, entityID: entityID) }?.state
        guard let seen = answer, !Task.isCancelled, let panel = alarmObservation(seen, entityID: entityID),
              endsDisarmRest(panel.state, lastRead: lastRead) else { return nil }
        // Nobody else's Arm began since the tap: it would owe a new notice. What the card itself began meanwhile the store tells by the
        // card's number, under its lock: a Lock or Unlock that only went on keeps the tap, an Arm or another Disarm does not. So a
        // second tap that read at the same time begins nothing either.
        let after = try snapshot()
        guard after.scope == before.scope,
              after.armNotices.allSatisfy({ notice in before.armNotices.contains { $0.id == notice.id } }) else { return nil }
        return try beginAlarmOperation(expectedScope: expectedScope, expectedRevision: expectedRevision, entityID: entityID,
                                       action: action, owesNotice: owesNotice, seen: seen, now: now()).map { AlarmTap(started: $0, byReading: true) }
    }
}
