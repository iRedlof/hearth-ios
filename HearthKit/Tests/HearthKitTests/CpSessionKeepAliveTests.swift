import Foundation
import XCTest
@testable import HearthKit

/// How the kept ChargePoint session stays alive and what ends it, ported from Android
/// (`ChargePointRepository.refresh` / `run`, `CpClient.send`, `cpShouldRenew`).
final class CpSessionKeepAliveTests: XCTestCase {
    private static let instant = Date(timeIntervalSince1970: 200_000)
    private static let nowMs: Int64 = 200_000_000
    private static let hourMs: Int64 = 60 * 60 * 1000
    private let now = CpSessionKeepAliveTests.instant

    private func configured(renewedHoursAgo: Int64? = 1, expired: Bool = false,
                            armed: Bool = false) throws -> (CpStateStore, URL) {
        let directory = try CpStoreFixture.directory(self)
        let store = CpStateStore(directory: directory)
        var session = CpStoreFixture.session
        session.renewedAt = renewedHoursAgo.map { Self.nowMs - $0 * Self.hourMs } ?? 0
        session.expired = expired
        _ = try store.bootstrap(legacy: CpLegacyState(session: session, location: CpStoreFixture.location,
            runWire: armed ? "1|0|0|7|0|||" : "0|0|0|7|0|||"), now: now)
        return (store, directory)
    }

