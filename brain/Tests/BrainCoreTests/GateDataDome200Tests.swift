import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
import Testing
@testable import BrainCore

/// QA-60: DataDome's challenge sent with HTTP 200 on the driver host (the charging detail) is a
/// block for the whole brain, exactly like a 403: the real gate's breaker trips, the IP hold holds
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

    /// The same 200 body on another host is the host's business (the map read has its own rule):
    /// only the driver host's 2xx is taken as the gate's block.
    @Test func a200NamingDataDomeElsewhereIsNotTheGatesBlock() async throws {
        let clock = ManualClock(F.start)
        let stub = GateStub()
        let gate = F.gate(clock: clock)
        stub.answer(.okBody(StubBodies.dataDomeBlock), for: F.a)
        try await gateCall(gate, stub, F.a, lane: .runRead)
        #expect(await gate.ipHold == nil)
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

    @Test func theRuleNamesTheDriverHostOnly() {
        let ok = HTTPURLResponse(url: Self.driverURL, statusCode: 200, httpVersion: nil, headerFields: [:])!
        let body = Data(StubBodies.dataDomeBlock.utf8)
        #expect(GateDataDome.isBlock(request: URLRequest(url: Self.driverURL), data: body, response: ok))
        #expect(!GateDataDome.isBlock(request: URLRequest(url: F.readURL), data: body, response: ok))
        #expect(!GateDataDome.isBlock(request: URLRequest(url: Self.driverURL), data: Data("{}".utf8), response: ok))
        // The call journal says so: "dataDome", not "ok".
        #expect(CpCallJournal.outcome(request: URLRequest(url: Self.driverURL), data: body, response: ok) == "dataDome")
        #expect(CpCallJournal.outcome(request: URLRequest(url: F.readURL), data: body, response: ok) == "ok")
    }
}
