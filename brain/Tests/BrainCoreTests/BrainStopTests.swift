import Foundation
import HearthCore
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// `stop`: ends the charging session, as the iPhone's and Android's widgets do. An acting command
/// through the executor (watch-only, preflight, `cpPermits`, one send, an uncertain reply never
/// retried), naming the session it stops in its own target (`stopTarget {sessionId}`). The offer
/// `target` keeps exactly its 0.2.3 shape, which the iPhone's `HaBrainTarget` decodes.
@Suite struct BrainStopTests {
    typealias S = PhoneStub

    /// Signed in, watch-only off, charging a stoppable session.
    static func charging(_ phase: String = "charging") async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.make(stub: S.stub(try S.phase(phase)))
        h.stub.confirmActions()
        h.stub.setDefault(.chargingDetail, .http(200, body: S.chargingDetail))
        await h.runtime.tick()
        try await h.runtime.setWatchOnly(false)
        #expect(await h.runtime.actsAllowed)
        return h
    }

    static func stop(_ h: RuntimeHarness, session: Int64? = PhoneStub.sessionId) async throws -> RequestRow {
        let command = BrainCommand(requestId: UUID(), source: .iphone, kind: .stop,
                                   stopTarget: session.map(StopTarget.init(sessionId:)))
        #expect(try await h.runtime.acceptCommand(command))
        await h.runtime.runCommand(command)
        return try await h.row(command.requestId)
    }

    @Test func stopSendsTheIPhonesStopSessionAndConfirmsItsAcknowledgement() async throws {
        let h = try await Self.charging()
        defer { h.cleanup() }
        let row = try await Self.stop(h)
        #expect(row.outcome == "finished", "\(row.note)")
        #expect(h.stub.count(.startStop) == 1)
        let sent = try #require(h.stub.requests(.startStop).first)
        #expect(sent.request.url?.path.hasSuffix("/v1/driver/station/stopSession") == true)
        let body = try #require(sent.request.httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        #expect((body["sessionId"] as? NSNumber)?.int64Value == PhoneStub.sessionId)
        #expect(body["deviceData"] != nil)
        #expect(body["deviceId"] == nil && body["portNumber"] == nil, "as the iPhone sends it")
        #expect(h.stub.count(.ack) == 1)
        let ack = try #require(h.stub.requests(.ack).first?.request.httpBody
            .flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        #expect((ack["ackId"] as? NSNumber)?.int64Value == 4711 && ack["action"] as? String == "stop_session")
        let steps = row.steps.filter { $0.label == StopAckNotes.stepLabel }
        #expect(steps.count == 1, "the acknowledgement is one summarised step")
    }

    @Test func watchOnlyRefusesStop() async throws {
        let h = try await Self.charging()
        defer { h.cleanup() }
        try await h.runtime.setWatchOnly(true)
        let row = try await Self.stop(h)
        #expect(row.outcome == "failed")
        #expect(row.note == "Watch-only is on; nothing was sent to ChargePoint")
        #expect(h.stub.count(.startStop) == 0)
    }

    @Test func anotherSessionIsNotStopped() async throws {
        let h = try await Self.charging()
        defer { h.cleanup() }
        let row = try await Self.stop(h, session: 9_999)
        #expect(row.outcome == "failed")
        #expect(row.note == ActionNotes.sessionChanged)
        #expect(row.note == "The charging session changed — check again")
        #expect(h.stub.count(.startStop) == 0)
    }

    @Test func aStopWithNoSessionIsNotSent() async throws {
        let h = try await Self.charging()
        defer { h.cleanup() }
        let row = try await Self.stop(h, session: nil)
        #expect(row.outcome == "failed")
        #expect(h.stub.count(.startStop) == 0)
    }

    @Test func aSessionThatCannotStopIsNotSent() async throws {
        let h = try await Self.charging()
        defer { h.cleanup() }
        h.stub.setDefault(.chargingDetail, .http(200, body: S.chargingDetail.replacingOccurrences(
            of: #""stop_charge_supported":true"#, with: #""stop_charge_supported":false"#)))
        let row = try await Self.stop(h)
        #expect(row.outcome == "failed")
        #expect(h.stub.count(.startStop) == 0)
    }

    @Test func anUncertainStopIsNeverRetried() async throws {
        let h = try await Self.charging()
        defer { h.cleanup() }
        h.stub.setDefault(.startStop, .http(500, body: "{}"))
        let row = try await Self.stop(h)
        #expect(row.outcome == "failed")
        #expect(row.note == ActionNotes.uncertain)
        #expect(h.stub.count(.startStop) == 1)
        #expect(h.stub.count(.ack) == 0)
    }

    @Test func aStopReplyWithNoAcknowledgementIdIsUncertainAtOnce() async throws {
        let h = try await Self.charging()
        defer { h.cleanup() }
        h.stub.setDefault(.startStop, .http(200, body: "{}"))
        let row = try await Self.stop(h)
        #expect(row.outcome == "failed")
        #expect(row.note == ActionNotes.uncertain)
        #expect(h.stub.count(.ack) == 0, "no polling for an id ChargePoint never gave")
    }

    /// On a session that is not brand-new (a 401 on a new one is not signed in again,
    /// `BrainActionsTests.aBrandNewSessionRefusedByTheAccountHostIsNotSignedInAgain`).
    @Test func aRefusedStopSignsInAgainAndTriesOnce() async throws {
        let h = try await Self.charging()
        defer { h.cleanup() }
        h.clock.advance(ReadPolicy.freshSession + 60)
        h.stub.script(.startStop, [.http(401, body: "{}")])
        let row = try await Self.stop(h)
        #expect(row.outcome == "finished", "\(row.note)")
        #expect(h.stub.count(.startStop) == 2)
        #expect(h.stub.count(.login) == 2)
    }

    /// A hanging acknowledgement never holds the step gate: other work runs meanwhile, and the
    /// stop turns uncertain when the wait's bound runs out.
    @Test func aHangingAcknowledgementIsBoundedAndOutsideTheGate() async throws {
        let h = try await Self.charging()
        defer { h.cleanup() }
        await h.runtime.setStopAckLimit(0.5)
        h.stub.hang(.ack)
        let command = BrainCommand(requestId: UUID(), source: .iphone, kind: .stop,
                                   stopTarget: StopTarget(sessionId: PhoneStub.sessionId))
        #expect(try await h.runtime.acceptCommand(command))
        let running = Task { await h.runtime.runCommand(command) }
        while h.stub.count(.ack) == 0 { await Task.yield() }
        // The ack hangs; the gate is free: a gated command finishes meanwhile.
        let check = BrainCommand(requestId: UUID(), source: .iphone, kind: .checkPlugs)
        #expect(try await h.runtime.acceptCommand(check))
        await h.runtime.runPlugCheck(check)
        #expect(try await h.row(check.requestId).outcome != StoreVocabulary.received)
        #expect(StoreVocabulary.inFlight.contains(try await h.row(command.requestId).outcome))
        await running.value
        let row = try await h.row(command.requestId)
        #expect(row.outcome == "failed")
        #expect(row.note == ActionNotes.uncertain)
    }

    // MARK: - Through the API

    static func post(_ h: APIHarness, _ body: [String: Any]) async throws -> (HTTPResponse.Status, String) {
        let buffer = jsonBody(body)
        return try await h.test { client in
            try await client.execute(uri: "/v1/command", method: .post, headers: authorized(), body: buffer) {
                ($0.status, $0.text)
            }
        }
    }

    @Test func theApiTakesOnlyAStopTargetNamingTheSession() async throws {
        let h = try await APIHarness.over(try await Self.charging())
        defer { h.cleanup() }
        await h.runtime.secrets.add(credentials: [apiSecret])
        let object = try await S.snapshotObject(h.runtime)
        #expect((object["capabilities"] as? [String: Any])?["stop"] as? Bool == true)
        let stopTarget = try #require(object["stopTarget"] as? [String: Any])
        #expect(Set(stopTarget.keys) == ["sessionId"])
        #expect((stopTarget["sessionId"] as? NSNumber)?.int64Value == PhoneStub.sessionId)
        #expect(object["target"] is NSNull, "a charging-only reading has no offer target, as in 0.2.3")
        let bad: [Any?] = [nil, NSNull(), [String: Any](), ["sessionId": NSNull()], ["sessionId": "5550001"],
                           ["sessionId": 0], ["sessionId": 5_550_001, "phase": "UNKNOWN"],
                           ["phase": "UNKNOWN", "stationIds": []]]
        for target in bad {
            var body: [String: Any] = ["command": "stop", "source": "iphone", "requestId": UUID().uuidString]
            if let target { body["target"] = target }
            let (status, text) = try await Self.post(h, body)
            #expect(status == .badRequest, "\(String(describing: target))")
            #expect(text.contains(APIInput.stopTargetRule), "\(text)")
        }
        let (accepted, _) = try await Self.post(h, ["command": "stop", "source": "iphone",
                                                    "requestId": UUID().uuidString, "target": stopTarget])
        #expect(accepted == .accepted)
        try await h.runtime.runtime.setWatchOnly(true)
        let (refused, _) = try await Self.post(h, ["command": "stop", "source": "iphone",
                                                   "requestId": UUID().uuidString, "target": stopTarget])
        #expect(refused == .conflict, "watch-only")
    }

    // MARK: - A session beside a still/done prompt (I3)

    /// The offer target never names the session: Still and Done match a prompt that a live
    /// session shares the reading with.
    @Test(arguments: [BrainCommandKind.still, .done])
    func stillAndDoneMatchBesideASession(_ kind: BrainCommandKind) async throws {
        let h = try await Self.charging("charging-prompt")
        defer { h.cleanup() }
        let object = try await S.snapshotObject(h)
        let raw = try #require(object["target"] as? [String: Any])
        #expect(Set(raw.keys) == ["phase", "stationIds", "deviceId", "port", "startMs"])
        #expect(object["stopTarget"] as? [String: Any] != nil, "the session is stoppable too")
        let target = try #require(APIInput.commandTarget(raw, kind: kind).value)
        let preflight = try cpOwnedObservation(statusJson: try S.phase("charging-prompt").status)
        #expect(preflight.identity.sessionID != nil)
        #expect(target.matches(preflight.identity))
        let command = BrainCommand(requestId: UUID(), source: .iphone, kind: kind, target: target)
        #expect(try await h.runtime.acceptCommand(command))
        await h.runtime.runCommand(command)
        let row = try await h.row(command.requestId)
        #expect(row.outcome == "finished", "\(kind): \(row.note)")
    }

    // MARK: - Every drawn key has its target; the iPhone decodes every target (B1, C1)

    @Test(arguments: S.phases.map(\.fixture))
    func everyDrawnKeyHasATargetTheIPhoneDecodes(_ name: String) async throws {
        let phase = try S.phase(name)
        let served = try await S.serve(phase)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(served.json.utf8)) as? [String: Any])
        let phone = try S.decode(JSONSerialization.data(withJSONObject: served.phone))
        let commands = Set(phone.display.keys.map(\.command))
        if let raw = object["target"] as? [String: Any] {
            // The iPhone's own decoder takes it (it refuses any key beyond its five).
            let decoded = try JSONDecoder().decode(HaBrainTarget.self, from: JSONSerialization.data(withJSONObject: raw))
            #expect(decoded.phase == raw["phase"] as? String, "\(name)")
        }
        let offerKeys = commands.subtracting(["open", "stop", cpCheckAgainCommand])
        if !offerKeys.isEmpty { #expect(object["target"] as? [String: Any] != nil, "\(name) draws \(offerKeys)") }
        if commands.contains("stop") {
            let stop = try #require(object["stopTarget"] as? [String: Any], "\(name) draws Stop")
            #expect(APIInput.stopTarget(stop).value != nil)
        } else {
            #expect(object["stopTarget"] is NSNull, "\(name)")
        }
    }
}
