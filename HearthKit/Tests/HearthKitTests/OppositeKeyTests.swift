import Foundation
import Testing
@testable import HearthKit

/// QA-535: a tap on "Turning off…" that lands just as the light answers hits the new key, and the light goes on again. For a
/// second after a result takes the place of a wait that was shown, its key sends nothing.
@Suite("A key that takes a waiting tile's place sends nothing for a second (QA-535)")
struct OppositeKeyTests {
    private static let start = Date(timeIntervalSince1970: 1_797_184_800)
    private static func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    // MARK: Lights

    /// The Lights widget in one size, over what every size shares (`home`).
    private struct Home {
        var on: Set<String> = ["light.a", "light.b"]
        var failed = false
        var pending: [String: LightPending] = [:]
        var sent: [String] = []

        var lights: LightsSnapshot {
            let all = ["light.a", "light.b", "light.c"].map {
                Light(id: $0, name: $0, on: !failed && on.contains($0), percent: nil, since: nil, available: !failed)
            }
            return LightsSnapshot(summary: lightsSummary(all, now: OppositeKeyTests.start), checkedAt: "10:00 AM",
                                  state: failed ? .failed : .ready, error: failed ? "Can't reach Home Assistant" : nil, lights: all)
        }
    }

    private struct Card {
        var size = PanelSize.medium
        var stored: LightsPageState?
        var drawings: [(date: Date, panel: LightsPagedPanel)] = []

        mutating func draw(_ home: inout Home, _ seconds: TimeInterval) {
            let result = lightsDrawings(home.lights, hidden: [], size: size, readAt: OppositeKeyTests.at(seconds),
                                        load: { (stored, home.pending) }, clock: { OppositeKeyTests.at(seconds) })
            stored = result.page
            home.pending = result.remaining
            drawings = result.drawings
        }

        func tile(_ id: String, _ seconds: TimeInterval) -> (tile: PanelTile, panel: LightsPagedPanel)? {
            let panel = (drawings.last { $0.date <= OppositeKeyTests.at(seconds) } ?? drawings[0]).panel
            return panel.tiles.first { $0.id == id }.map { ($0, panel) }
        }

        /// A tap on `id` as `LightToggleIntent` takes it: what it sends goes to `home.sent`.
        mutating func tap(_ id: String, _ home: inout Home, _ seconds: TimeInterval) {
            guard let (tile, panel) = tile(id, seconds), tile.live, !panel.pending.contains(id) else { return }
            let now = OppositeKeyTests.at(seconds), isRepeat = lightTapIsRepeat(home.pending[id], turnOn: tile.turnOn, now: now)
            guard case .go(let page) = lightsPageAfterTap(stored, id: id, isRepeat: isRepeat, drawn: panel.drawn, now: now) else { return }
            stored = page
            guard !isRepeat else { return }
            home.pending[id] = LightPending(turnOn: tile.turnOn, at: now)
            home.sent.append("\(id) \(tile.turnOn ? "on" : "off")")
        }
    }

    /// `light.a` tapped off at 1, drawn "Turning off…" at 1.8, and off by the drawing at 6.
    private func answered(_ size: PanelSize = .medium) -> (card: Card, home: Home) {
        var card = Card(size: size), home = Home()
        card.draw(&home, 0)
        card.tap("light.a", &home, 1)
        card.draw(&home, 1.8)
        #expect(card.tile("light.a", 2)?.tile.reading == "Turning off…")
        home.on.remove("light.a")
        card.draw(&home, 6)
        #expect(card.tile("light.a", 6)?.tile.reading == "Off")
        #expect(home.sent == ["light.a off"])
        return (card, home)
    }

    @Test("A light's opposite key sends nothing for a second, then its tap works", arguments: [PanelSize.medium, .large],
          [(after: 0.1, sends: false), (after: 0.9, sends: false), (after: 1.1, sends: true)])
    func lightAfterItsAnswer(size: PanelSize, tap: (after: TimeInterval, sends: Bool)) {
        var (card, home) = answered(size)
        card.tap("light.a", &home, 6 + tap.after)
        #expect(home.sent == ["light.a off"] + (tap.sends ? ["light.a on"] : []))
    }

