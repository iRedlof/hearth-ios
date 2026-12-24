import Foundation
import Testing
@testable import HearthKit

/// The garage's Open / Close step (roadmap "Garage failure copy", Android `GarageProgress` #54):
/// one send, then HA read every 2 s over a 60 s window plus one last read at its end. Only HA's
/// open (or closed) confirms it. The intent returns at the send (`sent`), so the ring shows at once.
@Suite("Garage step: one send, a 60 s window, closes only on HA's answer")
struct GarageStepTests {
    private func run(_ ha: ProgressFakeHa, action: String = "open") async throws -> GarageStepResult {
        let start = ha.now
        return try await runGarageStep(entityID: ha.entityID, action: action, startedAt: start,
            isCurrent: { ha.current },
            claimDispatch: { _ in .claimed },
            read: { try ha.reading() },
            send: { command in try ha.send(command.service) },
            sent: { ha.markSent() },
            sleep: { ha.advance($0) },
            now: { ha.now })
    }

    @Test("A good open that HA holds as opening for 25 s confirms at its open, never no answer (iOS bug: gave up at 22–25 s)")
    func heldOpeningConfirms() async throws {
        let ha = ProgressFakeHa(entityID: "cover.slow_garage", initial: "closed")
        ha.onSend = { _ in [(0.3, "opening"), (25, "open")] }
        let result = try await run(ha)
        #expect(result == .confirmed)
        #expect(ha.sends == ["open_cover"])
        #expect(ha.elapsed >= 25 && ha.elapsed <= 27.5)
    }

    @Test("Open at 59 s still confirms; still opening at 60 s is no answer, with one send")
    func windowEdges() async throws {
        let late = ProgressFakeHa(entityID: "cover.garage", initial: "closed")
        late.onSend = { _ in [(0.3, "opening"), (59, "open")] }
        #expect(try await run(late) == .confirmed)
        let stuck = ProgressFakeHa(entityID: "cover.stuck_garage", initial: "closed")
        stuck.onSend = { _ in [(0.3, "opening")] }
        #expect(try await run(stuck) == .noAnswer)
        #expect(stuck.sends == ["open_cover"])
        #expect(stuck.elapsed >= 60 && stuck.elapsed < 62)
    }

    @Test("Cadence: a read every 2 s across the window, and one last read at its end")
    func cadence() async throws {
        let ha = ProgressFakeHa(entityID: "cover.stuck_garage", initial: "closed")
        ha.onSend = { _ in [(0.3, "opening")] }
        _ = try await run(ha)
        let polls = Array(ha.reads.dropFirst())   // the first is the pre-send read
        #expect(polls.count == 30)
        for (earlier, later) in zip(polls, polls.dropFirst()) {
            #expect(later - earlier <= 2 + 1e-9)
        }
        #expect(polls.last.map { abs($0 - 60) < 1e-6 } == true)
    }

    @Test("The sent mark comes once, right after the one send, before any confirm read")
    func returnsAtTheSend() async throws {
        let ha = ProgressFakeHa(entityID: "cover.slow_garage", initial: "closed")
        ha.onSend = { _ in [(0.3, "opening"), (25, "open")] }
        _ = try await run(ha)
        #expect(ha.sent == [0])
        #expect(ha.reads.filter { $0 <= 0 }.count == 1)
    }

    @Test("Only open ends an Open and only closed ends a Close; opening never confirms")
    func onlyTheTargetConfirms() async throws {
        let close = ProgressFakeHa(entityID: "cover.garage", initial: "open")
        close.onSend = { _ in [(0.3, "closing"), (20, "closed")] }
        #expect(try await run(close, action: "close") == .confirmed)
        #expect(close.sends == ["close_cover"])
        let bounce = ProgressFakeHa(entityID: "cover.garage", initial: "closed")
        bounce.onSend = { _ in [(0.3, "opening"), (12, "closed")] }
        // Back to closed after opening is not open: the window runs on to no answer.
        #expect(try await run(bounce) == .noAnswer)
    }

