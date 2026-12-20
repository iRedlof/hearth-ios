import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-42 (owner's charge, production 0.3.25, 2026-12-17): the Live Activity got "update sent ·
/// charging" only every ~10 min (16:16:43, 16:26:43, 16:36:44 local) while the numbers were read
/// every 150 s. The production journal shows why: from 15:55 the car drew 0.00 kW and ChargePoint's
/// kWh stayed at 22.602306 on every read, so nothing the Live Activity shows changed, and the only
/// pushes were the "Checked" refresh every `PushPolicy.refreshAfter`. Before that (13:48–15:55) a
/// push followed every kWh change. These pin the brain's side: a new number reaches the Live
/// Activity in the same step as the read that saw it, at priority 5 (Apple's budget), and flat
/// numbers send only the 10-min refresh. No ChargePoint call is added for either.
@Suite struct BrainChargingNumbersCadenceTests {
    typealias R = BrainLiveReadsTests

    /// The detail's kWh, set by the test between reads.
    final class Energy: @unchecked Sendable {
        private let lock = NSLock()
        private var kwh = 1.0
        func set(_ value: Double) { lock.withLock { kwh = value } }
        func install(on stub: StubChargePoint) {
            stub.respond(.chargingDetail) { [self] _ in
                let value = lock.withLock { kwh }
                return .http(200, body: R.detail(kwh: value, kw: value > 22 ? 0 : 6.6))
            }
        }
    }

    /// A phone run, charging, with `energy` behind the detail; the first charging reading taken.
    static func charging(_ energy: Energy) async throws -> (RuntimeHarness, CallTimes) {
        let h = try await BrainRunPushTests.phoneRun(runCadence: .production)
        energy.install(on: h.stub)
        let times = CallTimes(h)
        h.stub.setDefault(.userStatus, .http(200, body: R.chargingInLine))
        await h.runFor(31)
        _ = await R.liveUpdates(h)
        return (h, times)
    }

    /// Drives `seconds` in 10 s steps, draining the pushes as production's sender does, and returns
    /// each Live Activity update with when it was sent (by the manual clock).
    static func updates(_ h: RuntimeHarness, for seconds: Int, step: (Int) -> Void = { _ in })
        async throws -> [(at: Date, kwh: Double?, priority: String?)] {
        var seen = await R.liveUpdates(h).count
        var out: [(Date, Double?, String?)] = []
        for t in stride(from: 0, to: seconds, by: 10) {
            step(t)
            await h.runFor(10)
            let all = await R.liveUpdates(h)
            for push in all.dropFirst(seen) { out.append((h.clock.now(), try push.contentState().kwh, push.priority)) }
            seen = all.count
        }
        return out
    }

    /// ChargePoint moves the session's energy about every 5 min (production 2026-12-17: +0.47 kWh
    /// per 5 min at 5.65 kW). Each change reaches the Live Activity within one detail read of it
    /// (≤ `LiveReadPolicy.chargingDetailEvery`), at priority 5.
    @Test func aNumberThatChangesReachesTheLiveActivityWithinOneDetailRead() async throws {
        let energy = Energy()
        let (h, times) = try await Self.charging(energy)
        defer { h.cleanup() }
        let start = h.clock.now()
        var changes: [Date] = []
        let pushes = try await Self.updates(h, for: 1800) { t in
            guard t > 0, t % 300 == 0 else { return }
            energy.set(1.0 + Double(t / 300) * 0.47)
            changes.append(start + TimeInterval(t))
        }
        #expect(changes.count == 5)
        let detailReads = times.times(.chargingDetail)
        for change in changes {
            let read = try #require(detailReads.first { $0 >= change }, "a detail read after the change")
            #expect(read.timeIntervalSince(change) <= LiveReadPolicy.chargingDetailEvery + 30)
            let push = try #require(pushes.first { $0.at >= read }, "a push after the read that saw it")
            #expect(push.at.timeIntervalSince(read) <= 10, "pushed in the step that read it")
            #expect(push.at.timeIntervalSince(change) <= LiveReadPolicy.chargingDetailEvery + 40)
        }
        let kwhs = Set(pushes.compactMap(\.kwh))
        #expect(kwhs.count == 5, "each new number pushed once: \(pushes.map(\.kwh))")
        #expect(pushes.filter { $0.kwh != nil }.allSatisfy { $0.priority == "5" }, "routine numbers: priority 5")
        #expect(detailReads.count <= 1800 / Int(LiveReadPolicy.chargingDetailEvery) + 1, "no extra ChargePoint call")
    }

    /// QA-42's window: the car full at 0.00 kW and the kWh flat on every read. Nothing the owner sees
    /// changes, so only the "Checked" refresh goes, every `PushPolicy.refreshAfter` (10 min), at 5.
    /// 0.3.41 (F-66): once, after 5 min at 0 kW, the line turns "Not drawing power · 0 kW": that one
    /// visible change goes at 10, and the refreshes go on from it.
    @Test func flatNumbersSendOnlyTheTenMinuteCheckedRefresh() async throws {
        let energy = Energy()
        energy.set(22.602306)
        let (h, times) = try await Self.charging(energy)
        defer { h.cleanup() }
        let start = h.clock.now()
        let pushes = try await Self.updates(h, for: 2400)
        #expect(times.times(.chargingDetail).count >= 2400 / 180, "the numbers were still read every 150-180 s")
        #expect(pushes.count == 4, "only the refresh: \(pushes.map { Int($0.at.timeIntervalSince(start)) })")
        for (a, b) in zip(pushes, pushes.dropFirst()) {
            #expect(abs(b.at.timeIntervalSince(a.at) - PushPolicy.refreshAfter) <= 180)
        }
        #expect(pushes.filter { $0.priority == "10" }.count == 1, "F-66's one change: \(pushes.map(\.priority))")
        #expect(pushes.dropFirst().allSatisfy { $0.priority == "5" }, "then only the refreshes")
        #expect(PushPolicy.refreshAfter == 600, "pinned: the Checked-only refresh is every 10 min")
    }

    /// The flat window then a number moving again (the session ends, or the car draws again): the
    /// change goes at once, never held to the 10-min refresh.
    @Test func aChangeAfterAFlatSpellIsNotHeldToTheRefresh() async throws {
        let energy = Energy()
        energy.set(5)
        let (h, times) = try await Self.charging(energy)
        defer { h.cleanup() }
        _ = try await Self.updates(h, for: 400)
        let changed = h.clock.now()
        energy.set(5.47)
        let pushes = try await Self.updates(h, for: 300)
        let read = try #require(times.times(.chargingDetail).first { $0 >= changed })
        let push = try #require(pushes.first { $0.kwh == 5.47 })
        #expect(push.at.timeIntervalSince(read) <= 10)
        #expect(push.at.timeIntervalSince(changed) <= LiveReadPolicy.chargingDetailEvery + 40)
    }
}
