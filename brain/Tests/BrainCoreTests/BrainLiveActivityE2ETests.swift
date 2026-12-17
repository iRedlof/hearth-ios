import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// The Live Activity the brain drives, end to end on the fake ChargePoint (`FakeLine`) and the
/// manual clock, through the runtime's own loop (`tick`), its phone commands and the stub APNs:
/// join → in line #5 → #3 → #1 → offer → snooze → snoozed → back in line → offer → accept →
/// held → plug in → charging (the numbers moving over several readings) → done, the run's end.
///
/// Every Live Activity push is decoded as ActivityKit decodes it and checked against what the
/// fake ChargePoint showed when the brain read it; each visible change must arrive within its
/// bound (`LiveE2EBound`); nothing older may follow something newer; every step the phone should
/// show appears, in order; one end closes it; priority 10 for a visible change, 5 only for a
/// "Checked"-only refresh or, while charging, a change of the session's numbers alone (0.3.15).
@Suite struct BrainLiveActivityE2ETests {
    enum StartPath: String, CaseIterable, Sendable {
        /// The phone joined from the app, with its own activity (it sends the activity's token).
        case phoneActivity
        /// The phone joined from its widget (the app in the background): the brain starts the
        /// activity by push, and the phone sends the new activity's token a moment later.
        case widgetPushToStart
    }

    @Test(arguments: StartPath.allCases)
    func theLiveActivityFollowsTheWholeRun(path: StartPath) async throws {
        let run = try await LiveE2ERun.make(path)
        defer { run.h.cleanup() }
        try await run.playTheWholeRun()

        let pushes = run.liveActivityPushes
        try run.expectEveryPushShowsWhatChargePointShowed(pushes)
        try run.expectOrderAndOneEnd(pushes, path: path)
        try run.expectPriorities(pushes)
        try run.expectEveryChangeInTime(pushes)
        try run.expectChargingNumbersMove(pushes)
        #expect(await run.h.runtime.runRecord == nil, "charging finished ends the run")
        // Told once that the charge is done (by the alert's id: its words are the alert's own).
        let alerts = run.stamped.filter { $0.push.pushType == "alert" }.compactMap { $0.push.headers["apns-collapse-id"] }
        #expect(alerts.filter { $0 == "cp.doneCharging" }.count == 1, "\(alerts)")
    }
}

/// How soon a change ChargePoint shows reaches the Live Activity: the brain's read interval for the
/// state (production's cadence, `RunCadence()`: a run at the option's 30 s, a snooze at the 60 s
/// floor, 0.3.25), plus the push path, which sends in the same step. Built from the brain's own
/// constants, so they move with the cadence.
enum LiveE2EBound {
    /// Production's run cadence, the one the E2E runs on.
    static let cadence = RunCadence()
    /// Snoozed during a run (and a queue with no run): a map read every `RunCadence.inLine` (60 s,
    /// never faster).
    static let inLine = cadence.inLine
    /// Waiting in line during a run (0.3.25, F-58): every `RunCadence.active` (30 s), as 0.3.20.
    static let runInLine = cadence.active
    /// Held at a charger or charging: every `RunCadence.active` (30 s).
    static let atCharger = cadence.active
    /// The place in line is read only when the waitlist state changes, else at most every
    /// `QueueReadPolicy.placeEvery` (an account-host call, ruling R13), at the next in-line read.
    /// So a move from #5 to #3 can take up to 5.5 min to show.
    static let place = QueueReadPolicy.placeEvery + runInLine
    /// The charging numbers: their own paced read during a run (`LiveReadPolicy.chargingDetailEvery`,
    /// 0.3.15), at the next charging read.
    static let chargingNumbers = LiveReadPolicy.chargingDetailEvery + atCharger
    /// A phone command's own push: in the same step as its re-read.
    static let command: TimeInterval = 0
    /// A snooze's end: the loop wakes for it (no read of its own).
    static let snoozeEnd: TimeInterval = 2
    /// The longest quiet spell during a run: a "Checked"-only refresh, at the next in-line read after
    /// `PushPolicy.refreshAfter`.
    static let quiet = PushPolicy.refreshAfter + inLine
}

