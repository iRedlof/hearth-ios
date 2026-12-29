import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// "Didn't arm" goes by itself once a good reading from after the Arm shows the alarm armed or arming
/// (QA-174, QA-394). Nothing here sends anything.
@Suite("\"Didn't arm\" goes once the alarm reads armed (QA-174, QA-394)")
struct ArmWordsClearTests {
    private static let panel = "alarm_control_panel.home"
    private static let now = Date(timeIntervalSince1970: 1_790_000_000)
    private static let unconfirmed = "Couldn't confirm · Refresh to check"

    private struct House {
        let store = HaStateStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("arm-words-\(UUID().uuidString)"),
                                 initialConfig: HaConfig(baseUrl: "https://h.test", token: "t", entityId: panel, lockId: "lock.front"),
                                 initialScope: "home")
        /// Tapped at 0, and sent at 1 unless `sent` is false.
        func arm(_ action: String = "armAway", sent: Bool = true) throws -> AlarmOperation {
            let arm = try #require(try store.beginAlarmOperation(expectedScope: "home", expectedRevision: try store.snapshot().alarmRevision,
                                                                 entityID: panel, action: action, now: now)?.alarmOperation)
            if sent { #expect(try store.claimLockStepDispatch(expectedScope: "home", operationID: arm.id, now: now + 1) == .claimed) }
            return arm
        }
        /// The step's own reading.
        func sees(_ state: String, at seconds: TimeInterval, _ arm: AlarmOperation, _ extra: String = "") throws {
            _ = try #require(try store.observeAlarmOperation(expectedScope: "home", operationID: arm.id, reading: reading(state, at: seconds, extra)))
        }
        func fails(_ arm: AlarmOperation) throws {
            _ = try store.finishAlarmOperation(expectedScope: "home", operationID: arm.id, error: unconfirmed)
        }
        /// A widget's or the app's own read.
        func reads(_ state: String, at seconds: TimeInterval, _ extra: String = "") throws {
            _ = try #require(try store.merge([panel: reading(state, at: seconds, extra)], expectedScope: "home"))
        }
        func words(at seconds: TimeInterval) throws -> String? {
            alarmStoredSnapshot(try store.snapshot(), now: now + seconds).commandFeedback
        }
        var kept: AlarmOperation? { get throws { try store.snapshot().alarmOperation } }
    }

    private static func reading(_ state: String, at seconds: TimeInterval, _ extra: String = "") -> HaStateReading {
        HaStateReading(entityID: panel, json: #"{"entity_id":"\#(panel)","state":"\#(state)","attributes":{"supported_features":63\#(extra)}}"#,
                       checkedAt: now + seconds)
    }

    // MARK: Safety alerts off (QA-174)

    @Test("An exit delay of 60 s, Safety alerts off: never \"Didn't arm\", neither while it arms nor once armed")
    func longExitDelay() throws {
        let house = House(), arm = try house.arm(), delay = #","exit_delay":60"#
        for at in stride(from: 3.0, through: 21, by: 2) { try house.sees("arming", at: at, arm, delay) }
        try house.fails(arm)
        #expect(try house.words(at: 22) == nil)
        try house.reads("arming", at: 40, delay)
        #expect(try house.words(at: 41) == nil)
        try house.reads("armed_away", at: 65)
        #expect(try house.words(at: 66) == nil)
        #expect(try house.kept == nil)
        // Turned off later: it stays gone.
        try house.reads("disarmed", at: 3600)
        #expect(try house.words(at: 3601) == nil)
    }

    @Test("Armed, as asked or another way: it goes for good", arguments: ["armed_away", "armed_home", "armed_night"])
    func armed(_ state: String) throws {
        let house = House(), arm = try house.arm()
        try house.fails(arm)
        #expect(try house.words(at: 25) == "Didn't arm")
        try house.reads(state, at: 30)
        #expect(try house.words(at: 31) == nil)
        // Turned off later, or not reachable: it stays gone.
        try house.reads("disarmed", at: 900)
        #expect(try house.words(at: 901) == nil)
        _ = try house.store.merge([:], expectedScope: "home", failures: [Self.panel: "Not reachable"], checkedAt: Self.now + 950)
        #expect(try house.words(at: 951) == nil)
    }

    /// iOS can take so long with the first alert that its check comes after the step's end.
    @Test("Armed another way: a late check still finds its Arm, so \"… instead\" is told; armed as asked, nothing is owed")
    func lateCheck() throws {
        for (state, owed) in [("armed_home", true), ("armed_away", false)] {
            let house = House(), arm = try house.arm()
            try house.sees(state, at: 5, arm)
            try house.fails(arm)
            #expect(try house.store.beginFirstArmCheck(expectedScope: "home", operationID: arm.id, now: Self.now + 25) == owed, "\(state)")
            #expect(try house.words(at: 26) == nil)
            guard owed else { continue }
            let told = try house.store.settleArmCheck(expectedScope: "home", reading: Self.reading(state, at: 175), now: Self.now + 175)
            #expect(told.result == .ended(.otherMode("armed_home")))
        }
    }

    @Test("No answer, or never sent, and it reads armed after all: those words go too")
    func otherFailures() throws {
        let unsure = House(), first = try unsure.arm()
        try unsure.store.markLockSendUncertain(expectedScope: "home", operationID: first.id)
        try unsure.fails(first)
        #expect(try unsure.words(at: 25) == alarmNoAnswer)
        try unsure.reads("armed_away", at: 30)
        #expect(try unsure.kept == nil)
        let unsent = House(), second = try unsent.arm(sent: false)
        _ = try unsent.store.finishAlarmNotSent(expectedScope: "home", operationID: second.id)
        try unsent.reads("armed_away", at: 30)
        #expect(try unsent.kept == nil)
    }

    @Test("It arms, and then reads disarmed: \"Didn't arm\" is back")
    func armingThenOff() throws {
        let house = House(), arm = try house.arm()
        try house.sees("arming", at: 21, arm)
        try house.fails(arm)
        #expect(try house.words(at: 22) == nil)
        try house.reads("disarmed", at: 40)
        #expect(try house.words(at: 41) == "Didn't arm")
    }

    @Test("It stays: disarmed, unreadable, or read before the Arm was sent", arguments: [
        ("disarmed", 30), ("unavailable", 30), ("unknown", 30), ("armed_away", 0.5), ("armed_away", 1), ("arming", 0.5),
    ] as [(String, TimeInterval)])
    func stays(_ state: String, _ at: TimeInterval) throws {
        let house = House(), arm = try house.arm()
        try house.fails(arm)
        try house.reads(state, at: at)
        #expect(try house.kept?.id == arm.id)
        #expect(try house.words(at: 31) == "Didn't arm")
    }

    @Test("It stays when the panel can't be read, and once \"arming\" is older than an exit delay can be")
    func staysWithoutAReading() throws {
        let house = House(), arm = try house.arm()
        try house.sees("arming", at: 21, arm)
        try house.fails(arm)
        #expect(try house.words(at: 21 + 119) == nil)
        #expect(try house.words(at: 21 + 121) == "Didn't arm")
        _ = try house.store.merge([:], expectedScope: "home", failures: [Self.panel: "Not reachable"], checkedAt: Self.now + 30)
        #expect(try house.words(at: 31) == "Didn't arm")
        let reported = House(), slow = try reported.arm()
        try reported.sees("arming", at: 21, slow, #","exit_delay":180"#)
        try reported.fails(slow)
        #expect(try reported.words(at: 21 + 209) == nil)
        #expect(try reported.words(at: 21 + 211) == "Didn't arm")
    }

    @Test("A panel stuck on arming doesn't hide it for good: the time counts from when it began")
    func stuckArming() throws {
        let house = House(), arm = try house.arm()
        try house.fails(arm)
        let changed = #","x":0},"last_changed":"\#(ISO8601DateFormatter().string(from: Self.now + 5))","y":{"z":0"#
        try house.reads("arming", at: 100, changed)
        #expect(try house.words(at: 101) == nil)
        #expect(alarmProgressTimeline(try house.store.snapshot(), now: Self.now + 101).reloadAt == Self.now + 125)
        try house.reads("arming", at: 126, changed)
        #expect(try house.words(at: 127) == "Didn't arm")
        #expect(alarmProgressTimeline(try house.store.snapshot(), now: Self.now + 127).reloadAt == nil)
    }

    @Test("The Alarm widget reads once more when the exit delay must be over, so nobody has to open it")
    func readsAgain() throws {
        let house = House(), arm = try house.arm()
        try house.sees("arming", at: 21, arm, #","exit_delay":60"#)
        // The step still runs: one read, in case iOS cut it off (QA-258), not yet the exit delay's own at 111.
        #expect(alarmProgressTimeline(try house.store.snapshot(), now: Self.now + 22) == AlarmProgressTimeline(redraws: [], reloadAt: Self.now + 96))
        try house.fails(arm)
        #expect(alarmProgressTimeline(try house.store.snapshot(), now: Self.now + 22).reloadAt == Self.now + 21 + 90)
        try house.reads("disarmed", at: 112)
        #expect(alarmProgressTimeline(try house.store.snapshot(), now: Self.now + 113).reloadAt == nil)
        // iOS cut it off during a long exit delay: the read at 96 plans the next one for when that delay must be over.
        let cut = House(), running = try cut.arm()
        try cut.sees("arming", at: 21, running, #","exit_delay":180"#)
        #expect(alarmProgressTimeline(try cut.store.snapshot(), now: Self.now + 22) == AlarmProgressTimeline(redraws: [], reloadAt: Self.now + 96))
        _ = try cut.store.expireAlarmOperation(now: Self.now + 96)
        try cut.reads("arming", at: 96, #","exit_delay":180},"last_changed":"\#(ISO8601DateFormatter().string(from: Self.now + 21))","y":{"z":0"#)
        #expect(alarmProgressTimeline(try cut.store.snapshot(), now: Self.now + 96).reloadAt == Self.now + 21 + 210)
    }

    @Test("Another command's words stay: a failed Disarm's, and the front door's")
    func others() throws {
        let house = House(), off = try house.arm("disarm")
        try house.fails(off)
        try house.reads("armed_away", at: 30)
        #expect(try house.kept?.id == off.id)
        #expect(try house.words(at: 31) == "Didn't disarm")
    }

    // MARK: Safety alerts on

    @Test("While its retry still runs the record stays, so the retry and its alert go on; the card doesn't say \"Didn't arm\"", arguments: ["arming", "armed_home"])
    func retryRuns(_ state: String) throws {
        let house = House(), arm = try house.arm()
        #expect(try house.store.beginArmCheck(expectedScope: "home", operationID: arm.id, sent: true, now: Self.now + 21))
        try house.fails(arm)
        try house.reads(state, at: 30)
        let kept = try house.store.snapshot()
        #expect(kept.alarmOperation?.id == arm.id && kept.armCheck?.operationID == arm.id)
        #expect(armRetryMaySend(kept, scope: "home", config: try #require(kept.config), operationID: arm.id, now: Self.now + 31))
        #expect(try house.words(at: 31) == nil)
    }

    @Test("A reading settles the check while the failed step is being closed: nothing stays on the card (QA-394)", arguments: [false, true])
    func settledWhilePending(_ expires: Bool) throws {
        let house = House(), arm = try house.arm()
        #expect(try house.store.beginArmCheck(expectedScope: "home", operationID: arm.id, sent: true, now: Self.now + 21))
        let settled = try house.store.settleArmCheck(expectedScope: "home", reading: Self.reading("armed_away", at: 21.1), now: Self.now + 21.1)
        #expect(settled.result == .ended(.armed))
        #expect(try house.kept?.pending == true)   // its own step ends it
        if expires { _ = try house.store.expireAlarmOperation(now: Self.now + 91) } else { try house.fails(arm) }
        #expect(try house.kept == nil)
        #expect(try house.words(at: 92) == nil)
    }

    // MARK: A normal Arm, and a newer command

    @Test("A normal Arm still ends as confirmed, and only its own step closes it", arguments: [false, true])
    func normalArm(_ alerts: Bool) async throws {
        let house = House(), arm = try house.arm(sent: false), store = house.store
        if alerts { #expect(try store.beginFirstArmCheck(expectedScope: "home", operationID: arm.id, now: Self.now)) }
        let states = States(["disarmed", "arming", "armed_away"])
        let result = try await executeAlarmAction(entityID: Self.panel, action: "armAway",
            isCurrent: { (try? store.snapshot())?.alarmOperation.map { $0.id == arm.id && $0.pending } ?? false },
            read: { states.next() },
            send: { _ in #expect((try? store.claimLockStepDispatch(expectedScope: "home", operationID: arm.id, now: Self.now + 1)) == .claimed) },
            observe: { reading in
                _ = try store.settleArmCheck(expectedScope: "home", reading: reading, now: reading.checkedAt)
                _ = try store.observeAlarmOperation(expectedScope: "home", operationID: arm.id, reading: reading)
            }, wait: {})
        #expect(result == .confirmed)
        #expect(try house.kept?.pending == true)
        #expect(try store.finishAlarmOperation(expectedScope: "home", operationID: arm.id, error: nil) != nil)
    }

    @Test("A newer command isn't touched by the earlier Arm's reading")
    func newer() throws {
        let house = House(), arm = try house.arm()
        try house.fails(arm)
        let off = try #require(try house.store.beginAlarmOperation(expectedScope: "home", expectedRevision: try house.store.snapshot().alarmRevision,
                                                                   entityID: Self.panel, action: "disarm", now: Self.now + 30)?.alarmOperation)
        try house.sees("armed_away", at: 31, off)
        #expect(try house.kept?.id == off.id)
        #expect(try house.kept?.pending == true)
    }

    private final class States: @unchecked Sendable {
        private let lock = NSLock()
        private var left: [String], at: TimeInterval = 0
        init(_ states: [String]) { left = states }
        func next() -> HaStateReading {
            lock.withLock {
                defer { at += 2 }
                return reading(left.count > 1 ? left.removeFirst() : left[0], at: at)
            }
        }
    }
}
