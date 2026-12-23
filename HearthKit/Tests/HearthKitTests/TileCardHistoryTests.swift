import Foundation
import Testing
@testable import HearthKit

/// #304: what each card drew lately is remembered, so tiles that moved or came back can wait.
@Suite("What a tile card drew before (#304)")
struct TileCardHistoryTests {
    private let t = Date(timeIntervalSince1970: 1_800_000_000), slot = "favourites|medium"
    private static let error = "Can't reach Home Assistant"

    final class Memory: CpBrainModeStorage, @unchecked Sendable {
        var data: Data?
        var fails = false
        init(_ data: Data? = nil) { self.data = data }
        func read() throws -> Data? {
            if fails { throw CocoaError(.fileReadNoPermission) }
            return data
        }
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

    @Test("A change is aimed at for the whole wait, whatever is redrawn meanwhile")
    func aChangeWaits() {
        let store = TileCardHistoryStore(storage: Memory())
        _ = store.draw(panel(Self.error), slot: slot, now: t)
        let gone = t.addingTimeInterval(60), after = store.draw(panel(), slot: slot, now: gone), ends = gone.addingTimeInterval(tileMovedHoldsFor)
        #expect(after.aimedAt(gone).map { after.steps[$0].drawn.notice != nil } == [true])
        #expect(after.redrawDates([], after: gone) == [ends])
        #expect(after.aimedAt(ends.addingTimeInterval(-0.1)).count == 1 && after.aimedAt(ends).isEmpty)
        let soon = gone.addingTimeInterval(1), redrawn = store.draw(panel(), slot: slot, now: soon)
        #expect(redrawn == after && redrawn.redrawDates([], after: soon) == [ends])
        let later = gone.addingTimeInterval(30)
        #expect(store.draw(panel(), slot: slot, now: later).redrawDates([], after: later).isEmpty)
    }

    @Test("Several changes at once each count, and a prompt had the whole body")
    func severalChanges() {
        let store = TileCardHistoryStore(storage: Memory())
        _ = store.draw(panel(), slot: slot, now: t.addingTimeInterval(-60))
        _ = store.draw(panel("Home Assistant signed out: sign in again in Hearth"), slot: slot, now: t)
        _ = store.draw(panel(Self.error), slot: slot, now: t.addingTimeInterval(1))
        let last = t.addingTimeInterval(2), record = store.draw(panel(), slot: slot, now: last)
        #expect(record.aimedAt(last).map { record.steps[$0].drawn.hasKey } == [false, true, false])
        _ = store.draw(panel(state: .choose, items: 0), slot: "other", now: t)
        #expect(store.draw(panel(), slot: "other", now: t).steps.map(\.drawn.wholeBody).suffix(2) == [true, false])
    }

    @Test("Covered steps in a row stay as long as they last; old ones go; the record is bounded")
    func pruning() {
        let calm = TileCardDrawn(panel()), notice = TileCardDrawn(panel(Self.error))
        let key = TileCardDrawn(panel("Home Assistant signed out: sign in again in Hearth"))
        let day = t.addingTimeInterval(86_400)
        let chain = TileCardHistory().drawing(calm, at: t).drawing(notice, at: t.addingTimeInterval(1)).drawing(key, at: t.addingTimeInterval(10)).drawing(calm, at: day)
        #expect(chain.steps.map(\.drawn) == [notice, key, calm], "the message clock stood still from the first of them")
        #expect(chain.drawing(calm, at: day.addingTimeInterval(tileRunEndingShownFor)).steps.map(\.drawn) == [calm])
        let many = (0..<40).reduce(TileCardHistory()) { $0.drawing($1.isMultiple(of: 2) ? notice : key, at: t.addingTimeInterval(Double($1))) }
        #expect(many.steps.count == TileCardHistory.keepAtMost)
        let back = t.addingTimeInterval(-3600), moved = chain.drawing(notice, at: back)
        #expect(moved.steps.allSatisfy { $0.from <= back }, "a clock set back")
        #expect(moved.aimedAt(back.addingTimeInterval(tileMovedHoldsFor)).isEmpty)
    }

    @Test("Each widget and size has its own record; a first or unreadable one makes every tile wait")
    func slotsAndUnreadable() {
        let broken = Memory(Data("no".utf8)), store = TileCardHistoryStore(storage: broken)
        #expect(store.draw(panel(), slot: slot, now: t) == .unknown(drawing: panel(), at: t))
        let later = t.addingTimeInterval(600)
        #expect(store.draw(panel(), slot: slot, now: later).aimedAt(later).isEmpty)
        #expect(store.draw(panel(), slot: "favourites|large", now: later) == .unknown(drawing: panel(), at: later))
        broken.fails = true
        #expect(store.draw(panel(), slot: slot, now: later) == .unknown(drawing: panel(), at: later))
    }

    // MARK: The last good names

