import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// What the brain pushes during a run, and to whom (Phase 3b B7): the initiating phone's Live
/// Activity follows every state change, a run started off the phone is pushed to start, the run's
/// end ends it, and the alerts follow the owner's alert settings. Everything goes through the
/// stub APNs; nothing reaches Apple.
@Suite struct BrainRunPushTests {
    static let phone = PushFixtures.device(activities: [PushFixtures.activity])
    static let phoneB = PushFixtures.device(PushFixtures.deviceB, alert: PushFixtures.token("e"),
                                            start: PushFixtures.token("f", length: 160),
                                            activities: [PushFixtures.otherActivity], at: t0 + 1)

    /// Signed in, watch-only off, a location saved, pushes set up, and a run the phone joined
    /// (`deviceA`), with Auto on when `auto`.
    static func phoneRun(_ devices: [PushDevice] = [phone], acceptMode: CpAcceptMode = .lastTwoMinutes,
                         auto: Bool = false, runCadence: RunCadence = .engineTests,
                         clock: ManualClock? = nil, admission: any SignInAdmission = OpenAdmission(),
                         sourceLocation: SourceLocation = #_sourceLocation) async throws
        -> RuntimeHarness {
        let h = try await RuntimeHarness.auto(acceptMode: acceptMode, run: false, runCadence: runCadence,
                                              clock: clock, admission: admission)
        try await h.setUpPushes(devices)
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        #expect(try await h.phoneCommand(.join).outcome == "finished", sourceLocation: sourceLocation)
        #expect(await h.runtime.runRecord?.deviceId == PushFixtures.deviceA, sourceLocation: sourceLocation)
        if auto { #expect(try await h.phoneCommand(.autoOn).outcome == "finished", sourceLocation: sourceLocation) }
        return h
    }

    static let plugOut: String = {
        #"{"user_status":{"waitlist":{"state":{"state":"PENDING_PLUG_OUT","deviceId":16235001,"portNo":1},"#
            + #""stations":\#(StubAutoBodies.stations)}}}"#
    }()

    // MARK: - The Live Activity

    @Test func phoneRunUpdatesItsActivityOnEveryChange() async throws {
        let h = try await Self.phoneRun()
        defer { h.cleanup() }
        await h.runFor(31)
        var sent = await h.pushesSent()
        #expect(sent.count == 1)
        let first = try #require(sent.first)
        #expect(first.token == PushFixtures.activity, "the phone's own activity: updated, never started")
        #expect(first.event == "update")
        #expect(try first.contentState().phase == .inLine)
        #expect(try first.contentState().site == BrainActionsTests.location.title)

        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        sent = await h.pushesSent()
        #expect(sent.count == 2)
        let offer = try sent[1].contentState()
        #expect(offer.phase == .offer)
        #expect(sent[1].priority == "10", "a phase change is urgent")
        // The keys carry the phone's own brain origin: its scope and the offer shown.
        let origin = try #require(CpBrainKeyOrigin.decode(offer.origin))
        #expect(origin.scope == PushFixtures.scope)
        #expect(origin.target?.phase == "ACCEPT_PENDING")
        // The same state read again sends nothing.
        await h.runFor(120)
        #expect(await h.pushesSent().count == 2)
    }

    @Test func theContentIsWhatThePhoneWouldDraw() async throws {
        let h = try await Self.phoneRun()
        defer { h.cleanup() }
        await h.runFor(31)
        let sent = try #require(await h.pushesSent().last)
        // The phone's own brain-mode path: the snapshot it reads, its target decoded as it decodes
        // it, its scope, then `cpLiveContent`.
        let snapshot = try BrainJSON.encoder(timeZone: losAngeles).encode(SnapshotJSON(dto: await h.runtime.snapshot()))
        let body = try #require(try JSONSerialization.jsonObject(with: snapshot) as? [String: Any])
        let target = try JSONDecoder().decode(HaBrainTarget.self,
                                              from: JSONSerialization.data(withJSONObject: try #require(body["target"])))
        let origin = try #require(CpBrainKeyOrigin(scope: PushFixtures.scope, target: target).encoded)
        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        let expected = try #require(cpLiveContent(view.state, origin: origin, checkedAt: view.observedAt,
                                                  updatedAt: view.updatedAt))
        var pushed = try sent.contentState()
        pushed.checkedAt = expected.checkedAt
        // The brain's time moved with the later reading's "Checked" time (`LiveRevision`).
        #expect(try #require(pushed.updatedAt) <= (try #require(expected.updatedAt)))
        pushed.updatedAt = expected.updatedAt
        #expect(pushed == expected)
    }

    @Test func checkedAtAloneWaitsTenMinutes() async throws {
        let h = try await Self.phoneRun()
        defer { h.cleanup() }
        await h.runFor(31)
        #expect(await h.pushesSent().count == 1)
        await h.runFor(9 * 60)
        #expect(await h.pushesSent().count == 1, "only the Checked time changed")
        await h.runFor(70)
        let sent = await h.pushesSent()
        #expect(sent.count == 2)
        #expect(sent.last?.priority == "5")
        #expect(try sent.last?.contentState().phase == .inLine)
    }

    @Test func dashboardRunPushesToStartOnce() async throws {
        let h = try await RuntimeHarness.auto(acceptMode: .lastTwoMinutes, run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([PushFixtures.device()])
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        #expect(try await h.command(.join).outcome == "finished")
        await h.runFor(31)
        var sent = await h.pushesSent()
        #expect(sent.count == 1)
        #expect(sent.first?.token == PushFixtures.start)
        #expect(sent.first?.event == "start")
        #expect(sent.first?.aps["attributes"] as? [String: String] == ["accountName": "person"])

        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        sent = await h.pushesSent()
        #expect(sent.filter { $0.pushType == "liveactivity" }.count == 1, "started once; no update token yet")
        // Auto is off: the offer is the owner's, and with no activity to carry it, an alert (QA-01).
        #expect(sent.filter { $0.pushType == "alert" }.map(\.token) == [PushFixtures.alert])

        // The started activity's token arrives: the next change updates it.
        try await h.runtime.pushes.register(PushFixtures.device(activities: [PushFixtures.activity]))
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        await h.runFor(31)
        sent = await h.pushesSent().filter { $0.pushType == "liveactivity" }
        #expect(sent.count == 2)
        #expect(sent.last?.token == PushFixtures.activity)
        #expect(sent.last?.event == "update")
    }

    @Test func aQueuedUpdateGivesWayToTheEnd() async throws {
        let h = try await Self.phoneRun()
        defer { h.cleanup() }
        await h.runFor(31)
        h.stub.script(.userStatus, [.http(200, body: StubActionBodies.waiting)])
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        _ = try await h.phoneCommand(.leave)
        #expect(await h.pushesSent().map(\.event) == ["end"], "an update still queued is no use after the end")
    }

    @Test func runEndSendsOneEnd() async throws {
        let h = try await Self.phoneRun()
        defer { h.cleanup() }
        await h.runFor(31)
        #expect(await h.pushesSent().count == 1)
        h.stub.script(.userStatus, [.http(200, body: StubActionBodies.waiting)])
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        #expect(try await h.phoneCommand(.leave).outcome == "finished")
        #expect(await h.runtime.runRecord == nil)

        var sent = await h.pushesSent()
        #expect(sent.map(\.event) == ["update", "end"])
        #expect(sent.last?.aps["dismissal-date"] as? Int == 0, "left the line: it goes at once")
        await h.runFor(10 * 60)
        sent = await h.pushesSent()
        #expect(sent.count == 2, "nothing after the run")
    }

    // MARK: - Alerts

    @Test func offerRidesOnTheActivity() async throws {
        let h = try await Self.phoneRun(auto: true)
        defer { h.cleanup() }
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)

        let sent = await h.pushesSent()
        #expect(sent.allSatisfy { $0.pushType == "liveactivity" }, "no separate alert push")
        let alert = try #require(sent.last?.aps["alert"] as? [String: Any])
        #expect(alert["title"] as? String == "Your turn")
    }

    @Test func offerWithoutActivityIsAnAlert() async throws {
        let h = try await Self.phoneRun([PushFixtures.device()], auto: true)
        defer { h.cleanup() }
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)

        let alerts = await h.pushesSent().filter { $0.pushType == "alert" }
        #expect(alerts.count == 1)
        #expect(alerts.first?.token == PushFixtures.alert)
        #expect(alerts.first?.headers["apns-collapse-id"] == "cp.offer")
        #expect(alerts.first?.aps["interruption-level"] as? String == "time-sensitive")
    }

    @Test func alertPrefsAreHonoured() async throws {
        let h = try await Self.phoneRun(auto: true)
        defer { h.cleanup() }
        var settings = await h.runtime.settings
        settings.alerts.offer = false
        try await h.runtime.saveSettings(settings)
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)

        let sent = await h.pushesSent()
        #expect(try sent.last?.contentState().phase == .offer, "the activity still follows the offer")
        #expect(sent.allSatisfy { $0.aps["alert"] == nil && $0.pushType == "liveactivity" }, "but says nothing")
    }

