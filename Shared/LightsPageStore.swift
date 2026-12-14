import Foundation
import WidgetKit
import os.log
import HearthKit

/// The Lights widget's current page, one App Group record per widget kind and family, written by
/// `LightsPageIntent` and read by the timeline provider. Paging rules (reset, clamp) live in HearthKit.
/// The widget is a `StaticConfiguration` with no instance id, so two Lights widgets of the same
/// family share one page (ruling R6).
enum LightsPageStore {
    static let widgetKind = "com.rohit.hearth.lights"
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "LightsPage")
    private static var defaults: UserDefaults { UserDefaults(suiteName: HaConfigStore.appGroup) ?? .standard }

    static func load(kind: String, size: PanelSize) -> LightsPageState? {
        let key = lightsPageKey(kind: kind, size: size)
        guard let data = defaults.data(forKey: key) else { return nil }
        do { return try JSONDecoder().decode(LightsPageState.self, from: data) }
        catch {
            // An unreadable record means page 1; it is never repaired or guessed.
            logger.error("Discarding unreadable Lights page record \(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
            defaults.removeObject(forKey: key)
            return nil
        }
    }

    static func save(_ state: LightsPageState, kind: String, size: PanelSize) {
        let key = lightsPageKey(kind: kind, size: size)
        do { defaults.set(try JSONEncoder().encode(state), forKey: key) }
        catch {
            logger.error("Couldn't store Lights page record \(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    static func reloadWidget() { WidgetCenter.shared.reloadTimelines(ofKind: widgetKind) }
}
