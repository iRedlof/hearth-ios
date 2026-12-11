import Foundation
import HearthCore
import Testing
@testable import BrainCore

// In a DataDome hold, each account gets one act (`GateAct`) per hold step (fix round 1): its
// calls pass up to 8 calls in 180 s, and calls outside an act are held like reads. Also the
// two-instance relay, `persistFailure`, `forget` and a relayed step-up.

private typealias F = GateFixture

@Suite("Gate holds and acts")
struct GateHoldTests {
    /// A production gate whose breaker held at `F.start` (until +600) after A's background read.
    private func heldGate(_ clock: ManualClock, _ stub: GateStub) async throws -> ChargePointGate {
        let gate = F.gate(clock: clock)
        stub.answer(.dataDome, for: F.a)
        try await gateCall(gate, stub, F.a, lane: .background)
        stub.answer(.ok, for: F.a)
        #expect(await gate.ipHold?.until == F.start + 600)
        return gate
    }

    @Test func deadlineReadsDoNotBurnTheAct() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = try await heldGate(clock, stub)
        for _ in 0..<5 {
            clock.advance(10)
            await #expect(throws: GateRefusal.held(until: F.start + 600), "a deadline read outside an act is held") {
                try await gateCall(gate, stub, F.b, lane: .offerWindow)
            }
        }
        let accept = GateAct(kind: .accept)
        for _ in 0..<8 {
            clock.advance(1)
            #expect(try await gateCall(gate, stub, F.b, lane: .offerWindow, act: accept) == 200,
                    "the held reads neither opened nor used B's act")
        }
    }

    @Test func slowAcceptWithReSignInCompletes() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = try await heldGate(clock, stub)
        let accept = GateAct(kind: .accept)
        func step(to seconds: TimeInterval, _ reply: GateStub.Reply = .ok, url: URL = F.readURL) async throws -> Int {
            clock.set(F.start + seconds)
            stub.answer(reply, for: F.b)
            return try await gateCall(gate, stub, F.b, lane: .offerWindow, act: accept, url: url)
        }
        #expect(try await step(to: 1) == 200, "the preflight read")
        #expect(try await step(to: 30, .unauthorized) == 401, "the accept finds the session lapsed")
        clock.set(F.start + 40)
        #expect(await admit(gate, F.b, background: false, lane: .offerWindow, act: accept) == nil,
                "the re-sign-in the accept needs")
        await gate.recordSignIn(account: F.b, at: clock.now())
        #expect(try await step(to: 45, url: CpSignIn.loginURL) == 200, "the login call")
        #expect(try await step(to: 90) == 200, "the accept again")
        #expect(try await step(to: 100) == 200, "the confirm read, 100 s in")
    }

    @Test func secondActInTheSameStepIsRefused() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = try await heldGate(clock, stub)
        let join = GateAct(kind: .join)
        clock.advance(1)
        #expect(try await gateCall(gate, stub, F.b, lane: .joinLeave, act: join) == 200)
        let leave = GateAct(kind: .leave)
        await #expect(throws: GateRefusal.held(until: F.start + 600)) {
            try await gateCall(gate, stub, F.b, lane: .joinLeave, act: leave)
        }
        #expect(await admit(gate, F.b, background: false, lane: .joinLeave, act: GateAct(kind: .signInNow))
                    == F.start + 600, "the owner's Sign in now is an act too")
        #expect(try await gateCall(gate, stub, F.b, lane: .joinLeave, act: join) == 200, "the first act goes on")
    }

    @Test func actCallCapIsEnforced() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = try await heldGate(clock, stub)
        let accept = GateAct(kind: .accept)
        for _ in 0..<8 {
            clock.advance(1)
            #expect(try await gateCall(gate, stub, F.b, lane: .offerWindow, act: accept) == 200)
        }
        clock.advance(1)
        await #expect(throws: GateRefusal.held(until: F.start + 600), "8 calls at most") {
            try await gateCall(gate, stub, F.b, lane: .offerWindow, act: accept)
        }

        let snooze = GateAct(kind: .snooze)
        let opened = clock.now()
        #expect(try await gateCall(gate, stub, F.c, lane: .offerWindow, act: snooze) == 200)
        clock.set(opened + 179)
        #expect(try await gateCall(gate, stub, F.c, lane: .offerWindow, act: snooze) == 200)
        clock.set(opened + 180)
        await #expect(throws: GateRefusal.held(until: F.start + 600), "180 s from the act's first call") {
            try await gateCall(gate, stub, F.c, lane: .offerWindow, act: snooze)
        }
    }

    @Test func bothInstancesBlockedAtDifferentStepsRelayLoopFree() async throws {
        let clock = ManualClock(F.start)
        let prodStub = GateStub()
        let sandStub = GateStub()
        let prod = F.gate(.production, clock: clock)
        // The sandbox has been blocked twice in a row before: its next block is the third step (40 min).
        let earlier = GateBookState(breaker: DataDomeBreaker(blocks: 2, until: F.start - 1, length: 1200))
        let sand = F.gate(.sandbox, clock: clock, book: GateBook(url: nil, state: earlier))
        prodStub.answer(.dataDome, for: F.a)
        sandStub.answer(.dataDome, for: F.a)
        try await gateCall(prod, prodStub, F.a, lane: .background)
        try await gateCall(sand, sandStub, F.a, lane: .background)

        // The integration: relay each instance's ipHold whose source is that instance.
        func relay() async {
            if let hold = await prod.ipHold, hold.source == .production { await sand.applyRelayedHold(hold) }
            if let hold = await sand.ipHold, hold.source == .sandbox { await prod.applyRelayedHold(hold) }
        }
        for _ in 0..<3 { await relay() }
        #expect(await prod.ipHold == IpHold(until: F.start + 600, cause: IpHold.dataDome, source: .production),
                "production exports its own hold, though the relayed one ends later")
        #expect(await sand.ipHold == IpHold(until: F.start + 2400, cause: IpHold.dataDome, source: .sandbox))
        #expect(await prod.heldUntil == F.start + 2400)
        sandStub.answer(.ok, for: F.a)
        await #expect(throws: GateRefusal.held(until: F.start + 600), "production's hold stops the sandbox entirely") {
            try await gateCall(sand, sandStub, F.a, lane: .offerWindow, act: GateAct(kind: .accept))
        }
        #expect(try await gateCall(prod, prodStub, F.b, lane: .offerWindow, act: GateAct(kind: .accept)) == 200)

        // Production's own hold ends: it exports the relayed sandbox hold, which is never relayed back.
        clock.set(F.start + 600)
        for _ in 0..<3 { await relay() }
        #expect(await prod.ipHold == IpHold(until: F.start + 2400, cause: IpHold.dataDome, source: .sandbox))
        #expect(await sand.ipHold?.source == .sandbox)
        #expect(try await gateCall(sand, sandStub, F.a, lane: .offerWindow, act: GateAct(kind: .accept)) == 200,
                "the sandbox's own hold leaves it one act")
        await #expect(throws: GateRefusal.held(until: F.start + 2400), "production still holds its reads") {
            try await gateCall(prod, prodStub, F.c, lane: .background)
        }
    }

    @Test func persistFailureIsReported() async throws {
        let dir = try F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let missing = dir.appendingPathComponent("not-yet", isDirectory: true)
        let url = missing.appendingPathComponent(GateBook.fileName)
        let clock = ManualClock(F.start)
        let gate = ChargePointGate(policy: .forRole(.production), book: GateBook(url: url), clock: clock)
        await gate.recordSignIn(account: F.a, at: clock.now())
        #expect(await gate.persistFailure != nil, "a write that failed is reported")
        #expect(await gate.status.signInsThisHour == 1, "and the gate keeps its state in memory")

        try FileManager.default.createDirectory(at: missing, withIntermediateDirectories: true)
        clock.advance(60)
        await gate.recordSignIn(account: F.b, at: clock.now())
        #expect(await gate.persistFailure == nil, "a later write clears it")
        #expect(try GateBook.load(at: url, now: clock.now()).state.signIns.stamps.count == 2)
    }

    @Test func forgetDropsTheAct() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = try await heldGate(clock, stub)
        clock.advance(1)
        #expect(try await gateCall(gate, stub, F.b, lane: .offerWindow, act: GateAct(kind: .accept)) == 200)
        let snooze = GateAct(kind: .snooze)
        await #expect(throws: GateRefusal.held(until: F.start + 600)) {
            try await gateCall(gate, stub, F.b, lane: .offerWindow, act: snooze)
        }
        await gate.forget(account: F.b)
        #expect(try await gateCall(gate, stub, F.b, lane: .offerWindow, act: snooze) == 200)
    }

    @Test func relayedStepUpStartsANewAct() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        await gate.applyRelayedHold(IpHold(until: F.start + 600, cause: IpHold.dataDome, source: .sandbox))
        #expect(try await gateCall(gate, stub, F.b, lane: .offerWindow, act: GateAct(kind: .accept)) == 200)
        let snooze = GateAct(kind: .snooze)
        await #expect(throws: GateRefusal.held(until: F.start + 600)) {
            try await gateCall(gate, stub, F.b, lane: .offerWindow, act: snooze)
        }

        clock.advance(30)
        await gate.applyRelayedHold(IpHold(until: F.start + 615, cause: IpHold.dataDome, source: .sandbox))
        await #expect(throws: GateRefusal.held(until: F.start + 615), "a small extension is the same step") {
            try await gateCall(gate, stub, F.b, lane: .offerWindow, act: snooze)
        }
        await gate.applyRelayedHold(IpHold(until: F.start + 1800, cause: IpHold.dataDome, source: .sandbox))
        #expect(try await gateCall(gate, stub, F.b, lane: .offerWindow, act: snooze) == 200,
                "a step-up over there starts a new step here")
    }

    // MARK: - Fix round 2

    @Test func actBlockedBeforeTheHoldIsSpent() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        let accept = GateAct(kind: .accept)
        #expect(try await gateCall(gate, stub, F.b, lane: .offerWindow, act: accept) == 200, "the preflight, no hold")
        stub.answer(.dataDome, for: F.b)
        #expect(try await gateCall(gate, stub, F.b, lane: .offerWindow, act: accept) == 403, "the accept is blocked")
        let until = F.start + 600
        #expect(await gate.ipHold?.until == until)
        stub.answer(.ok, for: F.b)
        clock.advance(1)
        await #expect(throws: GateRefusal.held(until: until), "the blocked act does not go on in the hold") {
            try await gateCall(gate, stub, F.b, lane: .offerWindow, act: accept)
        }
        await #expect(throws: GateRefusal.held(until: until), "and it was B's one act of the step") {
            try await gateCall(gate, stub, F.b, lane: .offerWindow, act: GateAct(kind: .snooze))
        }
        #expect(await admit(gate, F.b, background: false, lane: .offerWindow, act: accept) == until)
    }

    @Test func actInFlightWhenABlockLandsIsSpent() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        let accept = GateAct(kind: .accept)
        stub.pause(F.b)
        let inFlight = gateCallTask(gate, stub, F.b, lane: .offerWindow, act: accept)
        #expect(await eventually { stub.count == 1 }, "B's accept is on the wire")
        stub.answer(.dataDome, for: F.a)
        try await gateCall(gate, stub, F.a, lane: .background)
        let until = F.start + 600
        stub.release(F.b)
        #expect(try await inFlight.value == 200)
        clock.advance(1)
        await #expect(throws: GateRefusal.held(until: until), "an act in flight when the block landed is spent") {
            try await gateCall(gate, stub, F.b, lane: .offerWindow, act: accept)
        }
    }

    @Test func stopAckInAHoldIsPacedAndConfirmed() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = try await heldGate(clock, stub)
        let stop = GateAct(kind: .stop)
        let stopURL = try #require(URL(string: CpClient.ACCOUNT + "v1/driver/station/stopSession"))
        let ackURL = try #require(URL(string: CpClient.ACCOUNT + "v1/driver/station/session/ack"))
        clock.advance(1)
        #expect(try await gateCall(gate, stub, F.b, lane: .joinLeave, act: stop, url: stopURL) == 200)

        // The runtime's loop: poll, and 750 ms after each unanswered poll, poll again.
        let ackLands = F.start + 20
        stub.answer(.notFound, for: F.b)
        var code = 0
        var polls = 0
        while code != 200, clock.now() < F.start + 60 {
            let before = stub.count
            let poll = gateCallTask(gate, stub, F.b, lane: .joinLeave, act: stop, url: ackURL)
            #expect(await eventually { stub.count > before || clock.sleeperCount > 0 })
            while clock.sleeperCount > 0 {  // the gate holds the poll for its spacing
                if clock.now() + 0.75 >= ackLands { stub.answer(.ok, for: F.b) }
                clock.advance(0.75)
            }
            code = try await poll.value
            polls += 1
            if clock.now() + 0.75 >= ackLands { stub.answer(.ok, for: F.b) }
            clock.advance(0.75)
        }
        #expect(code == 200, "the acknowledgement that lands at 20 s is seen: the stop is confirmed")
        #expect(clock.now() < F.start + 30)
        #expect(polls <= 6, "polls in a hold are at least 5 s apart")
    }

    @Test func ackPollsHaveTheirOwnAllowance() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = try await heldGate(clock, stub)
        let stop = GateAct(kind: .stop)
        let ackURL = try #require(URL(string: CpClient.ACCOUNT + "v1/driver/station/session/ack"))
        clock.advance(1)
        #expect(try await gateCall(gate, stub, F.b, lane: .joinLeave, act: stop) == 200)
        stub.answer(.notFound, for: F.b)
        for _ in 0..<12 {
            #expect(try await gateCall(gate, stub, F.b, lane: .joinLeave, act: stop, url: ackURL) == 404)
            clock.advance(5)
        }
        await #expect(throws: GateRefusal.held(until: F.start + 600), "12 acknowledgement polls at most") {
            try await gateCall(gate, stub, F.b, lane: .joinLeave, act: stop, url: ackURL)
        }
        stub.answer(.ok, for: F.b)
        #expect(try await gateCall(gate, stub, F.b, lane: .joinLeave, act: stop) == 200,
                "polls do not use the act's 8 calls")
    }

    @Test func signInForActIsTheSameAct() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = try await heldGate(clock, stub)
        let accept = GateAct(kind: .accept)
        let signIn = GateAct(kind: .signInForAct, id: accept.id)
        #expect(signIn == accept, "acts are the same act by id")
        clock.advance(1)
        // Signed out: the accept signs in first, inside its own scope.
        #expect(await admit(gate, F.b, background: false, lane: .offerWindow, act: signIn) == nil)
        await gate.recordSignIn(account: F.b, at: clock.now())
        #expect(try await gateCall(gate, stub, F.b, lane: .offerWindow, act: signIn, url: CpSignIn.loginURL) == 200)
        #expect(try await gateCall(gate, stub, F.b, lane: .offerWindow, act: accept) == 200,
                "the sign-in and the accept are one act")
        await #expect(throws: GateRefusal.held(until: F.start + 600)) {
            try await gateCall(gate, stub, F.b, lane: .offerWindow, act: GateAct(kind: .signInForAct))
        }
    }

    // MARK: - Merge items

    @Test func doomedAckPollIsRefusedAtOnce() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = try await heldGate(clock, stub)
        let stop = GateAct(kind: .stop)
        let ackURL = try #require(URL(string: CpClient.ACCOUNT + "v1/driver/station/session/ack"))
        clock.advance(1)
        #expect(try await gateCall(gate, stub, F.b, lane: .joinLeave, act: stop) == 200)
        stub.answer(.notFound, for: F.b)
        for poll in 0..<12 {
            if poll > 0 { clock.advance(5) }
            #expect(try await gateCall(gate, stub, F.b, lane: .joinLeave, act: stop, url: ackURL) == 404)
        }
        // The 13th poll, inside the 5 s spacing: refused at once, not held for 5 s and then refused.
        await #expect(throws: GateRefusal.held(until: F.start + 600)) {
            try await gateCall(gate, stub, F.b, lane: .joinLeave, act: stop, url: ackURL)
        }
        #expect(clock.sleeperCount == 0)

        // A spent stop act's next poll, right after its last one: refused at once too.
        let other = GateAct(kind: .stop)
        stub.answer(.notFound, for: F.c)
        #expect(try await gateCall(gate, stub, F.c, lane: .joinLeave, act: other, url: ackURL) == 404)
        stub.answer(.dataDome, for: F.c)
        clock.advance(5)
        #expect(try await gateCall(gate, stub, F.c, lane: .joinLeave, act: other, url: ackURL) == 403)
        await #expect(throws: GateRefusal.held(until: F.start + 600)) {
            try await gateCall(gate, stub, F.c, lane: .joinLeave, act: other, url: ackURL)
        }
    }

    @Test func ackPathInAnotherActCountsNormally() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = try await heldGate(clock, stub)
        let accept = GateAct(kind: .accept)
        let ackURL = try #require(URL(string: CpClient.ACCOUNT + "v1/driver/station/session/ack"))
        for _ in 0..<8 {
            clock.advance(1)
            #expect(try await gateCall(gate, stub, F.b, lane: .offerWindow, act: accept, url: ackURL) == 200,
                    "not paced: only a stop act's polls are")
        }
        clock.advance(1)
        await #expect(throws: GateRefusal.held(until: F.start + 600), "and they use the act's 8 calls") {
            try await gateCall(gate, stub, F.b, lane: .offerWindow, act: accept, url: ackURL)
        }
    }
}
