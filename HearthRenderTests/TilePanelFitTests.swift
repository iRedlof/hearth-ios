import XCTest
import UIKit

/// F-106b (#290 re-review), in-test: a partial read's footer (its notice directly above its fix key)
/// never spills onto or overlaps the key, and the tiles stay above the notice, at every iPhone medium
/// height, at AX1 and AX5, and at the Larger card text. Drawn by the parity screen flush at the
/// top-left (`-parityFlush`), so the card is exactly `(0, 0, width, height)`. Shots land in
/// Documents/renders.
@MainActor
final class TilePanelFitTests: XCTestCase {
    private static let mediums: [(width: Int, height: Int)] = [(292, 141), (338, 158), (364, 170)]
    private static let fixtures: [(id: String, key: String, title: String)] = [
        ("quick-fix-settings", "Open Quick actions settings", "Quick actions"),
        ("favourites-fix-settings", "Open Favourites settings", "Favourites"),
    ]
    /// F-108d: the small square on each of those phones (the compact Thermostat is the one small).
    private static let smalls = [141, 158, 170]
    private static let smallFixtures = ["thermostat-compact-heat", "thermostat-compact-setup", "thermostat-compact-long-names"]
    /// The header's title type (`PanelMetrics.titleSize`) and its smallest step.
    private static let titleSize: CGFloat = 16
    private static let smallestTitleStep: CGFloat = 0.8
    static let ax1 = "UICTContentSizeCategoryAccessibilityM"
    static let ax5 = "UICTContentSizeCategoryAccessibilityXXXL"

    override func setUp() {
        continueAfterFailure = true
        Render.beginTest()
    }

    func testFooterFitsAtAX1AndAX5() {
        for size in [Self.ax1, Self.ax5] {
            for medium in Self.mediums { for fixture in Self.fixtures {
                check(fixture.id, key: fixture.key, title: fixture.title, medium: medium,
                      extra: ["-UIPreferredContentSizeCategoryName", size], name: size == Self.ax1 ? "ax1" : "ax5")
            } }
        }
    }

    func testFooterFitsAtTheLargerCardText() {
        for medium in Self.mediums { for fixture in Self.fixtures {
            check(fixture.id, key: fixture.key, title: fixture.title, medium: medium,
                  extra: ["-parityCardStyle", "status,text=larger"], name: "larger")
        } }
    }

    /// F-108d: the small square at AX1, AX5 and the Larger card text: every word inside the card,
    /// none drawn over another.
    func testSmallSquareAtAX1() { checkSmalls("ax1", extra: ["-UIPreferredContentSizeCategoryName", Self.ax1]) }
    func testSmallSquareAtAX5() { checkSmalls("ax5", extra: ["-UIPreferredContentSizeCategoryName", Self.ax5]) }
    func testSmallSquareAtTheLargerCardText() { checkSmalls("larger", extra: ["-parityCardStyle", "status,text=larger"]) }

    /// Each small square (9 launches, inside the 12 a method may take).
    private func checkSmalls(_ name: String, extra: [String]) {
        for side in Self.smalls { for id in Self.smallFixtures {
            let app = Render.launch(["-parityState", id, "-parityFlush", "-parityWidth", "\(side)",
                                     "-parityHeight", "\(side)"] + extra, appearance: .dark, demoHouse: false)
            let shot = "tilefit__\(id)__\(name)__\(side)x\(side)"
            Render.shot(shot, group: "tile-fit", reached: "-parityState \(id) \(name)", shows: "the small square",
                        source: "parity screen")
            let card = CGRect(x: 0, y: 0, width: side, height: side)
            // The compact square lays out its own rows (tight by design); its lines are logged.
            if let root = try? app.snapshot() { Self.checkLeaves(root, card: card, shot: shot, strict: false) }
            app.terminate()
        } }
    }

    /// The other cards that draw this header and rail, on the smallest medium at AX5 and at the
    /// Larger card text: every word inside the card, none drawn over another (F-108b/d).
    private static let sweep = ["quick-ready", "quick-unavailable", "quick-setup", "favourites-ready", "favourites-setup",
                                "activity-ready", "activity-fix-signin", "battery-good", "battery-setup", "alarm-disarmed",
                                "car-parked", "thermostat-heating"]

    func testOtherCardsOnTheSmallestMediumAtAX5() {
        checkSweep("ax5", extra: ["-UIPreferredContentSizeCategoryName", Self.ax5])
    }

