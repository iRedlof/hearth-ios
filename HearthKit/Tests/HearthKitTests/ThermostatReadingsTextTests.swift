import Foundation
import Testing
@testable import HearthKit

/// QA-102: the Thermostat readings screen's words and its "Open Settings" (APP-THERMO-SETTINGS,
/// DL-THERMO).
@Suite("Thermostat readings: no Live tab, and Open Settings opens the Thermostat page")
struct ThermostatReadingsTextTests {
    @Test func theWordsPointAtHomeNotALiveTab() {
        for line in [ThermostatReadingsText.notSaved, ThermostatReadingsText.expired, ThermostatReadingsText.missing] {
            #expect(!line.contains("Live"), "\(line)")
            #expect(line.hasSuffix("Pull down on Hearth's Home to refresh."), "\(line)")
        }
    }

    /// Open Settings lands where Home's own "Choose thermostat" goes: the Thermostat widget's page.
    @Test func openSettingsGoesWhereHomesChooseThermostatGoes() throws {
        let noClimate = HaConfig(baseUrl: "https://home.example", token: "inert", entityId: "")
        let setup = try #require(homeWidgetSetup(.thermostat, config: noClimate, ha: .connected, chargePointSignedIn: false))
        #expect(setup.line == "Choose thermostat")
        #expect(thermostatReadingsSettingsRoute == setup.route)
        #expect(thermostatReadingsSettingsRoute != .homeAssistant)
    }

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    private func source(_ path: String) throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func theScreensUseThemAndNoLiveTabIsLeft() throws {
        for path in ["Shared/ThermostatNavigation.swift", "Hearth/ThermostatControlsScreen.swift"] {
            let text = try source(path)
            #expect(!text.contains("Live tab") && !text.contains("Open Live"), "\(path)")
        }
        #expect(try source("Shared/ThermostatNavigation.swift").contains("ThermostatReadingsText.notSaved"))
        let app = try source("Hearth/HearthApp.swift")
        let settings = try #require(app.range(of: "}, onSettings: {"))
        let body = String(app[settings.upperBound...].prefix(500))
        #expect(body.contains("handleHomeRoute(thermostatReadingsSettingsRoute)"))
        let own = body[..<(body.range(of: "onReconnect")?.lowerBound ?? body.endIndex)]
        #expect(!own.contains("presentedSheet = nil"), "Open Settings never just dismisses to Home")
    }
}