    private func runtime(_ store: CpStateStore, _ directory: URL, _ transport: CpScriptedTransport,
                         alerts: CpAlertLog = CpAlertLog()) -> CpOwnedRuntime {
        let instant = now
        return CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { instant },
                              onAlert: { alert, _ in alerts.add(alert) })
    }

    /// One store-level reply to a read request, as `CpOwnedHTTP.send` commits it.
    private func reply(_ store: CpStateStore, _ owner: CpReadOwner, _ purpose: CpRequestPurpose, status: Int,
                       cookie: String? = nil, host: String? = nil, alerts: CpAlertLog = CpAlertLog()) throws -> Bool {
        let credential = try XCTUnwrap(store.requestCredential(authority: .read(owner), purpose: purpose, now: now))
        let admission = try XCTUnwrap(store.authorizeAndStart(credential: credential, purpose: purpose, now: now) { _ in })
        return try store.commitResponse(admission: admission,
            metadata: CpResponseMetadata(status: status, cookie: cookie, host: host), now: now) { alert, _ in alerts.add(alert) }
    }

    // MARK: - What a 401 means, per request

    func testOnlyTheMapReadAndCommandsOtherThanJoinEndTheSession() {
        XCTAssertEqual(cpUnauthorizedEffect(.status), .signedOut)
        XCTAssertEqual(cpUnauthorizedEffect(.stations(CpStoreFixture.location.bounds)), .signedOut)
        for detail in [CpRequestPurpose.inline, .allowance("t"), .charging(42), .renew, .profile, .acknowledgement(7)] {
            XCTAssertEqual(cpUnauthorizedEffect(detail), .kept, "\(detail)")
        }
        XCTAssertEqual(cpUnauthorizedEffect(.mutation(.join)), .joinOnly)
        for action in [CpOwnedAction.leave, .accept, .snooze, .unsnooze, .stop, .still, .done] {
            XCTAssertEqual(cpUnauthorizedEffect(.mutation(action)), .signedOut, "\(action)")
        }
    }

    func testDiagnosticNamesCarryNoRequestValue() {
        XCTAssertEqual(CpRequestPurpose.allowance("secret-offer-token").diagnosticName, "snooze allowance")
        XCTAssertEqual(CpRequestPurpose.charging(987_654).diagnosticName, "charging details")
        XCTAssertEqual(CpRequestPurpose.acknowledgement(987_654).diagnosticName, "acknowledgement")
        XCTAssertEqual(CpRequestPurpose.mutation(.join).diagnosticName, "join")
    }

    func testDetailRequest401KeepsTheSessionAndNamesItself() throws {
        let details: [(CpRequestPurpose, String, String)] = [
            (.inline, "place in line", "account.chargepoint.com"),
            (.allowance("offer"), "snooze allowance", "na.chargepoint.com"),
            (.charging(42), "charging details", "internal-api-us.chargepoint.com"),
            (.renew, "renew", "webservices.chargepoint.com"),
        ]
        for (purpose, name, host) in details {
            let (store, _) = try configured()
            let alerts = CpAlertLog()
            let owner = try XCTUnwrap(store.beginRead(expected: store.snapshot(now: now).context, now: now))
            XCTAssertTrue(try reply(store, owner, purpose, status: 401, cookie: "from-refusal", host: host, alerts: alerts))
            let after = try store.snapshot(now: now)
            XCTAssertFalse(after.session.expired, name)
            XCTAssertFalse(after.session.joinExpired, name)
            XCTAssertEqual(after.session.token, CpStoreFixture.session.token, name)
            XCTAssertEqual(after.activeRead, owner, "\(name): the read carries on")
            XCTAssertEqual(after.lastUnauthorized,
                           CpUnauthorizedRecord(request: name, host: host, at: now, effect: .kept))
            XCTAssertEqual(alerts.all, [], name)
        }
    }

    func testMapHost401EndsTheSessionOnceAndNamesItself() throws {
        for purpose in [CpRequestPurpose.status, .stations(CpStoreFixture.location.bounds)] {
            let (store, _) = try configured()
            let alerts = CpAlertLog()
            let owner = try XCTUnwrap(store.beginRead(expected: store.snapshot(now: now).context, now: now))
            XCTAssertTrue(try reply(store, owner, purpose, status: 401, host: "mc.chargepoint.com", alerts: alerts))
            let after = try store.snapshot(now: now)
            XCTAssertTrue(after.session.expired)
            XCTAssertNil(after.activeRead)
            XCTAssertEqual(after.lastUnauthorized?.request, purpose.diagnosticName)
            XCTAssertEqual(after.lastUnauthorized?.host, "mc.chargepoint.com")
            XCTAssertEqual(after.lastUnauthorized?.effect, .signedOut)
            XCTAssertEqual(alerts.all, [.signedOut])
        }
    }

    func testRefusalsNeverReplaceTheCookieAndAGoodReplyRollsIt() throws {
        let (store, _) = try configured()
        let owner = try XCTUnwrap(store.beginRead(expected: store.snapshot(now: now).context, now: now))
        for status in [401, 403, 500] {
            XCTAssertTrue(try reply(store, owner, .inline, status: status, cookie: "from-\(status)"))
            XCTAssertEqual(try store.snapshot(now: now).session.token, CpStoreFixture.session.token, "\(status)")
        }
        XCTAssertTrue(try reply(store, owner, .inline, status: 200, cookie: "rolled"))
        XCTAssertEqual(try store.snapshot(now: now).session.token, "rolled")
    }

    // MARK: - A kept cookie is still read, and a good read revives it (Android markLive)

    func testExpiredSessionAdmitsOnlyTheLivenessReadAndAGoodOneRevivesIt() throws {
        let (store, _) = try configured(expired: true)
        let alerts = CpAlertLog()
        let owner = try XCTUnwrap(store.beginRead(expected: store.snapshot(now: now).context, now: now))
        XCTAssertNil(try store.requestCredential(authority: .read(owner), purpose: .inline, now: now))
        XCTAssertNil(try store.requestCredential(authority: .read(owner), purpose: .renew, now: now))
        XCTAssertTrue(try reply(store, owner, .status, status: 200, alerts: alerts))
        let revived = try store.snapshot(now: now)
        XCTAssertFalse(revived.session.expired)
        XCTAssertNotNil(try store.requestCredential(authority: .read(owner), purpose: .inline, now: now))
        XCTAssertEqual(alerts.all, [])
    }

    func testStillExpiredSessionIsNotAnnouncedAgain() throws {
        let (store, _) = try configured(expired: true)
        let alerts = CpAlertLog()
        let owner = try XCTUnwrap(store.beginRead(expected: store.snapshot(now: now).context, now: now))
        XCTAssertTrue(try reply(store, owner, .status, status: 401, alerts: alerts))
        XCTAssertTrue(try store.snapshot(now: now).session.expired)
        XCTAssertEqual(alerts.all, [], "Android tells you only on the first read that finds it signed out")
    }

    // MARK: - Renewal (Android cpShouldRenew, about once a day after a good read)

    func testRenewalIsDueAfterTwentyHoursOrWhenNeverDone() {
        XCTAssertTrue(cpShouldRenew(lastRenewedMs: 0, nowMs: Self.nowMs))
        XCTAssertFalse(cpShouldRenew(lastRenewedMs: Self.nowMs - 20 * Self.hourMs + 1, nowMs: Self.nowMs))
        XCTAssertTrue(cpShouldRenew(lastRenewedMs: Self.nowMs - 20 * Self.hourMs, nowMs: Self.nowMs))
        XCTAssertFalse(cpShouldRenew(lastRenewedMs: Self.nowMs, nowMs: Self.nowMs))
        XCTAssertEqual(CP_RENEW_AFTER_MS, 72_000_000)
    }

    func testRefreshRenewsADueSessionOnceAndKeepsTheMintedCookie() async throws {
        let (store, directory) = try configured(renewedHoursAgo: 21)
        let transport = CpScriptedTransport()
        transport.cookies["renew"] = "minted-long-lived"
        let runtime = runtime(store, directory, transport)
        let display = try await runtime.refresh(runAuto: false)
        XCTAssertEqual(display.actionLabel, "Join")
        XCTAssertEqual(transport.sent, ["status", "stations", "profile", "renew"])
        let after = try store.snapshot(now: now)
        XCTAssertEqual(after.session.renewedAt, Self.nowMs)
        XCTAssertEqual(after.session.token, "minted-long-lived")
        XCTAssertNil(after.activeRead, "The renewal gives its read lease back")
        XCTAssertNotNil(after.reading, "The reading it followed is kept")
        _ = try await runtime.refresh(runAuto: false)
        XCTAssertEqual(transport.sent, ["status", "stations", "profile", "renew", "status", "stations", "profile"])
    }

    func testRefreshRenewsASessionThatWasNeverRenewed() async throws {
        let (store, directory) = try configured(renewedHoursAgo: nil)
        let transport = CpScriptedTransport()
        _ = try await runtime(store, directory, transport).refresh(runAuto: false)
        XCTAssertEqual(transport.sent.last, "renew")
        XCTAssertEqual(try store.snapshot(now: now).session.renewedAt, Self.nowMs)
    }

    func testRefreshDoesNotRenewBeforeItIsDue() async throws {
        let (store, directory) = try configured(renewedHoursAgo: 19)
        let transport = CpScriptedTransport()
        _ = try await runtime(store, directory, transport).refresh(runAuto: false)
        XCTAssertEqual(transport.sent, ["status", "stations", "profile"])
        XCTAssertEqual(try store.snapshot(now: now).session.renewedAt, Self.nowMs - 19 * Self.hourMs)
    }

    func testFailedRenewalIsBestEffortAndTriedAgainNextTime() async throws {
        for failure in [CpScriptedFailure.status(401), .status(500), .offline] {
            let (store, directory) = try configured(renewedHoursAgo: 21)
            let transport = CpScriptedTransport()
            transport.failures["renew"] = failure
            let alerts = CpAlertLog()
            let runtime = runtime(store, directory, transport, alerts: alerts)
            let display = try await runtime.refresh(runAuto: false)
            let after = try store.snapshot(now: now)
            XCTAssertFalse(after.session.expired, "\(failure)")
            XCTAssertEqual(after.session.renewedAt, Self.nowMs - 21 * Self.hourMs, "\(failure)")
            XCTAssertNil(after.activeRead, "\(failure)")
            XCTAssertNil(after.failure, "\(failure): the read itself succeeded")
            XCTAssertFalse(display.stale, "\(failure)")
            XCTAssertEqual(alerts.all, [], "\(failure)")
            _ = try await runtime.refresh(runAuto: false)
            XCTAssertEqual(transport.sent.filter { $0 == "renew" }.count, 2, "\(failure)")
        }
    }

    func testAFailedReadDoesNotRenew() async throws {
        let (store, directory) = try configured(renewedHoursAgo: 21)
        let transport = CpScriptedTransport()
        transport.failures["status"] = .offline
        _ = try await runtime(store, directory, transport).refresh(runAuto: false)
        XCTAssertEqual(transport.sent, ["status"])
    }

    // MARK: - The read cycle of 2026-11-28 18:28:50Z, replayed

    func testAccountHost401OnPlaceInLineKeepsTheSessionAndShowsTheOffer() async throws {
        let (store, directory) = try configured()
        let transport = CpScriptedTransport()
        transport.statusBody = CpScriptedTransport.offer
        transport.failures["inline"] = .status(401)
        let alerts = CpAlertLog()
        let display = try await runtime(store, directory, transport, alerts: alerts).refresh(runAuto: false)
        let after = try store.snapshot(now: now)
        XCTAssertFalse(after.session.expired, "One 401 from the account host must not sign the person out")
        XCTAssertEqual(transport.sent, ["status", "inline", "allowance", "stations"], "The read carries on")
        XCTAssertEqual(display.bigAnswer, "You're up")
        XCTAssertEqual(display.keys.first?.command, "accept")
        XCTAssertNotEqual(display.actionLabel, "Sign in")
        XCTAssertEqual(alerts.all, [])
        XCTAssertEqual(after.lastUnauthorized, CpUnauthorizedRecord(request: "place in line",
            host: "account.chargepoint.com", at: now, effect: .kept))
    }

    func testPlaceInLineIsNotRepeatedWhenTheAccountHostStopsAnswering() async throws {
        let (store, directory) = try configured()
        let transport = CpScriptedTransport()
        transport.statusBody = CpScriptedTransport.waiting
        let runtime = runtime(store, directory, transport)
        let first = try await runtime.refresh(runAuto: false)
        XCTAssertEqual(first.bigAnswer, "#1")
        transport.failures["inline"] = .status(401)
        let second = try await runtime.refresh(runAuto: false)
        XCTAssertEqual(second.bigAnswer, "In line", "An unknown place is not shown as the old one")
        XCTAssertFalse(try store.snapshot(now: now).session.expired)
    }

    func testMapHost401SignsOutAndStopsTheRead() async throws {
        let (store, directory) = try configured()
        let transport = CpScriptedTransport()
        transport.failures["status"] = .status(401)
        let alerts = CpAlertLog()
        let display = try await runtime(store, directory, transport, alerts: alerts).refresh(runAuto: false)
        XCTAssertTrue(try store.snapshot(now: now).session.expired)
        // The kept cookie goes only to the liveness read; the site's plug counts then come
        // from the public map with no session at all.
        XCTAssertEqual(transport.sent, ["status", "stations"])
        XCTAssertEqual(transport.sentWithoutSession, ["stations"])
        XCTAssertEqual(display.bigAnswer, "Sign in")
        XCTAssertEqual(alerts.all, [.signedOut])
    }

    func testExpiredSessionIsReadAgainAndComesBackByItself() async throws {
        let (store, directory) = try configured(expired: true)
        let transport = CpScriptedTransport()
        let display = try await runtime(store, directory, transport).refresh(runAuto: false)
        XCTAssertFalse(try store.snapshot(now: now).session.expired)
        XCTAssertEqual(display.actionLabel, "Join")
        XCTAssertEqual(transport.sent, ["status", "stations", "profile"])
    }

    func testStillExpiredSessionSendsOnlyTheLivenessReadAndStaysSignedOut() async throws {
        let (store, directory) = try configured(expired: true)
        let transport = CpScriptedTransport()
        transport.failures["status"] = .status(401)
        let alerts = CpAlertLog()
        let display = try await runtime(store, directory, transport, alerts: alerts).refresh(runAuto: false)
        XCTAssertTrue(try store.snapshot(now: now).session.expired)
        // The kept cookie goes only to the liveness read; the site's plug counts then come
        // from the public map with no session at all.
        XCTAssertEqual(transport.sent, ["status", "stations"])
        XCTAssertEqual(transport.sentWithoutSession, ["stations"])
        XCTAssertEqual(display.actionLabel, "Sign in")
        XCTAssertEqual(alerts.all, [])
    }

    // MARK: - Join's 401 is "sign in to join", not a sign-out (Android joinExpired / cantJoin)

    func testJoin401AsksForSignInToJoinWithoutSigningOut() async throws {
        let (store, directory) = try configured()
        let transport = CpScriptedTransport()
        transport.failures["join"] = .status(401)
        let alerts = CpAlertLog()
        let runtime = runtime(store, directory, transport, alerts: alerts)
        _ = try await runtime.refresh(runAuto: false)
        let origin = try XCTUnwrap(store.snapshot(now: now).renderedOrigin)
        let display = try await runtime.perform(origin: origin, action: .join)
        let after = try store.snapshot(now: now)
        XCTAssertFalse(after.session.expired)
        XCTAssertTrue(after.session.joinExpired)
        XCTAssertNil(after.operation, "A refused Join is over, not uncertain")
        XCTAssertEqual(after.lastUnauthorized?.effect, .joinOnly)
        XCTAssertEqual(after.lastAction?.status, 401)
        XCTAssertEqual(after.lastAction?.outcome, "ChargePoint refused it")
        XCTAssertEqual(display.bigAnswer, "Sign in")
        XCTAssertEqual(display.actionLabel, "Sign in")
        XCTAssertEqual(alerts.all, [])
        // Reads still work, and Join stays closed while the account host keeps refusing.
        transport.failures["profile"] = .status(401)
        _ = try await runtime.refresh(runAuto: false)
        let again = try XCTUnwrap(store.snapshot(now: now).renderedOrigin)
        _ = try await runtime.perform(origin: again, action: .join)
        XCTAssertEqual(transport.sent.filter { $0 == "join" }.count, 1)
        XCTAssertEqual(try store.snapshot(now: now).lastAction?.outcome, "Sign in again to join")
    }

    func testJoinExpiredStillAcceptsAnOffer() async throws {
        let (store, directory) = try configured()
        let transport = CpScriptedTransport()
        transport.failures["join"] = .status(401)
        let runtime = runtime(store, directory, transport)
        _ = try await runtime.refresh(runAuto: false)
        _ = try await runtime.perform(origin: XCTUnwrap(store.snapshot(now: now).renderedOrigin), action: .join)
        XCTAssertTrue(try store.snapshot(now: now).session.joinExpired)
        // Joined from another device: the offer's answers go to the portal host, which still works.
        transport.statusBody = CpScriptedTransport.offer
        let offered = try await runtime.refresh(runAuto: false)
        XCTAssertEqual(offered.bigAnswer, "You're up")
        _ = try await runtime.perform(origin: XCTUnwrap(store.snapshot(now: now).renderedOrigin), action: .accept)
        XCTAssertEqual(transport.sent.filter { $0 == "accept" }.count, 1)
    }

    // MARK: - Auto's own steps are remembered for Diagnostics

    func testAutoAcceptIsRecordedAsAutosLastStepAndLeavesTheLastTapAlone() async throws {
        let (store, directory) = try configured(armed: true)
        let transport = CpScriptedTransport()
        transport.statusBody = CpScriptedTransport.offer
        transport.statusAfterAccept = CpScriptedTransport.held
        _ = try await runtime(store, directory, transport).refresh()
        XCTAssertEqual(transport.sent.filter { $0 == "accept" }.count, 1)
        let after = try store.snapshot(now: now)
        XCTAssertNil(after.lastAction, "Nobody tapped anything")
        let step = try XCTUnwrap(after.lastAutoAction)
        XCTAssertEqual(step.action, "accept")
        XCTAssertTrue(step.requestSent)
        XCTAssertEqual(step.status, 200)
        XCTAssertEqual(step.outcome, cpActionOutcomeText(.success, action: .accept))
        XCTAssertEqual(step.at, now)
    }

    func testATapDoesNotCountAsAnAutoStep() async throws {
        let (store, directory) = try configured()
        let transport = CpScriptedTransport()
        transport.statusBody = CpScriptedTransport.offer
        let runtime = runtime(store, directory, transport)
        _ = try await runtime.refresh(runAuto: false)
        _ = try await runtime.perform(origin: XCTUnwrap(store.snapshot(now: now).renderedOrigin), action: .accept)
        let after = try store.snapshot(now: now)
        XCTAssertEqual(after.lastAction?.action, "accept")
        XCTAssertNil(after.lastAutoAction)
    }

    // MARK: - Cookie names

    func testCookieValueMatchesTheWholeName() {
        XCTAssertEqual(CpClient.cookieValue("coulomb_sess=abc; Max-Age=7200; Path=/", "coulomb_sess"), "abc")
        XCTAssertEqual(CpClient.cookieValue("other=1; Path=/, coulomb_sess=abc; Path=/", "coulomb_sess"), "abc")
        XCTAssertNil(CpClient.cookieValue("x_coulomb_sess=nope; Path=/", "coulomb_sess"))
        XCTAssertEqual(CpClient.cookieValue("x_coulomb_sess=nope; Path=/, coulomb_sess=abc", "coulomb_sess"), "abc")
        XCTAssertNil(CpClient.cookieValue("coulomb_sess=; Path=/", "coulomb_sess"))
    }
}

