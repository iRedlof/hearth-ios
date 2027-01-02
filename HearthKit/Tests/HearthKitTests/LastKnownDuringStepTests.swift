import Foundation
import Testing
@testable import HearthKit

private typealias Home = ArmHoldHome

/// Once a card sends people to a door, it must not draw that door as secure: nobody has confirmed the command.
@Suite("While an Unlock or Open isn't confirmed, a secure door is drawn as last known")
struct LastKnownDuringStepTests {
    // MARK: The front door

    /// This key was tapped at 0, its request left at 0.125, and the card of the running step was handed over at 0.25.
    private func running(_ action: String) throws -> (home: Home, step: String) {
        let home = Home()
        home.set(Home.lock, action == "lock" ? "unlocked" : "locked")
        try home.draw(at: -400)
        try home.draw(at: -1)
        let step = try #require(try home.tap(action, at: 0, on: Home.lock))
        #expect(try home.store.claimLockStepDispatch(expectedScope: "fixture", operationID: step, now: Home.at(0.125)) == .claimed)
        try home.draw(at: 0.25)
        return (home, step)
    }

    @Test("From 20 s on an unconfirmed Unlock's \"Locked\" is last known, by pictures planned with the first card, also past its deadline")
    func unlock() throws {
        let (home, _) = try running("unlock")
        #expect(home.cards.contains { $0.at == Home.at(20) } && home.cards.contains { $0.at == Home.at(30) })
        for (at, card) in home.cards {
            let isLastKnown = at >= Home.at(20)
            #expect(card.doorState == "Locked" && card.doorStale == isLastKnown && card.doorError == nil, "at \(at)")
            guard isLastKnown else { continue }
            let lines = card.doorCompactStatusLines
            #expect(lines.count == 3 && lines[0].hasPrefix("Locked · Last known · ") && lines[1] == "Locked · Last known" && lines[2] == "Last known")
            #expect(card.doorDetailLine?.hasPrefix("Last known · ") == true)
        }
    }

    @Test("The home has said unlocked meanwhile: the row says that, and nothing is last known")
    func unlockSeen() throws {
        let (home, step) = try running("unlock")
        _ = try #require(try home.store.observeAlarmOperation(expectedScope: "fixture", operationID: step, reading: Home.reading(Home.lock, "unlocked", at: 4)))
        try home.draw(at: 5)
        #expect(home.cards.allSatisfy { $0.card.doorState == "Unlocked" && !$0.card.doorStale })
    }

    @Test("The home says locked once more after the tap: from 20 s on that is last known too, with the time of that reading")
    func unlockRepeated() throws {
        let (home, step) = try running("unlock")
        _ = try #require(try home.store.observeAlarmOperation(expectedScope: "fixture", operationID: step, reading: Home.reading(Home.lock, "locked", at: 9)))
        try home.draw(at: 10)
        #expect(home.cards.contains { $0.at == Home.at(20) } && home.cards.contains { $0.at == Home.at(30) })
        #expect(home.cards.allSatisfy { $0.card.doorState == "Locked" && $0.card.doorStale == ($0.at >= Home.at(20)) })
        let read = try #require(try home.store.snapshot().readings[Home.lock]?.checkedAt)
        #expect(read == Home.at(9))
        let since = try #require(sinceLabel(read, now: Home.at(20))).replacingOccurrences(of: "since ", with: "Last checked ")
        #expect(home.cards.first { $0.at == Home.at(20) }?.card.doorSince == since)
    }

    @Test("An unconfirmed Lock keeps its \"Unlocked\"")
    func lock() throws {
        let (home, _) = try running("lock")
        #expect(home.cards.contains { $0.at == Home.at(20) })
        #expect(home.cards.allSatisfy { $0.card.doorState == "Unlocked" && $0.card.doorLocked == false && !$0.card.doorStale })
    }

    @Test("The Unlock has ended and the lock reads locked: that is so now", arguments: [WidgetHeldOutcome.wrongEnd, .refused, .noAnswer])
    func unlockEnded(outcome: WidgetHeldOutcome) throws {
        let (home, step) = try running("unlock")
        _ = try #require(try home.store.finishLockStep(expectedScope: "fixture", operationID: step, outcome: outcome, heldSince: nil, now: Home.at(25)))
        try home.draw(at: 25.25)
        #expect(home.cards.allSatisfy { $0.card.doorState == "Locked" && !$0.card.doorStale })
        #expect(home.card.doorCompactStatusLines.last == "Locked")
    }

