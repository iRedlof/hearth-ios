import Foundation
import XCTest
import HearthCoreTestSupport
@testable import HearthKit

/// Brain mode over time (Task 3 review): the background check never holds a fetch back, a brain
/// answer never outlives its stint, the brain's own setup cards never send the phone to
/// ChargePoint, an old answer never drives the Live Activity, and the phone's Auto stands down.
final class CpBrainStintTests: XCTestCase {
    private typealias F = CpBrainFixture
    private let scope = CpBrainFixture.scope
    private let t0 = CpBrainFixture.t0
    private let withBrain = #"{"state":"RUNNING","components":["http","hearth_brain"]}"#
    private let withoutBrain = #"{"state":"RUNNING","components":["http","zone"]}"#

    // MARK: - Item 1: outside brain mode the check never holds a fetch back

    func testAFetchOutsideBrainModeReturnsWithoutWaitingForHomeAssistant() async throws {
        let homeAssistant = Gate()
        var attempts: [Date] = []
        var task: Task<Void, Never>?
        let shown: CpSnapshot = await CpReadRoute.run(brainMode: false, brain: { nil }, phone: { _ in
            task = CpBrainBackgroundCheck.startIfDue(inExtension: false, now: self.t0, lastAttempt: nil,
                                                     recordAttempt: { attempts.append($0) },
                                                     check: { await homeAssistant.wait() })
            return CpSnapshot.sample
        })
        XCTAssertEqual(shown, .sample)
        // The check holds on `homeAssistant`, opened only below: returning here at all is returning
        // without waiting for it (ordering, no wall clock).
        XCTAssertNotNil(task, "the check runs")
        var spins = 0
        while !(await homeAssistant.waiting), spins < 10_000 { spins += 1; await Task.yield() }
        let pending = await homeAssistant.waiting
        XCTAssertTrue(pending, "the check is still waiting on Home Assistant, yet the fetch is done")
        XCTAssertEqual(attempts, [t0])
        await homeAssistant.open()
        await task?.value
    }

    func testTheCheckIsGatedOnTheLastAttemptWhateverItsAnswer() {
        var recorded: [Date] = []
        func start(at offset: TimeInterval, last: Date?, inExtension: Bool = false) -> Bool {
            CpBrainBackgroundCheck.startIfDue(inExtension: inExtension, now: t0.addingTimeInterval(offset),
                                              lastAttempt: last, recordAttempt: { recorded.append($0) },
                                              check: {}) != nil
        }
        XCTAssertTrue(start(at: 0, last: nil))
        XCTAssertFalse(start(at: 60, last: t0), "an attempt a minute ago, answered or not, is enough")
        XCTAssertFalse(start(at: CP_RELOAD_IDLE_SECONDS - 1, last: t0))
        XCTAssertTrue(start(at: CP_RELOAD_IDLE_SECONDS, last: t0))
        XCTAssertTrue(start(at: 0, last: t0.addingTimeInterval(2 * CP_RELOAD_IDLE_SECONDS)), "a clock set far back")
        XCTAssertFalse(start(at: 0, last: nil, inExtension: true), "never from the widget extension")
        XCTAssertEqual(recorded, [t0, t0.addingTimeInterval(CP_RELOAD_IDLE_SECONDS), t0])
    }

    // MARK: - Item 2: no brain answer outlives its stint

    func testLeavingBrainModeClearsTheViewAndANewStintNeverShowsTheOldOne() async throws {
        let folder = F.directory(self)
        let modes = F.modeStore(folder), views = F.viewStore(folder)
        func refresh(_ probe: HaBrainProbe, components: String?, at offset: TimeInterval) async -> CpBrainVerdict? {
            await CpBrainModeRefresh.run(store: modes, scope: scope, now: t0.addingTimeInterval(offset),
                                         probe: { probe }, configJson: { components ?? "" },
                                         effects: { CpBrainModeEffects.run($0, views: views, disarm: { false }, log: { _ in }, reloadWidgets: {}, refreshApp: {}, syncLiveActivity: {}, markLiveActivityStale: {}) })
        }
        let first = await refresh(.present, components: nil, at: 0)
        XCTAssertEqual(first?.enteredAt, t0)
        _ = await F.read(try F.body(F.offered), store: views, since: first?.enteredAt, at: t0.addingTimeInterval(10))
        XCTAssertNotNil(views.current(scope: scope, since: first?.enteredAt))

        // The foreground refresh sees a 404 and the components agree: brain mode ends, the view goes.
        let removed = await refresh(.notInstalled, components: withoutBrain, at: 20)
        XCTAssertEqual(removed?.mode, .off)
        XCTAssertNil(views.current(scope: scope, since: nil), "cleared")

        // A widget read begun in the old stint lands late.
        try views.apply(F.record(F.offered, brainNow: t0.addingTimeInterval(15), receivedAt: t0.addingTimeInterval(15)),
                        since: first?.enteredAt, deviceNow: t0.addingTimeInterval(30))

        // Reinstalled; the first read fails.
        let again = await refresh(.present, components: nil, at: 100)
        XCTAssertEqual(again?.enteredAt, t0.addingTimeInterval(100))
        XCTAssertNil(views.current(scope: scope, since: again?.enteredAt), "the late write is from the old stint")
        let result = await F.failing(HaError(HaBrainText.unreachable, code: 503), store: views, since: again?.enteredAt,
                                     at: t0.addingTimeInterval(110))
        XCTAssertNil(result.state, "no old state")
        XCTAssertEqual(result.display.site, "ChargePoint", "no old site")
        XCTAssertEqual(result.display.setupSentence, CpBrainText.unreachable)
    }

