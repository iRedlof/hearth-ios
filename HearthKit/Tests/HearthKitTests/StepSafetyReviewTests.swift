import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#endif
@testable import HearthKit

/// The #222 safety review's findings (8b60b55), each pinned on the fake HA's virtual clock:
/// the dispatch deadline (C1), delivery-unknown is not a refusal (C2), only readings after the
/// send decide (I1), a Close's alert posted once from any path (I2), the Safety retry's mark and
/// claims (I3), the scheduled bound (I4), no file lock across the network (I5), `opening` (M1).
@Suite("Step safety review: late sends, unknown delivery, honest endings")
struct StepSafetyReviewTests {
    private static let tap = Date(timeIntervalSince1970: 50_000)
    private let config = HaConfig(baseUrl: "https://home.example", token: "fixture",
        entityId: "alarm_control_panel.home", lockId: "lock.front", lockName: "Front Door",
        doorIdsJson: "[]", doorsChosen: true, garageId: "cover.garage")

    private func store() throws -> HaStateStore {
        let store = HaStateStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                 initialConfig: config, initialScope: "scope")
        func reading(_ id: String, _ state: String, _ attributes: String) -> HaStateReading {
            HaStateReading(entityID: id, json: #"{"entity_id":"\#(id)","state":"\#(state)","attributes":\#(attributes)}"#,
                           checkedAt: Self.tap.addingTimeInterval(-5))
        }
        _ = try store.merge(["alarm_control_panel.home": reading("alarm_control_panel.home", "disarmed", #"{"supported_features":3}"#),
                             "lock.front": reading("lock.front", "unlocked", "{}"),
                             "cover.garage": reading("cover.garage", "open", #"{"device_class":"garage","supported_features":11}"#)],
                            expectedScope: "scope")
        return store
    }
    private func beginGarage(_ store: HaStateStore, _ action: String, at: Date = Self.tap) throws -> DoorOperation {
        let context = try store.snapshot()
        return try #require(try store.beginDoorOperation(expectedScope: "scope", expectedRevision: context.doorActionRevision,
            entityID: "cover.garage", action: action, now: at)?.doorOperation)
    }
    private func beginLock(_ store: HaStateStore, _ action: String = "lock", jammedRetry: Bool = false,
                           at: Date = Self.tap) throws -> AlarmOperation? {
        let context = try store.snapshot()
        return try store.beginAlarmOperation(expectedScope: "scope", expectedRevision: context.alarmRevision,
            entityID: "lock.front", action: action, jammedRetry: jammedRetry, now: at)?.alarmOperation
    }
    private func garageRun(_ ha: ProgressFakeHa, _ action: String,
                           claim: @escaping @Sendable (Date) throws -> WidgetDispatchClaim = { _ in .claimed })
        async throws -> GarageStepResult {
        try await runGarageStep(entityID: ha.entityID, action: action, startedAt: ha.start, isCurrent: { true },
            claimDispatch: claim, read: { try ha.reading() }, send: { try ha.send($0.service) },
            sleep: { ha.advance($0) }, now: { ha.now })
    }

    // MARK: C1 — dispatch deadline

    // MARK: F-61 — within 5 s of the preflight, never later than 15 s after the tap

    @Test("F-61: an 8 s preflight read (a cold start over remote access) still sends")
    func slowPreflightStillSends() async throws {
        let store = try store()
        let operation = try beginGarage(store, "close")
        let ha = ProgressFakeHa(entityID: "cover.garage", initial: "open", start: Self.tap)
        ha.onSend = { _ in [(0.3, "closing"), (20, "closed")] }
        let result = try await runGarageStep(entityID: ha.entityID, action: "close", startedAt: Self.tap, isCurrent: { true },
            claimDispatch: { preflight in
                try store.claimGarageStepDispatch(expectedScope: "scope", operationID: operation.id, now: ha.now,
                                                  preflightEnded: preflight)
            },
            read: { ha.advance(8); return try ha.reading() },   // the preflight takes 8 s; later reads too
            send: { try ha.send($0.service) }, sleep: { ha.advance($0) }, now: { ha.now })
        #expect(ha.sends == ["close_cover"])
        #expect(result == .confirmed)
    }

