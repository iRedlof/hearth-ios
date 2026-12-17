import AppIntents
import Foundation
import os
import WidgetKit
import HearthKit

/// The Alarm card's garage button for Open and Stop (`DoorActionPolicy`); Close runs through the
/// ungated `DoorCloseIntent`. Every direct door control uses the account and door-command origin
/// captured by its rendered card.
struct DoorActionIntent: AppIntent {
    static var title: LocalizedStringResource { "Door action" }
    static var isDiscoverable: Bool { false }
    /// Never from a locked phone. A widget can be reachable while the device is locked (Today View);
    /// the default policy would let this run there. Requiring authentication makes iOS ask for the
    /// device to be unlocked first; on an unlocked phone the tap runs as before.
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @Parameter(title: "Entity") var id: String
    @Parameter(title: "Action") var action: String
    @Parameter(title: "Account scope") var scope: String
    @Parameter(title: "Door selection") var revision: String
    @Parameter(title: "Operation being stopped", default: "") var replacingOperation: String

    init() {}
    init(scope: String, revision: String, id: String, action: DoorAction, replacingOperation: String = "") {
        self.scope = scope; self.revision = revision; self.id = id; self.action = action.rawValue
        self.replacingOperation = replacingOperation
    }

    func perform() async throws -> some IntentResult {
        try await DoorActionRuntime.perform(scope: scope, revision: revision, entityID: id, action: action,
            replacingOperation: replacingOperation)
        return .result()
    }
}

/// The garage button's Close: it only secures the house, so (owner ruling) it runs in place with
/// the default policy, no authentication. It performs Close and nothing else.
struct DoorCloseIntent: AppIntent {
    static var title: LocalizedStringResource { "Close garage" }
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Entity") var id: String
    @Parameter(title: "Action") var action: String
    @Parameter(title: "Account scope") var scope: String
    @Parameter(title: "Door selection") var revision: String

    init() {}
    init(scope: String, revision: String, id: String) {
        self.scope = scope; self.revision = revision; self.id = id; self.action = DoorAction.close.rawValue
    }

    func perform() async throws -> some IntentResult {
        guard DoorActionPolicy.ungatedIntentAccepts(action) else { return .result() }
        try await DoorActionRuntime.perform(scope: scope, revision: revision, entityID: id, action: action)
        return .result()
    }
}

/// Check again on the garage row's held line ("No answer from the garage · Check again"): a
/// re-read only, never a send (on a toggle relay a re-send could reverse a moving door). The store
/// marks the hold rechecked; the reload's live read then ends it with HA's own state.
struct DoorCheckAgainIntent: AppIntent {
    static var title: LocalizedStringResource { "Check the garage again" }
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Account scope") var scope: String
    @Parameter(title: "Operation") var operation: String

    init() {}
    init(scope: String, operation: String) { self.scope = scope; self.operation = operation }

    func perform() async throws -> some IntentResult {
        guard !scope.isEmpty, !operation.isEmpty, let store = HaConfigStore.store else { return .result() }
        _ = try store.recheckDoorOperation(expectedScope: scope, operationID: operation)
        RefreshTurnsStore.bump(kind: DoorActionRuntime.kind)
        await MainActor.run { RefreshSignal.shared.bump() }
        return .result()
    }
}

