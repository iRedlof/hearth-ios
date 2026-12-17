import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// The daily self-check of the phone's own record (0.3.26): intent runs that timed out or took over
/// 10 s are a P1, failed ones a P2, and phone data alone is never a P0. The phone's lines count on
/// the day of the phone's own time, so an upload the next morning still counts for its day.
@Suite struct DailyHealthPhoneTests {
    static func intent(_ outcome: String, ms: Int?, at seconds: TimeInterval) -> JournalEntry {
        JournalEntry(t: t0 + seconds, kind: .phone).with {
            $0.source = "phone"
            $0.phoneEvent = "intent"
            $0.name = "join"
            $0.outcome = outcome
            $0.ms = ms
            $0.phoneAt = t0 + seconds
        }
    }

    @Test func slowAndTimedOutIntentsAreP1AndFailedOnesP2() {
        let phone = [
            Self.intent("done", ms: 1200, at: 10),
            Self.intent("done", ms: 12_500, at: 20),
            Self.intent("timedOut", ms: 15_000, at: 30),
            Self.intent("failed", ms: 900, at: 40),
            Self.intent("cancelled", ms: nil, at: 50),
            Self.intent("cancelled", ms: 30_000, at: 60),
        ]
        let report = DailyHealth.report(day: DailyHealthTests.day, lines: phone, after: [], partial: false, at: t0 + 86_400,
                                        phone: phone)
        let metrics = try? #require(report.metrics.phone)
        #expect(metrics?.intents == 6 && metrics?.intentsSlow == 2 && metrics?.intentsTimedOut == 1)
        #expect(metrics?.intentsFailed == 1)
        #expect(report.findings.map(\.check) == ["phoneIntentsSlow", "phoneIntentsFailed"])
        #expect(report.findings.map(\.severity) == ["p1", "p2"])
        #expect(report.status == "p1")
    }

    @Test func phoneDataAloneIsNeverAP0() {
        let phone = (0..<200).map { Self.intent($0 % 2 == 0 ? "timedOut" : "failed", ms: 60_000, at: TimeInterval($0)) }
        let report = DailyHealth.report(day: DailyHealthTests.day, lines: phone, after: [], partial: false, at: t0 + 86_400,
                                        phone: phone)
        #expect(!report.findings.contains { $0.severity == "p0" })
        #expect(report.status == "p1")
    }

    @Test func aDayWithNoPhoneLinesHasNoPhoneMetrics() throws {
        let report = DailyHealth.report(day: DailyHealthTests.day, lines: [JournalEntry(t: t0, kind: .error)], after: [],
                                        partial: false, at: t0 + 86_400)
        #expect(report.metrics.phone == nil)
        let json = String(decoding: try JSONEncoder().encode(report.metrics), as: UTF8.self)
        #expect(!json.contains("phone"), "a kept report from before 0.3.26 reads the same")
    }

    /// In the runtime: a slow intent of 12-08 uploaded at 07:30 on 12-09 is in 12-08's check; one
    /// the phone stamped 12-07 is not.
    @Test func theMorningUploadCountsForThePhonesDay() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        h.runtime.journal.log(JournalEntry(t: t0 + 60, kind: .error).with { $0.note = "something on 12-08" })
        h.clock.set(t0 + 22.5 * 3600) // 07:30 on 12-09
        let received = h.clock.now()
        h.runtime.journal.log(JournalEntry.phone(CpPhoneDiagnostic(t: t0 + 600, kind: .intent, name: "join",
                                                                   outcome: "timedOut", ms: 15_000),
                                                 receivedAt: received))
        h.runtime.journal.log(JournalEntry.phone(CpPhoneDiagnostic(t: t0 - 86_400, kind: .intent, name: "leave",
                                                                   outcome: "failed", ms: 800),
                                                 receivedAt: received))
        await BrainSelfCheckTests.jump(h, to: BrainSelfCheckTests.checkTime)
        let report = try #require(await h.runtime.dailyHealth(of: t0))
        #expect(report.metrics.phone?.intents == 1 && report.metrics.phone?.intentsSlow == 1)
        #expect(report.findings.contains { $0.check == "phoneIntentsSlow" && $0.severity == "p1" })
        #expect(!report.findings.contains { $0.check == "phoneIntentsFailed" }, "12-07's is not 12-08's")
    }
}
