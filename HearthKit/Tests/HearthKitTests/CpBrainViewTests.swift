import Foundation
import XCTest
@testable import HearthCore
@testable import HearthKit

/// Reading ChargePoint through Hearth Brain (plan Task 3): the brain's `phone` view decodes into
/// the iPhone's own `CpState`/`CpSnapshot`, a silent brain never sends Hearth back to ChargePoint,
/// and the app and the widget share the newest answer.
final class CpBrainViewTests: XCTestCase {
    private typealias F = CpBrainFixture
    private let scope = CpBrainFixture.scope
    private let t0 = CpBrainFixture.t0

    private func store() -> CpBrainViewStore { F.viewStore(F.directory(self)) }

    // MARK: - Each phase renders what today's path renders

    func testEachPhaseDecodesToTheIPhonesOwnMapping() async throws {
        for (name, state) in F.phases {
            guard case .view(let now, let view) = CpBrainViewDecoder.decode(try F.body(state)) else {
                return XCTFail("\(name): no view")
            }
            XCTAssertEqual(now, t0, name)
            XCTAssertEqual(view.state, state, name)
            XCTAssertEqual(view.display, F.iPhoneDisplay(state), name)
            let result = await F.read(try F.body(state), store: nil)
            XCTAssertEqual(result.display, F.iPhoneDisplay(state), name)
            XCTAssertEqual(result.state, state, name)
            XCTAssertEqual(result.probe, .present, name)
            XCTAssertNil(result.failure, name)
        }
    }

    func testOfferKeepsItsChargerKeysAndDeadline() async throws {
        let result = await F.read(try F.body(F.offered), store: nil)
        XCTAssertEqual(result.display.deadline, t0.addingTimeInterval(165))
        XCTAssertEqual(result.display.goTo, "MG-29 P3")
        XCTAssertEqual(result.display.keys.map(\.command), ["accept", "snooze"])
    }

    func testChargingStateRoundTrips() throws {
        let charging = F.state(.inLine(place: nil, state: "CHARGING", stations: 4, offer: nil, auto: false),
                               charging: CpCharging(sessionId: 9, powerKw: 7.4, energyKwh: 3.25, minutes: 41, canStop: true,
                                                    miles: 12.5, seconds: 2460, vehicle: "Car", charger: "MG-29 P3"))
        guard case .view(_, let view) = CpBrainViewDecoder.decode(try F.body(charging)) else { return XCTFail("no view") }
        XCTAssertEqual(view.state, charging)
        XCTAssertEqual(view.display, F.iPhoneDisplay(charging))
    }

    /// Phase 2 Task 6b's goldens (brain `phone` values, copied from
    /// brain/Tests/BrainCoreTests/Fixtures/phone). Each state is put through today's own path —
    /// a stored reading of it, drawn by `CpStoreSnapshot.displaySnapshot` — and the brain's card
    /// must be exactly that card. Nothing in the expected card is copied from the brain's.
    private static var fixtureZone: Bool {
        TimeZone.current.identifier == "America/Los_Angeles" && Locale.current.identifier.hasPrefix("en_US")
    }

    func testGoldenPhoneViewsRenderWhatTodaysPathRenders() async throws {
        let folder = try XCTUnwrap(Bundle.module.resourceURL?.appendingPathComponent("Fixtures/phone"))
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        XCTAssertEqual(Set(files.map(\.lastPathComponent)),
                       ["not-queued.json", "waiting-3.json", "accept-pending.json", "pending-plug-in.json",
                        "pass.json", "charging-fault.json"])
        for file in files {
            let name = file.lastPathComponent
            let phone = try JSONSerialization.jsonObject(with: try Data(contentsOf: file))
            let data = try F.brainBody(now: t0, phone: phone)
            guard case .view(_, let view) = CpBrainViewDecoder.decode(data) else { XCTFail("\(name): no view"); continue }
            XCTAssertEqual(view.version, 1, name)
            let observedAt = try XCTUnwrap(view.observedAt, name)
            let today = Self.todaysPath(view.state, email: "person@example.invalid", observedAt: observedAt)
            XCTAssertEqual(try today.viewState, view.state, name)
            // The brain's fixture cards were drawn in America/Los_Angeles, en_US. Times on the card
            // follow the device's zone, so the card itself can only match there (CI runs in UTC).
            if Self.fixtureZone {
                XCTAssertEqual(view.display, try today.displaySnapshot(now: observedAt), name)
            }
            let result = await F.read(data, store: nil)
            XCTAssertEqual(result.display, view.display, name)
            XCTAssertEqual(result.state, view.state, name)
            XCTAssertNil(result.failure, name)
        }
    }

