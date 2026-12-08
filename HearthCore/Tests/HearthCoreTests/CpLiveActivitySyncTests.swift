import Foundation
import XCTest
@testable import HearthCore

/// The app and the widget extension both update the ChargePoint Live Activity from the same stored
/// read: one decision, the newer read wins, the extension only updates, and the "Checked" stamp.
final class CpLiveActivitySyncTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var earlier: Date { now.addingTimeInterval(-300) }

    private func state(_ status: String?, auto: Bool = true) -> CpState {
        let offer = CpOffer(deviceId: 1, port: 1, charger: "SEA41 - 29 P3",
                            untilMs: Int64(now.addingTimeInterval(1687).timeIntervalSince1970 * 1000))
        return CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                       location: CpLocation(name: "Amazon Day 1", address: "", deviceIds: [1],
                                            bounds: CpBounds(swLat: 0, swLon: 0, neLat: 0, neLon: 0)),
                       now: nil,
                       waitlist: status.map { .inLine(place: 3, state: $0, stations: 43, offer: offer, auto: auto) } ?? .notQueued,
                       charging: nil, autoOn: auto, snoozesLeft: 1)
    }

    private func content(_ status: String, checkedAt: Date?) throws -> CpLiveContent {
        try XCTUnwrap(cpLiveContent(state(status), checkedAt: checkedAt))
    }

    // MARK: Newer read wins

    /// The owner's case: the activity said "In line" from an earlier read; the widget's newer read
    /// says "On hold". The newer read replaces it.
    func testANewerReadReplacesTheActivity() throws {
        let shown = try content("WAITING", checkedAt: earlier)
        let action = cpLiveDecide(state("PENDING_PLUG_IN"), origin: "", current: shown,
                                  canStart: false, offerAlert: false, checkedAt: now)
        XCTAssertEqual(action, .update(try content("PENDING_PLUG_IN", checkedAt: now), alert: false))
    }

    /// Widget then app, or app then widget: whichever read is older never goes back over the newer.
    func testAnOlderReadNeverReplacesANewerOne() throws {
        let shown = try content("PENDING_PLUG_IN", checkedAt: now)
        for canStart in [true, false] {
            XCTAssertEqual(cpLiveDecide(state("WAITING"), origin: "", current: shown,
                                        canStart: canStart, offerAlert: false, checkedAt: earlier), .none)
        }
    }

    func testAnOlderReadNeverEndsANewerOne() throws {
        let shown = try content("PENDING_PLUG_IN", checkedAt: now)
        XCTAssertEqual(cpLiveDecide(state(nil), origin: "", current: shown,
                                    canStart: true, offerAlert: false, checkedAt: earlier), .none)
    }

    /// The same state read again moves only the "Checked" time, which is still worth sending.
    func testTheSameStateReadLaterUpdatesTheCheckedTime() throws {
        let shown = try content("WAITING", checkedAt: earlier)
        XCTAssertEqual(cpLiveDecide(state("WAITING"), origin: "", current: shown,
                                    canStart: true, offerAlert: false, checkedAt: now),
                       .update(try content("WAITING", checkedAt: now), alert: false))
    }

    /// The same read with a local change (Auto turned off in Settings) is not older: it is sent.
    func testTheSameReadWithALocalChangeIsSent() throws {
        let shown = try content("WAITING", checkedAt: now)
        guard case .update(let sent, _) = cpLiveDecide(state("WAITING", auto: false), origin: "", current: shown,
                                                       canStart: true, offerAlert: false, checkedAt: now) else {
            return XCTFail("expected an update")
        }
        XCTAssertFalse(sent.autoOn)
    }

    func testAnUnknownTimeOnEitherSideIsNotOlder() throws {
        XCTAssertFalse(cpLiveReadIsOlder(nil, than: try content("WAITING", checkedAt: now)))
        XCTAssertFalse(cpLiveReadIsOlder(earlier, than: try content("WAITING", checkedAt: nil)))
        XCTAssertFalse(cpLiveReadIsOlder(earlier, than: nil))
        XCTAssertTrue(cpLiveReadIsOlder(earlier, than: try content("WAITING", checkedAt: now)))
        XCTAssertFalse(cpLiveReadIsOlder(now, than: try content("WAITING", checkedAt: now)))
    }

    // MARK: The extension reuses the app's decision, update only

    func testTheExtensionSendsTheSameUpdateTheAppWould() throws {
        let shown = try content("WAITING", checkedAt: earlier)
        let app = cpLiveDecide(state("PENDING_PLUG_IN"), origin: "o", current: shown,
                               canStart: true, offerAlert: false, checkedAt: now)
        let ext = cpLiveUpdateOnly(cpLiveDecide(state("PENDING_PLUG_IN"), origin: "o", current: shown,
                                                canStart: false, offerAlert: false, checkedAt: now))
        XCTAssertEqual(ext, app)
    }

    func testTheExtensionNeverStartsEndsOrAlerts() throws {
        let c = try content("ACCEPT_PENDING", checkedAt: now)
        XCTAssertEqual(cpLiveUpdateOnly(.start(c)), .none)
        XCTAssertEqual(cpLiveUpdateOnly(.end(final: nil)), .none)
        XCTAssertEqual(cpLiveUpdateOnly(.end(final: c)), .none)
        XCTAssertEqual(cpLiveUpdateOnly(.none), .none)
        XCTAssertEqual(cpLiveUpdateOnly(.update(c, alert: true)), .update(c, alert: false))
    }

    // MARK: Checked stamp

    func testTheStampIsTheReadTimeAsTheWidgetPrintsIt() throws {
        let c = try content("PENDING_PLUG_IN", checkedAt: now)
        XCTAssertEqual(c.checkedTime, HearthTimeFormatter.shortTime(now))
        XCTAssertNil(try content("PENDING_PLUG_IN", checkedAt: nil).checkedTime)
    }

    /// After ActivityKit's 8-hour cap the new activity carries the stored read's time, not the
    /// moment it started.
    func testANewActivityAfterTheCapCarriesTheStoredReadTime() throws {
        let read = now.addingTimeInterval(-CP_LIVE_ACTIVITY_MAX_SECONDS - 60)
        guard case .start(let c) = cpLiveDecide(state("WAITING"), origin: "", current: nil,
                                                canStart: true, offerAlert: false, checkedAt: read) else {
            return XCTFail("expected a start")
        }
        XCTAssertEqual(c.checkedAt, read)
        XCTAssertEqual(c.checkedTime, HearthTimeFormatter.shortTime(read))
    }

    /// Content sent by the previous build has no stamp; it still decodes, with none.
    func testContentWithoutTheStampStillDecodes() throws {
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(content("WAITING", checkedAt: now))) as? [String: Any])
        json.removeValue(forKey: "checkedAt")
        let decoded = try JSONDecoder().decode(CpLiveContent.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.checkedAt)
        XCTAssertEqual(decoded.word, "In line")
    }

    func testTheStampKeepsThePayloadInBudget() throws {
        let c = try XCTUnwrap(cpLiveContent(state("ACCEPT_PENDING"), origin: String(repeating: "o", count: 400), checkedAt: now))
        XCTAssertLessThan(c.encodedSize, CpLiveContent.payloadBudgetBytes)
    }

    // MARK: Background refresh while showing

    func testWhileShowingTheNextWakeIsAMinuteAway() {
        let later = now.addingTimeInterval(900)
        XCTAssertEqual(cpBackgroundRefreshEarliest(nextReload: later, activityShowing: true, now: now),
                       now.addingTimeInterval(CP_LIVE_BACKGROUND_REFRESH_SECONDS))
        XCTAssertEqual(cpBackgroundRefreshEarliest(nextReload: later, activityShowing: false, now: now), later)
        let sooner = now.addingTimeInterval(20)
        XCTAssertEqual(cpBackgroundRefreshEarliest(nextReload: sooner, activityShowing: true, now: now), sooner)
    }

    // MARK: Diagnostics

    func testTheExtensionRecordReadsAsOneSecretFreeLine() {
        let at = now
        let time = HearthTimeFormatter.shortTime(at)
        XCTAssertEqual(CpLiveExtensionRecord(outcome: .noActivity, at: at, activitiesSeen: 0).text,
                       "no activity at \(time) (sees 0)")
        XCTAssertEqual(CpLiveExtensionRecord(outcome: .updated, at: at, activitiesSeen: 1,
                                             sentPhase: .held, shownPhase: .held).text,
                       "updated to held at \(time) (sees 1)")
        XCTAssertEqual(CpLiveExtensionRecord(outcome: .updated, at: at, activitiesSeen: 1,
                                             sentPhase: .held, shownPhase: .inLine).text,
                       "updated to held at \(time) (sees 1, shows in_line)")
        let text = cpDiagnosticsText(CpDiagnosticsInput(tokenPresent: false, userIDPresent: false, expired: false,
            minutesLeft: nil, lastAttempt: nil,
            liveActivityFromWidget: CpLiveExtensionRecord(outcome: .unchanged, at: at, activitiesSeen: 1),
            appVersion: "1", build: "2"))
        XCTAssertTrue(text.contains("Live Activity from widget: up to date at \(time) (sees 1)"))
        let none = cpDiagnosticsText(CpDiagnosticsInput(tokenPresent: false, userIDPresent: false, expired: false,
            minutesLeft: nil, lastAttempt: nil, appVersion: "1", build: "2"))
        XCTAssertTrue(none.contains("Live Activity from widget: none recorded"))
        XCTAssertTrue(none.contains("Live Activity start: none recorded"))
    }

    // MARK: Start attempts (Diagnostics)

    func testEachStartOutcomeReadsAsOneSecretFreeLine() {
        let time = HearthTimeFormatter.shortTime(now)
        XCTAssertEqual(CpLiveStartRecord(outcome: .started, at: now, phase: .inLine, autoOn: false).text,
                       "started (in_line, Auto off) at \(time)")
        XCTAssertEqual(CpLiveStartRecord(outcome: .alreadyShowing, at: now, phase: .offer, autoOn: true).text,
                       "already showing (offer, Auto on) at \(time)")
        XCTAssertEqual(CpLiveStartRecord(outcome: .activitiesOff, at: now, phase: .inLine, autoOn: false).text,
                       "Live Activities off for Hearth at \(time)")
        XCTAssertEqual(CpLiveStartRecord(outcome: .failed, at: now, phase: .held, autoOn: false,
                                         error: "The operation couldn’t be completed.\n(ActivityKit.ActivityAuthorizationError error 3.)").text,
                       "failed (held, Auto off) at \(time): The operation couldn’t be completed. (ActivityKit.ActivityAuthorizationError error 3.)")
        XCTAssertEqual(CpLiveStartRecord(outcome: .failed, at: now).text, "failed at \(time): unknown error")
        let text = cpDiagnosticsText(CpDiagnosticsInput(tokenPresent: false, userIDPresent: false, expired: false,
            minutesLeft: nil, lastAttempt: nil,
            liveActivityStart: CpLiveStartRecord(outcome: .activitiesOff, at: now),
            appVersion: "1", build: "2"))
        XCTAssertTrue(text.contains("Live Activity start: Live Activities off for Hearth at \(time)"))
    }

    func testAStartRecordSurvivesTheAppGroupRoundTrip() throws {
        let record = CpLiveStartRecord(outcome: .failed, at: now, phase: .offer, autoOn: false, error: "denied")
        XCTAssertEqual(try JSONDecoder().decode(CpLiveStartRecord.self, from: JSONEncoder().encode(record)), record)
    }

    func testALongErrorIsCutToOneShortLine() {
        let long = String(repeating: "word ", count: 100)
        let text = cpLiveStartErrorText(long)
        XCTAssertEqual(text.count, CP_LIVE_START_ERROR_MAX_CHARACTERS)
        XCTAssertTrue(text.hasSuffix("…"))
        XCTAssertFalse(text.contains("\n"))
        XCTAssertEqual(cpLiveStartErrorText("  \n "), "unknown error")
    }

    func testInLineWithAnActivityShowingRecordsAlreadyShowing() throws {
        let waiting = try XCTUnwrap(cpLiveContent(state("WAITING", auto: false)))
        XCTAssertEqual(cpLiveAlreadyShowingRecord(state("WAITING", auto: false), current: waiting, canStart: true, at: now),
                       CpLiveStartRecord(outcome: .alreadyShowing, at: now, phase: .inLine, autoOn: false))
        XCTAssertNil(cpLiveAlreadyShowingRecord(state("WAITING"), current: nil, canStart: true, at: now))
        XCTAssertNil(cpLiveAlreadyShowingRecord(state("WAITING"), current: waiting, canStart: false, at: now))
        XCTAssertNil(cpLiveAlreadyShowingRecord(state(nil), current: waiting, canStart: true, at: now))
    }

    // MARK: Background refresh while signed in

    func testABackgroundRefreshIsWantedWhileSignedInWithASite() {
        XCTAssertTrue(cpBackgroundRefreshWanted(armed: false, activityShowing: false, watchingWaitlist: true))
        XCTAssertTrue(cpBackgroundRefreshWanted(armed: true, activityShowing: false, watchingWaitlist: false))
        XCTAssertTrue(cpBackgroundRefreshWanted(armed: false, activityShowing: true, watchingWaitlist: false))
        XCTAssertFalse(cpBackgroundRefreshWanted(armed: false, activityShowing: false, watchingWaitlist: false))
    }
}

