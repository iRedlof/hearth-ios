import Foundation
import Testing
@testable import BrainCore

/// The phone's push tokens and the owner's APNs key: owner-only files under /data, never in
/// run.json or a backup, every value a registered secret (Phase 3b B2, B3).
@Suite struct BrainPushStoreTests {
    // MARK: - Tokens

    /// QA-47 (0.3.30): a registration replaces what it sends (the showing activities) and keeps a
    /// token it leaves out; it clears one only by name (`clearTokens`).
    @Test func registrationReplacesWhatItSendsAndKeepsWhatItLeavesOut() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device(activities: [PushFixtures.activity]))
        try await h.center.register(PushFixtures.device(alert: nil, start: nil, activities: [PushFixtures.otherActivity]))

        let device = try #require(await h.center.device(PushFixtures.deviceA))
        #expect(device.alertToken == PushFixtures.alert, "kept: left out")
        #expect(device.pushToStartToken == PushFixtures.start, "kept: left out")
        #expect(device.activityTokens == [PushFixtures.otherActivity])
        try await h.center.register(PushFixtures.device(alert: nil, start: nil, activities: [PushFixtures.otherActivity]),
                                    merge: PushRegistrationMerge(clears: [.alert, .pushToStart]))
        let cleared = try #require(await h.center.device(PushFixtures.deviceA))
        #expect(cleared.alertToken == nil && cleared.pushToStartToken == nil, "cleared by name")
        #expect(await h.center.status == PushStatus(configured: false, devices: 1,
                                                   target: PushTarget(deviceId: "4f2a", lastSeenAt: t0)))
    }

    @Test func emptyRegistrationForgetsTheDevice() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device())
        try await h.center.register(PushFixtures.device(alert: nil, start: nil, activities: []))

        #expect(await h.center.device(PushFixtures.deviceA) == nil)
        #expect(await h.center.status.devices == 0)
    }

    @Test func fifthDeviceEvictsTheOldest() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        let ids = (0..<5).map { UUID(uuidString: "00000000-0000-4000-8000-00000000000\($0)")!.uuidString.lowercased() }
        for (index, id) in ids.enumerated() {
            let own = PushFixtures.token(Character(String(index)))
            try await h.center.register(PushFixtures.device(id, alert: own, start: nil, at: t0 + Double(index)))
        }
        #expect(await h.center.device(ids[0]) == nil, "the oldest registration goes")
        #expect(await h.center.status.devices == PushBook.maxDevices)
        #expect(await h.center.offPhoneDevice()?.deviceId == ids[4])
    }

    @Test func aTokenMovesToThePhoneThatRegistersItLast() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device(PushFixtures.deviceA))
        // A reinstall: a new install id, the same alert token.
        try await h.center.register(PushFixtures.device(PushFixtures.deviceB, start: nil))

        #expect(await h.center.device(PushFixtures.deviceA) == nil, "the same phone: the old install goes (0.2.8)")
        #expect(await h.center.device(PushFixtures.deviceB)?.alertToken == PushFixtures.alert)
        #expect(!(await h.secrets.all()).contains(PushFixtures.start), "the old install's tokens are dead")
    }

    /// I3: a phone opening Hearth again (the same tokens) is not "newer" than one that first
    /// registered after it.
    @Test func aRefreshedRegistrationIsNotNewer() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device(PushFixtures.deviceA, at: t0))
        try await h.center.register(PushFixtures.device(PushFixtures.deviceB, alert: PushFixtures.token("e"),
                                                         start: nil, at: t0 + 1))
        try await h.center.register(PushFixtures.device(PushFixtures.deviceA, at: t0 + 2))
        #expect(await h.center.offPhoneDevice()?.deviceId == PushFixtures.deviceB)
        #expect(await h.center.device(PushFixtures.deviceA)?.registeredAt == t0, "first registration kept")
    }

    @Test func aDroppedTokenIsNoLongerASecret() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device(activities: [PushFixtures.activity]))
        try await h.center.register(PushFixtures.device(activities: [PushFixtures.otherActivity]))
        let secrets = await h.secrets.all()
        #expect(!secrets.contains(PushFixtures.activity), "a replaced token is evicted")
        #expect(secrets.contains(PushFixtures.otherActivity))
    }

    @Test func aKeyNeverPrintsItself() throws {
        let key = try PushFixtures.key()
        for text in [String(describing: key), String(reflecting: key), "\(key)"] {
            #expect(!text.contains("PRIVATE KEY"))
            #expect(text.contains("TESTKEY001"))
        }
    }

    @Test func theKeysOneLineBodyIsASecretToo() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        let key = try PushFixtures.key()
        try await h.center.saveKey(key)
        let body = key.pem.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        #expect(await h.secrets.all().contains(body))
    }

    @Test func tokensSurviveARestartInAnOwnerOnlyFile() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device(activities: [PushFixtures.activity]))

        let attributes = try FileManager.default.attributesOfItem(atPath: h.file("push-tokens.json").path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let again = try await h.restarted()
        #expect(await again.center.device(PushFixtures.deviceA)?.activityTokens == [PushFixtures.activity])
        // Loaded tokens are secrets of the new process too.
        #expect(await again.secrets.all().contains(PushFixtures.activity))
    }

    @Test func tokensAreRegisteredAsSecrets() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device(activities: [PushFixtures.activity]))
        let secrets = await h.secrets.all()
        for token in [PushFixtures.alert, PushFixtures.start, PushFixtures.activity] {
            #expect(secrets.contains(token))
        }
        #expect(!h.logs.lines.joined().contains(PushFixtures.activity))
        #expect(h.logs.lines.contains { $0.contains("iPhone (…4f2a)") }, "devices are named by their last 4")
    }

    @Test func damagedFileMeansNoDevices() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try Data("{not json".utf8).write(to: h.file("push-tokens.json"))
        #expect(await h.center.status.devices == 0)
        #expect(h.logs.lines.contains { $0.contains("push-tokens.json could not be read") })
        // Registering again replaces it.
        try await h.center.register(PushFixtures.device())
        #expect(await h.center.status.devices == 1)
    }

    // MARK: - The APNs key

    @Test func savesAValidKey() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        let pem = PushFixtures.pem()
        let key = try ApnsKey.validated(keyId: "TESTKEY001", teamId: "TESTTEAM01", pem: pem)
        try await h.center.saveKey(key)

        #expect(await h.center.status.configured)
        let attributes = try FileManager.default.attributesOfItem(atPath: h.file("apns-key.json").path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(await h.secrets.all().contains(key.pem))
        #expect(h.logs.lines.contains { $0.contains("APNs key TESTKEY001 saved") })
        #expect(!h.logs.lines.joined().contains("PRIVATE KEY"))
        let again = try await h.restarted()
        #expect(await again.center.status.configured)
        #expect(await again.secrets.all().contains(key.pem))
    }

    @Test func refusesANonP256Key() {
        #expect(throws: ApnsKeyError.notP256) {
            try ApnsKey.validated(keyId: "TESTKEY001", teamId: "TESTTEAM01",
                                  pem: "-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----")
        }
    }

    @Test(arguments: ["short", "lowercase01", "TESTKEY0011", "TEST-KEY01"])
    func refusesABadKeyId(_ id: String) {
        #expect(throws: ApnsKeyError.badKeyId) { try ApnsKey.validated(keyId: id, teamId: "TESTTEAM01", pem: PushFixtures.pem()) }
        #expect(throws: ApnsKeyError.badTeamId) { try ApnsKey.validated(keyId: "TESTKEY001", teamId: id, pem: PushFixtures.pem()) }
    }

    @Test func aPEMWithItsLineBreaksLostStillLoads() throws {
        // A key pasted through a one-line field: the header, body and footer on one line.
        let flat = PushFixtures.pem().replacingOccurrences(of: "\n", with: " ")
        let key = try ApnsKey.validated(keyId: "TESTKEY001", teamId: "TESTTEAM01", pem: flat)
        #expect(key.pem.hasPrefix("-----BEGIN PRIVATE KEY-----\n"))
    }

    @Test func forgetRemovesTheFile() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.saveKey(try PushFixtures.key())
        try await h.center.forgetKey()
        #expect(await !h.center.status.configured)
        #expect(!FileManager.default.fileExists(atPath: h.file("apns-key.json").path))
    }
}