    @Test("HA refuses: Didn't open, in place, after the one send")
    func refusal() async throws {
        let ha = ProgressFakeHa(entityID: "cover.refusing_garage", initial: "closed")
        ha.refuse = "Home Assistant replied 400"
        let result = try await run(ha)
        #expect(result == .refused("Home Assistant replied 400"))
        #expect(ha.sends == ["open_cover"])
        #expect(ha.sent.isEmpty)
    }

    @Test("A read that fails mid-window doesn't end the step: the next read can still confirm")
    func transientReadFailure() async throws {
        let ha = ProgressFakeHa(entityID: "cover.garage", initial: "closed")
        ha.onSend = { _ in [(0.3, "opening"), (30, "open")] }
        ha.failReadsBetween = 5...15
        #expect(try await run(ha) == .confirmed)
        #expect(ha.sends == ["open_cover"])
    }

    @Test("Try again re-reads first: a door HA already reports open is confirmed with no send; a moving one is refused")
    func preflight() async throws {
        let open = ProgressFakeHa(entityID: "cover.garage", initial: "open")
        #expect(try await run(open) == .confirmed)
        #expect(open.sends.isEmpty)
        let shut = ProgressFakeHa(entityID: "cover.garage", initial: "closed")
        #expect(try await run(shut, action: "close") == .confirmed)
        #expect(shut.sends.isEmpty)
        let moving = ProgressFakeHa(entityID: "cover.garage", initial: "closing")
        #expect(try await run(moving) == .rejected)
        #expect(moving.sends.isEmpty)
    }

    @Test("A step that stops being current ends obsolete and sends nothing more")
    func obsolete() async throws {
        let ha = ProgressFakeHa(entityID: "cover.garage", initial: "closed")
        ha.onSend = { _ in [(0.3, "opening")] }
        ha.current = false
        #expect(try await run(ha) == .obsolete)
        #expect(ha.sends.isEmpty)
    }

    @Test("Stop keeps its own rule: it ends on a known resting state")
    func stop() async throws {
        let ha = ProgressFakeHa(entityID: "cover.garage", initial: "opening")
        ha.onSend = { _ in [(1, "open")] }
        #expect(try await run(ha, action: "stop") == .confirmed)
        #expect(ha.sends == ["stop_cover"])
    }
}

/// Garage Close at the 60 s window (roadmap, decided 2026-12-17, both platforms): the final read
/// decides, and a no answer's safety follow-up is deferred, bounded at 2 min.
@Suite("Garage Close: the final read at 60 s decides")
struct GarageCloseWindowTests {
    private static let tap = Date(timeIntervalSince1970: 1_800_000_000)

    private func run(_ ha: ProgressFakeHa, action: String = "close") async throws -> GarageStepResult {
        try await runGarageStep(entityID: ha.entityID, action: action, startedAt: ha.now,
            isCurrent: { true }, claimDispatch: { _ in .claimed }, read: { try ha.reading() },
            send: { try ha.send($0.service) }, sleep: { ha.advance($0) }, now: { ha.now })
    }

    @Test("1. closed: success, no follow-up")
    func closed() async throws {
        let ha = ProgressFakeHa(entityID: "cover.slow_garage", initial: "open")
        ha.onSend = { _ in [(0.3, "closing"), (25, "closed")] }
        #expect(try await run(ha) == .confirmed)
        #expect(ha.sends == ["close_cover"])
    }

    @Test("2. still closing, or no answer to the final read: no answer with Check again, its follow-up deferred")
    func closingOrUnread() async throws {
        let closing = ProgressFakeHa(entityID: "cover.garage", initial: "open")
        closing.onSend = { _ in [(0.3, "closing")] }
        #expect(try await run(closing) == .noAnswer)
        let unread = ProgressFakeHa(entityID: "cover.garage", initial: "open")
        unread.onSend = { _ in [(0.3, "closing")] }
        unread.failReadsBetween = 59...61
        #expect(try await run(unread) == .noAnswer)
        #expect(widgetHeldLine(.garageClose, .noAnswer).forms.first == "No answer from the garage · Check again")
        #expect(widgetHeldLine(.garageClose, .noAnswer).key == .checkAgain)
    }

