import XCTest

/// QA-73 PR 5's proof: the real ChargePoint medium widget on the Simulator's Home Screen, drawn by
/// WidgetKit through its own provider and body from a seeded card stage (`-cpCardWidgetStage <id>`,
/// DEBUG: `CpWidgetStageSeam`, no ChargePoint, no brain), in the five stages the review asks for.
/// The widget is placed from the gallery when the Home Screen has none, and removed again at the
/// end (the seed is cleared). Run on its own with `-only-testing`; the shots land in the test
/// runner's `Documents/renders` (`Render.outputDir`).
@MainActor
final class CpCardWidgetShotsTests: XCTestCase {
    static let stages = ["02-in-line-5levels", "04-offer", "12-accept-tap-again", "23-charging", "27-complete"]
    /// The memory gate's stage (F-101: sampled while it draws, with a same-moment shot).
    static let footprintStage = "04-offer"
    static let hold: TimeInterval = 25

    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        continueAfterFailure = true
        Render.beginTest()
    }

    func testTheCardWidgetInEachStage() {
        let placed = showWidget(Self.stages[0])
        for stage in Self.stages {
            seed(stage)
            home()
            Render.shot("card-widget__\(stage)__home", group: "cp-card-widget", reached: "-cpCardWidgetStage, Home",
                        shows: "The medium widget: the one card", source: "WidgetKit")
            NSLog("QA73WSHOT %@ %.0f", stage, Date().timeIntervalSince1970)
        }
        finish(removing: placed)
    }

    /// The memory gate: the widget drawing the offer on the Home Screen, shot, logged
    /// (`QA73FP widget <time>`), then held while the host samples HearthWidgets' footprint.
    func testTheCardWidgetDrawsWhileItIsSampled() {
        let placed = showWidget(Self.footprintStage)
        Render.shot("footprint__widget", group: "cp-card-widget", reached: "-cpCardWidgetStage \(Self.footprintStage)",
                    shows: "the medium widget, sampled", source: "WidgetKit")
        NSLog("QA73FP widget %.0f", Date().timeIntervalSince1970)
        Render.settle(Self.hold)
        finish(removing: placed)
    }

    // MARK: Steps

    /// Seeds `stage`, then puts the widget on the Home Screen if it isn't there; true when placed here.
    private func showWidget(_ stage: String) -> Bool {
        seed(stage)
        home()
        guard !widgetShowing() else { return false }
        HomeWidgetPlacement.add(galleryTitle: "ChargePoint")
        home()
        XCTAssertTrue(widgetShowing(), "the ChargePoint widget isn't on the Home Screen")
        return true
    }

    /// Launches the app's seeding screen for `stage` (it reloads the widget), then leaves it.
    private func seed(_ stage: String) {
        let app = Render.launch(["-cpCardWidgetStage", stage], appearance: .dark, demoHouse: false)
        let status = app.staticTexts["cp-card-widget-stage"]
        XCTAssertTrue(status.waitForExistence(timeout: 15), "\(stage): no seeding screen")
        let seeded = NSPredicate(format: "label BEGINSWITH 'cp-card-widget-stage seeded' OR label BEGINSWITH 'cp-card-widget-stage cleared'")
        XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: seeded, object: status)], timeout: 15)
        XCTAssertFalse(status.label.contains("unknown"), "\(stage): \(status.label)")
        app.terminate()
    }

    private func home() {
        XCUIDevice.shared.press(.home)
        Render.settle(4)   // WidgetKit draws the reloaded timeline
    }

    /// The seeded card's site is on the Home Screen.
    private func widgetShowing() -> Bool {
        springboard.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Harbor Garage'")).firstMatch
            .waitForExistence(timeout: 4)
    }

    private func finish(removing placed: Bool) {
        seed("clear")
        if placed { HomeWidgetPlacement.removeChargePoint() }
        XCUIDevice.shared.press(.home)
    }
}