    /// The phone's own stored state for a signed-in account that read `state` at `observedAt`.
    private static func todaysPath(_ state: CpState, email: String, observedAt: Date) -> CpStoreSnapshot {
        let stamp = CpContextStamp(accountGeneration: "a", selectionRevision: "s", runID: "r", modeRevision: "m",
                                   settingsRevision: "x")
        let provider = CpProviderReading(waitlist: state.waitlist, charging: state.charging, availability: state.now,
                                         floors: state.floors, snoozesLeft: state.snoozesLeft)
        return CpStoreSnapshot(session: CpSession(token: "inert-golden-cookie", userId: 17, email: email,
                                                  renewedAt: 900_000),
                               location: state.location, run: CpRun(armed: state.autoOn),
                               alerts: CpAlertPrefs(offer: true, accepted: true, snoozed: true, second: true),
                               udid: "inert-golden-device", context: stamp,
                               reading: CpStoredReading(provider: provider, observedAt: observedAt),
                               failure: nil, activeRead: nil)
    }

    func testBrainDatesWithOffsetsUtcAndFractionsParse() {
        XCTAssertEqual(CpBrainViewDecoder.parseDate("2027-01-15T00:00:00-08:00"), CpBrainViewDecoder.parseDate("2027-01-15T08:00:00Z"))
        XCTAssertEqual(CpBrainViewDecoder.parseDate("2027-01-15T08:00:00+00:00"), CpBrainViewDecoder.parseDate("2027-01-15T08:00:00Z"))
        XCTAssertEqual(CpBrainViewDecoder.parseDate(F.brainDate(t0)), t0)
        XCTAssertNotNil(CpBrainViewDecoder.parseDate("2027-01-15T08:00:00.250Z"))
        XCTAssertNil(CpBrainViewDecoder.parseDate("yesterday"))
    }

    // MARK: - Answers with no view

    func testVersionOtherThanOneGivesTheUpdateCopy() async throws {
        var phone = try XCTUnwrap(F.phoneJson(CpBrainPhoneView(state: F.offered, display: F.iPhoneDisplay(F.offered),
                                                               observedAt: t0)) as? [String: Any])
        phone["version"] = 2
        let data = try F.brainBody(now: t0, phone: phone)
        XCTAssertEqual(CpBrainViewDecoder.decode(data), .unsupportedVersion(now: t0))
        let result = await F.read(data, store: store())
        XCTAssertEqual(result.display.setupSentence, "Update Hearth to use this Hearth Brain")
        F.assertNothingActionable(result.display)
        XCTAssertNil(result.state)
        XCTAssertEqual(result.failure, CpBrainFailure.noView)
    }

    func testPhoneNullSaysTheBrainHasNotReadYet() async throws {
        let data = try F.brainBody(now: t0, phone: NSNull())
        XCTAssertEqual(CpBrainViewDecoder.decode(data), .notReadYet(now: t0))
        let result = await F.read(data, store: nil)
        XCTAssertEqual(result.display.setupSentence, CpBrainText.notReadYet)
        F.assertNothingActionable(result.display)
    }

