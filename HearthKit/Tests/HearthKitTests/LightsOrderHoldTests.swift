import Foundation
import Testing
@testable import HearthKit

/// QA-367: with the lights that are on first, a tap moved the tiles, and a second tap on the same spot switched another
/// light. After a tap the order and the page stay for two minutes.
@Suite("After a tap on a light the Lights widget keeps its order and page, and the same spot never switches another light")
struct LightsOrderHoldTests {
    private static let start = Date(timeIntervalSince1970: 1_797_184_800)
    private static let litAtFirst: Set<Int> = [8, 12]
    /// Two lit lights first, then the others by name.
    private static let firstOrder = [8, 12, 1, 2, 3, 4, 5, 6, 7, 9, 10, 11, 13, 14].map(id)

    private static func id(_ number: Int) -> String { "light.l\(number)" }
    private static func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    /// The widget as iOS runs it: a drawing stays until the next one, planned drawings come when their time does, and
    /// each tap carries the drawing it was made on.
    private struct Widget {
        let size: PanelSize
        var on = LightsOrderHoldTests.litAtFirst
        var missing: Set<Int> = []
        var hidden: Set<String> = []
        var count = 14
        var failed = false
        var stored: LightsPageState?
        var pending: [String: LightPending] = [:]
        var refusal: LightsTapAnswer?
        var drawings: [(date: Date, panel: LightsPagedPanel)] = []

        init(_ size: PanelSize) { self.size = size; reload(0) }

        var snapshot: LightsSnapshot {
            let lights = (1...count).filter { !missing.contains($0) }.map {
                Light(id: LightsOrderHoldTests.id($0), name: "Light \($0)", on: !failed && on.contains($0), percent: nil, since: nil,
                      available: !failed)
            }
            return LightsSnapshot(summary: lightsSummary(lights, now: LightsOrderHoldTests.start), checkedAt: "10:00 AM",
                                  state: failed ? .failed : .ready, error: failed ? "Can't reach Home Assistant" : nil, lights: lights)
        }

        mutating func reload(_ seconds: TimeInterval) { land(snapshot, from: seconds, to: seconds) }

        /// What `LightsProvider.render` does with lights read `from` a time `to` another; taps in between are stored already.
        mutating func land(_ lights: LightsSnapshot, from began: TimeInterval, to ended: TimeInterval) {
            let result = lightsDrawings(lights, hidden: hidden, size: size, readAt: LightsOrderHoldTests.at(began),
                                        load: { (stored, pending) }, clock: { LightsOrderHoldTests.at(ended) })
            stored = result.page
            pending = result.remaining
            drawings = result.drawings
        }

        func shown(_ seconds: TimeInterval) -> LightsPagedPanel {
            drawings.last { $0.date <= LightsOrderHoldTests.at(seconds) }?.panel ?? drawings[0].panel
        }

        /// A tap on tile `spot`: the light a command goes to, or nil when nothing is sent.
        mutating func tap(_ spot: Int, _ seconds: TimeInterval) -> String? {
            let panel = shown(seconds), now = LightsOrderHoldTests.at(seconds)
            guard panel.tiles.indices.contains(spot) else { return nil }
            let tile = panel.tiles[spot]
            guard tile.live, !panel.pending.contains(tile.id) else { return nil }   // no key
            let isRepeat = lightTapIsRepeat(pending[tile.id], turnOn: tile.turnOn, now: now)
            let answer = lightsPageAfterTap(stored, id: tile.id, isRepeat: isRepeat, drawn: panel.drawn, now: now)
            guard case .go(let page) = answer else { refusal = answer; return nil }
            refusal = nil
            stored = page
            guard !isRepeat else { return nil }
            pending[tile.id] = LightPending(turnOn: tile.turnOn, at: now)
            return tile.id
        }

        mutating func turn(to page: Int, _ seconds: TimeInterval) {
            stored = lightsPageAfterTurn(stored, to: page, drawn: shown(seconds).drawn, now: LightsOrderHoldTests.at(seconds))
            reload(seconds)
        }

