import SwiftUI
import HearthKit

/// Goodnight key settings page.
/// Enables the feature, shows what a run does, and configures hours, arm mode, and keep-on lights.
@MainActor
struct GoodnightPage: View {
    @State private var config: GoodnightConfig
    @State private var hasAlarm: Bool
    @State private var showHomeAssistant = false
    @State private var showHoursPicker = false
    @State private var showArmModePicker = false
    @State private var showKeepOnPicker = false
    @State private var allLights: [String] = []
    @State private var lastRun = GoodnightStore.lastRun()
    @State private var notificationsAllowed = true

    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init() {
        let loaded = GoodnightStore.load()
        _config = State(initialValue: loaded)
        _hasAlarm = State(initialValue: HaConfigStore.load()?.isComplete == true)
    }

    var body: some View {
        HearthPage("Goodnight key") {
            Group {
                // Enable toggle
                HearthGroup {
                    HearthRow(
                        icon: "moon.stars",
                        hue: .purple,
                        title: "Goodnight key",
                        subtitle: toggleSubtitle
                    ) {
                        HearthSwitch(isOn: Binding(
                            get: { config.enabled },
                            set: { newValue in
                                config.enabled = newValue
                                GoodnightStore.save(config)
                                if newValue { Task { notificationsAllowed = await GoodnightNotificationsLine.askOnce() } }
                            }
                        ))
                    }
                }

                GoodnightNotificationsLine(enabled: config.enabled, hasAlarm: hasAlarm, notificationsAllowed: $notificationsAllowed)

                // The last run left the house unarmed, or a door to look at
                if let note = lastRun?.note(now: Date(), time: { HearthTimeFormatter.shortTime($0) }) {
                    HearthBanner(icon: "shield.slash", title: note.title, detail: note.detail)
                }

                // No alarm banner (when alarm not configured)
                if goodnightPageState(hasAlarm: hasAlarm) == .noAlarm {
                    noAlarmBanner
                }

                // What a run does, only while it is on
                if config.enabled {
                    goodnightDoesSection
                }

                // Configuration groups (only when alarm is configured)
                if goodnightPageState(hasAlarm: hasAlarm) == .ready {
                    whenGroup
                    keepOnGroup
                    footerText
                }
            }
            .hearthContentAnimation(value: hasAlarm, reduceMotion: reduceMotion)
        }
        .sheet(isPresented: $showHomeAssistant) {
            NavigationStack {
                HomeAssistantPage(config: HaConfigStore.load()) { next in
                    // Reload hasAlarm state when HA config changes
                    hasAlarm = next?.isComplete == true
                    if next?.isComplete == true {
                        showHomeAssistant = false
                    }
                }
                .hearthCloseButton {
                    showHomeAssistant = false
                    // Reload hasAlarm on dismiss
                    hasAlarm = HaConfigStore.load()?.isComplete == true
                }
            }
        }
        .sheet(isPresented: $showHoursPicker) {
            HoursPickerSheet(
                startHour: config.startHour,
                endHour: config.endHour,
                onSave: { start, end in
                    config.startHour = start
                    config.endHour = end
                    GoodnightStore.save(config)
                    showHoursPicker = false
                },
                onCancel: { showHoursPicker = false }
            )
        }
        .sheet(isPresented: $showArmModePicker) {
            ArmModePickerSheet(
                armMode: config.armMode,
                onSave: { mode in
                    config.armMode = mode
                    GoodnightStore.save(config)
                    showArmModePicker = false
                },
                onCancel: { showArmModePicker = false }
            )
        }
        .sheet(isPresented: $showKeepOnPicker) {
            KeepOnLightsSheet(
                selectedLights: config.keepOnLights,
                allLights: allLights,
                onSave: { lights in
                    config.keepOnLights = lights
                    GoodnightStore.save(config)
                    showKeepOnPicker = false
                },
                onCancel: { showKeepOnPicker = false }
            )
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            lastRun = GoodnightStore.lastRun()
            Task { notificationsAllowed = await GoodnightNotificationsLine.areAllowed() }
        }
        .task { notificationsAllowed = await GoodnightNotificationsLine.areAllowed() }
        .task {
            // Load available lights for keep-on picker
            await loadAvailableLights()
        }
    }

    // MARK: - Helpers

    private func loadAvailableLights() async {
        guard let haConfig = HaConfigStore.load(), haConfig.hasAuth else {
            allLights = []
            return
        }
        do {
            let client = HaClient(haConfig), asked = Date()
            let statesJson = try await client.allStatesJson()
            GoodnightStore.doorsRead(inAllStates: statesJson, askedAt: asked)
            lastRun = GoodnightStore.lastRun()
            let entities = parseEntities(statesJson)
            allLights = entities.filter { $0.id.hasPrefix("light.") }.map(\.id)
        } catch {
            allLights = []
        }
    }