    @Test("Another drawing of the same answer doesn't start the second again, nor does a held tap")
    func lightSecondCountsOnce() {
        var (card, home) = answered()
        card.draw(&home, 6.5)
        card.tap("light.a", &home, 6.9)
        card.draw(&home, 6.95)
        #expect(home.sent.count == 1)
        card.tap("light.a", &home, 7.1)
        #expect(home.sent == ["light.a off", "light.a on"])
    }

    @Test("Another light takes a tap at once")
    func otherLightIsNotHeld() {
        var (card, home) = answered()
        card.tap("light.b", &home, 6.1)
        #expect(home.sent == ["light.a off", "light.b off"])
        // That tap keeps the first light's second.
        card.tap("light.a", &home, 6.3)
        #expect(home.sent.count == 2)
        card.draw(&home, 6.4)
        card.tap("light.a", &home, 6.8)
        #expect(home.sent.count == 2)
    }

    @Test("Two lights that answer together are each held, and each works after the second")
    func twoLightsTogether() {
        var card = Card(), home = Home()
        card.draw(&home, 0)
        card.tap("light.a", &home, 1)
        card.tap("light.b", &home, 1.2)
        card.draw(&home, 2)
        home.on = []
        card.draw(&home, 6)
        for id in ["light.a", "light.b"] { card.tap(id, &home, 6.5) }
        #expect(home.sent == ["light.a off", "light.b off"])
        for id in ["light.a", "light.b"] { card.tap(id, &home, 7.1) }
        #expect(home.sent == ["light.a off", "light.b off", "light.a on", "light.b on"])
    }

    @Test("A page key keeps the second")
    func lightAfterAPageKey() throws {
        var (card, home) = answered()
        let drawn = try #require(card.tile("light.a", 6)).panel.drawn
        card.stored = lightsPageAfterTurn(card.stored, to: 0, drawn: drawn, now: Self.at(6.2))
        card.draw(&home, 6.3)
        card.tap("light.a", &home, 6.8)
        #expect(home.sent.count == 1)
    }

    /// Refused: the step cleared the mark and the light is still on. Not answered: its own time ran out.
    @Test("A refused or unanswered light can be tapped again at once", arguments: [true, false])
    func lightRefusedOrUnanswered(refused: Bool) {
        var card = Card(), home = Home()
        card.draw(&home, 0)
        card.tap("light.a", &home, 1)
        card.draw(&home, 1.8)
        let end: TimeInterval = refused ? 3 : 11.1
        if refused {
            home.pending = [:]
            card.draw(&home, end)
        }
        #expect(card.tile("light.a", end)?.tile.reading == (refused ? "On" : "No answer"))
        card.tap("light.a", &home, end + 0.1)
        #expect(home.sent == ["light.a off", "light.a off"])
    }

    /// Only with no drawing from a new reading in between: one made after the wait ran out drops the wait, and a later answer's key
    /// is then not held.
    @Test("A light that answers after “No answer”, with nothing drawn since the wait, is held as well")
    func lightAnswersLate() {
        var card = Card(), home = Home()
        card.draw(&home, 0)
        card.tap("light.a", &home, 1)
        card.draw(&home, 1.8)
        home.on.remove("light.a")
        card.draw(&home, 12)
        card.tap("light.a", &home, 12.5)
        #expect(home.sent == ["light.a off"])
        card.tap("light.a", &home, 13.1)
        #expect(home.sent == ["light.a off", "light.a on"])
    }

    @Test("A light whose wait was never shown is not held: the answer came with the tap's own redraw")
    func lightAnsweredAtOnce() {
        var card = Card(), home = Home()
        card.draw(&home, 0)
        card.tap("light.a", &home, 1)
        home.on.remove("light.a")
        card.draw(&home, 2)
        card.tap("light.a", &home, 2.6)
        #expect(home.sent == ["light.a off", "light.a on"])
    }

