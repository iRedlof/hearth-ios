import Foundation
import Testing
@testable import HearthKit

private typealias Home = ArmHoldHome

extension ArmHoldHome {
    /// Lock was tapped at 0 and refused; Safety alerts repeat it since 3 ("Still locking"), drawn at 3.5. The Lock's id.
    /// Not `drawn`: the card on screen is still the one from 2.5, "Didn't lock".
    fileprivate func retrying(alarm: String, drawn: Bool = true) throws -> String {
        set(Self.panel, alarm)
        set(Self.lock, "unlocked")
        try draw(at: -600)
        let id = try #require(try tap("lock", at: 0, on: Self.lock))
        #expect(try store.claimLockStepDispatch(expectedScope: "fixture", operationID: id, now: Self.at(1)) == .claimed)
        _ = try store.finishLockStep(expectedScope: "fixture", operationID: id, outcome: .refused, heldSince: nil, now: Self.at(2))
        if !drawn { try draw(at: 2.5) }
        #expect(try store.beginLockSafetyRetry(expectedScope: "fixture", operationID: id, now: Self.at(3)))
        guard drawn else { return id }
        try draw(at: 3.5)
        #expect(card.lockHeld?.key == .busy)
        return id
    }
    fileprivate func send(_ id: String, at seconds: TimeInterval) throws -> Bool {
        try store.claimLockSafetyRetrySend(expectedScope: "fixture", operationID: id, now: Self.at(seconds))
    }
    fileprivate func endRetry(_ id: String, locked: Bool) throws {
        try store.endLockSafetyRetry(expectedScope: "fixture", operationID: id, locked: locked)
    }
    /// With the newest card number, whatever the card on screen shows.
    fileprivate func begin(_ action: String, at seconds: TimeInterval, revision: String? = nil) throws -> String? {
        try store.beginAlarmOperation(expectedScope: "fixture", expectedRevision: revision ?? (try store.snapshot().alarmRevision),
            entityID: LockAction(rawValue: action) == nil ? Self.panel : Self.lock, action: action, now: Self.at(seconds))?.alarmOperation?.id
    }
    /// The Disarm worked: its look at the panel says so, then its end is written.
    fileprivate func disarmed(_ id: String, at seconds: TimeInterval) throws {
        set(Self.panel, "disarmed")
        _ = try #require(try store.observeAlarmOperation(expectedScope: "fixture", operationID: id,
                                                         reading: Self.reading(Self.panel, "disarmed", at: seconds)))
        _ = try #require(try store.finishAlarmStep(expectedScope: "fixture", operationID: id, end: .confirmed, now: Self.at(seconds)))
    }
}

private actor Counter {
    private(set) var count = 0
    func add() { count += 1 }
}

/// QA-634.
@Suite("Disarm works while Hearth repeats a failed Lock, and nothing else does")
struct LockRetryDisarmTests {
    @Test("Disarm is a key during the whole repeat, also with the siren on or in the entry delay, and one tap is one Disarm",
          arguments: ["armed_home", "armed_away", "pending", "arming", "triggered"], [4.0, 14, 27])
    func disarmWorks(alarm: String, at tapped: TimeInterval) throws {
        let home = Home(), lock = try home.retrying(alarm: alarm)
        #expect(try home.send(lock, at: 3.6))
        #expect(home.card.actions == [.disarm] && home.card.disarmDimmed != true)
        #expect(home.card.lockHeld?.forms == ["Still locking"])
        #expect(try home.tap("disarm", at: tapped) != nil)
        let taken = try #require(try home.store.snapshot().alarmOperation)
        #expect(taken.action == "disarm" && taken.pending)
        #expect(try home.tap("disarm", at: tapped + 2) == nil)      // the same key again, on the old card
        #expect(try home.store.snapshot().alarmOperation == taken)
    }

    @Test("The repeat has begun and the card from before it is still on screen: its Disarm works, its other keys don't")
    func cardFromBefore() throws {
        let home = Home()
        _ = try home.retrying(alarm: "triggered", drawn: false)
        #expect(home.card.lockHeld?.key == .tryAgain && home.card.actions == [.disarm])
        #expect(try home.tap("lock", at: 4, on: Home.lock) == nil)
        #expect(try home.tap("disarm", at: 5.5) != nil)
    }

