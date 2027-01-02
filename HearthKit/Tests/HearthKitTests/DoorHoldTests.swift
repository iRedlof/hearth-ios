import Foundation
import Testing
@testable import HearthKit

/// A tap meant for Close, Stop, Lock, Check again, Settings or Sign in must never open or unlock: Open and Unlock that have taken the place of
/// one of them on the Alarm card take no tap for `KeyHold.doorHolds`, whoever moved the door.
@Suite("Open and Unlock in another key's place take no tap for a while")
struct DoorHoldTests {
    static let holds = KeyHold.doorHolds, more = KeyHold.holdsAfterTap

    enum Door: CaseIterable {
        case front, garage
        var id: String { self == .front ? ArmHoldHome.lock : ArmHoldHome.garage }
        var secured: String { self == .front ? "locked" : "closed" }
        var unsecured: String { self == .front ? "unlocked" : "open" }
        var secures: String { self == .front ? "lock" : "close" }
        var opens: String { self == .front ? "unlock" : "open" }
    }

    /// Lock or Close on the card, the door secure by now, and the new card handed over at 0. `tapped`: from this card.
    private func secured(_ door: Door, byThisCard tapped: Bool) throws -> ArmHoldHome {
        let home = ArmHoldHome()
        home.set(door.id, door.unsecured)
        try home.draw(at: -600)
        #expect(home.key(door) == door.secures)
        home.set(door.id, door.secured)
        if tapped {
            let id = try #require(try home.tap(door, door.secures, at: -6))
            try home.draw(at: -5)
            #expect(home.key(door) == (door == .garage ? "stop" : nil))
            try home.end(door, id)
        }
        try home.draw(at: 0)
        #expect(home.key(door) == door.opens)
        return home
    }

    @Test("They send nothing for as long as it holds, and one goes out after it", arguments: Door.allCases, [true, false])
    func holds(door: Door, byThisCard: Bool) throws {
        for seconds in [0, 0.5, 2, 5, 20, 60, 150, Self.holds - 0.1] {
            #expect(try secured(door, byThisCard: byThisCard).tap(door, door.opens, at: seconds) == nil, "sent at \(seconds) s")
        }
        #expect(try secured(door, byThisCard: byThisCard).tap(door, door.opens, at: Self.holds) != nil)
    }

    @Test("A held tap changes no command and no revision, and it holds at least that much longer", arguments: Door.allCases)
    func heldTap(door: Door) throws {
        let home = try secured(door, byThisCard: true), before = try home.store.snapshot()
        #expect(try home.tap(door, door.opens, at: Self.holds - 5) == nil)
        let after = try home.store.snapshot()
        #expect(after.alarmOperation == before.alarmOperation && after.alarmRevision == before.alarmRevision)
        #expect(after.doorOperation == before.doorOperation && after.doorActionRevision == before.doorActionRevision)
        #expect(try home.tap(door, door.opens, at: Self.holds + 1) == nil)
        #expect(try home.tap(door, door.opens, at: Self.holds + 1 + Self.more) != nil)
    }

    @Test("Stop is never held, Close in Open's place and Lock in Unlock's only their own 8 s", arguments: Door.allCases)
    func securingFree(door: Door) throws {
        let home = try secured(door, byThisCard: true)
        #expect(try home.tap(door, door.opens, at: 1) == nil)
        home.set(door.id, door.unsecured)                       // someone else opened it
        try home.draw(at: 2)
        #expect(home.key(door) == door.secures)
        #expect(try home.tap(door, door.secures, at: 2.1) == nil)
        let id = try #require(try home.tap(door, door.secures, at: 2 + (door == .garage ? KeyHold.closeHolds : KeyHold.relockHolds)))
        guard door == .garage else { return }
        try home.draw(at: 11)
        #expect(home.key(door) == "stop")
        #expect(try home.tap(door, "stop", at: 11.1, replacing: id) != nil)
    }

    @Test("Open or Unlock that was there all along isn't held", arguments: Door.allCases)
    func notHeld(door: Door) throws {
        let home = ArmHoldHome()
        try home.draw(at: -600)
        try home.draw(at: 0)
        #expect(home.cards.count == 1)
        #expect(home.card.unlockDimmed != true && home.card.garage?.openDimmed != true)
        #expect(try home.tap(door, door.opens, at: 0.1) != nil)
    }

