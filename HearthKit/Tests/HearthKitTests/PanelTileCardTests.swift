import CoreGraphics
import Foundation
import Testing
@testable import HearthKit

/// #304: a whole Favourites or Quick actions card, from what Home Assistant answered to each tile's frame, with
/// its header measured the way the card draws it.
struct TileCardRig {
    enum Widget: String, CaseIterable { case favourites, quick }

    let widget: Widget
    let size: PanelSize
    /// The card inside its rail and insets.
    let content: CGSize
    let text: CGFloat
    let names: [String]

    /// 292x141, 321x148, 329x155, 338x158, 364x170 and the large card.
    static let contents: [(size: PanelSize, width: CGFloat, height: CGFloat)] = [
        (.medium, 158, 126), (.medium, 174, 133), (.medium, 181, 140), (.medium, 187, 143), (.medium, 204, 155), (.large, 204, 361)]
    static let texts: [CGFloat] = [1, 1.2, 1.35, 1.6, 2, 3.4]
    static let nameSets: [[String]] = [
        ["Coffee maker", "Bedroom fan", "Corner lamp", "Guest mode"], ["Fan", "Dehumidifier", "Lamp", "Desk"],
        ["Wohnzimmerbeleuchtung", "Fan", "Lamp", "Desk"], ["Fan", "Lamp", "Desk", "Wohnzimmerbeleuchtung"], ["Fan", "Lamp"],
        ["Lamp", "Lamp", "Fan", "TV", "Heater", "Porch light"]]

    static func all(_ widgets: [Widget] = Widget.allCases, texts: [CGFloat] = texts, sets: [[String]] = nameSets) -> [TileCardRig] {
        widgets.flatMap { widget in texts.flatMap { text in contents.flatMap { content in sets.map {
            TileCardRig(widget: widget, size: content.size, content: CGSize(width: content.width, height: content.height), text: text, names: $0)
        } } } }
    }

    var label: String { "\(widget) \(names.joined(separator: "|")) \(Int(content.width))x\(Int(content.height)) at \(text)x" }

    // MARK: What was read

