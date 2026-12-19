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
        XCTAssertGreaterThan(Self.value(report, "checked"), 0, report)
        XCTAssertGreaterThan(Self.value(report, "lines"), 0, report)
        XCTAssertEqual(Self.value(report, "lineFlags"), 0, report)
        XCTAssertEqual(Self.value(report, "detail"), 0, report)
        XCTAssertLessThanOrEqual(Self.value(report, "rail"), Self.mainRailOverflows, report)
        XCTAssertLessThanOrEqual(Self.value(report, "body"), Self.mainBodyOverflows, report)
        app.terminate()
    }

    private static let mainRailOverflows = 53
    private static let mainBodyOverflows = 33

    private static func value(_ report: String, _ key: String) -> Int {
        report.split(separator: " ").first { $0.hasPrefix(key + "=") }.flatMap { Int($0.dropFirst(key.count + 1)) } ?? -1
    }
}
