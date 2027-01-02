import Foundation

/// App-Group store for Routines action history persistence.
/// Mirroring GoodnightStore pattern: injectable defaults for testing, absent/corrupt → safe default.
public enum ActionHistoryStore {
    private static let appGroup = "group.com.rohit.hearth"
    private static let historyKey = "routines.history"
    /// "Learn my routines"; absent is off.
    static let learningKey = "houseFeatures.routinesEnabled"

    private static var defaultDefaults: UserDefaults {
        UserDefaults(suiteName: appGroup) ?? .standard
    }

    /// Loads the action history from UserDefaults.
    /// Returns an empty array if the key is absent or the stored JSON is corrupt.
    ///
    /// - Parameter defaults: Optional UserDefaults instance for testing. Defaults to app-group suite.
    public static func load(defaults: UserDefaults? = nil) -> [ActionHistoryRecord] {
        let store = defaults ?? defaultDefaults
        guard let data = store.data(forKey: historyKey),
              let decoded = try? JSONDecoder().decode([ActionHistoryRecord].self, from: data) else {
            return []
        }
        return decoded
    }

    /// Saves the action history to UserDefaults.
    /// Silently fails if encoding fails (should never happen with Codable model).
    ///
    /// - Parameters:
    ///   - history: The action history to save.
    ///   - defaults: Optional UserDefaults instance for testing. Defaults to app-group suite.
    public static func save(_ history: [ActionHistoryRecord], defaults: UserDefaults? = nil) {
        let store = defaults ?? defaultDefaults
        guard let data = try? JSONEncoder().encode(history) else { return }
        store.set(data, forKey: historyKey)
    }

    // MARK: - "Learn my routines"

    /// Whether learning is on, read from the settings at every call: another process may have changed it.
    public static func isLearning(defaults: UserDefaults? = nil) -> Bool {
        (defaults ?? defaultDefaults).bool(forKey: learningKey)
    }

    /// Turns learning on or off. Off is stored first and then forgets the history, so an entry that comes
    /// after the clearing already sees it off. Turned on from off, learning starts from empty.
    public static func setLearning(_ on: Bool, defaults: UserDefaults? = nil) {
        let store = defaults ?? defaultDefaults
        if on, !isLearning(defaults: store) { forget(store) }
        store.set(on, forKey: learningKey)
        if !on { forget(store) }
    }

    /// At every opening of Hearth: with learning off, no history stays stored. True when there was one to clear.
    @discardableResult
    public static func forgetIfNotLearning(defaults: UserDefaults? = nil) -> Bool {
        let store = defaults ?? defaultDefaults
        guard !isLearning(defaults: store), store.object(forKey: historyKey) != nil else { return false }
        forget(store)
        return true
    }

    private static func forget(_ store: UserDefaults) {
        store.removeObject(forKey: historyKey)
    }

    // MARK: - Recording

    /// Records a new action execution: loads current history, appends the entry, prunes old entries, and saves.
    /// Only while learning is on (QA-343); off, nothing is written.
    /// This is the runtime hook path: one-call recording that maintains the 28-day retention window.
    ///
    /// - Parameters:
    ///   - entry: The action history record to append.
    ///   - now: The current time for pruning (injected for testability).
    ///   - defaults: Optional UserDefaults instance for testing. Defaults to app-group suite.
    public static func record(_ entry: ActionHistoryRecord, now: Date, defaults: UserDefaults? = nil) {
        record(entry, now: now, defaults: defaults, beforeSave: {})
    }

    /// `beforeSave` lets a test turn learning off between the read and the write.
    static func record(_ entry: ActionHistoryRecord, now: Date, defaults: UserDefaults?, beforeSave: () -> Void) {
        guard isLearning(defaults: defaults) else { return }
        // Capture values before async boundary (Sendable compliance)
        let currentHistory = load(defaults: defaults)
        let updatedHistory = RoutinesSuggester.record(history: currentHistory, newEntry: entry)
        let prunedHistory = RoutinesSuggester.pruneHistory(updatedHistory, now: now)
        beforeSave()
        save(prunedHistory, defaults: defaults)
        // The app and the widgets share no lock here: turned off meanwhile, what was just written goes again.
        // A process that still sees the old switch can leave it; the next opening of Hearth clears it.
        forgetIfNotLearning(defaults: defaults)
    }
}
