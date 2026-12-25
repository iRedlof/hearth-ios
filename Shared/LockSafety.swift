import Foundation
import os
import HearthKit

/// The one alert of a Lock that wasn't confirmed (`LockSafetyNotifier`), as an iOS notification.
enum LockSafety {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "LockSafety")

    static let notifier = LockSafetyNotifier(
        schedule: { await HouseNotify.replace(id: LockSafetyText.alertID, title: $0.title, body: $0.body, after: $1.timeIntervalSinceNow) },
        post: { HouseNotify.postImmediate(id: LockSafetyText.alertID, title: $0.title, body: $0.body, taken: $1) },
        cancelScheduled: { HouseNotify.cancel(ids: [LockSafetyText.alertID]) },
        remove: { HouseNotify.remove(id: LockSafetyText.alertID) },
        enabled: { HouseFeaturesStore.safetyEnabled },
        failed: { logger.error("lock check store failed: \($0.localizedDescription, privacy: .public)") })

    /// For a Goodnight that locks, before its first command.
    static func superseded() {
        guard let store = HaConfigStore.store, let scope = HaConfigStore.context()?.scope else { return }
        notifier.superseded(scope: scope, store: store)
    }
}
