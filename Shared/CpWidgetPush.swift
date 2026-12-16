import Foundation
import WidgetKit
import os
import HearthKit

/// The ChargePoint widget's WidgetKit push token (iOS 26, `CpWidgetPushHandler`) and whether this
/// account's Hearth Brain takes one (`capabilities.widgetPush`, brain 0.3.2), shared through App
/// Group defaults: WidgetKit hands the token to the widget extension, and the app's push center
/// (`CpPushCenter`) registers it with the brain beside the phone's other tokens. The token is a
/// push token like the others: never logged; kept only in this app's own App Group.
enum CpWidgetPushStore {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpPush")
    /// Legacy (before the token was kept with no widget showing): the bare hex, read once.
    private static let tokenKey = "cp.push.widgetToken"
    private static let stateKey = "cp.push.widgetTokenState"
    private static let takesPrefix = "cp.push.brainTakesWidgetToken"
    /// Posted (Darwin) when what the brain should hear changed, so a running app registers it at once.
    static let changed = "com.rohit.hearth.cpWidgetPushTokenChanged"

    private static var defaults: UserDefaults? { UserDefaults(suiteName: HaConfigStore.appGroup) }

    private static var state: CpWidgetPushToken {
        guard let defaults else { return CpWidgetPushToken() }
        if let data = defaults.data(forKey: stateKey) {
            do { return try JSONDecoder().decode(CpWidgetPushToken.self, from: data) } catch {
                logger.error("widget push token record unreadable: \(error.localizedDescription, privacy: .public)")
                return CpWidgetPushToken()
            }
        }
        // A token kept by an older build was only ever kept with a ChargePoint widget showing.
        return defaults.string(forKey: tokenKey).map { CpWidgetPushToken(token: $0, showing: true) } ?? CpWidgetPushToken()
    }

    /// Saves `next` when it differs, and tells a running app to register again.
    private static func save(_ next: CpWidgetPushToken, _ what: String) {
        guard let defaults, next != state else { return }
        do {
            defaults.set(try JSONEncoder().encode(next), forKey: stateKey)
            defaults.removeObject(forKey: tokenKey)
        } catch {
            return logger.error("widget push token not kept: \(error.localizedDescription, privacy: .public)")
        }
        logger.notice("widget push token \(what, privacy: .public) (\(next.registrable == nil ? "not registered" : "registered", privacy: .public))")
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(changed as CFString), nil, nil, true)
    }

    /// The token in hex for the brain; nil before WidgetKit gave one, or while no ChargePoint
    /// widget is placed. Asks WidgetKit what is placed: the extension's note can be stale.
    static func registrableToken() async -> String? {
        let kept = state
        guard kept.token != nil else { return nil }
        let placed: Bool? = await withCheckedContinuation { done in
            WidgetCenter.shared.getCurrentConfigurations { result in
                switch result {
                case .success(let widgets):
                    done.resume(returning: widgets.contains { $0.kind == HearthAppGroup.chargePointWidgetKind })
                case .failure(let error):
                    logger.error("placed widgets unknown, using the widget's note: \(error.localizedDescription, privacy: .public)")
                    done.resume(returning: nil)
                }
            }
        }
        return kept.registrable(placed: placed)
    }

    /// From the widget extension's push handler: the token, and whether a ChargePoint widget is
    /// among its widgets. Kept either way: WidgetKit does not hand it over again when the widget
    /// is added later (`CpWidgetPushToken`).
    static func keep(token: String, showing: Bool) {
        save(state.handedOver(token: token, showing: showing), "handed over")
    }

    /// From the ChargePoint widget's timeline: it is on the phone, so a kept token is registered.
    static func noteDrawn() {
        save(state.drawn(), "drawn")
    }

    /// Per brain: this build's instance and the signed-in Home Assistant account's scope, so one
    /// brain's answer never decides what another is sent.
    private static func takesKey(scope: String) -> String {
        "\(takesPrefix).\(HaBrainInstance.bundled.rawValue).\(scope)"
    }

    /// The last snapshot of this brain (for `scope`) said it takes a widget token.
    static func brainTakesToken(scope: String) -> Bool { defaults?.bool(forKey: takesKey(scope: scope)) ?? false }

    /// After each brain snapshot read (app and widget): what it said; a change asks the app to
    /// register again, so a brain upgraded to 0.3.2 hears the token without waiting a day.
    static func noteBrain(_ snapshot: Data) {
        guard let scope = HaConfigStore.context()?.scope else { return }
        let takes = CpBrainViewDecoder.takesWidgetToken(snapshot)
        let key = takesKey(scope: scope)
        guard let defaults, defaults.bool(forKey: key) != takes else { return }
        defaults.set(takes, forKey: key)
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(changed as CFString), nil, nil, true)
    }
}
