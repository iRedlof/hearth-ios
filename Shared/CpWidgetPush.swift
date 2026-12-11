import Foundation
import os
import HearthKit

/// The ChargePoint widget's WidgetKit push token (iOS 26, `CpWidgetPushHandler`) and whether this
/// account's Hearth Brain takes one (`capabilities.widgetPush`, brain 0.3.2), shared through App
/// Group defaults: WidgetKit hands the token to the widget extension, and the app's push center
/// (`CpPushCenter`) registers it with the brain beside the phone's other tokens. The token is a
/// push token like the others: never logged; kept only in this app's own App Group.
enum CpWidgetPushStore {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpPush")
    private static let tokenKey = "cp.push.widgetToken"
    private static let takesKey = "cp.push.brainTakesWidgetToken"
    /// Posted (Darwin) when the extension kept a new token, so a running app registers it at once.
    static let changed = "com.rohit.hearth.cpWidgetPushTokenChanged"

    private static var defaults: UserDefaults? { UserDefaults(suiteName: HaConfigStore.appGroup) }

    /// The token in hex; nil before WidgetKit gave one, or with no push-enabled widget on the phone.
    static var token: String? { defaults?.string(forKey: tokenKey) }

    /// From the widget extension's push handler: the token, nil when no ChargePoint widget is set up.
    static func keep(token: String?) {
        guard let defaults, defaults.string(forKey: tokenKey) != token else { return }
        if let token { defaults.set(token, forKey: tokenKey) } else { defaults.removeObject(forKey: tokenKey) }
        logger.notice("widget push token \(token == nil ? "cleared" : "kept", privacy: .public)")
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(changed as CFString), nil, nil, true)
    }

    /// The last brain snapshot said it takes a widget token.
    static var brainTakesToken: Bool { defaults?.bool(forKey: takesKey) ?? false }

    /// After each brain snapshot read (app and widget): what it said; a change asks the app to
    /// register again, so a brain upgraded to 0.3.2 hears the token without waiting a day.
    static func noteBrain(_ snapshot: Data) {
        let takes = CpBrainViewDecoder.takesWidgetToken(snapshot)
        guard let defaults, defaults.bool(forKey: takesKey) != takes else { return }
        defaults.set(takes, forKey: takesKey)
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(changed as CFString), nil, nil, true)
    }
}
