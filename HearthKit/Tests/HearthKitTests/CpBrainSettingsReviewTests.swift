import Foundation
import XCTest
@testable import HearthKit

/// PR #90 stand-in review (149852e): the probe window, the probe limit, honest health tones and
/// Home's ChargePoint tile in brain mode.
@MainActor
final class CpSettingsProbeWindowTests: XCTestCase {
    /// Test-only: the limit's clock appends from its own task.
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [String] = []
        var steps: [String] { lock.withLock { kept } }
        func append(_ step: String) { lock.withLock { kept.append(step) } }
    }

    // Item 1: nothing that touches ChargePoint is live until the path is decided.

    func testChecksBeforeAnyControlWhenHomeAssistantIsSetUp() {
        XCTAssertEqual(CpSettingsLoad.phase(probeNeeded: true, decided: nil), .checking)
        XCTAssertFalse(CpSettingsLoad.phase(probeNeeded: true, decided: nil).phoneControlsLive)
        XCTAssertFalse(CpSettingsLoad.phase(probeNeeded: true, decided: .brain).phoneControlsLive)
        XCTAssertTrue(CpSettingsLoad.phase(probeNeeded: true, decided: .phone).phoneControlsLive)
    }

    func testWithoutHomeAssistantThereIsNothingToCheck() {
        XCTAssertEqual(CpSettingsLoad.phase(probeNeeded: false, decided: nil), .phone)
        XCTAssertTrue(CpSettingsLoad.phase(probeNeeded: false, decided: nil).phoneControlsLive)
    }

    func testNothingReachesThePhoneDuringTheProbe() async {
        let log = Log()
        var phase = CpSettingsLoad.phase(probeNeeded: true, decided: nil)
        await CpSettingsLoad.run(
            probe: {
                log.append("probe")
                XCTAssertFalse(phase.phoneControlsLive, "a phone ChargePoint control is live during the probe")
            },
            runsOnBrain: { false },
            decided: { path in
                phase = CpSettingsLoad.phase(probeNeeded: true, decided: path)
                log.append("decided")
            },
            phone: { log.append("phone") }, brain: {})
        XCTAssertEqual(log.steps, ["probe", "decided", "phone"])
    }

    // Item 2: the probe gets 2.5 s; then the cached verdict decides.

    func testTheProbeLimitIsShort() {
        XCTAssertEqual(CpSettingsLoad.probeLimit, .milliseconds(2500))
    }

    func testASlowProbeFallsBackToTheCachedVerdict() async {
        let log = Log()
        let (stream, finish) = AsyncStream<Void>.makeStream()
        defer { finish.finish() }
        let path = await CpSettingsLoad.run(
            probe: { for await _ in stream {} },  // never answers within the limit
            limit: .milliseconds(2500), sleep: { log.append("waited \($0)") },
            runsOnBrain: { true },  // the cached verdict
            decided: { _ in log.append("decided") },
            phone: { log.append("phone") },
            brain: { log.append("brain") })
        XCTAssertEqual(path, .brain)
        XCTAssertEqual(log.steps, ["waited 2.5 seconds", "decided", "brain"])
    }

    func testTheLimitHoldsInRealTime() async {
        let (stream, finish) = AsyncStream<Void>.makeStream()
        defer { finish.finish() }
        let start = ContinuousClock.now
        let path = await CpSettingsLoad.run(probe: { for await _ in stream {} }, limit: .milliseconds(100),
                                            runsOnBrain: { false }, decided: { _ in }, phone: {}, brain: {})
        XCTAssertEqual(path, .phone)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
    }

    func testAQuickProbeIsNotKeptWaiting() async {
        let log = Log()
        await CpSettingsLoad.run(probe: { log.append("probe") }, limit: .seconds(30),
                                 sleep: { _ in try? await Task.sleep(for: .seconds(30)) },
                                 runsOnBrain: { false }, decided: { _ in log.append("decided") },
                                 phone: {}, brain: {})
        XCTAssertEqual(log.steps, ["probe", "decided"])
    }
}