    // MARK: - Toggle Subtitle

    private var toggleSubtitle: String {
        if !config.enabled {
            return "Off"
        }
        if !hasAlarm {
            return "On"
        }
        return "On · starts from Shortcuts"
    }

    // MARK: - No Alarm Banner

    private var noAlarmBanner: some View {
        HearthBanner(
            icon: "shield.checkered",
            title: "No alarm chosen",
            detail: "Choose one on the Alarm widget's page in Hearth",
            actionTitle: "Home Assistant"
        ) {
            showHomeAssistant = true
        }
    }

    // MARK: - Goodnight Does Section

    /// What a run does, as one light line (it is a fact, not a set of buttons).
    @ViewBuilder
    private var goodnightDoesSection: some View {
        VStack(alignment: .leading, spacing: HearthMetrics.labelSpacing) {
            HearthSectionLabel("Goodnight does")
            HearthInlineFacts([
                .init("door.garage.closed", "Close garage"),
                .init("lightbulb.slash.fill", "Lights off"),
                .init("lock.fill", "Lock"),
                .init("shield.fill", "Arm alarm")
            ])
        }
    }

    // MARK: - When Group

    @ViewBuilder
    private var whenGroup: some View {
        Group {
            HearthGroup("When") {
                // Hours row
                Button {
                    showHoursPicker = true
                } label: {
                    HearthRow(
                        icon: "clock",
                        hue: .purple,
                        title: "Hours",
                        subtitle: hoursSubtitle
                    ) {
                        HearthChevron()
                    }
                }
                .buttonStyle(.plain)

                // Arm mode row
                Button {
                    showArmModePicker = true
                } label: {
                    HearthRow(
                        icon: "shield.fill",
                        hue: .blue,
                        title: "Arm mode",
                        subtitle: armModeSubtitle
                    ) {
                        HearthChevron()
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var hoursSubtitle: String {
        let calendar = Calendar.current
        let now = Date()

        // Convert hours to Date objects for formatting
        let startDate = calendar.date(bySettingHour: config.startHour, minute: 0, second: 0, of: now) ?? now
        let endDate = calendar.date(bySettingHour: config.endHour, minute: 0, second: 0, of: now) ?? now

        return HearthTimeFormatter.hourRange(from: startDate, to: endDate)
    }

    private var armModeSubtitle: String {
        switch config.armMode {
        case .night:
            return "Night (Home if the panel has no Night)"
        case .home:
            return "Home"
        }
    }

    // MARK: - Keep On Group

    @ViewBuilder
    private var keepOnGroup: some View {
        Group {
            HearthGroup("Keep on at night") {
                Button {
                    showKeepOnPicker = true
                } label: {
                    HearthRow(
                        icon: "lightbulb.fill",
                        hue: .amber,
                        title: "Keep on",
                        subtitle: keepOnSubtitle
                    ) {
                        HearthChevron()
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var keepOnSubtitle: String {
        if config.keepOnLights.isEmpty {
            return "No lights"
        }
        // Extract light name from entity ID (e.g., "light.porch" → "Porch")
        let names = config.keepOnLights.map { entityId in
            entityId.split(separator: ".").last.map { String($0).capitalized } ?? entityId
        }
        return names.joined(separator: ", ")
    }

    // MARK: - Footer Text

    @ViewBuilder
    private var footerText: some View {
        HearthFootnote("Start it with “Run Goodnight” in the Shortcuts app. It only runs during these hours. The Home key on the Alarm widget only arms Home.")
    }
}

// MARK: - Previews

#Preview("Configured - On - Light") {
    NavigationStack {
        GoodnightPage()
    }
    .preferredColorScheme(.light)
    .onAppear {
        GoodnightStore.save(GoodnightConfig(
            enabled: true,
            startHour: 21,
            endHour: 5,
            armMode: .night,
            keepOnLights: ["light.porch"]
        ))
    }
}

#Preview("Configured - On - Dark") {
    NavigationStack {
        GoodnightPage()
    }
    .preferredColorScheme(.dark)
    .onAppear {
        GoodnightStore.save(GoodnightConfig(
            enabled: true,
            startHour: 21,
            endHour: 5,
            armMode: .night,
            keepOnLights: ["light.porch"]
        ))
    }
}

#Preview("Configured - Off - Light") {
    NavigationStack {
        GoodnightPage()
    }
    .preferredColorScheme(.light)
    .onAppear {
        GoodnightStore.save(GoodnightConfig(
            enabled: false,
            startHour: 21,
            endHour: 5,
            armMode: .night,
            keepOnLights: ["light.porch"]
        ))
    }
}

// MARK: - Picker Sheets

@MainActor
private struct HoursPickerSheet: View {
    @State private var startHour: Int
    @State private var endHour: Int
    let onSave: (Int, Int) -> Void
    let onCancel: () -> Void
    @Environment(\.colorScheme) private var scheme

    init(startHour: Int, endHour: Int, onSave: @escaping (Int, Int) -> Void, onCancel: @escaping () -> Void) {
        _startHour = State(initialValue: startHour)
        _endHour = State(initialValue: endHour)
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        NavigationStack {
            HearthPage("Hours") {
                HearthGroup {
                    hourRow("Start hour", icon: "moon", selection: $startHour)
                    hourRow("End hour", icon: "sunrise", selection: $endHour)
                }
            }
            .hearthCloseButton("Cancel", action: onCancel)
            .hearthSaveButton { onSave(startHour, endHour) }
        }
    }

    private func hourRow(_ title: String, icon: String, selection: Binding<Int>) -> some View {
        HearthRow(icon: icon, hue: .purple, title: title) {
            Picker(title, selection: selection) {
                ForEach(0..<24, id: \.self) { hour in
                    Text(formatHour(hour)).tag(hour)
                }
            }
            .pickerStyle(.menu)
            .tint(HearthColor.ink(scheme))
        }
    }

    private func formatHour(_ hour: Int) -> String {
        let calendar = Calendar.current
        let now = Date()
        let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: now) ?? now
        return HearthTimeFormatter.hourOnly(date)
    }
}

@MainActor
private struct ArmModePickerSheet: View {
    @State private var armMode: GoodnightArmMode
    let onSave: (GoodnightArmMode) -> Void
    let onCancel: () -> Void

    init(armMode: GoodnightArmMode, onSave: @escaping (GoodnightArmMode) -> Void, onCancel: @escaping () -> Void) {
        _armMode = State(initialValue: armMode)
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        NavigationStack {
            HearthPage("Arm mode") {
                VStack(spacing: HearthMetrics.labelSpacing) {
                    HearthGroup(dividerInset: HearthMetrics.rowSidePadding) {
                        choice("Night", .night)
                        choice("Home", .home)
                    }
                    HearthFootnote("Night guards the doors and windows while you move around inside. Home is used if your panel has no Night.")
                }
            }
            .hearthCloseButton("Cancel", action: onCancel)
            .hearthSaveButton { onSave(armMode) }
        }
    }

    private func choice(_ title: String, _ mode: GoodnightArmMode) -> some View {
        Button {
            armMode = mode
        } label: {
            HearthChoiceRow(title, selected: armMode == mode)
        }
        .buttonStyle(.plain)
        .accessibilityValue(armMode == mode ? "Selected" : "Not selected")
    }
}

@MainActor
private struct KeepOnLightsSheet: View {
    @State private var selectedLights: [String]
    let allLights: [String]
    let onSave: ([String]) -> Void
    let onCancel: () -> Void

    init(selectedLights: [String], allLights: [String], onSave: @escaping ([String]) -> Void,
         onCancel: @escaping () -> Void) {
        _selectedLights = State(initialValue: selectedLights)
        self.allLights = allLights
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        NavigationStack {
            HearthPage("Keep on at night") {
                if allLights.isEmpty {
                    HearthGroup {
                        HearthTextRow("No lights found. Check that Home Assistant is connected.")
                    }
                } else {
                    HearthLazyGroup(allLights, id: \.self) { lightId in
                        Button {
                            if selectedLights.contains(lightId) {
                                selectedLights.removeAll { $0 == lightId }
                            } else {
                                selectedLights.append(lightId)
                            }
                        } label: {
                            HearthChoiceRow(lightName(lightId), selected: selectedLights.contains(lightId))
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(selectedLights.contains(lightId) ? "Selected" : "Not selected")
                    }
                }
            }
            .hearthCloseButton("Cancel", action: onCancel)
            .hearthSaveButton { onSave(selectedLights) }
        }
    }

    private func lightName(_ entityId: String) -> String {
        entityId.split(separator: ".").last.map { String($0).replacingOccurrences(of: "_", with: " ").capitalized } ?? entityId
    }
}

// No-alarm previews removed: they cannot inject state to force hasAlarm=false
// (hasAlarm comes from HaConfigStore.load()?.isComplete at runtime)
