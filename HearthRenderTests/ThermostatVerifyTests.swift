import XCTest

/// Compact Thermostat verification drivers (Task 5), not renders: `run_all.sh` skips this class. A
/// method runs only when the runner's environment names its mode, set from the host as
/// `TEST_RUNNER_HEARTH_THERMO_VERIFY=<mode> xcodebuild test-without-building …`:
/// - `read`: whatever Home Assistant the simulator is signed in to, READ ONLY. It captures the
///   Home Screen and logs the Thermostat widget's accessibility labels. It never taps a key.
/// - `demo`: a throwaway Home Assistant `demo` instance only. It signs in, picks a thermostat and
///   rooms on the Widget page, and taps the widget's − / + and mode keys. Before any write it
///   checks that every thermostat offered (app) or drawn (widget) is one of the demo's three.
/// Nothing here names a host: the sign-in address and account come from the runner's environment
/// (`HEARTH_DEMO_ADDRESS`, `HEARTH_DEMO_USER`, `HEARTH_DEMO_PASS`), and the simulator's stored
/// sign-in decides where the app goes. Images go to the runner's Documents/renders.
@MainActor
final class ThermostatVerifyTests: XCTestCase {
    private let group = "34 Thermostat verification"
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private static let modeKey = "HEARTH_THERMO_VERIFY"
    /// The demo's climate entities: friendly name → entity id.
    private static let demoThermostats: [String: String] =
        ["Ecobee": "climate.ecobee", "HeatPump": "climate.heatpump", "Hvac": "climate.hvac"]
    /// A compact card's reading label (`ctHeroAccessibility`) for a demo thermostat, matched whole:
    /// "Ecobee 69.5°, the rooms' average" or "Ecobee, no reading". A real "Ecobee Thermostat …" fails.
    private static let demoHeroPattern =
        "^(Ecobee|HeatPump|Hvac)( -?[0-9]+(\\.[0-9])?°, the rooms' average|, no reading)$"

    private static func env(_ key: String) -> String? {
        let value = ProcessInfo.processInfo.environment[key]
        return value?.isEmpty == false ? value : nil
    }

    override func setUp() {
        continueAfterFailure = true
    }

    private func requireMode(_ mode: String) throws {
        try XCTSkipUnless(Self.env(Self.modeKey) == mode, "Set \(Self.modeKey)=\(mode) to run this")
    }

    private var appearance: Render.Appearance {
        Self.env("HEARTH_THERMO_APPEARANCE") == "light" ? .light : .dark
    }

    private var shotName: String { Self.env("HEARTH_THERMO_SHOT") ?? "thermo" }

    // MARK: - Read only

    /// The Home Screen's first page in the chosen appearance, and the widget's labels. No tap.
    func testRead1HomeScreen() throws {
        try requireMode("read")
        XCUIDevice.shared.appearance = appearance == .dark ? .dark : .light
        goHome()
        Render.settle(8)
        Render.shot("\(shotName)-home-\(appearance.rawValue)", group: group, reached: "Home Screen page 0",
                    shows: "Thermostat widgets", source: "live (read only)")
        NSLog("[ThermoVerify] read labels: %@", thermostatLabels().joined(separator: " | "))
    }

    // MARK: - Demo Home Assistant only

