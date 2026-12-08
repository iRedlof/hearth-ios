import Foundation
import XCTest
@testable import HearthCore
import HearthCoreTestSupport

/// The account sits at the bottom of the orange rail (Android's rail footer), and a card that
/// asks for a sign-in centres "Sign in" in the rail.
final class CpRailAccountTests: XCTestCase {
    private func state(signedOut: Bool = false, reauth: Bool = false) -> CpState {
        CpState(signedOut: signedOut, account: cpAccount(hasSession: true, expired: signedOut, joinExpired: reauth),
                location: CpStoreFixture.location, now: CpNow(free: 73, inUse: 9, offline: 4, stations: 43),
                waitlist: .notQueued, charging: nil, autoOn: false)
    }

    func testTheAccountIsNamedWhenSignedInAndWhenSignedOut() {
        XCTAssertEqual(cpSnapshot(state(), email: "driver@example.invalid", checkedAt: "7:40 AM").accountName, "driver")
        XCTAssertEqual(cpSnapshot(state(reauth: true), email: "driver@example.invalid", checkedAt: "7:40 AM").accountName, "driver")
        let signedOut = cpSnapshot(state(signedOut: true), email: "driver@example.invalid", checkedAt: "7:40 AM")
        XCTAssertEqual(signedOut.accountName, "driver", "The account that was signed in is still named")
        XCTAssertEqual(signedOut.account, "Signed out")
    }

    func testNoAccountIsNamedWithoutAnEmail() {
        XCTAssertNil(cpSnapshot(state(), email: nil, checkedAt: "").accountName)
        XCTAssertNil(cpSnapshot(state(), email: "  ", checkedAt: "").accountName)
        XCTAssertNil(cpSnapshot(state(), email: "@example.invalid", checkedAt: "").accountName)
    }

    func testOnlyACardThatAsksForASignInCentresItsAnswer() {
        XCTAssertTrue(cpSnapshot(state(signedOut: true), email: nil, checkedAt: "").centresAnswer)
        XCTAssertTrue(cpSnapshot(state(reauth: true), email: nil, checkedAt: "").centresAnswer)
        XCTAssertFalse(cpSnapshot(state(), email: nil, checkedAt: "").centresAnswer)
    }

    func testBesideTheAccountInUseAndOfflineShareALine() {
        let lines = ["of 86 plugs", "9 in use", "4 offline"]
        XCTAssertEqual(cpRailDetailLines(lines, withAccount: true), ["of 86 plugs", "9 in use · 4 offline"])
        XCTAssertEqual(cpRailDetailLines(lines, withAccount: false), lines)
        XCTAssertEqual(cpRailDetailLines(["of 86 plugs"], withAccount: true), ["of 86 plugs"])
        XCTAssertEqual(cpRailDetailLines([], withAccount: true), [])
    }

    func testTheStoredCardKeepsTheAccountWhileItAsksForASignIn() throws {
        let directory = try CpStoreFixture.directory(self)
        let store = CpStateStore(directory: directory)
        var session = CpStoreFixture.session
        session.expired = true
        _ = try store.bootstrap(legacy: CpLegacyState(session: session, location: CpStoreFixture.location,
                                                      runWire: "0|0|0|7|0|||"), now: CpStoreFixture.now)
        let display = try store.snapshot(now: CpStoreFixture.now).displaySnapshot(now: CpStoreFixture.now)
        XCTAssertEqual(display.bigAnswer, "Sign in")
        XCTAssertEqual(display.accountName, "person")
        XCTAssertTrue(display.centresAnswer)
    }

    func testAnOlderStoredCardWithoutTheNameStillReads() throws {
        // Remove the field itself: the encoder's key order is not fixed, so no text match.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(CpSnapshot.sample)) as? [String: Any])
        XCTAssertNotNil(object.removeValue(forKey: "accountName"))
        let decoded = try JSONDecoder().decode(CpSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(decoded.accountName)
        XCTAssertEqual(CpSnapshot.sample.accountName, "driver")
    }
}
