import Foundation
import Testing
@testable import HearthKit

/// QA-469: after a failed temperature change the medium card said "Update failed · Try again" as plain text. It says
/// "Didn't change" with Try again as a key, and never promises a key it doesn't draw.
@Suite("A failed temperature change has a real Try again key (QA-469)")
struct ThermostatTryAgainTests {
    @Test("The line itself never promises a key", arguments: ["heatUp", "heatDown", "coolUp", "coolDown", "rangeUp", "rangeDown"])
    func theLineIsNoKey(action: String) throws {
        let failed = ClimateOperation(entityID: "climate.room", action: action, startedAt: Date(timeIntervalSince1970: 100),
                                      error: "Home Assistant unavailable")
        let words = try #require(climateApplyingOperation(.compactSample, failed).commandFeedback)
        #expect(!words.contains("Try again") && !words.contains("Update failed"), "\(words)")
    }

    @Test("The card draws Try again as a key with its own intent, and Check again as a reading")
    func theCardDrawsTheKey() throws {
        let card = try WidgetNoOpenSourceTests.source("Shared/ThermostatBeaconView.swift")
        #expect(card.contains("GrownKey(intent: ClimateRetryIntent("))
        #expect(card.contains("GrownKey(intent: WidgetRefreshIntent(Self.kind, thermostatOrigin:"))
        #expect(try WidgetNoOpenSourceTests.source("Shared/ClimateIntents.swift").contains("struct ClimateRetryIntent: AppIntent"))
    }

    @Test("VoiceOver hears that the change failed, not only why")
    func theFailureIsSpoken() throws {
        let card = try WidgetNoOpenSourceTests.source("Shared/ThermostatBeaconView.swift")
        #expect(!card.contains(".accessibilityLabel(snap.commandError ??"))
        #expect(card.contains(".accessibilityLabel(snap.commandFailureSpoken ??"))
    }
}
