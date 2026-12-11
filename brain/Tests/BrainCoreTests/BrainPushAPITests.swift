import Foundation
import HearthCore
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// The push routes (Phase 3b B4): `POST /v1/push/register`, `PUT`/`DELETE /v1/push/key`, the
/// command's `deviceId`, and the snapshot's `push` block. No refusal ever quotes what was sent.
@Suite struct BrainPushAPITests {
    static func registration(_ changes: [String: Any] = [:]) -> [String: Any] {
        var body: [String: Any] = [
            "deviceId": PushFixtures.deviceA.uppercased(), "environment": "sandbox", "scope": PushFixtures.scope,
            "alertToken": PushFixtures.alert.uppercased(), "pushToStartToken": PushFixtures.start,
            "activityTokens": [PushFixtures.activity],
        ]
        for (key, value) in changes { body[key] = value }
        return body
    }

    static func send(_ h: APIHarness, _ uri: String, _ method: HTTPRequest.Method, _ body: [String: Any]?)
        async throws -> (HTTPResponse.Status, String) {
        let buffer = body.map(jsonBody) ?? ByteBuffer()
        return try await h.test { client in
            try await client.execute(uri: uri, method: method, headers: authorized(), body: buffer) { ($0.status, $0.text) }
        }
    }

    // MARK: - Registration

    @Test func registerStoresTheTokens() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        let (status, text) = try await Self.send(h, "/v1/push/register", .post, Self.registration())
        #expect(status == .noContent, "\(text)")

