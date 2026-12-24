import APNSCore
import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// What the brain hands APNs, and how it reads APNs' answers (Phase 3b B5, B6), through the stub
/// APNs client: no network.
@Suite struct BrainPushSendTests {
    static let origin = #"hearth-brain-v1:{"scope":"scope-home","target":{"deviceId":16235001,"phase":"ACCEPT_PENDING"}}"#
    /// The golden content: `Fixtures/push/content-state.json`.
    static let offer = CpLiveContent(
        phase: .offer, word: "You're up", deadline: Date(timeIntervalSinceReferenceDate: 818_000_000), level: "P3",
        charger: "MG-29", site: "Building 3", snoozesLeft: 1, autoOn: true, origin: origin,
        checkedAt: Date(timeIntervalSinceReferenceDate: 817_999_400))
    static let inLine = CpLiveContent(phase: .inLine, word: "In line", place: 3, chargers: 43, site: "Building 3",
                                      autoOn: false)
    static let yourTurn = CpAlertContent(title: "Your turn", body: "I'll accept MG-29 at the deadline.", id: "cp.offer")

    static func fixture() throws -> Any {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/push/content-state.json")
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url))
    }

    static func ready(_ devices: PushDevice...) async throws -> PushHarness {
        let h = try await PushHarness.make()
        try await h.center.saveKey(try PushFixtures.key())
        for device in devices { try await h.center.register(device) }
        return h
    }

    static let phone = PushFixtures.device(activities: [PushFixtures.activity])

    // MARK: - Payloads

    @Test func contentStateIsTheAppsEncoding() async throws {
        let h = try await Self.ready(Self.phone)
        defer { h.cleanup() }
        await h.center.enqueue(.liveUpdate(Self.offer, alert: nil, urgent: true), for: PushFixtures.deviceA)
        await h.center.drain()

        let push = try #require(h.apns.sent.first)
        #expect(push.token == PushFixtures.activity)
        #expect(push.pushType == "liveactivity")
        #expect(push.topic == "com.rohit.hearth.push-type.liveactivity")
        #expect(push.priority == "10")
        #expect(push.event == "update")
        // Byte for byte what the app's own `CpLiveContent` encoding is (the golden fixture), and
        // decoded by a default `JSONDecoder`, as ActivityKit decodes a pushed content state.
        let state = try #require(push.aps["content-state"] as? NSDictionary)
        #expect(state == (try Self.fixture() as? NSDictionary))
        #expect(try push.contentState() == Self.offer)
        #expect(state["deadline"] as? Double == 818_000_000, "dates are seconds since 2001 (deferredToDate)")
        // The golden offer's deadline is before this clock (`t0`), so no stale date goes out (QA-429). One
        // still to come is the stale date: `aPastDeadlineIsNeverSentAsTheStaleDate`.
        #expect(try #require(Self.offer.deadline) < t0)
        #expect(push.aps["stale-date"] == nil)
    }

    @Test func anUndatedStateGoesStaleThirtyMinutesAfterThePush() async throws {
        let h = try await Self.ready(Self.phone)
        defer { h.cleanup() }
        await h.center.enqueue(.liveUpdate(Self.inLine, alert: nil, urgent: false), for: PushFixtures.deviceA)
        await h.center.drain()

        let push = try #require(h.apns.sent.first)
        #expect(push.priority == "5")
        #expect(push.aps["stale-date"] as? Int == Int(t0.timeIntervalSince1970) + 30 * 60)
        #expect(push.aps["timestamp"] as? Int == Int(t0.timeIntervalSince1970))
    }

    @Test func anOfferAlertRidesOnTheUpdate() async throws {
        let h = try await Self.ready(Self.phone)
        defer { h.cleanup() }
        await h.center.enqueue(.liveUpdate(Self.offer, alert: Self.yourTurn, urgent: true), for: PushFixtures.deviceA)
        await h.center.drain()

        let alert = try #require(h.apns.sent.first?.aps["alert"] as? [String: Any])
        #expect(alert["title"] as? String == "Your turn")
        #expect(alert["body"] as? String == "I'll accept MG-29 at the deadline.")
    }

    @Test func startCarriesAttributesAndInputPushToken() async throws {
        let h = try await Self.ready(PushFixtures.device())
        defer { h.cleanup() }
        await h.center.enqueue(.liveStart(Self.inLine, accountName: "rohit"), for: PushFixtures.deviceA)
        await h.center.drain()

        let push = try #require(h.apns.sent.first)
        #expect(push.token == PushFixtures.start)
        #expect(push.topic == "com.rohit.hearth.push-type.liveactivity")
        #expect(push.event == "start")
        #expect(push.aps["attributes-type"] as? String == "CpLiveActivityAttributes")
        #expect(push.aps["attributes"] as? [String: String] == ["accountName": "rohit"])
        #expect(push.aps["input-push-token"] as? Int == 1, "the started activity gets an update token")
        #expect((push.aps["alert"] as? [String: Any])?["title"] as? String == "In line")
        #expect(try push.contentState() == Self.inLine)
    }

    /// QA-429: a start or an update after the offer's deadline carries no stale date, never the past one
    /// (`CpLiveContent.sentStaleDate`, the phone's own rule); one still to come goes out unchanged.
    @Test(arguments: [-30.0, 0, 1, 900]) func aPastDeadlineIsNeverSentAsTheStaleDate(_ left: TimeInterval) async throws {
        var card = Self.offer
        card.deadline = t0.addingTimeInterval(left)
        let wanted = left > 0 ? Int(t0.timeIntervalSince1970 + left) : nil
        let starts = try await Self.ready(PushFixtures.device())
        defer { starts.cleanup() }
        await starts.center.enqueue(.liveStart(card, accountName: nil), for: PushFixtures.deviceA)
        await starts.center.drain()
        let start = try #require(starts.apns.sent.first)
        #expect(start.event == "start")
        #expect(start.aps["stale-date"] as? Int == wanted)
        #expect(try start.contentState() == card, "the card still says when its time ran out")

        let updates = try await Self.ready(Self.phone)
        defer { updates.cleanup() }
        await updates.center.enqueue(.liveUpdate(card, alert: nil, urgent: true), for: PushFixtures.deviceA)
        await updates.center.drain()
        let update = try #require(updates.apns.sent.first)
        #expect(update.event == "update")
        #expect(update.aps["stale-date"] as? Int == wanted)
    }

    @Test func startWithNoAccountNameLeavesItOut() async throws {
        let h = try await Self.ready(PushFixtures.device())
        defer { h.cleanup() }
        await h.center.enqueue(.liveStart(Self.inLine, accountName: nil), for: PushFixtures.deviceA)
        await h.center.drain()
        #expect(h.apns.sent.first?.aps["attributes"] as? [String: String] == [:])
    }

    @Test func theJournalSaysEveryEndIsDismissedAtOnce() {
        let complete = JournalEntry.push(.liveEnd(Self.inLine, complete: true), deviceId: PushFixtures.deviceA,
                                         outcome: "sent", note: nil, at: t0)
        let ended = JournalEntry.push(.liveEnd(Self.inLine, complete: false), deviceId: PushFixtures.deviceA,
                                      outcome: "sent", note: nil, at: t0)
        #expect(complete.why == "charging complete · dismissed at once")
        #expect(ended.why == "run ended · dismissed at once")
    }

    @Test(arguments: [true, false])
    func everyEndDismissesAtOnce(_ complete: Bool) async throws {
        let h = try await Self.ready(Self.phone)
        defer { h.cleanup() }
        await h.center.enqueue(.liveEnd(Self.inLine, complete: complete), for: PushFixtures.deviceA)
        await h.center.drain()

        let push = try #require(h.apns.sent.first)
        #expect(push.event == "end")
        #expect((push.aps["dismissal-date"] as? Int) == 0, "F-68: gone at once, the Complete card too")
    }

    @Test func anEndedActivitysTokenIsForgotten() async throws {
        let h = try await Self.ready(Self.phone)
        defer { h.cleanup() }
        await h.center.enqueue(.liveEnd(Self.inLine, complete: false), for: PushFixtures.deviceA)
        await h.center.drain()
        // The activity is over: a later run's activity is started by push, not "updated".
        #expect(await h.center.device(PushFixtures.deviceA)?.activityTokens == [])
        #expect(await h.center.device(PushFixtures.deviceA)?.pushToStartToken == PushFixtures.start)
    }

    @Test func alertUsesAppTopicAndCollapseId() async throws {
        let h = try await Self.ready(Self.phone)
        defer { h.cleanup() }
        await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: true), for: PushFixtures.deviceA)
        await h.center.drain()

        let push = try #require(h.apns.sent.first)
        #expect(push.token == PushFixtures.alert)
        #expect(push.pushType == "alert")
        #expect(push.topic == "com.rohit.hearth")
        #expect(push.headers["apns-collapse-id"] == "cp.offer")
        #expect(push.aps["interruption-level"] as? String == "time-sensitive")
        #expect(push.aps["thread-id"] as? String == "cp")
        #expect((push.aps["alert"] as? [String: Any])?["title"] as? String == "Your turn")
    }

    // MARK: - Environments

    @Test func sandboxTokenGoesToSandbox() async throws {
        let h = try await Self.ready(PushFixtures.device(environment: .sandbox),
                                     PushFixtures.device(PushFixtures.deviceB, environment: .production,
                                                         alert: PushFixtures.token("e"), start: nil))
        defer { h.cleanup() }
        await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: true), for: PushFixtures.deviceA)
        await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: true), for: PushFixtures.deviceB)
        await h.center.drain()

        #expect(h.apns.sent.map(\.environment) == [.sandbox, .production])
        #expect(h.apns.clientsMade == [.sandbox, .production], "one client per environment")
    }

    @Test func productionClientBuildsFromAKey() async throws {
        // Made and shut down; nothing is sent.
        for environment in PushEnvironment.allCases {
            let client = try ApnsClients.production.make(try PushFixtures.key(), environment)
            try await client.shutdown()
        }
    }

    // MARK: - APNs' answers

    @Test func a4xxIsNeverRetriedExcept429() async throws {
        for (code, reason) in [(400, "BadTopic"), (403, "InvalidProviderToken"), (413, "PayloadTooLarge")] {
            let h = try await Self.ready(Self.phone)
            defer { h.cleanup() }
            h.apns.reply(.status(code, reason: reason))
            await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: true), for: PushFixtures.deviceA)
            await h.center.drain()
            #expect(h.apns.sent.count == 1, "\(code) is not retried")
            #expect(try await h.store.callStats(day: t0).pushesFailed == 1)
            #expect(await h.center.device(PushFixtures.deviceA)?.alertToken == PushFixtures.alert, "the token stays")
        }
        let h = try await Self.ready(Self.phone)
        defer { h.cleanup() }
        h.apns.reply(.status(429, reason: "TooManyRequests"), .status(429, reason: "TooManyRequests"), .ok)
        await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: true), for: PushFixtures.deviceA)
        await h.center.drain()
        #expect(h.apns.sent.count == 3, "429 is retried")
        #expect(try await h.store.callStats(day: t0).pushesSent == 1)
    }

    /// After a 429 the token gets nothing for a minute: the retry waits out the hold.
    @Test func a429RetryWaitsOutTheHold() async throws {
        let pauses = PauseLog()
        let h = try await PushHarness.make(pause: pauses.record)
        defer { h.cleanup() }
        try await h.center.saveKey(try PushFixtures.key())
        try await h.center.register(Self.phone)
        h.apns.reply(.status(429, reason: "TooManyRequests"), .ok)
        await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: true), for: PushFixtures.deviceA)
        await h.center.drain()
        #expect(h.apns.sent.count == 2)
        #expect(pauses.all == [.seconds(60)])
    }

    @Test func a5xxIsRetriedThreeTimesAtMost() async throws {
        let h = try await Self.ready(Self.phone)
        defer { h.cleanup() }
        h.apns.reply(.status(500, reason: "InternalServerError"), .transportError, .status(503, reason: nil), .ok)
        await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: true), for: PushFixtures.deviceA)
        await h.center.drain()

        #expect(h.apns.sent.count == 3)
        let stats = try await h.store.callStats(day: t0)
        #expect(stats.pushesFailed == 1)
        #expect(stats.pushesSent == 0)
    }

    @Test func aTooManyAfterTheLastTryHoldsTheTokenForAMinute() async throws {
        let h = try await Self.ready(Self.phone)
        defer { h.cleanup() }
        h.apns.reply(.status(429, reason: "TooManyRequests"), .status(429, reason: "TooManyRequests"),
                     .status(429, reason: "TooManyRequests"))
        await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: true), for: PushFixtures.deviceA)
        await h.center.drain()
        await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: true), for: PushFixtures.deviceA)
        await h.center.drain()
        #expect(h.apns.sent.count == 3, "held: the second alert is not sent")

        h.clock.advance(61)
        await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: true), for: PushFixtures.deviceA)
        await h.center.drain()
        #expect(h.apns.sent.count == 4)
    }

    @Test(arguments: [(410, "Unregistered"), (410, "ExpiredToken"), (400, "BadDeviceToken"),
                      (400, "DeviceTokenNotForTopic")])
    func anInvalidTokenIsDropped(_ code: Int, _ reason: String) async throws {
        let h = try await Self.ready(Self.phone)
        defer { h.cleanup() }
        h.apns.reply(.status(code, reason: reason))
        await h.center.enqueue(.liveUpdate(Self.inLine, alert: nil, urgent: false), for: PushFixtures.deviceA)
        await h.center.drain()

        #expect(h.apns.sent.count == 1, "never retried")
        #expect(await h.center.device(PushFixtures.deviceA)?.activityTokens == [])
        #expect(await h.center.device(PushFixtures.deviceA)?.alertToken == PushFixtures.alert, "only that token goes")
        let again = try await h.restarted()
        #expect(await again.center.device(PushFixtures.deviceA)?.activityTokens == [], "and it is gone from the file")
        await h.center.enqueue(.liveUpdate(Self.inLine, alert: nil, urgent: false), for: PushFixtures.deviceA)
        await h.center.drain()
        #expect(h.apns.sent.count == 1)
        #expect(!h.logs.lines.joined().contains(PushFixtures.activity))
    }

    @Test func perTokenRateLimit() async throws {
        let h = try await Self.ready(Self.phone)
        defer { h.cleanup() }
        for _ in 0..<(PushPolicy.tokenLimit + 1) {
            await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: true), for: PushFixtures.deviceA)
            await h.center.drain()
            h.clock.advance(1)
        }
        #expect(h.apns.sent.count == PushPolicy.tokenLimit)
        #expect(h.logs.lines.contains { $0.contains("rate-limited") })

        h.clock.advance(PushPolicy.tokenWindow)
        await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: true), for: PushFixtures.deviceA)
        await h.center.drain()
        #expect(h.apns.sent.count == PushPolicy.tokenLimit + 1)
    }

    @Test func aQueuedUpdateIsReplacedByANewerOne() async throws {
        let h = try await Self.ready(Self.phone)
        defer { h.cleanup() }
        var newer = Self.inLine
        newer.place = 2
        await h.center.enqueue(.liveUpdate(Self.inLine, alert: nil, urgent: false), for: PushFixtures.deviceA)
        await h.center.enqueue(.liveUpdate(Self.offer, alert: Self.yourTurn, urgent: true), for: PushFixtures.deviceA)
        await h.center.enqueue(.liveUpdate(newer, alert: nil, urgent: false), for: PushFixtures.deviceA)
        await h.center.drain()

        #expect(try h.apns.sent.map { try $0.contentState() } == [Self.offer, newer],
                "the older plain update is replaced; the one carrying an alert is kept")
    }

    @Test func countersReachTheSnapshot() async throws {
        let h = try await Self.ready(Self.phone)
        defer { h.cleanup() }
        h.apns.reply(.ok, .status(400, reason: "BadTopic"))
        await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: true), for: PushFixtures.deviceA)
        await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: false), for: PushFixtures.deviceA)
        await h.center.drain()

        let stats = try await h.store.callStats(day: t0)
        #expect(stats.pushesSent == 1)
        #expect(stats.pushesFailed == 1)
        let events = try scalarStrings("SELECT payload FROM events WHERE kind = 'push' ORDER BY id",
                                       path: h.file("brain.sqlite").path)
        #expect(events.count == 2)
        #expect(events.allSatisfy { !$0.contains(PushFixtures.alert) }, "no token in an event")
        #expect(events.allSatisfy { $0.contains("iPhone (…4f2a)") })
    }

    @Test func noKeyMeansNothingSent() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(Self.phone)
        await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: true), for: PushFixtures.deviceA)
        await h.center.drain()
        await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: true), for: PushFixtures.deviceA)
        await h.center.drain()

        #expect(h.apns.sent.isEmpty)
        #expect(h.apns.clientsMade.isEmpty)
        #expect(h.logs.lines.filter { $0.contains("No APNs key is set") }.count == 1, "said once")
    }

    @Test func aNewKeyShutsTheOldClientsDown() async throws {
        let h = try await Self.ready(Self.phone)
        defer { h.cleanup() }
        await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: true), for: PushFixtures.deviceA)
        await h.center.drain()
        try await h.center.saveKey(try PushFixtures.key())
        #expect(h.apns.shutdownCount == 1)
        await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: true), for: PushFixtures.deviceA)
        await h.center.drain()
        #expect(h.apns.clientsMade.count == 2, "made again with the new key")
    }
}
