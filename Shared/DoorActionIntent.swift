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
        try await WidgetChange.perform(kind: DoorActionRuntime.kind) { try await change() }
    }

    private func change() async throws -> some IntentResult {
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
        try await WidgetChange.perform(kind: DoorActionRuntime.kind) { try await change() }
    }

    private func change() async throws -> some IntentResult {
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
        try await WidgetChange.perform(kind: DoorActionRuntime.kind) { try await change() }
    }

    private func change() async throws -> some IntentResult {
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
        WidgetReloads.changed(kind: kind)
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
        let clock = WidgetDispatchClock()
        guard !scope.isEmpty, !revision.isEmpty, !entityID.isEmpty,
              let store = HaConfigStore.store else { return }
        // The Alarm card's garage is the only door a widget shows a control for. The store's own
        // selection, revision and pending checks still follow; a selection change between this
        // read and theirs rotates the revision this tap carries.
        guard garageCommandTarget(HaConfigStore.context()?.config, entityID: entityID) else { return }
        _ = try store.expireDoorOperation()
        // An owed "Garage didn't close" is posted before this tap replaces its operation (N4;
        // the store also carries it over).
        GarageCloseSafety.postOwedAlert(store: store, scope: scope)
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
                      action: action, ownedStop: action == DoorAction.stop.rawValue && !replacingOperation.isEmpty,
                      clock: clock)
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
                            entityID: String, action: String, ownedStop: Bool, clock: WidgetDispatchClock) async {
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
        let isClose = action == DoorAction.close.rawValue && WidgetProgressAction(garage: action) != nil
        // A new garage command supersedes an earlier Close's pending alert. A Close's own bound
        // ("Can't confirm the garage closed") is scheduled with the system now, so it comes even if
        // this process does not live that long; a read that finds it closed cancels it.
        await GarageCloseSafety.cancelAllUnconfirmed()
        await GoodnightShared.garageSuperseded(entityID, home: config.baseUrl)
        if isClose { GarageCloseSafety.scheduleUnconfirmed(operation) }
        let result: GarageStepResult
        do {
            result = try await runGarageStep(entityID: entityID, action: action, startedAt: operation.startedAt,
                ownedStopTakeover: ownedStop, isCurrent: isCurrent,
                // The dispatch deadline (F-61): the store's claim before connecting, then again
                // at the request's dispatch boundary (`isAuthorized` below).
                claimDispatch: { preflight in
                    clock.claimed(try store.claimGarageStepDispatch(expectedScope: scope, operationID: id,
                        preflightEnded: preflight, monotonicAge: clock.monotonicAge), preflight: preflight, id: id)
                },
                read: {
                    // The executor validates identity/freshness; no cached fallback enters this path.
                    HaStateReading(entityID: entityID, json: try await client.stateJson(entityID), checkedAt: .now)
                },
                send: { command in
                    guard isCurrent() else { throw HaError("Configuration changed · Refresh to check") }
                    StepTiming.mark("ha.call", id)
                    do {
                        try await client.callService(domain: command.domain, service: command.service,
                            entityId: command.entityID, isAuthorized: { isCurrent() && clock.inTime(id: id) },
                            serviceGate: store.doorServiceGate(entityID: command.entityID))
                    } catch where clock.expiredAtBoundary {
                        // Stopped at its dispatch boundary: never sent ("Open wasn't sent"), N3.
                        throw WidgetNotSent()
                    }
                },
                sent: { StepTiming.mark("ha.answered", id) },
                deliveryUnknown: {
                    StepTiming.mark("ha.unknown", id)
                    record { try store.markGarageSendUncertain(expectedScope: scope, operationID: id); return nil }
                },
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
            // After its one send, an error mid-wait is no answer (Check again), never a retry.
            let sent = GarageCloseSafety.snapshot(store)?.doorOperation.map { $0.id == id && $0.dispatchedAt != nil } ?? true
            if sent, WidgetProgressAction(garage: action) != nil {
                record { try store.finishGarageStep(expectedScope: scope, operationID: id, outcome: .noAnswer, heldSince: nil) }
            } else {
                record { try store.finishDoorOperation(expectedScope: scope, operationID: id,
                                                       error: sent ? "Couldn't confirm · Refresh to check" : friendlyError(error)) }
            }
            await notify()
            return
        }
        // HA's own last_changed for the door now: the hold stands until HA reports a change after it.
        let heldSince = GarageCloseSafety.snapshot(store)?.readings[entityID].flatMap { doorFromState($0.json)?.since }
        let isStep = WidgetProgressAction(garage: action) != nil
        if isClose, garageCloseCancelsUnconfirmed(result) { GarageCloseSafety.cancelUnconfirmed(id) }
        switch result {
        case .confirmed:
            record { try store.finishGarageStep(expectedScope: scope, operationID: id, outcome: nil, heldSince: nil) }
        case .noAnswer where isStep:
            record { try store.finishGarageStep(expectedScope: scope, operationID: id, outcome: .noAnswer, heldSince: heldSince) }
            if isClose {
                // Closing, unread, or delivery unknown: the safety follow-up is deferred, not dropped.
                await notify()
                await GarageCloseSafety.followUp(store: store, scope: scope, operationID: id, client: client,
                                                 entityID: entityID, isCurrent: { stillOurs(id, scope: scope) })
            }
        case .notSent where isStep:
            // Its dispatch deadline passed first (F-62): "Open wasn't sent · Check again". Nothing
            // went, so a Close's scheduled "Can't confirm the garage closed" goes too.
            record { try store.finishGarageStep(expectedScope: scope, operationID: id, outcome: .notSent, heldSince: heldSince) }
        case .notSent:
            record { try store.finishDoorOperation(expectedScope: scope, operationID: id, error: "Couldn't confirm · Refresh to check") }
        case .refusedNotSent where isStep:
            // HA's 401 with the sign-in good (QA-193): "Close wasn't sent", and a Close's alert is owed.
            record { try store.finishGarageStep(expectedScope: scope, operationID: id, outcome: .refusedNotSent, heldSince: heldSince) }
        case .refusedNotSent:
            record { try store.finishDoorOperation(expectedScope: scope, operationID: id, error: HaClientText.notSent) }
        case .refusedUnconfirmed where isStep:
            // The same 401, and the read told nothing: "No answer from the garage", and a Close's alert is owed.
            record { try store.finishGarageStep(expectedScope: scope, operationID: id, outcome: .refusedUnconfirmed, heldSince: heldSince) }
        case .refusedUnconfirmed:
            record { try store.finishDoorOperation(expectedScope: scope, operationID: id, error: "Couldn't confirm · Refresh to check") }
        case .didntClose:
            // Open, stopped or going up at the window: a definite failure; its alert is owed.
            record { try store.finishGarageStep(expectedScope: scope, operationID: id, outcome: .wrongEnd, heldSince: heldSince) }
        case .refused where isStep:
            // HA's own 4xx: a definite refusal; a Close's alert is owed.
            record { try store.finishGarageStep(expectedScope: scope, operationID: id, outcome: .refused, heldSince: heldSince) }
        case .refused(let message):
            record { try store.finishDoorOperation(expectedScope: scope, operationID: id, error: message) }
        case .noAnswer:
            record { try store.finishDoorOperation(expectedScope: scope, operationID: id, error: "Couldn't confirm · Refresh to check") }
        case .obsolete:
            record { try store.finishDoorOperation(expectedScope: scope, operationID: id, error: "Update interrupted · Refresh to check") }
        case .rejected:
            record { try store.finishDoorOperation(expectedScope: scope, operationID: id, error: "Action no longer available · Refresh to check") }
        }
        GarageCloseSafety.postOwedAlert(store: store, scope: scope)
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
    /// A failed read is tried once more this soon, then the next round waits `readEvery`.
    private static let retryAfter: TimeInterval = 1
    private static let unconfirmedPrefix = "safety-garage-close-unconfirmed-"

    /// The store's record, or nil with the failure logged (callers have a fallback for nil).
    static func snapshot(_ store: HaStateStore) -> HaStoreSnapshot? {
        do { return try store.snapshot() } catch {
            logger.error("garage store read failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Schedules "Can't confirm the garage closed · Check again" for this Close's bound (the
    /// window + 2 min), with the system: it needs no process alive then (#222 review I4).
    static func scheduleUnconfirmed(_ operation: DoorOperation) {
        guard HouseFeaturesStore.safetyEnabled, let at = garageCloseUnconfirmedAt(operation) else { return }
        let after = at.timeIntervalSinceNow
        guard after > 0 else { return }
        HouseNotify.schedule(id: unconfirmedPrefix + operation.id, title: GarageSafetyText.unconfirmed,
                             body: GarageSafetyText.unconfirmedBody, after: after)
    }

    static func cancelAllUnconfirmed() async { await HouseNotify.cancelAll(prefix: unconfirmedPrefix) }

    /// A read found the garage closed, or its definite failure was posted: the bound's alert goes.
    static func cancelUnconfirmed(_ operationID: String) {
        HouseNotify.cancel(ids: [unconfirmedPrefix + operationID])
    }

    /// Posts a Close's owed "Garage didn't close" once (`takeGarageCloseAlert`), from whichever
    /// path ended it: the step's own wait, the widget's read, the store's expiry, the follow-up.
    static func postOwedAlert(store: HaStateStore, scope: String) {
        let owing: String?
        do { owing = try store.takeGarageCloseAlert(expectedScope: scope) } catch {
            logger.error("garage close alert store write failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        guard let owing else { return }
        // Only the owing Close's scheduled "Can't confirm", never a newer Close's (R2).
        cancelUnconfirmed(owing)
        guard HouseFeaturesStore.safetyEnabled else { return }
        HouseNotify.postImmediate(id: GarageSafetyText.didntCloseID, title: GarageSafetyText.didntClose,
                                  body: GarageSafetyText.didntCloseBody)
    }

    /// Applies a follow-up `result` once (the store decides who applied it), then its alert: a
    /// later open read owes "Garage didn't close"; a closed one cancels the bound's alert. The
    /// bound's own "Can't confirm" is the scheduled notification, never posted twice from here.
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
        if result == .closed { cancelUnconfirmed(operationID) }
        postOwedAlert(store: store, scope: scope)
        if reload { WidgetReloads.changed(kind: DoorActionRuntime.kind) }
        return true
    }

    /// One read of the garage; a failure is logged and tried once more after a moment.
    private static func read(_ client: HaClient, entityID: String) async -> HaStateReading? {
        for attempt in 0..<2 {
            do {
                return HaStateReading(entityID: entityID, json: try await client.stateJson(entityID), checkedAt: .now)
            } catch {
                logger.notice("garage follow-up read failed (attempt \(attempt + 1, privacy: .public)): \(friendlyError(error), privacy: .public)")
                if attempt == 0 { try? await Task.sleep(for: .seconds(retryAfter)) }   // a cancelled sleep ends the loop below
            }
        }
        return nil
    }

    /// Reads (never sends) until a known state or the bound, while this process runs. If iOS ends
    /// it first, the widget's reads finish the follow-up (`AlarmLiveSnapshot`) and the bound's
    /// alert is already scheduled.
    static func followUp(store: HaStateStore, scope: String, operationID: String, client: HaClient, entityID: String,
                         isCurrent: @escaping @Sendable () -> Bool) async {
        while !Task.isCancelled, isCurrent() {
            guard let operation = HaConfigStore.context()?.doorOperation, operation.id == operationID else { return }
            let reading = await read(client, entityID: entityID)
            guard let result = garageCloseFollowUp(operation, reading: reading, now: .now) else { return }
            if result != .waiting {
                apply(result, store: store, scope: scope, operationID: operationID, reading: reading)
                return
            }
            do { try await Task.sleep(for: .seconds(readEvery)) } catch { return }   // cancelled: iOS took the time back
        }
    }
}
