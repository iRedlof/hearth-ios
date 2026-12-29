import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
import Testing
@testable import BrainCore

/// The journal's line for a portal or account call says what the reply did to the session cookie:
/// changed, same, none or cleared, and which of the two hosts answered. Fixed words only, never the
/// cookie, its length or a hash; no other call carries the note, and the call itself is untouched.
@Suite struct SessionCookieNoteTests {
    static let sent = "sent-coulomb-SECRET"
    static let rolled = "rolled-coulomb-SECRET"
    static let portal = CpClient.PORTAL + "community/get_notification_detail/T0K3N"
    static let account = CpClient.ACCOUNT + "v1/driver/profile/user"
    static let start = Date(timeIntervalSince1970: 1_798_000_000)

    /// A call as the runtime sends it: the session in the Cookie header and `cp-session-token`.
    static func request(_ url: String, token: String? = sent) throws -> URLRequest {
        var request = URLRequest(url: try #require(URL(string: url)))
        if let token {
            request.setValue("coulomb_sess=\(token); auth-session=stub-SECRET", forHTTPHeaderField: "Cookie")
            request.setValue(token, forHTTPHeaderField: "cp-session-token")
        }
        return request
    }

    /// The one journal line of `request` answered with `headers`, and the journal's raw files.
    static func logged(_ request: URLRequest, code: Int = 200, headers: [String: String])
        async throws -> (line: JournalEntry, files: String) {
        let root = try GateFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("events")
        let journal = EventJournal(directory: directory, timeZone: losAngeles, secrets: SecretRegistry())
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1",
                                                    headerFields: headers))
        let sends = Counter()
        let transport = CpCallJournal.wrapping({ sent in
            sends.add()
            #expect(sent == request, "the call is sent as it was")
            return (Data("body".utf8), response)
        }, journal: journal, clock: ManualClock(start))
        let reply = try await transport(request)
        #expect(reply.0 == Data("body".utf8) && reply.1 === response, "the reply is handed on as it came")
        #expect(sends.count == 1, "one call, no other")
        await journal.flush()
        let lines = await journal.entries(since: start - 60, limit: 10).entries
        #expect(lines.count == 1)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .map { try String(contentsOf: directory.appendingPathComponent($0), encoding: .utf8) }.joined()
        return (try #require(lines.first), files)
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        func add() { lock.withLock { calls += 1 } }
        var count: Int { lock.withLock { calls } }
    }

    /// Reply headers and the word they are noted with.
    static let replies: [(headers: [String: String], word: String)] = [
        (["Set-Cookie": "coulomb_sess=\(rolled); Max-Age=7200; Path=/"], "changed"),
        (["Set-Cookie": "coulomb_sess=\(sent); Max-Age=7200; Path=/"], "same"),
        (["Set-Cookie": "coulomb_sess=; Max-Age=0; Path=/"], "cleared"),
        ([:], "none"),
        (["Set-Cookie": "datadome=dd-SECRET; Path=/, xcoulomb_sess=other; Path=/"], "none"),
        // Folded into one header, after a date that holds a comma, and under another header case.
        (["set-cookie": "datadome=dd-SECRET; Expires=Fri, 10 Dec 2027 08:02:16 GMT; Path=/, coulomb_sess=\(rolled); Path=/"],
         "changed"),
        // Set twice: the last one is the one the brain keeps (`CpCookieJar.absorb`).
        (["Set-Cookie": "coulomb_sess=\(rolled); Path=/, coulomb_sess=\(sent); Path=/"], "same"),
        (["Set-Cookie": "coulomb_sess=\(sent); Path=/, coulomb_sess=; Max-Age=0; Path=/"], "cleared"),
    ]

    @Test(arguments: replies.indices) func theNoteSaysWhatTheReplyDidToTheCookie(_ index: Int) async throws {
        let reply = Self.replies[index]
        for (url, host) in [(Self.portal, "portal"), (Self.account, "account")] {
            let (line, files) = try await Self.logged(try Self.request(url), headers: reply.headers)
            #expect(line.note == "session cookie: \(reply.word) (\(host))")
            #expect(line.outcome == "ok" && line.http == 200, "the rest of the line is as before")
            #expect(files.contains("session cookie: \(reply.word) (\(host))"), "whole in the file, not redacted")
            #expect(!files.contains("SECRET"), "no cookie value, old or new")
        }
    }

