import Foundation
import Testing
@testable import HearthKit

/// The scoped re-review of #222 at be7c098 (N1–N5), on a virtual clock.
@Suite("Step re-review: a killed retry, a sleeping device, a late send, a carried alert")
struct StepReReviewTests {
    private static let tap = Date(timeIntervalSince1970: 60_000)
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
    private func beginLock(_ store: HaStateStore, _ action: String = "lock", at: Date = Self.tap) throws -> AlarmOperation? {
        let context = try store.snapshot()
        return try store.beginAlarmOperation(expectedScope: "scope", expectedRevision: context.alarmRevision,
            entityID: action == "armAway" ? "alarm_control_panel.home" : "lock.front", action: action, now: at)?.alarmOperation
    }

    // MARK: N1

    @Test("N1: a Safety retry iOS killed stops holding the card: usable again after 20 s, its sends refused")
    func killedRetryExpires() throws {
        let store = try store()
        let operation = try #require(try beginLock(store))
        _ = try store.claimLockStepDispatch(expectedScope: "scope", operationID: operation.id, now: Self.tap)
        _ = try store.finishLockStep(expectedScope: "scope", operationID: operation.id, outcome: .wrongEnd, heldSince: nil,
                                     now: Self.tap.addingTimeInterval(30))
        let began = Self.tap.addingTimeInterval(30)
        #expect(try store.beginLockSafetyRetry(expectedScope: "scope", operationID: operation.id, now: began))
        // While it runs: "Still locking", taps refused, its sends claimed.
        #expect(alarmStoredSnapshot(try store.snapshot(), now: began.addingTimeInterval(5)).lockHeld?.key == .busy)
        #expect(try beginLock(store, "armAway", at: began.addingTimeInterval(5)) == nil)
        #expect(try store.claimLockSafetyRetrySend(expectedScope: "scope", operationID: operation.id, now: began.addingTimeInterval(5)))
        // The extension was killed mid-retry; nothing ended it. 20 s on, the card is usable again.
        let later = began.addingTimeInterval(widgetSafetyRetryStaleAfter + 0.5)
        let card = alarmStoredSnapshot(try store.snapshot(), now: later)
        #expect(card.lockHeld?.key == .tryAgain)
        #expect(try store.claimLockSafetyRetrySend(expectedScope: "scope", operationID: operation.id, now: later) == false)
        let expired = try store.expireAlarmOperation(now: later)
        #expect(expired.alarmOperation?.retrying != true)
        #expect(try beginLock(store, "armAway", at: later) != nil)
        #expect(widgetSafetyRetryStaleAfter == 20)
    }

