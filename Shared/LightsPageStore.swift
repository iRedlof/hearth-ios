import Foundation
import WidgetKit
import os.log
import HearthKit

/// The Lights widget's current page and the order kept after a tap, one App Group record per widget kind and family,
/// written by `LightsPageIntent` and `LightToggleIntent` and read by the timeline provider. The rules live in HearthKit.
/// The widget is a `StaticConfiguration` with no instance id, so two Lights widgets of the same
/// family share one page (ruling R6).
enum LightsPageStore {
    static let widgetKind = "com.rohit.hearth.lights"
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "LightsPage")
    private static var defaults: UserDefaults { UserDefaults(suiteName: HaConfigStore.appGroup) ?? .standard }

    /// A tap and a drawing can write at once: one at a time in this process.
    private static let writing = NSLock()

    /// Holds the order a tapped light was drawn in; false when nothing may be sent (`lightsPageAfterTap`). A tile from
    /// before the update carries no drawing: it holds nothing and always sends.
    static func tapped(_ id: String, drawn text: String, now: Date) -> Bool {
        guard let drawn = LightsDrawn(encoded: text), let size = drawn.size else { return true }
        return writing.withLock {
            guard let page = lightsPageAfterTap(load(kind: widgetKind, size: size), id: id, drawn: drawn, now: now) else { return false }
            save(page, kind: widgetKind, size: size)
            return true
        }
    }

    static func turn(to page: Int, drawn: LightsDrawn, size: PanelSize, now: Date) {
        writing.withLock {
            save(lightsPageAfterTurn(load(kind: widgetKind, size: size), to: page, drawn: drawn, now: now), kind: widgetKind, size: size)
        }
    }

    /// What a drawing resolved from `stored`, unless a tap has written since.
    static func save(_ state: LightsPageState, ifStill stored: LightsPageState?, kind: String, size: PanelSize) {
        writing.withLock {
            guard state != stored, load(kind: kind, size: size) == stored else { return }
            save(state, kind: kind, size: size)
        }
    }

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

    private static func save(_ state: LightsPageState, kind: String, size: PanelSize) {
        let key = lightsPageKey(kind: kind, size: size)
        do { defaults.set(try JSONEncoder().encode(state), forKey: key) }
        catch {
            logger.error("Couldn't store Lights page record \(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    static func reloadWidget() { WidgetReloads.changed(kind: widgetKind) }
}
