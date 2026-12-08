import Foundation
import XCTest
@testable import HearthKit

/// Reading ChargePoint through Hearth Brain (plan Task 3): the brain's `phone` view decodes into
/// the iPhone's own `CpState`/`CpSnapshot`, a silent brain never sends Hearth back to ChargePoint,
/// and the app and the widget share the newest answer.
final class CpBrainViewTests: XCTestCase {
    private let scope = "scope-a"
    /// Whole seconds: the brain writes whole-second dates.
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private static let zone = TimeZone(identifier: "America/Los_Angeles")!

    // MARK: - Fixtures (built with the iPhone's own mapping)

    private static let location = CpLocation(name: "MG1", address: "1 Main St", deviceIds: [101, 102, 103, 104],
                                             bounds: cpBounds(lat: 47.6, lon: -122.3), city: "Seattle",
                                             state: "WA", label: "Main garage")
    private static let floors = [CpFloor(level: "P2", free: 3, total: 20), CpFloor(level: "P3", free: 9, total: 66)]

    private func state(_ waitlist: CpWaitlist, autoOn: Bool = false, snoozesLeft: Int? = nil,
                       charging: CpCharging? = nil) -> CpState {
        CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false), location: Self.location,
                now: CpNow(free: 12, inUse: 70, offline: 4, stations: 20), waitlist: waitlist, charging: charging,
                autoOn: autoOn, floors: Self.floors, snoozesLeft: snoozesLeft)
    }

    private func offer(_ seconds: Int64) -> CpOffer {
        let ms = Int64(t0.timeIntervalSince1970) * 1000
        return CpOffer(deviceId: 101, port: 1, charger: "MG-29 P3", untilMs: ms + seconds * 1000, startMs: ms - 15_000)
    }

    /// The six phases Phase 2 Task 6b's goldens cover.
    private var phases: [(String, CpState)] {
        [("NOT_QUEUED", state(.notQueued)),
         ("WAITING #3", state(.inLine(place: 3, state: "WAITING", stations: 4, offer: nil, auto: true), autoOn: true)),
         ("ACCEPT_PENDING", state(.inLine(place: 1, state: "ACCEPT_PENDING", stations: 4, offer: offer(165), auto: false),
                                  snoozesLeft: 1)),
         ("PENDING_PLUG_IN", state(.inLine(place: nil, state: "PENDING_PLUG_IN", stations: 4, offer: offer(600), auto: false),
                                   snoozesLeft: 0)),
         ("PASS", state(.inLine(place: nil, state: "PASS", stations: 4, offer: nil, auto: false), snoozesLeft: 0)),
         ("CHARGING_FAULT", state(.inLine(place: nil, state: "CHARGING_FAULT", stations: 4, offer: nil, auto: false)))]
    }

    /// Today's path: the iPhone's own mapping of the same ChargePoint state.
    private func iPhoneDisplay(_ state: CpState, now: Date? = nil) -> CpSnapshot {
        let at = now ?? t0
        return cpSnapshot(state, email: "driver@example.invalid", checkedAt: "9:41 AM", now: at)
    }

    /// A snapshot body as the brain writes it: dashboard keys, `now` and `phone`, dates with the
    /// Home Assistant zone's numeric offset.
    private func brainBody(now: Date, phone: Any?) throws -> Data {
        var body: [String: Any] = ["now": Self.brainDate(now), "spot": NSNull(), "watchOnly": false,
                                   "requests": [], "health": "ok"]
        if let phone { body["phone"] = phone }
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    private func phoneJson(_ view: CpBrainPhoneView) throws -> Any {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Self.brainDate(date))
        }
        return try JSONSerialization.jsonObject(with: try encoder.encode(view))
    }

    private static func brainDate(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: zone))
    }

    private func body(_ state: CpState, now: Date? = nil) throws -> Data {
        let at = now ?? t0
        return try brainBody(now: at, phone: phoneJson(CpBrainPhoneView(state: state, display: iPhoneDisplay(state, now: at), observedAt: at)))
    }

    private func store() throws -> CpBrainViewStore {
        CpBrainViewStore(storage: CpBrainModeFileStorage(directory: try directory(), name: CpBrainViewStore.recordName,
                                                         maximumBytes: CpBrainViewStore.maximumBytes))
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cp-brain-view-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func read(_ data: Data, store: CpBrainViewStore? = nil) async -> CpBrainReadResult {
        await CpBrainRead.read(scope: scope, store: store, snapshotJson: { data })
    }

    private func failing(_ error: Error, store: CpBrainViewStore?) async -> CpBrainReadResult {
        await CpBrainRead.read(scope: scope, store: store, snapshotJson: { throw error })
    }

    // MARK: - Each phase renders what today's path renders

    func testEachPhaseDecodesToTheIPhonesOwnMapping() async throws {
        for (name, state) in phases {
            guard case .view(let now, let view) = CpBrainViewDecoder.decode(try body(state)) else {
                return XCTFail("\(name): no view")
            }
            XCTAssertEqual(now, t0, name)
            XCTAssertEqual(view.state, state, name)
            XCTAssertEqual(view.display, iPhoneDisplay(state), name)
            let result = await read(try body(state))
            XCTAssertEqual(result.display, iPhoneDisplay(state), name)
            XCTAssertEqual(result.state, state, name)
            XCTAssertEqual(result.probe, .present, name)
            XCTAssertNil(result.failure, name)
        }
    }

    func testOfferKeepsItsChargerKeysAndDeadline() async throws {
        let offered = phases[2].1
        let result = await read(try body(offered))
        let display = try XCTUnwrap(result.display)
        XCTAssertEqual(display.deadline, t0.addingTimeInterval(165))
        XCTAssertEqual(display.goTo, "MG-29 P3")
        XCTAssertEqual(display.keys.map(\.command), ["accept", "snooze"])
    }

    func testChargingStateRoundTrips() throws {
        let charging = state(.inLine(place: nil, state: "CHARGING", stations: 4, offer: nil, auto: false),
                             charging: CpCharging(sessionId: 9, powerKw: 7.4, energyKwh: 3.25, minutes: 41, canStop: true,
                                                  miles: 12.5, seconds: 2460, vehicle: "Car", charger: "MG-29 P3"))
        guard case .view(_, let view) = CpBrainViewDecoder.decode(try body(charging)) else { return XCTFail("no view") }
        XCTAssertEqual(view.state, charging)
        XCTAssertEqual(view.display, iPhoneDisplay(charging))
    }

    /// Phase 2 Task 6b's goldens (brain `phone` values, copied from
    /// brain/Tests/BrainCoreTests/Fixtures/phone): each decodes with HearthCore itself into the
    /// state and card the iPhone's own mapping draws for that state.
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
            let data = try brainBody(now: t0, phone: phone)
            guard case .view(_, let view) = CpBrainViewDecoder.decode(data) else { XCTFail("\(name): no view"); continue }
            XCTAssertEqual(view.version, 1, name)
            let observedAt = try XCTUnwrap(view.observedAt, name)
            var today = cpSnapshot(view.state, email: view.display.accountName.map { "\($0)@example.invalid" },
                                   checkedAt: view.display.checkedAt, now: observedAt)
            if view.state.autoOn { today.autoOn = true; today.autoControl = .stop }   // `displaySnapshot`'s rule
            today.stale = view.display.stale
            XCTAssertEqual(view.display, today, name)
            let result = await read(data)
            XCTAssertEqual(result.display, view.display, name)
            XCTAssertEqual(result.state, view.state, name)
            XCTAssertNil(result.failure, name)
        }
    }

    func testBrainDatesWithOffsetsUtcAndFractionsParse() {
        XCTAssertEqual(CpBrainViewDecoder.parseDate("2027-01-15T00:00:00-08:00"), CpBrainViewDecoder.parseDate("2027-01-15T08:00:00Z"))
        XCTAssertEqual(CpBrainViewDecoder.parseDate("2027-01-15T08:00:00+00:00"), CpBrainViewDecoder.parseDate("2027-01-15T08:00:00Z"))
        XCTAssertEqual(CpBrainViewDecoder.parseDate(Self.brainDate(t0)), t0)
        XCTAssertNotNil(CpBrainViewDecoder.parseDate("2027-01-15T08:00:00.250Z"))
        XCTAssertNil(CpBrainViewDecoder.parseDate("yesterday"))
    }

    // MARK: - Answers with no view

    func testVersionOtherThanOneGivesTheUpdateCopy() async throws {
        let display = iPhoneDisplay(phases[2].1)
        var phone = try XCTUnwrap(phoneJson(CpBrainPhoneView(state: phases[2].1, display: display, observedAt: t0)) as? [String: Any])
        phone["version"] = 2
        let data = try brainBody(now: t0, phone: phone)
        XCTAssertEqual(CpBrainViewDecoder.decode(data), .unsupportedVersion(now: t0))
        let result = await read(data, store: try store())
        let shown = try XCTUnwrap(result.display)
        XCTAssertEqual(shown.setupSentence, CpBrainText.updateHearth)
        XCTAssertEqual(shown.setupSentence, "Update Hearth to use this Hearth Brain")
        assertNothingActionable(shown)
        XCTAssertNil(result.state)
        XCTAssertEqual(result.failure, CpBrainFailure.noView)
    }

    func testPhoneNullSaysTheBrainHasNotReadYet() async throws {
        let data = try brainBody(now: t0, phone: NSNull())
        XCTAssertEqual(CpBrainViewDecoder.decode(data), .notReadYet(now: t0))
        let result = await read(data)
        let shown = try XCTUnwrap(result.display)
        XCTAssertEqual(shown.setupSentence, CpBrainText.notReadYet)
        assertNothingActionable(shown)
    }

    func testNoPhoneKeyAsksForANewerBrain() async throws {
        let data = try brainBody(now: t0, phone: nil)
        XCTAssertEqual(CpBrainViewDecoder.decode(data), .brainTooOld(now: t0))
        let result = await read(data)
        XCTAssertEqual(result.display?.setupSentence, CpBrainText.updateBrain)
    }

    func testUnreadableBodyGivesTheUpdateCopy() async throws {
        XCTAssertEqual(CpBrainViewDecoder.decode(Data("{}".utf8)), .malformed)
        XCTAssertEqual(CpBrainViewDecoder.decode(Data("not json".utf8)), .malformed)
        let broken = try brainBody(now: t0, phone: ["version": 1, "state": ["signedOut": "no"]])
        XCTAssertEqual(CpBrainViewDecoder.decode(broken), .malformed)
        let result = await read(broken)
        XCTAssertEqual(result.display?.setupSentence, CpBrainText.updateHearth)
        XCTAssertEqual(result.failure, CpBrainFailure.unreadable)
    }

    // MARK: - Review Focus 1: a silent brain never sends Hearth back to ChargePoint

    func testUnreachableBrainNeverFallsBackToPhone() async throws {
        let store = try store()
        let offered = phases[2].1
        _ = await read(try body(offered), store: store)   // mid-offer
        var phoneRan = false
        for error: Error in [HaError(HaBrainText.unreachable, code: 503), URLError(.timedOut),
                             HaError(HaBrainText.brainError, code: 502)] {
            let display: CpSnapshot = await CpReadRoute.run(brainMode: true, brain: {
                await self.failing(error, store: store).display
            }, phone: { _ in
                phoneRan = true
                return CpSnapshot.sample
            })
            XCTAssertFalse(phoneRan, "\(error)")
            XCTAssertEqual(display.setupSentence, "Hearth Brain isn’t answering — open the ChargePoint app")
            XCTAssertEqual(display.actionLabel, "Open", "the chargepoint:// link")
            XCTAssertEqual(display.site, "Main garage")
            assertNothingActionable(display)
        }
        let result = await failing(HaError(HaBrainText.unreachable, code: 503), store: store)
        XCTAssertEqual(result.probe, .unreachable)
        XCTAssertEqual(result.failure, CpBrainFailure.unreachable)
        XCTAssertEqual(result.state, offered, "the last known state, for the record")
        XCTAssertEqual(store.current(scope: scope)?.display, iPhoneDisplay(offered), "the last answer is kept")
    }

    func testRefusedUserAndHomeAssistantSignInAreNotChargePointPrompts() async throws {
        let refused = await failing(HaError(HaBrainText.notAllowed, code: 403), store: nil)
        XCTAssertEqual(refused.probe, .notAllowed)
        XCTAssertEqual(refused.display?.setupSentence, CpBrainText.notAllowed)
        let signedOut = await failing(HaError("Signed out: sign in again", code: 401), store: nil)
        XCTAssertEqual(signedOut.probe, .signedOut)
        let shown = try XCTUnwrap(signedOut.display)
        XCTAssertEqual(shown.setupSentence, CpBrainText.haSignIn)
        XCTAssertNotEqual(shown.actionLabel, "Sign in", "never the ChargePoint sign-in")
        assertNothingActionable(shown)
    }

    func testIntegrationRemovedRunsTodaysPath() async throws {
        var left: Bool?
        let shown: CpSnapshot = await CpReadRoute.run(brainMode: true, brain: {
            await self.failing(HaError(HaBrainText.notInstalled, code: 404), store: nil).display
        }, phone: { leftBrainMode in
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
        let store = try store()
        let newer = phases[2].1, older = phases[1].1
        _ = await read(try body(newer, now: t0.addingTimeInterval(30)), store: store)
        let late = await read(try body(older, now: t0), store: store)
        XCTAssertEqual(late.display, iPhoneDisplay(newer, now: t0.addingTimeInterval(30)), "the newer answer is drawn")
        XCTAssertEqual(late.state, newer)
        let kept = try XCTUnwrap(store.current(scope: scope))
        XCTAssertEqual(kept.brainNow, t0.addingTimeInterval(30))
        XCTAssertEqual(kept.state, newer)
    }

    func testNewerAndEqualAnswersReplace() async throws {
        let store = try store()
        _ = await read(try body(phases[1].1, now: t0), store: store)
        _ = await read(try body(phases[2].1, now: t0), store: store)
        XCTAssertEqual(store.current(scope: scope)?.state, phases[2].1)
        _ = await read(try body(phases[3].1, now: t0.addingTimeInterval(1)), store: store)
        XCTAssertEqual(store.current(scope: scope)?.state, phases[3].1)
    }

    func testABrainClockSetBackIsFollowed() throws {
        let store = try store()
        let ahead = CpBrainViewRecord(scope: scope, brainNow: t0.addingTimeInterval(3_600), state: phases[1].1,
                                      display: iPhoneDisplay(phases[1].1))
        try store.apply(ahead)
        let rewound = CpBrainViewRecord(scope: scope, brainNow: t0, state: phases[2].1, display: iPhoneDisplay(phases[2].1))
        XCTAssertEqual(try store.apply(rewound), rewound)
        XCTAssertEqual(store.current(scope: scope), rewound)
    }

    func testAnotherAccountsAnswerIsNoAnswer() throws {
        let store = try store()
        let other = CpBrainViewRecord(scope: "scope-b", brainNow: t0.addingTimeInterval(60), state: phases[1].1,
                                      display: iPhoneDisplay(phases[1].1))
        try store.apply(other)
        XCTAssertNil(store.current(scope: scope))
        let mine = CpBrainViewRecord(scope: scope, brainNow: t0, state: phases[2].1, display: iPhoneDisplay(phases[2].1))
        XCTAssertEqual(try store.apply(mine), mine, "another account's newer answer never wins")
    }

    func testTheWidgetReadsWhatTheAppWrote() throws {
        let folder = try directory()
        let app = CpBrainViewStore(storage: CpBrainModeFileStorage(directory: folder, name: CpBrainViewStore.recordName,
                                                                   maximumBytes: CpBrainViewStore.maximumBytes))
        let widget = CpBrainViewStore(storage: CpBrainModeFileStorage(directory: folder, name: CpBrainViewStore.recordName,
                                                                      maximumBytes: CpBrainViewStore.maximumBytes))
        let record = CpBrainViewRecord(scope: scope, brainNow: t0, state: phases[2].1, display: iPhoneDisplay(phases[2].1))
        try app.apply(record)
        XCTAssertEqual(widget.current(scope: scope), record)
        let verdicts = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: folder))
        XCTAssertNil(verdicts.current(scope: scope), "the view has its own file beside the verdict")
        try widget.clear()
        XCTAssertNil(app.current(scope: scope))
    }

    func testConcurrentWritersLeaveTheNewest() async throws {
        let folder = try directory()
        let records = (0..<40).map { i in
            CpBrainViewRecord(scope: scope, brainNow: t0.addingTimeInterval(TimeInterval(i)), state: phases[i % 6].1,
                              display: iPhoneDisplay(phases[i % 6].1))
        }
        await withTaskGroup(of: Void.self) { group in
            for record in records.shuffled() {
                group.addTask {
                    let store = CpBrainViewStore(storage: CpBrainModeFileStorage(directory: folder,
                        name: CpBrainViewStore.recordName, maximumBytes: CpBrainViewStore.maximumBytes))
                    _ = try? store.apply(record)
                }
            }
        }
        let store = CpBrainViewStore(storage: CpBrainModeFileStorage(directory: folder, name: CpBrainViewStore.recordName,
                                                                     maximumBytes: CpBrainViewStore.maximumBytes))
        XCTAssertEqual(store.current(scope: scope), records.last)
    }

    // MARK: - Widget reload timing from the view

    func testReloadComesJustAfterTheDeadline() {
        let offered = phases[2].1
        let record = CpBrainViewRecord(scope: scope, brainNow: t0, state: offered, display: iPhoneDisplay(offered))
        XCTAssertEqual(record.nextReload(now: t0), t0.addingTimeInterval(165 + CP_WAKE_SLACK_SECONDS))
        let waiting = CpBrainViewRecord(scope: scope, brainNow: t0, state: phases[1].1, display: iPhoneDisplay(phases[1].1))
        XCTAssertEqual(waiting.nextReload(now: t0), t0.addingTimeInterval(CP_RELOAD_ARMED_SECONDS))
        let idle = CpBrainViewRecord(scope: scope, brainNow: t0, state: phases[0].1, display: iPhoneDisplay(phases[0].1))
        XCTAssertEqual(idle.nextReload(now: t0), t0.addingTimeInterval(CP_RELOAD_IDLE_SECONDS))
        let notice = CpBrainViewRecord(scope: scope, brainNow: t0, state: nil, display: CpBrainNotice.notReadYet(from: nil))
        XCTAssertEqual(notice.nextReload(now: t0), t0.addingTimeInterval(CP_RELOAD_IDLE_SECONDS))
        XCTAssertEqual(record.nextReload(now: t0.addingTimeInterval(600)),
                       t0.addingTimeInterval(600 + CP_RELOAD_ARMED_SECONDS), "a passed deadline: the in-line pace")
    }

    // MARK: - Helpers

    private func assertNothingActionable(_ display: CpSnapshot, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(display.keys.isEmpty, "no keys", file: file, line: line)
        XCTAssertNil(display.deadline, "no countdown", file: file, line: line)
        XCTAssertNil(display.goTo, "no charger", file: file, line: line)
        XCTAssertNil(display.origin, "no action origin", file: file, line: line)
        XCTAssertEqual(display.autoControl, .disabled, file: file, line: line)
        XCTAssertFalse(display.autoOn, file: file, line: line)
        XCTAssertTrue(display.stale, file: file, line: line)
        XCTAssertFalse(display.setupSentence?.contains("…") ?? true, "no truncation", file: file, line: line)
    }
}
