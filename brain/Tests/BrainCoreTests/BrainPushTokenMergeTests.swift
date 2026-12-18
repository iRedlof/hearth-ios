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
}