        mutating func answer(_ number: Int, on isOn: Bool, _ seconds: TimeInterval) {
            if isOn { on.insert(number) } else { on.remove(number) }
            reload(seconds)
        }
    }

    private func ids(_ widget: Widget, _ seconds: TimeInterval) -> [String] { widget.shown(seconds).tiles.map(\.id) }

    // MARK: The answer

    /// The answer after 0.3 s (the tap's own redraw), after 6 s (the step's), and never. Spot 4 is Light 3, off;
    /// spot 0 is Light 8, on.
    @Test("A tap that turns a light on or off moves no tile, whenever the answer comes",
          arguments: [PanelSize.medium, .large], [(spot: 4, light: 3, turnsOn: true), (spot: 0, light: 8, turnsOn: false)])
    func tapMovesNothing(size: PanelSize, tap: (spot: Int, light: Int, turnsOn: Bool)) {
        for answer in [0.3, 6, nil] as [TimeInterval?] {
            var widget = Widget(size)
            let before = ids(widget, 0)
            #expect(widget.tap(tap.spot, 1) == Self.id(tap.light))
            if answer != 0.3 {
                widget.reload(1.8)
                #expect(ids(widget, 2) == before)
                #expect(widget.tap(tap.spot, 2) == nil)   // it waits
            }
            if let answer {
                widget.answer(tap.light, on: tap.turnsOn, 1 + answer)
                #expect(widget.shown(1 + answer).tiles[tap.spot].lit == tap.turnsOn)
                #expect(ids(widget, 1 + answer) == before)
                #expect(widget.tap(tap.spot, 2.6 + answer) == Self.id(tap.light))   // the same light, back again
            } else {
                #expect(ids(widget, 12) == before)
                #expect(widget.tap(tap.spot, 12) == Self.id(tap.light))
            }
        }
    }

    /// 2026-12-24: two taps 0.89 s apart; the first switched one light on, the second another off.
    @Test("The seen case: the second tap 0.89 s later never reaches the light that would have moved there")
    func theSeenCase() {
        var widget = Widget(.medium)
        #expect(widget.tap(2, 1) == Self.id(1))
        widget.answer(1, on: true, 1.5)
        #expect(widget.tap(2, 1.89) == nil)
        #expect(widget.tap(2, 2.6) == Self.id(1))
    }

    @Test("A late answer, after \"No answer\", moves nothing either")
    func lateAnswer() {
        var widget = Widget(.medium)
        let before = ids(widget, 0)
        #expect(widget.tap(4, 1) == Self.id(3))
        widget.reload(1.8)
        widget.answer(3, on: true, 60)
        #expect(ids(widget, 60) == before)
    }

    /// The app or the timer asked for a reload; the tap comes while Home Assistant is read, and the reading lands after it.
    @Test("A tap made while the lights are read keeps its order and its wait")
    func tapDuringARead() {
        var widget = Widget(.medium)
        let before = ids(widget, 0), read = widget.snapshot
        #expect(widget.tap(2, 10.2) == Self.id(1))
        widget.land(read, from: 10, to: 10.4)
        #expect(widget.stored?.hold?.tapped == Self.id(1))
        #expect(ids(widget, 10.5) == before)
        #expect(widget.shown(10.5).pending == [Self.id(1)])
        #expect(widget.shown(20.3).tiles[2].reading == "No answer")
        widget.answer(1, on: true, 10.6)
        #expect(ids(widget, 10.7) == before)
        #expect(widget.tap(2, 11.8) == Self.id(1))
    }

    @Test("Two quick taps with the first one's redraw landing after the second: later ones reach the same light")
    func readOfTheFirstTapLandsAfterTheSecond() {
        var widget = Widget(.medium)
        let before = ids(widget, 0)
        #expect(widget.tap(2, 1) == Self.id(1))
        widget.on.insert(1)
        let read = widget.snapshot
        #expect(widget.tap(2, 1.35) == nil)   // the same again on the old drawing: a repeat
        widget.land(read, from: 1.28, to: 1.5)
        #expect(ids(widget, 1.6) == before)
        #expect(widget.tap(2, 1.7) == nil)
        #expect(widget.tap(2, 2.6) == Self.id(1))
    }

