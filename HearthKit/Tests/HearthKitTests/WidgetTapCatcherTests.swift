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
        #expect(try Self.source("HearthWidgets/CardStyledContent.swift").contains("self.catchesTaps = catchesTaps && kind.liesOnTapCatcher"))
        #expect(card.starts(with: ["ZStack {", "if catchesTaps { WidgetTapCatcher() }", "content", "}"]))
    }

    @Test("While the home can't be reached the Alarm card doesn't lie on it; with a good reading, a running command or in setup it does")
    func unreachable() throws {
        let home = ArmHoldHome()
        home.set(ArmHoldHome.panel, "armed_home")
        try home.draw(at: 0)
        #expect(!home.card.tapBesideKeysOpensHearth)
        try home.draw(at: 60, unreachable: true)
        #expect(home.card.actions.isEmpty && home.card.checksAgainForHome && home.card.tapBesideKeysOpensHearth)
        try home.draw(at: 120)
        #expect(home.card.actions == [.disarm] && !home.card.tapBesideKeysOpensHearth)
        _ = try #require(try home.tap("disarm", at: 121))
        try home.draw(at: 122)
        #expect(home.card.commandPending && !home.card.tapBesideKeysOpensHearth)
        var setup = AlarmSnapshot.sample
        setup.actionSlots = []; setup.setup = true; setup.error = "Set up"
        #expect(!setup.tapBesideKeysOpensHearth)
        let widget = try Self.source("HearthWidgets/HearthWidgetBundle.swift")
        #expect(widget.contains("CardStyledContent(beacon: .alarm, catchesTaps: !entry.snap.tapBesideKeysOpensHearth) {"))
        #expect(try Self.source("Shared/AlarmBeaconView.swift").contains("if snap.checksAgainForHome {\n                    checkAgainKey"))
    }

    @Test("While an Arm's key reads Check again the Alarm card doesn't lie on it; after a Disarm it does", arguments: [
        ("armHome", AlarmStepEnd.noAnswer, true), ("armHome", .notSent, true), ("disarm", .noAnswer, false), ("disarm", .notSent, false),
    ])
    func checkAgainAfter(action: String, end: AlarmStepEnd, opens: Bool) throws {
        let home = ArmHoldHome()
        home.set(ArmHoldHome.panel, action == "disarm" ? "armed_home" : "disarmed")
        try home.draw(at: 0)
        let id = try #require(try home.tap(action, at: 1))
        try home.draw(at: 2)
        #expect(home.card.commandPending && !home.card.tapBesideKeysOpensHearth)
        #expect(try home.store.finishAlarmStep(expectedScope: "fixture", operationID: id, end: end, now: ArmHoldHome.at(20)) != nil)
        try home.draw(at: 21)
        #expect(home.card.alarmKeyTitle(for: action) == AlarmKeyText.checkAgain && !home.card.checksAgainForHome)
        #expect(home.card.tapBesideKeysOpensHearth == opens)
    }

    @Test("While the garage's key reads Check again, with Disarm live under it, the Alarm card lies on it; with its own key back too", arguments: [
        ("close", "open", DoorAction.close), ("open", "open", .close), ("open", "opening", .stop),
    ])
    func garageCheckAgain(action: String, found: String, next: DoorAction) throws {
        let home = ArmHoldHome(), garage = ArmHoldHome.garage
        home.set(garage, action == "close" ? "open" : "closed")
        home.set(ArmHoldHome.panel, "armed_home")
        try home.draw(at: 0)
        #expect(!home.card.tapBesideKeysOpensHearth)
        let revision = try #require(home.card.garage).actionRevision
        let begun = try home.store.beginDoorOperation(expectedScope: "fixture", expectedRevision: revision, entityID: garage,
                                                      action: action, now: ArmHoldHome.at(1))
        let id = try #require(begun?.doorOperation?.id)
        #expect(try home.store.finishGarageStep(expectedScope: "fixture", operationID: id, outcome: .noAnswer,
                                                heldSince: ArmHoldHome.at(0), now: ArmHoldHome.at(62)) != nil)
        try home.draw(at: 63)
        #expect(home.card.garage?.held?.key == .checkAgain)
        #expect(home.card.actions == [.disarm] && home.card.disarmDimmed != true && !home.card.commandPending)
        #expect(!home.card.tapBesideKeysOpensHearth)

        // Close: the door still reads open. Open: it has moved since (08:01:04 is 64 s).
        let changed = action == "close" ? "2027-01-15T08:00:00+00:00" : "2027-01-15T08:01:04+00:00"
        let json = #"{"entity_id":"\#(garage)","state":"\#(found)","last_changed":"\#(changed)","attributes":{"supported_features":11,"device_class":"garage"}}"#
        let reading = HaStateReading(entityID: garage, json: json, checkedAt: ArmHoldHome.at(65))
        let merged = try #require(try home.store.merge([garage: reading], expectedScope: "fixture", checkedAt: ArmHoldHome.at(65)))
        if action == "close" {
            let operation = try #require(merged.doorOperation)
            #expect(garageCloseFollowUp(operation, reading: reading, now: ArmHoldHome.at(65)) == .didntClose)
            #expect(try home.store.settleGarageCloseFollowUp(expectedScope: "fixture", operationID: id, result: .didntClose,
                                                             reading: reading, now: ArmHoldHome.at(65)) != nil)
        }
        let card = alarmStoredSnapshot(try home.store.snapshot(), now: ArmHoldHome.at(65))
        #expect(card.garage?.action == next && card.garage?.held?.key == (action == "close" ? .tryAgain : nil))
        #expect(!card.tapBesideKeysOpensHearth)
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
        #expect(stamp.contains("private var onTapCatcher: Bool { isChargePoint || HomeWidgetKind(widgetKitKind: kind)?.liesOnTapCatcher == true }"))
        #expect(stamp.contains("if onTapCatcher { refreshRing } else { refreshRing.invalidatableContent() }"))
    }
}