    /// The word is what the brain's own jar does with the same reply.
    @Test(arguments: replies.indices) func theWordAgreesWithWhatTheBrainKeeps(_ index: Int) async throws {
        let reply = Self.replies[index]
        var jar = CpCookieJar().merging([CpCookieJar.sessionCookie: Self.sent])
        let url = try #require(URL(string: Self.portal))
        jar.absorb(try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: reply.headers)))
        let kept = jar.cookies[CpCookieJar.sessionCookie]
        switch reply.word {
        case "changed": #expect(kept == Self.rolled)
        case "cleared": #expect(kept == nil)
        default: #expect(kept == Self.sent)
        }
    }

    /// A refusal is noted too: whether a 401 also cleared the cookie is worth knowing.
    @Test func aRefusedCallIsNotedToo() async throws {
        let (line, _) = try await Self.logged(try Self.request(Self.portal), code: 401,
                                              headers: ["Set-Cookie": "coulomb_sess=; Max-Age=0"])
        #expect(line.outcome == "unauthorized" && line.note == "session cookie: cleared (portal)")
    }

    /// The map, the driver API, the web services, the password sign-in, and a call with no session
    /// (nothing was sent to compare with) carry no note.
    @Test func noOtherCallIsNoted() async throws {
        let headers = ["Set-Cookie": "coulomb_sess=\(Self.rolled); Path=/"]
        for url in [CpClient.MAP + "v2", CpClient.DRIVER + "v1/sessions/1", CpClient.WEBSERVICES + "x",
                    CpSignIn.loginURL.absoluteString] {
            let (line, _) = try await Self.logged(try Self.request(url), headers: headers)
            #expect(line.note == nil, "\(url)")
        }
        let (line, _) = try await Self.logged(try Self.request(Self.portal, token: nil), headers: headers)
        #expect(line.note == nil, "no session was sent")
    }

    /// Whatever a header holds, the call goes through, and the note stays one of the four words.
    @Test(arguments: ["", "coulomb_sess", "=", ";;,,;", "coulomb_sess==;=,", "\u{1F36A}=\u{1F36A}; ,",
                      "coulomb_sess=\u{1F36A}", String(repeating: "coulomb_sess=,", count: 5_000)])
    func anOddHeaderNeverDisturbsTheCall(_ header: String) async throws {
        let (line, _) = try await Self.logged(try Self.request(Self.account), headers: ["Set-Cookie": header])
        let words = ["changed", "same", "none", "cleared"].map { "session cookie: \($0) (account)" }
        #expect(words.contains(line.note ?? ""), "\(line.note ?? "no note")")
    }

    /// The timeline keeps the call's sentence and shows the note as a detail.
    @Test func theTimelineShowsTheNoteAsADetail() async throws {
        let (line, _) = try await Self.logged(try Self.request(Self.portal), headers: [:])
        let event = JournalView(timeZone: losAngeles, secrets: []).event(line)
        #expect(event.text == "ChargePoint snooze detail · 200 · 0 ms")
        #expect(event.detail?["note"] == .text("session cookie: none (portal)"))
    }

    /// The real runtime: an offer's snooze detail (portal) changes the cookie; the place in line
    /// (account) and the map read are as they are, and no value reaches the journal.
    @Test func aRunsPortalAndAccountCallsAreNoted() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        h.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: 2),
                                               headers: ["Set-Cookie": "coulomb_sess=\(Self.rolled); Max-Age=7200"]))
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(61)
        let lines = await BrainJournalTests.lines(h).filter { $0.kind == .cpCall }
        let detail = try #require(lines.first { $0.call == "snoozeDetail" })
        #expect(detail.note == "session cookie: changed (portal)")
        let place = try #require(lines.last { $0.call == "placeInLine" })
        #expect(place.note == "session cookie: none (account)")
        #expect(lines.filter { $0.call == "userStatus" || $0.call == "login" }.allSatisfy { $0.note == nil })
        await h.runtime.journal.flush()
        let directory = h.runtime.journal.directory
        let text = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .map { try String(contentsOf: directory.appendingPathComponent($0), encoding: .utf8) }.joined()
        #expect(!text.contains("SECRET") && !text.contains("coulomb_sess"))
    }
}