    @Test("F-61: a tap 16 s ago never sends; 5 s after the preflight is the other limit")
    func hardCapAndPreflightLimit() {
        let tap = Self.tap
        #expect(widgetDispatchExpiry(tap: tap, preflightEnded: tap.addingTimeInterval(1), now: tap.addingTimeInterval(16)) == .hardCap)
        #expect(widgetDispatchExpiry(tap: tap, preflightEnded: tap.addingTimeInterval(8), now: tap.addingTimeInterval(8.2)) == nil)
        #expect(widgetDispatchExpiry(tap: tap, preflightEnded: tap.addingTimeInterval(2), now: tap.addingTimeInterval(7.5)) == .afterPreflight)
        #expect(widgetDispatchExpiry(tap: tap, preflightEnded: tap.addingTimeInterval(14), now: tap.addingTimeInterval(14.9)) == nil)
        #expect(widgetDispatchExpiry(tap: tap, preflightEnded: tap.addingTimeInterval(14), now: tap.addingTimeInterval(15.1)) == .hardCap)
    }

    @Test("F-61: clock skew: on a wall clock an age outside −1 s..15 s is expired; a monotonic age decides when there is one")
    func clockSkew() {
        let tap = Self.tap
        #expect(widgetDispatchExpiry(tap: tap, preflightEnded: nil, now: tap.addingTimeInterval(-0.9)) == nil)
        #expect(widgetDispatchExpiry(tap: tap, preflightEnded: nil, now: tap.addingTimeInterval(-1.5)) == .clockSkew)
        #expect(widgetDispatchExpiry(tap: tap, preflightEnded: nil, now: tap.addingTimeInterval(14.9)) == nil)
        #expect(widgetDispatchExpiry(tap: tap, preflightEnded: nil, now: tap.addingTimeInterval(15.1)) == .hardCap)
        // The wall clock jumped (back 2 s, or ahead 30 s) but the monotonic age says 1 s: it sends.
        #expect(widgetDispatchExpiry(tap: tap, preflightEnded: nil, now: tap.addingTimeInterval(-2), monotonicAge: 1) == nil)
        #expect(widgetDispatchExpiry(tap: tap, preflightEnded: nil, now: tap.addingTimeInterval(30), monotonicAge: 1) == nil)
        #expect(widgetDispatchExpiry(tap: tap, preflightEnded: nil, now: tap.addingTimeInterval(2), monotonicAge: 16) == .hardCap)
    }

