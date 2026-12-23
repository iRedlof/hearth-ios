import Foundation
import Testing
@testable import HearthKit

/// QA-177: the keys' touch areas on the Alarm card and the medium Thermostat, at every medium's height,
/// text size and header height: each holds its drawn key, none meets another device's (4 pt stay empty
/// between them), none covers a reading, and all stay on the card.
@Suite("Key touch areas")
struct KeyTouchAreaTests {
    /// Every iPhone medium's height, and header heights from the reload button's to two large title lines.
    static let heights: [Double] = [141, 148, 155, 158, 162, 169, 170]
    static let headers: [Double] = [26, 28.6, 38, 46]
    static let scales: [Double] = [1, 1.12]
    static let cases = heights.flatMap { h in headers.flatMap { head in scales.map { (h, head, $0) } } }
    private static let slack = 0.0001

    private static func available(_ height: Double, _ header: Double) -> Double {
        height - PanelLayout.bodyTopPadding - header - PanelLayout.keyHeight - PanelLayout.bodyBottomPadding
    }

    private struct Span { let drawn: ClosedRange<Double>, area: ClosedRange<Double> }
    private static func span(_ drawn: ClosedRange<Double>, _ growth: KeyTouchGrowth) -> Span {
        Span(drawn: drawn, area: (drawn.lowerBound - growth.top)...(drawn.upperBound + growth.bottom))
    }

    /// The card's keys top to bottom, in points from the header's bottom edge, drawn as the views draw them.
    private static func alarm(available: Double, scale: Double, twoRows: Bool) -> (spans: [Span], touch: AlarmKeyTouch) {
        let rows = twoRows ? alarmDoorRowsLayout(availableHeight: available, textScale: scale) : nil
        let touch = alarmKeyTouch(available: available, rows: rows)
        let arm = span(available...(available + PanelLayout.keyHeight), touch.arm)
        guard let rows, let garage = touch.garage else {
            let half = AlarmSingleDoorKeyMetrics.keyHeight / 2
            return ([span((available / 2 - half)...(available / 2 + half), touch.door), arm], touch)
        }
        let first = (available - rows.contentHeight) / 2 + rows.rowHeight / 2, half = rows.buttonHeight / 2
        let second = first + rows.rowHeight + rows.rowSpacing
        return ([span((first - half)...(first + half), touch.door), span((second - half)...(second + half), garage), arm], touch)
    }

    @Test("Alarm: every area holds its key, 4 pt between two devices are nobody's, and all stay in the body",
          arguments: cases)
    func alarmAreas(height: Double, header: Double, scale: Double) {
        let available = Self.available(height, header)
        for twoRows in [true, false] {
            let (spans, touch) = Self.alarm(available: available, scale: scale, twoRows: twoRows)
            for s in spans {
                #expect(s.area.lowerBound <= s.drawn.lowerBound && s.area.upperBound >= s.drawn.upperBound)
            }
            // 4 pt under the header (its stamp, its title and ↻) are nobody's; never past the card's edge.
            #expect(spans[0].area.lowerBound >= min(KeyTouchArea.safetyGap, spans[0].drawn.lowerBound) - Self.slack)
            #expect(spans.last!.area.upperBound <= available + PanelLayout.keyHeight + PanelLayout.bodyBottomPadding + Self.slack)
            for (a, b) in zip(spans, spans.dropFirst()) where b.drawn.lowerBound - a.drawn.upperBound >= KeyTouchArea.safetyGap {
                #expect(b.area.lowerBound - a.area.upperBound >= KeyTouchArea.safetyGap - Self.slack, "\(height) \(header) two rows \(twoRows)")
            }
            // The status text is on a door key's leading side; on the other only the row's own padding.
            for growth in [touch.door, touch.garage].compactMap({ $0 }) {
                #expect(growth.leading == 0 && growth.trailing <= AlarmDoorRowsMetrics.rowHorizontalPadding)
            }
            #expect(touch.arm.leading == 0 && touch.arm.trailing == 0, "Arm home and Arm away stay side by side as drawn")
        }
    }

    @Test("Alarm: at every real card the drawn keys leave the 4 pt themselves, so the rule always holds",
          arguments: heights, [26, 28.6])
    func drawnKeysLeaveRoom(height: Double, header: Double) {
        for twoRows in [true, false] {
            let spans = Self.alarm(available: Self.available(height, header), scale: 1, twoRows: twoRows).spans
            for (a, b) in zip(spans, spans.dropFirst()) {
                #expect(b.drawn.lowerBound - a.drawn.upperBound >= KeyTouchArea.safetyGap)
            }
        }
    }

    @Test("Alarm: the approved heights", arguments: [
        (170.0, 40.5, 40.5, 42.0), (158, 34.5, 34.5, 42), (141, 26, 26, 42),
    ])
    func alarmTwoRowTable(height: Double, door: Double, garage: Double, arm: Double) {
        let spans = Self.alarm(available: Self.available(height, 26), scale: 1, twoRows: true).spans
        let heights = spans.map { $0.area.upperBound - $0.area.lowerBound }
        #expect(zip(heights, [door, garage, arm]).allSatisfy { abs($0 - $1) < 0.01 }, "\(heights)")
    }

