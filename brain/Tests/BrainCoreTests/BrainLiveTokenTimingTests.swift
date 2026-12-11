import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// The production timeline of 2026-12-11 (acc_XWYYWZD0): the phone registers with no Live
/// Activity token, joins, turns Auto on, and only then registers its activity's token. Auto
/// accepts the offer and the hold follows. The activity must end up showing the hold.
@Suite struct BrainLiveTokenTimingTests {
    /// The phone's registration once its own activity is up.
    static let withActivity = PushFixtures.device(activities: [PushFixtures.activity])

    static func activityUpdates(_ h: RuntimeHarness) async throws -> [CpLivePhase] {
        try await h.pushesSent().filter { $0.token == PushFixtures.activity && $0.event == "update" }
            .map { try $0.contentState().phase }
    }

    @Test func aTokenArrivingAfterTheJoinFollowsTheAcceptAndTheHold() async throws {
        let h = try await BrainRunPushTests.phoneRun([PushFixtures.device()], acceptMode: .rightAway, auto: true)
        defer { h.cleanup() }
        try await h.runtime.pushes.register(Self.withActivity)
        let offer = StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)
        h.stub.script(.userStatus, [.http(200, body: offer), .http(200, body: offer)])
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        #expect(h.stub.count(.accept) == 1)
        #expect(try await Self.activityUpdates(h).last == .held)
    }

    @Test func aTokenArrivingAfterTheJoinFollowsInLineThenTheHold() async throws {
        let h = try await BrainRunPushTests.phoneRun([PushFixtures.device()], acceptMode: .rightAway, auto: true)
        defer { h.cleanup() }
        try await h.runtime.pushes.register(Self.withActivity)
        await h.runFor(31)
        #expect(try await Self.activityUpdates(h) == [.inLine])
        let offer = StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)
        h.stub.script(.userStatus, [.http(200, body: offer), .http(200, body: offer)])
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        #expect(try await Self.activityUpdates(h).last == .held)
    }

    /// Production logs showed an alert push but no Live Activity update: updates were logged at
    /// debug only, below the add-on's level. Every Live Activity push is an info line with its phase.
    @Test func everyLiveActivityPushIsLoggedWithItsPhase() async throws {
        let h = try await BrainRunPushTests.phoneRun([PushFixtures.device()], acceptMode: .rightAway, auto: true)
        defer { h.cleanup() }
        try await h.runtime.pushes.register(Self.withActivity)
        let offer = StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)
        h.stub.script(.userStatus, [.http(200, body: offer), .http(200, body: offer)])
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        _ = await h.pushesSent()
        let line = "Push liveUpdate (held) to \(PushDevice.label(PushFixtures.deviceA)): sent"
        #expect(h.logs.lines.contains { $0.contains("[INFO]") && $0.hasSuffix(line) },
                "\(h.logs.lines.filter { $0.contains("Push") })")
    }

    /// The phone's activity was replaced (a new update token): the new one is sent the state at
    /// the next reading, not only when the state changes.
    @Test func aNewActivityTokenIsSentTheStateAtOnce() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        await h.runFor(31)
        #expect(await h.pushesSent().map(\.token) == [PushFixtures.activity])
        try await h.runtime.pushes.register(PushFixtures.device(activities: [PushFixtures.otherActivity]))
        await h.runFor(31)
        let sent = await h.pushesSent()
        #expect(sent.last?.token == PushFixtures.otherActivity)
        #expect(try sent.last?.contentState().phase == .inLine)
        #expect(sent.last?.priority == "10", "a new activity is brought up to date at once")
    }
}

/// Each token goes to the APNs host of the environment its phone registered: a Simulator or
/// Debug build's (sandbox) to api.sandbox.push.apple.com, TestFlight's (production) to
/// api.push.apple.com, for every kind of push.
@Suite struct BrainPushEnvironmentTests {
    @Test func eachEnvironmentHasItsAppleHost() {
        #expect(ApnsClients.apnsEnvironment(.sandbox).url == "https://api.sandbox.push.apple.com")
        #expect(ApnsClients.apnsEnvironment(.production).url == "https://api.push.apple.com")
    }

    @Test(arguments: PushEnvironment.allCases)
    func everyKindGoesToThePhonesEnvironment(_ environment: PushEnvironment) async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.saveKey(try PushFixtures.key())
        try await h.center.register(PushFixtures.device(environment: environment, activities: [PushFixtures.activity]))
        let content = CpLiveContent(phase: .held, word: "On hold", site: "Work", autoOn: true)
        let alert = CpAlertContent(title: "Your turn", body: "Accept it.", id: "cp.offer")
        for message: PushMessage in [.liveUpdate(content, alert: nil, urgent: true),
                                     .liveStart(content, accountName: nil), .alert(alert, timeSensitive: true),
                                     .liveEnd(content, dismissNow: true)] {
            await h.center.enqueue(message, for: PushFixtures.deviceA)
            await h.center.drain()
        }
        #expect(h.apns.sent.map(\.pushType) == ["liveactivity", "liveactivity", "alert", "liveactivity"])
        #expect(h.apns.sent.allSatisfy { $0.environment == environment })
        #expect(h.apns.clientsMade == [environment])
    }
}
