import Foundation
import Testing
@testable import HearthKit

/// An Arm or Disarm nothing has confirmed: the card says so by itself after a while, as an entry iOS already has. No reading and no
/// reload is needed, as iOS may put both off.
@Suite("An Arm or Disarm that isn't confirmed says so after 12 s")
struct DisarmUnconfirmedTests {
    typealias Home = AlarmStepHome

    @Test("After 12 s the card says so by itself, until the 90 s are over; the key stays as it is, and no second one goes out", arguments: [
        ("disarm", "armed_home", "Disarming…"), ("armHome", "disarmed", "Arming home…"), ("armAway", "disarmed", "Arming away…"),
    ])
    func unconfirmed(action: String, state: String, before: String) throws {
        let home = Home(state), step = try home.begin(action)
        try home.claim(step, at: 0.3)
        home.seconds = 1
        let context = try home.store.snapshot()
        let cards = alarmWidgetCards(try home.card(), context, now: home.date)
        func card(_ seconds: TimeInterval) throws -> AlarmSnapshot {
            try #require(cards.last { $0.at <= home.tap.addingTimeInterval(seconds) }).card
        }
        #expect(cards.contains { $0.at == home.tap.addingTimeInterval(12) })
        for seconds in [1.0, 11.9] {
            #expect(try card(seconds).unconfirmed != true && card(seconds).commandFeedback == before)
        }
        for seconds in [12.0, 60, 90] {
            let shown = try card(seconds)
            #expect(shown.unconfirmed == true && shown.commandFeedback == "Not confirmed yet. Check the keypad.")
            #expect(shown.commandPending && shown.actions.isEmpty && shown.alarmKeyTitle(for: action) == AlarmKeyText.working)
        }
        #expect(try card(91).unconfirmed != true && card(91).commandFeedback == alarmNoAnswer)
        for second in ["disarm", "armHome", "armAway"] {
            #expect(try home.store.beginAlarmOperation(expectedScope: Home.scope, expectedRevision: context.alarmRevision, entityID: Home.panel,
                                                       action: second, now: home.tap.addingTimeInterval(13)) == nil)
        }
    }

    @Test("Not before it was sent, not after its end", arguments: [("disarm", "armed_home"), ("armAway", "disarmed")])
    func unconfirmedOnlyThen(action: String, state: String) async throws {
        let unsent = Home(state)
        _ = try unsent.begin(action)
        unsent.seconds = 13
        #expect(try unsent.card().unconfirmed != true)
        let ended = Home(state)
        _ = try await ended.run(try ended.begin(action))
        ended.seconds = 13
        #expect(try ended.card().unconfirmed != true)
    }

    @Test("An Arm says so only while the alarm reads off: arming, the entry delay and the siren keep their own line", arguments: [
        ("disarmed", true), ("arming", false), ("pending", false), ("triggered", false), ("armed_away", false),
    ])
    func armBesideThePanel(state: String, says: Bool) throws {
        let home = Home("disarmed"), step = try home.begin("armAway")
        try home.claim(step, at: 0.3)
        let json = #"{"entity_id":"\#(Home.panel)","state":"\#(state)","attributes":{"supported_features":3}}"#
        _ = try #require(try home.store.observeAlarmOperation(expectedScope: Home.scope, operationID: step.operation.id,
            reading: HaStateReading(entityID: Home.panel, json: json, checkedAt: home.tap.addingTimeInterval(5))))
        home.seconds = 13
        let card = try home.card()
        #expect(card.commandPending && (card.unconfirmed == true) == says)
        #expect((card.commandFeedback == "Not confirmed yet. Check the keypad.") == says)
    }

    @Test("Also when the alarm can't be reached meanwhile")
    func armUnreachable() throws {
        let home = Home("disarmed"), step = try home.begin("armAway")
        try home.claim(step, at: 0.3)
        _ = try #require(try home.store.failAlarmOperationRead(expectedScope: Home.scope, operationID: step.operation.id,
                                                               message: "Can't reach home", checkedAt: home.tap.addingTimeInterval(6)))
        home.seconds = 13
        #expect(try home.card().unconfirmed == true)
    }

    @Test("It never says to use the code: the alarm may be off already")
    func words() {
        #expect(alarmNotConfirmedYetForms == ["Not confirmed yet. Check the keypad.", "Check the keypad."])
        #expect(alarmNotConfirmedYetForms.allSatisfy { !$0.lowercased().contains("use") })
    }
}
