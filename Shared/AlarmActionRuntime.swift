import Foundation
import os
import WidgetKit
import HearthKit

enum AlarmActionRuntime {
    static let logger = Logger(subsystem: "com.rohit.hearth", category: "AlarmAction")

    private static func notify() async {
        WidgetReloads.changed(kind: "com.rohit.hearth.alarm")
        await MainActor.run { RefreshSignal.shared.bump() }
    }

    /// An Arm's action ends once its request has gone out (`ArmHandoff`), so the card can say "Working…"; everything
    /// else runs to its end in the action.
    static func perform(
        scope: String,
        revision: String,
        entityID: String,
        action: String,
        jammedRetry: Bool = false,
        injectedRecord: (@Sendable (ActionHistoryRecord) -> Void)? = nil
    ) async throws {
        guard AlarmAction(rawValue: action)?.isArm == true else {
            return try await run(scope: scope, revision: revision, entityID: entityID, action: action,
                                 jammedRetry: jammedRetry, injectedRecord: injectedRecord, armSent: nil)
        }
        try await ArmHandoff.run { sent in
            try await run(scope: scope, revision: revision, entityID: entityID, action: action,
                          jammedRetry: jammedRetry, injectedRecord: injectedRecord, armSent: sent)
        } handedOff: { arm in
            // Only from here on: before, iOS refusing the time would stop an Arm that hasn't been sent.
            let awake = CpProcessAwake(reason: "Arm command")
            Task { _ = await arm.result; awake.end() }
            guard await awake.granted() else {
                logger.notice("arm: no extra time from iOS")   // the key's action waits for the end, as it always did
                return false
            }
            awake.onExpiry {
                logger.notice("arm: iOS's time is over")
                arm.cancel()
            }
            return true
        }
    }

