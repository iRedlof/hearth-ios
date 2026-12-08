import Foundation
import XCTest
@testable import HearthKit
@testable import HearthCore
import HearthCoreTestSupport

/// The account host (profile, Join, Leave) drops its session about two hours after a web sign-in
/// while the map keeps answering. Android asks it on every idle read so the card says "Sign in"
/// up front instead of offering a Join that dead-ends (`ChargePointRepository.refresh`, cantJoin):
/// 401 → can't join; OK → clear; any other error → the last verdict stands; never asked in line.
final class CpJoinCheckTests: XCTestCase {
    private static let instant = Date(timeIntervalSince1970: 200_000)
    private static let nowMs: Int64 = 200_000_000
    private let now = CpJoinCheckTests.instant

    private func configured(joinExpired: Bool = false) throws -> (CpStateStore, URL) {
        let directory = try CpStoreFixture.directory(self)
        let store = CpStateStore(directory: directory)
        var session = CpStoreFixture.session
        session.renewedAt = Self.nowMs - 60 * 60 * 1000
        session.joinExpired = joinExpired
        _ = try store.bootstrap(legacy: CpLegacyState(session: session, location: CpStoreFixture.location,
            runWire: "0|0|0|7|0|||"), now: now)
        return (store, directory)
    }

    private func runtime(_ store: CpStateStore, _ directory: URL, _ transport: CpScriptedTransport,
                         alerts: CpAlertLog = CpAlertLog()) -> CpOwnedRuntime {
        let instant = now
        return CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { instant },
                              onAlert: { alert, _ in alerts.add(alert) })
    }

    private func reply(_ store: CpStateStore, _ owner: CpReadOwner, status: Int, cookie: String? = nil,
                       alerts: CpAlertLog = CpAlertLog()) throws -> Bool {
        let credential = try XCTUnwrap(store.requestCredential(authority: .read(owner), purpose: .joinCheck, now: now))
        let admission = try XCTUnwrap(store.authorizeAndStart(credential: credential, purpose: .joinCheck, now: now) { _ in })
        return try store.commitResponse(admission: admission,
            metadata: CpResponseMetadata(status: status, cookie: cookie, host: "account.chargepoint.com"),
            now: now) { alert, _ in alerts.add(alert) }
    }

    // MARK: - What the reply means

    func testARefusedJoinCheckMeansOnlyJoiningNeedsSignIn() {
        XCTAssertEqual(cpUnauthorizedEffect(.joinCheck), .joinOnly)
        XCTAssertEqual(CpRequestPurpose.joinCheck.diagnosticName, "join check")
    }

    func testJoinCheckAsksTheAccountHostForTheProfile() throws {
        let owner = CpReadOwner(accountGeneration: "a", selectionRevision: "s", readID: "r", startedAt: now,
                                expiresAt: now.addingTimeInterval(60))
        let credential = CpRequestCredential(authority: .read(owner), revision: "c", token: "t", userID: 7,
                                             location: nil, udid: "u", target: nil)
        let request = try cpOwnedRequest(credential, purpose: .joinCheck)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.host, "account.chargepoint.com")
        XCTAssertEqual(request.url?.path.hasSuffix("/v1/driver/profile/user"), true)
    }

    func testRefusalSetsCantJoinQuietlyAndKeepsTheSession() throws {
        let (store, _) = try configured()
        let alerts = CpAlertLog()
        let owner = try XCTUnwrap(store.beginRead(expected: store.snapshot(now: now).context, now: now))
        XCTAssertTrue(try reply(store, owner, status: 401, cookie: "from-refusal", alerts: alerts))
        let after = try store.snapshot(now: now)
        XCTAssertTrue(after.session.joinExpired)
        XCTAssertFalse(after.session.expired)
        XCTAssertTrue(after.session.isSignedIn, "Reads and offer answers still work")
        XCTAssertEqual(after.session.token, CpStoreFixture.session.token)
        XCTAssertEqual(after.activeRead, owner)
        XCTAssertEqual(after.lastUnauthorized, CpUnauthorizedRecord(request: "join check",
            host: "account.chargepoint.com", at: now, effect: .joinOnly))
        XCTAssertEqual(alerts.all, [])
    }

    func testAGoodAnswerClearsCantJoin() throws {
        let (store, _) = try configured(joinExpired: true)
        let owner = try XCTUnwrap(store.beginRead(expected: store.snapshot(now: now).context, now: now))
        XCTAssertTrue(try reply(store, owner, status: 200))
        XCTAssertFalse(try store.snapshot(now: now).session.joinExpired)
    }

    func testAnyOtherFailureLeavesTheLastVerdict() throws {
        for kept in [true, false] {
            for status in [403, 429, 500, 503] {
                let (store, _) = try configured(joinExpired: kept)
                let owner = try XCTUnwrap(store.beginRead(expected: store.snapshot(now: now).context, now: now))
                XCTAssertTrue(try reply(store, owner, status: status))
                XCTAssertEqual(try store.snapshot(now: now).session.joinExpired, kept, "\(status)")
            }
        }
    }

    // MARK: - When the read asks

    func testIdleReadFindsTheDeadAccountSessionBeforeAnyoneTapsJoin() async throws {
        let (store, directory) = try configured()
        let transport = CpScriptedTransport()
        transport.failures["profile"] = .status(401)
        let alerts = CpAlertLog()
        let display = try await runtime(store, directory, transport, alerts: alerts).refresh(runAuto: false)
        XCTAssertEqual(transport.sent, ["status", "stations", "profile"])
        let after = try store.snapshot(now: now)
        XCTAssertTrue(after.session.joinExpired)
        XCTAssertFalse(after.session.expired)
        XCTAssertNil(after.activeRead, "The check gives its read lease back")
        XCTAssertNotNil(after.reading, "The reading it followed is kept")
        XCTAssertEqual(display.bigAnswer, "Sign in")
        XCTAssertEqual(display.actionLabel, "Sign in")
        XCTAssertFalse(display.keys.contains { $0.command == "join" }, "No Join that would dead-end at sign-in")
        XCTAssertEqual(alerts.all, [])
    }

    func testIdleReadClearsCantJoinOnceTheAccountHostAnswersAgain() async throws {
        let (store, directory) = try configured(joinExpired: true)
        let transport = CpScriptedTransport()
        let display = try await runtime(store, directory, transport).refresh(runAuto: false)
        XCTAssertEqual(transport.sent, ["status", "stations", "profile"])
        XCTAssertFalse(try store.snapshot(now: now).session.joinExpired)
        XCTAssertEqual(display.actionLabel, "Join")
    }

    func testIdleReadKeepsTheVerdictWhenTheCheckCannotBeMade() async throws {
        for failure in [CpScriptedFailure.status(500), .offline] {
            for kept in [true, false] {
                let (store, directory) = try configured(joinExpired: kept)
                let transport = CpScriptedTransport()
                transport.failures["profile"] = failure
                _ = try await runtime(store, directory, transport).refresh(runAuto: false)
                let after = try store.snapshot(now: now)
                XCTAssertEqual(after.session.joinExpired, kept, "\(failure)")
                XCTAssertNil(after.activeRead)
                XCTAssertNotNil(after.reading, "A failed check never spoils a good reading")
            }
        }
    }

    func testAReadInLineNeverAsksTheAccountHost() async throws {
        let (store, directory) = try configured(joinExpired: true)
        let transport = CpScriptedTransport()
        transport.statusBody = CpScriptedTransport.waiting
        transport.failures["profile"] = .status(401)
        _ = try await runtime(store, directory, transport).refresh(runAuto: false)
        XCTAssertFalse(transport.sent.contains("profile"))
        XCTAssertTrue(try store.snapshot(now: now).session.joinExpired, "The last verdict stands while in line")
    }

    func testAFailedReadNeverAsksTheAccountHost() async throws {
        let (store, directory) = try configured()
        let transport = CpScriptedTransport()
        transport.failures["status"] = .status(500)
        _ = try await runtime(store, directory, transport).refresh(runAuto: false)
        XCTAssertEqual(transport.sent, ["status"])
    }

    // MARK: - What the app says

    func testConnectionsRowDoesNotSayConnectedWhenJoiningNeedsSignIn() {
        var session = CpStoreFixture.session
        XCTAssertEqual(cpConnectionStatus(for: session), .connected)
        session.joinExpired = true
        XCTAssertEqual(cpConnectionStatus(for: session), .needsSignIn)
    }

    func testSignInRowNeverSaysSignedInWhenASignInIsNeeded() {
        var session = CpStoreFixture.session
        XCTAssertEqual(cpSignInRowSubtitle(session: session, minutesLeft: nil), "Signed in")
        XCTAssertEqual(cpSignInRowSubtitle(session: session, minutesLeft: 45), "Good for 45 min · then sign in again")
        XCTAssertEqual(cpSignInRowSubtitle(session: session, minutesLeft: 60), "Good for 1 hour · then sign in again")
        XCTAssertEqual(cpSignInRowSubtitle(session: session, minutesLeft: 190), "Good for 3 hours · then sign in again")
        session.joinExpired = true
        XCTAssertEqual(cpSignInRowSubtitle(session: session, minutesLeft: 190), "Sign in again to join the waitlist")
        session.expired = true
        XCTAssertEqual(cpSignInRowSubtitle(session: session, minutesLeft: nil), "Signed out by ChargePoint · sign in again")
        session.token = ""
        XCTAssertEqual(cpSignInRowSubtitle(session: session, minutesLeft: nil), "Not signed in")
    }
}
