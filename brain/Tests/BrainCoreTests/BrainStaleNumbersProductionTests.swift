import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-57 (production 0.3.33, 2026-12-18 UTC): a widget Join with Auto at 16:38, PENDING_PLUG_IN,
/// CHARGING from 17:17:25. From 17:17:26 to 18:56:55, 37 charging-detail reads in a row answered
/// HTTP 200 and logged "Charging detail: no numbers in the reply", every ~150 s, with no journal
/// line from the QA-45 watch and no stale sign-in. Only a 401 (18:57:25) and the normal sign-in
/// at 19:02:57 brought the numbers back.
///
/// Root cause: that log line means `cpChargingFrom` found no `charging_status` OR found one with an
/// `error`/`error_message`, OR the body was not a JSON object; the watch called the last two an
/// "error" reply and silently started its count again on each, so 37 identical replies never
/// reached 3. (QA-45's fixture, `{"charging_status":{"session_id":…}}`, does not log "no numbers".)
/// Now any 200 reply without numbers counts, and every reason the watch does not sign in is journaled.
@Suite struct BrainStaleNumbersProductionTests {
    typealias S = BrainStaleChargingSessionTests
    typealias R = BrainLiveReadsTests

    /// Every 200 body the brain logs as "no numbers in the reply".
    static let noNumbers: [String: String] = [
        "statusError": #"{"charging_status":{"session_id":\#(R.sessionId),"error_message":"Session not found"}}"#,
        "statusErrorNull": #"{"charging_status":{"session_id":\#(R.sessionId),"error_message":null}}"#,
        "rootError": #"{"error":{"code":401,"message":"unauthorized"}}"#,
        "notJson": "<html><body>Session expired</body></html>",
        "notAnObject": "[]",
        "noStatus": "{}",
    ]

    /// The words the journal's "empty ×N" line names each shape with.
    static let shapeWords: [String: String] = [
        "statusError": "an error in the reply: error_message in charging_status (text)",
        "statusErrorNull": "an error in the reply: error_message in charging_status (null)",
        "rootError": "an error in the reply: error in the reply (object, code 401)", "notJson": "not a JSON object",
        "notAnObject": "not a JSON object", "noStatus": "no charging_status",
    ]

