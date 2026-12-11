import Foundation
import XCTest
@testable import HearthKit

/// The phone view an alert carries (brain 0.3.2, `brainState`), as the Notification Service
/// Extension applies it: the widget's cache record written exactly as a brain read writes it,
/// only in brain mode, only for the signed-in account, never over a newer answer, and never
/// marking the stored answer failed.
final class CpBrainPushedStateTests: XCTestCase {
    private typealias F = CpBrainFixture

    /// The brain's own alert (`brain/Tests/.../Fixtures/push/alert-brain-state.json`, the brain's
    /// test checks it is what the brain sends).
    private func fixtureAlert() throws -> [AnyHashable: Any] {
        let url = try XCTUnwrap(Bundle.module.resourceURL?.appendingPathComponent("Fixtures/push/alert-brain-state.json"))
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [AnyHashable: Any])
    }

    private func verdict(scope: String = "scope-home", mode: CpBrainMode = .on) -> CpBrainVerdict {
        CpBrainVerdict(scope: scope, mode: mode, checkedAt: F.t0, enteredAt: F.t0)
    }

    /// A pushed state for `state`, as the brain writes it for the phone's `scope`.
    private func pushed(_ state: CpState, scope: String = F.scope, now: Date = F.t0) throws -> Data {
        var body = try XCTUnwrap(try JSONSerialization.jsonObject(with: try F.body(state, now: now)) as? [String: Any])
        body["scope"] = scope
        body["capabilities"] = ["auto": true, "stop": true, "widgetPush": true]
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    func testTheBrainsAlertWritesTheWidgetsRecord() async throws {
        let store = F.viewStore(F.directory(self))
        let data = try XCTUnwrap(CpBrainPushedState.data(from: try fixtureAlert()))
        let outcome = await CpBrainPushedState.apply(data, scope: "scope-home", verdict: verdict(), store: store,
                                                     now: { F.t0 })
        XCTAssertEqual(outcome, .applied)
        XCTAssertTrue(outcome.reloadsWidget)
        let record = try XCTUnwrap(store.current(scope: "scope-home", since: F.t0))
        XCTAssertEqual(record.display.bigAnswer, "You're up")
        XCTAssertEqual(record.display.keys.map(\.command), ["accept", "snooze"])
        XCTAssertEqual(record.state?.snoozesLeft, 1)
        XCTAssertEqual(record.target?.phase, "ACCEPT_PENDING")
        XCTAssertEqual(record.canStop, true)
        XCTAssertNil(record.stopTarget)
        XCTAssertNotNil(record.plugsCheckedAt)
        XCTAssertEqual(record.receivedAt, F.t0)
        XCTAssertNil(record.failedAt)
        XCTAssertTrue(CpBrainViewDecoder.takesWidgetToken(data))
    }

    func testAnAlertWithoutAStateHasNothingToWrite() {
        XCTAssertNil(CpBrainPushedState.data(from: ["aps": ["alert": ["title": "x"]]]))
        XCTAssertNil(CpBrainPushedState.data(from: ["brainState": 42]))
    }

    func testItIsTheSameRecordABrainReadWrites() async throws {
        let pushedStore = F.viewStore(F.directory(self))
        let readStore = F.viewStore(F.directory(self))
        let data = try pushed(F.offered)
        _ = await CpBrainPushedState.apply(data, scope: F.scope, verdict: verdict(scope: F.scope), store: pushedStore,
                                           now: { F.t0 })
        _ = await F.read(data, store: readStore, since: F.t0)
        XCTAssertEqual(pushedStore.current(scope: F.scope, since: nil), readStore.current(scope: F.scope, since: nil))
    }

    func testOutsideBrainModeNothingIsWritten() async throws {
        let store = F.viewStore(F.directory(self))
        let data = try pushed(F.offered)
        for verdict in [nil, verdict(scope: F.scope, mode: .off)] {
            let outcome = await CpBrainPushedState.apply(data, scope: F.scope, verdict: verdict, store: store)
            XCTAssertEqual(outcome, .notBrainMode)
        }
        XCTAssertNil(store.current(scope: F.scope, since: nil))
    }

    func testAnotherAccountsStateIsNotWritten() async throws {
        let store = F.viewStore(F.directory(self))
        let outcome = await CpBrainPushedState.apply(try pushed(F.offered, scope: "scope-other"), scope: F.scope,
                                                     verdict: verdict(scope: F.scope), store: store)
        XCTAssertEqual(outcome, .otherAccount)
        XCTAssertNil(store.current(scope: F.scope, since: nil))
    }

    func testANewerStoredAnswerIsKept() async throws {
        let store = F.viewStore(F.directory(self))
        let newer = F.record(F.phases[0].1, brainNow: F.t0 + 60)
        try store.apply(newer, since: nil, deviceNow: F.t0 + 60)
        let outcome = await CpBrainPushedState.apply(try pushed(F.offered, now: F.t0), scope: F.scope,
                                                     verdict: verdict(scope: F.scope), store: store, now: { F.t0 + 61 })
        XCTAssertEqual(outcome, .applied)
        XCTAssertEqual(store.current(scope: F.scope, since: nil), newer, "an older push never overwrites it")
    }

    func testAnUnreadableStateNeverMarksTheStoredAnswerFailed() async throws {
        let store = F.viewStore(F.directory(self))
        let kept = F.record(F.offered)
        try store.apply(kept, since: nil, deviceNow: F.t0)
        for text in [#"{"scope":"scope-a","now":"2026-12-08T09:00:00-08:00","phone":{"version":2}}"#, "not json"] {
            let outcome = await CpBrainPushedState.apply(Data(text.utf8), scope: F.scope,
                                                         verdict: verdict(scope: F.scope), store: store)
            XCTAssertEqual(outcome, .unreadable)
        }
        XCTAssertEqual(store.current(scope: F.scope, since: nil), kept)
        XCTAssertNil(store.current(scope: F.scope, since: nil)?.failedAt)
    }

    func testTheSnapshotSaysWhetherTheBrainTakesAWidgetToken() {
        XCTAssertTrue(CpBrainViewDecoder.takesWidgetToken(Data(#"{"capabilities":{"stop":true,"widgetPush":true}}"#.utf8)))
        XCTAssertFalse(CpBrainViewDecoder.takesWidgetToken(Data(#"{"capabilities":{"stop":true}}"#.utf8)))
        XCTAssertFalse(CpBrainViewDecoder.takesWidgetToken(Data(#"{"capabilities":{"widgetPush":"yes"}}"#.utf8)))
        XCTAssertTrue(CpBrainViewDecoder.canStop(Data(#"{"capabilities":{"stop":true,"widgetPush":"yes"}}"#.utf8)),
                      "a damaged flag never hides the other")
    }
}
