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

    @Test("Lock, Close and Stop are never held", arguments: Door.allCases)
    func securingFree(door: Door) throws {
        let home = try secured(door, byThisCard: true)
        #expect(try home.tap(door, door.opens, at: 1) == nil)
        home.set(door.id, door.unsecured)                       // someone else opened it
        try home.draw(at: 2)
        #expect(home.key(door) == door.secures)
        let id = try #require(try home.tap(door, door.secures, at: 2.1))
        guard door == .garage else { return }
        try home.draw(at: 3)
        #expect(home.key(door) == "stop")
        #expect(try home.tap(door, "stop", at: 3.1, replacing: id) != nil)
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

    @Test("Try again after a refused Unlock sends at once")
    func refusedUnlock() throws {
        let home = ArmHoldHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap(.front, "unlock", at: 0))
        try home.draw(at: 1)                                    // this timeline plans Check again for its deadline
        #expect(home.cards.contains { $0.card.lockHeld?.key == .checkAgain })
        try home.endLock(id, .refused, at: 2)
        try home.draw(at: 2.1)
        #expect(home.card.lockHeld?.key == .tryAgain && home.card.unlockDimmed != true)
        #expect(try home.tap(.front, "unlock", at: 4) != nil)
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

    @Test("Try again after an Unlock that ended at its deadline sends, once",
          arguments: [WidgetHeldOutcome.jammed, .wrongEnd], [0, 0.2, KeyHold.plannedCountsBeforeRetry - 0.1])
    func endedAtDeadline(outcome: WidgetHeldOutcome, after: TimeInterval) throws {
        let home = try unlockEnded(outcome, after: after), jammed = outcome == .jammed
        #expect(home.card.unlockDimmed != true)
        let tapped = Self.unlockDeadline + after + 3
        #expect(try home.tap("unlock", at: tapped, on: ArmHoldHome.lock, jammedRetry: jammed) != nil)
        #expect(try home.tap("unlock", at: tapped + 1, on: ArmHoldHome.lock, jammedRetry: jammed) == nil)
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

    @Test("Close and Stop in the place of a tapped Check again are free", arguments: [("open", "close"), ("opening", "stop")])
    func closeAndStopAfterTappedCheckAgain(state: String, key: String) throws {
        let home = try garageCheckedAgain(state, ended: false, stops: true)
        #expect(home.key(.garage) == key)
        #expect(try home.tap(.garage, key, at: WidgetProgressAction.garageOpen.timing.deadline + 1.3) != nil)
    }

    @Test("The garage's Try again: free after an Open that ended at its deadline, held when Check again had stood there longer",
          arguments: [(0.2, false), (KeyHold.plannedCountsBeforeRetry, true)])
    func garageEnded(after: TimeInterval, held: Bool) throws {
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
        let dimmed = home.card.garage?.openDimmed == true
        #expect(dimmed == held)
        let sent = try home.tap(.garage, "open", at: deadline + after + 3)
        #expect((sent == nil) == held)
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

    @Test("Try again after a failed Open on a garage without Stop sends at once")
    func failedOpenWithoutStop() throws {
        let home = ArmHoldHome()
        home.garageStops = false
        try home.draw(at: -600)
        let id = try #require(try home.tap(.garage, "open", at: 0))
        try home.draw(at: 1)
        #expect(home.key(.garage) == nil && home.cards.contains { $0.card.garage?.held?.key == .checkAgain })
        try home.end(.garage, id, error: "Request rejected", at: 2)
        try home.draw(at: 3)
        #expect(home.key(.garage) == "open" && home.card.garage?.openDimmed != true)
        #expect(try home.tap(.garage, "open", at: 4) != nil)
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

    @Test("Try again after Lock jammed is held when Check again stood there, then the key is Lock and free")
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
        #expect(try home.tap(.front, "lock", at: 30.1) != nil)
    }

    @Test("Open and Unlock after Settings or Sign in are held", arguments: Door.allCases, ["Check the token in Settings", "Sign in again"])
    func afterSettings(door: Door, problem: String) throws {
        let home = ArmHoldHome()
        try home.draw(at: -600)
        try home.draw(at: -300, unreachable: true, problem: problem)
        #expect(home.key(door) == nil)
        try home.draw(at: 0)
        #expect(home.key(door) == door.opens)
        #expect(try home.tap(door, door.opens, at: 5) == nil)
        #expect(try home.tap("armHome", at: 5) != nil)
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
        #expect(home.cards.count == 1)
        #expect(dim(home.card) == bright)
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
