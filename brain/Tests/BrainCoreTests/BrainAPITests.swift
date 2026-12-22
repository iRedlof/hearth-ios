import Foundation
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// The internal JSON API (Task 6): the bearer, the snapshot's wire shape, watch-only commands,
/// credentials that never echo, and the request log.
@Suite struct BrainAPITests {
    @Test func missingBearerIs401() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        let routes: [(String, HTTPRequest.Method)] = [
            ("/v1/snapshot", .get), ("/v1/requests", .get), ("/v1/command", .post),
            ("/v1/credentials", .post), ("/v1/credentials", .delete),
        ]
        let wrong = String(repeating: "cd", count: 32)
        try await h.test { client in
            for (uri, method) in routes {
                for headers in [HTTPFields(), authorized(wrong), authorized(String(apiSecret.dropLast())),
                                [.authorization: "Basic \(apiSecret)"], [.authorization: apiSecret]] {
                    try await client.execute(uri: uri, method: method, headers: headers,
                                             body: jsonBody(["command": "signIn"])) { response in
                        #expect(response.status == .unauthorized, "\(method) \(uri)")
                        #expect(response.body.readableBytes == 0, "401 carries no detail")
                    }
                }
            }
            // Health is the only open route.
            try await client.execute(uri: "/v1/health", method: .get) { response in
                #expect(response.status == .ok)
                let json = try response.jsonObject()
                #expect(json["ok"] as? Bool == true)
                #expect(json["version"] as? String == BrainVersion.current)
            }
        }
        #expect(!h.allLogs.joined().contains(apiSecret), "the bearer is never logged")
        #expect(try await h.runtime.store.requests(filter: nil, limit: 10).isEmpty)
    }

    @Test func snapshotMatchesDashboardShape() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        h.runtime.stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        await h.runtime.runtime.tick() // boots, signs in, reads the map and the account
        try await appendRequest(h.runtime.store, at: t0, outcome: "finished", note: "Signed in")

        let body = try await h.test { client in
            try await client.execute(uri: "/v1/snapshot", method: .get, headers: authorized()) { response in
                #expect(response.status == .ok)
                #expect(response.headers[.contentType]?.hasPrefix("application/json") == true)
                return response.text
            }
        }
        let snapshot = try dashboardDecoder().decode(DashboardSnapshot.self, from: Data(body.utf8))
        #expect(snapshot.watchOnly == true)
        #expect(snapshot.clockSynced == true)
        #expect(snapshot.health == "signedIn")
        #expect(snapshot.now == t0)
        #expect(snapshot.spot?.building == "MG")
        #expect(snapshot.spot?.chargers == 2)
        #expect(snapshot.spot?.position == 3)
        #expect(snapshot.requests.count == 1)
        #expect(snapshot.totals.today == .init(requests: 1, finished: 1, failed: 0, dropped: 0))

        // Exactly these keys, nested objects included; every date carries the HA zone's offset.
        let json = try #require(try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        #expect(DashboardSnapshot.dashboardKeys.isSubset(of: Set(json.keys)), "no dashboard key missing or renamed")
        #expect(Set(json.keys) == DashboardSnapshot.keys)
        #expect(json["now"] as? String == "2026-12-08T09:00:00-08:00")
        #expect(json["alert"] is NSNull && json["storeProblem"] is NSNull && json["signInHeldUntil"] is NSNull)
        let spot = try #require(json["spot"] as? [String: Any])
        #expect(Set(spot.keys) == DashboardSnapshot.spotKeys)
        let totals = try #require(json["totals"] as? [String: [String: Any]])
        #expect(Set(totals.keys) == ["today", "week"])
        #expect(totals.values.allSatisfy { Set($0.keys) == DashboardSnapshot.totalsKeys })
        let signIn = try #require(json["signIn"] as? [String: Any])
        #expect(Set(signIn.keys) == DashboardSnapshot.signInKeys)
        #expect(Set(try #require(json["calls"] as? [String: Any]).keys) == DashboardSnapshot.callKeys)
        let request = try #require((json["requests"] as? [[String: Any]])?.first)
        #expect(Set(request.keys) == DashboardSnapshot.requestKeys)
        let step = try #require((request["steps"] as? [[String: Any]])?.first)
        #expect(Set(step.keys) == DashboardSnapshot.stepKeys)
        #expect(step["detail"] is NSNull, "a missing optional is an explicit null")
        #expect(json["runDevice"] is NSNull)
        // What this brain supports, so a client enables Auto only when the brain has it.
        #expect(json["capabilities"] as? [String: Bool] == ["auto": true, "stop": true, "widgetPush": true, "joinAuto": true,
                                                                  "clearTokens": true, "leaveTarget": true])
    }

    @Test func snapshotBeforeBootHasExplicitNulls() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        let json = try await h.test { client in
            try await client.execute(uri: "/v1/snapshot", method: .get, headers: authorized()) { response in
                #expect(response.status == .ok)
                return response.text
            }
        }
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(Set(object.keys) == DashboardSnapshot.keys)
        for key in ["health", "spot", "sessionStart", "runDevice", "alert", "nextSignInAt", "signInHeldUntil",
                    "storeProblem", "location"] {
            #expect(object[key] is NSNull, "\(key) is an explicit null before boot")
        }
        #expect(object["clockSynced"] as? Bool == false)
        #expect(object["watchOnly"] as? Bool == true, "before boot the brain is watch-only")
        #expect((object["run"] as? [String: Any])?["active"] as? Bool == false)
        #expect((object["signIn"] as? [String: Any])?["lastSignIn"] is NSNull)
    }

    @Test func weekTotalsCoverTheLastSevenLocalDays() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        let day: TimeInterval = 86_400
        try await appendRequest(h.runtime.store, at: t0, outcome: "finished")
        try await appendRequest(h.runtime.store, at: t0 - 6 * day, outcome: "failed")
        try await appendRequest(h.runtime.store, at: t0 - 7 * day, outcome: "dropped") // eight days ago: out

        let body = try await h.test { client in
            try await client.execute(uri: "/v1/snapshot", method: .get, headers: authorized()) { $0.text }
        }
        let snapshot = try dashboardDecoder().decode(DashboardSnapshot.self, from: Data(body.utf8))
        #expect(snapshot.totals.today == .init(requests: 1, finished: 1, failed: 0, dropped: 0))
        #expect(snapshot.totals.week == .init(requests: 2, finished: 1, failed: 1, dropped: 0))
    }

    /// Before boot the brain is watch-only: every acting command is 409 watch-only and Auto is
    /// 503 brain starting, whatever else the body holds; nothing is recorded or sent.
    @Test func actingCommandsBeforeBootAre409WatchOnly() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        let refusals = ["join": "watch-only", "leave": "watch-only", "accept": "watch-only",
                        "snooze": "watch-only", "still": "watch-only", "done": "watch-only",
                        "rejoin": "watch-only", "autoOn": "brain starting", "autoOff": "brain starting"]
        try await h.test { client in
            for (command, error) in refusals {
                let body = jsonBody(["command": command, "source": "dashboard", "requestId": UUID().uuidString])
                try await client.execute(uri: "/v1/command", method: .post, headers: authorized(),
                                         body: body) { response in
                    #expect(response.status == (error == "brain starting" ? .serviceUnavailable : .conflict),
                            "\(command)")
                    #expect(response.text == #"{"error":"\#(error)"}"#, "\(command)")
                }
            }
            try await client.execute(uri: "/v1/command", method: .post, headers: authorized(),
                                     body: jsonBody(["command": "unsnooze", "source": "dashboard",
                                                     "requestId": UUID().uuidString])) { response in
                #expect(response.status == .badRequest, "an unknown command is 400")
            }
        }
        await h.runtime.runtime.tick()
        #expect(StubChargePoint.actions.allSatisfy { h.runtime.stub.count($0) == 0 })
        #expect(try await h.runtime.store.requests(filter: nil, limit: 50).isEmpty)
    }

    /// The credential words are logged, never posted: /v1/command answers them as unknown (400),
    /// not as watch-only, and records nothing.
    @Test func loggedOnlyWordsAreNotCommands() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        try await h.test { client in
            for command in ["saveCredentials", "forgetCredentials"] {
                let body = jsonBody(["command": command, "source": "dashboard", "requestId": UUID().uuidString])
                try await client.execute(uri: "/v1/command", method: .post, headers: authorized(),
                                         body: body) { response in
                    #expect(response.status == .badRequest, "\(command)")
                    #expect(response.text == #"{"error":"Unknown command"}"#, "\(command)")
                }
            }
        }
        #expect(try await h.runtime.store.requests(filter: nil, limit: 50).isEmpty)
        #expect(try await h.runtime.credentials.load()?.password == StubAccount.password, "nothing saved or forgotten")
    }

    @Test func signInCommandIs202AndRuns() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        await h.runtime.runtime.tick() // boot (one sign-in with the saved credentials)
        let id = UUID()
        try await h.test { client in
            try await client.execute(uri: "/v1/command", method: .post, headers: authorized(),
                                     body: signInBody(id.uuidString, source: "iphone")) { response in
                #expect(response.status == .accepted)
                let echoed = try response.jsonObject()["requestId"] as? String
                #expect(echoed == id.uuidString.lowercased(), "request ids are lowercase on the wire")
            }
        }
        let consumer = Task { await h.commands.run(on: h.runtime.runtime) }
        defer { consumer.cancel() }
        let finished = await eventually { (try? await h.runtime.store.requests(filter: "finished", limit: 5))?.count == 1 }
        #expect(finished)
        let row = try #require(try await h.runtime.store.requests(filter: nil, limit: 5).first)
        #expect(row.id == id && row.source == "iphone" && row.command == "signIn")
        #expect(h.runtime.stub.count(.login) == 2)
    }

    @Test func credentialsNeverEcho() async throws {
        let h = try await APIHarness.make(saved: nil)
        defer { h.cleanup() }
        await h.runtime.runtime.tick() // boots with no credentials
        let email = StubAccount.email
        let password = StubAccount.password
        let bodies = try await h.test { client in
            try await client.execute(uri: "/v1/credentials", method: .post, headers: authorized(),
                                     body: jsonBody(["email": email, "password": password])) { response in
                #expect(response.status == .noContent)
                #expect(response.body.readableBytes == 0)
            }
            await h.runtime.runtime.tick() // the loop signs in with the new credentials
            await h.runtime.runtime.signInNow(requestId: UUID(), source: .dashboard)
            var seen: [String] = []
            for uri in ["/v1/snapshot", "/v1/requests", "/v1/requests?filter=failed"] {
                try await client.execute(uri: uri, method: .get, headers: authorized()) { response in
                    #expect(response.status == .ok)
                    seen.append(response.text)
                }
            }
            return seen
        }
        #expect(h.runtime.stub.count(.login) >= 1, "saving the credentials triggers a sign-in")
        let everything = bodies + h.allLogs
        for secret in [email, password, apiSecret] {
            #expect(!everything.contains { $0.contains(secret) }, "never echoed or logged")
        }
        #expect(bodies.first?.contains(#""health":"signedIn""#) == true)
        let requestsBody = try #require(bodies.count > 1 ? bodies[1] : nil, "the /v1/requests body")
        #expect(requestsBody.contains(#""command":"saveCredentials""#), "the save is a request row on the wire")

        try await h.test { client in
            try await client.execute(uri: "/v1/credentials", method: .delete, headers: authorized()) { response in
                #expect(response.status == .noContent)
            }
        }
        #expect(try await h.runtime.credentials.load() == nil)
        let rows = try await h.runtime.store.requests(filter: nil, limit: 10)
        // Rows at one instant are ordered by id, so look the row up rather than take the first.
        #expect(rows.contains { $0.command == "forgetCredentials" && $0.outcome == "finished" })
    }

    @Test func requestsFilterFailed() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        let failed = UUID()
        try await appendRequest(h.runtime.store, at: t0 - 30, outcome: "finished")
        try await appendRequest(h.runtime.store, id: failed, at: t0 - 20, outcome: "failed", note: "Rejected")
        try await appendRequest(h.runtime.store, at: t0 - 10, outcome: "dropped")

        try await h.test { client in
            try await client.execute(uri: "/v1/requests?filter=failed&limit=10", method: .get,
                                     headers: authorized()) { response in
                #expect(response.status == .ok)
                let rows = try #require(try response.jsonObject()["requests"] as? [[String: Any]])
                #expect(rows.count == 1)
                #expect(rows.first?["id"] as? String == failed.uuidString.lowercased())
                #expect(rows.first?["outcome"] as? String == "failed")
                #expect(Set(rows.first?.keys.map { $0 } ?? []) == DashboardSnapshot.requestKeys)
            }
            try await client.execute(uri: "/v1/requests?filter=all&limit=2", method: .get,
                                     headers: authorized()) { response in
                let rows = try #require(try response.jsonObject()["requests"] as? [[String: Any]])
                #expect(rows.map { $0["outcome"] as? String } == ["dropped", "failed"], "newest first, limited")
            }
            try await client.execute(uri: "/v1/requests?filter=dropped", method: .get,
                                     headers: authorized()) { response in
                let rows = try #require(try response.jsonObject()["requests"] as? [[String: Any]])
                #expect(rows.map { $0["outcome"] as? String } == ["dropped"])
            }
        }
    }

    @Test func inFlightRequestsShowAsRunning() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        try await appendRequest(h.runtime.store, at: t0, outcome: nil)
        try await h.test { client in
            try await client.execute(uri: "/v1/requests", method: .get, headers: authorized()) { response in
                let row = try #require((try response.jsonObject()["requests"] as? [[String: Any]])?.first)
                #expect(row["outcome"] as? String == "running")
                #expect(row["durationMs"] is NSNull)
            }
        }
    }
}

/// Polls `condition` (up to about 5 s of real time) until it holds.
func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<500 {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return await condition()
}
