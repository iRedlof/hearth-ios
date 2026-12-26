import Foundation
import Testing
@testable import HearthKit

/// QA-532: Arm is dim for minutes after a Disarm. The line that says since when the alarm is off says from when it works again.
@Suite("While Arm is held, the line under the state says from when it works again")
struct ArmHoldLineTests {
    private static let utc = TimeZone(identifier: "UTC")!, us = Locale(identifier: "en_US"), british = Locale(identifier: "en_GB")

    /// Armed on the card, then read as off at 0 = 8:00:00 AM; its new card isn't handed over yet.
    private func disarmed() throws -> AlarmKeyHome {
        let home = AlarmKeyHome()
        home.set(AlarmKeyHome.panel, "armed_home")
        try home.draw(at: -600)
        home.set(AlarmKeyHome.panel, "disarmed")
        _ = try home.store.merge([AlarmKeyHome.panel: home.reading(AlarmKeyHome.panel, at: 0)], expectedScope: "fixture")
        return home
    }

    private func cards(_ home: AlarmKeyHome, at seconds: TimeInterval, handedOver: TimeInterval? = nil, locale: Locale = us) throws -> [AlarmSnapshot] {
        let context = try home.store.snapshot(), now = AlarmKeyHome.at(seconds)
        return alarmWidgetCards(alarmStoredSnapshot(context, now: now, zone: Self.utc, locale: locale), context, now: now,
                                handedOver: AlarmKeyHome.at(handedOver ?? seconds), zone: Self.utc, locale: locale).map(\.card)
    }
    private func plain(_ text: String) -> String { text.replacingOccurrences(of: "\u{202F}", with: " ") }

    @Test("It stands on every dimmed card, spoken too, and is gone with the bright one")
    func line() throws {
        let drawn = try cards(disarmed(), at: 0), last = try #require(drawn.last)
        #expect(drawn.count > 1)
        for card in drawn.dropLast() {
            #expect(plain(card.railDetail) == "Arm from 8:04 AM" && plain(card.railDetailSpoken) == "Arm from 8:04 AM")
        }
        #expect(last.armFrom == nil && last.railDetail.hasPrefix("Disarmed") && last.railDetailSpoken == last.detail)
    }

    @Test("The time follows the 24-hour clock")
    func hours24() throws {
        #expect(try cards(disarmed(), at: 0, locale: Self.british).first?.railDetail == "Arm from 08:04")
    }

    @Test("The time is a full minute, and Arm is never still held then", arguments: [0, 0.4, 1, 30, 58.9, 59, 59.9])
    func neverEarly(seconds: TimeInterval) {
        let until = AlarmKeyHome.at(seconds), said = armSaidFrom(until)
        #expect(said > until && said.timeIntervalSince(until) <= 61)
        #expect(said.timeIntervalSince1970.truncatingRemainder(dividingBy: 60) == 0)
    }

    @Test("After a slow read the hold begins later, and so does the time it says")
    func slowRead() throws {
        #expect(try plain(cards(disarmed(), at: 0, handedOver: 70)[0].railDetail) == "Arm from 8:05 AM")
    }

    @Test("Held taps near the end move the time")
    func heldTaps() throws {
        let home = try disarmed()
        try home.draw(at: 0)
        for seconds in [175.0, 204, 233] { #expect(try home.tap(.panel, at: seconds) == nil) }      // until 263
        #expect(try plain(cards(home, at: 234)[0].railDetail) == "Arm from 8:05 AM")
    }

    @Test("The keys' spoken name says it too, and without a time only that they can't be used")
    func spoken() throws {
        var card = try cards(disarmed(), at: 0)[0]
        #expect(plain(card.armUnavailable) == ", unavailable until 8:04 AM")
        card.armFrom = nil
        #expect(card.armUnavailable == ", unavailable")
    }

    // MARK: What wins over it

    @Test("A failure and an alarm that could not be read keep their words",
          arguments: ["Didn't unlock", "No answer from the alarm"])
    func failureWins(words: String) {
        var card = AlarmSnapshot.sample
        card.armDimmed = true; card.armFrom = "8:04 AM"
        card.operation = AlarmOperation(entityID: "lock.front", action: "unlock", startedAt: .now, error: "Couldn't confirm")
        card.commandFeedback = words; card.commandError = "Couldn't confirm"
        #expect(card.railDetail == words && card.railDetailSpoken == "Couldn't confirm")
        var old = AlarmSnapshot.sample
        old.armDimmed = true; old.armFrom = "8:04 AM"
        old.detail = "Can't reach Home Assistant"
        #expect(old.railDetail == "Can't reach home" && old.railDetailSpoken == old.detail)
    }

    @Test("A Disarm without an answer beside the returned key keeps its words")
    func unansweredDisarmWins() {
        var card = AlarmSnapshot.sample
        card.armDimmed = true; card.armFrom = "8:04 AM"
        var disarm = AlarmOperation(entityID: AlarmKeyHome.panel, action: "disarm", startedAt: .now, error: "Couldn't confirm")
        disarm.sendUncertain = true; disarm.stillOn = true
        card.operation = disarm
        card.commandFeedback = "No answer yet"; card.commandError = "\(alarmNoAnswer) yet."
        #expect(card.railDetail == "No answer yet" && card.railDetailSpoken == "\(alarmNoAnswer) yet.")
    }

    @Test("The widget passes the time of the hand-over, and its keys use the spoken words")
    func wiring() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        func source(_ name: String) throws -> String { try String(contentsOf: root.appendingPathComponent("Shared/\(name)"), encoding: .utf8) }
        let live = try source("AlarmLiveSnapshot.swift")
        #expect(live.contains("now: Date = .now, handedOver: Date = .now)") && live.contains("alarmWidgetCards(snapshot, context, now: now, handedOver: handedOver)"))
        #expect(try source("AlarmBeaconView.swift").contains("(held ? snap.armUnavailable : \"\")"))
    }

    @Test("Where the line has no text it stays away, so no row is added")
    func noNewRow() {
        var card = AlarmSnapshot.sample
        card.armDimmed = true; card.armFrom = "8:04 AM"; card.detail = ""
        #expect(card.railDetail.isEmpty)
    }
}
