import Foundation
import HearthCore
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// `stop`: ends the charging session, as the iPhone's and Android's widgets do. An acting command
/// through the executor (watch-only, preflight, `cpPermits`, one send, an uncertain reply never
/// retried), naming the session it stops. And B1: an actionable card always has a `target`.
@Suite struct BrainStopTests {
    typealias S = PhoneStub

    /// Signed in, watch-only off, charging a stoppable session.
    static func charging() async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.make(stub: S.stub(try S.phase("charging")))
        h.stub.confirmActions()
        await h.runtime.tick()
        try await h.runtime.setWatchOnly(false)
        #expect(await h.runtime.actsAllowed)
        return h
    }

    static func sessionTarget(_ session: Int64 = PhoneStub.sessionId) -> CommandTarget {
        CommandTarget(phase: "UNKNOWN", stationIds: [], deviceId: .absent, port: .absent, startMs: .absent,
                      sessionId: .value(session))
    }

    static func stop(_ h: RuntimeHarness, target: CommandTarget? = sessionTarget()) async throws -> RequestRow {
        let command = BrainCommand(requestId: UUID(), source: .iphone, kind: .stop, target: target)
        #expect(try await h.runtime.acceptCommand(command))
        await h.runtime.runCommand(command)
        return try await h.row(command.requestId)
    }

    @Test func stopSendsTheIPhonesStopSessionOnce() async throws {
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
        #expect(h.stub.count(.ack) == 1, "its acknowledgement confirmed")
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
        let row = try await Self.stop(h, target: Self.sessionTarget(9_999))
        #expect(row.outcome == "failed")
        #expect(row.note == ActionNotes.offerChanged)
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
    }

    @Test func aRefusedStopSignsInAgainAndTriesOnce() async throws {
        let h = try await Self.charging()
        defer { h.cleanup() }
        h.stub.script(.startStop, [.http(401, body: "{}")])
        let row = try await Self.stop(h)
        #expect(row.outcome == "finished", "\(row.note)")
        #expect(h.stub.count(.startStop) == 2)
        #expect(h.stub.count(.login) == 2)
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

    @Test func theApiNeedsATargetAndAdvertisesStop() async throws {
        let h = APIHarness.over(try await Self.charging())
        defer { h.cleanup() }
        await h.runtime.secrets.add(credentials: [apiSecret])
        let (status, text) = try await Self.post(h, ["command": "stop", "source": "iphone",
                                                     "requestId": UUID().uuidString])
        #expect(status == .badRequest)
        #expect(text.contains(APIInput.targetRequired))
        let object = try await S.snapshotObject(h.runtime)
        #expect((object["capabilities"] as? [String: Any])?["stop"] as? Bool == true)
        // The snapshot's own target is the one stop takes.
        let target = try #require(object["target"] as? [String: Any])
        #expect((target["sessionId"] as? NSNumber)?.int64Value == PhoneStub.sessionId)
        let (accepted, _) = try await Self.post(h, ["command": "stop", "source": "iphone",
                                                    "requestId": UUID().uuidString, "target": target])
        #expect(accepted == .accepted)
        try await h.runtime.runtime.setWatchOnly(true)
        let (refused, _) = try await Self.post(h, ["command": "stop", "source": "iphone",
                                                   "requestId": UUID().uuidString, "target": target])
        #expect(refused == .conflict, "watch-only")
    }

    // MARK: - B1: a drawn key always has its target

    @Test(arguments: S.phases.map(\.fixture))
    func everyDrawnKeyHasATarget(_ name: String) async throws {
        let phase = try S.phase(name)
        let served = try await S.serve(phase)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(served.json.utf8)) as? [String: Any])
        let phone = try S.decode(JSONSerialization.data(withJSONObject: served.phone))
        let acting = phone.display.keys.filter { $0.command != "open" && $0.command != cpCheckAgainCommand }
        guard !acting.isEmpty else {
            #expect(object["target"] is NSNull, "nothing actionable: \(name)")
            return
        }
        let raw = try #require(object["target"] as? [String: Any], "\(name) draws \(acting.map(\.command))")
        let parsed = try #require(APIInput.commandTarget(raw, kind: .stop).value ?? APIInput.commandTarget(raw, kind: .accept).value)
        let preflight = try cpOwnedObservation(statusJson: phase.status,
            details: CpDetailEvidence(chargingSessionID: try cpOwnedObservation(statusJson: phase.status).identity.sessionID,
                                      chargingJson: phase.charging))
        #expect(parsed.matches(preflight.identity), "\(name)")
    }
}
