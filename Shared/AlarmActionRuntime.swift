import Foundation
import os
import WidgetKit
import HearthKit

enum AlarmActionRuntime {
    static let logger = Logger(subsystem: "com.rohit.hearth", category: "AlarmAction")

    private static func notify() async {
        WidgetCenter.shared.reloadTimelines(ofKind: "com.rohit.hearth.alarm")
        await MainActor.run { RefreshSignal.shared.bump() }
    }

    static func perform(
        scope: String,
        revision: String,
        entityID: String,
        action: String,
        jammedRetry: Bool = false,
        injectedRecord: (@Sendable (ActionHistoryRecord) -> Void)? = nil
    ) async throws {
        let clock = WidgetDispatchClock()
        guard !scope.isEmpty, !revision.isEmpty, !entityID.isEmpty, let store = HaConfigStore.store else { return }
        // The front door's Lock / Unlock is a progress step of its own (returns at the send).
        if LockAction(rawValue: action) != nil {
            try await LockStepRuntime.perform(scope: scope, revision: revision, entityID: entityID, action: action,
                                              jammedRetry: jammedRetry)
            return
        }
        _ = try store.expireAlarmOperation()
        guard let started = try store.beginAlarmOperation(expectedScope: scope, expectedRevision: revision,
                entityID: entityID, action: action), let config = started.config,
              let operation = started.alarmOperation else { return }
        await notify()
        let client = HaClient(config)
        let moved = LockedFlag()   // a reading showed the panel doing something: an Arm is never sent again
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
                    try await widgetSendClassifying({
                        do {
                            try await client.callService(domain: command.domain, service: command.service,
                                entityId: command.entityID, isAuthorized: { isCurrent() && clock.inTime(id: operation.id) })
                        } catch where clock.expiredAtBoundary {
                            throw WidgetNotSent()
                        }
                    }, unknown: {
                        do { try store.markLockSendUncertain(expectedScope: scope, operationID: operation.id) } catch {
                            Self.logger.error("alarm send mark failed: \(error.localizedDescription, privacy: .public)")
                        }
                    })
                },
                observe: { reading in
                    if armMoved(alarmObservation(reading, entityID: entityID)?.state) { moved.set() }
                    guard let accepted = try store.observeAlarmOperation(expectedScope: scope,
                            operationID: operation.id, reading: reading),
                          accepted.alarmRevision == started.alarmRevision else { return }
                    await notify()
                },
                wait: { try await Task.sleep(for: .seconds(2)) })
            switch outcome {
            case .confirmed:
                _ = try store.finishAlarmOperation(expectedScope: scope, operationID: operation.id, error: nil)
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
                _ = try store.finishAlarmOperation(expectedScope: scope, operationID: operation.id,
                    error: "Update interrupted · Refresh to check")
                await notify()
            case .refusedUnconfirmed:
                // HA's 401 and no read that says how it ended (QA-193): it may have started, so "No answer from the
                // alarm · Check again", and no retry sends it again.
                do { try store.markLockSendUncertain(expectedScope: scope, operationID: operation.id) } catch {
                    Self.logger.error("alarm send mark failed: \(error.localizedDescription, privacy: .public)")
                }
                throw HaError("Couldn't confirm · Refresh to check")
            case .rejected, .unconfirmed:
                // Safety monitoring: retry in background if enabled, never after a send whose
                // delivery is unknown (it may have gone through).
                let uncertain = HaConfigStore.context()?.alarmOperation.map { $0.id == operation.id && $0.sendUncertain == true } ?? false
                if alarmSafetyRetryApplies(outcome, action: action, sendUncertain: uncertain,
                                           enabled: HouseFeaturesStore.safetyEnabled) {
                    let awake = CpProcessAwake(reason: "Arm safety retry"), started = moved.value
                    let retry = Task {
                        await safetyRetry(operation, moved: started, scope: scope, config: config, client: client, store: store)
                        awake.end()
                    }
                    awake.onExpiry { retry.cancel() }
                }
                throw HaError(outcome == .rejected ? "Action no longer available · Refresh to check" : "Couldn't confirm · Refresh to check")
            }
        } catch is WidgetNotSent {
            // Its dispatch deadline stopped it before it was sent: "Arm wasn't sent · Check again".
            _ = try store.finishAlarmNotSent(expectedScope: scope, operationID: operation.id)
            await notify()
        } catch {
            let message = error is CancellationError ? "Update interrupted · Refresh to check" : friendlyError(error)
            _ = try store.finishAlarmOperation(expectedScope: scope, operationID: operation.id, error: message)
            await notify()
            throw HaError(message)
        }
    }

    /// Safety alerts (F-59, QA-213): after a failed Arm, at most one more send and exactly one alert
    /// (`runArmSafetyRetry`). The step is over by then, so this asks only whether a newer command took over.
    /// "Couldn't confirm" is with the system first: if iOS stops Hearth meanwhile, that one still comes.
    private static func safetyRetry(_ operation: AlarmOperation, moved: Bool, scope: String, config: HaConfig,
                                    client: HaClient, store: HaStateStore) async {
        let id = operation.id, entityID = operation.entityID, alertID = ArmSafetyText.alertID(operation.id)
        let maySend: @Sendable () -> Bool = {
            armRetryMaySend(HaConfigStore.context(), scope: scope, config: config, operationID: id)
        }
        let early = ArmSafetyText.cantConfirm
        HouseNotify.schedule(id: alertID, title: early.title, body: early.body, after: ArmSafetyText.cantConfirmAfter)
        let ending = await runArmSafetyRetry(entityID: entityID, action: operation.action, moved: moved, maySend: maySend,
            read: { HaStateReading(entityID: entityID, json: try await client.stateJson(entityID), checkedAt: .now) },
            send: { command in
                // Its own dispatch window (N5), from the read that just ended.
                let attempt = WidgetDispatchClock()
                attempt.preflight(ended: .now)
                try await client.callService(domain: command.domain, service: command.service,
                    entityId: command.entityID, isAuthorized: { maySend() && attempt.inTime(id: id) })
            },
            wait: { try await Task.sleep(for: .seconds(2)) })
        logger.notice("arm safety retry ended: \(String(describing: ending), privacy: .public)")
        // iOS took the time back: the scheduled alert says it.
        if ending == .unknown, Task.isCancelled { return }
        HouseNotify.cancel(ids: [alertID])
        if ending == .armed {
            do { try store.clearArmFailure(expectedScope: scope, operationID: id) } catch {
                logger.error("arm retry store write failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        await notify()
        guard armRetryIsOurs(HaConfigStore.context(), scope: scope, config: config, operationID: id),
              let alert = ArmSafetyText.alert(ending, action: operation.action) else { return }
        HouseNotify.postImmediate(id: alertID, title: alert.title, body: alert.body)
    }
}