/// One Live Activity push, with the manual clock's time it was sent and what the phone view said
/// then (its charging numbers, as the app's card draws them).
struct StampedPush {
    let push: SentPush
    let at: Date
    /// How many reads the fake line had answered when it was sent.
    let readsBefore: Int
    let charging: CpCharging?
    /// nil for an alert.
    let content: CpLiveContent?
}

/// A change the phone must be shown: from `at`, the first push that `shows` it, within `within`.
struct LiveMark {
    let label: String
    let at: Date
    let within: TimeInterval
    let shows: @Sendable (CpLiveContent) -> Bool
}

/// The harness, the fake line, the pushes sent so far and the marks, for one run.
final class LiveE2ERun: @unchecked Sendable {
    let h: RuntimeHarness
    let line: FakeLine
    let path: BrainLiveActivityE2ETests.StartPath
    private(set) var stamped: [StampedPush] = []
    private(set) var marks: [LiveMark] = []
    private var collected = 0
    private(set) var plugInAt: Date?

    static let site = BrainActionsTests.location.title
    /// How long the car charges.
    static let chargeSeconds: TimeInterval = 16 * 60

    private init(h: RuntimeHarness, line: FakeLine, path: BrainLiveActivityE2ETests.StartPath) {
        self.h = h
        self.line = line
        self.path = path
    }

    static func make(_ path: BrainLiveActivityE2ETests.StartPath) async throws -> LiveE2ERun {
        let clock = ManualClock(t0)
        let line = FakeLine(clock: clock)
        let stub = StubChargePoint()
        line.install(on: stub)
        let h = try await RuntimeHarness.auto(acceptMode: .lastTwoMinutes, run: false, stub: stub,
                                              runCadence: LiveE2EBound.cadence, clock: clock)
        let device = path == .phoneActivity ? PushFixtures.device(activities: [PushFixtures.activity])
                                            : PushFixtures.device()
        try await h.setUpPushes([device])
        return LiveE2ERun(h: h, line: line, path: path)
    }

    var liveActivityPushes: [StampedPush] { stamped.filter { $0.push.pushType == "liveactivity" } }

    // MARK: - The run

    func playTheWholeRun() async throws {
        // Join: in line at #5.
        line.move { $0.position = 5 }
        mark("in line #5", within: LiveE2EBound.command) { $0.phase == .inLine && $0.place == 5 }
        let join = try await h.phoneCommand(.join, via: path == .widgetPushToStart ? .widget : nil)
        #expect(join.outcome == "finished", "\(join.note)")
        await collect()
        if path == .widgetPushToStart { try await phoneSendsItsActivityToken() }
        await drive(200)

        try await moveUpTheLine()
        try await offerThenSnooze()
        await snoozeEndsAndBackInLine()
        try await offerThenAccept()
        await plugInAndCharge()
        await done()
    }

    private func moveUpTheLine() async throws {
        line.move { $0.position = 3 }
        mark("in line #3", within: LiveE2EBound.place) { $0.phase == .inLine && $0.place == 3 }
        await drive(400)
        line.move { $0.position = 1 }
        mark("in line #1", within: LiveE2EBound.place) { $0.phase == .inLine && $0.place == 1 }
        // Long enough at #1 for it to show and then for a "Checked"-only refresh
        // (`PushPolicy.refreshAfter`); the odd 73 s puts the next change between two map reads,
        // so its bound is measured from a moment the brain did not happen to be reading.
        await drive(LiveE2EBound.place + PushPolicy.refreshAfter + 73)
    }

    private func offerThenSnooze() async throws {
        let start = line.nowSeconds
        let deadline = start + 600
        line.move { $0.step = .offer(start: start - 60, deadline: deadline, token: "T0K3N-1") }
        mark("offer 1", within: LiveE2EBound.runInLine) {
            $0.phase == .offer && $0.deadline == Self.date(deadline) && $0.snoozesLeft == 1
        }
        await drive(120)
        mark("snoozed", within: LiveE2EBound.command) { $0.phase == .snoozed }
        let snooze = try await h.phoneCommand(.snooze, minutes: 10)
        #expect(snooze.outcome == "finished", "\(snooze.note)")
        await collect()
    }