    @Test("A Disarm counts from the card just before the repeat's end, whether the door locked or not, and from the one before the repeat",
          arguments: [true, false], [true, false])
    func asItEnds(locked: Bool, drawn: Bool) throws {
        let home = Home(), lock = try home.retrying(alarm: "triggered", drawn: drawn)
        try home.endRetry(lock, locked: locked)
        #expect(try home.tap("disarm", at: 15) != nil)
        #expect(try home.tap("disarm", at: 16) == nil)
    }

    @Test("Another home, sign-in, alarm or door ends that", arguments: ["home", "sign-in", "alarm", "door"])
    func afterAnotherHome(changed: String) throws {
        let home = Home()
        _ = try home.retrying(alarm: "armed_home", drawn: false)
        let old = home.card, alarm = changed == "alarm" ? "alarm_control_panel.other" : Home.panel
        let now = try home.store.saveConfig(HaConfig(baseUrl: changed == "home" ? "https://other.example" : "https://home.example",
            token: changed == "sign-in" ? "other" : "fixture", entityId: alarm, lockId: changed == "door" ? "lock.other" : Home.lock,
            lockName: "Front Door"))
        // With the new home's own name for itself, so that only the card's number can refuse it.
        #expect(try home.store.beginAlarmOperation(expectedScope: now.scope, expectedRevision: old.alarmRevision,
            entityID: alarm, action: "disarm", now: Home.at(5)) == nil)
    }

    @Test("Another home, sign-in, alarm or door also forgets the repeat that a Disarm ended", arguments: ["home", "sign-in", "alarm", "door"])
    func forgotten(changed: String) throws {
        let home = Home(), lock = try home.retrying(alarm: "armed_home")
        #expect(try home.tap("disarm", at: 5) != nil)
        #expect(try home.store.snapshot().tellsLockFailure(lock))
        let now = try home.store.saveConfig(HaConfig(baseUrl: changed == "home" ? "https://other.example" : "https://home.example",
            token: changed == "sign-in" ? "other" : "fixture", entityId: changed == "alarm" ? "alarm_control_panel.other" : Home.panel,
            lockId: changed == "door" ? "lock.other" : Home.lock, lockName: "Front Door"))
        #expect(now.lockRetryLeft == nil && !now.tellsLockFailure(lock))
    }

    @Test("Goodnight's Arm left meanwhile: the Disarm from the card before sends nothing, the newest card's does")
    func afterGoodnight() throws {
        let home = Home()
        _ = try home.retrying(alarm: "armed_home", drawn: false)
        #expect(try home.store.beginGoodnightNotice("night", entityID: Home.panel, action: "armNight", startedAt: Home.at(4)))
        try home.store.changeGoodnightNotice("night") { $0.sent(at: Home.at(5), reading: nil, action: "armNight") }
        #expect(try home.tap("disarm", at: 6) == nil)
        #expect(try home.begin("disarm", at: 6) != nil)
    }

    @Test("An Arm never counts from a card before the repeat's end, as before", arguments: ["armHome", "armAway"])
    func armFromBefore(action: String) throws {
        let home = Home(), lock = try home.retrying(alarm: "disarmed", drawn: false)
        #expect(home.card.actions == [.armHome, .armAway])
        #expect(try home.tap(action, at: 4) == nil)
        try home.endRetry(lock, locked: false)
        #expect(try home.tap(action, at: 15) == nil)
        try home.draw(at: 16)
        #expect(try home.tap(action, at: 17) != nil)
        // One card back, from which a Disarm would count: its later pictures show the Arm keys too.
        let other = Home(), again = try other.retrying(alarm: "disarmed")
        try other.endRetry(again, locked: false)
        #expect(try other.tap(action, at: 15) == nil)
    }

    @Test("Any other command ends that: a Disarm from a card before it sends nothing")
    func afterAnotherCommand() throws {
        let home = Home(), lock = try home.retrying(alarm: "armed_home")
        try home.endRetry(lock, locked: true)
        let other = try #require(try home.begin("disarm", at: 10))
        _ = try home.store.finishAlarmStep(expectedScope: "fixture", operationID: other, end: .confirmed, now: Home.at(11))
        #expect(try home.tap("disarm", at: 15) == nil)
    }

    @Test("Once the Disarm is in, no Lock of the repeat leaves; one that left before ends nothing of the Disarm", arguments: [false, true])
    func noLockAfter(leftBefore: Bool) throws {
        let home = Home(), lock = try home.retrying(alarm: "armed_away")
        if leftBefore { #expect(try home.send(lock, at: 4)) }
        #expect(try home.tap("disarm", at: 5) != nil)
        let taken = try home.store.snapshot().alarmOperation
        #expect(try !home.send(lock, at: 5.1))
        #expect(try !home.store.beginLockSafetyRetry(expectedScope: "fixture", operationID: lock, now: Home.at(5.2)))
        try home.store.touchLockSafetyRetry(expectedScope: "fixture", operationID: lock, now: Home.at(5.3))
        try home.endRetry(lock, locked: true)
        #expect(try home.store.snapshot().alarmOperation == taken)
    }

    @Test("Arm, Lock and Unlock are refused during the repeat, and change nothing", arguments: ["armHome", "armAway", "lock", "unlock"])
    func othersRefused(action: String) throws {
        let home = Home(), lock = try home.retrying(alarm: "disarmed")
        #expect(home.card.actions.isEmpty && home.card.doorAction == nil)
        let before = try home.store.snapshot()
        #expect(try home.begin(action, at: 5) == nil)
        let after = try home.store.snapshot()
        #expect(after.alarmOperation == before.alarmOperation && after.alarmRevision == before.alarmRevision)
        #expect(try home.send(lock, at: 6))
    }

    @Test("A Disarm the store refuses leaves the repeat as it is")
    func refusedDisarm() throws {
        let home = Home(), lock = try home.retrying(alarm: "armed_home"), before = try home.store.snapshot()
        #expect(try home.begin("disarm", at: 5, revision: "another") == nil)
        #expect(try home.store.snapshot().alarmOperation == before.alarmOperation)
        #expect(try home.send(lock, at: 6))
    }

    @Test("iOS ended Hearth during the repeat: the Disarm on the card still works once the store has let go")
    func killedRepeat() throws {
        let home = Home()
        _ = try home.retrying(alarm: "armed_away")
        #expect(try home.store.expireAlarmOperation(now: Home.at(29)).alarmOperation?.retrying == false)
        #expect(try home.tap("disarm", at: 29) != nil)
    }

    @Test("A Disarm that takes longer than the 12 s keeps the door off until it ends, and not longer")
    func slowDisarm() throws {
        let home = Home()
        _ = try home.retrying(alarm: "armed_away")
        let disarm = try #require(try home.tap("disarm", at: 5))
        #expect(try home.begin("lock", at: 20) == nil)
        try home.disarmed(disarm, at: 25)
        #expect(try home.begin("lock", at: 25.1) != nil)
    }

    @Test("The door takes no command until 12 s after that Disarm was accepted, then its key comes back by itself", arguments: ["unlocked", "locked"])
    func doorKeyComesBack(door: String) throws {
        let home = Home(), lock = try home.retrying(alarm: "armed_away")
        #expect(try home.send(lock, at: 4.9))
        try home.disarmed(#require(try home.tap("disarm", at: 5)), at: 6)
        home.set(Home.lock, door)
        try home.draw(at: 7)
        #expect(home.card.doorAction == nil && home.card.doorDimmed == true && home.card.doorLocked == (door == "locked"))
        for action in ["lock", "unlock"] { #expect(try home.begin(action, at: 16.9) == nil) }
        // One of the pictures handed over at 7: nothing of Hearth has to run for it.
        let back = try #require(home.cards.first { $0.card.doorAction != nil })
        #expect(back.at == Home.at(17) && back.card.doorDimmed != true)
        #expect(home.cards.allSatisfy { ($0.card.doorAction == nil) == ($0.at < Home.at(17)) })
        // Unlock then stands where Lock was tapped, so it waits as always (`KeyHold`).
        #expect(back.card.doorAction == (door == "locked" ? .unlock : .lock))
        #expect(back.card.unlockDimmed == (door == "locked" ? true : nil))
        if door == "unlocked" { #expect(try home.begin("lock", at: 18.1) != nil) }
    }

    @Test("The door is read once when its 12 s are over, so a Lock that came through late is seen; not after that, nor while the Disarm runs")
    func doorIsRead() throws {
        let home = Home()
        _ = try home.retrying(alarm: "armed_away")
        let disarm = try #require(try home.tap("disarm", at: 5))
        func next(_ seconds: TimeInterval) throws -> Date? { alarmProgressTimeline(try home.store.snapshot(), now: Home.at(seconds)).reloadAt }
        #expect(try next(6) == Home.at(11))         // the Disarm's own first reading
        #expect(try next(12) == Home.at(46))        // its second one: nothing for the door
        try home.disarmed(disarm, at: 13)
        #expect(try next(13.5) == Home.at(17))
        #expect(try next(17) == Home.at(25))        // only the one after every Disarm
        home.set(Home.lock, "locked")
        try home.draw(at: 17)
        #expect(home.card.doorLocked == true && home.card.doorDimmed != true)
    }

    @Test("The repeat ends as locked behind the Disarm: the door's row says so only once a reading does")
    func lockedOnlyByReading() throws {
        let home = Home(), lock = try home.retrying(alarm: "armed_away")
        func rows(at seconds: TimeInterval) throws -> [Bool?] {
            let context = try home.store.snapshot(), now = Home.at(seconds)
            return alarmWidgetCards(alarmStoredSnapshot(context, now: now), context, now: now).map(\.card.doorLocked)
        }
        #expect(try home.send(lock, at: 4.9))
        let disarm = try #require(try home.tap("disarm", at: 5))
        try home.endRetry(lock, locked: true)
        #expect(try rows(at: 5.5).allSatisfy { $0 == false })
        try home.disarmed(disarm, at: 6)
        for seconds in [7.0, 16, 18, 60] { #expect(try rows(at: seconds).allSatisfy { $0 == false }) }
        home.set(Home.lock, "locked")
        try home.draw(at: 61)
        #expect(home.card.doorLocked == true)
    }

    @Test("The resting door key is read out as unavailable")
    func restingKeyIsSpoken() throws {
        let card = try CpWidgetRefreshArrowTests.source("Shared/AlarmBeaconView.swift")
        let resting = try #require(card.range(of: "} else if snap.doorDimmed == true, let locked = snap.doorLocked {"))
        let next = try #require(card.range(of: "} else if snap.commandPending && snap.doorLocked != nil {"))
        #expect(resting.upperBound < next.lowerBound)
        #expect(card[resting.upperBound..<next.lowerBound].contains(#"on: snap.doorName) + ", unavailable")"#))
    }

    @Test("A clock set back never keeps the door key off")
    func clockSetBack() throws {
        let home = Home()
        _ = try home.retrying(alarm: "armed_away")
        try home.disarmed(#require(try home.tap("disarm", at: 5)), at: 6)
        #expect(try home.begin("lock", at: -60) != nil)
    }

    @Test("An ordinary Disarm holds no door key back")
    func ordinaryDisarm() throws {
        let home = Home()
        home.set(Home.panel, "armed_home")
        try home.draw(at: -600)
        try home.disarmed(#require(try home.tap("disarm", at: 0)), at: 1)
        try home.draw(at: 2)
        #expect(home.card.doorAction == .unlock && home.card.doorDimmed != true)
        #expect(try home.store.snapshot().lockRetryLeft == nil)
        #expect(try home.begin("unlock", at: 4) != nil)
    }

    @Test("Which Lock it was stays known, so its failure is still told, until the door's next command")
    func lockStaysKnown() throws {
        let home = Home(), lock = try home.retrying(alarm: "armed_away")
        try home.disarmed(#require(try home.tap("disarm", at: 5)), at: 6)
        #expect(try home.store.snapshot().lockRetryLeft?.operationID == lock)
        #expect(try home.begin("lock", at: 18) != nil)
        #expect(try home.store.snapshot().lockRetryLeft == nil)
    }

    /// The repeat as `LockStepRuntime` runs it, without its waits. The Disarm is tapped in its first try.
    @Test("The door stays open after a Disarm: it is read again, no Lock leaves, and the warning comes exactly once; not if it locked",
          arguments: [false, true])
    func warningSurvives(locksLate: Bool) async throws {
        let home = Home(), lock = try home.retrying(alarm: "armed_away"), store = home.store, warnings = Counter(), reads = Counter()
        let ran = await lockSafetyRetry(action: "lock", outcome: .refused, enabled: true,
            execute: {
                let now = try store.snapshot()
                if now.alarmOperation?.id == lock {
                    #expect(try store.beginAlarmOperation(expectedScope: "fixture", expectedRevision: now.alarmRevision,
                        entityID: Home.panel, action: "disarm", now: Home.at(5)) != nil)
                }
                #expect(try !store.claimLockSafetyRetrySend(expectedScope: "fixture", operationID: lock, now: Home.at(5.5)))
            },
            verify: { await reads.add(); return locksLate }, sleep: { _ in },
            onFinalFailure: {
                do { if try store.snapshot().tellsLockFailure(lock) { await warnings.add() } } catch { Issue.record(error) }
            })
        #expect(ran)
        #expect(await reads.count == (locksLate ? 1 : 2))
        #expect(await warnings.count == (locksLate ? 0 : 1))
        #expect(try store.snapshot().alarmOperation?.action == "disarm")
        let runtime = try CpWidgetRefreshArrowTests.source("Shared/LockStepRuntime.swift")
        #expect(runtime.contains("guard sameDoor()?.tellsLockFailure(id) == true else { return }"))
    }

    @Test("A Disarm that fails during the repeat isn't sent again, and the repeat doesn't come back")
    func failedDisarm() throws {
        let home = Home(), lock = try home.retrying(alarm: "armed_away")
        let disarm = try #require(try home.tap("disarm", at: 5))
        _ = try home.store.finishAlarmStep(expectedScope: "fixture", operationID: disarm, end: .failed("Couldn't disarm"), now: Home.at(8))
        #expect(try home.store.snapshot().alarmOperation?.id == disarm)
        #expect(try !home.send(lock, at: 9))
    }
}

/// On a slow home the store's hold grows with each sign of life; the card's Arm keys stay dimmed at least as long.
@Suite("The card stays dimmed as long as a repeated Lock holds it")
struct LockRetryPictureTests {
    /// Signs of life in seconds after the repeat began: each round's start, and its Lock leaving.
    private static let homes: [(signs: [TimeInterval], redraws: Int)] = [
        (signs: [0, 0.4, 5.9, 6.3], redraws: 1),       // answers quickly
        (signs: [0, 10, 34, 44], redraws: 3),          // every call close to its 10 s limit
        (signs: [0, 1.9, 20, 21.9], redraws: 1)]

    @Test("Whenever the store still refuses, the last picture is still dimmed, with at most three more redraws", arguments: homes.indices)
    func neverShorter(home: Int) async {
        let began = Home.at(0), picture = LockRetryPicture(began: began)
        var drawnUntil = LockRetryPicture.letsGo(began), redraws = 0
        for sign in Self.homes[home].signs.map(Home.at) {
            #expect(sign < drawnUntil)
            if await picture.outlived(bySignAt: sign) { drawnUntil = LockRetryPicture.letsGo(sign); redraws += 1 }
            #expect(drawnUntil >= sign.addingTimeInterval(widgetSafetyRetryStaleAfter))
        }
        #expect(redraws == Self.homes[home].redraws)
    }

    @Test("Arm is no key on any picture planned before the store lets go")
    func planned() throws {
        let home = Home()
        _ = try home.retrying(alarm: "disarmed")
        let context = try home.store.snapshot(), arms = home.cards.filter { !$0.card.actions.isEmpty }
        #expect(!arms.isEmpty && arms.allSatisfy { !alarmRetryActive(context.alarmOperation, now: $0.at) })
    }
}