/// Item 3: an unread or failed brain answer never shows the ok tone; Home keeps the last read's
/// health. Item 4: Home's ChargePoint tile follows the brain in brain mode.
final class CpBrainHealthTests: XCTestCase {
    private let scope = CpBrainFixture.scope
    private let t0 = CpBrainFixture.t0
    private let base = "https://home.example.com"

    private func verdict(_ mode: CpBrainMode, haSignIn: Bool = false) -> CpBrainVerdict {
        CpBrainVerdict(scope: scope, mode: mode, checkedAt: t0, haSignInNeeded: haSignIn, enteredAt: t0)
    }

    private func body(health: String?, now: Date, phone: String = "null") -> Data {
        let healthJson = health.map { "\"\($0)\"" } ?? "null"
        return Data("{\"now\":\"\(CpBrainFixture.brainDate(now))\",\"health\":\(healthJson),\"phone\":\(phone)}".utf8)
    }

    func testUnreadIsNeutralNotOk() throws {
        let status = try XCTUnwrap(CpBrainStatus(verdict: verdict(.on), signIn: .unread, lastSync: nil, haBaseUrl: base))
        XCTAssertEqual(status.pillTone, .neutral)
        XCTAssertFalse(status.healthWarn)
    }

    func testAFailedReadInsideBrainModeIsNeverOk() throws {
        let status = try XCTUnwrap(CpBrainStatus(verdict: verdict(.on), signIn: .health(.signedIn),
                                                 lastReadFailed: true, lastSync: t0, haBaseUrl: base))
        XCTAssertNotEqual(status.pillTone, .ok)
        XCTAssertEqual(status.health, "Hearth Brain didn’t answer the last check")
        XCTAssertEqual(status.pill, "Not checked")
    }

