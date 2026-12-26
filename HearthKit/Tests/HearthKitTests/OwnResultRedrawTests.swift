import Foundation
import Testing
@testable import HearthKit

/// QA-532: iOS can keep the old card after a Disarm or Arm that failed, and then nobody sees that it did. After every end of
/// this card's own Disarm or Arm the same card is drawn again at the held Arm's times, all entries of the one timeline.
@Suite("The Alarm card is drawn again after its own Disarm or Arm, however that ended")
struct OwnResultRedrawTests {
    static let redraws = AlarmDrawnKeys.armHeldRedraws
    enum Failure: CaseIterable, Sendable { case refused, noAnswer, neverSent }

    /// A tapped Disarm, or Arm home, at 0 that fails at 3, with the card that says so handed over then.
    private func failed(_ disarm: Bool, _ failure: Failure, handedOver: TimeInterval = 3) throws -> AlarmKeyHome {
        let home = AlarmKeyHome()
        if disarm { home.set(AlarmKeyHome.panel, "armed_home") }
        try home.draw(at: -600)
        let id = try #require(try home.tap(.panel, at: 0)), ended = AlarmKeyHome.at(2.9)
        switch failure {
        case .refused: _ = try home.store.finishAlarmOperation(expectedScope: "fixture", operationID: id, error: "Refused", now: ended)
        case .noAnswer:
            try home.store.markLockSendUncertain(expectedScope: "fixture", operationID: id)
            _ = try home.store.finishAlarmOperation(expectedScope: "fixture", operationID: id, error: "Couldn't confirm", now: ended)
        case .neverSent: _ = try home.store.finishAlarmNotSent(expectedScope: "fixture", operationID: id, now: ended)
        }
        try home.draw(at: 3, handedOver: handedOver)
        return home
    }

    private func words(_ disarm: Bool, _ failure: Failure) -> String {
        switch failure {
        case .refused: disarm ? "Didn't disarm" : "Didn't arm"
        case .noAnswer: "No answer"
        case .neverSent: disarm ? "Disarm wasn't sent" : "Arm wasn't sent"
        }
    }

    @Test("A failure is on the card at once and on each redraw", arguments: [true, false], Failure.allCases)
    func failure(disarm: Bool, failure: Failure) throws {
        let home = try failed(disarm, failure)
        #expect(home.cards.map(\.at) == ([0] + Self.redraws).map { AlarmKeyHome.at(3 + $0) })
        for entry in home.cards {
            #expect(try #require(entry.card.commandFeedback).hasPrefix(words(disarm, failure)), "\(entry.at)")
            #expect(alarmKeyCommands(entry.card) == alarmKeyCommands(home.card), "the same keys, so none starts its time again")
        }
    }

    @Test("They count from the hand-over when the read was slow")
    func slowRead() throws {
        #expect(try failed(false, .refused, handedOver: 9).cards.dropFirst().map(\.at) == Self.redraws.map { AlarmKeyHome.at(9 + $0) })
    }

    @Test("An Arm that worked is drawn again too, for as long as an Arm can take, and no other phone's")
    func armed() throws {
        let home = AlarmKeyHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap(.panel, at: 0))
        try home.draw(at: 1)
        #expect(home.card.commandPending && home.cards.count == 1, "not while it runs")
        home.set(AlarmKeyHome.panel, "armed_home")
        try home.end(.panel, id, at: 5)
        try home.draw(at: 6)
        #expect(home.cards.map(\.at) == ([0] + Self.redraws).map { AlarmKeyHome.at(6 + $0) })
        try home.draw(at: alarmCommandLimit)
        #expect(home.cards.count == 1)
        let other = AlarmKeyHome()
        try other.draw(at: -600)
        other.set(AlarmKeyHome.panel, "armed_home")
        try other.draw(at: 0)
        #expect(other.cards.count == 1)
    }

    @Test("While the alarm still arms, no redraw comes after its exit delay: it would say from an old reading that it didn't arm")
    func stillArming() throws {
        let home = AlarmKeyHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap(.panel, at: 0))
        home.set(AlarmKeyHome.panel, "arming")
        _ = try home.store.finishAlarmOperation(expectedScope: "fixture", operationID: id, error: "Couldn't confirm · Refresh to check")
        try home.draw(at: 6)
        #expect(home.cards.map(\.at) == [6, 8, 16, 36, 66].map(AlarmKeyHome.at))
        #expect(home.cards.allSatisfy { $0.card.commandFeedback == nil && $0.card.stateWord == home.card.stateWord })
    }

    @Test("A Disarm that worked keeps the held Arm's own redraws, and no second set")
    func disarmed() throws {
        let home = AlarmKeyHome()
        home.set(AlarmKeyHome.panel, "armed_home")
        try home.draw(at: -600)
        let id = try #require(try home.tap(.panel, at: 0))
        home.set(AlarmKeyHome.panel, "disarmed")
        try home.end(.panel, id, at: 2)
        try home.draw(at: 3)
        #expect(home.card.armDimmed == true)
        #expect(home.cards.map(\.at) == ([0] + Self.redraws + [AlarmDrawnKeys.armHolds]).map { AlarmKeyHome.at(3 + $0) })
    }

    @Test("None after a failed Lock or Close", arguments: [AlarmKeyPlace.door, .garage])
    func otherKeys(place: AlarmKeyPlace) throws {
        let home = AlarmKeyHome(), ended = AlarmKeyHome.at(2.9)
        home.set(place == .door ? AlarmKeyHome.lock : AlarmKeyHome.garage, place == .door ? "unlocked" : "open")
        try home.draw(at: -600)
        let id = try #require(try home.tap(place, at: 0))
        if place == .door {
            _ = try home.store.finishLockStep(expectedScope: "fixture", operationID: id, outcome: .refused, heldSince: nil, now: ended)
        } else { _ = try home.store.finishGarageStep(expectedScope: "fixture", operationID: id, outcome: .refused, heldSince: nil, now: ended) }
        try home.draw(at: 3)
        #expect(!home.cards.contains { $0.at == AlarmKeyHome.at(5) || $0.at == AlarmKeyHome.at(13) })
    }

    // MARK: A passing error, which the store doesn't know

    /// What the store says after an Arm that was refused. The home is kept until it is read: its store's folder goes with it.
    private func afterARefusedArm() throws -> HaStoreSnapshot {
        let home = try failed(false, .refused)
        let context = try withExtendedLifetime(home) { try home.store.snapshot() }
        #expect(try #require(context.alarmOperation).pending == false)
        return context
    }

    @Test("A passing error stays on every redraw, with the keys it leaves",
          arguments: ["Can't save readings · Refresh to retry", "Configuration changed · Refresh to check"])
    func passingError(words: String) throws {
        let context = try afterARefusedArm(), now = AlarmKeyHome.at(4)
        let first = alarmStoredSnapshot(context, now: now, transientError: words)
        let cards = alarmWidgetCards(first, context, now: now).map(\.card)
        #expect(cards.count == 1 + Self.redraws.count)
        #expect(cards.allSatisfy { $0.error == words && alarmKeyCommands($0) == alarmKeyCommands(first) })
    }

    @Test("A card that can't read the settings gets no redraw that would hide it")
    func noSettings() throws {
        let context = try afterARefusedArm(), now = AlarmKeyHome.at(4)
        #expect(alarmWidgetCards(AlarmFetchResult(setup: true).snapshot(now: now), context, now: now).count == 1)
    }
}