    @Test("3. open, stopped or unchanged at the window: Garage didn't close with Try again, at once")
    func openAtTheWindow() async throws {
        let unchanged = ProgressFakeHa(entityID: "cover.garage", initial: "open")
        #expect(try await run(unchanged) == .didntClose)
        #expect(unchanged.sends == ["close_cover"])
        let stopped = ProgressFakeHa(entityID: "cover.garage", initial: "open")
        stopped.onSend = { _ in [(0.3, "closing"), (12, "open")] }
        #expect(try await run(stopped) == .didntClose)
        #expect(widgetHeldLine(.garageClose, .wrongEnd).forms == ["Garage didn't close · Try again", "Garage didn't close", "Didn't close"])
        #expect(widgetHeldLine(.garageClose, .wrongEnd).key == .tryAgain)
    }

    @Test("4. HA refused or errored the Close: the same as 3")
    func refused() async throws {
        let ha = ProgressFakeHa(entityID: "cover.garage", initial: "open")
        ha.refuse = "Home Assistant replied 400"
        #expect(try await run(ha) == .refused("Home Assistant replied 400"))
        #expect(widgetHeldLine(.garageClose, .refused).forms == ["Garage didn't close · Try again", "Garage didn't close", "Didn't close"])
    }

    @Test("An Open keeps the step's own copy: no answer, never Garage didn't close")
    func openKeepsItsCopy() async throws {
        let ha = ProgressFakeHa(entityID: "cover.garage", initial: "closed")
        #expect(try await run(ha, action: "open") == .noAnswer)
        #expect(widgetHeldLine(.garageOpen, .refused).forms == ["Didn't open · Try again", "Didn't open"])
    }

    private func held(endedAt: Date) -> DoorOperation {
        var operation = DoorOperation(entityID: "cover.garage", action: "close", startedAt: endedAt.addingTimeInterval(-60),
                                      endedAt: endedAt, outcome: .noAnswer)
        operation.followUpUntil = endedAt.addingTimeInterval(garageCloseFollowUpFor)
        return operation
    }
    private func reading(_ state: String, at: Date) -> HaStateReading {
        HaStateReading(entityID: "cover.garage",
            json: #"{"entity_id":"cover.garage","state":"\#(state)","attributes":{"device_class":"garage","supported_features":11}}"#,
            checkedAt: at)
    }

    @Test("The deferred follow-up: a later open read is Garage didn't close; closed ends it; still closing waits")
    func followUp() {
        let end = Self.tap.addingTimeInterval(60), operation = held(endedAt: end)
        #expect(garageCloseFollowUp(operation, reading: reading("open", at: end.addingTimeInterval(10)), now: end.addingTimeInterval(10)) == .didntClose)
        #expect(garageCloseFollowUp(operation, reading: reading("closed", at: end.addingTimeInterval(10)), now: end.addingTimeInterval(10)) == .closed)
        #expect(garageCloseFollowUp(operation, reading: reading("closing", at: end.addingTimeInterval(10)), now: end.addingTimeInterval(10)) == .waiting)
        // A reading from before the window's end decides nothing.
        #expect(garageCloseFollowUp(operation, reading: reading("open", at: end.addingTimeInterval(-1)), now: end.addingTimeInterval(5)) == .waiting)
        // An Open, or a follow-up that already ran, has none.
        var open = operation; open.action = "open"
        #expect(garageCloseFollowUp(open, reading: nil, now: end) == nil)
        var done = operation; done.followUpDone = true
        #expect(garageCloseFollowUp(done, reading: nil, now: end.addingTimeInterval(500)) == nil)
    }

