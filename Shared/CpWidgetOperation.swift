import Foundation
import WidgetKit
import os
import HearthKit

/// The one command path for the card, the widget, the Live Activity and Shortcuts keys. In brain
/// mode each command goes to Hearth Brain (`CpCommandRoute`, `CpBrainCommands`) and nothing reaches
/// ChargePoint; outside it, today's path is unchanged.
@MainActor enum CpWidgetOperation {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpWidgetOperation")

    /// `snoozeMinutes`: Snooze's picked length (`CP_SNOOZE_CHOICE_MINUTES`); nil is Auto's hour.
    /// `via`: the surface the key was on, for the brain's request row ("Received from iPhone (Widget)").
    /// `requestIds`: the ids a confirm step made for it (nil: new ones). `onSent`: once Hearth Brain
    /// has the command (`CpCommandHandoff`); the phone's own path never calls it. Returns the brain's
    /// result (a refusal as its failure); nil on the phone's own path, which records its own.
    @discardableResult
    static func perform(_ name: String, origin encoded: String, snoozeMinutes: Int? = nil,
                        via: HaBrainCommandVia, requestIds: [String]? = nil,
                        onSent: @escaping @Sendable () async -> Void = {}) async -> CpBrainCommandResult? {
        let tapAt = Date()
        let deadline = CpSendDeadline.tapped ?? CpSendDeadline(tap: tapAt)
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
                                     phone: { _ = await performOnPhone(name, origin: encoded, snoozeMinutes: snoozeMinutes,
                                                                   deadline: deadline) })
        return await recorded(name, via: via, tapAt: tapAt, requestIds: requestIds, result: box.value)
    }

    /// `stillCurrent`: asked before each step after the first (`CpBrainCommands.send(steps:)`).
    @discardableResult
    /// `joinAuto`: the plan a confirm step decided at its tap; nil asks what the brain takes now.
    static func setAuto(_ desired: String, origin encoded: String, via: HaBrainCommandVia,
                        requestIds: [String]? = nil, joinAuto: Bool? = nil,
                        stillCurrent: @escaping @Sendable () async -> Bool = { true },
                        onSent: @escaping @Sendable () async -> Void = {}) async -> CpBrainCommandResult? {
        let tapAt = Date()
        let deadline = CpSendDeadline.tapped ?? CpSendDeadline(tap: tapAt)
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
                                     phone: { await setAutoOnPhone(desired, origin: encoded, deadline: deadline) })
        return await recorded("auto " + desired, via: via, tapAt: tapAt, requestIds: requestIds, result: box.value)
    }

    /// The run in the phone's diagnostics (`CpPhoneLog`): its command word, surface, outcome and
    /// times. A confirm step's run was tapped, and its key drawn loading, when the step started
    /// sending (`CpConfirmSending.startedAt`); any other's ring is the card's "running" feedback.
    private static func recorded(_ name: String, via: HaBrainCommandVia, tapAt: Date, requestIds: [String]?,
                                 result: CpBrainCommandResult?) -> CpBrainCommandResult? {
        let surface = CpPhoneDiagnosticWords.surface(via)
        let confirm: CpConfirmSurface? = surface == .widget ? .widget : surface == .liveActivity ? .liveActivity : nil
        let sending = confirm.flatMap { CpPendingConfirmStore.load($0)?.sending }
            .flatMap { requestIds != nil && $0.requestIds == requestIds ? $0 : nil }
        let ringAt = sending?.startedAt ?? CpBrainCommands.latestFeedback()?.startedAt
        CpPhoneLog.intent(name, surface: surface, tapAt: sending?.startedAt ?? tapAt, ringAt: ringAt, result: result)
        if case .failed(let line)? = result {
            CpPhoneLog.error("command", code: CpPhoneDiagnosticWords.failureCode(line), message: "command failed")
        }
        return result
    }

    /// How it ended, for the Live Activity's step (`cpLivePhoneEnd`).
    @discardableResult
    static func performOnPhone(_ name: String, origin encoded: String, snoozeMinutes: Int?,
                               deadline: CpSendDeadline) async -> CpConfirmSendEnd {
        guard let origin = CpSessionStore.actionOrigin(encoded),
              let action = CpOwnedAction(rawValue: name == "rejoin" ? "unsnooze" : name), action != .legacy else {
            // No silent drop even here: leave a Diagnostics line and one log line before returning.
            try? CpSessionStore.repository().store.recordActionDrop(action: name, reason: "Couldn't read the button")
            reload(.intent)
            return .failed("Couldn't read the button")
        }
        var end = CpConfirmSendEnd.noAnswer
        do {
            _ = try await CpSessionStore.runtime().perform(origin: origin, action: action,
                                                           snoozeSeconds: snoozeMinutes.map { $0 * 60 }, deadline: deadline)
            end = cpLivePhoneEnd(try CpSessionStore.context())
        } catch {
            // Its store could not be written or read: not known, never done.
            logger.error("phone command \(name, privacy: .public) not settled: \(error.localizedDescription, privacy: .private)")
        }
        await CpLiveActivityController.syncFromStore()
        // The phone's own command has ended: the draw it asks for is its own wait's.
        reload(.ownWait)
        return end
    }

    private static func setAutoOnPhone(_ desired: String, origin encoded: String, deadline: CpSendDeadline) async {
        guard let origin = CpSessionStore.actionOrigin(encoded), let desired = CpDesiredAutoAction(rawValue: desired) else { return }
        if let result = try? await CpSessionStore.runtime().setAuto(origin: origin, desired: desired, deadline: deadline),
           let mode = result.activatedMode {
            _ = try? CpSessionStore.repository().store.withChosenMode(expected: mode) { CpSessionStore.requestOwnedNotificationPermission() }
        }
        await CpLiveActivityController.syncFromStore()
        reload(.ownWait)
    }

    /// `reason`: who asked, for the widget draw's diagnostics (`CpPhoneLog.noteReload`). Always
    /// given: a reload with no hint would be read as the brain's push (F-96).
    static func reload(_ reason: CpWidgetReloadHint.Reason) {
        if CpSessionStore.fixtureReloadHandled() { return }
        CpPhoneLog.noteReload(reason)
        WidgetCenter.shared.reloadTimelines(ofKind: "com.rohit.hearth.chargepoint")
        RefreshSignal.shared.bump()
    }
}

/// A command path's result, from the closure it runs in.
actor CpResultBox {
    private(set) var value: CpBrainCommandResult?
    func put(_ result: CpBrainCommandResult) { value = result }
}
