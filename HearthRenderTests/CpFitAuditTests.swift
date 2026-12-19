import XCTest

/// QA-65 / F-89 item 11: every ChargePoint widget fixture, laid out by the real `CpBeaconView` at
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
        // Every layout, and every element in it: a fixture, element or probe lost is a failure.
        XCTAssertEqual(Self.value(report, "checked"), Self.expectedLayouts, report)
        XCTAssertEqual(Self.value(report, "lines"), Self.expectedLines, report)
        XCTAssertEqual(Self.kinds(report), Self.expectedKinds, report)
        XCTAssertEqual(Self.value(report, "lineFlags"), 0, report)
        XCTAssertEqual(Self.value(report, "detail"), 0, report)
        XCTAssertLessThanOrEqual(Self.value(report, "rail"), Self.mainRailOverflows, report)
        XCTAssertLessThanOrEqual(Self.value(report, "body"), Self.mainBodyOverflows, report)
        app.terminate()
    }

    /// The negative controls (`-cpFitAuditControl`): a fitted line drawn wider than its frame, a
    /// body middle taller than its room, and a real card with a charger name too long to fit. The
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
        let flagged = report.split(separator: " ").first { $0.hasPrefix("controls=") }
            .map { $0.dropFirst("controls=".count).split(separator: ",").map(String.init) } ?? []
        XCTAssertEqual(Set(flagged), ["control-wide", "control-box", "control-charger"], report)
        app.terminate()
    }

    /// 53 ChargePoint fixtures and the audit's 4 cards (speed lines, the plugs line) × 3 widths ×
    /// 3 card text sizes × 4 Dynamic Type sizes.
    private static let expectedLayouts = 57 * 3 * 3 * 4
    /// The lines and elements those layouts draw (2026-12-19), by kind: fitted lines (rail, body,
    /// keys, header), charger names, floor rows, speed lines and plugs lines.
    private static let expectedKinds = ["charger": 503, "fitted": 13_010, "floor": 1_507, "note": 71, "plugs": 36]
    private static var expectedLines: Int { expectedKinds.values.reduce(0, +) }

    private static func kinds(_ report: String) -> [String: Int] {
        guard let field = report.split(separator: " ").first(where: { $0.hasPrefix("kinds=") }) else { return [:] }
        return Dictionary(field.dropFirst("kinds=".count).split(separator: ",").compactMap { pair in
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
