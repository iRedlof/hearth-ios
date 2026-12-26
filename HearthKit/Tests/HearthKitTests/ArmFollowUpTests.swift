import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// What #333's review left for right after it: an old line that came back, a damaged check, Safety alerts
/// switched off, and a first Arm answered 401 that is read three times.
@Suite("Arm: after the retry (QA-213 follow-up)")
struct ArmFollowUpTests {
    private static let panel = "alarm_control_panel.home"
    private static let now = Date(timeIntervalSince1970: 1_790_000_000)

    private struct House {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("arm-follow-up-\(UUID().uuidString)")
        let store: HaStateStore
        init() {
            store = HaStateStore(directory: folder, initialConfig: HaConfig(baseUrl: "https://h.test", token: "t", entityId: panel, lockId: "lock.front"),
                                 initialScope: "home")
        }
        @discardableResult
        func tap(_ action: String, at seconds: TimeInterval = 0) throws -> AlarmOperation {
            try #require(try store.beginAlarmOperation(expectedScope: "home", expectedRevision: try store.snapshot().alarmRevision,
                                                       entityID: panel, action: action, now: now + seconds)?.alarmOperation)
        }
        /// A widget's or the app's own read.
        func reads(_ state: String, at seconds: TimeInterval) throws -> AlarmOperation? {
            try store.merge([panel: reading(state, at: seconds)], expectedScope: "home")?.alarmOperation
        }
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        var lines: [String] { lock.withLock { all } }
        func add(_ line: String) { lock.withLock { all.append(line) } }
    }

    private static func reading(_ state: String, at seconds: TimeInterval = 0) -> HaStateReading {
        HaStateReading(entityID: panel, json: #"{"entity_id":"\#(panel)","state":"\#(state)","attributes":{"supported_features":63}}"#, checkedAt: now + seconds)
    }

    // MARK: The old line

    @Test("\"Wasn't changed\" is gone for good once the panel reads something else", arguments: ["armed_away", "triggered"])
    func leftIsDeleted(_ left: String) throws {
        let house = House(), arm = try house.tap("armHome")
        _ = try house.store.finishArmLeft(expectedScope: "home", operationID: arm.id, state: left, now: Self.now + 5)
        #expect(try house.reads(left, at: 10)?.left == left)
        #expect(try house.reads("disarmed", at: 20) == nil)
        #expect(try house.reads(left, at: 30) == nil)
        #expect(try house.store.snapshot().alarmOperation == nil)
    }

    @Test("It stays through a reading that says nothing, an older one, and the lock's")
    func leftStays() throws {
        let house = House(), arm = try house.tap("armHome")
        _ = try house.store.finishArmLeft(expectedScope: "home", operationID: arm.id, state: "armed_away", now: Self.now + 5)
        #expect(try house.reads("disarmed", at: 4)?.left == "armed_away")
        for (number, state) in ["unavailable", "unknown"].enumerated() { #expect(try house.reads(state, at: 10 + Double(number))?.left == "armed_away") }
        let lock = HaStateReading(entityID: "lock.front", json: #"{"entity_id":"lock.front","state":"locked"}"#, checkedAt: Self.now + 20)
        #expect(try house.store.merge(["lock.front": lock], expectedScope: "home")?.alarmOperation?.left == "armed_away")
    }

    @Test("Another failed Arm's line isn't taken by a reading")
    func otherErrorsStay() throws {
        let house = House(), arm = try house.tap("armHome")
        _ = try house.store.finishAlarmOperation(expectedScope: "home", operationID: arm.id, error: "Couldn't confirm · Refresh to check")
        #expect(try house.reads("disarmed", at: 20)?.id == arm.id)
    }

    // MARK: A damaged check

    @Test("A check that can't be read is skipped, and the store still works")
    func damagedCheck() throws {
        let house = House(), arm = try house.tap("armHome")
        #expect(try house.store.beginArmCheck(expectedScope: "home", operationID: arm.id, sent: true, now: Self.now))
        for name in try FileManager.default.contentsOfDirectory(atPath: house.folder.path) where name.hasSuffix(".json") {
            let url = house.folder.appendingPathComponent(name)
            var record = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            record["armCheck"] = ["operationID": 7]
            try JSONSerialization.data(withJSONObject: record).write(to: url)
        }
        let snapshot = try house.store.snapshot()
        #expect(snapshot.armCheck == nil && snapshot.alarmOperation?.id == arm.id && snapshot.config?.entityId == Self.panel)
        _ = try house.store.finishAlarmOperation(expectedScope: "home", operationID: arm.id, error: "x")
        try house.tap("disarm", at: 1)
    }

    // MARK: Safety alerts off

    private static func notifier(_ seen: Seen, on: @escaping @Sendable () -> Bool) -> ArmSafetyNotifier {
        ArmSafetyNotifier(schedule: { _, _ in seen.add("scheduled") }, post: { seen.add($0.title); $1() }, cancelScheduled: { seen.add("cancelled") },
                          remove: { seen.add("removed") }, enabled: on, failed: { _ in seen.add("error") })
    }

    @Test("Switched off: the Arm's alert goes, its retry sends nothing more, and one already showing stays")
    func switchedOff() async throws {
        let house = House(), arm = try house.tap("armHome"), seen = Seen()
        #expect(await Self.notifier(seen, on: { true }).begin(arm, sent: true, scope: "home", store: house.store, now: Self.now))
        let off = Self.notifier(seen, on: { false })
        off.switchedOff(scope: "home", store: house.store)
        #expect(seen.lines == ["scheduled", "cancelled"])
        #expect(try house.store.snapshot().armCheck == nil)
        #expect(try house.store.armCheckLeaves(operationID: arm.id) == nil)
        await off.settle(Self.reading("disarmed", at: 400), scope: "home", store: house.store, now: Self.now + 400)
        #expect(seen.lines == ["scheduled", "cancelled"])
    }

    @Test("Switched off just as an Arm fails: no alert is left behind")
    func switchedOffMeanwhile() async throws {
        let house = House(), arm = try house.tap("armHome"), seen = Seen()
        #expect(await !Self.notifier(seen, on: { false }).begin(arm, sent: true, scope: "home", store: house.store, now: Self.now))
        #expect(seen.lines == ["scheduled", "cancelled"])
        #expect(try house.store.snapshot().armCheck == nil)
    }

    @Test("Only Safety alerts' own go with the switch: never Goodnight's or another feature's")
    func whichGo() {
        for id in [ArmSafetyText.alertID, LockSafetyText.alertID, GoodnightAlert.disarmID, GarageSafetyText.unconfirmedPrefix + "a"] { #expect(goesWithSafetyAlerts(id)) }
        for id in [GoodnightAlert.id, "leaveby-1", "travel-1"] { #expect(!goesWithSafetyAlerts(id)) }
    }

    /// The page compiles only with the app.
    @Test("The Safety alerts page takes away what is scheduled when it is switched off")
    func page() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let page = try String(contentsOf: root.appendingPathComponent("Hearth/Settings/SafetyAlertsPage.swift"), encoding: .utf8)
        let saved = try #require(page.range(of: "HouseFeaturesStore.safetyEnabled = newValue"))
        let off = try #require(page.range(of: "if !newValue { ArmSafety.switchedOff() }"))
        #expect(saved.upperBound < off.lowerBound)   // so nothing schedules again in between
        let shared = try String(contentsOf: root.appendingPathComponent("Shared/ArmSafety.swift"), encoding: .utf8)
        #expect(shared.contains("await GoodnightShared.disarmSuperseded()\n            await HouseNotify.cancelAll(where: goesWithSafetyAlerts)"))
    }

    /// The garage has no retry, and a Lock's retry can send more than once.
    @Test("The Safety alerts page promises a retry for locks and the alarm only")
    func retryWords() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let page = try String(contentsOf: root.appendingPathComponent("Hearth/Settings/SafetyAlertsPage.swift"), encoding: .utf8)
        #expect(page.contains("HearthFootnote(\"For locks and the alarm, Hearth tries again before it tells you.\""))
        #expect(page.components(separatedBy: "tries again").count == 2)
    }

    /// The retry: Lock, wait, a reading, Lock again, wait, a reading, then "won't lock".
    @Test("Safety alerts switched off during the Lock's retry: it sends nothing more and posts nothing", arguments: [
        (0, []),
        (1, ["lock", "reading", "reading"]),                            // off during the first wait
        (2, ["lock", "reading", "lock", "reading"]),                    // off during the second
        (9, ["lock", "reading", "lock", "reading", "won't lock"]),      // never off
    ] as [(Int, [String])])
    func lockRetrySwitchedOff(_ offAfterWaits: Int, _ expected: [String]) async {
        let seen = Seen(), waits = Seen()
        await lockSafetyRetry(action: "lock", outcome: .wrongEnd, enabled: waits.lines.count < offAfterWaits,
                              execute: { seen.add("lock") }, verify: { seen.add("reading"); return false },
                              sleep: { _ in waits.add("") }, onFinalFailure: { seen.add("won't lock") })
        #expect(seen.lines == expected)
    }

    /// The runtime compiles only with the app.
    @Test("The Lock's retry looks at the switch right before each request leaves, and before its alert")
    func lockRetryRuntime() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let runtime = try String(contentsOf: root.appendingPathComponent("Shared/LockStepRuntime.swift"), encoding: .utf8)
        #expect(runtime.contains("await lockSafetyRetry(action: action, outcome: outcome, enabled: HouseFeaturesStore.safetyEnabled,"))
        #expect(runtime.contains("guard stillOurs(), HouseFeaturesStore.safetyEnabled, attempt.inTime(id: id),"))
        #expect(runtime.contains("isAuthorized: { stillOurs() && HouseFeaturesStore.safetyEnabled && attempt.inTime(id: id) })"))
    }

    // MARK: A Disarm that left and failed

    @Test("The reading from before it decides only after a plain refusal", arguments: [
        (HaError("Service rejected", code: 400), true), (HaError(HaClientText.notSent, code: 401), false),
        (HaError("Sign-in rejected: check the token", code: 401), false), (HaError("Bad gateway", code: 502), false),
        (URLError(.timedOut), false), (CancellationError(), false), (URLError(.cancelled), false),
    ] as [(any Error, Bool)])
    func failedDisarm(_ error: any Error, _ decides: Bool) {
        let disarm = CardDisarm(store: House().store, alert: GoodnightAlert(show: { _, _ in }, remove: {}), runs: nil, home: "home")
        disarm.saw(Self.reading("disarmed"))
        #expect(disarm.readsDisarmed)
        disarm.failed(error)
        #expect(disarm.readsDisarmed == decides, "\(error)")
    }

    // MARK: 401, three readings

    @Test("An Arm answered 401 is read up to three times, and never told as not sent", arguments: [
        (["disarmed"], .refusedUnconfirmed, 3),                         // "No answer from the alarm · Check again"
        (["disarmed", "armed_home"], .confirmed, 2),                    // Home Assistant was behind
        (["disarmed", "disarmed", "arming", "armed_home"], .confirmed, 4),
        (["unavailable", "armed_home"], .confirmed, 2),
        (["unavailable"], .refusedUnconfirmed, 3),
        (["disarmed", "armed_away"], .refusedUnconfirmed, 2),
        (["disarming"], .refusedUnconfirmed, 3),
        (["armed_home"], .confirmed, 1),
    ] as [([String], AlarmActionResult, Int)])
    func arm401(_ after: [String], _ expected: AlarmActionResult, _ reads: Int) async throws {
        let sends = Seen(), read = Seen()
        func arm() async throws -> AlarmActionResult {
            try await executeAlarmAction(entityID: Self.panel, action: "armHome", isCurrent: { true }, read: {
                guard !sends.lines.isEmpty else { return Self.reading("disarmed") }
                defer { read.add("") }
                return Self.reading(after[min(read.lines.count, after.count - 1)])
            }, send: { sends.add($0.service); throw HaError(HaClientText.notSent, code: 401) }, wait: {})
        }
        #expect(try await arm() == expected)
        #expect(!alarmSafetyRetryApplies(expected, action: "armHome", sendUncertain: false, enabled: true))
        #expect(sends.lines == ["alarm_arm_home"] && read.lines.count == reads)
    }

    @Test("A Disarm answered 401 while signed in is read up to three times, and sent once", arguments: [
        (["armed_home", "disarmed"], .confirmed, 2),                    // Home Assistant was behind
        (["armed_home", "armed_home", "disarmed"], .confirmed, 3),
        (["armed_home", "disarming", "disarmed"], .confirmed, 3),
        (["unavailable", "disarmed"], .confirmed, 2),
        (["unavailable"], .refusedUnconfirmed, 3),
        (["disarmed"], .confirmed, 1),
    ] as [([String], AlarmActionResult, Int)])
    func disarm401(_ after: [String], _ expected: AlarmActionResult, _ reads: Int) async throws {
        let sends = Seen(), read = Seen()
        let result = try await executeAlarmAction(entityID: Self.panel, action: "disarm", isCurrent: { true }, read: {
            guard !sends.lines.isEmpty else { return Self.reading("armed_home") }
            defer { read.add("") }
            return Self.reading(after[min(read.lines.count, after.count - 1)])
        }, send: { sends.add($0.service); throw HaError(HaClientText.notSent, code: 401) }, wait: {})
        #expect(result == expected)
        #expect(sends.lines == ["alarm_disarm"] && read.lines.count == reads)
    }

    /// Before its next reading, also once it was seen arming.
    @Test("Cancelled while it reads after a 401: an Arm that may have worked isn't offered again", arguments: ["disarmed", "arming"], [false, true])
    func cancelled401(_ after: String, _ inTheRead: Bool) async throws {
        let sends = Seen(), read = Seen()
        let result = try await executeAlarmAction(entityID: Self.panel, action: "armHome", isCurrent: { true }, read: {
            guard !sends.lines.isEmpty else { return Self.reading("disarmed") }
            if inTheRead, !read.lines.isEmpty { throw CancellationError() }
            read.add("")
            return Self.reading(after)
        }, send: { sends.add($0.service); throw HaError(HaClientText.notSent, code: 401) }, wait: { if !inTheRead { throw CancellationError() } })
        #expect(result == .refusedUnconfirmed && sends.lines == ["alarm_arm_home"])
    }

    /// Accepted: the words then rest on one reading, taken after the 401.
    @Test("A Disarm read as still on once, and then cancelled or not readable: Didn't disarm", arguments: [true, false])
    func disarmReadOnce401(_ cancelled: Bool) async {
        let sends = Seen(), read = Seen()
        do {
            _ = try await executeAlarmAction(entityID: Self.panel, action: "disarm", isCurrent: { true }, read: {
                guard !sends.lines.isEmpty else { return Self.reading("armed_home") }
                read.add("")
                if read.lines.count > 1 { throw URLError(.timedOut) }
                return Self.reading("armed_home")
            }, send: { sends.add($0.service); throw HaError(HaClientText.notSent, code: 401) }, wait: { if cancelled { throw CancellationError() } })
            Issue.record("it must not end as confirmed")
        } catch { #expect((error as? HaError)?.message == "Didn't disarm", "\(error)") }
        #expect(sends.lines == ["alarm_disarm"] && read.lines.count == (cancelled ? 1 : 3))
    }

    @Test("A Disarm answered 401 while signed in: still on after three readings, and those are told, never \"wasn't sent\"", arguments: ["armed_home", "triggered"])
    func disarmStillOn401(_ state: String) async {
        let read = Seen(), told = Seen()
        do {
            _ = try await executeAlarmAction(entityID: Self.panel, action: "disarm", isCurrent: { true }, read: { read.add(""); return Self.reading(state) },
                                             send: { _ in told.add("401"); throw HaError(HaClientText.notSent, code: 401) },
                                             observe: { _ in told.add("reading") }, wait: {})
            Issue.record("it must not end as confirmed")
        } catch { #expect((error as? HaError)?.message == "Didn't disarm", "\(error)") }
        #expect(read.lines.count == 4)   // one before, three after
        #expect(told.lines == ["reading", "401", "reading", "reading", "reading"])
    }

    @Test("The retry's own Arm answered 401, signed in or with a pasted token: never sent again", arguments: [
        HaClientText.notSent, HaClientText.unavailable, HaClientText.signedOut, "Sign-in rejected: check the token",
    ])
    func retry401(_ message: String) async {
        let sends = Seen()
        let ending = await runArmSafetyRetry(entityID: Self.panel, action: "armHome", moved: false, maySend: { true }, read: { Self.reading("disarmed") },
                                             send: { sends.add($0.service); throw HaError(message, code: 401) }, wait: {})
        #expect(sends.lines == ["alarm_arm_home"] && ending == .notArmed)
    }
}
