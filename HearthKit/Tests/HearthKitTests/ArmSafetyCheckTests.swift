import Foundation
import HearthCore
import Testing
@testable import HearthKit

@Suite("A failed Arm's one alert: whose it is, when it is due, and what takes it away (QA-213)")
struct ArmSafetyCheckTests {
    private static let panel = "alarm_control_panel.home", start = Date(timeIntervalSince1970: 1_800_000_000)
    private static let config = HaConfig(baseUrl: "https://home.example", token: "t", entityId: panel, lockId: "lock.front")

    private static func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    private static func reading(_ state: String, _ seconds: TimeInterval, changed: TimeInterval? = nil, _ extra: String = "") -> HaStateReading {
        let since = changed.map { #","last_changed":"\#(at($0).ISO8601Format())""# } ?? ""
        return HaStateReading(entityID: panel, json: #"{"entity_id":"\#(panel)","state":"\#(state)"\#(since),"attributes":{"supported_features":63\#(extra)}}"#,
                              checkedAt: at(seconds))
    }

    private struct House {
        let store = HaStateStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                 initialConfig: config, initialScope: "home")
        var now: HaStoreSnapshot { get throws { try store.snapshot() } }

        func begin(_ action: String, _ entity: String = panel) throws -> AlarmOperation {
            let begun = try store.beginAlarmOperation(expectedScope: "home", expectedRevision: try now.alarmRevision, entityID: entity, action: action)
            return try #require(begun?.alarmOperation)
        }
        func finish(_ operation: AlarmOperation, error: String? = nil) throws {
            _ = try store.finishAlarmOperation(expectedScope: "home", operationID: operation.id, error: error)
        }
        /// An Arm that failed, with its check begun as the app does: before its step ends.
        func failedArm(_ action: String = "armHome") throws -> String {
            let arm = try begin(action)
            #expect(try store.beginArmCheck(expectedScope: "home", operationID: arm.id, sent: true, now: start))
            try finish(arm, error: "Couldn't confirm · Refresh to check")
            return arm.id
        }
        func settle(_ reading: HaStateReading, now: TimeInterval) throws -> ArmCheckResult {
            try store.settleArmCheck(expectedScope: "home", reading: reading, now: at(now)).result
        }
    }

    @Test("A newer Disarm or Arm takes the alert away for good, also once it is confirmed", arguments: ["disarm", "armAway", "armHome"])
    func newerCommand(_ action: String) throws {
        let house = House(), id = try house.failedArm()
        let newer = try house.begin(action)
        #expect(try house.now.armCheck == nil)
        #expect(!armRetryMaySend(try house.now, scope: "home", config: Self.config, operationID: id))
        try house.finish(newer)   // confirmed: the record is empty, as after a Lock
        #expect(try house.now.alarmOperation == nil)
        #expect(!armRetryMaySend(try house.now, scope: "home", config: Self.config, operationID: id))
        #expect(try house.store.endArmCheck(expectedScope: "home", operationID: id, armed: false) == nil)
        #expect(try house.settle(Self.reading("disarmed", 200, changed: 60), now: 200) == .waiting)
    }

    @Test("A Lock, confirmed or not, stops the second send but never the alert")
    func lock() throws {
        let house = House(), id = try house.failedArm()
        let lock = try house.begin("lock", "lock.front")
        #expect(!armRetryMaySend(try house.now, scope: "home", config: Self.config, operationID: id))
        try house.finish(lock)
        #expect(try house.now.alarmOperation == nil)
        #expect(!armRetryMaySend(try house.now, scope: "home", config: Self.config, operationID: id))
        #expect(try house.store.endArmCheck(expectedScope: "home", operationID: id, armed: false) != nil)
        #expect(try house.store.endArmCheck(expectedScope: "home", operationID: id, armed: false) == nil)   // told once
    }

    @Test("Another account or panel ends it; another lock doesn't")
    func settings() throws {
        for (change, kept) in [({ $0.lockId = "lock.back" }, true), ({ $0.entityId = "alarm_control_panel.other" }, false),
                               ({ $0.token = "another" }, false)] as [((inout HaConfig) -> Void, Bool)] {
            let house = House(), id = try house.failedArm()
            var next = Self.config
            change(&next)
            _ = try house.store.saveConfig(next)
            #expect(try (house.now.armCheck != nil) == kept)
            #expect((try house.store.endArmCheck(expectedScope: try house.now.scope, operationID: id, armed: false) != nil) == kept)
        }
    }

    @Test("A check can't begin for an Arm another command already replaced")
    func beginsOnlyForItsArm() throws {
        let house = House(), first = try house.begin("armHome")
        try house.finish(first)
        #expect(try !house.store.beginArmCheck(expectedScope: "home", operationID: first.id, sent: true, now: Self.start))
        #expect(try house.now.armCheck == nil)
    }

    @Test("Armed after all clears the card's failure, but only its own")
    func armedClearsTheCard() throws {
        let house = House(), id = try house.failedArm()
        #expect(try house.store.endArmCheck(expectedScope: "home", operationID: id, armed: true) != nil)
        #expect(try house.now.alarmOperation == nil)

        let other = House(), arm = try other.failedArm()
        let lock = try other.begin("lock", "lock.front")
        try other.finish(lock, error: "x")
        #expect(try other.store.endArmCheck(expectedScope: "home", operationID: arm, armed: true) != nil)
        #expect(try other.now.alarmOperation?.error == "x")
    }

    // MARK: When it is due

