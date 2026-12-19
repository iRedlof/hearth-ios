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
        // The ChargePoint medium widget: on main and with QA-65 alike 6.4–16.1 MB run to run
        // (2026-12-19, five runs each, same fixtures); the fan-out this guards against cost ~100 MB.
        if id.hasPrefix("chargepoint") { return 20 }
        return id.hasPrefix("activity") ? 7 : 10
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
    ]

    override func setUp() {
        continueAfterFailure = true
    }

    func testWidgetLayoutsStayUnderTheirMemoryBudget() throws {
        var report: [String] = []
        for (id, size) in Self.cases {
            let app = XCUIApplication()
            app.launchArguments = ["-parityBudget", id, size]
            app.launch()
            let label = app.staticTexts["parity-budget"]
            XCTAssertTrue(label.waitForExistence(timeout: 20), "\(id) \(size): no budget report")
            let done = NSPredicate(format: "label BEGINSWITH 'id='")
            let reported = expectation(for: done, evaluatedWith: label)
            wait(for: [reported], timeout: 20)
            let text = label.label
            report.append("\(size) \(text)")
            let delta = Self.value(text, key: "peakDeltaMB") ?? .infinity
            XCTAssertLessThan(delta, Self.peakDeltaLimitMB(id), "\(id) \(size): \(text)")
            app.terminate()
        }
        let attachment = XCTAttachment(string: report.joined(separator: "\n"))
        attachment.name = "widget-budget"
        attachment.lifetime = .keepAlways
        add(attachment)
        NSLog("[WidgetBudget]\n%@", report.joined(separator: "\n"))
    }

    private static func value(_ text: String, key: String) -> Double? {
        text.split(separator: " ").first { $0.hasPrefix(key + "=") }
            .flatMap { Double($0.dropFirst(key.count + 1)) }
    }
}
