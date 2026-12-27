import XCTest

/// QA-73 PR 4's memory gate (F-101): the Live Activity drawn on screen while the host samples the
/// widget extension's footprint. The offer stage (`-cpLiveStart offer`, on main and this branch
/// alike) is opened as the expanded island, then as the Lock Screen card; at each the test takes
/// its own screenshot, logs `QA73FP <surface> <time>`, and holds still while the host samples
/// HearthWidgets (`footprint`) in the same seconds. Run on its own with `-only-testing`.
@MainActor
final class CpCardLiveFootprintTests: XCTestCase {
    static let hold: TimeInterval = 25
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        continueAfterFailure = true
        Render.beginTest()
    }

    func testTheLiveActivityDrawsWhileItIsSampled() {
        Render.launch(["-cpLiveStart", "offer", "-cpLiveFixtureOrigin"], appearance: .dark, demoHouse: false)
        Render.settle(4)
        XCUIDevice.shared.press(.home)
        Render.settle(2)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).press(forDuration: 1.2)
        Render.settle(1.5)
        mark("expanded")
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).tap()
        Render.settle(1)
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        Render.settle(2)
        XCUIDevice.shared.press(.home)
        Render.settle(2)
        let allow = springboard.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "Always Allow"])).firstMatch
        if allow.waitForExistence(timeout: 2) { allow.tap(); Render.settle(1.5) }
        mark("lockscreen")
        XCUIDevice.shared.press(.home)
    }

    /// The surface on screen: shot, logged with its time, then held while the host samples.
    private func mark(_ surface: String) {
        Render.shot("footprint__\(surface)", group: "cp-card-live", reached: "-cpLiveStart offer",
                    shows: "\(surface), sampled", source: "ActivityKit")
        NSLog("QA73FP %@ %.0f", surface, Date().timeIntervalSince1970)
        Render.settle(Self.hold)
    }
}
