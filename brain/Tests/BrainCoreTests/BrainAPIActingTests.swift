import Foundation
import HearthCore
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// Acting commands at the API (Phase 2 Task 6): the watch-only and location gates, `minutes`
/// and `target`, the durable receive before the 202, and the run outcome in the snapshot.
@Suite struct BrainAPIActingTests {
    static let actingWords = ["join", "leave", "accept", "snooze", "rejoin", "still", "done"]
    /// The commands that answer an offer, so must name it (`BrainCommandKind.targeted`).
    static let offerWords = ["accept", "snooze", "rejoin", "still", "done"]
    /// What the dashboard shows for `StubBodies.acceptPending`.
    static var acceptPendingTarget: [String: Any] { ["phase": "ACCEPT_PENDING", "deviceId": 16_235_001] }

    // MARK: - Gates

    @Test func actingCommandsWhileWatchOnlyAre409AndRecordNothing() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        h.runtime.stub.confirmActions()
        await h.runtime.runtime.tick() // booted and signed in, watch-only on (the default)
        for word in Self.actingWords {
            var body: [String: Any] = ["command": word, "source": "dashboard", "requestId": UUID().uuidString]
            if word == "snooze" { body["minutes"] = 30 }
            let (status, text) = try await post(h, body)
            #expect(status == .conflict, "\(word)")
            #expect(text == #"{"error":"watch-only"}"#, "\(word)")
        }
        #expect(try await rows(h).isEmpty)
        #expect(h.runtime.stub.actionRequests.isEmpty)
    }

    /// Auto's commands are queued (202) and run in order; they call no ChargePoint endpoint.
    @Test func autoCommandsAreQueuedAndRun() async throws {
        let h = try await actingAPI()
        defer { h.cleanup() }
        let consumer = consume(h)
        defer { consumer.cancel() }
        let before = h.runtime.stub.requests.count
        let on = UUID(), off = UUID()
        #expect(try await post(h, body("autoOn", id: on.uuidString)).0 == .accepted)
        #expect(try await post(h, body("autoOff", id: off.uuidString)).0 == .accepted)
        let refused = try await runQueued(h, on)
        #expect(refused.outcome == "failed", "the last reading shows no place in line")
        #expect(refused.note == AutoNotes.notInLine)
        let offRow = try await runQueued(h, off)
        #expect(offRow.outcome == "finished")
        #expect(offRow.note == AutoNotes.alreadyOff)
        #expect(h.runtime.stub.requests.count == before, "no ChargePoint call")
    }

    @Test func autoOnWithNoLocationIs409NoLocation() async throws {
        let h = try await actingAPI(location: nil)
        defer { h.cleanup() }
        let (status, text) = try await post(h, body("autoOn"))
        #expect(status == .conflict)
        #expect(text == #"{"error":"no-location"}"#)
        #expect(try await rows(h).isEmpty)
        #expect(try await post(h, body("autoOff")).0 == .accepted, "off needs no location")
    }

    @Test func joinWithNoLocationIs409NoLocation() async throws {
        let h = try await actingAPI(location: nil)
        defer { h.cleanup() }
        let (status, text) = try await post(h, body("join"))
        #expect(status == .conflict)
        #expect(text == #"{"error":"no-location"}"#)
        #expect(try await rows(h).isEmpty)
        // Leave needs no location.
        let (leave, _) = try await post(h, body("leave"))
        #expect(leave == .accepted)
    }

    @Test func invalidMinutesAre400AndRecordNothing() async throws {
        let h = try await actingAPI()
        defer { h.cleanup() }
        let snoozes: [Any?] = [nil, 0, 5, 9, 11, 45, 61, 15.5, "10", "15", true, NSNull(), [15]]
        for minutes in snoozes {
            var snooze = body("snooze")
            snooze["minutes"] = minutes
            let (status, text) = try await post(h, snooze)
            #expect(status == .badRequest, "\(String(describing: minutes))")
            #expect(text == #"{"error":"minutes must be 10, 15, 30 or 60"}"#)
        }
        for word in ["join", "accept", "signIn", "watchOnlyOn"] {
            var other = body(word)
            other["minutes"] = 15
            let (status, text) = try await post(h, other)
            #expect(status == .badRequest, "\(word)")
            #expect(text == #"{"error":"minutes is only for snooze"}"#)
        }
        #expect(try await rows(h).isEmpty)
        #expect(h.runtime.stub.actionRequests.isEmpty)
    }

    // MARK: - Received before the 202, run once

    @Test func joinIsRecordedBeforeThe202RunsAndReplaysOnce() async throws {
        let h = try await actingAPI()
        defer { h.cleanup() }
        h.runtime.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        let id = UUID()
        let (status, text) = try await post(h, body("join", id: id.uuidString.uppercased()))
        #expect(status == .accepted)
        #expect(text == #"{"requestId":"\#(id.uuidString.lowercased())"}"#)
        let received = try #require(try await rows(h).first)
        #expect(received.id == id && received.command == "join")
        #expect(StoreVocabulary.inFlight.contains(received.outcome))
        #expect(h.runtime.stub.actionRequests.isEmpty, "nothing sent before the queue runs it")

        let consumer = consume(h)
        defer { consumer.cancel() }
        let row = try await runQueued(h, id)
        #expect(row.outcome == "finished" && row.note == "Joined the waitlist")
        #expect(h.runtime.stub.count(.join) == 1)

        let (again, echoed) = try await post(h, body("join", id: id.uuidString))
        #expect(again == .accepted)
        #expect(echoed == text, "the same id back")
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(h.runtime.stub.count(.join) == 1, "never sent twice")
        #expect(try await rows(h).count == 1)
    }

    /// A client retrying an id the store already has (its 202 was lost) gets 202 again, even
    /// when the queue is full; a fresh id still gets 429.
    @Test func aReplayedIdIs202EvenWhenTheQueueIsFull() async throws {
        let h = try await actingAPI(commandCapacity: 1)
        defer { h.cleanup() }
        let id = UUID()
        let (first, text) = try await post(h, body("join", id: id.uuidString))
        #expect(first == .accepted) // no consumer: the one slot stays taken
        let (again, echoed) = try await post(h, body("join", id: id.uuidString.uppercased()))
        #expect(again == .accepted)
        #expect(echoed == text)
        #expect(try await post(h, body("join")).0 == .tooManyRequests)
        #expect(try await rows(h).count == 1)
    }

    /// The same for an id accepted before watch-only was turned on: 202, never run; a fresh one
    /// is refused.
    @Test func aReplayedIdIs202AfterWatchOnlyTurnedOn() async throws {
        let h = try await actingAPI()
        defer { h.cleanup() }
        let id = UUID()
        #expect(try await post(h, body("leave", id: id.uuidString)).0 == .accepted)
        try await h.runtime.runtime.setWatchOnly(true)
        let (again, echoed) = try await post(h, body("leave", id: id.uuidString))
        #expect(again == .accepted)
        #expect(echoed == #"{"requestId":"\#(id.uuidString.lowercased())"}"#)
        #expect(try await post(h, body("leave")).0 == .conflict)
        #expect(try await rows(h).count == 1)
    }

    @Test func snoozeCarriesItsMinutes() async throws {
        let h = try await actingAPI()
        defer { h.cleanup() }
        let consumer = consume(h)
        defer { consumer.cancel() }
        h.runtime.stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        let id = UUID()
        var snooze = shown("snooze", id: id.uuidString)
        snooze["minutes"] = 30
        #expect(try await post(h, snooze).0 == .accepted)
        let row = try await runQueued(h, id)
        #expect(row.outcome == "finished" && row.note == "Snoozed 30 min")
        let sent = try #require(h.runtime.stub.actionRequests.first)
        #expect(sent.request.httpBody.map { String(decoding: $0, as: UTF8.self) } == "snoozeTime=1800")
    }

    // MARK: - Target (iPhone sameTargetKey parity)

    @Test func aChangedTargetSendsNothing() async throws {
        let h = try await actingAPI()
        defer { h.cleanup() }
        let consumer = consume(h)
        defer { consumer.cancel() }
        h.runtime.stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        let shown: [[String: Any]] = [
            ["phase": "WAITING", "stationIds": [13_104_611, 16_235_001]],
            ["phase": "ACCEPT_PENDING", "stationIds": [13_104_611]],
            ["phase": "ACCEPT_PENDING", "deviceId": 13_104_611],
        ]
        for target in shown {
            let id = UUID()
            var accept = body("accept", id: id.uuidString)
            accept["target"] = target
            #expect(try await post(h, accept).0 == .accepted)
            let row = try await runQueued(h, id)
            #expect(row.outcome == "failed")
            #expect(row.note == "The offer changed — check again")
        }
        #expect(h.runtime.stub.actionRequests.isEmpty)
        let snapshot = await h.runtime.runtime.snapshot()
        #expect(snapshot.alert == "Couldn’t accept: the offer changed — check again")
    }

    @Test func theShownTargetIsSent() async throws {
        let shown: [[String: Any]] = [
            ["phase": "ACCEPT_PENDING", "stationIds": [16_235_001, 13_104_611]],
            ["phase": "ACCEPT_PENDING", "deviceId": 16_235_001],
            ["phase": "ACCEPT_PENDING", "stationIds": [13_104_611, 16_235_001, 13_104_611], "deviceId": 16_235_001],
        ]
        for target in shown {
            let h = try await actingAPI()
            defer { h.cleanup() }
            let consumer = consume(h)
            defer { consumer.cancel() }
            h.runtime.stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
            let id = UUID()
            var accept = body("accept", id: id.uuidString)
            accept["target"] = target
            #expect(try await post(h, accept).0 == .accepted)
            let row = try await runQueued(h, id)
            #expect(row.outcome == "finished", "\(target)")
            #expect(h.runtime.stub.count(.accept) == 1)
        }
    }

    /// Every offer command must name what the owner was shown (0.2.6): left out or null is 400
    /// with a plain error, nothing is recorded and nothing is sent.
    @Test func aMissingTargetIs400ForEachOfferCommand() async throws {
        let h = try await actingAPI()
        defer { h.cleanup() }
        for word in Self.offerWords {
            for target in [nil, NSNull()] as [Any?] {
                var command = body(word)
                if word == "snooze" { command["minutes"] = 30 }
                command["target"] = target
                let (status, text) = try await post(h, command)
                #expect(status == .badRequest, "\(word) \(String(describing: target))")
                #expect(error(text) == "Refresh and try again — this command must name the offer you saw",
                        "\(word): \(text)")
            }
        }
        #expect(try await rows(h).isEmpty)
        #expect(h.runtime.stub.actionRequests.isEmpty)
    }

    /// A valid target is still accepted for each of them, a key left out inside it still unchecked.
    @Test func aValidTargetIsStillAcceptedForEachOfferCommand() async throws {
        let h = try await actingAPI(commandCapacity: 16) // no consumer: every row stays queued
        defer { h.cleanup() }
        let targets: [[String: Any]] = [
            ["phase": "ACCEPT_PENDING", "deviceId": 16_235_001],
            ["phase": "ACCEPT_PENDING", "stationIds": [16_235_001], "deviceId": 16_235_001, "port": 1,
             "startMs": 1_700_000_000_000],
            ["phase": "WAITING", "stationIds": NSNull(), "deviceId": NSNull()],
        ]
        for word in Self.offerWords {
            for target in targets {
                var command = body(word)
                if word == "snooze" { command["minutes"] = 10 }
                command["target"] = target
                let (status, text) = try await post(h, command)
                #expect(status == .accepted, "\(word) \(target): \(text)")
            }
        }
        #expect(try await rows(h).count == Self.offerWords.count * targets.count)
    }

    /// The phones' shortest snooze: 10 minutes is sent as ChargePoint's `snoozeTime` in seconds,
    /// as the Android app sends it (600).
    @Test func snoozeTakesTenMinutesLikeThePhones() async throws {
        let h = try await actingAPI()
        defer { h.cleanup() }
        let consumer = consume(h)
        defer { consumer.cancel() }
        h.runtime.stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        let id = UUID()
        var snooze = shown("snooze", id: id.uuidString)
        snooze["minutes"] = 10
        #expect(try await post(h, snooze).0 == .accepted)
        let row = try await runQueued(h, id)
        #expect(row.outcome == "finished" && row.note == "Snoozed 10 min")
        let sent = try #require(h.runtime.stub.actionRequests.first)
        #expect(sent.request.httpBody.map { String(decoding: $0, as: UTF8.self) } == "snoozeTime=600")
    }

    @Test func invalidTargetsAre400() async throws {
        let h = try await actingAPI()
        defer { h.cleanup() }
        let bad: [Any] = [
            "ACCEPT_PENDING", 7, [1, 2],
            ["phase": "ACCEPT_PENDING"],
            ["stationIds": [1]],
            ["phase": "accept pending", "deviceId": 1],
            ["phase": "ACCEPT_PENDING", "deviceId": 1, "token": "T0K3N"],
            ["phase": "ACCEPT_PENDING", "stationIds": Array(1...51)],
            ["phase": "ACCEPT_PENDING", "stationIds": [1, "2"]],
            ["phase": "ACCEPT_PENDING", "stationIds": [1, 2.5]],
            ["phase": "ACCEPT_PENDING", "stationIds": [true]],
            ["phase": "ACCEPT_PENDING", "stationIds": [0]],
            ["phase": "ACCEPT_PENDING", "stationIds": 1],
            ["phase": "ACCEPT_PENDING", "deviceId": "16235001"],
            ["phase": "ACCEPT_PENDING", "deviceId": -1],
        ]
        for target in bad {
            var accept = body("accept")
            accept["target"] = target
            let (status, text) = try await post(h, accept)
            #expect(status == .badRequest, "\(target)")
            #expect(error(text) == APIInput.targetRule, "\(target): \(text)")
            #expect(!text.contains("T0K3N"))
        }
        let fifty = ["phase": "ACCEPT_PENDING", "stationIds": Array(1...50)] as [String: Any]
        var accept = body("accept")
        accept["target"] = fifty
        #expect(try await post(h, accept).0 == .accepted, "50 ids are accepted")
        for word in ["join", "joinAuto", "signIn"] {
            var other = body(word)
            other["target"] = ["phase": "WAITING", "deviceId": 1]
            let (status, text) = try await post(h, other)
            #expect(status == .badRequest, "\(word)")
            #expect(text == #"{"error":"target is only for accept, snooze, rejoin, still, done and leave"}"#)
        }
    }

    // MARK: - Run outcomes in the snapshot

    @Test func theSnapshotAlertSaysHowTheActionEnded() async throws {
        let h = try await actingAPI()
        defer { h.cleanup() }
        let consumer = consume(h)
        defer { consumer.cancel() }
        h.runtime.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        // The join's preflight sees no queue; its re-read (0.3.12: after the row) the place.
        h.runtime.stub.script(.userStatus, [.http(200, body: StubBodies.idle), .http(200, body: StubActionBodies.waiting)])
        let join = UUID()
        #expect(try await post(h, body("join", id: join.uuidString)).0 == .accepted)
        _ = try await runQueued(h, join)
        #expect(try await snapshotAlert(h) == "Joined MG1")

        // Accepted, then waiting for the plug until 9:52 AM (t0 is 9:00 AM in Los Angeles).
        let plugIn = #"{"user_status":{"waitlist":{"state":{"state":"PENDING_PLUG_IN","#
            + #""startTimeUTC":\#(Int(t0.timeIntervalSince1970)),"duration":3120,"deviceId":16235001,"#
            + #""portNo":1},"stations":[{"deviceId":16235001,"name":"MG MG-29 P3"}]}}}"#
        h.runtime.stub.script(.userStatus, [.http(200, body: StubBodies.acceptPending), .http(200, body: plugIn)])
        let accept = UUID()
        #expect(try await post(h, shown("accept", id: accept.uuidString)).0 == .accepted)
        _ = try await runQueued(h, accept)
        let accepted = try #require(try await snapshotAlert(h))
        #expect(accepted.hasPrefix("Accepted the offer at "))
        #expect(accepted.hasSuffix(" · plug in by 9:52 AM"))

        // Sent, but not confirmed: the owner checks the app.
        h.runtime.stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        h.runtime.stub.setDefault(.accept, .http(500, body: "{}"))
        let unsure = UUID()
        #expect(try await post(h, shown("accept", id: unsure.uuidString)).0 == .accepted)
        _ = try await runQueued(h, unsure)
        let text = try #require(try await snapshotAlert(h))
        #expect(text == "Couldn’t accept — check the ChargePoint app")
        #expect(!text.contains("500") && !text.contains(StubActionBodies.offerToken))
    }

    /// The previous command's sent call never colours the next one's alert: a leave refused at a
    /// gate after a sent join says nothing was sent.
    @Test func aGateRefusalAfterASentActionSaysNothingWasSent() async throws {
        let h = try await actingAPI()
        defer { h.cleanup() }
        let consumer = consume(h)
        defer { consumer.cancel() }
        h.runtime.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        let join = UUID()
        #expect(try await post(h, body("join", id: join.uuidString)).0 == .accepted)
        #expect(try await runQueued(h, join).outcome == "finished")
        try await h.runtime.runtime.setWatchOnly(true)

        // Past the API's gate (queued directly), so the runtime's gate refuses it.
        let leave = BrainCommand(requestId: UUID(), source: .dashboard, kind: .leave)
        #expect(try await h.runtime.runtime.acceptCommand(leave))
        #expect(await h.commands.reserve())
        await h.commands.enqueue(leave)
        #expect(try await runQueued(h, leave.requestId).outcome == "failed")
        #expect(h.runtime.stub.count(.leave) == 0)
        #expect(try await snapshotAlert(h) == "Couldn’t leave: watch-only is on; nothing was sent to ChargePoint")
    }

    /// A leave that can't tell whether the line is empty says what to do first, in the alert too (QA-268).
    @Test func aLeaveThatCannotTellSaysToCheckChargePointFirst() async throws {
        let h = try await actingAPI()
        defer { h.cleanup() }
        let consumer = consume(h)
        defer { consumer.cancel() }
        h.runtime.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.unknownPhase))
        let leave = UUID()
        #expect(try await post(h, body("leave", id: leave.uuidString)).0 == .accepted)
        #expect(try await runQueued(h, leave).note == "Check ChargePoint. You may still be in line.")
        #expect(h.runtime.stub.count(.leave) == 0)
        #expect(try await snapshotAlert(h) == "Couldn’t leave: check ChargePoint. You may still be in line.")
    }

    /// ChargePoint's own plain reason for a refusal is kept; a status code never reaches the owner.
    @Test func aRefusalAfterTheSendKeepsAPlainReason() async throws {
        let h = try await actingAPI()
        defer { h.cleanup() }
        let consumer = consume(h)
        defer { consumer.cancel() }
        h.runtime.stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        h.runtime.stub.setDefault(.accept, .http(200, body: StubActionBodies.declined))
        let declined = UUID()
        #expect(try await post(h, shown("accept", id: declined.uuidString)).0 == .accepted)
        #expect(try await runQueued(h, declined).note == CP_REFUSED)
        #expect(try await snapshotAlert(h) == "Couldn’t accept — ChargePoint refused the request")

        // A 401 on the new session too: the note names the code, the alert does not.
        h.runtime.stub.setDefault(.accept, .http(401, body: "{}"))
        let lapsed = UUID()
        #expect(try await post(h, shown("accept", id: lapsed.uuidString)).0 == .accepted)
        #expect(try await runQueued(h, lapsed).note == "ChargePoint replied 401")
        #expect(try await snapshotAlert(h) == "Couldn’t accept — check the ChargePoint app")
    }

    // MARK: - Helpers

    /// Booted, signed in, watch-only off, the location saved; every action confirms.
    private func actingAPI(location: CpLocation? = BrainActionsTests.location,
                           commandCapacity: Int = 8) async throws -> APIHarness {
        let h = try await APIHarness.make(commandCapacity: commandCapacity)
        h.runtime.stub.confirmActions()
        await h.runtime.runtime.tick()
        try await h.runtime.runtime.setWatchOnly(false)
        var settings = await h.runtime.runtime.settings
        settings.location = location
        try await h.runtime.runtime.saveSettings(settings)
        #expect(await h.runtime.runtime.actsAllowed)
        return h
    }

    private func body(_ word: String, id: String = UUID().uuidString) -> [String: Any] {
        ["command": word, "source": "dashboard", "requestId": id]
    }

    /// An offer command naming what the dashboard shows for `StubBodies.acceptPending`.
    private func shown(_ word: String, id: String) -> [String: Any] {
        var command = body(word, id: id)
        command["target"] = Self.acceptPendingTarget
        return command
    }

    private func post(_ h: APIHarness, _ body: [String: Any]) async throws -> (HTTPResponse.Status, String) {
        let buffer = jsonBody(body)
        return try await h.test { client in
            try await client.execute(uri: "/v1/command", method: .post, headers: authorized(),
                                     body: buffer) { ($0.status, $0.text) }
        }
    }

    private func error(_ text: String) -> String? {
        let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        return object?["error"] as? String
    }

    private func rows(_ h: APIHarness) async throws -> [RequestRow] {
        try await h.runtime.store.requests(filter: nil, limit: 50)
    }

    /// The queue's consumer (one per harness: a cancelled consumer ends the queue's stream).
    private func consume(_ h: APIHarness) -> Task<Void, Never> {
        Task { await h.commands.run(on: h.runtime.runtime) }
    }

    /// Waits until request `id` has ended (the consumer runs it) and, as a phone does, until the
    /// snapshot no longer names it (`readingAfter`: its re-read and final words are done), and
    /// returns its row. Waiting on the row alone raced the accept's re-read.
    private func runQueued(_ h: APIHarness, _ id: UUID,
                           sourceLocation: SourceLocation = #_sourceLocation) async throws -> RequestRow {
        let store = h.runtime.store
        let runtime = h.runtime.runtime
        let ended = await eventually {
            let row = (try? await store.requests(filter: nil, limit: 50))?.first { $0.id == id }
            let done = row.map { !StoreVocabulary.inFlight.contains($0.outcome) } ?? false
            return done ? await runtime.snapshot().readingAfter != id : false
        }
        #expect(ended, "request \(id) ended", sourceLocation: sourceLocation)
        return try #require(try await rows(h).first { $0.id == id }, sourceLocation: sourceLocation)
    }

    private func snapshotAlert(_ h: APIHarness) async throws -> String? {
        let body = try await h.test { client in
            try await client.execute(uri: "/v1/snapshot", method: .get, headers: authorized()) { $0.text }
        }
        return try dashboardDecoder().decode(DashboardSnapshot.self, from: Data(body.utf8)).alert
    }
}