    private static func run(
        scope: String,
        revision: String,
        entityID: String,
        action: String,
        jammedRetry: Bool,
        injectedRecord: (@Sendable (ActionHistoryRecord) -> Void)?,
        armSent: (@Sendable () -> Void)?
    ) async throws {
        let clock = WidgetDispatchClock()
        let tappedAt = Date.now
        guard !scope.isEmpty, !revision.isEmpty, !entityID.isEmpty, let store = HaConfigStore.store else { return }
        // The front door's Lock / Unlock is a progress step of its own (returns at the send).
        if LockAction(rawValue: action) != nil {
            try await LockStepRuntime.perform(scope: scope, revision: revision, entityID: entityID, action: action,
                                              jammedRetry: jammedRetry)
            return
        }
        let lastTap = AlarmLiveSnapshot.noteTap(in: .panel, at: tappedAt)
        _ = try store.expireAlarmOperation()
        guard let started = try store.beginAlarmOperation(expectedScope: scope, expectedRevision: revision,
                entityID: entityID, action: action, tappedAt: tappedAt, lastTap: lastTap), let config = started.config,
              let operation = started.alarmOperation else {
            _ = AlarmLiveSnapshot.refusedAsNew(action, in: .panel, tapped: tappedAt, lastTap: lastTap)
            return
        }
        ArmSafety.notifier.replaced()
        let disarm = action == AlarmAction.disarm.rawValue ? GoodnightShared.disarm(store, entityID: entityID, home: config.baseUrl) : nil
        if let disarm { disarm.began() } else { await GoodnightShared.superseded() }
        await notify()
        // "Couldn't confirm" is with iOS before anything is sent, so an Arm that iOS ends is still told (QA-233).
        // It never holds the Arm up for long, and never stops it.
        let checked = LockedFlag()
        await waitAtMost(ArmSafetyText.scheduleLimit) {
            if await ArmSafety.notifier.first(operation, scope: scope, store: store) { checked.set() }
        }
        let client = HaClient(config)
        let gone = LockedFlag()     // the Arm's request has gone out
        let bodySent: (@Sendable () -> Void)? = armSent.map { tell -> (@Sendable () -> Void) in { @Sendable in gone.set(); tell() } }
        let look: (@Sendable (Int) async throws -> Void)? = armSent == nil ? nil : { @Sendable (n: Int) async throws -> Void in try await Task.sleep(for: .seconds(armCardLooks[n])) }
        let seen = StepStateSeen()  // in the background a redraw counts against iOS's allowance: only for a new state, as Lock
        let panel = LockedState()   // what the panel read last, and whether it ever moved: then an Arm is never sent again
        let isCurrent: @Sendable () -> Bool = {
            guard let current = HaConfigStore.context(), current.scope == scope,
                  current.alarmRevision == started.alarmRevision,
                  haSameConnection(current.config, config),
                  current.config?.entityId == config.entityId, current.config?.lockId == config.lockId,
                  let active = current.alarmOperation, active.id == operation.id, active.pending,
                  Date().timeIntervalSince(active.startedAt) <= 90 else { return false }
            return true
        }
        do {
            // Within a minute of an Arm of Goodnight's this waits for it, and is sent whatever the panel reads.
            let lateArm = try await disarm?.lateArm(entityID)
            let outcome = try await executeAlarmAction(entityID: entityID, action: action,
                isCurrent: isCurrent,
                read: {
                    let read = await fetchHaStateReadings(config, ids: [entityID]) { id in
                        let json = try await client.stateJson(id)
                        guard AlarmState.fromJson(json)?.entityID == id else { throw HaError("Couldn't read the selected device") }
                        return json
                    }
                    if let message = read.errors[entityID] {
                        _ = try store.failAlarmOperationRead(expectedScope: scope, operationID: operation.id, message: message)
                        throw HaError(message)
                    }
                    guard let value = read.readings[entityID] else { throw HaError("Couldn't read the selected device") }
                    return value
                },
                send: { command in
                    // Final origin check before this sole service call; never resolves a new selection.
                    guard isCurrent() else { throw HaError("Configuration changed · Refresh to check") }
                    // The dispatch deadline (F-61), before connecting and again at the request's
                    // dispatch boundary: a frozen extension never sends late. Its preflight read
                    // has just ended (this runs right after it).
                    let preflight = Date()
                    guard clock.claimed(try store.claimLockStepDispatch(expectedScope: scope, operationID: operation.id,
                            preflightEnded: preflight, monotonicAge: clock.monotonicAge),
                            preflight: preflight, id: operation.id) == .claimed else {
                        throw WidgetNotSent()   // "Arm wasn't sent · Check again" (F-62, N3)
                    }
                    // A timeout, a lost connection or a 5xx is delivery unknown, not a refusal:
                    // it keeps reading, and neither Try again nor Safety alerts' retry follow it.
                    let left = LockedFlag()
                    try await widgetSendClassifying({
                        do {
                            try await client.callService(domain: command.domain, service: command.service, entityId: command.entityID,
                                isAuthorized: {
                                    guard isCurrent(), clock.inTime(id: operation.id) else { return false }
                                    left.set()
                                    return true
                                }, bodySent: bodySent)
                        } catch where clock.expiredAtBoundary {
                            throw WidgetNotSent()
                        } catch {
                            if left.value { disarm?.failed(error) }
                            throw error
                        }
                    }, unknown: {
                        do { try store.markLockSendUncertain(expectedScope: scope, operationID: operation.id) } catch {
                            Self.logger.error("alarm send mark failed: \(error.localizedDescription, privacy: .public)")
                        }
                    })
                    disarm?.sent()
                },
                observe: { reading in
                    panel.saw(alarmObservation(reading, entityID: entityID))
                    disarm?.saw(reading)
                    // Its exit delay may move the alert.
                    await waitAtMost(ArmSafetyText.scheduleLimit) {
                        await ArmSafety.notifier.settle(reading, scope: scope, store: store)
                    }
                    guard let accepted = try store.observeAlarmOperation(expectedScope: scope,
                            operationID: operation.id, reading: reading),
                          accepted.alarmRevision == started.alarmRevision else { return }
                    let changed = await seen.changed(alarmObservation(reading, entityID: entityID)?.state)
                    if armSent == nil || changed { await notify() }
                },
                wait: { try await Task.sleep(for: .seconds(2)) },
                waitForLook: look, endsWhileArming: armSent != nil, confirmationAttempts: look == nil ? 10 : armCardLooks.count, lateArm: lateArm)
            switch outcome {
            case .confirmed:
                await disarm?.ended(confirmed: true)
                _ = try store.finishAlarmOperation(expectedScope: scope, operationID: operation.id, error: nil)
                ArmSafety.notifier.firstEnded(.armed, operation, scope: scope, store: store)
                await notify()

                // Record action history (Routines learning hook).
                // This runs AFTER the operation is confirmed and finished, and must NEVER delay or throw.
                // Capture entityID and action before the closure (Sendable compliance).
                let entityIDCaptured = entityID
                let actionCaptured = action
                let now = Date()
                let sourceKey = "alarm.\(actionCaptured)"  // e.g., "alarm.armNight", "alarm.disarm"
                let entry = ActionHistoryRecord(timestamp: now, entityIDs: [entityIDCaptured], sourceKey: sourceKey)

                if let record = injectedRecord {
                    // Test path: call injected spy
                    record(entry)
                } else {
                    // Production path: record to ActionHistoryStore.
                    // Swallow any recording failure (best-effort local UserDefaults).
                    ActionHistoryStore.record(entry, now: now)
                }
            case .obsolete:
                await disarm?.ended(confirmed: false)
                _ = try store.finishAlarmOperation(expectedScope: scope, operationID: operation.id,
                    error: "Update interrupted · Refresh to check")
                // Its alert stays, as after a cancel: the card doesn't say whether it was sent.
                await notify()
                if armSent != nil, armEndedByCard(HaConfigStore.context(), scope: scope, operationID: operation.id) {
                    follow(operation, scope: scope, client: client, store: store)
                }
            case .refusedUnconfirmed:
                // HA's 401 and no read that says how it ended (QA-193): it may have started, so "No answer from the
                // alarm · Check again", and no retry sends it again.
                do { try store.markLockSendUncertain(expectedScope: scope, operationID: operation.id) } catch {
                    Self.logger.error("alarm send mark failed: \(error.localizedDescription, privacy: .public)")
                }
                throw HaError("Couldn't confirm · Refresh to check")
            case .refusedLeft(let state):
                _ = try store.finishArmLeft(expectedScope: scope, operationID: operation.id, state: state)
                ArmSafety.notifier.firstEnded(.left, operation, scope: scope, store: store)
                await notify()
            case .rejected, .unconfirmed:
                // Rejected: nothing was sent. An alarm that is going off, or that someone else armed, isn't a failed Arm.
                if outcome == .rejected, AlarmAction(rawValue: action)?.isArm == true {
                    switch armNeverSent(panel.last) {
                    case .left(let state):
                        _ = try store.finishArmLeft(expectedScope: scope, operationID: operation.id, state: state)
                        ArmSafety.notifier.firstEnded(.left, operation, scope: scope, store: store)
                        await notify()
                        return
                    case .notSent: throw WidgetNotSent()
                    case .unread: break
                    }
                }
                // It reads disarmed, and an Arm may still arrive: "No answer from the alarm", not "Didn't disarm".
                if disarm?.readsDisarmed == true {
                    do { try store.markLockSendUncertain(expectedScope: scope, operationID: operation.id) } catch {
                        Self.logger.error("alarm send mark failed: \(error.localizedDescription, privacy: .public)")
                    }
                }
                // Safety monitoring: retry in background if enabled, never after a send whose
                // delivery is unknown (it may have gone through).
                let uncertain = HaConfigStore.context()?.alarmOperation.map { $0.id == operation.id && $0.sendUncertain == true } ?? false
                if alarmSafetyRetryApplies(outcome, action: action, sendUncertain: uncertain,
                                           enabled: HouseFeaturesStore.safetyEnabled),
                   await ArmSafety.notifier.begin(operation, sent: outcome == .unconfirmed, scope: scope, store: store, first: checked.value) {
                    let awake = CpProcessAwake(reason: "Arm safety retry"), readings = panel.readings
                    let retry = Task {
                        await safetyRetry(operation, after: readings, scope: scope, config: config, client: client, store: store)
                        awake.end()
                    }
                    awake.onExpiry { retry.cancel() }
                } else if outcome == .unconfirmed, armSent != nil, panel.last == "arming" {
                    follow(operation, scope: scope, client: client, store: store)
                }
                throw HaError(outcome == .rejected ? "Action no longer available · Refresh to check" : "Couldn't confirm · Refresh to check")
            }
        } catch is WidgetNotSent {
            // Its dispatch deadline stopped it before it was sent: "Arm wasn't sent · Check again".
            await disarm?.ended(confirmed: false)
            _ = try store.finishAlarmNotSent(expectedScope: scope, operationID: operation.id)
            ArmSafety.notifier.firstEnded(.notSent, operation, scope: scope, store: store)
            await notify()
        } catch {
            await disarm?.ended(confirmed: false)
            // iOS took the time back after the Arm had gone out: it may have armed. "No answer · Check again", never Try again.
            if Task.isCancelled, gone.value {
                do { try store.markLockSendUncertain(expectedScope: scope, operationID: operation.id) } catch {
                    Self.logger.error("alarm send mark failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            let message = error is CancellationError ? "Update interrupted · Refresh to check" : friendlyError(error)
            _ = try store.finishAlarmOperation(expectedScope: scope, operationID: operation.id, error: message)
            // Interrupted, the card may not show it any more: its alert stays.
            if !(error is CancellationError) { ArmSafety.notifier.firstEnded(FirstArmEnding(error), operation, scope: scope, store: store) }
            await notify()
            throw HaError(message)
        }
    }

    /// Safety alerts (F-59, QA-213): after a failed Arm, at most one more send (`runArmSafetyRetry`) and exactly
    /// one alert (`ArmSafetyNotifier`). The step is over by then, so this never asks whether it is still pending.
    private static func safetyRetry(_ operation: AlarmOperation, after first: ArmPanelReadings, scope: String, config: HaConfig,
                                    client: HaClient, store: HaStateStore) async {
        let id = operation.id, entityID = operation.entityID
        let maySend: @Sendable () -> Bool = {
            armRetryMaySend(HaConfigStore.context(), scope: scope, config: config, operationID: id)
        }
        let ending = await runArmSafetyRetry(entityID: entityID, action: operation.action, moved: first.moved, disarmedSince: first.disarmedSince,
            // Ended on "arming" already (`endsWhileArming`): it looks for as long as the first looks and this would have.
            readings: first.last == "arming" ? 20 : 10, maySend: maySend,
            read: {
                let reading = HaStateReading(entityID: entityID, json: try await client.stateJson(entityID), checkedAt: .now)
                // Its exit delay may move the alert.
                await ArmSafety.notifier.settle(reading, scope: scope, store: store)
                return reading
            },
            send: { command in
                // Its own dispatch window (N5), from the read that just ended.
                let attempt = WidgetDispatchClock()
                attempt.preflight(ended: .now)
                await ArmSafety.notifier.sends(operation, scope: scope, store: store)
                try await sendArmRetry(operation, target: command.target, store: store, maySend: maySend,
                                       inTime: { attempt.inTime(id: id) }, failed: { ArmSafety.notifier.failed($0) }) { allowed in
                    try await client.callService(domain: command.domain, service: command.service,
                                                 entityId: command.entityID, isAuthorized: allowed)
                }
            },
            wait: { try await Task.sleep(for: .seconds(2)) })
        logger.notice("arm safety retry ended: \(String(describing: ending), privacy: .public)")
        ArmSafety.notifier.ended(ending, operation, scope: scope, store: store)
        await notify()
    }

    /// The Arm's step ended on "arming" so Disarm is there, and no retry runs: this settles its alert and draws the card
    /// again once the exit delay is over, or after about 20 s. It only reads.
    private static func follow(_ operation: AlarmOperation, scope: String, client: HaClient, store: HaStateStore) {
        let awake = CpProcessAwake(reason: "Arm exit delay"), entityID = operation.entityID
        let task = Task {
            await followArming(operation, scope: scope, store: store, notifier: ArmSafety.notifier,
                read: { HaStateReading(entityID: entityID, json: try await client.stateJson(entityID), checkedAt: .now) },
                wait: { try await Task.sleep(for: .seconds(2)) })
            await notify()
            awake.end()
        }
        awake.onExpiry { task.cancel() }
    }
}

/// What an alarm command's readings showed, for the steps after it.
private final class LockedState: @unchecked Sendable {
    private let lock = NSLock()
    private var kept = ArmPanelReadings()
    var readings: ArmPanelReadings { lock.withLock { kept } }
    var last: String? { readings.last }
    func saw(_ panel: AlarmState?) { lock.withLock { kept.saw(panel) } }
}