    @Test("C1: a garage send resumed at 45 s (a frozen extension woke) is refused by the store and sends nothing")
    func lateGarageSendNeverGoes() async throws {
        let store = try store()
        let operation = try beginGarage(store, "close")
        let ha = ProgressFakeHa(entityID: "cover.garage", initial: "open", start: Self.tap)
        ha.advance(45)   // the extension was frozen after the tap
        let result = try await garageRun(ha, "close") { preflight in
            try store.claimGarageStepDispatch(expectedScope: "scope", operationID: operation.id, now: ha.now,
                                              preflightEnded: preflight)
        }
        #expect(result == .notSent)
        #expect(ha.sends.isEmpty)
        #expect(try store.snapshot().doorOperation?.dispatchedAt == nil)
        // Within 5 s it is claimed once, and only once.
        let fresh = try store.claimGarageStepDispatch(expectedScope: "scope", operationID: operation.id, now: Self.tap.addingTimeInterval(4))
        #expect(fresh == .claimed)
        #expect(try store.claimGarageStepDispatch(expectedScope: "scope", operationID: operation.id,
                                                  now: Self.tap.addingTimeInterval(4.5)) == .notCurrent)
    }

    @Test("C1/F-62: an Unlock resumed at 45 s sends nothing and reads Unlock wasn't sent, never no answer")
    func lateUnlockNeverGoes() async throws {
        let store = try store()
        let operation = try #require(try beginLock(store, "unlock"))
        let ha = ProgressFakeHa(entityID: "lock.front", initial: "locked", start: Self.tap)
        ha.advance(45)
        let result = try await runLockStep(entityID: "lock.front", action: "unlock", startedAt: Self.tap, isCurrent: { true },
            claimDispatch: { _ in try store.claimLockStepDispatch(expectedScope: "scope", operationID: operation.id, now: ha.now) },
            read: { try ha.reading() }, send: { try ha.send($0.service) }, sleep: { ha.advance($0) }, now: { ha.now })
        guard case .held(.notSent, _, false) = result else { Issue.record("not 'wasn't sent': \(result)"); return }
        #expect(ha.sends.isEmpty)
        #expect(widgetHeldLine(.unlock, .notSent).forms == ["Unlock wasn't sent · Check again", "Unlock wasn't sent", "Not sent"])
    }

    @Test("M3: the jammed Unlock window is checked again at send time, by the same claim")
    func jammedWindowAtSendTime() throws {
        let store = try store()
        let first = try #require(try beginLock(store, "unlock"))
        let end = Self.tap.addingTimeInterval(30)
        _ = try store.finishLockStep(expectedScope: "scope", operationID: first.id, outcome: .jammed, heldSince: nil, now: end)
        // Tapped 28 s after the failure (inside the window), sent 3 s later (outside it): never sent.
        let retry = try #require(try beginLock(store, "unlock", jammedRetry: true, at: end.addingTimeInterval(28)))
        #expect(retry.jammedRetryUntil == end.addingTimeInterval(30))
        #expect(try store.claimLockStepDispatch(expectedScope: "scope", operationID: retry.id,
                                                now: end.addingTimeInterval(31)) == .late(nil))
    }

    // MARK: C2 — delivery unknown is not a refusal

    @Test("C2: a timeout, a lost connection or a 504 on Open: keeps reading, ends no answer, never Didn't open", arguments: [
        URLError(.timedOut) as Error, URLError(.networkConnectionLost) as Error, HaError("Home Assistant replied 504", code: 504) as Error,
    ])
    func unknownDeliveryIsNoAnswer(_ failure: Error) async throws {
        let ha = ProgressFakeHa(entityID: "cover.stuck_garage", initial: "closed")
        ha.sendError = failure
        ha.sendErrorAppliesNot = true   // it never arrived: the door stays shut
        #expect(try await garageRun(ha, "open") == .noAnswer)
        #expect(ha.sends == ["open_cover"])
        #expect(ha.reads.count > 10)   // it kept reading the whole window
        #expect(widgetSendFailure(failure) == .deliveryUnknown)
        #expect(widgetHeldLine(.garageOpen, .noAnswer).key == .checkAgain)
    }

    @Test("C2: a send of unknown delivery that reached HA still confirms on HA's open")
    func unknownDeliveryThatArrived() async throws {
        let ha = ProgressFakeHa(entityID: "cover.slow_garage", initial: "closed")
        ha.sendError = URLError(.timedOut)
        ha.onSend = { _ in [(0.3, "opening"), (25, "open")] }
        #expect(try await garageRun(ha, "open") == .confirmed)
        #expect(ha.sends == ["open_cover"])
    }

    @Test("C2: a Close of unknown delivery still open at the window is no answer, never Garage didn't close · Try again")
    func unknownCloseStaysNoAnswer() async throws {
        let ha = ProgressFakeHa(entityID: "cover.garage", initial: "open")
        ha.sendError = HaError("Home Assistant replied 502", code: 502)
        ha.sendErrorAppliesNot = true
        #expect(try await garageRun(ha, "close") == .noAnswer)
        #expect(garageWindowOutcome(.garageClose, reading: try ha.reading(), entityID: "cover.garage",
                                    dispatchedAt: ha.start, sendUncertain: true) == .noAnswer)
    }

    @Test("C2: only HA's 4xx is a refusal")
    func onlyFourXXRefuses() {
        #expect(widgetSendFailure(HaError("Home Assistant replied 400", code: 400)) == .refused("Home Assistant replied 400"))
        #expect(widgetSendFailure(HaError("Signed out: sign in again", code: 401)) == .refused("Signed out: sign in again"))
        #expect(widgetSendFailure(HaError("Home Assistant replied 500", code: 500)) == .deliveryUnknown)
        #expect(widgetSendFailure(HaError("Can't reach home")) == .deliveryUnknown)
        #expect(widgetSendFailure(URLError(.cannotConnectToHost)) == .deliveryUnknown)
    }

    @Test("C2: a lock send of unknown delivery that jams is held jammed but marked uncertain; F-59 never starts on it")
    func unknownLockNoSafetyRetry() async throws {
        let ha = ProgressFakeHa(entityID: "lock.front", initial: "unlocked")
        ha.sendError = URLError(.networkConnectionLost)
        ha.onSend = { _ in [(0.3, "locking"), (2, "jammed")] }
        let result = try await runLockStep(entityID: "lock.front", action: "lock", startedAt: ha.start, isCurrent: { true },
            read: { try ha.reading() }, send: { try ha.send($0.service) }, sleep: { ha.advance($0) }, now: { ha.now })
        guard case .held(.jammed, _, true) = result else { Issue.record("not uncertain jammed: \(result)"); return }
        // The store refuses to begin a Safety retry on an uncertain send.
        let store = try store()
        let operation = try #require(try beginLock(store))
        _ = try store.claimLockStepDispatch(expectedScope: "scope", operationID: operation.id, now: Self.tap)
        try store.markLockSendUncertain(expectedScope: "scope", operationID: operation.id)
        _ = try store.finishLockStep(expectedScope: "scope", operationID: operation.id, outcome: .jammed, heldSince: nil,
                                     now: Self.tap.addingTimeInterval(30))
        #expect(try store.beginLockSafetyRetry(expectedScope: "scope", operationID: operation.id) == false)
    }

    // MARK: I1 — only readings after the send

    @Test("I1: a reading from before the send never decides the ending")
    func readingsBeforeTheSendDoNotCount() {
        let sent = Self.tap.addingTimeInterval(1)
        let before = HaStateReading(entityID: "lock.front", json: #"{"entity_id":"lock.front","state":"jammed"}"#,
                                    checkedAt: Self.tap.addingTimeInterval(0.5))
        #expect(lockWindowOutcome(.lock, reading: before, entityID: "lock.front", dispatchedAt: sent) == .noAnswer)
        #expect(lockWindowOutcome(.lock, reading: before, entityID: "lock.front", dispatchedAt: nil) == .noAnswer)
        let open = HaStateReading(entityID: "cover.garage",
            json: #"{"entity_id":"cover.garage","state":"open","attributes":{"device_class":"garage","supported_features":11}}"#,
            checkedAt: Self.tap.addingTimeInterval(0.5))
        #expect(garageWindowOutcome(.garageClose, reading: open, entityID: "cover.garage", dispatchedAt: sent) == .noAnswer)
    }

    // MARK: I2 — a Close's alert, once, from any path

    @Test("I2: the store's expiry ends a Close open after its send as Garage didn't close and owes the alert, taken once")
    func expiryOwesTheAlertOnce() throws {
        let store = try store()
        let operation = try beginGarage(store, "close")
        #expect(try store.claimGarageStepDispatch(expectedScope: "scope", operationID: operation.id,
                                                  now: Self.tap.addingTimeInterval(0.4)) == .claimed)
        _ = try store.observeDoorOperation(expectedScope: "scope", operationID: operation.id, reading: HaStateReading(
            entityID: "cover.garage",
            json: #"{"entity_id":"cover.garage","state":"open","attributes":{"device_class":"garage","supported_features":11}}"#,
            checkedAt: Self.tap.addingTimeInterval(50)))
        let expired = try store.expireDoorOperation(now: Self.tap.addingTimeInterval(62))
        #expect(expired.doorOperation?.outcome == .wrongEnd)
        #expect(try store.takeGarageCloseAlert(expectedScope: "scope"))
        #expect(try store.takeGarageCloseAlert(expectedScope: "scope") == false)
    }

    @Test("I2: a 4xx-refused Close owes the alert; a no answer defers it instead")
    func refusedCloseOwesTheAlert() throws {
        let store = try store()
        let refused = try beginGarage(store, "close")
        _ = try store.finishGarageStep(expectedScope: "scope", operationID: refused.id, outcome: .refused, heldSince: nil,
                                       now: Self.tap.addingTimeInterval(1))
        #expect(try store.takeGarageCloseAlert(expectedScope: "scope"))
        let unanswered = try beginGarage(store, "close", at: Self.tap.addingTimeInterval(10))
        let ended = try store.finishGarageStep(expectedScope: "scope", operationID: unanswered.id, outcome: .noAnswer,
                                               heldSince: nil, now: Self.tap.addingTimeInterval(70))
        #expect(ended?.doorOperation?.followUpUntil != nil)
        #expect(try store.takeGarageCloseAlert(expectedScope: "scope") == false)
    }

    // MARK: I3 — the Safety retry's mark

    @Test("I3: while the Safety retry runs the card reads Still locking, refuses taps, and each send is claimed")
    func retryMarkRefusesTaps() throws {
        let store = try store()
        let operation = try #require(try beginLock(store))
        _ = try store.claimLockStepDispatch(expectedScope: "scope", operationID: operation.id, now: Self.tap)
        _ = try store.finishLockStep(expectedScope: "scope", operationID: operation.id, outcome: .wrongEnd, heldSince: nil,
                                     now: Self.tap.addingTimeInterval(30))
        #expect(try store.beginLockSafetyRetry(expectedScope: "scope", operationID: operation.id))
        #expect(try store.beginLockSafetyRetry(expectedScope: "scope", operationID: operation.id) == false)
        let card = alarmStoredSnapshot(try store.snapshot(), now: Self.tap.addingTimeInterval(31))
        #expect(card.lockHeld?.forms == ["Still locking"])
        #expect(card.lockHeld?.key == .busy)
        #expect(card.alarmKeyTitle(for: "lock") == "Still locking")
        #expect(try beginLock(store, at: Self.tap.addingTimeInterval(32)) == nil)   // Try again refused meanwhile
        #expect(try store.claimLockSafetyRetrySend(expectedScope: "scope", operationID: operation.id))
        try store.endLockSafetyRetry(expectedScope: "scope", operationID: operation.id, locked: true)
        #expect(try store.snapshot().alarmOperation == nil)   // Locked: the held line goes
        #expect(try store.claimLockSafetyRetrySend(expectedScope: "scope", operationID: operation.id) == false)
    }

    @Test("I3: never on Unlock, never after no answer")
    func retryOnlyAfterADefiniteLockFailure() throws {
        let store = try store()
        let unlock = try #require(try beginLock(store, "unlock"))
        _ = try store.finishLockStep(expectedScope: "scope", operationID: unlock.id, outcome: .refused, heldSince: nil,
                                     now: Self.tap.addingTimeInterval(1))
        #expect(try store.beginLockSafetyRetry(expectedScope: "scope", operationID: unlock.id) == false)
        let lock = try #require(try beginLock(store, at: Self.tap.addingTimeInterval(5)))
        _ = try store.finishLockStep(expectedScope: "scope", operationID: lock.id, outcome: .noAnswer, heldSince: nil,
                                     now: Self.tap.addingTimeInterval(35))
        #expect(try store.beginLockSafetyRetry(expectedScope: "scope", operationID: lock.id) == false)
    }

    // MARK: I4, M1, I5

    @Test("I4: a Close's Can't confirm is due at its window + 2 min from the tap; an Open has none")
    func unconfirmedIsScheduledFromTheTap() {
        let close = DoorOperation(entityID: "cover.garage", action: "close", startedAt: Self.tap)
        #expect(garageCloseUnconfirmedAt(close) == Self.tap.addingTimeInterval(180))
        #expect(garageCloseUnconfirmedAt(DoorOperation(entityID: "cover.garage", action: "open", startedAt: Self.tap)) == nil)
    }

    @Test("M1: a Close whose final read at 60 s is opening is not closed: Garage didn't close")
    func openingAtTheWindowIsNotClosed() async throws {
        let ha = ProgressFakeHa(entityID: "cover.garage", initial: "open")
        ha.onSend = { _ in [(0.3, "closing"), (20, "opening")] }
        #expect(try await garageRun(ha, "close") == .didntClose)
    }

    @Test("I5: the door gate's file lock is free while the request is in flight")
    func gateHoldsNoLockAcrossTheCall() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let gate = HaDoorServiceGate(directory: directory, entityID: "cover.garage")
        let freeDuringCall = try await gate.dispatch(isAuthorized: { true }) { () -> Bool in
            let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            guard let lockFile = files.first(where: { $0.hasSuffix(".dispatch.lock") }) else { return false }
            let descriptor = open(directory.appendingPathComponent(lockFile).path, O_RDWR)
            defer { close(descriptor) }
            let free = flock(descriptor, LOCK_EX | LOCK_NB) == 0
            if free { flock(descriptor, LOCK_UN) }
            return free
        }
        #expect(freeDuringCall)
    }

    // MARK: P1 — the existing paths (released code)

    @Test("P1: Arm/Disarm's send of unknown delivery keeps reading (one send), and a 4xx still throws")
    func existingAlarmPathKeepsReading() async throws {
        let ha = ProgressFakeHa(entityID: "alarm_control_panel.home", initial: "disarmed")
        ha.sendError = URLError(.timedOut)
        ha.sendErrorAppliesNot = true
        let marked = SafetyAlertCount()
        let panel: @Sendable () throws -> HaStateReading = {
            let base = try ha.reading()
            return HaStateReading(entityID: base.entityID,
                json: base.json.replacingOccurrences(of: #""attributes":{"friendly_name":"Front Door"}"#,
                                                     with: #""attributes":{"supported_features":3}"#),
                checkedAt: base.checkedAt)
        }
        let result = try await executeAlarmAction(entityID: ha.entityID, action: "armAway", isCurrent: { true },
            read: { try panel() },
            send: { command in try await widgetSendClassifying({ try ha.send(command.service) }, unknown: { marked.bump() }) },
            wait: { ha.advance(2) })
        #expect(result == .unconfirmed)
        #expect(ha.sends == ["alarm_arm_away"])
        #expect(marked.value == 1)
        // Safety monitoring's background retry never follows a send of unknown delivery.
        #expect(alarmSafetyRetryApplies(.unconfirmed, action: "armAway", sendUncertain: true, enabled: true) == false)
        #expect(alarmSafetyRetryApplies(.unconfirmed, action: "armAway", sendUncertain: false, enabled: true))
        let refused = ProgressFakeHa(entityID: "alarm_control_panel.home", initial: "disarmed")
        refused.refuse = "Home Assistant replied 400"
        await #expect(throws: HaError.self) {
            try await widgetSendClassifying({ try refused.send("alarm_arm_away") }, unknown: {})
        }
    }

    @Test("P1: an Arm whose send's delivery is unknown reads No answer with Check again, never Try again or Didn't arm")
    func existingAlarmKeyIsCheckAgain() {
        var snapshot = AlarmSnapshot.sample
        snapshot.entityID = "alarm_control_panel.home"
        var operation = AlarmOperation(entityID: "alarm_control_panel.home", action: "armAway", startedAt: Self.tap,
                                       error: "Couldn't confirm · Refresh to check")
        operation.sendUncertain = true
        let card = alarmApplyingOperation(snapshot, operation)
        #expect(card.alarmKeyTitle(for: "armAway") == AlarmKeyText.checkAgain)
        #expect(card.commandFeedback == alarmNoAnswer)
        operation.sendUncertain = nil
        #expect(alarmApplyingOperation(snapshot, operation).alarmKeyTitle(for: "armAway") == AlarmKeyText.tryAgain)
    }

    @Test("P1: a garage command that was never confirmed advises a re-read, never try again")
    func existingGarageNoticeNeverSaysTryAgain() {
        let reading = HaStateReading(entityID: "cover.garage",
            json: #"{"entity_id":"cover.garage","state":"open","attributes":{"device_class":"garage","supported_features":11}}"#,
            checkedAt: Self.tap)
        let row = alarmGarageRow(entityID: "cover.garage", reading: reading, error: nil,
            commandFailure: GarageCommandFailure(action: .stop, error: "Couldn't confirm · Refresh to check"), now: Self.tap)
        #expect(row.commandNotice == "Didn't stop · refresh to check")
    }

    // MARK: "Can't confirm" notices (roadmap, from Android's P1 review)

    @Test("Can't confirm: a Lock of unknown delivery defers its notice to the window + 2 min, re-read only")
    func lockCantConfirmIsDeferred() throws {
        let store = try store()
        let operation = try #require(try beginLock(store))
        _ = try store.claimLockStepDispatch(expectedScope: "scope", operationID: operation.id, now: Self.tap)
        try store.markLockSendUncertain(expectedScope: "scope", operationID: operation.id)
        let marked = try #require(try store.snapshot().alarmOperation)
        #expect(marked.confirmFollowUpUntil == Self.tap.addingTimeInterval(150))
        #expect(lockConfirmFollowUpAt(marked) == Self.tap.addingTimeInterval(150))
        #expect(LockSafetyText.cantConfirm("Front Door") == "Can't confirm Front Door locked")
        #expect(LockSafetyText.cantConfirmBody == "Check again")
        _ = try store.finishLockStep(expectedScope: "scope", operationID: operation.id, outcome: .noAnswer, heldSince: nil,
                                     now: Self.tap.addingTimeInterval(30))
        // No read after the send answered: nothing decides it; the scheduled notice stands.
        let ended = try #require(try store.snapshot().alarmOperation)
        #expect(lockConfirmFollowUp(ended, reading: nil) == .waiting)
        #expect(try store.settleLockConfirmFollowUp(expectedScope: "scope", operationID: operation.id, reading: nil) == nil)
        // The card never claims "didn't lock" and never offers Try again on it.
        let card = alarmStoredSnapshot(try store.snapshot(), now: Self.tap.addingTimeInterval(40))
        #expect(card.lockHeld?.key == .checkAgain)
        #expect(card.lockHeld?.forms.first == "No answer from the lock · Check again")
        // An Unlock of unknown delivery has no such notice.
        #expect(lockConfirmFollowUpAt(AlarmOperation(entityID: "lock.front", action: "unlock", startedAt: Self.tap)) == nil)
    }

    @Test("Can't confirm: a later reading decides it once: locked cancels it, unlocked gives didn't lock · Try again")
    func lockCantConfirmLaterReading() throws {
        let store = try store()
        let operation = try #require(try beginLock(store))
        _ = try store.claimLockStepDispatch(expectedScope: "scope", operationID: operation.id, now: Self.tap)
        try store.markLockSendUncertain(expectedScope: "scope", operationID: operation.id)
        _ = try store.finishLockStep(expectedScope: "scope", operationID: operation.id, outcome: .noAnswer, heldSince: nil,
                                     now: Self.tap.addingTimeInterval(30))
        let before = HaStateReading(entityID: "lock.front", json: #"{"entity_id":"lock.front","state":"unlocked"}"#,
                                    checkedAt: Self.tap.addingTimeInterval(-1))
        #expect(try store.settleLockConfirmFollowUp(expectedScope: "scope", operationID: operation.id, reading: before) == nil)
        let later = HaStateReading(entityID: "lock.front", json: #"{"entity_id":"lock.front","state":"unlocked"}"#,
                                   checkedAt: Self.tap.addingTimeInterval(60))
        let decided = try #require(try store.settleLockConfirmFollowUp(expectedScope: "scope", operationID: operation.id, reading: later))
        #expect(decided.1 == .didntLock)
        #expect(LockSafetyText.didntLock("Front Door") == "Front Door didn't lock")
        #expect(LockSafetyText.didntLockBody == "Try again")
        // Applied once: a second reader decides nothing.
        #expect(try store.settleLockConfirmFollowUp(expectedScope: "scope", operationID: operation.id, reading: later) == nil)
        var locked = try #require(try store.snapshot().alarmOperation)
        locked.confirmFollowUpDone = nil
        #expect(lockConfirmFollowUp(locked, reading: HaStateReading(entityID: "lock.front",
            json: #"{"entity_id":"lock.front","state":"locked"}"#, checkedAt: Self.tap.addingTimeInterval(60))) == .locked)
    }

    @Test("Safety alerts show with Hearth in the foreground")
    func safetyAlertsPresentInForeground() {
        #expect(houseSafetyAlertPresentsInForeground(LockSafetyText.cantConfirmID("op")))
        #expect(houseSafetyAlertPresentsInForeground(LockSafetyText.didntLockID))
        #expect(houseSafetyAlertPresentsInForeground(GarageSafetyText.didntCloseID))
        #expect(houseSafetyAlertPresentsInForeground("leaveby-1") == false)
    }

    // MARK: F-62 — "wasn't sent" is not "No answer"

    @Test("F-62: a Lock resumed late reads Lock wasn't sent · Check again; the re-read brings the normal keys back")
    func lateLockWasntSent() async throws {
        let store = try store()
        let operation = try #require(try beginLock(store))
        let ha = ProgressFakeHa(entityID: "lock.front", initial: "unlocked", start: Self.tap)
        ha.advance(45)
        let result = try await runLockStep(entityID: "lock.front", action: "lock", startedAt: Self.tap, isCurrent: { true },
            claimDispatch: { preflight in
                try store.claimLockStepDispatch(expectedScope: "scope", operationID: operation.id, now: ha.now, preflightEnded: preflight)
            },
            read: { try ha.reading() }, send: { try ha.send($0.service) }, sleep: { ha.advance($0) }, now: { ha.now })
        guard case .held(.notSent, let baseline, _) = result else { Issue.record("not 'wasn't sent': \(result)"); return }
        #expect(ha.sends.isEmpty)
        _ = try store.finishLockStep(expectedScope: "scope", operationID: operation.id, outcome: .notSent, heldSince: baseline,
                                     now: Self.tap.addingTimeInterval(45))
        let held = alarmStoredSnapshot(try store.snapshot(), now: Self.tap.addingTimeInterval(46))
        #expect(held.lockHeld?.forms.first == "Lock wasn't sent · Check again")
        #expect(held.lockHeld?.key == .checkAgain)
        #expect(held.lockRetry == nil)
        // Check again: a re-read only; with it the normal Lock key is back (never "Didn't lock").
        _ = try store.recheckLockOperation(expectedScope: "scope", operationID: operation.id, now: Self.tap.addingTimeInterval(50))
        _ = try store.merge(["lock.front": HaStateReading(entityID: "lock.front",
            json: #"{"entity_id":"lock.front","state":"unlocked"}"#, checkedAt: Self.tap.addingTimeInterval(51))], expectedScope: "scope")
        let back = alarmStoredSnapshot(try store.snapshot(), now: Self.tap.addingTimeInterval(52))
        #expect(back.lockHeld == nil)
        #expect(back.doorAction == .lock)
    }

    @Test("F-62: each action's wasn't-sent words; No answer stays for a sent command")
    func wasntSentCopy() {
        #expect(widgetHeldLine(.garageOpen, .notSent).forms.first == "Open wasn't sent · Check again")
        #expect(widgetHeldLine(.garageClose, .notSent).forms.first == "Close wasn't sent · Check again")
        #expect(widgetHeldLine(.lock, .notSent).forms.first == "Lock wasn't sent · Check again")
        #expect(widgetHeldLine(.garageOpen, .notSent).key == .checkAgain)
        #expect(widgetHeldLine(.garageOpen, .noAnswer).forms.first == "No answer from the garage · Check again")
        #expect(widgetKeepPhrases("Lock wasn't sent · Check again").contains("wasn't\u{00A0}sent"))
    }

    // MARK: F-63 — Disarm is never auto-retried

    @Test("F-63: Disarm never retries in the background after any failure; Arm may (F-59 rules)", arguments: [
        AlarmActionResult.rejected, .unconfirmed, .obsolete, .confirmed,
    ])
    func disarmNeverRetries(_ result: AlarmActionResult) {
        for uncertain in [false, true] {
            #expect(alarmSafetyRetryApplies(result, action: "disarm", sendUncertain: uncertain, enabled: true) == false)
            #expect(alarmSafetyRetryApplies(result, action: "unlock", sendUncertain: uncertain, enabled: true) == false)
        }
        let armRetries = result == .rejected || result == .unconfirmed
        for arm in ["armHome", "armAway", "armNight"] {
            #expect(alarmSafetyRetryApplies(result, action: arm, sendUncertain: false, enabled: true) == armRetries)
            #expect(alarmSafetyRetryApplies(result, action: arm, sendUncertain: true, enabled: true) == false)
        }
        // Unlock is never auto-retried on the lock step either.
        for outcome in WidgetHeldOutcome.allCases {
            #expect(lockSafetyRetryApplies(action: "unlock", outcome: outcome, enabled: true) == false)
        }
    }
}
