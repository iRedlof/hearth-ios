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
        var all = load()
        all[id] = p
        replace(all)
    }

    /// Drops `ids`, the entries a render found confirmed or expired. The record is read again first,
    /// and an entry that is no longer the one the render saw in `evaluated` stays: a tap recorded
    /// while the widget was drawing is never lost.
    static func drop(_ ids: Set<String>, evaluated: [String: LightPending]) {
        guard !ids.isEmpty else { return }
        let current = load()
        let kept = current.filter { id, entry in !(ids.contains(id) && evaluated[id] == entry) }
        guard kept != current else { return }
        replace(kept)
    }

    static func replace(_ all: [String: LightPending]) {
        guard !all.isEmpty else { defaults.removeObject(forKey: key); return }
        do { defaults.set(try JSONEncoder().encode(all), forKey: key) }
        catch {
            logger.error("Couldn't store pending lights record: \(error.localizedDescription, privacy: .public)")
        }
    }
}
