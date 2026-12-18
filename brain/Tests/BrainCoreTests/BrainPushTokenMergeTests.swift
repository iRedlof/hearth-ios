import Foundation
import HearthCore
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// QA-47 (2026-12-17): a registration with no push-to-start token (12-15 08:11 PT) replaced the
/// phone's whole record, erasing the kept token, and the owner's widget Joins started no Live
/// Activity for 3 days. A registration now merges: a token field left out or null keeps the kept
/// token. A kept token goes only on APNs' invalid-token answer, a forget (a registration with no
/// token at all) or an unlink, another install registering it, or a registration that names the
/// field in `clearTokens`.
@Suite struct BrainPushTokenMergeTests {
    typealias A = BrainPushAPITests

    static func register(_ h: APIHarness, _ changes: [String: Any]) async throws {
        let (status, text) = try await A.send(h, "/v1/push/register", .post, A.registration(changes))
        #expect(status == .noContent, "\(text)")
    }

    static func device(_ h: APIHarness, _ id: String = PushFixtures.deviceA) async -> PushDevice? {
        await h.runtime.runtime.pushes.device(id)
    }

    @Test func aRegistrationWithoutThePushToStartTokenKeepsIt() async throws {
        let api = try await APIHarness.make()
        defer { api.cleanup() }
        try await Self.register(api, ["widgetToken": PushFixtures.widget])
        // 12-15 08:11: the phone's registration has no push-to-start (null) and no widget (left out).
        try await Self.register(api, ["pushToStartToken": NSNull(), "activityTokens": []])
        let kept = try #require(await Self.device(api))
        #expect(kept.pushToStartToken == PushFixtures.start, "kept: not in this registration")
        #expect(kept.widgetToken == PushFixtures.widget, "kept: left out")
        #expect(kept.alertToken == PushFixtures.alert)
        #expect(kept.activityTokens.isEmpty, "the list sent is the phone's showing activities: none")
        await api.runtime.runtime.journal.flush()
        let lines = await api.runtime.runtime.journal.entries(since: t0 - 60, limit: 100).entries
            .filter { $0.kind == .registration }
        let note = try #require(lines.last?.note)
        #expect(note.contains("kept push-to-start token (not in this registration)"), "\(note)")
        #expect(note.contains("kept widget token (not in this registration)"), "\(note)")
        #expect(lines.last?.pushToStartTokens == 1)
        #expect(!note.contains(PushFixtures.start), "never a token value")
    }

