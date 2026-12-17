import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// The runtime's journal (owner, 2026-12-16: "log every request so we can trace exactly what
/// happened"): a join from the phone, its ChargePoint calls, the sign-in, the run, the readings
/// and the pushes are each one line, enough to rebuild the timeline; and no line ever holds a
/// password, email, session id, cookie or push token.
@Suite struct BrainJournalTests {
    static let phone = PushFixtures.device(activities: [PushFixtures.activity], widget: PushFixtures.widget)

    /// Signed in (one password sign-in), pushes set up, joined from the phone, then in line, an
    /// offer and charging, read by the loop. `drain`: the push queue is sent after each reading
    /// (else each newer update replaces the one still queued).
    static func journey(drain: Bool = true) async throws -> (RuntimeHarness, UUID) {
        let h = try await RuntimeHarness.auto(run: false)
        try await h.setUpPushes([phone])
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        let join = try await h.phoneCommand(.join, via: .widget)
        #expect(join.outcome == "finished")
        await h.runFor(31)
        if drain { _ = await h.pushesSent() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        if drain { _ = await h.pushesSent() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.charging))
        await h.runFor(31)
        _ = await h.pushesSent()
        await h.runtime.journal.flush()
        return (h, join.id)
    }

    static func lines(_ h: RuntimeHarness) async -> [JournalEntry] {
        await h.runtime.journal.entries(since: t0 - 86_400, limit: 2000).entries
    }

    @Test func aJoinFromThePhoneIsTracedEndToEnd() async throws {
        let (h, joinId) = try await Self.journey()
        defer { h.cleanup() }
        let lines = await Self.lines(h)
        let id = joinId.uuidString.lowercased()

        let received = try #require(lines.first { $0.kind == .request && $0.request == id })
        #expect(received.command == "join" && received.source == "iphone" && received.via == "widget")
        let done = try #require(lines.first { $0.kind == .requestDone && $0.request == id })
        #expect(done.outcome == "finished")
        #expect(done.seq > received.seq)
        #expect(done.command == "join" && done.source == "iphone", "the end names its request")
        #expect(done.ms != nil, "how long the request took")
        #expect(Set(lines.map(\.id)).count == lines.count, "every line has its own id")

        let signIn = try #require(lines.first { $0.kind == .signIn })
        #expect(signIn.outcome == "ok")
        let login = try #require(lines.first { $0.kind == .cpCall && $0.call == "login" })
        #expect(login.outcome == "ok" && login.http == 200)
        #expect(login.ms != nil)
        let joinCall = try #require(lines.first { $0.kind == .cpCall && $0.call == "join" })
        #expect(joinCall.lane == "joinLeave" && joinCall.outcome == "ok")
        #expect(lines.contains { $0.kind == .cpCall && $0.call == "userStatus" && $0.lane == "runRead" })

        let run = try #require(lines.first { $0.kind == .run })
        #expect(run.outcome == "started" && run.source == "iphone" && run.autoOn == false)
        #expect(run.device == String(PushFixtures.deviceA.suffix(4)))

        let states = lines.filter { $0.kind == .state }.map(\.to)
        #expect(states.contains("ACCEPT_PENDING"))
        let offer = try #require(lines.first { $0.kind == .state && $0.to == "ACCEPT_PENDING" })
        #expect(offer.deadline != nil, "the offer's deadline is in its line")
        #expect(lines.contains { $0.kind == .state && $0.charging == true })

        let sent = lines.filter { $0.kind == .push && $0.outcome == "sent" }
        #expect(sent.contains { $0.push == "liveUpdate" && $0.phase == "offer" && $0.priority == 10 && $0.deadline != nil })
        #expect(sent.contains { $0.push == "liveUpdate" && $0.phase == "in_line" && $0.why == "visible change" })
        #expect(sent.contains { $0.push == "widgets" })
        #expect(lines.contains { $0.kind == .push && $0.outcome == "queued" })
        #expect(sent.allSatisfy { $0.device == String(PushFixtures.deviceA.suffix(4)) })
    }

    @Test func anUpdateReplacedWhileQueuedIsLoggedAsCoalesced() async throws {
        let (h, _) = try await Self.journey(drain: false)
        defer { h.cleanup() }
        let pushes = await Self.lines(h).filter { $0.kind == .push && $0.push == "liveUpdate" }
        // The plain in-line update still queued is replaced by a newer one (an offer carrying its
        // alert is never replaced): one line says so, and that update is never sent.
        let coalesced = pushes.filter { $0.outcome == "coalesced" }
        #expect(coalesced.map(\.phase) == ["in_line"])
        #expect(coalesced.first?.note == "replaced by a newer liveUpdate")
        #expect(!pushes.contains { $0.outcome == "sent" && $0.phase == "in_line" })
        #expect(pushes.filter { $0.outcome == "sent" }.map(\.phase).last == "charging")
        #expect(pushes.filter { $0.outcome == "queued" }.count == 3, "each update is queued once")
    }