    func testNoPhoneKeyAsksForANewerBrain() async throws {
        let data = try F.brainBody(now: t0, phone: nil)
        XCTAssertEqual(CpBrainViewDecoder.decode(data), .brainTooOld(now: t0))
        let result = await F.read(data, store: nil)
        XCTAssertEqual(result.display.setupSentence, CpBrainText.updateBrain)
    }

    func testUnreadableBodyGivesTheUpdateCopy() async throws {
        XCTAssertEqual(CpBrainViewDecoder.decode(Data("{}".utf8)), .malformed)
        XCTAssertEqual(CpBrainViewDecoder.decode(Data("not json".utf8)), .malformed)
        let broken = try F.brainBody(now: t0, phone: ["version": 1, "state": ["signedOut": "no"]])
        XCTAssertEqual(CpBrainViewDecoder.decode(broken), .malformed)
        let result = await F.read(broken, store: nil)
        XCTAssertEqual(result.display.setupSentence, CpBrainText.updateHearth)
        XCTAssertEqual(result.failure, CpBrainFailure.unreadable)
    }

    // MARK: - Review Focus 1: a silent brain never sends Hearth back to ChargePoint

    func testUnreachableBrainNeverFallsBackToPhone() async throws {
        let store = store()
        _ = await F.read(try F.body(F.offered), store: store)   // mid-offer
        var phoneRan = false
        for error: Error in [HaError(HaBrainText.unreachable, code: 503), URLError(.timedOut),
                             HaError(HaBrainText.brainError, code: 502), HaError(HaBrainText.notInstalled, code: 404)] {
            let display: CpSnapshot = await CpReadRoute.run(brainMode: true, brain: {
                await F.failing(error, store: store, at: self.t0.addingTimeInterval(60)).display
            }, phone: { _ in
                phoneRan = true
                return CpSnapshot.sample
            })
            XCTAssertFalse(phoneRan, "\(error)")
            // Android's failed check: the last card stays, its keys live, its reading's time kept.
            XCTAssertNil(display.setupSentence)
            XCTAssertTrue(display.stale)
            XCTAssertEqual(display.sub, CpBrainText.unreachableLine)
            XCTAssertEqual(display.statusDescription, CpBrainText.unreachable)
            XCTAssertEqual(display.site, "Main garage")
            XCTAssertEqual(display.keys, F.iPhoneDisplay(F.offered).keys)
            XCTAssertEqual(display.checkedAt, F.iPhoneDisplay(F.offered).checkedAt)
        }
        let result = await F.failing(HaError(HaBrainText.unreachable, code: 503), store: store)
        XCTAssertEqual(result.probe, .unreachable)
        XCTAssertEqual(result.failure, CpBrainFailure.unreachable)
        XCTAssertEqual(result.state, F.offered, "the last known state, for the record")
        XCTAssertEqual(store.current(scope: scope, since: nil)?.display, F.iPhoneDisplay(F.offered), "the last answer is kept")
    }

    func testRefusedUserAndHomeAssistantSignInAreNotChargePointPrompts() async throws {
        let refused = await F.failing(HaError(HaBrainText.notAllowed, code: 403), store: nil)
        XCTAssertEqual(refused.probe, .notAllowed)
        XCTAssertEqual(refused.display.setupSentence, CpBrainText.notAllowed)
        let signedOut = await F.failing(HaError("Signed out: sign in again", code: 401), store: nil)
        XCTAssertEqual(signedOut.probe, .signedOut)
        XCTAssertEqual(signedOut.display.setupSentence, CpBrainText.haSignIn)
        F.assertNothingActionable(signedOut.display)
    }

