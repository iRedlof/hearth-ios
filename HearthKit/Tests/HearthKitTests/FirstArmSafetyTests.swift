import Foundation
@testable import HearthCore
import Testing
@testable import HearthKit

@Suite("The first Arm's alert is with the phone before it is sent (QA-233)")
struct FirstArmSafetyTests {
    private static let panel = "alarm_control_panel.home", now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let config = HaConfig(baseUrl: "https://home.example", token: "t", entityId: panel, lockId: "lock.front")

    private final class Phone: @unchecked Sendable {
        private let lock = NSLock()
        private var _due: Date?, _showing: String?, _posts = 0, _schedules = 0
        var enabled = true
        /// What iOS does with one to show at once, before Hearth hears of it. By default it has it.
        var takes: (_ taken: @escaping @Sendable () -> Void) -> Void = { $0() }
        var due: Date? { lock.withLock { _due } }
        var showing: String? { lock.withLock { _showing } }
        var posts: Int { lock.withLock { _posts } }
        var schedules: Int { lock.withLock { _schedules } }
        func pass() { lock.withLock { if _due != nil { _due = nil; _showing = ArmSafetyText.cantConfirm.title } } }
        var notifier: ArmSafetyNotifier {
            ArmSafetyNotifier(schedule: { _, date in self.lock.withLock { self._due = date; self._schedules += 1 } },
                              post: { alert, taken in self.lock.withLock { self._showing = alert.title; self._posts += 1 }; self.takes(taken) },     // one still to come stays (QA-478)
                              cancelScheduled: { self.lock.withLock { self._due = nil } },
                              remove: { self.lock.withLock { self._due = nil; self._showing = nil } },
                              enabled: { self.enabled }, failed: { Issue.record($0) })
        }
    }

