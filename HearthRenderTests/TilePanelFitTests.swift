import XCTest

/// F-106b (#290 re-review), in-test: a partial read's footer (its notice directly above its fix key)
/// never spills onto or overlaps the key, and the tiles stay above the notice, at every iPhone medium
/// height, at AX1 and AX5, and at the Larger card text. Drawn by the parity screen flush at the
/// top-left (`-parityFlush`), so the card is exactly `(0, 0, width, height)`. Shots land in
/// Documents/renders.
@MainActor
final class TilePanelFitTests: XCTestCase {
    private static let mediums: [(width: Int, height: Int)] = [(292, 141), (338, 158), (364, 170)]
    private static let fixtures: [(id: String, key: String)] = [
        ("quick-fix-settings", "Open Quick actions settings"),
        ("favourites-fix-settings", "Open Favourites settings"),
    ]
    private static let ax1 = "UICTContentSizeCategoryAccessibilityM"
    private static let ax5 = "UICTContentSizeCategoryAccessibilityXXXL"

    override func setUp() {
        continueAfterFailure = true
        Render.beginTest()
    }

    func testFooterFitsAtAX1AndAX5() {
        for size in [Self.ax1, Self.ax5] {
            for medium in Self.mediums { for fixture in Self.fixtures {
                check(fixture.id, key: fixture.key, medium: medium, extra: ["-UIPreferredContentSizeCategoryName", size],
                      name: size == Self.ax1 ? "ax1" : "ax5")
            } }
        }
    }

    func testFooterFitsAtTheLargerCardText() {
        for medium in Self.mediums { for fixture in Self.fixtures {
            check(fixture.id, key: fixture.key, medium: medium, extra: ["-parityCardStyle", "status,text=larger"], name: "larger")
        } }
    }

    private func check(_ id: String, key: String, medium: (width: Int, height: Int), extra: [String], name: String) {
        let app = Render.launch(["-parityState", id, "-parityFlush", "-parityWidth", "\(medium.width)",
                                 "-parityHeight", "\(medium.height)"] + extra, appearance: .dark, demoHouse: false)
        let shot = "tilefit__\(id)__\(name)__\(medium.width)x\(medium.height)"
        Render.shot(shot, group: "tile-fit", reached: "-parityState \(id) \(name)", shows: "the partial read's footer",
                    source: "parity screen")
        let card = CGRect(x: 0, y: 0, width: medium.width, height: medium.height)
        let elements = app.descendants(matching: .any)
        let fix = elements.matching(NSPredicate(format: "label == %@", key)).firstMatch
        let notice = elements.matching(NSPredicate(format: "label BEGINSWITH 'Not found'")).firstMatch
        guard fix.waitForExistence(timeout: 6) else {
            XCTFail("\(shot): the fix key isn't drawn")
            return app.terminate()
        }
        // The notice gives way last (the key alone), when nothing else lets the key fit (F-106b).
        let keyFrame = fix.frame
        let noticeFrame = notice.exists ? notice.frame : CGRect(x: keyFrame.minX, y: keyFrame.minY, width: 0, height: 0)
        NSLog("TILEFIT %@ key=%@ notice=%@ (%@)", shot, NSCoder.string(for: keyFrame),
              notice.exists ? NSCoder.string(for: noticeFrame) : "none", notice.exists ? notice.label : "the key alone")
        XCTAssertTrue(card.contains(keyFrame.insetBy(dx: 0.5, dy: 0.5)), "\(shot): the fix key is cut by the card's edge")
        XCTAssertLessThanOrEqual(noticeFrame.maxY, keyFrame.minY + 0.5, "\(shot): the notice runs onto its key")
        // Nothing but the key's own words overlaps the key; every tile ends above the notice.
        guard let root = try? app.snapshot() else { return app.terminate() }
        func walk(_ node: XCUIElementSnapshot) {
            let frame = node.frame
            if !node.label.isEmpty, node.label != key, !notice.exists || node.label != notice.label, frame.height > 0,
               frame.width < card.width, !keyFrame.contains(frame.insetBy(dx: 0.5, dy: 0.5)),
               frame.intersects(keyFrame.insetBy(dx: 0.5, dy: 0.5)), card.contains(frame.insetBy(dx: 1, dy: 1)) {
                XCTFail("\(shot): \"\(node.label)\" overlaps the fix key")
            }
            if node.label.contains(", "), frame.minX > card.width * 0.4, frame.maxY > noticeFrame.minY + 0.5,
               card.contains(frame.insetBy(dx: 1, dy: 1)) {
                XCTFail("\(shot): the tile \"\(node.label)\" runs onto the notice")
            }
            node.children.forEach(walk)
        }
        walk(root)
        app.terminate()
    }
}