        let device = try #require(await h.runtime.runtime.pushes.device(PushFixtures.deviceA))
        #expect(device.environment == .sandbox)
        #expect(device.scope == PushFixtures.scope)
        #expect(device.alertToken == PushFixtures.alert, "tokens and ids are kept in lowercase")
        #expect(device.pushToStartToken == PushFixtures.start)
        #expect(device.activityTokens == [PushFixtures.activity])
        #expect(device.registeredAt == t0)
        #expect(!h.allLogs.joined().contains(PushFixtures.alert))
    }

    @Test func anEmptyRegistrationForgetsThePhone() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        _ = try await Self.send(h, "/v1/push/register", .post, Self.registration())
        let empty = Self.registration(["alertToken": NSNull(), "pushToStartToken": NSNull(), "activityTokens": []])
        #expect(try await Self.send(h, "/v1/push/register", .post, empty).0 == .noContent)
        #expect(await h.runtime.runtime.pushes.device(PushFixtures.deviceA) == nil)
    }

    @Test(arguments: [
        (["deviceId": "not-a-uuid"], "deviceId must be a UUID"),
        (["environment": "development"], "environment must be sandbox or production"),
        (["scope": ""], "scope must be 1 to 128 printable characters"),
        (["scope": String(repeating: "s", count: 129)], "scope must be 1 to 128 printable characters"),
        (["alertToken": "zz-not-hex-zz"], "alertToken must be a hex push token or null"),
        (["pushToStartToken": 42], "pushToStartToken must be a hex push token or null"),
        (["activityTokens": "c0ffee"], "activityTokens must be a list of at most 4 hex push tokens"),
        (["activityTokens": Array(repeating: PushFixtures.activity, count: 5)],
         "activityTokens must be a list of at most 4 hex push tokens"),
        (["activityTokens": [String(repeating: "a", count: 63)]],
         "activityTokens must be a list of at most 4 hex push tokens"),
    ] as [([String: any Sendable], String)])
    func registerRefusesABadBody(_ change: [String: any Sendable], _ message: String) async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        let (status, text) = try await Self.send(h, "/v1/push/register", .post, Self.registration(change))
        #expect(status == .badRequest)
        #expect(text == #"{"error":"\#(message)"}"#)
        #expect(await h.runtime.runtime.pushes.status.devices == 0)
    }

    /// Brain 0.3.2: the phone's start of its activity, seconds since 1970 by its clock.
    @Test func registerKeepsTheActivitysStart() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        let started = t0.timeIntervalSince1970 - 3.5
        let (status, text) = try await Self.send(h, "/v1/push/register", .post,
                                                 Self.registration(["activityStartedAt": started]))
        #expect(status == .noContent, "\(text)")
        let device = try #require(await h.runtime.runtime.pushes.device(PushFixtures.deviceA))
        #expect(device.activityStartedAt == Date(timeIntervalSince1970: started))
        // Without an activity it means nothing.
        _ = try await Self.send(h, "/v1/push/register", .post,
                                Self.registration(["activityStartedAt": started, "activityTokens": []]))
        #expect(await h.runtime.runtime.pushes.device(PushFixtures.deviceA)?.activityStartedAt == nil)
    }

    /// Re-review of #146: a phone clock far ahead must not pin the brain's Live Activity times hours
    /// ahead (they are kept across a restart in run.json): the start is taken at most 60 s after
    /// the brain's now.
    @Test func anActivityStartFarAheadIsCappedAMinuteAfterNow() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        let (status, _) = try await Self.send(h, "/v1/push/register", .post,
                                              Self.registration(["activityStartedAt": t0.timeIntervalSince1970 + 6 * 3600]))
        #expect(status == .noContent)
        #expect(await h.runtime.runtime.pushes.device(PushFixtures.deviceA)?.activityStartedAt == t0 + 60)
        _ = try await Self.send(h, "/v1/push/register", .post,
                                Self.registration(["activityStartedAt": t0.timeIntervalSince1970 + 30]))
        #expect(await h.runtime.runtime.pushes.device(PushFixtures.deviceA)?.activityStartedAt == t0 + 30,
                "within a minute: as sent")
    }

    @Test(arguments: ["soon", true, -1.0, 99_999_999_999.0] as [any Sendable])
    func registerRefusesABadActivityStart(_ value: any Sendable) async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        let (status, text) = try await Self.send(h, "/v1/push/register", .post,
                                                 Self.registration(["activityStartedAt": value]))
        #expect(status == .badRequest)
        #expect(text == #"{"error":"activityStartedAt must be seconds since 1970 or null"}"#)
    }

    @Test func registerRefusesAnUnknownKey() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        let (status, text) = try await Self.send(h, "/v1/push/register", .post, Self.registration(["token": "x"]))
        #expect(status == .badRequest)
        #expect(text == #"{"error":"Unknown key in the registration"}"#)
    }

    // MARK: - The key

    @Test func theKeyRoundTrip() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        let pem = PushFixtures.pem()
        let (status, text) = try await Self.send(h, "/v1/push/key", .put,
                                                 ["keyId": "TESTKEY001", "teamId": "TESTTEAM01", "key": pem])
        #expect(status == .ok)
        #expect(text == #"{"configured":true,"keyId":"TESTKEY001","teamId":"TESTTEAM01"}"#, "never the key itself")
        #expect(await h.runtime.runtime.pushes.status.configured)
        #expect(!h.allLogs.joined().contains("PRIVATE KEY"))

        #expect(try await Self.send(h, "/v1/push/key", .delete, nil).0 == .noContent)
        #expect(await !h.runtime.runtime.pushes.status.configured)
    }

    @Test func aBadKeyIs400AndKeepsNothing() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        let (status, text) = try await Self.send(h, "/v1/push/key", .put,
                                                 ["keyId": "TESTKEY001", "teamId": "TESTTEAM01", "key": "nope"])
        #expect(status == .badRequest)
        #expect(text == #"{"error":"\#(ApnsKeyError.notP256.description)"}"#)
        let missing = try await Self.send(h, "/v1/push/key", .put, ["keyId": "TESTKEY001"])
        #expect(missing.0 == .badRequest)
        #expect(missing.1 == #"{"error":"keyId, teamId and key are required"}"#)
        #expect(await !h.runtime.runtime.pushes.status.configured)
    }

    // MARK: - The snapshot

    @Test func theSnapshotSaysWhetherPushesAreSetUp() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        var push = try await Self.snapshotPush(h)
        #expect(push["configured"] as? Bool == false)
        #expect(push["devices"] as? Int == 0)
        #expect(push["target"] is NSNull, "an explicit null with no phone")

        try await h.runtime.runtime.pushes.saveKey(try PushFixtures.key())
        _ = try await Self.send(h, "/v1/push/register", .post, Self.registration())
        push = try await Self.snapshotPush(h)
        #expect(push["configured"] as? Bool == true)
        #expect(push["devices"] as? Int == 1)
        #expect(Set(push.keys) == ["configured", "devices", "target"])
    }

    /// `push.target` names the phone an off-phone run would be pushed to by its last 4 only, and
    /// when it was last seen; never the whole id or a token.
    @Test func theSnapshotNamesThePushTargetByItsLastFour() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        _ = try await Self.send(h, "/v1/push/register", .post, Self.registration())
        let (_, text) = try await Self.send(h, "/v1/snapshot", .get, nil)
        let body = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let target = try #require((body["push"] as? [String: Any])?["target"] as? [String: Any])
        #expect(Set(target.keys) == ["deviceId", "lastSeenAt"])
        #expect(target["deviceId"] as? String == "4f2a")
        #expect((target["lastSeenAt"] as? String)?.hasSuffix("-08:00") == true, "an ISO date in the HA time zone")
        for secret in [PushFixtures.deviceA, PushFixtures.alert, PushFixtures.start, PushFixtures.activity] {
            #expect(!text.lowercased().contains(secret))
        }
    }

    static func snapshotPush(_ h: APIHarness) async throws -> [String: Any] {
        let (_, text) = try await send(h, "/v1/snapshot", .get, nil)
        let body = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        return try #require(body["push"] as? [String: Any])
    }

    // MARK: - The command's phone

    @Test func commandDeviceIdOnlyFromIphone() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        let fromDashboard: [String: Any] = ["command": "signIn", "source": "dashboard",
                                            "requestId": UUID().uuidString, "deviceId": PushFixtures.deviceA]
        var (status, text) = try await Self.send(h, "/v1/command", .post, fromDashboard)
        #expect(status == .badRequest)
        #expect(text == #"{"error":"deviceId is only for source iphone"}"#)

        let badId: [String: Any] = ["command": "signIn", "source": "iphone", "requestId": UUID().uuidString,
                                    "deviceId": "phone-1"]
        (status, text) = try await Self.send(h, "/v1/command", .post, badId)
        #expect(status == .badRequest)
        #expect(text == #"{"error":"deviceId must be a UUID"}"#)
    }

    @Test func aJoinFromThePhoneTiesTheRunToIt() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        h.runtime.stub.confirmActions()
        await h.runtime.runtime.tick()
        try await h.runtime.runtime.setWatchOnly(false)
        var settings = await h.runtime.runtime.settings
        settings.location = BrainActionsTests.location
        try await h.runtime.runtime.saveSettings(settings)
        h.runtime.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        h.runtime.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        let consumer = Task { await h.commands.run(on: h.runtime.runtime) }
        defer { consumer.cancel() }

        let join: [String: Any] = ["command": "join", "source": "iphone", "requestId": UUID().uuidString,
                                   "deviceId": PushFixtures.deviceA.uppercased()]
        #expect(try await Self.send(h, "/v1/command", .post, join).0 == .accepted)
        let runtime = h.runtime.runtime
        #expect(await eventually { await runtime.runRecord?.deviceId == PushFixtures.deviceA })
    }
}
