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
        let disarm = action == AlarmAction.disarm.rawValue ? GoodnightShared.disarm(store, entityID: entityID, home: config.baseUrl) : nil
        if let disarm { await disarm.began() } else { await GoodnightShared.superseded() }
        await notify()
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
                                })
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
                    disarm?.saw(reading)
                    guard let accepted = try store.observeAlarmOperation(expectedScope: scope,
                            operationID: operation.id, reading: reading),
                          accepted.alarmRevision == started.alarmRevision else { return }
                    await notify()
                },
                wait: { try await Task.sleep(for: .seconds(2)) }, lateArm: lateArm)
            switch outcome {
            case .confirmed:
                await disarm?.ended(confirmed: true)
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
                await disarm?.ended(confirmed: false)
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
                                           enabled: HouseFeaturesStore.safetyEnabled) {
                    Task {
                        await safetyRetry(config: config, entityID: entityID, action: action, scope: scope, isCurrent: isCurrent)
                    }
                }
                throw HaError(outcome == .rejected ? "Action no longer available · Refresh to check" : "Couldn't confirm · Refresh to check")
            }
        } catch is WidgetNotSent {
            // Its dispatch deadline stopped it before it was sent: "Arm wasn't sent · Check again".
            await disarm?.ended(confirmed: false)
            _ = try store.finishAlarmNotSent(expectedScope: scope, operationID: operation.id)
            await notify()
        } catch {
            await disarm?.ended(confirmed: false)
            let message = error is CancellationError ? "Update interrupted · Refresh to check" : friendlyError(error)
            _ = try store.finishAlarmOperation(expectedScope: scope, operationID: operation.id, error: message)
            await notify()
            throw HaError(message)
        }
    }

    /// Safety monitoring: retry alarm/lock action with monitorWithRetry and post notification on final failure.
    ///
    /// This is called in a background Task when safety alerts are enabled and the first attempt
    /// returns .unconfirmed or .rejected. It's purely additive — the original error is still thrown
    /// to the UI, but we do one more retry in the background and notify if it still fails.
    ///
    /// - Parameters:
    ///   - config: Home Assistant config
    ///   - entityID: Entity to control
    ///   - action: Action to perform (e.g., "lock", "armHome")
    ///   - scope: Config scope for validation
    ///   - isCurrent: Closure to check if the operation is still valid
    private static func safetyRetry(config: HaConfig, entityID: String, action: String,
                                   scope: String, isCurrent: @Sendable @escaping () -> Bool) async {
        // F-63: never a disarm (nor an unlock) without the user's own authenticated tap.
        guard AlarmAction(rawValue: action)?.isArm == true else { return }
        let client = HaClient(config)
        let executor = AlarmActionExecutor(
            config: config,
            client: client,
            entityID: entityID,
            action: action,
            isCurrent: isCurrent
        )

        await monitorWithRetry(executor) {
            // Final failure: post safety notification (only if still current)
            guard isCurrent() else { return }
            let deviceName = friendlyDeviceName(entityID: entityID)
            let targetState = friendlyTargetState(action: action)
            let title = "\(deviceName) won't \(targetState)"
            let body = "Tap to check"
            HouseNotify.postImmediate(
                id: "safety-\(entityID)-\(action)",
                title: title,
                body: body
            )
        }
    }

    private static func friendlyDeviceName(entityID: String) -> String {
        if entityID.hasPrefix("lock.") {
            let name = entityID.dropFirst("lock.".count)
            return name.replacingOccurrences(of: "_", with: " ").capitalized
        }
        if entityID.hasPrefix("alarm_control_panel.") {
            return "Home alarm"
        }
        return "Device"
    }

    private static func friendlyTargetState(action: String) -> String {
        switch action {
        case "lock": return "lock"
        case "unlock": return "unlock"
        case "armHome": return "arm (Home)"
        case "armAway": return "arm (Away)"
        case "armNight": return "arm (Night)"
        default: return "update"
        }
    }
}

/// ActionExecutor implementation for alarm/lock actions.
/// Used by safety monitoring to retry failed actions.
private struct AlarmActionExecutor: ActionExecutor {
    let config: HaConfig
    let client: HaClient
    let entityID: String
    let action: String
    let isCurrent: @Sendable () -> Bool
    /// A retry send whose delivery is unknown (timeout, lost connection, 5xx) ends the retries:
    /// it may have gone through, so no second send follows it. Nor does one follow a 401 (QA-193).
    let sendsEnded = LockedFlag()

    func execute() async throws {
        guard !sendsEnded.value else { return }
        // Each retry attempt has its own dispatch window (N5).
        let attempt = WidgetDispatchClock()
        // Execute and verify are combined in executeAlarmAction, so we just call it
        // with a short retry count (1 attempt) and discard the result here (`try?`: the outcome is
        // judged by verify(), and monitorWithRetry treats a thrown execute as "verify anyway").
        // The actual verification happens in verify().
        _ = try? await executeAlarmAction(
            entityID: entityID,
            action: action,
            isCurrent: isCurrent,
            read: { try await readState() },
            send: { command in
                attempt.preflight(ended: .now)
                guard isCurrent(), attempt.inTime(id: entityID) else { throw WidgetNotSent() }
                try await widgetSendClassifying({
                    do {
                        try await client.callService(domain: command.domain, service: command.service,
                            entityId: command.entityID, isAuthorized: { isCurrent() && attempt.inTime(id: entityID) })
                    } catch where widgetSendFailure(error) == .refusedNotSent {
                        sendsEnded.set()
                        throw error
                    }
                }, unknown: { sendsEnded.set() })
            },
            wait: { try await Task.sleep(for: .seconds(2)) },
            confirmationAttempts: 1
        )
    }

    func verify() async throws -> Bool {
        // Read the current state and check if it matches the target
        let reading = try await readState()
        guard let state = alarmObservation(reading, entityID: entityID) else { return false }

        // Determine the target state for this action
        if entityID.hasPrefix("alarm_control_panel."), let alarmAction = AlarmAction(rawValue: action) {
            return state.state == alarmAction.target
        }
        if entityID.hasPrefix("lock."), let lockAction = LockAction(rawValue: action) {
            return state.state == lockAction.target
        }
        return false
    }

    private func readState() async throws -> HaStateReading {
        let read = await fetchHaStateReadings(config, ids: [entityID]) { id in
            let json = try await client.stateJson(id)
            guard AlarmState.fromJson(json)?.entityID == id else {
                throw HaError("Couldn't read the selected device")
            }
            return json
        }
        if let message = read.errors[entityID] {
            throw HaError(message)
        }
        guard let value = read.readings[entityID] else {
            throw HaError("Couldn't read the selected device")
        }
        return value
    }
}
