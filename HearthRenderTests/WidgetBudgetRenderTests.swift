import XCTest

/// The widget memory guard (TestFlight 80), on the real widget views. Each case launches the app
/// with `-parityBudget <fixture> small|medium|large|rect|circ` (`ParityBudgetScreen`), which
/// draws Lights, Favourites or Activity with a real home's worth of items, or the Thermostat
/// (compact small, Beacon medium), and reports how far the app's peak memory rose while it laid out. Offering SwiftUI every text candidate (`ViewThatFits`) is what
/// blanked the Lights widget: it costs tens of megabytes here, so this fails when it comes back.
@MainActor
final class WidgetBudgetRenderTests: XCTestCase {
    /// The most a single widget's layout may add to the peak, in MB (Simulator, Debug). Fitted in
    /// code (2026-12-13): tiles 4.3–4.9, Activity 4.8–5.4. With the old candidate fan-out back:
    /// tiles 21–36, Activity 5.7–8.8 (large 8.6–8.8, which this limit catches).
    /// The Live Activity's Lock Screen card (cp-live-*): measured on main and on #258 alike at
    /// 2.1–10.9 MB run to run (Simulator, Debug, 2026-12-19: same fixtures, same spread), so its
    /// limit sits above that noise; the candidate fan-out this guards against cost ~100 MB.
    private static func peakDeltaLimitMB(_ id: String) -> Double {
        if id.hasPrefix("cp-live") { return 15 }
        if id.hasPrefix(cardPrefix) { return cardLimitMB }
        if let baseline = baselineMedianMB[id] { return baseline * baselineMargin }
        return id.hasPrefix("activity") ? 7 : 10
    }

    /// The ChargePoint medium widget (F-89 item 7): judged by the median of `medianRuns` runs, not
    /// one, against its own baseline median × `baselineMargin`. One run alone spreads 2–16 MB. Since
    /// QA-73 PR 6 these fixtures draw the one card (through the widget's own body), so they are
    /// re-baselined on it, like for like (#282 review): PR 6 7f18bf6, sim-03, Debug, six runs each,
    /// 2026-12-20: failed Accept 7.9–9.8 MB (median 9.0), expired 7.6–9.5 MB (median 8.6).
    private static let baselineMedianMB: [String: Double] = [
        "chargepoint-failed_accept": 9.0,
        "chargepoint-expired": 8.6,
    ]
    private static let baselineMargin = 1.3
    /// Five, not three (#282 review): re-baselined like for like on the card, the limits sit
    /// closer to the medians, and three runs of a 2–16 MB single-run spread came within 0.5 MB.
    private static let medianRuns = 5

    /// QA-73 PR 3: the one card (`CpCardView`) as the medium widget, judged as the ChargePoint
    /// widget is (the median of `medianRuns`), against that widget's budget before the card: its
    /// heaviest fixture (failed Accept, old Beacon card, main 540aa2b: 10.0 MB) × `baselineMargin`.
    /// Kept there, not the re-baselined 9.0: the card's own stages run to 10.6 MB medians.
    private static let cardPrefix = "chargepoint-card-"
    private static let preCardWidgetMedianMB = 10.0
    private static let cardLimitMB = preCardWidgetMedianMB * baselineMargin
    private static func runs(_ id: String) -> Int {
        baselineMedianMB[id] != nil || id.hasPrefix(cardPrefix) ? medianRuns : 1
    }

