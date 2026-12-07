import Foundation
import HearthKit

/// App-Group store for plug-aware Auto ("Car's plug holds snooze"), Android's `chargepoint_plug`
/// `plug_aware`: absent means never touched, which is on once a Car is set up.
public enum CpPlugStore {
    private static let appGroup = "group.com.rohit.hearth"
    private static let enabledKey = "cp.plugAware"

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroup) ?? .standard
    }

    /// The switch as set; nil: never touched.
    public static var stored: Bool? {
        get { defaults.object(forKey: enabledKey) as? Bool }
        set {
            if let newValue { defaults.set(newValue, forKey: enabledKey) } else { defaults.removeObject(forKey: enabledKey) }
        }
    }

    /// Home Assistant is connected, so the Car widget's own reading (cable, zone) can be read.
    public static func carSetUp(_ config: HaConfig?) -> Bool { config?.carReady == true }

    public static func enabled(_ config: HaConfig?) -> Bool {
        cpPlugAwareEnabled(stored: stored, carSetUp: carSetUp(config))
    }

    /// The car read for a hold: the Car widget's template, read now (never waking the car).
    /// Any failure reads as "not at the charger", so Auto snoozes as before.
    public static func carAtCharger(_ config: HaConfig?) -> (@Sendable () async -> Bool)? {
        guard enabled(config), let config else { return nil }
        return {
            let result = await fetchCarReadings(config)
            guard result.error == nil else { return false }
            return cpCarAtWork(result.currentCar, now: Date())
        }
    }
}
