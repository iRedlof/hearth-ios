import Foundation

/// What Hearth last heard from Home Assistant, kept in the App Group so the app and the widgets
/// agree: when a request last succeeded ("updated 2 min ago"), the home's own name (`location_name`,
/// "Our Home"), and since when the widgets have been paused waiting for a sign-in.
public enum HaContactStore {
    private static let appGroup = "group.com.rohit.hearth"
    private static let lastContactKey = "haContact.lastContact"
    private static let homeNameKey = "haContact.homeName"
    private static let pausedSinceKey = "haContact.pausedSince"

    private static var shared: UserDefaults { UserDefaults(suiteName: appGroup) ?? .standard }

    public static func lastContact(defaults: UserDefaults? = nil) -> Date? {
        (defaults ?? shared).object(forKey: lastContactKey) as? Date
    }

    public static func recordContact(_ date: Date, defaults: UserDefaults? = nil) {
        (defaults ?? shared).set(date, forKey: lastContactKey)
    }

    public static func homeName(defaults: UserDefaults? = nil) -> String? {
        let name = (defaults ?? shared).string(forKey: homeNameKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return name?.isEmpty == false ? name : nil
    }

    public static func saveHomeName(_ name: String?, defaults: UserDefaults? = nil) {
        let store = defaults ?? shared
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty { store.removeObject(forKey: homeNameKey) } else { store.set(trimmed, forKey: homeNameKey) }
    }

    public static func pausedSince(defaults: UserDefaults? = nil) -> Date? {
        (defaults ?? shared).object(forKey: pausedSinceKey) as? Date
    }

    /// Keeps "paused since" in step with the status: set the first time sign-in is seen to be
    /// needed, cleared once signed in again. Returns the time to show.
    @discardableResult
    public static func syncPaused(_ status: HaConnectionStatus, now: Date, defaults: UserDefaults? = nil) -> Date? {
        let store = defaults ?? shared
        let current = store.object(forKey: pausedSinceKey) as? Date
        switch status {
        case .needsSignIn:
            if let current { return current }
            store.set(now, forKey: pausedSinceKey)
            return now
        case .connected, .notSetUp:
            if current != nil { store.removeObject(forKey: pausedSinceKey) }
            return nil
        }
    }

    /// Forgets the home (sign-out).
    public static func clear(defaults: UserDefaults? = nil) {
        let store = defaults ?? shared
        [lastContactKey, homeNameKey, pausedSinceKey].forEach(store.removeObject(forKey:))
    }
}

/// `location_name` from a `GET /api/config` body ("Our Home"); nil when absent or garbage.
public func haLocationName(configJson: String) -> String? {
    guard let data = configJson.data(using: .utf8),
          let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let name = (object["location_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
          !name.isEmpty else { return nil }
    return name
}
