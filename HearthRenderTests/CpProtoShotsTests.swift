import XCTest

/// QA-73 prototype: drives the Simulator through four card-unify stages (fake, masked data via
/// `-cpProtoStage`; no network) and announces each moment to screenshot ("QA73SHOT <name>" in the
/// log), so the host takes real `simctl io screenshot`s of the Home Screen widget and the Lock
/// Screen Live Activity.
@MainActor
final class CpProtoShotsTests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    func testStageShots() { run(["02-in-line", "04-offer", "23-charging", "27-complete"]) }

    /// One stage again (the first run spends its Lock Screen on iOS's Live Activities prompts).
    func testInLineShot() { run(["02-in-line"]) }

    private func run(_ stages: [String]) {
        for id in stages {
            let app = XCUIApplication()
            app.launchArguments = ["-cpProtoStage", id]
            app.launch()
            // The stage's activity starts and the widget's fixture is set on launch.
            Thread.sleep(forTimeInterval: 8)
            XCUIDevice.shared.press(.home)
            Thread.sleep(forTimeInterval: 4)
            shot("home-\(id)")
            XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
            Thread.sleep(forTimeInterval: 1.5)
            XCUIDevice.shared.press(.home)
            Thread.sleep(forTimeInterval: 3)
            // iOS asks whether Hearth may show Live Activities (then again, "continue to allow?"),
            // under the card: allow it, then wake the Lock Screen again.
            for _ in 0..<3 {
                let allow = springboard.buttons.matching(NSPredicate(format: "label == 'Always Allow' OR label == 'Allow'")).firstMatch
                guard allow.waitForExistence(timeout: 2) else { break }
                allow.tap()
                Thread.sleep(forTimeInterval: 2)
                XCUIDevice.shared.press(.home)
                Thread.sleep(forTimeInterval: 2)
            }
            shot("lock-\(id)")
            springboard.swipeUp()
            Thread.sleep(forTimeInterval: 2)
            app.terminate()
        }
    }

    private func shot(_ name: String) {
        NSLog("QA73SHOT %@", name)
        Thread.sleep(forTimeInterval: 5)
        // A second copy from the runner (the same Simulator screen), in case the host missed it.
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("qa73")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent(name + ".png"))
    }
}