/// The Diagnostics lines that name a refused request, so the next sign-out explains itself.
final class CpSessionDiagnosticsTests: XCTestCase {
    private func diagnostics(_ refusal: CpUnauthorizedRecord?, hoursSinceRenewal: Int? = 10) -> String {
        cpDiagnosticsText(CpDiagnosticsInput(tokenPresent: true, userIDPresent: true, expired: refusal?.effect == .signedOut,
            minutesLeft: 42, lastAttempt: nil, lastUnauthorized: refusal, hoursSinceRenewal: hoursSinceRenewal,
            appVersion: "1.0", build: "30"))
    }

    func testDiagnosticsNamesTheRequestThatWasRefusedAndWhatItDid() {
        let at = Date(timeIntervalSince1970: 1_000)
        let kept = diagnostics(CpUnauthorizedRecord(request: "place in line", host: "account.chargepoint.com",
                                                    at: at, effect: .kept))
        XCTAssertTrue(kept.contains("Last 401: place in line at \(HearthTimeFormatter.shortTime(at))"))
        XCTAssertTrue(kept.contains("401 host: account.chargepoint.com"))
        XCTAssertTrue(kept.contains("401 effect: session kept"))
        let ended = diagnostics(CpUnauthorizedRecord(request: "status", host: "mc.chargepoint.com", at: at, effect: .signedOut))
        XCTAssertTrue(ended.contains("Last 401: status at"))
        XCTAssertTrue(ended.contains("401 effect: signed out"))
        XCTAssertTrue(ended.contains("Expired: Yes"))
        let join = diagnostics(CpUnauthorizedRecord(request: "join", host: nil, at: at, effect: .joinOnly))
        XCTAssertTrue(join.contains("401 host: unknown"))
        XCTAssertTrue(join.contains("401 effect: sign in again to join"))
        XCTAssertTrue(diagnostics(nil).contains("Last 401: none recorded"))
    }

