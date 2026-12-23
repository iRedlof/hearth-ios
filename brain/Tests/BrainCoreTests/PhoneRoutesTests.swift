import Foundation
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// The phone routes (spec §6, rulings M1 and M7): `/v1/phone/{…}` act on the one account the
/// caller's `X-Hearth-Install` is bound to, and on no other (Review Focus 1).
@Suite struct PhoneRoutesTests {
    static let accountA = AccountId(rawValue: "acc_AAAA0001")!
    static let accountB = AccountId(rawValue: "acc_BBBB0002")!
    static let installA = UUID(uuidString: "aaaaaaaa-0000-4000-8000-00000000000a")!
    static let installB = UUID(uuidString: "bbbbbbbb-0000-4000-8000-00000000000b")!

    /// Two accounts, each linked to its own install and booted (signed in, read once).
    static func twoLinked() async throws -> HostHarness {
        let h = try await HostHarness.make(ids: [accountA, accountB])
        #expect(try await h.linked(installA, nickname: "Main") == accountA)
        #expect(try await h.linked(installB, nickname: "Friend") == accountB)
        for account in [accountA, accountB] { await h.accounts[account]!.runtime.tick() }
        return h
    }

    /// Everything of one account a route could touch: its ChargePoint calls, its request log,
    /// its credentials and every file in its directory.
    struct Footprint: Equatable {
        let calls: Int
        let requests: [String]
        let email: String?
        let files: [String: Data]

        static func of(_ h: RuntimeHarness) async throws -> Footprint {
            // The event journal's lines logged so far are on disk first.
            await h.runtime.journal.flush()
            let names = try FileManager.default.contentsOfDirectory(atPath: h.dir.path).sorted()
            var files: [String: Data] = [:]
            // The SQLite files change on any read (WAL); the request log is compared instead. The
            // event journal's directory is read file by file (the other account's must not move).
            for name in names where !name.hasPrefix("brain.sqlite") {
                let url = h.dir.appendingPathComponent(name)
                guard name == JournalPolicy.directoryName else {
                    files[name] = try Data(contentsOf: url)
                    continue
                }
                for day in try FileManager.default.contentsOfDirectory(atPath: url.path) {
                    files["\(name)/\(day)"] = try Data(contentsOf: url.appendingPathComponent(day))
                }
            }
            let rows = try await h.store.requests(filter: nil, limit: 100)
            return Footprint(calls: h.stub.requests.count, requests: rows.map { "\($0.command) \($0.outcome)" },
                             email: try await h.credentials.load()?.email, files: files)
        }
    }

    /// Every per-account route under `prefix` (`/v1/phone`, or `/v1/accounts/{id}` for the
    /// admin), called with `headers`, with bodies that change something.
    static func everyRoute(_ client: any TestClientProtocol, _ install: UUID) async throws -> [Int] {
        try await everyRoute(client, prefix: "/v1/phone", headers: phone(install))
    }

    /// `seed`: the caller's phone's own push tokens (two phones never share one, QA-48).
    static func everyRoute(_ client: any TestClientProtocol, prefix: String, headers: HTTPFields,
                           seed: Character = "1") async throws -> [Int] {
        var codes: [Int] = []
        func call(_ uri: String, _ method: HTTPRequest.Method, _ body: [String: Any]? = nil) async throws {
            codes.append(try await client.execute(uri: uri, method: method, headers: headers,
                                                  body: body.map(jsonBody)) { Int($0.status.code) })
        }
        try await call("\(prefix)/snapshot", .get)
        try await call("\(prefix)/requests", .get)
        try await call("\(prefix)/command", .post, ["command": "signIn", "source": "iphone",
                                                   "requestId": UUID().uuidString.lowercased()])
        try await call("\(prefix)/settings", .put, ["acceptMode": "lastTwoMinutes"])
        try await call("\(prefix)/locations?lat=37.39&lon=-122.03", .get)
        // A phone registers itself (its own install id); the admin's route takes any phone.
        let device = headers[values: .init("X-Hearth-Install")!].first ?? PushFixtures.deviceA
        try await call("\(prefix)/push/register", .post, BrainPushAPITests.registration([
            "deviceId": device, "alertToken": PushFixtures.token(seed),
            "pushToStartToken": PushFixtures.token(seed, length: 160),
            "activityTokens": [PushFixtures.token(seed, length: 128)]]))
        try await call("\(prefix)/credentials", .post, ["email": "other@example.invalid", "password": "fake-pass-2"])
        try await call("\(prefix)/credentials", .delete)
        return codes
    }

