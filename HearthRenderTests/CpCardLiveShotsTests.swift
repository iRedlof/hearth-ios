import XCTest

/// QA-73 PR 4's proof: the real ChargePoint Live Activity, started locally from the card's stage
/// catalog (`-cpCardStage <id>`, DEBUG, no push, no brain), shot by the Simulator itself: the
/// compact island (Home), the expanded island (long-pressed open) and the Lock Screen, in the six
/// stages the review asks for. Run on its own with `-only-testing`; the shots land in the test
/// runner's `Documents/renders` (`Render.outputDir`).
@MainActor
final class CpCardLiveShotsTests: XCTestCase {
    static let stages = ["02-in-line-5levels", "04-offer", "12-accept-tap-again", "23-charging", "27-complete", "28-overdue"]

    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        continueAfterFailure = true
        Render.beginTest()
    }

    func testTheCardLiveActivityInEachStage() {
        for stage in Self.stages { capture(stage) }
    }

    /// QA-543: content whose key origin was dropped, in stages whose keys all need one, and charging (5 launches).
    func testTheCardWithNoKeyOrigin() {
        for stage in ["02-in-line-5levels", "04-offer", "19-snoozed", "21-not-charging", "23-charging"] { capture(stage, liveKeys: false) }
    }

    /// `liveKeys`: the keys carry the catalog's placeholder origin, as a real card's do; nothing is sent.
    private func capture(_ stage: String, liveKeys: Bool = true) {
        let app = Render.launch(["-cpCardStage", stage] + (liveKeys ? ["-cpCardStageOrigin"] : []),
                                appearance: .dark, demoHouse: false)
        let name = liveKeys ? stage : "\(stage)-no-origin"
        let status = app.staticTexts["cp-card-stage"]
        XCTAssertTrue(status.waitForExistence(timeout: 15), "\(stage): no stage screen")
        let started = NSPredicate(format: "label BEGINSWITH 'cp-card-stage started'")
        XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: started, object: status)], timeout: 15)
        XCTAssertTrue(status.label.hasPrefix("cp-card-stage started"), "\(stage): \(status.label)")
        Render.settle(2)
        XCUIDevice.shared.press(.home)
        Render.settle(2.5)
        Render.shot("card-live__\(name)__island-compact", group: "cp-card-live", reached: "-cpCardStage, Home",
                    shows: "Compact island", source: "ActivityKit")
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).press(forDuration: 1.2)
        Render.settle(1.5)
        Render.shot("card-live__\(name)__island-expanded", group: "cp-card-live", reached: "long press",
                    shows: "Expanded island", source: "ActivityKit")
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).tap()
        Render.settle(1)
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        Render.settle(2)
        XCUIDevice.shared.press(.home)
        Render.settle(2)
        let allow = springboard.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "Always Allow"])).firstMatch
        if allow.waitForExistence(timeout: 2) { allow.tap(); Render.settle(1.5) }
        Render.shot("card-live__\(name)__lockscreen", group: "cp-card-live", reached: "lock + wake",
                    shows: "Lock Screen: the one card", source: "ActivityKit")
        // Unlock for the next stage.
        XCUIDevice.shared.press(.home)
        Render.settle(1)
        app.terminate()
    }
}
