import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-68: a join or leave 2xx was `.confirmed` whatever its body said (`cpClassifyActionReply`
/// takes any 2xx for actions other than accept/snooze/unsnooze), so DataDome's challenge sent with
/// 200, an explicit failure or an HTML page read as "Joined". Ruling F-87, a deny-list (no real
/// body has been captured; each reply's shape is now logged, keys and types, never a value):
/// - a challenge body (`cpBodyIsDataDomeChallenge`) is NOT SENT;
/// - an explicit failure (`success: false`, an `error`/`error_message` key, top level or one
///   down) or a non-JSON body is delivery unknown, NOT a refusal: the action's re-read settles it;
/// - anything else, `{}` and `{"success": true}` included, is confirmed, as before.
@Suite struct BrainJoinLeaveReplyTests {
    static let success = #"{"success":true}"#
    static let challengeHtml = #"<html><script src="https://ct.captcha-delivery.com/c.js"></script></html>"#
    static let errorJSON = #"{"error":"Already on a waitlist"}"#
    static let html = "<html><body>Service temporarily unavailable</body></html>"

    // MARK: - The rule

    @Test func onlyAChallengeOrAnExplicitFailureIsNotConfirmed() {
        func reply(_ body: String?) -> CpActionReply { CpJoinLeaveReply.verdict(body.map { Data($0.utf8) }) }
        for confirmed in ["{}", Self.success, #"{"success":true,"extra":{"a":1}}"#, "", "[]", #"{"queueId":"q1"}"#,
                          #"{"success":"false"}"#, #"{"success":0}"#] {
            #expect(reply(confirmed) == .confirmed, "\(confirmed): confirmed, as before")
        }
        #expect(reply(nil) == .confirmed)
        #expect(reply(StubBodies.dataDomeBlock) == .refused(CP_ACTION_NOT_SENT), "the JSON challenge: not sent")
        #expect(reply(Self.challengeHtml) == .refused(CP_ACTION_NOT_SENT), "the page: not sent")
        for unknown in [#"{"success":false}"#, Self.errorJSON, #"{"error_message":"x"}"#,
                        #"{"success":true,"error":"x"}"#, #"{"response":{"error":"x"}}"#,
                        #"{"result":{"error_message":"x"}}"#, Self.html, "not json"] {
            #expect(reply(unknown) == .uncertain(CP_ACTION_UNCERTAIN), "\(unknown): delivery unknown")
        }
    }

    @Test func theShapeIsLoggedWithNoValue() {
        let shape = CpJoinLeaveReply.shape(Data(#"{"success":true,"queueId":"q-SECRET-42"}"#.utf8))
        #expect(shape.contains("success:boolean") && shape.contains("queueId:string"), "\(shape)")
        #expect(!shape.contains("SECRET") && !shape.contains("42"))
        #expect(CpJoinLeaveReply.shape(Data(Self.html.utf8)).hasPrefix("not JSON"))
    }

    // MARK: - Join

    /// A join whose reply is `body`: its preflight sees no queue; its re-read sees `after`.
    static func join(_ body: String, after: String) async throws -> (RuntimeHarness, RequestRow) {
        let h = try await RuntimeHarness.auto(run: false)
        h.stub.setDefault(.join, .http(200, body: body))
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        h.stub.setDefault(.userStatus, .http(200, body: after))
        let row = try await h.command(.join)
        return (h, row)
    }

    @Test(arguments: ["{}", #"{"success":true}"#]) func anOrdinaryJoinReplyFinishesAsBefore(_ body: String) async throws {
        // Even when the re-read shows no place yet: confirmed by the reply, as before (no settle).
        let (h, row) = try await Self.join(body, after: StubBodies.idle)
        defer { h.cleanup() }
        #expect(row.outcome == "finished", "\(row.note)")
        #expect(!h.logs.lines.contains { $0.contains("settled by the re-read") })
    }

    @Test(arguments: ["json", "html"]) func aChallengedJoinIsNotSent(_ form: String) async throws {
        let (h, row) = try await Self.join(form == "json" ? StubBodies.dataDomeBlock : Self.challengeHtml,
                                           after: StubBodies.idle)
        defer { h.cleanup() }
        #expect(row.outcome == "failed")
        #expect(row.note == CP_ACTION_NOT_SENT, "\(row.note)")
        #expect(await h.runtime.runRecord == nil, "no run")
    }

    /// Delivery unknown is not a refusal: the re-read settles it. In line: the join landed.
    @Test(arguments: ["successFalse", "error", "html"]) func aFailedJoinReplyIsSettledByTheReRead(_ which: String) async throws {
        let body = which == "successFalse" ? #"{"success":false}"# : which == "error" ? Self.errorJSON : Self.html
        let (h, row) = try await Self.join(body, after: StubActionBodies.waiting)
        defer { h.cleanup() }
        #expect(row.outcome == "finished", "the re-read shows the place in line: \(row.note)")
        #expect(await h.runtime.runRecord != nil, "the run starts as for any join")
        #expect(h.logs.lines.contains { $0.contains("account host · join: settled by the re-read") })
        let (h2, row2) = try await Self.join(body, after: StubBodies.idle)
        defer { h2.cleanup() }
        #expect(row2.outcome == "failed")
        #expect(row2.note == ActionNotes.uncertain, "not in line: unknown, never \"refused\"")
    }

    @Test func eachJoinReplysShapeIsLogged() async throws {
        let (h, _) = try await Self.join(Self.success, after: StubActionBodies.waiting)
        defer { h.cleanup() }
        #expect(h.logs.lines.contains { $0.contains("account host · join reply shape: keys: success:boolean") },
                "\(h.logs.lines.filter { $0.contains("join") })")
    }

    // MARK: - Leave

    /// A leave in a run whose reply is `body`; its preflight sees the place, its re-read `after`.
    static func leave(_ body: String, after: String) async throws -> (RuntimeHarness, RequestRow) {
        let h = try await RuntimeHarness.auto(run: true, auto: false)
        h.stub.setDefault(.leave, .http(200, body: body))
        h.stub.script(.userStatus, [.http(200, body: StubActionBodies.waiting)])
        h.stub.setDefault(.userStatus, .http(200, body: after))
        let row = try await h.command(.leave)
        return (h, row)
    }

    @Test func anOrdinaryLeaveReplyFinishesAsBefore() async throws {
        let (h, row) = try await Self.leave("{}", after: StubActionBodies.waiting)
        defer { h.cleanup() }
        #expect(row.outcome == "finished", "\(row.note)")
    }

    @Test func aChallengedLeaveIsNotSent() async throws {
        let (h, row) = try await Self.leave(StubBodies.dataDomeBlock, after: StubActionBodies.waiting)
        defer { h.cleanup() }
        #expect(row.outcome == "failed")
        #expect(row.note == CP_ACTION_NOT_SENT)
        #expect(await h.runtime.runRecord != nil, "still in line: the run goes on")
    }

    @Test(arguments: ["successFalse", "error", "html"]) func aFailedLeaveReplyIsSettledByTheReRead(_ which: String) async throws {
        let body = which == "successFalse" ? #"{"success":false}"# : which == "error" ? Self.errorJSON : Self.html
        let (h, row) = try await Self.leave(body, after: StubBodies.idle)
        defer { h.cleanup() }
        #expect(row.outcome == "finished", "out of line: the leave landed: \(row.note)")
        let (h2, row2) = try await Self.leave(body, after: StubActionBodies.waiting)
        defer { h2.cleanup() }
        #expect(row2.outcome == "failed" && row2.note == ActionNotes.uncertain)
    }
}
