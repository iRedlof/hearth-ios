import Foundation
import XCTest
@testable import HearthCore

/// The iPhone's offer-token requests (`cpOwnedRequest`: the snooze count read and Still here /
/// Done), incident 2026-12-09: ChargePoint's `user_status` gives the offer token already
/// percent-encoded (`%2B`, `%3D`). Encoding it again (`%` to `%25`) named no offer, so
/// `get_notification_detail` answered 200 with no `remainingSnoozeCount` and the snooze was
/// refused. Android sends the token as given (`PORTAL + "community/get_notification_detail/" + token`),
/// and so does the brain (0.2.13, `cpTokenPathSegment`).
final class CpOfferTokenPathTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    /// An obvious fake, shaped as ChargePoint gives it: already percent-encoded.
    private let encoded = "ZmFrZS1vZmZlcg%2BdG9rZW4tZmFrZQ%3D%3D"

    private func credential(target: CpObservedIdentity? = nil) -> CpRequestCredential {
        let owner = CpReadOwner(accountGeneration: "a", selectionRevision: "s", readID: "r", startedAt: now,
                                expiresAt: now.addingTimeInterval(60))
        return CpRequestCredential(authority: .read(owner), revision: "c", token: "t", userID: 7,
                                   location: nil, udid: "u", target: target)
    }

    private func held(token: String, phase: String = "PENDING_PLUG_IN") -> CpObservedIdentity {
        CpObservedIdentity(phase: phase, stationIDs: [1], token: token, deviceID: 1, port: 1,
                           startMs: 0, deadlineMs: 600_000, sessionID: nil)
    }

    private func path(_ purpose: CpRequestPurpose, target: CpObservedIdentity? = nil) throws -> String {
        let request = try cpOwnedRequest(credential(target: target), purpose: purpose)
        let url = try XCTUnwrap(request.url)
        return try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)).percentEncodedPath
    }

    private func detailPath(_ token: String) throws -> String {
        try path(.allowance(token))
    }

    // MARK: The snooze count read

    func testAnAlreadyEncodedTokenIsSentUnchanged() throws {
        XCTAssertTrue(try detailPath(encoded).hasSuffix("/community/get_notification_detail/" + encoded),
                      "never %252B: ChargePoint would find no offer")
    }

    func testARawPlusPassesThroughAsAndroidsHTTPLibrarySendsIt() throws {
        XCTAssertTrue(try detailPath("q1W2+e3R==").hasSuffix("/get_notification_detail/q1W2+e3R=="))
    }

    func testASpaceIsEncodedOnce() throws {
        XCTAssertTrue(try detailPath("a b").hasSuffix("/get_notification_detail/a%20b"))
    }

    func testTheTokenStaysOneSegment() throws {
        XCTAssertTrue(try detailPath("a/b?c#d").hasSuffix("/get_notification_detail/a%2Fb%3Fc%23d"))
    }

    func testAnEmptyOrOverLongTokenSendsNothing() {
        XCTAssertThrowsError(try detailPath(""))
        XCTAssertThrowsError(try detailPath(String(repeating: "a", count: cpTokenMaxLength + 1)))
    }

    // MARK: The shared rule (`cpTokenPathSegment`, the brain's too)

    func testTheSegmentKeepsChargePointsEscapesAndEncodesTheRestOnce() {
        XCTAssertEqual(cpTokenPathSegment("T0K3N-_.~"), "T0K3N-_.~")
        XCTAssertEqual(cpTokenPathSegment("ZTJm%2BZDc2%3D%3d"), "ZTJm%2BZDc2%3D%3d", "never encoded again")
        XCTAssertEqual(cpTokenPathSegment("q1W2+e3R/t4Y5u=="), "q1W2+e3R%2Ft4Y5u==")
        XCTAssertEqual(cpTokenPathSegment("a b?c#d%e&f"), "a%20b%3Fc%23d%25e&f")
        XCTAssertEqual(cpTokenPathSegment("100%"), "100%25")
        XCTAssertEqual(cpTokenPathSegment("%2"), "%252")
        XCTAssertEqual(cpTokenPathSegment("é"), "%C3%A9")
        XCTAssertNil(cpTokenPathSegment(""))
        XCTAssertNotNil(cpTokenPathSegment(String(repeating: "a", count: cpTokenMaxLength)))
        XCTAssertNil(cpTokenPathSegment(String(repeating: "a", count: cpTokenMaxLength + 1)))
    }

    // MARK: Still here and Done

    func testStillAndDoneSendTheTokenAsChargePointGaveIt() throws {
        for (action, prefix) in [(CpOwnedAction.still, "/community/process_rehold/1/"),
                                 (.done, "/community/process_rehold/0/")] {
            let sent = try path(.mutation(action), target: held(token: encoded))
            XCTAssertTrue(sent.hasSuffix(prefix + encoded), "\(action): \(sent)")
        }
        let fault = try path(.mutation(.still), target: held(token: encoded, phase: "CHARGING_FAULT"))
        XCTAssertTrue(fault.hasSuffix("/fr/1/" + encoded), fault)
    }

    func testStillWithAnEmptyTokenSendsNothing() {
        XCTAssertThrowsError(try path(.mutation(.still), target: held(token: "")))
    }
}
