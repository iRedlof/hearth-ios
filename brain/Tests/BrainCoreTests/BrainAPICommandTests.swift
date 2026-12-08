import Foundation
import Hummingbird
import HummingbirdTesting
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
        let fresh = APIHarness.over(h.runtime)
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
        let release = DispatchSemaphore(value: 0)
        let finished = Flag()
        stub.onRequest { kind in
            guard kind == .login else { return }
            _ = release.wait(timeout: .now() + 5) // holds the stubbed sign-in until the test lets go
            finished.set()
        }
        let h = try await APIHarness.make(saved: nil, stub: stub)
        defer { h.cleanup() }
        let loop = Task { await h.runtime.runtime.run() }
        defer { loop.cancel() }
        #expect(await eventually { h.runtime.clock.sleeperCount == 1 }, "booted with no credentials, asleep")

        let started = Date()
        try await h.test { client in
            try await client.execute(uri: "/v1/credentials", method: .post, headers: authorized(),
                                     body: jsonBody(["email": StubAccount.email, "password": StubAccount.password])) {
                #expect($0.status == .noContent)
            }
        }
        #expect(finished.isSet == false, "the 204 came back while the sign-in was still running")
        #expect(Date().timeIntervalSince(started) < 2)
        // `wakeEarly` drove the sign-in without the clock moving.
        #expect(await eventually { h.runtime.stub.count(.login) == 1 })
        release.signal()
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

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
