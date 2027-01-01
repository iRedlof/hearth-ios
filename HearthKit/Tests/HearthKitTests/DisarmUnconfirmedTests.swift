import Foundation
import Testing
@testable import HearthKit

/// A Disarm nothing has confirmed: the card says so by itself after a while, as an entry iOS already has. No reading and no reload
/// is needed, as iOS may put both off.
@Suite("A Disarm that isn't confirmed says so after 12 s")
struct DisarmUnconfirmedTests {
    typealias Home = AlarmStepHome

    @Test("After 12 s the card says so by itself, until the 90 s are over; the key stays as it is, and no second one goes out")
    func unconfirmed() throws {
        let home = Home("armed_home"), step = try home.begin("disarm")
        try home.claim(step, at: 0.3)
        home.seconds = 1
        let context = try home.store.snapshot()
        let cards = alarmWidgetCards(try home.card(), context, now: home.date)
        func card(_ seconds: TimeInterval) throws -> AlarmSnapshot {
            try #require(cards.last { $0.at <= home.tap.addingTimeInterval(seconds) }).card
        }
        #expect(cards.contains { $0.at == home.tap.addingTimeInterval(12) })
        for seconds in [1.0, 11.9] {
            #expect(try card(seconds).unconfirmed != true && card(seconds).commandFeedback == "Disarming…")
        }
        for seconds in [12.0, 60, 90] {
            let shown = try card(seconds)
            #expect(shown.unconfirmed == true && shown.commandFeedback == "Not confirmed yet. Check the keypad.")
            #expect(shown.commandPending && shown.actions.isEmpty && shown.alarmKeyTitle(for: "disarm") == AlarmKeyText.working)
        }
        #expect(try card(91).unconfirmed != true && card(91).commandFeedback == alarmNoAnswer)
        #expect(try home.store.beginAlarmOperation(expectedScope: Home.scope, expectedRevision: context.alarmRevision, entityID: Home.panel,
                                                   action: "disarm", now: home.tap.addingTimeInterval(13)) == nil)
    }

    @Test("Not for an Arm, not before it was sent, not after its end")
    func unconfirmedOnlyThen() async throws {
        let arm = Home("disarmed"), step = try arm.begin("armHome")
        try arm.claim(step, at: 0.3)
        arm.seconds = 13
        #expect(try arm.card().unconfirmed != true)
        let unsent = Home("armed_home")
        _ = try unsent.begin("disarm")
        unsent.seconds = 13
        #expect(try unsent.card().unconfirmed != true)
        let ended = Home("armed_home")
        _ = try await ended.run(try ended.begin("disarm"))
        ended.seconds = 13
        #expect(try ended.card().unconfirmed != true)
    }

    @Test("It never says to use the code: the alarm may be off already")
    func words() {
        #expect(alarmNotConfirmedYetForms == ["Not confirmed yet. Check the keypad.", "Check the keypad."])
        #expect(alarmNotConfirmedYetForms.allSatisfy { !$0.lowercased().contains("use") })
    }
}
