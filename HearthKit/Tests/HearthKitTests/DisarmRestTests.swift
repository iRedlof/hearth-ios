import Foundation
import Testing
@testable import HearthKit

/// Disarm in the place of "Check again" rests 5 s from the hand-over, 8 s if this phone's own Arm was tapped there before: a second
/// tap in the same place sends nothing. In the entry
/// delay and while the alarm is triggered it is live at once.
/// Times are seconds since the card with Disarm was handed over, unless a test says otherwise.
@Suite("Disarm in the place of Check again waits 5 s, but never in the entry delay or while the alarm is triggered")
struct DisarmRestTests {
    private static let panel = ArmHoldHome.panel, scope = "fixture", rest: TimeInterval = 5
    private static func at(_ seconds: TimeInterval) -> Date { ArmHoldHome.at(seconds) }

    /// Armed; the last card a minute ago couldn't read the home and shows "Check again" alone.
    private func unread() throws -> ArmHoldHome {
        let home = ArmHoldHome()
        home.set(Self.panel, "armed_home")
        try home.draw(at: -600)
        try home.draw(at: -60, unreachable: true)
        #expect(home.card.actionSlots.isEmpty && home.card.error != nil)
        return home
    }

    /// This card's `action` ended so a minute ago; its key says "Check again".
    private func ended(_ action: String, _ end: AlarmStepEnd) throws -> ArmHoldHome {
        let home = ArmHoldHome()
        home.set(Self.panel, action == "disarm" ? "armed_home" : "disarmed")
        try home.draw(at: -600)
        let id = try #require(try home.tap(action, at: -120))
        if end == .noAnswer {
            #expect(try home.store.claimLockStepDispatch(expectedScope: Self.scope, operationID: id, now: Self.at(-119)) == .claimed)
        }
        _ = try #require(try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: id, end: end, now: Self.at(-100)))
        try home.draw(at: -60)
        #expect(home.card.alarmKeyTitle(for: action) == AlarmKeyText.checkAgain)
        return home
    }

