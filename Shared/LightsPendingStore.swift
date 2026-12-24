import Foundation
import os.log
import HearthKit

/// Light toggles tapped on the widget and not yet confirmed by Home Assistant, one App Group record
/// keyed by light id. `LightToggleIntent` sets and clears entries; the timeline provider drops the
/// ones `applyLightPending` no longer keeps live (`drop`). The pending rules live in HearthKit.
enum LightsPendingStore {
    static let key = "lightsPending"
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "LightsPending")
    private static var defaults: UserDefaults { UserDefaults(suiteName: HaConfigStore.appGroup) ?? .standard }

    /// Two lights' steps can run at once, and each write replaces the whole record: one at a time in this process.
    private static let writing = NSLock()

    static func load() -> [String: LightPending] {
        guard let data = defaults.data(forKey: key) else { return [:] }
        do { return try JSONDecoder().decode([String: LightPending].self, from: data) }
        catch {
            // An unreadable record means nothing is pending; it is never repaired or guessed.
            logger.error("Discarding unreadable pending lights record: \(error.localizedDescription, privacy: .public)")
            defaults.removeObject(forKey: key)
            return [:]
        }
    }

    /// Sets the entry for `id`, or clears it when `p` is nil.
    static func set(_ id: String, _ p: LightPending?) {
        writing.withLock {
            var all = load()
            all[id] = p
            replace(all)
        }
    }

    /// Drops `ids`, the entries a render found confirmed or expired: the record is read again first
    /// and the rule is `lightsPendingAfterDrop` (a tap recorded mid-render stays).
    static func drop(_ ids: Set<String>, evaluated: [String: LightPending]) {
        guard !ids.isEmpty else { return }
        writing.withLock {
            let current = load()
            let kept = lightsPendingAfterDrop(current: current, ids: ids, evaluated: evaluated)
            guard kept != current else { return }
            replace(kept)
        }
    }

    private static func replace(_ all: [String: LightPending]) {
        guard !all.isEmpty else { defaults.removeObject(forKey: key); return }
        do { defaults.set(try JSONEncoder().encode(all), forKey: key) }
        catch {
            logger.error("Couldn't store pending lights record: \(error.localizedDescription, privacy: .public)")
        }
    }
}