    /// Ids that read nothing like the names, so a name made from one always differs.
    var ids: [String] { names.indices.map { "\(widget == .quick ? "script" : "switch").zigbee_plug_with_a_long_id_\($0)" } }
    var known: [String: String] { Dictionary(uniqueKeysWithValues: zip(ids, names)) }
    var config: HaConfig {
        let json = "[\(ids.map { "\"\($0)\"" }.joined(separator: ","))]"
        return HaConfig(baseUrl: "https://ha.example.com", token: "token", entityId: "", scriptIdsJson: widget == .quick ? json : "[]",
                        favouriteIdsJson: widget == .favourites ? json : "[]")
    }

    func reply(_ index: Int, state: String = "off", name: String? = nil, named: Bool = true, ran: String? = nil) -> Result<String, HaError> {
        let label = named ? "\"friendly_name\": \"\(name ?? names[index])\"" : "\"icon\": \"\""
        let last = ran.map { ", \"last_triggered\": \"\($0)\"" } ?? ""
        return .success("{\"entity_id\": \"\(ids[index])\", \"state\": \"\(state)\", \"attributes\": {\(label)\(last)}}")
    }
    var good: [String: Result<String, HaError>] { Dictionary(uniqueKeysWithValues: ids.indices.map { (ids[$0], reply($0)) }) }

    func panel(_ replies: [String: Result<String, HaError>]? = nil, names: [String: String]? = nil, runs: [String: TileRun] = [:],
               at now: Date = Self.now, history: TileCardHistory? = nil) -> TilePanel {
        let replies = replies ?? good, names = names ?? known
        switch widget {
        case .favourites:
            let snap = mapFavouritesSnapshot(config, replies: replies, names: names, now: now).drawing(runs, at: now)
            return favouritesPanel(history.map(snap.after) ?? snap)
        case .quick:
            let snap = mapQuickSnapshot(config, replies: replies, names: names, now: now).drawing(runs, at: now)
            return quickPanel(history.map(snap.after) ?? snap)
        }
    }
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: How it is drawn

    /// Digits of unlike widths, as in a real font.
    static func caption(_ line: String, _ text: CGFloat) -> CGFloat {
        line.reduce(0) { $0 + ($1 == "1" ? 3.5 : $1 == "8" ? 6.5 : 5.5) } * text
    }

    func header(_ panel: TilePanel, title: String? = nil) -> PanelHeaderMeasure {
        let steps: [CGFloat] = [1, 0.9, 0.8], text = text
        return PanelHeaderMeasure(
            title: title ?? (widget == .quick ? "Quick actions" : "Favourites"), time: panelCheckedTime(panel.checked ?? ""),
            widestTime: panelWidestTime { Self.caption($0, text) }, word: "Checked", hasStamp: true, reload: 26, gap: 6,
            stampSpacing: 6, stampHeight: 2 * 13 * text - 1, trailing: 0, steps: 3, captionWidth: { Self.caption($0, text) },
            titleWidth: { CGFloat($0.count) * 8 * text * steps[$1] }, titleLineHeight: { 19 * text * steps[$0] })
    }

    func bodyTop(_ panel: TilePanel) -> CGFloat { header(panel).height(width: content.width) + 5 }

    func card(_ panel: TilePanel, measuring: @escaping () -> Void = {}) -> PanelTileCard {
        let text = text, width = content.width, geometry = PanelTilePlanTests.geometry
        let counted = panelCountedTitle(widget == .quick ? "Quick actions" : "Favourites", total: panel.tiles.count)
        return PanelTileCard(
            panel: panel, size: size, body: CGSize(width: width, height: content.height - bodyTop(panel)), geometry: geometry,
            measure: PanelTilePlacesTests.measure(text), readingScales: PanelTilePlanTests.scales, sectionGap: 5,
            countShown: header(panel).canCount(as: counted, width: width),
            footerHeight: { notice, step, key in
                measuring()
                guard let step, let notice else { return key ? 34 : 0 }
                let form = PanelNoticeStep.all[step]
                guard let lines = panelWholeWordLines(panelNoticeText(notice, form.form), width: width - 14 * text, lines: form.lines,
                                                      measure: { Self.caption($0, text) * form.scale }) else { return nil }
                return CGFloat(lines.count) * 13 * text * form.scale + (key ? 38 : 0)
            },
            hyphens: PanelTilePlanTests.hyphens)
    }

    /// Each drawn tile's frame in the card.
    func frames(_ panel: TilePanel, _ drawing: PanelTileCard.Drawing) -> [String: CGRect] {
        drawing.body.plan.frames(PanelTilePlanTests.geometry.gap, width: content.width).mapValues { $0.offsetBy(dx: 0, dy: bodyTop(panel)) }
    }
    func frames(_ panel: TilePanel) -> [String: CGRect] { frames(panel, card(panel).drawing()) }

    static func same(_ a: CGRect?, _ b: CGRect?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return [a.minX - b.minX, a.minY - b.minY, a.width - b.width, a.height - b.height].allSatisfy { abs($0) < 0.01 }
    }
}

@Suite("Only the order and the last good names place a tile (#304)", .takesTurns)
struct PanelTileCardTests {
    typealias Rig = TileCardRig
    private static let t = Rig.now
    private static let unreachable = HaError("Can't reach Home Assistant")
    private static let signedOut = HaError("Home Assistant signed out: sign in again in Hearth")
    private static let gone = HaError("Entity not found")

    /// A clock time that day, in the phone's own zone as the card shows it.
    private static func at(_ hour: Int, _ minute: Int) throws -> Date {
        try #require(Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: t))
    }

