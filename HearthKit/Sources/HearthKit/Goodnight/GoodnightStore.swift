import Foundation

/// App-Group store for Goodnight automation configuration.
public enum GoodnightStore {
    private static let appGroup = "group.com.rohit.hearth"
    private static let configKey = "goodnight.config"
    private static let lastRunKey = "goodnight.lastRun"

    private static var defaultDefaults: UserDefaults {
        UserDefaults(suiteName: appGroup) ?? .standard
    }

    /// Loads the Goodnight configuration.
    /// Returns `.default` if the key is absent or the stored JSON is corrupt.
    ///
    /// - Parameter defaults: Optional UserDefaults instance for testing. Defaults to app-group suite.
    public static func load(defaults: UserDefaults? = nil) -> GoodnightConfig {
        let store = defaults ?? defaultDefaults
        guard let data = store.data(forKey: configKey),
              let decoded = try? JSONDecoder().decode(GoodnightConfig.self, from: data) else {
            return .default
        }
        return decoded
    }

    /// Saves the Goodnight configuration.
    /// Silently fails if encoding fails (should never happen with Codable model).
    ///
    /// - Parameters:
    ///   - config: The configuration to save.
    ///   - defaults: Optional UserDefaults instance for testing. Defaults to app-group suite.
    public static func save(_ config: GoodnightConfig, defaults: UserDefaults? = nil) {
        let store = defaults ?? defaultDefaults
        guard let data = try? JSONEncoder().encode(config) else { return }
        store.set(data, forKey: configKey)
    }

    /// The last Goodnight that isn't known to have armed; nil: none.
    public static func lastRun(defaults: UserDefaults? = nil) -> GoodnightLastRun? {
        (defaults ?? defaultDefaults).data(forKey: lastRunKey).flatMap { try? JSONDecoder().decode(GoodnightLastRun.self, from: $0) }
    }

    /// The app or the widget has just read the alarm: soon after Goodnight's start "armed" ends the page's note.
    public static func alarmRead(_ reading: HaStateReading, entityID: String, defaults: UserDefaults? = nil) {
        guard let run = lastRun(defaults: defaults), run.isCleared(by: reading, entityID: entityID) else { return }
        saveLastRun(nil, defaults: defaults)
    }

    /// Written when a run begins, so it stands there also if iOS stops Hearth; nil: the run armed.
    public static func saveLastRun(_ run: GoodnightLastRun?, defaults: UserDefaults? = nil) {
        let store = defaults ?? defaultDefaults
        guard let run else { return store.removeObject(forKey: lastRunKey) }
        guard let data = try? JSONEncoder().encode(run) else { return }     // plain values always encode
        store.set(data, forKey: lastRunKey)
    }
}
