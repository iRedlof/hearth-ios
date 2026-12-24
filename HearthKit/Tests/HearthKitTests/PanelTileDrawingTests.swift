import CoreGraphics
import Foundation
import Testing
@testable import HearthKit

/// QA-378: one drawing of a tile card is planned once and measures each text once, and is drawn exactly as if every plan
/// measured everything again.
@Suite("Favourites / Quick tiles: one drawing measures each text once (QA-378)", .takesTurns)
struct PanelTileDrawingTests {
    typealias Rig = TileCardRig

    /// Counts by exact bytes: as `String`s, the two forms of "é" would count as one text asked for twice.
    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [[UInt8]: Int] = [:]
        func ask(_ what: String) { lock.withLock { asked[Array(what.utf8), default: 0] += 1 } }
        var times: Int { lock.withLock { asked.values.reduce(0, +) } }
        var repeats: [String] { lock.withLock { asked.filter { $0.value > 1 }.map { String(decoding: $0.key, as: UTF8.self) } } }
    }

    private static func counting(_ base: PanelTileMeasure, _ asked: Asked) -> PanelTileMeasure {
        var measure = PanelTileMeasure(
            name: { asked.ask("name \($0) \($1)"); return base.name($0, $1) },
            nameHeight: { asked.ask("height \($0) \($1)"); return base.nameHeight($0, $1) },
            reading: { asked.ask("line \($0) \($1)"); return base.reading($0, $1) },
            readingHeight: { asked.ask("line height \($0) \($1)"); return base.readingHeight($0, $1) },
            moreLineHeight: base.moreLineHeight)
        measure.action = PanelActionMeasure(glyphWidth: { asked.ask("glyph \($0)"); return 14 },
                                            line: { asked.ask("action \($0) \($1)"); return base.reading($0, $1) })
        return measure
    }

    /// A card with a notice, whose height differs at each of its steps.
    private static func card(_ rig: Rig, _ body: CGSize, _ measure: PanelTileMeasure, _ hyphens: @escaping PanelTileDrawing.Hyphens) -> PanelTileCard {
        let failed = rig.panel(rig.good.merging([rig.ids[0]: .failure(HaError("Can't reach Home Assistant"))]) { _, new in new })
        return PanelTileCard(panel: failed, size: rig.size, body: body, geometry: PanelTilePlanTests.geometry, measure: measure,
                             readingScales: PanelTilePlanTests.scales, sectionGap: 5, countShown: true,
                             footerHeight: { _, step, _ in step.map { 40 - 5 * CGFloat($0) } ?? 0 }, hyphens: hyphens)
    }

    private static func hyphens(_ asked: Asked) -> PanelTileDrawing.Hyphens {
        { asked.ask("hyphens \($0) in \($1)"); return PanelTilePlanTests.hyphens($0, $1) }
    }

    /// `.takesTurns` on a suite reaches its tests: this one holds a turn while it runs.
    @Test func theTraitIsApplied() { #expect(!TakesTurns.held) }

    @Test("Header and tiles of one drawing: one plan, no text measured twice, and the same drawing as without")
    func oneDrawingPlansOnce() async {
        // Two forms of "é" that Swift calls equal, emoji and CJK.
        let unlike = ["Café beleuchtung", "Cafe\u{301} beleuchtung", "🛋️ Living room lamp", "主卧室床头阅读灯"]
        for rig in Rig.all(texts: [1, 2, 3.4], sets: Rig.nameSets + [unlike]) {
            let asked = Asked(), every = Asked(), base = PanelTilePlacesTests.measure(rig.text)
            let tiles = CGSize(width: rig.content.width, height: rig.content.height - 40)
            // The header's size can be rounded otherwise than the tiles'.
            let header = CGSize(width: tiles.width, height: tiles.height - 0.25)
            var plans = 0
            let drawing = PanelTileDrawing(measure: Self.counting(base, asked), hyphens: Self.hyphens(asked)) { plans += 1; return Self.card(rig, $0, $1, $2) }
            for size in [header, tiles, header, tiles] {
                await Task.yield()
                let drawn = drawing(size)
                let plain = Self.card(rig, size, Self.counting(base, every), Self.hyphens(every)).drawing()
                #expect(drawn.body == plain.body && drawn.waiting == plain.waiting && drawn.coveredMessages == plain.coveredMessages, "\(rig.label)")
            }
            #expect(plans == 2, "\(rig.label)")
            #expect(asked.repeats.isEmpty, "\(asked.repeats.prefix(3)): \(rig.label)")
            #expect(asked.times < every.times, "\(asked.times) of \(every.times): \(rig.label)")
        }
    }

    /// The same letters in two forms Swift calls equal, whose syllables end at different indexes.
    private static let texts = ["Café lamp", "Cafe\u{301} lamp", "Fan", "fan", ""]

    @Test("A kept width or height is only used for the same text, in the same font, asked the same way")
    func everythingThatChangesAMeasureCounts() {
        @Sendable func value(_ kind: Int, _ text: String, _ scale: CGFloat, _ step: Int = 0) -> CGFloat {
            text.utf8.reduce(CGFloat(kind * 100_000 + step * 10_000)) { $0 + CGFloat($1) } + scale
        }
        var real = PanelTileMeasure(name: { value(1, $0, $1.scale, $1.step.rawValue) },
                                    nameHeight: { value(2, $0.joined(separator: "|"), $1.scale, $1.step.rawValue) },
                                    reading: { value(3, $0, $1) }, readingHeight: { value(4, $0, $1) }, moreLineHeight: 7)
        real.action = PanelActionMeasure(glyphWidth: { value(5, $0, 0) }, line: { value(6, $0, $1) })
        let kept = real.kept()
        #expect(kept.moreLineHeight == 7)
        for _ in 0..<2 {
            for text in Self.texts {
                #expect(kept.action?.glyphWidth(text) == value(5, text, 0))
                for scale in [1, 0.95, 0.9] as [CGFloat] {
                    #expect(kept.reading(text, scale) == value(3, text, scale))
                    #expect(kept.readingHeight(text, scale) == value(4, text, scale))
                    #expect(kept.action?.line(text, scale) == value(6, text, scale))
                    for step in PanelTileNameStep.allCases {
                        let font = PanelTileNameFont(step, scale: scale)
                        #expect(kept.name(text, font) == real.name(text, font))
                        for lines in [[text], [text, "Lamp"], ["Lamp", text]] { #expect(kept.nameHeight(lines, font) == real.nameHeight(lines, font)) }
                    }
                }
            }
        }
    }

    @Test("Kept syllables are only used for the same word of the same name")
    func syllablesAreKeptByWordAndName() {
        let real: PanelTileDrawing.Hyphens = { word, name in Array(word.indices.dropFirst(name.utf8.count % 3)) }
        let kept = panelKeptHyphens(real)
        for _ in 0..<2 { for name in Self.texts + ["Fans"] { for word in Self.texts { #expect(kept(word, name) == real(word, name), "\(word) in \(name)") } } }
    }

    /// The view can't be built here, so its source is read: one object per drawing, asked by the header and by the tiles.
    @Test func theViewPlansThroughOneDrawing() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let view = try String(contentsOf: root.appendingPathComponent("Shared/Panels/BeaconTilePanelView.swift"), encoding: .utf8)
        #expect(view.components(separatedBy: "PanelTileDrawing(").count == 2 && view.components(separatedBy: "PanelTileCard(").count == 2)
        #expect(view.contains("plan: drawing($0).body.plan)") && view.contains("items(proxy.size, drawing(proxy.size))"))
        #expect(!view.contains(").drawing()"), "a card planned beside the kept one")
    }
}
