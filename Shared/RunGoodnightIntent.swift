import AppIntents
import WidgetKit
import HearthKit

/// Runs Goodnight automation from the lock screen, gated by the time window.
/// If Goodnight is disabled or the current time is outside the window, nothing happens.
struct RunGoodnightIntent: AppIntent {
    static var title: LocalizedStringResource { "Run Goodnight" }
    static var openAppWhenRun: Bool { false }

    func perform() async throws -> some IntentResult {
        // First of all: the run's limits count from here (F-61b).
        let clock = GoodnightClock()
        return try await WidgetChange.perform(kind: nil) { try await change(clock) }
    }

    private func change(_ clock: GoodnightClock) async throws -> some IntentResult {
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
        var calendar = Calendar.current
        calendar.timeZone = .current

        guard goodnightActive(now: clock.startedAt, startHour: config.startHour, endHour: config.endHour, calendar: calendar) else {
            // Format the time window for the dialog
            let startTime = formatHour(config.startHour)
            let endTime = formatHour(config.endHour)
            return .result(dialog: "Goodnight runs only from \(startTime) to \(endTime).")
        }

        // Its one notification is scheduled before anything is sent, so a run iOS ends is still told.
        // The run waits for iOS to take its notices for this long in all (QA-407).
        let waits = NoticeWaits()
        let answer = await GoodnightShared.alert.covering(clock, home: haConfig.baseUrl, store: GoodnightShared.store,
                                                           steps: GoodnightRuntime.steps(config: config, haConfig: haConfig), waits: waits) { ours, open in
            await GoodnightRuntime.run(config: config, haConfig: haConfig, clock: clock, latest: { GoodnightStore.load() }, ours: ours,
                                       commanded: { try GoodnightShared.commanded($0, since: $1) },
                                       arms: HaConfigStore.store, open: open,
                                       watch: GoodnightShared.garageAlert.watch(home: haConfig.baseUrl, store: GoodnightShared.store, waits: waits),
                                       willArm: { ArmSafety.superseded(); await GoodnightShared.disarmSuperseded(waits) },
                                       willLock: { LockSafety.superseded() })
        }

        // Reload widgets to reflect the new state
        WidgetReloads.all(.intent)

        return .result(dialog: "\(answer)")
    }

    /// Formats an hour (0–23) as a short, locale-aware time (e.g., "9:00 PM").
    private func formatHour(_ hour: Int) -> String {
        let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) ?? Date()
        return HearthTimeFormatter.shortTime(date)
    }
}
