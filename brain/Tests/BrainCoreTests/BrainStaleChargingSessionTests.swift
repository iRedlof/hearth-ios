import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-45 (production 0.3.25, the owner's charge on 2026-12-17, UTC): from 19:53:49 to 21:45:21 all
/// 42 charging-detail reads answered HTTP 200 with no numbers ("Charging detail: no numbers in the
/// reply"). Only a driver-host 401 (21:47:43), an account-host 401 (21:50:16) and the sign-in at
/// 21:52:02 brought them back (10.81 kWh at 21:53:13): a stale session answering 200, for ~2 h.
///
/// The rule (`StaleNumbersPolicy`): 3 empty replies in a row, the first and the latest at least
/// 7 min apart, while CHARGING in a run, mean the session is stale. ONE sign-in for it, never
/// repeated, at most one such sign-in per account in 12 h (F-67), and only when a sign-in may start
/// now. Still empty after it: no more sign-ins, and every surface says "Charging numbers unavailable
/// from ChargePoint" instead of a blank. Each step is journaled.
@Suite struct BrainStaleChargingSessionTests {
    typealias R = BrainLiveReadsTests

    /// The detail with the session and no numbers (the shape the brain logged as "no numbers").
    static let emptyDetail = #"{"charging_status":{"session_id":\#(R.sessionId)}}"#

    /// The detail reply, switched by the test between reads.
    final class Detail: @unchecked Sendable {
        enum Mode { case empty, emptyObject, numbers(Double), reply(Int, String) }
        private let lock = NSLock()
        private var mode = Mode.empty
        private var once: Mode?
        func set(_ value: Mode) { lock.withLock { mode = value } }
        /// The next read only, then back to the mode.
        func next(_ value: Mode) { lock.withLock { once = value } }
        func install(on stub: StubChargePoint) {
            stub.respond(.chargingDetail) { [self] _ in
                let current = lock.withLock { () -> Mode in
                    defer { once = nil }
                    return once ?? mode
                }
                switch current {
                case .empty: return .http(200, body: BrainStaleChargingSessionTests.emptyDetail)
                case .emptyObject: return .http(200, body: "{}")
                case .numbers(let kwh): return .http(200, body: R.detail(kwh: kwh))
                case .reply(let code, let body): return .http(code, body: body)
                }
            }
        }
    }

    /// A phone run, charging, the detail answering `detail`.
    static func charging(_ detail: Detail, status: String = R.chargingInLine, clock: ManualClock? = nil,
                         admission: any SignInAdmission = OpenAdmission(),
                         phone: PushDevice = BrainRunPushTests.phone) async throws -> RuntimeHarness {
        let h = try await BrainRunPushTests.phoneRun([phone], clock: clock, admission: admission)
        detail.install(on: h.stub)
        h.stub.setDefault(.userStatus, .http(200, body: status))
        return h
    }

    /// Runs in 10 s steps until the detail has been read `reads` times in all.
    static func untilDetailReads(_ h: RuntimeHarness, _ reads: Int,
                                 sourceLocation: SourceLocation = #_sourceLocation) async {
        for _ in 0..<400 where h.stub.count(.chargingDetail) < reads { await h.runFor(10) }
        #expect(h.stub.count(.chargingDetail) >= reads, "detail reads", sourceLocation: sourceLocation)
    }

    static func watchLines(_ h: RuntimeHarness) async -> [JournalEntry] {
        await h.runtime.journal.flush()
        return await h.runtime.journal.entries(since: t0 - 86_400, limit: 20_000).entries
            .filter { $0.kind == .chargingNumbers }
    }

    static func unavailableShown(_ h: RuntimeHarness) async throws -> Bool {
        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        let line = view.display.portNote?.text.hasPrefix(StaleNumbersPolicy.unavailableLine) == true
        return view.chargingNumbersUnavailable && line
    }

    static func lastLiveContent(_ h: RuntimeHarness) async throws -> CpLiveContent {
        try #require(await R.liveUpdates(h).last).contentState()
    }

    // MARK: - Stale → exactly 1 sign-in → the numbers come back

    /// Reads land at +30, +180, +330, +480 s: the third empty reply is only 300 s after the first,
    /// under the 7 min the rule asks, so the fourth (450 s) makes the sign-in.
    @Test(arguments: [false, true]) func aStaleSpellSignsInOnceAndTheNumbersReachTheLiveActivity(
        emptyObject: Bool) async throws {
        let detail = Detail()
        detail.set(emptyObject ? .emptyObject : .empty)
        let h = try await Self.charging(detail)
        defer { h.cleanup() }
        let logins = h.stub.count(.login)
        await Self.untilDetailReads(h, 3)
        #expect(h.stub.count(.login) == logins, "three empty replies within 7 min: no sign-in yet")
        #expect(try await Self.unavailableShown(h), "said from the second (QA-181), whatever the sign-in does")
        await Self.untilDetailReads(h, 4)
        #expect(h.stub.count(.login) == logins + 1, "7 min of empty replies: one sign-in")
        // The next read goes on the new session, and ChargePoint answers with numbers.
        detail.set(.numbers(10.81))
        await Self.untilDetailReads(h, 5)
        let cookie = try #require(h.stub.requests(.chargingDetail).last?.cookie)
        #expect(cookie.contains(StubChargePoint.coulomb(2)), "read on the refreshed session")
        await h.runFor(10)
        #expect(try await Self.lastLiveContent(h).kwh == 10.81, "the numbers reach the Live Activity")
        #expect(try await !Self.unavailableShown(h))
        await h.runFor(3600)
        #expect(h.stub.count(.login) == logins + 1)
        let lines = await Self.watchLines(h)
        #expect(lines.map(\.outcome) == ["empty", "stale", "signedIn", "back"], "\(lines.map(\.note))")
        #expect(lines.first?.note == "Charging numbers empty ×4 (\(emptyObject ? "no charging_status" : "no numbers"))")
        #expect(lines.dropFirst().first?.note == "Session stale: signing in once")
        #expect(lines.last?.note == "Charging numbers back" && lines.last?.kwh == 10.81)
    }

    // MARK: - A second stale spell: no sign-in, the honest line

    @Test func aSecondStaleSpellInTheSameSessionSignsInNoMoreAndSaysSo() async throws {
        let detail = Detail()
        let h = try await Self.charging(detail)
        defer { h.cleanup() }
        let logins = h.stub.count(.login)
        await Self.untilDetailReads(h, 4)
        detail.set(.numbers(4))
        await Self.untilDetailReads(h, 5)
        #expect(h.stub.count(.login) == logins + 1)
        detail.set(.empty)
        await Self.untilDetailReads(h, 9)
        await h.runFor(10)
        #expect(h.stub.count(.login) == logins + 1, "never a second sign-in")
        #expect(try await Self.unavailableShown(h))
        let content = try await Self.lastLiveContent(h)
        #expect(content.phase == .charging)
        #expect(content.portNote?.text == StaleNumbersPolicy.unavailableLine, "the Live Activity says so")
        let phone = try #require(await h.runtime.snapshot().phone)
        #expect(phone.chargingNumbersUnavailable, "the snapshot's flag, for the widget and the dashboard")
        #expect(phone.display.portNote?.text == StaleNumbersPolicy.unavailableLine, "the card's line")
        await h.runFor(2 * 3600)
        #expect(h.stub.count(.login) == logins + 1, "two hours more: still one")
        let outcomes = await Self.watchLines(h).map(\.outcome)
        #expect(outcomes == ["empty", "stale", "signedIn", "back", "empty", "unavailable"], "\(outcomes)")
        #expect(await Self.watchLines(h).last?.note == "Still empty; not signing in again")
    }

    @Test func stillEmptyAfterTheSignInShowsTheLineAndSignsInNoMore() async throws {
        let detail = Detail()
        let h = try await Self.charging(detail)
        defer { h.cleanup() }
        let logins = h.stub.count(.login)
        await Self.untilDetailReads(h, 4)
        #expect(h.stub.count(.login) == logins + 1)
        await Self.untilDetailReads(h, 5)
        #expect(try await Self.unavailableShown(h), "still no numbers on the new session: still said")
        await Self.untilDetailReads(h, 8)
        await h.runFor(10)
        #expect(try await Self.unavailableShown(h), "7 min more of empty replies on the new session")
        #expect(try await Self.lastLiveContent(h).portNote?.text == StaleNumbersPolicy.unavailableLine)
        await h.runFor(3 * 3600)
        #expect(h.stub.count(.login) == logins + 1)
        #expect(await Self.watchLines(h).map(\.outcome) == ["empty", "stale", "signedIn", "unavailable"])
        detail.set(.numbers(12))
        await h.runFor(170)
        #expect(try await !Self.unavailableShown(h), "the numbers came back on their own: the line goes")
        #expect(try await Self.lastLiveContent(h).kwh == 12)
        #expect(await Self.watchLines(h).last?.outcome == "back")
    }

    // MARK: - Never outside CHARGING

    @Test func noCountingAndNoSignInWithoutARun() async throws {
        let phase = try PhoneStub.phase("charging")
        let stub = PhoneStub.stub(phase)
        stub.setDefault(.chargingDetail, .http(200, body: "{}"))
        let h = try await PhoneStub.prepare(phase, stub: stub, run: false)
        defer { h.cleanup() }
        let logins = stub.count(.login), reads = stub.count(.chargingDetail)
        await h.runFor(3 * 3600)
        #expect(stub.count(.chargingDetail) >= reads + 3, "the numbers were read, empty")
        #expect(stub.count(.login) == logins, "no run: never")
        #expect(await Self.watchLines(h).isEmpty)
    }

    static let finishing = #"{"user_status":{"charging":{"state":"in_use","sessionId":\#(R.sessionId)},"#
        + #""waitlist":{"state":{"state":"PENDING_PLUG_OUT","deviceId":16235001,"portNo":1},"#
        + #""stations":\#(StubAutoBodies.stations)}}}"#

    @Test func noCountingAndNoSignInWhileFinishingHeldOrInLine() async throws {
        let detail = Detail()
        let h = try await Self.charging(detail, status: Self.finishing)
        defer { h.cleanup() }
        let logins = h.stub.count(.login)
        await h.runFor(1800)
        #expect(h.stub.count(.chargingDetail) >= 3, "the numbers are read, finishing")
        let start = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: start, secondsLeft: 1800)))
        await h.runFor(900)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.pending))
        await h.runFor(900)
        #expect(h.stub.count(.login) == logins)
        #expect(await Self.watchLines(h).isEmpty)
        #expect(await h.runtime.phoneView(at: h.clock.now())?.chargingNumbersUnavailable != true)
    }

    // MARK: - What counts as empty

    /// Each interruption of the empty replies starts the count again: a non-200, a sign-in (here the
    /// 401 path's). Were they not, read 4 or 5 would sign in. (A 200 with an error body or one that
    /// is not JSON has no numbers either: it counts, QA-57, `BrainStaleNumbersProductionTests`.)
    @Test(arguments: ["500", "signIn401"])
    func anInterruptionStartsTheCountAgain(_ interruption: String) async throws {
        let detail = Detail()
        let h = try await Self.charging(detail)
        defer { h.cleanup() }
        await Self.untilDetailReads(h, 2)
        let logins = h.stub.count(.login)
        switch interruption {
        case "500": detail.next(.reply(500, "{}"))
        default:
            // The map host refuses the session: the 401 path signs in (and retries the read).
            h.stub.script(.userStatus, [.http(401, body: "{}")])
            await h.runFor(31)
            #expect(h.stub.count(.login) == logins + 1, "the 401's own sign-in")
        }
        await Self.untilDetailReads(h, 3)
        await Self.untilDetailReads(h, 5)
        let extra = interruption == "signIn401" ? 1 : 0
        #expect(h.stub.count(.login) == logins + extra, "the count started again: no stale sign-in")
        #expect(!(await Self.watchLines(h).map(\.outcome).contains("stale")))
        // The fresh count's first empty reply: read 3 after the 401's sign-in, read 4 otherwise.
        let trigger = interruption == "signIn401" ? 6 : 7
        await Self.untilDetailReads(h, trigger - 1)
        #expect(h.stub.count(.login) == logins + extra)
        await Self.untilDetailReads(h, trigger)
        #expect(h.stub.count(.login) == logins + extra + 1, "7 min of fresh empty replies: the sign-in")
    }

    /// QA-57: every 200 without numbers is empty, whatever it looks like; its shape is journaled.
    @Test func anyReplyWithoutNumbersIsEmptyAndItsShapeIsNamed() {
        typealias P = StaleNumbersPolicy
        #expect(P.classify(R.detail(kwh: 1)) == .numbers)
        #expect(P.classify(#"{"charging_status":{"session_id":1,"power_kw":0}}"#) == .numbers, "0 kW is a number")
        let shapes = ["{}": "no charging_status", Self.emptyDetail: "no numbers",
                      #"{"error":"busy"}"#: "an error in the reply: error in the reply (text)",
                      #"{"charging_status":{"error":"x"}}"#: "an error in the reply: error in charging_status (text)",
                      #"{"charging_status":{"error_message":null}}"#:
                          "an error in the reply: error_message in charging_status (null)",
                      "not json": "not a JSON object", "[]": "not a JSON object"]
        for (body, shape) in shapes {
            #expect(P.classify(body) == .empty, "\(body)")
            #expect(P.emptyShape(body) == shape, "\(body)")
        }
    }

    @Test func theHonestLineKeepsTheMoveByAndTheOtherPort() {
        let nbsp = "\u{00A0}"
        let note = StaleNumbersPolicy.unavailableNote(moveBy: "2:15 PM", otherPortInUse: true)
        #expect(note.text == "Charging numbers unavailable from ChargePoint · move\(nbsp)by\(nbsp)2:15\(nbsp)PM"
            + " · other\(nbsp)port\(nbsp)in\(nbsp)use")
        #expect(!note.slowed)
        #expect(StaleNumbersPolicy.unavailableNote(moveBy: nil, otherPortInUse: false).text
            == StaleNumbersPolicy.unavailableLine)
    }

    // MARK: - No secret in the journal

    @Test func theJournalHoldsNoSecret() async throws {
        let detail = Detail()
        let h = try await Self.charging(detail)
        defer { h.cleanup() }
        await Self.untilDetailReads(h, 4)
        detail.set(.numbers(3))
        await Self.untilDetailReads(h, 5)
        await h.runtime.journal.flush()
        #expect(await Self.watchLines(h).count >= 3)
        let dir = h.runtime.journal.directory
        let text = try FileManager.default.contentsOfDirectory(atPath: dir.path).map {
            try String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8)
        }.joined()
        for secret in [StubAccount.password, StubAccount.email, "SECRET", "coulomb_sess", "auth-session",
                       "datadome=", String(R.sessionId)] {
            #expect(!text.contains(secret), "the journal holds \(secret)")
        }
    }
}