    @Test func phoneRoutesNeverCrossAccounts() async throws {
        try await Self.neverCrosses { _, install in ("/v1/phone", phone(install)) }
    }

    @Test func adminAccountRoutesNeverCrossAccounts() async throws {
        try await Self.neverCrosses { id, _ in ("/v1/accounts/\(id.rawValue)", authorized()) }
    }

    /// Every route of one account (`route` gives its prefix and headers), for A then for B: the
    /// other account's calls, request log, credentials and files are untouched.
    static func neverCrosses(_ route: @escaping @Sendable (AccountId, UUID) -> (String, HTTPFields)) async throws {
        let h = try await Self.twoLinked()
        defer { h.cleanup() }
        let a = try #require(h.accounts[Self.accountA])
        let b = try #require(h.accounts[Self.accountB])

        for (actor, other, install, seed) in [(a, b, Self.installA, Character("1")), (b, a, Self.installB, "2")] {
            let untouched = try await Footprint.of(other)
            let before = try await Footprint.of(actor)
            let (prefix, headers) = route(actor.runtime.id, install)
            let codes = try await h.test { try await Self.everyRoute($0, prefix: prefix, headers: headers, seed: seed) }
            #expect(codes == [200, 200, 202, 200, 502, 204, 204, 204], "every route answered on its own account")
            // The queued signIn runs on the caller's own queue only.
            let queue = try #require(h.accounts.queue(actor.runtime.id))
            let consumer = Task { await queue.run(on: actor.runtime) }
            #expect(await eventually { (try? await actor.store.requests(filter: "all", limit: 50))?
                .contains { $0.command == "signIn" && ["finished", "failed"].contains($0.outcome) } == true })
            consumer.cancel()
            await consumer.value

