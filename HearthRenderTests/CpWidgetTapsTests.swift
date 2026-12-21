import XCTest

/// F-103's proof: a tap anywhere on the Home Screen ChargePoint widget stays on the Home Screen.
/// Its ↻ and its keys act in place; a blank area or its text does nothing; only an explicit key
/// (Open app, sign-in, setup) or the Hearth icon opens an app. The real widget, drawn by WidgetKit
/// from a seeded card stage (`-cpCardWidgetStage`, DEBUG: `CpWidgetStageSeam`), with a stand-in
/// key origin (`-cpCardWidgetStageOrigin`) so its keys are live as on a real card (the seam's own
/// keys carry none). A fixture's origin is held by no store, so a key's step opens but nothing is
/// ever sent. Run on its own with `-only-testing`; the shots land in `Documents/renders`.
@MainActor
final class CpWidgetTapsTests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private let hearth = XCUIApplication(bundleIdentifier: "com.rohit.hearth")
    /// How long a tap is given to bring an app forward (a Link or `widgetURL` does it in under 1s).
    private let opensWithin: TimeInterval = 4

    override func setUp() {
        continueAfterFailure = true
        Render.beginTest()
    }

    func testEveryTapOnTheOfferCardStaysOnTheHomeScreen() {
        let placed = showWidget("04-offer")
        Render.shot("taps__04-offer__before", group: "cp-widget-taps", reached: "-cpCardWidgetStage 04-offer",
                    shows: "the offer card on the Home Screen", source: "WidgetKit")
        let site = springboard.staticTexts.matching(siteLabel()).firstMatch
        let refresh = springboard.buttons["Check again"].firstMatch
        let label = springboard.staticTexts["Go to level"].firstMatch
        guard site.waitForExistence(timeout: 6), refresh.exists, label.exists else {
            XCTFail("the offer card isn't on the Home Screen")
            return finish(removing: placed)
        }
        // A blank area of the body (under the ↻, beside the level label), the site's text, the rail.
        tapStays("blank-body", at: CGPoint(x: refresh.frame.midX, y: label.frame.midY))
        tapStays("site-text", element: site)
        tapStays("rail", at: CGPoint(x: site.frame.minX - 60, y: label.frame.midY))
        refreshes("refresh")
        tapStays("snooze", element: key("Snooze"))
        reseed("04-offer")
        tapStays("accept-now", element: key("Accept now"))
        // The owner's card (F-103, live 2026-12-20): an offer with Auto on and no snooze left.
        reseed("07-offer-no-snoozes")
        tapStays("no-snoozes__leave", element: key("Leave"))
        reseed("07-offer-no-snoozes")
        refreshes("no-snoozes__refresh")
        tapStays("no-snoozes__accept-now", element: key("Accept now"))
        finish(removing: placed)
    }

    /// The system timers (#284 review): the rail's countdown and a working key's ring take a tap
    /// past a control under them in a Live Activity; on the widget they must not open Hearth either.
    /// And the keys that are no controls: the working key, and keys with no origin (drawn off).
    /// Each tap must land on the catcher (one more blank tap), open no step and send no command.
    func testTimersWorkingAndOffKeysStayOnTheHomeScreen() {
        let placed = showWidget("04-offer")
        let word = springboard.staticTexts.matching(NSPredicate(format: "label == %@", "You're up")).firstMatch
        if word.waitForExistence(timeout: 6) {
            tapDoesNothing("timer__countdown", at: CGPoint(x: word.frame.minX + 30, y: word.frame.maxY + 24))
        } else {
            XCTFail("the offer card isn't on the Home Screen")
        }
        reseed("13-accepting")
        Render.shot("taps__13-accepting__before", group: "cp-widget-taps", reached: "-cpCardWidgetStage 13-accepting",
                    shows: "the working key and its ring", source: "WidgetKit")
        // The ring sits before the working word, inside the key.
        let working = springboard.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Accepting'")).firstMatch
        if working.waitForExistence(timeout: 6) {
            tapDoesNothing("timer__working-ring", at: CGPoint(x: working.frame.minX - 12, y: working.frame.midY))
            tapDoesNothing("timer__working-key", at: CGPoint(x: working.frame.midX, y: working.frame.midY))
        } else {
            XCTFail("13-accepting's working key isn't on the Home Screen")
        }
        seed("04-offer", liveKeys: false)
        home()
        let off = springboard.staticTexts.matching(NSPredicate(format: "label IN %@", ["Accept now", "Accept"])).firstMatch
        if off.waitForExistence(timeout: 6) {
            tapDoesNothing("off-key__accept-now", at: CGPoint(x: off.frame.midX, y: off.frame.midY))
        } else {
            XCTFail("the off key isn't on the Home Screen")
        }
        finish(removing: placed)
    }

    /// A tap that must do nothing: it stays on the Home Screen, lands on the catcher (the blank-tap
    /// count goes up by one), opens no step ("Not yet" never shows, the step store is unchanged)
    /// and sends no command (the last command is unchanged).
    private func tapDoesNothing(_ name: String, at point: CGPoint) {
        // The last tap's proof is this one's before (seeding a stage changes none of its counts).
        let before = lastProof ?? proof()
        home()
        tapStays(name, at: point)
        let notYet = springboard.buttons.matching(NSPredicate(format: "label == %@", "Not yet")).firstMatch
        XCTAssertFalse(notYet.waitForExistence(timeout: 2), "\(name): a step opened")
        let after = proof()
        home()
        NSLog("CPTAP %@ blank=%d→%d step=%@→%@ command=%@→%@", name, before.blank, after.blank,
              before.step, after.step, before.command, after.command)
        XCTAssertEqual(after.blank, before.blank + 1, "\(name): the tap did not land on the catcher")
        XCTAssertEqual(after.step, before.step, "\(name): a step opened")
        XCTAssertEqual(after.command, before.command, "\(name): a command was sent")
        lastProof = after
    }

    private var lastProof: (turns: Int, blank: Int, step: String, command: String)?

    /// The Beacon card the widget draws for a state the one card doesn't show (idle: Join), and an
    /// open step's question over it (`CpConfirmStepView`), lie on the same catcher.
    func testEveryTapOnTheBeaconCardStaysOnTheHomeScreen() {
        let placed = showWidget("beacon:available")
        let site = springboard.staticTexts.matching(siteLabel(Self.beaconSite)).firstMatch
        let refresh = springboard.buttons["Check again"].firstMatch
        guard site.waitForExistence(timeout: 6), refresh.exists else {
            XCTFail("the Beacon card isn't on the Home Screen")
            return finish(removing: placed)
        }
        Render.shot("taps__beacon__before", group: "cp-widget-taps", reached: "-cpCardWidgetStage beacon:available",
                    shows: "the idle Beacon card on the Home Screen", source: "WidgetKit")
        tapStays("beacon__site-text", element: site)
        tapStays("beacon__blank-body", at: CGPoint(x: refresh.frame.midX, y: refresh.frame.maxY + 40))
        tapStays("beacon__rail", at: CGPoint(x: site.frame.minX - 60, y: refresh.frame.maxY + 40))
        refreshes("beacon__refresh")
        tapStays("beacon__join", element: key("Join"))
        reseed("beacon-step:available")
        tapStays("beacon-step__not-yet", element: key("Not yet"))
        finish(removing: placed)
    }

    // MARK: Steps

    static let site = "Harbor Garage"
    static let beaconSite = "Amazon Day 1"

    private func siteLabel(_ site: String = CpWidgetTapsTests.site) -> NSPredicate {
        NSPredicate(format: "label CONTAINS %@", site)
    }

    /// The ↻: stays on the Home Screen, and its refresh runs, in Hearth's process in the background
    /// (a LiveActivityIntent): a ↻ whose tap fell to the card would run nothing there.
    private func refreshes(_ name: String) {
        let before = proof()
        home()
        tapStays(name, element: springboard.buttons["Check again"].firstMatch)
        Render.settle(3)   // the intent's own run, in Hearth's process
        let after = proof()
        home()
        NSLog("CPTAP %@ refreshTurns=%d→%d blank=%d→%d", name, before.turns, after.turns, before.blank, after.blank)
        XCTAssertEqual(after.turns, before.turns + 1, "\(name): the ↻ ran no refresh (the tap fell to the card)")
        XCTAssertEqual(after.blank, before.blank, "\(name): the ↻ tap landed on the catcher")
    }

    /// What taps have done so far (`-cpCardWidgetStage turns`, from the App Group): the ↻ refreshes
    /// run (`RefreshTurnsStore`), the blank taps caught, the open widget step, the last command.
    private func proof() -> (turns: Int, blank: Int, step: String, command: String) {
        let app = Render.launch(["-cpCardWidgetStage", "turns"], appearance: .dark, demoHouse: false)
        let status = app.staticTexts["cp-card-widget-stage"]
        let shown = NSPredicate(format: "label BEGINSWITH 'cp-card-widget-stage turns'")
        XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: shown, object: status)], timeout: 15)
        // "cp-card-widget-stage turns R blank B step S command C"
        let words = status.label.split(separator: " ").map(String.init)
        func value(_ key: String) -> String { words.firstIndex(of: key).flatMap { words.indices.contains($0 + 1) ? words[$0 + 1] : nil } ?? "?" }
        app.terminate()
        return (Int(value("turns")) ?? -1, Int(value("blank")) ?? -1, value("step"), value("command"))
    }

    private func key(_ title: String) -> XCUIElement {
        springboard.buttons.matching(NSPredicate(format: "label == %@", title)).firstMatch
    }

    private func tapStays(_ name: String, element: XCUIElement) {
        guard element.waitForExistence(timeout: 4) else { return XCTFail("\(name): not on the widget") }
        tapStays(name) { element.tap() }
    }

    private func tapStays(_ name: String, at point: CGPoint) {
        tapStays(name) {
            springboard.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: point.x, dy: point.y)).tap()
        }
    }

    /// Taps, then says whether Hearth came forward within `opensWithin`; shot either way.
    private func tapStays(_ name: String, tap: () -> Void) {
        tap()
        let opened = hearth.wait(for: .runningForeground, timeout: opensWithin)
        Render.settle(1.5)
        Render.shot("taps__\(name)__after", group: "cp-widget-taps", reached: "tap \(name)",
                    shows: opened ? "Hearth came forward" : "still the Home Screen", source: "WidgetKit")
        NSLog("CPTAP %@ opened=%@ hearthState=%d", name, opened ? "yes" : "no", hearth.state.rawValue)
        XCTAssertFalse(opened, "\(name): the tap opened Hearth")
        if opened { home() }
    }

    /// The stage seeded again (a key's tap opened its step over the last one).
    private func reseed(_ stage: String) {
        seed(stage)
        home()
    }

    private func showWidget(_ stage: String) -> Bool {
        seed(stage)
        home()
        let others = [Self.site, Self.beaconSite].map { springboard.staticTexts.matching(siteLabel($0)).firstMatch }
        guard !others.contains(where: { $0.waitForExistence(timeout: 2) }) else { return false }
        HomeWidgetPlacement.add(galleryTitle: "ChargePoint")
        home()
        return true
    }

    private func seed(_ stage: String, liveKeys: Bool = true) {
        let app = Render.launch(["-cpCardWidgetStage", stage] + (liveKeys ? ["-cpCardWidgetStageOrigin"] : []),
                                appearance: .dark, demoHouse: false)
        let status = app.staticTexts["cp-card-widget-stage"]
        XCTAssertTrue(status.waitForExistence(timeout: 15), "\(stage): no seeding screen")
        let seeded = NSPredicate(format: "label BEGINSWITH 'cp-card-widget-stage seeded' OR label BEGINSWITH 'cp-card-widget-stage cleared'")
        XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: seeded, object: status)], timeout: 15)
        app.terminate()
    }

    private func home() {
        XCUIDevice.shared.press(.home)
        Render.settle(4)
    }

    private func finish(removing placed: Bool) {
        seed("clear")
        if placed { HomeWidgetPlacement.removeChargePoint() }
        XCUIDevice.shared.press(.home)
    }
}
