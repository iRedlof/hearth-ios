import Foundation
import HearthCore
import Testing
@testable import HearthKit

/// A panel that answers each read with the next of `states` (the last one stays; nil: unreadable), and
/// counts the Arms it is sent.
private actor Panel {
    private var states: [String?]
    private let error: (any Error)?
    private(set) var sends = 0
    private(set) var reads = 0
    init(_ states: [String?], sendFails error: (any Error)? = nil) { self.states = states; self.error = error }

    func read() throws -> HaStateReading {
        reads += 1
        guard let state = states.count > 1 ? states.removeFirst() : states[0] else { throw URLError(.timedOut) }
        let json = #"{"entity_id":"alarm_control_panel.home","state":"\#(state)","attributes":{"supported_features":63}}"#
        return HaStateReading(entityID: "alarm_control_panel.home", json: json, checkedAt: Date(timeIntervalSince1970: 1))
    }
    func send() throws { sends += 1; if let error { throw error } }
}

@Suite("Safety alerts' Arm retry: at most one more send, then exactly one ending (QA-213)")
struct ArmSafetyRetryTests {
    private static func run(_ panel: Panel, action: String = "armHome", moved: Bool = false, maySend: Bool = true) async -> ArmRetryEnding {
        await runArmSafetyRetry(entityID: "alarm_control_panel.home", action: action, moved: moved, maySend: { maySend },
                                read: { try await panel.read() }, send: { _ in try await panel.send() }, wait: {})
    }

    @Test("Each ending, how often it was sent, and what is said", arguments: [
        (["disarmed"], ArmRetryEnding.notArmed, 1, "Home alarm won't arm (Home)"),
        (["disarmed", "disarmed", "arming", "armed_home"], .armed, 1, nil),
        (["armed_home"], .armed, 0, nil),
        (["disarmed", "armed_away"], .otherMode("armed_away"), 1, "Armed away instead"),
        (["arming", "armed_home"], .armed, 0, nil),
        (["arming"], .stillArming, 0, nil),
        (["disarmed", "arming", "disarmed"], .notArmed, 1, "Home alarm won't arm (Home)"),
        // It started: a fall-back is told, never sent again.
        (["arming", "disarmed"], .notArmed, 0, "Home alarm won't arm (Home)"),
        (["pending", "armed_home"], .armed, 0, nil),
        (["pending", "disarmed"], .notArmed, 0, "Home alarm won't arm (Home)"),
        ([nil], .unknown, 0, "Couldn't confirm the alarm armed"),
        (["unavailable"], .unknown, 0, "Couldn't confirm the alarm armed"),
        ([nil, "disarmed", "armed_home"], .armed, 1, nil),
        (["disarmed", nil], .unknown, 1, "Couldn't confirm the alarm armed"),
        (["triggered"], .triggered, 0, nil),
    ] as [([String?], ArmRetryEnding, Int, String?)])
    func endings(_ states: [String?], _ ending: ArmRetryEnding, _ sends: Int, _ title: String?) async {
        let panel = Panel(states)
        let result = await Self.run(panel)
        #expect(result == ending)
        #expect(await panel.sends == sends)
        #expect(ArmSafetyText.alert(result, action: "armHome")?.title == title)
    }

    @Test("Whatever its one send answers, it is never sent again", arguments: [
        HaError(HaClientText.notSent, code: 401), HaError("Signed out", code: 401), HaError("no", code: 400),
        HaError("bad", code: 502), URLError(.timedOut), WidgetNotSent(), CancellationError(),
    ] as [any Error])
    func sentOnce(_ error: any Error) async {
        let panel = Panel(["disarmed"], sendFails: error)
        #expect(await Self.run(panel) == .notArmed)
        #expect(await panel.sends == 1)
        #expect(await panel.reads == 11)   // it may have worked anyway: the readings decide
    }

    @Test("An Arm that already moved, or was taken over, is not sent; the ending is still told")
    func mayNotSend() async {
        for (moved, maySend) in [(true, true), (false, false)] {
            let panel = Panel(["disarmed"])
            #expect(await Self.run(panel, moved: moved, maySend: maySend) == .notArmed)
            #expect(await panel.sends == 0)
            #expect(await panel.reads == 1)
        }
    }

    @Test("Never for Disarm or a lock")
    func armsOnly() async {
        for action in ["disarm", "unlock", "lock", ""] {
            let panel = Panel(["disarmed"])
            #expect(await Self.run(panel, action: action) == .unknown)
            #expect(await panel.sends + panel.reads == 0)
        }
    }

