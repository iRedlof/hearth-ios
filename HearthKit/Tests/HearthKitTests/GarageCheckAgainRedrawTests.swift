import Foundation
import Testing
@testable import HearthKit

/// After Check again on the garage its card is drawn again a few times (`doorStepRedraws`), as part of the timeline handed over
/// anyway: nothing is sent, read or held because of it.
struct GarageCheckAgainRedrawTests {
    private static let garage = ArmHoldHome.garage

    private func timeline(_ home: ArmHoldHome, _ seconds: TimeInterval) throws -> AlarmProgressTimeline {
        alarmProgressTimeline(try home.store.snapshot(), now: ArmHoldHome.at(seconds))
    }
    private func dates(_ seconds: [TimeInterval]) -> [Date] { seconds.map(ArmHoldHome.at) }

    /// A Close, or this Open, sent at 0.125 that got no answer by 60, and Check again tapped at 80. `state`: the garage's from 61 on.
    private func checkedAgain(_ state: String, after action: DoorAction = .close) throws -> (home: ArmHoldHome, step: String) {
        let home = ArmHoldHome(), store = home.store
        home.set(Self.garage, action == .open ? "closed" : "open")
        try home.draw(at: -400)
        try home.draw(at: -1)
        let begun = try store.beginDoorOperation(expectedScope: home.card.requestScope,
            expectedRevision: home.card.garage?.actionRevision ?? "", entityID: Self.garage, action: action.rawValue, now: ArmHoldHome.at(0))
        let step = try #require(begun?.doorOperation?.id)
        #expect(try store.claimGarageStepDispatch(expectedScope: "fixture", operationID: step, now: ArmHoldHome.at(0.125)) == .claimed)
        _ = try #require(try store.finishGarageStep(expectedScope: "fixture", operationID: step, outcome: .noAnswer, heldSince: nil,
                                                    now: ArmHoldHome.at(60)))
        home.set(Self.garage, state)
        try home.draw(at: 61)
        #expect(home.card.garage?.held?.key == .checkAgain)
        let before = try timeline(home, 80)
        #expect(before.redraws.isEmpty)
        _ = try #require(try store.recheckDoorOperation(expectedScope: "fixture", operationID: step, now: ArmHoldHome.at(80)))
        #expect(try timeline(home, 80) == AlarmProgressTimeline(redraws: dates([80.75, 81, 82, 84]), reloadAt: before.reloadAt))
        return (home, step)
    }

    @Test("The answer's card comes again 0.75, 1, 2 and 4 s after the tap, then never, each with the same key, and no command",
          arguments: [("closing", DoorAction.stop), ("open", .close), ("closed", .open)])
    func answered(state: String, key: DoorAction) throws {
        let (home, step) = try checkedAgain(state), before = try home.store.snapshot().doorOperation
        try home.draw(at: 80.25)
        // Open and Close are held in Check again's place, which draws them again 2 s after the hand-over too.
        let early = home.cards.map(\.at).filter { $0 <= ArmHoldHome.at(85) }
        #expect(early == dates(key != .stop ? [80.25, 80.75, 81, 82, 82.25, 84] : [80.25, 80.75, 81, 82, 84]))
        for (at, card) in home.cards {
            #expect(card.garage?.action == key && card.garage?.held == nil && card.garage?.progress == nil, "at \(at)")
        }
        #expect(try timeline(home, 80.875).redraws == dates([81, 82, 84]))
        #expect(try timeline(home, 84).redraws.isEmpty)
        #expect(try home.store.snapshot().doorOperation == before && before?.pending == false)
        let claim = try home.store.claimGarageStepDispatch(expectedScope: "fixture", operationID: step, now: ArmHoldHome.at(81))
        #expect(claim == .notCurrent)
    }

    @Test("Stop works at once between them and ends them; Open waits as long as without them")
    func keys() throws {
        func tap(_ home: ArmHoldHome, _ action: DoorAction, at seconds: TimeInterval) throws -> DoorOperation? {
            try home.store.beginDoorOperation(expectedScope: home.card.requestScope, expectedRevision: home.card.garage?.actionRevision ?? "",
                                              entityID: Self.garage, action: action.rawValue, now: ArmHoldHome.at(seconds))?.doorOperation
        }
        let moving = try checkedAgain("closing").home
        try moving.draw(at: 80.25)
        #expect(try tap(moving, .stop, at: 80.5)?.action == DoorAction.stop.rawValue)
        #expect(try timeline(moving, 80.5).redraws.isEmpty)

        let shut = try checkedAgain("closed").home
        try shut.draw(at: 80.25)
        let hold = try #require(try shut.store.snapshot().garageHold)
        #expect(hold.from == ArmHoldHome.at(80.25) && hold.until == ArmHoldHome.at(80.25 + KeyHold.doorHolds))
        for (at, card) in shut.cards { #expect((card.garage?.openDimmed == true) == hold.holds(at: at), "at \(at)") }
        #expect(try tap(shut, .open, at: 84.5) == nil)
    }

    @Test("After a failed Open and Check again, Open waits its full time from the first hand-over, on every one of these cards")
    func openAfterFailedOpen() throws {
        let (home, step) = try checkedAgain("closed", after: .open), ends = ArmHoldHome.at(80.25 + KeyHold.doorHolds)
        try home.draw(at: 80.25)
        #expect(home.cards.map(\.at).filter { $0 <= ArmHoldHome.at(85) } == dates([80.25, 80.75, 81, 82, 82.25, 84]))
        for (at, card) in home.cards {
            #expect(card.garage?.action == .open && card.garage?.held == nil && card.garage?.heldOperation == step, "at \(at)")
            #expect((card.garage?.openDimmed == true) == (at < ends), "at \(at)")
        }
        try home.draw(at: 81.5)                                 // handed over again: neither longer nor shorter
        let hold = try #require(try home.store.snapshot().garageHold)
        #expect(hold.from == ArmHoldHome.at(80.25) && hold.until == ends)
        #expect(try home.store.beginDoorOperation(expectedScope: home.card.requestScope, expectedRevision: home.card.garage?.actionRevision ?? "",
                                                  entityID: Self.garage, action: "open", now: ArmHoldHome.at(86)) == nil)
    }

    @Test("While the front door's command runs there are none; after its end both lists are there, a shared time once")
    func besideTheFrontDoor() throws {
        let home = try checkedAgain("closing").home
        try home.draw(at: 80.25)
        let unlock = try #require(try home.tap("unlock", at: 80.5, on: ArmHoldHome.lock))
        #expect(try timeline(home, 80.5).redraws == dates([81.25, 83.5, 90.5, 100.5, 110.5]))
        _ = try #require(try home.store.finishLockStep(expectedScope: "fixture", operationID: unlock, outcome: nil, heldSince: nil,
                                                       now: ArmHoldHome.at(81)))
        // The garage's 82 and 84 are among the door's: each second up to 8 s after its end.
        #expect(try timeline(home, 81).redraws == dates([81.75, 82, 83, 84, 85, 86, 87, 88, 89]))
    }

    @Test("A tap more than a minute ahead, after the clock was set back, plans nothing")
    func clockSetBack() throws {
        let home = try checkedAgain("closing").home
        #expect(try timeline(home, 19).redraws.isEmpty)
        #expect(try timeline(home, 20).redraws == dates([80.75, 81, 82, 84]))
    }

    @Test("The reading after it failed: Check again stays on each of them")
    func unreachable() throws {
        let home = try checkedAgain("closing").home
        try home.draw(at: 80.25, unreachable: true)
        #expect(home.cards.map(\.at) == dates([80.25, 80.75, 81, 82, 84]))
        for (at, card) in home.cards { #expect(card.garage?.held?.key == .checkAgain && card.garage?.action == nil, "at \(at)") }
    }

    /// The times are those from before this rule.
    @Test("Without Check again on the garage every plan is as it was: at rest, a door's step and its end, Check again on the door, an Arm")
    func otherwiseUnchanged() throws {
        let garage = ArmHoldHome()
        try garage.draw(at: -400)
        try garage.draw(at: -1)
        #expect(try timeline(garage, -1) == AlarmProgressTimeline(redraws: [], reloadAt: nil))
        let begun = try garage.store.beginDoorOperation(expectedScope: garage.card.requestScope,
            expectedRevision: garage.card.garage?.actionRevision ?? "", entityID: Self.garage, action: "open", now: ArmHoldHome.at(0))
        let open = try #require(begun?.doorOperation?.id)
        let running = AlarmProgressTimeline(redraws: dates([0.75, 3, 10, 20, 30, 40, 50, 60]), reloadAt: ArmHoldHome.at(31))
        #expect(try timeline(garage, 0.25) == running)
        _ = try #require(try garage.store.finishGarageStep(expectedScope: "fixture", operationID: open, outcome: .noAnswer, heldSince: nil,
                                                           now: ArmHoldHome.at(60)))
        #expect(try timeline(garage, 60) == AlarmProgressTimeline(redraws: [], reloadAt: nil))

        let door = ArmHoldHome()
        door.set(ArmHoldHome.lock, "unlocked")
        try door.draw(at: -400)
        try door.draw(at: -1)
        let lock = try #require(try door.tap("lock", at: 0, on: ArmHoldHome.lock))
        #expect(try timeline(door, 0.25) == AlarmProgressTimeline(redraws: dates([0.75, 3, 10, 20, 30]), reloadAt: ArmHoldHome.at(9)))
        _ = try #require(try door.store.finishLockStep(expectedScope: "fixture", operationID: lock, outcome: .noAnswer, heldSince: nil,
                                                       now: ArmHoldHome.at(30)))
        #expect(try timeline(door, 30) == AlarmProgressTimeline(redraws: dates([30.75, 31, 32, 33, 34, 35, 36, 37, 38]), reloadAt: nil))
        _ = try #require(try door.store.recheckLockOperation(expectedScope: "fixture", operationID: lock, now: ArmHoldHome.at(40)))
        #expect(try timeline(door, 40) == AlarmProgressTimeline(redraws: [], reloadAt: nil))

        let alarm = ArmHoldHome()
        try alarm.draw(at: -400)
        try alarm.draw(at: -1)
        _ = try #require(try alarm.tap("armHome", at: 0))
        #expect(try timeline(alarm, 0).redraws == dates([2, 4, 7, 10, 30, 60]))
    }

    @Test("After an Unlock, Lock, Arm or Disarm with no Check again on the garage before it: the command's own drawings, no other",
          arguments: ["unlock", "lock", "armHome", "armAway", "disarm"])
    func otherCommands(action: String) throws {
        let home = ArmHoldHome(), store = home.store, door = action == "unlock" || action == "lock"
        home.set(ArmHoldHome.lock, action == "lock" ? "unlocked" : "locked")
        home.set(ArmHoldHome.panel, action == "disarm" ? "armed_home" : "disarmed")
        try home.draw(at: -400)
        try home.draw(at: -1)
        let step = try #require(try home.tap(action, at: 0, on: door ? ArmHoldHome.lock : ArmHoldHome.panel))
        if door {
            _ = try #require(try store.finishLockStep(expectedScope: "fixture", operationID: step, outcome: nil, heldSince: nil,
                                                      now: ArmHoldHome.at(4)))
        } else {
            let target = try #require(AlarmAction(rawValue: action)?.target)
            _ = try #require(try store.observeAlarmOperation(expectedScope: "fixture", operationID: step,
                                                             reading: ArmHoldHome.reading(ArmHoldHome.panel, target, at: 4)))
            _ = try #require(try store.finishAlarmStep(expectedScope: "fixture", operationID: step, end: .confirmed, now: ArmHoldHome.at(4)))
        }
        #expect(try store.snapshot().doorOperation == nil)
        // Each second at first. A Disarm has one more reading 12 s after its end. After the others all devices are read a minute later, as none has been since.
        let first: [TimeInterval] = door ? [4.75, 5, 6, 7, 8, 9, 10, 11, 12] : [5, 6, 7, 8, 9, 10, 11, 12]
        #expect(try timeline(home, 4) == AlarmProgressTimeline(redraws: dates(first + (door ? [] : [14, 34, 64, 124])),
                                                               reloadAt: ArmHoldHome.at(action == "disarm" ? 16 : 64)))
    }
}
