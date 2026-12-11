import Foundation
import XCTest
@testable import HearthKit

/// The phone view an alert carries (brain 0.3.2, `brainState`), as the Notification Service
/// Extension applies it: the widget's cache record written as a brain read writes it, only in
/// brain mode, only for the signed-in Home Assistant account and the linked brain account, never
/// over a newer answer, never marking the stored answer failed; what the brain leaves out for
/// privacy is put back from the stored answer, and the accept mode is never lost.
final class CpBrainPushedStateTests: XCTestCase {
    private typealias F = CpBrainFixture
    private static let account = "acc_FAKE0001"

    /// The brain's own alert (`brain/Tests/.../Fixtures/push/alert-brain-state.json`; the brain's
    /// test checks it is what the brain sends, redacted).
    private func fixtureAlert() throws -> [AnyHashable: Any] {
        let url = try XCTUnwrap(Bundle.module.resourceURL?.appendingPathComponent("Fixtures/push/alert-brain-state.json"))
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [AnyHashable: Any])
    }

    private func verdict(scope: String = F.scope, mode: CpBrainMode = .on) -> CpBrainVerdict {
        CpBrainVerdict(scope: scope, mode: mode, checkedAt: F.t0, enteredAt: F.t0)
    }

    /// A pushed state for `state` as the brain sends it: the snapshot's keys, redacted
    /// (`PushBrainRedaction`'s paths), with the phone's scope, the account and the settings.
    private func pushed(_ state: CpState, scope: String = F.scope, account: String = CpBrainPushedStateTests.account,
                        now: Date = F.t0, acceptMode: String? = "lastTwoMinutes") throws -> Data {
        var body = try XCTUnwrap(try JSONSerialization.jsonObject(with: try F.body(state, now: now)) as? [String: Any])
        body["scope"] = scope
        body["accountId"] = account
        body["capabilities"] = ["auto": true, "stop": true, "widgetPush": true]
        if let acceptMode { body["settings"] = ["acceptMode": acceptMode, "watchOnly": false] }
        var phone = try XCTUnwrap(body["phone"] as? [String: Any])
        var display = try XCTUnwrap(phone["display"] as? [String: Any])
        for key in ["account", "accountName", "statusDescription", "origin", "brainOrigin"] { display[key] = nil }
        var wire = try XCTUnwrap(phone["state"] as? [String: Any])
        var account = try XCTUnwrap(wire["account"] as? [String: Any])
        account["text"] = nil
        wire["account"] = account
        if var location = wire["location"] as? [String: Any] {
            for key in ["address", "city", "state", "bounds", "deviceIds"] { location[key] = nil }
            wire["location"] = location
        }
        if var waitlist = wire["waitlist"] as? [String: Any], var offer = waitlist["offer"] as? [String: Any] {
            offer["deviceId"] = nil
            waitlist["offer"] = offer
            wire["waitlist"] = waitlist
        }
        phone["display"] = display
        phone["state"] = wire
        body["phone"] = phone
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    private func apply(_ data: Data, store: CpBrainViewStore, linked: String? = CpBrainPushedStateTests.account,
                       scope: String = F.scope, at now: Date = F.t0 + 30) async -> CpBrainPushedState.Outcome {
        await CpBrainPushedState.apply(data, scope: scope, verdict: verdict(scope: scope), linkedAccount: linked,
                                       store: store, now: { now })
    }

    // MARK: - The brain's alert

    func testTheBrainsAlertWritesTheWidgetsRecordWithItsAcceptMode() async throws {
        let store = F.viewStore(F.directory(self))
        let data = try XCTUnwrap(CpBrainPushedState.data(from: try fixtureAlert()))
        let outcome = await CpBrainPushedState.apply(data, scope: "scope-home", verdict: verdict(scope: "scope-home"),
                                                     linkedAccount: Self.account, store: store, now: { F.t0 })
        XCTAssertEqual(outcome, .applied)
        XCTAssertTrue(outcome.reloadsWidget)
        let record = try XCTUnwrap(store.current(scope: "scope-home", since: nil))
        XCTAssertEqual(record.display.bigAnswer, "You're up")
        XCTAssertEqual(record.display.keys.map(\.command), ["accept", "snooze"])
        XCTAssertEqual(record.state?.snoozesLeft, 1)
        XCTAssertEqual(record.acceptMode, .lastTwoMinutes, "the join sheet keeps the real mode")
        XCTAssertEqual(record.canStop, true)
        XCTAssertNotNil(record.plugsCheckedAt)
        XCTAssertNil(record.failedAt)
        XCTAssertNil(record.target, "nothing stored to keep: no target until the widget's own read")
        XCTAssertEqual(record.display.account, "", "the brain never sends the email's local part")
        XCTAssertEqual(record.state?.location?.address, "")
        XCTAssertTrue(CpBrainViewDecoder.takesWidgetToken(data))
    }

    func testAnAlertWithoutAStateHasNothingToWrite() {
        XCTAssertNil(CpBrainPushedState.data(from: ["aps": ["alert": ["title": "x"]]]))
        XCTAssertNil(CpBrainPushedState.data(from: ["brainState": 42]))
    }

    // MARK: - Whose it is

    func testOutsideBrainModeNothingIsWritten() async throws {
        let store = F.viewStore(F.directory(self))
        let data = try pushed(F.offered)
        for verdict in [nil, verdict(mode: .off)] {
            let outcome = await CpBrainPushedState.apply(data, scope: F.scope, verdict: verdict,
                                                         linkedAccount: Self.account, store: store)
            XCTAssertEqual(outcome, .notBrainMode)
        }
        XCTAssertNil(store.current(scope: F.scope, since: nil))
    }

    func testAnotherHomeAssistantAccountsStateIsNotWritten() async throws {
        let store = F.viewStore(F.directory(self))
        let outcome = await apply(try pushed(F.offered, scope: "scope-other"), store: store)
        XCTAssertEqual(outcome, .otherAccount)
        XCTAssertNil(store.current(scope: F.scope, since: nil))
    }

    func testAnotherBrainAccountsStateIsNotWritten() async throws {
        let store = F.viewStore(F.directory(self))
        let data = try pushed(F.offered, account: "acc_FAKE0002")
        let wrong = await apply(data, store: store)
        let unknown = await apply(try pushed(F.offered), store: store, linked: nil)
        XCTAssertEqual(wrong, .otherAccount, "the phone was linked to another account since")
        XCTAssertEqual(unknown, .otherAccount, "no known link: nothing written")
        XCTAssertNil(store.current(scope: F.scope, since: nil))
    }

    func testTheLinkIsThisInstancesOnly() {
        XCTAssertEqual(CpBrainPushedState.linkedAccount("sandbox|acc_FAKE0001", instance: .sandbox), "acc_FAKE0001")
        XCTAssertNil(CpBrainPushedState.linkedAccount("production|acc_FAKE0001", instance: .sandbox))
        XCTAssertNil(CpBrainPushedState.linkedAccount("sandbox|", instance: .sandbox))
        XCTAssertNil(CpBrainPushedState.linkedAccount(nil, instance: .sandbox))
    }

    // MARK: - What the brain leaves out

    func testWhatThePushLeavesOutComesFromTheStoredAnswer() async throws {
        let store = F.viewStore(F.directory(self))
        _ = await F.read(try F.body(F.offered, now: F.t0 - 60), store: store, since: F.t0, at: F.t0)
        let before = try XCTUnwrap(store.current(scope: F.scope, since: nil))
        let outcome = await apply(try pushed(F.offered, now: F.t0), store: store)
        XCTAssertEqual(outcome, .applied)
        let after = try XCTUnwrap(store.current(scope: F.scope, since: nil))
        XCTAssertEqual(after.brainNow, F.t0, "the pushed answer is in force")
        XCTAssertEqual(after.display.account, before.display.account)
        XCTAssertEqual(after.state?.location, before.state?.location, "address, bounds and device ids put back")
        XCTAssertEqual(after.state?.account.text, before.state?.account.text)
        XCTAssertEqual(after.state?.waitlist, before.state?.waitlist, "the offer's device id put back")
    }

    func testTheStoredTargetGoesOnOnlyForTheSameOffer() async throws {
        let store = F.viewStore(F.directory(self))
        var stored = try XCTUnwrap(try JSONSerialization.jsonObject(with: try F.body(F.offered, now: F.t0 - 60))
            as? [String: Any])
        stored["target"] = ["phase": "ACCEPT_PENDING", "deviceId": 101, "port": 1]
        _ = await F.read(try JSONSerialization.data(withJSONObject: stored), store: store, since: F.t0, at: F.t0)
        XCTAssertNotNil(store.current(scope: F.scope, since: nil)?.target)

        _ = await apply(try pushed(F.offered, now: F.t0), store: store)
        XCTAssertEqual(store.current(scope: F.scope, since: nil)?.target?.phase, "ACCEPT_PENDING", "the same offer")

        let another = F.state(.inLine(place: 1, state: "ACCEPT_PENDING", stations: 4, offer: F.offer(900), auto: false))
        _ = await apply(try pushed(another, now: F.t0 + 10), store: store)
        XCTAssertNil(store.current(scope: F.scope, since: nil)?.target, "another offer: never the old target")
    }

    func testAPushWithoutTheAcceptModeKeepsTheStoredOne() async throws {
        let store = F.viewStore(F.directory(self))
        _ = await apply(try pushed(F.offered, now: F.t0 - 60, acceptMode: "rightAway"), store: store)
        XCTAssertEqual(store.current(scope: F.scope, since: nil)?.acceptMode, .rightAway)
        _ = await apply(try pushed(F.offered, now: F.t0, acceptMode: nil), store: store)
        let record = try XCTUnwrap(store.current(scope: F.scope, since: nil))
        XCTAssertEqual(record.brainNow, F.t0)
        XCTAssertEqual(record.acceptMode, .rightAway, "never wiped by a push")
    }

    // MARK: - Order and time

    func testTheRecordIsTimedByTheStateNotTheArrival() async throws {
        let store = F.viewStore(F.directory(self))
        _ = await apply(try pushed(F.offered, now: F.t0), store: store, at: F.t0 + 300)
        let record = try XCTUnwrap(store.current(scope: F.scope, since: nil))
        XCTAssertEqual(record.receivedAt, F.t0, "the brain's reading time, not five minutes later")
        XCTAssertEqual(record.requestedAt, F.t0)
    }

    func testANewerStoredAnswerIsKept() async throws {
        let store = F.viewStore(F.directory(self))
        let newer = F.record(F.phases[0].1, brainNow: F.t0 + 60)
        try store.apply(newer, since: nil, deviceNow: F.t0 + 60)
        let outcome = await apply(try pushed(F.offered, now: F.t0), store: store, at: F.t0 + 61)
        XCTAssertEqual(outcome, .applied)
        XCTAssertEqual(store.current(scope: F.scope, since: nil), newer, "an older push never overwrites it")
    }

    func testAnUnreadableStateNeverMarksTheStoredAnswerFailed() async throws {
        let store = F.viewStore(F.directory(self))
        let kept = F.record(F.offered)
        try store.apply(kept, since: nil, deviceNow: F.t0)
        let texts = [#"{"scope":"scope-a","accountId":"acc_FAKE0001","now":"2026-12-08T09:00:00-08:00","phone":{"version":2}}"#,
                     #"{"scope":"scope-a","accountId":"acc_FAKE0001"}"#, "not json"]
        for text in texts {
            let outcome = await apply(Data(text.utf8), store: store)
            XCTAssertEqual(outcome, .unreadable, text)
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
