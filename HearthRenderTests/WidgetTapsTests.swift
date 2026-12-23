import XCTest

/// QA-94's proof (F-104a, F-105 Q11/Q13, F-106) for the widgets other than ChargePoint: a tap that
/// misses every control stays on the Home Screen and lands on the no-op catcher (one more blank tap,
/// `-widgetTapProof`); ↻ reads in place (one more turn for that widget, no blank tap); "Title ›" and
/// the compact square's readings "›" open the readings; a fix key ("Sign in" / "Open Settings")
/// opens the page that fixes its card, on a Hearth connected to Home Assistant (the demo house, kept
/// running behind the Home Screen). A blank tap reads nothing (the widget's provider reads, counted
/// in the App Group, stay as they were); a ↻ reads once. The real widgets, drawn by WidgetKit from the parity fixtures
/// (`-parityState <id> -parityWidgetKit -parityLiveKeys`, keys kept as controls). Run on its own with
/// `-only-testing`; the shots land in `Documents/renders`, the log lines start with "WTAP".
@MainActor
final class WidgetTapsTests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private let hearth = XCUIApplication(bundleIdentifier: "com.rohit.hearth")
    /// How long a tap is given to bring an app forward (a Link or an intent that opens it: under 1 s).
    private let opensWithin: TimeInterval = 4
    private let group = "widget-taps"

    override func setUp() {
        continueAfterFailure = true
        Render.beginTest()
    }

    // MARK: F-106 fix keys, ↻ and blank taps in a fix state

    func testActivityFixKeys() {
        fixCase(gallery: "Activity", kind: "activity", card: "Activity",
                signIn: "activity-fix-signin", settings: "activity-fix-settings", message: "Signed out: sign in again")
    }

    func testQuickFixKeys() {
        fixCase(gallery: "Quick", kind: "quick", card: "Quick actions",
                signIn: "quick-fix-signin", settings: "quick-fix-settings", message: "Signed out: sign in again")
    }

    func testFavouritesFixKeys() {
        fixCase(gallery: "Favourites", kind: "favourites", card: "Favourites",
                signIn: nil, settings: "favourites-fix-settings", message: "Not found: check the entity")
    }

    func testLightsFixKeys() {
        fixCase(gallery: "Lights", kind: "lights", card: "Lights",
                signIn: "lights-fix-signin", settings: nil, message: "Signed out: sign in again")
    }

    /// The Alarm card: signed out (its actions' slot is "Sign in"), and the front door gone (the
    /// door row's key slot is "Open Settings", "Settings" where the row is short of room).
    func testAlarmFixKeys() {
        place(gallery: "Home Alarm", seed: "alarm-auth_failed", marker: "Sign in to Alarm")
        let signIn = key("Sign in to Alarm")
        guard signIn.waitForExistence(timeout: 8) else {
            XCTFail("the signed-out Alarm card isn't on the Home Screen")
            return finish(removing: nil)
        }
        let placed = center(signIn)
        shot("alarm__auth_failed__before", shows: "the signed-out Alarm card")
        refreshReads("alarm__auth_failed__refresh", kind: "alarm", near: signIn)
        seed("alarm-auth_failed"); home()
        opens("alarm__sign-in", element: key("Sign in to Alarm"), landing: .signIn)
        seed("alarm-door_bad_entity"); home()
        let settings = key("Open Alarm settings")
        XCTAssertTrue(settings.waitForExistence(timeout: 8), "the Alarm card's door fix key isn't on the Home Screen")
        shot("alarm__door_bad_entity__before", shows: "the Alarm card with its front door gone")
        opens("alarm__door-settings", element: settings, landing: .settings("Alarm"))
        finish(removing: placed)
    }

    // MARK: Thermostat

    /// The compact square: its reading row is the "›" to the readings; its header, the lit mode key
    /// (already the mode) and the gaps do nothing.
    func testThermostatSquare() {
        place(gallery: "Thermostat", seed: "thermostat-compact-heat", marker: "Home 69.5°")
        let reading = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'Home 69.5°'")).firstMatch
        guard reading.waitForExistence(timeout: 8) else {
            XCTFail("the compact Thermostat isn't on the Home Screen")
            return finish(removing: nil)
        }
        let placed = center(reading)
        shot("thermostat-square__before", shows: "the compact square with its readings ›")
        dump("thermostat-square")
        let lit = springboard.descendants(matching: .any).matching(NSPredicate(format: "label == 'Heat'")).firstMatch
        let status = springboard.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Heating'")).firstMatch
        XCTAssertTrue(lit.exists && status.exists, "the square's lit Heat key or its status isn't drawn")
        tapDoesNothing("thermostat-square__lit-key", kind: "thermostat", at: self.center(lit))
        tapDoesNothing("thermostat-square__status-text", kind: "thermostat", at: self.center(status))
        opens("thermostat-square__readings", element: reading, landing: .thermostatReadings)
        finish(removing: placed)
    }

    /// W-THERMO-REFRESH-NOORIGIN: the medium card's ↻ with no thermostat selection is drawn, not a
    /// control: its tap lands on the catcher (one more blank tap, no read) and opens nothing.
    func testThermostatRefreshWithoutOrigin() {
        place(gallery: "Thermostat", seed: "thermostat-heating", marker: "Check again", familyIndex: 1)
        let ring = springboard.descendants(matching: .any).matching(NSPredicate(format: "label == 'Check again'")).firstMatch
        guard ring.waitForExistence(timeout: 8) else {
            XCTFail("the medium Thermostat isn't on the Home Screen")
            return finish(removing: nil)
        }
        let placed = center(ring)
        shot("thermostat-medium-noorigin__before", shows: "the medium Thermostat, no selection origin")
        let before = proof()
        tapDoesNothing("thermostat-medium__refresh-no-origin", kind: "thermostat", at: center(ring))
        XCTAssertEqual(lastProof?.turns["thermostat"], before.turns["thermostat"], "the ↻ with no origin ran its intent")
        XCTAssertEqual(lastProof?.reads["thermostat"], before.reads["thermostat"], "the ↻ with no origin read")
        finish(removing: placed)
    }

    // MARK: One kind, two sizes

    /// #290 re-review: a blank tap on one size reads in neither; a ↻ reads each size once.
    /// The Thermostat's two Home Screen sizes for the blank tap. Their fixtures carry no origin, so
    /// their ↻ is inert by design (W-THERMO-REFRESH-NOORIGIN); the ↻ half uses Favourites' medium and
    /// large, whose ↻ is a control (WidgetRefreshIntent reloads every size of the kind).
    func testSizesKeepApart() {
        place(gallery: "Thermostat", seed: "thermostat-compact-heat", marker: "Home 69.5°")
        place(gallery: "Thermostat", seed: "thermostat-compact-heat", marker: "Check again", familyIndex: 1)
        let half = springboard.frame.width / 2
        // The small square's status, on the left half (the medium's card is full width).
        func smallStatus() -> XCUIElement? {
            springboard.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Heating'")).allElementsBoundByIndex
                .first { $0.frame.maxX < half }
        }
        let before = proof()
        guard let status = smallStatus() else {
            dump("sizes thermostat")
            return XCTFail("the small Thermostat's status isn't drawn")
        }
        let squarePoint = center(status)
        tapStays("sizes__thermostat-small-blank", at: squarePoint)
        let after = proof()
        NSLog("WTAP sizes thermostat %@ → %@", "\(before.sizes.filter { $0.key.contains("thermostat") })",
              "\(after.sizes.filter { $0.key.contains("thermostat") })")
        for size in ["systemSmall", "systemMedium"] {
            XCTAssertEqual(after.sizes["thermostat.\(size)"], before.sizes["thermostat.\(size)"],
                           "a blank tap on the small square made the \(size) read")
        }
        XCTAssertEqual(after.blank, before.blank + 1)
        HomeWidgetPlacement.remove(at: squarePoint, failsTest: false)
        home()
        if let medium = springboard.descendants(matching: .any).matching(NSPredicate(format: "label == 'Check again'"))
            .allElementsBoundByIndex.first { $0.frame.minX > half } {
            HomeWidgetPlacement.remove(at: center(medium), failsTest: false)
        }
        home()

        place(gallery: "Favourites", seed: "favourites-fix-settings", marker: "Open Favourites settings")
        place(gallery: "Favourites", seed: "favourites-fix-settings", marker: "+", familyIndex: 1)
        // The medium shows "+N more" above its footer; the large shows every tile.
        let more = springboard.staticTexts.matching(NSPredicate(format: "label ENDSWITH 'more'")).firstMatch
        let keys = springboard.buttons.matching(NSPredicate(format: "label == 'Open Favourites settings'")).allElementsBoundByIndex
        guard more.waitForExistence(timeout: 8), keys.count >= 2,
              let mediumKey = keys.filter({ $0.frame.minY > more.frame.minY }).min(by: { $0.frame.minY < $1.frame.minY }) else {
            dump("sizes favourites")
            return XCTFail("the medium and large Favourites aren't both on the Home Screen")
        }
        let mediumPoint = center(mediumKey)
        let largePoint = keys.map(center).first { abs($0.y - mediumPoint.y) > 60 }
        let notice = springboard.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Not found'")).allElementsBoundByIndex
            .filter { $0.frame.maxY <= mediumKey.frame.minY + 1 }.max { $0.frame.minY < $1.frame.minY }
        let start = proof()
        if let notice {
            tapStays("sizes__favourites-medium-blank", at: center(notice))
            let blank = proof()
            NSLog("WTAP sizes favourites blank %@ → %@", "\(start.sizes.filter { $0.key.contains("favourites") })",
                  "\(blank.sizes.filter { $0.key.contains("favourites") })")
            for size in ["systemMedium", "systemLarge"] {
                XCTAssertEqual(blank.sizes["favourites.\(size)"], start.sizes["favourites.\(size)"],
                               "a blank tap on the medium Favourites made the \(size) read")
            }
        } else { XCTFail("the medium Favourites' notice isn't drawn") }
        let refreshBefore = proof()
        let refresh = springboard.descendants(matching: .any).matching(NSPredicate(format: "label == 'Check again'"))
            .allElementsBoundByIndex.filter { $0.frame.maxY < mediumKey.frame.minY && $0.frame.minY > mediumKey.frame.minY - 170 }
            .max { $0.frame.minY < $1.frame.minY }
        guard let refresh else {
            dump("sizes favourites refresh")
            return XCTFail("the medium Favourites' ↻ isn't drawn")
        }
        tapStays("sizes__favourites-medium-refresh", at: center(refresh))
        Render.settle(2)
        let refreshed = proof()
        NSLog("WTAP sizes favourites refresh %@ → %@", "\(refreshBefore.sizes.filter { $0.key.contains("favourites") })",
              "\(refreshed.sizes.filter { $0.key.contains("favourites") })")
        for size in ["systemMedium", "systemLarge"] {
            XCTAssertEqual(refreshed.sizes["favourites.\(size)"], (refreshBefore.sizes["favourites.\(size)"] ?? 0) + 1,
                           "a ↻ on the medium didn't read the \(size) once")
        }
        if let largePoint { HomeWidgetPlacement.remove(at: largePoint, failsTest: false) }
        finish(removing: mediumPoint)
    }

    // MARK: Car

    /// "Car ›" opens the readings; the rail, the place and the gaps do nothing.
    func testCarTitleAndBlankTaps() {
        place(gallery: "Car", seed: "car-production-mixed_open-ticket", marker: "Open Tesla")
        let tesla = key("Open Tesla")
        guard tesla.waitForExistence(timeout: 8) else {
            XCTFail("the Car card isn't on the Home Screen")
            return finish(removing: nil)
        }
        let placed = center(tesla)
        // The title is the card's topmost link (WidgetKit may expose a Link as a button): never a key.
        func title() -> XCUIElement? {
            let tesla = key("Open Tesla")
            guard tesla.waitForExistence(timeout: 12) else { return nil }
            let region = widgetRegion(around: tesla)
            let keys: Set = ["Open Tesla", "Check again"]
            return (springboard.links.allElementsBoundByIndex + springboard.buttons.allElementsBoundByIndex)
                .filter { region.contains(center($0)) && !keys.contains($0.label) && $0.frame.maxY < tesla.frame.minY }
                .min { $0.frame.minY < $1.frame.minY }
        }
        XCTAssertNotNil(title(), "no \"Car ›\" link on the Car card")
        shot("car__before", shows: "the Car card")
        dump("car")
        tapDoesNothing("car__blank-above-key", kind: "car", at: CGPoint(x: tesla.frame.midX, y: tesla.frame.minY - 14))
        tapDoesNothing("car__rail", kind: "car", at: CGPoint(x: tesla.frame.minX - 70, y: tesla.frame.midY - 30))
        opens("car__title-link", landing: .carReadings, find: title)
        finish(removing: placed)
    }

    /// QA-97 at the largest text size: ↻ and Open Tesla stay, 44 pt each and apart, and ↻ reads. Run
    /// after `testStepPlaceCar`, with the Simulator's text size at AX5
    /// (`xcrun simctl ui <device> content_size accessibility-extra-extra-extra-large`) and
    /// `TEST_RUNNER_HEARTH_WTAP_STEP=ax5`.
    func testCarAtTheLargestTextSize() throws {
        try requireStep("ax5")
        // Placed at the default size first (`testStepPlaceCar`): the gallery's search can't be driven at AX5.
        seed("car-production-mixed_open-ticket")
        home()
        let tesla = key("Open Tesla")
        guard tesla.waitForExistence(timeout: 8) else {
            return XCTFail("the Car card's Open Tesla isn't on the Home Screen at AX5")
        }
        let refresh = key("Check again")
        XCTAssertTrue(refresh.exists, "↻ is gone at the largest text size")
        XCTAssertGreaterThanOrEqual(tesla.frame.height, 44, "Open Tesla is under 44 pt")
        XCTAssertGreaterThanOrEqual(refresh.frame.height, 44, "↻ is under 44 pt")
        XCTAssertFalse(tesla.frame.intersects(refresh.frame), "the keys overlap (F-109b)")
        // That the keys end inside the card is read from the shot (wtap__car-ax5__before): SpringBoard
        // exposes no frame for the card itself, nor reliably its name label.
        refreshReads("car-ax5__refresh", kind: "car", near: tesla)
    }

    /// The AX5 run's set-up and the run's clean-up, each its own step (`HEARTH_WTAP_STEP`).
    func testStepPlaceCar() throws {
        try requireStep("place-car")
        place(gallery: "Car", seed: "car-production-mixed_open-ticket", marker: "Open Tesla")
    }

    /// Removes this proof's widgets left by a run that stopped early (the live cards' setup words),
    /// never another lane's: ChargePoint is not touched.
    func testStepRemoveLeftovers() throws {
        try requireStep("cleanup")
        let app = Render.launch(["-parityLive"], appearance: .dark, demoHouse: false)
        app.terminate()
        home()
        for word in ["Set up thermostat", "Connect Home Assistant", "Open Tesla", "Home 69.5°"] {
            for _ in 0..<3 {
                let left = springboard.descendants(matching: .any)
                    .matching(NSPredicate(format: "label BEGINSWITH %@", word)).firstMatch
                guard left.waitForExistence(timeout: 3) else { break }
                NSLog("WTAP cleanup removes the widget showing %@", word)
                HomeWidgetPlacement.remove(at: center(left))
                home()
            }
        }
        shot("cleanup__after", shows: "the Home Screen after the clean-up")
    }

    private func requireStep(_ step: String) throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HEARTH_WTAP_STEP"] == step, "Set HEARTH_WTAP_STEP=\(step)")
    }

    // MARK: Steps

    /// One card's fix states: Sign in opens the sign-in sheet; Open Settings opens the card's page
    /// (the Home Assistant page when Home Assistant isn't connected); ↻ beside the key reads; a tap
    /// on the reason does nothing.
    private func fixCase(gallery: String, kind: String, card: String, signIn: String?, settings: String?,
                         message: String, page: String? = nil) {
        let page = page ?? card
        let first = signIn ?? settings ?? ""
        let firstKey = signIn != nil ? "Sign in to \(card)" : "Open \(card) settings"
        place(gallery: gallery, seed: first, marker: firstKey)
        let anchor = key(firstKey)
        guard anchor.waitForExistence(timeout: 8) else {
            XCTFail("\(kind): \(firstKey) isn't on the Home Screen")
            return finish(removing: nil)
        }
        let placed = center(anchor)
        shot("\(kind)__\(first)__before", shows: "\(card) with its fix key")
        dump(kind)
        // The notice in its full or short form ("Not found"), as the footer's height allowed (F-106b).
        let short = message.components(separatedBy: ":").first ?? message
        let reason = springboard.staticTexts.matching(NSPredicate(format: "label == %@ OR label == %@", message, short)).firstMatch
        XCTAssertTrue(reason.exists, "\(kind): the reason \(message) isn't drawn")
        tapDoesNothing("\(kind)__\(first)__reason-text", kind: kind, at: center(reason))
        refreshReads("\(kind)__\(first)__refresh", kind: kind, near: anchor)
        if let signIn {
            seed(signIn); home()
            opens("\(kind)__sign-in", element: key("Sign in to \(card)"), landing: .signIn)
        }
        if let settings {
            // Seeded again: the ↻ and the proof's launches above redraw the card.
            seed(settings); home()
            let open = key("Open \(card) settings")
            XCTAssertTrue(open.waitForExistence(timeout: 8), "\(kind): Open \(card) settings isn't on the Home Screen")
            shot("\(kind)__\(settings)__before", shows: "\(card) with Open Settings")
            opens("\(kind)__open-settings", element: open, landing: .settings(page))
        }
        finish(removing: placed)
    }

    private enum Landing: Equatable {
        /// The reconnect sheet (`SignInView` under a Cancel key), never the settings page (QA-96).
        case signIn
        /// The card's own widget page (its title and Uses), Home Assistant being connected.
        case settings(String)
        /// The Car readings page ("Car readings", or the fixture ticket's "no longer available").
        case carReadings
        /// The Thermostat readings page, for the fixture's unavailable reading.
        case thermostatReadings
    }

    /// The tap brings Hearth forward on the page its words promise; then back to the Home Screen.
    /// The key is found again once Hearth runs behind the Home Screen: its launch and the Home press
    /// can show another Home Screen page, where a point read before would hit another app.
    private func opens(_ name: String, element: XCUIElement, landing: Landing) {
        opens(name, landing: landing) { element.waitForExistence(timeout: 12) ? element : nil }
    }

    private func opens(_ name: String, landing: Landing, find: () -> XCUIElement?) {
        let before = lastProof ?? proof()
        // Hearth connected to Home Assistant (the demo house), left running behind the Home Screen:
        // the key lands where it does for a signed-in person, not on a signed-out first screen.
        _ = Render.launch([], appearance: .dark)
        home()
        // Coming back from Hearth, SpringBoard can show another (empty) Home Screen page: a second
        // Home press brings the first page, where the widgets are.
        var found = find()
        if found == nil {
            dump("\(name) (another page)")
            home()
            found = find()
        }
        guard let target = found else {
            dump(name)
            return XCTFail("\(name): not on the widget")
        }
        target.tap()
        let opened = hearth.wait(for: .runningForeground, timeout: opensWithin)
        Render.settle(2)
        shot("\(name)__after", shows: opened ? "Hearth came forward" : "still the Home Screen")
        let texts = hearth.staticTexts.allElementsBoundByIndex.prefix(30).map(\.label)
        NSLog("WTAP %@ opened=%@ texts=%@", name, opened ? "yes" : "no", texts.joined(separator: " | "))
        XCTAssertTrue(opened, "\(name): the key opened nothing")
        switch landing {
        case .signIn:
            XCTAssertTrue(hearth.staticTexts["Connect to Home Assistant"].exists, "\(name): not the sign-in sheet")
            XCTAssertTrue(hearth.buttons["Cancel"].exists, "\(name): the sign-in screen, not the sign-in sheet")
        case .settings(let card):
            XCTAssertFalse(hearth.buttons["Cancel"].exists, "\(name): Open Settings opened the sign-in sheet")
            let widgetPage = hearth.staticTexts[card].exists && hearth.staticTexts["Uses"].exists
            NSLog("WTAP %@ landing widgetPage=%@", name, widgetPage ? "yes" : "no")
            XCTAssertTrue(widgetPage, "\(name): not \(card)'s widget page")
        case .carReadings:
            let page = hearth.staticTexts.matching(NSPredicate(
                format: "label == 'Car readings' OR label BEGINSWITH 'This widget reading'")).firstMatch
            XCTAssertTrue(page.exists, "\(name): not the Car readings page")
        case .thermostatReadings:
            // The page for a reading with no saved ticket ("These readings weren't saved…" or, once
            // expired, "These saved readings are unavailable.").
            let page = hearth.staticTexts.matching(NSPredicate(
                format: "label BEGINSWITH 'These readings' OR label BEGINSWITH 'These saved readings'")).firstMatch
            XCTAssertTrue(page.exists, "\(name): not the Thermostat readings page")
        }
        hearth.terminate()
        let after = proof()
        XCTAssertEqual(after.blank, before.blank, "\(name): the key's tap landed on the catcher")
        lastProof = after
    }

    /// A tap that must do nothing: it stays on the Home Screen and lands on the catcher (one more
    /// blank tap), and no widget read ran.
    private func tapDoesNothing(_ name: String, kind: String, at point: @autoclosure () -> CGPoint) {
        let before = lastProof ?? proof()
        home()
        // Read only now, on the Home Screen as it is (its page can change across launches).
        tapStays(name, at: point())
        let after = proof()
        NSLog("WTAP %@ blank=%d→%d reads=%@→%@", name, before.blank, after.blank, "\(before.reads)", "\(after.reads)")
        XCTAssertEqual(after.blank, before.blank + 1, "\(name): the tap did not land on the catcher")
        XCTAssertEqual(after.turns, before.turns, "\(name): a ↻ ran")
        XCTAssertEqual(after.reads, before.reads, "\(name): a widget read again after a blank tap (F-104)")
        // The kept-timeline path ran ("after a blank tap, the kept timeline"): at least one kept draw.
        XCTAssertGreaterThanOrEqual(after.kept[kind] ?? 0, (before.kept[kind] ?? 0) + 1,
                                    "\(name): the reload drew no kept timeline")
        lastProof = after
    }

    /// ↻: stays on the Home Screen, runs its read (one more turn for `kind`), and is no blank tap.
    private func refreshReads(_ name: String, kind: String, near anchor: XCUIElement) {
        let before = lastProof ?? proof()
        home()
        let region = widgetRegion(around: anchor)
        // This card's ↻: the nearest one at or above the anchor, inside the card's region.
        let refresh = springboard.descendants(matching: .any).matching(NSPredicate(format: "label == 'Check again'"))
            .allElementsBoundByIndex.filter { region.contains(center($0)) && $0.frame.midY <= anchor.frame.maxY }
            .max { $0.frame.midY < $1.frame.midY }
        guard let refresh else { return XCTFail("\(name): no ↻ on this card") }
        tapStays(name, at: center(refresh))
        Render.settle(2)
        let after = proof()
        NSLog("WTAP %@ turns.%@=%d→%d reads.%@=%d→%d blank=%d→%d", name, kind, before.turns[kind] ?? -1,
              after.turns[kind] ?? -1, kind, before.reads[kind] ?? -1, after.reads[kind] ?? -1, before.blank, after.blank)
        XCTAssertEqual(after.turns[kind], (before.turns[kind] ?? 0) + 1, "\(name): the ↻ ran nothing")
        XCTAssertEqual(after.reads[kind], (before.reads[kind] ?? 0) + 1, "\(name): the ↻ didn't read once")
        XCTAssertEqual(after.blank, before.blank, "\(name): the ↻ tap landed on the catcher")
        lastProof = after
    }

    private struct Proof {
        let blank: Int
        /// ↻ intents run, per widget.
        let turns: [String: Int]
        /// Provider reads, per widget.
        let reads: [String: Int]
        /// Blank-tap kept draws (the kept-timeline log line's count), per widget.
        let kept: [String: Int]
        /// Reads ("kind.size") and kept draws ("kept.kind.size") per widget size.
        let sizes: [String: Int]
    }

    private var lastProof: Proof?

    /// The counts so far (`-widgetTapProof`): "widget-tap-proof blank B turns car=N … reads car=N …".
    private func proof() -> Proof {
        let app = Render.launch(["-widgetTapProof"], appearance: .dark, demoHouse: false)
        let status = app.staticTexts["widget-tap-proof"]
        XCTAssertTrue(status.waitForExistence(timeout: 15), "no proof screen")
        let words = status.label.split(separator: " ").map(String.init)
        let blank = words.firstIndex(of: "blank").flatMap { words.indices.contains($0 + 1) ? Int(words[$0 + 1]) : nil } ?? -1
        func counts(after section: String) -> [String: Int] {
            guard let start = words.firstIndex(of: section) else { return [:] }
            var found: [String: Int] = [:]
            for word in words[(start + 1)...] {
                let parts = word.split(separator: "=").map(String.init)
                guard parts.count == 2 else { break }
                found[parts[0]] = Int(parts[1])
            }
            return found
        }
        app.terminate()
        // Back on the Home Screen, so the next lookup reads the widgets, not the closing app.
        home()
        return Proof(blank: blank, turns: counts(after: "turns"), reads: counts(after: "reads"),
                     kept: counts(after: "kept"), sizes: counts(after: "sizes"))
    }

    private func tapStays(_ name: String, at point: CGPoint) {
        springboard.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y)).tap()
        let opened = hearth.wait(for: .runningForeground, timeout: opensWithin)
        Render.settle(1.5)
        shot("\(name)__after", shows: opened ? "Hearth came forward" : "still the Home Screen")
        NSLog("WTAP %@ opened=%@", name, opened ? "yes" : "no")
        XCTAssertFalse(opened, "\(name): the tap opened Hearth")
        if opened { hearth.terminate(); home() }
    }

    private func key(_ label: String) -> XCUIElement {
        springboard.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    private func center(_ element: XCUIElement) -> CGPoint { CGPoint(x: element.frame.midX, y: element.frame.midY) }

    /// The widget a key sits on: the screen's width, from 170 pt above it to 30 pt below.
    private func widgetRegion(around element: XCUIElement) -> CGRect {
        CGRect(x: 0, y: element.frame.minY - 170, width: springboard.frame.width, height: 200 + element.frame.height)
    }

    /// Seeds the fixture and adds the widget (the test removes it again in `finish`). The gallery's
    /// search sometimes misses Hearth: one more try when the card's marker doesn't show.
    private func place(gallery: String, seed fixture: String, marker: String, familyIndex: Int = 0) {
        seed(fixture)
        home()
        let shown = springboard.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", marker)).firstMatch
        for attempt in 0..<2 {
            HomeWidgetPlacement.add(galleryTitle: gallery, familyIndex: familyIndex)
            home()
            if shown.waitForExistence(timeout: 6) { return }
            NSLog("WTAP placement of %@ try %d: marker %@ not shown", gallery, attempt + 1, marker)
        }
    }

    private func seed(_ fixture: String) {
        let app = Render.launch(["-parityState", fixture, "-parityWidgetKit", "-parityLiveKeys"], appearance: .dark,
                                demoHouse: false)
        Render.settle(2)
        app.terminate()
    }

    private func home() {
        XCUIDevice.shared.press(.home)
        Render.settle(4)
    }

    private func shot(_ name: String, shows: String) {
        Render.shot("wtap__\(name)", group: group, reached: name, shows: shows, source: "WidgetKit")
    }

    private func dump(_ title: String) { HomeWidgetPlacement.dump(springboard, "wtap \(title)") }

    /// The placed widget removed (at a point on it), and back to the real widgets (the fixture
    /// selection cleared).
    private func finish(removing placed: CGPoint?) {
        if let placed { HomeWidgetPlacement.remove(at: placed) }
        let app = Render.launch(["-parityLive"], appearance: .dark, demoHouse: false)
        app.terminate()
        XCUIDevice.shared.press(.home)
    }
}
