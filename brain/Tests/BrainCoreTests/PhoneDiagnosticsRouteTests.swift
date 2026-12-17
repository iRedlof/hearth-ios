import Foundation
import HearthCore
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// `POST /v1/phone/diagnostics` (0.3.26): the phone's own record (intent runs, timeline reloads,
/// Live Activity lifecycle, brain reads, app lifecycle, caught errors) lands in the journal of the
/// account the phone is bound to, and no other, as kind `phone`, source `phone`, its times kept;
/// every text field scrubbed again, unknown fields dropped, the batch bounded and each phone
/// rate-limited.
@Suite struct PhoneDiagnosticsRouteTests {
    static let a = PhoneRoutesTests.accountA
    static let b = PhoneRoutesTests.accountB
    static let installA = PhoneRoutesTests.installA
    static let installB = PhoneRoutesTests.installB

    static func entry(_ kind: String, _ name: String, at t: Date, _ extra: [String: Any] = [:]) -> [String: Any] {
        ["t": t.timeIntervalSince1970, "kind": kind, "name": name].merging(extra) { _, new in new }
    }

    static func post(_ h: HostHarness, _ install: UUID, _ entries: [[String: Any]]) async throws -> (Int, [String: Any]) {
        try await post(h, install, body: ByteBuffer(bytes: try JSONSerialization.data(withJSONObject: ["entries": entries])))
    }

    static func post(_ h: HostHarness, _ install: UUID, body: ByteBuffer) async throws -> (Int, [String: Any]) {
        let (code, text) = try await h.test { client in
            try await client.execute(uri: "/v1/phone/diagnostics", method: .post, headers: phone(install), body: body) {
                (Int($0.status.code), $0.text)
            }
        }
        let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        return (code, object ?? [:])
    }

    static func phoneLines(_ h: HostHarness, _ account: AccountId) async -> [JournalEntry] {
        guard let runtime = h.accounts[account]?.runtime else { return [] }
        return await runtime.journal.entries(since: t0 - 30 * 86_400, limit: 5000).entries.filter { $0.kind == .phone }
    }

    static func journalText(_ h: HostHarness, _ account: AccountId) async throws -> String {
        let runtime = try #require(h.accounts[account]?.runtime)
        await runtime.journal.flush()
        let directory = runtime.journal.directory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return try names.map { String(decoding: try Data(contentsOf: directory.appendingPathComponent($0)), as: UTF8.self) }
            .joined()
    }

    @Test func entriesLandInTheCallersOwnJournalOnly() async throws {
        let h = try await PhoneRoutesTests.twoLinked()
        defer { h.cleanup() }
        let tapped = h.clock.now() - 120
        let (code, reply) = try await Self.post(h, Self.installA, [
            Self.entry("intent", "join", at: tapped + 3, ["surface": "widget", "outcome": "done", "ms": 2900,
                                                         "tapAt": tapped.timeIntervalSince1970,
                                                         "ringAt": (tapped + 0.2).timeIntervalSince1970]),
            Self.entry("reload", "timeline", at: tapped + 4, ["reason": "intent", "state": "inLine #3"]),
            Self.entry("app", "foreground", at: tapped + 5, ["version": "1.4.2 (123)"]),
        ])
        #expect(code == 200)
        #expect(reply["accepted"] as? Int == 3 && reply["dropped"] as? Int == 0)

        let lines = await Self.phoneLines(h, Self.a)
        #expect(lines.count == 3)
        #expect(lines.allSatisfy { $0.source == "phone" })
        let join = try #require(lines.first { $0.phoneEvent == "intent" })
        #expect(join.name == "join" && join.outcome == "done" && join.ms == 2900 && join.surface == "widget")
        #expect(join.phoneAt == tapped + 3, "the phone's own time is kept")
        #expect(join.tapAt == tapped && join.ringAt == tapped + 0.2)
        #expect(join.t == h.clock.now(), "the line's time is when the brain received it")
        #expect(lines.first { $0.phoneEvent == "reload" }?.drawn == "inLine #3")
        #expect(lines.first { $0.phoneEvent == "reload" }?.why == "intent")
        #expect(lines.first { $0.phoneEvent == "app" }?.app == "1.4.2 (123)")
        #expect(await Self.phoneLines(h, Self.b).isEmpty, "never the other account's journal")
    }

    @Test func theWireFixtureIsTakenWhole() async throws {
        let h = try await PhoneRoutesTests.twoLinked()
        defer { h.cleanup() }
        let fixture = try WireContractTests.fixture("request-phone-diagnostics")
        let (code, reply) = try await Self.post(h, Self.installA, body: ByteBuffer(bytes: fixture))
        #expect(code == 200 && reply["accepted"] as? Int == 6 && reply["dropped"] as? Int == 0)
        let kinds = Set(await Self.phoneLines(h, Self.a).compactMap(\.phoneEvent))
        #expect(kinds == Set(CpPhoneDiagnostic.Kind.allCases.map(\.rawValue)))
    }