    func testHealthRecordReadsTheSnapshot() throws {
        let record = try XCTUnwrap(CpBrainHealthRecord(scope: scope, json: body(health: "rejected", now: t0)))
        XCTAssertEqual(record.signIn, .health(.rejected))
        XCTAssertEqual(record.brainNow, t0)
        XCTAssertFalse(record.phoneUnsupported)
        XCTAssertEqual(try XCTUnwrap(CpBrainHealthRecord(scope: scope, json: body(health: nil, now: t0))).signIn,
                       .startingUp)
        XCTAssertTrue(try XCTUnwrap(CpBrainHealthRecord(scope: scope,
            json: body(health: "signedIn", now: t0, phone: #"{"version":2}"#))).phoneUnsupported)
        XCTAssertNil(CpBrainHealthRecord(scope: scope, json: Data("nope".utf8)), "no brain now: nothing to keep")
    }

    func testHealthRecordNewerWins() throws {
        let old = try XCTUnwrap(CpBrainHealthRecord(scope: scope, json: body(health: "signedIn", now: t0)))
        let new = try XCTUnwrap(CpBrainHealthRecord(scope: scope, json: body(health: "rejected", now: t0 + 60)))
        XCTAssertEqual(CpBrainHealthRecord.newer(stored: old, incoming: new), new)
        XCTAssertNil(CpBrainHealthRecord.newer(stored: new, incoming: old))
        let other = try XCTUnwrap(CpBrainHealthRecord(scope: "b", json: body(health: "signedIn", now: t0 - 600)))
        XCTAssertEqual(CpBrainHealthRecord.newer(stored: new, incoming: other), other, "another account replaces")
    }

    func testHomeUsesTheLastReadsStoredHealth() throws {
        let view = CpBrainFixture.record(nil, brainNow: t0)
        let health = try XCTUnwrap(CpBrainHealthRecord(scope: scope, json: body(health: "rejected", now: t0)))
        let status = try XCTUnwrap(CpBrainStatus.make(verdict: verdict(.on), view: view, health: health, haBaseUrl: base))
        XCTAssertEqual(status.signIn, .health(.rejected))
        XCTAssertEqual(status.pill, "Sign-in issue")
        XCTAssertEqual(status.lastSync, t0)
    }

    func testStaleOrForeignHealthIsNotShown() throws {
        let view = CpBrainFixture.record(nil, brainNow: t0 + 120)
        let older = try XCTUnwrap(CpBrainHealthRecord(scope: scope, json: body(health: "signedIn", now: t0)))
        XCTAssertEqual(CpBrainStatus.make(verdict: verdict(.on), view: view, health: older, haBaseUrl: base)?.signIn,
                       .unread)
        let foreign = try XCTUnwrap(CpBrainHealthRecord(scope: "b", json: body(health: "signedIn", now: t0 + 120)))
        XCTAssertEqual(CpBrainStatus.make(verdict: verdict(.on), view: view, health: foreign, haBaseUrl: base)?.signIn,
                       .unread)
        XCTAssertEqual(CpBrainStatus.make(verdict: verdict(.on), view: nil, health: older, haBaseUrl: base)?.signIn,
                       .unread, "no answer in this stint")
    }

    func testAFailedReadAfterTheAnswerShows() throws {
        let view = CpBrainFixture.record(nil, brainNow: t0, failedAt: t0 + 60)
        let health = try XCTUnwrap(CpBrainHealthRecord(scope: scope, json: body(health: "signedIn", now: t0)))
        let status = try XCTUnwrap(CpBrainStatus.make(verdict: verdict(.on), view: view, health: health, haBaseUrl: base))
        XCTAssertTrue(status.lastReadFailed)
        XCTAssertNotEqual(status.pillTone, .ok)
        XCTAssertEqual(status.lastSync, t0, "last sync is still the last answer")
    }

    func testOutsideBrainModeThereIsNoStatus() throws {
        let health = try XCTUnwrap(CpBrainHealthRecord(scope: scope, json: body(health: "signedIn", now: t0)))
        XCTAssertNil(CpBrainStatus.make(verdict: verdict(.off), view: nil, health: health, haBaseUrl: base))
        XCTAssertNil(CpBrainStatus.make(verdict: nil, view: nil, health: health, haBaseUrl: base))
    }

    // Item 4

    func testHomeTileFollowsTheBrainInBrainMode() throws {
        let ok = try XCTUnwrap(CpBrainStatus(verdict: verdict(.on), signIn: .health(.signedIn), lastSync: t0, haBaseUrl: base))
        let rejected = try XCTUnwrap(CpBrainStatus(verdict: verdict(.on), signIn: .health(.rejected), lastSync: t0,
                                                   haBaseUrl: base))
        let haSignIn = try XCTUnwrap(CpBrainStatus(verdict: verdict(.on, haSignIn: true), signIn: .unread, lastSync: t0,
                                                   haBaseUrl: base))
        let silent = try XCTUnwrap(CpBrainStatus(verdict: verdict(.unreachable), signIn: .unread, lastSync: t0,
                                                 haBaseUrl: base))
        // The phone is signed out of ChargePoint in brain mode; the widget is still set up.
        XCTAssertTrue(cpHomeChargePointSignedIn(phoneSignedIn: false, brain: ok))
        XCTAssertFalse(cpHomeNeedsSignIn(phone: .needsSignIn, brain: ok))
        XCTAssertTrue(cpHomeNeedsSignIn(phone: .connected, brain: rejected))
        XCTAssertTrue(cpHomeNeedsSignIn(phone: .connected, brain: haSignIn))
        XCTAssertFalse(cpHomeNeedsSignIn(phone: .needsSignIn, brain: silent))
    }

    func testHomeTileOutsideBrainModeIsUnchanged() {
        XCTAssertTrue(cpHomeChargePointSignedIn(phoneSignedIn: true, brain: nil))
        XCTAssertFalse(cpHomeChargePointSignedIn(phoneSignedIn: false, brain: nil))
        XCTAssertTrue(cpHomeNeedsSignIn(phone: .needsSignIn, brain: nil))
        XCTAssertFalse(cpHomeNeedsSignIn(phone: .connected, brain: nil))
    }
}
