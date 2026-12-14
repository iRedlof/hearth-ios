import Testing
import Foundation
@testable import HearthKit

/// The memory guard for TestFlight 80. The Lights widget went blank because its layouts offered
/// SwiftUI every shorter cut of every name and every state-line size (`ViewThatFits`): thousands
/// of text views, past the extension's ~30 MB. Text is now fitted in code and each layout draws
/// a fixed handful of texts per item.
@Suite("Widget layouts stay within a text budget")
struct WidgetTextBudgetTests {
    /// The most text views a two-panel body may build across all the layouts it offers.
    private static let budget = 1_000

    @Test("Lights and Favourites with 41 or 112 items", arguments: [41, 112], [PanelSize.medium, .large])
    func tiles(items: Int, size: PanelSize) {
        #expect(panelTileTextCount(items: items, size: size) <= Self.budget)
    }

    @Test("Activity and Batteries with 41 or 112 rows", arguments: [41, 112], [PanelSize.medium, .large])
    func rows(items: Int, size: PanelSize) {
        #expect(panelRowTextCount(items: items, size: size) <= Self.budget)
    }

    @Test("Paged Lights draws one fixed layout", arguments: [PanelSize.medium, .large])
    func pagedTiles(size: PanelSize) {
        #expect(panelPagedTileTextCount(size: size) == (size == .large ? 24 : 16))
        #expect(panelPagedTileTextCount(size: size) <= Self.budget)
    }

    @Test("The count follows the layouts offered: more choices, more texts")
    func countFollowsChoices() {
        #expect(panelTileTextCount(items: 41, size: .large) > panelTileTextCount(items: 41, size: .medium))
        #expect(panelTileTextCount(items: 2, size: .medium) < panelTileTextCount(items: 41, size: .medium))
    }

    /// The pattern itself: no widget view may offer `ViewThatFits` a candidate per cut or per
    /// size again. Widget views live in Shared/ (built into the app and the extension).
    @Test("No widget view fans text out into candidates")
    func noCandidateFanOut() throws {
        let shared = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Shared")
        let files = try #require(FileManager.default.enumerator(at: shared, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        let banned = ["ForEach(candidates", "tightTruncationCandidates(", "ForEach(PanelMetrics.readingScales"]
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for pattern in banned {
                #expect(!source.contains(pattern), "\(file.lastPathComponent) uses \(pattern)")
            }
        }
    }
}
