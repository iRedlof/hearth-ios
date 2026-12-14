import XCTest

/// Lights redesign verification drivers (Task 13), not renders: `run_all.sh` skips this class. A
/// method runs only when the runner's environment names its mode, set from the host as
/// `TEST_RUNNER_HEARTH_LIGHTS_VERIFY=<mode> xcodebuild test-without-building …`:
/// - `live`: whatever Home Assistant the simulator is signed in to, READ ONLY. It captures the Home
///   Screen pages, the Hidden lights page and All lights, and turns the Lights widgets' page with
///   "Next page" (that writes the App Group page index only). It never taps a light tile, a switch,
///   a brightness bar or All off; scrolls start at the screen's left edge, where no control is.
/// - `demo`: a throwaway Home Assistant `demo` instance only. It taps a tile, sets a brightness,
///   switches a light on the Hidden lights page, presses All off and turns a page.
/// Nothing here names a host: the simulator's stored sign-in decides where the app goes. Images go
/// to the runner's Documents/renders, like the walker's.
@MainActor
final class LightsVerifyTests: XCTestCase {
    private let group = "33 Lights verification"
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private static let modeKey = "HEARTH_LIGHTS_VERIFY"
    /// Demo mode: the off light whose tile is tapped (`HEARTH_DEMO_TAP_LIGHT`, e.g. a template light
    /// whose turn_on waits, so the pending read stays long enough to see), and the lit light hidden.
    private static var demoTapLight: String {
        ProcessInfo.processInfo.environment["HEARTH_DEMO_TAP_LIGHT"] ?? "Demo Porch Lamp"
    }
    private static let demoHiddenLight = "Kitchen Lights"
    private static let homePages = 7

    override func setUp() {
        continueAfterFailure = true
    }

    private func requireMode(_ mode: String) throws {
        let current = ProcessInfo.processInfo.environment[Self.modeKey]
        try XCTSkipUnless(current == mode, "Set \(Self.modeKey)=\(mode) to run this")
    }

    private var appearance: Render.Appearance {
        ProcessInfo.processInfo.environment["HEARTH_LIGHTS_APPEARANCE"] == "light" ? .light : .dark
    }

    // MARK: - Live, read only

    /// Every Home Screen page, light and dark, without touching a widget.
    func testLive1HomeScreenPages() throws {
        try requireMode("live")
        for look in [Render.Appearance.light, .dark] {
            XCUIDevice.shared.appearance = look == .dark ? .dark : .light
            goHome(page: 0)
            Render.settle(6)
            for page in 0..<Self.homePages {
                Render.shot("home-p\(page)-\(look.rawValue)", group: group, reached: "Home Screen page \(page)",
                            shows: "placed widgets, current data", source: "live (read only)")
                swipePage(left: true)
                Render.settle(2.5)
            }
        }
    }

    /// The Hidden lights page after the first suggestion pass. Reads only: no switch is touched.
    func testLive2HiddenLights() throws {
        try requireMode("live")
        let app = openHiddenLights()
        XCTAssertTrue(waitForLoaded(app, timeout: 40), "Hidden lights loaded")
        Render.settle(1.5)
        let switches = app.switches.allElementsBoundByIndex
        let shown = switches.filter { Self.isOn($0) }.count
        NSLog("[LightsVerify] hidden-lights rows=%d shown=%d hidden=%d", switches.count, shown, switches.count - shown)
        captureByLeftEdgeScroll(app, base: "live-hidden-\(appearance.rawValue)", shows: "Hidden lights, first pass")
        app.terminate()
    }

    /// All lights on the real lights. Reads only.
    func testLive3AllLights() throws {
        try requireMode("live")
        let app = openAllLights()
        Render.settle(4)
        captureByLeftEdgeScroll(app, base: "live-all-\(appearance.rawValue)", shows: "All lights", maxSteps: 6)
        app.terminate()
    }