    @Test func theAdminTimelineShowsThemWithNoRouteChange() async throws {
        let h = try await PhoneRoutesTests.twoLinked()
        defer { h.cleanup() }
        _ = try await Self.post(h, Self.installA, [
            Self.entry("intent", "leave", at: h.clock.now() - 30, ["outcome": "timedOut", "ms": 15_000, "code": "ackWindow"]),
        ])
        let reply = try await h.test { client in
            try await client.execute(uri: "/v1/accounts/\(Self.a.rawValue)/events?limit=100", method: .get,
                                     headers: authorized()) { $0.text }
        }
        let object = try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any]
        let events = object?["events"] as? [[String: Any]] ?? []
        let row = try #require(events.first { $0["kind"] as? String == "phone" })
        #expect(row["source"] as? String == "phone")
        #expect(row["tone"] as? String == "warn")
        let text = try #require(row["text"] as? String)
        #expect(text.contains("Leave") && text.contains("timed out"), "\(text)")
    }

    @Test func unknownFieldsAreDroppedAndBadEntriesCounted() async throws {
        let h = try await PhoneRoutesTests.twoLinked()
        defer { h.cleanup() }
        let now = h.clock.now()
        let (code, reply) = try await Self.post(h, Self.installA, [
            Self.entry("read", "snapshot", at: now, ["http": 200, "ms": 340, "haToken": "x", "address": "1 Main St"]),
            ["t": "not a time", "kind": "read", "name": "snapshot"],
            Self.entry("teleport", "x", at: now),
            Self.entry("read", "snapshot", at: now - 40 * 86_400),
        ])
        #expect(code == 200)
        #expect(reply["accepted"] as? Int == 1 && reply["dropped"] as? Int == 3)
        let text = try await Self.journalText(h, Self.a)
        #expect(!text.contains("haToken") && !text.contains("address") && !text.contains("Main St"))
    }

    @Test func everyTextFieldIsScrubbedAgain() async throws {
        let h = try await PhoneRoutesTests.twoLinked()
        defer { h.cleanup() }
        let install = Self.installA.uuidString.lowercased()
        let nasty = "owner.person@example.com Bearer abcdefghijklmnopqrstuvwxyz012345 https://my-home.duckdns.org:8123/x "
            + "homeassistant.local 192.168.4.100 \(install) " + String(repeating: "ab", count: 32)
        let fields = ["surface", "outcome", "code", "message", "reason", "state", "version"]
        var forged = Self.entry("error", nasty, at: h.clock.now())
        for field in fields { forged[field] = nasty }
        let (code, reply) = try await Self.post(h, Self.installA, [forged])
        #expect(code == 200 && reply["accepted"] as? Int == 1)
        let text = try await Self.journalText(h, Self.a)
        #expect(!text.contains("example.com") && !text.contains("duckdns") && !text.contains("homeassistant.local"))
        #expect(!text.contains("192.168") && !text.contains(install) && !text.contains("abababab"))
        #expect(!text.contains("abcdefghijklmnop"))
    }

    @Test func aBatchOverItsLimitsIsRefused() async throws {
        let h = try await PhoneRoutesTests.twoLinked()
        defer { h.cleanup() }
        let one = Self.entry("app", "launch", at: h.clock.now())
        let tooMany = Array(repeating: one, count: CpPhoneDiagnosticPolicy.maxEntriesPerRequest + 1)
        #expect(try await Self.post(h, Self.installA, tooMany).0 == 400)
        let huge = ByteBuffer(bytes: Data(#"{"entries":[{"name":""#.utf8) + Data(repeating: UInt8(ascii: "a"), count: 70_000)
            + Data(#""}]}"#.utf8))
        #expect(try await Self.post(h, Self.installA, body: huge).0 == 413)
        #expect(try await Self.post(h, Self.installA, body: ByteBuffer(string: "[1,2]")).0 == 400)
        #expect(try await Self.post(h, Self.installA, body: ByteBuffer(string: #"{"entries":{}}"#)).0 == 400)
        #expect(await Self.phoneLines(h, Self.a).isEmpty)
    }

    /// A refused body (too large, or not a batch) counts toward the phone's limit too.
    @Test func refusedBodiesCountTowardTheLimit() async throws {
        let h = try await PhoneRoutesTests.twoLinked()
        defer { h.cleanup() }
        let huge = ByteBuffer(bytes: Data(repeating: UInt8(ascii: "a"), count: 70_000))
        for _ in 0..<PhoneDiagnosticsLimits.requestsPerWindow {
            #expect(try await Self.post(h, Self.installA, body: huge).0 == 413)
        }
        #expect(try await Self.post(h, Self.installA, body: huge).0 == 429)
        #expect(try await Self.post(h, Self.installA, [Self.entry("app", "launch", at: h.clock.now())]).0 == 429)
    }

    /// The same batch twice (its answer was lost, or a lease ran out): its lines are written once,
    /// also by a brain that restarted in between (the seen ids are read back from the journal).
    @Test func theSameBatchTwiceIsWrittenOnce() async throws {
        let h = try await PhoneRoutesTests.twoLinked()
        defer { h.cleanup() }
        let batch = (1...3).map { Self.entry("intent", "join", at: h.clock.now(), ["outcome": "timedOut", "ms": 15_000,
                                                                                  "seq": $0]) }
        let (_, first) = try await Self.post(h, Self.installA, batch)
        #expect(first["accepted"] as? Int == 3 && first["duplicate"] as? Int == 0)
        let (code, again) = try await Self.post(h, Self.installA, batch + [batch[0]])
        #expect(code == 200 && again["accepted"] as? Int == 0 && again["duplicate"] as? Int == 4)
        #expect(await Self.phoneLines(h, Self.a).count == 3)

        // A fresh API (a restart) reads what the journal already has.
        let restarted = BrainAPI(host: h.host, secret: apiSecret, log: BrainLog(secrets: h.secrets, clock: h.clock,
                                                                                 sink: { _ in }), timeZone: losAngeles)
        let body = ByteBuffer(bytes: try JSONSerialization.data(withJSONObject: ["entries": batch + [
            Self.entry("app", "foreground", at: h.clock.now(), ["seq": 4]),
        ]]))
        let text = try await Application(responder: restarted.responder()).test(.router) { client in
            try await client.execute(uri: "/v1/phone/diagnostics", method: .post, headers: phone(Self.installA),
                                     body: body) { $0.text }
        }
        let reply = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        #expect(reply?["accepted"] as? Int == 1 && reply?["duplicate"] as? Int == 3)
        let lines = await Self.phoneLines(h, Self.a)
        #expect(lines.count == 4)
        #expect(lines.allSatisfy { $0.device == h.host.phoneIds.id(Self.installA) }, "the phone's opaque id")
        let report = try #require(await h.accounts[Self.a]?.runtime.dailyHealth(of: h.clock.now()))
        #expect(report.metrics.phone?.intentsSlow == 3, "self-check counts are not inflated by the resend")
    }

    /// A ring that started over on the phone (a new `epoch`) reuses seqs 1, 2, …: its entries are
    /// all new, while a true re-send (same epoch and seq) is still written once.
    @Test func aRingResetIsNeverTakenForAResend() async throws {
        let h = try await PhoneRoutesTests.twoLinked()
        defer { h.cleanup() }
        let first = UUID().uuidString.lowercased()
        let second = UUID().uuidString.lowercased()
        func batch(_ epoch: String) -> [[String: Any]] {
            (1...3).map { Self.entry("app", "foreground", at: h.clock.now(), ["seq": $0, "epoch": epoch]) }
        }
        #expect(try await Self.post(h, Self.installA, batch(first)).1["accepted"] as? Int == 3)
        let (_, reset) = try await Self.post(h, Self.installA, batch(second))
        #expect(reset["accepted"] as? Int == 3 && reset["duplicate"] as? Int == 0, "the new ring's entries are all new")
        let (_, again) = try await Self.post(h, Self.installA, batch(second))
        #expect(again["accepted"] as? Int == 0 && again["duplicate"] as? Int == 3, "a true re-send is still once")
        #expect(await Self.phoneLines(h, Self.a).count == 6)
    }

    /// A batch sent at 23:55 and sent again after midnight is written once: the seen ids are
    /// seeded from yesterday's journal too.
    @Test func aResendAfterMidnightIsWrittenOnce() async throws {
        let h = try await PhoneRoutesTests.twoLinked()
        defer { h.cleanup() }
        h.clock.set(t0 + 14 * 3600 + 55 * 60) // 23:55 in Los Angeles
        let epoch = UUID().uuidString.lowercased()
        let batch = (1...2).map { Self.entry("app", "foreground", at: h.clock.now(), ["seq": $0, "epoch": epoch]) }
        #expect(try await Self.post(h, Self.installA, batch).1["accepted"] as? Int == 2)
        h.clock.advance(10 * 60) // 00:05 the next day
        // A fresh API (a restart in between, too): only the journal knows.
        let restarted = BrainAPI(host: h.host, secret: apiSecret, log: BrainLog(secrets: h.secrets, clock: h.clock,
                                                                                 sink: { _ in }), timeZone: losAngeles)
        let body = ByteBuffer(bytes: try JSONSerialization.data(withJSONObject: ["entries": batch]))
        let text = try await Application(responder: restarted.responder()).test(.router) { client in
            try await client.execute(uri: "/v1/phone/diagnostics", method: .post, headers: phone(Self.installA),
                                     body: body) { $0.text }
        }
        let reply = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        #expect(reply?["accepted"] as? Int == 0 && reply?["duplicate"] as? Int == 2)
        #expect(await Self.phoneLines(h, Self.a).count == 2)
    }

    /// The limit is the account's: a phone linked again (a new install id) does not start over.
    @Test func linkingAgainDoesNotResetTheLimit() async throws {
        let h = try await PhoneRoutesTests.twoLinked()
        defer { h.cleanup() }
        for _ in 0..<PhoneDiagnosticsLimits.requestsPerWindow {
            #expect(try await Self.post(h, Self.installA, [Self.entry("app", "launch", at: h.clock.now())]).0 == 200)
        }
        #expect(try await Self.post(h, Self.installA, [Self.entry("app", "launch", at: h.clock.now())]).0 == 429)
        try await h.host.unbind(Self.a, install: Self.installA)
        let relinked = UUID()
        _ = try await h.host.link(relinked, PhoneLinkRequest(choice: .pick(Self.a), deviceModel: "iPhone17,1",
                                                             appVersion: "1.4.0"),
                                  haUserId: "0123456789abcdef0123456789abcdef")
        #expect(try await Self.post(h, relinked, [Self.entry("app", "launch", at: h.clock.now())]).0 == 429)
    }

    @Test func anUnboundPhoneIsRefused() async throws {
        let h = try await PhoneRoutesTests.twoLinked()
        defer { h.cleanup() }
        let stranger = UUID()
        #expect(try await Self.post(h, stranger, [Self.entry("app", "launch", at: h.clock.now())]).0 == 409)
    }

    /// A 1000-entry burst (50 uploads of 20 at once): the phone is rate-limited, the other phone is
    /// not, and the journal holds at most the limit's worth.
    @Test func aBurstOfAThousandIsBounded() async throws {
        let h = try await PhoneRoutesTests.twoLinked()
        defer { h.cleanup() }
        let now = h.clock.now()
        let perUpload = 20
        let codes = try await h.test { client in
            var codes: [Int: Int] = [:]
            for upload in 0..<(1000 / perUpload) {
                let entries = (0..<perUpload).map { index in
                    Self.entry("reload", "push", at: now, ["state": "inLine #\((upload + index) % 9)"])
                }
                let body = try JSONSerialization.data(withJSONObject: ["entries": entries])
                let code = try await client.execute(uri: "/v1/phone/diagnostics", method: .post,
                                                    headers: phone(Self.installA), body: ByteBuffer(bytes: body)) {
                    Int($0.status.code)
                }
                codes[code, default: 0] += 1
            }
            return codes
        }
        let allowed = PhoneDiagnosticsLimits.requestsPerWindow
        #expect(codes[200] == allowed)
        #expect(codes[429] == 1000 / perUpload - allowed)
        #expect(await Self.phoneLines(h, Self.a).count == allowed * perUpload, "at most the limit's worth")
        #expect(try await Self.post(h, Self.installB, [Self.entry("app", "launch", at: h.clock.now())]).0 == 200,
                "another phone is not held back")
        // The window passes: the phone may upload again.
        h.clock.advance(PhoneDiagnosticsLimits.window + 1)
        #expect(try await Self.post(h, Self.installA, [Self.entry("app", "launch", at: h.clock.now())]).0 == 200)
    }

    @Test func aPhoneIsHeldToItsDailyBytes() async throws {
        let h = try await PhoneRoutesTests.twoLinked()
        defer { h.cleanup() }
        // About 60 KB a body, mostly an unknown field (dropped, but its bytes count): few entries to
        // validate, so the test stays light.
        let padding = String(repeating: "x", count: 6000)
        let batch = (0..<10).map { _ in
            Self.entry("read", "snapshot", at: h.clock.now(), ["pad": padding, "http": 200])
        }
        var accepted = 0
        var refused = 0
        for _ in 0..<60 {
            h.clock.advance(PhoneDiagnosticsLimits.window + 1)
            let code = try await Self.post(h, Self.installA, batch).0
            if code == 200 { accepted += 1 } else if code == 429 { refused += 1 }
        }
        #expect(refused > 0 && accepted > 0)
        let size = try JSONSerialization.data(withJSONObject: ["entries": batch]).count
        #expect(accepted * size <= PhoneDiagnosticsLimits.bytesPerDay, "never over the day's bytes")
        #expect((accepted + 1) * size > PhoneDiagnosticsLimits.bytesPerDay, "and refused only past them")
    }
}
