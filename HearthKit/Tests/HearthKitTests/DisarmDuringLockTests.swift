import Foundation
import Testing
@testable import HearthKit

private typealias Home = ArmHoldHome

extension ArmHoldHome {
    /// Lock or Unlock was tapped at 0; `sent`: its request left at 0.125. The step's id. The card on screen is still the one from -1.
    fileprivate func running(_ action: String, alarm: String = "armed_home", sent: Bool = true) throws -> String {
        set(Self.panel, alarm)
        set(Self.lock, action == "lock" ? "unlocked" : "locked")
        try draw(at: -600)
        try draw(at: -1)
        let id = try #require(try tap(action, at: 0, on: Self.lock))
        if sent { #expect(try store.claimLockStepDispatch(expectedScope: "fixture", operationID: id, now: Self.at(0.125)) == .claimed) }
        return id
    }
    /// With the card's newest number, whatever stands on screen.
    fileprivate func begin(_ action: String, at seconds: TimeInterval) throws -> String? {
        try store.beginAlarmOperation(expectedScope: "fixture", expectedRevision: try store.snapshot().alarmRevision,
            entityID: LockAction(rawValue: action) == nil ? Self.panel : Self.lock, action: action, now: Self.at(seconds))?.alarmOperation?.id
    }
    fileprivate func endLock(_ id: String, _ outcome: WidgetHeldOutcome? = nil, at seconds: TimeInterval) throws -> HaStoreSnapshot? {
        try store.finishLockStep(expectedScope: "fixture", operationID: id, outcome: outcome, heldSince: nil, now: Self.at(seconds))
    }
    fileprivate func disarmed(_ id: String, at seconds: TimeInterval) throws {
        set(Self.panel, "disarmed")
        _ = try #require(try store.finishAlarmStep(expectedScope: "fixture", operationID: id, end: .confirmed, now: Self.at(seconds)))
    }
}

/// The key's action stays up to 8 s, and iOS draws no card meanwhile: the old one with its Disarm is on screen. That Disarm has to work.
@Suite("Disarm works while a Lock or Unlock runs, and nothing else does")
struct DisarmDuringLockTests {
    @Test("One tap on the card from before it is one Disarm, also in the entry delay and with the siren on; a second tap sends nothing",
          arguments: ["lock", "unlock"], ["armed_home", "armed_away", "arming", "pending", "triggered"])
    func goesOut(action: String, alarm: String) throws {
        let home = Home(), step = try home.running(action, alarm: alarm)
        #expect(home.card.actions == [.disarm] && home.card.disarmDimmed != true)
        let disarm = try #require(try home.tap("disarm", at: 3))
        let taken = try #require(try home.store.snapshot().alarmOperation)
        #expect(taken.id == disarm && taken.id != step && taken.action == "disarm" && taken.pending)
        #expect(try home.tap("disarm", at: 5) == nil && home.begin("disarm", at: 5) == nil)
        #expect(try home.store.claimLockStepDispatch(expectedScope: "fixture", operationID: disarm, now: Home.at(3.1)) == .claimed)
        #expect(try home.store.claimLockStepDispatch(expectedScope: "fixture", operationID: disarm, now: Home.at(3.2)) == .notCurrent)
    }

