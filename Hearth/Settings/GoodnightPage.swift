import SwiftUI
import HearthKit

/// Goodnight key settings page.
/// Enables the feature, shows what one tap does, and configures hours, arm mode, and keep-on lights.
@MainActor
struct GoodnightPage: View {
    @State private var config: GoodnightConfig
    @State private var hasAlarm: Bool
    @State private var showHomeAssistant = false
    @State private var showHoursPicker = false
    @State private var showArmModePicker = false
    @State private var showKeepOnPicker = false
    @State private var lights = GoodnightLights()

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// "Add Alarm": the Alarm widget's page, or Home Assistant's to connect first
    /// (`goodnightAddAlarmDestination`, QA-103). Nil (previews): the Home Assistant sheet.
    private let onAddAlarm: ((WidgetSetupDestination) -> Void)?

    init(onAddAlarm: ((WidgetSetupDestination) -> Void)? = nil) {
        self.onAddAlarm = onAddAlarm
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
                            }
                        ))
                    }
                }

                // No alarm banner (when alarm not configured)
                if goodnightPageState(hasAlarm: hasAlarm) == .noAlarm {
                    noAlarmBanner
                }

                // Explanatory "One tap does" section (always visible per 5b lesson)
                oneTapDoesSection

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
                // A group saved before QA-202 shows as its lamps, or as a line when they can't be told.
                selectedLights: lights.ticked(config),
                allLights: lights.ids,
                unlisted: lights.unlisted(config),
                unknownLines: lights.unknownLines(config),
                onSave: { kept in
                    config = lights.saving(kept, over: config)
                    GoodnightStore.save(config)
                    showKeepOnPicker = false
                },
                onCancel: { showKeepOnPicker = false }
            )
            // Opened before the lights were read: start again from the read list, with its ticks.
            .id(lights.isLoaded)
        }
        .task {
            // Load available lights for keep-on picker
            await loadAvailableLights()
        }
    }

    // MARK: - Helpers

    private func loadAvailableLights() async {
        guard let haConfig = HaConfigStore.load(), haConfig.hasAuth else {
            lights = GoodnightLights()
            return
        }
        do {
            let client = HaClient(haConfig)
            lights = try GoodnightLights(statesJson: await client.allStatesJson())
        } catch {
            lights = GoodnightLights()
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
        return "On · Home alarm's Home key"
    }

    // MARK: - No Alarm Banner

    private var noAlarmBanner: some View {
        HearthBanner(
            icon: "shield.checkered",
            title: "Needs an Alarm widget",
            detail: "Uses the Home key on an Alarm widget",
            actionTitle: "Add Alarm"
        ) {
            guard let onAddAlarm else { showHomeAssistant = true; return }
            onAddAlarm(goodnightAddAlarmDestination(haConnected: HaConfigStore.load()?.carReady == true))
        }
    }

    // MARK: - One Tap Does Section

    /// What the key does, as one light line (it is a fact, not a set of buttons).
    @ViewBuilder
    private var oneTapDoesSection: some View {
        VStack(alignment: .leading, spacing: HearthMetrics.labelSpacing) {
            HearthSectionLabel("One tap on the Home key does")
            HearthInlineFacts([
                .init("door.garage.closed", "Close garage"),
                .init("lightbulb.slash.fill", "Lights off"),
                .init("lock.fill", "Lock"),
                .init("shield.fill", "Arm Night")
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
        HearthFootnote("Works from the lock screen. A learned routine that does the same is shown as “Same as Goodnight key”.")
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
    /// The hours as saved: a change asks before a swipe drops it (A10).
    private let saved: (start: Int, end: Int)
    let onSave: (Int, Int) -> Void
    let onCancel: () -> Void
    @Environment(\.colorScheme) private var scheme

    init(startHour: Int, endHour: Int, onSave: @escaping (Int, Int) -> Void, onCancel: @escaping () -> Void) {
        _startHour = State(initialValue: startHour)
        _endHour = State(initialValue: endHour)
        saved = (startHour, endHour)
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
        .hearthDiscardGuard(hasChanges: startHour != saved.start || endHour != saved.end, onDiscard: onCancel)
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
    /// The mode as saved (A10).
    private let saved: GoodnightArmMode
    let onSave: (GoodnightArmMode) -> Void
    let onCancel: () -> Void

    init(armMode: GoodnightArmMode, onSave: @escaping (GoodnightArmMode) -> Void, onCancel: @escaping () -> Void) {
        _armMode = State(initialValue: armMode)
        saved = armMode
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
        .hearthDiscardGuard(hasChanges: armMode != saved, onDiscard: onCancel)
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
    /// The lights as saved; their order isn't a change (A10).
    private let saved: Set<String>
    let allLights: [String]
    /// Saved choices that aren't available now: listed last, ticked, so only a tap drops one.
    let unlisted: [GoodnightLights.Unlisted]
    /// A saved group whose lights Hearth can't tell, one line each.
    let unknownLines: [String]
    let onSave: ([String]) -> Void
    let onCancel: () -> Void

    init(selectedLights: [String], allLights: [String], unlisted: [GoodnightLights.Unlisted], unknownLines: [String],
         onSave: @escaping ([String]) -> Void, onCancel: @escaping () -> Void) {
        _selectedLights = State(initialValue: selectedLights)
        saved = Set(selectedLights)
        self.allLights = allLights
        self.unlisted = unlisted
        self.unknownLines = unknownLines
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        NavigationStack {
            HearthPage("Keep on at night") {
                if allLights.isEmpty && unlisted.isEmpty {
                    HearthGroup {
                        HearthTextRow("No lights found. Check that Home Assistant is connected.")
                    }
                } else {
                    if !unknownLines.isEmpty {
                        HearthGroup {
                            ForEach(unknownLines, id: \.self) { HearthTextRow($0) }
                        }
                    }
                    if !allLights.isEmpty {
                        HearthLazyGroup(allLights, id: \.self) { choice($0, name: GoodnightLights.name($0)) }
                    }
                    if !unlisted.isEmpty {
                        HearthGroup {
                            ForEach(unlisted) { choice($0.id, name: $0.name, subtitle: "Not available now") }
                        }
                    }
                }
            }
            .hearthCloseButton("Cancel", action: onCancel)
            .hearthSaveButton { onSave(selectedLights) }
        }
        .hearthDiscardGuard(hasChanges: Set(selectedLights) != saved, onDiscard: onCancel)
    }

    private func choice(_ id: String, name: String, subtitle: String? = nil) -> some View {
        Button {
            if selectedLights.contains(id) {
                selectedLights.removeAll { $0 == id }
            } else {
                selectedLights.append(id)
            }
        } label: {
            HearthChoiceRow(name, subtitle: subtitle, selected: selectedLights.contains(id))
        }
        .buttonStyle(.plain)
        .accessibilityValue(selectedLights.contains(id) ? "Selected" : "Not selected")
    }
}

// No-alarm previews removed: they cannot inject state to force hasAlarm=false
// (hasAlarm comes from HaConfigStore.load()?.isComplete at runtime)