    /// How a tap on `id` can stand at `now`.
    private static func runs(_ id: String, _ now: Date) -> [TileRun] {
        let ago = now.addingTimeInterval(-1)
        return [TileRun(id: id, opID: "a", turnOn: true, startedAt: ago),
                TileRun(id: id, opID: "b", turnOn: false, startedAt: ago, sentAt: ago),
                TileRun(id: id, opID: "c", turnOn: true, startedAt: ago, ending: .notSent, endedAt: ago),
                TileRun(id: id, opID: "d", turnOn: true, startedAt: ago, sentAt: ago, ending: .unconfirmed, endedAt: ago),
                TileRun(id: id, opID: "e", turnOn: true, startedAt: ago, sentAt: ago, ending: .done, endedAt: ago)]
    }

    /// Everything a card is drawn from but the order and the last good names, one or more at a time.
    private static func inputs(_ rig: Rig) throws -> [(what: String, panel: TilePanel)] {
        let ids = rig.ids, last = ids.count - 1
        let times = try [at(9, 59), at(10, 0), at(12, 58), at(20, 8), at(11, 11), at(0, 0)]
        func replacing(_ changed: [Int: Result<String, HaError>]) -> [String: Result<String, HaError>] {
            rig.good.merging(changed.map { (ids[$0.key], $0.value) }) { _, new in new }
        }
        var inputs: [(String, TilePanel)] = times.map { ("read at \(widgetClock($0))", rig.panel(at: $0)) }
        for index in [0, last] {
            for state in ["on", "unavailable", "unknown"] { inputs.append(("\(state) on \(index)", rig.panel(replacing([index: rig.reply(index, state: state)])))) }
            inputs.append(("ran before on \(index)", rig.panel(replacing([index: rig.reply(index, ran: "2027-01-14T07:58:00+00:00")]))))
            inputs.append(("no friendly name on \(index)", rig.panel(replacing([index: rig.reply(index, named: false)]))))
            for error in [unreachable, signedOut, gone] {
                inputs.append(("\(error.message) on \(index)", rig.panel(replacing([index: .failure(error)]))))
            }
            inputs.append(("no reply on \(index)", rig.panel(rig.good.filter { $0.key != ids[index] })))
            for run in runs(ids[index], t) {
                inputs.append(("run \(run.opID) on \(index)", rig.panel(runs: [ids[index]: run])))
            }
            inputs.append(("not sent on \(index), the other end failed, 12:58",
                           rig.panel(replacing([last - index: .failure(unreachable)]), runs: [ids[index]: runs(ids[index], times[2])[2]], at: times[2])))
        }
        for error in [unreachable, signedOut, gone] {
            inputs.append(("all failed: \(error.message)", rig.panel(Dictionary(uniqueKeysWithValues: ids.map { ($0, .failure(error)) }))))
            inputs.append(("two failed: \(error.message)", rig.panel(replacing([0: .failure(error), last: .failure(error)]), at: times[2])))
        }
        inputs.append(("every tile tapped", rig.panel(runs: Dictionary(uniqueKeysWithValues: ids.map { ($0, runs($0, t)[2]) }))))
        return inputs
    }