    private func config(_ ids: [String]) -> HaConfig {
        HaConfig(baseUrl: "https://ha.example.com", token: "token", entityId: "", scriptIdsJson: "[]",
                 favouriteIdsJson: "[\(ids.map { "\"\($0)\"" }.joined(separator: ","))]")
    }

    @Test("A read name is kept through failures, replaced only by a real one, and forgotten with its tile or account")
    func names() async {
        let memory = Memory(), store = TileNameStore(storage: memory, scope: "home")
        func fetch(_ name: String?, _ ids: [String] = ["switch.plug_7", "switch.plug_8"], in store: TileNameStore? = nil) async -> [String] {
            let snap = await fetchFavouritesSnapshot(config(ids), names: store ?? TileNameStore(storage: memory, scope: "home")) { id in
                guard let name else { throw HaError("Can't reach Home Assistant") }
                return "{\"entity_id\": \"\(id)\", \"state\": \"on\", \"attributes\": {\"friendly_name\": \"\(name)\"}}"
            }
            return snap.items.map(\.name)
        }
        #expect(await fetch(nil) == [scriptShortName("switch.plug_7"), scriptShortName("switch.plug_8")], "never read")
        #expect(store.names().isEmpty, "a name made from an id is not kept")
        #expect(await fetch("Lamp") == ["Lamp", "Lamp"])
        #expect(await fetch(nil) == ["Lamp", "Lamp"])
        #expect(await fetch("") == ["Lamp", "Lamp"], "no name in the answer")
        #expect(await fetch("Desk", ["switch.plug_7"]) == ["Desk"])
        #expect(store.names() == ["switch.plug_7": "Desk"])
        #expect(await fetch(nil, ["switch.plug_7"], in: TileNameStore(storage: memory, scope: "other")) == [scriptShortName("switch.plug_7")])
        memory.fails = true
        #expect(await fetch("Lamp") == ["Lamp", "Lamp"], "a store that fails loses nothing just read")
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
        #expect(tiles.components(separatedBy: "grid(body.plan, waiting: drawing.waiting)").count == 3)
        #expect(tiles.contains("cell($0, plan: plan, waits: waiting.contains($0.tile.id))"))
        let notice = try Self.source("Shared/Panels/BeaconPanelNotice.swift")
        #expect(!notice.contains("Button(") && !notice.contains("Link(") && !notice.contains("onTapGesture"))
        let key = try Self.source("Shared/Panels/BeaconFixKey.swift")
        #expect(key.components(separatedBy: "Button(").count == 2 && key.contains("Button(intent: HaSetupIntent("))
        let opens = try Self.source("Shared/HaSetupIntent.swift")
        for sends in ["callService", "HaClient", "TileRunRuntime", "URLSession"] { #expect(!opens.contains(sends), "\(sends)") }
    }

    @Test("The card keeps the stamp's room where it plans and where it draws, and speaks what is covered")
    func theViewDrawsThePlan() throws {
        let tiles = try Self.source("Shared/Panels/BeaconTilePanelView.swift")
        #expect(tiles.components(separatedBy: "keepsStampRoom: true").count == 3)
        #expect(tiles.contains("covered: drawing.coveredMessages") && tiles.contains(".accessibilityLabel(([notice] + covered).joined")
                && tiles.contains("if step == nil, !covered.isEmpty { Color.clear.accessibilityElement()"))
        let body = try Self.source("Shared/Panels/BeaconPanelBody.swift")
        #expect(body.contains("keepsStampRoom: keepsStampRoom)") && body.contains(".keepingStampRoom(keepsStampRoom)"))
        let header = try Self.source("Shared/Panels/BeaconPanelHeader.swift")
        #expect(header.contains(".frame(height: keepsStampRoom ? measured.height(width: width) : nil, alignment: .top)"))
        #expect(header.contains("widestTime: keepsStampRoom ? panelWidestTime(measure: caption) : nil"))
    }

    @Test("Both widgets keep names and history, draw again when a wait or a message ends, and hold every tile in a snapshot",
          arguments: [("quick", "Quick"), ("favourites", "Favourites")])
    func timelines(_ name: String, _ type: String) throws {
        let bundle = try Self.source("HearthWidgets/HearthWidgetBundle.swift")
        #expect(bundle.contains("TileCardRuntime.draw(\(name)Panel(snap), kind: \"com.rohit.hearth.\(name)\", family: family, now: now)"))
        #expect(bundle.contains("drawn.after(.unknown(drawing: \(name)Panel(drawn), at: now))"))
        #expect(bundle.contains("fetch\(type)Snapshot(HaConfigStore.load(), names: TileCardRuntime.names())"))
        #expect(bundle.components(separatedBy: "+ history.redrawDates(tileRunEndings(runs), after: now)).sorted()").count == 3)
        #expect(bundle.components(separatedBy: "readAt: now).after(history))").count == 3)
        #expect(try Self.source("Hearth/Widgets/CardStylePreview.swift").contains("fetch\(type)Snapshot(config, now: now, names: TileCardRuntime.names())"))
    }
}