    @Test("It also counts from the card that says Locking, and from the old one for as long as that is on screen after the end",
          arguments: ["lock", "unlock"])
    func everyCard(action: String) throws {
        let drawn = Home(), first = try drawn.running(action)
        try drawn.draw(at: 9)
        #expect(drawn.card.lockProgress != nil)
        #expect(try drawn.tap("disarm", at: 9.5) != nil)
        #expect(try drawn.endLock(first, at: 10) == nil)

        for outcome in [nil, WidgetHeldOutcome.refused] {
            let home = Home(), step = try home.running(action), old = home.card
            _ = try #require(try home.endLock(step, outcome, at: 5))
            #expect(try home.tap(action, at: 5.25, on: Home.lock) == nil && home.tap("armAway", at: 5.25) == nil)
            #expect(home.card == old)
            #expect(try home.tap("disarm", at: 5.5) != nil)
        }
        // Ended by the card's own reading, and by an error before the send.
        let settled = Home(), third = try settled.running(action), target = action == "lock" ? "locked" : "unlocked"
        _ = try #require(try settled.store.settleLockStep(expectedScope: "fixture", operationID: third,
                                                          reading: Home.reading(Home.lock, target, at: 8), now: Home.at(8)))
        #expect(try settled.tap("disarm", at: 8.5) != nil)
        let failed = Home(), fourth = try failed.running(action, sent: false)
        _ = try #require(try failed.store.finishAlarmOperation(expectedScope: "fixture", operationID: fourth, error: "Can't reach home", now: Home.at(2)))
        #expect(try failed.tap("disarm", at: 2.5) != nil)
    }

    /// The card on screen: from before the tap, or the one drawn while the step ran.
    private func onePerCard(_ home: Home, at seconds: TimeInterval) throws {
        let first = try home.tap("disarm", at: seconds)
        #expect(first != nil)
        #expect(try home.tap("disarm", at: seconds + 1) == nil && home.begin("disarm", at: seconds + 1) == nil)
        #expect(try home.store.snapshot().alarmOperation?.id == first)
    }

    @Test("Nothing has ended the step and its time is over: the store ends it first, as at every tap, and the Disarm goes out once",
          arguments: ["lock", "unlock"], [false, true])
    func timeOver(action: String, drawn: Bool) throws {
        let home = Home(), step = try home.running(action)
        if drawn { try home.draw(at: 9) }
        let ended = try #require(try home.store.expireAlarmOperation(now: Home.at(32)).alarmOperation)
        #expect(ended.id == step && !ended.pending)
        #expect(try home.store.snapshot().alarmRevision != home.card.alarmRevision)
        try onePerCard(home, at: 32)
    }

    @Test("Safety alerts repeat a refused Lock: the Disarm goes out once from every card before it, while it repeats and after it",
          arguments: ["before", "during", "after"], [false, true])
    func repeated(screen: String, over: Bool) throws {
        let home = Home(), step = try home.running("lock")
        if screen == "during" { try home.draw(at: 2) }
        _ = try #require(try home.endLock(step, .refused, at: 5))
        if screen == "after" { try home.draw(at: 5.1) }
        #expect(try home.store.beginLockSafetyRetry(expectedScope: "fixture", operationID: step, now: Home.at(5.25)))
        if over { try home.store.endLockSafetyRetry(expectedScope: "fixture", operationID: step, locked: false) }
        try onePerCard(home, at: 6)
        #expect(try !home.store.claimLockSafetyRetrySend(expectedScope: "fixture", operationID: step, now: Home.at(7)))
    }

    @Test("iOS stopped the repeat: the Disarm still goes out once from the card before the tap")
    func repeatStopped() throws {
        let home = Home(), step = try home.running("lock")
        _ = try #require(try home.endLock(step, .refused, at: 5))
        #expect(try home.store.beginLockSafetyRetry(expectedScope: "fixture", operationID: step, now: Home.at(5.25)))
        #expect(try home.store.expireAlarmOperation(now: Home.at(40)).alarmOperation?.retrying == false)
        try onePerCard(home, at: 40)
    }

    @Test("Right after Check again on the door, also tapped twice, the Disarm goes out once from every card before it",
          arguments: ["lock", "unlock"], ["before", "no answer", "nothing ended it"])
    func checkedAgain(action: String, screen: String) throws {
        let home = Home(), step = try home.running(action)
        if screen != "nothing ended it" { _ = try #require(try home.endLock(step, .noAnswer, at: 30)) }
        if screen == "no answer" { try home.draw(at: 30.25) }
        for seconds in [33.0, 34] {
            _ = try #require(try home.store.recheckLockOperation(expectedScope: "fixture", operationID: step, now: Home.at(seconds)))
        }
        try onePerCard(home, at: 34.25)
    }

    @Test("A Lock from the doors list ends a step that nothing has ended for 90 s: the Disarm still goes out once from the card before",
          arguments: ["lock", "unlock"])
    func doorsList(action: String) throws {
        let home = Home()
        let saved = try home.store.saveConfig(HaConfig(baseUrl: "https://home.example", token: "fixture", entityId: Home.panel, lockId: Home.lock,
            lockName: "Front Door", doorIdsJson: #"["cover.garage","lock.front"]"#, doorsChosen: true, garageId: Home.garage))
        let step = try home.running(action)
        let listed = try home.store.beginDoorOperation(expectedScope: "fixture", expectedRevision: saved.doorActionRevision, entityID: Home.lock,
                                                       action: "lock", now: Home.at(95))
        #expect(listed?.alarmOperation?.id == step && listed?.alarmOperation?.pending == false)
        #expect(try home.store.snapshot().alarmRevision != home.card.alarmRevision)
        try onePerCard(home, at: 96)
    }

    @Test("The next Lock begins anew: a Disarm counts from the card it was tapped on, no more from one before the last Lock")
    func nextLock() throws {
        let home = Home(), step = try home.running("lock"), old = home.card
        _ = try #require(try home.endLock(step, .refused, at: 5))
        try home.draw(at: 5.1)
        #expect(try home.tap("lock", at: 7, on: Home.lock) != nil)
        #expect(try home.store.beginAlarmOperation(expectedScope: "fixture", expectedRevision: old.alarmRevision, entityID: Home.panel,
                                                   action: "disarm", now: Home.at(8)) == nil)
        try onePerCard(home, at: 8)
    }

    @Test("Not from a card before another command of the alarm")
    func notFromFurtherBack() throws {
        let home = Home(), step = try home.running("lock", alarm: "disarmed"), old = home.card
        _ = try #require(try home.endLock(step, at: 5))
        let arm = try #require(try home.begin("armHome", at: 6))
        _ = try home.store.finishAlarmStep(expectedScope: "fixture", operationID: arm, end: .confirmed, now: Home.at(8))
        #expect(try home.store.beginAlarmOperation(expectedScope: "fixture", expectedRevision: old.alarmRevision, entityID: Home.panel,
                                                   action: "disarm", now: Home.at(9)) == nil)
    }

    @Test("An Arm, a Lock and an Unlock are still refused while it runs", arguments: ["lock", "unlock"], ["armHome", "armAway", "lock", "unlock"])
    func nothingElse(running: String, tapped: String) throws {
        let home = Home(), step = try home.running(running, alarm: "disarmed")
        #expect(try home.tap(tapped, at: 3, on: LockAction(rawValue: tapped) == nil ? Home.panel : Home.lock) == nil)
        #expect(try home.begin(tapped, at: 3) == nil)
        #expect(try home.store.snapshot().alarmOperation?.id == step)
    }

    @Test("The Lock or Unlock isn't sent after the Disarm: not at all if it hadn't left, and never a second time", arguments: ["lock", "unlock"], [false, true])
    func notSentAfter(action: String, sent: Bool) async throws {
        let home = Home(), ha = ProgressFakeHa(entityID: Home.lock, initial: action == "lock" ? "unlocked" : "locked", start: Home.at(0))
        let step = try home.running(action, sent: false), store = home.store, revision = home.card.alarmRevision
        @Sendable func disarm() throws {
            #expect(try store.beginAlarmOperation(expectedScope: "fixture", expectedRevision: revision, entityID: Home.panel, action: "disarm",
                                                  now: ha.now) != nil)
        }
        let result = try await runLockStep(entityID: Home.lock, action: action, startedAt: Home.at(0),
            isCurrent: { (try? store.snapshot())?.alarmOperation?.id == step },
            claimDispatch: { _ in
                if !sent { try disarm() }       // after the last look, just before the send
                return try store.claimLockStepDispatch(expectedScope: "fixture", operationID: step, now: ha.now)
            },
            read: { try ha.reading() }, send: { command in try ha.send(command.service) },
            sleep: { ha.advance($0); if sent, ha.elapsed < 2 { try disarm() } }, now: { ha.now })
        #expect(result == .obsolete && ha.sends == (sent ? [action] : []))
        #expect(try home.store.snapshot().alarmOperation?.action == "disarm")       // `home`: its folder must stay until here
    }

    @Test("Its own task writes no end over the Disarm, whatever it finds", arguments: ["lock", "unlock"])
    func writesNothing(action: String) throws {
        let home = Home(), step = try home.running(action), store = home.store
        let disarm = try #require(try home.tap("disarm", at: 3)), before = try store.snapshot()
        #expect(try home.endLock(step, at: 4) == nil && home.endLock(step, .noAnswer, at: 4) == nil)
        #expect(try store.finishAlarmOperation(expectedScope: "fixture", operationID: step, error: "x", now: Home.at(4)) == nil)
        let reading = Home.reading(Home.lock, action == "lock" ? "locked" : "unlocked", at: 4)
        #expect(try store.settleLockStep(expectedScope: "fixture", operationID: step, reading: reading, now: Home.at(4)) == nil)
        #expect(try store.observeAlarmOperation(expectedScope: "fixture", operationID: step, reading: reading) == nil)
        #expect(try !store.beginLockSafetyRetry(expectedScope: "fixture", operationID: step, now: Home.at(4)))
        let after = try store.snapshot()
        #expect(after.alarmOperation?.id == disarm && after.alarmOperation == before.alarmOperation && after.alarmRevision == before.alarmRevision)
    }

    @Test("Its command had left: the door's key rests 12 s from the Disarm on, then the card shows what the door reports", arguments: ["lock", "unlock"])
    func doorRests(action: String) throws {
        let home = Home()
        _ = try home.running(action)
        try home.disarmed(#require(try home.tap("disarm", at: 3)), at: 4)
        home.set(Home.lock, action == "lock" ? "locked" : "unlocked")
        try home.draw(at: 4.25)
        #expect(home.card.doorState == (action == "lock" ? "Locked" : "Unlocked") && home.card.doorAction == nil && home.card.doorDimmed == true)
        for key in ["lock", "unlock"] { #expect(try home.begin(key, at: 14.9) == nil) }
        #expect(alarmProgressTimeline(try home.store.snapshot(), now: Home.at(4.25)).reloadAt == Home.at(15))
        // Where Unlock stood, Lock waits its own 8 s from then on (`KeyHold.relockHolds`).
        if action == "unlock" { #expect(try home.begin("lock", at: 15.1) == nil) }
        #expect(try home.begin("lock", at: action == "unlock" ? 15.1 + KeyHold.relockHolds : 15.1) != nil)
    }

    @Test("Its command hadn't left: nothing is on its way to the door, so its key doesn't rest")
    func doorFree() throws {
        let home = Home()
        _ = try home.running("lock", sent: false)
        try home.disarmed(#require(try home.tap("disarm", at: 1)), at: 2)
        #expect(try home.store.snapshot().lockRetryLeft == nil)
        #expect(try home.begin("lock", at: 3) != nil)
    }
}
