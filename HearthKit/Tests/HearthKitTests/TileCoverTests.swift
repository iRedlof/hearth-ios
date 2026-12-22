import Foundation
import Testing
@testable import HearthKit

/// #304: a finger on its way to a notice, or to the key that stood there, must not run the tile that comes back.
@Suite("Tiles that come back from under a notice take no tap at first (#304)")
struct TileCoverTests {
    private let t = Date(timeIntervalSince1970: 1_800_000_000), slot = "favourites|medium"
    private static let error = "Can't reach Home Assistant"

    private final class Memory: CpBrainModeStorage, @unchecked Sendable {
        var data: Data?
        var fails = false
        init(_ data: Data? = nil) { self.data = data }
        func read() throws -> Data? { data }
        func update(_ body: (Data?) throws -> Data?) throws {
            if fails { throw CocoaError(.fileWriteNoPermission) }
            if let next = try body(data) { data = next }
        }
        func remove() throws { data = nil }
    }

    private func panel(_ error: String? = nil, state: TileSnapshotState = .ready, items: Int = 4) -> TilePanel {
        favouritesPanel(FavSnapshot(items: (0..<items).map { Fav(id: "switch.p\($0)", name: "Plug \($0)", on: false) },
                                    checkedAt: "9:00 AM", state: state, error: error))
    }

    @Test("A notice that goes holds what it covered for the whole wait, then lets it go")
    func noticeGoes() {
        let store = TileCoverStore(storage: Memory())
        #expect(store.draw(panel(Self.error), slot: slot, now: t).holding(at: t).isEmpty, "nothing went yet")
        let gone = t.addingTimeInterval(60), after = store.draw(panel(), slot: slot, now: gone)
        #expect(after.holding(at: gone).map(\.notice) == [Self.error])
        #expect(tileUncoveredHoldsFor >= 1.5 && after.releaseDates(after: gone) == [gone.addingTimeInterval(tileUncoveredHoldsFor)])
        #expect(after.holding(at: gone.addingTimeInterval(tileUncoveredHoldsFor - 0.1)).count == 1)
        #expect(after.holding(at: gone.addingTimeInterval(tileUncoveredHoldsFor)).isEmpty)
        // A redraw meanwhile (another tile's tap) neither ends the wait nor starts it again; a later one has none.
        let soon = gone.addingTimeInterval(1), redrawn = store.draw(panel(), slot: slot, now: soon)
        #expect(redrawn.holding(at: soon).count == 1 && redrawn.releaseDates(after: soon) == after.releaseDates(after: gone))
        let later = gone.addingTimeInterval(30), calm = store.draw(panel(), slot: slot, now: later)
        #expect(calm.holding(at: later).isEmpty && calm.releaseDates(after: later).isEmpty)
    }

    @Test("A notice that comes back and goes again, or gets shorter, holds every cover just gone")
    func severalCovers() {
        let store = TileCoverStore(storage: Memory())
        let signedOut = "Home Assistant signed out: sign in again in Hearth"
        #expect(panel(signedOut).fix == .signIn)
        _ = store.draw(panel(signedOut), slot: slot, now: t)
        _ = store.draw(panel(Self.error), slot: slot, now: t.addingTimeInterval(1))
        let last = t.addingTimeInterval(2), record = store.draw(panel(), slot: slot, now: last)
        #expect(record.holding(at: last).map(\.hasKey) == [true, false])
        #expect(record.holding(at: t.addingTimeInterval(1 + tileUncoveredHoldsFor)).map(\.hasKey) == [false])
    }

    @Test("A prompt's key had the whole body: every tile waits")
    func promptGoes() {
        let store = TileCoverStore(storage: Memory())
        _ = store.draw(panel(state: .choose, items: 0), slot: slot, now: t)
        #expect(store.draw(panel(), slot: slot, now: t).holding(at: t).map(\.wholeBody) == [true])
    }

    @Test("Each widget and size waits for its own notice")
    func slotsApart() {
        let store = TileCoverStore(storage: Memory())
        _ = store.draw(panel(Self.error), slot: slot, now: t)
        _ = store.draw(panel(Self.error), slot: "favourites|large", now: t)
        _ = store.draw(panel(), slot: slot, now: t.addingTimeInterval(1))
        let late = t.addingTimeInterval(100)
        #expect(store.draw(panel(), slot: "favourites|large", now: late).holding(at: late).count == 1)
        #expect(store.draw(panel(), slot: "quick|medium", now: late).holding(at: late).isEmpty)
    }

    @Test("Without a readable record every tile waits, and an unreadable one is replaced")
    func unreadable() {
        let broken = Memory(Data("no".utf8)), store = TileCoverStore(storage: broken)
        #expect(store.draw(panel(), slot: slot, now: t).holding(at: t).map(\.wholeBody) == [true])
        let later = t.addingTimeInterval(60)
        #expect(store.draw(panel(), slot: slot, now: later).holding(at: later).isEmpty)
        broken.fails = true
        #expect(store.draw(panel(), slot: slot, now: later).holding(at: later).map(\.wholeBody) == [true])
    }

    @Test("What is just gone reaches the card on both widgets")
    func reachesThePanel() {
        let cover = TileCover(notice: Self.error, hasKey: false)
        #expect(favouritesPanel(FavSnapshot.sample.uncovering([cover])).uncovering == [cover])
        #expect(quickPanel(QuickSnapshot.sample.uncovering([cover])).uncovering == [cover])
    }

    // MARK: The views and the keys

    private static func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    @Test("Only a live tile that isn't waiting is a key; the notice is none, and its key only opens Hearth")
    func whatTakesATap() throws {
        let tiles = try Self.source("Shared/Panels/BeaconTilePanelView.swift")
        #expect(tiles.components(separatedBy: "Button(").count == 2)
        #expect(tiles.contains("if planned.tile.live, !waits {\n            Button(intent: intent(planned.tile))"))
        #expect(tiles.components(separatedBy: "grid(body.plan, waiting: waiting)").count == 3)
        #expect(tiles.contains("cell($0, plan: plan, waits: waiting.contains($0.tile.id))"))
        let notice = try Self.source("Shared/Panels/BeaconPanelNotice.swift")
        #expect(!notice.contains("Button(") && !notice.contains("Link(") && !notice.contains("onTapGesture"))
        let key = try Self.source("Shared/Panels/BeaconFixKey.swift")
        #expect(key.components(separatedBy: "Button(").count == 2 && key.contains("Button(intent: HaSetupIntent("))
        let opens = try Self.source("Shared/HaSetupIntent.swift")
        for sends in ["callService", "HaClient", "TileRunRuntime", "URLSession"] { #expect(!opens.contains(sends), "\(sends)") }
    }

    @Test("Both timelines draw an entry when the wait ends", arguments: ["quick", "favourites"])
    func timelines(_ name: String) throws {
        let bundle = try Self.source("HearthWidgets/HearthWidgetBundle.swift")
        #expect(bundle.contains("TileCoverRuntime.draw(\(name)Panel(snap), kind: \"com.rohit.hearth.\(name)\", family: family, now: now)"))
        #expect(bundle.components(separatedBy: "+ covers.releaseDates(after: now)).sorted()").count == 3)
        #expect(bundle.components(separatedBy: ".uncovering(covers.holding(at: $0))").count == 3)
    }
}