    /// The Lights widgets on page 1, then "Next page" on each: page 2. Writes the page index only.
    func testLive4WidgetPageTurn() throws {
        try requireMode("live")
        XCUIDevice.shared.appearance = appearance == .dark ? .dark : .light
        let page = Int(ProcessInfo.processInfo.environment["HEARTH_LIGHTS_HOME_PAGE"] ?? "") ?? 0
        goHome(page: page)
        Render.settle(5)
        logPagers("before")
        Render.shot("live-widgets-p1-\(appearance.rawValue)", group: group, reached: "Home Screen",
                    shows: "Lights widgets, page 1", source: "live (read only)")
        turnPages(forward: true)
        Render.settle(5)
        logPagers("after next")
        Render.shot("live-widgets-p2-\(appearance.rawValue)", group: group, reached: "Home Screen + Next page",
                    shows: "Lights widgets, page 2", source: "live (read only)")
    }

    /// Back to page 1 with "Previous page" (page index only).
    func testLive5WidgetPageBack() throws {
        try requireMode("live")
        let page = Int(ProcessInfo.processInfo.environment["HEARTH_LIGHTS_HOME_PAGE"] ?? "") ?? 0
        goHome(page: page)
        Render.settle(4)
        turnPages(forward: false)
        Render.settle(4)
        logPagers("after previous")
    }

    // MARK: - Fixture: the brightness bar and the page's scroll (ruling P26)

