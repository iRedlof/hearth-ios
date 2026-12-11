import Foundation
import HearthCore
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// The snapshot fields the Brain page redesign reads: the spot's state and offer, the last good
/// reading, why each session ended, the account's masked hint, the history length, and paging
/// back through the request log. All read-only, none a secret.
@Suite struct BrainUXFieldsTests {
    typealias S = PhoneStub

    static func object(_ h: RuntimeHarness) async throws -> [String: Any] { try await S.snapshotObject(h) }

    // MARK: - spot.state and spot.offer

    /// Watch-only on, no run: the offer the map read shows is in the spot, with its end time.
    @Test func theSpotCarriesItsStateAndOfferWithNoRun() async throws {
        let phase = try S.phase("accept-pending")
        let h = try await RuntimeHarness.make(stub: S.stub(phase))
        defer { h.cleanup() }
        await h.runtime.tick()
        #expect(await h.runtime.settings.watchOnly)
        #expect(await h.runtime.runRecord == nil)
        let spot = try #require(try await Self.object(h)["spot"] as? [String: Any])
        #expect(Set(spot.keys) == DashboardSnapshot.spotKeys)
        #expect(spot["state"] as? String == "ACCEPT_PENDING")
        let offer = try #require(spot["offer"] as? [String: Any])
        #expect(Set(offer.keys) == ["charger", "offeredAt", "until"])
        let phone = try #require(await h.runtime.snapshot().phone)
        guard case .inLine(_, _, _, let shown?, _) = phone.state.waitlist else { throw PhoneTestError.noRead }
        #expect(offer["charger"] as? String == shown.charger, "the name the phone shows")
        #expect(offer["charger"] as? String == "MG1 P2")
        let iso = ISO8601DateFormatter()
        #expect((offer["offeredAt"] as? String).flatMap(iso.date(from:)) == Date(timeIntervalSince1970: TimeInterval(S.start)))
        #expect((offer["until"] as? String).flatMap(iso.date(from:)) == Date(timeIntervalSince1970: TimeInterval(S.start + 1200)))
    }

    @Test func aPlaceInLineHasNoOffer() async throws {
        let h = try await RuntimeHarness.make(stub: S.stub(try S.phase("waiting-3")))
        defer { h.cleanup() }
        await h.runtime.tick()
        let spot = try #require(try await Self.object(h)["spot"] as? [String: Any])
        #expect(spot["state"] as? String == "WAITING")
        #expect(spot["offer"] is NSNull)
    }

    // MARK: - lastReadAt

