import Foundation
import Testing
@testable import HearthKit

@Suite("Goodnight is on, but iOS lets Hearth show no notifications")
struct GoodnightNotificationsLineTests {
    @Test("The line stands only while Goodnight is on and notifications aren't allowed", arguments: [true, false], [true, false])
    func line(enabled: Bool, allowed: Bool) {
        #expect(goodnightNotificationsLine(enabled: enabled, hasAlarm: false, notificationsAllowed: allowed) == nil, "without an alarm there is nothing to tell")
        let words = "Notifications are off, so Hearth can't tell you if Goodnight stops or the alarm didn't arm."
        #expect(goodnightNotificationsLine(enabled: enabled, hasAlarm: true, notificationsAllowed: allowed) == (enabled && !allowed ? words : nil))
    }

    @Test("Goodnight's page asks when it is switched on, never when it is only opened, and looks again on a return")
    func page() throws {
        let page = try Self.source("Hearth/Settings/GoodnightPage.swift")
        #expect(page.components(separatedBy: "askOnce()").count == 2)
        #expect(page.contains("if newValue { Task { notificationsAllowed = await GoodnightNotificationsLine.askOnce() } }"))
        #expect(page.components(separatedBy: "GoodnightNotificationsLine.areAllowed()").count == 3)
        #expect(page.contains("GoodnightNotificationsLine(enabled: config.enabled, hasAlarm: hasAlarm, notificationsAllowed: $notificationsAllowed)"))
    }

    @Test("Hearth's home page has the line once, never asks by itself, and looks again on a return")
    func home() throws {
        let home = try Self.source("Hearth/Home/HomeView.swift")
        #expect(home.components(separatedBy: "GoodnightNotificationsLine(enabled:").count == 2)
        #expect(!home.contains("askOnce()") && !home.contains("requestPermission"))
        #expect(home.components(separatedBy: "GoodnightNotificationsLine.areAllowed()").count == 3)
    }

    @Test("iOS's question comes only if it was never asked; otherwise a tap opens iOS's Settings")
    func asks() throws {
        let line = try Self.source("Hearth/Settings/GoodnightNotificationsLine.swift")
        #expect(line.contains("guard await HouseNotify.authorizationStatus() == .notDetermined else"))
        #expect(line.contains("== .denied, let url = URL(string: UIApplication.openSettingsURLString)"))
    }

    private static func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }
}
