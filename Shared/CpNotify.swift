import Foundation
import HearthKit
import os
import UserNotifications

/// Local notifications for the ChargePoint auto-engine. On Android an exact alarm wakes the device to
/// act silently; iOS can't, so the engine runs best-effort on refresh and surfaces these prompts. The
/// title/body/id come from `cpAlertContent`; whether to post at all is decided by `cpAlertAllowed`.
///
/// In brain mode Hearth Brain pushes the ChargePoint alerts itself, so a `cp.*` alert is never
/// posted here too (`CpBrainPushAlerts.postsLocally`).
enum CpNotify {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpNotify")

    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(title: String, body: String, id: String) {
        guard CpBrainPushAlerts.postsLocally(id: id, brainMode: CpBrainModeCache.runsChargePoint) else {
            logger.notice("\(id, privacy: .public) not posted: Hearth Brain sends it")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}