    @Test("With no record of the wait, as right after the update, the tap goes")
    func lightWithoutARecord() throws {
        var (card, home) = answered()
        // What the version before stored: a page and an order, nothing else.
        let page = try #require(card.stored)
        card.stored = LightsPageState(page: page.page, onSignature: page.onSignature, hold: page.hold)
        card.tap("light.a", &home, 6.1)
        #expect(home.sent == ["light.a off", "light.a on"])
    }

    @Test("A clock set back never blocks a light")
    func lightClockSetBack() {
        var (card, home) = answered()
        card.tap("light.a", &home, 5.9)
        #expect(home.sent == ["light.a off", "light.a on"])
    }

    @Test("A second widget size counts from its own drawing")
    func lightInTwoSizes() {
        var card = Card(), other = Card(size: .large), home = Home()
        card.draw(&home, 0)
        other.draw(&home, 0)
        card.tap("light.a", &home, 1)
        card.draw(&home, 1.8)
        other.draw(&home, 1.9)
        home.on.remove("light.a")
        card.draw(&home, 6)
        other.draw(&home, 6.8)
        card.tap("light.a", &home, 7.1)
        #expect(home.sent == ["light.a off", "light.a on"])
        home.pending = [:]
        other.tap("light.a", &home, 7.5)
        #expect(home.sent.count == 2)
        other.tap("light.a", &home, 7.9)
        #expect(home.sent.count == 3)
    }

    @Test("What is kept for the second survives its JSON")
    func lightRecordCoding() throws {
        let page = try #require(answered().card.stored)
        #expect(try JSONDecoder().decode(LightsPageState.self, from: JSONEncoder().encode(page)) == page)
        let now = Self.at(6.5), drawn = try #require(answered().card.tile("light.a", 6)).panel.drawn
        let read = try JSONDecoder().decode(LightsPageState.self, from: JSONEncoder().encode(page))
        if case .go = lightsPageAfterTap(read, id: "light.a", drawn: drawn, now: now) { Issue.record("sent within the second") }
    }

    // MARK: Favourites

    private static let favourites = ["switch.gate", "light.lamp", "fan.attic", "input_boolean.guest"]
    private static let medium = "com.rohit.hearth.favourites|1", large = "com.rohit.hearth.favourites|2"

    private final class Memory: CpBrainModeStorage, @unchecked Sendable {
        private let lock = NSLock()
        private var data: Data?
        func read() throws -> Data? { lock.withLock { data } }
        func update(_ body: (Data?) throws -> Data?) throws { try lock.withLock { if let next = try body(data) { data = next } } }
        func remove() throws { lock.withLock { data = nil } }
    }

    /// A tile of the Favourites widget as its provider draws it.
    private func tile(_ store: TileRunStore, _ id: String, on: Bool, in place: String = medium, _ seconds: TimeInterval) -> PanelTile {
        let now = Self.at(seconds)
        return favouritesPanel(FavSnapshot(items: [Fav(id: id, name: "Tile", on: on)], checkedAt: "")
            .drawing(store.runs(of: [id], drawnIn: place, showing: [id: on], at: now), at: now)).tiles[0]
    }

    /// Whether a tap on `tile` may send.
    private func sends(_ store: TileRunStore, _ tile: PanelTile, _ seconds: TimeInterval) throws -> Bool {
        try store.tap(id: tile.id, turnOn: tile.turnOn, shown: tile.tapToken, now: Self.at(seconds)).decision == .start
    }

