import Foundation
import Hummingbird
import HummingbirdTesting
import SQLite
import Testing
@testable import BrainCore

/// Accepted commands are durable before the 202 and run at most once, whatever the client
/// replays; credentials answer before the sign-in they cause; the snapshot carries the alert.
@Suite struct BrainAPICommandTests {
    private func requests(_ h: APIHarness) async throws -> [RequestRow] {
        try await h.runtime.store.requests(filter: nil, limit: 50)
    }

    @Test func acceptedCommandIsRecordedBeforeThe202() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        let id = UUID()
        try await h.test { client in
            try await client.execute(uri: "/v1/command", method: .post, headers: authorized(),
                                     body: signInBody(id.uuidString)) { #expect($0.status == .accepted) }
            // No consumer runs: the request is still visible, as running (R16).
            try await client.execute(uri: "/v1/requests", method: .get, headers: authorized()) { response in
                let row = try #require((try response.jsonObject()["requests"] as? [[String: Any]])?.first)
                #expect(row["id"] as? String == id.uuidString.lowercased())
                #expect(row["outcome"] as? String == "running")
                #expect(row["durationMs"] is NSNull)
                #expect((row["steps"] as? [[String: Any]])?.first?["label"] as? String == "Received from Dashboard")
            }
        }
        #expect(h.runtime.stub.count(.login) == 0)
    }

    @Test func acceptedCommandSurvivesARestartAsDropped() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        let id = UUID()
        try await h.test { client in
            try await client.execute(uri: "/v1/command", method: .post, headers: authorized(),
                                     body: signInBody(id.uuidString)) { #expect($0.status == .accepted) }
        }
        let after = try await h.runtime.restarted()
        let row = try #require(try await after.store.requests(filter: nil, limit: 5).first)
        #expect(row.id == id && row.outcome == "dropped" && row.note == "Brain restarted")
    }

    @Test func replayedRequestIdNeverRunsAgain() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        await h.runtime.runtime.tick() // boot: one sign-in
        let id = UUID()
        try await h.test { client in
            try await client.execute(uri: "/v1/command", method: .post, headers: authorized(),
                                     body: signInBody(id.uuidString.lowercased())) { #expect($0.status == .accepted) }
        }
        let consumer = Task { await h.commands.run(on: h.runtime.runtime) }
        #expect(await eventually { (try? await h.runtime.store.requests(filter: "finished", limit: 5))?.count == 1 })
        consumer.cancel()
        let logins = h.runtime.stub.count(.login)
        let before = try #require(try await requests(h).first)

        // The same id again, through a fresh queue (as after the API layer restarted), in upper case.
        let fresh = try await APIHarness.over(h.runtime)
        try await fresh.test { client in
            try await client.execute(uri: "/v1/command", method: .post, headers: authorized(),
                                     body: signInBody(id.uuidString.uppercased())) { response in
                #expect(response.status == .accepted)
                let echoed = try response.jsonObject()["requestId"] as? String
                #expect(echoed == id.uuidString.lowercased())
            }
        }
        let again = Task { await fresh.commands.run(on: h.runtime.runtime) }
        try await Task.sleep(nanoseconds: 200_000_000)
        again.cancel()
        #expect(h.runtime.stub.count(.login) == logins, "no second sign-in")
        let rows = try await requests(h)
        #expect(rows.count == 1)
        #expect(rows.first == before, "the finished row and its steps are unchanged")
    }

