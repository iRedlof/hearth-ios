import CoreGraphics
import Foundation
import Testing
@testable import HearthKit

private let views: [LightsPlace.View] = [.rooms, .room(primaryRoom), .room(kitchenRoom)]

@Suite("Every tile's words are whole at every text size, also on the smallest widget")
struct LightsTileFitTests {
    /// Every page of every view, live, old, all off and with Home Assistant down.
    @Test("No name is cut, nothing is drawn under 9 pt, all of it is inside its cell and the tiles and page keys inside the card",
          arguments: PlanRig.all.indices)
    func whole(index: Int) throws {
        let rig = PlanRig.all[index]
        for lights in [bigHouse(), bigHouse(allOff: true)] {
            for view in views {
                for (snapshot, seconds) in [(lightsReading(lights), 1.0), (lightsReading(lights), 1_300), (failedReading(lights), 1)] {
                    // The view shows the notice on one line at least.
                    let reserved = 5 + (snapshot.error == nil ? 0 : 4 + rig.headerMeasure.lineHeight(.reading, scale: 0.82))
                    func plan(_ page: Int) -> LightsRoomPlan {
                        rig.plan(snapshot, place: openPlace(view, page: page, at: seconds - 1), at: seconds, reserved: reserved)
                    }
                    let first = plan(0)
                    for page in 0..<first.panel.pageCount {
                        let drawn = page == 0 ? first : plan(page), label: Comment = "\(rig), \(view), page \(page), \(seconds) s, \(snapshot.state)"
                        let body = try #require(drawn.body, label)
                        #expect(!body.tiles.isEmpty && drawn.panel.page == page, label)
                        #expect(body.cell == first.body?.cell && body.columns == first.body?.columns, label)
                        checkWords(rig, drawn, body)
                        checkInside(rig, drawn, body, left: rig.area.height - reserved - rig.metrics.headerHeight, label)
                    }
                }
            }
        }
    }

