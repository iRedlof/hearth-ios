import XCTest

/// Progress-transparency verification driver for the Alarm card's garage and front-door steps, not
/// a render. A method runs only when the runner's environment names its mode, set from the host as
/// `TEST_RUNNER_HEARTH_PROGRESS_VERIFY=demo xcodebuild test-without-building …`:
/// - `demo`: the simulator's Hearth points at the throwaway demo Home Assistant only (its
///   fingerprint checked by the host before any run). Never the owner's home.
/// It taps a key of the placed Alarm widget by its spoken label (`HEARTH_PROGRESS_KEY`, e.g.
/// "Open Garage"), then reads the Home Screen every quarter second for `HEARTH_PROGRESS_SECONDS`:
/// when the step first shows (`HEARTH_PROGRESS_WORKING`, a line's words or a key's label), when
/// the card closes onto HA's state (`HEARTH_PROGRESS_DONE`, the key the settled row offers), and
/// when a held line first shows (`HEARTH_PROGRESS_WATCH`). Epoch times are logged, for the host to
/// set against Home Assistant's own state times. `HEARTH_PROGRESS_RETAP=<seconds>` taps the same
/// spot again that long after the first tap (the duplicate-tap check).
@MainActor
final class ProgressVerifyTests: XCTestCase {
    private let group = "36 Alarm progress steps"
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private static let modeKey = "HEARTH_PROGRESS_VERIFY"

    private static func setting(_ key: String, _ fallback: String) -> String {
        ProcessInfo.processInfo.environment[key] ?? fallback
    }

    override func setUp() {
        continueAfterFailure = true
    }