    @Test("The records are loaded before the clock is asked")
    func loadsBeforeTheClock() {
        var calls: [String] = []
        _ = lightsDrawings(Widget(.medium).snapshot, hidden: [], size: .medium, readAt: Self.start,
                           load: { calls.append("load"); return (nil, [:]) }, clock: { calls.append("clock"); return Self.start })
        #expect(calls == ["load", "clock"])
    }

    // MARK: A double tap is one command

    /// The answer comes 0.28 s after the first tap, as on 2026-12-24: the tile is a key again, and asks for the opposite.
    @Test("A second tap within 1.5 s of the first sends nothing, and the tile shows its real state; later it switches back",
          arguments: [PanelSize.medium, .large], [0.3, 0.9, 1.4])
    func doubleTapIsOneCommand(size: PanelSize, second: TimeInterval) {
        // Light 3 goes on, Light 8 goes off.
        for (spot, light, turnsOn) in [(4, 3, true), (0, 8, false)] {
            var widget = Widget(size)
            #expect(widget.tap(spot, 10) == Self.id(light))
            widget.answer(light, on: turnsOn, 10.28)
            let tile = widget.shown(10 + second).tiles[spot], stored = widget.stored
            #expect(tile.live && tile.lit == turnsOn && tile.turnOn != turnsOn && tile.reading == (turnsOn ? "On" : "Off"))
            #expect(widget.shown(10 + second).pending.isEmpty)
            #expect(widget.tap(spot, 10 + second) == nil)
            #expect(widget.refusal == .doubleTap)
            // The refused tap changes nothing kept: neither the order nor its two minutes, nor the 1.5 s.
            #expect(widget.stored == stored)
            widget.reload(10 + second)
            #expect(widget.tap(spot, 11.6) == Self.id(light))
            #expect(widget.pending[Self.id(light)]?.turnOn == !turnsOn)
        }
    }

    @Test("Another light has its own command at once, and doesn't end the first one's time")
    func otherLightsAreFree() {
        var widget = Widget(.medium)
        #expect(widget.tap(4, 10) == Self.id(3))
        widget.answer(3, on: true, 10.28)
        #expect(widget.tap(5, 10.4) == Self.id(4))
        #expect(widget.tap(4, 10.9) == nil)
        #expect(widget.tap(4, 11.6) == Self.id(3))
    }

    @Test("A page key in between doesn't end it either")
    func pageKeyInBetween() {
        var widget = Widget(.medium)
        #expect(widget.tap(4, 10) == Self.id(3))
        widget.answer(3, on: true, 10.28)
        widget.turn(to: 1, 10.5)
        widget.turn(to: 0, 10.9)
        #expect(widget.tap(4, 11.2) == nil)
        #expect(widget.tap(4, 11.6) == Self.id(3))
    }

    @Test("A failed command holds the next tap no longer")
    func failedCommand() {
        var widget = Widget(.medium)
        #expect(widget.tap(4, 10) == Self.id(3))
        widget.pending = [:]   // the step ended: its mark is cleared
        widget.reload(10.5)
        #expect(widget.tap(4, 11) == nil)
        #expect(widget.tap(4, 11.6) == Self.id(3))
    }

    /// A tap on the old drawing while the light waits sends nothing; only a tap that sent something counts.
    @Test("A tap that repeats a waiting command doesn't start the time again")
    func repeatDoesNotCount() {
        var widget = Widget(.medium)
        #expect(widget.tap(4, 10) == Self.id(3))
        #expect(widget.tap(4, 11.6) == nil)
        widget.answer(3, on: true, 12)
        #expect(widget.tap(4, 12.5) == Self.id(3))
    }

    @Test("A clock set back after the first tap blocks nothing")
    func doubleTapWithTheClockSetBack() {
        var widget = Widget(.medium)
        #expect(widget.tap(4, 10) == Self.id(3))
        widget.on.insert(3)
        widget.pending = [:]
        #expect(widget.tap(4, -50) == Self.id(3))
    }

