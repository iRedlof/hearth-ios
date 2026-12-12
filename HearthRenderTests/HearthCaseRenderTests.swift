import XCTest

/// The Settings pages in the demo house's `-demoCase` variants (docs/RENDER-HARNESS.md), dark only,
/// for the side-by-side with the Android SettingsFixtureActivity cases of the same names. Images are
/// `c-<case>--<page>-<scroll>-dark.png`. Each case is split in batches that stay inside
/// `Render.maxLaunchesPerTest`: A (10 launches: Home, Home Assistant, ChargePoint and its alerts,
/// Morning commute, Add a widget, Card style twice, Goodnight, Routines), B (9 launches: every widget
/// page) and, for the picker cases, C (one launch per picker).
@MainActor
final class HearthCaseRenderTests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = true
        Render.beginTest()
    }

    private static let widgetKinds = ["car", "alarm", "thermostat", "quick", "lights", "favourites",
                                      "activity", "battery", "chargePoint"]

    private func group(_ demoCase: String) -> String { "20 Case \(demoCase)" }

    private func source(_ demoCase: String) -> String { "demo house, -demoCase \(demoCase)" }

    /// One launch in `demoCase`: `args`, captured from top to bottom as `c-<case>--<page>-<i>`.
    private func page(_ demoCase: String, _ name: String, _ args: [String], shows: String,
                      first prepare: ((XCUIApplication) -> Void)? = nil) {
        let all = ["-demoCase", demoCase] + args
        let app = Render.launch(all, appearance: .dark)
        prepare?(app)
        Render.captureScroll(Render.scrollView(app), base: "c-\(demoCase)--\(name)", appearance: .dark,
                             group: group(demoCase), reached: "launch -demoHouse " + all.joined(separator: " "),
                             shows: shows, source: source(demoCase))
        app.terminate()
    }

    /// Home Assistant's own check: the page only learns the server is unreachable when it checks.
    private func checkConnection(_ app: XCUIApplication) {
        guard Render.tap(app, "Check connection", settleSeconds: 3) else {
            Render.gap("c-check-connection", group: "20 Cases", reason: "Check connection not hittable")
            return
        }
    }

    /// The ChargePoint page's Alerts row, scrolled to, then the Alerts page it pushes.
    private func openAlerts(_ app: XCUIApplication) -> Bool {
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Alerts")).firstMatch
        var swipes = 0
        while !(row.exists && row.isHittable), swipes < 5 {
            Render.scrollView(app).swipeUp(velocity: .slow)
            Render.settle(0.8)
            swipes += 1
        }
        guard row.exists, row.isHittable else { return false }
        row.tap()
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline {
            if Render.showsScreen(app, title: "Alerts") { Render.settle(0.8); return true }
            Render.settle(0.3)
        }
        return false
    }

    // MARK: - Batches

    private func pagesA(_ demoCase: String) {
        let unreachable = demoCase == "offline" || demoCase == "discoveryFailed"
        page(demoCase, "02-home", [], shows: "Home")
        page(demoCase, "03-ha", ["-demoHomeAssistant"],
             shows: unreachable ? "Home Assistant page after Check connection" : "Home Assistant page",
             first: unreachable ? { self.checkConnection($0) } : nil)
        page(demoCase, "05-cp", ["-demoChargePoint"], shows: "ChargePoint page")
        let all = ["-demoCase", demoCase, "-demoChargePoint"]
        let app = Render.launch(all, appearance: .dark)
        if openAlerts(app) {
            Render.captureScroll(Render.scrollView(app), base: "c-\(demoCase)--05-cp-alerts", appearance: .dark,
                                 group: group(demoCase), reached: "launch -demoHouse " + all.joined(separator: " ")
                                    + " → Alerts", shows: "ChargePoint alerts page", source: source(demoCase))
        } else {
            Render.gap("c-\(demoCase)--05-cp-alerts", group: group(demoCase), reason: "Alerts row did not open its page")
        }
        app.terminate()
        page(demoCase, "05-cp-morningcommute", ["-morningCommute"], shows: "Morning commute page")
        page(demoCase, "06-addgallery", ["-addGallery"], shows: "Add a widget gallery")
        page(demoCase, "06-cardstyle", ["-cardStyle"], shows: "Card style (All cards)")
        page(demoCase, "06-cardstyle-chargepoint", ["-cardStyle", "chargePoint"],
             shows: "Card style for the ChargePoint widget")
        page(demoCase, "08-goodnight", ["-goodnight"], shows: "Goodnight key page")
        page(demoCase, "08-routines", ["-routines"], shows: "Routines page")
    }

    private func pagesB(_ demoCase: String) {
        for kind in Self.widgetKinds {
            page(demoCase, "07-widget-\(kind.lowercased())", ["-widgetPage", kind], shows: "Widget page: \(kind)")
        }
    }

    private func pickers(_ demoCase: String, _ names: [String]) {
        for name in names {
            page(demoCase, "04-picker-\(name)", ["-demoPicker", name], shows: "Picker sheet: \(name)")
        }
    }

    func testCase01ChargepointOnlyA() { pagesA("chargepointOnly") }
    func testCase01ChargepointOnlyB() { pagesB("chargepointOnly") }
    func testCase02HaWithoutAlarmA() { pagesA("haWithoutAlarm") }
    func testCase02HaWithoutAlarmB() { pagesB("haWithoutAlarm") }
    func testCase03LockOnlyA() { pagesA("lockOnly") }
    func testCase03LockOnlyB() { pagesB("lockOnly") }
    func testCase04OfflineA() { pagesA("offline") }
    func testCase04OfflineB() { pagesB("offline") }
    func testCase05DiscoveryFailedA() { pagesA("discoveryFailed") }
    func testCase05DiscoveryFailedB() { pagesB("discoveryFailed") }
    func testCase06PickerMissingA() { pagesA("pickerMissing") }
    func testCase06PickerMissingB() { pagesB("pickerMissing") }
    func testCase06PickerMissingC() { pickers("pickerMissing", ["garage", "sensors", "lights", "scripts", "favourites"]) }
    func testCase07PickerOverLimitA() { pagesA("pickerOverLimit") }
    func testCase07PickerOverLimitB() { pagesB("pickerOverLimit") }
    func testCase07PickerOverLimitC() { pickers("pickerOverLimit", ["scripts", "favourites"]) }
    func testCase08PickersA() { pagesA("pickers") }
    func testCase08PickersB() { pagesB("pickers") }
    func testCase08PickersC() {
        pickers("pickers", ["alarm", "lock", "garage", "thermostat", "sensors", "lights", "scripts", "favourites"])
    }

    // MARK: - Scratch (2026-12-06 recapture): Alarm page → Doors picker, new with the Alarm doors work

    /// The Alarm widget page's Doors row, scrolled to, then the Doors picker it pushes.
    private func openDoors(_ app: XCUIApplication) -> Bool {
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Doors")).firstMatch
        var swipes = 0
        while !(row.exists && row.isHittable), swipes < 5 {
            Render.scrollView(app).swipeUp(velocity: .slow)
            Render.settle(0.8)
            swipes += 1
        }
        guard row.exists, row.isHittable else { return false }
        row.tap()
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline {
            if Render.showsScreen(app, title: "Doors") { Render.settle(0.8); return true }
            Render.settle(0.3)
        }
        return false
    }

    private func alarmDoors(_ demoCase: String?) {
        let args = (demoCase.map { ["-demoCase", $0] } ?? []) + ["-widgetPage", "alarm"]
        let base = demoCase.map { "c-\($0)--07-widget-alarm-doors" } ?? "07-widget-alarm-doors"
        let grp = demoCase.map(group) ?? "07 Widget pages"
        let app = Render.launch(args, appearance: .dark)
        if openDoors(app) {
            Render.captureScroll(Render.scrollView(app), base: base, appearance: .dark, group: grp,
                                 reached: "launch -demoHouse " + args.joined(separator: " ") + " → Doors",
                                 shows: "Doors picker pushed from the Alarm page",
                                 source: demoCase.map(source) ?? "demo house")
        } else {
            Render.gap(base, group: grp, reason: "Doors row did not open its picker")
        }
        app.terminate()
    }

    func testCase09AlarmDoors() {
        alarmDoors(nil)
        for c in ["haWithoutAlarm", "lockOnly", "offline", "discoveryFailed", "pickerMissing", "pickerOverLimit", "pickers"] {
            alarmDoors(c)
        }
    }

    /// Home and the Home Assistant page alone in each case (the settings-home review's pages), so a
    /// re-render does not redraw the whole case. 8 launches each.
    private func homePages(_ cases: [String]) {
        for demoCase in cases {
            let unreachable = demoCase == "offline" || demoCase == "discoveryFailed"
            page(demoCase, "02-home", [], shows: "Home")
            page(demoCase, "03-ha", ["-demoHomeAssistant"],
                 shows: unreachable ? "Home Assistant page after Check connection" : "Home Assistant page",
                 first: unreachable ? { self.checkConnection($0) } : nil)
        }
    }

    /// Home and the Look pages in each case (the settings-style review and Home's Card style row),
    /// 4 launches a case.
    private func lookPages(_ cases: [String]) {
        for demoCase in cases {
            page(demoCase, "02-home", [], shows: "Home")
            page(demoCase, "06-addgallery", ["-addGallery"], shows: "Add a widget gallery")
            page(demoCase, "06-cardstyle", ["-cardStyle"], shows: "Card style (All cards)")
            page(demoCase, "06-cardstyle-chargepoint", ["-cardStyle", "chargePoint"],
                 shows: "Card style for the ChargePoint widget")
        }
    }

    func testCase12LookPagesA() { lookPages(["chargepointOnly", "haWithoutAlarm", "lockOnly"]) }
    func testCase12LookPagesB() { lookPages(["offline", "discoveryFailed", "pickerMissing"]) }
    func testCase12LookPagesC() { lookPages(["pickerOverLimit", "pickers"]) }

    /// The Home Assistant page and the ChargePoint pages alone in each case (the settings-final
    /// changes: no Devices list, Done charging, Morning commute's When/Workplace, the plug rows).
    /// 4 launches a case.
    private func settingsFinalPages(_ cases: [String]) {
        for demoCase in cases {
            let unreachable = demoCase == "offline" || demoCase == "discoveryFailed"
            page(demoCase, "03-ha", ["-demoHomeAssistant"],
                 shows: unreachable ? "Home Assistant page after Check connection" : "Home Assistant page",
                 first: unreachable ? { self.checkConnection($0) } : nil)
            page(demoCase, "05-cp", ["-demoChargePoint"], shows: "ChargePoint page")
            let all = ["-demoCase", demoCase, "-demoChargePoint"]
            let app = Render.launch(all, appearance: .dark)
            if openAlerts(app) {
                Render.captureScroll(Render.scrollView(app), base: "c-\(demoCase)--05-cp-alerts", appearance: .dark,
                                     group: group(demoCase), reached: "launch -demoHouse " + all.joined(separator: " ")
                                        + " → Alerts", shows: "ChargePoint alerts page", source: source(demoCase))
            } else {
                Render.gap("c-\(demoCase)--05-cp-alerts", group: group(demoCase), reason: "Alerts row did not open its page")
            }
            app.terminate()
            page(demoCase, "05-cp-morningcommute", ["-morningCommute"], shows: "Morning commute page")
        }
    }

    func testCase13SettingsFinalA() { settingsFinalPages(["chargepointOnly", "haWithoutAlarm", "lockOnly"]) }
    func testCase13SettingsFinalB() { settingsFinalPages(["offline", "discoveryFailed", "pickerMissing"]) }
    func testCase13SettingsFinalC() { settingsFinalPages(["pickerOverLimit", "pickers"]) }

    func testCase11HomePagesA() { homePages(["chargepointOnly", "haWithoutAlarm", "lockOnly", "offline"]) }
    func testCase11HomePagesB() { homePages(["discoveryFailed", "pickerMissing", "pickerOverLimit", "pickers"]) }

    /// Scratch: the Home Assistant page when the session has expired (the walker's 03-ha-needssignin
    /// fixture draws "Not set up").
    func testCase10HaNeedsSignIn() {
        let args = ["-demoSessionExpired", "-demoHomeAssistant"]
        let app = Render.launch(args, appearance: .dark)
        Render.captureScroll(Render.scrollView(app), base: "x-03-ha-needssignin", appearance: .dark,
                             group: "03 Home Assistant", reached: "launch -demoHouse " + args.joined(separator: " "),
                             shows: "Home Assistant page, session expired", source: "demo house (refresh token dropped)")
        app.terminate()
    }

    /// Plan Phase 3a Task 5: the ChargePoint page while Hearth Brain runs ChargePoint
    /// (`-cpPageBrain <state>`, mock runtime), light and dark. A: 8 launches.
    func testBrainModeChargePointPageA() {
        brainPages(["on", "rejected", "unreachable", "notAllowed"])
    }

    /// B: the remaining states (8 launches) and Home's Connections row in each state (2 launches).
    func testBrainModeChargePointPageB() {
        brainPages(["haSignIn", "startingUp", "update", "failedRead"])
        for appearance in [Render.Appearance.light, .dark] {
            let args = ["-connectionsBrain"]
            let app = Render.launch(args, appearance: appearance, demoHouse: false)
            Render.captureScroll(Render.scrollView(app), base: "cp-brain-home-connections", appearance: appearance,
                                 group: "21 Hearth Brain", reached: "launch " + args.joined(separator: " "),
                                 shows: "Home Connections row, each Hearth Brain state", source: "fixture")
            app.terminate()
        }
    }

    /// Brain mode learned only after the page opened on its sign-in route: the route never opens
    /// (`afterProbe`), or the open sign-in sheet closes (`afterRead`). 2 launches.
    func testBrainModeNeverLeavesAChargePointSignInOpen() {
        for when in ["afterProbe", "afterRead"] {
            let args = ["-cpPageBrainLate", when]
            let app = Render.launch(args, appearance: .dark, demoHouse: false)
            if when == "afterRead" {
                // The route opened while the page still knew nothing of the brain.
                XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 3), "afterRead: the sign-in opened first")
            }
            let runsOn = app.descendants(matching: .any)["cp.brain.runsOn"]
            XCTAssertTrue(runsOn.waitForExistence(timeout: 10), "\(when): the Runs on row shows")
            Render.settle(2)
            XCTAssertFalse(app.buttons["Cancel"].exists, "\(when): no ChargePoint sign-in sheet is open")
            // A static row is never hittable; the brain page row beside it is a button.
            let brainPage = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Hearth Brain page")).firstMatch
            XCTAssertTrue(brainPage.isHittable, "\(when): nothing covers the page")
            Render.shot("cp-brain-late--\(when)-dark", group: "21 Hearth Brain",
                        reached: "launch " + args.joined(separator: " "),
                        shows: "ChargePoint page, brain mode learned \(when)", source: "fixture (mock runtime)")
            app.terminate()
        }
    }

    /// Stand-in review on PR #90: while the brain probe runs the page shows Checking with no
    /// ChargePoint control (`checking`; the fixture stops the app on any phone read or edit), and a
    /// probe that never answers gives way to the cached verdict within the short limit
    /// (`hungProbe`). 2 launches.
    func testBrainModeProbeWindow() {
        let checkingArgs = ["-cpPageBrainLate", "checking"]
        let app = Render.launch(checkingArgs, appearance: .dark, demoHouse: false)
        XCTAssertTrue(app.descendants(matching: .any)["cp.checking"].waitForExistence(timeout: 5), "Checking shows")
        XCTAssertEqual(app.switches.count, 0, "no Auto switch during the probe")
        XCTAssertFalse(app.buttons["Cancel"].exists, "no ChargePoint sign-in during the probe")
        XCTAssertFalse(app.buttons["Sign in"].exists, "no Sign in key during the probe")
        Render.shot("cp-brain-checking-dark", group: "21 Hearth Brain", reached: "launch " + checkingArgs.joined(separator: " "),
                    shows: "ChargePoint page while the brain probe runs", source: "fixture (mock runtime)")
        app.terminate()

        let hungArgs = ["-cpPageBrainLate", "hungProbe"]
        let started = Date()
        let hung = Render.launch(hungArgs, appearance: .dark, demoHouse: false)
        // The probe never answers; past the 2.5 s limit the cached verdict (phone) decides and the
        // page's sign-in route opens.
        XCTAssertTrue(hung.buttons["Cancel"].waitForExistence(timeout: 10), "the phone path follows the limit")
        XCTAssertLessThan(Date().timeIntervalSince(started), 12, "the page did not wait for the hung probe")
        hung.terminate()
    }

    /// Excluded chargers (brain 0.3.6): the Settings row, then the page with its list, before the
    /// first map read, and while in line with an id the last read misses. Light and dark: 8 launches.
    func testBrainExcludedChargers() {
        for appearance in [Render.Appearance.light, .dark] {
            let rowArgs = ["-cpPageBrain", "on", "-cpBrainAccount", "excluded"]
            let page = Render.launch(rowArgs, appearance: appearance, demoHouse: false)
            Render.captureScroll(Render.scrollView(page), base: "cp-brain-excluded-row", appearance: appearance,
                                 group: "21 Hearth Brain", reached: "launch " + rowArgs.joined(separator: " "),
                                 shows: "ChargePoint page, Excluded chargers row", source: "fixture (mock runtime)")
            page.terminate()
            for state in ["excluded", "excludedEmpty", "excludedInLine"] {
                let args = ["-cpPageBrain", "on", "-cpBrainAccount", state, "-cpBrainShowExcluded"]
                let app = Render.launch(args, appearance: appearance, demoHouse: false)
                XCTAssertTrue(app.staticTexts["Excluded chargers"].waitForExistence(timeout: 10), "\(state): the page opens")
                Render.settle(1)
                Render.captureScroll(Render.scrollView(app), base: "cp-brain-excluded--\(state)", appearance: appearance,
                                     group: "21 Hearth Brain", reached: "launch " + args.joined(separator: " "),
                                     shows: "Excluded chargers page, \(state)", source: "fixture (mock runtime)")
                app.terminate()
            }
        }
    }

    private func brainPages(_ states: [String]) {
        for state in states {
            for appearance in [Render.Appearance.light, .dark] {
                let args = ["-cpPageBrain", state]
                let app = Render.launch(args, appearance: appearance, demoHouse: false)
                Render.captureScroll(Render.scrollView(app), base: "cp-brain--\(state)", appearance: appearance,
                                     group: "21 Hearth Brain", reached: "launch " + args.joined(separator: " "),
                                     shows: "ChargePoint page, Hearth Brain \(state)", source: "fixture (mock runtime)")
                app.terminate()
            }
        }
    }
}
