import XCTest

/// QA-65 / F-89 item 11: every ChargePoint widget fixture the widget draws as the Beacon card (QA-73
/// PR 6: idle, signed out, no site, a notice; every run state is the one card's, audited by
/// `CpCardFitAuditTests`), laid out by the real `CpBeaconView` at
/// three medium widths, every card text size and Dynamic Type from Large to xxxLarge, with the
/// card's own fonts (`-cpFitAudit`, `CpFitAuditScreen`). Fails on any line whose measured width is
/// wider than the frame it was given, any "…" the copy doesn't have, any shortened line ending on a
/// function word, and any body middle whose content is taller than its room (the detail running
/// onto the keys). The whole rail and body may still overflow on the smallest widget at the largest
/// text, as they do on main: never more often than main's own count (same audit, main f785c1e with
/// the same box probes, 2026-12-19: rail 53, body 33 of the 1,728 layouts of the fixtures main has).
@MainActor
final class CpFitAuditTests: XCTestCase {
    func testEveryChargePointLineFitsTheFrameItIsDrawnIn() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-cpFitAudit"]
        app.launch()
        let label = app.staticTexts["cp-fit-audit"]
        XCTAssertTrue(label.waitForExistence(timeout: 30), "no audit report")
        let done = NSPredicate(format: "label BEGINSWITH 'checked='")
        wait(for: [expectation(for: done, evaluatedWith: label)], timeout: 240)
        let report = label.label
        let attachment = XCTAttachment(string: report)
        attachment.name = "cp-fit-audit"
        attachment.lifetime = .keepAlways
        add(attachment)
        NSLog("[CpFitAudit] %@", report)
        // Every layout of the catalog × this grid, computed here from the catalog's own size, so a
        // fixture added or removed moves the expectation instead of breaking it; a layout, a header
        // or a key lost is a failure.
        let fixtures = Self.value(report, "fixtures")
        XCTAssertGreaterThanOrEqual(fixtures, Self.leastFixtures, report)
        XCTAssertEqual(Self.field(report, "grid"), "\(Self.widths)x\(Self.cardTextSizes)x\(Self.dynamicTypeSizes)", report)
        let layouts = fixtures * Self.widths * Self.cardTextSizes * Self.dynamicTypeSizes
        XCTAssertEqual(Self.value(report, "checked"), layouts, report)
        let kinds = Self.kinds(report)
        // One header per layout, and every key each card's row measures.
        XCTAssertEqual(kinds["header"], layouts, report)
        XCTAssertEqual(kinds["key"], Self.value(report, "keysPerGrid") * Self.widths * Self.cardTextSizes * Self.dynamicTypeSizes,
                       report)
        XCTAssertEqual(Self.value(report, "structure"), 0, report)
        // Every element the audit probes was laid out somewhere.
        for kind in ["text", "floor", "plugs"] {
            XCTAssertGreaterThan(kinds[kind] ?? 0, 0, "\(kind) never laid out: \(report)")
        }
        XCTAssertEqual(Self.value(report, "lines"), kinds.values.reduce(0, +), report)
        XCTAssertEqual(Self.value(report, "lineFlags"), 0, report)
        XCTAssertEqual(Self.value(report, "detail"), 0, report)
        XCTAssertLessThanOrEqual(Self.value(report, "rail"), Self.mainRailOverflows, report)
        XCTAssertLessThanOrEqual(Self.value(report, "body"), Self.mainBodyOverflows, report)
        app.terminate()
    }

    /// The negative controls (`-cpFitAuditControl`): a fitted line drawn wider than its frame, a
    /// body middle taller than its room, and a real idle card with a plugs line too long to fit. The
    /// audit must flag every one, so a pass above means it looked.
    func testTheAuditFlagsEachDeliberatelyTooLongControl() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-cpFitAudit", "-cpFitAuditControl"]
        app.launch()
        let label = app.staticTexts["cp-fit-audit"]
        XCTAssertTrue(label.waitForExistence(timeout: 30), "no audit report")
        wait(for: [expectation(for: NSPredicate(format: "label BEGINSWITH 'checked='"), evaluatedWith: label)], timeout: 60)
        let report = label.label
        NSLog("[CpFitAudit] control %@", report)
        // Each control raises the very flag it was built for.
        let flagged = Dictionary((Self.field(report, "controls") ?? "").split(separator: ",").compactMap { entry -> (String, Set<String>)? in
            let parts = entry.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            return (String(parts[0]), Set(parts[1].split(separator: "+").map(String.init)))
        }, uniquingKeysWith: { a, _ in a })
        XCTAssertTrue(flagged["control-wide"]?.contains("wide") == true, report)
        XCTAssertTrue(flagged["control-box"]?.contains("overflow-detail") == true, report)
        XCTAssertTrue(flagged["control-plugs"]?.contains("element-wrap") == true, report)
        app.terminate()
    }

    /// The audit's grid: medium widths, card text sizes, Dynamic Type sizes (`CpFitAuditScreen`).
    private static let widths = 3
    private static let cardTextSizes = 3
    private static let dynamicTypeSizes = 4
    /// The Beacon card's fixtures (QA-73 PR 6): the catalog's 9 that the one card doesn't show
    /// (available, signed out, no site, can't join; a failed check and before a reading while
    /// idle; the brain's available, signed out and no site) and the audit's plugs-only card.
    private static let leastFixtures = 10

    private static func field(_ report: String, _ key: String) -> String? {
        report.split(separator: " ").first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) }
    }

    private static func kinds(_ report: String) -> [String: Int] {
        Dictionary((field(report, "kinds") ?? "").split(separator: ",").compactMap { pair in
            let parts = pair.split(separator: ":")
            return parts.count == 2 ? Int(parts[1]).map { (String(parts[0]), $0) } : nil
        }, uniquingKeysWith: +)
    }

    private static let mainRailOverflows = 53
    private static let mainBodyOverflows = 33

    private static func value(_ report: String, _ key: String) -> Int {
        report.split(separator: " ").first { $0.hasPrefix(key + "=") }.flatMap { Int($0.dropFirst(key.count + 1)) } ?? -1
    }
}
