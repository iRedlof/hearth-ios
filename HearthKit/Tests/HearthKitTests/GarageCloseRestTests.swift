import Foundation
import Testing
@testable import HearthKit

private typealias Home = ArmHoldHome

extension ArmHoldHome {
    /// A tap on this key of the garage, as the card on screen has it. Whether a command was accepted.
    fileprivate func tapGarage(_ action: DoorAction, at seconds: TimeInterval) throws -> Bool {
        let replaces = action == .stop && card.garage?.replacingOperation.isEmpty == false ? card.garage?.replacingOperation : nil
        return try store.beginDoorOperation(expectedScope: card.requestScope, expectedRevision: card.garage?.actionRevision ?? "",
            entityID: Self.garage, action: action.rawValue, replacingID: replaces, now: Self.at(seconds)) != nil
    }
    /// Open or Close tapped on the card, its request sent half a second later, and a card drawn while it runs: Stop stands there. The step's id.
    fileprivate func runGarage(_ action: DoorAction, at seconds: TimeInterval) throws -> String {
        #expect(try tapGarage(action, at: seconds))
        let step = try #require(try store.snapshot().doorOperation?.id)
        #expect(try store.claimGarageStepDispatch(expectedScope: "fixture", operationID: step, now: Self.at(seconds + 0.5)) == .claimed)
        try draw(at: seconds + 1)
        #expect(card.garage?.action == .stop)
        return step
    }
    fileprivate func endGarage(_ step: String, _ outcome: WidgetHeldOutcome?, at seconds: TimeInterval) throws {
        _ = try #require(try store.finishGarageStep(expectedScope: "fixture", operationID: step, outcome: outcome, heldSince: nil, now: Self.at(seconds)))
    }
}

/// Close moves the door without asking. Where another key stood a moment ago, a tap may still be meant for that one.
@Suite("Close in another key's place takes no tap for 8 s")
struct GarageCloseRestTests {
    private static let rest: TimeInterval = 8

    /// The garage in this state at -400, as the first card.
    private func home(_ state: String) throws -> Home {
        let home = Home()
        home.set(Home.garage, state)
        try home.draw(at: -400)
        return home
    }

