import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-55: the self-check flagged a 330 014 ms gap against a 330 s budget ("up to 330 s, budget 330 s"),
/// and the gap was only ChargePoint ending the session and the sign-in after it. QA-56: one odd reply
/// in the middle of a charge was journaled as the charge's end and counted as a second plug-in.
@Suite struct SelfCheckChargingTests {
    typealias T = DailyHealthTests
    typealias R = BrainLiveReadsTests

    static func detail(at seconds: TimeInterval) -> JournalEntry { T.call("chargingDetail", at: seconds) }
    static func refused(at seconds: TimeInterval) -> JournalEntry {
        T.call("userStatus", at: seconds, http: 401, outcome: "http")
    }
    static func signIn(at seconds: TimeInterval, _ outcome: String = "ok") -> JournalEntry {
        T.line(.signIn, at: seconds) { $0.outcome = outcome }
    }

    // MARK: - QA-55

    @Test func aFewMillisecondsOverIsNoBreach() {
        #expect(T.report([Self.detail(at: 0), Self.detail(at: 330.014)]).status == "ok")
        #expect(T.report([Self.detail(at: 0), Self.detail(at: 330.999)]).status == "ok", "whole seconds, as it is said")
        let over = T.report([Self.detail(at: 0), Self.detail(at: 331)])
        #expect(over.findings.map(\.text) == ["charging numbers went up to 331 s without a read (budget 330 s)"])
    }

    @Test func aRealGapIsAP2ThatSaysItsSeconds() throws {
        let r = T.report([Self.detail(at: 0), Self.detail(at: 340)])
        let finding = try #require(r.findings.first { $0.check == "chargingDetailCadence" })
        #expect(r.status == "p2" && finding.severity == "p2")
        #expect(finding.text.contains("340 s"))
    }

    /// Production, 2026-12-17: refused at 21:47:42Z, signed in at 21:52:02Z, read at 21:53:12Z.
    @Test func aGapAcrossARefusedSessionIsSaidButNeverTheDaysGrade() throws {
        let r = T.report([Self.detail(at: 0), Self.refused(at: 0.5), Self.signIn(at: 260), Self.detail(at: 340)])
        #expect(r.status == "ok")
        #expect(!r.findings.contains { $0.check == "chargingDetailCadence" })
        let finding = try #require(r.findings.first { $0.check == "chargingDetailSignIn" })
        #expect(finding.severity == DailyHealthFinding.external)
        #expect(finding.text == "charging numbers waited up to 340 s while ChargePoint had ended the session (expected)")
        #expect(r.metrics.chargingDetailSignInGapMs.max == 340_000)
        #expect(r.metrics.chargingDetailGapMs.count == 0, "it says nothing of the cadence")
    }

