import Foundation
import HearthCore
import Hummingbird
import Testing
@testable import BrainCore

/// The ChargePoint widget kept in line within seconds (0.3.2): the phone's WidgetKit push token,
/// the `widgets` push on every change of the phone view that matters, and the phone view an alert
/// carries for the phone's Notification Service Extension. Through the stub APNs; nothing reaches
/// Apple, and nothing here calls ChargePoint beyond the runtime's own readings.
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

    // MARK: - The alert's phone view

    @Test func anAlertCarriesThePhoneViewForTheExtension() async throws {
        let h = try await BrainPushSendTests.ready(PushFixtures.device())
        defer { h.cleanup() }
        let state = PushBrainState(json: #"{"now":"2026-12-11T09:00:00-08:00","scope":"scope-home"}"#)
        await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: true, state: state), for: PushFixtures.deviceA)
        await h.center.drain()

        let push = try #require(h.apns.sent.first)
        #expect(push.pushType == "alert")
        #expect(push.aps["mutable-content"] as? Int == 1, "the Notification Service Extension runs on it")
        #expect(push.json["brainState"] as? String == state.json)
        #expect(push.headers["apns-collapse-id"] == "cp.offer")
    }

    /// The wire contract with the phone's extension (`Fixtures/push/alert-brain-state.json`, copied
    /// to HearthKit's tests, which decode its `brainState` into the widget's cache record).
    @Test func theAlertWithAPhoneViewIsTheFixture() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/push/alert-brain-state.json")
        let fixture = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let state = PushBrainState(json: try #require(fixture["brainState"] as? String))
        let notification = PushMessage.alertNotification(Self.yourTurn, timeSensitive: true, state: state, at: 0)
        let encoded = try JSONSerialization.jsonObject(with: ApnsClients.encoder.encode(notification))
        #expect(encoded as? NSDictionary == fixture as NSDictionary)
        #expect(try ApnsClients.encoder.encode(notification).count <= PushPolicy.alertPayloadLimit)
        let inside = try #require(try JSONSerialization.jsonObject(with: Data(state.json.utf8)))
        #expect(Self.keys(inside).isDisjoint(with: ["address", "bounds", "deviceIds", "deviceId", "accountName",
                                                    "statusDescription", "text", "target", "stopTarget"]))
    }

    @Test func anAlertWithoutAPhoneViewIsAsBefore() async throws {
        let h = try await BrainPushSendTests.ready(PushFixtures.device())
        defer { h.cleanup() }
        await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: true), for: PushFixtures.deviceA)
        await h.center.drain()

        let push = try #require(h.apns.sent.first)
        #expect(push.aps["mutable-content"] == nil)
        #expect(Set(push.json.keys) == ["aps"])
    }

    @Test func aPhoneViewOverAPNsLimitIsLeftOut() async throws {
        let h = try await BrainPushSendTests.ready(PushFixtures.device())
        defer { h.cleanup() }
        let big = PushBrainState(json: String(repeating: "x", count: PushPolicy.alertPayloadLimit))
        await h.center.enqueue(.alert(Self.yourTurn, timeSensitive: true, state: big), for: PushFixtures.deviceA)
        await h.center.drain()

        let push = try #require(h.apns.sent.first, "the alert still goes")
        #expect(push.json["brainState"] == nil)
        #expect(push.aps["mutable-content"] == nil)
        #expect(push.body.count <= PushPolicy.alertPayloadLimit)
    }

    // MARK: - When the runtime pushes

    @Test func everyChangeThatMattersPushesTheWidgets() async throws {
        let phone = PushFixtures.device(activities: [PushFixtures.activity], widget: PushFixtures.widget)
        let h = try await BrainRunPushTests.phoneRun([phone])
        defer { h.cleanup() }
        await h.runFor(31)
        let joined = await Self.widgetPushes(h)
        #expect(joined == 1, "the join put the account in line")

        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        #expect(await Self.widgetPushes(h) == joined + 1, "the offer")

        await h.runFor(120)
        #expect(await Self.widgetPushes(h) == joined + 1, "the same offer read again: nothing")

        h.stub.script(.userStatus, [.http(200, body: StubActionBodies.waiting)])
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        #expect(try await h.phoneCommand(.leave).outcome == "finished")
        await h.runFor(31)
        #expect(await Self.widgetPushes(h) == joined + 2, "out of line")
        #expect(await h.pushesSent().filter { $0.pushType == "widgets" }.allSatisfy { $0.token == PushFixtures.widget })
    }

    @Test func thePlaceInLineAloneDoesNotSpendTheWidgetBudget() async throws {
        let phone = PushFixtures.device(activities: [PushFixtures.activity], widget: PushFixtures.widget)
        let h = try await BrainRunPushTests.phoneRun([phone])
        defer { h.cleanup() }
        await h.runFor(31)
        let before = await Self.widgetPushes(h)
        h.stub.setDefault(.inlineStatus, .http(200, body: #"{"positionInline":2}"#))
        await h.runFor(120)
        #expect(await Self.widgetPushes(h) == before)
    }

    @Test func aRunsAlertCarriesThePhoneViewThePhoneReads() async throws {
        let h = try await BrainRunPushTests.phoneRun([PushFixtures.device()], auto: true)
        defer { h.cleanup() }
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)

        let alert = try #require(await h.pushesSent().first { $0.pushType == "alert" })
        #expect(alert.aps["mutable-content"] as? Int == 1)
        let state = try Self.brainState(alert)
        #expect(state["scope"] as? String == PushFixtures.scope, "the phone's own scope")
        #expect(state["accountId"] as? String == h.runtime.id.rawValue, "the brain account it is for")
        #expect((state["now"] as? String)?.hasSuffix("-08:00") == true, "the snapshot's own dates")
        let phone = try #require(state["phone"] as? [String: Any])
        #expect(phone["version"] as? Int == BrainPhoneView.version)
        // What the widget draws is the snapshot route's own, field for field.
        let snapshot = try BrainJSON.encoder(timeZone: losAngeles).encode(SnapshotJSON(dto: await h.runtime.snapshot()))
        let body = try #require(try JSONSerialization.jsonObject(with: snapshot) as? [String: Any])
        let shown = try #require((body["phone"] as? [String: Any]))
        let display = try #require(phone["display"] as? [String: Any])
        let shownDisplay = try #require(shown["display"] as? [String: Any])
        for key in ["bigAnswer", "unit", "sub", "deadline", "goTo", "site", "tone", "keys", "railNotes", "checkedAt"] {
            #expect((display[key] as? NSObject) == (shownDisplay[key] as? NSObject), "display.\(key)")
        }
        let waitlist = try #require((phone["state"] as? [String: Any])?["waitlist"] as? [String: Any])
        let shownWaitlist = try #require((shown["state"] as? [String: Any])?["waitlist"] as? [String: Any])
        #expect(waitlist["state"] as? String == shownWaitlist["state"] as? String)
        #expect(phone["observedAt"] as? String == shown["observedAt"] as? String)
        // #146's state time rides along untouched: the phone orders the pushed answer by it.
        #expect(phone["updatedAt"] != nil)
        #expect(phone["updatedAt"] as? String == shown["updatedAt"] as? String)
        #expect(state["capabilities"] as? NSDictionary == body["capabilities"] as? NSDictionary)
        let settings = try #require(state["settings"] as? [String: Any])
        #expect(settings["acceptMode"] as? String == (body["settings"] as? [String: Any])?["acceptMode"] as? String,
                "the join sheet keeps the real accept mode")
        #expect(settings["watchOnly"] as? Bool == false)
        #expect(alert.body.count <= PushPolicy.alertPayloadLimit)
    }

    /// The 2026-12-11 privacy ruling: an alert's phone view carries only what the widget draws.
    /// No email local part, street address, bounds, device or station id, target, or status prose.
    @Test func anAlertsPhoneViewCarriesNothingTheWidgetDoesNotDraw() async throws {
        let h = try await BrainRunPushTests.phoneRun([PushFixtures.device()], auto: true)
        defer { h.cleanup() }
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        let alert = try #require(await h.pushesSent().first { $0.pushType == "alert" })
        let text = try #require(alert.json["brainState"] as? String)
        let state = try Self.brainState(alert)

        let forbidden: Set = ["address", "city", "bounds", "deviceIds", "deviceId", "stationIds", "accountName",
                              "statusDescription", "text", "target", "stopTarget", "origin", "brainOrigin",
                              "swLat", "neLat", "email", "hint"]
        let found = Self.keys(state).intersection(forbidden)
        #expect(found.isEmpty, "brainState carries \(found.sorted())")
        let display = try #require((state["phone"] as? [String: Any])?["display"] as? [String: Any])
        #expect(display["account"] == nil, "the email's local part")
        let local = String(StubAccount.email.prefix { $0 != "@" })
        #expect(!text.contains(local), "no email local part anywhere")
        #expect(!text.contains(BrainActionsTests.location.address), "no street address anywhere")
        for id in BrainActionsTests.location.deviceIds { #expect(!text.contains(String(id)), "no device id") }
        #expect(!text.contains("16235001"), "not the offered charger's device id either")
        // The site's name and the charger the widget shows stay.
        #expect(text.contains(BrainActionsTests.location.title))
    }

    static func brainState(_ alert: SentPush) throws -> [String: Any] {
        let text = try #require(alert.json["brainState"] as? String)
        return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    /// Every key at any depth.
    static func keys(_ value: Any) -> Set<String> {
        if let object = value as? [String: Any] {
            return object.reduce(into: Set(object.keys)) { $0.formUnion(keys($1.value)) }
        }
        if let list = value as? [Any] { return list.reduce(into: Set()) { $0.formUnion(keys($1)) } }
        return []
    }

    static func widgetPushes(_ h: RuntimeHarness) async -> Int {
        await h.pushesSent().filter { $0.pushType == "widgets" }.count
    }
}