    private static let cases: [(String, String)] = [
        ("lights-many41", "medium"), ("lights-many41", "large"),
        ("lights-many112", "medium"), ("lights-many112", "large"),
        ("favourites-many12", "medium"), ("favourites-many12", "large"),
        ("activity-many41", "medium"), ("activity-many41", "large"),
        ("activity-many112", "medium"), ("activity-many112", "large"),
        // The compact fixtures' medium slot draws the medium widget's Beacon for that reading;
        // thermostat-heating is the Beacon's own fixture.
        ("thermostat-compact-heat", "small"), ("thermostat-compact-heat", "medium"),
        ("thermostat-compact-auto", "medium"), ("thermostat-compact-long-names", "small"),
        ("thermostat-heating", "medium"),
        // The Live Activity's Lock Screen card, its tightest stage, at default and xxxLarge (QA-63).
        ("cp-live-lock-tap-again", "live"), ("cp-live-lock-tap-again", "live-xxxl"),
        // Its heaviest layout: charging with the three-line "Charging numbers unavailable" line.
        ("cp-live-lock-charging-unavailable", "live-xxxl"),
        // The ChargePoint medium widget, its rail lines fitted in code (QA-65): a failed Accept
        // (the longest rail) and an elapsed offer.
        ("chargepoint-failed_accept", "medium"), ("chargepoint-expired", "medium"),
        // QA-73 PR 3, the one card as the medium widget: in line with six levels (every level as a
        // row) and with four (the final level rows' tightest that keeps the label), the Snooze ask
        // (four keys: Not yet and three lengths), and the failed Accept beside today's card.
        ("chargepoint-card-02-in-line-6levels", "medium"), ("chargepoint-card-02-in-line-4levels", "medium"),
        ("chargepoint-card-16-snooze-asks", "medium"), ("chargepoint-card-14-accept-failed", "medium"),
        // F-100: the working key (measured with its spinner) and six levels at xxxLarge.
        ("chargepoint-card-13-accepting", "medium"), ("chargepoint-card-02-in-line-6levels", "medium-xxxl"),
    ]

    override func setUp() {
        continueAfterFailure = true
    }

    func testWidgetLayoutsStayUnderTheirMemoryBudget() throws {
        var report: [String] = []
        // `TEST_RUNNER_BUDGET_ONLY=<prefix>`: only those fixtures (a median run of one widget).
        let only = ProcessInfo.processInfo.environment["BUDGET_ONLY"]
        for (id, size) in Self.cases where only.map({ id.hasPrefix($0) }) ?? true {
            let runs = Self.runs(id)
            var deltas: [Double] = []
            for _ in 0..<runs {
                let text = measure(id, size: size)
                report.append("\(size) \(text)")
                NSLog("[WidgetBudget] %@ %@", size, text)
                deltas.append(Self.value(text, key: "peakDeltaMB") ?? .infinity)
            }
            let median = deltas.sorted()[deltas.count / 2]
            if runs > 1 {
                report.append("\(size) id=\(id) medianMB=\(median) limitMB=\(Self.peakDeltaLimitMB(id))")
                NSLog("[WidgetBudget] %@ id=%@ medianMB=%.1f limitMB=%.1f", size, id, median, Self.peakDeltaLimitMB(id))
            }
            XCTAssertLessThan(median, Self.peakDeltaLimitMB(id), "\(id) \(size): runs \(deltas)")
        }
        let attachment = XCTAttachment(string: report.joined(separator: "\n"))
        attachment.name = "widget-budget"
        attachment.lifetime = .keepAlways
        add(attachment)
        NSLog("[WidgetBudget]\n%@", report.joined(separator: "\n"))
    }

    /// One launch's report for `id` at `size` (`peakDeltaMB=… layoutMs=…`).
    private func measure(_ id: String, size: String) -> String {
        let app = XCUIApplication()
        app.launchArguments = ["-parityBudget", id, size]
        app.launch()
        defer { app.terminate() }
        let label = app.staticTexts["parity-budget"]
        XCTAssertTrue(label.waitForExistence(timeout: 20), "\(id) \(size): no budget report")
        let done = NSPredicate(format: "label BEGINSWITH 'id='")
        wait(for: [expectation(for: done, evaluatedWith: label)], timeout: 20)
        return label.label
    }

    private static func value(_ text: String, key: String) -> Double? {
        text.split(separator: " ").first { $0.hasPrefix(key + "=") }
            .flatMap { Double($0.dropFirst(key.count + 1)) }
    }
}
