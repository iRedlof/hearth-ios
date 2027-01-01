import Foundation
import os
import WidgetKit
import HearthKit

enum AlarmActionRuntime {
    static let logger = Logger(subsystem: "com.rohit.hearth", category: "AlarmAction")

    private static func redraw() async {
        WidgetCenter.shared.reloadTimelines(ofKind: "com.rohit.hearth.alarm")
        await MainActor.run { RefreshSignal.shared.bump() }
    }

    static func perform(scope: String, revision: String, entityID: String, action: String,
                        jammedRetry: Bool = false) async throws {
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
            markRefused(action)
            return
        }
        StepTiming.mark("pending.written", operation.id)
        await MainActor.run { RefreshSignal.shared.bump() }     // the app's own card; the widget is drawn when this returns
        let awake = CpProcessAwake(reason: "Alarm command")
        await alarmStepPerform(endWait: action == AlarmAction.disarm.rawValue ? alarmEndWait : nil, handedOff: { task in awake.onExpiry { task.cancel() } }, step: { signals in
            await run(store: store, started: started, operation: operation, config: config, clock: clock, signals: signals)
            awake.end()
        })
        StepTiming.mark("intent.return", operation.id)
    }

    /// Routines' learning hook: a command that did what it should, once, by whoever wrote its end.
    static func note(_ operation: AlarmOperation) {
        ActionHistoryStore.record(ActionHistoryRecord(timestamp: .now, entityIDs: [operation.entityID],
                                                      sourceKey: "alarm.\(operation.action)"), now: .now)
    }

    /// A tap that sent nothing, for a tap test to tell from one that reached nothing.
    private static func markRefused(_ action: String) {
        guard AlarmAction(rawValue: action) != nil, let context = HaConfigStore.context() else { return }
        if context.alarmOperation?.pending == true {
            StepTiming.mark("key.while-working", action)
        } else if (action == AlarmAction.disarm.rawValue ? context.disarmRests(at: .now) : context.armHold?.holds(at: .now)) == true {
            StepTiming.mark("key.double-tap", action)
        }
    }

    private static func run(store: HaStateStore, started: HaStoreSnapshot, operation: AlarmOperation, config: HaConfig,
                            clock: WidgetDispatchClock, signals: AlarmStepSignals) async {
        let client = HaClient(config), entityID = operation.entityID, scope = started.scope, looks = AlarmStepLooks(operation)
        do {
            let confirmed = try await runAlarmStep(store: store, started: started, operation: operation, clock: clock,
                notices: ArmNotices.keeper, signals: signals, looks: looks.count,
                read: {
                    let read = await fetchHaStateReadings(config, ids: [entityID]) { id in
                        let json = try await client.stateJson(id)
                        guard AlarmState.fromJson(json)?.entityID == id else { throw HaError("Couldn't read the selected device") }
                        return json
                    }
                    if let message = read.errors[entityID] {
                        if !Task.isCancelled {
                            _ = try store.failAlarmOperationRead(expectedScope: scope, operationID: operation.id, message: message)
                        }
                        throw HaError(message)
                    }
                    guard let value = read.readings[entityID] else { throw HaError("Couldn't read the selected device") }
                    return value
                },
                send: { command, isAuthorized in
                    try await client.callService(domain: command.domain, service: command.service,
                                                 entityId: command.entityID, isAuthorized: isAuthorized)
                },
                wait: { try await Task.sleep(for: .seconds(looks.next())) },
                redraw: { await redraw() })
            // Routines' learning hook, only after the record has ended.
            if confirmed { note(operation) }
        } catch {
            // The record's end couldn't be written: it stays pending until a reading or its limit ends it.
            logger.error("alarm step store write failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// The pauses before a step's looks, one after another: a Disarm's (`disarmStepPauses`), or every 2 s for an Arm.
private final class AlarmStepLooks: @unchecked Sendable {
    let count: Int
    private let lock = NSLock()
    private var left: ArraySlice<TimeInterval>
    init(_ operation: AlarmOperation) {
        let pauses = operation.action == AlarmAction.disarm.rawValue ? disarmStepPauses : Array(repeating: 2, count: 10)
        count = pauses.count; left = pauses[...]
    }
    func next() -> TimeInterval { lock.withLock { left.popFirst() ?? 2 } }
}