    func testDiagnosticsSaysWhenTheSessionWasLastRenewed() {
        XCTAssertTrue(diagnostics(nil, hoursSinceRenewal: 10).contains("Session renewed: 10 h ago"))
        XCTAssertTrue(diagnostics(nil, hoursSinceRenewal: nil).contains("Session renewed: never"))
        let now = Date(timeIntervalSince1970: 200_000)
        XCTAssertNil(cpHoursSinceRenewal(renewedAtMs: 0, now: now))
        XCTAssertEqual(cpHoursSinceRenewal(renewedAtMs: 200_000_000 - 36_000_000, now: now), 10)
        XCTAssertEqual(cpHoursSinceRenewal(renewedAtMs: 200_000_000 - 3_599_000, now: now), 0)
        XCTAssertEqual(cpHoursSinceRenewal(renewedAtMs: 200_000_000 + 5_000, now: now), 0, "A clock set back is not negative")
    }

    func testStoredRefusalReachesDiagnosticsWithoutAnySecret() throws {
        let now = CpStoreFixture.now
        let value = CpStateStore(directory: try CpStoreFixture.directory(self))
        let initial = try value.bootstrap(legacy: CpLegacyState(session: CpStoreFixture.session,
            location: CpStoreFixture.location, runWire: "0|0|0|7|0|||"), now: now)
        let owner = try XCTUnwrap(value.beginRead(expected: initial.context, now: now))
        let credential = try XCTUnwrap(value.requestCredential(authority: .read(owner), purpose: .status, now: now))
        let admission = try XCTUnwrap(value.authorizeAndStart(credential: credential, purpose: .status, now: now) { _ in })
        XCTAssertTrue(try value.commitResponse(admission: admission,
            metadata: CpResponseMetadata(status: 401, host: "mc.chargepoint.com"), now: now))
        let record = try XCTUnwrap(value.snapshot(now: now).lastUnauthorized)
        XCTAssertEqual(record, CpUnauthorizedRecord(request: "status", host: "mc.chargepoint.com", at: now, effect: .signedOut))
        let text = diagnostics(record)
        XCTAssertFalse(text.contains(CpStoreFixture.session.token))
        XCTAssertFalse(text.contains(CpStoreFixture.session.email))
        XCTAssertFalse(text.contains("17"), "No user id")
    }
}

