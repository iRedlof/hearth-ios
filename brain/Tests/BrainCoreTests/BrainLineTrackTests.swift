import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// Android's run lifecycle (`cpTrackPhase`) in the brain, end to end against the stub ChargePoint
/// and stub APNs: an unseen pass is spent, an offer or hold that ran out unanswered is told
/// ("Offer missed", "Hold missed"), and leaving the line ends the run with Android's end note
/// ("Out of the waitlist") once a second reading agrees. The notes go to the run's phone.
@Suite struct BrainLineTrackTests {
    static let otherDevice: Int64 = 13_104_611

    /// In line, `PASS`, the pass `lengthS` long and begun `ago` seconds before `now`.
    static func pass(now: Date, lengthS: Int, ago: Int = 10) -> String {
        let start = Int(now.timeIntervalSince1970) - ago
        return #"{"user_status":{"waitlist":{"state":{"state":"PASS","startTimeUTC":\#(start),"duration":\#(lengthS)},"#
            + #""stations":\#(StubAutoBodies.stations)}}}"#
    }

    private func alertTitles(_ h: RuntimeHarness) async -> [String] {
        await h.pushesSent().filter { $0.pushType == "alert" }
            .compactMap { ($0.aps["alert"] as? [String: Any])?["title"] as? String }
    }

    private func alertBodies(_ h: RuntimeHarness) async -> [String] {
        await h.pushesSent().filter { $0.pushType == "alert" }
            .compactMap { ($0.aps["alert"] as? [String: Any])?["body"] as? String }
    }

    /// The live case (2026-12-10): a hold replaced by a new offer before its deadline spends the
    /// session's pass (Android `cpPassedUnseen`), so the next hold is never snoozed: Drive now.
    @Test func aHoldReplacedByAnOfferSpendsThePassSoTheNextHoldIsNotSnoozed() async throws {
        let h = try await BrainRunPushTests.phoneRun(acceptMode: .rightAway, auto: true)
        defer { h.cleanup() }
        h.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: 1)))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(120)
        #expect(await h.runtime.runRecord?.run.snoozeUsed == false)

        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600,
                                                                             deviceId: Self.otherDevice)))
        await h.runFor(60)
        #expect(await h.runtime.runRecord?.run.snoozeUsed == true, "the unseen pass is spent")
        #expect(h.stub.count(.accept) == 1)

        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 600,
                                                                            deviceId: Self.otherDevice)))
        await h.runFor(700)
        #expect(h.stub.count(.snooze) == 0, "a snooze on a spent pass drops you from the line")
        let titles = await alertTitles(h)
        #expect(titles.contains { $0.hasPrefix("Drive now · ") }, "\(titles)")
    }

    /// A hold that ran out unanswered while you stay in line: "Hold missed", once.
    @Test func aHoldThatRanOutInLineIsToldOnce() async throws {
        let h = try await BrainRunPushTests.phoneRun(acceptMode: .rightAway, auto: true)
        defer { h.cleanup() }
        h.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: 0)))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 200)))
        await h.runFor(260)
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        await h.runFor(600)

        let titles = await alertTitles(h)
        #expect(titles.filter { $0 == "Hold missed" }.count == 1, "\(titles)")
        #expect(await alertBodies(h).contains { $0.hasPrefix("The hold ran out at ") && $0.hasSuffix(
            ". Check ChargePoint for where you are now.") })
        #expect(await h.runtime.runRecord != nil, "still in line: the run goes on")
    }

    /// An offer that came and went between readings, into ChargePoint's own 30-minute pass:
    /// "Offer missed", once, and the pass is spent.
    @Test func anOfferMissedBetweenReadingsIsToldOnce() async throws {
        let h = try await BrainRunPushTests.phoneRun(acceptMode: .rightAway, auto: true)
        defer { h.cleanup() }
        await h.runFor(60)
        h.stub.setDefault(.userStatus, .http(200, body: Self.pass(now: h.clock.now(), lengthS: 1800)))
        await h.runFor(600)

        let titles = await alertTitles(h)
        #expect(titles.filter { $0 == "Offer missed" }.count == 1, "\(titles)")
        #expect(await alertBodies(h).contains { $0.hasSuffix(
            "without an answer. ChargePoint kept your place on a pass, which uses your one snooze.") })
        #expect(await h.runtime.runRecord?.run.snoozeUsed == true)
    }

    /// Out of line on two readings in a row: the run ends with "Out of the waitlist". One reading
    /// out of line, then back in line, keeps it.
    @Test func leavingTheLineEndsTheRunWithAndroidsNote() async throws {
        let h = try await BrainRunPushTests.phoneRun(acceptMode: .rightAway, auto: true)
        defer { h.cleanup() }
        await h.runFor(60)
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        await h.runFor(120)
        #expect(await h.runtime.runRecord != nil, "one empty reading is not proof")
        #expect(await alertTitles(h).isEmpty)

        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(120)
        #expect(await h.runtime.runRecord == nil, "the run is over")
        #expect(await alertTitles(h) == ["Out of the waitlist"])
        #expect(await alertBodies(h) == ["ChargePoint no longer has you in line. Auto-run ended. Join again from the widget."])
        #expect(h.logs.lines.contains { $0.contains("Run ended: out of line (removed)") })
    }

    /// The pushes in an Auto run that charges: no end note, the run ends when charging finishes.
    @Test func aHoldThatEndsInChargingIsNoEndOfLine() async throws {
        let h = try await BrainRunPushTests.phoneRun(acceptMode: .rightAway, auto: true)
        defer { h.cleanup() }
        h.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: 1)))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(120)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.charging))
        await h.runFor(300)

        let titles = await alertTitles(h)
        #expect(!titles.contains("Out of the waitlist"), "\(titles)")
        #expect(!titles.contains("Hold missed"), "\(titles)")
        #expect(await h.runtime.runRecord != nil, "charging: the run goes on")
    }
}
