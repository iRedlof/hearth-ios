import os
import UserNotifications
import WidgetKit
import HearthKit

/// Hearth's Notification Service Extension: every Hearth Brain alert carries the account's phone
/// view (`brainState`, brain 0.3.2). Before the alert shows, the view is written to the ChargePoint
/// widget's cache exactly as a brain read writes it (`CpBrainPushedState`), and the widget is
/// reloaded, so "Accepted the offer at SEA41-39" and the widget agree the moment the alert lands.
///
/// The alert itself is never changed. Nothing here calls Home Assistant or ChargePoint, and nothing
/// starts, updates or ends a Live Activity: the brain pushes the Live Activity itself.
final class NotificationService: UNNotificationServiceExtension {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpPushExtension")
    private let pending = PendingDelivery()

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        let content = request.content
        pending.hold(content, contentHandler)
        guard let data = CpBrainPushedState.data(from: content.userInfo) else {
            pending.deliver()
            return
        }
        let pending = pending
        Task {
            let outcome: CpBrainPushedState.Outcome = if let files = CpBrainPushedStateFiles() {
                await files.apply(data)
            } else {
                .notBrainMode   // no App Group container: nothing to write to
            }
            if outcome.reloadsWidget {
                WidgetCenter.shared.reloadTimelines(ofKind: HearthAppGroup.chargePointWidgetKind)
            }
            Self.logger.notice("pushed brain state: \(String(describing: outcome), privacy: .public)")
            pending.deliver()
        }
    }

    /// Out of time (about 30 seconds): the alert shows as it came.
    override func serviceExtensionTimeWillExpire() {
        Self.logger.error("pushed brain state: out of time; the alert shows unchanged")
        pending.deliver()
    }
}

/// The alert waiting to be shown, delivered exactly once (the write finishing, or time running out).
private final class PendingDelivery: @unchecked Sendable {
    private let lock = NSLock()
    private var content: UNNotificationContent?
    private var handler: ((UNNotificationContent) -> Void)?

    func hold(_ content: UNNotificationContent, _ handler: @escaping (UNNotificationContent) -> Void) {
        lock.withLock { self.content = content; self.handler = handler }
    }

    func deliver() {
        let next: (UNNotificationContent, (UNNotificationContent) -> Void)? = lock.withLock {
            defer { content = nil; handler = nil }
            guard let content, let handler else { return nil }
            return (content, handler)
        }
        if let (content, handler) = next { handler(content) }
    }
}
