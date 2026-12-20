import XCTest

/// QA-73 PR 3: the one card (`CpCardView`) laid out for every one of the 28 approved stages and the
/// 1/3/4/5/6-level stages, as the Lock Screen card (374 × 160) at Dynamic Type Large to xxxLarge,
/// and as the medium widget at three widths × every card text size × the same Dynamic Type sizes
/// (`-cpCardFitAudit`, `CpCardFitAuditScreen`). Fails on any line wider than its frame, any "…", a
/// shortened line ending on a function word, any element (the hero, the charger, a level row,
/// "+N more levels", the speed line) cut or wrapped, the middle taller than its room, the rail's
/// lines taller than the rail, or a key the row measured not drawn.
@MainActor
final class CpCardFitAuditTests: XCTestCase {
    static let stages = 28
    static let levelStages = 15
    static let cardLayoutsPerStage = 4
    static let widgetLayoutsPerStage = 3 * 3 * 4

    func testEveryStageOfTheOneCardFitsOnBothSurfaces() throws {
        let report = try Self.run(["-cpCardFitAudit"])
        XCTAssertEqual(Self.value(report, "stages"), Self.stages, report)
        XCTAssertEqual(Self.value(report, "levels"), Self.levelStages, report)
        // Every layout, computed from the report's own counts: each stage on the card, and each one
        // the widget draws as the card (idle and setup stay CpBeaconView's until PR 5/6).
        let all = Self.stages + Self.levelStages
        let widgetCards = Self.value(report, "widgetCards")
        XCTAssertGreaterThanOrEqual(widgetCards, Self.stages, "every run stage is a card on the widget: \(report)")
        XCTAssertEqual(Self.value(report, "checked"),
                       all * Self.cardLayoutsPerStage + widgetCards * Self.widgetLayoutsPerStage, report)
        let kinds = Self.kinds(report)
        // Every key each layout's row measured, drawn once.
        XCTAssertEqual(kinds["key"], Self.value(report, "keysExpected"), report)
        XCTAssertEqual(Self.value(report, "structure"), 0, report)
        for kind in ["text", "key", "hero", "charger", "floor", "more", "note"] {
            XCTAssertGreaterThan(kinds[kind] ?? 0, 0, "\(kind) never laid out: \(report)")
        }
        XCTAssertEqual(Self.value(report, "lines"), kinds.values.reduce(0, +), report)
        XCTAssertEqual(Self.value(report, "lineFlags"), 0, report)
        XCTAssertEqual(Self.value(report, "detail"), 0, report)
        XCTAssertEqual(Self.value(report, "rail"), 0, report)
    }

    /// The negative controls (`-cpCardFitAuditControl`): the in-line card squeezed into a slot too
    /// small for its levels, and the charging card too narrow for its level and charger. The audit
    /// must flag both, so a pass above means it looked at the card.
    func testTheAuditFlagsTheCardDrawnTooSmall() throws {
        let report = try Self.run(["-cpCardFitAudit", "-cpCardFitAuditControl"])
        XCTAssertEqual(Self.value(report, "checked"), 2, report)
        let controls = Self.field(report, "controls")
        XCTAssertTrue(controls.contains("control-levels:") && !controls.contains("control-levels:,")
                      && !controls.hasSuffix("control-levels:"), report)
        XCTAssertTrue(controls.contains("control-charger:") && !controls.hasSuffix("control-charger:"), report)
    }

    // MARK: The report

    static func run(_ arguments: [String]) throws -> String {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        defer { app.terminate() }
        let label = app.staticTexts["cp-card-fit-audit"]
        XCTAssertTrue(label.waitForExistence(timeout: 30), "no audit report")
        let done = NSPredicate(format: "label BEGINSWITH 'checked='")
        XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: done, object: label)], timeout: 300)
        let report = label.label
        NSLog("[CpCardFitAudit] %@", report)
        return report
    }

    static func field(_ report: String, _ name: String) -> String {
        report.split(separator: " ").first { $0.hasPrefix("\(name)=") }.map { String($0.dropFirst(name.count + 1)) } ?? ""
    }

    static func value(_ report: String, _ name: String) -> Int { Int(field(report, name)) ?? -1 }

    static func kinds(_ report: String) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: field(report, "kinds").split(separator: ",").compactMap { pair in
            let parts = pair.split(separator: ":")
            return parts.count == 2 ? Int(parts[1]).map { (String(parts[0]), $0) } : nil
        })
    }
}
