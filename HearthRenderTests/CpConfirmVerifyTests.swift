import XCTest

/// ChargePoint confirm-speed verification driver (cp-confirm-speed), not a render: `run_all.sh`
/// skips this class. A method runs only when the runner's environment names its mode, set from the
/// host as `TEST_RUNNER_HEARTH_CP_CONFIRM_VERIFY=fake xcodebuild test-without-building …`:
/// - `fake`: the simulator is signed in to a loopback fake Home Assistant whose fake Hearth Brain
///   answers a command 202 at once and finishes it seconds later. Never a real brain or ChargePoint.
/// It taps a placed ChargePoint widget's key, waits past the double-tap guard, taps a choice on the
/// step, then reads the Home Screen every half second for 25 s: whether the step is still drawn,
/// whether a working line ("Joining…") is, whether a watched line (`HEARTH_CP_WATCH`, a failure's
/// "Couldn't") is, and a screenshot each time. The key, the choice and the step's title come from
/// `HEARTH_CP_KEY`, `HEARTH_CP_ANSWER` and `HEARTH_CP_STEP_TITLE`.
@MainActor
final class CpConfirmVerifyTests: XCTestCase {
    private let group = "34 ChargePoint confirm speed"
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private static let modeKey = "HEARTH_CP_CONFIRM_VERIFY"
    /// How long the Home Screen is read after the choice (`HEARTH_CP_SAMPLE_SECONDS`, default 25).
    private static var sampleSeconds: TimeInterval {
        TimeInterval(setting("HEARTH_CP_SAMPLE_SECONDS", "25")) ?? 25
    }
    /// Past `CP_PENDING_CONFIRM_MIN_ANSWER_SECONDS` (1 s from the step's opening, which comes a
    /// little after the tap): an earlier answer is the first tap's double tap.
    private static let answerDelay: TimeInterval = 1.5

    /// `fake`: the loopback fake brain. `live`: the SANDBOX brain and its Test account, signed in
    /// on the QA simulator by the host (cp-confirm-live); the driver itself sends nothing.
    private static let modes: Set<String> = ["fake", "live"]
    private static var source: String {
        ProcessInfo.processInfo.environment[modeKey] == "live" ? "sandbox brain (live)" : "fake brain"
    }

    private static func setting(_ key: String, _ fallback: String) -> String {
        ProcessInfo.processInfo.environment[key] ?? fallback
    }

    override func setUp() {
        continueAfterFailure = true
    }

