import Foundation
import XCTest
@testable import HearthKit

/// Plan Task 5: what Settings and Home say while Hearth Brain runs ChargePoint. Outside brain mode
/// there is no brain status at all, so the existing ChargePoint rows render unchanged.
final class CpBrainSettingsTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let base = "https://home.example.com"

    private func status(_ mode: CpBrainMode, haSignIn: Bool = false, signIn: CpBrainSignInRead = .unread,
                        phoneUnsupported: Bool = false, lastSync: Date? = nil,
                        base: String? = nil) -> CpBrainStatus? {
        CpBrainStatus(verdict: CpBrainVerdict(scope: "s", mode: mode, checkedAt: t0, haSignInNeeded: haSignIn),
                      signIn: signIn, phoneUnsupported: phoneUnsupported, lastSync: lastSync,
                      haBaseUrl: base ?? self.base)
    }

    // MARK: - Brain mode only

    func testNoStatusOutsideBrainMode() {
        XCTAssertNil(status(.off))
        XCTAssertNil(CpBrainStatus(verdict: nil, signIn: .unread, lastSync: nil, haBaseUrl: base))
    }

    func testRunsOnRowNamesHomeAssistantAndTheBrain() throws {
        let rows = try XCTUnwrap(status(.on, signIn: .health(.signedIn)))
        XCTAssertEqual(rows.runsOnTitle, "Runs on: Home Assistant (Hearth Brain)")
    }

    // MARK: - Health

    func testHealthLines() throws {
        let cases: [(CpBrainSignInRead, String, Bool)] = [
            (.health(.signedIn), "Signed in", false),
            (.health(.signingIn), "Signing in", false),
            (.health(.retrying), "Retrying sign-in", false),
            (.health(.rejected), "Sign-in rejected — update it on the Hearth Brain page", true),
            (.health(.blocked), "Blocked by ChargePoint — see the Hearth Brain page", true),
            (.health(.capped), "Sign-in limit reached — see the Hearth Brain page", true),
            (.health(.noCredentials), "Not signed in — add it on the Hearth Brain page", true),
            (.startingUp, "Starting up", false),
            (.unread, "Connected", false),
        ]
        for (read, line, warn) in cases {
            let rows = try XCTUnwrap(status(.on, signIn: read))
            XCTAssertEqual(rows.health, line, "\(read)")
            XCTAssertEqual(rows.healthWarn, warn, "\(read)")
        }
    }

    func testUnreachableUsesTheBindingLineOnHeroAndHome() throws {
        let rows = try XCTUnwrap(status(.unreachable, signIn: .health(.signedIn)))
        // The Runs-on row keeps the short form: "Open the ChargePoint app" is the row below it.
        XCTAssertEqual(rows.health, "Hearth Brain isn’t answering")
        XCTAssertEqual(rows.heroNote, HaBrainText.unreachable)
        XCTAssertEqual(rows.homeSubtitle, HaBrainText.unreachable)
        XCTAssertEqual(HaBrainText.unreachable, "Hearth Brain isn’t answering — open the ChargePoint app")
        XCTAssertNotEqual(rows.heroNote, rows.health, "the hero does not repeat the row")
        XCTAssertTrue(rows.healthWarn)
        XCTAssertEqual(rows.pill, "No answer")
        XCTAssertEqual(rows.pillTone, .warn)
    }

    func testNotAllowedUserUsesTheBrainLine() throws {
        let rows = try XCTUnwrap(status(.notAllowed))
        XCTAssertEqual(rows.health, HaBrainText.notAllowed)
        XCTAssertEqual(rows.homeSubtitle, HaBrainText.notAllowed)
        XCTAssertTrue(rows.healthWarn)
        XCTAssertEqual(rows.pill, "Not allowed")
    }

    func testHomeAssistantSignInComesFirst() throws {
        let rows = try XCTUnwrap(status(.on, haSignIn: true, signIn: .health(.signedIn), phoneUnsupported: true))
        XCTAssertEqual(rows.health, "Sign in to Home Assistant again")
        XCTAssertTrue(rows.healthWarn)
        XCTAssertEqual(rows.pill, "Sign-in issue")
    }

    func testPhoneViewOfAnotherVersionAsksForAnUpdate() throws {
        let rows = try XCTUnwrap(status(.on, signIn: .health(.signedIn), phoneUnsupported: true))
        XCTAssertEqual(rows.health, "Update Hearth to use this Hearth Brain")
        XCTAssertEqual(rows.heroNote, "Update Hearth to use this Hearth Brain")
        XCTAssertEqual(rows.homeSubtitle, "Update Hearth to use this Hearth Brain")
        XCTAssertTrue(rows.healthWarn)
        XCTAssertEqual(rows.pill, "Update")
        XCTAssertEqual(rows.pillTone, .warn)
        // A silent brain is still the first thing to say.
        XCTAssertEqual(try XCTUnwrap(status(.unreachable, phoneUnsupported: true)).pill, "No answer")
    }

    func testPills() throws {
        XCTAssertEqual(try XCTUnwrap(status(.on, signIn: .health(.signedIn))).pill, "Connected")
        XCTAssertEqual(try XCTUnwrap(status(.on, signIn: .health(.signedIn))).pillTone, .ok)
        XCTAssertEqual(try XCTUnwrap(status(.on, signIn: .health(.rejected))).pill, "Sign-in issue")
        XCTAssertEqual(try XCTUnwrap(status(.on, signIn: .health(.noCredentials))).pill, "Sign-in issue")
        XCTAssertEqual(try XCTUnwrap(status(.on, signIn: .health(.blocked))).pill, "Blocked")
        XCTAssertEqual(try XCTUnwrap(status(.on, signIn: .health(.capped))).pill, "Needs attention")
        XCTAssertEqual(try XCTUnwrap(status(.on, signIn: .health(.signingIn))).pillTone, .neutral)
        XCTAssertEqual(try XCTUnwrap(status(.on, signIn: .startingUp)).pill, "Starting up")
    }

    func testHeroNoteSaysWhatTheBrainDoesWhenAllIsWell() throws {
        XCTAssertEqual(try XCTUnwrap(status(.on, signIn: .health(.signedIn))).heroNote, CpBrainSettingsText.heroNote)
        XCTAssertEqual(try XCTUnwrap(status(.on, signIn: .startingUp)).heroNote, CpBrainSettingsText.heroNote)
    }

    // MARK: - Copy rules

    func testNoLineTruncatesOrLeaksCodes() throws {
        let reads: [CpBrainSignInRead] = [.unread, .startingUp] + CpBrainSignIn.allCases.map { .health($0) }
        var all: [CpBrainStatus] = reads.compactMap { status(.on, signIn: $0) }
        all += [CpBrainMode.notAllowed, .unreachable].compactMap { status($0) }
        all.append(try XCTUnwrap(status(.on, haSignIn: true)))
        all.append(try XCTUnwrap(status(.on, phoneUnsupported: true)))
        for rows in all {
            for line in [rows.runsOnTitle, rows.health, rows.pill, rows.homeSubtitle, rows.heroNote,
                         rows.lastSyncText(now: t0), rows.brainPageSubtitle, CpBrainSettingsText.openChargePoint,
                         CpBrainSettingsText.openChargePointSubtitle, CpBrainSettingsText.waitlistFootnote] {
                XCTAssertFalse(line.contains("…") || line.contains("..."), line)
                XCTAssertNil(line.range(of: #"\b[1-5]\d\d\b"#, options: .regularExpression), line)
            }
        }
    }

    // MARK: - Last sync

    func testLastSyncText() throws {
        let rows = try XCTUnwrap(status(.on, lastSync: t0.addingTimeInterval(-5 * 60)))
        XCTAssertEqual(rows.lastSyncText(now: t0), "5 min ago")
        XCTAssertEqual(try XCTUnwrap(status(.on, lastSync: t0)).lastSyncText(now: t0), "just now")
        XCTAssertEqual(try XCTUnwrap(status(.unreachable)).lastSyncText(now: t0), "Not yet")
    }

    func testLastSyncShowsInEveryMode() throws {
        let heard = t0.addingTimeInterval(-3 * 3600)
        for rows in [status(.unreachable, lastSync: heard), status(.notAllowed, lastSync: heard),
                     status(.on, haSignIn: true, lastSync: heard)] {
            XCTAssertEqual(try XCTUnwrap(rows).lastSyncText(now: t0), "3 h ago")
        }
    }

    // MARK: - Hearth Brain page

    func testBrainPageIsTheDashboardBrainPageOnHomeAssistant() throws {
        XCTAssertEqual(try XCTUnwrap(status(.on)).brainPage?.absoluteString, "https://home.example.com/dashboard/brain")
        XCTAssertEqual(try XCTUnwrap(status(.on, base: "https://home.example.com/")).brainPage?.absoluteString,
                       "https://home.example.com/dashboard/brain")
        XCTAssertEqual(try XCTUnwrap(status(.on, base: " http://10.0.0.5:8123// ")).brainPage?.absoluteString,
                       "http://10.0.0.5:8123/dashboard/brain")
    }

    func testNoBrainPageWithoutAUsableAddress() throws {
        XCTAssertNil(try XCTUnwrap(status(.on, base: "")).brainPage)
        XCTAssertNil(try XCTUnwrap(status(.on, base: "home.example.com")).brainPage)
        XCTAssertNil(try XCTUnwrap(status(.on, base: "ftp://home.example.com")).brainPage)
    }

    // MARK: - Home row

    func testHomeConnectionsRowSaysWhereChargePointRuns() throws {
        XCTAssertEqual(try XCTUnwrap(status(.on, signIn: .health(.signedIn))).homeSubtitle, "Runs on Hearth Brain")
        XCTAssertEqual(try XCTUnwrap(status(.on, signIn: .startingUp)).homeSubtitle, "Runs on Hearth Brain")
        XCTAssertEqual(try XCTUnwrap(status(.on, signIn: .health(.rejected))).homeSubtitle,
                       "Sign-in rejected — update it on the Hearth Brain page")
        XCTAssertEqual(try XCTUnwrap(status(.on, haSignIn: true)).homeSubtitle, "Sign in to Home Assistant again")
    }
}

/// The snapshot fields Settings reads: health, the brain's own time, and the phone view version.
final class CpBrainSnapshotReadTests: XCTestCase {
    private func read(_ json: String) -> CpBrainSnapshotRead { CpBrainSnapshotRead(json: Data(json.utf8)) }

    func testSnapshotHealthAndTimeAreRead() {
        let snapshot = read(#"{"now":"2026-12-08T09:00:00-08:00","health":"rejected","phone":{"version":1}}"#)
        XCTAssertEqual(snapshot.signIn, .health(.rejected))
        XCTAssertEqual(snapshot.taken, ISO8601DateFormatter().date(from: "2026-12-08T17:00:00Z"))
        XCTAssertFalse(snapshot.phoneUnsupported)
    }

    func testSnapshotWithNullHealthIsStartingUp() {
        XCTAssertEqual(read(#"{"now":"2026-12-08T09:00:00+00:00","health":null}"#).signIn, .startingUp)
    }

    func testUnreadableSnapshotSaysNothing() {
        XCTAssertEqual(read("nope").signIn, .unread)
        XCTAssertNil(read("nope").taken)
        XCTAssertFalse(read("nope").phoneUnsupported)
        XCTAssertEqual(read(#"{"health":"someNewState"}"#).signIn, .unread)
        XCTAssertEqual(read(#"{"health":7}"#).signIn, .unread)
        XCTAssertEqual(read(#"{}"#).signIn, .unread)
        XCTAssertNil(read(#"{"now":"yesterday"}"#).taken)
    }

    func testOnlyPhoneViewVersionOneIsRead() {
        XCTAssertFalse(read(#"{"phone":{"version":1}}"#).phoneUnsupported)
        XCTAssertFalse(read(#"{"phone":{"version":1.0}}"#).phoneUnsupported)
        for other in [#"2"#, #"0"#, #"1.5"#, #""1""#, #"true"#, #"null"#] {
            XCTAssertTrue(read(#"{"phone":{"version":"# + other + "}}").phoneUnsupported, other)
        }
        XCTAssertTrue(read(#"{"phone":{}}"#).phoneUnsupported, "a phone view without a version")
    }

    func testNoPhoneViewSaysNothingAboutTheVersion() {
        XCTAssertFalse(read(#"{"health":"signedIn"}"#).phoneUnsupported)
        XCTAssertFalse(read(#"{"phone":null}"#).phoneUnsupported)
    }
}

/// `CpBrainHeard`: when Hearth last heard from the brain, kept through later failed probes.
final class CpBrainHeardTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func store() -> CpBrainHeardStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cp-brain-heard-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return CpBrainHeardStore(storage: CpBrainModeFileStorage(directory: url))
    }

    func testNewerWinsAndOlderIsKept() {
        let stored = CpBrainHeard(scope: "a", at: t0)
        XCTAssertEqual(CpBrainHeardRule.next(stored: stored, heard: t0.addingTimeInterval(60), scope: "a")?.at,
                       t0.addingTimeInterval(60))
        XCTAssertNil(CpBrainHeardRule.next(stored: stored, heard: t0.addingTimeInterval(-60), scope: "a"))
        XCTAssertNil(CpBrainHeardRule.next(stored: stored, heard: t0, scope: "a"))
        XCTAssertEqual(CpBrainHeardRule.next(stored: nil, heard: t0, scope: "a"), CpBrainHeard(scope: "a", at: t0))
    }

    func testAnotherAccountsRecordIsNeitherShownNorKept() {
        let other = CpBrainHeard(scope: "b", at: t0.addingTimeInterval(3600))
        XCTAssertNil(CpBrainHeardRule.lastHeard(other, scope: "a"))
        XCTAssertEqual(CpBrainHeardRule.next(stored: other, heard: t0, scope: "a"), CpBrainHeard(scope: "a", at: t0))
    }

    func testStoreSurvivesAndNeverGoesBack() throws {
        let heard = store()
        XCTAssertNil(heard.lastHeard(scope: "a"))
        XCTAssertEqual(try heard.record(heard: t0, scope: "a"), t0)
        // A later read with an older brain time (or none at all) leaves the newest one.
        XCTAssertEqual(try heard.record(heard: t0.addingTimeInterval(-600), scope: "a"), t0)
        XCTAssertEqual(heard.lastHeard(scope: "a"), t0)
        XCTAssertNil(heard.lastHeard(scope: "b"))
        XCTAssertEqual(try heard.record(heard: t0.addingTimeInterval(120), scope: "a"), t0.addingTimeInterval(120))
        XCTAssertEqual(heard.lastHeard(scope: "a"), t0.addingTimeInterval(120))
    }

    func testBrainModeVerdictChangesDoNotTouchIt() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cp-brain-both-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let heard = CpBrainHeardStore(storage: CpBrainModeFileStorage(directory: dir.appendingPathComponent("heard")))
        let modes = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: dir))
        try heard.record(heard: t0, scope: "a")
        try modes.apply(probe: .unreachable, configJson: #"{"components":["hearth_brain"]}"#, scope: "a",
                        now: t0.addingTimeInterval(600))
        try modes.apply(probe: .notAllowed, configJson: nil, scope: "a", now: t0.addingTimeInterval(1200))
        XCTAssertEqual(heard.lastHeard(scope: "a"), t0)
    }
}