// MARK: - Fixtures

final class CpAlertLog: @unchecked Sendable {
    private let lock = NSLock()
    private var alerts: [CpAlert] = []
    func add(_ alert: CpAlert) { lock.withLock { alerts.append(alert) } }
    var all: [CpAlert] { lock.withLock { alerts } }
}

enum CpScriptedFailure: Sendable { case status(Int), offline }

/// Answers each ChargePoint request by kind, records what was sent, and never reaches a network.
final class CpScriptedTransport: CpOwnedTransport, @unchecked Sendable {
    static let idle = "{\"user_status\":{}}"
    static let waiting = "{\"user_status\":{\"waitlist\":{\"state\":{\"state\":\"WAITING\"},\"stations\":[{\"deviceId\":1},{\"deviceId\":2}]}}}"
    /// Offered at 199 990 s for 20 minutes: open at the tests' 200 000 s.
    static let offer = "{\"user_status\":{\"waitlist\":{\"state\":{\"state\":\"ACCEPT_PENDING\",\"token\":\"offer\",\"deviceId\":1,\"portNo\":1,\"startTimeUTC\":199990,\"duration\":1200},\"stations\":[{\"deviceId\":1},{\"deviceId\":2}]}}}"
    static let held = "{\"user_status\":{\"waitlist\":{\"state\":{\"state\":\"PENDING_PLUG_IN\",\"token\":\"offer\",\"deviceId\":1,\"portNo\":1,\"startTimeUTC\":199990,\"duration\":1200},\"stations\":[{\"deviceId\":1},{\"deviceId\":2}]}}}"

