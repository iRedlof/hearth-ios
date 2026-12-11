import Foundation
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// The admin and per-account routes (spec §6): `/v1/brain`, `/v1/ip-hold`, `/v1/accounts…`, and
/// today's routes on the account bound first.
@Suite struct AccountRoutesTests {
    static let accountA = PhoneRoutesTests.accountA
    static let accountB = PhoneRoutesTests.accountB
    static let installA = PhoneRoutesTests.installA
    static let installB = PhoneRoutesTests.installB

    @Test func legacyRoutesUseFirstBound() async throws {
        let h = try await HostHarness.make(ids: [Self.accountA, Self.accountB])
        defer { h.cleanup() }
        try await h.test { client in
            // No account bound yet: 409 not-bound.
            try await client.execute(uri: "/v1/snapshot", method: .get, headers: authorized()) { response in
                #expect(response.status == .conflict)
                #expect(response.text == #"{"error":"not-bound"}"#)
            }
        }
        // B is created first, but A is bound first: the legacy routes act on A.
        _ = try await h.host.create(nickname: "Unbound")
        let first = try await h.linked(Self.installB, nickname: "Bound first")
        h.clock.advance(60)
        _ = try await h.linked(Self.installA, nickname: "Bound second")
        let a = try #require(h.accounts[first])
        try await h.test { client in
            try await client.execute(uri: "/v1/command", method: .post, headers: authorized(),
                                     body: signInBody(UUID().uuidString)) { #expect($0.status == .accepted) }
        }
        #expect(try await a.store.requests(filter: nil, limit: 5).map(\.command) == ["signIn"])
        // The legacy routes write the first-bound account's own files, never the data root's
        // (the migration deletes those on every boot).
        try await h.test { client in
            try await client.execute(uri: "/v1/push/register", method: .post, headers: authorized(),
                                     body: jsonBody(BrainPushAPITests.registration())) { #expect($0.status == .noContent) }
            try await client.execute(uri: "/v1/credentials", method: .post, headers: authorized(),
                                     body: jsonBody(["email": "legacy@example.invalid", "password": "fake-pass-3"])) {
                #expect($0.status == .noContent)
            }
            try await client.execute(uri: "/v1/settings", method: .put, headers: authorized(),
                                     body: jsonBody(["acceptMode": "rightAway"])) { _ in }
        }
        await a.runtime.tick()
        for name in ["credentials.json", "session.json", "push-tokens.json", "signin.json", "settings.json"] {
            #expect(!FileManager.default.fileExists(atPath: h.root.appendingPathComponent(name).path), "\(name)")
        }
        #expect(FileManager.default.fileExists(atPath: a.dir.appendingPathComponent("push-tokens.json").path))
        #expect(try await a.credentials.load()?.email == "legacy@example.invalid")
        for other in h.accounts.all where other.runtime.id != first {
            #expect(try await other.store.requests(filter: nil, limit: 5).isEmpty)
        }
    }

    @Test func pausedRefusesActs() async throws {
        let h = try await HostHarness.make(ids: [Self.accountA, Self.accountB])
        defer { h.cleanup() }
        let id = try await h.linked(Self.installA, nickname: "Main")
        let a = try #require(h.accounts[id])
        await a.runtime.tick()
        let calls = a.stub.requests.count
        try await h.test { client in
            try await client.execute(uri: "/v1/accounts/\(id.rawValue)", method: .patch, headers: authorized(),
                                     body: jsonBody(["paused": true])) { response in
                #expect(response.status == .ok)
                let value = try response.jsonObject()["state"] as? String
                #expect(value == "paused")
            }
            for command in ["signIn", "join", "leave", "checkPlugs", "autoOn"] {
                let body: [String: Any] = ["command": command, "source": "dashboard",
                                           "requestId": UUID().uuidString.lowercased()]
                try await client.execute(uri: "/v1/accounts/\(id.rawValue)/command", method: .post,
                                         headers: authorized(), body: jsonBody(body)) { response in
                    #expect(Int(response.status.code) == 423, "\(command)")
                    #expect(response.text == #"{"error":"paused"}"#)
                }
            }
            try await client.execute(uri: "/v1/phone/locations?lat=37.39&lon=-122.03", method: .get,
                                     headers: phone(Self.installA)) { #expect(Int($0.status.code) == 423) }
            // Snapshot and requests still answer; watch-only on is still taken.
            try await client.execute(uri: "/v1/phone/snapshot", method: .get, headers: phone(Self.installA)) {
                #expect($0.status == .ok)
            }
            try await client.execute(uri: "/v1/accounts/\(id.rawValue)/requests", method: .get, headers: authorized()) {
                #expect($0.status == .ok)
            }
            let on: [String: Any] = ["command": "watchOnlyOn", "source": "dashboard",
                                     "requestId": UUID().uuidString.lowercased()]
            try await client.execute(uri: "/v1/accounts/\(id.rawValue)/command", method: .post, headers: authorized(),
                                     body: jsonBody(on)) { #expect($0.status == .accepted) }
        }
        // The loop makes no ChargePoint call while paused, however long.
        a.clock.advance(3600)
        for _ in 0..<5 {
            await a.runtime.tick()
            a.clock.advance(600)
        }
        #expect(a.stub.requests.count == calls, "no ChargePoint call while paused")
        try await h.test { client in
            try await client.execute(uri: "/v1/accounts/\(id.rawValue)", method: .patch, headers: authorized(),
                                     body: jsonBody(["paused": false])) { #expect($0.status == .ok) }
        }
        await a.runtime.tick()
        #expect(a.stub.requests.count > calls, "resumed: it reads again")
    }

    @Test func adminRepliesHoldNoSecrets() async throws {
        let h = try await HostHarness.make(ids: [Self.accountA, Self.accountB])
        defer { h.cleanup() }
        let haUser = "0123456789abcdef0123456789abcdef"
        _ = try await h.linked(Self.installA, nickname: "Main")
        _ = try await h.linked(Self.installB, nickname: "Friend")
        for account in h.accounts.all { await account.runtime.tick() }
        let replies: [String] = try await h.test { client in
            var replies: [String] = []
            for uri in ["/v1/brain", "/v1/accounts"] {
                replies.append(try await client.execute(uri: uri, method: .get, headers: authorized()) { response in
                    #expect(response.status == .ok)
                    return response.text
                })
            }
            replies.append(try await client.execute(uri: "/v1/accounts", method: .post, headers: authorized(),
                                                    body: jsonBody(["nickname": "Third"])) { response in
                #expect(response.status == .created)
                return response.text
            })
            replies.append(try await client.execute(uri: "/v1/phone/link", method: .get,
                                                    headers: phone(Self.installA)) { $0.text })
            replies.append(try await client.execute(uri: "/v1/accounts/\(Self.accountA.rawValue)", method: .patch,
                                                    headers: authorized(), body: jsonBody(["nickname": "Mine"])) {
                $0.text
            })
            return replies
        }
        let all = replies.joined()
        for secret in [StubAccount.email, StubAccount.password, haUser, Self.installA.uuidString.lowercased(),
                       Self.installB.uuidString.lowercased(), StubChargePoint.session(1), StubChargePoint.coulomb(1),
                       apiSecret] {
            #expect(!all.lowercased().contains(secret.lowercased()), "\(secret.prefix(6))…")
        }
        #expect(!all.contains("@"), "no email at all")
        let list = try dashboardDecoder().decode(AccountList.self, from: Data(replies[1].utf8))
        #expect(list.accounts.map(\.id) == [Self.accountA, Self.accountB])
        #expect(list.accounts.first?.status.health == .signedIn)
        #expect(list.accounts.first?.status.watchOnly == true)
        #expect(list.accounts.first?.counts.today.signIns == 1)
        let info = try dashboardDecoder().decode(BrainInfo.self, from: Data(replies[0].utf8))
        #expect(info.version == "0.3.0" && info.role == .production && info.accounts == 2 && info.maxAccounts == 5)
    }

    @Test func unknownAccountIs404() async throws {
        let h = try await HostHarness.make(ids: [Self.accountA])
        defer { h.cleanup() }
        try await h.test { client in
            for uri in ["/v1/accounts/acc_ZZZZ9999/snapshot", "/v1/accounts/not-an-id/snapshot",
                        "/v1/accounts/acc_ZZZZ9999/requests"] {
                try await client.execute(uri: uri, method: .get, headers: authorized()) { response in
                    #expect(response.status == .notFound)
                    #expect(response.text == #"{"error":"unknown-account"}"#)
                }
            }
            try await client.execute(uri: "/v1/accounts/acc_ZZZZ9999", method: .delete, headers: authorized()) {
                #expect($0.status == .notFound)
            }
        }
    }

    @Test func createPastTheRoleLimitIsAccountsFull() async throws {
        let h = try await HostHarness.make(role: .sandbox, ids: [Self.accountA, Self.accountB])
        defer { h.cleanup() }
        try await h.test { client in
            try await client.execute(uri: "/v1/accounts", method: .post, headers: authorized(),
                                     body: jsonBody(["nickname": "Test"])) { response in
                #expect(response.status == .created)
                let value = try response.jsonObject()["test"] as? Bool
                #expect(value == true, "a sandbox account is a test one")
            }
            try await client.execute(uri: "/v1/accounts", method: .post, headers: authorized(),
                                     body: jsonBody(["nickname": "Second"])) { response in
                #expect(response.status == .conflict)
                #expect(response.text == #"{"error":"accounts-full"}"#)
            }
            for nickname in ["", String(repeating: "n", count: 41)] {
                try await client.execute(uri: "/v1/accounts", method: .post, headers: authorized(),
                                         body: jsonBody(["nickname": nickname])) { #expect($0.status == .badRequest) }
            }
        }
    }

    @Test func ipHoldIsRelayedToTheGate() async throws {
        let h = try await HostHarness.make(role: .sandbox, ids: [Self.accountA])
        defer { h.cleanup() }
        try await h.test { client in
            let body = ["until": "2026-12-08T09:10:00-08:00", "source": "production"]
            try await client.execute(uri: "/v1/ip-hold", method: .put, headers: authorized(), body: jsonBody(body)) {
                #expect($0.status == .noContent)
            }
            try await client.execute(uri: "/v1/ip-hold", method: .put, headers: authorized(),
                                     body: jsonBody(["until": "2026-12-08T09:10:00-08:00", "source": "sandbox"])) {
                #expect($0.status == .badRequest, "its own hold is never relayed back")
            }
            try await client.execute(uri: "/v1/ip-hold", method: .put, headers: authorized(),
                                     body: jsonBody(["until": "soon"])) { #expect($0.status == .badRequest) }
            try await client.execute(uri: "/v1/brain", method: .get, headers: authorized()) { response in
                let info = try dashboardDecoder().decode(BrainInfo.self, from: Data(response.text.utf8))
                #expect(info.ipHold.held && info.ipHold.source == .production)
                #expect(info.role == .sandbox && info.maxAccounts == 1)
            }
        }
        #expect(await h.gate.relayed.map(\.cause) == [IpHold.dataDome])
    }
}