    private func snoozeEndsAndBackInLine() async {
        guard case .snoozed(_, let end) = line.now.step else {
            Issue.record("the snooze did not reach the fake line")
            return
        }
        mark("back in line", within: LiveE2EBound.snoozeEnd, from: Self.date(end)) {
            $0.phase == .inLine && $0.place == 1
        }
        await drive(Self.date(end).timeIntervalSince(h.clock.now()) + 90)
        // ChargePoint goes on saying PASS a while past the end (as live), then WAITING again.
        line.move { $0.step = .waiting }
        await drive(163)
    }

    private func offerThenAccept() async throws {
        let start = line.nowSeconds
        let deadline = start + 300
        line.move { $0.step = .offer(start: start - 60, deadline: deadline, token: "T0K3N-2") }
        mark("offer 2", within: LiveE2EBound.runInLine) {
            $0.phase == .offer && $0.deadline == Self.date(deadline) && $0.snoozesLeft == 0
        }
        // Into the reads near the deadline (`RunCadence.deadlineLead`), then the owner accepts.
        await drive(TimeInterval(deadline - start) - RunCadence.deadlineLead + 20)
        mark("held", within: LiveE2EBound.command) { $0.phase == .held }
        let accept = try await h.phoneCommand(.accept)
        #expect(accept.outcome == "finished", "\(accept.note)")
        await collect()
        await drive(311)
    }

    private func plugInAndCharge() async {
        let since = line.nowSeconds
        plugInAt = Self.date(since)
        line.move { $0.step = .charging(since: since, powerKw: 6.6) }
        mark("charging", within: LiveE2EBound.atCharger) { $0.phase == .charging && $0.kwh != nil }
        await drive(Self.chargeSeconds)
    }

    private func done() async {
        line.move { $0.step = .plugOut }
        mark("done", within: LiveE2EBound.atCharger) { $0.phase == .done }
        await drive(60)
        // After the run, nothing more.
        let sent = stamped.count
        await drive(15 * 60)
        #expect(stamped.count == sent, "nothing is pushed after the run's end")
    }

    /// The activity the brain started by push sends its token (the phone's own clock: now).
    private func phoneSendsItsActivityToken() async throws {
        #expect(liveActivityPushes.first?.push.event == "start", "a widget Join is started by push")
        try await h.runtime.pushes.register(PushDevice(
            deviceId: PushFixtures.deviceA, environment: .production, scope: PushFixtures.scope,
            alertToken: PushFixtures.alert, pushToStartToken: PushFixtures.start,
            activityTokens: [PushFixtures.activity], registeredAt: t0, activityStartedAt: h.clock.now()))
    }

    // MARK: - Driving

    /// Runs the loop as `run()` does for `seconds`, sending the push queue after every step as the
    /// production push loop does (it wakes on each enqueue), so no push is folded into a later one.
    func drive(_ seconds: TimeInterval, sourceLocation: SourceLocation = #_sourceLocation) async {
        let end = h.clock.now() + seconds
        for _ in 0..<100_000 {
            let wake = await h.runtime.tick()
            await collect()
            guard wake > h.clock.now() else {
                Issue.record("tick returned a wake time that is not in the future", sourceLocation: sourceLocation)
                return
            }
            guard wake < end else { h.clock.set(end); return }
            h.clock.set(wake)
        }
        Issue.record("drive did not reach its end", sourceLocation: sourceLocation)
    }

    /// Sends what is queued and stamps each new push with the clock's time.
    func collect() async {
        await h.runtime.pushes.drain()
        let sent = h.apns.sent
        guard sent.count > collected else { return }
        let now = h.clock.now()
        let charging = await h.runtime.phoneView(at: now)?.state.charging
        let reads = line.readCount
        for push in sent[collected...] {
            // Alerts carry no content state; a Live Activity push that fails to decode fails the checks.
            let content = push.aps["content-state"] == nil ? nil : try? push.contentState()
            stamped.append(StampedPush(push: push, at: now, readsBefore: reads, charging: charging, content: content))
        }
        collected = sent.count
    }

    private func mark(_ label: String, within: TimeInterval, from: Date? = nil,
                      shows: @escaping @Sendable (CpLiveContent) -> Bool) {
        marks.append(LiveMark(label: label, at: from ?? h.clock.now(), within: within, shows: shows))
    }

    static func date(_ seconds: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(seconds)) }
}
