import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-68: a join or leave 2xx was `.confirmed` whatever its body said (`cpClassifyActionReply`
/// takes any 2xx for actions other than accept/snooze/unsnooze), so DataDome's challenge sent with
/// 200, an error body or an HTML page read as "Joined". Ruling:
/// - confirmed only on the success shape (`{"success": true}`, cp-fake's model; no real body has
///   been captured, so each reply's shape is now logged: keys and types, never a value);
/// - a challenge body (`cpBodyIsDataDomeChallenge`) is not sent;
/// - anything else is delivery unknown, NOT a refusal: the action's own re-read settles it.
@Suite struct BrainJoinLeaveReplyTests {
    static let success = #"{"success":true}"#
    static let challengeHtml = #"<html><script src="https://ct.captcha-delivery.com/c.js"></script></html>"#
    static let errorJSON = #"{"errorId":133,"errorMessage":"Already on a waitlist"}"#
    static let html = "<html><body>Service temporarily unavailable</body></html>"

    // MARK: - The rule

    @Test func onlyTheSuccessShapeConfirms() {
        func reply(_ body: String?) -> CpActionReply { CpJoinLeaveReply.verdict(body.map { Data($0.utf8) }) }
        #expect(reply(Self.success) == .confirmed)
        #expect(reply(#"{"success":true,"extra":{"a":1}}"#) == .confirmed, "other keys beside it are fine")
        #expect(reply(StubBodies.dataDomeBlock) == .refused(CP_ACTION_NOT_SENT), "the JSON challenge: not sent")
        #expect(reply(Self.challengeHtml) == .refused(CP_ACTION_NOT_SENT), "the page: not sent")
        for unexpected in ["{}", Self.errorJSON, Self.html, "", #"{"success":false}"#, #"{"success":"true"}"#,
                           #"{"success":true,"error":"x"}"#, "[]"] {
            #expect(reply(unexpected) == .uncertain(CP_ACTION_UNCERTAIN), "\(unexpected): delivery unknown")
        }
        #expect(reply(nil) == .uncertain(CP_ACTION_UNCERTAIN))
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

    @Test func aJoinWithTheSuccessShapeFinishes() async throws {
        let (h, row) = try await Self.join(Self.success, after: StubActionBodies.waiting)
        defer { h.cleanup() }
        #expect(row.outcome == "finished", "\(row.note)")
        #expect(await h.runtime.runRecord != nil)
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
    @Test(arguments: ["{}", "error", "html"]) func anUnexpectedJoinReplyIsSettledByTheReRead(_ which: String) async throws {
        let body = which == "{}" ? "{}" : which == "error" ? Self.errorJSON : Self.html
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

    @Test func aLeaveWithTheSuccessShapeFinishes() async throws {
        let (h, row) = try await Self.leave(Self.success, after: StubBodies.idle)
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

    @Test(arguments: ["{}", "error", "html"]) func anUnexpectedLeaveReplyIsSettledByTheReRead(_ which: String) async throws {
        let body = which == "{}" ? "{}" : which == "error" ? Self.errorJSON : Self.html
        let (h, row) = try await Self.leave(body, after: StubBodies.idle)
        defer { h.cleanup() }
        #expect(row.outcome == "finished", "out of line: the leave landed: \(row.note)")
        let (h2, row2) = try await Self.leave(body, after: StubActionBodies.waiting)
        defer { h2.cleanup() }
        #expect(row2.outcome == "failed" && row2.note == ActionNotes.uncertain)
    }
}
