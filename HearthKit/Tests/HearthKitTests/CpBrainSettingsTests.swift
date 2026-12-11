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

    /// The Hearth Brain page row (owner copy, 2026-12-10): sign-in and place now live in this
    /// iPhone's own account rows, so the page row names what is left there.
    func testBrainPageRowNamesTheRequestLogAndAccounts() throws {
        XCTAssertEqual(CpBrainSettingsText.brainPageSubtitle, "Request log and accounts, in Home Assistant")
        XCTAssertEqual(try XCTUnwrap(status(.on)).brainPageSubtitle, CpBrainSettingsText.brainPageSubtitle)
    }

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

/// The snapshot fields Settings reads beyond the phone view: health, and the phone view version
/// (decided by Task 3's `CpBrainViewDecoder`).
final class CpBrainSnapshotReadTests: XCTestCase {
    private let now = #""now":"2026-12-08T09:00:00-08:00""#

    private func read(_ json: String) -> CpBrainSnapshotRead { CpBrainSnapshotRead(json: Data(json.utf8)) }

    func testSnapshotHealthIsRead() {
        XCTAssertEqual(read("{\(now),\"health\":\"rejected\",\"phone\":null}").signIn, .health(.rejected))
    }

    func testSnapshotWithNullHealthIsStartingUp() {
        XCTAssertEqual(read("{\(now),\"health\":null}").signIn, .startingUp)
    }

    func testUnreadableSnapshotSaysNothing() {
        XCTAssertEqual(read("nope").signIn, .unread)
        XCTAssertFalse(read("nope").phoneUnsupported)
        XCTAssertEqual(read(#"{"health":"someNewState"}"#).signIn, .unread)
        XCTAssertEqual(read(#"{"health":7}"#).signIn, .unread)
        XCTAssertEqual(read(#"{}"#).signIn, .unread)
    }

    func testAnotherPhoneViewVersionAsksForAnUpdate() {
        XCTAssertTrue(read("{\(now),\"phone\":{\"version\":2}}").phoneUnsupported)
        XCTAssertTrue(read("{\(now),\"phone\":{\"version\":0}}").phoneUnsupported)
    }

    func testVersionOneNoViewOrNoAnswerIsNotAnUpdate() {
        XCTAssertFalse(read("{\(now),\"phone\":null}").phoneUnsupported, "not read yet")
        XCTAssertFalse(read("{\(now),\"health\":\"signedIn\"}").phoneUnsupported, "an older brain")
        XCTAssertFalse(read(#"{"phone":{"version":2}}"#).phoneUnsupported, "no now: not a snapshot")
    }
}

/// Codex P1 on PR #90: the ChargePoint page's load never reaches the phone's ChargePoint read
/// (`CpLiveSnapshot.fetch` → `CpOwnedRuntime.refresh`) in brain mode.
@MainActor
final class CpSettingsLoadTests: XCTestCase {
    private final class Log { var steps: [String] = [] }

    private func load(brainAfterProbe: Bool, brainBefore: Bool = false) async -> (CpSettingsLoad.Path, [String]) {
        let log = Log()
        var brainMode = brainBefore
        let path = await CpSettingsLoad.run(
            probe: { log.steps.append("probe"); brainMode = brainAfterProbe },
            runsOnBrain: { brainMode },
            decided: { log.steps.append("decided \($0)") },
            phone: {
                log.steps.append("phone")
                XCTAssertFalse(brainMode, "CpOwnedRuntime.refresh reached in brain mode")
            },
            brain: { log.steps.append("brain") })
        return (path, log.steps)
    }

    func testBrainModeNeverReachesThePhoneRead() async {
        let (path, steps) = await load(brainAfterProbe: true)
        XCTAssertEqual(path, .brain)
        XCTAssertEqual(steps, ["probe", "decided brain", "brain"])
    }

    func testTheProbeDecidesEvenWhenTheCacheSaidPhone() async {
        // The cached verdict said "not brain mode" when the page opened; the probe found the brain.
        let (path, steps) = await load(brainAfterProbe: true, brainBefore: false)
        XCTAssertEqual(path, .brain)
        XCTAssertFalse(steps.contains("phone"))
    }

    func testOutsideBrainModeOnlyThePhoneIsRead() async {
        let (path, steps) = await load(brainAfterProbe: false, brainBefore: true)
        XCTAssertEqual(path, .phone)
        XCTAssertEqual(steps, ["probe", "decided phone", "phone"])
    }
}