    func testEveryVerdictOutsideBrainModeClearsTheView() throws {
        let views = F.viewStore(F.directory(self))
        let on = CpBrainVerdict(scope: scope, mode: .on, checkedAt: t0, enteredAt: t0)
        let off = CpBrainVerdict(scope: scope, mode: .off, checkedAt: t0)
        for change in [CpBrainModeChange(before: on, after: off), CpBrainModeChange(before: nil, after: nil),
                       CpBrainModeChange(before: off, after: off)] {
            try views.apply(F.record(F.offered), since: nil, deviceNow: t0)
            CpBrainModeEffects.run(change, views: views, disarm: { false }, log: { _ in }, reloadWidgets: {}, refreshApp: {}, syncLiveActivity: {}, markLiveActivityStale: {})
            XCTAssertNil(views.current(scope: scope, since: nil))
        }
        try views.apply(F.record(F.offered), since: nil, deviceNow: t0)
        CpBrainModeEffects.run(CpBrainModeChange(before: on, after: on), views: views, disarm: { false }, log: { _ in }, reloadWidgets: {}, refreshApp: {}, syncLiveActivity: {}, markLiveActivityStale: {})
        XCTAssertNotNil(views.current(scope: scope, since: nil), "kept while brain mode holds")
    }

    // MARK: - Ruling S6: the phone's Auto stands down

    func testEnteringAndLeavingBrainModeDisarmTheOnDeviceAuto() throws {
        let on = CpBrainVerdict(scope: scope, mode: .on, checkedAt: t0, enteredAt: t0)
        let down = CpBrainVerdict(scope: scope, mode: .unreachable, checkedAt: t0, enteredAt: t0)
        let off = CpBrainVerdict(scope: scope, mode: .off, checkedAt: t0)
        let cases: [(CpBrainModeChange, Bool)] = [
            (CpBrainModeChange(before: nil, after: on), true), (CpBrainModeChange(before: off, after: on), true),
            (CpBrainModeChange(before: on, after: off), true), (CpBrainModeChange(before: on, after: nil), true),
            (CpBrainModeChange(before: on, after: down), false), (CpBrainModeChange(before: off, after: off), false),
            (CpBrainModeChange(before: nil, after: off), false)]
        for (change, disarms) in cases {
            var disarmed = false
            CpBrainModeEffects.run(change, views: nil, disarm: { disarmed = true; return true }, log: { _ in }, reloadWidgets: {}, refreshApp: {}, syncLiveActivity: {}, markLiveActivityStale: {})
            XCTAssertEqual(disarmed, disarms, "\(change)")
        }
    }

    func testTheStandDownTurnsAnArmOffInThePhonesStoreWithoutAChargePointCall() throws {
        let store = CpStateStore(directory: try CpStoreFixture.directory(self))
        _ = try store.bootstrap(legacy: CpLegacyState(session: CpStoreFixture.session, location: CpStoreFixture.location,
                                                      runWire: "1|0|0|7|0|||"), now: CpStoreFixture.now)
        XCTAssertTrue(try store.snapshot(now: CpStoreFixture.now).run.armed)
        XCTAssertTrue(try CpBrainAutoStandDown.disarm(store, now: CpStoreFixture.now))
        XCTAssertFalse(try store.snapshot(now: CpStoreFixture.now).run.armed, "and leaving brain mode finds no arm to resume")
        XCTAssertFalse(try CpBrainAutoStandDown.disarm(store, now: CpStoreFixture.now), "nothing to turn off")
    }

    // MARK: - Item 3: the brain's own setup cards keep Android's card; their keys open the Hearth Brain page

    func testASignedOutBrainKeepsAndroidsSignInCardAndNeverThePhonesSignIn() async throws {
        for state in [F.state(.notQueued, signedOut: true), F.state(.notQueued, needsReauth: true)] {
            let result = await F.read(try F.body(state), store: nil, at: t0.addingTimeInterval(5))
            XCTAssertEqual(result.display, F.iPhoneDisplay(state), "Android's own Sign in card")
            XCTAssertEqual(result.state, state, "the state is the brain's")
            let card = CpBrainCard.actionable(result, scope: F.scope, feedback: nil, now: t0)
            XCTAssertEqual(card.actionLabel, "Sign in")
            XCTAssertEqual(cpPrimaryKeyRoute(card, origin: card.brainOrigin ?? "", brainMode: true), .brainPage)
            XCTAssertEqual(cpAutoPillRoute(card, origin: card.brainOrigin ?? "", brainMode: true), .brainPage)
        }
    }