    /// An install the brain has no account for (409 `not-bound`): the card and the widget ask for
    /// the set-up in Settings, in the brain notices' style. Still brain mode; nothing on it can act,
    /// and the last card (perhaps another account's, from the legacy route) is not kept on screen.
    func testAnUnlinkedPhoneIsAskedToSetUpInSettings() async throws {
        let store = store()
        _ = await F.read(try F.body(F.offered), store: store)
        let result = await F.failing(HaError(HaBrainText.notBound, code: 409), store: store,
                                     at: t0.addingTimeInterval(60))
        XCTAssertEqual(result.probe, .present, "the phone never runs ChargePoint itself")
        XCTAssertEqual(result.failure, CpBrainFailure.notLinked)
        XCTAssertNil(result.state)
        XCTAssertNil(result.target)
        XCTAssertFalse(result.canStop)
        XCTAssertEqual(result.display.setupSentence, CpBrainText.notLinked)
        XCTAssertEqual(result.display.statusDescription, CpBrainText.notLinked)
        XCTAssertEqual(CpBrainText.notLinked, "Set up ChargePoint on Hearth Brain in Settings")
        // Not the phone's "Set up" (that hero routes to the location or the Brain page): the brain
        // notices' own word, and the tap opens Hearth, where Settings sets the account up.
        XCTAssertEqual(result.display.bigAnswer, "Not linked")
        XCTAssertEqual(result.display.actionLabel, CpBrainNotice.openHearth)
        XCTAssertEqual(cpPrimaryKeyRoute(result.display, origin: "", brainMode: true), .openHearth)
        // The last card may be another account's (from the legacy route): none of its names stay.
        XCTAssertEqual(result.display.site, "ChargePoint")
        XCTAssertEqual(result.display.account, "Hearth Brain")
        XCTAssertNil(result.display.accountName)
        XCTAssertTrue(result.display.showsFreshness)
        F.assertNothingActionable(result.display)
        XCTAssertNotNil(store.current(scope: scope, since: nil)?.failedAt, "the Live Activity stops following it")
    }

    /// Only the verdict leaves brain mode; then, and only then, today's path runs.
    func testLeftBrainModeRunsTodaysPath() async throws {
        var left: Bool?
        let shown: CpSnapshot = await CpReadRoute.run(brainMode: true, brain: { nil }, phone: { leftBrainMode in
            left = leftBrainMode
            return CpSnapshot.sample
        })
        XCTAssertEqual(left, true)
        XCTAssertEqual(shown, .sample)
    }

    func testOutsideBrainModeTheBrainIsNeverRead() async {
        var brainRan = false
        var left: Bool?
        let shown: CpSnapshot = await CpReadRoute.run(brainMode: false, brain: {
            brainRan = true
            return nil
        }, phone: { leftBrainMode in
            left = leftBrainMode
            return CpSnapshot.sample
        })
        XCTAssertFalse(brainRan)
        XCTAssertEqual(left, false)
        XCTAssertEqual(shown, .sample)
    }

    // MARK: - Review Focus 3: newer wins between the app and the widget

    func testOlderBrainSnapshotNeverOverwritesNewer() async throws {
        let store = store()
        let newer = F.offered
        let device = t0.addingTimeInterval(30)
        _ = await F.read(try F.body(newer, now: device), store: store, at: device)
        for (older, age) in [(F.phases[1].1, 1.0), (F.phases[0].1, 300.0), (F.phases[4].1, 86_400.0)] {
            let late = await F.read(try F.body(older, now: device.addingTimeInterval(-age)), store: store, at: device)
            XCTAssertEqual(late.display, F.iPhoneDisplay(newer, now: device), "older by \(age) s: the newer answer is drawn")
            XCTAssertEqual(late.state, newer)
        }
        let kept = try XCTUnwrap(store.current(scope: scope, since: nil))
        XCTAssertEqual(kept.brainNow, device)
        XCTAssertEqual(kept.state, newer)
    }

    func testNewerAndEqualAnswersReplace() async throws {
        let store = store()
        _ = await F.read(try F.body(F.phases[1].1, now: t0), store: store)
        _ = await F.read(try F.body(F.phases[2].1, now: t0), store: store)
        XCTAssertEqual(store.current(scope: scope, since: nil)?.state, F.phases[2].1)
        _ = await F.read(try F.body(F.phases[3].1, now: t0.addingTimeInterval(1)), store: store)
        XCTAssertEqual(store.current(scope: scope, since: nil)?.state, F.phases[3].1)
    }