    @Test func theNextWidgetJoinIsStartedByPushWithTheKeptToken() async throws {
        let h = try await RuntimeHarness.auto(acceptMode: .lastTwoMinutes, run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([PushFixtures.device(activities: [])])
        // The phone registers again without the push-to-start token (as on 12-15).
        try await h.runtime.pushes.register(PushFixtures.device(start: nil, activities: []),
                                            merge: PushRegistrationMerge(activitiesGiven: true))
        #expect(await h.runtime.pushes.device(PushFixtures.deviceA)?.pushToStartToken == PushFixtures.start)
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        #expect(try await h.phoneCommand(.join, via: .widget).outcome == "finished")
        await h.runFor(60)
        let starts = await h.pushesSent().filter { $0.token == PushFixtures.start }
        #expect(starts.count == 1, "the widget Join's Live Activity started by push")
    }

    @Test func clearTokensClearsOnPurpose() async throws {
        let api = try await APIHarness.make()
        defer { api.cleanup() }
        try await Self.register(api, ["widgetToken": PushFixtures.widget])
        try await Self.register(api, ["pushToStartToken": NSNull(), "clearTokens": ["pushToStartToken", "widgetToken"]])
        let device = try #require(await Self.device(api))
        #expect(device.pushToStartToken == nil && device.widgetToken == nil)
        #expect(device.alertToken == PushFixtures.alert)
        for bad: Any in [["nope"], "pushToStartToken", [1]] {
            let (status, _) = try await A.send(api, "/v1/push/register", .post, A.registration(["clearTokens": bad]))
            #expect(status == .badRequest, "\(bad)")
        }
    }

    @Test func aRegistrationWithNoTokenStillForgetsThePhone() async throws {
        let api = try await APIHarness.make()
        defer { api.cleanup() }
        try await Self.register(api, [:])
        try await Self.register(api, ["alertToken": NSNull(), "pushToStartToken": NSNull(), "activityTokens": []])
        #expect(await Self.device(api) == nil, "the phone's forget (leaving brain mode) is unchanged")
    }

    @Test func anApns410OnTheStartDropsTheKeptToken() async throws {
        let h = try await RuntimeHarness.auto(acceptMode: .lastTwoMinutes, run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([PushFixtures.device(activities: [])])
        try await h.runtime.pushes.register(PushFixtures.device(start: nil, activities: []),
                                            merge: PushRegistrationMerge(activitiesGiven: true))
        h.apns.reply(.status(410, reason: "Unregistered"))
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        #expect(try await h.phoneCommand(.join, via: .widget).outcome == "finished")
        await h.runFor(60)
        _ = await h.pushesSent()
        #expect(await h.runtime.pushes.device(PushFixtures.deviceA)?.pushToStartToken == nil, "APNs said it is gone")
        // The next registration without it keeps nothing: there is nothing kept.
        try await h.runtime.pushes.register(PushFixtures.device(start: nil, activities: []),
                                            merge: PushRegistrationMerge(activitiesGiven: true))
        #expect(await h.runtime.pushes.device(PushFixtures.deviceA)?.pushToStartToken == nil)
    }

    @Test func aNewInstallTakingTheTokenRemovesItFromTheOldOne() async throws {
        let api = try await APIHarness.make()
        defer { api.cleanup() }
        try await Self.register(api, [:])
        // Another install registers the same push-to-start token (its own alert token).
        try await Self.register(api, ["deviceId": PushFixtures.deviceB, "alertToken": PushFixtures.token("e"),
                                      "activityTokens": []])
        #expect(await Self.device(api, PushFixtures.deviceB)?.pushToStartToken == PushFixtures.start)
        #expect(await Self.device(api)?.pushToStartToken == nil)
        // The old install registering again without it does not take it back.
        try await Self.register(api, ["pushToStartToken": NSNull()])
        #expect(await Self.device(api)?.pushToStartToken == nil)
        #expect(await Self.device(api, PushFixtures.deviceB)?.pushToStartToken == PushFixtures.start)
    }

    /// Each account keeps its own phones' tokens: a token is never kept from another account.
    @Test func aKeptTokenNeverCrossesAccounts() async throws {
        let h = try await HostHarness.make(ids: [PhoneRoutesTests.accountA, PhoneRoutesTests.accountB])
        defer { h.cleanup() }
        _ = try await h.linked(UUID(), nickname: "A")
        _ = try await h.linked(UUID(), nickname: "B")
        let a = try #require(h.accounts[PhoneRoutesTests.accountA])
        let b = try #require(h.accounts[PhoneRoutesTests.accountB])
        try await a.runtime.pushes.register(PushFixtures.device(activities: []))
        try await b.runtime.pushes.register(PushFixtures.device(start: nil, activities: []),
                                            merge: PushRegistrationMerge(activitiesGiven: true))
        #expect(await b.runtime.pushes.device(PushFixtures.deviceA)?.pushToStartToken == nil)
        #expect(await a.runtime.pushes.device(PushFixtures.deviceA)?.pushToStartToken == PushFixtures.start)
    }

    @Test func leftOutActivityTokensAreKeptButASentListReplaces() {
        let before = PushFixtures.device(activities: [PushFixtures.activity])
        let none = PushFixtures.device(start: nil, activities: [])
        #expect(PushRegistrationMerge(activitiesGiven: false).merged(none, over: before).device.activityTokens
            == [PushFixtures.activity])
        #expect(PushRegistrationMerge(activitiesGiven: true).merged(none, over: before).device.activityTokens.isEmpty)
    }

    // MARK: - Review round (independent review of #232)

    /// One registration from install A that leaves the push-to-start token out, with `during` run at
    /// the registration's last suspension (where a forget or a claim can land).
    static func staleRegistration(_ h: PushHarness, during: @escaping @Sendable () async -> Void) async throws {
        let center = h.center
        // Once only: a registration inside the hook (another install's claim) must not re-enter it.
        await h.center.setRegistrationHook {
            await center.setRegistrationHook(nil)
            await during()
        }
        try await h.center.register(PushFixtures.device(start: nil, activities: []),
                                    merge: PushRegistrationMerge(activitiesGiven: true))
        await h.center.setRegistrationHook(nil)
    }

    @Test func aForgetDuringARegistrationIsNeverUndone() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device(activities: []))
        let center = h.center
        try await Self.staleRegistration(h) { await center.forget(PushFixtures.start) } // APNs: 410
        #expect(await h.center.device(PushFixtures.deviceA)?.pushToStartToken == nil)
        #expect(await h.center.device(PushFixtures.deviceA)?.alertToken == PushFixtures.alert)
    }

    /// A forget of a token at the hook, by a registration that sends it again: the token written
    /// back is a registered secret afterwards (the backup and log redaction keep covering it).
    @Test func aTokenWrittenBackAfterAConcurrentForgetIsStillASecret() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device(activities: []))
        let center = h.center
        await h.center.setRegistrationHook {
            await center.setRegistrationHook(nil)
            await center.forget(PushFixtures.start)
        }
        try await h.center.register(PushFixtures.device(activities: [])) // sends the token again
        #expect(await h.center.device(PushFixtures.deviceA)?.pushToStartToken == PushFixtures.start)
        #expect(await h.secrets.all().contains(PushFixtures.start), "the token kept is a secret")
    }

    @Test func anUnlinkDuringARegistrationKeepsNothingFromBefore() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device(activities: [], widget: PushFixtures.widget))
        let center = h.center
        try await Self.staleRegistration(h) { await center.forgetDevice(PushFixtures.deviceA, ending: nil) }
        let device = await h.center.device(PushFixtures.deviceA)
        #expect(device?.pushToStartToken == nil && device?.widgetToken == nil,
                "the registration after the unlink is the phone's only state: no kept token comes back")
    }

    @Test func anotherInstallsClaimDuringAStaleRegistrationStands() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device(activities: []))
        let center = h.center
        let claimant = PushFixtures.device(PushFixtures.deviceB, alert: PushFixtures.token("e"), activities: [])
        try await Self.staleRegistration(h) { try? await center.register(claimant) }
        #expect(await h.center.device(PushFixtures.deviceB)?.pushToStartToken == PushFixtures.start)
        #expect(await h.center.device(PushFixtures.deviceA)?.pushToStartToken == nil, "the claim is not undone")
    }

    /// A Debug (sandbox) install replaced by TestFlight's (production) over the top: nothing kept.
    @Test func nothingIsMergedAcrossEnvironmentsOrScopes() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device(environment: .sandbox, activities: [], widget: PushFixtures.widget))
        try await h.center.register(PushFixtures.device(environment: .production, start: nil, activities: []),
                                    merge: PushRegistrationMerge(activitiesGiven: true))
        let device = try #require(await h.center.device(PushFixtures.deviceA))
        #expect(device.environment == .production)
        #expect(device.pushToStartToken == nil && device.widgetToken == nil, "a sandbox token never goes to production")
        let other = PushDevice(deviceId: PushFixtures.deviceA, environment: .production, scope: "scope-other",
                               alertToken: PushFixtures.alert, pushToStartToken: nil, activityTokens: [],
                               registeredAt: t0)
        try await h.center.register(PushFixtures.device(environment: .production, activities: []))
        try await h.center.register(other, merge: PushRegistrationMerge(activitiesGiven: true))
        #expect(await h.center.device(PushFixtures.deviceA)?.pushToStartToken == nil, "another scope: replaced")
    }

    /// `activityTokens` left out keeps the list; null or [] replaces it with none.
    @Test(arguments: [("omitted", true), ("null", false), ("empty", false)])
    func activityTokensOmittedNullOrEmpty(_ form: String, keeps: Bool) async throws {
        let api = try await APIHarness.make()
        defer { api.cleanup() }
        try await Self.register(api, [:])
        var body = A.registration(["pushToStartToken": NSNull()])
        switch form {
        case "omitted": body.removeValue(forKey: "activityTokens")
        case "null": body["activityTokens"] = NSNull()
        default: body["activityTokens"] = [String]()
        }
        let (status, text) = try await A.send(api, "/v1/push/register", .post, body)
        #expect(status == .noContent, "\(text)")
        let tokens = await Self.device(api)?.activityTokens
        #expect(tokens == (keeps ? [PushFixtures.activity] : []), "\(form)")
    }

    @Test func aFieldBothSentAndClearedIsRefused() async throws {
        let api = try await APIHarness.make()
        defer { api.cleanup() }
        let (status, text) = try await A.send(api, "/v1/push/register", .post,
                                              A.registration(["clearTokens": ["pushToStartToken"]]))
        #expect(status == .badRequest)
        #expect(text.contains("clearTokens names pushToStartToken, which this registration also sends"), "\(text)")
        #expect(!text.contains(PushFixtures.start))
        let twice = A.registration(["pushToStartToken": NSNull(), "clearTokens": ["pushToStartToken", "pushToStartToken"]])
        #expect(try await A.send(api, "/v1/push/register", .post, twice).0 == .noContent, "a field named twice is fine")
    }

}
