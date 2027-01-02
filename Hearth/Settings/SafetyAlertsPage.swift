import SwiftUI
import HearthKit
import UserNotifications

/// Safety alerts settings page — failure notifications.
/// Enables the feature, shows retry behavior, and handles notification permissions.
@MainActor
struct SafetyAlertsPage: View {
    @State private var enabled: Bool
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined

    init() {
        _enabled = State(initialValue: HouseFeaturesStore.safetyEnabled)
    }

    var body: some View {
        HearthPage("Safety alerts", subtitle: "If a close, lock or arm fails") {
            // Enable toggle
            HearthGroup {
                HearthRow(
                    icon: "shield",
                    hue: .neutral,
                    title: "Safety alerts",
                    subtitle: enabled ? "On" : "Off"
                ) {
                    HearthSwitch(isOn: Binding(
                        get: { enabled },
                        set: { newValue in
                            enabled = newValue
                            HouseFeaturesStore.safetyEnabled = newValue
                            if !newValue { ArmNotices.switchedOff() }

                            // Request notification permission when enabling (if not determined)
                            if newValue && notificationStatus == .notDetermined {
                                Task {
                                    let granted = await HouseNotify.requestPermission()
                                    notificationStatus = granted ? .authorized : .denied
                                }
                            }
                        }
                    ))
                }
            }

            // Notifications denied banner (only when enabled)
            if notificationBannerState(enabled: enabled, hasNotificationAccess: notificationStatus == .authorized) == .needsPermission {
                notificationsDeniedBanner
            }

            // Description sections (always show)
            failureDescriptionSection
            retryDescriptionSection
            goodnightDescriptionSection
        }
        .task {
            notificationStatus = await HouseNotify.authorizationStatus()
        }
    }

    // MARK: - Notifications Denied Banner

    private var notificationsDeniedBanner: some View {
        HearthBanner(
            icon: "bell.slash.fill",
            title: "Notifications are off for Hearth",
            detail: "Safety alerts can't reach you",
            actionTitle: "Turn on",
            detailWarn: false
        ) {
            handleNotificationPermission()
        }
    }

    // MARK: - Description Sections

    private var failureDescriptionSection: some View {
        HearthFootnote("Tells you when the garage won't close, a lock won't lock or the alarm won't arm.",
                       icon: "shield.fill")
    }

    private var retryDescriptionSection: some View {
        HearthFootnote("For a lock, Hearth tries again before it tells you.", icon: "arrow.clockwise")
    }

    private var goodnightDescriptionSection: some View {
        HearthFootnote("A lock or garage that fails during Goodnight is only named in Goodnight's own closing message.",
                       icon: "moon.stars")
    }

    // MARK: - Helpers

    private func handleNotificationPermission() {
        if notificationStatus == .notDetermined {
            Task {
                let granted = await HouseNotify.requestPermission()
                notificationStatus = granted ? .authorized : .denied
            }
        } else {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        }
    }
}

// MARK: - Previews

#Preview("Enabled - Light") {
    NavigationStack {
        SafetyAlertsPage()
    }
    .preferredColorScheme(.light)
}

#Preview("Enabled - Dark") {
    NavigationStack {
        SafetyAlertsPage()
    }
    .preferredColorScheme(.dark)
}

#Preview("Off - Light") {
    struct OffPreview: View {
        init() {
            HouseFeaturesStore.safetyEnabled = false
        }

        var body: some View {
            NavigationStack {
                SafetyAlertsPage()
            }
        }
    }
    return OffPreview()
        .preferredColorScheme(.light)
}

#Preview("Notifications Denied - Light") {
    struct DeniedPreview: View {
        init() {
            HouseFeaturesStore.safetyEnabled = true
        }

        var body: some View {
            NavigationStack {
                SafetyAlertsPage()
            }
        }
    }
    return DeniedPreview()
        .preferredColorScheme(.light)
}

#Preview("Notifications Denied - Dark") {
    struct DeniedPreview: View {
        init() {
            HouseFeaturesStore.safetyEnabled = true
        }

        var body: some View {
            NavigationStack {
                SafetyAlertsPage()
            }
        }
    }
    return DeniedPreview()
        .preferredColorScheme(.dark)
}
