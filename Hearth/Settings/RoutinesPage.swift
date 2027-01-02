import SwiftUI
import HearthKit

/// Routines settings page matching the approved v2 Android mock.
/// Enables learning, shows learned routines, and handles off-confirm dialog.
@MainActor
struct RoutinesPage: View {
    @State private var enabled: Bool
    @State private var routines: [RoutineEntry] = []
    @State private var showOffConfirm: Bool = false
    @Environment(\.colorScheme) private var scheme

    init() {
        _enabled = State(initialValue: HouseFeaturesStore.routinesEnabled)
    }

    var body: some View {
        HearthPage("Routines") {
            // Toggle row
            HearthGroup {
                HearthRow(
                    icon: "sparkle",
                    hue: .purple,
                    title: "Learn my routines",
                    subtitle: "Shows here what you often do at about the same time"
                ) {
                    HearthSwitch(isOn: Binding(
                        get: { enabled },
                        set: { newValue in
                            if !newValue && !routines.isEmpty {
                                // Show off-confirm dialog
                                showOffConfirm = true
                            } else {
                                enabled = newValue
                                HouseFeaturesStore.routinesEnabled = newValue
                                loadRoutines()   // turned on, it starts from empty
                            }
                        }
                    ))
                }
            }

            // Disclaimer (always visible per 5b lesson)
            HearthFootnote("Never runs on its own. Stays on this phone.")

            // Learned section or learning state
            if enabled {
                if routines.isEmpty {
                    learningStateCard
                } else {
                    learnedSection
                }
            }
        }
        .alert(
            "Forget \(routines.count) routine\(routines.count == 1 ? "" : "s")?",
            isPresented: $showOffConfirm
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Turn off", role: .destructive) {
                enabled = false
                HouseFeaturesStore.routinesEnabled = false
                routines = []
            }
        } message: {
            Text("Turning off learning forgets what Hearth learned. You can turn it on again later.")
        }
        .onAppear {
            loadRoutines()
        }
    }

    // MARK: - Subviews

    private var learningStateCard: some View {
        HearthGroup {
            VStack(spacing: 16) {
                IconTile(systemName: "sparkle", hue: .purple)
                    .padding(.top, 8)

                Text("Learning...")
                    .font(HearthFont.cardHeading.font)
                    .foregroundStyle(HearthColor.ink(scheme))

                Text("A routine appears here once you've used the alarm, the front door lock or Goodnight at about the same time on 4 of the last 7 days.")
                    .font(HearthFont.subtitle.font)
                    .foregroundStyle(HearthColor.sub(scheme))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, HearthMetrics.groupInset)
                    .padding(.bottom, 8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        }
    }

    private var learnedSection: some View {
        VStack(alignment: .leading, spacing: HearthMetrics.labelSpacing) {
            HearthSectionLabel("Learned")

            ForEach(routines) { routine in
                routineCard(routine)
            }
        }
    }

    private func routineCard(_ routine: RoutineEntry) -> some View {
        HearthGroup {
            VStack(alignment: .leading, spacing: HearthMetrics.groupInset * 0.75) {
                // Header: the time in bold, its pattern right under it, and the X button.
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(formatTime(routine.medianTime))
                            .font(HearthFont.cardHeading.font.weight(.bold))
                            .foregroundStyle(HearthColor.ink(scheme))
                        Text(RoutinesViewLogic.dayPatternSubtitle(pattern: routine.dayPattern, occurrenceCount: routine.occurrences.count))
                            .font(HearthFont.subtitle.font)
                            .foregroundStyle(HearthColor.sub(scheme))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer()

                    Button {
                        removeRoutine(routine)
                    } label: {
                        Image(systemName: "xmark")
                            .font(HearthFont.iconSmall.font)
                            .foregroundStyle(HearthColor.sub(scheme))
                            .frame(width: 28, height: 28)
                    }
                }

                // Day pills
                dayPillsRow(routine.dayPattern)

                // Action pills
                actionPillsRow(routine.entityIDs)

                // Same as Goodnight key row (if applicable)
                if routine.matchesGoodnightKey {
                    HStack(spacing: 8) {
                        Image(systemName: "moon.stars")
                            .font(HearthFont.iconSmall.font)
                            .foregroundStyle(HearthColor.sub(scheme))
                        Text("Same as Goodnight key")
                            .font(HearthFont.subtitle.font)
                            .foregroundStyle(HearthColor.sub(scheme))
                    }
                }
            }
            .padding(HearthMetrics.groupInset)
        }
    }

    /// The week from the locale's first weekday; active days filled in the Routines purple.
    private func dayPillsRow(_ pattern: RoutineEntry.DayPattern) -> some View {
        let activeIndices = RoutinesViewLogic.activeDayIndices(for: pattern)
        let first = Calendar.current.firstWeekday - 1   // 0 = Sunday, as the indices
        return HStack(spacing: 8) {
            ForEach(0..<7, id: \.self) { offset in
                let dayIndex = (first + offset) % 7
                dayPill(dayIndex: dayIndex, isActive: activeIndices.contains(dayIndex))
            }
        }
    }

    private func dayPill(dayIndex: Int, isActive: Bool) -> some View {
        let initial = ["S", "M", "T", "W", "T", "F", "S"][dayIndex]
        return Text(initial)
            .font(HearthFont.pill.font.weight(.medium))
            .foregroundStyle(isActive ? TileHue.purple.ink(scheme) : HearthColor.mute(scheme))
            .frame(width: HearthMetrics.buttonHSmall, height: HearthMetrics.buttonHSmall)
            .background(isActive ? TileHue.purple.fill(scheme) : Color.clear)
            .clipShape(Circle())
    }

    private func actionPillsRow(_ entityIDs: [String]) -> some View {
        // Each chip on one line; chips that do not fit start the next row.
        return HearthFlowLayout(spacing: 8) {
            ForEach(Array(entityIDs.enumerated()), id: \.offset) { _, entityID in
                actionPill(entityID)
            }
        }
    }

    private func actionPill(_ entityID: String) -> some View {
        HStack(spacing: 6) {
            iconForAction(entityID)
            Text(RoutineStepText.name(entityID))
                .font(HearthFont.pill.font.weight(.medium))
                .lineLimit(1)
                .fixedSize()
        }
        .foregroundStyle(HearthColor.ink(scheme))
        .padding(.horizontal, HearthMetrics.groupInset * 0.75)
        .padding(.vertical, 6)
        .background(HearthColor.tint(scheme))
        .clipShape(Capsule())
    }

    private func iconForAction(_ entityID: String) -> some View {
        Image(systemName: RoutineStepText.symbol(entityID))
            .font(HearthFont.iconSmall.font)
    }

    // MARK: - Helpers

    private func loadRoutines() {
        let history = ActionHistoryStore.load()
        let goodnightActionSet = GoodnightStore.load().actionSet()
        routines = RoutinesSuggester.suggestedRoutines(from: history, now: Date(), goodnightActionSet: goodnightActionSet)
    }

    private func removeRoutine(_ routine: RoutineEntry) {
        // Remove all occurrences of this routine's entity set from history
        var history = ActionHistoryStore.load()
        let targetSignature = routine.entityIDs.sorted().joined(separator: "|")
        history.removeAll { record in
            let recordSignature = record.entityIDs.sorted().joined(separator: "|")
            return recordSignature == targetSignature
        }
        ActionHistoryStore.save(history)
        loadRoutines()
    }

    private func formatTime(_ date: Date) -> String {
        HearthTimeFormatter.shortTime(date)
    }
}

