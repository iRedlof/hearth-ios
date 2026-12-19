import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-68: a join or leave 2xx was `.confirmed` whatever its body said (`cpClassifyActionReply`
/// takes any 2xx for actions other than accept/snooze/unsnooze), so DataDome's challenge sent with
/// 200, an explicit failure or an HTML page read as "Joined". Ruling F-87, a deny-list (no real
/// body has been captured; each reply's shape is now logged, keys and types, never a value):
/// - F-87a: a challenge body (`cpBodyIsDataDomeChallenge`) is NOT proof the action wasn't applied:
///   delivery unknown, settled by the re-read; it is recorded as a DataDome block and holds the gate;
/// - an explicit failure (`success: false`, or a meaningful `error`/`error_message`: a non-empty
///   string or object, true, a non-zero number; at the top level or one object down, unless
///   `success` is JSON true there) or a non-JSON body is delivery unknown, NOT a refusal;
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
                          #"{"success":"false"}"#, #"{"success":0}"#,
                          // F-87a: an empty or false error is no failure...
                          #"{"error":null}"#, #"{"error":""}"#, #"{"error":false}"#, #"{"error":{}}"#, #"{"error":0}"#,
                          #"{"error_message":null}"#, #"{"error":[]}"#, #"{"response":{"error":null}}"#,
                          // ...and with success JSON true, the error keys are ignored entirely.
                          #"{"success":true,"error":"x"}"#, #"{"success":true,"error":null}"#,
                          #"{"success":true,"error":""}"#, #"{"success":true,"error":false}"#,
                          #"{"response":{"success":true,"error":"x"}}"#,
                          // Arrays are ignored, at any level.
                          #"{"items":[{"success":false},{"error":"x"}]}"#] {
            #expect(reply(confirmed) == .confirmed, "\(confirmed): confirmed")
        }
        #expect(reply(nil) == .confirmed)
        for unknown in [StubBodies.dataDomeBlock, Self.challengeHtml, // F-87a: never "not sent"
                        #"{"success":false}"#, Self.errorJSON, #"{"error_message":"x"}"#, #"{"error":true}"#,
                        #"{"error":1}"#, #"{"error":{"code":1}}"#, #"{"response":{"error":"x"}}"#,
                        #"{"result":{"error_message":"x"}}"#, #"{"response":{"success":false}}"#,
                        Self.html, "not json"] {
            #expect(reply(unknown) == .uncertain(CP_ACTION_UNCERTAIN), "\(unknown): delivery unknown")
        }
    }

    /// F-87a: only known key names are logged; every other key is counted as `other×N`, so no
    /// ID-like key (or its value) can reach the log. At most 20 entries.
    @Test func theShapeLogsOnlyKnownKeysAndNoValue() {
        let shape = CpJoinLeaveReply.shape(Data(#"{"success":true,"queueId":"q-SECRET-42","acc_91XYZ":1,"response":{"error":null,"id_77":2}}"#.utf8))
        #expect(shape.contains("success:boolean") && shape.contains("response:object") && shape.contains("response.error:null"),
                "\(shape)")
        #expect(shape.contains("other×3"), "queueId, acc_91XYZ and response.id_77 are counted, not named: \(shape)")
        #expect(!shape.contains("queueId") && !shape.contains("acc_91XYZ") && !shape.contains("id_77"))
        #expect(!shape.contains("SECRET") && !shape.contains("42"))
        #expect(CpJoinLeaveReply.shape(Data(Self.html.utf8)).hasPrefix("not JSON"))
        let many = "{" + (0..<30).map { #""error\#($0)":1"# }.joined(separator: ",") + #","success":true,"error":null,"status":"ok","message":"m","result":true,"code":1,"data":{"success":true,"error":null,"status":1,"message":"x","result":1,"code":2,"ok":true,"errorId":3,"errorMessage":"y","error_message":"z"},"ok":true,"errorId":1,"errorMessage":"x","error_message":"y"}"#
        let capped = CpJoinLeaveReply.shape(Data(many.utf8))
        let named = capped.components(separatedBy: " ").filter { $0.contains(":") && $0 != "keys:" }
        #expect(named.count <= 20, "at most 20 entries: \(named.count)")
        #expect(capped.contains("other×30") || capped.contains("other×"), "\(capped)")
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

    /// F-87a: a challenge on a join's 2xx is no proof the join wasn't applied: delivery unknown,
    /// settled by the re-read (never "not sent"), and recorded as a DataDome block.
    @Test(arguments: ["json", "html"]) func aChallengedJoinIsSettledByTheReReadNeverNotSent(_ form: String) async throws {
        let body = form == "json" ? StubBodies.dataDomeBlock : Self.challengeHtml
        let (h, row) = try await Self.join(body, after: StubActionBodies.waiting)
        defer { h.cleanup() }
        #expect(row.outcome == "finished", "in line: the join landed: \(row.note)")
        let blocked = try h.events(kind: "callBlocked")
        #expect(blocked.contains { $0.contains("join") }, "recorded as a DataDome block: \(blocked)")
        let (h2, row2) = try await Self.join(body, after: StubBodies.idle)
        defer { h2.cleanup() }
        #expect(row2.outcome == "failed")
        #expect(row2.note == ActionNotes.uncertain, "unknown, never \"not sent\": \(row2.note)")
        #expect(await h2.runtime.runRecord == nil)
    }

    /// A runtime through a REAL production gate; the clock moves in 50 ms steps while the gate
    /// paces. `settle` answers the join's settling user_status read.
    static func gated(settle: StubChargePoint.Reply)
        async throws -> (RuntimeHarness, ChargePointGate, Task<Void, Never>, () -> Int) {
        let clock = ManualClock(t0)
        let gate = ChargePointGate(policy: .forRole(.production), book: GateBook(), clock: clock)
        let driver = Task {
            while !Task.isCancelled {
                if clock.sleeperCount > 0 { clock.advance(0.05) }
                try? await Task.sleep(nanoseconds: 1_000_000)
            }
        }
        let stub = StubChargePoint()
        let h = try await RuntimeHarness.auto(run: false, stub: stub,
                                              transport: gate.transport(stub.transport, account: harnessAccount),
                                              clock: clock, admission: gate)
        h.stub.setDefault(.join, .http(200, body: StubBodies.dataDomeBlock))
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle), settle])
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        let base = h.stub.requests.count
        return (h, gate, driver, { h.stub.requests.count - base })
    }

    /// F-87b on a REAL gate: an account-host challenge on a join holds the gate, and that SAME act
    /// keeps exactly ONE more call, its settling user_status read, during the hold. In line: the
    /// join is confirmed. Nothing else goes out for the rest of the hold.
    @Test func anAccountHostChallengeKeepsOneSettlingReadThatConfirmsTheJoin() async throws {
        let (h, gate, driver, sent) = try await Self.gated(settle: .http(200, body: StubActionBodies.waiting))
        defer { driver.cancel(); h.cleanup() }
        let statusBefore = h.stub.count(.userStatus)
        let row = try await h.command(.joinAuto)
        let held = await gate.ipHold != nil
        #expect(held, "the account host's 2xx challenge holds the gate")
        #expect(h.stub.count(.userStatus) - statusBefore == 2, "the preflight, then exactly ONE settling read")
        #expect(row.outcome == "finished", "in line: confirmed: \(row.note)")
        #expect(try h.events(kind: "callBlocked").contains { $0.contains("join") })
        let other = await admit(gate, GateFixture.b, background: true)
        #expect(other != nil, "another account's sign-in is held too")
        let calls = sent()
        await h.runFor(540) // the rest of the 10 min hold
        #expect(sent() == calls, "nothing more goes out in the hold: \(sent() - calls)")
        #expect(h.stub.count(.join) == 1, "the join is never re-sent")
    }

    /// F-87b: the settling read is challenged too: stop. "ChargePoint didn't confirm", and 0
    /// further calls for the rest of the hold (not the deferred fallback, not Auto).
    @Test func aChallengedSettlingReadStopsWithDidNotConfirm() async throws {
        let (h, gate, driver, sent) = try await Self.gated(settle: .http(200, body: StubBodies.dataDomeBlock))
        defer { driver.cancel(); h.cleanup() }
        let statusBefore = h.stub.count(.userStatus)
        let row = try await h.command(.joinAuto)
        let held = await gate.ipHold != nil
        #expect(held)
        #expect(h.stub.count(.userStatus) - statusBefore == 2, "the preflight, then exactly ONE settling read")
        #expect(row.outcome == "failed" && row.note == ActionNotes.uncertain, "didn't confirm: \(row.note)")
        let calls = sent()
        await h.runFor(540)
        #expect(sent() == calls, "0 further calls for the rest of the hold: \(sent() - calls)")
    }

    /// F-87a: the inline settling read could not reach ChargePoint: the existing deferred read
    /// with its retry takes over, so the view is never left stale.
    @Test func anUnreachableSettlingReadFallsBackToTheDeferredRetry() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        h.stub.setDefault(.join, .http(200, body: Self.errorJSON))
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle), .offline(.timedOut), .offline(.timedOut)])
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        let row = try await h.command(.join)
        #expect(row.outcome == "failed" && row.note == ActionNotes.uncertain, "\(row.note)")
        #expect(h.logs.lines.contains { $0.contains("retrying every") }, "the deferred read retries")
        let reads = h.stub.count(.userStatus)
        await h.runFor(30)
        #expect(h.stub.count(.userStatus) > reads, "read again")
        let after = await h.runtime.readingAfter
        #expect(after == nil, "the retry read: nothing left pending")
        let stale = await h.runtime.phoneView(at: h.clock.now())?.display.stale ?? true
        #expect(!stale, "the view is fresh again")
    }

    /// The confirmed path keeps 0.3.12's order: the row ends, THEN the re-read (no added wait).
    @Test(arguments: ["{}", #"{"success":true}"#]) func aConfirmedJoinsReReadStillFollowsTheRow(_ body: String) async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        h.stub.setDefault(.join, .http(200, body: body))
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        let seen = SeenAtReRead()
        let before = h.stub.count(.userStatus)
        let store = h.store, runtime = h.runtime
        await h.runtime.setAfterFinishHook { id in
            let rows = (try? await store.requests(filter: "all", limit: 500)) ?? []
            seen.keep(outcome: rows.first { $0.id == id }?.outcome, readingAfter: await runtime.readingAfter,
                      statusReads: h.stub.count(.userStatus))
        }
        let row = try await h.command(.join)
        #expect(row.outcome == "finished")
        #expect(seen.statusReads == before + 1, "only the preflight had read by the row's end")
        #expect(h.stub.count(.userStatus) == before + 2, "the re-read follows the row")
    }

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

    @Test func aChallengedLeaveIsSettledNeverNotSent() async throws {
        let (h, row) = try await Self.leave(StubBodies.dataDomeBlock, after: StubActionBodies.waiting)
        defer { h.cleanup() }
        #expect(row.outcome == "failed" && row.note == ActionNotes.uncertain, "still in line: unknown: \(row.note)")
        #expect(await h.runtime.runRecord != nil, "still in line: the run goes on")
        let (h2, row2) = try await Self.leave(StubBodies.dataDomeBlock, after: StubBodies.idle)
        defer { h2.cleanup() }
        #expect(row2.outcome == "finished", "out of line: the leave landed")
    }

    @Test(arguments: ["successFalse", "error", "html"]) func aFailedLeaveReplyIsSettledByTheReRead(_ which: String) async throws {
        let body = which == "successFalse" ? #"{"success":false}"# : which == "error" ? Self.errorJSON : Self.html
        let (h, row) = try await Self.leave(body, after: StubBodies.idle)
        defer { h.cleanup() }
        #expect(row.outcome == "finished", "out of line: the leave landed: \(row.note)")
        #expect(h.logs.lines.contains { $0.contains("account host · leave: settled by the re-read") })
        let (h2, row2) = try await Self.leave(body, after: StubActionBodies.waiting)
        defer { h2.cleanup() }
        #expect(row2.outcome == "failed" && row2.note == ActionNotes.uncertain)
    }
}
