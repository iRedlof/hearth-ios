import Foundation
import Testing
@testable import HearthKit

/// The card is drawn again a few times around the front door's step (`lockEndRedraws`), and once in the garage's, as part of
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
    /// The front door's times after its end at `end`.
    private func after(_ end: TimeInterval) -> [TimeInterval] { [0.75, 1, 2, 3, 4, 5, 6, 7, 8].map { end + $0 } }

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

    /// Here no device has been read since the end, as when all of them were silent for the card at the action's return.
    @Test("After each end: 0.75 s later and each second up to 8, then never again; one reading a minute later if the end is the action's own",
          arguments: ["lock", "unlock"], End.allCases)
    func ended(action: String, end: End) throws {
        let (home, step) = try begun(action), at = try finish(home, step, action, end)
        let context = try home.store.snapshot()
        #expect(context.alarmOperation?.pending != true && context.lockEndedAt == ArmHoldHome.at(at))
        func early(_ seconds: TimeInterval) throws -> [Date] {
            try timeline(home, seconds).redraws.filter { $0 <= ArmHoldHome.at(at + 10) }
        }
        #expect(try early(at) == dates(after(at)))
        #expect(try early(at + 0.8) == dates(Array(after(at).dropFirst())))
        #expect(try early(at + 1.5) == dates(Array(after(at).dropFirst(2))))
        #expect(try early(at + 8).isEmpty)
        #expect(try timeline(home, at).reloadAt == ([.settledHeld, .expired, .rechecked].contains(end) ? nil : ArmHoldHome.at(at + 60)))
        #expect(try timeline(home, at + 4).reloadAt == nil)
    }

    @Test("Drawing again repeats no command: the one step stays as it was sent, and its card's keys send nothing",
          arguments: ["lock", "unlock"])
    func oneCommand(action: String) throws {
        let (home, step) = try begun(action)
        #expect(try home.store.claimLockStepDispatch(expectedScope: "fixture", operationID: step, now: ArmHoldHome.at(0.125)) == .claimed)
        let sent = try home.store.snapshot().alarmOperation
        try home.draw(at: 0.2)
        // Its action returns 8 s after the request at the latest: from then on each second for 8 s.
        #expect(home.cards.map(\.at) == dates([0.2, 0.75, 3, 9.125, 10, 10.125, 11.125, 12.125, 13.125, 14.125, 15.125, 16.125, 20, 30]))
        for (at, card) in home.cards where at < ArmHoldHome.at(30) {
            #expect(card.lockProgress?.action.keyWord == (action == "lock" ? "Locking…" : "Unlocking…"))
            #expect(card.commandPending)
        }
        #expect(try home.store.snapshot().alarmOperation == sent && sent?.dispatchedAt == ArmHoldHome.at(0.125))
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

    @Test("The garage's step, with and without Stop: once more 0.75 s after its start and each second from its action's latest return, none after the end, one command",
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
        #expect(try home.store.claimGarageStepDispatch(expectedScope: "fixture", operationID: step, now: ArmHoldHome.at(0.125)) == .claimed)
        let sent = try home.store.snapshot().doorOperation
        try home.draw(at: 0.2)
        #expect(home.cards.map(\.at) == dates([0.2, 0.75, 3, 5.125, 6.125, 7.125, 8.125, 9.125, 10, 10.125, 11.125, 12.125, 20, 30, 40, 50, 60]))
        for (at, card) in home.cards where at < ArmHoldHome.at(60) {
            #expect(card.garage?.progress != nil && card.garage?.action == (stops ? .stop : nil))
        }
        #expect(try timeline(home, 0.2).reloadAt == ArmHoldHome.at(31))
        #expect(try home.store.snapshot().doorOperation == sent && sent?.dispatchedAt == ArmHoldHome.at(0.125))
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

    /// The step ends 1/32 s after the tap, before iOS has asked for any card: no "Locking…" or "Unlocking…" was ever handed over.
    private func endedAtOnce(_ action: String) throws -> ArmHoldHome {
        let (home, step) = try begun(action), target = action == "lock" ? "locked" : "unlocked"
        #expect(try home.store.claimLockStepDispatch(expectedScope: "fixture", operationID: step, now: ArmHoldHome.at(0.015625)) == .claimed)
        _ = try #require(try home.store.observeAlarmOperation(expectedScope: "fixture", operationID: step,
                                                              reading: ArmHoldHome.reading(Self.id, target, at: 0.03125)))
        _ = try #require(try home.store.finishLockStep(expectedScope: "fixture", operationID: step, outcome: nil, heldSince: nil,
                                                       now: ArmHoldHome.at(0.03125)))
        home.set(Self.id, target)
        return home
    }
    private func finished(_ card: AlarmSnapshot, _ action: String) -> Bool {
        card.lockProgress == nil && !card.commandPending && card.doorAction == (action == "lock" ? .unlock : .lock)
    }

    @Test("No running card came first: each of two timelines right after the end still has all four, all finished, and no command",
          arguments: ["lock", "unlock"])
    func noRunningCard(action: String) throws {
        let home = try endedAtOnce(action)
        for asked in [0.0625, 0.125] {
            try home.draw(at: asked)
            let planned = home.cards.map(\.at)
            #expect(planned.first == ArmHoldHome.at(asked))
            #expect(dates([0.78125, 1.03125, 2.03125, 4.03125]).allSatisfy { planned.contains($0) })
            #expect(home.cards.allSatisfy { finished($0.card, action) })
            #expect(try home.store.snapshot().alarmOperation == nil)
        }
    }

    @Test("The step ends between the first card and the plan: the first still says it runs, every later one is finished",
          arguments: ["lock", "unlock"])
    func endsWhileAsked(action: String) throws {
        let (home, step) = try begun(action), now = ArmHoldHome.at(0.0625), target = action == "lock" ? "locked" : "unlocked"
        let first = alarmStoredSnapshot(try home.store.snapshot(), now: now)
        #expect(first.lockProgress != nil)
        _ = try #require(try home.store.settleLockStep(expectedScope: "fixture", operationID: step,
                                                       reading: ArmHoldHome.reading(Self.id, target, at: 0.09375), now: ArmHoldHome.at(0.09375)))
        let cards = alarmWidgetCards(first, try home.store.snapshot(), now: now, handedOver: ArmHoldHome.at(0.125))
        #expect(cards.map(\.at) == [now] + dates(after(0.09375)))
        #expect(cards.dropFirst().allSatisfy { finished($0.card, action) })
    }

    /// A limit, not a wish: the plan counts from before the reading.
    @Test("The reading took longer than the last of them: all four are past when the card is handed over", arguments: ["lock", "unlock"])
    func slowReading(action: String) throws {
        let home = try endedAtOnce(action), handed = 4.5
        try home.draw(at: 0.0625, handedOver: handed)
        let planned = home.cards.map(\.at), four = dates([0.78125, 1.03125, 2.03125, 4.03125])
        #expect(four.allSatisfy { planned.contains($0) } && four.allSatisfy { $0 < ArmHoldHome.at(handed) })
    }

    @Test("A door's step while the panel is arming: its cards and Was arming stand in one list, in order, none lost",
          arguments: ["lock", "unlock"])
    func whileArming(action: String) throws {
        let home = ArmHoldHome(), target = action == "lock" ? "locked" : "unlocked"
        home.set(ArmHoldHome.panel, "arming")
        home.set(Self.id, action == "lock" ? "unlocked" : "locked")
        try home.draw(at: -400)
        try home.draw(at: -1)
        #expect(try timeline(home, -1).redraws == dates([119]))
        let step = try #require(try home.tap(action, at: 0, on: Self.id))
        // While the door's command runs the card doesn't plan Was arming; its next reading stays where it was.
        #expect(try timeline(home, 0.25) == AlarmProgressTimeline(redraws: dates([0.75, 3, 10, 20, 30]), reloadAt: ArmHoldHome.at(9)))
        _ = try finish(home, step, action, .confirmed)
        #expect(try timeline(home, 5).redraws == dates(after(5) + [119]))
        home.set(Self.id, target)
        try home.draw(at: 5)
        // After a Lock also Unlock's wait: 2, 10, 30, 60 and 120 s after it began, and its end.
        #expect(home.cards.map(\.at) == dates([5] + after(5) + (action == "lock" ? [15, 35, 65, 125, 185] : [125])))
        for (at, card) in home.cards {
            #expect(card.stateWord == (at < ArmHoldHome.at(125) ? "Arming…" : "Was arming") && card.actions == [.disarm])
            #expect(finished(card, action))
        }
    }

    @Test("A door's step right after a Disarm: the alarm's cards rest while it runs, then both lists are there, a shared time once",
          arguments: ["lock", "unlock"])
    func afterDisarm(action: String) throws {
        let home = ArmHoldHome()
        home.set(ArmHoldHome.panel, "armed_home")
        home.set(Self.id, action == "lock" ? "unlocked" : "locked")
        try home.draw(at: -400)
        try home.draw(at: -1)
        let disarm = try #require(try home.tap("disarm", at: 0))
        _ = try #require(try home.store.finishAlarmStep(expectedScope: "fixture", operationID: disarm, end: .confirmed, now: ArmHoldHome.at(4)))
        home.set(ArmHoldHome.panel, "disarmed")
        try home.draw(at: 4.25)
        #expect(try timeline(home, 4.25).redraws == dates([5, 6, 7, 8, 9, 10, 11, 12, 14, 34, 64, 124]))
        let step = try #require(try home.tap(action, at: 5, on: Self.id))
        #expect(try timeline(home, 5.25) == AlarmProgressTimeline(redraws: dates([5.75, 8, 15, 25, 35]), reloadAt: ArmHoldHome.at(14)))
        _ = try #require(try home.store.finishLockStep(expectedScope: "fixture", operationID: step, outcome: nil, heldSince: nil,
                                                       now: ArmHoldHome.at(10)))
        // 14 is both the door's end + 4 s and the Disarm's end + 10 s.
        #expect(try timeline(home, 10).redraws == dates(after(10) + [34, 64, 124]))
    }

    @Test("The garage's step beside a running Arm: both lists in one, in order, a shared time once, and the earlier reading")
    func garageBesideArm() throws {
        let home = ArmHoldHome()
        try home.draw(at: -400)
        try home.draw(at: -1)
        _ = try #require(try home.tap("armHome", at: 0))
        try home.draw(at: 0.5)
        _ = try #require(try home.store.beginDoorOperation(expectedScope: home.card.requestScope,
            expectedRevision: home.card.garage?.actionRevision ?? "", entityID: ArmHoldHome.garage, action: "open", now: ArmHoldHome.at(1)))
        // The Arm's 2, 4, 7, 10, 30, 60; the garage's 1.75, 4, 11, 21, 31, 41, 51, 61.
        #expect(try timeline(home, 1) == AlarmProgressTimeline(redraws: dates([1.75, 2, 4, 7, 10, 11, 21, 30, 31, 41, 51, 60, 61]),
                                                              reloadAt: ArmHoldHome.at(6)))
    }

    /// The panel is arming since -82 with an exit delay of 60 s, read at -21.5: "Was arming" is due 30 s after that, at 8.5, a time of its own. An Unlock runs from 0 to 5.
    /// `failed`: the panel's next reading fails. A good one would put "Was arming" off to 30 s after it.
    @Test("Was arming falls between the door's cards at 3 and 4 s after an Unlock's end: exactly those and it, each once",
          arguments: [false, true])
    func wasArmingBetween(failed: Bool) throws {
        let home = ArmHoldHome(), store = home.store, changed = ArmHoldHome.at(-82).ISO8601Format(), panel = ArmHoldHome.panel
        home.set(panel, "arming")
        try home.draw(at: -23)
        let arming = HaStateReading(entityID: panel, json: """
            {"entity_id":"\(panel)","state":"arming","last_changed":"\(changed)","attributes":{"supported_features":7,"exit_delay":60}}
            """, checkedAt: ArmHoldHome.at(-21.5))
        _ = try #require(try store.merge([panel: arming], expectedScope: "fixture", checkedAt: ArmHoldHome.at(-21.5)))
        #expect(try store.snapshot().alarmWasArmingAt == ArmHoldHome.at(8.5))

        let step = try #require(try home.tap("unlock", at: 0, on: Self.id))
        #expect(try store.claimLockStepDispatch(expectedScope: "fixture", operationID: step, now: ArmHoldHome.at(0.125)) == .claimed)
        #expect(try timeline(home, 0.25) == AlarmProgressTimeline(redraws: dates([0.75, 3, 9.125, 10, 10.125, 11.125, 12.125, 13.125, 14.125, 15.125, 16.125, 20, 30]),
                                                                 reloadAt: ArmHoldHome.at(9)))
        _ = try #require(try store.observeAlarmOperation(expectedScope: "fixture", operationID: step,
                                                         reading: ArmHoldHome.reading(Self.id, "unlocked", at: 4.5)))
        _ = try #require(try store.finishLockStep(expectedScope: "fixture", operationID: step, outcome: nil, heldSince: nil,
                                                  now: ArmHoldHome.at(5)))
        if failed {
            _ = try #require(try store.merge([:], expectedScope: "fixture", failures: [panel: "Can't reach home"], checkedAt: ArmHoldHome.at(5)))
        }

        let context = try home.store.snapshot(), now = ArmHoldHome.at(5)     // `home`: its folder must stay until here
        let planned = (after(5) + [8.5]).sorted()
        #expect(alarmProgressTimeline(context, now: now) == AlarmProgressTimeline(redraws: dates(planned), reloadAt: ArmHoldHome.at(65)))
        let cards = alarmWidgetCards(alarmStoredSnapshot(context, now: now), context, now: now)
        #expect(cards.map(\.at) == dates([5] + planned))
        for (at, card) in cards {
            #expect(card.stateWord == (at < ArmHoldHome.at(8.5) ? "Arming…" : "Was arming"), "at \(at)")
            #expect(card.actions == (failed ? [] : [.disarm]))
            #expect(finished(card, "unlock") && card.doorState == "Unlocked")
        }
    }
}