// MARK: - Previews

#Preview("Routines — Enabled with Routines") {
    NavigationStack {
        RoutinesPagePreview(state: .enabledWithRoutines)
            .navigationBarTitleDisplayMode(.inline)
    }
    .preferredColorScheme(.light)
}

#Preview("Routines — Learning") {
    NavigationStack {
        RoutinesPagePreview(state: .learning)
            .navigationBarTitleDisplayMode(.inline)
    }
    .preferredColorScheme(.light)
}

#Preview("Routines — Disabled") {
    NavigationStack {
        RoutinesPagePreview(state: .disabled)
            .navigationBarTitleDisplayMode(.inline)
    }
    .preferredColorScheme(.light)
}

#Preview("Routines — Dark Mode") {
    NavigationStack {
        RoutinesPagePreview(state: .enabledWithRoutines)
            .navigationBarTitleDisplayMode(.inline)
    }
    .preferredColorScheme(.dark)
}

// Preview wrapper with controlled state
private struct RoutinesPagePreview: View {
    enum PreviewState {
        case disabled
        case learning
        case enabledWithRoutines
    }

    let state: PreviewState
    @State private var enabled: Bool
    @State private var routines: [RoutineEntry]
    @Environment(\.colorScheme) private var scheme

    init(state: PreviewState) {
        self.state = state
        switch state {
        case .disabled:
            _enabled = SwiftUI.State(initialValue: false)
            _routines = SwiftUI.State(initialValue: [])
        case .learning:
            _enabled = SwiftUI.State(initialValue: true)
            _routines = SwiftUI.State(initialValue: [])
        case .enabledWithRoutines:
            _enabled = SwiftUI.State(initialValue: true)
            let now = Date()
            _routines = SwiftUI.State(initialValue: [
                RoutineEntry(
                    id: "routine1",
                    medianTime: Calendar.current.date(bySettingHour: 22, minute: 30, second: 0, of: now) ?? now,
                    entityIDs: ["light.kitchen", "light.den", "cover.garage_1", "alarm_control_panel.panel"],
                    occurrences: Array(repeating: now, count: 6),
                    dayPattern: .weeknights,
                    matchesGoodnightKey: true
                ),
                RoutineEntry(
                    id: "routine2",
                    medianTime: Calendar.current.date(bySettingHour: 7, minute: 45, second: 0, of: now) ?? now,
                    entityIDs: ["light.porch", "lock.back_door"],
                    occurrences: Array(repeating: now, count: 11),
                    dayPattern: .everyDay,
                    matchesGoodnightKey: false
                )
            ])
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                HearthGroup {
                    HearthRow(
                        icon: "arrow.triangle.2.circlepath",
                        hue: .purple,
                        title: "Learn my routines",
                        subtitle: "Shows here what you often do at about the same time"
                    ) {
                        HearthSwitch(isOn: $enabled)
                    }
                }
                .padding(.top, 20)

                Text("Never runs on its own. Stays on this phone.")
                    .font(HearthFont.subtitle.font)
                    .foregroundStyle(HearthColor.sub(scheme))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, HearthMetrics.groupInset + 12)

                if enabled {
                    if routines.isEmpty {
                        HearthGroup {
                            VStack(spacing: 16) {
                                IconTile(systemName: "arrow.triangle.2.circlepath", hue: .purple)
                                    .padding(.top, 8)

                                Text("Learning...")
                                    .font(HearthFont.cardHeading.font)
                                    .foregroundStyle(HearthColor.ink(scheme))

                                Text("A routine appears here once you've used the alarm, the front door lock or Goodnight at about the same time on 4 of the last 7 days.")
                                    .font(HearthFont.subtitle.font)
                                    .foregroundStyle(HearthColor.sub(scheme))
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 16)
                                    .padding(.bottom, 8)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("LEARNED")
                                .font(HearthFont.groupLabel.font)
                                .foregroundStyle(HearthColor.sub(scheme))
                                .padding(.horizontal, HearthMetrics.groupInset + 12)

                            ForEach(routines) { routine in
                                routineCardPreview(routine)
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 20)
        }
        .background(HearthColor.page(scheme))
        .navigationTitle("Routines")
    }

    private func formatTime(_ date: Date) -> String {
        HearthTimeFormatter.shortTime(date)
    }

    /// Preview-compatible routine card rendering (N4 fix: reuses real card structure).
    private func routineCardPreview(_ routine: RoutineEntry) -> some View {
        HearthGroup {
            VStack(alignment: .leading, spacing: HearthMetrics.groupInset * 0.75) {
                // Header: big time + X button
                HStack {
                    Text(formatTime(routine.medianTime))
                        .font(HearthFont.iconHero.font)
                        .foregroundStyle(HearthColor.ink(scheme))
                    Spacer()
                    Image(systemName: "xmark")
                        .font(HearthFont.iconSmall.font)
                        .foregroundStyle(HearthColor.sub(scheme))
                }

                Text(RoutinesViewLogic.dayPatternSubtitle(pattern: routine.dayPattern, occurrenceCount: routine.occurrences.count))
                    .font(HearthFont.subtitle.font)
                    .foregroundStyle(HearthColor.sub(scheme))

                // Day pills
                dayPillsRowPreview(routine.dayPattern)

                // Action pills
                actionPillsRowPreview(routine.entityIDs)

                // Same as Goodnight key row
                if routine.matchesGoodnightKey {
                    HStack(spacing: 8) {
                        Image(systemName: "moon.stars")
                            .font(HearthFont.iconSmall.font)
                            .foregroundStyle(HearthColor.sub(scheme))
                        Text("Same as Goodnight key")
                            .font(HearthFont.subtitle.font)
                            .foregroundStyle(HearthColor.sub(scheme))
                    }
                }
            }
            .padding(HearthMetrics.groupInset)
        }
    }

    private func dayPillsRowPreview(_ pattern: RoutineEntry.DayPattern) -> some View {
        let activeIndices = RoutinesViewLogic.activeDayIndices(for: pattern)
        return HStack(spacing: 8) {
            ForEach(0..<7, id: \.self) { dayIndex in
                dayPillPreview(dayIndex: dayIndex, isActive: activeIndices.contains(dayIndex))
            }
        }
    }

    private func dayPillPreview(dayIndex: Int, isActive: Bool) -> some View {
        let initial = ["S", "M", "T", "W", "T", "F", "S"][dayIndex]
        return Text(initial)
            .font(HearthFont.pill.font)
            .foregroundStyle(isActive ? HearthColor.ink(scheme) : HearthColor.sub(scheme))
            .frame(width: HearthMetrics.buttonHSmall, height: HearthMetrics.buttonHSmall)
            .background(isActive ? HearthColor.tint(scheme) : Color.clear)
            .clipShape(Circle())
    }

    private func actionPillsRowPreview(_ entityIDs: [String]) -> some View {
        HStack(spacing: 8) {
            ForEach(Array(entityIDs.enumerated()), id: \.offset) { _, entityID in
                actionPillPreview(entityID)
            }
        }
    }

    private func actionPillPreview(_ entityID: String) -> some View {
        HStack(spacing: 6) {
            iconForActionPreview(entityID)
            Text(RoutineStepText.name(entityID))
                .font(HearthFont.pill.font)
        }
        .foregroundStyle(HearthColor.ink(scheme))
        .padding(.horizontal, HearthMetrics.groupInset * 0.75)
        .padding(.vertical, 6)
        .background(HearthColor.tint(scheme))
        .clipShape(Capsule())
    }

    private func iconForActionPreview(_ entityID: String) -> some View {
        Image(systemName: RoutineStepText.symbol(entityID))
            .font(HearthFont.iconSmall.font)
    }
}
