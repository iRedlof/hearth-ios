import Foundation
import HearthKit

/// `RefreshTurns` kept in the App Group, where the widget extension and the app both read it.
enum RefreshTurnsStore {
    private static let appGroup = "group.com.rohit.hearth"
    private static var defaults: UserDefaults { UserDefaults(suiteName: appGroup) ?? .standard }

    static func turns(kind: String) -> Int {
        RefreshTurns.turns(kind: kind) { defaults.integer(forKey: $0) }
    }

    static func bump(kind: String) {
        RefreshTurns.bump(kind: kind, read: { defaults.integer(forKey: $0) },
                          write: { defaults.set($1, forKey: $0) })
    }
}