    private let lock = NSLock()
    private var status = idle
    private var failing: [String: CpScriptedFailure] = [:]
    private var rolled: [String: String] = [:]
    private var log: [String] = []
    private var snoozes: Int?
    private var afterAccept: String?
    private var stations: String?
    private var cookieless: [String] = []

    var statusBody: String { get { lock.withLock { status } } set { lock.withLock { status = newValue } } }
    var failures: [String: CpScriptedFailure] { get { lock.withLock { failing } } set { lock.withLock { failing = newValue } } }
    var cookies: [String: String] { get { lock.withLock { rolled } } set { lock.withLock { rolled = newValue } } }
    var sent: [String] { lock.withLock { log } }
    var allowance: Int? { get { lock.withLock { snoozes } } set { lock.withLock { snoozes = newValue } } }
    /// What the status read answers once an Accept has been sent.
    var statusAfterAccept: String? { get { lock.withLock { afterAccept } } set { lock.withLock { afterAccept = newValue } } }
    /// What a stations read answers (the map reply). Nil: "{}".
    var stationsBody: String? { get { lock.withLock { stations } } set { lock.withLock { stations = newValue } } }
    /// The kinds of the requests sent with no session at all (no cookie, no session token).
    var sentWithoutSession: [String] { lock.withLock { cookieless } }

