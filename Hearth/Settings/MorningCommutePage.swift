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
    /// When (days and hours) and Workplace (the ChargePoint place, read only), as on Android.
    @State private var window = CommuteStore.window
    @State private var workplace: CpLocation? = try? CpSessionStore.context().location
    /// Hearth Brain runs ChargePoint: the workplace is the brain's location and the brain keeps its
    /// own ChargePoint sign-in, so both point to the Hearth Brain page.
    @State private var brainMode = CpBrainModeCache.runsChargePoint
    @State private var brainLocation = CpBrainViewCache.current()?.state?.location
    @Environment(\.openURL) private var openURL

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
                    subtitle: commuteRowSubtitle(enabled: autojoinEnabled,
                                                 place: brainMode ? brainLocation?.title : workplace?.title)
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
                    subtitle: brainMode ? CpBrainCommuteText.checkBeforeLeave
                        : "At the door, asks you to sign in if Join would run out"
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
                    .disabled(brainMode)
                }
                .padding(.leading, HearthMetrics.childRowIndent)
            }

            // Notifications denied banner
            if notificationStatus == .denied {
                notificationsDeniedBanner
            }

            whenGroup
            workplaceGroup

            // Needed for Check before I leave section (its reminder is the phone's sign-in)
            if checkBeforeLeaveEnabled && !brainMode {
                haConfigSection
            }
        }
        .task {
            await refreshNotificationStatus()
            lastHeardDate = CommuteStore.lastHeard
        }
    }

    // MARK: - When

    /// Starts, Ends and Days: Hearth acts only inside this window (Android's When).
    private var whenGroup: some View {
        HearthGroup("When") {
            timeRow("Starts", minutes: window.startMin,
                    choices: COMMUTE_TIME_CHOICES.filter { $0 < window.endMin }) { window.startMin = $0 }
            timeRow("Ends", minutes: window.endMin,
                    choices: COMMUTE_TIME_CHOICES.filter { $0 > window.startMin }) { window.endMin = $0 }
            NavigationLink {
                CommuteDaysPage(days: window.days) { window.days = $0; saveWindow() }
            } label: {
                HearthRow(icon: "calendar", hue: .blue, title: "Days", subtitle: commuteDaysLabel(window.days)) {
                    HearthChevron()
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func timeRow(_ title: String, minutes: Int, choices: [Int], pick: @escaping (Int) -> Void) -> some View {
        Menu {
            ForEach(choices, id: \.self) { choice in
                Button {
                    pick(choice)
                    saveWindow()
                } label: {
                    if choice == minutes { Label(commuteClockText(choice), systemImage: "checkmark") }
                    else { Text(commuteClockText(choice)) }
                }
            }
        } label: {
            HearthRow(icon: "clock", hue: .blue, title: title, subtitle: commuteClockText(minutes)) {
                HearthChevron()
            }
        }
        .buttonStyle(.plain)
    }

    private func saveWindow() {
        CommuteStore.window = window
        window = CommuteStore.window
    }

    // MARK: - Workplace

    /// The charger ChargePoint already has (change it on the ChargePoint page's Place). Drive time
    /// is Home Assistant's: its commute sensors say when the car is about 30 / 45 min from here.
    @ViewBuilder private var workplaceGroup: some View {
        if brainMode { brainWorkplaceGroup } else { phoneWorkplaceGroup }
    }

    /// Hearth Brain's location, set on the Hearth Brain page in Home Assistant.
    private var brainWorkplaceGroup: some View {
        VStack(alignment: .leading, spacing: HearthMetrics.labelSpacing) {
            HearthGroup("Workplace") {
                Button {
                    if let page = HaConfigStore.load().flatMap({ cpBrainPageURL(baseUrl: $0.baseUrl) }) { openURL(page) }
                } label: {
                    HearthRow(icon: "mappin.and.ellipse", hue: .orange,
                              title: CpBrainCommuteText.workplaceTitle(brainLocation),
                              subtitle: CpBrainCommuteText.workplaceSubtitle) {
                        HearthChevron()
                    }
                }
                .buttonStyle(.plain)
            }
            HearthFootnote(commuteDriveTimeNote)
        }
    }

    private var phoneWorkplaceGroup: some View {
        VStack(alignment: .leading, spacing: HearthMetrics.labelSpacing) {
            HearthGroup("Workplace") {
                HearthRow(icon: "mappin.and.ellipse", hue: .orange,
                          title: workplace?.title ?? "No ChargePoint location yet",
                          subtitle: workplace.map { $0.fullAddress.isEmpty ? $0.name : $0.fullAddress }
                              ?? "Pick a location on the ChargePoint page")
            }
            HearthFootnote(commuteDriveTimeNote)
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

// MARK: - Days

/// Morning commute's Days: the mornings Hearth watches (at least one).
@MainActor
private struct CommuteDaysPage: View {
    @State private var days: Set<Int>
    let onChange: (Set<Int>) -> Void

    init(days: Set<Int>, onChange: @escaping (Set<Int>) -> Void) {
        _days = State(initialValue: days)
        self.onChange = onChange
    }

    var body: some View {
        HearthPage("Days", subtitle: "Hearth watches only on these mornings.") {
            HearthGroup {
                ForEach(commuteWeekOrder, id: \.self) { day in
                    HearthRow(icon: "calendar", hue: .blue, title: Calendar.current.weekdaySymbols[day - 1]) {
                        HearthSwitch(isOn: Binding(
                            get: { days.contains(day) },
                            set: { on in
                                var next = days
                                if on { next.insert(day) } else { next.remove(day) }
                                // At least one morning: the last day can't be turned off.
                                guard !next.isEmpty else { return }
                                days = next
                                onChange(next)
                            }
                        ))
                    }
                }
            }
        }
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