    /// cp-confirm-speed round 3: a phone's Try again re-sends its request id. The same id with
    /// another command is never that request: refused, never "already received".
    @Test func aReplayedIdWithAnotherCommandIsRefused() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        let id = UUID().uuidString.lowercased()
        try await h.test { client in
            try await client.execute(uri: "/v1/command", method: .post, headers: authorized(),
                                     body: signInBody(id)) { #expect($0.status == .accepted) }
            let other = ByteBuffer(string: #"{"command":"autoOff","source":"dashboard","requestId":"\#(id)"}"#)
            try await client.execute(uri: "/v1/command", method: .post, headers: authorized(), body: other) { response in
                #expect(response.status == .conflict)
                let error = try response.jsonObject()["error"] as? String
                #expect(error == BrainAPIPolicy.requestIdReused)
            }
            // The same command again is still the one request.
            try await client.execute(uri: "/v1/command", method: .post, headers: authorized(),
                                     body: signInBody(id)) { #expect($0.status == .accepted) }
        }
        #expect(try await requests(h).count == 1)
    }

    @Test func duplicateWhileQueuedRunsOnce() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        await h.runtime.runtime.tick() // boot: one sign-in
        let id = UUID()
        try await h.test { client in
            for text in [id.uuidString.lowercased(), id.uuidString.uppercased()] {
                try await client.execute(uri: "/v1/command", method: .post, headers: authorized(),
                                         body: signInBody(text)) { #expect($0.status == .accepted) }
            }
        }
        let consumer = Task { await h.commands.run(on: h.runtime.runtime) }
        #expect(await eventually { (try? await h.runtime.store.requests(filter: "finished", limit: 5))?.count == 1 })
        try await Task.sleep(nanoseconds: 200_000_000)
        consumer.cancel()
        #expect(h.runtime.stub.count(.login) == 2, "the boot sign-in and exactly one for the command")
        #expect(try await requests(h).count == 1)
    }

    @Test func fullQueueIs429AndRecordsNothing() async throws {
        let h = try await APIHarness.make(commandCapacity: 1)
        defer { h.cleanup() }
        let refused = UUID()
        try await h.test { client in
            try await client.execute(uri: "/v1/command", method: .post, headers: authorized(),
                                     body: signInBody(UUID().uuidString)) { #expect($0.status == .accepted) }
            try await client.execute(uri: "/v1/command", method: .post, headers: authorized(),
                                     body: signInBody(refused.uuidString)) { #expect($0.status == .tooManyRequests) }
        }
        #expect(try await requests(h).map(\.id).contains(refused) == false)
    }

    @Test func credentialsAnswerBeforeTheSignInTheyCause() async throws {
        let stub = StubChargePoint()
        // The sign-in is held until the test lets go, so the order is the proof (QA-46: this was
        // a wall-clock budget, and a blocking semaphore wait that starved a slow runner's pool).
        let signIn = ReplyHold()
        stub.hold(.login, with: signIn)
        let h = try await APIHarness.make(saved: nil, stub: stub)
        defer { h.cleanup() }
        let loop = Task { await h.runtime.runtime.run() }
        defer { loop.cancel() }
        #expect(await eventually { h.runtime.clock.sleeperCount == 1 }, "booted with no credentials, asleep")

        // A handler that waited for the sign-in would answer only after this bound's release,
        // so it fails the `isReleased` check below instead of hanging the suite. Started here,
        // just before the request, so a slow setup cannot use it up.
        let bound = signIn.releaseAfter(ReplyHold.hangBound)
        defer { bound.cancel() }
        try await h.test { client in
            try await client.execute(uri: "/v1/credentials", method: .post, headers: authorized(),
                                     body: jsonBody(["email": StubAccount.email, "password": StubAccount.password])) {
                #expect($0.status == .noContent)
            }
        }
        #expect(signIn.isReleased == false, "the 204 came back while the sign-in was still held")
        // `wakeEarly` drove the sign-in without the clock moving; it is waiting in the hold.
        #expect(await eventually { h.runtime.stub.count(.login) == 1 && signIn.waitingCount == 1 })
        #expect(h.runtime.clock.now() == t0)
        signIn.release()
        #expect(await eventually { await h.runtime.runtime.snapshot().health == .signedIn })
    }

    @Test func snapshotCarriesTheOwnerAlert() async throws {
        let stub = StubChargePoint()
        stub.script(.login, [.http(401, body: #"{"error":"invalid credentials"}"#)])
        let h = try await APIHarness.make(stub: stub)
        defer { h.cleanup() }
        await h.runtime.runtime.tick() // boot: the sign-in is rejected
        let body = try await h.test { client in
            try await client.execute(uri: "/v1/snapshot", method: .get, headers: authorized()) { $0.text }
        }
        let snapshot = try dashboardDecoder().decode(DashboardSnapshot.self, from: Data(body.utf8))
        #expect(snapshot.health == "rejected")
        #expect(snapshot.alert == SignInPolicy.rejectedAlert)
        #expect(!body.contains(StubAccount.password) && !body.contains(StubAccount.email))
    }
}

/// `watchOnlyOn` / `watchOnlyOff`: through `setWatchOnly`, applied before the 202, logged as
/// request rows; off needs the brain booted and signed in.
@Suite struct BrainAPIWatchOnlyTests {
    private func post(_ h: APIHarness, _ word: String, id: UUID = UUID()) async throws
        -> (HTTPResponse.Status, String) {
        let buffer = jsonBody(["command": word, "source": "dashboard", "requestId": id.uuidString])
        return try await h.test { client in
            try await client.execute(uri: "/v1/command", method: .post, headers: authorized(),
                                     body: buffer) { ($0.status, $0.text) }
        }
    }

    private func row(_ h: APIHarness, _ id: UUID) async throws -> RequestRow {
        try #require(try await h.runtime.store.requests(filter: nil, limit: 50).first { $0.id == id })
    }

    @Test func offThenOnChangeTheSettingsAndAreLogged() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        await h.runtime.runtime.tick() // booted and signed in
        let off = UUID()
        let (status, text) = try await post(h, "watchOnlyOff", id: off)
        #expect(status == .accepted)
        #expect(text == #"{"requestId":"\#(off.uuidString.lowercased())"}"#)
        #expect(await h.runtime.runtime.settings.watchOnly == false, "applied before the reply")
        let offRow = try await row(h, off)
        #expect(offRow.command == "watchOnlyOff" && offRow.outcome == "finished")
        #expect(offRow.note == "Watch-only is off; the brain acts when asked")
        #expect(await h.runtime.runtime.snapshot().settings.watchOnly == false)
        let saved = try JSONDecoder().decode(BrainSettings.self, from: Data(contentsOf: h.runtime.file("settings.json")))
        #expect(saved.watchOnly == false)

        let on = UUID()
        #expect(try await post(h, "watchOnlyOn", id: on).0 == .accepted)
        #expect(await h.runtime.runtime.settings.watchOnly)
        #expect(try await row(h, on).note == "Watch-only is on; the brain won't act on ChargePoint")
        #expect(h.allLogs.contains { $0.contains("watchOnlyOn \(on.uuidString.lowercased()) from dashboard") })
        #expect(try await post(h, "join").0 == .conflict, "acting is refused again")
    }

    @Test func replayedWatchOnlyIdIsNotRunAgain() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        let id = UUID()
        #expect(try await post(h, "watchOnlyOff", id: id).0 == .accepted)
        try await h.runtime.runtime.setWatchOnly(true)
        #expect(try await post(h, "watchOnlyOff", id: id).0 == .accepted)
        #expect(await h.runtime.runtime.settings.watchOnly, "the replay changed nothing")
        #expect(try await h.runtime.store.requests(filter: nil, limit: 50).count == 1)
    }

    @Test func offBeforeBootIs503AndOnIsRemembered() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        let (status, text) = try await post(h, "watchOnlyOff")
        #expect(status == .serviceUnavailable)
        #expect(text == #"{"error":"brain starting"}"#)
        #expect(try await h.runtime.store.requests(filter: nil, limit: 50).isEmpty)

        // settings.json says off; an on asked for before boot holds from the load.
        try JSONEncoder().encode(BrainSettingsFailSafeTests.off).write(to: h.runtime.file("settings.json"))
        let on = UUID()
        #expect(try await post(h, "watchOnlyOn", id: on).0 == .accepted)
        let onRow = try await row(h, on)
        #expect(onRow.outcome == "finished" && onRow.note == "Watch-only is on; it holds as the brain starts")
        await h.runtime.runtime.tick()
        #expect(await h.runtime.runtime.settings.watchOnly)
    }

    @Test func offNeedsCredentialsAndASignIn() async throws {
        let none = try await APIHarness.make(saved: nil)
        defer { none.cleanup() }
        await none.runtime.runtime.tick() // booted, nothing to sign in with
        let (status, text) = try await post(none, "watchOnlyOff")
        #expect(status == .conflict)
        #expect(text == #"{"error":"not-signed-in"}"#)

        let stub = StubChargePoint()
        stub.script(.login, [.http(401, body: #"{"error":"invalid credentials"}"#)])
        let rejected = try await APIHarness.make(stub: stub)
        defer { rejected.cleanup() }
        await rejected.runtime.runtime.tick() // booted, the sign-in is rejected
        #expect(try await post(rejected, "watchOnlyOff").0 == .conflict)
        #expect(await rejected.runtime.runtime.settings.watchOnly)
        #expect(try await rejected.runtime.store.requests(filter: nil, limit: 50).isEmpty)
    }

    /// Watch-only on that cannot be saved still holds now; when settings.json is set aside for it,
    /// the row says the other settings reset on the next restart.
    @Test func onThatCannotBeSavedSaysTheSettingsReset() async throws {
        let h = try await APIHarness.make(keptFiles: BrainSettingsFailSafeTests.faults(write: ["settings.json"]))
        defer { h.cleanup() }
        try JSONEncoder().encode(BrainSettingsFailSafeTests.off).write(to: h.runtime.file("settings.json"))
        await h.runtime.runtime.tick()
        #expect(await h.runtime.runtime.settings.watchOnly == false)
        let id = UUID()
        #expect(try await post(h, "watchOnlyOn", id: id).0 == .accepted)
        #expect(await h.runtime.runtime.settings.watchOnly)
        let onRow = try await row(h, id)
        #expect(onRow.outcome == "finished")
        #expect(onRow.note.contains("the other settings reset to defaults on the next restart"))
    }

    /// The store cannot record the request (disk full, I/O): watch-only on is still put in force
    /// first, in memory and on disk, and the reply is not a 500. The failure is logged.
    @Test func onHoldsWhenTheStoreCannotRecordIt() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        await h.runtime.runtime.tick() // booted and signed in
        #expect(try await post(h, "watchOnlyOff").0 == .accepted)
        #expect(await h.runtime.runtime.settings.watchOnly == false)
        try Connection(h.runtime.dbPath).run(
            "CREATE TRIGGER refuse_requests BEFORE INSERT ON requests BEGIN SELECT RAISE(ABORT, 'refused'); END")

        let id = UUID()
        let (status, text) = try await post(h, "watchOnlyOn", id: id)
        #expect(status == .accepted)
        #expect(text == #"{"requestId":"\#(id.uuidString.lowercased())"}"#)
        #expect(await h.runtime.runtime.settings.watchOnly, "in force in memory")
        let saved = try JSONDecoder().decode(BrainSettings.self, from: Data(contentsOf: h.runtime.file("settings.json")))
        #expect(saved.watchOnly, "in force on disk")
        #expect(h.allLogs.contains { $0.contains("Could not record watchOnlyOn") && $0.contains("watch-only is on") })
        #expect(try await post(h, "join").0 == .conflict, "acting is refused")
    }

    /// The queue routes the watch-only kinds to `setWatchOnly` too.
    @Test func theQueueRoutesWatchOnlyCommands() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        let command = BrainCommand(requestId: UUID(), source: .iphone, kind: .watchOnlyOff)
        #expect(try await h.runtime.runtime.acceptCommand(command))
        #expect(await h.commands.reserve())
        await h.commands.enqueue(command)
        let consumer = Task { await h.commands.run(on: h.runtime.runtime) }
        defer { consumer.cancel() }
        #expect(await eventually { await h.runtime.runtime.settings.watchOnly == false })
        #expect(await eventually {
            (try? await h.runtime.store.requests(filter: "finished", limit: 5))?.first?.id == command.requestId
        })
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
