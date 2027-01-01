import Foundation
import HearthKit
import os

/// iOS's side of an Arm's notice (`ArmNotice`). They carry no buttons: a tap only opens Hearth.
enum ArmNotices {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "ArmNotice")

    static let keeper = ArmNoticeKeeper(
        enabled: { HouseFeaturesStore.safetyEnabled },
        add: { try await HouseNotify.add(id: $0, title: $1, body: $2, after: $3, timeSensitive: ArmNoticeText.isTimeSensitive($0)) },
        remove: { HouseNotify.remove(id: $0, shown: $1) },
        failed: { logger.error("arm notice: \($0.localizedDescription, privacy: .public)") })

    /// Another home or alarm, or signed out. A replaced record names no notices, so then all of Arm's go.
    static func homeChanged(replaced: Bool) {
        if let store = HaConfigStore.store { keeper.clean(store) }
        if replaced { Task { await HouseNotify.cancelAll(prefix: ArmNoticeText.idPrefix) } }
    }

    static func switchedOff() {
        if let store = HaConfigStore.store { keeper.switchedOff(store) }
    }
}
