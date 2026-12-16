import Foundation
import WidgetKit
import HearthKit

/// The one command path for the card, the widget, the Live Activity and Shortcuts keys. In brain
/// mode each command goes to Hearth Brain (`CpCommandRoute`, `CpBrainCommands`) and nothing reaches
/// ChargePoint; outside it, today's path is unchanged.
@MainActor enum CpWidgetOperation {
    /// `snoozeMinutes`: Snooze's picked length (`CP_SNOOZE_CHOICE_MINUTES`); nil is Auto's hour.
    /// `via`: the surface the key was on, for the brain's request row ("Received from iPhone (Widget)").
    /// `requestIds`: the ids a confirm step made for it (nil: new ones). `onSent`: once Hearth Brain
    /// has the command (`CpCommandHandoff`); the phone's own path never calls it. Returns the brain's
    /// result (a refusal as its failure); nil on the phone's own path, which records its own.
    @discardableResult
    static func perform(_ name: String, origin encoded: String, snoozeMinutes: Int? = nil,
                        via: HaBrainCommandVia, requestIds: [String]? = nil,
                        onSent: @escaping @Sendable () async -> Void = {}) async -> CpBrainCommandResult? {
        let box = CpResultBox()
        await CpCommandRoute.perform(name, origin: encoded, scope: CpBrainCommands.scope,
                                     brainMode: CpBrainModeCache.runsChargePoint, snoozeMinutes: snoozeMinutes,
                                     brain: { request, target in
                                         await box.put(await CpBrainCommands.send(request, target: target, via: via,
                                                                                  requestId: requestIds?.first,
                                                                                  onSent: onSent))
                                     },
                                     refuse: { name, line in
                                         await CpBrainCommands.refuse(name, line: line)
                                         await box.put(.failed(line))
                                         await onSent()
                                     },
                                     phone: { await performOnPhone(name, origin: encoded, snoozeMinutes: snoozeMinutes) })
        return await box.value
    }

    /// `stillCurrent`: asked before each step after the first (`CpBrainCommands.send(steps:)`).
    @discardableResult
    /// `joinAuto`: the plan a confirm step decided at its tap; nil asks what the brain takes now.
    static func setAuto(_ desired: String, origin encoded: String, via: HaBrainCommandVia,
                        requestIds: [String]? = nil, joinAuto: Bool? = nil,
                        stillCurrent: @escaping @Sendable () async -> Bool = { true },
                        onSent: @escaping @Sendable () async -> Void = {}) async -> CpBrainCommandResult? {
        let box = CpResultBox()
        await CpCommandRoute.setAuto(desired, origin: encoded, scope: CpBrainCommands.scope,
                                     brainMode: CpBrainModeCache.runsChargePoint,
                                     joinAuto: joinAuto ?? CpBrainCommands.takesJoinAuto,
                                     brain: { steps in
                                         await box.put(await CpBrainCommands.send(steps: steps, via: via,
                                                                                  requestIds: requestIds,
                                                                                  stillCurrent: stillCurrent,
                                                                                  onSent: onSent))
                                     },
                                     refuse: { name, line in
                                         await CpBrainCommands.refuse(name, line: line)
                                         await box.put(.failed(line))
                                         await onSent()
                                     },
                                     phone: { await setAutoOnPhone(desired, origin: encoded) })
        return await box.value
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

/// A command path's result, from the closure it runs in.
actor CpResultBox {
    private(set) var value: CpBrainCommandResult?
    func put(_ result: CpBrainCommandResult) { value = result }
}
