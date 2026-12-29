import Foundation
import os.log
import HearthKit

/// What the medium Lights widget's rooms keep in the App Group, for its intents and its timeline provider. The rules live in
/// HearthKit. The large widget's page stays in `LightsPageStore`.
enum LightsRecords {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "LightsRecords")
    private static let folder = "Library/Application Support/Lights"
    private static let movedKey = "lights.movedAt", sentKey = "lights.sentAt"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: HaConfigStore.appGroup) }

    static var place: LightsPlaceRecord? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: HaConfigStore.appGroup)
            .map { LightsPlaceRecord(lightsDirectory: $0.appendingPathComponent(folder)) }
    }

    // MARK: - Taps

    /// Saves where a tap that only moves around leads. When that fails the widget just stays where it is.
    static func move(_ text: String, now: Date) {
        guard let control = LightsControl(text: text) else {
            logger.error("Ignoring a Lights control this version can't read")
            return
        }
        do {
            try place?.moved(control, now: now)
            defaults?.set(now.timeIntervalSince1970, forKey: movedKey)
        } catch { logger.error("Couldn't store a Lights place: \(error.localizedDescription, privacy: .public)") }
    }

    /// Why a tap on a light's tile sends nothing, for the log; nil when it may, and then its view is held. When the place
    /// can't be read or stored the tap still does its work.
    static func refusal(_ id: String, turnOn: Bool, control text: String, now: Date) -> String? {
        if lightTapIsWaiting(LightsPendingStore.load(), id: id, turnOn: turnOn, now: now) { return "the same tap is still waiting" }
        guard let control = LightsControl(text: text) else {
            logger.error("A light tap without its place: this version can't read its control")
            return nil
        }
        do { return try place?.switched(id, control, now: now)?.rawValue } catch {
            logger.error("Couldn't store a Lights place: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// A command for a light is going out: readings from before it are old.
    static func sent(at now: Date) { defaults?.set(now.timeIntervalSince1970, forKey: sentKey) }

    // MARK: - Drawing

    /// Whether this reload follows a tap that only moved around, so the stored reading is enough. Only the first one after
    /// it; the next asks Home Assistant.
    static func takesStoredReading(askedAt: Date?, now: Date) -> Bool {
        guard let moved = date(movedKey) else { return false }
        defaults?.removeObject(forKey: movedKey)
        return lightsStoredReadingIsEnough(askedAt: askedAt, movedAt: moved, sentAt: date(sentKey), now: now)
    }

    private static func date(_ key: String) -> Date? {
        guard let defaults, defaults.object(forKey: key) != nil else { return nil }
        return Date(timeIntervalSince1970: defaults.double(forKey: key))
    }
}
