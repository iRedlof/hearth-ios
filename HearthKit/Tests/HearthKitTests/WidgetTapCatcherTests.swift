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
        #expect(try Self.source("HearthWidgets/CardStyledContent.swift").contains("self.catchesTaps = kind.liesOnTapCatcher"))
        #expect(card.starts(with: ["ZStack {", "if catchesTaps { WidgetTapCatcher() }", "content", "}"]))
    }

    /// Also while a key reads "Check again": live keys can stand beside it, and a tap beside a key must do nothing.
    @Test("The Alarm card lies on it in every state")
    func always() throws {
        #expect(try Self.source("HearthWidgets/HearthWidgetBundle.swift").contains("CardStyledContent(beacon: .alarm) {\n"))
        let card = try Self.source("HearthWidgets/CardStyledContent.swift")
        #expect(card.contains("init(beacon kind: HomeWidgetKind, @ViewBuilder content: () -> Content) {"))
        #expect(card.components(separatedBy: "catchesTaps = ").count == 2)
    }

    @Test("Live keys stand beside Check again: Disarm beside the garage's", arguments: ["close", "open"])
    func garageCheckAgain(action: String) throws {
        let home = ArmHoldHome(), garage = ArmHoldHome.garage
        home.set(garage, action == "close" ? "open" : "closed")
        home.set(ArmHoldHome.panel, "armed_home")
        try home.draw(at: 0)
        let revision = try #require(home.card.garage).actionRevision
        let begun = try home.store.beginDoorOperation(expectedScope: "fixture", expectedRevision: revision, entityID: garage,
                                                      action: action, now: ArmHoldHome.at(1))
        let id = try #require(begun?.doorOperation?.id)
        #expect(try home.store.finishGarageStep(expectedScope: "fixture", operationID: id, outcome: .noAnswer,
                                                heldSince: ArmHoldHome.at(0), now: ArmHoldHome.at(62)) != nil)
        try home.draw(at: 63)
        #expect(home.card.garage?.held?.key == .checkAgain)
        #expect(home.card.actions == [.disarm] && home.card.disarmDimmed != true && !home.card.commandPending)
    }

    @Test("Live keys stand beside Check again: the other Arm and both doors beside an Arm's", arguments: [AlarmStepEnd.noAnswer, .notSent])
    func armCheckAgain(end: AlarmStepEnd) throws {
        let home = ArmHoldHome()
        try home.draw(at: 0)
        let id = try #require(try home.tap("armHome", at: 1))
        #expect(try home.store.finishAlarmStep(expectedScope: "fixture", operationID: id, end: end, now: ArmHoldHome.at(20)) != nil)
        try home.draw(at: 21)
        #expect(home.card.alarmKeyTitle(for: "armHome") == AlarmKeyText.checkAgain && home.card.alarmKeyTitle(for: "armAway") == nil)
        #expect(home.card.actions.contains(.armAway) && home.card.doorAction == .unlock && home.card.garage?.action == .open)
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
        for word in [".widgetURL(", ".disabled(", ".allowsHitTesting(", "invalidatableContent", "waitingLook"] { #expect(!text.contains(word), "\(word)") }
    }

    @Test("Not set up: the Alarm's rail says what is missing, not \"Tap to …\", and its key is the way in")
    func setupWords() throws {
        #expect(panelSetupRail(icon: "shield.fill", kind: .alarm).detail == "Not connected")
        #expect(panelSetupRail(icon: "shield.fill", haConnected: true, kind: .alarm).detail == "None chosen")
        #expect(panelSetupRail(icon: "car.fill", kind: .car).detail == "Tap to connect")
        let card = try Self.source("Shared/AlarmBeaconView.swift")
        #expect(card.contains("panelSetupRail(icon: glyphSymbol, haConnected: snap.haConnected == true, kind: .alarm)"))
        #expect(card.contains("prompt: setupPrompt"))
        for (signIn, connected) in [(true, false), (false, true), (false, false)] {
            #expect(widgetSetupAction(needsSignIn: signIn, haConnected: connected, choose: "Choose alarm").label.isEmpty == false)
        }
    }

    @Test("Nothing waits inside its ↻, or the ↻ loses its taps to it")
    func refreshKey() throws {
        let stamp = try Self.source("Shared/BeaconFreshness.swift")
        #expect(stamp.contains("private var onTapCatcher: Bool { isChargePoint || hasCatcherBelow || HomeWidgetKind(widgetKitKind: kind)?.liesOnTapCatcher == true }"))
        #expect(stamp.contains("if onTapCatcher { refreshRing } else { refreshRing.invalidatableContent() }"))
    }

    @Test("The medium Lights card lies on it, and nothing on that card takes a tap away from it")
    func lightsRooms() throws {
        let body = try CpWidgetRefreshArrowTests.lines(try Self.source("Shared/Panels/LightRooms/LightsRoomPanelView.swift"),
                                                       from: "var body: some View {\n", to: "\n    }\n")
        #expect(body.first == "ZStack {" && body.dropFirst().first?.hasPrefix("WidgetTapCatcher()") == true)
        #expect(try Self.source("Shared/Panels/LightRooms/LightsRoomHeader.swift").contains("hasCatcherBelow: true"))
        for file in ["LightsRoomPanelView", "LightsRoomHeader", "LightsRoomTileView", "LightsRoomPager"] {
            let text = try Self.source("Shared/Panels/LightRooms/\(file).swift")
            for word in [".widgetURL(", ".disabled(", ".allowsHitTesting(", "invalidatableContent", "waitingLook"] { #expect(!text.contains(word), "\(file) \(word)") }
        }
    }
}
