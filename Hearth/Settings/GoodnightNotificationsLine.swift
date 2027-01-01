import SwiftUI
import HearthKit
import UserNotifications

/// Goodnight is on, but its notice couldn't be shown. A tap asks iOS's question if it was never asked, otherwise it opens Hearth's page
/// in iOS's Settings.
@MainActor
struct GoodnightNotificationsLine: View {
    let enabled: Bool
    let hasAlarm: Bool
    @Binding var notificationsAllowed: Bool

    var body: some View {
        if let line = goodnightNotificationsLine(enabled: enabled, hasAlarm: hasAlarm, notificationsAllowed: notificationsAllowed) {
            Button {
                Task { notificationsAllowed = await Self.turnOn() }
            } label: {
                HearthBanner(icon: "bell.slash.fill", title: line)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Turns notifications on")
        }
    }

    static func areAllowed() async -> Bool {
        [.authorized, .provisional, .ephemeral].contains(await HouseNotify.authorizationStatus())
    }

    /// iOS's own question, only if it was never asked. Returns whether notifications are allowed now.
    static func askOnce() async -> Bool {
        guard await HouseNotify.authorizationStatus() == .notDetermined else { return await areAllowed() }
        return await HouseNotify.requestPermission()
    }

    private static func turnOn() async -> Bool {
        if await HouseNotify.authorizationStatus() == .denied, let url = URL(string: UIApplication.openSettingsURLString) {
            await UIApplication.shared.open(url)
        }
        return await askOnce()
    }
}
