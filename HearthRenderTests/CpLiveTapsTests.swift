import XCTest

/// QA-109's proof: no tap on the ChargePoint Live Activity's Lock Screen card or expanded island
/// opens Hearth. The keys act in place (Rejoin, Stop and I'm done open their step in the row; Keep
/// charging is sent at once); text, blank space, the tracker, a working key and an inert key do
/// nothing. The compact island is the one exception (F-105 Q2): it opens the ChargePoint details.
/// The real activity, started locally from the stage catalog (`-cpCardStage`, DEBUG), with the
/// catalog's placeholder origin (`-cpCardStageOrigin`) so the keys are live; no command path decodes
/// it, so nothing is sent. Run on its own with `-only-testing`; the shots land in `Documents/renders`.
@MainActor
final class CpLiveTapsTests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private let hearth = XCUIApplication(bundleIdentifier: "com.rohit.hearth")
    private let opensWithin: TimeInterval = 4
    static let site = "Harbor Garage"

    override func setUp() {
        continueAfterFailure = true
        Render.beginTest()
    }

    /// LA-19-REJOIN, LA-ALL-TEXT, LA-ALL-BLANK, LA-21-KEEP, LA-21-DONE, LA-23-STOP on the Lock Screen.
    func testLockScreenKeysAndBlankTapsStay() {
        start("19-snoozed")
        lockScreen()
        let site = siteText()
        tapStays("ls__19__site-text", element: site)
        if site.exists { tapStays("ls__19__blank", at: CGPoint(x: site.frame.maxX + 24, y: site.frame.midY)) }
        tapStays("ls__19__rejoin", element: key("Rejoin"))
        asksInTheRow("ls__19__rejoin-step")
        unlock()
        start("21-not-charging")
        lockScreen()
        tapStays("ls__21__keep-charging", element: key("Keep charging"))
        unlock()
        start("21-not-charging")
        lockScreen()
        tapStays("ls__21__im-done", element: key("I'm done"))
        asksInTheRow("ls__21__im-done-step")
        unlock()
        start("23-charging")
        lockScreen()
        tapStays("ls__23__stop", element: key("Stop"))
        asksInTheRow("ls__23__stop-step")
        unlock()
    }

    /// LA-ALL-TEXT on the rail: the countdown (a system timer) and its word.
    func testLockScreenCountdownStays() {
        start("04-offer")
        lockScreen()
        let word = springboard.staticTexts.matching(NSPredicate(format: "label == %@", "You're up")).firstMatch
        if word.waitForExistence(timeout: 4) {
            tapStays("ls__04__word", element: word)
            tapStays("ls__04__countdown", at: CGPoint(x: word.frame.midX, y: word.frame.maxY + 22))
        } else {
            shot("ls__04__no-word"); XCTFail("the offer card isn't on the Lock Screen")
        }
        unlock()
    }

    /// LA-ALL-WORKING and LA-ALL-INERT on the Lock Screen: a working key and an origin-less key.
    func testLockScreenWorkingAndInertKeysStay() {
        start("13-accepting")
        lockScreen()
        tapStays("ls__13__working", element: springboard.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH 'Accepting'")).firstMatch)
        unlock()
        start("04-offer", liveKeys: false)
        lockScreen()
        // Inert: drawn, not a control (no button to find), so tapped by its words.
        tapStays("ls__04-no-origin__accept", element: springboard.staticTexts.matching(
            NSPredicate(format: "label IN %@", ["Accept now", "Accept"])).firstMatch)
        unlock()
    }

    /// DI-X-KEYS, DI-X-ALL-TEXT / BLANK, DI-X-INLINE, DI-X-CHARGING in the expanded island; the
    /// compact island's tap is the accepted exception (DI-C-TAP): it opens the details card.
    func testExpandedIslandTapsStayAndTheCompactIslandOpensDetails() {
        start("19-snoozed")
        expand()
        tapStays("di__19__rejoin", element: key("Rejoin"))
        asksInTheRow("di__19__rejoin-step")
        start("02-in-line-5levels")
        expand()
        shot("di__02__expanded")
        tapStays("di__02__body", at: islandPoint(dy: 0.15))
        expand()
        tapStays("di__02__hero", at: islandPoint(dx: 0.2, dy: 0.08))
        start("23-charging")
        expand()
        tapStays("di__23__body", at: islandPoint(dy: 0.15))
        // The offer: its clock and the bottom's timer bar (system timers, #288 review), the word,
        // the level and the bottom region's edge. A catcher's tap leaves the island as it was.
        start("04-offer")
        expand()
        shot("di__04__expanded")
        for (name, point) in [("di__04__clock", islandPoint(dx: 0.2, dy: 0.08)),
                              ("di__04__word", islandPoint(dx: 0.3, dy: 0.055)),
                              ("di__04__level", islandPoint(dx: 0.8, dy: 0.08)),
                              ("di__04__time-bar", islandPoint(dx: 0.5, dy: 0.111)),
                              ("di__04__bottom-edge", islandPoint(dx: 0.07, dy: 0.125))] {
            tapStays(name, at: point)
            expand()
        }
        // The gap beside the camera, between the leading and trailing regions: no region is drawn
        // there, so nothing can catch it (PLATFORM). Recorded, not asserted.
        tapStays("di__04__between", at: islandPoint(dx: 0.5, dy: 0.07), asserted: false)
        XCUIDevice.shared.press(.home)
        Render.settle(2)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).tap()
        let opened = hearth.wait(for: .runningForeground, timeout: opensWithin)
        shot("di__compact__tap")
        NSLog("CPLATAP di__compact__tap opened=%@", opened ? "yes" : "no")
        XCTAssertTrue(opened, "the compact island's tap opens the details card (F-105 Q2)")
        hearth.terminate()
    }


    // MARK: Steps

    /// A key by its words, or its short form (F-88: "Keep charging" may read "Charge").
    private func key(_ title: String) -> XCUIElement {
        let forms = [title] + (Self.shortForms[title] ?? [])
        return springboard.buttons.matching(NSPredicate(format: "label IN %@", forms)).firstMatch
    }

    static let shortForms = ["Keep charging": ["Charge"], "Accept now": ["Accept"]]

    private func siteText() -> XCUIElement {
        springboard.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", Self.site)).firstMatch
    }

    /// A point in the expanded island, from the top of the screen (it opens at the top).
    private func islandPoint(dx: CGFloat = 0.5, dy: CGFloat) -> CGPoint {
        let frame = springboard.frame
        return CGPoint(x: frame.width * dx, y: frame.height * dy)
    }

    /// Starts the stage's activity, ends the others, and leaves the app terminated.
    private func start(_ stage: String, liveKeys: Bool = true) {
        let app = Render.launch(["-cpCardStage", stage] + (liveKeys ? ["-cpCardStageOrigin"] : []),
                                appearance: .dark, demoHouse: false)
        let status = app.staticTexts["cp-card-stage"]
        XCTAssertTrue(status.waitForExistence(timeout: 15), "\(stage): no stage screen")
        let started = NSPredicate(format: "label BEGINSWITH 'cp-card-stage started'")
        XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: started, object: status)], timeout: 15)
        XCTAssertTrue(status.label.hasPrefix("cp-card-stage started"), "\(stage): \(status.label)")
        Render.settle(1.5)
        app.terminate()
    }

    private func lockScreen() {
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        Render.settle(2)
        XCUIDevice.shared.press(.home)
        Render.settle(2)
        let allow = springboard.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "Always Allow"])).firstMatch
        if allow.waitForExistence(timeout: 2) { allow.tap(); Render.settle(1.5) }
    }

    private func unlock() {
        XCUIDevice.shared.press(.home)
        Render.settle(1.5)
    }

    private func expand() {
        XCUIDevice.shared.press(.home)
        Render.settle(2.5)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).press(forDuration: 1.2)
        Render.settle(1.5)
    }

    /// The key's step opened in the row (#288 review: a step that never draws is a dead key): its
    /// Not yet is there.
    private func asksInTheRow(_ name: String) {
        let notYet = springboard.buttons.matching(NSPredicate(format: "label == %@", "Not yet")).firstMatch
        let asked = notYet.waitForExistence(timeout: 6)
        shot(name)
        NSLog("CPLATAP %@ asked=%@", name, asked ? "yes" : "no")
        XCTAssertTrue(asked, "\(name): the key's step never opened in the row")
    }

    private func shot(_ name: String) {
        Render.shot("latap__\(name)", group: "cp-live-taps", reached: name, shows: name, source: "ActivityKit")
    }

    private func tapStays(_ name: String, element: XCUIElement) {
        guard element.waitForExistence(timeout: 4) else { shot(name + "__missing"); return XCTFail("\(name): not drawn") }
        tapStays(name) { element.tap() }
    }

    private func tapStays(_ name: String, at point: CGPoint, asserted: Bool = true) {
        tapStays(name, asserted: asserted) {
            springboard.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y)).tap()
        }
    }

    private func tapStays(_ name: String, asserted: Bool = true, tap: () -> Void) {
        tap()
        let opened = hearth.wait(for: .runningForeground, timeout: opensWithin)
        Render.settle(1.5)
        shot(name + "__after")
        NSLog("CPLATAP %@ opened=%@ hearthState=%d", name, opened ? "yes" : "no", hearth.state.rawValue)
        if asserted { XCTAssertFalse(opened, "\(name): the tap opened Hearth") }
        if opened { hearth.terminate() }
    }
}