    static func kind(_ request: URLRequest) -> String {
        let path = request.url?.path ?? ""
        if path.hasSuffix("/inlinestatus") { return "inline" }
        if path.hasSuffix("/waitlist/join") { return "join" }
        if path.hasSuffix("/waitlist/leave") { return "leave" }
        if path.hasSuffix("/acceptV2") { return "accept" }
        if path.hasSuffix("/snoozeV2") { return "snooze" }
        if path.contains("/get_notification_detail/") { return "allowance" }
        if path.hasSuffix("/mobileapi/v5") { return "renew" }
        if path.hasSuffix("/profile/user") { return "profile" }
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return body?["user_status"] != nil ? "status" : "stations"
    }

    func prepare(_ request: URLRequest) throws -> any CpPreparedRequest {
        let kind = Self.kind(request)
        let url = try XCTUnwrap(request.url)
        let anonymous = request.value(forHTTPHeaderField: "Cookie") == nil
            && request.value(forHTTPHeaderField: "cp-session-token") == nil
        return CpScriptedPrepared(url: url, body: body(kind), failure: failures[kind], cookie: cookies[kind]) { [self] in
            lock.withLock {
                log.append(kind)
                if anonymous { cookieless.append(kind) }
                if kind == "accept", let afterAccept { status = afterAccept }
            }
        }
    }

    private func body(_ kind: String) -> String {
        switch kind {
        case "status": return statusBody
        case "inline": return "{\"positionInline\":1}"
        case "allowance": return allowance.map { "{\"response\":{\"remainingSnoozeCount\":\($0)}}" } ?? "{}"
        case "accept", "snooze": return "{\"result\":true,\"response\":{\"success\":true}}"
        case "stations": return stationsBody ?? "{}"
        default: return "{}"
        }
    }
}

private struct CpScriptedPrepared: CpPreparedRequest {
    let url: URL
    let body: String
    let failure: CpScriptedFailure?
    let cookie: String?
    let onStart: @Sendable () -> Void
    func start() { onStart() }
    func cancel() {}
    func response() async throws -> (Data, HTTPURLResponse) {
        var code = 200
        switch failure {
        case .offline: throw URLError(.notConnectedToInternet)
        case .status(let value): code = value
        case nil: break
        }
        let headers = cookie.map { ["Set-Cookie": "coulomb_sess=\($0); Max-Age=7200; Path=/"] }
        guard let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: headers) else {
            throw URLError(.badServerResponse)
        }
        return (Data(body.utf8), response)
    }
}
