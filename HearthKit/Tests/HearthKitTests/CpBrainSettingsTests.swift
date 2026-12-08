import Foundation
import XCTest
@testable import HearthKit

/// Plan Task 5: what Settings and Home say while Hearth Brain runs ChargePoint. Outside brain mode
/// there is no brain status at all, so the existing ChargePoint rows render unchanged.
final class CpBrainSettingsTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let base = "https://home.example.com"

    private func status(_ mode: CpBrainMode, haSignIn: Bool = false, signIn: CpBrainSignInRead = .unread,
                        lastSync: Date? = nil, base: String? = nil) -> CpBrainStatus? {
        CpBrainStatus(verdict: CpBrainVerdict(scope: "s", mode: mode, checkedAt: t0, haSignInNeeded: haSignIn),
                      signIn: signIn, lastSync: lastSync, haBaseUrl: base ?? self.base)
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

    func testUnreachableBrainSaysSoWhateverItLastSaid() throws {
        let rows = try XCTUnwrap(status(.unreachable, signIn: .health(.signedIn)))
        XCTAssertEqual(rows.health, "Hearth Brain isn’t answering")
        XCTAssertTrue(rows.healthWarn)
        XCTAssertEqual(rows.pill, "Not answering")
        XCTAssertEqual(rows.pillTone, .warn)
    }

    func testNotAllowedUserUsesTheBrainLine() throws {
        let rows = try XCTUnwrap(status(.notAllowed))
        XCTAssertEqual(rows.health, HaBrainText.notAllowed)
        XCTAssertTrue(rows.healthWarn)
        XCTAssertEqual(rows.pill, "Not allowed")
    }

    func testHomeAssistantSignInComesFirst() throws {
        let rows = try XCTUnwrap(status(.on, haSignIn: true, signIn: .health(.signedIn)))
        XCTAssertEqual(rows.health, "Sign in to Home Assistant again")
        XCTAssertTrue(rows.healthWarn)
        XCTAssertEqual(rows.pill, "Needs sign-in")
    }

    func testPills() throws {
        XCTAssertEqual(try XCTUnwrap(status(.on, signIn: .health(.signedIn))).pill, "Connected")
        XCTAssertEqual(try XCTUnwrap(status(.on, signIn: .health(.signedIn))).pillTone, .ok)
        XCTAssertEqual(try XCTUnwrap(status(.on, signIn: .health(.rejected))).pill, "Needs sign-in")
        XCTAssertEqual(try XCTUnwrap(status(.on, signIn: .health(.blocked))).pill, "Blocked")
        XCTAssertEqual(try XCTUnwrap(status(.on, signIn: .health(.capped))).pill, "Needs attention")
        XCTAssertEqual(try XCTUnwrap(status(.on, signIn: .health(.signingIn))).pillTone, .neutral)
        XCTAssertEqual(try XCTUnwrap(status(.on, signIn: .startingUp)).pill, "Starting up")
    }

    // MARK: - Copy rules

    func testNoLineTruncatesOrLeaksCodes() throws {
        let reads: [CpBrainSignInRead] = [.unread, .startingUp] + CpBrainSignIn.allCases.map { .health($0) }
        var all: [CpBrainStatus] = reads.compactMap { status(.on, signIn: $0) }
        all += [CpBrainMode.notAllowed, .unreachable].compactMap { status($0) }
        all.append(try XCTUnwrap(status(.on, haSignIn: true)))
        for rows in all {
            for line in [rows.runsOnTitle, rows.health, rows.pill, rows.homeSubtitle,
                         rows.lastSyncText(now: t0), rows.brainPageSubtitle, CpBrainSettingsText.heroNote,
                         CpBrainSettingsText.openChargePoint, CpBrainSettingsText.openChargePointSubtitle] {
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
        XCTAssertEqual(try XCTUnwrap(status(.unreachable)).homeSubtitle, "Hearth Brain isn’t answering")
        XCTAssertEqual(try XCTUnwrap(status(.on, signIn: .health(.rejected))).homeSubtitle,
                       "Sign-in rejected — update it on the Hearth Brain page")
    }

    // MARK: - Reading the snapshot

    func testSnapshotHealthIsRead() {
        let json = Data(#"{"now":"2026-12-08T09:00:00-08:00","health":"rejected","watchOnly":true}"#.utf8)
        let read = CpBrainSnapshotRead(json: json)
        XCTAssertEqual(read.signIn, .health(.rejected))
    }

    func testSnapshotWithNullHealthIsStartingUp() {
        let read = CpBrainSnapshotRead(json: Data(#"{"now":"2026-12-08T09:00:00+00:00","health":null}"#.utf8))
        XCTAssertEqual(read.signIn, .startingUp)
    }

    func testUnreadableSnapshotSaysNothing() {
        XCTAssertEqual(CpBrainSnapshotRead(json: Data("nope".utf8)).signIn, .unread)
        XCTAssertEqual(CpBrainSnapshotRead(json: Data(#"{"health":"someNewState"}"#.utf8)).signIn, .unread)
        XCTAssertEqual(CpBrainSnapshotRead(json: Data(#"{"health":7}"#.utf8)).signIn, .unread)
        XCTAssertEqual(CpBrainSnapshotRead(json: Data(#"{}"#.utf8)).signIn, .unread)
    }
}