enum DoorActionRuntime {
    /// The garage row lives on the Alarm card.
    static let kind = "com.rohit.hearth.alarm"

    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "GarageStep")

    /// Settles the step in the store; a failed write is logged (the deadline entry and the store's
    /// own expiry still end the step), never silently dropped.
    private static func record(_ write: () throws -> HaStoreSnapshot?) {
        do { _ = try write() } catch {
            logger.error("garage step store write failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func notify() async {
        WidgetCenter.shared.reloadTimelines(ofKind: kind)
        await MainActor.run { RefreshSignal.shared.bump() }
    }

    /// Starts the garage's step and returns as soon as its pending state is written
    /// (`widgetStepPerform`). WidgetKit draws nothing while an intent runs, and its completion
    /// reload is the free one, so that reload draws the ring and "Opening garage…" at once. The
    /// step itself (the live read, the one call, the wait) runs on in this process (an expiring
    /// activity) to HA's answer, which it settles with one reload. If iOS takes the time back
    /// first, the step stays pending: its deadline entry and the next read settle it.
    static func perform(scope: String, revision: String, entityID: String, action: String,
                        replacingOperation: String = "") async throws {
        StepTiming.mark("intent.start")
        guard !scope.isEmpty, !revision.isEmpty, !entityID.isEmpty,
              let store = HaConfigStore.store else { return }
        // The Alarm card's garage is the only door a widget shows a control for. The store's own
        // selection, revision and pending checks still follow; a selection change between this
        // read and theirs rotates the revision this tap carries.
        guard garageCommandTarget(HaConfigStore.context()?.config, entityID: entityID) else { return }
        _ = try store.expireDoorOperation()
        let awake = CpProcessAwake(reason: "Garage command")
        // Write the pending step, hand the step (its live read, its one call, its wait) to its
        // own task, return: no Home Assistant round trip sits between the tap and the ring.
        let begun = try widgetStepPerform(begin: { () throws -> (HaConfig, DoorOperation)? in
            guard let started = try store.beginDoorOperation(expectedScope: scope, expectedRevision: revision,
                    entityID: entityID, action: action,
                    replacingID: replacingOperation.isEmpty ? nil : replacingOperation),
                  let config = started.config, let operation = started.doorOperation else { return nil }
            StepTiming.mark("pending.written", operation.id)
            return (config, operation)
        }, step: { begun in
            await run(store: store, scope: scope, operation: begun.1, config: begun.0, entityID: entityID,
                      action: action, ownedStop: action == DoorAction.stop.rawValue && !replacingOperation.isEmpty)
            awake.end()
        }, handedOff: { task in awake.onExpiry { task.cancel() } })
        guard let begun else {
            awake.end()
            // A tap while this garage's own command runs (KEEP): it sends nothing, and the row
            // says so ("Still moving · wait"), drawn by this intent's own completion reload.
            if action != DoorAction.stop.rawValue {
                record { try store.noteDoorDuplicateTap(expectedScope: scope, entityID: entityID) }
            }
            return
        }
        StepTiming.mark("intent.return", begun.1.id)
    }

    /// The held operation is still this one (no newer garage command took over).
    private static func stillOurs(_ id: String, scope: String) -> Bool {
        guard let current = HaConfigStore.context(), current.scope == scope else { return false }
        return current.doorOperation?.id == id
    }

    private static func run(store: HaStateStore, scope: String, operation: DoorOperation, config: HaConfig,
                            entityID: String, action: String, ownedStop: Bool) async {
        let id = operation.id
        let client = HaClient(config)
        let isCurrent: @Sendable () -> Bool = {
            guard let current = HaConfigStore.context(), current.scope == scope,
                  current.doorActionRevision == operation.actionRevision, haSameConnection(current.config, config),
                  garageCommandTarget(current.config, entityID: entityID),
                  let active = current.doorOperation, active.id == operation.id, active.pending else { return false }
            let age = Date().timeIntervalSince(active.startedAt)
            return age >= 0 && age <= 90
        }
        let seen = StepStateSeen()
        let result: GarageStepResult
        do {
            result = try await runGarageStep(entityID: entityID, action: action, startedAt: operation.startedAt,
                ownedStopTakeover: ownedStop, isCurrent: isCurrent,
                claimDispatch: { try store.claimDoorDispatch(expectedScope: scope, operationID: id) != nil },
                read: {
                    // The executor validates identity/freshness; no cached fallback enters this path.
                    HaStateReading(entityID: entityID, json: try await client.stateJson(entityID), checkedAt: .now)
                },
                send: { command in
                    guard isCurrent() else { throw HaError("Configuration changed · Refresh to check") }
                    StepTiming.mark("ha.call", id)
                    try await client.callService(domain: command.domain, service: command.service,
                        entityId: command.entityID, isAuthorized: isCurrent,
                        serviceGate: store.doorServiceGate(entityID: command.entityID))
                },
                sent: { StepTiming.mark("ha.answered", id) },
                observe: { reading in
                    _ = try store.observeDoorOperation(expectedScope: scope, operationID: id, reading: reading)
                    // A new state from HA redraws the step (its deadline entry is drawn from it).
                    if await seen.changed(doorFromState(reading.json)?.state) { await notify() }
                },
                sleep: { try await Task.sleep(for: .seconds($0)) })
        } catch is CancellationError {
            // iOS took the time back: the step stays pending for its deadline entry and the next
            // reload's check to settle; nothing claims it was interrupted.
            return
        } catch {
            record { try store.finishDoorOperation(expectedScope: scope, operationID: id, error: friendlyError(error)) }
            await notify()
            return
        }
        // HA's own last_changed for the door now: the hold stands until HA reports a change after it.
        let heldSince = (try? store.snapshot())?.readings[entityID].flatMap { doorFromState($0.json)?.since }
        let isStep = WidgetProgressAction(garage: action) != nil
        switch result {
        case .confirmed:
            record { try store.finishGarageStep(expectedScope: scope, operationID: id, outcome: nil, heldSince: nil) }
        case .noAnswer where isStep:
            record { try store.finishGarageStep(expectedScope: scope, operationID: id, outcome: .noAnswer, heldSince: heldSince) }
            if action == DoorAction.close.rawValue {
                // Closing, or no answer to the final read: the safety follow-up is deferred, not dropped.
                await notify()
                await GarageCloseSafety.followUp(store: store, scope: scope, operationID: id, client: client,
                                                 entityID: entityID, isCurrent: { stillOurs(id, scope: scope) })
            }
        case .didntClose:
            // Open, stopped or unchanged at the window: a definite failure, at once.
            record { try store.finishGarageStep(expectedScope: scope, operationID: id, outcome: .wrongEnd, heldSince: heldSince) }
            GarageCloseSafety.notify(.didntClose)
        case .refused where isStep:
            record { try store.finishGarageStep(expectedScope: scope, operationID: id, outcome: .refused, heldSince: heldSince) }
            if action == DoorAction.close.rawValue { GarageCloseSafety.notify(.didntClose) }
        case .refused(let message):
            record { try store.finishDoorOperation(expectedScope: scope, operationID: id, error: message) }
        case .noAnswer:
            record { try store.finishDoorOperation(expectedScope: scope, operationID: id, error: "Couldn't confirm · Refresh to check") }
        case .obsolete:
            record { try store.finishDoorOperation(expectedScope: scope, operationID: id, error: "Update interrupted · Refresh to check") }
        case .rejected:
            record { try store.finishDoorOperation(expectedScope: scope, operationID: id, error: "Action no longer available · Refresh to check") }
        }
        await notify()
    }
}

/// The garage Close's safety follow-up (roadmap "Garage Close at the 60 s window"): the Safety
/// alerts notification for a Close that didn't go through, and the deferred follow-up after a no
/// answer, bounded at `garageCloseFollowUpFor`. The card's own line is the store's (`settle…`).
enum GarageCloseSafety {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "GarageCloseSafety")
    /// How often the follow-up reads while the extension still runs (read-only).
    private static let readEvery: TimeInterval = 10

    static func notify(_ result: GarageCloseFollowUp) {
        guard HouseFeaturesStore.safetyEnabled else { return }
        switch result {
        case .didntClose:
            HouseNotify.postImmediate(id: "safety-garage-close", title: GarageSafetyText.didntClose,
                                      body: GarageSafetyText.didntCloseBody)
        case .unconfirmed:
            HouseNotify.postImmediate(id: "safety-garage-close", title: GarageSafetyText.unconfirmed,
                                      body: GarageSafetyText.unconfirmedBody)
        case .waiting, .closed: break
        }
    }

    /// Applies `result` once (the store decides who applied it) and posts its notification.
    @discardableResult
    static func apply(_ result: GarageCloseFollowUp, store: HaStateStore, scope: String, operationID: String,
                      reading: HaStateReading?, reload: Bool = true) -> Bool {
        do {
            guard try store.settleGarageCloseFollowUp(expectedScope: scope, operationID: operationID,
                                                      result: result, reading: reading) != nil else { return false }
        } catch {
            logger.error("garage close follow-up store write failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        notify(result)
        if reload { WidgetCenter.shared.reloadTimelines(ofKind: DoorActionRuntime.kind) }
        return true
    }

    /// Reads (never sends) until a known state or the bound, while this process runs. If iOS ends
    /// it first, the widget's reads finish the follow-up (`AlarmLiveSnapshot`).
    static func followUp(store: HaStateStore, scope: String, operationID: String, client: HaClient, entityID: String,
                         isCurrent: @escaping @Sendable () -> Bool) async {
        while !Task.isCancelled, isCurrent() {
            guard let operation = HaConfigStore.context()?.doorOperation, operation.id == operationID else { return }
            let reading = try? await HaStateReading(entityID: entityID, json: client.stateJson(entityID), checkedAt: .now)
            guard let result = garageCloseFollowUp(operation, reading: reading, now: .now) else { return }
            if result != .waiting {
                apply(result, store: store, scope: scope, operationID: operationID, reading: reading)
                return
            }
            try? await Task.sleep(for: .seconds(readEvery))
        }
    }
}
