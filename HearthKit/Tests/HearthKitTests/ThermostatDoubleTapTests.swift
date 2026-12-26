import Foundation
import Testing
@testable import HearthKit

/// QA-253: the choices take the place of the Mode / Fan row, so the second tap of a double tap lands on one.
@Suite("A double tap on Mode or Fan never chooses")
struct ThermostatDoubleTapTests {
    private static let opened = Date(timeIntervalSince1970: 1_800_000_000)
    private static func at(_ seconds: TimeInterval) -> Date { opened.addingTimeInterval(seconds) }

    private static func record(_ kind: String, openedAt: Date = opened) -> ThermostatInlinePicker {
        ThermostatInlinePicker(kind: kind, options: ["off", "heat"], current: "heat", entityID: "climate.room", scope: "scope",
            revision: "r", selectionRevision: "s", expectedMode: "heat", openedAt: openedAt)
    }

    @Test("A choice is refused at 0, 0.3 and 0.99 s and taken at 1 s", arguments: ["mode", "fan"],
          [(0, true), (0.3, true), (0.99, true), (1, false), (1.1, false)])
    func window(kind: String, tap: (after: TimeInterval, refused: Bool)) {
        #expect(thermostatChoiceIsDoubleTap(Self.record(kind), drawn: nil, tapped: Self.at(tap.after)) == tap.refused)
    }

    @Test("A row drawn late counts from its first drawing; drawing it again doesn't")
    func lateRow() throws {
        let row = Self.record("mode")
        let first = try #require(ThermostatInlineDrawn.first(nil, record: row, now: Self.at(1.5)))
        #expect(thermostatChoiceIsDoubleTap(row, drawn: first, tapped: Self.at(1.9)))
        #expect(!thermostatChoiceIsDoubleTap(row, drawn: first, tapped: Self.at(2.5)))
        #expect(ThermostatInlineDrawn.first(first, record: row, now: Self.at(6)) == nil)
    }

    @Test("A drawing first noted more than 5 s after the opening doesn't count: the first note was lost")
    func latestDrawing() {
        #expect(widgetIsDoubleTap(accepted: Self.at(0), firstDrawn: Self.at(5), tapped: Self.at(5.4)))
        #expect(!widgetIsDoubleTap(accepted: Self.at(0), firstDrawn: Self.at(5.1), tapped: Self.at(5.4)))
    }

    @Test("Another row's drawing time is not this one's, and a clock set back never blocks a choice")
    func otherTimes() throws {
        let row = Self.record("fan", openedAt: Self.at(5))
        let old = ThermostatInlineDrawn(openedAt: Self.opened, drawnAt: Self.at(5.8))
        #expect(!thermostatChoiceIsDoubleTap(row, drawn: old, tapped: Self.at(6.2)))
        #expect(try #require(ThermostatInlineDrawn.first(old, record: row, now: Self.at(5.1))).drawnAt == Self.at(5.1))
        let future = ThermostatInlineDrawn(openedAt: Self.at(5), drawnAt: Self.at(500))
        #expect(!thermostatChoiceIsDoubleTap(row, drawn: future, tapped: Self.at(8)))
    }

    @Test("A refused choice leaves the row open: the record still offers its options afterwards")
    func rowStaysOpen() {
        let selection = thermostatInlineSelection(record: Self.record("mode"), now: Self.at(1.2), kind: "mode", option: "off",
            entityID: "climate.room", scope: "scope", revision: "r", selectionRevision: "s")
        #expect(selection == .apply("off"))
    }
}