    /// `id` tapped on at 1, drawn "Turning on…" at 1.2 and ended at 5.
    private func ended(_ id: String, _ ending: TileRun.Ending = .done, places: [String] = [medium], waitShown: Bool = true) throws -> TileRunStore {
        let store = TileRunStore(storage: Memory(), scope: "home")
        let run = try #require(try store.tap(id: id, turnOn: true, shown: "", now: Self.at(1)).run)
        if waitShown {
            for place in places { #expect(tile(store, id, on: false, in: place, 1.2).reading == "Turning on…") }
        }
        try store.finish(run, ending, now: Self.at(5))
        return store
    }

    @Test("A switch's opposite key sends nothing for a second, then its tap works", arguments: favourites,
          [(after: 0.1, sends: false), (after: 0.9, sends: false), (after: 1.1, sends: true)])
    func switchAfterItsAnswer(id: String, tap: (after: TimeInterval, sends: Bool)) throws {
        let store = try ended(id), shown = tile(store, id, on: true, 5.2)
        #expect(shown.reading == "On" && !shown.turnOn && !shown.showsTap)
        #expect(try sends(store, shown, 5.2 + tap.after) == tap.sends)
        // The held tap changed nothing: the same drawing works once the second is over.
        if !tap.sends { #expect(try sends(store, shown, 6.3)) }
    }

    @Test("A tile drawn again within the second keeps its time", arguments: favourites)
    func switchSecondCountsOnce(id: String) throws {
        let store = try ended(id)
        _ = tile(store, id, on: true, 5.2)
        let again = tile(store, id, on: true, 6)
        #expect(try !sends(store, again, 6.1))
        #expect(try sends(store, again, 6.3))
    }

    @Test("Try again and Check again work at once", arguments: [TileRun.Ending.notSent, .unconfirmed])
    func switchThatFailed(ending: TileRun.Ending) throws {
        let store = try ended("switch.gate", ending), shown = tile(store, "switch.gate", on: false, 5.2)
        let decision = try store.tap(id: shown.id, turnOn: shown.turnOn, shown: shown.tapToken, now: Self.at(5.3)).decision
        #expect(decision == (ending == .notSent ? .start : .recheck))
    }

    @Test("A switch not yet as asked for keeps its key's command, so it is not held, and is once it changes")
    func switchChangesLate() throws {
        let store = try ended("switch.gate"), same = tile(store, "switch.gate", on: false, 5.2)
        #expect(same.turnOn)
        #expect(tileTapDecision(shown: same.tapToken, last: store.runs()["switch.gate"], now: Self.at(5.3)) == .start)
        let changed = tile(store, "switch.gate", on: true, 9)
        #expect(try !sends(store, changed, 9.5))
        #expect(try sends(store, changed, 10.1))
    }

    @Test("A switch found as asked for after no answer is held as well, also by Check again")
    func switchSettles() throws {
        for checks in [false, true] {
            let store = try ended("switch.gate", .unconfirmed)
            if checks {
                let unsure = tile(store, "switch.gate", on: false, 5.2)
                #expect(try store.tap(id: unsure.id, turnOn: unsure.turnOn, shown: unsure.tapToken, now: Self.at(7)).decision == .recheck)
            }
            let settled = tile(store, "switch.gate", on: true, 7.2)
            #expect(settled.reading == "On")
            #expect(try !sends(store, settled, 7.6))
            #expect(try sends(store, settled, 8.3))
        }
    }

    @Test("Each widget size counts from its own drawing; one that never showed the wait isn't held")
    func switchInTwoSizes() throws {
        let store = try ended("switch.gate", places: [Self.medium, Self.large])
        let small = tile(store, "switch.gate", on: true, in: Self.medium, 5.2), big = tile(store, "switch.gate", on: true, in: Self.large, 6)
        #expect(try !sends(store, big, 6.3))
        #expect(try sends(store, small, 6.3))
        let one = try ended("switch.gate")
        #expect(try sends(one, tile(one, "switch.gate", on: true, in: Self.large, 5.2), 5.3))
    }

    @Test("With no wait shown the tap goes: an answer that came at once, or a record from before the update")
    func switchWithoutARecord() throws {
        let store = try ended("switch.gate", waitShown: false)
        #expect(try sends(store, tile(store, "switch.gate", on: true, 5.2), 5.3))
    }

    @Test("A clock set back never blocks a switch")
    func switchClockSetBack() throws {
        let store = try ended("switch.gate"), shown = tile(store, "switch.gate", on: true, 5.2)
        #expect(try sends(store, shown, 5.1))
    }

    @Test("Another tile takes a tap at once")
    func otherSwitchIsNotHeld() throws {
        let store = try ended("switch.gate")
        _ = tile(store, "switch.gate", on: true, 5.2)
        #expect(try sends(store, tile(store, "fan.attic", on: true, 5.2), 5.3))
    }

    // MARK: Favourites, an answer before the wait was drawn

    /// `id` tapped on at 1 and ended at 1.2, before any drawing; `on` in the first drawing at 1.3.
    private func endedAtOnce(_ id: String, _ ending: TileRun.Ending = .done, on: Bool = true) throws -> (store: TileRunStore, tile: PanelTile) {
        let store = TileRunStore(storage: Memory(), scope: "home")
        let run = try #require(try store.tap(id: id, turnOn: true, shown: "", now: Self.at(1)).run)
        try store.finish(run, ending, now: Self.at(1.2))
        return (store, tile(store, id, on: on, 1.3))
    }

    @Test("A double tap on a tile that answered at once is one command; 1.5 s after the first tap it works again", arguments: favourites)
    func fastAnswerIsOneCommand(id: String) throws {
        let (store, shown) = try endedAtOnce(id)
        #expect(shown.reading == "On" && !shown.turnOn)
        // The held taps don't start the time again.
        for seconds in [1.4, 1.9, 2.4] { #expect(try !sends(store, shown, seconds), "\(seconds)") }
        #expect(try sends(store, shown, 2.6))
    }

    @Test("Two tiles tapped right after each other both send")
    func twoTilesAtOnce() throws {
        let (store, _) = try endedAtOnce("switch.gate")
        for id in Self.favourites.dropFirst() { #expect(try sends(store, tile(store, id, on: true, 1.3), 1.4), "\(id)") }
    }

    @Test("Try again and Check again work at once after an answer that came at once", arguments: favourites, [TileRun.Ending.notSent, .unconfirmed])
    func failedAtOnce(id: String, ending: TileRun.Ending) throws {
        let (store, shown) = try endedAtOnce(id, ending, on: false)
        let decision = try store.tap(id: id, turnOn: shown.turnOn, shown: shown.tapToken, now: Self.at(1.4)).decision
        #expect(decision == (ending == .notSent ? .start : .recheck))
    }

    @Test("A switch that failed but reads as asked for shows the opposite key: a double tap doesn't switch it back",
          arguments: [TileRun.Ending.notSent, .unconfirmed])
    func failedButAsAskedFor(ending: TileRun.Ending) throws {
        let (store, shown) = try endedAtOnce("switch.gate", ending)
        #expect(shown.reading == "On" && !shown.showsTap)
        #expect(try !sends(store, shown, 1.4))
        #expect(try sends(store, shown, 2.6))
    }

    @Test("A clock set back after the first tap blocks no switch")
    func fastAnswerClockSetBack() throws {
        let (store, shown) = try endedAtOnce("switch.gate")
        #expect(try sends(store, shown, 0.9))
    }

    // MARK: The widget process, which this package can't run

    @Test("The widgets hand the drawing over and say in the log what was held")
    func theWidgetsUseTheRule() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        func source(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
        #expect(try source("Shared/LightsPageStore.swift").contains("case .newKey: return \"its key had just appeared\""))
        #expect(try source("Shared/TileRunRuntime.swift").contains("store.runs(of: ids, drawnIn: family.map { \"\\(kind)|\\($0.rawValue)\" }, showing: on, at: now)"))
        #expect(try source("HearthWidgets/HearthWidgetBundle.swift").contains("kind: TileRunRuntime.favouritesKind, family: family, showing: snap.shownOn, at: now)"))
    }
}
