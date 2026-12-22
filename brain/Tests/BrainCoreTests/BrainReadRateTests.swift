import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-54: a run's charging numbers were read every 150 s or 180 s in production (50 and 51 times in
/// one charge), never on a fake clock. The run's reads start 30 s apart, but the numbers' pace was
/// timed after ChargePoint's reply to the read before them: a reply a little faster than the one five
/// reads back made the pace look not yet over, and the read waited one more. And the cadence check:
/// the exact calls of two hours, so a change to any request rate fails here.
@Suite struct BrainReadRateTests {
    typealias R = BrainLiveReadsTests

    /// ChargePoint's reply times to `user_status`, in turn, in seconds: uneven, as in production.
    static let latencies: [TimeInterval] = [0.62, 0.31, 0.48, 0.95, 0.27, 0.55, 0.38, 1.56, 0.41, 0.33, 0.7, 0.29, 0.5]

    /// `body` for every `user_status`, each after its own wait.
    static func answer(_ h: RuntimeHarness, _ body: String, latencies: [TimeInterval] = latencies) {
        let turn = Turn()
        h.stub.respond(.userStatus) { [clock = h.clock] _ in
            clock.advance(latencies[turn.next() % latencies.count])
            return .http(200, body: body)
        }
    }

    final class Turn: @unchecked Sendable {
        private let lock = NSLock()
        private var n = -1
        func next() -> Int { lock.withLock { n += 1; return n } }
    }

    static func gaps(_ times: [Date]) -> [TimeInterval] {
        zip(times, times.dropFirst()).map { $1.timeIntervalSince($0) }
    }

    static func charging(_ latencies: [TimeInterval] = latencies) async throws -> (RuntimeHarness, CallTimes) {
        let h = try await BrainRunPushTests.phoneRun(runCadence: .production)
        R.RisingDetail().install(on: h.stub)
        answer(h, R.chargingInLine, latencies: latencies)
        await h.runFor(31)
        return (h, CallTimes(h))
    }

    // MARK: - The charging numbers

    @Test func theNumbersAreReadEvery150SecondsWhateverChargePointsReplyTimes() async throws {
        let (h, times) = try await Self.charging()
        defer { h.cleanup() }
        await h.runFor(2 * 3600)
        let gaps = Self.gaps(times.times(.chargingDetail))
        let spread = 1.56 - 0.27
        #expect(gaps.allSatisfy { abs($0 - 150) <= spread + 0.01 }, "150 s, give or take the replies: \(gaps)")
        let average = gaps.reduce(0, +) / Double(gaps.count)
        #expect(abs(average - 150) < 0.1, "\(average)")
    }

    /// Never more often than approved: over any stretch, `n` gaps take `n` paces, less only the
    /// difference of two replies' times (which never adds up).
    @Test func theNumbersAreNeverReadMoreOftenThanThePace() async throws {
        let (h, times) = try await Self.charging()
        defer { h.cleanup() }
        await h.runFor(4 * 3600)
        let reads = times.times(.chargingDetail)
        for first in reads.indices {
            for last in reads.indices where last > first {
                let took = reads[last].timeIntervalSince(reads[first])
                #expect(took >= Double(last - first) * LiveReadPolicy.chargingDetailEvery - 1.3)
            }
            let hour = reads.filter { $0 >= reads[first] && $0 < reads[first] + 3600 - 1.3 }
            #expect(hour.count <= 24, "at most 24 an hour")
        }
    }

    /// A reply slower than `paceSlack` (a wait at the gate, a sign-in) is timed from its end, as before:
    /// the next read is never close behind it.
    @Test func aVerySlowReplyNeverBringsTheNextReadCloser() async throws {
        let (h, times) = try await Self.charging([0.4, 0.4, 0.4, 0.4, 0.4, 20])
        defer { h.cleanup() }
        await h.runFor(2 * 3600)
        let gaps = Self.gaps(times.times(.chargingDetail))
        #expect(gaps.allSatisfy { $0 >= 150 - LiveReadPolicy.paceSlack }, "\(gaps)")
    }

    // MARK: - The place in line

    @Test func thePlaceInLineIsReadEvery300Seconds() async throws {
        let h = try await BrainRunPushTests.phoneRun(runCadence: .production)
        defer { h.cleanup() }
        Self.answer(h, StubActionBodies.waiting)
        await h.runFor(31)
        let times = CallTimes(h)
        await h.runFor(2 * 3600)
        let gaps = Self.gaps(times.times(.inlineStatus))
        #expect(gaps.count >= 22)
        #expect(gaps.allSatisfy { abs($0 - 300) <= 1.3 }, "\(gaps)")
    }

    // MARK: - The cadence check: every call of two hours

    static func twoHours(_ h: RuntimeHarness) async -> [String: Int] {
        let before = h.stub.requests.count
        await h.runFor(2 * 3600)
        return Dictionary(h.stub.requests.dropFirst(before).map { ("\($0.kind)", 1) }, uniquingKeysWith: +)
    }

    @Test func twoHoursOfChargingMakeExactlyTheseCalls() async throws {
        let (h, _) = try await Self.charging()
        defer { h.cleanup() }
        let calls = await Self.twoHours(h)
        #expect(calls == ["userStatus": 240, "chargingDetail": 48, "inlineStatus": 24, "profile": 4], "\(calls)")
    }

    static func chargingWithNoRun() async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.make()
        R.RisingDetail().install(on: h.stub)
        answer(h, R.chargingInLine)
        await h.runFor(31)
        return h
    }

    /// Charging with no run. The map read, the numbers and the place all keep a 300 s pace; timed from
    /// ChargePoint's replies the last two were late by turns (29 calls an hour before QA-54). On time
    /// they are 12 an hour each: the approved pace, 38 calls an hour with the profile's 2 (the
    /// coordinator's ruling on #311, 2026-12-22).
    @Test func twoHoursOfChargingWithNoRunMakeExactlyTheseCalls() async throws {
        let h = try await Self.chargingWithNoRun()
        defer { h.cleanup() }
        let calls = await Self.twoHours(h)
        #expect(calls == ["userStatus": 24, "chargingDetail": 24, "inlineStatus": 24, "profile": 4], "\(calls)")
    }

    /// The plug counts (the public map) keep their pace timed from the reply: 22, not 24 (QA-54 left
    /// that rate as it was).
    @Test func twoHoursInLineMakeExactlyTheseCalls() async throws {
        let h = try await BrainRunPushTests.phoneRun(runCadence: .production)
        defer { h.cleanup() }
        Self.answer(h, StubActionBodies.waiting)
        await h.runFor(31)
        let calls = await Self.twoHours(h)
        #expect(calls == ["userStatus": 240, "inlineStatus": 24, "stations": 22, "profile": 4], "\(calls)")
    }

    @Test func twoIdleHoursMakeExactlyTheseCalls() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        Self.answer(h, StubBodies.idle)
        await h.runFor(31)
        let calls = await Self.twoHours(h)
        #expect(calls == ["userStatus": 24, "profile": 4], "\(calls)")
    }
}