    func testABrainWithNoLocationKeepsAndroidsSetUpCardAndNeverThePhonesLocationSetup() async throws {
        let state = F.state(.notQueued, location: nil)
        let result = await F.read(try F.body(state), store: nil)
        XCTAssertEqual(result.display.bigAnswer, "Set up")
        XCTAssertEqual(result.display.actionLabel, "Choose location")
        let card = CpBrainCard.actionable(result, scope: F.scope, feedback: nil, now: t0)
        XCTAssertEqual(cpPrimaryKeyRoute(card, origin: card.brainOrigin ?? "", brainMode: true), .brainPage)
    }

    func testTheBrainPageLink() {
        XCTAssertTrue(cpIsBrainPageLink(URL(string: "hearth://brain-page")!))
        XCTAssertFalse(cpIsBrainPageLink(URL(string: "hearth://car-readings/unavailable")!))
        XCTAssertEqual(cpBrainPageURL(baseUrl: "https://home.example.invalid:8123/")?.absoluteString,
                       "https://home.example.invalid:8123/dashboard/brain")
        XCTAssertEqual(cpBrainPageURL(baseUrl: "http://192.0.2.10:8123")?.absoluteString,
                       "http://192.0.2.10:8123/dashboard/brain")
        XCTAssertNil(cpBrainPageURL(baseUrl: ""))
        XCTAssertNil(cpBrainPageURL(baseUrl: "chargepoint://x"))
    }

    // MARK: - M4: notices keep the Checked time

    func testNoticesShowTheCheckedTimeButThePhonesSetupCardsDoNot() {
        let at = t0.addingTimeInterval(90)
        for card in [CpBrainNotice.unreachable(from: nil, checkedAt: at), CpBrainNotice.notReadYet(from: nil, checkedAt: at),
                     CpBrainNotice.haSignIn(from: nil, checkedAt: at), CpBrainNotice.updateHearth(from: nil, checkedAt: at)] {
            XCTAssertEqual(card.checkedAt, HearthTimeFormatter.shortTime(at))
            XCTAssertTrue(card.showsFreshness)
        }
        var phoneSetup = F.iPhoneDisplay(F.offered)
        XCTAssertTrue(phoneSetup.showsFreshness)
        phoneSetup.setupSentence = "Sign in to ChargePoint to see your site"
        XCTAssertFalse(phoneSetup.showsFreshness)
    }

    // MARK: - Item 4: an old answer never drives the Live Activity

    func testOnlyAFreshAnswerWithNoFailedReadSinceDrivesTheLiveActivity() {
        let record = F.record(F.offered, receivedAt: t0)
        XCTAssertTrue(record.drivesLiveActivity(now: t0))
        XCTAssertTrue(record.drivesLiveActivity(now: t0.addingTimeInterval(CpBrainViewRecord.liveFreshness)))
        XCTAssertFalse(record.drivesLiveActivity(now: t0.addingTimeInterval(CpBrainViewRecord.liveFreshness + 1)), "past 10 min")
        XCTAssertFalse(record.drivesLiveActivity(now: t0.addingTimeInterval(-3_600)), "received in the future")
        XCTAssertFalse(F.record(F.offered, receivedAt: t0, failedAt: t0.addingTimeInterval(5)).drivesLiveActivity(now: t0.addingTimeInterval(6)))
    }

    func testAFailedReadStopsTheAnswerDrivingTheActivityAndTheNextAnswerResumes() async throws {
        let views = F.viewStore(F.directory(self))
        _ = await F.read(try F.body(F.offered), store: views, at: t0)
        XCTAssertEqual(views.current(scope: scope, since: nil)?.drivesLiveActivity(now: t0.addingTimeInterval(30)), true)
        _ = await F.failing(URLError(.timedOut), store: views, at: t0.addingTimeInterval(30))
        let failed = try XCTUnwrap(views.current(scope: scope, since: nil))
        XCTAssertEqual(failed.failedAt, t0.addingTimeInterval(30))
        XCTAssertFalse(failed.drivesLiveActivity(now: t0.addingTimeInterval(31)))
        XCTAssertEqual(failed.state, F.offered, "the card's last answer is kept")
        _ = await F.read(try F.body(F.offered, now: t0.addingTimeInterval(60)), store: views, at: t0.addingTimeInterval(60))
        XCTAssertEqual(views.current(scope: scope, since: nil)?.drivesLiveActivity(now: t0.addingTimeInterval(61)), true)
    }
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
