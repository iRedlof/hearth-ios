import Foundation
import XCTest
import HearthCoreTestSupport
@testable import HearthKit

/// Fix round 2 of Task 3: the decisions the app wires (fetch, verdict effects, brain-mode guard,
/// Live Activity guard) live here, so reverting any of them fails a test.
final class CpBrainSessionTests: XCTestCase {
    private typealias F = CpBrainFixture
    private let scope = CpBrainFixture.scope
    private let t0 = CpBrainFixture.t0
    private let running = #"{"state":"RUNNING","components":["http","zone"]}"#
    private let runningWithBrain = #"{"state":"RUNNING","components":["http","hearth_brain"]}"#
    private let starting = #"{"state":"NOT_RUNNING","components":["http","zone"]}"#

    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.withLock { lines.append(line) } }
        var all: [String] { lock.withLock { lines } }
    }

    private func armedPhoneStore() throws -> CpStateStore {
        let store = CpStateStore(directory: try CpStoreFixture.directory(self))
        _ = try store.bootstrap(legacy: CpLegacyState(session: CpStoreFixture.session, location: CpStoreFixture.location,
                                                      runWire: "1|0|0|7|0|||"), now: CpStoreFixture.now)
        return store
    }

    private func session(_ folder: URL, phone: CpStateStore? = nil, log: Log = Log()) -> CpBrainSession {
        let phone = phone
        return CpBrainSession(modes: F.modeStore(folder), views: F.viewStore(folder),
                              phoneStore: { guard let phone else { throw CocoaError(.fileNoSuchFile) }; return phone },
                              log: { log.add($0) }, reloadWidgets: {}, refreshApp: {}, syncLiveActivity: {}, markLiveActivityStale: {})
    }

    private func calls(probe: HaBrainProbe = .present, config: String? = nil,
                       snapshot: Result<Data, HaError>) -> CpBrainCalls {
        CpBrainCalls(probe: { probe }, configJson: { config ?? "" }, snapshotJson: { try snapshot.get() })
    }

    // MARK: - A: an answer without a view never drives the Live Activity

    func testAnAnswerWithNoViewMarksTheActivityStale() async throws {
        let folder = F.directory(self)
        let session = session(folder)
        _ = session.apply(probe: .present, scope: scope, now: t0)
        _ = await session.read(scope: scope, clock: { self.t0 }, calls: calls(snapshot: .success(try F.body(F.offered))))
        guard case .follow(_, let state) = cpLiveBrainStep(session.view(scope: scope), now: t0) else {
            return XCTFail("an offer is followed")
        }
        XCTAssertEqual(state, F.offered)

        // The brain moves to a phone view this Hearth cannot read (v2): the activity must not keep "#1".
        var phone = try XCTUnwrap(F.phoneJson(CpBrainPhoneView(state: F.offered, display: F.iPhoneDisplay(F.offered),
                                                               observedAt: t0)) as? [String: Any])
        phone["version"] = 2
        let later = t0.addingTimeInterval(60)
        _ = await session.read(scope: scope, clock: { later },
                               calls: calls(snapshot: .success(try F.brainBody(now: later, phone: phone))))
        XCTAssertNil(session.view(scope: scope)?.state)
        XCTAssertEqual(cpLiveBrainStep(session.view(scope: scope), now: later), .markStale)
        XCTAssertEqual(cpLiveBrainStep(nil, now: later), .markStale, "no answer at all")
    }

    func testAnUnreadableAnswerStopsTheOldOneDrivingTheActivity() async throws {
        let views = F.viewStore(F.directory(self))
        _ = await F.read(try F.body(F.offered), store: views, at: t0)
        _ = await F.read(Data("{}".utf8), store: views, at: t0.addingTimeInterval(30))
        let kept = try XCTUnwrap(views.current(scope: scope, since: nil))
        XCTAssertEqual(kept.failedAt, t0.addingTimeInterval(30))
        XCTAssertEqual(cpLiveBrainStep(kept, now: t0.addingTimeInterval(31)), .markStale)
    }

    func testTheLiveGuardFollowsOnlyAFreshAnswerWithAView() {
        let fresh = F.record(F.offered, receivedAt: t0)
        XCTAssertEqual(cpLiveBrainStep(fresh, now: t0.addingTimeInterval(60)), .follow(fresh, F.offered))
        XCTAssertEqual(cpLiveBrainStep(fresh, now: t0.addingTimeInterval(CpBrainViewRecord.liveFreshness + 1)), .markStale)
        XCTAssertEqual(cpLiveBrainStep(F.record(F.offered, receivedAt: t0, failedAt: t0.addingTimeInterval(1)),
                                       now: t0.addingTimeInterval(2)), .markStale)
        XCTAssertEqual(cpLiveBrainStep(F.record(nil, receivedAt: t0), now: t0), .markStale)
    }

    func testTheStaleOutcomesReadInDiagnostics() {
        let at = t0
        let time = HearthTimeFormatter.shortTime(at)
        XCTAssertEqual(CpLiveExtensionRecord(outcome: .markedStale, at: at, activitiesSeen: 1).text,
                       "marked stale at \(time), old Hearth Brain answer (sees 1)")
        XCTAssertEqual(CpLiveExtensionRecord(outcome: .staleSkipped, at: at, activitiesSeen: 0).text,
                       "old Hearth Brain answer at \(time), nothing showing (sees 0)")
    }

    // MARK: - B: components say nothing until Home Assistant is RUNNING

    func testComponentsCountOnlyOnceHomeAssistantIsRunning() {
        XCTAssertEqual(CpBrainModeRule.hasBrainComponent(configJson: running), false)
        XCTAssertEqual(CpBrainModeRule.hasBrainComponent(configJson: runningWithBrain), true)
        XCTAssertNil(CpBrainModeRule.hasBrainComponent(configJson: starting))
        XCTAssertNil(CpBrainModeRule.hasBrainComponent(configJson: #"{"components":["http","zone"]}"#), "no state")
    }

    func testARestartingHomeAssistantNeverEndsBrainMode() {
        let on = CpBrainVerdict(scope: scope, mode: .on, checkedAt: t0, enteredAt: t0)
        let now = t0.addingTimeInterval(60)
        // S5: a 404 while Home Assistant starts.
        XCTAssertEqual(CpBrainModeRule.verdict(probe: .notInstalled, configJson: starting, cached: on, scope: scope, now: now), on)
        XCTAssertEqual(CpBrainModeRule.verdict(probe: .notInstalled, configJson: running, cached: on, scope: scope, now: now)?.mode, .off)
        // S3: a 503 while Home Assistant starts.
        XCTAssertEqual(CpBrainModeRule.verdict(probe: .unreachable, configJson: starting, cached: on, scope: scope, now: now)?.mode,
                       .unreachable)
        XCTAssertEqual(CpBrainModeRule.verdict(probe: .unreachable, configJson: running, cached: on, scope: scope, now: now)?.mode, .off)
        XCTAssertNil(CpBrainModeRule.verdict(probe: .unreachable, configJson: starting, cached: nil, scope: scope, now: now),
                     "a restart never enters brain mode either")
    }

    // MARK: - I1: the fetch never awaits the check, gated on the last attempt

    func testTheFetchNeverAwaitsTheBrainCheck() async throws {
        let homeAssistant = Gate()
        var attempts: [Date] = []
        let check = CpBrainFetch.Check(inExtension: false, lastAttempt: nil, recordAttempt: { attempts.append($0) },
                                       run: { await homeAssistant.wait() })
        var phoneReads = 0
        let (value, task) = await CpBrainFetch.run(brainMode: false, now: t0, check: check, brain: { nil as Int? },
                                                   phone: { phoneReads += 1; return 7 })
        XCTAssertEqual(value, 7)
        XCTAssertEqual(phoneReads, 1)
        XCTAssertEqual(attempts, [t0])
        let started = try XCTUnwrap(task)
        var spins = 0
        while !(await homeAssistant.waiting), spins < 10_000 { spins += 1; await Task.yield() }
        let pending = await homeAssistant.waiting
        XCTAssertTrue(pending, "the fetch returned while the check still waits on Home Assistant")
        await homeAssistant.open()
        await started.value
    }

    func testTheFetchStartsNoCheckInBrainModeTheExtensionOrWithinTheInterval() async {
        func run(brainMode: Bool, inExtension: Bool = false, last: Date? = nil) async -> Bool {
            let check = CpBrainFetch.Check(inExtension: inExtension, lastAttempt: last, recordAttempt: { _ in }, run: {})
            return await CpBrainFetch.run(brainMode: brainMode, now: t0, check: check, brain: { 1 }, phone: { 2 }).check != nil
        }
        let inBrain = await run(brainMode: true)
        let extensionRun = await run(brainMode: false, inExtension: true)
        let recent = await run(brainMode: false, last: t0.addingTimeInterval(-60))
        let due = await run(brainMode: false, last: t0.addingTimeInterval(-CP_RELOAD_IDLE_SECONDS))
        XCTAssertFalse(inBrain)
        XCTAssertFalse(extensionRun)
        XCTAssertFalse(recent, "an attempt a minute ago, whatever it found")
        XCTAssertTrue(due)
        let none = await CpBrainFetch.run(brainMode: false, now: t0, check: nil, brain: { 1 }, phone: { 2 })
        XCTAssertNil(none.check)
        XCTAssertEqual(none.value, 2)
    }

    // MARK: - Effects wiring and the brain-mode guard

    func testEveryVerdictPathRunsTheEffects() async throws {
        let folder = F.directory(self)
        let phone = try armedPhoneStore()
        let session = session(folder, phone: phone)
        // Entering through a read's answer disarms the phone's Auto.
        XCTAssertEqual(session.apply(probe: .present, scope: scope, now: t0)?.mode, .on)
        XCTAssertFalse(try phone.snapshot(now: CpStoreFixture.now).run.armed)
        _ = await session.read(scope: scope, clock: { self.t0 }, calls: calls(snapshot: .success(try F.body(F.offered))))
        XCTAssertNotNil(session.view(scope: scope))

        // A 404 inside brain mode goes through the refresh (components), which leaves and clears.
        let left = await session.read(scope: scope, clock: { self.t0.addingTimeInterval(10) },
                                      calls: calls(probe: .notInstalled, config: running,
                                                   snapshot: .failure(HaError(HaBrainText.notInstalled, code: 404))))
        XCTAssertNil(left, "left brain mode: today's path runs")
        XCTAssertEqual(session.verdict(scope: scope)?.mode, .off)
        XCTAssertNil(F.viewStore(folder).current(scope: scope, since: nil), "the view is gone")
    }

    func testTheBrainViewIsReadOnlyInsideBrainModeAndItsStint() throws {
        let folder = F.directory(self)
        let session = session(folder)
        try F.viewStore(folder).apply(F.record(F.offered), since: nil, deviceNow: t0)
        XCTAssertNil(session.view(scope: scope), "no verdict: not brain mode")
        _ = session.apply(probe: .present, scope: scope, now: t0.addingTimeInterval(5))
        XCTAssertNil(session.view(scope: scope), "asked for before this stint began")
        try F.viewStore(folder).apply(F.record(F.offered, brainNow: t0.addingTimeInterval(6), receivedAt: t0.addingTimeInterval(6)),
                                      since: nil, deviceNow: t0)
        XCTAssertNotNil(session.view(scope: scope))
        _ = session.apply(probe: .notAllowed, scope: scope, now: t0.addingTimeInterval(7))
        XCTAssertNotNil(session.view(scope: scope), "not allowed is still brain mode")
    }

    // MARK: - Codex P2: a move into or out of brain mode redraws what is on screen

    func testMovingIntoOrOutOfBrainModeReloadsTheWidgetsAndSyncsTheActivity() async throws {
        let folder = F.directory(self)
        let redraws = Log()
        // No phone store: the stand-down fails, and must not stop the redraw.
        let session = CpBrainSession(modes: F.modeStore(folder), views: F.viewStore(folder),
                                     phoneStore: { throw CocoaError(.fileNoSuchFile) }, log: { _ in },
                                     reloadWidgets: { redraws.add("widgets") }, refreshApp: {},
                                     syncLiveActivity: { redraws.add("activity") },
                                     markLiveActivityStale: { redraws.add("stale") })
        _ = session.apply(probe: .present, scope: scope, now: t0)
        XCTAssertEqual(redraws.all, ["widgets", "activity"], "entering brain mode")
        _ = session.apply(probe: .present, scope: scope, now: t0.addingTimeInterval(1))
        _ = session.apply(probe: .notAllowed, scope: scope, now: t0.addingTimeInterval(2))
        XCTAssertEqual(redraws.all.count, 2, "no redraw while brain mode holds")
        _ = await session.refresh(scope: scope, now: t0.addingTimeInterval(3),
                                  calls: calls(probe: .notInstalled, config: running, snapshot: .success(Data())))
        XCTAssertEqual(redraws.all, ["widgets", "activity", "widgets", "stale"], "leaving brain mode")
    }

    /// Simulator QA M1: after a Home Assistant sign-in or account change, entering brain mode only
    /// reloaded the widgets, so the app's Home kept the phone path's "Sign in to ChargePoint" until
    /// the next launch. A move into or out of brain mode also refreshes the app's Home, once.
    func testMovingIntoOrOutOfBrainModeRefreshesTheAppsHome() async throws {
        let folder = F.directory(self)
        let redraws = Log()
        let session = CpBrainSession(modes: F.modeStore(folder), views: F.viewStore(folder),
                                     phoneStore: { throw CocoaError(.fileNoSuchFile) }, log: { _ in },
                                     reloadWidgets: { redraws.add("widgets") },
                                     refreshApp: { redraws.add("home") },
                                     syncLiveActivity: { redraws.add("activity") },
                                     markLiveActivityStale: { redraws.add("stale") })
        _ = session.apply(probe: .present, scope: scope, now: t0)
        XCTAssertEqual(redraws.all, ["widgets", "home", "activity"], "entering brain mode")
        _ = session.apply(probe: .present, scope: scope, now: t0.addingTimeInterval(1))
        XCTAssertEqual(redraws.all.count, 3, "no Home refresh while brain mode holds")
        _ = await session.refresh(scope: scope, now: t0.addingTimeInterval(3),
                                  calls: calls(probe: .notInstalled, config: running, snapshot: .success(Data())))
        XCTAssertEqual(Array(redraws.all.dropFirst(3)), ["widgets", "home", "stale"], "leaving brain mode")
    }

    func testAFirstVerdictOutsideBrainModeLeavesHomeAlone() {
        let folder = F.directory(self)
        let redraws = Log()
        let session = CpBrainSession(modes: F.modeStore(folder), views: F.viewStore(folder),
                                     phoneStore: { throw CocoaError(.fileNoSuchFile) }, log: { _ in },
                                     reloadWidgets: {}, refreshApp: { redraws.add("home") },
                                     syncLiveActivity: {}, markLiveActivityStale: {})
        _ = session.apply(probe: .notInstalled, scope: scope, now: t0)
        XCTAssertEqual(redraws.all, [], "the phone path stays: Home's own read already went that way")
    }

    /// Independent review on 707f834: the phone read nothing while the brain ran, so leaving brain
    /// mode must never drive the activity from the phone's old store (it would stay up as current,
    /// or start from days-old data). It is marked stale; the next phone read brings it in line.
    func testLeavingBrainModeNeverSyncsTheActivityFromThePhonesOldStore() async throws {
        let folder = F.directory(self)
        let redraws = Log()
        let session = CpBrainSession(modes: F.modeStore(folder), views: F.viewStore(folder),
                                     phoneStore: { throw CocoaError(.fileNoSuchFile) }, log: { _ in },
                                     reloadWidgets: { redraws.add("widgets") }, refreshApp: {},
                                     syncLiveActivity: { redraws.add("sync") },
                                     markLiveActivityStale: { redraws.add("stale") })
        _ = session.apply(probe: .present, scope: scope, now: t0)
        XCTAssertEqual(redraws.all, ["widgets", "sync"], "entering: follow the brain")
        _ = await session.refresh(scope: scope, now: t0.addingTimeInterval(3),
                                  calls: calls(probe: .notInstalled, config: running, snapshot: .success(Data())))
        XCTAssertEqual(Array(redraws.all.dropFirst(2)), ["widgets", "stale"],
                       "leaving: marked stale, never a sync from the phone's old store")
    }

    // MARK: - Minors

    func testAViewThatCannotBeClearedNeverSkipsTheStandDown() {
        let log = Log()
        let views = CpBrainViewStore(storage: FailingStorage())
        var disarmed = false
        let on = CpBrainVerdict(scope: scope, mode: .on, checkedAt: t0, enteredAt: t0)
        CpBrainModeEffects.run(CpBrainModeChange(before: on, after: nil), views: views,
                               disarm: { disarmed = true; return true }, log: { log.add($0) },
                               reloadWidgets: {}, refreshApp: {}, syncLiveActivity: {}, markLiveActivityStale: {})
        XCTAssertTrue(disarmed)
        XCTAssertTrue(log.all.contains { $0.hasPrefix("brain view not cleared") })
        XCTAssertTrue(log.all.contains("phone Auto turned off: Hearth Brain runs ChargePoint"))
    }

    func testARefusedPauseIsLoggedAndRetriedOnce() throws {
        let phone = try armedPhoneStore()
        let log = Log()
        var refusals = 1
        let turnedOff = try CpBrainAutoStandDown.disarm(read: { try phone.snapshot(now: CpStoreFixture.now) }, pause: {
            if refusals > 0 { refusals -= 1; return nil }
            return try phone.edit(expected: $0, edit: .pause, now: CpStoreFixture.now)
        }, log: { log.add($0) })
        XCTAssertTrue(turnedOff)
        XCTAssertEqual(log.all.count, 1)
        XCTAssertFalse(try phone.snapshot(now: CpStoreFixture.now).run.armed)

        let stubborn = try armedPhoneStore()
        let again = Log()
        XCTAssertFalse(try CpBrainAutoStandDown.disarm(read: { try stubborn.snapshot(now: CpStoreFixture.now) },
                                                      pause: { _ in nil }, log: { again.add($0) }))
        XCTAssertEqual(again.all.count, 2, "two attempts, both logged")
    }
}

/// Storage whose writes and removals always fail.
private struct FailingStorage: CpBrainModeStorage {
    func read() throws -> Data? { nil }
    func update(_ body: (Data?) throws -> Data?) throws { throw CocoaError(.fileWriteNoPermission) }
    func remove() throws { throw CocoaError(.fileWriteNoPermission) }
}

/// Holds a fake Home Assistant call until the test opens it.
private actor Gate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false
    var waiting: Bool { continuation != nil }

    func wait() async {
        guard !opened else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        opened = true
        continuation?.resume()
        continuation = nil
    }
}