    @Test("Try again after a refused Unlock waits 5 s, then sends once")
    func refusedUnlock() throws {
        let home = ArmHoldHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap(.front, "unlock", at: 0))
        try home.draw(at: 1)                                    // this timeline plans Check again for its deadline
        #expect(home.cards.contains { $0.card.lockHeld?.key == .checkAgain })
        try home.endLock(id, .refused, at: 2)
        try home.draw(at: 2.1)
        #expect(home.card.lockHeld?.key == .tryAgain && home.card.unlockDimmed == true)
        #expect(try home.tap(.front, "unlock", at: 4) == nil)
        #expect(try home.tap(.front, "unlock", at: 7.2) != nil)
        #expect(try home.tap(.front, "unlock", at: 7.3) == nil)
    }

    /// The home's answer while the Unlock runs: `state`, changed at `changed`, read at `seconds`.
    private func answer(_ home: ArmHoldHome, _ id: String, _ state: String, at seconds: TimeInterval, changed: TimeInterval) throws {
        let since = ISO8601DateFormatter().string(from: ArmHoldHome.at(changed)), lock = ArmHoldHome.lock
        let json = #"{"entity_id":"\#(lock)","state":"\#(state)","last_changed":"\#(since)","attributes":{}}"#
        _ = try #require(try home.store.observeAlarmOperation(expectedScope: home.card.requestScope, operationID: id,
            reading: HaStateReading(entityID: lock, json: json, checkedAt: ArmHoldHome.at(seconds))))
    }

    /// An Unlock from 0 that was sent; the home says `state` again after 5 s, and the card is handed over with that at 5.8 s.
    /// `garageRuns`: an Open runs beside it, whose own drawings come after the Unlock's deadline too.
    private func unlockAnswered(_ state: String, garageRuns: Bool = false) throws -> (home: ArmHoldHome, id: String) {
        let home = ArmHoldHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap(.front, "unlock", at: 0))
        #expect(try home.store.claimLockStepDispatch(expectedScope: home.card.requestScope, operationID: id,
                                                     now: ArmHoldHome.at(0.1)) == .claimed)
        try home.draw(at: 0.4)
        if garageRuns { #expect(try home.tap(.garage, "open", at: 1) != nil) }
        try answer(home, id, state, at: 5.4, changed: 5)
        try home.draw(at: 5.8)
        #expect(home.card.lockProgress != nil)
        return (home, id)
    }
    /// The first card with a Try again that takes a tap, and that it comes `seconds` after 0.
    private func expectBright(_ home: ArmHoldHome, at seconds: TimeInterval) throws {
        let bright = try #require(home.cards.first { $0.card.lockHeld?.key == .tryAgain && $0.card.unlockDimmed != true })
        #expect(abs(bright.at.timeIntervalSince(ArmHoldHome.at(seconds))) < 0.01)
    }

    @Test("Try again right after Unlocking waits 5 s, then is bright by itself and sends once", arguments: [WidgetHeldOutcome.wrongEnd, .jammed])
    func afterTheRunningCard(outcome: WidgetHeldOutcome) throws {
        let jammed = outcome == .jammed, state = jammed ? "jammed" : "locked", deadline = Self.unlockDeadline
        let (home, id) = try unlockAnswered(state), ends = deadline + 5.3
        #expect(!home.cards.contains { $0.card.lockHeld?.key == .checkAgain })
        home.set(ArmHoldHome.lock, state)
        try home.endLock(id, outcome, at: deadline + 0.3)
        try home.draw(at: deadline + 0.3)
        #expect(home.card.lockHeld?.key == .tryAgain && home.card.unlockDimmed == true)
        try expectBright(home, at: ends)
        for seconds in [deadline + 1.6, ends - 0.1] {
            #expect(try home.tap("unlock", at: seconds, on: ArmHoldHome.lock, jammedRetry: jammed) == nil)
        }
        #expect(try home.tap("unlock", at: ends + 0.1, on: ArmHoldHome.lock, jammedRetry: jammed) != nil)
        #expect(try home.tap("unlock", at: ends + 0.2, on: ArmHoldHome.lock, jammedRetry: jammed) == nil)
    }

    /// Until its end is stored, the card planned for the deadline says "Didn't unlock", and its key sends Unlock.
    @Test("Unlock planned for the deadline of an Unlock that failed waits from then on and is bright by itself, without another hand-over",
          arguments: [false, true])
    func plannedUnlock(garageRuns: Bool) throws {
        let home = try unlockAnswered("locked", garageRuns: garageRuns).home, deadline = Self.unlockDeadline
        let ended = home.cards.filter { $0.card.lockHeld != nil }, first = try #require(ended.first)
        #expect(ended.allSatisfy { $0.card.doorAction == .unlock && !$0.card.commandPending })
        #expect(first.at == ArmHoldHome.at(deadline) && first.card.unlockDimmed == true)
        let bright = try #require(ended.first { $0.card.unlockDimmed != true })
        #expect(abs(bright.at.timeIntervalSince(ArmHoldHome.at(deadline + 5))) < 0.01)
        let hold = try #require(try home.store.snapshot().lockHold)
        #expect([-0.1, 0.2, 4.9, 5.1].map { hold.holds(at: ArmHoldHome.at(deadline + $0)) } == [false, true, true, false])
    }

    @Test("Try again handed over long after its deadline waits 5 s from then on, and drawn again no longer")
    func lateHandOver() throws {
        let (home, id) = try unlockAnswered("locked"), handed = Self.unlockDeadline + 4
        try home.endLock(id, .wrongEnd, at: Self.unlockDeadline + 0.3)
        try home.draw(at: handed)
        try expectBright(home, at: handed + 5)
        #expect(try home.tap(.front, "unlock", at: handed + 2) == nil)
        try home.draw(at: handed + 2.2)                         // iOS draws the card again after a tap
        #expect(home.card.lockHeld?.key == .tryAgain && home.card.unlockDimmed == true)
        try expectBright(home, at: handed + 5)
        #expect(try home.tap(.front, "unlock", at: handed + 4.9) == nil)
        #expect(try home.tap(.front, "unlock", at: handed + 5.5) != nil)
    }

    @Test("With no hand-over since, a tap after the deadline is held by the plan alone, then Try again waits and sends")
    func asleepAtTheDeadline() throws {
        let home = try unlockAnswered("locked").home, tapped = Self.unlockDeadline + 1.6
        _ = try home.store.expireAlarmOperation(now: ArmHoldHome.at(tapped))     // the key's action does this first
        #expect(try home.tap(.front, "unlock", at: tapped) == nil)
        #expect(try home.store.snapshot().lockHold?.holds(at: ArmHoldHome.at(tapped)) == true)
        try home.draw(at: tapped + 0.2)
        #expect(home.card.lockHeld?.key == .tryAgain && home.card.unlockDimmed == true)
        try expectBright(home, at: tapped + 5.2)
        #expect(try home.tap(.front, "unlock", at: Self.unlockDeadline + 9.6) != nil)
    }

    @Test("A planned Unlock that no longer comes leaves no wait behind")
    func planChanged() throws {
        let (home, id) = try unlockAnswered("locked"), deadline = Self.unlockDeadline
        #expect(home.cards.contains { $0.card.unlockDimmed == true })
        try answer(home, id, "unlocking", at: 8, changed: 7)
        try home.draw(at: 8.2)
        #expect(!home.cards.contains { $0.card.unlockDimmed == true })
        #expect(try home.store.snapshot().lockHold?.holds(at: ArmHoldHome.at(deadline + 1)) != true)
        try home.endLock(id, .wrongEnd, at: deadline + 0.3)
        try home.draw(at: deadline + 0.3)
        try expectBright(home, at: deadline + 5.3)
    }

    @Test("A Try again that comes before the time it was planned for waits from its own hand-over")
    func earlierThanPlanned() throws {
        let (home, id) = try unlockAnswered("locked")
        try home.endLock(id, .refused, at: 8)
        try home.draw(at: 8.2)
        #expect(home.card.unlockDimmed == true)
        try expectBright(home, at: 13.2)
    }

    /// An Unlock from 0 that the home refuses before its running card was drawn, and the card after it, at 0.4 s.
    private func refusedAtOnce() throws -> ArmHoldHome {
        let home = ArmHoldHome()
        try home.draw(at: -600)
        try home.endLock(try #require(try home.tap(.front, "unlock", at: 0)), .refused, at: 0.3)
        try home.draw(at: 0.4)
        #expect(home.card.lockHeld?.key == .tryAgain && home.card.unlockDimmed == true)
        return home
    }

    @Test("The same Try again drawn again later doesn't wait anew")
    func drawnAgain() throws {
        let home = try refusedAtOnce()
        for seconds in [6.0, 20] {
            try home.draw(at: seconds)
            #expect(home.card.lockHeld?.key == .tryAgain)
            #expect(!home.cards.contains { $0.card.unlockDimmed == true })
        }
        try home.draw(at: 40)                                   // its time is over: the plain key again
        #expect(home.card.lockRetry == nil && home.key(.front) == "unlock" && home.card.unlockDimmed != true)
        #expect(try home.tap(.front, "unlock", at: 40.1) != nil)
    }

    @Test("The ordinary Open or Unlock never gets Try again's wait: on the first card, after an Arm, and after the long wait that follows a Close or Lock",
          arguments: Door.allCases)
    func ordinaryKey(door: Door) throws {
        let home = ArmHoldHome()
        func expectFree() {
            #expect(home.key(door) == door.opens)
            #expect(!home.cards.contains { $0.card.unlockDimmed == true || $0.card.garage?.openDimmed == true })
        }
        try home.draw(at: 0)
        expectFree()
        let arm = try #require(try home.tap("armHome", at: 1))
        try home.draw(at: 1.2)
        try home.end(arm)
        try home.draw(at: 2)
        expectFree()
        let opened = try #require(try home.tap(door, door.opens, at: 2.1))
        try home.draw(at: 2.3)
        try home.end(door, opened, at: 4)
        home.set(door.id, door.unsecured)
        try home.draw(at: 5)
        #expect(try home.tap(door, door.secures, at: 6) == nil)         // Close and Lock wait their own 8 s there
        let closed = try #require(try home.tap(door, door.secures, at: 13))
        #expect(try home.tap(door, door.secures, at: 13.1) == nil)       // one command
        try home.draw(at: 13.2)
        try home.end(door, closed, at: 16)
        home.set(door.id, door.secured)
        try home.draw(at: 17)
        #expect(home.card.unlockDimmed == true || home.card.garage?.openDimmed == true)     // the 3 minutes, as before
        try home.draw(at: 17 + Self.holds + 1)
        expectFree()
        #expect(try home.tap(door, door.opens, at: 17 + Self.holds + 1.1) != nil)
    }

    /// The failed Close or Lock is from before anything was kept, so the 3 minutes don't apply either.
    @Test("The ordinary Open or Unlock never waits because of a Close or Lock that failed", arguments: Door.allCases)
    func afterAFailedCloseOrLock(door: Door) throws {
        let home = ArmHoldHome(), ended = ArmHoldHome.at(-500)
        home.garageStops = false
        home.set(door.id, door.unsecured)
        try home.draw(at: -600)
        let id = try #require(try home.tap(door, door.secures, at: -590)), scope = home.card.requestScope
        if door == .front {
            _ = try #require(try home.store.finishLockStep(expectedScope: scope, operationID: id, outcome: .wrongEnd, heldSince: nil, now: ended))
        } else {
            _ = try #require(try home.store.finishGarageStep(expectedScope: scope, operationID: id, outcome: .wrongEnd, heldSince: nil, now: ended))
        }
        try home.editFile { $0["lockHold"] = nil; $0["garageHold"] = nil }
        home.set(door.id, door.secured)
        try home.draw(at: 0)
        #expect(door == .front ? home.card.lockHeld?.key == .rowAction : home.card.garage?.held?.key == .rowAction)
        #expect((door == .front ? home.card.lockHeldOperation : home.card.garage?.heldOperation) == id && home.key(door) == door.opens)
        #expect(!home.cards.contains { $0.card.unlockDimmed == true || $0.card.garage?.openDimmed == true })
        #expect(try home.tap(door, door.opens, at: 0.1) != nil)
    }

    @Test("Another command's Try again waits again, also when no running card came between")
    func nextCommand() throws {
        let home = try refusedAtOnce()
        try home.endLock(try #require(try home.tap(.front, "unlock", at: 5.5)), .refused, at: 5.7)
        try home.draw(at: 5.8)
        #expect(home.card.unlockDimmed == true)
        try expectBright(home, at: 10.8)
    }

    @Test("Try again that comes back after a card without a key doesn't wait anew")
    func comesBack() throws {
        let home = try refusedAtOnce()
        home.set(ArmHoldHome.lock, "unavailable")
        try home.draw(at: 10)
        #expect(home.key(.front) == nil && home.card.lockRetry == nil)
        home.set(ArmHoldHome.lock, "locked")
        try home.draw(at: 20)
        #expect(home.card.lockHeld?.key == .tryAgain && home.card.unlockDimmed != true)
    }

    @Test("The long wait isn't cut short by Try again's, and none follows it")
    func longWaitStays() throws {
        let home = ArmHoldHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap(.front, "unlock", at: -300))
        try home.draw(at: -5)
        #expect(home.card.lockHeld?.key == .checkAgain)
        try home.endLock(id, .refused, at: -1)
        try home.draw(at: 0, noted: false)
        #expect(try home.tap(.front, "unlock", at: 5) == nil)   // held from this tap on
        try home.draw(at: 5.1)
        #expect(home.card.lockHeld?.key == .tryAgain && home.card.unlockDimmed == true)
        #expect(try home.tap(.front, "unlock", at: 15) == nil)
    }

    @Test("The garage's Try again after a refused Open waits 5 s, then sends once")
    func refusedOpen() throws {
        let home = ArmHoldHome()
        home.garageStops = false
        try home.draw(at: -600)
        let id = try #require(try home.tap(.garage, "open", at: 0))
        try home.draw(at: 1)
        _ = try #require(try home.store.finishGarageStep(expectedScope: home.card.requestScope, operationID: id, outcome: .refused,
                                                         heldSince: nil, now: ArmHoldHome.at(2)))
        try home.draw(at: 2.1)
        #expect(home.card.garage?.held?.key == .tryAgain && home.card.garage?.openDimmed == true)
        let bright = try #require(home.cards.first { $0.card.garage?.openDimmed != true })
        #expect(abs(bright.at.timeIntervalSince(ArmHoldHome.at(7.1))) < 0.01 && bright.card.garage?.held?.key == .tryAgain)
        #expect(try home.tap(.garage, "open", at: 3) == nil)
        #expect(try home.tap(.garage, "open", at: 7.2) != nil)
        #expect(try home.tap(.garage, "open", at: 7.3) == nil)
    }

    /// This phone's own Unlock from 0, for whose deadline Check again is planned; it ends as `outcome`, and the new card with
    /// Try again is handed over, `after` its deadline.
    private func unlockEnded(_ outcome: WidgetHeldOutcome, after: TimeInterval) throws -> ArmHoldHome {
        let home = ArmHoldHome(), deadline = Self.unlockDeadline
        try home.draw(at: -600)
        let id = try #require(try home.tap(.front, "unlock", at: 0))
        try home.draw(at: 1)
        #expect(home.cards.contains { $0.at == ArmHoldHome.at(deadline) && $0.card.lockHeld?.key == .checkAgain })
        if outcome == .jammed { home.set(ArmHoldHome.lock, "jammed") }
        try home.endLock(id, outcome, at: deadline + after)
        try home.draw(at: deadline + after)
        let jammed = outcome == .jammed
        #expect(home.card.lockHeld?.key == .tryAgain)
        #expect(home.card.lockRetryJammed == jammed)
        return home
    }
    static let unlockDeadline = WidgetProgressAction.unlock.timing.deadline

    @Test("Try again after an Unlock that ended at its deadline waits 5 s, then is bright by itself and sends, once",
          arguments: [WidgetHeldOutcome.jammed, .wrongEnd], [0, 0.2, KeyHold.plannedCountsBeforeRetry - 0.1])
    func endedAtDeadline(outcome: WidgetHeldOutcome, after: TimeInterval) throws {
        let home = try unlockEnded(outcome, after: after), jammed = outcome == .jammed, handed = Self.unlockDeadline + after
        #expect(home.card.unlockDimmed == true)
        func brightAtItsEnd() throws {
            let bright = try #require(home.cards.first { $0.card.unlockDimmed != true })
            #expect(abs(bright.at.timeIntervalSince(ArmHoldHome.at(handed + 5))) < 0.01 && bright.card.lockHeld?.key == .tryAgain)
        }
        try brightAtItsEnd()
        #expect(try home.tap("unlock", at: handed + 1, on: ArmHoldHome.lock, jammedRetry: jammed) == nil)
        try home.draw(at: handed + 1.2)                         // iOS draws the card again after a tap
        #expect(home.card.unlockDimmed == true)
        try brightAtItsEnd()
        #expect(try home.tap("unlock", at: handed + 4.9, on: ArmHoldHome.lock, jammedRetry: jammed) == nil)
        #expect(try home.tap("unlock", at: handed + 6, on: ArmHoldHome.lock, jammedRetry: jammed) != nil)
        #expect(try home.tap("unlock", at: handed + 7, on: ArmHoldHome.lock, jammedRetry: jammed) == nil)
    }

    @Test("After a tap on Check again the long wait applies, also when Try again was already waiting",
          arguments: [WidgetHeldOutcome.jammed, .wrongEnd])
    func tappedWhileRetryWaits(outcome: WidgetHeldOutcome) throws {
        let home = try unlockEnded(outcome, after: 0.2), tapped = Self.unlockDeadline + 1, jammed = outcome == .jammed
        let id = try #require(try home.store.snapshot().alarmOperation?.id)
        _ = try #require(try home.store.recheckLockOperation(expectedScope: home.card.requestScope, operationID: id,
                                                             now: ArmHoldHome.at(tapped)))
        try home.draw(at: tapped + 0.2)
        #expect(home.card.lockHeld?.key == .tryAgain && home.card.unlockDimmed == true)
        #expect(try home.tap("unlock", at: tapped + 10, on: ArmHoldHome.lock, jammedRetry: jammed) == nil)
        if !jammed { #expect(try home.tap("unlock", at: tapped + Self.holds - 1, on: ArmHoldHome.lock) == nil) }
    }

    @Test("While Try again waits, Stop that takes its place is free, and Lock and Close wait their own 8 s",
          arguments: [(Door.front, "unlocked", "lock"), (.garage, "open", "close"), (.garage, "opening", "stop")])
    func securingWhileRetryWaits(door: Door, state: String, key: String) throws {
        let home = ArmHoldHome(), ended = (door == .front ? WidgetProgressAction.unlock : .garageOpen).timing.deadline + 0.2
        home.garageStops = key == "stop"
        try home.draw(at: -600)
        let id = try #require(try home.tap(door, door.opens, at: 0))
        try home.draw(at: 1)
        if door == .front { try home.endLock(id, .wrongEnd, at: ended) } else {
            _ = try #require(try home.store.finishGarageStep(expectedScope: home.card.requestScope, operationID: id, outcome: .wrongEnd,
                                                             heldSince: nil, now: ArmHoldHome.at(ended)))
        }
        try home.draw(at: ended)
        #expect(home.card.unlockDimmed == true || home.card.garage?.openDimmed == true)
        home.set(door.id, state)
        try home.draw(at: ended + 1)
        #expect(home.key(door) == key)
        let sent = try home.tap(door, key, at: ended + 1.1)
        #expect((sent == nil) == (key != "stop"))
        if key != "stop" { #expect(try home.tap(door, key, at: ended + 1.1 + max(KeyHold.closeHolds, KeyHold.relockHolds)) != nil) }
    }

    @Test("Try again is held when a planned Check again had stood there longer",
          arguments: [WidgetHeldOutcome.jammed, .wrongEnd], [KeyHold.plannedCountsBeforeRetry, 20])
    func endedLongAfterDeadline(outcome: WidgetHeldOutcome, after: TimeInterval) throws {
        let home = try unlockEnded(outcome, after: after), jammed = outcome == .jammed, tapped = Self.unlockDeadline + after + 3
        #expect(home.card.unlockDimmed == true)
        #expect(try home.tap("unlock", at: tapped, on: ArmHoldHome.lock, jammedRetry: jammed) == nil)
    }

    /// An Unlock from 0 whose Check again, planned for its deadline, is tapped 1 s after it; the lock is `state` by then.
    private func checkedAgain(_ state: String) throws -> ArmHoldHome {
        let home = ArmHoldHome(), tapped = Self.unlockDeadline + 1
        try home.draw(at: -600)
        let id = try #require(try home.tap(.front, "unlock", at: 0))
        try home.draw(at: 1)
        #expect(home.cards.contains { $0.at == ArmHoldHome.at(Self.unlockDeadline) && $0.card.lockHeld?.key == .checkAgain })
        home.set(ArmHoldHome.lock, state)
        _ = try #require(try home.store.recheckLockOperation(expectedScope: home.card.requestScope, operationID: id,
                                                             now: ArmHoldHome.at(tapped)))
        try home.draw(at: tapped + 0.2)
        return home
    }

    @Test("Unlock in the place of a tapped Check again is held, then free")
    func afterTappedCheckAgain() throws {
        let home = try checkedAgain("locked"), handed = Self.unlockDeadline + 1.2
        #expect(home.card.lockHeld?.key == .tryAgain && home.card.lockRetry == "unlock" && home.card.unlockDimmed == true)
        #expect(try home.tap("unlock", at: handed + 0.5, on: ArmHoldHome.lock) == nil)
        #expect(try home.tap("unlock", at: handed + Self.holds - 0.1, on: ArmHoldHome.lock) == nil)
        #expect(try home.tap("unlock", at: handed + Self.holds + Self.more, on: ArmHoldHome.lock) != nil)
    }

    @Test("After a tapped Check again the front door's key is dimmed on every planned card, as Try again and then as Unlock, and bright by its own card at the end")
    func plannedAfterTappedCheckAgain() throws {
        let home = try checkedAgain("locked"), tapped = Self.unlockDeadline + 1, ends = ArmHoldHome.at(tapped + 0.2 + Self.holds)
        let retryEnds = ArmHoldHome.at(tapped + unlockRetryWindow)      // the tap ended the Unlock
        let bright = try #require(home.cards.last), dimmed = home.cards.dropLast()
        #expect(abs(bright.at.timeIntervalSince(ends)) < 0.01)
        #expect(bright.card.unlockDimmed != true && bright.card.lockHeld?.key == .rowAction && bright.card.doorAction == .unlock)
        #expect(dimmed.contains { $0.at <= retryEnds } && dimmed.contains { $0.at > retryEnds && $0.at <= retryEnds.addingTimeInterval(1) })
        for (at, card) in dimmed {
            #expect(card.unlockDimmed == true, "at \(at)")
            let key: WidgetHeldKey = at <= retryEnds ? .tryAgain : .rowAction, retry: String? = at <= retryEnds ? "unlock" : nil
            #expect(card.lockHeld?.key == key && card.lockRetry == retry && card.doorAction == .unlock, "at \(at)")
        }
    }

    @Test("Lock in the place of a tapped Check again is free, also on a jammed lock", arguments: ["unlocked", "jammed"])
    func lockAfterTappedCheckAgain(state: String) throws {
        let home = try checkedAgain(state)
        #expect(home.key(.front) == "lock" && home.card.lockRetry == nil)
        #expect(try home.tap(.front, "lock", at: Self.unlockDeadline + 1.7) != nil)
    }

    /// The same with an Open from 0. `ended`: its own wait had ended first, with the door closed again. `stops`: a garage with Stop.
    private func garageCheckedAgain(_ state: String, ended: Bool, stops: Bool) throws -> ArmHoldHome {
        let home = ArmHoldHome(), deadline = WidgetProgressAction.garageOpen.timing.deadline
        home.garageStops = stops
        try home.draw(at: -600)
        let id = try #require(try home.tap(.garage, "open", at: 0))
        try home.draw(at: 1)
        #expect(home.cards.contains { $0.at == ArmHoldHome.at(deadline) && $0.card.garage?.held?.key == .checkAgain })
        if ended {
            _ = try #require(try home.store.finishGarageStep(expectedScope: home.card.requestScope, operationID: id, outcome: .wrongEnd,
                                                             heldSince: nil, now: ArmHoldHome.at(deadline + 0.2)))
            try home.draw(at: deadline + 0.2)
        }
        home.set(ArmHoldHome.garage, state)
        _ = try #require(try home.store.recheckDoorOperation(expectedScope: home.card.requestScope, operationID: id,
                                                             now: ArmHoldHome.at(deadline + 1)))
        try home.draw(at: deadline + 1.2)
        return home
    }

    @Test("Open in the place of a tapped Check again is held, then free", arguments: [true, false])
    func openAfterTappedCheckAgain(ended: Bool) throws {
        let home = try garageCheckedAgain("closed", ended: ended, stops: false), handed = WidgetProgressAction.garageOpen.timing.deadline + 1.2
        #expect(home.key(.garage) == "open" && home.card.garage?.openDimmed == true)
        #expect(try home.tap(.garage, "open", at: handed + 0.5) == nil)
        #expect(try home.tap(.garage, "open", at: handed + Self.holds - 0.1) == nil)
        #expect(try home.tap(.garage, "open", at: handed + Self.holds + Self.more) != nil)
    }

    @Test("In the place of a tapped Check again Stop is free, and Close waits its own 8 s", arguments: [("open", "close"), ("opening", "stop")])
    func closeAndStopAfterTappedCheckAgain(state: String, key: String) throws {
        let home = try garageCheckedAgain(state, ended: false, stops: true)
        #expect(home.key(.garage) == key)
        let handed = WidgetProgressAction.garageOpen.timing.deadline + 1.2, sent = try home.tap(.garage, key, at: handed + 0.1)
        #expect((sent == nil) == (key == "close"))
        if key == "close" { #expect(try home.tap(.garage, key, at: handed + 0.1 + KeyHold.closeHolds) != nil) }
    }

    @Test("The garage's Try again after an Open that ended at its deadline waits 5 s, then sends once; longer when Check again had stood there longer",
          arguments: [(0.2, true), (KeyHold.plannedCountsBeforeRetry, false)])
    func garageEnded(after: TimeInterval, short: Bool) throws {
        let home = ArmHoldHome(), deadline = WidgetProgressAction.garageOpen.timing.deadline
        home.garageStops = false
        try home.draw(at: -600)
        let id = try #require(try home.tap(.garage, "open", at: 0))
        try home.draw(at: 1)
        #expect(home.cards.contains { $0.at == ArmHoldHome.at(deadline) && $0.card.garage?.held?.key == .checkAgain })
        _ = try #require(try home.store.finishGarageStep(expectedScope: home.card.requestScope, operationID: id, outcome: .wrongEnd,
                                                         heldSince: nil, now: ArmHoldHome.at(deadline + after)))
        try home.draw(at: deadline + after)
        #expect(home.card.garage?.held?.key == .tryAgain)
        #expect(home.card.garage?.openDimmed == true)
        #expect(try home.tap(.garage, "open", at: deadline + after + 1) == nil)
        let sent = try home.tap(.garage, "open", at: deadline + after + 6)
        #expect((sent != nil) == short)
        #expect(try home.tap(.garage, "open", at: deadline + after + 7) == nil)
    }

    @Test("Before an Open or Unlock that isn't Try again, a planned Check again counts from its first moment", arguments: Door.allCases)
    func plannedCountsAtOnce(door: Door) throws {
        let home = ArmHoldHome(), step = door == .front ? WidgetProgressAction.unlock : .garageOpen
        home.garageStops = false
        let start = -step.timing.deadline - 0.3
        try home.draw(at: -600)
        let id = try #require(try home.tap(door, door.opens, at: start))
        try home.draw(at: start + 1)
        try home.end(door, id)                                  // 0.2 s after the deadline
        try home.draw(at: 0)
        #expect(home.key(door) == door.opens)
        #expect(home.card.lockHeld?.key != .tryAgain)
        #expect(home.card.garage?.held?.key != .tryAgain)
        #expect(try home.tap(door, door.opens, at: 5) == nil)
    }

    /// An Open on a garage without Stop that ended with an error before anything was sent, at 2; the new card comes at 3.
    private func failedOpen() throws -> ArmHoldHome {
        let home = ArmHoldHome()
        home.garageStops = false
        try home.draw(at: -600)
        let id = try #require(try home.tap(.garage, "open", at: 0))
        try home.draw(at: 1)
        #expect(home.key(.garage) == nil && home.cards.contains { $0.card.garage?.held?.key == .checkAgain })
        try home.end(.garage, id, error: "Request rejected", at: 2)
        try home.draw(at: 3)
        #expect(home.key(.garage) == "open" && home.card.garage?.held == nil)
        #expect(home.card.garage?.openDimmed == true)
        return home
    }

    @Test("Open right after Opening that ended with an error waits 5 s, then is bright by itself and sends once")
    func openAfterAnError() throws {
        let home = try failedOpen(), bright = try #require(home.cards.first { $0.card.garage?.openDimmed != true })
        #expect(abs(bright.at.timeIntervalSince(ArmHoldHome.at(8))) < 0.01)
        #expect(try home.tap(.garage, "open", at: 4) == nil)
        #expect(try home.tap(.garage, "open", at: 8.1) != nil)
        #expect(try home.tap(.garage, "open", at: 8.2) == nil)
    }

    /// The card handed over at `seconds`, from a reading that says the door changed at `changed`.
    private func card(_ home: ArmHoldHome, _ door: Door, changed: TimeInterval, at seconds: TimeInterval) throws -> AlarmSnapshot {
        let since = ISO8601DateFormatter().string(from: ArmHoldHome.at(changed)), now = ArmHoldHome.at(seconds)
        let attributes = #"{"supported_features":3,"device_class":"garage"}"#
        let json = #"{"entity_id":"\#(door.id)","state":"\#(door.secured)","last_changed":"\#(since)","attributes":\#(attributes)}"#
        let before = try home.store.snapshot()
        _ = try home.store.merge([door.id: HaStateReading(entityID: door.id, json: json, checkedAt: now)], expectedScope: before.scope,
                                 expectedAlarmRevision: before.alarmRevision, failures: [:], checkedAt: now)
        let context = try home.store.snapshot(), first = alarmStoredSnapshot(context, now: now)
        let holds = try home.store.noteAlarmKeys(alarmWidgetCards(first, context, now: now), now: now)
        return alarmWidgetCards(first, context, holds: holds, now: now)[0].card
    }

    @Test("Unlock and Open wait 5 s too when theirs wasn't sent and the door moved meanwhile, so that no line is left", arguments: Door.allCases)
    func movedMeanwhile(door: Door) throws {
        let home = ArmHoldHome(), before = ArmHoldHome.at(-60), ended = ArmHoldHome.at(2)
        home.garageStops = false
        try home.draw(at: -600)
        let id = try #require(try home.tap(door, door.opens, at: 0)), scope = home.card.requestScope
        try home.draw(at: 0.4)
        if door == .front {
            _ = try #require(try home.store.finishLockStep(expectedScope: scope, operationID: id, outcome: .notSent, heldSince: before, now: ended))
        } else {
            _ = try #require(try home.store.finishGarageStep(expectedScope: scope, operationID: id, outcome: .notSent, heldSince: before, now: ended))
        }
        let shown = try card(home, door, changed: 1, at: 2.2)
        if door == .front { #expect(shown.lockHeld == nil && shown.doorAction == .unlock && shown.unlockDimmed == true) } else {
            #expect(shown.garage?.held == nil && shown.garage?.action == .open && shown.garage?.openDimmed == true)
        }
        let stored = try home.store.snapshot(), hold = try #require(door == .front ? stored.lockHold : stored.garageHold)
        #expect(hold.holds(at: ArmHoldHome.at(7.1)) && !hold.holds(at: ArmHoldHome.at(7.3)))
    }

    @Test("Later that Open is the ordinary one: it never waits again, also after the garage couldn't be read")
    func openLongAfterAnError() throws {
        let home = try failedOpen()
        for (seconds, state) in [(40.0, "closed"), (50, "unavailable"), (60, "closed")] {
            home.set(ArmHoldHome.garage, state)
            try home.draw(at: seconds)
            #expect(home.key(.garage) == (state == "closed" ? "open" : nil))
            #expect(!home.cards.contains { $0.card.garage?.openDimmed == true })
        }
        #expect(try home.tap(.garage, "open", at: 60.1) != nil)
    }

    /// An Unlock that ended with an error before anything was sent, at 2; the new card comes at 2.1.
    private func failedUnlock() throws -> ArmHoldHome {
        let home = ArmHoldHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap(.front, "unlock", at: 0))
        try home.draw(at: 0.4)
        _ = try #require(try home.store.finishAlarmOperation(expectedScope: home.card.requestScope, operationID: id,
                                                             error: "Can't reach home", now: ArmHoldHome.at(2)))
        try home.draw(at: 2.1)
        #expect(home.card.lockHeld == nil && home.card.alarmKeyTitle(for: "unlock") == AlarmKeyText.tryAgain)
        #expect(home.card.unlockDimmed == true)
        return home
    }

    @Test("Try again after an Unlock that ended with an error waits 5 s, then is bright by itself and sends once")
    func unlockAfterAnError() throws {
        let home = try failedUnlock(), bright = try #require(home.cards.first { $0.card.unlockDimmed != true })
        #expect(abs(bright.at.timeIntervalSince(ArmHoldHome.at(7.1))) < 0.01)
        #expect(try home.tap(.front, "unlock", at: 3.1) == nil)
        #expect(try home.tap(.front, "unlock", at: 8.1) != nil)
        #expect(try home.tap(.front, "unlock", at: 8.2) == nil)
    }

    @Test("After an Unlock that failed and the long wait that someone's Lock brings, the key never waits again")
    func longWaitAfterAnError() throws {
        let home = try failedUnlock()
        home.set(ArmHoldHome.lock, "unlocked")                  // someone else, and back
        try home.draw(at: 10)
        #expect(home.key(.front) == "lock")
        home.set(ArmHoldHome.lock, "locked")
        try home.draw(at: 20)
        #expect(home.card.unlockDimmed == true)
        try home.draw(at: 20 + Self.holds + 1)
        #expect(home.key(.front) == "unlock" && home.card.unlockDimmed != true)
        #expect(try home.tap(.front, "unlock", at: 20 + Self.holds + 1.1) != nil)
    }

    @Test("Check again that iOS drew by itself at the deadline counts", arguments: Door.allCases)
    func plannedCheckAgain(door: Door) throws {
        let home = ArmHoldHome()
        home.garageStops = false
        try home.draw(at: -600)
        let id = try #require(try home.tap(door, door.opens, at: -300))
        try home.draw(at: -299)                                 // the only drawing until long past the deadline
        try home.end(door, id)
        try home.draw(at: 0)
        #expect(home.key(door) == door.opens)
        #expect(home.card.unlockDimmed == true || home.card.garage?.openDimmed == true)
        #expect(try home.tap(door, door.opens, at: 5) == nil)
    }

    @Test("Try again that is held is dimmed too")
    func heldTryAgain() throws {
        let home = ArmHoldHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap(.front, "unlock", at: -300))
        try home.draw(at: -5)
        #expect(home.card.lockHeld?.key == .checkAgain)
        try home.endLock(id, .refused, at: -1)
        try home.draw(at: 0)
        #expect(home.card.lockHeld?.key == .tryAgain && home.card.unlockDimmed == true)
    }

    @Test("Try again after Lock jammed is held when Check again stood there, then the key is Lock, which waits its own 8 s in that place")
    func jammedAfterCheckAgain() throws {
        let home = ArmHoldHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap(.front, "unlock", at: -300))
        try home.draw(at: -5)
        #expect(home.card.lockHeld?.key == .checkAgain)
        home.set(ArmHoldHome.lock, "jammed")
        try home.endLock(id, .jammed, at: -1)
        try home.draw(at: 0)
        #expect(home.card.lockRetryJammed == true && home.card.unlockDimmed == true)
        #expect(try home.tap("unlock", at: 5, on: ArmHoldHome.lock, jammedRetry: true) == nil)
        try home.draw(at: 30)
        #expect(home.key(.front) == "lock" && home.card.unlockDimmed != true)
        #expect(try home.tap(.front, "lock", at: 30.1) == nil)
        #expect(try home.tap(.front, "lock", at: 30 + KeyHold.relockHolds) != nil)
    }

    @Test("Open and Unlock after Settings or Sign in are held, and Arm waits 8 s there", arguments: Door.allCases, ["Check the token in Settings", "Sign in again"])
    func afterSettings(door: Door, problem: String) throws {
        let home = ArmHoldHome()
        try home.draw(at: -600)
        try home.draw(at: -300, unreachable: true, problem: problem)
        #expect(home.key(door) == nil)
        try home.draw(at: 0)
        #expect(home.key(door) == door.opens)
        #expect(try home.tap(door, door.opens, at: 5) == nil)
        #expect(try home.tap("armHome", at: 5) == nil)
        #expect(try home.tap("armHome", at: 8) != nil)
    }

    @Test("Open after Stop is held, also when its own Open had failed")
    func afterStop() throws {
        let home = ArmHoldHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap(.garage, "open", at: -6))
        try home.draw(at: -5)
        #expect(home.key(.garage) == "stop")
        try home.end(.garage, id, error: "Request rejected")
        try home.draw(at: 0)
        #expect(home.key(.garage) == "open")
        #expect(try home.tap(.garage, "open", at: 5) == nil)
        #expect(home.card.garage?.openDimmed == true)
    }

    @Test("Open after Check again is held")
    func afterCheckAgain() throws {
        let home = ArmHoldHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap(.garage, "open", at: -300))
        try home.draw(at: -5)                                   // past its deadline, no answer
        #expect(home.card.garage?.held?.key == .checkAgain)
        try home.end(.garage, id)
        try home.draw(at: 0)
        #expect(home.key(.garage) == "open")
        #expect(try home.tap(.garage, "open", at: 5) == nil)
    }

    @Test("A Close or Lock tapped on a card drawn before this rule counts too", arguments: Door.allCases)
    func firstAfterUpdate(door: Door) throws {
        let home = ArmHoldHome()
        home.set(door.id, door.unsecured)
        try home.draw(at: -600, noted: false)
        let id = try #require(try home.tap(door, door.secures, at: -3))
        home.set(door.id, door.secured)
        try home.end(door, id)
        try home.draw(at: 0)
        #expect(try home.tap(door, door.opens, at: 5) == nil)
    }

    @Test("A key drawn without being noted is held from its first tap on", arguments: Door.allCases)
    func notNoted(door: Door) throws {
        let home = ArmHoldHome()
        home.set(door.id, door.unsecured)
        try home.draw(at: -600)
        home.set(door.id, door.secured)
        try home.draw(at: 0, noted: false)
        #expect(try home.tap(door, door.opens, at: 5) == nil)
        try home.draw(at: 5.1)                                  // iOS draws the card again after a tap
        #expect(home.card.unlockDimmed == true || home.card.garage?.openDimmed == true)
        #expect(try home.tap(door, door.opens, at: 5 + Self.holds - 0.1) == nil)
        #expect(try home.tap(door, door.opens, at: 5 + Self.holds + Self.more) != nil)
    }

    @Test("Each place waits for itself", arguments: Door.allCases)
    func placesApart(door: Door) throws {
        let other: Door = door == .front ? .garage : .front
        #expect(try secured(door, byThisCard: true).tap(other, other.opens, at: 1) != nil)
        let home = try secured(door, byThisCard: true)
        #expect(try home.tap("armHome", at: 1) != nil)
        #expect(home.card.armDimmed != true)
    }

    @Test("A held tap owes no notice about an Arm and silences none; an Arm that goes out adds its own")
    func heldTapsAndNotices() throws {
        let home = ArmHoldHome()
        func arm(at seconds: TimeInterval) throws -> String? {
            try home.store.beginAlarmOperation(expectedScope: home.card.requestScope, expectedRevision: home.card.alarmRevision,
                entityID: ArmHoldHome.panel, action: "armHome", owesNotice: true, now: ArmHoldHome.at(seconds))?.alarmOperation?.id
        }
        try home.draw(at: -600)
        let first = try #require(try arm(at: -599))
        try home.end(first)
        home.set(ArmHoldHome.panel, "armed_home")
        home.set(ArmHoldHome.lock, "unlocked")
        try home.draw(at: -300)
        home.set(ArmHoldHome.panel, "disarmed")
        home.set(ArmHoldHome.lock, "locked")
        try home.draw(at: 0)
        let before = try home.store.snapshot()
        #expect(before.armNotices.map(\.operationID) == [first])
        #expect(try arm(at: 5) == nil)
        #expect(try home.tap(.front, "unlock", at: 6) == nil)
        let after = try home.store.snapshot()
        #expect(after.armNotices == before.armNotices)
        #expect(after.alarmOperation == before.alarmOperation)
        let second = try #require(try arm(at: ArmHoldTests.holds + 1))
        let notices = try home.store.snapshot().armNotices
        #expect(notices.map(\.operationID) == [first, second])
        #expect(notices.first?.decision == .silent)
    }

    @Test("They are dimmed as long as they are held, then bright by an entry of their own, all from one read", arguments: Door.allCases)
    func dimmed(door: Door) throws {
        let home = try secured(door, byThisCard: false)
        let during: [TimeInterval] = KeyHold.redraws.filter { $0 < Self.holds }
        let seconds: [TimeInterval] = [0] + during + [Self.holds]
        let dates: [Date] = seconds.map { ArmHoldHome.at($0) }
        #expect(home.cards.map(\.at) == dates)
        func dim(_ card: AlarmSnapshot) -> [Bool] { [card.unlockDimmed == true, card.garage?.openDimmed == true, card.armDimmed == true] }
        let held: [Bool] = [door == .front, door == .garage, false], bright = [false, false, false]
        let drawn: [[Bool]] = home.cards.map { dim($0.card) }
        #expect(drawn.dropLast().allSatisfy { $0 == held })
        #expect(drawn.last == bright)
        home.set(door.id, door.unsecured)
        try home.draw(at: 10)
        // Open and Unlock are gone; Close or Lock in their place is dimmed for its own 8 s, and bright by the last card.
        #expect(home.cards.map(\.at) == [10, 12, 18].map(ArmHoldHome.at))
        for (at, card) in home.cards {
            #expect(dim(card) == bright)
            let rests = at < ArmHoldHome.at(18)
            #expect((card.lockDimmed == true) == (door == .front && rests))
            #expect((card.garage?.closeDimmed == true) == (door == .garage && rests))
        }
    }

    @Test("A stored file that knows only Arm's hold is still read", arguments: Door.allCases)
    func olderFile(door: Door) throws {
        let home = try secured(door, byThisCard: false)
        try home.editFile { $0["lockHold"] = nil; $0["garageHold"] = nil }
        #expect(try home.tap(door, door.opens, at: 5) != nil)
    }
}

