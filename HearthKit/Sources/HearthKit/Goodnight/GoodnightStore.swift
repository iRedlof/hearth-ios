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

    /// The app or the widget has just read the alarm: soon after Goodnight's start "armed" ends the page's note, but not what it says about a door.
    public static func alarmRead(_ reading: HaStateReading, entityID: String, defaults: UserDefaults? = nil) {
        change(defaults) { $0.afterAlarm(reading, entityID: entityID) }
    }

    /// The same for its doors: one that was read locked or shut goes from the note.
    public static func doorsRead(_ readings: [String: HaStateReading], defaults: UserDefaults? = nil) {
        change(defaults) { run in
            run.afterDoors { id in readings[id].flatMap { reading in alarmObservation(reading, entityID: id).map { (state: $0.state, at: reading.checkedAt) } } }
        }
    }

    /// The same from the home's answer with all its states, asked for at `askedAt`: also for a door the card never reads.
    public static func doorsRead(inAllStates json: String, askedAt: Date, defaults: UserDefaults? = nil) {
        guard lastRun(defaults: defaults)?.left != nil else { return }
        let states = Dictionary(parseEntities(json).map { ($0.id, $0.state) }, uniquingKeysWith: { first, _ in first })
        change(defaults) { run in run.afterDoors { id in states[id].flatMap { $0 }.map { (state: $0, at: askedAt) } } }
    }

    private static func change(_ defaults: UserDefaults?, _ next: (GoodnightLastRun) -> GoodnightLastRun?) {
        guard let run = lastRun(defaults: defaults) else { return }
        let changed = next(run)
        if changed != run { saveLastRun(changed, defaults: defaults) }
    }

    /// Written when a run begins, so it stands there also if iOS stops Hearth; nil: the run armed.
    public static func saveLastRun(_ run: GoodnightLastRun?, defaults: UserDefaults? = nil) {
        let store = defaults ?? defaultDefaults
        guard let run else { return store.removeObject(forKey: lastRunKey) }
        guard let data = try? JSONEncoder().encode(run) else { return }     // plain values always encode
        store.set(data, forKey: lastRunKey)
    }
}