    /// Signs in to the address in `HEARTH_DEMO_ADDRESS` with the demo account.
    func testDemo0SignIn() throws {
        try requireMode("demo")
        let address = try XCTUnwrap(Self.env("HEARTH_DEMO_ADDRESS"), "HEARTH_DEMO_ADDRESS")
        let user = try XCTUnwrap(Self.env("HEARTH_DEMO_USER"), "HEARTH_DEMO_USER")
        let pass = try XCTUnwrap(Self.env("HEARTH_DEMO_PASS"), "HEARTH_DEMO_PASS")
        let app = XCUIApplication()
        app.launchArguments = ["-renderColorScheme", "dark"]
        app.launch()
        Render.settle(3)
        let field = app.textFields["home.example.com"]
        if !field.waitForExistence(timeout: 10) {
            NSLog("[ThermoVerify] no address field; tree: %@", app.debugDescription)
            XCTFail("the Connect to Home Assistant address field shows")
            return
        }
        // Discovery may have pre-filled a found server: clear the field, type the address, and go on
        // only if the field holds exactly that address. Never tap a discovered server's row.
        for _ in 0..<5 {
            let existing = (field.value as? String) ?? ""
            if existing.isEmpty || existing == "home.example.com" { break }
            // The cursor lands where the tap is: tap the trailing end, then delete backwards.
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
            Render.settle(0.5)
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count + 8))
        }
        if !field.hasFocus { field.tap() }
        field.typeText(address)
        let typed = (field.value as? String) ?? ""
        guard typed == address || typed == "https://" + address else {
            NSLog("[ThermoVerify] address field holds %d characters, expected %d", typed.count, address.count)
            XCTFail("the address field does not hold the demo address; nothing sent")
            app.terminate()
            return
        }
        app.buttons["Sign in"].firstMatch.tap()
        // ASWebAuthenticationSession asks "… Wants to Use … to Sign In": Continue.
        let proceed = springboard.buttons["Continue"]
        if proceed.waitForExistence(timeout: 10) { proceed.tap() }
        Render.settle(5)
        let web = app.webViews.firstMatch.exists ? app.webViews.firstMatch : springboard.webViews.firstMatch
        let userField = web.textFields.firstMatch
        guard userField.waitForExistence(timeout: 20) else {
            NSLog("[ThermoVerify] no web sign-in field: app webViews %d, springboard webViews %d",
                  app.webViews.count, springboard.webViews.count)
            XCTFail("the Home Assistant sign-in page shows")
            return
        }
        Render.shot("demo-signin-page", group: group, reached: "Sign in", shows: "HA login", source: "demo HA")
        userField.tap()
        userField.typeText(user)
        let passField = web.secureTextFields.firstMatch
        // A saved-password offer can take the first tap: dismiss it and tap until the field has focus.
        // The keyboard's form bar can cover the field: move on with its Next key (or Tab) first.
        // Close the keyboard (its Done key, else a tap on the page's heading), then tap the field.
        let done = app.buttons.matching(NSPredicate(format: "label IN %@", ["Done", "done"])).firstMatch
        if done.exists { done.tap() } else { web.staticTexts["Welcome home!"].tap() }
        Render.settle(1.5)
        NSLog("[ThermoVerify] keyboard after Done: %d", app.keyboards.count)
        for attempt in 0..<4 where app.keyboards.count == 0 {
            for source in [springboard, app] where source.buttons["Not Now"].exists { source.buttons["Not Now"].tap() }
            passField.coordinate(withNormalizedOffset: CGVector(dx: 0.25 + 0.1 * Double(attempt), dy: 0.6)).tap()
            Render.settle(1.2)
        }
        NSLog("[ThermoVerify] keyboard for the password: %d", app.keyboards.count)
        passField.typeText(pass + "\n")
        // The system may offer to save the password: Not Now. Then wait for the sheet to close.
        for _ in 0..<30 {
            Render.settle(1)
            for source in [springboard, app] where source.buttons["Not Now"].exists {
                source.buttons["Not Now"].tap()
            }
            if !app.webViews.firstMatch.exists, !springboard.webViews.firstMatch.exists { break }
        }
        Render.settle(6)
        Render.shot("demo-signed-in", group: group, reached: "Sign in + login", shows: "signed in", source: "demo HA")
        app.terminate()
    }

    /// The Widget page: picks `HEARTH_THERMO_PICK` (and `HEARTH_THERMO_ROOMS`, comma separated, when
    /// set), then captures the page and the Outside weather picker.
    func testDemo1WidgetSettings() throws {
        try requireMode("demo")
        let app = XCUIApplication()
        XCUIDevice.shared.appearance = appearance == .dark ? .dark : .light
        app.launchArguments = ["-widgetPage", "thermostat", "-renderColorScheme", appearance.rawValue]
        app.launch()
        Render.settle(4)
        if let pick = Self.env("HEARTH_THERMO_PICK") {
            // Before any tap: a pick that is not one of the demo's three stops the run here.
            guard let pickID = Self.demoThermostats[pick] else {
                XCTFail("HEARTH_THERMO_PICK is not a demo thermostat; nothing tapped")
                throw NotTheDemo(description: "non-demo pick")
            }
            try requireDemoAddress()
            try openRow(app, "Thermostat")
            try requireDemoPicker(app)
            let row = app.descendants(matching: .any)["settings.picker.\(pickID)"].firstMatch
            guard row.waitForExistence(timeout: 6) else {
                XCTFail("the demo's \(pickID) row shows")
                throw NotTheDemo(description: "no demo row")
            }
            row.tap()
            Render.settle(2)
        }
        if let rooms = Self.env("HEARTH_THERMO_ROOMS")?.split(separator: ",").map(String.init) {
            try openRow(app, "Room sensors")
            Render.settle(3)
            for room in rooms { tapRow(app, room); Render.settle(1) }
            Render.shot("demo-settings-rooms-\(appearance.rawValue)", group: group, reached: "Room sensors",
                        shows: "two rooms picked", source: "demo HA")
            goBack(app)
        }
        Render.settle(2)
        Render.shot("demo-settings-\(appearance.rawValue)", group: group, reached: "Widget page", shows: "settings rows",
                    source: "demo HA")
        NSLog("[ThermoVerify] settings rows: %@", rowLabels(app).joined(separator: " | "))
        if (try? openRow(app, "Outside weather")) != nil {
            Render.settle(4)
            Render.shot("demo-settings-weather-\(appearance.rawValue)", group: group, reached: "Outside weather",
                        shows: "weather choices", source: "demo HA")
            NSLog("[ThermoVerify] weather choices: %@", rowLabels(app).joined(separator: " | "))
            goBack(app)
        }
        Render.settle(1)
        app.terminate()
    }

    /// Taps the widget key whose label begins with `HEARTH_THERMO_TAP` ("Raise", "Lower", "Set Off",
    /// "Set Heat", …) on the widget in `HEARTH_THERMO_SIZE` (small = the narrower one), and captures
    /// the Home Screen at about 0.5 s, 2 s and 10 s.
    func testDemo2TapKey() throws {
        try requireMode("demo")
        let prefix = try XCTUnwrap(Self.env("HEARTH_THERMO_TAP"), "HEARTH_THERMO_TAP")
        XCUIDevice.shared.appearance = appearance == .dark ? .dark : .light
        goHome()
        Render.settle(6)
        try requireDemoWidget()
        let keys = springboard.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).allElementsBoundByIndex
            .filter(\.isHittable)
        XCTAssertFalse(keys.isEmpty, "a \(prefix) key shows")
        // The small card is the narrower widget: pick its key or the medium's by x position.
        let small = Self.env("HEARTH_THERMO_SIZE") == "small"
        guard let key = (small ? keys.min { $0.frame.minX < $1.frame.minX } : keys.max { $0.frame.minX < $1.frame.minX })
        else { return }
        NSLog("[ThermoVerify] before tap: %@", thermostatLabels().joined(separator: " | "))
        // The host can hold Home Assistant's reply (the demo container paused) to see the widget
        // while the call is outstanding: it waits for this marker, then the pause starts.
        if let wait = Double(Self.env("HEARTH_THERMO_PRETAP") ?? "") {
            NSLog("[ThermoVerify] PRETAP marker: tapping in %.1f s", wait)
            Render.settle(wait)
        }
        NSLog("[ThermoVerify] TAP now")
        key.tap()
        Render.settle(0.5)
        let early = thermostatLabels()
        Render.shot("\(shotName)-0.5s", group: group, reached: "tap \(prefix)", shows: "during the call", source: "demo HA")
        Render.settle(1.5)
        let mid = thermostatLabels()
        Render.shot("\(shotName)-2s", group: group, reached: "tap \(prefix) + 2 s", shows: "during the call",
                    source: "demo HA")
        Render.settle(8)
        let after = thermostatLabels()
        Render.shot("\(shotName)-10s", group: group, reached: "tap \(prefix) + 10 s", shows: "confirmed", source: "demo HA")
        NSLog("[ThermoVerify] at 0.5 s: %@", early.joined(separator: " | "))
        NSLog("[ThermoVerify] at 2 s: %@", mid.joined(separator: " | "))
        NSLog("[ThermoVerify] at 10 s: %@", after.joined(separator: " | "))
    }

    /// The Home Screen on the demo, captured and labelled, without a tap.
    func testDemo3Capture() throws {
        try requireMode("demo")
        XCUIDevice.shared.appearance = appearance == .dark ? .dark : .light
        goHome()
        Render.settle(Double(Self.env("HEARTH_THERMO_WAIT") ?? "") ?? 8)
        try requireDemoWidget()
        Render.shot("\(shotName)-\(appearance.rawValue)", group: group, reached: "Home Screen", shows: "Thermostat widgets",
                    source: "demo HA")
        NSLog("[ThermoVerify] capture labels: %@", thermostatLabels().joined(separator: " | "))
    }

    /// Lock Screen: tries to add the Thermostat's accessory widgets through the Lock Screen editor.
    /// Writes nothing to Home Assistant: the editor and the widget gallery only.
    func testDemo4LockScreen() throws {
        try requireMode("demo")
        XCUIDevice.shared.appearance = appearance == .dark ? .dark : .light
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        Render.settle(2)
        XCUIDevice.shared.press(.home)
        Render.settle(2)
        Render.shot("lock-before-\(appearance.rawValue)", group: group, reached: "Lock Screen", shows: "lock", source: "demo HA")
        NSLog("[ThermoVerify] lock tree: %@", springboard.debugDescription)
        let centre = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        centre.press(forDuration: 2.0)
        Render.settle(3)
        Render.shot("lock-editor-\(appearance.rawValue)", group: group, reached: "Lock Screen long press", shows: "editor",
                    source: "demo HA")
        NSLog("[ThermoVerify] editor tree: %@", springboard.debugDescription)
    }

    // MARK: - Fixtures only

    /// The Home Screen's first page in the chosen appearance: Home goes back to page 0. No tap on a
    /// widget, no Home Assistant: run it with the app in `-parityWidgetKit` fixture mode.
    func testFixture0HomeScreen() throws {
        try requireMode("fixture")
        XCUIDevice.shared.appearance = appearance == .dark ? .dark : .light
        goHome()
        // Past page 0 to the Today view, whatever page was shown, then one page back to page 0.
        for _ in 0..<12 { springboard.swipeRight(); Render.settle(0.4) }
        springboard.swipeLeft()
        Render.settle(8)
        Render.shot("\(shotName)-home-\(appearance.rawValue)", group: group, reached: "Home Screen page 0",
                    shows: "Thermostat medium and small", source: "fixture")
        NSLog("[ThermoVerify] home labels: %@", thermostatLabels().joined(separator: " | "))
    }

    /// The Lock Screen as it is, in the chosen appearance, with whatever widgets are placed on it.
    /// No editor, no tap, no Home Assistant: run it with the app in `-parityWidgetKit` fixture mode.
    func testFixture1LockScreen() throws {
        try requireMode("fixture")
        XCUIDevice.shared.appearance = appearance == .dark ? .dark : .light
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        Render.settle(2)
        XCUIDevice.shared.press(.home)
        Render.settle(6)
        Render.shot("\(shotName)-lock-\(appearance.rawValue)", group: group, reached: "Lock Screen",
                    shows: "Thermostat Lock Screen widgets", source: "fixture")
        NSLog("[ThermoVerify] lock labels: %@", thermostatLabels().joined(separator: " | "))
        XCUIDevice.shared.press(.home)
    }

    // MARK: - Helpers

    private struct NotTheDemo: Error, CustomStringConvertible {
        let description: String
    }

    /// Every write in demo mode needs the demo address configured for this run. The driver cannot
    /// read which address the app is signed in to (no screen shows it), so the drawn names below are
    /// the proof; a run without the demo address configured stops before any tap.
    private func requireDemoAddress() throws {
        guard Self.env("HEARTH_DEMO_ADDRESS") != nil else {
            XCTFail("HEARTH_DEMO_ADDRESS is not set; nothing tapped")
            throw NotTheDemo(description: "no demo address")
        }
    }

    /// Before a widget tap: every Thermostat card on screen reads exactly as a demo thermostat's
    /// (the whole label, `demoHeroPattern`). Fails and throws (never skips), so a stray mode setting
    /// can't press anyone's real thermostat, even one whose name starts like a demo's.
    private func requireDemoWidget() throws {
        try requireDemoAddress()
        let heroes = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@ OR label ENDSWITH %@", "the rooms' average", "no reading"))
            .allElementsBoundByIndex.map(\.label)
        let demo = NSPredicate(format: "SELF MATCHES %@", Self.demoHeroPattern)
        let foreign = heroes.filter { !demo.evaluate(with: $0) }
        guard !heroes.isEmpty, foreign.isEmpty else {
            XCTFail("the Thermostat widget is not the demo (\(heroes.count) cards, \(foreign.count) not demo); nothing sent")
            throw NotTheDemo(description: "not the demo")
        }
    }

    /// Before a pick: the thermostat list offers exactly the demo's three entities (and None), by
    /// the rows' entity ids. Any other thermostat offered stops the run.
    private func requireDemoPicker(_ app: XCUIApplication) throws {
        Render.settle(4)
        let rows = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "settings.picker."))
            .allElementsBoundByIndex.map(\.identifier)
        let offered = Set(rows).subtracting(["settings.picker.none"])
        let expected = Set(Self.demoThermostats.values.map { "settings.picker.\($0)" })
        guard offered == expected else {
            Render.shot("demo-picker-unexpected", group: group, reached: "Thermostat picker", shows: "picker",
                        source: "demo HA")
            NSLog("[ThermoVerify] picker rows: %d offered, %d demo, %d other", offered.count,
                  offered.intersection(expected).count, offered.subtracting(expected).count)
            XCTFail("the thermostat list is not exactly the demo's (\(offered.count) rows); nothing picked")
            throw NotTheDemo(description: "not the demo picker")
        }
    }

    private func openRow(_ app: XCUIApplication, _ title: String) throws {
        // The row reads "<title>, <subtitle>"; the page title can also read "Thermostat".
        // The Widget page is a sheet over Settings, whose own "Thermostat, Choose thermostat" row is
        // also in the tree: the sheet's row is the last match.
        let query = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title + ","))
        var row = query.allElementsBoundByIndex.last ?? query.firstMatch
        for _ in 0..<6 where !row.isHittable {
            app.swipeUp(velocity: .slow)
            Render.settle(0.8)
            row = query.allElementsBoundByIndex.last ?? query.firstMatch
        }
        NSLog("[ThermoVerify] opening row: %@ (%d matches)", row.label, query.count)
        guard row.exists else {
            // Demo mode only: the labels are the demo's.
            NSLog("[ThermoVerify] buttons: %@", rowLabels(app).prefix(40).joined(separator: " | "))
            XCTFail("the \(title) row shows")
            throw NotTheDemo(description: "no \(title) row")
        }
        row.tap()
        Render.settle(2)
    }

    private func tapRow(_ app: XCUIApplication, _ name: String) {
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        if row.waitForExistence(timeout: 6) { row.tap() } else {
            let text = app.staticTexts[name]
            XCTAssertTrue(text.waitForExistence(timeout: 3), "\(name) is offered")
            text.tap()
        }
    }

    private func goBack(_ app: XCUIApplication) {
        let back = app.navigationBars.buttons.firstMatch
        if back.exists { back.tap() } else {
            let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.0, dy: 0.5))
            edge.press(forDuration: 0.05, thenDragTo: edge.withOffset(CGVector(dx: 300, dy: 0)))
        }
        Render.settle(1.5)
    }

    private func rowLabels(_ app: XCUIApplication) -> [String] {
        app.buttons.allElementsBoundByIndex.map(\.label)
    }

    /// The Thermostat cards' labels: hero, keys, readings and Lock Screen summaries.
    private func thermostatLabels() -> [String] {
        let words = ["the rooms' average", "no reading", "Raise ", "Lower ", "Set ", ", on", "Outside "]
        let format = words.map { _ in "label CONTAINS %@" }.joined(separator: " OR ")
        return springboard.descendants(matching: .any).matching(NSPredicate(format: format, argumentArray: words))
            .allElementsBoundByIndex.map(\.label)
    }

    private func goHome() {
        XCUIDevice.shared.press(.home)
        Render.settle(1.2)
        XCUIDevice.shared.press(.home)
        Render.settle(1.2)
    }
}
