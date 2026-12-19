import XCTest

/// QA-73 prototype: drives the Simulator through four card-unify stages (fake, masked data via
/// `-cpProtoStage`; no network) and announces each moment to screenshot ("QA73SHOT <name>" in the
/// log), so the host takes real `simctl io screenshot`s of the Home Screen widget and the Lock
/// Screen Live Activity.
@MainActor
final class CpProtoShotsTests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    func testStageShots() {
        for id in ["02-in-line", "04-offer", "23-charging", "27-complete"] {
            let app = XCUIApplication()
            app.launchArguments = ["-cpProtoStage", id]
            app.launch()
            // The stage's activity starts and the widget's fixture is set on launch.
            Thread.sleep(forTimeInterval: 5)
            XCUIDevice.shared.press(.home)
            Thread.sleep(forTimeInterval: 4)
            shot("home-\(id)")
            XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
            Thread.sleep(forTimeInterval: 1.5)
            XCUIDevice.shared.press(.home)
            Thread.sleep(forTimeInterval: 3)
            shot("lock-\(id)")
            springboard.swipeUp()
            Thread.sleep(forTimeInterval: 2)
            app.terminate()
        }
    }

    private func shot(_ name: String) {
        NSLog("QA73SHOT %@", name)
        Thread.sleep(forTimeInterval: 5)
    }
}