    // MARK: The lights change by themselves

    @Test("Every light goes off, by a tap or elsewhere: the header says so, the tiles stay", arguments: [PanelSize.medium, .large])
    func allOff(size: PanelSize) {
        var widget = Widget(size)
        let before = ids(widget, 0)
        #expect(widget.tap(0, 1) == Self.id(8))
        widget.on = []
        widget.reload(1.5)
        #expect(widget.shown(2).header.pill == nil)
        #expect(ids(widget, 2) == before)
        #expect(widget.tap(0, 2.6) == Self.id(8))
    }

    @Test("A light disappears: the same spot sends nothing while another light is there, the others work")
    func lightDisappears() {
        // The tapped one itself, and one before it.
        for (gone, now) in [(3, 4), (12, 4)] {
            var widget = Widget(.medium)
            #expect(widget.tap(4, 1) == Self.id(3))
            widget.missing = [gone]
            widget.on.insert(3)
            widget.reload(1.5)
            #expect(widget.shown(2).tiles[4].id == Self.id(now))
            #expect(widget.tap(4, 2) == nil)
            #expect(widget.refusal == .otherLight)
            #expect(widget.tap(4, 3) == nil)
            #expect(widget.tap(1, 4) != nil)
        }
    }

    @Test("The only light of page 2 disappears: its tile on page 1 is another light and sends nothing, until a page key",
          arguments: [(size: PanelSize.medium, count: 7), (size: .large, count: 11)])
    func lastPageDisappears(house: (size: PanelSize, count: Int)) {
        var widget = Widget(house.size)
        widget.count = house.count
        widget.reload(0)
        widget.turn(to: 1, 1)
        #expect(widget.shown(1).tiles.count == 1)
        let tapped = widget.tap(0, 2)
        #expect(tapped == Self.id(house.count))
        widget.missing = [house.count]
        widget.reload(2.5)
        #expect(widget.shown(3).page == 0)
        #expect(widget.tap(0, 3) == nil)
        #expect(widget.tap(1, 4) != nil)
    }

    @Test("After 30 seconds a spot whose light disappeared takes a tap again")
    func theSpotWorksAgain() {
        var widget = Widget(.medium)
        #expect(widget.tap(4, 1) == Self.id(3))
        widget.missing = [3]
        widget.reload(1.5)
        #expect(widget.tap(4, 30.9) == nil)
        #expect(widget.tap(4, 31.1) == Self.id(4))
    }

    @Test("A light that comes back takes its old place; new ones go last and stay in the order they came")
    func returningAndNewLights() {
        var widget = Widget(.large)
        #expect(widget.tap(4, 1) == Self.id(3))
        widget.missing = [2]
        widget.reload(2)
        #expect(widget.shown(2).drawn.order == Self.firstOrder.filter { $0 != Self.id(2) })
        widget.missing = []
        widget.reload(4)
        #expect(widget.shown(4).drawn.order == Self.firstOrder)
        widget.count = 16; widget.missing = [15]
        widget.reload(6)
        widget.missing = []; widget.on.insert(15)
        widget.reload(8)
        #expect(widget.shown(8).drawn.order == Self.firstOrder + [Self.id(16), Self.id(15)])
    }

    @Test("A light hidden in the app goes at once")
    func hiddenLightGoes() {
        var widget = Widget(.medium)
        #expect(widget.tap(4, 1) == Self.id(3))
        widget.hidden = [Self.id(12)]
        widget.reload(2)
        #expect(!widget.shown(2).drawn.order.contains(Self.id(12)))
        #expect(widget.shown(2).total == 13)
    }

    @Test("A failed reading in between keeps the order")
    func failedReading() {
        var widget = Widget(.medium)
        let before = ids(widget, 0)
        #expect(widget.tap(4, 1) == Self.id(3))
        widget.failed = true
        widget.reload(2)
        #expect(ids(widget, 2) == before)
        #expect(widget.tap(4, 3) == nil)   // Unavailable: no key
        widget.failed = false
        widget.answer(3, on: true, 5)
        #expect(ids(widget, 5) == before)
    }

