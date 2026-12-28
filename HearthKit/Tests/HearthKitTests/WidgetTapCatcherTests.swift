import Foundation
import Testing
@testable import HearthKit

/// iOS opens Hearth on a tap that lands on no control of a widget, so a card lies on a control that does nothing (QA-94).
/// Read from the source: only taps on the Simulator show where iOS sends a tap.
@Suite("A tap beside the Alarm card's keys lands on a control that does nothing (QA-94)")
struct WidgetTapCatcherTests {
    private static func source(_ path: String) throws -> String { try CpWidgetRefreshArrowTests.source(path) }

    @Test("The Alarm card lies on it; ChargePoint's has its own")
    func kinds() {
        #expect(HomeWidgetKind.allCases.filter(\.liesOnTapCatcher) == [.alarm])
        #expect(HomeWidgetKind(widgetKitKind: "com.rohit.hearth.alarm")?.liesOnTapCatcher == true)
    }

    @Test("It lies under the card, never over it")
    func underTheCard() throws {
        let card = try CpWidgetRefreshArrowTests.lines(try Self.source("HearthWidgets/CardStyledContent.swift"),
                                                       from: "var body: some View {\n", to: "\n    }\n")
        #expect(card.starts(with: ["ZStack {", "if kind.liesOnTapCatcher { WidgetTapCatcher() }", "content", "}"]))
    }

    @Test("Its intent sends nothing, reads nothing and opens nothing")
    func intent() throws {
        let file = try Self.source("Shared/WidgetTapCatcher.swift")
        #expect(file.contains("struct WidgetBlankTapIntent: AppIntent {") && file.contains("openAppWhenRun: Bool { false }"))
        let steps = try CpWidgetRefreshArrowTests.lines(file, from: "func perform() async throws -> some IntentResult {\n", to: "\n    }\n")
        #expect(steps.count == 2 && steps.first?.hasPrefix("Logger(") == true && steps.last == "return .result()")
        #expect(file.contains("Button(intent: WidgetBlankTapIntent())") && file.contains(".accessibilityHidden(true)"))
    }

    @Test("The Alarm card has nothing that takes a tap away from it: no whole-card link, no switched-off key", arguments: [
        "AlarmBeaconView", "AlarmCompactDoorRow", "AlarmGarageRowView", "AlarmHouseRail",
        "Panels/BeaconPanelBody", "Panels/BeaconPanelHeader", "Panels/BeaconPanelKey", "Panels/BeaconPanelPrompt", "Panels/BeaconStatusRail",
    ])
    func alarmCard(file: String) throws {
        let text = try Self.source("Shared/\(file).swift")
        for word in [".widgetURL(", ".disabled(", ".allowsHitTesting("] { #expect(!text.contains(word), "\(word)") }
    }

    @Test("Nothing waits inside its ↻, or the ↻ loses its taps to it")
    func refreshKey() throws {
        let stamp = try Self.source("Shared/BeaconFreshness.swift")
        #expect(stamp.contains("private var onTapCatcher: Bool { isChargePoint || HomeWidgetKind(widgetKitKind: kind)?.liesOnTapCatcher == true }"))
        #expect(stamp.contains("if onTapCatcher { refreshRing } else { refreshRing.invalidatableContent() }"))
    }
}
