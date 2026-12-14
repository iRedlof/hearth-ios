import XCTest

/// The Lights redesign's app screens on fixtures, light and dark: All lights at its top, scrolled to
/// Kitchen, and with Hidden expanded (`-allLightsFixture top|scrolled|hidden`), and Hidden lights for
/// scenario A, scenario B and a registry read that failed (`-hiddenLightsFixture a|b|failed`). Both
/// fixtures draw the 41-light parity fixture and never build a Home Assistant client. Six launches
/// per method. Run with `-only-testing:HearthRenderTests/LightsRenderTests` or as part of `run_all.sh`.
@MainActor
final class LightsRenderTests: XCTestCase {
    private let group = "32 Lights redesign"
    private let appearances: [Render.Appearance] = [.light, .dark]

    override func setUp() {
        continueAfterFailure = true
        Render.beginTest()
    }

    /// All lights: "35 lights in 8 rooms", the rooms A–Z, and "Hidden · 6" expanded.
    func testAllLights() {
        for appearance in appearances {
            for screen in ["top", "scrolled", "hidden"] {
                let app = Render.launch(["-allLightsFixture", screen], appearance: appearance, demoHouse: false)
                XCTAssertTrue(app.staticTexts["All lights"].waitForExistence(timeout: 10), "All lights \(screen) shows")
                Render.settle(1.2)
                Render.shot("lights-all-\(screen)-\(appearance.rawValue)", group: group,
                            reached: "launch -allLightsFixture \(screen)", shows: "All lights, \(screen)",
                            source: "fixture (parity 41, scenario A)")
                app.terminate()
            }
        }
    }

    /// Hidden lights: A "6 hidden · 6 suggested", B "5 hidden · 4 suggested", and the failed read's note.
    func testHiddenLights() {
        for appearance in appearances {
            for scenario in ["a", "b", "failed"] {
                let app = Render.launch(["-hiddenLightsFixture", scenario], appearance: appearance, demoHouse: false)
                XCTAssertTrue(app.staticTexts["Hidden lights"].waitForExistence(timeout: 10),
                              "Hidden lights \(scenario) shows")
                Render.settle(1.2)
                Render.shot("lights-hidden-\(scenario)-\(appearance.rawValue)", group: group,
                            reached: "launch -hiddenLightsFixture \(scenario)", shows: "Hidden lights, scenario \(scenario)",
                            source: "fixture (parity 41)")
                app.terminate()
            }
        }
    }
}