    /// The view isn't in this package, so its text is looked at.
    @Test("The row draws last known with the clock and without green, and VoiceOver says it")
    func rowLook() throws {
        let view = try CpWidgetRefreshArrowTests.source("Shared/AlarmBeaconView.swift")
        #expect(view.contains(#"snap.doorStale ? "clock" : "#))
        #expect(view.contains("if snap.doorStale || snap.doorError != nil { return surfaceInk.opacity(PanelMetrics.secondaryOpacity) }"))
        #expect(view.contains(#"\(snap.doorStale ? "last known " : "")\(snap.doorState)"#))
    }

    // MARK: The garage

    private func moving(_ action: String) throws -> (home: Home, step: String) {
        let home = Home()
        home.set(Home.garage, action == "open" ? "closed" : "open")
        try home.draw(at: -400)
        try home.draw(at: -1)
        let begun = try home.store.beginDoorOperation(expectedScope: home.card.requestScope, expectedRevision: home.card.garage?.actionRevision ?? "",
                                                      entityID: Home.garage, action: action, now: Home.at(0))
        let step = try #require(begun?.doorOperation?.id)
        #expect(try home.store.claimGarageStepDispatch(expectedScope: "fixture", operationID: step, now: Home.at(0.125)) == .claimed)
        try home.draw(at: 0.25)
        return (home, step)
    }

    /// The cards the app makes while a garage's command runs: from the store, without another reading (`AlarmLiveSnapshot.fetch`). `ArmHoldHome.draw` would read.
    private func drawnFromStore(_ home: Home, at seconds: TimeInterval) throws -> [(at: Date, card: AlarmSnapshot)] {
        let context = try home.store.snapshot(), now = Home.at(seconds)
        return alarmWidgetCards(alarmStoredSnapshot(context, now: now), context, now: now)
    }

    @Test("From 40 s on an unconfirmed Open's shut door is last known, with the words that send people there, also past its deadline")
    func open() throws {
        let (home, _) = try moving("open")
        #expect(home.cards.contains { $0.at == Home.at(40) } && home.cards.contains { $0.at == Home.at(60) })
        for (at, card) in home.cards {
            let garage = try #require(card.garage)
            #expect(garage.open == false && (garage.lastKnown == true) == (at >= Home.at(40)), "at \(at)")
            #expect((alarmGarageStatusLines(garage) == ["Look at the garage."]) == (at >= Home.at(40) && at < Home.at(60)), "at \(at)")
        }
    }

    @Test("The home has said opening or open meanwhile: the door is drawn as that", arguments: ["opening", "open"])
    func openSeen(state: String) throws {
        let (home, step) = try moving("open")
        _ = try #require(try home.store.observeDoorOperation(expectedScope: "fixture", operationID: step, reading: Home.reading(Home.garage, state, at: 4)))
        let cards = try drawnFromStore(home, at: 5)
        #expect(cards.allSatisfy { $0.card.garage?.open == true && $0.card.garage?.lastKnown != true })
    }

    @Test("The home says closed once more after the tap: from 40 s on that is last known too")
    func openRepeated() throws {
        let (home, step) = try moving("open")
        _ = try #require(try home.store.observeDoorOperation(expectedScope: "fixture", operationID: step, reading: Home.reading(Home.garage, "closed", at: 9)))
        let cards = try drawnFromStore(home, at: 10)
        #expect(try home.store.snapshot().readings[Home.garage]?.checkedAt == Home.at(9))
        #expect(cards.contains { $0.at == Home.at(40) } && cards.contains { $0.at == Home.at(60) })
        #expect(cards.allSatisfy { $0.card.garage?.open == false && ($0.card.garage?.lastKnown == true) == ($0.at >= Home.at(40)) })
    }

    @Test("An unconfirmed Close keeps its open door")
    func close() throws {
        let (home, _) = try moving("close")
        #expect(home.cards.contains { $0.at == Home.at(40) })
        #expect(home.cards.allSatisfy { $0.card.garage?.open == true && $0.card.garage?.lastKnown != true })
    }

    @Test("The Open has ended and the garage reads shut: that is so now")
    func openEnded() throws {
        let (home, step) = try moving("open")
        _ = try #require(try home.store.finishGarageStep(expectedScope: "fixture", operationID: step, outcome: .noAnswer, heldSince: nil, now: Home.at(60)))
        try home.draw(at: 60.25)
        #expect(home.cards.allSatisfy { $0.card.garage?.open == false && $0.card.garage?.lastKnown != true })
    }

    @Test("The garage's row draws it with the clock")
    func garageLook() throws {
        #expect(try CpWidgetRefreshArrowTests.source("Shared/AlarmGarageRowView.swift").contains(#"if garage.stale || garage.lastKnown == true { return "clock" }"#))
    }
}
