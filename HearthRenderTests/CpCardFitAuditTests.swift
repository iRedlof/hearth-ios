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
    /// Audit-only stages: long level names and counts, the in-line Leave ask (with 6 levels too), and
    /// the offer with its last check failed (QA-73 PR 5).
    static let extraStages = 4 + outcomeStages + keepStages
    /// The phone's own command outcomes (QA-41, QA-68).
    static let outcomeStages = 8
    /// Keep charging's three ends on the Live Activity (QA-182).
    static let keepStages = 3
    /// The Live Activity's failed and unanswered stages: Accept's two (14, 15) and Keep charging's.
    static let cardOutcomeStages = 2 + keepStages
    /// Three Lock Screen widths (359, 374, 408 pt) × four Dynamic Type sizes.
    static let cardLayoutsPerStage = 3 * 4
    /// Three widths × three card text sizes × the dark and light card styles × four Dynamic Type sizes.
    static let widgetLayoutsPerStage = 3 * 3 * 2 * 4

    func testEveryStageOfTheOneCardFitsOnBothSurfaces() throws {
        let report = try Self.run(["-cpCardFitAudit"])
        XCTAssertEqual(Self.value(report, "stages"), Self.stages, report)
        XCTAssertEqual(Self.value(report, "levels"), Self.levelStages, report)
        XCTAssertEqual(Self.value(report, "extras"), Self.extraStages, report)
        // Every layout: each stage on the card, and on the widget (every one of these stages is a
        // run stage, so the widget draws each as the card).
        let all = Self.stages + Self.levelStages + Self.extraStages
        let widgetCards = Self.value(report, "widgetCards")
        XCTAssertEqual(widgetCards, all, report)
        // QA-73 PR 5: the widget header's states are laid out too ("Checking" while the Accept
        // runs; the failed-check dot), at every width, card text size and Dynamic Type size.
        XCTAssertGreaterThan(Self.value(report, "checkingCards"), 0, report)
        XCTAssertEqual(Self.value(report, "checkFailedCards"), 1, report)
        XCTAssertEqual(Self.value(report, "checked"),
                       all * Self.cardLayoutsPerStage + widgetCards * Self.widgetLayoutsPerStage, report)
        XCTAssertEqual(Self.value(report, "outcomeLines"), Self.outcomeStages * Self.widgetLayoutsPerStage, report)
        XCTAssertEqual(Self.value(report, "outcomeLost"), 0, report)
        XCTAssertEqual(Self.value(report, "cardOutcomes"), Self.cardOutcomeStages * Self.cardLayoutsPerStage, report)
        XCTAssertEqual(Self.value(report, "cardOutcomesLost"), 0, report)
        let kinds = Self.kinds(report)
        // Every key each layout's row measured, drawn once.
        XCTAssertEqual(kinds["key"], Self.value(report, "keysExpected"), report)
        XCTAssertEqual(Self.value(report, "structure"), 0, report)
        for kind in ["text", "key", "hero", "charger", "floor", "more", "note", "railHero"] {
            XCTAssertGreaterThan(kinds[kind] ?? 0, 0, "\(kind) never laid out: \(report)")
        }
        XCTAssertEqual(Self.value(report, "lines"), kinds.values.reduce(0, +), report)
        XCTAssertEqual(Self.value(report, "lineFlags"), 0, report)
        XCTAssertEqual(Self.value(report, "detail"), 0, report)
        XCTAssertEqual(Self.value(report, "rail"), 0, report)
        // F-100 item 1: in line with the Leave ask, on the smallest widget at Larger text and
        // xxxLarge: no level row drawn, nothing flagged.
        XCTAssertEqual(Self.field(report, "tightLeave"), "floors:0,flags:0", report)
        // #276 re-review: every side-state badge, on the dark and the light card styles, keeps
        // its glyph and its disk at least 3:1 from what is under them.
        XCTAssertGreaterThanOrEqual(Double(Self.field(report, "badgeGlyph")) ?? 0, 3, report)
        XCTAssertGreaterThanOrEqual(Double(Self.field(report, "badgeCircle")) ?? 0, 3, report)
        // The badge never covers the main glyph, and any rise above the tracker stays inside the
        // gap under the header row.
        XCTAssertEqual(Self.value(report, "badgeClashes"), 0, report)
        XCTAssertLessThanOrEqual(Double(Self.field(report, "badgeRise")) ?? .infinity,
                                 Double(Self.field(report, "headerGap")) ?? 0, report)
        // F-102 (#283): the tracker as drawn (`CpTrackerPixelAudit`), on the dark and the snow
        // looks. Charging's three done nodes per look are the run's orange
        // (BeaconTone.orange.fillARGB), as is its current node; at Done every node is; on overdue
        // the done nodes stay orange and the current Done node is the overdue red; every filled
        // node's glyph is white. Each value is the largest channel distance (0–255) from it.
        // Every filled node read: charging 4, Done 5, overdue 5, on each of the two looks.
        XCTAssertEqual(Self.value(report, "trackerSamples"), 28, report)
        XCTAssertEqual(Self.value(report, "trackerDoneSamples"), 6, report)
        for field in ["trackerDoneDelta", "trackerCurrentDelta", "trackerDoneRunDelta", "trackerOverdueDoneDelta",
                      "trackerOverdueCurrentDelta", "trackerGlyphDelta"] {
            XCTAssertLessThanOrEqual(Self.value(report, field), Self.trackerTolerance, "\(field): \(report)")
            XCTAssertGreaterThanOrEqual(Self.value(report, field), 0, "\(field) missing: \(report)")
        }
        Self.assertTrackerGaps(report)
    }

    /// F-102 (as on Android): with every passed node orange, neighbouring circles must not merge
    /// into a bar. On every surface (the Lock Screen card at three widths, the medium widget at
    /// three widths, every card text size and Dynamic Type size, and the expanded island at its
    /// tracker scale) two neighbouring circles keep at least 2 pt clear.
    static func assertTrackerGaps(_ report: String) {
        for name in ["trackerGapCard", "trackerGapWidget", "trackerGapIsland", "trackerGapLeast"] {
            XCTAssertGreaterThanOrEqual(Double(field(report, name)) ?? -1, 2, "\(name): \(report)")
        }
        XCTAssertEqual(value(report, "trackerNarrowest"), 4, report)
    }

    /// A drawn colour's largest channel distance from the palette's (anti-aliasing and the
    /// sRGB round trip, nothing more).
    static let trackerTolerance = 4

    /// The negative controls (`-cpCardFitAuditControl`): the card with a site that is one word far
    /// too long for any header (the card's own lines are probed), and a box taller than its room
    /// (the overflow check fires). The audit must flag both, so a pass above means it looked.
    func testTheAuditFlagsEachDeliberatelyBrokenControl() throws {
        let report = try Self.run(["-cpCardFitAudit", "-cpCardFitAuditControl"])
        XCTAssertEqual(Self.value(report, "checked"), 5, report)
        let controls = Set(Self.field(report, "controls").split(separator: ",").map(String.init))
        XCTAssertEqual(controls, ["control-site:wide", "control-box:overflow-detail", "control-measure:measure",
                                  "control-element:element-wrap", "control-levels:element-wrap"], report)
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