    @Test("Cancelled by iOS: nothing more is sent, and it says it doesn't know")
    func cancelled() async {
        let panel = Panel(["disarmed"])
        let retry = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await Self.run(panel)
        }
        #expect(await retry.value == .unknown)
        #expect(await panel.sends == 0)
        let during = Panel(["disarmed"])
        let ending = await runArmSafetyRetry(entityID: "alarm_control_panel.home", action: "armHome", moved: false, maySend: { true },
            read: { try await during.read() }, send: { _ in try await during.send() }, wait: { throw CancellationError() })
        #expect(ending == .unknown)
        #expect(await during.sends == 1)
    }

    @Test("What counts as moving")
    func moving() {
        for state in ["arming", "pending", "triggered", "armed_home", "armed_away"] { #expect(armMoved(state)) }
        for state in ["disarmed", "disarming", "unavailable", "unknown", nil] { #expect(!armMoved(state)) }
    }

    // MARK: Whose it is

    private static let config = HaConfig(baseUrl: "https://home.example", token: "t", entityId: "alarm_control_panel.home", lockId: "lock.front")

    private static func store() -> HaStateStore {
        HaStateStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                     initialConfig: config, initialScope: "home")
    }

    @Test("The failed step is over, and the retry may still send: the bug was asking whether it was pending")
    func afterTheStepEnded() throws {
        let store = Self.store(), before = try store.snapshot()
        let begun = try #require(try store.beginAlarmOperation(expectedScope: "home", expectedRevision: before.alarmRevision,
                                                              entityID: Self.config.entityId, action: "armHome"))
        let id = try #require(begun.alarmOperation).id
        _ = try store.finishAlarmOperation(expectedScope: "home", operationID: id, error: "Couldn't confirm · Refresh to check")
        let ended = try store.snapshot()
        #expect(ended.alarmOperation?.pending == false)
        #expect(armRetryMaySend(ended, scope: "home", config: Self.config, operationID: id))
        #expect(armRetryIsOurs(ended, scope: "home", config: Self.config, operationID: id))
        #expect(!armRetryMaySend(ended, scope: "home", config: Self.config, operationID: id, now: .now.addingTimeInterval(91)))
        #expect(!armRetryMaySend(ended, scope: "other", config: Self.config, operationID: id))
        #expect(!armRetryIsOurs(ended, scope: "other", config: Self.config, operationID: id))
        var signedInAgain = Self.config
        signedInAgain.token = "another"
        #expect(!armRetryMaySend(ended, scope: "home", config: signedInAgain, operationID: id))

        // A Lock tapped meanwhile stops the send, not the alert.
        _ = try store.beginAlarmOperation(expectedScope: "home", expectedRevision: ended.alarmRevision, entityID: "lock.front", action: "lock")
        let locking = try store.snapshot()
        #expect(locking.alarmOperation?.action == "lock")
        #expect(!armRetryMaySend(locking, scope: "home", config: Self.config, operationID: id))
        #expect(armRetryIsOurs(locking, scope: "home", config: Self.config, operationID: id))
    }

    @Test("A newer command for the alarm takes over: no send, no alert")
    func newerCommand() throws {
        let store = Self.store()
        func begin(_ action: String) throws -> String {
            let begun = try store.beginAlarmOperation(expectedScope: "home", expectedRevision: try store.snapshot().alarmRevision,
                                                      entityID: Self.config.entityId, action: action)
            return try #require(begun?.alarmOperation).id
        }
        let first = try begin("armHome")
        _ = try store.finishAlarmOperation(expectedScope: "home", operationID: first, error: "x")
        let second = try begin("armAway"), now = try store.snapshot()
        #expect(!armRetryMaySend(now, scope: "home", config: Self.config, operationID: first))
        #expect(!armRetryIsOurs(now, scope: "home", config: Self.config, operationID: first))
        // The first one's retry can't clear the second.
        _ = try store.finishAlarmOperation(expectedScope: "home", operationID: second, error: "y")
        try store.clearArmFailure(expectedScope: "home", operationID: first)
        #expect(try store.snapshot().alarmOperation?.error == "y")
        try store.clearArmFailure(expectedScope: "home", operationID: second)
        #expect(try store.snapshot().alarmOperation == nil)
    }

    /// The runtime is compiled only with the app, so its wiring is checked in the source.
    @Test("The app's Arm: the early alert is scheduled first, and the retry never asks whether the step is pending")
    func wiring() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Shared/AlarmActionRuntime.swift"), encoding: .utf8)
        let retry = try #require(source.components(separatedBy: "private static func safetyRetry(").last)
        let scheduled = try #require(retry.range(of: "HouseNotify.schedule(")), ran = try #require(retry.range(of: "await runArmSafetyRetry("))
        #expect(scheduled.lowerBound < ran.lowerBound)
        #expect(!retry.contains("isCurrent"))
        #expect(source.components(separatedBy: "HouseNotify.postImmediate(").count == 2)
        #expect(source.contains("if armMoved(alarmObservation(reading, entityID: entityID)?.state) { moved.set() }"))
    }
}