    @Test("Any reading, failure, time, notice, key or message: every tile's frame stays", arguments: Rig.Widget.allCases, Rig.texts)
    func everyInput(_ widget: Rig.Widget, _ text: CGFloat) async throws {
        for rig in Rig.all([widget], texts: [text]) {
            let calm = rig.panel(), before = rig.frames(calm)
            for (what, panel) in try Self.inputs(rig) {
                await Task.yield()
                // Signed out altogether: "Sign in" has the whole body, and no tile is drawn.
                if panel.prompt != nil { #expect(what.contains(Self.signedOut.message), "\(what)"); continue }
                let after = rig.frames(panel), covered = panel.notice != nil || panel.fix != nil
                #expect(panel.tiles.map(\.name) == calm.tiles.map(\.name), "\(what): \(rig.label)")
                if !covered { #expect(after.count == before.count, "\(what): \(rig.label)") }
                for (id, frame) in after {
                    guard let place = before[id] else { Issue.record("\(what): \(id) is new: \(rig.label)"); continue }
                    // A notice may lower the row it reaches; it moves none.
                    let kept = covered ? CGRect(x: place.minX, y: place.minY, width: place.width, height: min(place.height, frame.height)) : place
                    #expect(Rig.same(kept, frame), "\(what): \(id) \(place) to \(frame): \(rig.label)")
                }
            }
        }
    }

    /// The review's first case: the long name's own read fails, and the name made from its id is another one.
    @Test("A failed read keeps the last good name and every place")
    func aFailedReadKeepsTheName() async {
        for rig in Rig.all() {
            await Task.yield()
            let panel = rig.panel(rig.good.merging([rig.ids[0]: .failure(Self.unreachable)]) { _, new in new })
            #expect(panel.tiles.map(\.name) == rig.names, "\(rig.label)")
            let before = rig.frames(rig.panel())
            #expect(rig.frames(panel).allSatisfy { id, frame in before[id].map { $0.minX == frame.minX && $0.minY == frame.minY && $0.width == frame.width } ?? false },
                    "\(rig.label)")
        }
    }

    /// The review's second case: the stamp's width and its absence changed the header's height at 1.35x and above.
    @Test("The header is as high at 9:59 as at 12:58, and with no time at all")
    func theStampKeepsItsRoom() async throws {
        for rig in Rig.all() {
            await Task.yield()
            let failed = rig.panel(rig.good.mapValues { _ in .failure(Self.unreachable) })
            #expect(rig.header(failed).fit(width: rig.content.width).showsStamp == false, "no time to show")
            let tops = try [Self.at(9, 59), Self.at(10, 0), Self.at(12, 58)].map { rig.bodyTop(rig.panel(at: $0)) } + [rig.bodyTop(failed)]
            #expect(Set(tops).count == 1, "\(tops): \(rig.label)")
        }
    }

    // MARK: Tiles that moved, came back or went away

    /// `panel` drawn as `steps` followed each other, at `date`.
    private func drawing(_ rig: Rig, _ steps: [(panel: TilePanel, at: Date)], runs: [String: TileRun] = [:], at date: Date)
        -> (panel: TilePanel, drawing: PanelTileCard.Drawing) {
        let history = steps.reduce(TileCardHistory()) { $0.drawing(TileCardDrawn($1.panel), at: $1.at) }
        let last = rig.panel(runs: runs, at: date, history: history)
        return (last, rig.card(last).drawing())
    }

    private func failing(_ rig: Rig, _ error: HaError = Self.unreachable) -> TilePanel {
        rig.panel(rig.good.merging([rig.ids[0]: .failure(error)]) { _, new in new })
    }

    @Test("Exactly the tiles a notice or its key reached wait when it goes, for 3 s")
    func uncoveredTilesWait() async {
        #expect(tileMovedHoldsFor == 3)
        var some = 0, kept = 0
        for rig in Rig.all() {
            await Task.yield()
            for error in [Self.unreachable, Self.signedOut] {
                await Task.yield()
                let covered = failing(rig, error), under = rig.frames(covered), t = Self.t
                let (panel, now) = drawing(rig, [(covered, t.addingTimeInterval(-60)), (rig.panel(), t)], at: t)
                let reached = Set(rig.frames(panel, now).filter { id, frame in under[id].map { $0.maxY < frame.maxY - 0.01 } ?? true }.keys)
                #expect(now.waiting == reached, "\(error.message): \(rig.label)")
                some += reached.count
                kept += now.body.plan.tiles.count - reached.count
                let steps = [(covered, t.addingTimeInterval(-60)), (rig.panel(), t)]
                #expect(drawing(rig, steps, at: t.addingTimeInterval(2.9)).drawing.waiting == reached)
                #expect(drawing(rig, steps, at: t.addingTimeInterval(3)).drawing.waiting.isEmpty)
            }
        }
        #expect(some > 0 && kept > 0)
    }

    @Test("A real new name: every tile that moved waits 3 s, and one that stayed keeps its tap")
    func movedTilesWait() async {
        var moved = 0, stayed = 0
        for rig in Rig.all() {
            await Task.yield()
            let old = rig.known.merging([rig.ids[0]: "Dehumidifier"]) { _, new in new }
            var replies = rig.good
            replies[rig.ids[0]] = rig.reply(0, name: "Dehumidifier")
            let before = rig.panel(replies, names: old), t = Self.t
            let (panel, now) = drawing(rig, [(before, t.addingTimeInterval(-60)), (rig.panel(), t)], at: t)
            let was = rig.frames(before), frames = rig.frames(panel, now)
            for (id, frame) in frames {
                let inside = was[id].map { PanelTilePlacesTests.holds($0, frame) } ?? false
                #expect(now.waiting.contains(id) == !inside, "\(id): \(rig.label)")
                if inside { stayed += 1 } else { moved += 1 }
            }
        }
        #expect(moved > 0 && stayed > 0)
    }

    @Test("A blank tap or a shared read draws the kept timeline: moved tiles still wait their 3 s, and nothing is recorded (QA-94)")
    func movedTilesWaitInAKeptTimeline() throws {
        struct Entry { let date: Date, waiting: Set<String> }
        let rig = try #require(Rig.all([.favourites], texts: [1], sets: [Rig.nameSets[0]]).first), t = Self.t, slot = "\(rig.widget)|systemMedium"
        let memory = TileCardHistoryTests.Memory(), store = TileCardHistoryStore(storage: memory), kept = WidgetKeptTimelines()
        _ = store.draw(failing(rig), slot: slot, now: t.addingTimeInterval(-60)) { true }
        #expect(kept.admit(slot, now: t, stamp: "read", as: Entry.self) { _ in } == .read)
        let history = store.draw(rig.panel(), slot: slot, now: t) { true }, recorded = memory.data
        let entries = ([t] + history.redrawDates([], after: t)).map { Entry(date: $0, waiting: rig.card(rig.panel(at: $0, history: history)).drawing().waiting) }
        _ = kept.finish(entries, nextReload: t.addingTimeInterval(900), for: slot, at: t, stamp: "read")
        // Asked 2 s later: after a blank tap, or by WidgetKit's own duplicate.
        #expect(kept.admit(slot, now: t.addingTimeInterval(2), stamp: "read", as: Entry.self) { _ in } == .recent)
        let handed = try #require(kept.kept(slot, unchangedAt: "read", as: Entry.self)).entries
        func waiting(_ after: TimeInterval) -> Set<String>? { handed.last { $0.date <= t.addingTimeInterval(after) }?.waiting }
        #expect(waiting(0)?.isEmpty == false && waiting(2.9) == waiting(0))
        #expect(waiting(3) == [])
        #expect(memory.data == recorded)
    }

    @Test("With nothing known of what was drawn, every tile waits")
    func unknownWaits() async {
        for rig in Rig.all(texts: [1, 2]) {
            await Task.yield()
            let panel = rig.panel(history: .unknown(drawing: rig.panel(), at: Self.t)), now = rig.card(panel).drawing()
            #expect(now.waiting == Set(now.body.plan.tiles.map(\.tile.id)), "\(rig.label)")
        }
    }

    // MARK: A covered tile's message

    /// A failed tap on `id`, ended at `ended`.
    private func failedRun(_ id: String, _ ended: Date) -> TileRun {
        TileRun(id: id, opID: "op", turnOn: true, startedAt: ended.addingTimeInterval(-1), ending: .notSent, endedAt: ended)
    }

    /// Each card with a tile its notice covers, and that tile.
    private func covered() async -> [(rig: Rig, id: String)] {
        var cards: [(rig: Rig, id: String)] = []
        for rig in Rig.all() {
            await Task.yield()
            let under = rig.frames(failing(rig)), all = rig.frames(rig.panel())
            if let id = rig.ids.dropFirst().first(where: { all[$0] != nil && under[$0] == nil }) { cards.append((rig, id)) }
        }
        return cards
    }

    @Test("A covered message is spoken with the notice, and has all its time once the notice goes")
    func coveredMessageIsKept() async {
        let cards = await covered(), t = Self.t, shown = tileRunEndingShownFor
        #expect(!cards.isEmpty)
        for (rig, id) in cards {
            await Task.yield()
            // Covered from `t`, a minute after the tap failed; the notice goes an hour later.
            let run = failedRun(id, t.addingTimeInterval(-60)), gone = t.addingTimeInterval(3600), under = failing(rig)
            let steps = [(rig.panel(), t.addingTimeInterval(-600)), (under, t), (rig.panel(), gone)]
            func says(_ date: Date) -> Bool {
                drawing(rig, steps, runs: [id: run], at: date).drawing.body.plan.tiles.contains { $0.tile.id == id && $0.tile.showsTap }
            }
            #expect(says(gone) && says(gone.addingTimeInterval(shown - 61)), "\(rig.label)")
            #expect(!says(gone.addingTimeInterval(shown - 60)), "only the time it had left: \(rig.label)")
            let history = steps.reduce(TileCardHistory()) { $0.drawing(TileCardDrawn($1.0), at: $1.1) }
            #expect(history.redrawDates([run.ended], after: gone).contains(gone.addingTimeInterval(shown - 60)), "drawn again when it passes")

            // While covered, however long: spoken in the words the tile itself would say.
            let hidden = steps.prefix(2).reduce(TileCardHistory()) { $0.drawing(TileCardDrawn($1.0), at: $1.1) }
            let replies = rig.good.merging([rig.ids[0]: .failure(Self.unreachable)]) { _, new in new }
            for date in [t, t.addingTimeInterval(3000)] {
                let spoken = rig.card(rig.panel(replies, runs: [id: run], at: date, history: hidden)).drawing().coveredMessages
                #expect(spoken.count == 1 && spoken[0].contains(rig.known[id] ?? "?"), "\(spoken): \(rig.label)")
                #expect(spoken.first?.contains(rig.widget == .quick ? "Didn't run · Try again" : "Not sent · Try again") == true)
            }
        }
    }

    @Test("Covered twice, a message has only its time in sight counted (QA-279)")
    func coveredTwice() async {
        for (rig, id) in await covered() {
            await Task.yield()
            let t = Self.t, run = failedRun(id, t), under = failing(rig), shown = tileRunEndingShownFor
            func at(_ seconds: TimeInterval) -> Date { t.addingTimeInterval(seconds) }
            // In sight for 10 s, then 5 s, then from 700 s on.
            let steps = [(rig.panel(), at(-60)), (under, at(10)), (rig.panel(), at(400)), (under, at(405)), (rig.panel(), at(700))]
            func says(_ date: Date) -> Bool {
                drawing(rig, steps, runs: [id: run], at: date).drawing.body.plan.tiles.contains { $0.tile.id == id && $0.tile.showsTap }
            }
            #expect(says(at(700)) && says(at(700 + shown - 16)) && !says(at(700 + shown - 15)), "\(rig.label)")
            let history = steps.reduce(TileCardHistory()) { $0.drawing(TileCardDrawn($1.0), at: $1.1) }
            #expect(history.redrawDates([run.ended], after: at(700)).contains(at(700 + shown - 15)), "drawn again when it passes")
        }
    }

    @Test("A failed tap long past costs no planning, however often a notice came and went (QA-280)")
    func anOldFailurePlansNothing() async {
        for rig in Rig.all(texts: [2]) {
            await Task.yield()
            let t = Self.t, under = failing(rig), id = rig.ids[0]
            let steps = (0..<8).map { ($0.isMultiple(of: 2) ? under : rig.panel(), t.addingTimeInterval(Double($0) * 30)) }
            let history = steps.reduce(TileCardHistory()) { $0.drawing(TileCardDrawn($1.0), at: $1.1) }
            #expect(history.steps.count == 8)
            /// How often a drawing measures what stands under the tiles: once per body, more for a covered one.
            func planned(_ runs: [String: TileRun]) -> Int {
                var count = 0
                let panel = rig.panel(runs: runs, at: t.addingTimeInterval(300), history: history)
                _ = rig.card(panel) { count += 1 }.drawing()
                return count
            }
            #expect(planned([id: failedRun(id, t.addingTimeInterval(-3600))]) == planned([:]), "\(rig.label)")
        }
    }

    @Test("A message that had passed before the notice came stays gone, and a newer reading or tap settles a kept one")
    func settledMessagesGo() async {
        for (rig, id) in await covered() {
            await Task.yield()
            let t = Self.t, gone = t.addingTimeInterval(3600), steps = [(failing(rig), t), (rig.panel(), gone)]
            func tile(_ replies: [String: Result<String, HaError>]? = nil, _ run: TileRun) -> PanelTile? {
                let history = steps.reduce(TileCardHistory()) { $0.drawing(TileCardDrawn($1.0), at: $1.1) }
                return rig.card(rig.panel(replies, runs: [id: run], at: gone, history: history)).drawing().body.plan.tiles.first { $0.tile.id == id }?.tile
            }
            #expect(tile(nil, failedRun(id, t.addingTimeInterval(-tileRunEndingShownFor)))?.showsTap == false, "\(rig.label)")
            #expect(tile(nil, failedRun(id, t))?.showsTap == true, "\(rig.label)")
            let done = TileRun(id: id, opID: "new", turnOn: true, startedAt: gone.addingTimeInterval(-60), ending: .done, endedAt: gone.addingTimeInterval(-59))
            #expect(tile(nil, done)?.showsTap == false, "\(rig.label)")
            guard rig.widget == .favourites, let index = rig.ids.firstIndex(of: id) else { continue }
            #expect(tile(rig.good.merging([id: rig.reply(index, state: "on")]) { _, new in new }, failedRun(id, t))?.showsTap == false, "on, as asked")
        }
    }

    @Test("A message on a tile that stays in sight passes at its own time")
    func aVisibleMessagePasses() async {
        for rig in Rig.all(texts: [1]) {
            await Task.yield()
            let under = rig.frames(failing(rig)), t = Self.t
            guard let id = rig.ids.dropFirst().first(where: { under[$0] != nil }) else { continue }
            let run = failedRun(id, t.addingTimeInterval(-60)), gone = t.addingTimeInterval(3600)
            let now = drawing(rig, [(failing(rig), t), (rig.panel(), gone)], runs: [id: run], at: gone).drawing
            #expect(now.body.plan.tiles.first { $0.tile.id == id }?.tile.showsTap == false, "\(rig.label)")
        }
    }

    @Test("The key of a message shown after its cover works once", arguments: ["switch.a", "script.a"])
    func keptKeyWorksOnce(_ id: String) throws {
        let late = Self.t.addingTimeInterval(3600), missed = failedRun(id, Self.t)
        #expect(tileTapDecision(shown: "op|notSent", last: missed, now: late) == .start)
        #expect(tileTapDecision(shown: "op|notSent", last: TileRun(id: id, opID: "next", turnOn: true, startedAt: late), now: late) == .used)
        let unanswered = TileRun(id: id, opID: "op", turnOn: true, startedAt: Self.t, sentAt: Self.t, ending: .unconfirmed, endedAt: Self.t)
        #expect(tileTapDecision(shown: "op|unconfirmed", last: unanswered, now: late) == (id == "script.a" ? .start : .recheck))
        #expect(tileTapDecision(shown: "op|running", last: missed, now: late) == .used)
    }
}
