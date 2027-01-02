import Foundation

/// A tap on a Disarm that rests reads the alarm at most this long. Its answer stands for the step's look before the send (`AlarmTapLook`), so the
/// request can still be at the home 2.5 s after the tap. Where the step has to ask again, that answer's time comes on top.
public let disarmTapReadLimit: TimeInterval = 1.5

/// What a tap on one of the alarm's keys began.
public struct AlarmTap: Sendable {
    public let started: HaStoreSnapshot
    /// Its Disarm rested, and the alarm as this tap read it ended that.
    public let byReading: Bool
    /// That answer, for the step's look before its send.
    public var look: AlarmTapLook?
}

/// The alarm as a tap has just read it, which made the tap the Disarm. The step takes it once in place of its look before the send.
public struct AlarmTapLook: Sendable {
    static let lasts: Duration = .seconds(1)
    let reading: HaStateReading
    /// When the answer came, on a clock that runs on while iOS has Hearth paused.
    let came: ContinuousClock.Instant
    /// What had been begun and ended when the alarm was asked.
    let asked: CommandsSoFar

    /// Less than a second old, and since it was asked no command began or ended and no newer reading came. `store`: as it is now.
    func counts(at now: ContinuousClock.Instant, _ store: HaStoreSnapshot) -> Bool {
        let age = came.duration(to: now)
        guard age >= .zero, age < Self.lasts, !CommandsSoFar(store).differ(from: asked) else { return false }
        return store.readings[reading.entityID].map { $0.checkedAt.timeIntervalSince(reading.checkedAt) < 0.001 } ?? true
    }
}

/// The commands of the card, the doors and Goodnight's Arm, as far as the store knows them. The card's running one is looked at apart.
struct CommandsSoFar: Sendable {
    private let alarmEnded: Date?, lockEnded: Date?, door: String?, doorEnded: Date?, goodnightArms: Set<Date>

    init(_ store: HaStoreSnapshot) {
        alarmEnded = store.alarmEndedAt; lockEnded = store.lockEndedAt
        door = store.doorOperation?.id; doorEnded = store.doorOperation?.endedAt
        goodnightArms = Set(store.armNotices.filter { $0.goodnightRuns != nil }.compactMap(\.sentAt))
    }

    /// A Goodnight's notice that is settled only goes.
    func differ(from old: CommandsSoFar) -> Bool {
        alarmEnded != old.alarmEnded || lockEnded != old.lockEnded || door != old.door || doorEnded != old.doorEnded
            || !goodnightArms.isSubset(of: old.goodnightArms)
    }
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
    /// nothing is sent and nothing is written. The step takes this answer as its look before the send, if it still counts then (`AlarmTapLook`).
    public func beginAlarmTap(expectedScope: String, expectedRevision: String, entityID: String, action: String, owesNotice: Bool = false,
                              limit: TimeInterval = disarmTapReadLimit, now: @Sendable () -> Date = { .now },
                              instant: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock().now },
                              read: @escaping @Sendable () async throws -> HaStateReading) async throws -> AlarmTap? {
        if let started = try beginAlarmOperation(expectedScope: expectedScope, expectedRevision: expectedRevision, entityID: entityID,
                                                 action: action, owesNotice: owesNotice, now: now()) {
            return AlarmTap(started: started, byReading: false)
        }
        guard action == AlarmAction.disarm.rawValue else { return nil }
        let before = try snapshot()
        guard before.scope == expectedScope, before.config?.entityId == entityID, before.disarmRests(at: now()) else { return nil }
        let asked = CommandsSoFar(before)
        let look = await withinTimeLimit(limit) { (try? await read()).map { AlarmTapLook(reading: $0, came: instant(), asked: asked) } }
        let answer = look?.reading      // a failed reading is no answer: nothing is sent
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
                                       action: action, owesNotice: owesNotice, seen: seen, now: now()).map {
            // In the record just written a Goodnight's notice that this Disarm settled still stands; the step clears it before it compares again.
            let isSame = after.alarmOperation?.id == before.alarmOperation?.id && !CommandsSoFar($0).differ(from: asked)
            return AlarmTap(started: $0, byReading: true, look: isSame ? look : nil)
        }
    }
}