    @Test("Due 150 s after the retry began, later for a late send or a long exit delay", arguments: [
        ("", 150), (#","exit_delay":60"#, 150), (#","exit_delay":180"#, 220), (#","delay":180"#, 220),
        (#","exit_delay":200,"delay":10"#, 240), (#","exit_delay":0,"delay":180"#, 220), (#","exit_delay":0"#, 150),
        (#","exit_delay":null"#, 150), (#","exit_delay":-5"#, 150), (#","exit_delay":999999"#, 150),
    ] as [(String, TimeInterval)])
    func due(_ attributes: String, _ expected: TimeInterval) throws {
        let house = House()
        _ = try house.failedArm()
        let result = try house.settle(Self.reading("arming", 10, attributes), now: 10)
        #expect(result == (expected > 150 ? .postponed(Self.at(expected)) : .waiting))
        #expect(try house.now.armCheck?.noticeAt == Self.at(expected))
        // The delay is the panel's whole delay, repeated on every read: only the first counts.
        #expect(try house.settle(Self.reading("arming", 100, attributes), now: 100) == .waiting)
        #expect(try house.now.armCheck?.noticeAt == Self.at(expected))
    }

    @Test("An alert that has shown is not scheduled again by a panel still arming")
    func shownOnce() throws {
        let house = House()
        _ = try house.failedArm()
        #expect(try house.settle(Self.reading("arming", 151, #","exit_delay":180"#), now: 151) == .waiting)
        #expect(try house.now.armCheck?.noticeAt == Self.at(150))
    }

    @Test("A second send late in the retry gets its full 120 s")
    func lateSend() throws {
        let house = House(), id = try house.failedArm()
        #expect(try house.store.armCheckSends(expectedScope: "home", operationID: id, now: Self.at(20)) == nil)
        #expect(try house.store.armCheckSends(expectedScope: "home", operationID: id, now: Self.at(100)) == Self.at(220))
        #expect(try house.store.armCheckSends(expectedScope: "home", operationID: "another", now: Self.at(300)) == nil)
    }

    @Test("The Alarm widget reads again shortly before the alert is due")
    func widgetReads() throws {
        let house = House()
        _ = try house.failedArm()
        #expect(alarmProgressTimeline(try house.now, now: Self.at(30)).reloadAt == Self.at(125))
        #expect(alarmProgressTimeline(try house.now, now: Self.at(126)).reloadAt == nil)
    }

    // MARK: What a later reading says

    @Test("A later good reading settles it", arguments: [
        // Armed as asked, whenever it is read, also after the alert showed.
        ("armed_home", 60, 50, false, .ended(.armed)), ("armed_home", 5000, 50, true, .ended(.armed)),
        ("triggered", 60, 50, false, .ended(.triggered)),
        ("arming", 60, 50, true, .waiting), ("pending", 60, 50, true, .waiting), ("unavailable", 60, 50, true, .waiting),
        // Not armed: while the retry may still send, it decides; then this does.
        ("disarmed", 60, -500, false, .waiting), ("disarmed", 60, -500, true, .ended(.notArmed)),
        ("disarmed", 151, 100, false, .ended(.notArmed)), ("disarmed", 1200, -500, false, .ended(.notArmed)),
        ("armed_away", 60, 50, false, .waiting), ("armed_away", 60, 50, true, .ended(.otherMode("armed_away"))),
        // Changed after the alert was due: someone may have done it since. "Couldn't confirm" stays true.
        ("disarmed", 1200, 900, true, .waiting), ("armed_away", 1200, 900, true, .waiting),
    ] as [(String, TimeInterval, TimeInterval, Bool, ArmCheckResult)])
    func later(_ state: String, _ read: TimeInterval, _ changed: TimeInterval, _ over: Bool, _ expected: ArmCheckResult) throws {
        let house = House(), id = try house.failedArm()
        if over { try house.store.armCheckRetryOver(expectedScope: "home", operationID: id) }
        let told = try house.settle(Self.reading(state, read, changed: changed), now: read)
        #expect(told == expected)
        #expect(try (house.now.armCheck == nil) == (expected != .waiting))
        if expected == .ended(.armed) { #expect(try house.now.alarmOperation == nil) }
        // Once settled, neither the retry nor another reading tells it again.
        if expected != .waiting {
            #expect(try house.settle(Self.reading(state, read + 1, changed: changed), now: read + 1) == .waiting)
            #expect(try house.store.endArmCheck(expectedScope: "home", operationID: id, armed: false) == nil)
        }
    }

    @Test("A reading from before the retry, from the future, or of another panel says nothing")
    func otherReadings() throws {
        let house = House()
        _ = try house.failedArm()
        #expect(try house.settle(Self.reading("armed_home", -1), now: 60) == .waiting)
        #expect(try house.settle(Self.reading("armed_home", 500), now: 60) == .waiting)
        let other = HaStateReading(entityID: "alarm_control_panel.other", json: #"{"entity_id":"alarm_control_panel.other","state":"armed_home"}"#, checkedAt: Self.at(60))
        #expect(try house.settle(other, now: 60) == .waiting)
        #expect(try house.store.settleArmCheck(expectedScope: "another", reading: Self.reading("armed_home", 60), now: Self.at(60)).result == .waiting)
        #expect(try house.now.armCheck != nil)
    }

    @Test("Goodnight's own Arm takes the check over")
    func goodnight() throws {
        let house = House(), id = try house.failedArm()
        try house.store.dropArmCheck(expectedScope: "home")
        #expect(try house.now.armCheck == nil)
        #expect(try house.store.endArmCheck(expectedScope: "home", operationID: id, armed: false) == nil)
    }
}