    @Test("Alarm: the single row's key and the arm keys reach 44", arguments: [170.0, 158, 141])
    func alarmOneRowTable(height: Double) {
        let spans = Self.alarm(available: Self.available(height, 26), scale: 1, twoRows: false).spans
        #expect(spans.allSatisfy { abs($0.area.upperBound - $0.area.lowerBound - 44) < 0.01 })
    }

    @Test("Thermostat: − and + hold their keys, never meet the value or the label, and two rows never overlap",
          arguments: cases)
    func setpoints(height: Double, header: Double, scale: Double) {
        let available = Self.available(height, header), size = SetpointRowMetrics.keySize
        for rows in [1, 2] {
            let count = Double(rows)
            let well = min(SetpointRowMetrics.wellHeight, available - 2 * PanelLayout.middlePadding)
            let space = max(0, well - count * size) / (count + 1)
            let top = (available - count * size - (count - 1) * space) / 2
            var spans: [Span] = []
            for index in 0..<rows {
                let touch = setpointKeyTouch(available: available, rows: rows, index: index)
                #expect(touch.minus.top == touch.plus.top && touch.minus.bottom == touch.plus.bottom)
                let y = top + Double(index) * (size + space)
                spans.append(Self.span(y...(y + size), touch.minus))
                for growth in [touch.minus, touch.plus] {
                    #expect(growth.top >= 0 && growth.bottom >= 0 && growth.leading >= 0 && growth.trailing >= 0)
                    #expect(abs(size + growth.leading + growth.trailing - 44) < 0.01)
                }
                // Towards the value: at most the gap before its box. Towards the label: its gap, the spacer's.
                #expect(touch.minus.trailing <= SetpointRowMetrics.spacing && touch.plus.leading <= SetpointRowMetrics.spacing)
                #expect(touch.minus.leading <= 2 * SetpointRowMetrics.spacing + SetpointRowMetrics.labelSpacer)
                #expect(touch.plus.trailing <= 13, "past the body's own side padding")
            }
            if top >= 0 {
                #expect(spans[0].area.lowerBound >= min(KeyTouchArea.safetyGap, top) - Self.slack && spans.last!.area.upperBound <= available + Self.slack)
            }
            for (a, b) in zip(spans, spans.dropFirst()) { #expect(b.area.lowerBound >= a.area.upperBound - Self.slack) }
        }
    }

    @Test("Thermostat: the approved heights; of two rows the upper one gives the 4 pt under the header",
          arguments: [(170.0, [43.5, 44.0]), (158.0, [37.5, 41.5]), (141.0, [31.0, 33.0])] as [(Double, [Double])])
    func setpointTable(height: Double, two: [Double]) {
        let available = Self.available(height, 26)
        for (rows, wanted) in [(1, [44.0]), (2, two)] {
            for (index, want) in wanted.enumerated() {
                let touch = setpointKeyTouch(available: available, rows: rows, index: index)
                #expect(abs(SetpointRowMetrics.keySize + touch.minus.top + touch.minus.bottom - want) < 0.01)
            }
        }
    }

    @Test("Growing is even, then goes where there is room, and never shrinks a key")
    func grow() {
        #expect(KeyTouchArea.grow(20...40, in: 0...100) == (12, 12))
        #expect(KeyTouchArea.grow(10...30, in: 0...100) == (10, 14))
        #expect(KeyTouchArea.grow(10...30, in: 5...100) == (5, 19))
        #expect(KeyTouchArea.grow(10...30, in: 0...33) == (10, 3))
        #expect(KeyTouchArea.grow(10...30, in: 12...28) == (0, 0))
        #expect(KeyTouchArea.grow(0...50, in: -20...90) == (0, 0))
    }

    // MARK: The views draw what is planned here

    private static func source(_ path: String) throws -> String {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    @Test("Every key that sends on the Alarm card and the setpoints is a GrownKey")
    func viewsUseThePlan() throws {
        let alarm = try Self.source("Shared/AlarmBeaconView.swift"), garage = try Self.source("Shared/AlarmGarageRowView.swift")
        let thermostat = try Self.source("Shared/ThermostatBeaconView.swift")
        for intent in ["AlarmControlIntent(", "AlarmGatedIntent(", "LockCheckAgainIntent("] { #expect(!alarm.contains("Button(intent: " + intent)) }
        #expect(garage.contains("GrownKey(intent: DoorCloseIntent(") && !garage.contains(" Button(intent:"))
        #expect(!thermostat.contains(" Button(intent: ClimateSetpointIntent(\"\\(side"))
        for area in ["touch.door", "touch.arm"] { #expect(alarm.contains(".environment(\\.keyTouchGrowth, \(area))")) }
        #expect(alarm.contains(".environment(\\.keyTouchGrowth, touch.garage ?? .none)"))
    }

    /// The tiles of Lights, Quick actions and Favourites keep the area they draw, at every size: the space between two
    /// tiles, and between a tile and the header's ↻ or a fix key, is the catcher's. So no tile further away, no
    /// neighbour of a lock or a door, and no device under "Check again" acts on a tap outside its own tile.
    @Test("Tiles never reach past their drawing, and at least the 4 pt lie between any two", arguments: [PanelSize.medium, .large])
    func tilesKeepTheirDrawing(_ size: PanelSize) throws {
        let metrics = try Self.source("Shared/Panels/PanelMetrics.swift")
        let gap = try #require(metrics.firstMatch(of: /static let gridSpacing: CGFloat = ([0-9.]+)/).flatMap { Double($0.1) })
        #expect(gap * Double(size.growth) >= KeyTouchArea.safetyGap)
        let grid = try Self.source("Shared/Panels/BeaconTilePanelView.swift")
        #expect(grid.contains("PanelTileGeometry(gap: PanelMetrics.gridSpacing * growth,"))
        #expect(grid.components(separatedBy: "spacing: geometry.gap)").count == 3, "rows and columns")
        // Lights spaces its own grid, and its pager, with the slot's gap: the same one.
        let slot = try Self.source("Shared/Panels/LightsSlot.swift"), lights = try Self.source("Shared/Panels/LightsPagedPanelView.swift")
        #expect(slot.contains("    var gap: CGFloat { PanelMetrics.gridSpacing * growth }\n"))
        #expect(lights.contains("VStack(spacing: slot.gap) {") && lights.contains("HStack(spacing: slot.gap) {"), "rows and columns")
        #expect(lights.contains("HStack(alignment: .top, spacing: slot.gap) {"), "a tile and the pager")
        // From a tile to the header's ↻ above it, and to a fix key below it: the section gap.
        #expect(PanelLayout.sectionGap >= KeyTouchArea.safetyGap && PanelLayout.sectionGap * Double(size.growth) >= KeyTouchArea.safetyGap)
        #expect(metrics.contains("static let sectionGap = CGFloat(PanelLayout.sectionGap)"))
        #expect(slot.contains("    var sectionGap: CGFloat { PanelMetrics.sectionGap * growth }\n"))
        #expect(lights.contains("Spacer(minLength: 0).frame(height: slot.sectionGap)\n                if plan?.showsTiles != false {"), "Lights: ↻ to a tile")
        let body = try Self.source("Shared/Panels/BeaconPanelBody.swift"), card = try Self.source("Shared/Panels/BeaconTilePanelView.swift")
        #expect(body.contains("    var itemsGap = PanelMetrics.sectionGap\n") && body.contains("items()\n                    .padding(.top, itemsGap)"))
        #expect(card.contains("BeaconPanelBody(") && !card.contains("itemsGap"), "Quick actions and Favourites: ↻ to a tile")
        #expect(card.contains("grid(body.plan, waiting: drawing.waiting)\n                Spacer(minLength: body.plan.tiles.isEmpty ? 0 : PanelMetrics.sectionGap)\n"), "a tile to a fix key")
        for path in ["Shared/Panels/BeaconTilePanelView.swift", "Shared/Panels/BeaconPanelTile.swift",
                     "Shared/Panels/LightsPagedPanelView.swift", "Shared/Panels/LightsTile.swift"] {
            let source = try Self.source(path)
            for wider in ["GrownKey", "keyTouchGrowth", ".contentShape(", ".padding(-"] { #expect(!source.contains(wider), "\(path): \(wider)") }
        }
    }

    @Test("The area is a control's own, taken back outside it, and no row clips it")
    func areaIsInvisible() throws {
        let key = try Self.source("Shared/GrownKey.swift")
        #expect(key.contains("label().padding(insets(1)).contentShape(Rectangle())"))
        #expect(key.contains(".buttonStyle(.plain)\n        .padding(insets(-1))"))
        let row = try Self.source("Shared/AlarmCompactDoorRow.swift")
        let trailing = try #require(row.range(of: "            trailing()\n        }"))
        let end = try #require(row[trailing.upperBound...].range(of: ".accessibilityLabel(accessibilityText)"))
        let after = row[trailing.upperBound..<end.lowerBound]
        // Only the background and, in it, the travel bar's layer (behind the key, so it takes none of its area) are clipped, each inside
        // its own braces: a clip at the row's own indentation would hold the key.
        #expect(after.components(separatedBy: ".clipShape(").count == 4, "the background's, the bar's and the bar's layer's")
        #expect(!after.contains("\n        .clipShape(") && !after.contains("\n        .clipped("))
        #expect(after.contains("            if let travel {\n                Color.clear.overlay(alignment: .bottom) {") && !after.contains("\n        .overlay"))
    }

    @Test("The title's own touch area ends with the title, so it never meets a key's (F-109b)")
    func titleAreaStaysInTheHeader() throws {
        let header = try Self.source("Shared/Panels/BeaconPanelHeader.swift")
        #expect(header.contains(".padding(.top, PanelMetrics.bodyTopPadding)\n                .frame(maxWidth: .infinity, alignment: .leading)\n                .contentShape(Rectangle())"))
        #expect(!header.contains(".padding(.bottom"))
    }
}
