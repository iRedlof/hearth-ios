import Foundation
import HearthKit
import WidgetKit
import os.log

/// The compact Thermostat widget's own settings, kept in the App Group so the app's Widget page and
/// the widget read the same value (ruling R5). The outside weather is not part of `HaConfig` and
/// never enters the Thermostat's ticket evidence: its reading rides on the entry payload only.
enum ThermostatCompactSettingsStore {
    private static let weatherKey = "thermostatCompactWeather"
    private static let widgetKind = "com.rohit.hearth.thermostat"
    /// The weather read's own deadline, so a slow weather entity never holds the Thermostat entry back.
    private static let weatherDeadline: Duration = .seconds(6)
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "ThermostatCompact")

    private static var defaults: UserDefaults { UserDefaults(suiteName: HaConfigStore.appGroup) ?? .standard }

    /// The saved outside-weather choice; Automatic until one is chosen.
    static func load() -> CompactWeatherChoice {
        guard let data = defaults.data(forKey: weatherKey) else { return .auto }
        do {
            return try JSONDecoder().decode(CompactWeatherChoice.self, from: data)
        } catch {
            logger.error("Outside weather choice unreadable, using Automatic: \(error.localizedDescription, privacy: .public)")
            return .auto
        }
    }

    /// Saves the choice, then redraws the Thermostat widget with it.
    static func save(_ choice: CompactWeatherChoice) throws {
        defaults.set(try JSONEncoder().encode(choice), forKey: weatherKey)
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
    }

    /// The outside weather for the saved choice, or nil. Never throws: a failure is logged and the
    /// Thermostat draws without it. One template render at most (Automatic), then one state read.
    static func fetchOutside(config: HaConfig? = HaConfigStore.load(),
                             choice: CompactWeatherChoice = load()) async -> CompactOutside? {
        guard let config, choice != .none else { return nil }
        let client = HaClient(config)
        return await withTaskGroup(of: CompactOutside??.self) { group in
            group.addTask {
                do {
                    return try await compactOutsideReading(choice,
                        template: { try await client.template($0) }, state: { try await client.stateJson($0) })
                } catch is CancellationError {
                    return .some(nil)
                } catch {
                    logger.error("Outside weather unread: \(String(describing: error), privacy: .public)")
                    return .some(nil)
                }
            }
            group.addTask {
                try? await Task.sleep(for: weatherDeadline) // Cancelled when the read finishes first.
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            guard let reading = first else {
                // A cancelled widget read is not a slow weather entity: nothing to report.
                if !Task.isCancelled { logger.error("Outside weather read passed its deadline; drawing without it") }
                return nil
            }
            return reading
        }
    }
}
