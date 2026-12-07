import SwiftUI
import HearthKit
import UserNotifications

/// Morning commute auto-join settings page.
/// Enables the feature, shows sensor detection status, provides HA config YAML, and handles notification permissions.
@MainActor
struct MorningCommutePage: View {
    @State private var autojoinEnabled: Bool
    @State private var checkBeforeLeaveEnabled: Bool
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var lastHeardDate: Date? = nil
    @State private var copiedSensor = false
    @State private var copiedAutomation = false

    init() {
        _autojoinEnabled = State(initialValue: CommuteStore.enabled)
        _checkBeforeLeaveEnabled = State(initialValue: CommuteStore.checkBeforeLeaveEnabled)
        _lastHeardDate = State(initialValue: CommuteStore.lastHeard)
    }

    var body: some View {
        HearthPage("Morning commute") {
            // Two toggle rows in one card
            HearthGroup {
                HearthRow(
                    icon: "figure.walk",
                    hue: .blue,
                    title: "Auto-join on my commute",
                    subtitle: commuteRowSubtitle(enabled: autojoinEnabled)
                ) {
                    HearthSwitch(isOn: Binding(
                        get: { autojoinEnabled },
                        set: { newValue in
                            autojoinEnabled = newValue
                            CommuteStore.enabled = newValue

                            // Request notification permission when enabling (if not determined)
                            if newValue && notificationStatus == .notDetermined {
                                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
                                    Task { @MainActor in
                                        await refreshNotificationStatus()
                                    }
                                }
                            }
                        }
                    ))
                }

                // A part of Auto-join: indented under it, as on Android.
                HearthRow(
                    icon: "calendar.badge.clock",
                    hue: .blue,
                    title: "Check before I leave",
                    subtitle: "At the door, asks you to sign in if Join would run out"
                ) {
                    HearthSwitch(isOn: Binding(
                        get: { checkBeforeLeaveEnabled },
                        set: { newValue in
                            checkBeforeLeaveEnabled = newValue
                            CommuteStore.checkBeforeLeaveEnabled = newValue
                            // Request notification permission when enabling (if not determined)
                            if newValue && notificationStatus == .notDetermined {
                                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
                                    Task { @MainActor in
                                        await refreshNotificationStatus()
                                    }
                                }
                            }
                        }
                    ))
                }
                .padding(.leading, HearthMetrics.childRowIndent)
            }

            // Notifications denied banner
            if notificationStatus == .denied {
                notificationsDeniedBanner
            }

            // Needed for Check before I leave section
            if checkBeforeLeaveEnabled {
                haConfigSection
            }
        }
        .task {
            await refreshNotificationStatus()
            lastHeardDate = CommuteStore.lastHeard
        }
    }

    // MARK: - Detection Status

    private var detectionStatus: CommuteStatus {
        commuteStatus(lastHeard: lastHeardDate, now: Date())
    }

    private var detectionSubtitle: String {
        switch detectionStatus {
        case .found:
            return "Sensor active"
        case .lastHeard(let date):
            return "Last heard \(HearthTimeFormatter.shortTime(date))"
        case .waiting:
            return "Waiting for first sensor read"
        }
    }

    @ViewBuilder
    private var detectionPill: some View {
        switch detectionStatus {
        case .found:
            StatusPill("Found", tone: .ok)
        case .lastHeard:
            StatusPill("Stale", tone: .neutral)
        case .waiting:
            StatusPill("Waiting", tone: .warn)
        }
    }

    // MARK: - Notifications Denied Banner

    private var notificationsDeniedBanner: some View {
        HearthBanner(
            icon: "bell.slash.fill",
            title: "Notifications are off for Hearth",
            detail: "Sign-in reminders can't reach you",
            actionTitle: "Turn on"
        ) {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        }
    }

    // MARK: - HA Config Section

    @ViewBuilder
    private var haConfigSection: some View {
        VStack(spacing: HearthMetrics.labelSpacing) {
            HearthGroup("Needed for Check before I leave") {
                HearthRow(
                    icon: "sensor",
                    hue: .green,
                    title: "Copy the sensor",
                    subtitle: sensorStatusText
                ) {
                    Button {
                        UIPasteboard.general.string = sensorYAML
                        copiedSensor = true
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            copiedSensor = false
                        }
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                    .hearthInline()
                }

                HearthRow(
                    icon: "arrow.triangle.turn.up.right.diamond",
                    hue: .green,
                    title: "Copy the automation",
                    subtitle: automationStatusText
                ) {
                    Button {
                        UIPasteboard.general.string = automationYAML
                        copiedAutomation = true
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            copiedAutomation = false
                        }
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                    .hearthInline()
                }
            }

            HearthFootnote("Paste the sensor into configuration.yaml and the automation as a new automation. Nothing else is shared.")
        }
    }

    private var sensorStatusText: String {
        switch detectionStatus {
        case .found:
            return "Found in Home Assistant"
        case .lastHeard(let date):
            return "Last heard: today \(HearthTimeFormatter.shortTime(date))"
        case .waiting:
            return "Waiting for first read"
        }
    }

    private var automationStatusText: String {
        // For now, show found if sensor is found
        switch detectionStatus {
        case .found:
            return "Found in Home Assistant"
        case .lastHeard(let date):
            return "Last heard: today \(HearthTimeFormatter.shortTime(date))"
        case .waiting:
            return "Waiting for first read"
        }
    }


    // MARK: - HA YAML Templates

    private var sensorYAML: String {
        """
        template:
          - binary_sensor:
              - name: "Leaving home soon"
                unique_id: leaving_home_soon
                state: >
                  {% set door = states('binary_sensor.front_door_contact') %}
                  {{ door == 'on' }}
        """
    }

    private var automationYAML: String {
        """
        automation:
          - alias: "Check before leave reminder"
            trigger:
              - platform: state
                entity_id: binary_sensor.leaving_home_soon
                to: 'on'
            action:
              - service: notify.mobile_app
                data:
                  message: "Check if you need to sign in to ChargePoint"
        """
    }

    // MARK: - Helpers

    private func refreshNotificationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationStatus = settings.authorizationStatus
    }
}

// MARK: - Previews

#Preview("Enabled - Light") {
    NavigationStack {
        MorningCommutePage()
    }
    .preferredColorScheme(.light)
}

#Preview("Enabled - Dark") {
    NavigationStack {
        MorningCommutePage()
    }
    .preferredColorScheme(.dark)
}

#Preview("Notifications Denied - Light") {
    struct DeniedPreview: View {
        var body: some View {
            NavigationStack {
                MorningCommutePage()
                    .task {
                        // Simulate denied state
                        // In real app, this comes from UNUserNotificationCenter
                    }
            }
        }
    }
    return DeniedPreview()
        .preferredColorScheme(.light)
}

#Preview("Waiting State - Dark") {
    NavigationStack {
        MorningCommutePage()
    }
    .preferredColorScheme(.dark)
}
