import Foundation
import HearthCore
import Hummingbird
import Testing
@testable import BrainCore

/// The ChargePoint widget kept in line within seconds (0.3.2): the phone's WidgetKit push token and
/// the `widgets` push on every change of the phone view that matters; an alert carries only its own
/// words (0.3.5). Through the stub APNs; nothing reaches Apple, and nothing here calls ChargePoint
/// beyond the runtime's own readings.
@Suite struct BrainWidgetPushTests {
    static let yourTurn = BrainPushSendTests.yourTurn
    static let withWidget = PushFixtures.device(widget: PushFixtures.widget)

    // MARK: - The widget push

    @Test func aWidgetPushIsWidgetKitsShape() async throws {
        let h = try await BrainPushSendTests.ready(Self.withWidget)
        defer { h.cleanup() }
        await h.center.enqueue(.widgets, for: PushFixtures.deviceA)
        await h.center.drain()

        let push = try #require(h.apns.sent.first)
        #expect(h.apns.sent.count == 1)
        #expect(push.token == PushFixtures.widget)
        #expect(push.pushType == "widgets")
        #expect(push.topic == "com.rohit.hearth.push-type.widgets")
        #expect(push.json as NSDictionary == ["aps": ["content-changed": true]] as NSDictionary,
                "nothing of the account rides on it")
    }

    @Test func aPhoneWithoutAWidgetTokenGetsNoWidgetPush() async throws {
        let h = try await BrainPushSendTests.ready(PushFixtures.device())
        defer { h.cleanup() }
        await h.center.enqueue(.widgets, for: PushFixtures.deviceA)
        await h.center.drain()
        #expect(h.apns.sent.isEmpty)
    }

    @Test func aNewerWidgetPushReplacesAQueuedOneButNoLiveActivityUpdate() async throws {
        let h = try await BrainPushSendTests.ready(Self.withWidget)
        defer { h.cleanup() }
        await h.center.enqueue(.liveUpdate(BrainPushSendTests.inLine, alert: nil, urgent: false), for: PushFixtures.deviceA)
        await h.center.enqueue(.widgets, for: PushFixtures.deviceA)
        await h.center.enqueue(.widgets, for: PushFixtures.deviceA)
        #expect(await h.center.queued.map(\.message.kind) == ["liveUpdate", "widgets"])
        // And a Live Activity update never takes a queued widget push away.
        await h.center.enqueue(.liveUpdate(BrainPushSendTests.offer, alert: nil, urgent: true), for: PushFixtures.deviceA)
        #expect(await h.center.queued.map(\.message.kind) == ["widgets", "liveUpdate"])
    }

    @Test func everyPhoneWithAWidgetTokenIsQueued() async throws {
        let other = PushFixtures.device(PushFixtures.deviceB, alert: PushFixtures.token("7"), start: nil, at: t0 + 1)
        let h = try await BrainPushSendTests.ready(Self.withWidget, other)
        defer { h.cleanup() }
        #expect(await h.center.enqueueWidgets() == 1)
        await h.center.drain()
        #expect(h.apns.sent.map(\.token) == [PushFixtures.widget])
    }

    @Test func aDeadWidgetTokenIsDroppedAlone() async throws {
        let h = try await BrainPushSendTests.ready(Self.withWidget)
        defer { h.cleanup() }
        h.apns.reply(.status(410, reason: "Unregistered"))
        await h.center.enqueue(.widgets, for: PushFixtures.deviceA)
        await h.center.drain()

        let device = try #require(await h.center.device(PushFixtures.deviceA))
        #expect(device.widgetToken == nil)
        #expect(device.alertToken == PushFixtures.alert, "the phone's other tokens stay")
        #expect(!(await h.secrets.all()).contains(PushFixtures.widget))
    }

    // MARK: - The token

    @Test func theWidgetTokenIsASecretAndKept() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(Self.withWidget)
        #expect((await h.secrets.all()).contains(PushFixtures.widget))
        let file = try String(contentsOf: h.file("push-tokens.json"), encoding: .utf8)
        #expect(file.contains(#""widgetToken":"\#(PushFixtures.widget)""#))

        let again = try await h.restarted()
        #expect(await again.center.device(PushFixtures.deviceA)?.widgetToken == PushFixtures.widget)
    }

    /// The phone's registration (`Fixtures/wire-0.3/request-phone-push-register.json`, which the
    /// Home Assistant tests forward byte for byte) is taken with its widget token.
    @Test func theRegistrationRouteTakesTheWidgetToken() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        let fixture = try WireContractTests.fixture("request-phone-push-register")
        let body = try #require(try JSONSerialization.jsonObject(with: fixture) as? [String: Any])
        let (status, text) = try await BrainPushAPITests.send(h, "/v1/push/register", .post, body)
        #expect(status == .noContent, "\(text)")
        let device = try #require(await h.runtime.runtime.pushes.device(PushFixtures.deviceA))
        #expect(device.widgetToken == PushFixtures.widget)
        #expect(device.activityTokens == [PushFixtures.activity])
        #expect(!h.allLogs.joined().contains(PushFixtures.widget))

        var bad = body
        bad["widgetToken"] = "not-hex"
        let refused = try await BrainPushAPITests.send(h, "/v1/push/register", .post, bad)
        #expect(refused.0 == .badRequest)
        #expect(refused.1 == #"{"error":"widgetToken must be a hex push token or null"}"#)
    }

    @Test func aWidgetTokenAloneKeepsThePhone() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device(alert: nil, start: nil, widget: PushFixtures.widget))
        #expect(await h.center.device(PushFixtures.deviceA)?.widgetToken == PushFixtures.widget)
    }

    @Test func aFileFromBeforeWidgetTokensReadsAndWritesTheSame() throws {
        let device = PushFixtures.device()
        let data = try PushCenter.encoder.encode(device)
        #expect(!String(decoding: data, as: UTF8.self).contains("widgetToken"), "nil is left out")
        let decoded = try JSONDecoder().decode(PushDevice.self, from: data)
        #expect(decoded == device)
        #expect(decoded.widgetToken == nil)
    }

    // MARK: - The alert

    @Test func anAlertCarriesOnlyItsOwnWords() async throws {
        let h = try await BrainPushSendTests.ready(PushFixtures.device())
        defer { h.cleanup() }
        await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: true), for: PushFixtures.deviceA)
        await h.center.drain()

        let push = try #require(h.apns.sent.first)
        #expect(push.pushType == "alert")
        #expect(Set(push.json.keys) == ["aps"], "no custom keys")
        #expect(push.aps["mutable-content"] == nil)
        #expect(push.headers["apns-collapse-id"] == "cp.offer")
    }

    /// The wire contract for an alert (`Fixtures/push/alert.json`).
    @Test func anAlertIsTheFixture() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/push/alert.json")
        let fixture = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let notification = PushMessage.alertNotification(Self.yourTurn, timeSensitive: true, at: 0)
        let encoded = try JSONSerialization.jsonObject(with: ApnsClients.encoder.encode(notification))
        #expect(encoded as? NSDictionary == fixture as NSDictionary)
    }

    // MARK: - When the runtime pushes

    @Test func everyChangeThatMattersPushesTheWidgets() async throws {
        let phone = PushFixtures.device(activities: [PushFixtures.activity], widget: PushFixtures.widget)
        let h = try await BrainRunPushTests.phoneRun([phone])
        defer { h.cleanup() }
        await h.runFor(31)
        let joined = await Self.widgetPushes(h)
        #expect(joined >= 1, "the join's result and the place its re-read found (0.3.12; queued together, one push)")

        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        #expect(await Self.widgetPushes(h) == joined + 1, "the offer")

        await h.runFor(120)
        #expect(await Self.widgetPushes(h) == joined + 1, "the same offer read again: nothing")

        h.stub.script(.userStatus, [.http(200, body: StubActionBodies.waiting)])
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        #expect(try await h.phoneCommand(.leave).outcome == "finished")
        await h.runFor(31)
        #expect(await Self.widgetPushes(h) > joined + 1, "the leave's result reached the widget")
        #expect(await h.pushesSent().filter { $0.pushType == "widgets" }.allSatisfy { $0.token == PushFixtures.widget })
    }

    /// 0.3.23: a new place alone is pushed once, within its own budget (`BrainWidgetPlaceTests`),
    /// never at every reading.
    @Test func thePlaceInLineAloneSpendsOnePushNotOneAReading() async throws {
        let phone = PushFixtures.device(activities: [PushFixtures.activity], widget: PushFixtures.widget)
        let h = try await BrainRunPushTests.phoneRun([phone])
        defer { h.cleanup() }
        await h.runFor(31)
        let before = await Self.widgetPushes(h)
        h.stub.setDefault(.inlineStatus, .http(200, body: #"{"positionInline":2}"#))
        await h.runFor(600)
        #expect(await Self.widgetPushes(h) == before + 1)
    }

    /// 0.3.5: a run's alert carries only its own words, never the phone view (no Notification
    /// Service Extension reads it), so nothing more of the account passes through Apple.
    @Test func aRunsAlertCarriesNoPhoneView() async throws {
        let h = try await BrainRunPushTests.phoneRun([PushFixtures.device()], auto: true)
        defer { h.cleanup() }
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)

        let alert = try #require(await h.pushesSent().first { $0.pushType == "alert" })
        #expect(Set(alert.json.keys) == ["aps"], "no brainState")
        #expect(alert.aps["mutable-content"] == nil, "no extension to wake")
        let text = String(decoding: alert.body, as: UTF8.self)
        #expect(!text.contains(PushFixtures.scope), "not the phone's scope")
        #expect(!text.contains(h.runtime.id.rawValue), "not the brain account")
        #expect(!text.contains(BrainActionsTests.location.address), "no street address")
    }

    static func widgetPushes(_ h: RuntimeHarness) async -> Int {
        await h.pushesSent().filter { $0.pushType == "widgets" }.count
    }
}
