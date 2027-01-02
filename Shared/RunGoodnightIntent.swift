import AppIntents
import WidgetKit
import HearthKit

/// Runs Goodnight automation from the lock screen, gated by the time window.
/// If Goodnight is disabled or the current time is outside the window, nothing happens.
struct RunGoodnightIntent: AppIntent {
    static var title: LocalizedStringResource { "Run Goodnight" }
    static var openAppWhenRun: Bool { false }

    func perform() async throws -> some IntentResult {
        // Load Goodnight configuration
        let config = GoodnightStore.load()

        // If Goodnight is disabled, do nothing
        guard config.enabled else {
            return .result(dialog: "Goodnight is disabled.")
        }

        // Load Home Assistant configuration
        guard let haConfig = HaConfigStore.load() else {
            return .result(dialog: "Home Assistant is not configured.")
        }

        // Check if Goodnight is currently active
        let now = Date()
        var calendar = Calendar.current
        calendar.timeZone = .current

        guard goodnightActive(now: now, startHour: config.startHour, endHour: config.endHour, calendar: calendar) else {
            // Format the time window for the dialog
            let startTime = formatHour(config.startHour)
            let endTime = formatHour(config.endHour)
            return .result(dialog: "Goodnight runs only from \(startTime) to \(endTime).")
        }

        // Execute Goodnight automation
        let notices = HaConfigStore.store.map { (keeper: ArmNotices.keeper, store: $0) }      // also with Safety alerts off
        GoodnightStore.saveLastRun(haConfig.entityId.hasPrefix("alarm_control_panel.") ? GoodnightLastRun(startedAt: now) : nil)
        let result = await GoodnightRuntime.run(config: config, haConfig: haConfig, now: now, notices: notices,
                                               store: HaConfigStore.store, commandsDone: {
            // The garages are read again now; the cards needn't wait for that.
            WidgetReloads.all(.intent)
            await MainActor.run { RefreshSignal.shared.alarmChanged() }
        })

        GoodnightStore.saveLastRun(result.lastRun(startedAt: now, home: haConfig))

        // Reload widgets to reflect the new state
        WidgetReloads.all(.intent)
        await MainActor.run { RefreshSignal.shared.alarmChanged() }

        return .result(dialog: "\(result.closing)")
    }

    /// Formats an hour (0–23) as a short, locale-aware time (e.g., "9:00 PM").
    private func formatHour(_ hour: Int) -> String {
        let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) ?? Date()
        return HearthTimeFormatter.shortTime(date)
    }
}