/// The app and the extension decide at once; the older read's update lands last. The follow-up
/// re-read puts the newer read back, once, and the newer writer's own re-read sends nothing.
final class CpLiveActivityRaceTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var t1: Date { t0.addingTimeInterval(60) }
    private var t2: Date { t0.addingTimeInterval(120) }

    private func state(_ status: String) -> CpState {
        CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                location: CpLocation(name: "Amazon Day 1", address: "", deviceIds: [1],
                                     bounds: CpBounds(swLat: 0, swLon: 0, neLat: 0, neLon: 0)),
                now: nil, waitlist: .inLine(place: 3, state: status, stations: 43, offer: nil, auto: true),
                charging: nil, autoOn: true, snoozesLeft: 1)
    }

    func testTheOlderUpdateLandingLastIsCorrectedOnceByItsFollowUp() throws {
        let shown = try XCTUnwrap(cpLiveContent(state("WAITING"), checkedAt: t0))
        // Both decide against the same shown content: the widget with an older read (t1), the app with a newer one (t2).
        guard case .update(let older, _) = cpLiveDecide(state("WAITING"), origin: "", current: shown,
                                                        canStart: false, offerAlert: false, checkedAt: t1),
              case .update(let newer, _) = cpLiveDecide(state("PENDING_PLUG_IN"), origin: "", current: shown,
                                                        canStart: true, offerAlert: false, checkedAt: t2) else {
            return XCTFail("both should update")
        }
        // The newer lands first, then the older over it: the activity shows the older read.
        // The newer writer's re-read finds nothing newer than what it wrote.
        XCTAssertEqual(cpLiveFollowUp(written: newer, fresh: state("PENDING_PLUG_IN"), origin: "", freshCheckedAt: t2), .none)
        // The older writer's re-read finds t2 and sends it once.
        let followUp = cpLiveFollowUp(written: older, fresh: state("PENDING_PLUG_IN"), origin: "", freshCheckedAt: t2)
        XCTAssertEqual(followUp, .update(newer, alert: false))
        // After the follow-up, a further re-read of the same store asks for nothing more: no loop.
        guard case .update(let corrected, _) = followUp else { return XCTFail("expected the follow-up") }
        XCTAssertEqual(cpLiveFollowUp(written: corrected, fresh: state("PENDING_PLUG_IN"), origin: "", freshCheckedAt: t2), .none)
    }

    func testNoFollowUpWithoutTimes() throws {
        let written = try XCTUnwrap(cpLiveContent(state("WAITING"), checkedAt: nil))
        XCTAssertFalse(cpLiveNeedsFollowUp(written: written, freshCheckedAt: t2))
        XCTAssertFalse(cpLiveNeedsFollowUp(written: try XCTUnwrap(cpLiveContent(state("WAITING"), checkedAt: t1)),
                                           freshCheckedAt: nil))
    }
}