    @Test func acceptedAfterAutoAccepts() async throws {
        let h = try await Self.phoneRun([PushFixtures.device()], acceptMode: .rightAway, auto: true)
        defer { h.cleanup() }
        await h.runFor(31)
        let offer = StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)
        h.stub.script(.userStatus, [.http(200, body: offer), .http(200, body: offer)])
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        #expect(h.stub.count(.accept) == 1)

        let titles = await h.pushesSent().filter { $0.pushType == "alert" }
            .compactMap { ($0.aps["alert"] as? [String: Any])?["title"] as? String }
        #expect(titles.contains { $0.hasPrefix("Accepted") }, "\(titles)")
    }

    @Test func doneChargingIsMove() async throws {
        let h = try await Self.phoneRun([PushFixtures.device(activities: [PushFixtures.activity])])
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.charging))
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: Self.plugOut))
        await h.runFor(31)
        #expect(await h.runtime.runRecord == nil, "charging finished ends the run")

        let sent = await h.pushesSent()
        let alerts = sent.filter { $0.pushType == "alert" }
        #expect(alerts.compactMap { ($0.aps["alert"] as? [String: Any])?["title"] as? String } == ["Charging done"],
               "said once: at PENDING_PLUG_OUT, not again when the run ends (QA-07)")
        let end = try #require(sent.last { $0.event == "end" })
        #expect(try end.contentState().phase == .done)
        #expect(end.aps["dismissal-date"] as? Int == 0, "F-68: the Complete card leaves the Lock Screen at once")
    }

    // MARK: - Whose run

    @Test func onlyTheInitiatingPhoneGetsPushes() async throws {
        let h = try await Self.phoneRun([Self.phone, Self.phoneB], auto: true)
        defer { h.cleanup() }
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)

        let sent = await h.pushesSent()
        #expect(!sent.isEmpty)
        #expect(Set(sent.map(\.token)).isSubset(of: [PushFixtures.activity, PushFixtures.alert]),
                "phone B registered last, but A started the run")
    }

    @Test func aJoinFromAnotherPhoneTakesTheRunOver() async throws {
        let h = try await Self.phoneRun([Self.phone, Self.phoneB])
        defer { h.cleanup() }
        await h.runFor(31)
        _ = try await h.phoneCommand(.join, from: PushFixtures.deviceB)
        #expect(await h.runtime.runRecord?.deviceId == PushFixtures.deviceB)

        var sent = await h.pushesSent()
        let end = try #require(sent.last { $0.event == "end" })
        #expect(end.token == PushFixtures.activity, "the old phone's activity ends")
        #expect(end.aps["dismissal-date"] as? Int == 0)

        await h.runFor(31)
        sent = await h.pushesSent()
        #expect(sent.last?.token == PushFixtures.otherActivity)
        #expect(sent.last?.event == "update")
    }

    @Test func theRunsOwnPhoneJoiningIsNotATakeover() async throws {
        let h = try await RuntimeHarness.auto(acceptMode: .lastTwoMinutes, run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([Self.phone])
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        #expect(try await h.command(.join).outcome == "finished")
        await h.runFor(31)
        #expect(await h.pushesSent().count == 1, "the dashboard's run goes to the phone that registered last")

        _ = try await h.phoneCommand(.join)
        #expect(await h.runtime.runRecord?.deviceId == PushFixtures.deviceA, "now tied to it by id")
        let sent = await h.pushesSent()
        #expect(!sent.contains { $0.event == "end" || $0.pushType == "alert" }, "the same phone is not told it moved")
    }

    @Test func aSignInGapNeverEndsTheActivity() async throws {
        let h = try await Self.phoneRun()
        defer { h.cleanup() }
        await h.runFor(31)
        #expect(await h.pushesSent().count == 1)
        // ChargePoint ends the session and the sign-in cannot reach it for a while.
        h.stub.script(.userStatus, [.http(401, body: "{}")])
        h.stub.setDefault(.login, .offline(.timedOut))
        await h.runFor(120)

        #expect(await h.runtime.runRecord != nil)
        #expect(!(await h.pushesSent()).contains { $0.event == "end" }, "signed out for a moment is not the run's end")
    }

    // MARK: - Review fixes (PR #99)

    /// I1: an offer update APNs refused is not "shown": its alert still reaches the phone.
    @Test func aFailedOfferUpdateStillAlerts() async throws {
        let h = try await Self.phoneRun(auto: true)
        defer { h.cleanup() }
        await h.runFor(31)
        #expect(await h.pushesSent().count == 1)
        h.apns.reply(.status(503, reason: nil), .status(503, reason: nil), .status(503, reason: nil))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)

        let alerts = await h.pushesSent().filter { $0.pushType == "alert" }
        #expect(alerts.map(\.token) == [PushFixtures.alert])
        #expect((alerts.first?.aps["alert"] as? [String: Any])?["title"] as? String == "Your turn")
        // The next reading sends the offer to the activity again.
        await h.runFor(31)
        #expect(try await h.pushesSent().last.map { try $0.contentState().phase } == .offer)
    }

    /// I1: a push-to-start APNs refused is tried again at the next reading.
    @Test func aFailedPushToStartIsTriedAgain() async throws {
        let h = try await RuntimeHarness.auto(acceptMode: .lastTwoMinutes, run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([PushFixtures.device()])
        h.apns.reply(.status(500, reason: nil), .status(500, reason: nil), .status(500, reason: nil))
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        #expect(try await h.command(.join).outcome == "finished")
        await h.runFor(31)
        _ = await h.pushesSent()
        await h.runFor(31)
        let starts = await h.pushesSent().filter { $0.event == "start" }
        #expect(starts.count == 4, "three refused tries, then a fresh start at the next reading")
    }

    /// I1: a push-to-start skipped because no APNs key was set yet goes out once the key is set.
    @Test func aPushToStartSkippedForNoKeyIsTriedAgain() async throws {
        let h = try await RuntimeHarness.auto(acceptMode: .lastTwoMinutes, run: false)
        defer { h.cleanup() }
        try await h.runtime.pushes.register(PushFixtures.device())
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        #expect(try await h.command(.join).outcome == "finished")
        await h.runFor(31)
        #expect(await h.pushesSent().isEmpty)

        try await h.runtime.pushes.saveKey(try PushFixtures.key())
        await h.runFor(31)
        #expect(await h.pushesSent().map(\.event) == ["start"])
    }

    /// I2: an Auto step that never left the brain is not "Couldn't do it" until Auto gives up.
    @Test func anUnsentAutoStepIsNoFailureAlertUntilAutoGivesUp() async throws {
        let h = try await Self.phoneRun([PushFixtures.device()], acceptMode: .rightAway, auto: true)
        defer { h.cleanup() }
        let offer = StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)
        h.stub.setDefault(.userStatus, .http(200, body: offer))
        h.stub.script(.userStatus, [.http(200, body: offer), .http(200, body: "not json")])
        await h.runFor(31)
        #expect(try await h.autoRows().count == 1)
        var failed = await h.pushesSent().filter { ($0.aps["alert"] as? [String: Any])?["title"] as? String
            == "Couldn't do it — your turn" }
        #expect(failed.isEmpty, "nothing was sent: Auto tries again")

        for _ in 0..<4 { h.stub.script(.userStatus, [.http(200, body: offer), .http(200, body: "not json")]) }
        await h.runFor(300)
        #expect(try await h.autoRows().count == RunPolicy.unsentLimit)
        failed = await h.pushesSent().filter { ($0.aps["alert"] as? [String: Any])?["title"] as? String
            == "Couldn't do it — your turn" }
        #expect(failed.count == 1, "told once, when Auto stops trying")
    }

    /// I3: the phone a dashboard run was given is kept in run.json, so a restart (and a newer
    /// phone registering meanwhile) never moves the run's pushes.
    @Test func aRestartMidRunKeepsThePhone() async throws {
        let h = try await RuntimeHarness.auto(acceptMode: .lastTwoMinutes, run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([Self.phone])
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        #expect(try await h.command(.join).outcome == "finished")
        await h.runFor(31)
        #expect(await h.pushesSent().count == 1)
        #expect(await h.runtime.runRecord?.deviceId == PushFixtures.deviceA, "chosen once, and kept")

        let again = try await h.restarted()
        try await again.runtime.pushes.register(Self.phoneB)
        again.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: again.clock.now(),
                                                                                 secondsLeft: 900)))
        await again.runFor(31)
        let sent = await again.pushesSent()
        #expect(!sent.isEmpty)
        #expect(sent.allSatisfy { $0.token == PushFixtures.activity || $0.token == PushFixtures.alert })
    }

    /// Minor: the run-moved alert respects the owner's alerts, and goes only to a phone the run
    /// actually pushed to.
    @Test func runMovedRespectsAlertsAndNeedsAPushedPhone() async throws {
        // A has no activity, no push-to-start token (so none is started by push after the grace,
        // `LivePushStartPolicy`) and no alert came up: the run has sent A nothing.
        let h = try await Self.phoneRun([PushFixtures.device(start: nil), Self.phoneB])
        defer { h.cleanup() }
        await h.runFor(31)
        #expect(await h.pushesSent().isEmpty)
        _ = try await h.phoneCommand(.join, from: PushFixtures.deviceB)
        #expect(await h.pushesSent().allSatisfy { $0.token != PushFixtures.alert }, "A heard nothing: not told")

        let off = try await Self.phoneRun([Self.phone, Self.phoneB])
        defer { off.cleanup() }
        var settings = await off.runtime.settings
        settings.alerts = BrainAlertPrefs(CpAlertPrefs(offer: false, accepted: false, snoozed: false, second: false,
                                                       move: false))
        try await off.runtime.saveSettings(settings)
        await off.runFor(31)
        _ = try await off.phoneCommand(.join, from: PushFixtures.deviceB)
        let sent = await off.pushesSent()
        #expect(sent.contains { $0.event == "end" && $0.token == PushFixtures.activity })
        #expect(!sent.contains { $0.pushType == "alert" }, "alerts are off")
    }

    // MARK: - Safety

    @Test func nothingIsSentWithoutARun() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([Self.phone])
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(15 * 60)
        await h.runtime.pushRunState()

        #expect(await h.pushesSent().isEmpty, "a waitlist seen, not owned, is never pushed")
        #expect(h.apns.clientsMade.isEmpty)
    }

    @Test func pushesNeverCallChargePoint() async throws {
        let h = try await Self.phoneRun(auto: true)
        defer { h.cleanup() }
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        let calls = h.stub.requests.count
        await h.runtime.pushRunState()
        await h.runtime.pushRunEnded()
        #expect(!(await h.pushesSent()).isEmpty)
        #expect(h.stub.requests.count == calls, "deciding and sending pushes make no ChargePoint call")
    }

    @Test func tokensNeverReachLogsEventsOrRunFile() async throws {
        let h = try await Self.phoneRun([Self.phone, Self.phoneB], auto: true)
        defer { h.cleanup() }
        h.apns.reply(.status(410, reason: "Unregistered"))
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        _ = await h.pushesSent()

        let tokens = [Self.phone, Self.phoneB].flatMap(\.tokens)
        let run = try String(decoding: Data(contentsOf: h.file("run.json")), as: UTF8.self)
        #expect(run.contains(PushFixtures.deviceA), "run.json names the phone")
        let events = try scalarStrings("SELECT payload FROM events", path: h.dbPath).joined()
        let snapshot = String(decoding: try BrainJSON.encoder(timeZone: losAngeles)
            .encode(SnapshotJSON(dto: await h.runtime.snapshot())), as: UTF8.self)
        for token in tokens {
            #expect(!run.contains(token))
            #expect(!events.contains(token))
            #expect(!snapshot.contains(token))
            #expect(!h.logs.lines.joined().contains(token))
        }
    }
}

extension RuntimeHarness {
    /// Sets the APNs key and registers `devices` (in order: the last is the newest).
    func setUpPushes(_ devices: [PushDevice]) async throws {
        try await runtime.pushes.saveKey(try PushFixtures.key())
        for device in devices { try await runtime.pushes.register(device) }
    }

    /// A command from the iPhone `device`, received and run; its row.
    @discardableResult
    func phoneCommand(_ kind: BrainCommandKind, from device: String = PushFixtures.deviceA, minutes: Int? = nil,
                      via: BrainCommandVia? = nil,
                      sourceLocation: SourceLocation = #_sourceLocation) async throws -> RequestRow {
        let command = BrainCommand(requestId: UUID(), source: .iphone, kind: kind, minutes: minutes, deviceId: device,
                                   via: via)
        #expect(try await runtime.acceptCommand(command), sourceLocation: sourceLocation)
        await runtime.runCommand(command)
        return try await row(command.requestId, sourceLocation: sourceLocation)
    }

    /// Everything sent to APNs so far, after the queue has drained.
    func pushesSent() async -> [SentPush] {
        await runtime.pushes.drain()
        return apns.sent
    }
}