    @Test("N1: the card's timeline redraws when a running retry would go stale")
    func retryStaleRedraw() throws {
        var operation = AlarmOperation(entityID: "lock.front", action: "lock", startedAt: Self.tap, error: "Didn't lock · Try again")
        operation.outcome = .wrongEnd
        operation.endedAt = Self.tap.addingTimeInterval(30)
        operation.retrying = true
        operation.retryStartedAt = Self.tap.addingTimeInterval(30)
        let context = HaStoreSnapshot(config: config, scope: "scope", alarmOperation: operation)
        #expect(alarmProgressTimeline(context, now: Self.tap.addingTimeInterval(31)).redraws
                .contains(Self.tap.addingTimeInterval(30 + widgetSafetyRetryStaleAfter)))
    }

    // MARK: N2

    @Test("N2: a device that slept: the wall clock's 15 s cap blocks even when the uptime-like age is small")
    func sleepThroughStillCapped() {
        let tap = Self.tap
        // A clock that paused in sleep says 3 s; the wall clock says 2 min: never sent.
        #expect(widgetDispatchExpiry(tap: tap, preflightEnded: nil, now: tap.addingTimeInterval(120), monotonicAge: 3) == .hardCap)
        #expect(widgetDispatchExpiry(tap: tap, preflightEnded: nil, now: tap.addingTimeInterval(3), monotonicAge: 16) == .hardCap)
        // Either one expiring blocks the send: a wall clock moved back is not trusted either.
        #expect(widgetDispatchExpiry(tap: tap, preflightEnded: nil, now: tap.addingTimeInterval(-2), monotonicAge: 1) == .clockSkew)
        #expect(widgetDispatchExpiry(tap: tap, preflightEnded: nil, now: tap.addingTimeInterval(2), monotonicAge: 2) == nil)
    }

    @Test("N2/N5: the dispatch clock counts on a continuous clock from its own start; each retry attempt has its own")
    func dispatchClockWindows() {
        let wall = TestWall(Self.tap)
        let continuous = ContinuousClock()
        let base = continuous.now
        let offset = TestOffset()
        let clock = WidgetDispatchClock(tap: Self.tap, now: { (wall.now, base.advanced(by: .seconds(offset.value))) },
                                        start: base)
        #expect(clock.inTime(id: "a"))
        offset.value = 16; wall.move(16)
        #expect(clock.inTime(id: "a") == false)   // 16 s after the tap: never sent
        // A Safety retry attempt that starts now has its own window (N5).
        let attempt = WidgetDispatchClock(tap: wall.now, now: { (wall.now, base.advanced(by: .seconds(offset.value))) },
                                          start: base.advanced(by: .seconds(16)))
        #expect(attempt.inTime(id: "retry"))
        offset.value = 32; wall.move(16)
        #expect(attempt.inTime(id: "retry") == false)
    }

    // MARK: N3

    @Test("N3: a send stopped at the dispatch boundary is not sent: Open wasn't sent, never no answer")
    func lateAtTheBoundaryIsNotSent() async throws {
        #expect(widgetSendFailure(WidgetNotSent()) == .notSent)
        let ha = ProgressFakeHa(entityID: "cover.garage", initial: "closed")
        let result = try await runGarageStep(entityID: ha.entityID, action: "open", startedAt: ha.start, isCurrent: { true },
            claimDispatch: { _ in .claimed }, read: { try ha.reading() }, send: { _ in throw WidgetNotSent() },
            sleep: { ha.advance($0) }, now: { ha.now })
        #expect(result == .notSent)
        #expect(ha.sends.isEmpty)
        let lock = ProgressFakeHa(entityID: "lock.front", initial: "unlocked")
        let held = try await runLockStep(entityID: "lock.front", action: "lock", startedAt: lock.start, isCurrent: { true },
            read: { try lock.reading() }, send: { _ in throw WidgetNotSent() }, sleep: { lock.advance($0) }, now: { lock.now })
        guard case .held(.notSent, _, false) = held else { Issue.record("not 'wasn't sent': \(held)"); return }
        await #expect(throws: WidgetNotSent.self) {
            try await widgetSendClassifying({ throw WidgetNotSent() }, unknown: {})
        }
    }

    @Test("N3: an Arm the deadline stopped reads Arm wasn't sent · Check again")
    func armWasntSent() {
        #expect(alarmNotSentTitle("armAway") == "Arm wasn't sent")
        #expect(alarmNotSentTitle("disarm") == "Disarm wasn't sent")
        var snapshot = AlarmSnapshot.sample
        snapshot.entityID = "alarm_control_panel.home"
        var operation = AlarmOperation(entityID: "alarm_control_panel.home", action: "armAway", startedAt: Self.tap,
                                       error: "Arm wasn't sent · Check again")
        operation.notSent = true
        let card = alarmApplyingOperation(snapshot, operation)
        #expect(card.commandFeedback == "Arm wasn't sent · Check again")
        #expect(card.alarmKeyTitle(for: "armAway") == AlarmKeyText.checkAgain)
    }

    // MARK: N4

    @Test("N4: a tap just after expiry keeps the old Close's owed Garage didn't close alert")
    func owedAlertCarriedOver() throws {
        let store = try store()
        let context = try store.snapshot()
        let close = try #require(try store.beginDoorOperation(expectedScope: "scope", expectedRevision: context.doorActionRevision,
            entityID: "cover.garage", action: "close", now: Self.tap)?.doorOperation)
        _ = try store.finishGarageStep(expectedScope: "scope", operationID: close.id, outcome: .wrongEnd, heldSince: nil,
                                       now: Self.tap.addingTimeInterval(60))
        // Before anyone took the alert, a new tap replaces the operation.
        let after = try store.snapshot()
        _ = try #require(try store.beginDoorOperation(expectedScope: "scope", expectedRevision: after.doorActionRevision,
            entityID: "cover.garage", action: "close", now: Self.tap.addingTimeInterval(61)))
        #expect(try store.takeGarageCloseAlert(expectedScope: "scope"))
        #expect(try store.takeGarageCloseAlert(expectedScope: "scope") == false)
    }
}

final class TestWall: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(_ date: Date) { self.date = date }
    var now: Date { lock.withLock { date } }
    func move(_ seconds: TimeInterval) { lock.withLock { date = date.addingTimeInterval(seconds) } }
}

final class TestOffset: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: Double = 0
    var value: Double {
        get { lock.withLock { seconds } }
        set { lock.withLock { seconds = newValue } }
    }
}
