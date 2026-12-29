import Foundation
import Testing
@testable import HearthKit

/// The card is drawn again a few times around the front door's step (`doorStepRedraws`), and once in the garage's, as part of
/// the timeline handed over anyway: nothing is sent, read or held because of it (QA-750).
struct DoorStepRedrawTests {
    enum End: CaseIterable { case confirmed, held, settled, settledHeld, expired, rechecked, notStarted }
    private static let id = ArmHoldHome.lock

    private func begun(_ action: String) throws -> (home: ArmHoldHome, step: String) {
        let home = ArmHoldHome()
        home.set(Self.id, action == "lock" ? "unlocked" : "locked")
        try home.draw(at: -400)
        try home.draw(at: -1)
        return (home, try #require(try home.tap(action, at: 0, on: Self.id)))
    }
    private func timeline(_ home: ArmHoldHome, _ seconds: TimeInterval) throws -> AlarmProgressTimeline {
        alarmProgressTimeline(try home.store.snapshot(), now: ArmHoldHome.at(seconds))
    }
    private func dates(_ seconds: [TimeInterval]) -> [Date] { seconds.map(ArmHoldHome.at) }

    /// Ends the step as `end` does. When it ended.
    private func finish(_ home: ArmHoldHome, _ step: String, _ action: String, _ end: End) throws -> TimeInterval {
        let store = home.store, target = action == "lock" ? "locked" : "unlocked", other = action == "lock" ? "unlocked" : "locked"
        switch end {
        case .confirmed, .held:
            _ = try #require(try store.finishLockStep(expectedScope: "fixture", operationID: step,
                                                      outcome: end == .held ? .refused : nil, heldSince: nil, now: ArmHoldHome.at(5)))
            return 5
        case .settled:
            _ = try #require(try store.settleLockStep(expectedScope: "fixture", operationID: step,
                                                      reading: ArmHoldHome.reading(Self.id, target, at: 9), now: ArmHoldHome.at(9)))
            return 9
        case .settledHeld:
            _ = try #require(try store.settleLockStep(expectedScope: "fixture", operationID: step,
                                                      reading: ArmHoldHome.reading(Self.id, other, at: 30), now: ArmHoldHome.at(30)))
            return 30
        case .expired:
            _ = try store.expireAlarmOperation(now: ArmHoldHome.at(32))
            return 32
        case .rechecked:
            _ = try #require(try store.recheckLockOperation(expectedScope: "fixture", operationID: step, now: ArmHoldHome.at(30.5)))
            return 30.5
        case .notStarted:
            _ = try #require(try store.finishAlarmOperation(expectedScope: "fixture", operationID: step,
                                                            error: "Can't reach home", now: ArmHoldHome.at(3)))
            return 3
        }
    }

    @Test("While it runs: once more 0.75 s after its start, and the next reading stays where it was", arguments: ["lock", "unlock"])
    func running(action: String) throws {
        let (home, _) = try begun(action)
        #expect(try timeline(home, 0.2) == AlarmProgressTimeline(redraws: dates([0.75, 3, 10, 20, 30]), reloadAt: ArmHoldHome.at(9)))
        #expect(try timeline(home, 1).redraws == dates([3, 10, 20, 30]))
    }

    @Test("After each end: 0.75, 1, 2 and 4 s later, then never again, and no reading for it",
          arguments: ["lock", "unlock"], End.allCases)
    func ended(action: String, end: End) throws {
        let (home, step) = try begun(action), at = try finish(home, step, action, end)
        let context = try home.store.snapshot()
        #expect(context.alarmOperation?.pending != true && context.lockEndedAt == ArmHoldHome.at(at))
        func early(_ seconds: TimeInterval) throws -> [Date] {
            try timeline(home, seconds).redraws.filter { $0 <= ArmHoldHome.at(at + 10) }
        }
        #expect(try early(at) == dates([at + 0.75, at + 1, at + 2, at + 4]))
        #expect(try early(at + 0.8) == dates([at + 1, at + 2, at + 4]))
        #expect(try early(at + 1.5) == dates([at + 2, at + 4]))
        #expect(try early(at + 4).isEmpty)
        #expect(try timeline(home, at).reloadAt == nil)
    }

    @Test("Drawing again repeats no command: the one step stays as it was sent, and its card's keys send nothing",
          arguments: ["lock", "unlock"])
    func oneCommand(action: String) throws {
        let (home, step) = try begun(action)
        #expect(try home.store.claimLockStepDispatch(expectedScope: "fixture", operationID: step, now: ArmHoldHome.at(0.1)) == .claimed)
        let sent = try home.store.snapshot().alarmOperation
        try home.draw(at: 0.2)
        #expect(home.cards.map(\.at) == dates([0.2, 0.75, 3, 10, 20, 30]))
        for (at, card) in home.cards where at < ArmHoldHome.at(30) {
            #expect(card.lockProgress?.action.keyWord == (action == "lock" ? "Locking…" : "Unlocking…"))
            #expect(card.commandPending)
        }
        #expect(try home.store.snapshot().alarmOperation == sent && sent?.dispatchedAt == ArmHoldHome.at(0.1))
        #expect(try home.store.claimLockStepDispatch(expectedScope: "fixture", operationID: step, now: ArmHoldHome.at(1)) == .notCurrent)
        #expect(try home.tap(action, at: 1.5, on: Self.id) == nil)
    }

    @Test("The key in Lock's place waits as long as without them, and each repeat is the card it repeats")
    func holdUnchanged() throws {
        func locked(drawnAgain: Bool) throws -> ArmHoldHome {
            let (home, step) = try begun("lock")
            _ = try finish(home, step, "lock", .confirmed)
            if !drawnAgain { try home.editFile { $0["lockEndedAt"] = nil } }
            home.set(Self.id, "locked")
            try home.draw(at: 5)
            return home
        }
        let plain = try locked(drawnAgain: false), again = try locked(drawnAgain: true)
        #expect(again.cards.count > plain.cards.count)
        let hold = try #require(try plain.store.snapshot().lockHold)
        #expect(try again.store.snapshot().lockHold == hold)
        for (at, card) in again.cards {
            #expect(card.doorAction == .unlock && (card.unlockDimmed == true) == hold.holds(at: at))
        }
        #expect(try again.tap("unlock", at: 9.5, on: Self.id) == nil)
    }

    @Test("While the next command runs the last end's are gone; the alarm's own times don't change")
    func onlyTheDoor() throws {
        let (home, step) = try begun("lock")
        _ = try finish(home, step, "lock", .confirmed)
        home.set(Self.id, "locked")
        try home.draw(at: 5)
        let arm = try #require(try home.tap("armHome", at: 5.5))
        #expect(try timeline(home, 5.5).redraws == dates([7.5, 9.5, 12.5, 15.5, 35.5, 65.5]))
        _ = try home.store.finishAlarmOperation(expectedScope: "fixture", operationID: arm, error: "x", now: ArmHoldHome.at(300))
        #expect(try home.store.snapshot().lockEndedAt == ArmHoldHome.at(5))
        #expect(try timeline(home, 300).redraws.isEmpty)
    }

    @Test("The garage's step, with and without Stop: once more 0.75 s after its start, none after the end, one command",
          arguments: ["open", "close"], [true, false])
    func garage(action: String, stops: Bool) throws {
        let home = ArmHoldHome()
        home.garageStops = stops
        home.set(ArmHoldHome.garage, action == "open" ? "closed" : "open")
        try home.draw(at: -400)
        try home.draw(at: -1)
        let begun = try home.store.beginDoorOperation(expectedScope: home.card.requestScope,
            expectedRevision: home.card.garage?.actionRevision ?? "", entityID: ArmHoldHome.garage, action: action, now: ArmHoldHome.at(0))
        let step = try #require(begun?.doorOperation?.id)
        #expect(try home.store.claimGarageStepDispatch(expectedScope: "fixture", operationID: step, now: ArmHoldHome.at(0.1)) == .claimed)
        let sent = try home.store.snapshot().doorOperation
        try home.draw(at: 0.2)
        #expect(home.cards.map(\.at) == dates([0.2, 0.75, 3, 10, 20, 30, 40, 50, 60]))
        for (at, card) in home.cards where at < ArmHoldHome.at(60) {
            #expect(card.garage?.progress != nil && card.garage?.action == (stops ? .stop : nil))
        }
        #expect(try timeline(home, 0.2).reloadAt == ArmHoldHome.at(31))
        #expect(try home.store.snapshot().doorOperation == sent && sent?.dispatchedAt == ArmHoldHome.at(0.1))
        _ = try #require(try home.store.finishGarageStep(expectedScope: "fixture", operationID: step, outcome: nil, heldSince: nil,
                                                         now: ArmHoldHome.at(0.5)))
        #expect(try timeline(home, 0.5) == AlarmProgressTimeline(redraws: [], reloadAt: nil))
    }

    @Test("A stored file without the end's time, or with one that can't be read, keeps the home; one far ahead plans nothing",
          arguments: [nil, "\"unreadable\"", "1000000000"] as [String?])
    func files(value: String?) throws {
        let home = ArmHoldHome()
        try home.draw(at: 0)
        let json = try value.map { try JSONSerialization.jsonObject(with: Data($0.utf8), options: .fragmentsAllowed) }
        try home.editFile { $0["lockEndedAt"] = json }
        let stored = try home.store.snapshot()
        #expect(stored.config != nil && !stored.readings.isEmpty)
        #expect(alarmProgressTimeline(stored, now: ArmHoldHome.at(0)).redraws.isEmpty)
    }
}