    @Test("The 2-minute bound: still unknown 2 min after the window, the owner is told anyway")
    func twoMinuteBound() {
        let end = Self.tap.addingTimeInterval(60), operation = held(endedAt: end)
        #expect(garageCloseFollowUp(operation, reading: nil, now: end.addingTimeInterval(119)) == .waiting)
        #expect(garageCloseFollowUp(operation, reading: nil, now: end.addingTimeInterval(120)) == .unconfirmed)
        #expect(garageCloseFollowUp(operation, reading: reading("unavailable", at: end.addingTimeInterval(121)),
                                    now: end.addingTimeInterval(121)) == .unconfirmed)
        #expect(GarageSafetyText.unconfirmed == "Can't confirm the garage closed")
        #expect(GarageSafetyText.unconfirmedBody == "Check again")
    }

    @Test("The store arms the follow-up on a Close's no answer, applies it once, and holds Garage didn't close")
    func storeAppliesOnce() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let config = HaConfig(baseUrl: "https://home.example", token: "fixture", entityId: "alarm_control_panel.home",
                              doorIdsJson: "[]", doorsChosen: true, garageId: "cover.garage")
        let store = HaStateStore(directory: directory, initialConfig: config, initialScope: "scope")
        let context = try store.snapshot()
        let begun = try #require(try store.beginDoorOperation(expectedScope: "scope", expectedRevision: context.doorActionRevision,
            entityID: "cover.garage", action: "close", now: Self.tap))
        let id = try #require(begun.doorOperation?.id)
        let end = Self.tap.addingTimeInterval(60)
        let ended = try #require(try store.finishGarageStep(expectedScope: "scope", operationID: id, outcome: .noAnswer,
                                                            heldSince: nil, now: end))
        #expect(ended.doorOperation?.followUpUntil == end.addingTimeInterval(120))
        let open = reading("open", at: end.addingTimeInterval(20))
        #expect(try store.settleGarageCloseFollowUp(expectedScope: "scope", operationID: id, result: .didntClose,
                                                    reading: open, now: end.addingTimeInterval(20)) != nil)
        // A second caller (the widget's read, the extension's loop) applies nothing: one notification.
        #expect(try store.settleGarageCloseFollowUp(expectedScope: "scope", operationID: id, result: .didntClose,
                                                    reading: open, now: end.addingTimeInterval(21)) == nil)
        let row = alarmStoredSnapshot(try store.snapshot(), now: end.addingTimeInterval(22)).garage
        #expect(row.map(alarmGarageStatusLines)?.first == "Garage didn't close · Try again")
        #expect(row?.held?.key == .tryAgain)
    }
}

/// The intent's order (tap → ring budget, 0.5 s): the pending step is written, then the intent
/// returns; Home Assistant's call runs after, in its own task, and the return never awaits it.
@Suite("Widget step intent: return never awaits the Home Assistant call")
struct WidgetStepIntentOrderTests {
    private actor Order {
        var events: [String] = []
        func add(_ event: String) { events.append(event) }
    }

    @Test("Pending written, intent returned, then the call; a call that never answers can't hold the return")
    func returnBeforeTheCall() async throws {
        let order = Order()
        let ha = ProgressFakeHa(entityID: "lock.front_door", initial: "unlocked")
        let released = AsyncStream<Void>.makeStream()
        let pending = SafetyAlertCount()
        let begun: String? = widgetStepPerform(begin: { pending.bump(); return "op-1" }, step: { _ in
            await order.add("call started")
            // A lock call that blocks until the lock acts; here until the test lets it go.
            for await _ in released.stream { break }
            try? ha.send("lock")
            await order.add("call returned")
        })
        await order.add("intent returned")
        #expect(begun == "op-1")
        #expect(pending.value == 1)
        #expect(ha.sends.isEmpty)
        released.continuation.yield()
        for _ in 0..<200 where await order.events.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
        let events = await order.events
        // The intent returned while the call was still in flight (it was held until after the return).
        let returned = try #require(events.firstIndex(of: "intent returned"))
        let answered = try #require(events.firstIndex(of: "call returned"))
        #expect(returned < answered)
        #expect(ha.sends == ["lock"])
    }

    @Test("A refused begin (duplicate tap, stale card) runs no step and sends nothing")
    func refusedBeginSendsNothing() async throws {
        let ha = ProgressFakeHa(entityID: "cover.garage", initial: "closed")
        let begun: String? = widgetStepPerform(begin: { nil }, step: { _ in try? ha.send("open_cover") })
        try await Task.sleep(for: .milliseconds(50))
        #expect(begun == nil)
        #expect(ha.sends.isEmpty)
    }
}