    func testDemoStep() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment[Self.modeKey] == "demo", "Set \(Self.modeKey)=demo to run this")
        let keyLabel = Self.setting("HEARTH_PROGRESS_KEY", "Open Garage")
        let working = Self.setting("HEARTH_PROGRESS_WORKING", "Opening garage")
        let done = Self.setting("HEARTH_PROGRESS_DONE", "Close Garage")
        let watch = Self.setting("HEARTH_PROGRESS_WATCH", "No answer")
        let tag = Self.setting("HEARTH_PROGRESS_TAG", "garage-open")
        let seconds = TimeInterval(Self.setting("HEARTH_PROGRESS_SECONDS", "45")) ?? 45
        let retapAt = TimeInterval(Self.setting("HEARTH_PROGRESS_RETAP", ""))
        XCUIDevice.shared.press(.home)
        Render.settle(2)
        let key = springboard.buttons.matching(NSPredicate(format: "label == %@", keyLabel)).firstMatch
        // The widget's page: from the first page, one page at a time (as CpConfirmVerifyTests).
        if !key.waitForExistence(timeout: 3) {
            for _ in 0..<4 { swipePage(left: false) }
            for page in 0..<6 where !key.waitForExistence(timeout: 3) {
                NSLog("[ProgressVerify] page %d labels=%@", page, labels().joined(separator: "|"))
                swipePage(left: true)
            }
        }
        guard key.waitForExistence(timeout: 10) else {
            NSLog("[ProgressVerify] no %@ key; Home Screen:\n%@", keyLabel, springboard.debugDescription)
            Render.shot("progress-\(tag)-nokey", group: group, reached: "Home Screen", shows: "no key", source: "demo HA")
            return XCTFail("the widget's \(keyLabel) key")
        }
        // Tap a point fixed from the Home Screen's origin, resolved before the timestamp: a
        // coordinate made from the key would query the Home Screen again inside `tap()`, after it.
        let keyFrame = key.frame
        let origin = springboard.coordinate(withNormalizedOffset: .zero)
        let spot = origin.withOffset(CGVector(dx: keyFrame.midX, dy: keyFrame.midY))
        // Where the key and the rail's state are, for the host's video timing (points).
        let rail = springboard.staticTexts.matching(NSPredicate(format: "label == %@", Self.setting("HEARTH_PROGRESS_RAIL", "Disarmed"))).firstMatch
        func frame(_ rect: CGRect) -> String { String(format: "%.1f,%.1f,%.1f,%.1f", rect.minX, rect.minY, rect.width, rect.height) }
        NSLog("[ProgressVerify] %@ FRAMES key=%@ rail=%@", tag, frame(key.frame), rail.exists ? frame(rail.frame) : "none")
        Render.shot("progress-\(tag)-before", group: group, reached: "Home Screen", shows: "before the tap", source: "demo HA")
        // Warm the Home Screen query first, so the first sample after the tap is a fast one.
        let workingKeyLabel = Self.setting("HEARTH_PROGRESS_WORKING_KEY", "")
        if !workingKeyLabel.isEmpty { _ = springboard.buttons[workingKeyLabel].exists; _ = springboard.buttons[workingKeyLabel].exists }
        let tapped = Date()
        // `HEARTH_PROGRESS_DOUBLE=1`: two taps 0.1 s apart, both on the key as drawn before the step
        // (the duplicate-tap check: the second must send nothing).
        if Self.setting("HEARTH_PROGRESS_DOUBLE", "0") == "1" { spot.doubleTap() } else { spot.tap() }
        NSLog("[ProgressVerify] %@ TAP epoch=%.3f", tag, tapped.timeIntervalSince1970)
        var firstWorking: Date?, firstDone: Date?, firstWatch: Date?, retapped = retapAt == nil
        // A key's exact label that marks the step (`HEARTH_PROGRESS_WORKING_KEY`, e.g. "Stop Slow
        // Garage"): one cheap query, checked first, so tap → ring is bracketed tightly.
        let workingKey = Self.setting("HEARTH_PROGRESS_WORKING_KEY", "")
        var lastNegativeStart = tapped
        var lastShot = ""
        while Date().timeIntervalSince(tapped) < seconds {
            let sampleStart = Date()
            let at = sampleStart.timeIntervalSince(tapped)
            if firstWorking == nil, !workingKey.isEmpty {
                if springboard.buttons[workingKey].exists {
                    firstWorking = Date()
                    NSLog("[ProgressVerify] %@ RING after=%.3f by=%.3f", tag, lastNegativeStart.timeIntervalSince(tapped),
                          firstWorking!.timeIntervalSince(tapped))
                } else {
                    lastNegativeStart = sampleStart
                    Thread.sleep(forTimeInterval: 0.05)
                    continue
                }
            }
            let workingShown = shows(working) || (!workingKey.isEmpty && springboard.buttons[workingKey].exists)
            let doneShown = springboard.buttons.matching(NSPredicate(format: "label == %@", done)).firstMatch.exists
            let watchShown = shows(watch)
            let now = Date()
            if workingShown, firstWorking == nil { firstWorking = now }
            if doneShown, firstDone == nil, firstWorking != nil { firstDone = now }
            if watchShown, firstWatch == nil { firstWatch = now }
            let state = "\(workingShown ? 1 : 0)\(doneShown ? 1 : 0)\(watchShown ? 1 : 0)"
            NSLog("[ProgressVerify] %@ t=%.2f working=%d done=%d watch=%d", tag, at,
                  workingShown ? 1 : 0, doneShown ? 1 : 0, watchShown ? 1 : 0)
            if state != lastShot {
                lastShot = state
                Render.shot(String(format: "progress-%@-%05d", tag, Int(at * 1000)), group: group,
                            reached: "\(keyLabel) tapped", shows: "working \(workingShown), done \(doneShown), watch \(watchShown)",
                            source: "demo HA")
            }
            if !retapped, let retapAt, at >= retapAt {
                retapped = true
                NSLog("[ProgressVerify] %@ RETAP epoch=%.3f", tag, Date().timeIntervalSince1970)
                spot.tap()
            }
            if firstDone != nil || (firstWatch != nil && at > 3) {
                if Date().timeIntervalSince(firstDone ?? firstWatch!) > 2 { break }
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        func mark(_ date: Date?) -> String { date.map { String(format: "%.3f", $0.timeIntervalSince1970) } ?? "never" }
        NSLog("[ProgressVerify] %@ RESULT tap=%.3f working=%@ done=%@ watch=%@", tag, tapped.timeIntervalSince1970,
              mark(firstWorking), mark(firstDone), mark(firstWatch))
        Render.shot("progress-\(tag)-after", group: group, reached: "\(keyLabel) tapped", shows: "the end", source: "demo HA")
        XCTAssertNotNil(firstWorking, "the step showed")
    }

    /// Every label on the Home Screen, from one snapshot (an animating Home Screen can't fail it).
    private func labels() -> [String] {
        guard let root = try? springboard.snapshot() else { return [] }
        var result: [String] = []
        func walk(_ node: XCUIElementSnapshot) {
            if !node.label.isEmpty { result.append(node.label) }
            node.children.forEach(walk)
        }
        walk(root)
        return result
    }

    private func swipePage(left: Bool) {
        let from = springboard.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.99 : 0.01, dy: 0.5))
        let to = springboard.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.2 : 0.8, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
        Thread.sleep(forTimeInterval: 0.6)
    }

    /// A line's words or a key's spoken label on the Home Screen.
    private func shows(_ words: String) -> Bool {
        springboard.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch.exists
            || springboard.buttons.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch.exists
            || springboard.otherElements.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch.exists
    }
}