            let now = try await Footprint.of(other)
            #expect(now.calls == untouched.calls, "the other account made no call")
            #expect(now.requests == untouched.requests, "nothing in the other account's request log")
            #expect(now.email == untouched.email, "the other account's credentials are untouched")
            #expect(now.files.keys.sorted() == untouched.files.keys.sorted())
            for (name, data) in untouched.files { #expect(now.files[name] == data, "\(name) is unchanged") }
            let after = try await Footprint.of(actor)
            #expect(after.calls > before.calls, "the caller's own ChargePoint was called")
            let commands = Set(after.requests.map { $0.split(separator: " ")[0] })
            #expect(commands.isSuperset(of: ["signIn", "saveSettings", "saveCredentials", "forgetCredentials"]))
            #expect(after.email == nil, "the caller's own credentials were saved, then forgotten")
            #expect(after.files["push-tokens.json"] != nil, "the caller's own phone was registered")
            #expect(h.gate.sightings.filter { $0.account == other.runtime.id }.count == untouched.calls,
                    "the gate saw no new call of the other account")
        }
    }

    @Test func unknownInstallIsNotBound() async throws {
        let h = try await Self.twoLinked()
        defer { h.cleanup() }
        let stranger = UUID()
        try await h.test { client in
            for uri in ["/v1/phone/snapshot", "/v1/phone/requests"] {
                try await client.execute(uri: uri, method: .get, headers: phone(stranger)) { response in
                    #expect(response.status == .conflict)
                    #expect(response.text == #"{"error":"not-bound"}"#)
                }
            }
            try await client.execute(uri: "/v1/phone/command", method: .post, headers: phone(stranger),
                                     body: signInBody(UUID().uuidString, source: "iphone")) {
                #expect($0.status == .conflict)
            }
            // A missing or bad header is 400.
            try await client.execute(uri: "/v1/phone/snapshot", method: .get, headers: authorized()) {
                #expect($0.status == .badRequest)
            }
            var bad = authorized()
            bad[.init("X-Hearth-Install")!] = "not-a-uuid"
            try await client.execute(uri: "/v1/phone/snapshot", method: .get, headers: bad) {
                #expect($0.status == .badRequest)
            }
        }
        for h in h.accounts.all { #expect(try await h.store.requests(filter: nil, limit: 10).isEmpty) }
    }

    @Test func selfLinkCreatesAndBinds() async throws {
        let h = try await HostHarness.make(ids: [Self.accountA, Self.accountB])
        defer { h.cleanup() }
        try await h.test { client in
            try await client.execute(uri: "/v1/phone/link", method: .get, headers: phone(Self.installA)) { response in
                #expect(response.status == .ok)
                let link = try dashboardDecoder().decode(PhoneLink.self, from: Data(response.text.utf8))
                #expect(link == .unbound(accounts: [], canCreate: true))
            }
            let body = ["create": ["nickname": "Main"], "deviceModel": "iPhone17,1", "appVersion": "1.4.0"]
            try await client.execute(uri: "/v1/phone/link", method: .post,
                                     headers: phone(Self.installA, user: "0123456789abcdef0123456789abcdef"),
                                     body: jsonBody(body)) { response in
                #expect(response.status == .ok)
                let link = try dashboardDecoder().decode(PhoneLink.self, from: Data(response.text.utf8))
                #expect(link == .bound(PhoneLinkAccount(id: Self.accountA, nickname: "Main")))
            }
            // The phone's own routes now reach the new account.
            try await client.execute(uri: "/v1/phone/snapshot", method: .get, headers: phone(Self.installA)) {
                #expect($0.status == .ok)
            }
        }
        let record = try #require(try await h.registry.load().first)
        #expect(record.id == Self.accountA && record.bindings.map(\.installId) == [Self.installA])
        #expect(record.bindings.first?.haUserId == "0123456789abcdef0123456789abcdef")
        #expect(h.accounts[Self.accountA] != nil, "its runtime was built")
        // A second phone sees the first account as taken: only creating remains.
        try await h.test { client in
            try await client.execute(uri: "/v1/phone/link", method: .get, headers: phone(Self.installB)) { response in
                let link = try dashboardDecoder().decode(PhoneLink.self, from: Data(response.text.utf8))
                #expect(link == .unbound(accounts: [], canCreate: true))
            }
            try await client.execute(uri: "/v1/phone/link", method: .delete, headers: phone(Self.installA)) {
                #expect($0.status == .noContent)
            }
            try await client.execute(uri: "/v1/phone/link", method: .get, headers: phone(Self.installB)) { response in
                let link = try dashboardDecoder().decode(PhoneLink.self, from: Data(response.text.utf8))
                #expect(link == .unbound(accounts: [PhoneLinkAccount(id: Self.accountA, nickname: "Main")],
                                         canCreate: true))
            }
        }
    }

    @Test func relinkBoundAccountRefused() async throws {
        let h = try await Self.twoLinked()
        defer { h.cleanup() }
        let stranger = UUID()
        try await h.test { client in
            let pick = ["accountId": Self.accountA.rawValue, "deviceModel": "iPhone16,2", "appVersion": "1.4.0"]
            try await client.execute(uri: "/v1/phone/link", method: .post, headers: phone(stranger),
                                     body: jsonBody(pick)) { response in
                #expect(response.status == .conflict)
                #expect(response.text == #"{"error":"account-bound"}"#)
            }
            // An install bound to A cannot move itself to B either: an admin unlinks first.
            let other = ["accountId": Self.accountB.rawValue, "deviceModel": "iPhone16,2", "appVersion": "1.4.0"]
            try await client.execute(uri: "/v1/phone/link", method: .post, headers: phone(Self.installA),
                                     body: jsonBody(other)) {
                #expect($0.status == .conflict)
            }
            // The admin unlink, then the pick goes.
            try await client.execute(uri: "/v1/accounts/\(Self.accountA.rawValue)/bindings/\(Self.installA)",
                                     method: .delete, headers: authorized()) { #expect($0.status == .noContent) }
            try await client.execute(uri: "/v1/phone/link", method: .post, headers: phone(stranger),
                                     body: jsonBody(pick)) { #expect($0.status == .ok) }
        }
        #expect(await h.registry.account(forInstall: stranger) == Self.accountA)
        #expect(await h.registry.account(forInstall: Self.installB) == Self.accountB, "B's binding is untouched")
    }

    @Test func watchOnlyOffNeedsConfirmOnPhoneRoute() async throws {
        let h = try await Self.twoLinked()
        defer { h.cleanup() }
        let a = try #require(h.accounts[Self.accountA])
        try await h.test { client in
            let base: [String: Any] = ["command": "watchOnlyOff", "source": "iphone"]
            for extra in [[:], ["confirmed": false], ["confirmed": "true"], ["confirmed": 1]] as [[String: Any]] {
                let body = base.merging(extra) { $1 }.merging(["requestId": UUID().uuidString.lowercased()]) { $1 }
                try await client.execute(uri: "/v1/phone/command", method: .post, headers: phone(Self.installA),
                                         body: jsonBody(body)) { response in
                    #expect(response.status == .badRequest, "\(extra)")
                    #expect(response.text.contains("confirmed"))
                }
            }
            #expect(await a.runtime.settings.watchOnly, "watch-only is still on")
            let confirmed = base.merging(["confirmed": true, "requestId": UUID().uuidString.lowercased()]) { $1 }
            try await client.execute(uri: "/v1/phone/command", method: .post, headers: phone(Self.installA),
                                     body: jsonBody(confirmed)) { #expect($0.status == .accepted) }
            // The admin's route is unchanged: no confirmation (the dashboard has its own dialog).
            let admin: [String: Any] = ["command": "watchOnlyOff", "source": "dashboard",
                                        "requestId": UUID().uuidString.lowercased()]
            try await client.execute(uri: "/v1/accounts/\(Self.accountB.rawValue)/command", method: .post,
                                     headers: authorized(), body: jsonBody(admin)) { #expect($0.status == .accepted) }
        }
        #expect(await !a.runtime.settings.watchOnly)
        #expect(await !h.accounts[Self.accountB]!.runtime.settings.watchOnly)
    }

    @Test func phoneLinkBodiesNameTheirRule() async throws {
        let h = try await HostHarness.make(ids: [Self.accountA])
        defer { h.cleanup() }
        try await h.test { client in
            let cases: [([String: Any], String)] = [
                (["accountId": "nope", "deviceModel": "iPhone17,1", "appVersion": "1.4.0"],
                 PhoneLinkRequest.accountIdRule),
                (["accountId": Self.accountA.rawValue, "create": ["nickname": "Main"], "deviceModel": "iPhone17,1",
                  "appVersion": "1.4.0"], PhoneLinkRequest.choiceRule),
            ]
            for (body, rule) in cases {
                try await client.execute(uri: "/v1/phone/link", method: .post, headers: phone(Self.installA),
                                         body: jsonBody(body)) { response in
                    #expect(response.status == .badRequest)
                    let value = try response.jsonObject()["error"] as? String
                    #expect(value == rule)
                }
            }
        }
        #expect(try await h.registry.load().isEmpty, "nothing was created or bound")
    }

    @Test func otherPhoneCommandsKeepTodaysParsing() async throws {
        let h = try await Self.twoLinked()
        defer { h.cleanup() }
        try await h.test { client in
            // A snooze without minutes: today's rule, never a watchOnlyOff one.
            let body: [String: Any] = ["command": "snooze", "source": "iphone", "requestId": UUID().uuidString,
                                       "target": ["phase": "ACCEPT_PENDING"]]
            try await client.execute(uri: "/v1/phone/command", method: .post, headers: phone(Self.installA),
                                     body: jsonBody(body)) { response in
                #expect(!response.text.contains("confirmed"))
                #expect(response.status == .conflict || response.status == .badRequest)
            }
            // A confirmed watchOnlyOff that names another phone's install is refused.
            let other: [String: Any] = ["command": "watchOnlyOff", "source": "iphone", "confirmed": true,
                                        "requestId": UUID().uuidString.lowercased(),
                                        "deviceId": Self.installB.uuidString.lowercased()]
            try await client.execute(uri: "/v1/phone/command", method: .post, headers: phone(Self.installA),
                                     body: jsonBody(other)) { #expect($0.status == .badRequest) }
        }
        #expect(await h.accounts[Self.accountA]!.runtime.settings.watchOnly)
    }

    @Test func installIdRedacted() async throws {
        let h = try await Self.twoLinked()
        defer { h.cleanup() }
        let forms = [Self.installA.uuidString.lowercased(), Self.installA.uuidString]
        #expect(Set(await h.secrets.all()).isSuperset(of: forms), "the install id is a secret once linked")
        #expect(await h.secrets.all().contains("0123456789abcdef0123456789abcdef"), "and the HA user id")
        // The phone's own command names its install id as its deviceId (pushes go to it).
        try await h.test { client in
            let body: [String: Any] = ["command": "watchOnlyOn", "source": "iphone",
                                       "requestId": UUID().uuidString.lowercased(),
                                       "deviceId": Self.installA.uuidString.lowercased()]
            try await client.execute(uri: "/v1/phone/command", method: .post, headers: phone(Self.installA),
                                     body: jsonBody(body)) { #expect($0.status == .accepted) }
            try await client.execute(uri: "/v1/accounts", method: .get, headers: authorized()) { response in
                for form in forms { #expect(!response.text.contains(form)) }
            }
        }
        let a = try #require(h.accounts[Self.accountA])
        let stored = try scalarStrings("SELECT payload FROM events", path: a.dbPath).joined()
        for form in forms {
            #expect(!h.allLogs.joined().contains(form), "no log line names the install id")
            #expect(!stored.contains(form), "no event names it")
        }
        // A log line built with it is masked.
        await h.host.log.info("probe \(Self.installA.uuidString.lowercased())")
        #expect(h.logs.lines.last?.contains(Self.installA.uuidString.lowercased()) == false)
    }
}
