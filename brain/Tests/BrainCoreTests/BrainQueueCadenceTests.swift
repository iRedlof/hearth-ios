import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// 0.3.23: while the owner is in a ChargePoint queue the brain reads it often enough that the widget
/// and the Live Activity follow on their own, and no more: a queue with no run every 60 s (never
/// faster, whatever `active_read_seconds` says); a run at the option's 30 s as in 0.3.20 (0.3.25,
/// F-58), a snooze at 60 s; at most one read per 10 s and only in the last 2 min before an offer's
/// or hold's deadline. With no queue only the 5-min status read goes (no plug polling).
/// Fake clock and stub ChargePoint: nothing here reaches ChargePoint. Each test pins a cadence (it
/// fails if the cadence gets slower or faster) and the worst case per hour (it fails if the calls
/// exceed it), at production's options (30 s, 5 s, floored to 60 s and 10 s in line) or the
/// sandbox's (60 s, 10 s).
@Suite struct BrainQueueCadenceTests {
    static let hour: TimeInterval = 3600

    /// Production, a location saved, no run, the first reading in line taken: the boot read saw no
    /// queue (`RuntimeHarness.auto`), the read 5 min later `WAITING` (joined in ChargePoint's app).
    static func seenInLine(_ devices: [PushDevice] = []) async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.auto(run: false, runCadence: .production)
        if !devices.isEmpty { try await h.setUpPushes(devices) }
        await h.runFor(301)
        return h
    }

    /// The seconds between consecutive calls.
    static func gaps(_ times: [Date]) -> [Int] {
        zip(times, times.dropFirst()).map { Int($1.timeIntervalSince($0).rounded()) }
    }

    /// Every call the stub saw while `body` ran, by kind.
    static func calls(_ h: RuntimeHarness, during body: () async -> Void) async -> CallTimes {
        let times = CallTimes(h)
        await body()
        return times
    }

    // MARK: - No run, in line (joined in ChargePoint's own app: "seen, not owned")

    @Test func aQueueWithNoRunIsReadEvery60sInProduction() async throws {
        let h = try await Self.seenInLine()
        defer { h.cleanup() }
        let calls = await Self.calls(h) { await h.runFor(Self.hour) }

        let status = calls.times(.userStatus)
        #expect(Self.gaps(status).allSatisfy { $0 == 60 }, "every 60 s while in line, never faster: \(Self.gaps(status))")
        #expect((59...61).contains(status.count), "\(status.count) status reads")
        let place = calls.times(.inlineStatus)
        #expect(Self.gaps(place).allSatisfy { $0 == 300 }, "the place every 5 min: \(Self.gaps(place))")
        // The worst case per hour: 60 status + 12 place + 2 profile = 74, and nothing else.
        #expect(place.count <= 13)
        #expect(calls.times(.profile).count <= 3)
        #expect(calls.times(.stations).isEmpty, "no plug read with no run: plugs only when the owner asks")
        #expect(calls.times(.stationInfo).isEmpty && calls.times(.chargingDetail).isEmpty)
        #expect(calls.times(.login).isEmpty)
        #expect(calls.all.count <= 80, "\(calls.all.count) calls in the hour")
        #expect(h.stub.actionRequests.isEmpty, "seen, not owned: never acted on")
    }

    @Test func anOfferWithNoRunReachesTheWidgetWithin60s() async throws {
        let h = try await Self.seenInLine([PushFixtures.device(widget: PushFixtures.widget)])
        defer { h.cleanup() }
        await h.runFor(7) // mid-gap
        let before = await BrainWidgetPushTests.widgetPushes(h)
        let shown = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: shown, secondsLeft: 900)))
        let calls = await Self.calls(h) { await h.runFor(60) }

        let read = try #require(calls.times(.userStatus).first)
        #expect(read.timeIntervalSince(shown) <= 60, "the offer is read within 60 s")
        #expect(await BrainWidgetPushTests.widgetPushes(h) == before + 1, "and the widget is pushed at once")
        #expect(h.stub.actionRequests.isEmpty)
    }

    /// Without a run nothing acts on a deadline (Auto needs a run), so the near-deadline rate is not spent.
    @Test func aQueueWithNoRunTakesNoDeadlineRate() async throws {
        let h = try await Self.seenInLine()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 120)))
        let calls = await Self.calls(h) { await h.runFor(300) }
        let gaps = Self.gaps(calls.times(.userStatus))
        #expect(!gaps.isEmpty && gaps.allSatisfy { $0 == 60 }, "\(gaps)")
    }

    @Test func outOfTheQueueOnlyTheStatusIsReadEvery5Min() async throws {
        let h = try await Self.seenInLine()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(61) // the read that sees the queue left
        let calls = await Self.calls(h) { await h.runFor(2 * Self.hour) }

        let status = calls.times(.userStatus)
        #expect(Self.gaps(status).allSatisfy { $0 == 300 }, "back to every 5 min: \(Self.gaps(status))")
        #expect((23...25).contains(status.count))
        #expect(calls.times(.inlineStatus).isEmpty, "no place in line out of line")
        #expect(calls.times(.stations).isEmpty, "no idle plug polling")
        #expect(calls.times(.stationInfo).isEmpty && calls.times(.snoozeDetail).isEmpty)
        // The worst case: 12 status + 2 profile an hour.
        #expect(calls.all.count <= 2 * 14 + 2, "\(calls.all.count) calls in two hours")
    }

    /// The sandbox keeps its compiled rule: no read at all without a run, in line or not.
    @Test func theSandboxReadsNothingInLineWithNoRun() async throws {
        let h = try await SandboxRulesTests.sandbox("waiting-3")
        defer { h.cleanup() }
        let calls = await Self.calls(h) { await h.runFor(Self.hour) }
        #expect(calls.all.isEmpty, "\(calls.all.map(\.rawValue))")
    }

    // MARK: - A run

    /// 0.3.25 (F-58): a run in line is read at the option's 30 s, as production 0.3.20 ran it for
    /// weeks; the 60 s floor is for a queue with no run only.
    @Test func aRunInLineIsReadEvery30sWithinItsHour() async throws {
        let h = try await RuntimeHarness.auto(auto: false, runCadence: .production)
        defer { h.cleanup() }
        h.stub.setDefault(.stations, .http(200, body: LocationTests.nearby))
        await h.runFor(61)
        let calls = await Self.calls(h) { await h.runFor(Self.hour) }

        let status = calls.times(.userStatus)
        #expect(Self.gaps(status).allSatisfy { $0 == 30 }, "a run in line every 30 s: \(Self.gaps(status))")
        #expect((119...121).contains(status.count))
        let place = calls.times(.inlineStatus)
        #expect(Self.gaps(place).allSatisfy { $0 == 300 }, "the place every 5 min: \(Self.gaps(place))")
        // The worst case per hour, as 0.3.20: 120 status + 12 place + 12 plugs + 2 profile = 146.
        #expect(place.count <= 13)
        #expect(calls.times(.stations).count <= 13, "the run's plugs every 5 min")
        #expect(calls.times(.profile).count <= 3)
        #expect(calls.all.count <= 150, "\(calls.all.count) calls in the hour")
    }

    /// An offer in a production run reaches the widget and the Live Activity within 30 s.
    @Test func anOfferInAProductionRunIsSeenWithin30s() async throws {
        let h = try await BrainRunPushTests.phoneRun([BrainWidgetPlaceTests.phone], runCadence: .production)
        defer { h.cleanup() }
        await h.runFor(61) // just after a read: at 60 s the next would be 59 s away
        let widgets = await BrainWidgetPushTests.widgetPushes(h)
        let shown = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: shown, secondsLeft: 900)))
        let calls = await Self.calls(h) { await h.runFor(30) }

        let read = try #require(calls.times(.userStatus).first)
        #expect(read.timeIntervalSince(shown) <= 30, "the offer is read within 30 s")
        #expect(await BrainWidgetPushTests.widgetPushes(h) == widgets + 1, "the widget at once")
        let live = await h.pushesSent().last { $0.pushType == "liveactivity" }
        #expect(try live?.contentState().phase == .offer, "the Live Activity at once")
    }

    /// In line to charging: the first charging read within 30 s, and its numbers at once.
    @Test func aChargeAfterTheLineIsReadWithin30s() async throws {
        let h = try await RuntimeHarness.auto(auto: false, runCadence: .production)
        defer { h.cleanup() }
        await h.runFor(61 + 7) // mid-gap
        let started = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.charging))
        let calls = await Self.calls(h) { await h.runFor(30) }

        let read = try #require(calls.times(.userStatus).first)
        #expect(read.timeIntervalSince(started) <= 30, "the charge is read within 30 s")
        let detail = try #require(calls.times(.chargingDetail).first, "its numbers with that read")
        #expect(detail == read)
        let next = await Self.calls(h) { await h.runFor(120) }
        #expect(Self.gaps(next.times(.userStatus)).allSatisfy { $0 == 30 }, "charging every 30 s")
    }

    @Test func anOfferInARunIsReadEvery10sOnlyInItsLast2MinInProduction() async throws {
        let h = try await RuntimeHarness.auto(auto: false, runCadence: .production)
        defer { h.cleanup() }
        let start = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: start, secondsLeft: 600)))
        let calls = await Self.calls(h) { await h.runFor(Self.hour) }

        let status = calls.times(.userStatus)
        let window = status.filter { $0 >= start + 480 && $0 < start + 600 }
        #expect(Self.gaps(window).allSatisfy { $0 == 10 } && window.count == 12, "\(Self.gaps(window))")
        #expect(Self.gaps(status.filter { $0 < start + 480 }).allSatisfy { $0 == 30 }, "30 s before the window")
        #expect(Self.gaps(status).allSatisfy { $0 >= 10 }, "never more than one read per 10 s")
        // The worst case for an hour with one offer: 116 + 12 status, the place, the snoozes once.
        #expect(status.count <= 129, "\(status.count)")
        #expect(calls.times(.snoozeDetail).count <= 2)
        #expect(calls.all.count <= 160, "\(calls.all.count) calls in the hour")
    }

    /// A hold keeps the option's 30 s (the plug-in is seen within 30 s, 0.3.15), and its last 2 min
    /// are read every 10 s, never faster.
    @Test func aHoldInARunKeeps30sAndIsReadEvery10sOnlyInItsLast2Min() async throws {
        let h = try await RuntimeHarness.auto(auto: false, runCadence: .production)
        defer { h.cleanup() }
        let start = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: start, secondsLeft: 600)))
        let calls = await Self.calls(h) { await h.runFor(600) }

        let status = calls.times(.userStatus)
        let window = status.filter { $0 >= start + 480 && $0 < start + 600 }
        #expect(Self.gaps(window).allSatisfy { $0 == 10 } && window.count == 12, "\(Self.gaps(window))")
        #expect(Self.gaps(status.filter { $0 < start + 480 }).allSatisfy { $0 == 30 }, "\(Self.gaps(status))")
        #expect(Self.gaps(status).allSatisfy { $0 >= 10 })
    }

    /// The near-deadline reads are for an offer and a hold only (`cpNextReload`'s rule): a snooze's
    /// end (PASS) is waited out at the in-line period, with no 10 s reads in its last 2 min.
    @Test func aSnoozeInARunGetsNoNearDeadlineReads() async throws {
        let h = try await RuntimeHarness.auto(auto: false, runCadence: .production)
        defer { h.cleanup() }
        let start = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.snoozed(now: start, secondsLeft: 600)))
        let calls = await Self.calls(h) { await h.runFor(600) }

        let gaps = Self.gaps(calls.times(.userStatus))
        #expect(!gaps.isEmpty && gaps.allSatisfy { $0 == 60 }, "a snooze is read every 60 s to its end: \(gaps)")
    }

    /// A still-here prompt (DIB_PLUG_OUT) is at a charger (30 s), with no 10 s reads near its deadline.
    @Test func aStillHerePromptInARunGetsNoNearDeadlineReads() async throws {
        let h = try await RuntimeHarness.auto(auto: false, runCadence: .production)
        defer { h.cleanup() }
        let start = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.prompt(fault: false, now: start,
                                                                                 secondsLeft: 600)))
        let calls = await Self.calls(h) { await h.runFor(600) }

        let gaps = Self.gaps(calls.times(.userStatus))
        #expect(!gaps.isEmpty && gaps.allSatisfy { $0 == 30 }, "\(gaps)")
    }

    /// A map host that refuses the session while a queue with no run is read every 60 s: one
    /// sign-in per refusal, then the R15 back-off (10, 20 min) replaces the 60 s reads. No storm.
    @Test func aRefusedMapOnAQueueWithNoRunBacksOffInsteadOfReadingEveryMinute() async throws {
        let h = try await Self.seenInLine()
        defer { h.cleanup() }
        let signIns = h.stub.count(.login)
        h.stub.setDefault(.userStatus, .http(401, body: "{}"))
        let calls = await Self.calls(h) { await h.runFor(61) }
        #expect(calls.times(.login).count == 1, "one sign-in for the first refusal")
        #expect(calls.times(.userStatus).count == 2, "the read and its one retry")

        let hour = await Self.calls(h) { await h.runFor(Self.hour) }
        // The back-off: the next refused reads 10 and then 20 min on (not every 60 s), one sign-in each.
        #expect(hour.times(.login).count <= 2, "\(hour.times(.login).count) sign-ins")
        #expect(hour.times(.userStatus).count <= 4, "\(hour.times(.userStatus).count) status reads")
        #expect(Self.gaps(hour.times(.userStatus)).allSatisfy { $0 < 60 || $0 >= 600 }, "\(Self.gaps(hour.times(.userStatus)))")
        #expect(h.stub.count(.login) - signIns <= 3, "at most 3 sign-ins in 61 min of refusals")
        let health = await h.runtime.snapshot().health
        #expect(health != .blocked && health != .capped, "never pushed into the hourly cap: \(health)")
    }

    @Test func aSandboxRunIsReadEveryMinuteAndEvery10sNearADeadline() async throws {
        let h = try await SandboxRulesTests.sandbox("accept-pending", run: CpRun())
        defer { h.cleanup() }
        // The phase's offer runs out 1140 s after t0 (`PhoneStub.held`).
        let deadline = Date(timeIntervalSince1970: TimeInterval(PhoneStub.start + 1200))
        let calls = await Self.calls(h) { await h.runFor(Self.hour) }

        let status = calls.times(.userStatus)
        let window = status.filter { $0 >= deadline - 120 && $0 < deadline }
        #expect(Self.gaps(window).allSatisfy { $0 == 10 } && (11...12).contains(window.count), "\(Self.gaps(window))")
        #expect(Self.gaps(status.filter { $0 < deadline - 120 }).allSatisfy { $0 <= 60 }, "an offer seen within 60 s")
        #expect(Self.gaps(status.filter { $0 >= deadline }).allSatisfy { $0 <= 60 })
        #expect(Self.gaps(status).allSatisfy { $0 >= 10 })
        // The worst case for an hour with one offer: 58 + 12 status.
        #expect(status.count <= 71, "\(status.count)")
        #expect(calls.all.count <= 120, "\(calls.all.count) calls in the hour")
    }
}

extension CallTimes {
    /// Every call, in order.
    var all: [StubChargePoint.Kind] {
        StubChargePoint.Kind.allCases.flatMap { kind in times(kind).map { (kind, $0) } }
            .sorted { $0.1 < $1.1 }.map(\.0)
    }
}