    @Test func lastReadAtIsTheLastGoodReading() async throws {
        let stub = S.stub(try S.phase("waiting-3"))
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }
        #expect(try await Self.object(h)["lastReadAt"] is NSNull)
        await h.runtime.tick()
        let first = h.clock.now()
        #expect(await h.runtime.snapshot().lastReadAt == first)
        stub.setDefault(.userStatus, .http(500, body: "{}"))
        stub.setDefault(.inlineStatus, .http(500, body: "{}"))
        h.clock.advance(ReadPolicy.mapEvery)
        await h.runtime.tick()
        #expect(await h.runtime.snapshot().lastReadAt == first, "a failed read is no reading")
        h.clock.advance(ReadPolicy.accountEvery)
        await h.runtime.tick() // the account host's profile answers
        #expect(await h.runtime.snapshot().lastReadAt == h.clock.now())
        #expect((try await Self.object(h)["lastReadAt"] as? String)?.wholeMatch(of: isoWithOffset) != nil)
    }

    // MARK: - signIn.sessions[].endReason

    static func sessions(_ h: RuntimeHarness) async throws -> [[String: Any]] {
        let signIn = try #require(try await Self.object(h)["signIn"] as? [String: Any])
        return try #require(signIn["sessions"] as? [[String: Any]])
    }

    @Test func aSessionChargePointEndedSaysSoInPlainWords() async throws {
        let stub = StubChargePoint()
        stub.script(.userStatus, [.http(200, body: StubBodies.idle), .http(401, body: "{}")])
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }
        await h.runtime.tick()
        h.clock.advance(ReadPolicy.mapEvery)
        await h.runtime.tick() // 401: signed out, signed in again
        let sessions = try await Self.sessions(h)
        #expect(sessions.count == 2)
        #expect(Set(sessions[0].keys) == ["start", "end", "endReason"])
        #expect(sessions[0]["endReason"] as? String == SessionEndReason.signedOut.text)
        #expect(sessions[0]["endReason"] as? String == "Signed out by ChargePoint")
        #expect(sessions[1]["endReason"] is NSNull, "the session still alive")
    }

    @Test func credentialsChangedForgottenAndRestartEndTheirSessions() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()
        try await h.runtime.saveCredentials(BrainAccountResetTests.other)
        await h.runtime.tick()
        try await h.runtime.forgetCredentials()
        var reasons = try await Self.sessions(h).map { $0["endReason"] as? String }
        #expect(reasons == [SessionEndReason.credentialsChanged.text, SessionEndReason.forgotten.text])

        // A restart that finds no session to keep ends the one the store still has open.
        try await h.runtime.saveCredentials(StubAccount.credentials)
        await h.runtime.tick()
        try FileManager.default.removeItem(at: h.file("session.json"))
        let restarted = try await h.restarted()
        await restarted.runtime.tick()
        reasons = try await Self.sessions(restarted).map { $0["endReason"] as? String }
        #expect(reasons.dropLast().last == SessionEndReason.restarted.text)
        for reason in SessionEndReason.allCases {
            let hasDigit = reason.text.unicodeScalars.contains { CharacterSet.decimalDigits.contains($0) }
            #expect(!hasDigit, "\(reason)")
        }
    }

    @Test func aSignInWhileSignedInEndsTheLastSession() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()
        let command = BrainCommand(requestId: UUID(), source: .dashboard, kind: .signIn)
        #expect(try await h.runtime.acceptCommand(command))
        await h.runtime.runSignIn(requestId: command.requestId)
        let sessions = try await Self.sessions(h)
        #expect(sessions.first?["endReason"] as? String == SessionEndReason.signedInAgain.text)
    }

    // MARK: - account.hint

    @Test func theAccountHintIsMasked() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()
        let json = try await S.snapshotJSON(h)
        let account = try #require(try await Self.object(h)["account"] as? [String: Any])
        #expect(Set(account.keys) == ["hint", "paused", "idle"])
        #expect(account["paused"] as? Bool == false && account["idle"] as? Bool == false)
        #expect(account["hint"] as? String == "p•••@e•••.invalid")
        #expect(!json.contains(StubAccount.email), "never the full address")
        #expect(!json.contains("example.invalid"), "nor its domain")
    }

    @Test(arguments: [("rohit@gmail.com", "r•••@g•••.com"), ("a@b.co.uk", "a•••@b•••.uk"),
                      ("x@localhost", "x•••@l•••"), ("@example.com", "•••@e•••.com"), ("nobody", "•••")])
    func emailsAreMaskedToOneLetterEach(_ pair: (String, String)) {
        #expect(AccountHint.mask(pair.0) == pair.1)
    }

    @Test func noCredentialsIsNoHint() async throws {
        let h = try await RuntimeHarness.make(saved: nil)
        defer { h.cleanup() }
        await h.runtime.tick()
        let account = try #require(try await Self.object(h)["account"] as? [String: Any])
        #expect(account["hint"] is NSNull)
    }

    // MARK: - settings.historyDays

    @Test func settingsCarryTheHistoryLength() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()
        let settings = try #require(try await Self.object(h)["settings"] as? [String: Any])
        #expect(settings["historyDays"] as? Int == 90)
    }

    // MARK: - clients

    @Test func eachClientsLastSnapshotReadIsShown() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        func clients(_ query: String) async throws -> [String: Any] {
            let text = try await h.test { client in
                try await client.execute(uri: "/v1/snapshot\(query)", method: .get, headers: authorized()) { response in
                    #expect(response.status == .ok, "\(query)")
                    return response.text
                }
            }
            let object = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            return try #require(object["clients"] as? [String: Any])
        }
        var seen = try await clients("")
        #expect(Set(seen.keys) == ["iphone", "dashboard"])
        #expect((seen["iphone"] as? [String: Any])?["lastReadAt"] is NSNull)
        h.runtime.clock.advance(60)
        seen = try await clients("?client=iphone")
        let iphone = try #require(seen["iphone"] as? [String: Any])
        #expect((iphone["lastReadAt"] as? String)?.wholeMatch(of: isoWithOffset) != nil)
        #expect((seen["dashboard"] as? [String: Any])?["lastReadAt"] is NSNull)
        #expect(await h.runtime.runtime.clientReads[.iphone] == h.runtime.clock.now())
        h.runtime.clock.advance(60)
        _ = try await clients("?client=dashboard")
        #expect(await h.runtime.runtime.clientReads[.dashboard] == h.runtime.clock.now())
        #expect(await h.runtime.runtime.clientReads[.iphone] == h.runtime.clock.now() - 60)
        try await h.test { client in
            try await client.execute(uri: "/v1/snapshot?client=toaster", method: .get, headers: authorized()) {
                #expect($0.status == .badRequest)
            }
        }
    }

    // MARK: - GET /v1/requests?before=

    @Test func requestsPageBackFromAnId() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        let ids = (0..<5).map { _ in UUID() }
        for (n, id) in ids.enumerated() {
            try await appendRequest(h.runtime.store, id: id, at: t0 + TimeInterval(n * 60), outcome: "finished")
        }
        func page(_ query: String) async throws -> [String] {
            try await h.test { client in
                try await client.execute(uri: "/v1/requests?\(query)", method: .get, headers: authorized()) { response in
                    #expect(response.status == .ok, "\(query)")
                    let rows = try #require(try response.jsonObject()["requests"] as? [[String: Any]])
                    return rows.compactMap { $0["id"] as? String }
                }
            }
        }
        let wire = ids.map { $0.uuidString.lowercased() }
        #expect(try await page("limit=2") == [wire[4], wire[3]])
        #expect(try await page("limit=2&before=\(wire[3])") == [wire[2], wire[1]])
        #expect(try await page("before=\(wire[1])") == [wire[0]])
        #expect(try await page("before=\(wire[0])") == [])
        for bad in ["before=nope", "before=\(UUID().uuidString)"] {
            try await h.test { client in
                try await client.execute(uri: "/v1/requests?\(bad)", method: .get, headers: authorized()) { response in
                    #expect(response.status == .badRequest, "\(bad)")
                }
            }
        }
    }
}
