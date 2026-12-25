import Foundation
import os
import HearthKit

/// The one alert of a Lock that wasn't confirmed (`LockSafetyNotifier`), as an iOS notification.
enum LockSafety {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "LockSafety")

    static let notifier = LockSafetyNotifier(
        // Both ids by name: `test_cases.sh` reads them here, to know where a tap on each leads.
        schedule: { id, alert, due in
            if id == LockSafetyText.secondID {
                return await HouseNotify.replace(id: LockSafetyText.secondID, title: alert.title, body: alert.body, after: due.timeIntervalSinceNow)
            }
            return await HouseNotify.replace(id: LockSafetyText.alertID, title: alert.title, body: alert.body, after: due.timeIntervalSinceNow)
        },
        post: { HouseNotify.postImmediate(id: $0, title: $1.title, body: $1.body, taken: $2) },
        cancelScheduled: { HouseNotify.cancel(ids: [$0]) },
        remove: { HouseNotify.remove(id: $0) },
        enabled: { HouseFeaturesStore.safetyEnabled },
        failed: { logger.error("lock check store failed: \($0.localizedDescription, privacy: .public)") })

    /// For a Goodnight that locks, before its first command.
    static func superseded() {
        guard let store = HaConfigStore.store, let scope = HaConfigStore.context()?.scope else { return }
        notifier.superseded(scope: scope, store: store)
    }
}
