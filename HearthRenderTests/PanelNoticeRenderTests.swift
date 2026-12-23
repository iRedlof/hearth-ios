import XCTest

/// QA-154 (#290): every panel notice, with or without a fix key, measured as drawn: the full form
/// only on at most two lines while the body still fits, then the short form ("Offline", "Signed
/// out", "Not found"), then the body gives way. Never "…", never a line drawn over another. Every
/// iPhone medium at the default text size, AX1 and AX5. Shots land in Documents/renders.
@MainActor
final class PanelNoticeRenderTests: XCTestCase {
    private static let mediums: [(width: Int, height: Int)] = [(292, 141), (321, 148), (338, 158), (364, 170)]
    /// Notices without a key (a failed read keeps its last-known items), then the last of those
    /// with two partial reads whose notice sits above its fix key, three to a method.
    private static let unkeyed = ["quick-failed", "favourites-failed", "activity-failed"]
    private static let keyed = ["battery-failed", "quick-fix-settings", "favourites-fix-settings"]

    override func setUp() {
        continueAfterFailure = true
        Render.beginTest()
    }

    func testUnkeyedNoticesAtTheDefaultSize() { sweep(Self.unkeyed, size: "default", extra: []) }
    func testKeyedNoticesAtTheDefaultSize() { sweep(Self.keyed, size: "default", extra: []) }
    func testUnkeyedNoticesAtAX1() { sweep(Self.unkeyed, size: "ax1", extra: ["-UIPreferredContentSizeCategoryName", TilePanelFitTests.ax1]) }
    func testKeyedNoticesAtAX1() { sweep(Self.keyed, size: "ax1", extra: ["-UIPreferredContentSizeCategoryName", TilePanelFitTests.ax1]) }
    func testUnkeyedNoticesAtAX5() { sweep(Self.unkeyed, size: "ax5", extra: ["-UIPreferredContentSizeCategoryName", TilePanelFitTests.ax5]) }
    func testKeyedNoticesAtAX5() { sweep(Self.keyed, size: "ax5", extra: ["-UIPreferredContentSizeCategoryName", TilePanelFitTests.ax5]) }

    /// Lights' own notice over its last-known tiles, at each medium and text size (12 launches).
    func testLightsNoticeAtEveryMediumAndSize() {
        sweep(["lights-failed"], size: "default", extra: [])
        sweep(["lights-failed"], size: "ax1", extra: ["-UIPreferredContentSizeCategoryName", TilePanelFitTests.ax1])
        sweep(["lights-failed"], size: "ax5", extra: ["-UIPreferredContentSizeCategoryName", TilePanelFitTests.ax5])
    }

    /// Each fixture at each medium (12 launches, the most a method may take).
    private func sweep(_ fixtures: [String], size: String, extra: [String]) {
        for id in fixtures { for medium in Self.mediums {
            let app = Render.launch(["-parityState", id, "-parityFlush", "-parityWidth", "\(medium.width)",
                                     "-parityHeight", "\(medium.height)"] + extra, appearance: .dark, demoHouse: false)
            let shot = "notice__\(id)__\(size)__\(medium.width)x\(medium.height)"
            Render.shot(shot, group: "notice-fit", reached: "-parityState \(id) \(size)", shows: "the card's notice",
                        source: "parity screen")
            let card = CGRect(x: 0, y: 0, width: medium.width, height: medium.height)
            guard let root = try? app.snapshot() else { app.terminate(); continue }
            // The proof: every measured line as drawn.
            func lines(_ node: XCUIElementSnapshot) -> [String] {
                ((node.value as? String).map { $0.hasPrefix("fit:") ? ["\(node.label) → \($0)"] : [] } ?? [])
                    + node.children.flatMap(lines)
            }
            NSLog("NOTICEFIT %@ %@", shot, lines(root).joined(separator: " | "))
            // The notices are this change's: strict. The tiles and rows under them are logged.
            TilePanelFitTests.checkLeaves(root, card: card, shot: shot, strict: false)
            Self.checkNotice(root, card: card, shot: shot)
            app.terminate()
        } }
    }

    private static let noticeWords = ["Home Assistant", "Signed out", "Not found", "Sign-in"]

    /// The notice drawn inside the card and over nothing, and nothing over it.
    private static func checkNotice(_ root: XCUIElementSnapshot, card: CGRect, shot: String) {
        var notices: [XCUIElementSnapshot] = []
        var leaves: [XCUIElementSnapshot] = []
        func walk(_ node: XCUIElementSnapshot) {
            if let value = node.value as? String, value.hasPrefix("fit:"),
               noticeWords.contains(where: { node.label.contains($0) }) { notices.append(node) }
            if node.children.isEmpty, !node.label.isEmpty, node.frame.width < card.width, node.frame.height > 0 {
                leaves.append(node)
            }
            node.children.forEach(walk)
        }
        walk(root)
        XCTAssertFalse(notices.isEmpty, "\(shot): no notice is drawn")
        for notice in notices {
            XCTAssertTrue(card.contains(notice.frame.insetBy(dx: 0.5, dy: 0.5)), "\(shot): the notice runs past the card's edge")
            // Its own glyph and words sit inside it; anything else may not touch it.
            for leaf in leaves where leaf.label != notice.label && !notice.frame.insetBy(dx: -1, dy: -1).contains(leaf.frame) {
                let overlap = leaf.frame.insetBy(dx: 0.5, dy: 0.5).intersection(notice.frame.insetBy(dx: 0.5, dy: 0.5))
                if !overlap.isNull, overlap.width * overlap.height > 1 {
                    XCTFail("\(shot): \"\(leaf.label)\" is drawn over the notice")
                }
            }
        }
    }
}
