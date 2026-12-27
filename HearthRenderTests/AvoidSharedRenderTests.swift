import XCTest

/// "Avoid shared chargers" and the other port's speed (brain 0.3.9), light and dark, the seven
/// screens of the owner-approved mock (2026-12-12) drawn by the shipped views from the brain's own
/// JSON (`Hearth/AvoidSharedFixture.swift`). `scripts/render/compose_avoid_shared.py` lays them out
/// as the mock's files. Images are `as-<screen>-<appearance>` (`as-<screen>-<i>-<appearance>` where
/// the screen scrolls).
@MainActor
final class AvoidSharedRenderTests: XCTestCase {
    private let group = "30 Avoid shared"
    private let brain = ["-cpPageBrain", "on"]

    override func setUp() {
        continueAfterFailure = true
        Render.beginTest()
    }

    /// Settings → ChargePoint with the switch on and off, Excluded chargers with it on, and Accept
    /// offers, whose Full speed only row is hidden (ruling F-44). 8 launches.
    func testSettings() {
        for appearance in [Render.Appearance.light, .dark] {
            for state in ["on", "off"] {
                let args = brain + ["-cpBrainAccount", state == "on" ? "avoidShared" : "avoidSharedOff"]
                let app = Render.launch(args, appearance: appearance, demoHouse: false)
                XCTAssertTrue(app.descendants(matching: .any)["cp.brain.avoidShared"].waitForExistence(timeout: 10),
                              "\(state): the Avoid shared row shows")
                Render.captureScroll(Render.scrollView(app), base: "as-01-settings-\(state)", appearance: appearance,
                                     group: group, reached: "launch " + args.joined(separator: " "),
                                     shows: "ChargePoint page, Avoid shared chargers \(state)", source: "brain 0.3.9 JSON fixture")
                app.terminate()
            }
            let pageArgs = brain + ["-cpBrainAccount", "avoidShared", "-cpBrainShowExcluded"]
            let page = Render.launch(pageArgs, appearance: appearance, demoHouse: false)
            XCTAssertTrue(page.staticTexts["Joining 34 of 43 chargers"].waitForExistence(timeout: 10), "the page lists 34 of 43")
            Render.settle(1)
            Render.captureScroll(Render.scrollView(page), base: "as-02-excluded", appearance: appearance, group: group,
                                 reached: "launch " + pageArgs.joined(separator: " "),
                                 shows: "Excluded chargers, shared ones left out", source: "brain 0.3.9 JSON fixture", maxSteps: 14)
            page.terminate()

            let acceptArgs = brain + ["-cpBrainAccount", "avoidShared", "-cpBrainShowAcceptMode"]
            let accept = Render.launch(acceptArgs, appearance: appearance, demoHouse: false)
            // Ruling F-44: brain 0.3.9 sends no `fullSpeedOnly`, so the sheet has no Full speed only row.
            let rightAway = accept.descendants(matching: .any)
                .matching(NSPredicate(format: "label BEGINSWITH 'Right away'")).firstMatch
            XCTAssertTrue(rightAway.waitForExistence(timeout: 10), "the sheet shows")
            Render.settle(1)
            XCTAssertFalse(accept.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS 'Full speed only'")).firstMatch.exists,
                "Full speed only is hidden")
            XCTAssertFalse(accept.descendants(matching: .any)["cp.accept.fullSpeedOnly"].exists)
            Render.settle(1.5)
            Render.shot("as-06-accept-offers-\(appearance.rawValue)", group: group,
                        reached: "launch " + acceptArgs.joined(separator: " "), shows: "Accept offers, Full speed only hidden (F-44)",
                        source: "brain 0.3.9 JSON fixture")
            accept.terminate()
        }
    }

    /// The ChargePoint widget page's preview of each offer, and the three boards. 10 launches.
    func testCardsAndActivities() {
        for appearance in [Render.Appearance.light, .dark] {
            let style = appearance == .light ? ["-demoCardStyle", "colour:snow"] : []
            for variant in ["offerFree", "offerBusy"] {
                let args = ["-widgetPage", "chargePoint", "-cpBrainFixtureCard", variant] + style
                Render.launch(args, appearance: appearance)
                Render.settle(2.5)
                Render.shot("as-03-card-\(variant)-\(appearance.rawValue)", group: group,
                            reached: "launch -demoHouse " + args.joined(separator: " "),
                            shows: "ChargePoint widget page, \(variant)", source: "demo house + brain card JSON")
                XCUIApplication().terminate()
            }
            for board in ["offerWidget", "offerLive", "charging"] {
                let args = ["-avoidSharedBoard", board]
                Render.launch(args, appearance: appearance, demoHouse: false)
                Render.settle(1.5)
                Render.shot("as-board-\(board)-\(appearance.rawValue)", group: group,
                            reached: "launch " + args.joined(separator: " "), shows: "Board: \(board)",
                            source: "brain card JSON")
                XCUIApplication().terminate()
            }
        }
    }
    /// Review of #173: the expanded Dynamic Island offer with the speed line and its keys, as
    /// ActivityKit draws it (real activity, long-pressed open) and as the fixture lays it out; and
    /// the zero-included idle card. 6 launches.
    func testIslandAndZeroIncluded() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for appearance in [Render.Appearance.light, .dark] {
            let real = ["-cpLiveStart", "offer", "-cpLiveFixtureOrigin", "-cpLiveFixturePortNote", "offerBusy"]
            Render.launch(real, appearance: appearance, demoHouse: false)
            Render.settle(3)
            XCUIDevice.shared.press(.home)
            Render.settle(2.5)
            springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).press(forDuration: 1.2)
            Render.settle(1.5)
            Render.shot("as-08-island-real-\(appearance.rawValue)", group: group,
                        reached: "launch " + real.joined(separator: " ") + ", Home, long press",
                        shows: "Expanded island: offer, other port in use, keys", source: "ActivityKit")
            springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).tap()
            XCUIApplication().terminate()

            let fixture = ["-cpLiveFixture", "offer-island-expanded", "-cpLiveFixturePortNote", "offerBusy"]
            Render.launch(fixture, appearance: appearance, demoHouse: false)
            Render.settle(1.5)
            Render.shot("as-08-island-fixture-\(appearance.rawValue)", group: group,
                        reached: "launch " + fixture.joined(separator: " "),
                        shows: "Expanded island fixture: offer, other port in use", source: "fixture")
            XCUIApplication().terminate()

            let board = ["-avoidSharedBoard", "zeroIncluded"]
            Render.launch(board, appearance: appearance, demoHouse: false)
            Render.settle(1.5)
            Render.shot("as-09-zero-included-\(appearance.rawValue)", group: group,
                        reached: "launch " + board.joined(separator: " "),
                        shows: "Idle card, every charger excluded", source: "brain card JSON")
            XCUIApplication().terminate()
        }
    }
}