    /// On the All lights fixture (no Home Assistant): a vertical swipe that starts on a brightness
    /// bar scrolls the page and sends no level; a sideways drag on the bar moves it.
    func testFixtureBarScrollsVerticallyAndAdjustsSideways() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-allLightsFixture", "scrolled", "-renderColorScheme", "light"]
        app.launch()
        let bar = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Brightness'")).firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 10), "a brightness bar shows")
        Render.settle(1.5)
        // Control: the same swipe from a row's name, off the bar, must scroll; then back down.
        let controlStart = bar.frame.minY
        let name = app.staticTexts["Pantry Light"]
        if name.exists {
            let from = name.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -260)),
                       withVelocity: .slow, thenHoldForDuration: 0.2)
            Render.settle(1.5)
            NSLog("[LightsVerify] control swipe off the bar: bar y %.0f -> %.0f", controlStart, bar.frame.minY)
            let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.3))
            edge.press(forDuration: 0.05, thenDragTo: edge.withOffset(CGVector(dx: 0, dy: 260)),
                       withVelocity: .slow, thenHoldForDuration: 0.2)
            Render.settle(1.5)
        }
        let before = (y: bar.frame.minY, value: bar.value as? String ?? "")
        let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -260)),
                    withVelocity: .slow, thenHoldForDuration: 0.2)
        Render.settle(1.5)
        let moved = bar.exists ? bar.frame.minY : -.infinity
        NSLog("[LightsVerify] vertical swipe on bar: y %.0f -> %.0f, value %@ -> %@", before.y, moved, before.value,
              bar.value as? String ?? "gone")
        XCTAssertLessThan(moved, before.y - 100, "the page scrolled")
        XCTAssertEqual(bar.value as? String, before.value, "the vertical swipe sent no level")
        Render.shot("fixture-bar-after-vertical", group: group, reached: "vertical swipe on bar", shows: "page scrolled",
                    source: "fixture")
        let target = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Brightness'")).firstMatch
        XCTAssertTrue(target.isHittable, "a bar is on screen to drag")
        let from = target.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        let to = target.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        let valueBefore = target.value as? String ?? ""
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.2)
        Render.settle(2.5)
        let valueAfter = target.value as? String ?? ""
        NSLog("[LightsVerify] sideways drag on bar: value %@ -> %@", valueBefore, valueAfter)
        XCTAssertNotEqual(valueAfter, valueBefore, "the sideways drag moved the bar")
        Render.shot("fixture-bar-after-sideways", group: group, reached: "sideways drag on bar", shows: "level moved",
                    source: "fixture")
        app.terminate()
    }

    // MARK: - Demo Home Assistant only

    /// A tile tap: "Turning on…" while Home Assistant confirms, then "On".
    func testDemo1TileToggle() throws {
        try requireMode("demo")
        goHome(page: 0)
        Render.settle(5)
        try requireDemoWidget()
        let tile = springboard.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", Self.demoTapLight + ",")).firstMatch
        // The light may sit on a later page: turn pages (page index only) until its tile shows.
        for _ in 0..<4 where !tile.waitForExistence(timeout: 3) {
            springboard.buttons.matching(NSPredicate(format: "label == 'Next page'")).firstMatch.tap()
            Render.settle(3)
        }
        XCTAssertTrue(tile.waitForExistence(timeout: 5), "the \(Self.demoTapLight) tile is on the widget")
        NSLog("[LightsVerify] tile before: %@", tile.label)
        tile.tap()
        Render.settle(0.8)
        var during = labels(prefix: Self.demoTapLight + ",")
        Render.shot("demo-tile-pending", group: group, reached: "tile tap", shows: "pending tile", source: "demo HA")
        Render.settle(2.2)
        during += labels(prefix: Self.demoTapLight + ",")
        Render.shot("demo-tile-pending-3s", group: group, reached: "tile tap + 3 s", shows: "pending tile", source: "demo HA")
        NSLog("[LightsVerify] tile during: %@", during.joined(separator: " | "))
        Render.settle(8)
        let after = labels(prefix: Self.demoTapLight + ",")
        NSLog("[LightsVerify] tile after: %@", after.joined(separator: " | "))
        Render.shot("demo-tile-confirmed", group: group, reached: "tile tap + 10 s", shows: "confirmed tile", source: "demo HA")
        XCTAssertTrue(during.contains { $0.contains("Turning on") }, "pending read: \(during)")
        XCTAssertTrue(after.contains { $0.hasSuffix(", On") || $0.contains(", On ·") }, "confirmed read: \(after)")
    }

    /// A tap on the first brightness bar, at 30%.
    func testDemo2Brightness() throws {
        try requireMode("demo")
        let app = openAllLights()
        Render.settle(4)
        try requireDemoApp(app)
        let bar = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Brightness'")).firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 10), "a brightness bar shows")
        NSLog("[LightsVerify] brightness before: %@", String(describing: bar.value))
        Render.shot("demo-brightness-before", group: group, reached: "All lights", shows: "brightness before", source: "demo HA")
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap()
        Render.settle(5)
        NSLog("[LightsVerify] brightness after: %@", String(describing: bar.value))
        Render.shot("demo-brightness-after", group: group, reached: "All lights + bar tap", shows: "brightness after", source: "demo HA")
        app.terminate()
    }

    /// Hides one lit light on the Hidden lights page, then reads the switch back after a relaunch.
    func testDemo3HiddenSwitchSurvivesRelaunch() throws {
        try requireMode("demo")
        var app = openHiddenLights()
        XCTAssertTrue(waitForLoaded(app, timeout: 30), "Hidden lights loaded")
        try requireDemoApp(app)
        let toggle = app.switches[Self.demoHiddenLight]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "\(Self.demoHiddenLight) has a switch")
        NSLog("[LightsVerify] hidden switch before: %@", String(describing: toggle.value))
        if Self.isOn(toggle) { toggle.tap() }
        Render.settle(1.5)
        NSLog("[LightsVerify] hidden switch after tap: %@", String(describing: toggle.value))
        Render.shot("demo-hidden-switched", group: group, reached: "Hidden lights + switch", shows: "light hidden", source: "demo HA")
        app.terminate()
        app = openHiddenLights()
        XCTAssertTrue(waitForLoaded(app, timeout: 30), "Hidden lights loaded again")
        let again = app.switches[Self.demoHiddenLight]
        XCTAssertTrue(again.waitForExistence(timeout: 5))
        NSLog("[LightsVerify] hidden switch after relaunch: %@", String(describing: again.value))
        XCTAssertFalse(Self.isOn(again), "the light stays hidden after a relaunch")
        Render.shot("demo-hidden-relaunched", group: group, reached: "relaunch", shows: "still hidden", source: "demo HA")
        app.terminate()
    }

    /// All off from All lights.
    func testDemo4AllOff() throws {
        try requireMode("demo")
        let app = openAllLights()
        Render.settle(4)
        try requireDemoApp(app)
        let allOff = app.buttons["All off"]
        XCTAssertTrue(allOff.waitForExistence(timeout: 10), "All off shows")
        Render.shot("demo-alloff-before", group: group, reached: "All lights", shows: "before All off", source: "demo HA")
        allOff.tap()
        Render.settle(6)
        Render.shot("demo-alloff-after", group: group, reached: "All lights + All off", shows: "after All off", source: "demo HA")
        app.terminate()
    }

    /// "Next page" on the medium widget; the host reloads the widget and runs `testDemo6` after.
    func testDemo5PageTurn() throws {
        try requireMode("demo")
        goHome(page: 0)
        Render.settle(5)
        try requireDemoWidget()
        logPagers("before")
        let next = springboard.buttons.matching(NSPredicate(format: "label == 'Next page'")).firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 10), "a Next page button shows")
        next.tap()
        Render.settle(4)
        logPagers("after next")
        Render.shot("demo-page-turned", group: group, reached: "Next page", shows: "page 2", source: "demo HA")
    }

    /// After the host reloaded the widget (reinstall): the page it shows.
    func testDemo6PageAfterReload() throws {
        try requireMode("demo")
        goHome(page: 0)
        Render.settle(8)
        logPagers("after reload")
        Render.shot("demo-page-after-reload", group: group, reached: "widget reload", shows: "page kept", source: "demo HA")
    }

    // MARK: - Helpers

    /// The throwaway HA `demo` instance's lights: its own six plus the "Demo …" template lights.
    private static let demoLightNames: Set<String> = [
        "Bed Light", "Ceiling Lights", "Kitchen Lights", "Office RGBW Lights", "Living Room RGBWW Lights",
        "Entrance Color + White Lights",
    ]
    private static func isDemoLight(_ name: String) -> Bool {
        demoLightNames.contains(name) || name.hasPrefix("Demo ")
    }
    private struct NotTheDemo: Error, CustomStringConvertible {
        let description: String
    }

    /// Before any write from the Home Screen: every Lights tile must be a demo light. Fails (never
    /// skips), so a stray mode setting can't tap anyone's real lights.
    private func requireDemoWidget() throws {
        let tiles = springboard.buttons.matching(NSPredicate(
            format: "label MATCHES %@", ".+, (On|Off|Unavailable|Turning on…|Turning off…).*"))
            .allElementsBoundByIndex.map(\.label)
        let names = tiles.map { String($0.split(separator: ",", maxSplits: 1).first ?? "") }
        try requireDemo(names, where: "the Lights widget")
    }

    /// Before any write in the app: All lights reads "N lights in M rooms" and every row (switch)
    /// is a demo light; on Hidden lights every row is.
    private func requireDemoApp(_ app: XCUIApplication) throws {
        if app.staticTexts["All lights"].exists {
            let subtitle = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "\\d+ lights? in \\d+ rooms?"))
            guard subtitle.firstMatch.exists else {
                XCTFail("All lights shows no \"N lights in M rooms\" subtitle: not the demo")
                throw NotTheDemo(description: "no All lights subtitle")
            }
        }
        try requireDemo(app.switches.allElementsBoundByIndex.map(\.label), where: "the app")
    }

    private func requireDemo(_ names: [String], where place: String) throws {
        let foreign = names.filter { !Self.isDemoLight($0) }.count
        guard !names.isEmpty, foreign == 0 else {
            // Counts only: a real home's names never reach the log.
            XCTFail("\(place) is not the demo Home Assistant (\(names.count) lights, \(foreign) not demo); nothing sent")
            throw NotTheDemo(description: "not the demo")
        }
    }

    /// A switch reads "On"/"Off" (HearthSwitch) or "1"/"0" (a system Toggle).
    private static func isOn(_ element: XCUIElement) -> Bool {
        ["1", "On"].contains(element.value as? String ?? "")
    }

    private func openHiddenLights() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-widgetPage", "lights", "-renderColorScheme", appearance.rawValue]
        XCUIDevice.shared.appearance = appearance == .dark ? .dark : .light
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Hidden lights'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the Hidden lights row shows")
        row.tap()
        XCTAssertTrue(app.staticTexts["Hidden lights"].waitForExistence(timeout: 10), "Hidden lights opens")
        return app
    }

    private func openAllLights() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-renderColorScheme", appearance.rawValue]
        XCUIDevice.shared.appearance = appearance == .dark ? .dark : .light
        app.launch()
        Render.settle(3)
        XCUIDevice.shared.system.open(URL(string: "hearth://lights")!)
        XCTAssertTrue(app.staticTexts["All lights"].waitForExistence(timeout: 15), "All lights opens")
        return app
    }

    /// The page has rows (or its empty/failed note) once the "Reading" row is gone.
    private func waitForLoaded(_ app: XCUIApplication, timeout: TimeInterval) -> Bool {
        let reading = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Reading'")).firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !reading.exists, app.switches.count > 0 || app.staticTexts.count > 4 { return true }
            Render.settle(1)
        }
        return false
    }

    /// Captures the screen, then drags up from the left edge (no control lives there) until it stops moving.
    private func captureByLeftEdgeScroll(_ app: XCUIApplication, base: String, shows: String, maxSteps: Int = 30) {
        var index = 0
        Render.shot("\(base)-\(index)", group: group, reached: "live", shows: shows, source: "live (read only)")
        var last = Render.screenHash()
        while index < maxSteps {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.78))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.30))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
            Render.settle(1)
            let hash = Render.screenHash()
            if hash == last { break }
            index += 1
            Render.shot("\(base)-\(index)", group: group, reached: "live + scroll \(index)", shows: shows,
                        source: "live (read only)")
            last = hash
        }
    }

    /// Home Screen page `page` (0 is the first): Home twice lands on the first page.
    private func goHome(page: Int) {
        XCUIDevice.shared.press(.home)
        Render.settle(1.2)
        XCUIDevice.shared.press(.home)
        Render.settle(1.2)
        for _ in 0..<page {
            swipePage(left: true)
            Render.settle(1.5)
        }
    }

    /// A horizontal drag that starts in the screen-edge gutter, outside every widget (widgets stop
    /// about 4% from each edge), so it can't begin on a tile or the pager's ▲ / ▼ keys.
    private func swipePage(left: Bool) {
        let from = springboard.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.99 : 0.01, dy: 0.5))
        let to = springboard.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.2 : 0.8, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
    }

    private func turnPages(forward: Bool) {
        let label = forward ? "Next page" : "Previous page"
        let buttons = springboard.buttons.matching(NSPredicate(format: "label == %@", label)).allElementsBoundByIndex
        NSLog("[LightsVerify] %@ buttons: %d", label, buttons.count)
        for button in buttons where button.isHittable {
            button.tap()
            Render.settle(2)
        }
    }

    private func labels(prefix: String) -> [String] {
        springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).allElementsBoundByIndex.map(\.label)
    }

    private func logPagers(_ when: String) {
        let pagers = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'Page ' AND label CONTAINS ' of '")).allElementsBoundByIndex
            .map(\.label)
        NSLog("[LightsVerify] pagers %@: %@", when, pagers.joined(separator: " | "))
    }
}
