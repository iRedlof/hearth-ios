import os
import HearthKit

/// Chooses the only garage Home Assistant offers for someone who never chose one, so the Alarm
/// widget's garage row appears without a visit to the picker. It runs on a discovery a Settings
/// screen already made (no extra request), and saves through the screen's guarded edit.
@MainActor
enum GarageAutoSelect {
    private static let alarmWidgetKind = "com.rohit.hearth.alarm"
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "GarageAutoSelect")

    /// The saved config when the garage was selected. nil when nothing changed: a garage or None
    /// is already saved, Home Assistant offers none or several, the account changed since `config`
    /// was read, or the save failed (logged; the picker still works).
    static func run(discovery: SettingsDiscovery, config: HaConfig, scope: String?,
                    runtime: any SettingsRuntime) -> HaConfig? {
        let statesJSON = discovery.statesJSON
        let current = runtime.loadHa()
        guard let scope, settingsDiscoveryCurrent(config: config, scope: scope, current: current),
              let latest = current?.config,
              autoSelectingOnlyGarage(latest, statesJSON: statesJSON) != nil else { return nil }
        do {
            // Decided again on the stored config inside the edit, so a newer choice is never replaced.
            let saved = try runtime.saveHaEdit(expectedScope: scope, edit: .fields { stored in
                if let edited = autoSelectingOnlyGarage(stored, statesJSON: statesJSON) { stored = edited }
            })
            guard let saved else { return nil }
            runtime.refreshWidgets(kinds: [alarmWidgetKind])
            return saved
        } catch {
            logger.error("The only garage was not saved: \(friendlyError(error), privacy: .public)")
            return nil
        }
    }
}
