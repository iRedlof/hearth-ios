import Foundation
import os
import HearthKit

/// The one alert of an Arm that didn't arm (`ArmSafetyNotifier`), as an iOS notification.
enum ArmSafety {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "ArmSafety")

    static let notifier = ArmSafetyNotifier(
        schedule: { await HouseNotify.replace(id: ArmSafetyText.alertID, title: $0.title, body: $0.body, after: $1.timeIntervalSinceNow) },
        post: { HouseNotify.postImmediate(id: ArmSafetyText.alertID, title: $0.title, body: $0.body, taken: $1) },
        cancelScheduled: { HouseNotify.cancel(ids: [ArmSafetyText.alertID]) },
        remove: { HouseNotify.remove(id: ArmSafetyText.alertID) },
        enabled: { HouseFeaturesStore.safetyEnabled },
        failed: { logger.error("arm check store failed: \($0.localizedDescription, privacy: .public)") })

    /// For a Goodnight that arms, before its first command.
    static func superseded() {
        guard let store = HaConfigStore.store, let scope = HaConfigStore.context()?.scope else { return }
        notifier.superseded(scope: scope, store: store)
    }

    /// Safety alerts were switched off: what they have scheduled goes, for the alarm, the lock and the garage, and for a Disarm.
    static func switchedOff() {
        if let store = HaConfigStore.store, let scope = HaConfigStore.context()?.scope {
            notifier.switchedOff(scope: scope, store: store)
            LockSafety.notifier.switchedOff(scope: scope, store: store)
        }
        Task {
            await GoodnightShared.disarmSuperseded()
            await HouseNotify.cancelAll(where: goesWithSafetyAlerts)
        }
    }
}
