import Foundation
import XCTest
@testable import HearthKit

/// Shared inputs for the brain-read tests: ChargePoint states built with the iPhone's own
/// mapping, snapshot bodies as the brain writes them, and App Group stores in temporary folders.
enum CpBrainFixture {
    static let scope = "scope-a"
    /// Whole seconds: the brain writes whole-second dates.
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    static let zone = TimeZone(identifier: "America/Los_Angeles")!

    static let location = CpLocation(name: "MG1", address: "1 Main St", deviceIds: [101, 102, 103, 104],
                                     bounds: cpBounds(lat: 47.6, lon: -122.3), city: "Seattle",
                                     state: "WA", label: "Main garage")
    static let floors = [CpFloor(level: "P2", free: 3, total: 20), CpFloor(level: "P3", free: 9, total: 66)]

    static func state(_ waitlist: CpWaitlist, autoOn: Bool = false, snoozesLeft: Int? = nil,
                      charging: CpCharging? = nil, signedOut: Bool = false, needsReauth: Bool = false,
                      location: CpLocation? = CpBrainFixture.location) -> CpState {
        let account = signedOut ? cpAccount(hasSession: false, expired: false)
            : cpAccount(hasSession: true, expired: false, joinExpired: needsReauth)
        return CpState(signedOut: signedOut, account: account, location: location,
                       now: CpNow(free: 12, inUse: 70, offline: 4, stations: 20), waitlist: waitlist, charging: charging,
                       autoOn: autoOn, floors: floors, snoozesLeft: snoozesLeft)
    }

    static func offer(_ seconds: Int64) -> CpOffer {
        let ms = Int64(t0.timeIntervalSince1970) * 1000
        return CpOffer(deviceId: 101, port: 1, charger: "MG-29 P3", untilMs: ms + seconds * 1000, startMs: ms - 15_000)
    }

    /// The six phases Phase 2 Task 6b's goldens cover.
    static var phases: [(String, CpState)] {
        [("NOT_QUEUED", state(.notQueued)),
         ("WAITING #3", state(.inLine(place: 3, state: "WAITING", stations: 4, offer: nil, auto: true), autoOn: true)),
         ("ACCEPT_PENDING", state(.inLine(place: 1, state: "ACCEPT_PENDING", stations: 4, offer: offer(165), auto: false),
                                  snoozesLeft: 1)),
         ("PENDING_PLUG_IN", state(.inLine(place: nil, state: "PENDING_PLUG_IN", stations: 4, offer: offer(600), auto: false),
                                   snoozesLeft: 0)),
         ("PASS", state(.inLine(place: nil, state: "PASS", stations: 4, offer: nil, auto: false), snoozesLeft: 0)),
         ("CHARGING_FAULT", state(.inLine(place: nil, state: "CHARGING_FAULT", stations: 4, offer: nil, auto: false)))]
    }

    static var offered: CpState { phases[2].1 }

    /// The iPhone's own mapping of a ChargePoint state.
    static func iPhoneDisplay(_ state: CpState, now: Date? = nil) -> CpSnapshot {
        let at = now ?? t0
        return cpSnapshot(state, email: "driver@example.invalid", checkedAt: "9:41 AM", now: at)
    }

    /// A snapshot body as the brain writes it: dashboard keys, `now` and `phone`, dates with the
    /// Home Assistant zone's numeric offset.
    static func brainBody(now: Date, phone: Any?) throws -> Data {
        var body: [String: Any] = ["now": brainDate(now), "spot": NSNull(), "watchOnly": false,
                                   "requests": [], "health": "ok"]
        if let phone { body["phone"] = phone }
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    static func phoneJson(_ view: CpBrainPhoneView) throws -> Any {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(brainDate(date))
        }
        return try JSONSerialization.jsonObject(with: try encoder.encode(view))
    }

    static func brainDate(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: zone))
    }

    /// The brain's answer for `state`, with the iPhone's own card.
    static func body(_ state: CpState, now: Date? = nil) throws -> Data {
        let at = now ?? t0
        return try brainBody(now: at, phone: phoneJson(CpBrainPhoneView(state: state, display: iPhoneDisplay(state, now: at),
                                                                        observedAt: at)))
    }

    /// A stored answer received at `receivedAt` (default: the brain's `now`).
    static func record(_ state: CpState?, brainNow: Date? = nil, scope: String = CpBrainFixture.scope,
                       receivedAt: Date? = nil, failedAt: Date? = nil) -> CpBrainViewRecord {
        let now = brainNow ?? t0
        let display = state.map { iPhoneDisplay($0, now: now) } ?? CpBrainNotice.notReadYet(from: nil, checkedAt: now)
        return CpBrainViewRecord(scope: scope, brainNow: now, state: state, display: display, observedAt: now,
                                 requestedAt: receivedAt ?? now, receivedAt: receivedAt ?? now, failedAt: failedAt)
    }

    static func directory(_ test: XCTestCase) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cp-brain-view-\(UUID().uuidString)", isDirectory: true)
        test.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    static func viewStore(_ directory: URL) -> CpBrainViewStore {
        CpBrainViewStore(storage: CpBrainModeFileStorage(directory: directory, name: CpBrainViewStore.recordName,
                                                         maximumBytes: CpBrainViewStore.maximumBytes))
    }

    static func modeStore(_ directory: URL) -> CpBrainModeStore {
        CpBrainModeStore(storage: CpBrainModeFileStorage(directory: directory))
    }

    /// One brain read at device time `at`.
    static func read(_ data: Data, store: CpBrainViewStore?, since: Date? = nil, at: Date = t0) async -> CpBrainReadResult {
        await CpBrainRead.read(scope: scope, store: store, since: since, clock: { at }, snapshotJson: { data })
    }

    static func failing(_ error: Error, store: CpBrainViewStore?, since: Date? = nil, at: Date = t0) async -> CpBrainReadResult {
        await CpBrainRead.read(scope: scope, store: store, since: since, clock: { at }, snapshotJson: { throw error })
    }

    /// The card holds nothing the phone could act on.
    static func assertNothingActionable(_ display: CpSnapshot, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(display.keys.isEmpty, "no keys", file: file, line: line)
        XCTAssertNil(display.deadline, "no countdown", file: file, line: line)
        XCTAssertNil(display.goTo, "no charger", file: file, line: line)
        XCTAssertNil(display.origin, "no action origin", file: file, line: line)
        XCTAssertEqual(display.autoControl, .disabled, file: file, line: line)
        XCTAssertFalse(display.autoOn, file: file, line: line)
        XCTAssertTrue(display.stale, file: file, line: line)
        XCTAssertFalse(display.setupSentence?.contains("…") ?? true, "no truncation", file: file, line: line)
        XCTAssertNotEqual(display.actionLabel, "Sign in", "never the phone's ChargePoint sign-in", file: file, line: line)
        XCTAssertNotEqual(display.bigAnswer, "Set up", "never the phone's location setup", file: file, line: line)
        XCTAssertFalse(display.checkedAt.isEmpty, "the Checked time stays", file: file, line: line)
        XCTAssertTrue(display.showsFreshness, file: file, line: line)
    }
}