    private func checkWords(_ rig: PlanRig, _ plan: LightsRoomPlan, _ body: LightsRoomBody) {
        #expect(body.tiles.count == plan.panel.tiles.count)
        for (tile, text) in zip(plan.panel.tiles, body.tiles) {
            let room = body.cell.width - 2 * rig.metrics.tilePadding + 0.01, isRoom = tile.opens != nil
            #expect(text.name.text.filter { !$0.isWhitespace } == tile.name.filter { !$0.isWhitespace } || tile.kind == .offline && text.name.text.isEmpty,
                    "\(tile.name) at \(rig)")
            // Before the phone's text size grows it. A lone cell at the very large ones may go lower, and so may a room's count
            // at any, but as drawn never under the plain text size.
            let isLone = body.cell.width > rig.area.width * 0.8 && rig.type.rawValue >= PlanType.ax3.rawValue
            #expect(text.name.scale * 12 >= 9 || isLone && text.name.scale * rig.type.rawValue >= 1, "\(tile.name) at \(rig)")
            #expect(text.reading.scale * 11 >= 9 || (isLone || isRoom) && text.reading.scale * rig.type.rawValue >= 1, "\(tile.name) at \(rig)")
            #expect(text.height <= body.cell.height + 0.01, "\(tile.name): \(text.reading.text) at \(rig)")
            for line in text.name.text.split(separator: "\n") {
                #expect(rig.measure.width(String(line), .name, scale: text.name.scale) <= room, "\(line) at \(rig)")
            }
            #expect(tile.readings.contains(text.reading.text))
            let isPill = isRoom && text.reading.text.first?.isNumber == true
            let beside = isRoom ? rig.metrics.chevron + (isPill ? 2 * rig.metrics.pillHorizontal * text.reading.scale : 0) : rig.metrics.disk + rig.metrics.diskGap
            #expect(rig.measure.width(text.reading.text, isPill ? .count : .reading, scale: text.reading.scale) <= room - beside,
                    "\(text.reading.text) at \(rig)")
        }
    }

    private func checkInside(_ rig: PlanRig, _ plan: LightsRoomPlan, _ body: LightsRoomBody, left: CGFloat, _ label: Comment) {
        let gap = rig.metrics.gap, rows = CGFloat((body.tiles.count + body.columns - 1) / body.columns), isPaged = plan.panel.pageCount > 1
        #expect(rows * (body.cell.height + gap) - gap <= left + 0.01, label)
        #expect(CGFloat(body.columns) * (body.cell.width + gap) - gap + (isPaged ? rig.metrics.pagerKey + gap : 0) <= rig.area.width + 0.01, label)
        guard isPaged else { return }
        let pager = LightsPagerFit(page: plan.panel.page, pages: plan.panel.pageCount, height: left, metrics: rig.metrics)
        #expect(2 * rig.metrics.pagerKey + pager.dotsHeight <= left + 0.01 && pager.dots.count != 1, label)
    }

    @Test("A long word is broken only in a cell that has the page to itself")
    func longWords() throws {
        let lights = ["Wohnzimmerbeleuchtung", "Gästebadezimmer", "Kinderzimmer", "Flur"].map { roomLight($0, area: $0) }
        for rig in PlanRig.all {
            let plan = rig.plan(lightsReading(lights)), body = try #require(plan.body)
            for (tile, text) in zip(plan.panel.tiles, body.tiles) where text.name.text != tile.name { #expect(plan.panel.tiles.count == 1, "\(tile.name) at \(rig)") }
        }
    }

    @Test("An old reading: \"was 1 on\" and \"was off\" have one size on every room tile of every page", arguments: PlanRig.all.indices)
    func oneSizeWhenOld(index: Int) throws {
        let rig = PlanRig.all[index]
        for lights in [bigHouse(), picturedHouse()] {
            for (snapshot, seconds) in [(lightsReading(lights), 1_300.0), (failedReading(lights), 1)] {
                func plan(_ page: Int) -> LightsRoomPlan { rig.plan(snapshot, place: openPlace(.rooms, page: page, at: seconds - 1), at: seconds) }
                let pages = (0..<plan(0).panel.pageCount).map(plan)
                let texts = try pages.flatMap { try #require($0.body, "\(rig)").tiles }
                #expect(Set(texts.map(\.reading.text)).count > 1, "Both words are shown at \(rig)")
                #expect(Set(texts.map(\.reading.scale)).count == 1, "\(rig), \(snapshot.state)")
            }
        }
    }

    @Test("The offline cell keeps its count where its names don't fit")
    func offlineCount() throws {
        let fit = LightsTileFit(metrics: .test, measured: LightsMeasured(PlanRig().measure))
        let tile = try #require(roomPanel(lightsReading(smallHouse(on: "", offline: "b")), place: openPlace(.room(denRoom))).tiles.last)
        #expect(tile.kind == .offline)
        #expect(fit.names([tile], words: { [$0.readings] }, size: CGSize(width: 100, height: 24))?.map(\.text) == [""])
    }

    @Test("The approved grids: 4 × 2 rooms and 3 × 2 lights at the plain text size, 8 rooms still at xxxLarge, two across at the largest")
    func grids() throws {
        let house = lightsReading(picturedHouse())
        for seconds in [1.0, 1_300] {
            for type in [PlanType.large, .xxxLarge] {
                let plan = PlanRig(type).plan(house, at: seconds)
                #expect(plan.body?.columns == 4 && plan.panel.tiles.count == 8 && plan.panel.pageCount == 1)
            }
            #expect(PlanRig(.ax5).plan(house, at: seconds).body?.columns == 2)
        }
        let kitchen = PlanRig().plan(house, place: openPlace(.room(kitchenRoom)))
        #expect(kitchen.body?.columns == 3 && kitchen.panel.tiles.count == 6 && kitchen.panel.pageCount == 1)
    }

    @Test("No page keys, so no pages, where they don't fit; where only their dots don't, the dots give way")
    func lowPager() {
        let low = CGFloat(149 - 26 - 40), rig = PlanRig()
        #expect(rig.plan(lightsReading(bigHouse()), reserved: low).body == nil)
        #expect(rig.plan(lightsReading(smallHouse(on: "a")), reserved: low).body != nil)
        #expect(rig.plan(lightsReading(bigHouse()), reserved: low - 12).body != nil)
        #expect(LightsPagerFit(page: 0, pages: 3, height: 52, metrics: .test).dots.isEmpty)
        #expect(LightsPagerFit(page: 1, pages: 3, height: 118, metrics: .test).dots == [false, true, false])
    }
}

@Suite("The grid stays while the words change")
struct LightsGridStaysTests {
    private struct Grid: Equatable { let columns: Int, cell: CGSize, pages: Int, ids: [String] }
    private func grid(_ plan: LightsRoomPlan) -> Grid? {
        plan.body.map { Grid(columns: $0.columns, cell: $0.cell, pages: plan.panel.pageCount, ids: plan.panel.tiles.map(\.id)) }
    }

    @Test("Old readings, everything off, lights that wait or stop reporting: the same cells in the same places", arguments: PlanRig.all.indices)
    func states(index: Int) throws {
        let rig = PlanRig.all[index], lights = bigHouse(), waiting = Dictionary(uniqueKeysWithValues: lights.filter(\.on).map {
            ($0.id, LightPending(turnOn: false, at: roomsT0))
        })
        for view in views {
            let first = rig.plan(lightsReading(lights), place: openPlace(view, order: lightRooms(lights, hidden: []).map(\.id))).panel.place
            func held(_ seconds: TimeInterval) -> LightsPlace { openPlace(view, order: first.roomOrder, rows: first.roomRows, at: seconds) }
            let expected = try #require(grid(rig.plan(lightsReading(lights), place: held(0)))), label: Comment = "\(rig) \(view)"
            #expect(grid(rig.plan(lightsReading(lights), place: held(1_300), at: 1_301)) == expected, label)
            #expect(grid(rig.plan(lightsReading(bigHouse(allOff: true)), place: held(0))) == expected, label)
            #expect(grid(rig.plan(lightsReading(lights), pending: waiting, place: held(0))) == expected, label)
            guard case .room = view else { continue }
            let quiet = lights.map { Light(id: $0.id, name: $0.name, on: false, percent: nil, since: nil, available: false, area: $0.area) }
            #expect(grid(rig.plan(lightsReading(quiet), place: held(0))) == expected, label)
        }
    }

    @Test("Offline lights that come back in an open room move nothing", arguments: PlanRig.all.indices)
    func backOnline(index: Int) throws {
        let rig = PlanRig.all[index]
        for count in 1...11 {
            func plan(offline: Set<Int>, rows: [String]) -> LightsRoomPlan {
                let lights = (0..<count).map { roomLight("n\($0)", area: "Painted Theatre", available: !offline.contains($0)) }
                return rig.plan(lightsReading(lights + [roomLight("k", area: "Kitchen")]), place: openPlace(.room(primaryRoom), rows: rows))
            }
            for offline in [Set([0]), [0, 1], [count - 1]] where offline.isSubset(of: Set(0..<count)) {
                let rows = (0..<count).filter { !offline.contains($0) }.map { "light.n\($0)" }
                let before = plan(offline: offline, rows: rows), label: Comment = "\(rig) \(count) \(offline)"
                let ids = before.panel.tiles.filter { $0.kind != .offline }.map(\.id)
                for left in [Set(offline.dropFirst()), []] {
                    let after = plan(offline: left, rows: rows)
                    #expect(before.body != nil && after.body?.cell == before.body?.cell && after.body?.columns == before.body?.columns, label)
                    #expect(Array(after.panel.tiles.map(\.id).prefix(ids.count)) == ids, label)
                }
            }
        }
    }
}
