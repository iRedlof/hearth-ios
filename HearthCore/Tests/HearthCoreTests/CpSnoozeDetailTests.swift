import Foundation
import XCTest
@testable import HearthCore

/// The snoozes left in a `get_notification_detail` reply, read as Android's `cpSnoozesLeft` reads
/// them (`response.remainingSnoozeCount` with `getInt`, so a numeric string counts too), and the
/// reply's shape for a log when it gave no count. Bodies follow Android's own tests
/// (`ChargePointStateTest`, `ChargePointReplyLogTest`) and its fake ChargePoint (`cpmodel`).
final class CpSnoozeDetailTests: XCTestCase {
    func testAndroidsFixtureReadsItsCount() {
        let held = #"{"status":1,"response":{"subscriberQueueState":"ACCEPT_PENDING","remainingSnoozeCount":1,"#
            + #""PortQueueConfigSnoozeMinTime":"600"}}"#
        XCTAssertEqual(cpSnoozesFrom(held), 1)
        let pass = #"{"response":{"remainingSnoozeCount":1,"subscriberPassCount":0,"#
            + #""subscriberQueueState":"ACCEPT_PENDING","token":"t","portQueue":{"PortQueueConfigMaxPassCount":1},"#
            + #""auto_snooze":false}}"#
        XCTAssertEqual(cpSnoozesFrom(pass), 1)
        XCTAssertEqual(cpSnoozesFrom(#"{"response":{"remainingSnoozeCount":0}}"#), 0)
    }

    /// Android's `getInt` takes a numeric string; the snooze's own re-read (`cpOwnedInteger`)
    /// already did, so Auto's read now agrees with it.
    func testANumericStringCountsAsAndroidsGetIntDoes() {
        XCTAssertEqual(cpSnoozesFrom(#"{"response":{"remainingSnoozeCount":"1"}}"#), 1)
    }

    func testNoCountIsUnknown() {
        XCTAssertNil(cpSnoozesFrom(#"{"status":0,"response":{}}"#))
        XCTAssertNil(cpSnoozesFrom(#"{"remainingSnoozeCount":1}"#), "only response.remainingSnoozeCount")
        XCTAssertNil(cpSnoozesFrom(#"{"response":{"remainingSnoozeCount":null}}"#))
        XCTAssertNil(cpSnoozesFrom(#"{"response":{"remainingSnoozeCount":true}}"#))
        XCTAssertNil(cpSnoozesFrom(#"{"response":{"remainingSnoozeCount":"one"}}"#))
        XCTAssertNil(cpSnoozesFrom("<html></html>"))
        XCTAssertNil(cpSnoozesFrom(nil))
    }

    func testTheShapeNamesKeyPathsAndTypesOnly() {
        let body = #"{"status":0,"response":{"token":"SECRET-tok%2Ben","subscriberQueueState":"PENDING_PLUG_IN","#
            + #""remainingSnoozeCount":"1","portQueue":{"PortQueueConfigMaxPassCount":1}}}"#
        let shape = cpSnoozeDetailShape(body)
        XCTAssertEqual(shape, "response.remainingSnoozeCount: expected integer, string; keys: response:object "
            + "response.portQueue:object response.remainingSnoozeCount:string response.subscriberQueueState:string "
            + "response.token:string status:number")
        XCTAssertFalse(shape.contains("SECRET"))
        XCTAssertFalse(shape.contains("PENDING_PLUG_IN"))
    }

    func testTheShapeOfAReplyWithNoResponseOrNoJSON() {
        XCTAssertEqual(cpSnoozeDetailShape(#"{"status":0,"response":{}}"#),
                       "response.remainingSnoozeCount: expected integer, absent; keys: response:object status:number")
        XCTAssertEqual(cpSnoozeDetailShape(#"{"error":"ArgumentError"}"#),
                       "response: expected object, absent; keys: error:string")
        XCTAssertEqual(cpSnoozeDetailShape(""), "empty body")
        XCTAssertEqual(cpSnoozeDetailShape("<html>x</html>"), "HTML page (14 bytes)")
        XCTAssertEqual(cpSnoozeDetailShape("[1]"), "top-level array, expected object")
    }

    /// A key that could itself be a value (an id, a token-like string) is never written out.
    func testAKeyThatLooksLikeAValueIsHidden() {
        let shape = cpSnoozeDetailShape(#"{"response":{"16235001":1,"ZmFrZS10b2tlbi1mYWtlLXRva2VuLWZha2U":2,"a b":3}}"#)
        XCTAssertFalse(shape.contains("16235001"))
        XCTAssertFalse(shape.contains("ZmFrZS"))
        XCTAssertFalse(shape.contains("a b"))
        XCTAssertTrue(shape.contains("response.<key>:number"), shape)
    }

    func testAVeryWideReplyIsCut() {
        let keys = (0..<60).map { #""k\#($0)":1"# }.joined(separator: ",")
        let shape = cpSnoozeDetailShape("{\(keys)}")
        XCTAssertTrue(shape.hasSuffix("(+20 more)"), shape)
    }
}
