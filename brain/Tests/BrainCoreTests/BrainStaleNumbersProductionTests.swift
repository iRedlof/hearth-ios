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
        await GateAct.$current.withValue(GateAct(kind: .stop)) {
            await CpLane.working(CpLane.of(.stop)) {
                await h.runtime.watchChargingNumbers(S.emptyDetail, sessionId: R.sessionId, identity: identity)
            }
        }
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
        while h.stub.count(.login) < SignInPolicy.hourlyCap { _ = await h.runtime.lapse(.portal) }
        let capStart = h.clock.now()
        await S.untilDetailReads(h, 6)
        await admission.arm(until: t0 + 3600 * 24)
        while h.clock.now() < capStart + SignInPolicy.capWindow + 200 { await h.runFor(30) }
        let refused = await admission.refused
        #expect(refused == 1, "the gate refused it when asked")
        let held = await S.watchLines(h).filter { $0.outcome == "held" }.map { $0.note ?? "" }
        let cap = held.contains { $0.contains("hourly") }
        let gate = held.contains { $0.contains("no sign-in started") || $0.contains("held until") }
        #expect(cap && gate, "\(held)")
    }
}