    /// Another program of Hearth's reads the panel; no card is handed over.
    private func read(_ home: ArmHoldHome, _ state: String, at seconds: TimeInterval) throws {
        _ = try #require(try home.store.merge([Self.panel: ArmHoldHome.reading(Self.panel, state, at: seconds)],
                                              expectedScope: Self.scope, checkedAt: Self.at(seconds)))
    }

    private func rests(_ home: ArmHoldHome, from start: TimeInterval = 0, for rest: TimeInterval = DisarmRestTests.rest) throws {
        #expect(home.card.actions == [.disarm] && home.card.disarmDimmed == true)
        #expect(try home.tap("disarm", at: start + 0.4) == nil)
        #expect(try home.tap("disarm", at: start + rest - 0.1) == nil)
        #expect(try home.tap("disarm", at: start + rest) != nil)
    }

    // MARK: Every Check again in Disarm's place

    @Test("After a card that couldn't read the home, armed or in the exit delay", arguments: ["armed_home", "armed_away", "armed_night", "arming"])
    func afterFailedReading(state: String) throws {
        let home = try unread()
        home.set(Self.panel, state)
        try home.draw(at: 0)
        try rests(home)
    }

    @Test("After an Arm that wasn't sent or had no answer, armed all the same", arguments: [AlarmStepEnd.notSent, .noAnswer], ["armHome", "armAway"])
    func afterArm(end: AlarmStepEnd, action: String) throws {
        let home = try ended(action, end)
        home.set(Self.panel, "armed_away")
        if end == .noAnswer, let id = home.card.operation?.id {
            _ = try home.store.settleAlarmStep(expectedScope: Self.scope, operationID: id,
                                               reading: ArmHoldHome.reading(Self.panel, "armed_away", at: 0), requestedAt: Self.at(0), now: Self.at(0))
        }
        try home.draw(at: 0)
        #expect(home.card.alarmKeyTitle(for: "disarm") == nil)
        try rests(home, for: 8)
    }

    /// The front door's command takes the record's place; the card then has the alarm's keys again.
    @Test("After a Disarm that had no answer: a real Disarm goes out once the 5 s are over, also within the minute after the first")
    func afterUnansweredDisarm() throws {
        let home = ArmHoldHome()
        home.set(Self.panel, "armed_home"); home.set(ArmHoldHome.lock, "unlocked")
        try home.draw(at: -600)
        let id = try #require(try home.tap("disarm", at: -40))
        #expect(try home.store.claimLockStepDispatch(expectedScope: Self.scope, operationID: id, now: Self.at(-39)) == .claimed)
        _ = try #require(try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: id, end: .noAnswer, now: Self.at(-20)))
        try home.draw(at: -19)
        #expect(home.card.alarmKeyTitle(for: "disarm") == AlarmKeyText.checkAgain)
        let door = try #require(try home.tap("lock", at: -10, on: ArmHoldHome.lock))
        home.set(ArmHoldHome.lock, "locked")
        try home.end(door)
        try home.draw(at: 0)
        try rests(home)
    }

    @Test("While a garage command runs, Disarm that comes back waits too")
    func garageRuns() throws {
        let home = ArmHoldHome()
        home.set(Self.panel, "armed_home"); home.set(ArmHoldHome.garage, "open")
        try home.draw(at: -600)
        let revision = try #require(home.card.garage).actionRevision
        try home.draw(at: -60, unreachable: true)
        #expect(home.card.actionSlots.isEmpty)
        _ = try #require(try home.store.beginDoorOperation(expectedScope: Self.scope, expectedRevision: revision, entityID: ArmHoldHome.garage,
                                                           action: "close", now: Self.at(-1)))
        try home.draw(at: 0)
        #expect(home.card.garage?.progress != nil)
        try rests(home)
    }

    // MARK: Entry delay and triggered

    @Test("In the entry delay or triggered it is live and bright at once, whatever Check again stood there",
          arguments: ["pending", "triggered"], ["no reading", "not sent", "arm"])
    func urgentAtOnce(state: String, before: String) throws {
        let home = switch before {
        case "no reading": try unread()
        case "arm": try ended("armHome", .notSent)
        default: try ended("disarm", .notSent)
        }
        home.set(Self.panel, state)
        if before == "not sent" {
            let id = try #require(home.card.operation?.id)
            try home.store.recheckDisarm(now: Self.at(-1))
            #expect(try home.store.settleAlarmStep(expectedScope: Self.scope, operationID: id, reading: ArmHoldHome.reading(Self.panel, state, at: 0),
                                                   requestedAt: Self.at(0), now: Self.at(0)) != nil)
        }
        try home.draw(at: 0)
        #expect(home.card.actions == [.disarm] && home.cards.allSatisfy { $0.card.disarmDimmed != true })
        #expect(try home.tap("disarm", at: 0.1) != nil)
    }

    @Test("The entry delay begins in the middle of the wait: the new card is bright and its Disarm goes out", arguments: ["pending", "triggered"])
    func urgentInTheMiddle(state: String) throws {
        let home = try unread()
        try home.draw(at: 0)
        #expect(home.card.disarmDimmed == true)
        #expect(try home.tap("disarm", at: 1) == nil)
        home.set(Self.panel, state)
        try home.draw(at: 2)
        #expect(home.card.actions == [.disarm] && home.cards.allSatisfy { $0.card.disarmDimmed != true })
        #expect(try home.tap("disarm", at: 2.1) != nil)
    }

    @Test("A newer reading is enough for the tap, before any new card", arguments: ["pending", "triggered"])
    func urgentByReading(state: String) throws {
        let home = try unread()
        try home.draw(at: 0)
        #expect(try home.tap("disarm", at: 1) == nil)
        try read(home, state, at: 2)
        #expect(try home.tap("disarm", at: 2.1) != nil)
    }

    // MARK: How long

    @Test("Going from the exit delay to armed doesn't begin the wait again")
    func exitDelayEnds() throws {
        let home = try unread()
        home.set(Self.panel, "arming")
        try home.draw(at: 0)
        home.set(Self.panel, "armed_away")
        try home.draw(at: 3)
        #expect(home.card.disarmDimmed == true)
        #expect(try home.tap("disarm", at: 4.9) == nil)
        try home.draw(at: 5)
        #expect(home.card.disarmDimmed != true)
        #expect(try home.tap("disarm", at: 5.1) != nil)
    }

    @Test("It is dimmed until the 5 s are over and then bright by an entry of the same timeline; taps in between change nothing")
    func brightByItself() throws {
        let home = try unread()
        try home.draw(at: 0)
        let end = Self.at(Self.rest)
        #expect(home.cards.contains { $0.at == end })
        for (at, card) in home.cards { #expect((card.disarmDimmed == true) == (at < end)) }
        let before = try home.store.snapshot()
        for seconds in [0, 1, 2.5, 4.9] { #expect(try home.tap("disarm", at: seconds) == nil) }
        let after = try home.store.snapshot()
        #expect(after.disarmHold == before.disarmHold && after.armHold == before.armHold && after.alarmOperation == nil
                && after.alarmRevision == before.alarmRevision)
        #expect(try home.tap("disarm", at: Self.rest) != nil)
    }

    @Test("Another card that couldn't be read begins it again, and it is never longer than 5 s from the last hand-over")
    func again() throws {
        let home = try unread()
        try home.draw(at: -3)
        try home.draw(at: -1, unreachable: true)
        try home.draw(at: 0)
        try rests(home)
    }

    @Test("Disarm that is only planned, behind the front door's running command, waits from its hand-over, 5 s")
    func behindDoorCommand() throws {
        let home = ArmHoldHome()
        home.set(Self.panel, "armed_home"); home.set(ArmHoldHome.lock, "unlocked")
        try home.draw(at: -600)
        try home.draw(at: -60, unreachable: true)
        try read(home, "armed_home", at: -50)
        let id = try #require(try home.store.beginAlarmOperation(expectedScope: Self.scope, expectedRevision: home.card.alarmRevision,
            entityID: ArmHoldHome.lock, action: "lock", now: Self.at(-10))?.alarmOperation?.id)
        try home.draw(at: -9)
        #expect(home.card.commandPending && home.cards.last?.card.actions == [.disarm])
        let planned = try #require(home.cards.first { $0.card.actions == [.disarm] })
        #expect(planned.card.disarmDimmed == true)
        #expect(home.cards.contains { $0.at == planned.at.addingTimeInterval(Self.rest) && $0.card.disarmDimmed != true })
        home.set(ArmHoldHome.lock, "locked")
        try home.end(id)
        try home.draw(at: 0)
        try rests(home)
    }

    // MARK: No wait

    @Test("Without Check again before it there is no wait", arguments: ["armed_home", "arming", "pending", "triggered"])
    func ordinary(state: String) throws {
        let home = ArmHoldHome()
        home.set(Self.panel, "armed_home")
        try home.draw(at: -60)
        home.set(Self.panel, state)
        try home.draw(at: 0)
        #expect(home.card.actions == [.disarm] && home.card.disarmDimmed != true)
        #expect(try home.tap("disarm", at: 0.1) != nil)
    }

    @Test("Arm stood there since: no wait")
    func armSince() throws {
        let home = try unread()
        home.set(Self.panel, "disarmed")
        try home.draw(at: -10)
        #expect(home.card.actions == [.armHome, .armAway])
        home.set(Self.panel, "armed_home")
        try home.draw(at: 0)
        #expect(home.card.disarmDimmed != true)
        #expect(try home.tap("disarm", at: 0.1) != nil)
    }

    @Test("Check again planned for a Disarm without an answer counts only once its time has come", arguments: [(50.0, false), (95.0, true)])
    func planned(end: TimeInterval, waits: Bool) throws {
        let home = ArmHoldHome()
        home.set(Self.panel, "armed_home")
        try home.draw(at: -600)
        let id = try #require(try home.tap("disarm", at: 0))
        #expect(try home.store.claimLockStepDispatch(expectedScope: Self.scope, operationID: id, now: Self.at(1)) == .claimed)
        try home.draw(at: 2)
        #expect(home.card.commandPending && home.cards.last?.at == Self.at(alarmStepLimit + 1))
        #expect(home.cards.last?.card.alarmKeyTitle(for: "disarm") == AlarmKeyText.checkAgain)
        _ = try #require(try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: id, end: .failed("x"), now: Self.at(end)))
        try home.draw(at: end)
        #expect(home.card.alarmKeyTitle(for: "disarm") == AlarmKeyText.tryAgain)
        #expect((home.card.disarmDimmed == true) == waits)
        let sent = try home.tap("disarm", at: end + 1)
        #expect((sent == nil) == waits)
        if waits { #expect(try home.tap("disarm", at: end + Self.rest) != nil) }
    }

    @Test("A stored file with Disarm's wait keeps the waits of the other places apart")
    func apart() throws {
        let home = try unread()
        try home.draw(at: 0)
        let stored = try home.store.snapshot()
        #expect(stored.disarmHold?.until == Self.at(Self.rest))
        for hold in [stored.armHold, stored.lockHold, stored.garageHold] { #expect(hold?.until != Self.at(Self.rest)) }
    }
}
