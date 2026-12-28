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
                entityID: entityID, action: action, owesNotice: HouseFeaturesStore.safetyEnabled), let config = started.config,
              let operation = started.alarmOperation else {
            if AlarmAction(rawValue: action)?.isArm == true, HaConfigStore.context()?.armHold?.holds(at: .now) == true {
                StepTiming.mark("key.double-tap", action)   // held, nothing sent: a tap test tells it from a tap that reached nothing
            }
            return
        }
        await notify()
        // Before anything is sent: iOS may stop Hearth at any time after this.
        await ArmNotices.keeper.began(operation.id, store: store)
        let refused = LockedFlag()
        let client = HaClient(config)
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
                    // it keeps reading, and Try again doesn't follow it.
                    try await widgetSendClassifying({
                        do {
                            try await client.callService(domain: command.domain, service: command.service,
                                entityId: command.entityID, isAuthorized: { isCurrent() && clock.inTime(id: operation.id) })
                        } catch where clock.expiredAtBoundary {
                            throw WidgetNotSent()
                        } catch {
                            if armRefused(error) { refused.set() }
                            throw error
                        }
                    }, unknown: {
                        do { try store.markLockSendUncertain(expectedScope: scope, operationID: operation.id) } catch {
                            Self.logger.error("alarm send mark failed: \(error.localizedDescription, privacy: .public)")
                        }
                    })
                },
                observe: { reading in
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
                await ArmNotices.keeper.ended(operation.id, .confirmed, store: store)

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
                await ArmNotices.keeper.ended(operation.id, .open, store: store)
            case .rejected, .unconfirmed:
                throw HaError(outcome == .rejected ? "Action no longer available · Refresh to check" : "Couldn't confirm · Refresh to check")
            }
        } catch is WidgetNotSent {
            // Its dispatch deadline stopped it before it was sent: "Arm wasn't sent · Check again".
            _ = try store.finishAlarmNotSent(expectedScope: scope, operationID: operation.id)
            await notify()
            await ArmNotices.keeper.ended(operation.id, .notSent, store: store)
        } catch {
            let message = error is CancellationError ? "Update interrupted · Refresh to check" : friendlyError(error)
            _ = try store.finishAlarmOperation(expectedScope: scope, operationID: operation.id, error: message)
            await notify()
            await ArmNotices.keeper.ended(operation.id, refused.value ? .refused : .open, store: store)
            throw HaError(message)
        }
    }
}