    private struct House {
        let phone = Phone()
        let store = HaStateStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                 initialConfig: config, initialScope: "home")
        func tap(_ action: String = "armAway", at seconds: TimeInterval = 0) async throws -> AlarmOperation {
            let begun = try store.beginAlarmOperation(expectedScope: "home", expectedRevision: try store.snapshot().alarmRevision,
                                                      entityID: panel, action: action, now: now + seconds)
            let operation = try #require(begun?.alarmOperation)
            phone.notifier.replaced()
            await phone.notifier.first(operation, scope: "home", store: store, now: now + seconds)
            return operation
        }
        func send(_ operation: AlarmOperation, at seconds: TimeInterval = 1) throws {
            #expect(try store.claimLockStepDispatch(expectedScope: "home", operationID: operation.id, now: now + seconds) == .claimed)
        }
        func fail(_ operation: AlarmOperation) throws {
            _ = try store.finishAlarmOperation(expectedScope: "home", operationID: operation.id, error: "Couldn't confirm · Refresh to check")
        }
        func end(_ ending: FirstArmEnding, _ operation: AlarmOperation, at seconds: TimeInterval = 10) {
            phone.notifier.firstEnded(ending, operation, scope: "home", store: store, now: now + seconds)
        }
        func read(_ state: String, at seconds: TimeInterval, changed: TimeInterval = -600, _ extra: String = "", now later: TimeInterval? = nil) async {
            let date = ISO8601DateFormatter().string(from: now + changed)
            let json = #"{"entity_id":"\#(panel)","state":"\#(state)","last_changed":"\#(date)","attributes":{\#(extra)}}"#
            await phone.notifier.settle(HaStateReading(entityID: panel, json: json, checkedAt: now + seconds), scope: "home", store: store, now: now + (later ?? seconds))
        }
        /// An Arm whose alert iOS hasn't taken yet.
        func tapAlone() throws -> AlarmOperation {
            let begun = try store.beginAlarmOperation(expectedScope: "home", expectedRevision: try store.snapshot().alarmRevision,
                                                      entityID: panel, action: "armAway", now: now)
            return try #require(begun?.alarmOperation)
        }
        func first(_ operation: AlarmOperation, at seconds: TimeInterval) async {
            await phone.notifier.first(operation, scope: "home", store: store, now: now + seconds)
        }
    }

    @Test("Killed before the send, or right after it: the alert comes")
    func killed() async throws {
        for sent in [false, true] {
            let house = House(), arm = try await house.tap()
            #expect(house.phone.due == Self.now + 150)
            if sent { try house.send(arm) }
            house.phone.pass()
            #expect(house.phone.showing == "Couldn't confirm the alarm armed")
        }
        #expect(ArmSafetyText.cantConfirm.body == "Check the alarm.")
    }

    @Test("Never sent, and someone else armed it: gone, but only once nothing can be sent")
    func armedByHand() async throws {
        let house = House()
        _ = try await house.tap()
        await house.read("armed_away", at: 149)
        #expect(house.phone.due != nil)
        house.phone.pass()
        for state in ["disarmed", "arming", "triggered", "armed_home"] { await house.read(state, at: 151) }
        #expect(house.phone.showing == "Couldn't confirm the alarm armed" && house.phone.posts == 0)
        await house.read("armed_away", at: 200, changed: 190)
        #expect(house.phone.showing == nil && house.phone.posts == 0)
    }

    @Test("Armed, read after the send, takes it away; read before it, it doesn't")
    func readings() async throws {
        let house = House(), arm = try await house.tap()
        await house.read("armed_away", at: 0.5)
        #expect(house.phone.due != nil)
        try house.send(arm)
        await house.read("armed_away", at: 0.9)
        #expect(house.phone.due != nil)
        await house.read("armed_away", at: 5)
        #expect(house.phone.due == nil && house.phone.posts == 0)
    }

    @Test("Killed during a long exit delay: an Arm still arming isn't told as unconfirmed")
    func exitDelay() async throws {
        let house = House(), arm = try await house.tap()
        try house.send(arm)
        await house.read("arming", at: 5, changed: 2, #""exit_delay":180"#)
        #expect(house.phone.due == Self.now + 215)   // past the delay
        // The retry that only reads on keeps that time.
        try house.fail(arm)
        #expect(await house.phone.notifier.begin(arm, sent: true, scope: "home", store: house.store, now: Self.now + 25))
        #expect(house.phone.due == Self.now + 215)
        await house.read("armed_away", at: 190, changed: 185)
        #expect(house.phone.due == nil && house.phone.posts == 0)
    }

    @Test("Killed after the send: a later reading of the panel decides", arguments: [
        ("disarmed", 60, -600, nil),
        ("disarmed", 151, -600, "Home alarm won't arm (Away)"),
        ("disarmed", 151, 90, nil),          // it may have armed, and someone turned it off
        ("armed_home", 151, 5, "Armed home instead"),
        ("triggered", 151, 5, ""), ("unavailable", 151, 5, nil),
    ] as [(String, TimeInterval, TimeInterval, String?)])
    func later(_ state: String, _ at: TimeInterval, _ changed: TimeInterval, _ told: String?) async throws {
        let house = House(), arm = try await house.tap()
        try house.send(arm)
        await house.read(state, at: at, changed: changed)
        #expect(house.phone.showing?.lowercased() == (told == "" ? nil : told?.lowercased()))
        #expect((house.phone.due == nil) == (told != nil))
    }

    @Test("How the first Arm ended", arguments: [
        (FirstArmEnding.armed, true, nil, true), (.refused, true, "Home alarm won't arm (Away)", true),
        (.left, true, nil, true),            // no reading says how it is
        // It never left the phone, also when its time ran out right at the send (QA-539).
        (.notSent, true, "Arm wasn't sent", true), (.notSent, false, "Arm wasn't sent", true),
        (.unknown, true, nil, false),        // no answer: it stays due
        (.unknown, false, "Arm wasn't sent", true),        // an error before it left
    ] as [(FirstArmEnding, Bool, String?, Bool)])
    func endings(_ ending: FirstArmEnding, _ sent: Bool, _ told: String?, _ gone: Bool) async throws {
        let house = House(), arm = try await house.tap()
        if sent { try house.send(arm) }
        try house.fail(arm)
        house.end(ending, arm)
        #expect(house.phone.showing == told)
        #expect((house.phone.due == nil) == gone)
        #expect(try (house.store.snapshot().armCheck == nil) == gone)
    }

    /// The step's own look at the panel, while it runs. It settles nothing.
    private func look(_ house: House, _ arm: AlarmOperation, _ state: String, at seconds: TimeInterval) throws {
        let json = #"{"entity_id":"\#(Self.panel)","state":"\#(state)","last_changed":"2027-01-01T00:00:00+00:00","attributes":{}}"#
        #expect(try house.store.observeAlarmOperation(expectedScope: "home", operationID: arm.id,
            reading: HaStateReading(entityID: Self.panel, json: json, checkedAt: Self.now + seconds)) != nil)
    }

    @Test("Never sent: silent only if a reading from after the tap shows it armed as asked (QA-539)", arguments: [
        ("armed_away", 2, nil), ("armed_away", 0, "Arm wasn't sent"), ("armed_away", -5, "Arm wasn't sent"),
        ("armed_home", 2, "Arm wasn't sent"), ("disarmed", 2, "Arm wasn't sent"), ("arming", 2, "Arm wasn't sent"),
        ("triggered", 2, "Arm wasn't sent"), ("unavailable", 2, "Arm wasn't sent"),
    ] as [(String, TimeInterval, String?)], [FirstArmEnding.notSent, .unknown])
    func neverSent(_ row: (String, TimeInterval, String?), _ ending: FirstArmEnding) async throws {
        let house = House(), arm = try await house.tap()
        try look(house, arm, row.0, at: row.1)
        try house.fail(arm)
        for _ in 0..<2 { house.end(ending, arm) }
        #expect(house.phone.showing == row.2 && house.phone.posts == (row.2 == nil ? 0 : 1), "once")
        #expect(house.phone.due == nil)
        await house.read("armed_away", at: 4_000)
        #expect(house.phone.showing == nil, "armed after all takes it away")
    }

    @Test("A reading from before the tap, or stamped later than it can be, silences nothing (QA-539)",
          arguments: [(-5, false), (0, false), (3, true), (11, true), (12, false), (600, false)] as [(TimeInterval, Bool)],
          [(FirstArmEnding.notSent, false, "Arm wasn't sent"), (.unknown, false, "Arm wasn't sent"), (.refused, true, "Home alarm won't arm (Away)")])
    func readingsTime(_ read: (at: TimeInterval, counts: Bool), _ end: (ending: FirstArmEnding, sent: Bool, told: String)) async throws {
        #expect(widgetDispatchSkewTolerance == 1, "the times above stand around it")
        let house = House(), arm = try await house.tap()
        if end.sent { try house.send(arm) }
        try look(house, arm, "armed_away", at: read.at)
        try house.fail(arm)
        house.end(end.ending, arm, at: 10)
        #expect(house.phone.showing == (read.counts ? nil : end.told))
        #expect(house.phone.due == nil)
    }

    @Test("Refused, and armed another way by then: told as that (QA-539)", arguments: [
        ("armed_home", true, "Armed home instead"), ("armed_home", false, nil), ("triggered", true, nil), ("armed_away", true, nil),
    ] as [(String, Bool, String?)])
    func leftAnotherWay(_ state: String, _ sent: Bool, _ told: String?) async throws {
        let house = House(), arm = try await house.tap()
        if sent { try house.send(arm) }
        try look(house, arm, state, at: 3)
        _ = try house.store.finishArmLeft(expectedScope: "home", operationID: arm.id, state: state)
        for _ in 0..<2 { house.end(.left, arm) }
        #expect(house.phone.showing?.lowercased() == told?.lowercased() && house.phone.posts == (told == nil ? 0 : 1))
        #expect(house.phone.due == nil)
        #expect(try house.store.snapshot().toldFailures.isEmpty == (told == nil))
    }

    @Test("Never sent with Safety alerts switched off meanwhile: nothing")
    func neverSentWhileOff() async throws {
        let house = House(), arm = try await house.tap()
        house.phone.enabled = false
        try house.fail(arm)
        house.end(.notSent, arm)
        #expect(house.phone.due == nil && house.phone.showing == nil && house.phone.posts == 0)
    }

    @Test("What an error says about the first Arm")
    func errors() {
        #expect(FirstArmEnding(WidgetNotSent()) == .notSent)
        #expect(FirstArmEnding(HaError("Service rejected", code: 400)) == .refused)
        #expect(FirstArmEnding(HaError("Couldn't confirm · Refresh to check")) == .unknown)
        // A 401 never proves that nothing was done: it stays "Couldn't confirm" (QA-193).
        for text in [HaClientText.notSent, HaClientText.unavailable, HaClientText.signedOut, "Sign-in rejected: check the token"] {
            #expect(FirstArmEnding(HaError(text, code: 401)) == .unknown, "\(text)")
        }
        #expect(FirstArmEnding(CancellationError()) == .unknown)
    }

    @Test("A kept reading from before the panel armed never says it didn't")
    func keptReading() async throws {
        let house = House(), arm = try await house.tap()
        try house.send(arm)
        await house.read("disarmed", at: 3, now: 200)
        #expect(house.phone.posts == 0 && house.phone.due != nil)
        await house.read("armed_away", at: 201, changed: 60)
        #expect(house.phone.posts == 0 && house.phone.due == nil)
    }

    @Test("A reading from while the Arm may still have run decides nothing, however late it is looked at")
    func keptReadingFromDuringTheStep() async throws {
        let house = House(), arm = try await house.tap()
        try house.send(arm)
        await house.read("disarmed", at: 60, now: 200)
        #expect(house.phone.posts == 0 && house.phone.due != nil)
        await house.read("disarmed", at: 151, now: 200)
        #expect(house.phone.showing == "Home alarm won't arm (Away)" && house.phone.posts == 1)
    }

    @Test("Armed after all: a shown failure goes, and the card's line with it")
    func armedAfterAll() async throws {
        for retried in [false, true] {
            let house = House(), arm = try await house.tap()
            try house.send(arm)
            if retried { #expect(await house.phone.notifier.begin(arm, sent: true, scope: "home", store: house.store, first: true, now: Self.now + 25)) }
            try house.fail(arm)
            if retried { house.phone.notifier.ended(.notArmed, arm, scope: "home", store: house.store) } else { await house.read("disarmed", at: 151) }
            #expect(house.phone.showing == "Home alarm won't arm (Away)")
            await house.read("armed_away", at: 4_000_000)
            #expect(house.phone.showing == nil && house.phone.posts == 1)
            #expect(try house.store.snapshot().alarmOperation == nil)
        }
    }

    @Test("iOS takes the alert late, after the Arm left: it still counts as sent")
    func lateAfterTheClaim() async throws {
        let house = House(), arm = try house.tapAlone()
        try house.send(arm)
        await house.first(arm, at: 3)
        #expect(house.phone.due == Self.now + 153)
        await house.read("armed_away", at: 5)
        #expect(house.phone.due == nil)
    }

    @Test("iOS takes the alert after the step ended: told if it was sent, gone if it wasn't")
    func lateAfterTheEnd() async throws {
        for sent in [true, false] {
            let house = House(), arm = try house.tapAlone()
            if sent {
                try house.send(arm)
                try house.fail(arm)
                house.end(.unknown, arm)
            } else {
                _ = try house.store.finishAlarmNotSent(expectedScope: "home", operationID: arm.id)
                house.end(.notSent, arm)
            }
            await house.first(arm, at: 30)
            #expect((house.phone.due != nil) == sent)
        }
    }

    @Test("iOS takes the alert after the retry began or told its ending: still one")
    func lateAfterTheRetry() async throws {
        let house = House(), arm = try house.tapAlone()
        try house.send(arm)
        #expect(await house.phone.notifier.begin(arm, sent: true, scope: "home", store: house.store, now: Self.now + 25))
        try house.fail(arm)
        await house.first(arm, at: 26)
        #expect(house.phone.due == Self.now + 175)            // the retry's own time
        house.phone.notifier.ended(.notArmed, arm, scope: "home", store: house.store)
        await house.first(arm, at: 60)
        #expect(house.phone.due == nil && house.phone.posts == 1)
        // Nor after a Goodnight that arms.
        let other = House(), second = try other.tapAlone()
        try other.send(second)
        other.phone.notifier.superseded(scope: "home", store: other.store)
        await other.first(second, at: 3)
        #expect(other.phone.due == nil)
    }

    @Test("Armed, read before the retry's Arm left, doesn't take its alert away")
    func readBeforeTheRetrysSend() async throws {
        let house = House(), arm = try await house.tap()
        try house.send(arm)
        #expect(await house.phone.notifier.begin(arm, sent: true, scope: "home", store: house.store, now: Self.now + 25))
        #expect(try house.store.armCheckLeaves(operationID: arm.id, now: Self.now + 30) != nil)
        await house.read("armed_away", at: 28)
        #expect(house.phone.due != nil)
        await house.read("armed_away", at: 31)
        #expect(house.phone.due == nil && house.phone.posts == 0)
    }

    @Test("The retry takes the same alert on, and the first Arm's ending no longer touches it")
    func retryTakesOver() async throws {
        let house = House(), arm = try await house.tap()
        try house.send(arm)
        #expect(await house.phone.notifier.begin(arm, sent: true, scope: "home", store: house.store, now: Self.now + 25))
        #expect(house.phone.due == Self.now + 175)
        try house.fail(arm)
        for ending in [FirstArmEnding.unknown, .notSent, .refused, .left] { house.end(ending, arm) }
        #expect(house.phone.due == Self.now + 175 && house.phone.posts == 0)
        house.phone.notifier.ended(.notArmed, arm, scope: "home", store: house.store)
        #expect(house.phone.showing == "Home alarm won't arm (Away)" && house.phone.posts == 1)
    }

    @Test("Only an Arm gets a check: the store refuses a Disarm by itself too")
    func disarmHasNoCheck() async throws {
        let house = House(), disarm = try await house.tap("disarm")
        try house.send(disarm)
        #expect(try !house.store.beginFirstArmCheck(expectedScope: "home", operationID: disarm.id, now: Self.now + 1))
        #expect(try house.store.snapshot().armCheck == nil)
        #expect(house.phone.due == nil && house.phone.schedules == 0)
    }

    @Test("Arm, then Disarm at once: the Arm's alert goes and stays away")
    func armThenDisarm() async throws {
        let house = House(), arm = try await house.tap()
        try house.send(arm)
        try house.fail(arm)
        _ = try await house.tap("disarm", at: 10)
        #expect(house.phone.due == nil)                       // a Disarm schedules none
        #expect(try house.store.snapshot().armCheck == nil)
        for ending in [FirstArmEnding.unknown, .refused] { house.end(ending, arm) }
        await house.read("disarmed", at: 400, changed: 12)
        #expect(house.phone.due == nil && house.phone.posts == 0)
    }

    @Test("Arm again: the older one's ending never takes the newer one's alert")
    func armTwice() async throws {
        let house = House(), first = try await house.tap()
        try house.send(first)
        try house.fail(first)
        _ = try await house.tap("armHome", at: 40)
        for ending in [FirstArmEnding.notSent, .refused, .armed, .unknown] { house.end(ending, first) }
        #expect(house.phone.due == Self.now + 190 && house.phone.posts == 0)
    }

    @Test("Safety alerts off: nothing is scheduled and the Arm may go")
    func off() async throws {
        let house = House()
        house.phone.enabled = false
        let arm = try await house.tap()
        #expect(house.phone.due == nil && house.phone.schedules == 0, "not even for a moment")
        #expect(try house.store.snapshot().armCheck == nil)
        try house.send(arm)
    }

    @Test("A Goodnight that arms meanwhile: the first Arm's failure starts no retry and no second alert")
    func goodnight() async throws {
        let house = House(), arm = try await house.tap()
        try house.send(arm)
        house.phone.notifier.superseded(scope: "home", store: house.store)
        #expect(await !house.phone.notifier.begin(arm, sent: true, scope: "home", store: house.store, first: true, now: Self.now + 25))
        #expect(house.phone.due == nil && house.phone.posts == 0)
        #expect(try house.store.snapshot().armCheck == nil)
    }

    @Test("A reading showed it armed while the step still ran: its late failure starts no retry and no alert")
    func settledBeforeTheFailure() async throws {
        let house = House(), arm = try await house.tap()
        try house.send(arm)
        await house.read("armed_away", at: 5, changed: 3)
        #expect(try house.store.snapshot().armCheck == nil)
        #expect(try house.store.snapshot().alarmOperation?.id == arm.id, "the step still runs")
        #expect(await !house.phone.notifier.begin(arm, sent: true, scope: "home", store: house.store, first: true, now: Self.now + 25))
        #expect(house.phone.due == nil && house.phone.posts == 0)
        #expect(try house.store.snapshot().armCheck == nil)
    }

    /// The runtime compiles only with the app.
    @Test("The alarm's runtime: alert first, then the send; every ending is told")
    func runtime() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let code = try String(contentsOf: root.appendingPathComponent("Shared/AlarmActionRuntime.swift"), encoding: .utf8)
        let begin = try #require(code.range(of: "await waitAtMost(ArmSafetyText.scheduleLimit) {"))
        let step = try #require(code.range(of: "let outcome = try await executeAlarmAction("))
        #expect(begin.upperBound < step.lowerBound)
        // An alert that iOS takes between the two would otherwise be nobody's.
        let over = try #require(code.range(of: "store.finishAlarmNotSent(")), told = try #require(code.range(of: "firstEnded(.notSent,"))
        #expect(over.upperBound < told.lowerBound)
        let failed = try #require(code.range(of: "error: message)")), says = try #require(code.range(of: "firstEnded(FirstArmEnding(error),"))
        #expect(failed.upperBound < says.lowerBound)
        #expect(code.contains("if !(error is CancellationError) { ArmSafety.notifier.firstEnded("))
        for ending in ["firstEnded(.armed,", "firstEnded(.left,", "firstEnded(.notSent,", "firstEnded(FirstArmEnding(error),"] {
            #expect(code.contains(ending), "\(ending)")
        }
        #expect(!code.contains("firstEnded(.unknown"))   // interrupted: its alert stays
    }
}