    func testOtherCardsOnTheSmallestMediumAtTheLargerCardText() {
        checkSweep("larger", extra: ["-parityCardStyle", "status,text=larger"])
    }

    private func checkSweep(_ name: String, extra: [String]) {
        for id in Self.sweep {
            let app = Render.launch(["-parityState", id, "-parityFlush", "-parityWidth", "292", "-parityHeight", "141"]
                                    + extra, appearance: .dark, demoHouse: false)
            let shot = "sweep__\(id)__\(name)__292x141"
            Render.shot(shot, group: "tile-fit", reached: "-parityState \(id) \(name)", shows: "the card's header and rail",
                        source: "parity screen")
            let card = CGRect(x: 0, y: 0, width: 292, height: 141)
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Check again'")).firstMatch
                .waitForExistence(timeout: 6) || id.hasSuffix("setup"), "\(shot): ↻ gave way")
            // The header's title and ↻ and every measured line are this change's; the cards' own
            // bodies (rows, readings rails, tiles) are logged as findings.
            if let root = try? app.snapshot() {
                Self.checkLeaves(root, card: card, shot: shot, strict: false)
                Self.checkHeader(root, card: card, shot: shot)
            }
            app.terminate()
        }
    }

    /// F-108d: the header's title drawn whole inside the card, beside ↻, overlapping nothing.
    static func checkHeader(_ root: XCUIElementSnapshot, card: CGRect, shot: String) {
        var title: XCUIElementSnapshot?
        var reload: XCUIElementSnapshot?
        var leaves: [XCUIElementSnapshot] = []
        func walk(_ node: XCUIElementSnapshot) {
            if node.label == "Check again" { reload = node }
            if title == nil, let value = node.value as? String, value.hasPrefix("fit:"), node.frame.minY < card.height * 0.3,
               node.frame.minX > card.width * 0.3 { title = node }
            if node.children.isEmpty, !node.label.isEmpty, node.frame.width < card.width { leaves.append(node) }
            node.children.forEach(walk)
        }
        walk(root)
        guard let title else { return XCTFail("\(shot): the header's title isn't drawn") }
        XCTAssertTrue(card.contains(title.frame.insetBy(dx: 0.5, dy: 0.5)), "\(shot): the title runs past the card's edge")
        if let reload {
            XCTAssertTrue(card.contains(reload.frame.insetBy(dx: 0.5, dy: 0.5)), "\(shot): ↻ runs past the card's edge")
            XCTAssertFalse(title.frame.insetBy(dx: 0.5, dy: 0.5).intersects(reload.frame), "\(shot): the title runs under ↻")
        }
        // A card's own body overflowing up into its header (Alarm at AX5, QA-155) is logged.
        for leaf in leaves where leaf.label != title.label && leaf.frame.insetBy(dx: 0.5, dy: 0.5).intersects(title.frame.insetBy(dx: 0.5, dy: 0.5)) {
            NSLog("FINDING %@: \"%@\" is drawn over the title", shot, leaf.label)
        }
    }

    /// Every labelled leaf inside the card, and no two drawn over each other (F-108b/d: lines give
    /// way whole, never overlap).
    /// `strict` false: a body this change doesn't lay out (a card's own rows, readings, tiles) is
    /// logged as a FINDING instead of failing; the measured lines (`checkDrawnFits`) always fail.
    static func checkLeaves(_ root: XCUIElementSnapshot, card: CGRect, shot: String, strict: Bool = true) {
        checkDrawnFits(root, shot: shot)
        func fail(_ message: String) {
            if strict { XCTFail(message) } else { NSLog("FINDING %@", message) }
        }
        var leaves: [(label: String, frame: CGRect)] = []
        var items: [(label: String, frame: CGRect)] = []
        func collect(_ node: XCUIElementSnapshot) {
            // A row or tile speaks "name, state" (a tile is a button around its words).
            if node.label.contains(", "), node.frame.width < card.width, node.frame.intersects(card) {
                items.append((node.label, node.frame))
            }
            if node.children.isEmpty, !node.label.isEmpty, node.frame.width > 0, node.frame.height > 0,
               node.frame.width < card.width, node.frame.height < card.height, node.frame.intersects(card) {
                leaves.append((node.label, node.frame))
            }
            node.children.forEach(collect)
        }
        collect(root)
        // "+N more" is never drawn alone: under at least two rows or tiles (Android's rule).
        for more in leaves where more.label.range(of: #"^\+\d+ more"#, options: .regularExpression) != nil {
            let above = items.filter { $0.frame.maxY <= more.frame.minY + 0.5 }
            XCTAssertGreaterThanOrEqual(above.count, 2, "\(shot): \"\(more.label)\" is drawn under one row or none")
        }
        for leaf in leaves where !card.contains(leaf.frame.insetBy(dx: 0.5, dy: 0.5)) {
            fail("\(shot): \"\(leaf.label)\" runs past the card's edge \(NSCoder.string(for: leaf.frame))")
        }
        for (index, leaf) in leaves.enumerated() {
            for other in leaves[(index + 1)...] {
                let overlap = leaf.frame.insetBy(dx: 0.5, dy: 0.5).intersection(other.frame.insetBy(dx: 0.5, dy: 0.5))
                if !overlap.isNull, overlap.width * overlap.height > 1 {
                    fail("\(shot): \"\(leaf.label)\" and \"\(other.label)\" are drawn over each other")
                }
            }
        }
    }

    private func check(_ id: String, key: String, title: String, medium: (width: Int, height: Int), extra: [String],
                       name: String) {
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
        // F-108d: the title is never pushed out of view or cut; ↻ always stays.
        let titleElement = elements.matching(NSPredicate(format: "label == %@", title)).firstMatch
        let reload = elements.matching(NSPredicate(format: "label == 'Check again'")).firstMatch
        XCTAssertTrue(titleElement.exists, "\(shot): the title isn't drawn")
        XCTAssertTrue(reload.exists, "\(shot): ↻ gave way")
        if titleElement.exists {
            let drawn = titleElement.frame
            XCTAssertTrue(card.contains(drawn.insetBy(dx: 0.5, dy: 0.5)), "\(shot): the title runs past the card's edge")
            // One line drawn narrower than its words at the smallest step means it was cut.
            let smallest = UIFont.systemFont(ofSize: Self.titleSize * Self.smallestTitleStep, weight: .bold)
            let words = (title as NSString).size(withAttributes: [.font: smallest]).width
            let oneLine = drawn.height < smallest.lineHeight * 1.8
            XCTAssertTrue(!oneLine || drawn.width >= words - 1, "\(shot): the title is cut (\(drawn.width) < \(words))")
            NSLog("TILEFIT %@ title=%@ stamp=%@", shot, NSCoder.string(for: drawn),
                  elements.matching(NSPredicate(format: "label == 'Checked'")).firstMatch.exists ? "shown" : "dropped")
        }
        if reload.exists {
            XCTAssertTrue(card.contains(reload.frame.insetBy(dx: 0.5, dy: 0.5)), "\(shot): ↻ runs past the card's edge")
        }
        guard let root = try? app.snapshot() else { return app.terminate() }
        Self.checkLeaves(root, card: card, shot: shot)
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

    /// QA-154 / F-108b/d: every measured line (a notice, a rail line, a header title) drawn whole:
    /// its frame at least as wide as it measured (a cut line is drawn narrower than its words) and
    /// no "…" ("Checking…" is copy). DEBUG builds carry `fit:need=…;drawn=…` (`drawnFit`).
    static func checkDrawnFits(_ root: XCUIElementSnapshot, shot: String) {
        func walk(_ node: XCUIElementSnapshot) {
            if let value = node.value as? String, value.hasPrefix("fit:need="),
               let split = value.range(of: ";drawn=") {
                let need = Double(value[value.index(value.startIndex, offsetBy: 9)..<split.lowerBound]) ?? 0
                let drawn = String(value[split.upperBound...])
                XCTAssertFalse(drawn.replacingOccurrences(of: "Checking…", with: "").contains("…"),
                               "\(shot): \"\(drawn)\" ends in \"…\"")
                // SwiftUI draws a line up to ~1.5% narrower than UIKit measures it; a cut loses a
                // glyph net of its "…", more than this.
                XCTAssertGreaterThanOrEqual(Double(node.frame.width) + max(2, need * 0.03), need,
                                            "\(shot): \"\(drawn)\" is drawn narrower than its words (cut)")
            }
            node.children.forEach(walk)
        }
        walk(root)
    }
}