    static func productionCharge(_ detail: S.Detail, admission: any SignInAdmission = OpenAdmission())
        async throws -> RuntimeHarness {
        let h = try await BrainRunPushTests.phoneRun(auto: true, runCadence: .production, admission: admission)
        detail.install(on: h.stub)
        // Accepted; waiting for the plug (PENDING_PLUG_IN), then CHARGING with the session id.
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 1800)))
        await h.runFor(600)
        h.stub.setDefault(.userStatus, .http(200, body: R.chargingInLine))
        return h
    }

    static func noNumbersLogged(_ h: RuntimeHarness) -> Int {
        h.logs.lines.filter { $0.contains("Charging detail: no numbers in the reply") }.count
    }

    @Test(arguments: ["statusError", "statusErrorNull", "rootError", "notJson", "notAnObject", "noStatus"])
    func theProductionSequenceSignsInOnceAtTheFourthEmptyRead(_ shape: String) async throws {
        let body = try #require(Self.noNumbers[shape])
        let detail = S.Detail()
        detail.set(.reply(200, body))
        let h = try await Self.productionCharge(detail)
        defer { h.cleanup() }
        let logins = h.stub.count(.login)
        await S.untilDetailReads(h, 3)
        let afterThree = h.stub.count(.login) - logins
        #expect(afterThree == 0, "three empty replies within 7 min: not yet")
        let logged = Self.noNumbersLogged(h)
        #expect(logged == 3, "the production log line, once per read")
        await S.untilDetailReads(h, 4)
        let afterFour = h.stub.count(.login) - logins
        #expect(afterFour == 1, "7 min of 200s with no numbers: the one sign-in")
        detail.set(.numbers(10.17))
        await S.untilDetailReads(h, 5)
        await h.runFor(10)
        let kwh = try await S.lastLiveContent(h).kwh
        #expect(kwh == 10.17, "the numbers reach the Live Activity")
        await h.runFor(2 * 3600)
        let total = h.stub.count(.login) - logins
        #expect(total == 1, "and only one")
        let outcomes = await S.watchLines(h).map { $0.outcome ?? "" }
        #expect(outcomes == ["empty", "stale", "signedIn", "back"], "\(outcomes)")
        let note = await S.watchLines(h).first?.note
        let words = try #require(Self.shapeWords[shape])
        #expect(note == "Charging numbers empty ×4 (\(words))", "\(note ?? "none")")
    }

    /// Review 3: the same replies go on after the one sign-in, for 2 h: still exactly one sign-in,
    /// and every surface says the numbers are unavailable.
    @Test(arguments: ["statusError", "noStatus"])
    func stillEmptyForTwoHoursAfterTheOneSignIn(_ shape: String) async throws {
        let body = try #require(Self.noNumbers[shape])
        let detail = S.Detail()
        detail.set(.reply(200, body))
        let h = try await Self.productionCharge(detail)
        defer { h.cleanup() }
        let logins = h.stub.count(.login)
        await S.untilDetailReads(h, 4)
        await h.runFor(2 * 3600)
        let total = h.stub.count(.login) - logins
        #expect(total == 1, "exactly one sign-in in all")
        let shown = try await S.unavailableShown(h)
        #expect(shown, "the honest line")
        let line = try await S.lastLiveContent(h).portNote?.text
        #expect(line == StaleNumbersPolicy.unavailableLine, "on the Live Activity too")
        let outcomes = await S.watchLines(h).map { $0.outcome ?? "" }
        #expect(outcomes == ["empty", "stale", "signedIn", "unavailable"], "\(outcomes)")
    }

    // MARK: - DataDome (review 1)

    /// DataDome's challenge sent with HTTP 200 is a block, never an empty reply: no stale sign-in
    /// while DataDome challenges us; the side read's back-off holds it, and the journal says so.
    @Test(arguments: ["json", "html"]) func aDataDomeChallengeWith200IsABlockNotAnEmptyReply(_ form: String) async throws {
        let body = form == "json" ? StubBodies.dataDomeBlock
            : #"<html><script src="https://ct.captcha-delivery.com/c.js"></script></html>"#
        let detail = S.Detail()
        detail.set(.reply(200, body))
        let h = try await Self.productionCharge(detail)
        defer { h.cleanup() }
        let logins = h.stub.count(.login)
        let reads = h.stub.count(.chargingDetail)
        await h.runFor(3600)
        let signIns = h.stub.count(.login) - logins
        #expect(signIns == 0, "never a sign-in while DataDome challenges")
        let detailReads = h.stub.count(.chargingDetail) - reads
        #expect(detailReads >= 1 && detailReads <= 4, "backing off (10, 20, 40 min), not every 150 s: \(detailReads)")
        let blockedLogged = h.logs.lines.contains { $0.contains("charging detail: blocked by DataDome") }
        #expect(blockedLogged)
        let notes = await S.watchLines(h).map { $0.note ?? "" }
        let told = notes.contains("Charging detail blocked by DataDome; not counted")
        #expect(told, "\(notes)")
        let counted = notes.contains { $0.hasPrefix("Charging numbers empty") }
        #expect(!counted)
    }

    @Test func classifyNeverCountsADataDomeBody() {
        let blocked = StaleNumbersPolicy.classify(StubBodies.dataDomeBlock)
        #expect(blocked == .dataDome)
    }

    // MARK: - Another session's reply (review 7)

    /// A reply naming another session (its `charging_status.session_id`) is not this session's: it
    /// neither counts nor starts the count again. One with no session id is this session's.
    @Test func anotherSessionsReplyNeitherCountsNorResets() async throws {
        let detail = S.Detail()
        let h = try await S.charging(detail)
        defer { h.cleanup() }
        let logins = h.stub.count(.login)
        await S.untilDetailReads(h, 2)
        let other = #"{"charging_status":{"session_id":111,"power_kw":6.6,"energy_kwh":3,"session_time":60000}}"#
        detail.next(.reply(200, other))
        await S.untilDetailReads(h, 3)
        await S.untilDetailReads(h, 5)
        let signIns = h.stub.count(.login) - logins
        #expect(signIns == 1, "reads 1, 2, 4 and 5 are this session's empty replies: the one sign-in")
        let notes = await S.watchLines(h).map { $0.note ?? "" }
        #expect(notes.contains("Charging detail names another session; not counted"), "\(notes)")
    }

    // MARK: - Never silent

    /// A failed read in a spell starts the count again, and says so.
    @Test func aFailedReadInASpellIsJournaled() async throws {
        let detail = S.Detail()
        let h = try await S.charging(detail)
        defer { h.cleanup() }
        await S.untilDetailReads(h, 2)
        detail.next(.reply(500, "{}"))
        await S.untilDetailReads(h, 3)
        let notes = await S.watchLines(h).map { $0.note ?? "" }
        let told = notes.contains("Charging numbers count started again (the detail read failed)")
        #expect(told, "\(notes)")
    }

    /// A stale trigger met inside an owner's act waits for the loop's next read, and says so.
    @Test func aStaleTriggerInsideAnActIsJournaled() async throws {
        let detail = S.Detail()
        let h = try await S.charging(detail)
        defer { h.cleanup() }
        await S.untilDetailReads(h, 3)
        let identity = try #require(await h.runtime.auto.lastIdentity)
        h.clock.advance(140)
        let logins = h.stub.count(.login)
        await GateAct.$current.withValue(GateAct(kind: .stop)) {
            await CpLane.working(CpLane.of(.stop)) {
                await h.runtime.watchChargingNumbers(S.emptyDetail, sessionId: R.sessionId, identity: identity)
            }
        }
        let during = h.stub.count(.login) - logins
        #expect(during == 0, "no sign-in inside the act")
        let notes = await S.watchLines(h).map { $0.note ?? "" }
        let told = notes.contains("Session stale; not signing in now (an owner action is running); once when allowed")
        #expect(told, "\(notes)")
    }

    /// Each different reason it cannot sign in is journaled, not only the first of the spell.
    @Test func everyNewRefusalReasonIsJournaled() async throws {
        let admission = RefuseOnce()
        let detail = S.Detail()
        let h = try await S.charging(detail, admission: admission)
        defer { h.cleanup() }
        await h.runFor(31)
        for _ in 0..<(SignInPolicy.hourlyCap * 2) where h.stub.count(.login) < SignInPolicy.hourlyCap {
            _ = await h.runtime.lapse(.portal)
        }
        let capped = h.stub.count(.login) >= SignInPolicy.hourlyCap
        try #require(capped, "the hourly cap reached")
        let capStart = h.clock.now()
        await S.untilDetailReads(h, 6)
        await admission.arm(until: t0 + 3600 * 24)
        let end = capStart + SignInPolicy.capWindow + 200
        for _ in 0..<Int(SignInPolicy.capWindow / 30 + 60) where h.clock.now() < end { await h.runFor(30) }
        let reached = h.clock.now() >= end
        try #require(reached, "the cap window passed")
        let refused = await admission.refused
        #expect(refused == 1, "the gate refused it when asked")
        let held = await S.watchLines(h).filter { $0.outcome == "held" }.map { $0.note ?? "" }
        let cap = held.contains { $0.contains("hourly") }
        let gate = held.contains { $0.contains("no sign-in started") || $0.contains("held until") }
        #expect(cap && gate, "\(held)")
    }

    /// Review 2: reasons are remembered for the spell by what they say, not their clock time, so a
    /// hold whose end moves, or two reasons in turn, are each journaled once.
    @Test func alternatingReasonsAndMovingHoldsAreEachToldOnce() async throws {
        let clock = ManualClock(t0)
        let admission = AlternatingHold(clock: clock)
        let detail = S.Detail()
        let h = try await S.charging(detail, clock: clock, admission: admission)
        defer { h.cleanup() }
        let logins = h.stub.count(.login)
        await S.untilDetailReads(h, 12)
        let signIns = h.stub.count(.login) - logins
        #expect(signIns == 0)
        let asked = await admission.peeks
        #expect(asked >= 6, "asked on each empty reply past the threshold: \(asked)")
        let held = await S.watchLines(h).filter { $0.outcome == "held" }.map { $0.note ?? "" }
        #expect(held.count == 2, "one line per reason: \(held)")
    }
}

/// The gate's read-only answer alternates: a hold whose end moves with the clock, then "go" with
/// the real ask refused. Never lets a stale sign-in through.
actor AlternatingHold: SignInAdmission {
    private let clock: ManualClock
    private(set) var peeks = 0
    init(clock: ManualClock) { self.clock = clock }
    /// Goes until the stale watch first asks (the harness's own sign-in), then always refuses.
    func admitSignIn(account: AccountId, background: Bool) -> Date? { peeks == 0 ? nil : clock.now() + 3600 }
    func recordSignIn(account: AccountId, at: Date) {}
    func peekSignIn(account: AccountId, background: Bool) -> Date? {
        peeks += 1
        return peeks.isMultiple(of: 2) ? nil : clock.now() + 3600
    }
}
