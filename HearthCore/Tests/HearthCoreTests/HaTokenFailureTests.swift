import XCTest
@testable import HearthCore

/// QA-94 review (F-106): "Sign in" only when the cause really is auth. Home Assistant's /auth/token
/// refusing the grant (400, an invalid or revoked refresh token) or the client (401) means sign in
/// again; a 5xx or 429 while Home Assistant restarts is it being unavailable, which ↻ (Check again)
/// answers, never a sign-in.
final class HaTokenFailureTests: XCTestCase {
    func testARefusedGrantIsSignedOut() {
        for code in [400, 401] {
            let error = haTokenFailure(code: code)
            XCTAssertEqual(error.message, "Signed out: sign in again", "\(code)")
            XCTAssertEqual(error.code, code)
            XCTAssertTrue(beaconNeedsSignIn(error.message), "\(code)")
        }
    }

    func testARestartingHomeAssistantIsUnavailableNotSignedOut() {
        for code in [429, 500, 502, 503, 504] {
            let error = haTokenFailure(code: code)
            XCTAssertEqual(error.message, HaClientText.unavailable, "\(code)")
            XCTAssertEqual(error.code, code)
            XCTAssertFalse(beaconNeedsSignIn(error.message), "\(code): a restart is no sign-in")
            XCTAssertFalse(beaconNeedsSettings(error.message), "\(code): nor Settings; ↻ reads again")
        }
    }

    func testAnOddRefusalStillSaysSignInFailed() {
        let error = haTokenFailure(code: 403)
        XCTAssertEqual(error.message, "Sign-in failed (403)")
        XCTAssertTrue(beaconNeedsSignIn(error.message))
    }

    /// A widget's stored read may still carry the old wording from before this build.
    func testAnOldRestartFailureStoredBeforeThisBuildIsNoSignIn() {
        for message in ["Sign-in failed (503)", "Sign-in failed (429)", "Sign-in failed (500)"] {
            XCTAssertFalse(beaconNeedsSignIn(message), message)
            XCTAssertFalse(beaconNeedsSettings(message), message)
        }
        XCTAssertTrue(beaconNeedsSignIn("Sign-in failed (403)"))
        XCTAssertTrue(beaconNeedsSignIn("Sign-in failed (no token)"))
        XCTAssertTrue(beaconNeedsSignIn("Signed out: sign in again"))
    }
}
