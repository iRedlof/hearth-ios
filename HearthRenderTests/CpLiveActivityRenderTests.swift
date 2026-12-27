import XCTest

/// DEBUG render harness: a REAL ChargePoint Live Activity (mock content), started by the app's
/// `-cpLiveStart <phase>` and captured where iOS draws it: the Dynamic Island (compact, then
/// long-pressed open) and the Lock Screen. Not part of `run_all.sh`; run on its own with
/// `-only-testing:HearthRenderTests/CpLiveActivityRenderTests`.
@MainActor
final class CpLiveActivityRenderTests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        continueAfterFailure = true
        Render.beginTest()
    }

    func testOfferOnTheIslandAndLockScreen() { capture("offer") }
    func testHeldOnTheIslandAndLockScreen() { capture("held") }

    /// The ChargePoint page's note under Waitlist when Live Activities are off for Hearth
    /// (`-cpLiveActivitiesOff` reads them as off).
    func testLiveActivitiesOffNoteOnTheChargePointPage() {
        let app = Render.launch(["-cpPage", "-cpLiveActivitiesOff"], appearance: .dark, demoHouse: false)
        Render.settle(2)
        XCTAssertTrue(app.staticTexts[cpLiveOffNote].waitForExistence(timeout: 5), "the note is on the page")
        Render.scrollView(app).swipeUp(velocity: .slow)
        Render.settle(1.5)
        Render.shot("cp-page__live-activities-off", group: "cp-live-activity", reached: "-cpPage -cpLiveActivitiesOff, scroll",
                    shows: "ChargePoint page, Live Activities off note", source: "fixture (mock runtime)")
    }

    private let cpLiveOffNote = "Live Activities are off for Hearth · Settings → Hearth → Live Activities"

    private func capture(_ phase: String) {
        Render.launch(["-cpLiveStart", phase, "-cpLiveFixtureOrigin"], appearance: .dark, demoHouse: false)
        Render.settle(3)
        XCUIDevice.shared.press(.home)
        Render.settle(2.5)
        Render.shot("real__\(phase)__island-compact", group: "cp-live-activity", reached: "-cpLiveStart, Home",
                    shows: "Compact island", source: "ActivityKit")
        // Long-press the island to open the expanded presentation.
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).press(forDuration: 1.2)
        Render.settle(1.5)
        Render.shot("real__\(phase)__island-expanded", group: "cp-live-activity", reached: "long press",
                    shows: "Expanded island", source: "ActivityKit")
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).tap()
        Render.settle(1)
        // Lock, then wake to the Lock Screen (the private selector the Simulator's own Lock uses).
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        Render.settle(2)
        XCUIDevice.shared.press(.home)
        Render.settle(2)
        // iOS asks once whether to keep allowing Hearth's activities; answer so the card shows alone.
        let allow = springboard.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "Always Allow"])).firstMatch
        if allow.waitForExistence(timeout: 2) { allow.tap(); Render.settle(1.5) }
        Render.shot("real__\(phase)__lockscreen", group: "cp-live-activity", reached: "lock + wake",
                    shows: "Lock Screen", source: "ActivityKit")
    }
}