    /// The one exception: a stored answer stamped well ahead of this device's clock was written by
    /// a brain clock that has since gone back, so the incoming answer is the present.
    func testAnAnswerAheadOfTheDeviceClockGivesWayToABrainClockSetBack() throws {
        let store = store()
        try store.apply(F.record(F.phases[1].1, brainNow: t0.addingTimeInterval(3_600)), since: nil, deviceNow: t0)
        let rewound = F.record(F.offered, brainNow: t0)
        XCTAssertEqual(try store.apply(rewound, since: nil, deviceNow: t0), rewound)
        XCTAssertEqual(store.current(scope: scope, since: nil), rewound)
        // Within the tolerance it is still the newer answer.
        try store.apply(F.record(F.phases[1].1, brainNow: t0.addingTimeInterval(240)), since: nil, deviceNow: t0)
        XCTAssertEqual(try store.apply(F.record(F.offered, brainNow: t0.addingTimeInterval(1)), since: nil, deviceNow: t0).state,
                       F.phases[1].1)
    }

    func testAnotherAccountsAnswerIsNoAnswer() throws {
        let store = store()
        try store.apply(F.record(F.phases[1].1, brainNow: t0.addingTimeInterval(60), scope: "scope-b"), since: nil, deviceNow: t0)
        XCTAssertNil(store.current(scope: scope, since: nil))
        let mine = F.record(F.offered)
        XCTAssertEqual(try store.apply(mine, since: nil, deviceNow: t0), mine, "another account's newer answer never wins")
    }

    func testTheWidgetReadsWhatTheAppWrote() throws {
        let folder = F.directory(self)
        let app = F.viewStore(folder), widget = F.viewStore(folder)
        let record = F.record(F.offered)
        try app.apply(record, since: nil, deviceNow: t0)
        XCTAssertEqual(widget.current(scope: scope, since: nil), record)
        XCTAssertNil(F.modeStore(folder).current(scope: scope), "the view has its own file beside the verdict")
        try widget.clear()
        XCTAssertNil(app.current(scope: scope, since: nil))
    }

    func testConcurrentWritersLeaveTheNewest() async throws {
        let folder = F.directory(self)
        let records = (0..<40).map { i in F.record(F.phases[i % 6].1, brainNow: t0.addingTimeInterval(TimeInterval(i))) }
        let device = t0
        await withTaskGroup(of: Void.self) { group in
            for record in records.shuffled() {
                group.addTask { _ = try? F.viewStore(folder).apply(record, since: nil, deviceNow: device) }
            }
        }
        XCTAssertEqual(F.viewStore(folder).current(scope: scope, since: nil), records.last)
    }

    // MARK: - Widget reload timing from the view

    func testReloadComesJustAfterTheDeadline() {
        let record = F.record(F.offered)
        XCTAssertEqual(record.nextReload(now: t0), t0.addingTimeInterval(165 + CP_WAKE_SLACK_SECONDS))
        XCTAssertEqual(F.record(F.phases[1].1).nextReload(now: t0), t0.addingTimeInterval(CP_RELOAD_ARMED_SECONDS))
        XCTAssertEqual(F.record(F.phases[0].1).nextReload(now: t0), t0.addingTimeInterval(CP_RELOAD_IDLE_SECONDS))
        XCTAssertEqual(F.record(nil).nextReload(now: t0), t0.addingTimeInterval(CP_RELOAD_IDLE_SECONDS))
        XCTAssertEqual(record.nextReload(now: t0.addingTimeInterval(600)),
                       t0.addingTimeInterval(600 + CP_RELOAD_ARMED_SECONDS), "a passed deadline: the in-line pace")
    }
}