    /// The card with Close was handed over at 0. Until 8 it is grey and sends nothing, and changes nothing; at 8 it is bright by a picture that
    /// was handed over at 0 too, so nothing has to be read for it, and one tap is one Close.
    private func rests(_ home: Home) throws {
        #expect(home.card.garage?.action == .close)
        #expect(home.cards.allSatisfy { ($0.card.garage?.closeDimmed == true) == ($0.at < Home.at(Self.rest)) })
        #expect(home.cards.contains { $0.at == Home.at(Self.rest) && $0.card.garage?.action == .close })
        let before = try home.store.snapshot()
        for seconds in [0.1, 2, Self.rest - 0.1] { #expect(try !home.tapGarage(.close, at: seconds), "closed at \(seconds) s") }
        let after = try home.store.snapshot()
        #expect(after.doorOperation == before.doorOperation && after.doorActionRevision == before.doorActionRevision)
        #expect(try home.tapGarage(.close, at: Self.rest))
        #expect(try home.store.snapshot().doorOperation?.action == DoorAction.close.rawValue)
    }
    /// Bright, and a tap at once is one Close.
    private func isFree(_ home: Home) throws {
        #expect(home.card.garage?.action == .close && home.cards.allSatisfy { $0.card.garage?.closeDimmed != true })
        #expect(try home.tapGarage(.close, at: 0.1))
    }

    // MARK: It rests

    // The first of all: somebody wants to stop the opening door, and it has just reached open.
    @Test("In the place of Stop, when the door has just finished opening: opened by this card or by somebody else", arguments: [true, false])
    func afterStop(byThisCard: Bool) throws {
        let home = try home("closed")
        if byThisCard {
            try home.endGarage(home.runGarage(.open, at: -20), nil, at: -0.5)
        } else {
            home.set(Home.garage, "opening")
            try home.draw(at: -19)
            #expect(home.card.garage?.action == .stop)
        }
        home.set(Home.garage, "open")
        try home.draw(at: 0)
        try rests(home)
    }

    @Test("In the place of Stop that was tapped: the closing door stands open again, and a second Close waits too")
    func afterOwnStop() throws {
        let home = try home("open")
        _ = try home.runGarage(.close, at: -20)
        #expect(try home.tapGarage(.stop, at: -10))
        let stop = try #require(try home.store.snapshot().doorOperation?.id)
        _ = try #require(try home.store.finishDoorOperation(expectedScope: "fixture", operationID: stop, error: nil, now: Home.at(-1)))
        try home.draw(at: 0)
        try rests(home)
    }

    @Test("In the place of Check again, after an Open that had no answer and did open the door")
    func afterCheckAgain() throws {
        let home = try home("closed"), step = try home.runGarage(.open, at: -80)
        try home.endGarage(step, .noAnswer, at: -20)
        try home.draw(at: -19)
        #expect(home.card.garage?.held?.key == .checkAgain)
        _ = try #require(try home.store.recheckDoorOperation(expectedScope: "fixture", operationID: step, now: Home.at(-1)))
        home.set(Home.garage, "open")
        try home.draw(at: 0)
        try rests(home)
    }

    @Test("In the place of Try again, after an Open that failed and opened the door all the same")
    func afterTryAgainOfOpen() throws {
        let home = try home("closed")
        try home.endGarage(home.runGarage(.open, at: -40), .refused, at: -20)
        try home.draw(at: -19)
        #expect(home.card.garage?.held?.key == .tryAgain && home.card.garage?.action == .open)
        home.set(Home.garage, "open")
        try home.draw(at: 0)
        try rests(home)
    }

    @Test("In the place of Open, when somebody else has opened the door")
    func afterOpen() throws {
        let home = try home("closed")
        #expect(home.card.garage?.action == .open)
        home.set(Home.garage, "open")
        try home.draw(at: 0)
        try rests(home)
    }

    @Test("In the place of Settings or Sign in", arguments: ["Check the token in Settings", "Sign in again"])
    func afterSettings(problem: String) throws {
        let home = Home()
        home.set(Home.garage, "open")
        try home.draw(at: -400, unreachable: true, problem: problem)
        #expect(home.card.garage?.action == nil)
        try home.draw(at: 0)
        try rests(home)
    }

    @Test("Drawn again during the rest it doesn't begin anew, and a refused tap doesn't make it longer")
    func drawnAgain() throws {
        let home = try home("closed")
        home.set(Home.garage, "open")
        for seconds in [0.0, 4, 7] {
            try home.draw(at: seconds)
            #expect(home.card.garage?.closeDimmed == true)
            #expect(home.cards.first { $0.card.garage?.closeDimmed != true }?.at == Home.at(Self.rest))
            #expect(try !home.tapGarage(.close, at: seconds + 0.5))
        }
        #expect(try home.tapGarage(.close, at: Self.rest))
    }

    // MARK: It doesn't

    @Test("Close that was there all along is free, also after a card without a reading")
    func alwaysThere() throws {
        let home = try home("open")
        try home.draw(at: -200, unreachable: true)
        try home.draw(at: 0)
        try isFree(home)
    }

    /// Stop stood there while that Close ran. The finger still means Close.
    @Test("Try again of a Close that failed is free at once")
    func tryAgainOfClose() throws {
        let home = try home("open")
        try home.endGarage(home.runGarage(.close, at: -40), .refused, at: -1)
        try home.draw(at: 0)
        #expect(home.card.garage?.held?.key == .tryAgain)
        try isFree(home)
    }

    @Test("Stop takes a tap at once, also where Close or Open stood", arguments: ["open", "closed"])
    func stopIsFree(before: String) throws {
        let home = try home(before)
        home.set(Home.garage, before == "open" ? "closing" : "opening")
        try home.draw(at: 0)
        #expect(home.card.garage?.action == .stop)
        #expect(try home.tapGarage(.stop, at: 0.1))
    }

    // MARK: Beside the other rests

    @Test("A card without a key in between doesn't lose it: Stop stood before it")
    func cardBetween() throws {
        let home = try home("opening")
        #expect(home.card.garage?.action == .stop)
        try home.draw(at: -100, unreachable: true)
        #expect(home.card.garage?.action == nil)
        home.set(Home.garage, "open")
        try home.draw(at: 0)
        try rests(home)
    }

    @Test("Settings in the middle of the 8 s: they begin again with the card after it, and never end sooner")
    func settingsInTheMiddle() throws {
        let home = try home("closed")
        home.set(Home.garage, "open")
        try home.draw(at: -4)
        try home.draw(at: -2, unreachable: true, problem: "Sign in again")
        try home.draw(at: 0)
        try rests(home)
    }

    @Test("Open's three minutes in Close's place count as ever, also after Close has rested there")
    func openKeepsItsOwn() throws {
        let home = try home("closed")
        home.set(Home.garage, "open")
        try home.draw(at: -60)
        home.set(Home.garage, "closed")
        try home.draw(at: 0)
        #expect(home.card.garage?.action == .open && home.card.garage?.openDimmed == true && home.card.garage?.closeDimmed != true)
        #expect(try !home.tapGarage(.open, at: KeyHold.doorHolds - 0.1))
    }

    @Test("A stored file without this rest, or with one that can't be read, keeps the home and holds nothing", arguments: [false, true])
    func olderFile(unreadable: Bool) throws {
        let home = try home("closed")
        home.set(Home.garage, "open")
        try home.draw(at: 0)
        try home.editFile { $0["closeHold"] = unreadable ? "x" : nil }
        #expect(try home.store.snapshot().config != nil)
        #expect(try home.tapGarage(.close, at: 1))
    }

    // MARK: What is drawn and read out

    /// The view isn't in this package, so its text is looked at.
    @Test("A resting Close is grey and read out as unavailable, and is still a key")
    func look() throws {
        let row = try CpWidgetRefreshArrowTests.source("Shared/AlarmGarageRowView.swift")
        let begin = try #require(row.range(of: "Button(intent: DoorCloseIntent("))
        let end = try #require(row[begin.upperBound...].range(of: "Button(intent: DoorActionIntent("))
        let key = row[begin.upperBound..<end.lowerBound]
        #expect(key.contains(".opacity(garage.closeDimmed == true ? PanelMetrics.keyPendingOpacity : 1)"))
        #expect(key.contains(#"garage.closeDimmed == true ? ", unavailable" : """#))
    }
}
