import Foundation
import WidgetKit
import HearthKit

/// The one command path for the card, the widget, the Live Activity and Shortcuts keys. In brain
/// mode each command goes to Hearth Brain (`CpCommandRoute`, `CpBrainCommands`) and nothing reaches
/// ChargePoint; outside it, today's path is unchanged.
@MainActor enum CpWidgetOperation {
    /// `snoozeMinutes`: Snooze's picked length (`CP_SNOOZE_CHOICE_MINUTES`); nil is Auto's hour.
    /// `via`: the surface the key was on, for the brain's request row ("Received from iPhone (Widget)").
    /// `onSent`: once Hearth Brain has the command (`CpCommandHandoff`); the phone's own path
    /// never calls it, so a hand-off there waits for the end or its bound.
    static func perform(_ name: String, origin encoded: String, snoozeMinutes: Int? = nil,
                        via: HaBrainCommandVia, onSent: @escaping @Sendable () async -> Void = {}) async {
        await CpCommandRoute.perform(name, origin: encoded, scope: CpBrainCommands.scope,
                                     brainMode: CpBrainModeCache.runsChargePoint, snoozeMinutes: snoozeMinutes,
                                     brain: { request, target in
                                         await CpBrainCommands.send(request, target: target, via: via, onSent: onSent)
                                     },
                                     refuse: { name, line in await CpBrainCommands.refuse(name, line: line) },
                                     phone: { await performOnPhone(name, origin: encoded, snoozeMinutes: snoozeMinutes) })
    }

    static func setAuto(_ desired: String, origin encoded: String, via: HaBrainCommandVia,
                        onSent: @escaping @Sendable () async -> Void = {}) async {
        await CpCommandRoute.setAuto(desired, origin: encoded, scope: CpBrainCommands.scope,
                                     brainMode: CpBrainModeCache.runsChargePoint,
                                     brain: { steps in await CpBrainCommands.send(steps: steps, via: via, onSent: onSent) },
                                     refuse: { name, line in await CpBrainCommands.refuse(name, line: line) },
                                     phone: { await setAutoOnPhone(desired, origin: encoded) })
    }

    private static func performOnPhone(_ name: String, origin encoded: String, snoozeMinutes: Int?) async {
        guard let origin = CpSessionStore.actionOrigin(encoded),
              let action = CpOwnedAction(rawValue: name == "rejoin" ? "unsnooze" : name), action != .legacy else {
            // No silent drop even here: leave a Diagnostics line and one log line before returning.
            try? CpSessionStore.repository().store.recordActionDrop(action: name, reason: "Couldn't read the button")
            reload()
            return
        }
        _ = try? await CpSessionStore.runtime().perform(origin: origin, action: action,
                                                         snoozeSeconds: snoozeMinutes.map { $0 * 60 })
        await CpLiveActivityController.syncFromStore()
        reload()
    }

    private static func setAutoOnPhone(_ desired: String, origin encoded: String) async {
        guard let origin = CpSessionStore.actionOrigin(encoded), let desired = CpDesiredAutoAction(rawValue: desired) else { return }
        if let result = try? await CpSessionStore.runtime().setAuto(origin: origin, desired: desired),
           let mode = result.activatedMode {
            _ = try? CpSessionStore.repository().store.withChosenMode(expected: mode) { CpSessionStore.requestOwnedNotificationPermission() }
        }
        await CpLiveActivityController.syncFromStore()
        reload()
    }

    static func reload() {
        if CpSessionStore.fixtureReloadHandled() { return }
        WidgetCenter.shared.reloadTimelines(ofKind: "com.rohit.hearth.chargepoint")
        RefreshSignal.shared.bump()
    }
}