    @Test func noLineHoldsASecret() async throws {
        let (h, _) = try await Self.journey()
        defer { h.cleanup() }
        let files = try FileManager.default.contentsOfDirectory(atPath: h.runtime.journal.directory.path)
        #expect(!files.isEmpty)
        let text = try files.map {
            try String(contentsOf: h.runtime.journal.directory.appendingPathComponent($0), encoding: .utf8)
        }.joined()
        #expect(!text.isEmpty)
        // Every stub session id, coulomb_sess, auth-session and datadome value ends in SECRET.
        for secret in [StubAccount.password, StubAccount.email, "SECRET", "coulomb_sess", "auth-session",
                       "datadome=", PushFixtures.alert, PushFixtures.start, PushFixtures.activity,
                       PushFixtures.widget, PushFixtures.deviceA, "T0K3N", "BEGIN PRIVATE KEY"] {
            #expect(!text.contains(secret), "the journal holds \(secret)")
        }
        #expect(!text.contains("chargepoint.com/"), "never a path")
    }

    /// The failure paths too (independent review): a failed sign-in, failed and skipped pushes, an
    /// error note quoting a secret, and the gate's hold leave no secret in any line or in the view.
    @Test func noFailurePathLineHoldsASecret() async throws {
        let api = try await APIHarness.make()
        defer { api.cleanup() }
        let h = api.runtime
        // A wrong password on the first sign-in (the stub's reply quotes nothing; the brain's own
        // reason is logged), then the default good one.
        h.stub.script(.login, [.http(401, body: #"{"error":"invalid credentials \#(StubAccount.email)"}"#)])
        await h.runFor(120)
        try await h.setUpPushes([Self.phone])
        // A push APNs refuses (failed), then one to a phone that is gone (skipped).
        h.apns.reply(.status(400, reason: "BadDeviceToken"))
        await h.runtime.pushes.enqueue(.widgets, for: PushFixtures.deviceA)
        await h.runtime.pushes.enqueue(.widgets, for: PushFixtures.deviceB)
        await h.runtime.pushes.drain()
        // An error note that quotes the password, the email and a session id the brain knows (it
        // never writes one; the scrub is the net), and the gate's hold.
        await h.secrets.add(session: StubChargePoint.session(1))
        await h.runtime.record(.error("note \(StubAccount.password) \(StubAccount.email) \(StubChargePoint.session(1))"),
                               at: h.clock.now())
        h.runtime.journal.log(JournalEntry(t: h.clock.now(), kind: .cpCall).with {
            $0.call = "userStatus"
            $0.outcome = "held"
            $0.note = "gate hold until \(h.clock.now().formatted(JournalTime.style))"
        })
        await h.runtime.journal.flush()

        let lines = await h.runtime.journal.entries(since: t0 - 60, limit: 5000).entries
        #expect(lines.contains { $0.kind == .signIn && $0.outcome == "failed" })
        #expect(lines.contains { $0.kind == .push && $0.outcome == "failed" })
        #expect(lines.contains { $0.kind == .push && $0.outcome == "skipped" })
        #expect(lines.contains { $0.kind == .error && $0.note?.contains(Redactor.mask) == true })
        let dir = h.runtime.journal.directory
        let text = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .map { try String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8) }.joined()
        let view = try await api.test { client in
            try await client.execute(uri: "/v1/accounts/\(harnessAccount.rawValue)/events?limit=100", method: .get,
                                     headers: authorized()) { $0.text }
        }
        for body in [text, view] {
            for secret in [StubAccount.password, StubAccount.email, "SECRET", PushFixtures.alert, PushFixtures.start,
                           PushFixtures.activity, PushFixtures.deviceA, PushFixtures.deviceB] {
                #expect(!body.contains(secret), "a failure path holds \(secret)")
            }
        }
    }

    /// Every call through the real gate: its wait for its turn and ChargePoint's time are apart;
    /// a DataDome block, and the hold it starts, are each a line.
    @Test func gateWaitDataDomeAndHoldAreLogged() async throws {
        let root = try GateFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = ManualClock(GateFixture.start)
        let stub = GateStub()
        let gate = GateFixture.gate(.sandbox, clock: clock)
        let journal = EventJournal(directory: root.appendingPathComponent("events"), timeZone: losAngeles,
                                   secrets: SecretRegistry())
        let transport = CpCallJournal.wrapping(gate.transport(stub.base(for: GateFixture.a), account: GateFixture.a),
                                               journal: journal, clock: clock)
        let request = URLRequest(url: GateFixture.readURL)
        let send: @Sendable () async throws -> Int = {
            try await GateLane.$current.withValue(.background) { try await transport(request).1.statusCode }
        }
        // The sandbox's burst lets one background call through; the next waits 3 s for a token.
        let first = Task { try await send() }
        #expect(await eventually { stub.count == 1 })
        let second = Task { try await send() }
        #expect(await eventually { await gate.waitingCount == 1 })
        #expect(await advance(clock, by: 3, until: stub, has: 2))
        #expect(try await first.value == 200)
        #expect(try await second.value == 200)

        stub.answer(.dataDome, for: GateFixture.a)
        clock.advance(3)
        #expect(try await send() == 403)
        await #expect(throws: GateRefusal.self) { _ = try await send() }

        let calls = await journal.entries(since: GateFixture.start, limit: 10).entries
        #expect(calls.count == 4)
        #expect(calls.allSatisfy { $0.kind == .cpCall && $0.call == "stations" }, "a map call with no user_status body")
        #expect(calls.allSatisfy { $0.host == "mc.chargepoint.com" && $0.lane == "background" })
        #expect(calls[0].gateWaitMs == 0 && calls[0].outcome == "ok" && calls[0].http == 200)
        #expect(calls[1].gateWaitMs == 3000, "its wait for the gate, apart from ChargePoint's time")
        #expect(calls[2].outcome == "dataDome" && calls[2].http == 403)
        #expect(calls[3].outcome == "held" && calls[3].http == nil)
        #expect(calls[3].note?.hasPrefix("gate hold until ") == true)
    }

    @Test func theRunsEndAndAutoAreLogged() async throws {
        let h = try await RuntimeHarness.auto(run: true, auto: true)
        defer { h.cleanup() }
        _ = try await h.command(.leave)
        await h.runFor(31)
        await h.runtime.journal.flush()
        let lines = await Self.lines(h)
        #expect(lines.contains { $0.kind == .auto && $0.autoOn == true })
        let ended = try #require(lines.last { $0.kind == .run })
        #expect(ended.outcome == "ended")
        #expect(ended.note?.isEmpty == false, "why the run ended")
    }

    // MARK: - The admin route (the dashboard's timeline contract, ha-dashboard PR #14)

    @Test func theAdminRouteIsTheTimelineNewestFirstWithABeforeCursor() async throws {
        let api = try await APIHarness.make()
        defer { api.cleanup() }
        let journal = api.runtime.runtime.journal
        let request = UUID()
        journal.log(.request(id: request, command: "join", source: "iphone", via: "widget", at: t0))
        journal.log(JournalEntry(t: t0 + 1.1, kind: .requestDone).with {
            $0.request = request.uuidString.lowercased()
            $0.outcome = "finished"
        })
        journal.log(JournalEntry(t: t0 + 2, kind: .cpCall).with {
            $0.host = "mc.chargepoint.com"
            $0.call = "userStatus"
            $0.lane = "runRead"
            $0.outcome = "unauthorized"
            $0.http = 401
            $0.ms = 140
            $0.gateWaitMs = 0
        })
        let account = harnessAccount.rawValue
        let firstPage = try await api.test { client in
            try await client.execute(uri: "/v1/accounts/\(account)/events?limit=2", method: .get,
                                     headers: authorized()) { response in
                #expect(response.status == .ok)
                let events = try #require(try response.jsonObject()["events"] as? [[String: Any]])
                #expect(events.count == 2)
                for event in events {
                    #expect(Set(event.keys) == ["id", "at", "kind", "text", "detail", "source", "tone"])
                    #expect((event["at"] as? String).map { $0.wholeMatch(of: isoWithOffset) != nil } == true)
                }
                #expect(events[0]["kind"] as? String == "cpCall")
                #expect(events[0]["text"] as? String == "ChargePoint 401 · user status · 140 ms")
                #expect(events[0]["source"] as? String == "brain")
                #expect(events[0]["tone"] as? String == "warn")
                let detail = try #require(events[0]["detail"] as? [String: Any])
                #expect(detail["http"] as? Int == 401 && detail["ms"] as? Int == 140)
                #expect(events[1]["text"] as? String == "Join finished · 1.1 s")
                #expect(events[1]["source"] as? String == "iphone")
                #expect(events[1]["tone"] as? String == "ok")
                return try #require(events[1]["id"] as? String)
            }
        }
        try await api.test { client in
            try await client.execute(uri: "/v1/accounts/\(account)/events?before=\(firstPage)", method: .get,
                                     headers: authorized()) { response in
                #expect(response.status == .ok)
                let events = try #require(try response.jsonObject()["events"] as? [[String: Any]])
                #expect(events.compactMap { $0["text"] as? String } == ["Join from iPhone (widget)"])
                #expect(events[0]["detail"] is [String: Any], "the request's id")
            }
        }
    }

    @Test func theTimelineNeverShowsASecret() async throws {
        let api = try await APIHarness.make()
        defer { api.cleanup() }
        await api.runtime.secrets.add(session: StubChargePoint.session(1))
        api.runtime.runtime.journal.log(JournalEntry(t: t0, kind: .error).with {
            $0.note = "for \(StubAccount.email) on \(StubChargePoint.session(1)) from \(PushFixtures.deviceA)"
        })
        let account = harnessAccount.rawValue
        try await api.test { client in
            try await client.execute(uri: "/v1/accounts/\(account)/events", method: .get,
                                     headers: authorized()) { response in
                #expect(response.status == .ok)
                #expect(!response.text.contains(StubAccount.email))
                #expect(!response.text.contains("SECRET"))
                #expect(response.text.contains(Redactor.mask))
            }
        }
    }

    /// Independent review: `limit` is clamped into 1...100, and a `before` that names no line
    /// (malformed, or pruned) is the end of the history, never a 400.
    @Test func limitIsClampedAndAnUnknownCursorIsTheEnd() async throws {
        let api = try await APIHarness.make()
        defer { api.cleanup() }
        let journal = api.runtime.runtime.journal
        for n in 0..<150 { journal.log(JournalEntry(t: t0 + Double(n), kind: .error).with { $0.note = "n\(n)" }) }
        let account = harnessAccount.rawValue
        func count(_ query: String) async throws -> Int {
            try await api.test { client in
                try await client.execute(uri: "/v1/accounts/\(account)/events?\(query)", method: .get,
                                         headers: authorized()) { response in
                    #expect(response.status == .ok, "\(query)")
                    return try #require(try response.jsonObject()["events"] as? [[String: Any]]).count
                }
            }
        }
        #expect(try await count("limit=0") == 1)
        #expect(try await count("limit=-5") == 1)
        #expect(try await count("limit=101") == 100)
        #expect(try await count("limit=99999") == 100)
        #expect(try await count("limit=x") == 50, "not a number: the default")
        #expect(try await count("before=x") == 0)
        #expect(try await count("before=\(UUID().uuidString)") == 0)
        #expect(try await count("before=\(JournalID.make(at: t0 + 10))") == 0, "a pruned line's id: the end")
        // A real cursor pages back to the oldest line, then the end.
        let oldest = await journal.newest(before: nil, limit: 150).last
        #expect(oldest?.note == "n0")
        #expect(try await count("before=\(try #require(oldest?.id))") == 0)
    }

    /// Paging from a cursor reads only the files from the cursor's day on, and crosses days.
    @Test func aCursorPagesAcrossDays() async throws {
        let api = try await APIHarness.make()
        defer { api.cleanup() }
        let journal = api.runtime.runtime.journal
        for day in 0..<3 {
            for n in 0..<3 { journal.log(JournalEntry(t: t0 + Double(day) * 86_400 + Double(n), kind: .error).with {
                $0.note = "d\(day)n\(n)"
            }) }
        }
        let first = await journal.newest(before: nil, limit: 4)
        #expect(first.map(\.note) == ["d2n2", "d2n1", "d2n0", "d1n2"])
        let next = await journal.newest(before: first.last?.id, limit: 4)
        #expect(next.map(\.note) == ["d1n1", "d1n0", "d0n2", "d0n1"])
        #expect(await journal.newest(before: next.last?.id, limit: 4).map(\.note) == ["d0n0"])
    }

    @Test func theAdminRouteNeedsTheBearerAndIsAdminOnly() async throws {
        let api = try await APIHarness.make()
        defer { api.cleanup() }
        let account = harnessAccount.rawValue
        try await api.test { client in
            try await client.execute(uri: "/v1/accounts/\(account)/events", method: .get) { response in
                #expect(response.status == .unauthorized)
            }
            try await client.execute(uri: "/v1/accounts/acc_ZZZZ9999/events", method: .get,
                                     headers: authorized()) { response in
                #expect(response.status == .notFound)
                #expect(response.text.contains("unknown-account"))
            }
            // Admin only: no phone or legacy form.
            for uri in ["/v1/events", "/v1/phone/events"] {
                try await client.execute(uri: uri, method: .get, headers: authorized()) { response in
                    #expect(response.status == .notFound, "\(uri)")
                }
            }
            try await client.execute(uri: "/v1/accounts/\(account)/events", method: .get,
                                     headers: authorized()) { response in
                #expect(response.status == .ok)
                let body = try response.jsonObject()
                #expect(body["events"] is [Any], "an empty journal is an empty list")
            }
        }
    }
}