private extension ArmHoldHome {
    /// What the door's key sends on the card as drawn; nil: nothing.
    func key(_ door: DoorHoldTests.Door) -> String? { door == .front ? card.doorAction?.rawValue : card.garage?.action?.rawValue }

    func tap(_ door: DoorHoldTests.Door, _ action: String, at seconds: TimeInterval, replacing: String? = nil) throws -> String? {
        if door == .front { return try tap(action, at: seconds, on: Self.lock) }
        return try store.beginDoorOperation(expectedScope: card.requestScope, expectedRevision: card.garage?.actionRevision ?? "",
            entityID: Self.garage, action: action, replacingID: replacing, now: Self.at(seconds))?.doorOperation?.id
    }
    func endLock(_ id: String, _ outcome: WidgetHeldOutcome, at seconds: TimeInterval) throws {
        _ = try #require(try store.finishLockStep(expectedScope: card.requestScope, operationID: id, outcome: outcome,
                                                  heldSince: nil, now: Self.at(seconds)))
    }
    func end(_ door: DoorHoldTests.Door, _ id: String, error: String? = nil, at seconds: TimeInterval = -0.1) throws {
        if door == .front { return try end(id, error: error) }
        _ = try #require(try store.finishDoorOperation(expectedScope: card.requestScope, operationID: id, error: error, now: Self.at(seconds)))
    }
}
