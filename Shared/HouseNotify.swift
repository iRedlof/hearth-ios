import Foundation
import UserNotifications
import HearthKit
import os.log

/// Notifications for house events (leave-by checks and travel trips).
///
/// Uses calendar triggers to schedule at a specific date/time. Reuses the stable ids from
/// `plannedNotifications` so rescheduling replaces rather than duplicates.
enum HouseNotify {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "HouseNotify")
    /// Check the current notification authorization status
    static func authorizationStatus() async -> UNAuthorizationStatus {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return settings.authorizationStatus
    }

    /// Request notification permission from the user
    ///
    /// - Returns: true if granted, false if denied
    static func requestPermission() async -> Bool {
        do {
            return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        } catch {
            return false
        }
    }

    /// Schedule the given planned notifications using calendar triggers
    ///
    /// Each notification is scheduled at its `fireAt` date. If a notification with the same id
    /// already exists, it will be replaced (UNUserNotificationCenter automatically replaces
    /// requests with matching identifiers).
    ///
    /// - Parameter planned: Notifications to schedule
    static func schedule(_ planned: [PlannedNotification]) {
        let center = UNUserNotificationCenter.current()

        for notification in planned {
            let content = UNMutableNotificationContent()
            content.title = notification.title
            content.body = notification.body
            content.sound = .default

            // Create a calendar trigger for the fireAt date
            let components = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute, .second],
                from: notification.fireAt
            )
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)

            let request = UNNotificationRequest(
                identifier: notification.id,
                content: content,
                trigger: trigger
            )

            center.add(request) { error in
                if let error = error {
                    logger.error("Failed to schedule notification \(notification.id, privacy: .public): \(error)")
                }
            }
        }
    }

    /// Schedule one notification `seconds` from now with a time-interval trigger: it needs no
    /// process of Hearth's alive when it fires (the garage Close's bound, #222 review I4).
    static func schedule(id: String, title: String, body: String, after seconds: TimeInterval) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, seconds), repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger)) { error in
            if let error { logger.error("Failed to schedule notification \(id, privacy: .public): \(error)") }
        }
    }

    /// Shows `body` `seconds` from now (nil: at once), in place of any notification with this id.
    /// Returns once the system has it, so it comes even if this process ends right after. With notifications denied it
    /// isn't handed over (`NoticeHandover`), and the one before goes. true: iOS took it.
    /// Shown at once, it leaves one still to come waiting: that is the caller's to cancel (QA-478).
    @discardableResult
    static func replace(id: String, title: String, body: String, after seconds: TimeInterval?) async -> Bool {
        var taken = false
        let handed = await NoticeHandover.replace(after: seconds, denied: { await authorizationStatus() == .denied },
                                                  removeShown: { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id]) },
                                                  cancel: { cancel(ids: [id]) }) {
            taken = await add(id: id, title: title, body: body, after: seconds)
        }
        if !handed { logger.notice("notification \(id, privacy: .public) not handed over: denied") }
        return taken
    }

    /// Returns once the system has it. false: it refused.
    @discardableResult
    private static func add(id: String, title: String, body: String, after seconds: TimeInterval?) async -> Bool {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let trigger = seconds.map { UNTimeIntervalNotificationTrigger(timeInterval: max(1, $0), repeats: false) }
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        do {
            try await UNUserNotificationCenter.current().add(request)
            return true
        } catch {
            logger.error("Failed to schedule notification \(id, privacy: .public): \(error)")
            return false
        }
    }

    /// `replace` for later in its steps: Goodnight's record is asked in between (QA-443). `wanted`: asked again as it is handed over.
    static func later(id: String, wanted: @escaping @Sendable () -> Bool = { true }) -> GoodnightAlert.Later {
        GoodnightAlert.Later(
            denied: { await NoticeHandover.isDenied { await authorizationStatus() == .denied } },
            clearShown: { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id]) },
            cancel: { cancel(ids: [id]) },
            add: { if wanted() { await add(id: id, title: $0.title, body: $0.body, after: $1) } },
            now: { notice in
                guard wanted() else { return false }
                return await replace(id: id, title: notice.title, body: notice.body, after: nil)
            })
    }

    /// Takes a notification away, still to come or already showing.
    static func remove(id: String) {
        cancel(ids: [id])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    }

    /// Cancel notifications with the given ids
    ///
    /// - Parameter ids: Notification identifiers to cancel
    static func cancel(ids: [String]) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }

    /// Cancel all notifications matching a prefix
    ///
    /// Useful for clearing all leaveby- or travel- notifications before rescheduling.
    ///
    /// - Parameter prefix: ID prefix to match (e.g., "leaveby-", "travel-")
    static func cancelAll(prefix: String) async { await cancelAll { $0.hasPrefix(prefix) } }

    static func cancelAll(where goes: @Sendable (String) -> Bool) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let matching = pending
            .filter { goes($0.identifier) }
            .map { $0.identifier }
        cancel(ids: matching)
    }

    /// Post an immediate notification for safety alerts
    ///
    /// Used for critical failures (lock won't lock, alarm won't arm) that need immediate attention.
    ///
    /// - Parameters:
    ///   - id: Unique identifier for the notification
    ///   - title: Notification title
    ///   - body: Notification body
    ///   - taken: runs once iOS has it, never if it refused. One still to come with this id waits on until it is cancelled (QA-478).
    ///     Known limit: if iOS ends Hearth before that, the one still to come shows as well. One too many is better than none.
    static func postImmediate(id: String, title: String, body: String, taken: @escaping @Sendable () -> Void = {}) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: id,
            content: content,
            trigger: nil  // nil trigger = immediate delivery
        )

        // Nobody waits for iOS here, and the intent may be over first: Hearth isn't paused before `taken` has run.
        let awake = CpProcessAwake(reason: "Safety alert")
        UNUserNotificationCenter.current().add(request) { error in
            defer { awake.end() }
            if let error = error {
                logger.error("Failed to post immediate notification \(id, privacy: .public): \(error)")
            } else { taken() }
        }
    }
}
