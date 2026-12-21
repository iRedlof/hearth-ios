import SwiftUI
import HearthKit

/// The "Every day" section of the iOS Home dashboard: Goodnight key, Routines, Leave-by, Travel
/// days and Safety alerts, each "<On/Off> · <detail>". Until Home Assistant is set up the rows are
/// dimmed and say "Needs Home Assistant" (they all act on the house).
struct EveryDaySection: View {
    private let haReady: Bool
    private let notificationsAllowed: Bool
    private let onTap: (HomeRoute) -> Void

    private static let dimmed: Double = 0.45

    init(haReady: Bool = true, notificationsAllowed: Bool = true, onTap: @escaping (HomeRoute) -> Void) {
        self.haReady = haReady
        self.notificationsAllowed = notificationsAllowed
        self.onTap = onTap
    }

    var body: some View {
        HearthGroup("Every day") {
            row(.goodnight, icon: HearthGlyph.shieldMoon, hue: .purple, title: "Goodnight key",
                subtitle: goodnightSubtitle)
            row(.routines, icon: "sparkle", hue: .purple, title: "Routines", subtitle: routinesSubtitle)
            row(.leaveBy, icon: "figure.walk", hue: .blue, title: "Leave-by",
                subtitle: leaveByRowSubtitle(enabled: HouseFeaturesStore.leaveByEnabled && CalendarAccess.canRead,
                                             minutes: HouseFeaturesStore.leaveByMinutes))
            row(.travelDays, icon: "suitcase.rolling.fill", hue: .green, title: "Travel days",
                subtitle: travelDaysRowSubtitle(enabled: HouseFeaturesStore.travelEnabled && CalendarAccess.canRead))
            let safety = safetyAlertsRowSubtitle(enabled: HouseFeaturesStore.safetyEnabled,
                                                 notificationsAllowed: notificationsAllowed)
            row(.safetyAlerts, icon: HearthGlyph.shieldHouse, hue: .red, title: "Safety alerts",
                subtitle: safety.text, warn: safety.warn)
        }
    }

    private func row(_ route: HomeRoute, icon: String, hue: TileHue, title: String,
                     subtitle: String, warn: Bool = false) -> some View {
        Button {
            guard everyDayRowIsLive(haReady: haReady) else { return }
            onTap(route)
        } label: {
            HearthRow(
                icon: icon,
                hue: hue,
                title: title,
                subtitle: haReady ? subtitle : HomeRowText.needsHomeAssistant,
                subtitleWarn: haReady && warn
            ) {
                HearthChevron()
            }
            .opacity(haReady ? 1 : Self.dimmed)
        }
        .buttonStyle(.plain)
        // Inert until Home Assistant is set up (F-105 Q17): no tap, and VoiceOver says dimmed.
        .disabled(!everyDayRowIsLive(haReady: haReady))
    }

    private var goodnightSubtitle: String {
        let config = GoodnightStore.load()
        let today = Date()
        let calendar = Calendar.current
        let start = calendar.date(bySettingHour: config.startHour, minute: 0, second: 0, of: today) ?? today
        let end = calendar.date(bySettingHour: config.endHour, minute: 0, second: 0, of: today) ?? today
        return goodnightRowSubtitle(enabled: config.enabled, hours: HearthTimeFormatter.hourRange(from: start, to: end))
    }

    private var routinesSubtitle: String {
        let enabled = HouseFeaturesStore.routinesEnabled
        guard enabled else { return routinesRowSubtitle(enabled: false, learned: 0) }
        let history = ActionHistoryStore.load()
        let goodnightActionSet = GoodnightStore.load().actionSet()
        let routines = RoutinesSuggester.suggestedRoutines(from: history, now: Date(), goodnightActionSet: goodnightActionSet)
        return routinesRowSubtitle(enabled: true, learned: routines.count)
    }
}

// MARK: - Previews

#Preview("Every day — Light") {
    EveryDaySection(onTap: { _ in })
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HearthColor.page(.light))
        .preferredColorScheme(.light)
}

#Preview("Every day — Dark") {
    EveryDaySection(onTap: { _ in })
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HearthColor.page(.dark))
        .preferredColorScheme(.dark)
}
