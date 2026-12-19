import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
import Testing
@testable import BrainCore

/// QA-60: DataDome's challenge sent with HTTP 200 (on the driver host first, every host since
/// F-87a) is a block for the whole brain, exactly like a 403: the real gate's breaker trips, the IP hold holds
/// every account's background calls and sign-ins, and an owner's act still goes. Before, only a
/// 403 tripped it (`GateDataDome.isBlock`), so a 200 challenge held one account's side read
/// (0.3.34) while every other account kept calling and signing in.
@Suite struct GateDataDome200Tests {
    typealias F = GateFixture

    static let driverURL = URL(string: CpClient.DRIVER + "v1/sessions/987654")!
    static let dataDomeHtml = #"<html><script src="https://ct.captcha-delivery.com/c.js"></script></html>"#

    @Test(arguments: ["json", "html"]) func aDriverHost200ChallengeTripsTheBreakerForEveryAccount(_ form: String) async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        stub.answer(form == "json" ? .okBody(StubBodies.dataDomeBlock) : .okBody(Self.dataDomeHtml), for: F.a)
        #expect(try await gateCall(gate, stub, F.a, lane: .runRead, url: Self.driverURL) == 200,
                "the reply reaches the caller unchanged")
        let until = F.start + 600
        #expect(await gate.ipHold == IpHold(until: until, cause: IpHold.dataDome, source: .production))
        // Every account: background and run reads held, sign-ins held.
        for account in [F.a, F.b, F.c] {
            for lane in [GateLane.runRead, .background] {
                await #expect(throws: GateRefusal.held(until: until)) { try await gateCall(gate, stub, account, lane: lane) }
            }
            #expect(await admit(gate, account, background: true) == until, "no sign-in for \(account.rawValue)")
        }
        // An owner's act still goes, as in a 403's hold.
        stub.answer(.ok, for: F.b)
        #expect(try await gateCall(gate, stub, F.b, lane: .offerWindow, act: GateAct(kind: .accept)) == 200)
    }

    /// F-87a: DataDome's challenge sent with 200 holds the gate on ANY host (the map host here,
    /// the account host for a join or leave), with the same strict matcher.
    @Test func a200ChallengeOnAnyHostIsTheGatesBlock() async throws {
        for url in [F.readURL, URL(string: CpClient.ACCOUNT + "v1/driver/station/waitlist/join")!] {
            let clock = ManualClock(F.start)
            let stub = GateStub()
            let gate = F.gate(clock: clock)
            stub.answer(.okBody(StubBodies.dataDomeBlock), for: F.a)
            try await gateCall(gate, stub, F.a, lane: .runRead, url: url)
            let held = await gate.ipHold != nil
            #expect(held, "\(url.host ?? "")")
        }
    }

    /// A driver-host 200 with numbers, or with an error but no DataDome, holds nothing.
    @Test func ordinaryDriverRepliesHoldNothing() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        for body in [#"{"charging_status":{"session_id":987654,"power_kw":6.6}}"#,
                     #"{"charging_status":{"error_message":"Session not found"}}"#, "{}"] {
            stub.answer(.okBody(body), for: F.a)
            try await gateCall(gate, stub, F.a, lane: .runRead, url: Self.driverURL)
        }
        #expect(await gate.ipHold == nil)
    }

    @Test func theRuleIsTheChallengeOnAnyHost() {
        let ok = HTTPURLResponse(url: Self.driverURL, statusCode: 200, httpVersion: nil, headerFields: [:])!
        let body = Data(StubBodies.dataDomeBlock.utf8)
        #expect(GateDataDome.isBlock(request: URLRequest(url: Self.driverURL), data: body, response: ok))
        #expect(GateDataDome.isBlock(request: URLRequest(url: F.readURL), data: body, response: ok), "F-87a: any host")
        #expect(!GateDataDome.isBlock(request: URLRequest(url: Self.driverURL), data: Data("{}".utf8), response: ok))
        #expect(!GateDataDome.isBlock(request: URLRequest(url: F.readURL), data: Data(Self.namedDetail.utf8), response: ok),
                "merely naming DataDome never is")
        // The call journal says so: "dataDome", not "ok".
        #expect(CpCallJournal.outcome(request: URLRequest(url: Self.driverURL), data: body, response: ok) == "dataDome")
        #expect(CpCallJournal.outcome(request: URLRequest(url: F.readURL), data: body, response: ok) == "dataDome")
    }

    // MARK: - Review round 1: one strict matcher (cpBodyIsDataDomeChallenge)

    /// A real charging detail that happens to name DataDome (a station or company name).
    static let namedDetail = #"{"charging_status":{"session_id":987654,"power_kw":6.6,"energy_kwh":3.2,"#
        + #""session_time":600000,"device_name":"DataDome Plaza P3","company_name":"captcha-delivery.com Inc"}}"#

    @Test func aDriver200ThatOnlySetsTheDataDomeCookieHoldsNothing() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        stub.answer(.okWithDataDomeCookie, for: F.a)
        try await gateCall(gate, stub, F.a, lane: .runRead, url: Self.driverURL)
        let held = await gate.ipHold
        #expect(held == nil)
    }

    @Test func aChargingStatusNamingDataDomeIsNumbersNotAChallenge() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        stub.answer(.okBody(Self.namedDetail), for: F.a)
        try await gateCall(gate, stub, F.a, lane: .runRead, url: Self.driverURL)
        let held = await gate.ipHold
        #expect(held == nil, "a payload key: never a challenge")
        let counted = StaleNumbersPolicy.classify(Self.namedDetail)
        #expect(counted == .numbers)
        let ok = HTTPURLResponse(url: Self.driverURL, statusCode: 200, httpVersion: nil, headerFields: [:])!
        let read = CpReadOutcome.twoHundredDataDome(.ok(code: 200, body: Self.namedDetail),
                                                    reply: (Data(Self.namedDetail.utf8), ok))
        #expect(read == .ok(code: 200, body: Self.namedDetail), "the detail read keeps it")
    }

    /// The matcher itself: DataDome's JSON shape (a top-level `url` on captcha-delivery.com), or a
    /// non-JSON page with its script or iframe; nothing else, whatever it names.
    @Test func theStrictMatcher() {
        func challenge(_ s: String) -> Bool { cpBodyIsDataDomeChallenge(Data(s.utf8)) }
        #expect(challenge(StubBodies.dataDomeBlock))
        #expect(challenge(#"{"url":"https://geo.captcha-delivery.com/captcha/?initialCid=x"}"#))
        #expect(challenge(Self.dataDomeHtml))
        #expect(challenge(#"<html><iframe src="https://geo.captcha-delivery.com/captcha/?c=1"></iframe></html>"#))
        #expect(!challenge(Self.namedDetail))
        #expect(!challenge(#"{"url":"https://geo.captcha-delivery.com/x","charging_status":{}}"#), "a payload key wins")
        #expect(!challenge(#"{"url":"https://captcha-delivery.com.evil.example/x"}"#), "the host, not a substring")
        #expect(!challenge(#"{"note":"datadome captcha-delivery.com"}"#))
        #expect(!challenge(#"["https://geo.captcha-delivery.com/captcha/"]"#))
        #expect(!challenge("<html>blocked by datadome, see captcha-delivery.com</html>"), "named, not the script")
        #expect(!challenge("{}"))
    }

    @Test func afterTheHoldSignInsAndReadsGoAgain() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        stub.answer(.okBody(StubBodies.dataDomeBlock), for: F.a)
        try await gateCall(gate, stub, F.a, lane: .runRead, url: Self.driverURL)
        let until = try #require(await gate.ipHold?.until)
        stub.answer(.ok, for: F.a)
        clock.set(until + 1)
        for account in [F.a, F.b] {
            let code = try await gateCall(gate, stub, account, lane: .background)
            #expect(code == 200, "reads go again")
            let refused = await admit(gate, account, background: true)
            #expect(refused == nil, "sign-ins go again")
            clock.advance(61) // the brain-wide spacing between two accounts' sign-ins
        }
    }

    /// An act already on the wire when another call's challenge trips the breaker is unaffected.
    @Test func anActOnTheWireWhenTheBlockLandsIsUnaffected() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        stub.pause(F.b)
        let onTheWire = gateCallTask(gate, stub, F.b, lane: .offerWindow, act: GateAct(kind: .accept))
        let sent = await eventually { stub.count == 1 }
        #expect(sent, "the accept has left")
        stub.answer(.okBody(StubBodies.dataDomeBlock), for: F.a)
        try await gateCall(gate, stub, F.a, lane: .runRead, url: Self.driverURL)
        let held = await gate.ipHold != nil
        #expect(held)
        stub.release(F.b)
        let code = try await onTheWire.value
        #expect(code == 200, "answered as ChargePoint answered")
    }

    /// A stop whose own preflight (the session's detail) meets the challenge is not sent, and says
    /// so, as after a 403; the challenge holds the IP.
    @Test func aStopWhosePreflightIsChallengedIsNotSent() async throws {
        let clock = ManualClock(t0)
        let gate = ChargePointGate(policy: .forRole(.production), book: GateBook(), clock: clock)
        let stub = PhoneStub.stub(try PhoneStub.phase("charging"))
        stub.confirmActions()
        stub.setDefault(.chargingDetail, .http(200, body: PhoneStub.chargingDetail))
        let h = try await RuntimeHarness.make(stub: stub, admission: gate,
                                              transport: gate.transport(stub.transport, account: harnessAccount),
                                              clock: clock)
        defer { h.cleanup() }
        try await GateActRuntimeTests.drivingTheClock(clock) { await h.runtime.tick() }
        try await h.runtime.setWatchOnly(false)
        let clean = await gate.ipHold == nil
        #expect(clean, "booted on a real detail: no hold")
        stub.setDefault(.chargingDetail, .http(200, body: Self.dataDomeHtml))
        let row = try await GateActRuntimeTests.drivingTheClock(clock) { try await BrainStopTests.stop(h) }
        #expect(row.outcome == "failed", "\(row.note)")
        #expect(row.note == ActionNotes.checkFailed, "\(row.note)")
        let stops = stub.count(.startStop)
        #expect(stops == 0, "never sent")
        let held = await gate.ipHold != nil
        #expect(held, "the challenge holds the IP")
    }
}