    // MARK: The page (QA-23)

    @Test("A tap on page 2 stays on page 2, though the lit lights changed", arguments: [PanelSize.medium, .large])
    func pageStays(size: PanelSize) throws {
        var widget = Widget(size)
        widget.turn(to: 1, 1)
        let before = ids(widget, 1), tapped = try #require(widget.shown(1).tiles.first?.id)
        let number = try #require(Int(tapped.dropFirst("light.l".count)))
        #expect(widget.tap(0, 2) == tapped)
        widget.answer(number, on: true, 2.5)
        #expect(widget.shown(3).page == 1)
        #expect(ids(widget, 3) == before)
        #expect(widget.tap(0, 3.6) == tapped)
    }

    @Test("Turning the page keeps the order and starts the two minutes again")
    func turningKeepsTheOrder() {
        var widget = Widget(.medium)
        #expect(widget.tap(4, 1) == Self.id(3))
        widget.answer(3, on: true, 1.5)
        widget.turn(to: 1, 100)
        #expect(widget.shown(200).drawn.order == Self.firstOrder)
        #expect(widget.shown(200).page == 1)
        #expect(widget.shown(221).page == 0)
        #expect(widget.shown(221).drawn.order.first == Self.id(3))
    }

    @Test("Turning the page with no tap before it holds nothing: the page resets with the lit lights, as ever")
    func turningAloneHoldsNothing() {
        var widget = Widget(.medium)
        widget.turn(to: 1, 1)
        #expect(widget.stored == LightsPageState(page: 1, onSignature: "light.l12,light.l8"))
        widget.answer(3, on: true, 5)
        #expect(widget.shown(5).page == 0)
        #expect(widget.shown(5).drawn.order.first == Self.id(3))
    }

    // MARK: The end of the two minutes

    @Test("The lights are sorted again after two minutes, by themselves", arguments: [PanelSize.medium, .large])
    func sortedAfterTwoMinutes(size: PanelSize) {
        var widget = Widget(size)
        let before = ids(widget, 0)
        #expect(widget.tap(4, 1) == Self.id(3))
        widget.answer(3, on: true, 1.5)
        #expect(ids(widget, 120.9) == before)
        #expect(widget.shown(120.9).drawn.isHeld)
        #expect(widget.shown(121.1).drawn.order.prefix(3) == [Self.id(3), Self.id(8), Self.id(12)])
        #expect(!widget.shown(121.1).drawn.isHeld)
        widget.reload(130)
        #expect(widget.stored?.hold == nil)
    }

    /// The new order was planned before the second tap, and comes on screen while that tap waits for its answer.
    @Test("Just before the end: taps on the order that came too soon switch no other light, and the held one comes back",
          arguments: [118.0, 120.5])
    func tapJustBeforeTheEnd(second: TimeInterval) {
        for spot in 0..<6 {
            var widget = Widget(.medium)
            #expect(widget.tap(4, 1) == Self.id(3))
            widget.answer(3, on: true, 1.5)
            let before = ids(widget, second)
            #expect(widget.tap(4, second) == Self.id(3))
            // 121 s: sorted anew, as planned.
            #expect(ids(widget, 121.3) != before)
            let sent = widget.tap(spot, 121.3)
            #expect(sent == nil || sent == before[spot], "spot \(spot)")
            if sent == nil {
                widget.reload(121.6)
                #expect(ids(widget, 121.6) == before)
            }
        }
    }

