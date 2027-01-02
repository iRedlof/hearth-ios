import Foundation
import Testing
@testable import HearthKit

private typealias Home = ArmHoldHome

/// A door with a clock of its own, which only the step's pauses move. Seconds since the tap.
private final class StayDoor: @unchecked Sendable {
    private let lock = NSLock()
    private var values = (now: TimeInterval(0), pauses: [TimeInterval](), sends: 0)
    /// What the home says from so many seconds on.
    private let states: [(from: TimeInterval, state: String)]
    init(_ states: [(from: TimeInterval, state: String)]) { self.states = states }

    var now: Date { lock.withLock { Home.at(values.now) } }
    var pauses: [TimeInterval] { lock.withLock { values.pauses } }
    var sends: Int { lock.withLock { values.sends } }
    func pause(_ seconds: TimeInterval) { lock.withLock { values.now += seconds; values.pauses.append(seconds) } }
    func send() { lock.withLock { values.sends += 1 } }
    func read() -> HaStateReading {
        lock.withLock { Home.reading(Home.garage, states.last { $0.from <= values.now }?.state ?? "unavailable", at: values.now) }
    }
}

@Suite("The garage's Open and Close stay until the home has answered and the door has been looked at once")
struct GarageStayTests {
    private func run(_ door: StayDoor, pauses: [TimeInterval]) async throws -> GarageStepResult {
        try await runGarageStep(entityID: Home.garage, action: "close", startedAt: Home.at(0), pauses: pauses, isCurrent: { true },
                                claimDispatch: { _ in .claimed }, read: { door.read() }, send: { _ in door.send() },
                                sleep: { door.pause($0) }, now: { door.now })
    }

    @Test("The first looks come at once and soon after another, then one every 2 s; one command, and only the closed door ends it")
    func quickLooks() async throws {
        let door = StayDoor([(0, "open"), (0.3, "closing"), (6, "closed")])
        #expect(try await run(door, pauses: garageStepPauses) == .confirmed)
        #expect(door.pauses == [0, 0.3, 0.5, 1, 1, 2, 2] && door.sends == 1)
    }

    @Test("A door that never closes has its last look at the window's end, as without the quick ones")
    func windowStays() async throws {
        let door = StayDoor([(0, "open")])
        #expect(try await run(door, pauses: garageStepPauses) == .didntClose)
        #expect(abs(door.pauses.reduce(0, +) - WidgetProgressAction.garageClose.timing.deadline) < 0.01 && door.sends == 1)
    }

    private func sent(_ action: String, at seconds: TimeInterval?) -> DoorOperation {
        var operation = DoorOperation(entityID: Home.garage, action: action, startedAt: Home.at(0))
        operation.dispatchedAt = seconds.map(Home.at)
        return operation
    }

    @Test("One look after the request left is enough while the door isn't there yet; there already, the written end lets the action go", arguments: [
        ("close", "closing", true), ("close", "open", true), ("close", "opening", true), ("close", "closed", false),
        ("open", "opening", true), ("open", "closed", true), ("open", "closing", true), ("open", "open", false), ("stop", "closing", false),
    ])
    func oneLook(action: String, state: String, enough: Bool) {
        #expect(garageStepRunsOn(sent(action, at: 1), reading: Home.reading(Home.garage, state, at: 1.5)) == enough)
        #expect(!garageStepRunsOn(sent(action, at: 1), reading: Home.reading(Home.garage, state, at: 0.5)))       // from before the request
        #expect(!garageStepRunsOn(sent(action, at: nil), reading: Home.reading(Home.garage, state, at: 1.5)))     // it hasn't left
    }

    @Test("The card at the action's return waits only shortly for a silent home; before 5 s it doesn't ask at all, later it does in full")
    func returnCard() async throws {
        let operation = sent("close", at: 1)
        func state(at seconds: TimeInterval, answersAfter: Double) async throws -> String? {
            try await garageStateForRunningStep(operation, now: Home.at(seconds), settleAfter: 5, limit: 0.05, read: {
                try await Task.sleep(for: .seconds(answersAfter))
                return "answer"
            })
        }
        #expect(try await state(at: 4.9, answersAfter: 0) == nil)
        #expect(try await state(at: 5.1, answersAfter: 3) == nil)
        #expect(try await state(at: 5.1, answersAfter: 0) == "answer")
        #expect(try await state(at: 9.1, answersAfter: 0.2) == "answer")
    }

    /// The runtime isn't in this package, so its text is looked at.
    @Test("The action stays so long at most, a Stop not at all, and every written end lets it go")
    func runtime() throws {
        let words = try CpWidgetRefreshArrowTests.source("Shared/DoorActionIntent.swift").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(garageEndWait == .seconds(4))
        #expect(words.contains("await alarmStepPerform(endWait: garageEndWait,"))
        #expect(words.contains("step: { signals in if action == DoorAction.stop.rawValue { signals.ended() } await run("))
        #expect(words.contains("guard isCurrent(), clock.inTime(id: id) else { return false } signals.handedOver() return true"))
        #expect(words.contains("garageStepRunsOn(sent, reading: reading) { signals.ended() }"))
        #expect(words.components(separatedBy: "signals.ended()").count == 6)
        #expect(words.contains("pauses: garageStepPauses,"))
    }
}
