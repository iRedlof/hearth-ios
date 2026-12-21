import Foundation
import Testing
@testable import HearthKit

/// QA-99 (F-105 Q17) and QA-103 APP-HOME-GETSTARTED (F-104): Home rows act only when they can.
@Suite("Home rows act only when they can")
struct HomeInertRowsTests {
    @Test func everyDayRowsAreInertUntilHomeAssistantIsSetUp() {
        #expect(!everyDayRowIsLive(haReady: false))
        #expect(everyDayRowIsLive(haReady: true))
    }

    @Test func onlyTheCurrentGetStartedStepHasItsKey() {
        let steps = getStartedSteps(haConnected: false, devicesToChoose: [], widgetPlaced: false)
        #expect(steps == [.connectHomeAssistant, .addWidget])
        #expect(steps.indices.map(getStartedRowHasKey(index:)) == [true, false])
        // Once Home Assistant is connected, adding a widget is the current step: its key returns.
        let next = getStartedSteps(haConnected: true, devicesToChoose: [], widgetPlaced: false)
        #expect(next == [.addWidget])
        #expect(getStartedRowHasKey(index: 0))
    }

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    private func source(_ path: String) throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
    }

    /// The views use the rules: the row's Button is disabled and its action guarded; the card
    /// draws a key only for the current step.
    @Test func theViewsAreWiredToTheRules() throws {
        let everyDay = try source("Hearth/Home/EveryDaySection.swift")
        #expect(everyDay.contains("guard everyDayRowIsLive(haReady: haReady) else { return }"))
        #expect(everyDay.contains(".disabled(!everyDayRowIsLive(haReady: haReady))"))
        let card = try source("Hearth/Home/GetStartedCard.swift")
        #expect(card.contains("current: getStartedRowHasKey(index: index)"))
        let key = try #require(card.range(of: "Button(step == .addWidget && showsHowTo"))
        let guarded = try #require(card.range(of: "if current {"))
        #expect(guarded.lowerBound < key.lowerBound, "the key is drawn only for the current step")
    }
}