    /// The widget's key, then the step's choice; the Home Screen read every half second after.
    func testFake1WidgetConfirm() throws {
        try XCTSkipUnless(Self.modes.contains(ProcessInfo.processInfo.environment[Self.modeKey] ?? ""),
                          "Set \(Self.modeKey)=fake (or live) to run this")
        let key = Self.setting("HEARTH_CP_KEY", "Join")
        let answer = Self.setting("HEARTH_CP_ANSWER", "Join")
        let title = Self.setting("HEARTH_CP_STEP_TITLE", "Join the waitlist?")
        let working = Self.setting("HEARTH_CP_WORKING", "Joining")
        let tag = Self.setting("HEARTH_CP_TAG", "join")
        // A line whose first sight is timed too: the failure's title ("Couldn't join").
        let watch = Self.setting("HEARTH_CP_WATCH", "Couldn't")
        XCUIDevice.shared.press(.home)
        Render.settle(2)
        let first = springboard.buttons.matching(NSPredicate(format: "label == %@", key)).firstMatch
        // The widget's page: from the first page, one page at a time.
        let leftover = springboard.buttons.matching(NSPredicate(format: "label == %@", "Try again")).firstMatch
        for _ in 0..<4 { swipePage(left: false) }
        for _ in 0..<6 where !first.waitForExistence(timeout: 3) {
            // A failed or unanswered step left by an earlier run stays on the widget: Cancel it.
            if leftover.exists {
                springboard.buttons.matching(NSPredicate(format: "label == %@", "Cancel")).firstMatch.tap()
                if first.waitForExistence(timeout: 6) { break }
            }
            swipePage(left: true)
        }
        guard first.waitForExistence(timeout: 10) else {
            NSLog("[CpConfirmSpeed] no %@ key; Home Screen:\n%@", key, springboard.debugDescription)
            Render.shot("cpspeed-\(tag)-nokey", group: group, reached: "Home Screen", shows: "no key", source: Self.source)
            return XCTFail("the widget's \(key) key")
        }
        first.tap()
        let step = springboard.staticTexts.matching(NSPredicate(format: "label == %@", title)).firstMatch
        XCTAssertTrue(step.waitForExistence(timeout: 6), "the step opened")
        Render.shot("cpspeed-\(tag)-step", group: group, reached: "widget key \(key)", shows: "the step",
                    source: Self.source)
        Thread.sleep(forTimeInterval: Self.answerDelay)
        let choice = springboard.buttons.matching(NSPredicate(format: "label == %@", answer)).firstMatch
        XCTAssertTrue(choice.exists, "the step's \(answer) choice")
        let tapped = Date()
        choice.tap()
        NSLog("[CpConfirmSpeed] %@ answered at %.3f", tag, tapped.timeIntervalSince1970)
        var firstWorking: TimeInterval?, stepGone: TimeInterval?, firstWatch: TimeInterval?
        // `HEARTH_CP_RETAP=1`: about 2 s in, every key of the loading step is tapped again.
        var retapped = Self.setting("HEARTH_CP_RETAP", "0") != "1"
        // `HEARTH_CP_TAP_AT=<seconds>|<label>`: that key tapped once, that long in (Try again).
        let tapAt = Self.setting("HEARTH_CP_TAP_AT", "").split(separator: "|").map(String.init)
        var tappedLater = tapAt.count != 2
        while Date().timeIntervalSince(tapped) < Self.sampleSeconds {
            let at = Date().timeIntervalSince(tapped)
            let stepShown = springboard.staticTexts.matching(NSPredicate(format: "label == %@", title)).firstMatch.exists
            let workingShown = springboard.staticTexts
                .matching(NSPredicate(format: "label CONTAINS %@", working)).firstMatch.exists
            let watchShown = springboard.staticTexts
                .matching(NSPredicate(format: "label CONTAINS %@", watch)).firstMatch.exists
            if !stepShown, stepGone == nil { stepGone = at }
            if workingShown, firstWorking == nil { firstWorking = at }
            if watchShown, firstWatch == nil { firstWatch = at }
            NSLog("[CpConfirmSpeed] %@ t=%.2f step=%d working=%d watch=%d", tag, at, stepShown ? 1 : 0,
                  workingShown ? 1 : 0, watchShown ? 1 : 0)
            Render.shot(String(format: "cpspeed-%@-%05d", tag, Int(at * 1000)), group: group,
                        reached: "\(answer) tapped", shows: "step \(stepShown), working \(workingShown)",
                        source: Self.source)
            if !tappedLater, let when = TimeInterval(tapAt[0]), at >= when {
                tappedLater = true
                let later = springboard.buttons.matching(NSPredicate(format: "label == %@", tapAt[1])).firstMatch
                NSLog("[CpConfirmSpeed] %@ tap %@ at t=%.2f found=%d", tag, tapAt[1], at, later.exists ? 1 : 0)
                if later.exists { later.tap() }
            }
            if !retapped, at >= 2 {
                retapped = true
                for button in springboard.buttons.allElementsBoundByIndex
                    where [answer, working + "…", "Auto-run", "Join", "Cancel"].contains(button.label) && button.isHittable {
                    NSLog("[CpConfirmSpeed] %@ retap %@", tag, button.label)
                    button.tap()
                }
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        func mark(_ value: TimeInterval?) -> String { value.map { String(format: "%.2f", $0) } ?? "never" }
        NSLog("[CpConfirmSpeed] %@ RESULT stepGone=%@ firstWorking=%@ firstWatch=%@", tag, mark(stepGone),
              mark(firstWorking), mark(firstWatch))
        Self.assertOutcome(working: firstWorking, gone: stepGone, watch: firstWatch)
    }

    /// A rapid sequence on the widget (owner bug, TestFlight 86): `HEARTH_CP_SEQ` is
    /// `key|choice|step title` steps joined by `;`, each started `HEARTH_CP_GAP` s after the
    /// previous one closed. Logs each choice's tap and its step's close (epoch seconds).
    func testLiveSequence() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment[Self.modeKey] == "live", "Set \(Self.modeKey)=live")
        let steps = Self.setting("HEARTH_CP_SEQ", "").split(separator: ";").map { $0.split(separator: "|").map(String.init) }
        let gap = TimeInterval(Self.setting("HEARTH_CP_GAP", "6")) ?? 6
        XCUIDevice.shared.press(.home)
        Render.settle(2)
        for (index, step) in steps.enumerated() where step.count == 3 {
            let key = springboard.buttons.matching(NSPredicate(format: "label == %@", step[0])).firstMatch
            // The widget's page: from the first page, one page at a time (as testFake1WidgetConfirm).
            if index == 0, !key.waitForExistence(timeout: 3) {
                for _ in 0..<4 { swipePage(left: false) }
                for _ in 0..<6 where !key.waitForExistence(timeout: 3) { swipePage(left: true) }
            }
            guard key.waitForExistence(timeout: 40) else {
                NSLog("[CpSeq] %d no %@ key", index, step[0])
                Render.shot("cpseq-\(index)-nokey", group: group, reached: "Home Screen", shows: "no key", source: Self.source)
                return XCTFail("step \(index): no \(step[0]) key")
            }
            key.tap()
            let title = springboard.staticTexts.matching(NSPredicate(format: "label == %@", step[2])).firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 6), "step \(index) opened")
            Thread.sleep(forTimeInterval: Self.answerDelay)
            let tapped = Date()
            springboard.buttons.matching(NSPredicate(format: "label == %@", step[1])).firstMatch.tap()
            NSLog("[CpSeq] %d %@ answered=%.3f", index, step[1], tapped.timeIntervalSince1970)
            while title.exists, Date().timeIntervalSince(tapped) < 70 { Thread.sleep(forTimeInterval: 0.25) }
            NSLog("[CpSeq] %d %@ closed=%.3f after=%.2f", index, step[1], Date().timeIntervalSince1970,
                  Date().timeIntervalSince(tapped))
            Render.shot("cpseq-\(index)-closed", group: group, reached: "\(step[1]) closed", shows: "card",
                        source: Self.source)
            Thread.sleep(forTimeInterval: gap)
        }
    }

    /// The Live Activity's key (an offer's Accept), then its step's choice, on the expanded Dynamic
    /// Island (`HEARTH_CP_LA_PLACE=island`) or the Lock Screen (`lock`): the row read every half
    /// second for `HEARTH_CP_SAMPLE_SECONDS`, with a screenshot each time. The app is opened first, so
    /// it starts the activity for the fake brain's offer.
    func testFake2LiveActivityConfirm() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment[Self.modeKey] == "fake",
                          "Set \(Self.modeKey)=fake to run this")
        let key = Self.setting("HEARTH_CP_KEY", "Accept")
        let answer = Self.setting("HEARTH_CP_ANSWER", "Accept")
        let working = Self.setting("HEARTH_CP_WORKING", "Accepting")
        let tag = Self.setting("HEARTH_CP_TAG", "la-accept")
        let place = Self.setting("HEARTH_CP_LA_PLACE", "island")
        let watch = Self.setting("HEARTH_CP_WATCH", "Couldn't")
        let app = XCUIApplication()
        app.launch()
        Render.settle(6)
        XCUIDevice.shared.press(.home)
        Render.settle(2)
        func reveal() {
            if place == "lock" {
                XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
                Render.settle(1.5)
                XCUIDevice.shared.press(.home)
                Render.settle(1.5)
            } else {
                springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).press(forDuration: 1.2)
                Render.settle(1.2)
            }
        }
        reveal()
        Render.shot("cpspeed-\(tag)-keys", group: group, reached: "\(place)", shows: "the activity's keys", source: "fake brain")
        // The island's keys are not in Springboard's element tree: they are tapped where they are drawn,
        // `HEARTH_CP_LA_KEY_AT` and `HEARTH_CP_LA_ANSWER_AT` ("x,y", normalised; the island's row by default).
        func point(_ name: String, _ fallback: String) -> XCUICoordinate {
            let parts = Self.setting(name, fallback).split(separator: ",").compactMap { Double($0) }
            return springboard.coordinate(withNormalizedOffset: CGVector(dx: parts.first ?? 0.5, dy: parts.last ?? 0.16))
        }
        // On the Lock Screen they are: tapped by their words.
        func tap(_ label: String, at name: String, _ fallback: String) {
            let element = springboard.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
            if place == "lock", element.waitForExistence(timeout: 4) { element.tap() } else { point(name, fallback).tap() }
        }
        if place == "lock" { NSLog("[CpConfirmSpeed] lock screen:\n%@", springboard.debugDescription) }
        tap(key, at: "HEARTH_CP_LA_KEY_AT", "0.306,0.159")
        // The step is drawn once the app has run the first tap's intent (seconds, from the Lock Screen).
        let stepKey = springboard.buttons.matching(NSPredicate(format: "label == %@", Self.setting("HEARTH_CP_LA_CANCEL", "Not yet")))
            .firstMatch
        if place == "lock", !stepKey.waitForExistence(timeout: 10) { NSLog("[CpConfirmSpeed] %@ the step never showed", tag) }
        Thread.sleep(forTimeInterval: Self.answerDelay)
        Render.shot("cpspeed-\(tag)-step", group: group, reached: "\(key) tapped", shows: "the step", source: "fake brain")
        let tapped = Date()
        tap(answer, at: "HEARTH_CP_LA_ANSWER_AT", "0.69,0.159")
        NSLog("[CpConfirmSpeed] %@ answered at %.3f", tag, tapped.timeIntervalSince1970)
        var laWorking: TimeInterval?, laGone: TimeInterval?, laWatch: TimeInterval?
        // `HEARTH_CP_THEN_ISLAND=1`: once the answer is in, unlock and look at the Dynamic Island,
        // compact then long-pressed open, while the command runs.
        var islandShown = Self.setting("HEARTH_CP_THEN_ISLAND", "0") != "1"
        while Date().timeIntervalSince(tapped) < Self.sampleSeconds {
            let at = Date().timeIntervalSince(tapped)
            if !islandShown, at > 2.5 {
                islandShown = true
                XCUIDevice.shared.press(.home)
                Render.settle(1.2)
                Render.shot("cpspeed-\(tag)-island-compact", group: group, reached: "unlocked", shows: "compact island",
                            source: "fake brain")
                springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).press(forDuration: 1.2)
                Render.settle(1)
                Render.shot("cpspeed-\(tag)-island-expanded", group: group, reached: "long press", shows: "expanded island",
                            source: "fake brain")
            }
            let workingShown = springboard.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", working)).firstMatch.exists
                || springboard.buttons.matching(NSPredicate(format: "label CONTAINS %@", working)).firstMatch.exists
            let keyShown = springboard.buttons.matching(NSPredicate(format: "label == %@", key)).firstMatch.exists
            let watchShown = springboard.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", watch)).firstMatch.exists
            NSLog("[CpConfirmSpeed] %@ t=%.2f key=%d working=%d watch=%d", tag, at, keyShown ? 1 : 0, workingShown ? 1 : 0,
                  watchShown ? 1 : 0)
            Render.shot(String(format: "cpspeed-%@-%05d", tag, Int(at * 1000)), group: group, reached: "\(answer) tapped",
                        shows: "working \(workingShown)", source: "fake brain")
            if workingShown, laWorking == nil { laWorking = at }
            if !workingShown, laWorking != nil, laGone == nil { laGone = at }
            if watchShown, laWatch == nil { laWatch = at }
            Thread.sleep(forTimeInterval: 0.5)
        }
        NSLog("[CpConfirmSpeed] %@ RESULT working=%@ gone=%@ watch=%@", tag, laWorking.map { "\($0)" } ?? "never",
              laGone.map { "\($0)" } ?? "never", laWatch.map { "\($0)" } ?? "never")
        // From the Lock Screen the app's intent takes about 3 s to start (the OS's launch).
        let expect = Self.setting("HEARTH_CP_EXPECT", "")
        if !expect.isEmpty {
            XCTAssertNotNil(laWorking, "the row showed its running word")
            if expect == "ack" { XCTAssertNotNil(laGone, "then the brain's new state"); XCTAssertNil(laWatch) }
            if expect == "failed" || expect == "noanswer" { XCTAssertNotNil(laWatch, "the failure in the row") }
        }
    }

    /// What the run must have shown (`HEARTH_CP_EXPECT`): `ack` (loading within 1.5 s, then the card),
    /// `failed` / `noanswer` (loading, then the watched line on the step), `cancel` (gone within
    /// 1.5 s, never loading). Unset: timings only.
    private static func assertOutcome(working: TimeInterval?, gone: TimeInterval?, watch: TimeInterval?,
                                      file: StaticString = #filePath, line: UInt = #line) {
        let expect = setting("HEARTH_CP_EXPECT", "")
        guard !expect.isEmpty else { return }
        if expect == "cancel" {
            XCTAssertNotNil(gone, "the step closed", file: file, line: line)
            XCTAssertLessThan(gone ?? .infinity, 1.5, "at once", file: file, line: line)
            XCTAssertNil(working, "nothing ran", file: file, line: line)
            return
        }
        XCTAssertNotNil(working, "loading was shown", file: file, line: line)
        XCTAssertLessThan(working ?? .infinity, 1.5, "loading within 1.5 s", file: file, line: line)
        switch expect {
        case "ack":
            XCTAssertNotNil(gone, "back to the card on the acknowledgement", file: file, line: line)
            XCTAssertGreaterThan(gone ?? 0, working ?? .infinity, "only after loading", file: file, line: line)
            XCTAssertNil(watch, "no failure shown", file: file, line: line)
        case "failed", "noanswer":
            XCTAssertNotNil(watch, "the failure is shown on the step", file: file, line: line)
        default:
            XCTFail("unknown HEARTH_CP_EXPECT \(expect)", file: file, line: line)
        }
    }

    /// A horizontal drag from the screen-edge gutter, outside every widget (as `LightsVerifyTests`).
    private func swipePage(left: Bool) {
        let from = springboard.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.99 : 0.01, dy: 0.5))
        let to = springboard.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.2 : 0.8, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
        Thread.sleep(forTimeInterval: 0.6)
    }
}
