import Foundation
import Testing
@testable import HearthKit

/// QA-103 (F-104, the mirror of Android QA-93): labels say what they do, and Back on Excluded
/// chargers with unsaved switches asks first (A10).
@Suite("Settings labels match what they do (QA-103)")
struct SettingsLabelsTests {
    @Test func removeIsLabelledAsTheHowToItOpens() {
        #expect(SettingsLabelText.howToRemoveWidget.hasPrefix("How to"))
    }

    @Test func addAlarmOpensTheAlarmWidgetPageOrHomeAssistantFirst() {
        #expect(goodnightAddAlarmDestination(haConnected: true) == .widgetPage(.alarm))
        #expect(goodnightAddAlarmDestination(haConnected: false) == .homeAssistant)
    }

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    private func source(_ path: String) throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func theViewsAreWired() throws {
        let page = try source("Hearth/Widgets/WidgetPage.swift")
        #expect(page.contains("placementRow(SettingsLabelText.howToRemoveWidget"))
        #expect(!page.contains("placementRow(\"Remove from home screen\""))
        let goodnight = try source("Hearth/Settings/GoodnightPage.swift")
        #expect(goodnight.contains("onAddAlarm(goodnightAddAlarmDestination(haConnected:"))
        let app = try source("Hearth/HearthApp.swift")
        #expect(app.contains("GoodnightPage(onAddAlarm:"))
        let excluded = try source("Hearth/Settings/CpExcludedChargersPage.swift")
        #expect(excluded.contains("private var hasChanges: Bool { model.draft?.isDirty == true }"))
        #expect(excluded.contains(".navigationBarBackButtonHidden(hasChanges)"))
        #expect(excluded.contains(".confirmationDialog(HearthDiscardText.title, isPresented: $askingDiscard"))
    }

    /// While Save is out, Back waits: the switches are already sent, so it must not ask to discard them
    /// (#301 review). The system Back stays hidden too, as the draft is still unsaved.
    @Test func backOnExcludedChargersWaitsWhileBusy() throws {
        let excluded = try source("Hearth/Settings/CpExcludedChargersPage.swift")
        let back = try #require(excluded.range(of: "Label(\"Back\", systemImage: \"chevron.backward\")"))
        let identifier = try #require(excluded.range(of: ".accessibilityIdentifier(\"cp.excluded.back\")"))
        #expect(back.upperBound < identifier.lowerBound)
        #expect(excluded[back.upperBound..<identifier.lowerBound].contains(".disabled(busy)"))
    }
}