    @Test func aGapTheSignInDoesNotExplainIsStillAP2() {
        let noSignIn = [Self.detail(at: 0), Self.refused(at: 10), Self.signIn(at: 100, "failed"), Self.detail(at: 400)]
        #expect(T.report(noSignIn).findings.contains { $0.check == "chargingDetailCadence" }, "it never signed in")
        let slowAfter = [Self.detail(at: 0), Self.refused(at: 10), Self.signIn(at: 60), Self.detail(at: 400)]
        #expect(T.report(slowAfter).findings.contains { $0.check == "chargingDetailCadence" },
                "signed in, and still no read for 340 s: the brain's own")
        let late = [Self.detail(at: 0), Self.refused(at: 335), Self.signIn(at: 340), Self.detail(at: 345)]
        #expect(T.report(late).findings.contains { $0.check == "chargingDetailCadence" },
                "already overdue when ChargePoint refused: the brain's own")
        let slowSignIn = [Self.detail(at: 0), Self.refused(at: 10), Self.signIn(at: 350), Self.detail(at: 360)]
        #expect(T.report(slowSignIn).findings.contains { $0.check == "chargingDetailCadence" },
                "340 s to sign in again is not ChargePoint's")
        let before = [Self.refused(at: -20), Self.signIn(at: -10), Self.detail(at: 0), Self.detail(at: 340)]
        #expect(T.report(before).findings.contains { $0.check == "chargingDetailCadence" }, "a sign-in before the gap")
    }

    // MARK: - QA-56

    /// ChargePoint's `user_status` in the middle of a charge, the session named with no id: it does
    /// not map ("the last view is kept").
    static let odd = R.chargingInLine.replacingOccurrences(of: #""sessionId":\#(R.sessionId)"#, with: #""sessionId":0"#)
    /// The waitlist still CHARGING, the session's block left out.
    static let noSession = #"{"user_status":{"waitlist":{"state":{"state":"CHARGING","deviceId":16235001,"portNo":1},"#
        + #""stations":\#(StubAutoBodies.stations)}}}"#

    static func charging() async throws -> RuntimeHarness {
        let h = try await BrainRunPushTests.phoneRun()
        R.RisingDetail().install(on: h.stub)
        h.stub.setDefault(.userStatus, .http(200, body: R.chargingInLine))
        await h.runFor(61)
        return h
    }

    static func states(_ h: RuntimeHarness) async -> [JournalEntry] {
        await h.runtime.journal.flush()
        return await h.runtime.journal.entries(since: t0 - 60, limit: 5000).entries.filter { $0.kind == .state }
    }

    static func plugIns(_ h: RuntimeHarness) async throws -> Int {
        try #require(await h.runtime.dailyHealth(of: h.clock.now())).metrics.plugIns
    }

    @Test(arguments: [odd, noSession]) func oneOddReplyMidChargeIsNoEventAndNoPlugIn(_ body: String) async throws {
        let h = try await Self.charging()
        defer { h.cleanup() }
        let before = await Self.states(h)
        #expect(before.last?.charging == true)
        let alerts = await h.pushesSent().filter { $0.pushType == "alert" }.count
        h.stub.script(.userStatus, [.http(200, body: body)])
        await h.runFor(90)
        #expect(await Self.states(h) == before, "no state line for one odd reply")
        #expect(try await Self.plugIns(h) == 1)
        #expect(await h.pushesSent().filter { $0.pushType == "alert" }.count == alerts, "no alert")
        #expect(await h.runtime.runRecord != nil, "the run goes on")
    }

    @Test func twoRepliesInARowWithNoSessionAreTheChargesEnd() async throws {
        let h = try await Self.charging()
        defer { h.cleanup() }
        let before = await Self.states(h).count
        h.stub.script(.userStatus, [.http(200, body: Self.noSession), .http(200, body: Self.noSession)])
        await h.runFor(61)
        let new = await Self.states(h).dropFirst(before)
        #expect(new.first?.charging == false && new.first?.note == "charging ended")
    }

    /// A real end (out of line, or waiting to be unplugged) is journaled on its first reading.
    @Test func aRealEndIsJournaledAtOnce() async throws {
        let h = try await Self.charging()
        defer { h.cleanup() }
        let before = await Self.states(h).count
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(30)
        let new = await Self.states(h).dropFirst(before)
        #expect(new.first?.charging == false && new.first?.to == "NOT_QUEUED")
    }

    /// Lines an older brain wrote for the flap (12-17): still one plug-in.
    @Test func aFlapAlreadyInTheJournalIsOnePlugIn() {
        let r = T.report([T.call("userStatus", at: 0), T.call("userStatus", at: 30),
                          T.state("PENDING_PLUG_IN", "CHARGING", at: 31, charging: true),
                          T.state("CHARGING", "CHARGING", at: 600, charging: false),
                          T.state("CHARGING", "CHARGING", at: 631, charging: true)])
        #expect(r.metrics.plugIns == 1 && r.metrics.plugInDetectMs.count == 1)
        let again = T.report([T.state("PENDING_PLUG_IN", "CHARGING", at: 31, charging: true),
                              T.state("CHARGING", "NOT_QUEUED", at: 600, charging: false),
                              T.state("PENDING_PLUG_IN", "CHARGING", at: 900, charging: true)])
        #expect(again.metrics.plugIns == 2, "unplugged and plugged in again")
    }
}