    /// Lights 1 and 2 are on; Light 7 is the first tile of page 2. Sorted anew, the widget is back on page 1.
    @Test("Just before the end on page 2: no tile of the page 1 that came too soon switches another light")
    func tapJustBeforeTheEndOnPageTwo() {
        for tile in 0..<6 {
            var widget = Widget(.medium)
            widget.on = [1, 2]
            widget.reload(0)
            widget.turn(to: 1, 0.5)
            #expect(widget.tap(0, 1) == Self.id(7))
            widget.answer(7, on: true, 1.5)
            let before = ids(widget, 120)
            #expect(widget.tap(0, 120.8) == Self.id(7))
            #expect(widget.shown(121.2).page == 0)
            #expect(widget.tap(tile, 121.2) == nil, "tile \(tile)")
            widget.reload(121.5)
            #expect(ids(widget, 121.5) == before)
        }
    }

    @Test("A tap after a page key works on the tile tapped before it")
    func tapAfterAPageKey() {
        var widget = Widget(.medium)
        #expect(widget.tap(0, 1) == Self.id(8))
        widget.answer(8, on: false, 1.5)
        widget.turn(to: 1, 3)
        #expect(widget.tap(0, 4) == Self.id(5))
    }

    @Test("A tap means the drawing it was made on: a held one drawn late starts the two minutes again")
    func lateDrawing() {
        var widget = Widget(.medium)
        #expect(widget.tap(4, 1) == Self.id(3))
        widget.answer(3, on: true, 1.5)
        let held = widget.shown(100).drawn
        let answer = lightsPageAfterTap(widget.stored, id: Self.id(3), drawn: held, now: Self.at(300))
        guard case .go(let tapped) = answer else { Issue.record("\(answer)"); return }
        #expect(tapped.hold?.order == Self.firstOrder)
        #expect(lightsPageAfterTurn(widget.stored, to: 1, drawn: held, now: Self.at(300)).hold?.order == Self.firstOrder)
    }

    @Test("A clock set back ends the hold")
    func clockSetBack() {
        var widget = Widget(.medium)
        #expect(widget.tap(4, 1) == Self.id(3))
        widget.answer(3, on: true, -60)
        #expect(widget.shown(-60).drawn.order.first == Self.id(3))
    }

    // MARK: What is stored and carried

    @Test func theRecordsSurviveTheirJSON() throws {
        var widget = Widget(.large)
        _ = widget.tap(4, 1)
        let page = try #require(widget.stored)
        #expect(page.hold != nil)
        #expect(try JSONDecoder().decode(LightsPageState.self, from: JSONEncoder().encode(page)) == page)
        let drawn = widget.shown(1).drawn
        #expect(LightsDrawn(encoded: drawn.encoded) == drawn)
        #expect(drawn.size == .large)
        // A tile drawn before the update carries none.
        #expect(LightsDrawn(encoded: "") == nil)
    }

    /// The parts in the widget process that this package can't run.
    @Test("The tap is held or refused before anything is sent, and a drawing never overwrites a newer tap")
    func theWidgetUsesTheRules() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
        let intent = try source("Shared/LightToggleIntent.swift")
        let held = try #require(intent.range(of: "if let refusal = LightsPageStore.refusal(id, on: turnOn, drawn: drawn, now: .now) {"))
        // The tap tests tell the two refusals and a repeat apart by these words.
        let store = try source("Shared/LightsPageStore.swift")
        #expect(intent.contains("\"light tap sends nothing: \\(refusal, privacy: .public)\""))
        #expect(store.contains("case .doubleTap: return \"a double tap\"\n            case .newKey: return \"its key had just appeared\"\n            case .otherLight: return \"another light was there\""))
        let begin = try #require(intent.range(of: "widgetStepPerform(begin:"))
        #expect(held.lowerBound < begin.lowerBound)
        let view = try source("Shared/Panels/LightsPagedPanelView.swift")
        #expect(view.contains("LightToggleIntent(tile.tile.id, on: tile.tile.turnOn, drawn: drawn)"))
        let provider = try source("HearthWidgets/HearthWidgetBundle.swift")
        #expect(provider.contains("LightsPageStore.save(result.page, ifStill: result.stored,"))
        let begun = try #require(provider.range(of: "let readAt = Date.now\n        let snap = await fetch()"))
        let loaded = try #require(provider.range(of: "let result = lightsDrawings(snap,"))
        #expect(begun.upperBound < loaded.lowerBound)
    }
}
