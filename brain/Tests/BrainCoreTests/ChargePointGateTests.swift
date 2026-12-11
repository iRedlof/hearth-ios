import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
import Testing
@testable import BrainCore

// The shared ChargePoint gate (spec §4, plan Task 2): lane order and pace, the brain-wide sign-in
// cap and spacing, the DataDome breaker for every account, the relayed hold, gate.json and the
// stagger. Every wait is on a manual clock; the tests never sleep on time.

private typealias F = GateFixture

@Suite("ChargePointGate")
struct ChargePointGateTests {
    // MARK: - Lanes and pace

    /// Production starts with 4 tokens. Lanes 2–4 never take the last one (lane 1's reserve), so
    /// 3 background calls leave 1, and a lane-1 call takes that.
    private func drain(_ gate: ChargePointGate, _ stub: GateStub) async throws {
        for _ in 0..<3 { try await gateCall(gate, stub, F.a, lane: .background) }
        try await gateCall(gate, stub, F.a, lane: .offerWindow)
        #expect(stub.count == 4)
    }

    @Test func laneOrder() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        try await drain(gate, stub)

        let tasks = await queueGateCalls(gate, stub, [(F.b, .background), (F.b, .runRead), (F.b, .joinLeave),
                                                      (F.b, .offerWindow)])
        #expect(await gate.waitingCount == 4)
        // One token at a time: lane 1 needs one, lanes 2–4 need two (they leave lane 1's reserve).
        #expect(await advance(clock, by: 0.5, until: stub, has: 5))
        #expect(await advance(clock, by: 1.0, until: stub, has: 6))
        #expect(await advance(clock, by: 0.5, until: stub, has: 7))
        #expect(await advance(clock, by: 0.5, until: stub, has: 8))
        #expect(Array(stub.lanes.suffix(4)) == [.offerWindow, .joinLeave, .runRead, .background])
        #expect(await gate.waitingCount == 0)
        #expect(await finish(tasks) == Array(repeating: 200, count: 4))
    }

    @Test func laneOneNeverWaitsBehindLower() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        for _ in 0..<3 { try await gateCall(gate, stub, F.a, lane: .background) }

        let lower = await queueGateCalls(gate, stub, [(F.b, .background), (F.b, .background), (F.c, .runRead),
                                                      (F.c, .runRead), (F.d, .joinLeave), (F.b, .background)])
        #expect(await gate.waitingCount == 6)
        // The lower lanes wait for two tokens and leave the last one: lane 1 goes at once.
        #expect(try await gateCall(gate, stub, F.e, lane: .offerWindow) == 200)
        #expect(clock.now() == F.start)
        #expect(await gate.waitingCount == 6)
        #expect(stub.calls.last == GateStub.Call(account: F.e, lane: .offerWindow))

        // The next lane-1 call waits only for the pace, ahead of every lower call queued earlier.
        let second = await queueGateCalls(gate, stub, [(F.e, .offerWindow)])
        #expect(await advance(clock, by: 0.5, until: stub, has: 5))
        #expect(stub.calls.last == GateStub.Call(account: F.e, lane: .offerWindow))
        #expect(await gate.waitingCount == 6)
        #expect(await finish(second) == [200])
        _ = await finish(lower)
    }

    @Test func laneTwoGetsATurnUnderLaneOneLoad() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        try await drain(gate, stub)

        let tasks = await queueGateCalls(gate, stub, [(F.b, .joinLeave)] + Array(repeating: (F.a, .offerWindow), count: 8))
        for served in 5...9 { #expect(await advance(clock, by: 0.5, until: stub, has: served)) }
        // Lane 1 goes first, but lane 2 is never starved: after 4 lane-1 calls in a row it gets one.
        #expect(Array(stub.lanes.suffix(5)) == [.offerWindow, .offerWindow, .offerWindow, .offerWindow, .joinLeave])
        _ = await finish(tasks)
    }

    @Test func cancelledWaiterLeavesQueue() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        for _ in 0..<3 { try await gateCall(gate, stub, F.a, lane: .background) }

        let waiting = await queueGateCalls(gate, stub, [(F.b, .background), (F.c, .runRead)])
        #expect(await eventually { clock.sleeperCount == 1 }, "the gate waits on the clock for the next token")
        waiting[1].cancel()
        #expect(await eventually { await gate.waitingCount == 1 })
        await #expect(throws: CancellationError.self) { try await waiting[1].value }
        waiting[0].cancel()
        #expect(await eventually { await gate.waitingCount == 0 })
        await #expect(throws: CancellationError.self) { try await waiting[0].value }
        #expect(await eventually { clock.sleeperCount == 0 }, "no timer is left once the queue is empty")
        clock.advance(10)
        #expect(stub.count == 3, "a cancelled call never reaches ChargePoint")
    }

    @Test func paceHoldsTwoPerSecond() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        let tasks = (0..<20).map { _ in gateCallTask(gate, stub, F.a, lane: .background) }
        #expect(await eventually { stub.count == 3 }, "the burst, less lane 1's reserve")
        #expect(await eventually { await gate.waitingCount == 17 })
        for step in 1...17 {
            #expect(await advance(clock, by: 0.5, until: stub, has: 3 + step))
            #expect(await gate.waitingCount == 17 - step, "one call per half second, never more")
        }
        #expect(await finish(tasks) == Array(repeating: 200, count: 20))
        #expect(await gate.status.callsLastMinute == 20)
        clock.advance(60)
        #expect(await gate.status.callsLastMinute == 0)
    }

    @Test func sandboxPace() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(.sandbox, clock: clock)
        let tasks = (0..<6).map { _ in gateCallTask(gate, stub, F.a, lane: .background) }
        #expect(await eventually { stub.count == 1 }, "a burst of 2, less lane 1's reserve")
        #expect(await eventually { await gate.waitingCount == 5 })
        for step in 1...5 {
            clock.advance(2.9)
            #expect(await gate.waitingCount == 6 - step, "nothing before 3 s")
            #expect(await advance(clock, by: 0.1, until: stub, has: 1 + step), "one call per 3 s")
        }
        #expect(await finish(tasks) == Array(repeating: 200, count: 6))
    }

    @Test func unsetLaneIsBackground() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        for _ in 0..<3 { try await gateCall(gate, stub, F.a, lane: .background) }
        let tasks = await queueGateCalls(gate, stub, [(F.b, nil), (F.c, .runRead)])
        #expect(await advance(clock, by: 0.5, until: stub, has: 4))
        #expect(stub.calls.last == GateStub.Call(account: F.c, lane: .runRead), "lane 3 goes before an unset lane")
        #expect(await advance(clock, by: 0.5, until: stub, has: 5))
        #expect(stub.calls.last == GateStub.Call(account: F.b, lane: .background))
        #expect(await finish(tasks) == [200, 200])

        // In a hold, an unset lane is held like lane 4.
        stub.answer(.dataDome, for: F.a)
        clock.advance(5)
        let until = clock.now() + 600
        try await gateCall(gate, stub, F.a, lane: .background)
        await #expect(throws: GateRefusal.held(until: until)) { try await gateCall(gate, stub, F.b, lane: nil) }
        #expect(try await gateCall(gate, stub, F.b, lane: .offerWindow) == 200)
    }

    @Test func noRetriesAndRepliesPassThrough() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        stub.answer(.offline, for: F.a)
        await #expect(throws: URLError.self) { try await gateCall(gate, stub, F.a, lane: .offerWindow) }
        #expect(stub.count == 1, "the gate sends a call once and never again")
        stub.answer(.dataDome, for: F.a)
        #expect(try await gateCall(gate, stub, F.a, lane: .offerWindow) == 403, "the block reaches the caller")
        #expect(stub.count == 2)
    }

    // MARK: - Sign-ins

    @Test func brainWideSignInCapAndSpacing() async throws {
        let clock = ManualClock(F.start)
        let gate = F.gate(clock: clock)
        #expect(await admit(gate, F.a, background: true) == nil)
        await gate.recordSignIn(account: F.a, at: clock.now())
        #expect(await admit(gate, F.b, background: true) == F.start + 60, "60 s apart, brain-wide")
        #expect(await admit(gate, F.b, background: false, lane: .joinLeave) == F.start + 60)
        #expect(await admit(gate, F.b, background: false, lane: .offerWindow) == nil, "lane 1 skips the spacing")
        await gate.recordSignIn(account: F.b, at: clock.now())
        for _ in 0..<8 {
            clock.advance(60)
            #expect(await admit(gate, F.c, background: true) == nil)
            await gate.recordSignIn(account: F.c, at: clock.now())
        }
        clock.advance(60)
        #expect(await gate.status == GateStatus(callsLastMinute: 0, signInsThisHour: 10, signInCap: 10))
        #expect(await admit(gate, F.d, background: true) == F.start + 3600, "10 per rolling hour")
        #expect(await admit(gate, F.d, background: false, lane: .offerWindow) == F.start + 3600,
                "lane 1 never skips the cap")
        clock.set(F.start + 3600)
        #expect(await admit(gate, F.d, background: true) == nil)
    }

    @Test func admittedSignInHoldsItsPlace() async throws {
        let clock = ManualClock(F.start)
        let gate = F.gate(clock: clock)
        #expect(await admit(gate, F.a, background: true) == nil)
        #expect(await admit(gate, F.b, background: true) == F.start + 60, "an admitted sign-in counts at once")
        #expect(await admit(gate, F.a, background: true) == nil, "asking again keeps the same place")
        await gate.recordSignIn(account: F.a, at: clock.now())
        #expect(await gate.status.signInsThisHour == 1)
    }

    @Test func sandboxSignInCaps() async throws {
        let clock = ManualClock(F.start)
        let gate = F.gate(.sandbox, clock: clock)
        func signIn() async -> Date? {
            let answer = await admit(gate, F.a, background: false, lane: .joinLeave)
            if answer == nil { await gate.recordSignIn(account: F.a, at: clock.now()) }
            return answer
        }
        for step in 0..<3 {
            if step > 0 { clock.advance(60) }
            #expect(await signIn() == nil)
        }
        clock.advance(60)
        #expect(await signIn() == F.start + 3600, "3 per rolling hour")
        #expect(await gate.status.signInCap == 3)
        clock.set(F.start + 3600)
        for step in 0..<3 {
            if step > 0 { clock.advance(60) }
            #expect(await signIn() == nil)
        }
        clock.advance(60)
        #expect(await signIn() == F.start + 86_400, "6 per rolling day")
    }

    // MARK: - DataDome breaker

    @Test func breakerHoldsBackgroundForAll() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        for _ in 0..<3 { try await gateCall(gate, stub, F.a, lane: .background) }
        let queued = await queueGateCalls(gate, stub, [(F.b, .background)])

        stub.answer(.dataDome, for: F.a)
        #expect(try await gateCall(gate, stub, F.a, lane: .offerWindow) == 403)
        let until = F.start + 600
        #expect(await gate.ipHold == IpHold(until: until, cause: IpHold.dataDome, source: .production))
        #expect(await eventually { await gate.waitingCount == 0 }, "the waiting background call is refused")
        queued[0].cancel()
        await #expect(throws: GateRefusal.held(until: until)) { try await queued[0].value }

        for lane in [GateLane.runRead, .background] {
            await #expect(throws: GateRefusal.held(until: until)) { try await gateCall(gate, stub, F.b, lane: lane) }
        }
        #expect(await admit(gate, F.b, background: true) == until, "B's background sign-in is held")
        #expect(await admit(gate, F.c, background: true) == until)
        #expect(await admit(gate, F.b, background: false, lane: .joinLeave) == nil, "B's own sign-in gets its try")
        clock.advance(1)
        #expect(try await gateCall(gate, stub, F.b, lane: .offerWindow) == 200, "B's accept gets its try")
        #expect(stub.count == 5, "no held call reached ChargePoint")
    }

    @Test func breakerLadderDoubles() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        stub.answer(.dataDome, for: F.a)
        for length in [600.0, 1200, 2400, 4800, 7200, 7200] {
            let blockedAt = clock.now()
            try await gateCall(gate, stub, F.a, lane: .background)
            #expect(await gate.ipHold?.until == blockedAt + length)
            clock.set(blockedAt + length)
            #expect(await gate.ipHold == nil)
        }
        // A reply that is not a block, once the hold is over, ends the run of blocks.
        stub.answer(.ok, for: F.a)
        try await gateCall(gate, stub, F.a, lane: .background)
        stub.answer(.dataDome, for: F.a)
        clock.advance(1)
        try await gateCall(gate, stub, F.a, lane: .background)
        #expect(await gate.ipHold?.until == clock.now() + 600)
    }

    @Test func laneOneGetsOneTryPerStep() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        stub.answer(.dataDome, for: F.a)
        try await gateCall(gate, stub, F.a, lane: .background)
        let until = F.start + 600

        // B's try: its calls go for the try's window (preflight, act), then no more this step.
        clock.advance(1)
        #expect(try await gateCall(gate, stub, F.b, lane: .offerWindow) == 200)
        clock.advance(10)
        #expect(try await gateCall(gate, stub, F.b, lane: .offerWindow) == 200)
        #expect(try await gateCall(gate, stub, F.b, lane: .joinLeave) == 200)
        clock.advance(60)
        for lane in [GateLane.offerWindow, .joinLeave] {
            await #expect(throws: GateRefusal.held(until: until)) { try await gateCall(gate, stub, F.b, lane: lane) }
        }
        #expect(await admit(gate, F.b, background: false, lane: .joinLeave) == until)

        // C's try is blocked: it ends, and a block inside the hold does not step the ladder.
        stub.answer(.dataDome, for: F.c)
        #expect(try await gateCall(gate, stub, F.c, lane: .joinLeave) == 403)
        #expect(await gate.ipHold?.until == until)
        clock.advance(1)
        await #expect(throws: GateRefusal.held(until: until)) { try await gateCall(gate, stub, F.c, lane: .offerWindow) }

        // A, whose read tripped the breaker, still has its own try.
        stub.answer(.ok, for: F.a)
        #expect(try await gateCall(gate, stub, F.a, lane: .offerWindow) == 200)

        // The next step gives B a new try.
        clock.set(until)
        stub.answer(.dataDome, for: F.a)
        try await gateCall(gate, stub, F.a, lane: .background)
        #expect(await gate.ipHold?.until == until + 1200)
        clock.advance(1)
        #expect(try await gateCall(gate, stub, F.b, lane: .offerWindow) == 200)
    }

    @Test func dataDomeRepliesFollowTheReadAndLoginRules() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        stub.answer(.okWithDataDomeCookie, for: F.a)
        try await gateCall(gate, stub, F.a, lane: .offerWindow)
        stub.answer(.plain403WithDataDomeCookie, for: F.a)
        try await gateCall(gate, stub, F.a, lane: .offerWindow, url: CpSignIn.loginURL)
        #expect(await gate.ipHold == nil, "a login 403 is DataDome only when its body says so")
        stub.answer(.dataDome, for: F.a)
        try await gateCall(gate, stub, F.a, lane: .joinLeave, url: CpSignIn.loginURL)
        #expect(await gate.ipHold?.until == F.start + 600)

        let other = F.gate(clock: clock)
        stub.answer(.plain403WithDataDomeCookie, for: F.b)
        try await gateCall(other, stub, F.b, lane: .offerWindow)
        #expect(await other.ipHold?.until == F.start + 600, "a read 403 setting the datadome cookie is a block")
    }

    // MARK: - Relayed hold

    @Test func relayedProductionHoldStopsSandboxEntirely() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(.sandbox, clock: clock)
        let until = F.start + 900
        let relayed = IpHold(until: until, cause: IpHold.dataDome, source: .production)
        await gate.applyRelayedHold(relayed)
        #expect(await gate.ipHold == relayed)
        for lane in GateLane.allCases {
            await #expect(throws: GateRefusal.held(until: until)) { try await gateCall(gate, stub, F.a, lane: lane) }
        }
        #expect(await admit(gate, F.a, background: false, lane: .offerWindow) == until)
        #expect(stub.count == 0, "the sandbox makes no ChargePoint call at all")

        // A relay never shortens a hold, and never holds longer than the top step from now.
        await gate.applyRelayedHold(IpHold(until: F.start + 300, cause: IpHold.dataDome, source: .production))
        #expect(await gate.ipHold?.until == until)
        await gate.applyRelayedHold(IpHold(until: F.start + 36_000, cause: IpHold.dataDome, source: .production))
        #expect(await gate.ipHold?.until == F.start + 7200)

        clock.set(F.start + 7200)
        #expect(await gate.ipHold == nil)
        #expect(try await gateCall(gate, stub, F.a, lane: .background) == 200)
        // The instance's own hold relayed back is ignored.
        await gate.applyRelayedHold(IpHold(until: F.start + 9000, cause: IpHold.dataDome, source: .sandbox))
        #expect(await gate.ipHold == nil)
    }

    @Test func productionHoldsLowerLanesOnRelayedSandboxHold() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        let relayed = IpHold(until: F.start + 900, cause: IpHold.dataDome, source: .sandbox)
        await gate.applyRelayedHold(relayed)
        #expect(await gate.ipHold == relayed)
        await #expect(throws: GateRefusal.held(until: relayed.until)) {
            try await gateCall(gate, stub, F.a, lane: .runRead)
        }
        #expect(await admit(gate, F.a, background: true) == relayed.until)
        #expect(try await gateCall(gate, stub, F.a, lane: .offerWindow) == 200, "lane 1 gets its try")
    }

    // MARK: - gate.json

    @Test func gateBookSurvivesRestart() async throws {
        let dir = try F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(GateBook.fileName)
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let first = ChargePointGate(policy: .forRole(.production), book: try GateBook.load(at: url), clock: clock)
        stub.answer(.dataDome, for: F.a)
        try await gateCall(first, stub, F.a, lane: .background)
        #expect(await admit(first, F.b, background: false, lane: .joinLeave) == nil)
        await first.recordSignIn(account: F.b, at: clock.now())
        #expect(try await gateCall(first, stub, F.b, lane: .joinLeave) == 200)

        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)

        let second = ChargePointGate(policy: .forRole(.production), book: try GateBook.load(at: url), clock: clock)
        let until = F.start + 600
        #expect(await second.ipHold == IpHold(until: until, cause: IpHold.dataDome, source: .production))
        await #expect(throws: GateRefusal.held(until: until)) { try await gateCall(second, stub, F.c, lane: .background) }
        #expect(await second.status.signInsThisHour == 1)
        #expect(await admit(second, F.c, background: true) == until)
        clock.advance(61)
        await #expect(throws: GateRefusal.held(until: until), "B's used try is remembered") {
            try await gateCall(second, stub, F.b, lane: .offerWindow)
        }

        // The ladder's step is remembered too: the next block holds for 20 min.
        clock.set(until)
        try await gateCall(second, stub, F.a, lane: .background)
        #expect(await second.ipHold?.until == until + 1200)
    }

    @Test func damagedGateBookIsRefused() throws {
        let dir = try F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(GateBook.fileName)
        #expect(try GateBook.load(at: url) == GateBook(url: url), "a missing book is an empty one")
        try Data("not json".utf8).write(to: url)
        #expect(throws: GateBookError.self) { try GateBook.load(at: url) }
        try Data(#"{"version":99}"#.utf8).write(to: url)
        #expect(throws: GateBookError.newer(path: url.path, version: 99)) { try GateBook.load(at: url) }
    }

    @Test func failSafeBookHoldsAtTheTopStep() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = ChargePointGate(policy: .forRole(.production), book: GateBook.failSafe(url: nil, now: F.start),
                                   clock: clock)
        #expect(await gate.ipHold?.until == F.start + 7200)
        await #expect(throws: GateRefusal.held(until: F.start + 7200)) {
            try await gateCall(gate, stub, F.a, lane: .background)
        }
    }

    @Test func gateBookSeedsFromLegacySignIn() async throws {
        let attempts = [F.start - 1000, F.start - 500]
        let holdUntil = F.start + 3000
        let legacy = Self.legacySignInJSON(attempts: attempts, blocks: 2, holdUntil: holdUntil, length: 7200)
        _ = try JSONDecoder().decode(SignInState.self, from: legacy)  // the fixture is a real 0.2.15 signin.json

        let dir = try F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(GateBook.fileName)
        try GateBook.seed(legacySignIn: legacy, at: F.start).save(to: url)

        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = ChargePointGate(policy: .forRole(.production), book: try GateBook.load(at: url), clock: clock)
        #expect(await gate.ipHold == IpHold(until: holdUntil, cause: IpHold.dataDome, source: .production))
        #expect(await gate.status.signInsThisHour == 2)
        clock.set(holdUntil)
        stub.answer(.dataDome, for: F.a)
        try await gateCall(gate, stub, F.a, lane: .background)
        #expect(await gate.ipHold?.until == holdUntil + 2400, "two legacy blocks in a row: the next is the third step")

        #expect(try GateBook.seed(legacySignIn: nil, at: F.start) == GateBook())
        #expect(throws: GateBookError.self) { try GateBook.seed(legacySignIn: Data("{}".utf8), at: F.start) }
    }

    /// A 0.2.15 `signin.json` (JSONEncoder's default dates: seconds since 2001).
    static func legacySignInJSON(attempts: [Date], blocks: Int, holdUntil: Date, length: TimeInterval) -> Data {
        let stamps = attempts.map { #"{"raw":\#($0.timeIntervalSinceReferenceDate),"clamped":\#($0.timeIntervalSinceReferenceDate)}"# }
        let hold = #"{"blocks":\#(blocks),"until":\#(holdUntil.timeIntervalSinceReferenceDate),"length":\#(length),"#
            + #""overrideUsed":false}"#
        let machine = #"{"health":"blocked","attempts":[\#(stamps.joined(separator: ","))],"failuresInARow":\#(blocks),"#
            + #""accountLapsed":false,"lastAttemptID":2,"blockHold":\#(hold)}"#
        return Data(#"{"version":1,"machine":\#(machine),"credentialsRevision":"r1"}"#.utf8)
    }

    // MARK: - Stagger

    @Test func staggerSpreadsFiveAccounts() async throws {
        let clock = ManualClock(F.start)
        let gate = F.gate(clock: clock)
        var offsets: [TimeInterval] = []
        for account in [F.a, F.b, F.c, F.d, F.e] { offsets.append(await gate.staggerOffset(account: account, period: 60)) }
        #expect(offsets == [0, 12, 24, 36, 48])
        #expect(await gate.staggerOffset(account: F.c, period: 60) == 24, "an account keeps its slot")
        #expect(await gate.staggerOffset(account: F.c, period: 10) == 4)
        await gate.forget(account: F.c)
        let next = AccountId(rawValue: "acc_FFFFFFFF")!
        #expect(await gate.staggerOffset(account: next, period: 60) == 24, "a removed account's slot is reused")

        let sandbox = F.gate(.sandbox, clock: clock)
        #expect(await sandbox.staggerOffset(account: F.a, period: 60) == 0)
    }
}
