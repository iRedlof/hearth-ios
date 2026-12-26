import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// A tap on Arm shows "Working…" while a slow home hasn't answered: the key's action ends once the request has gone out
/// (QA-462). Nothing here may send an Arm twice, late, or lose one without a word.
@Suite("The Arm key's action ends once the Arm has gone out (QA-462)", .takesTurns(within: .seconds(30)))
struct ArmHandoffTests {
    private static let panel = AlarmKeyHome.panel, scope = "fixture"

    /// What happened, in order.
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        var lines: [String] { lock.withLock { all } }
        func add(_ line: String) { lock.withLock { all.append(line) } }
    }
    /// Holds whoever waits until it is opened, or its task is cancelled.
    private struct Gate: Sendable {
        private let stream: AsyncStream<Void>, end: AsyncStream<Void>.Continuation
        init() { (stream, end) = AsyncStream<Void>.makeStream() }
        func open() { end.finish() }
        func wait() async throws { for await _ in stream {}; try Task.checkCancellation() }
    }
    private struct Refused: Error {}

    // MARK: The action

    @Test("A home that holds its answer back: the action ends after the send, the Arm goes on and is handed over once")
    func slowHome() async throws {
        let log = Log(), answer = Gate()
        var kept: Task<Void, any Error>?
        let atLast = Task { try await Task.sleep(for: .seconds(3)); answer.open() }   // an action that waits for it ends too, and is red
        try await ArmHandoff.run(quick: .milliseconds(20)) { sent in
            log.add("sent"); sent(); sent()   // iOS may tell it more than once
            try await answer.wait()
            log.add("answered")
        } handedOff: { kept = $0; log.add("handed over"); return true }
        #expect(log.lines == ["sent", "handed over"])
        atLast.cancel()
        answer.open()
        try await #require(kept).value
        #expect(log.lines == ["sent", "handed over", "answered"])
    }

    // One test for each case: the limit adds up all cases of a test, and on one busy thread their waits alone came to 25 and 34 s (QA-516).
    @Test("A quick home: the action ends with the Arm, as before")
    func quickHome() async throws { try await quickHome(fails: false) }

    @Test("A quick home that refuses: the action ends with the Arm, as before, and what it threw comes out")
    func quickHomeRefuses() async throws { try await quickHome(fails: true) }

    private func quickHome(fails: Bool) async throws {
        let log = Log()
        let arm: @Sendable (@escaping @Sendable () -> Void) async throws -> Void = { sent in
            sent()
            if fails { throw Refused() }
            log.add("armed")
        }
        if fails {
            await #expect(throws: Refused.self) { try await ArmHandoff.run(quick: .seconds(20), arm) { _ in log.add("handed over"); return true } }
        } else {
            try await ArmHandoff.run(quick: .seconds(20), arm) { _ in log.add("handed over"); return true }
        }
        #expect(log.lines == (fails ? [] : ["armed"]))
    }

    @Test("Until the Arm has gone out the action keeps running, however slow the home; never told, it runs to the end")
    func notSentYet() async throws {
        let log = Log(), read = Gate()
        let action = Task {
            try await ArmHandoff.run(quick: .zero) { _ in try await read.wait(); log.add("over") } handedOff: { _ in log.add("handed over"); return true }
            log.add("action ended")
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(log.lines.isEmpty)
        read.open()
        try await action.value
        #expect(log.lines == ["over", "action ended"])
    }

    @Test("iOS gives no extra time: the action keeps waiting, as before the hand-over, and ends with the Arm")
    func noExtraTime() async throws { try await noExtraTime(fails: false) }

    @Test("iOS gives no extra time and the home refuses: the action keeps waiting, as before the hand-over, and what the Arm threw comes out")
    func noExtraTimeRefused() async throws { try await noExtraTime(fails: true) }

    private func noExtraTime(fails: Bool) async throws {
        let log = Log(), answer = Gate(), asked = Gate()
        let action = Task {
            defer { log.add("action ended") }
            try await ArmHandoff.run(quick: .milliseconds(20)) { sent in
                sent()
                try await answer.wait()
                log.add("answered")
                if fails { throw Refused() }
            } handedOff: { _ in log.add("no time"); asked.open(); return false }
        }
        try await asked.wait()
        try await Task.sleep(for: .milliseconds(100))
        #expect(log.lines == ["no time"], "still waiting, the Arm not cancelled")
        answer.open()
        if fails { await #expect(throws: Refused.self) { try await action.value } } else { try await action.value }
        #expect(log.lines == ["no time", "answered", "action ended"])
    }

    @Test("iOS ends the action before the send: the Arm stops with it and is never sent")
    func cancelledBeforeTheSend() async throws {
        let log = Log(), read = Gate()
        let action = Task {
            try await ArmHandoff.run(quick: .zero) { sent in try await read.wait(); log.add("sent"); sent() } handedOff: { _ in log.add("handed over"); return true }
        }
        try await Task.sleep(for: .milliseconds(50))
        action.cancel()
        await #expect(throws: CancellationError.self) { try await action.value }
        read.open()
        try await Task.sleep(for: .milliseconds(50))
        #expect(log.lines.isEmpty)
    }

    // MARK: What the card says, and what goes out

    /// A disarmed home, and an Arm tapped on its card at 0.
    private func tapped() throws -> (home: AlarmKeyHome, id: String, before: AlarmSnapshot) {
        let home = AlarmKeyHome()
        try home.draw(at: -600)
        let before = home.card
        #expect(home.key(.panel) == "armHome")
        return (home, try #require(try home.tap(.panel, at: 0)), before)
    }
    private func claim(_ home: AlarmKeyHome, _ id: String, at seconds: TimeInterval) throws -> WidgetDispatchClaim {
        try home.store.claimLockStepDispatch(expectedScope: Self.scope, operationID: id, now: AlarmKeyHome.at(seconds))
    }
    private func begin(_ home: AlarmKeyHome, _ action: String, on card: AlarmSnapshot, at seconds: TimeInterval) throws -> HaStoreSnapshot? {
        try home.store.beginAlarmOperation(expectedScope: card.requestScope, expectedRevision: card.alarmRevision, entityID: Self.panel,
                                           action: action, now: AlarmKeyHome.at(seconds), tappedAt: AlarmKeyHome.at(seconds))
    }
    private func title(_ home: AlarmKeyHome, _ action: String = "armHome") -> String? { home.card.alarmKeyTitle(for: action) }

    @Test("iOS ends Hearth before the send: nothing goes out, not later either, and the card says it didn't arm")
    func endedBeforeTheSend() throws {
        let (home, id, _) = try tapped()
        try home.draw(at: 7)
        #expect(title(home) == "Working…" && home.key(.panel) == "")
        // No early read ends an Arm that was never sent, whatever the panel says.
        home.set(Self.panel, "armed_home")
        #expect(try home.store.settleArm(expectedScope: Self.scope, operationID: id, reading: home.reading(Self.panel, at: 7)) == nil)
        #expect(alarmProgressTimeline(try home.store.snapshot(), now: AlarmKeyHome.at(1)).reloadAt == AlarmKeyHome.at(96))
        home.set(Self.panel, "disarmed")
        #expect(try claim(home, id, at: 20) == .late(.hardCap), "Hearth woke up late")
        _ = try home.store.expireAlarmOperation(now: AlarmKeyHome.at(96))
        try home.draw(at: 96)
        #expect(home.card.commandFeedback == "Didn't arm" && title(home) == "Try again")
        #expect(try claim(home, id, at: 97) == .notCurrent)
    }

    @Test("iOS stops Hearth after the send: a read 6 s after the tap finds the alarm armed, and Disarm is there")
    func endedAfterTheSend() throws {
        let (home, id, _) = try tapped()
        #expect(try claim(home, id, at: 1) == .claimed)
        try home.draw(at: 2)
        #expect(title(home) == "Working…" && home.key(.panel) == "")
        #expect(alarmProgressTimeline(try home.store.snapshot(), now: AlarmKeyHome.at(2)) == AlarmProgressTimeline(redraws: [], reloadAt: AlarmKeyHome.at(6)))
        // Not armed yet, or a reading from before the send: it still runs, and more reads follow.
        for (state, read) in [("disarmed", 6.0), ("triggered", 6), ("armed_away", 6), ("armed_home", 1), ("arming", 1), ("armed_home", 0.5)] {
            home.set(Self.panel, state)
            #expect(try home.store.settleArm(expectedScope: Self.scope, operationID: id, reading: home.reading(Self.panel, at: read)) == nil, "\(state) \(read)")
        }
        #expect(try home.store.snapshot().alarmOperation?.pending == true)
        #expect(alarmProgressTimeline(try home.store.snapshot(), now: AlarmKeyHome.at(6)).reloadAt == AlarmKeyHome.at(21), "20 s after the send")
        #expect(alarmProgressTimeline(try home.store.snapshot(), now: AlarmKeyHome.at(21)).reloadAt == AlarmKeyHome.at(96))
        home.set(Self.panel, "armed_home")
        #expect(try home.store.settleArm(expectedScope: Self.scope, operationID: "another", reading: home.reading(Self.panel, at: 6)) == nil)
        #expect(try home.store.settleArm(expectedScope: Self.scope, operationID: id, reading: home.reading(Self.panel, at: 6)) != nil)
        try home.draw(at: 6)
        #expect(home.card.operation == nil && home.key(.panel) == "disarm")
        #expect(try home.tap(.panel, at: 9) != nil, "a Disarm begins at once")
        #expect(try claim(home, id, at: 9) == .notCurrent, "the Arm isn't sent again")
    }

    @Test("iOS stops Hearth and the exit delay runs, or the alarm goes off: Disarm is back with the read at 6 s or 21 s", arguments: [
        ("arming", 6.0), ("arming", 21), ("triggered", 21), ("armed_away", 21), ("pending", 21),
    ])
    func stoppedInTheExitDelay(_ state: String, _ read: TimeInterval) throws {
        let (home, id, _) = try tapped()
        #expect(try claim(home, id, at: 1) == .claimed)
        try home.draw(at: 2)
        #expect(home.key(.panel) == "")
        home.set(Self.panel, state)
        #expect(try home.store.settleArm(expectedScope: Self.scope, operationID: id, reading: home.reading(Self.panel, at: read)) != nil)
        try home.draw(at: read)
        #expect(home.key(.panel) == "disarm")
        let ended = try #require(try home.store.snapshot().alarmOperation)
        #expect(!ended.pending && ended.onlyChecks, "it may have gone through: never told as armed, never sent again")
        #expect(!alarmSafetyRetryApplies(.unconfirmed, action: "armHome", sendUncertain: ended.sendUncertain == true, enabled: true))
        #expect(try claim(home, id, at: read + 1) == .notCurrent)
        #expect(try home.tap(.panel, at: read + 3) != nil, "a Disarm begins")
    }

    @Test("Off or unreadable 20 s after the send: nothing is ended or offered, and the read at 96 s stays", arguments: ["disarmed", "unavailable", "unknown"])
    func stoppedAndOff(_ state: String) throws {
        let (home, id, _) = try tapped()
        #expect(try claim(home, id, at: 1) == .claimed)
        home.set(Self.panel, state)
        #expect(try home.store.settleArm(expectedScope: Self.scope, operationID: id, reading: home.reading(Self.panel, at: 21)) == nil)
        try home.draw(at: 21)
        #expect(title(home) == "Working…")
        #expect(alarmProgressTimeline(try home.store.snapshot(), now: AlarmKeyHome.at(21)).reloadAt == AlarmKeyHome.at(96))
    }

    @Test("The read doesn't take away the alert that is still owed")
    func alertStays() throws {
        let (home, id, _) = try tapped()
        #expect(try home.store.beginFirstArmCheck(expectedScope: Self.scope, operationID: id, now: AlarmKeyHome.at(0.5)))
        #expect(try claim(home, id, at: 1) == .claimed)
        home.set(Self.panel, "arming")
        #expect(try home.store.settleArm(expectedScope: Self.scope, operationID: id, reading: home.reading(Self.panel, at: 6)) != nil)
        #expect(try home.store.snapshot().armCheck?.operationID == id)
    }

    @Test("Hearth learns that its time is over after the send: No answer, Check again, never Try again")
    func timeOverAfterTheSend() throws {
        let (home, id, _) = try tapped()
        #expect(try claim(home, id, at: 1) == .claimed)
        try home.store.markLockSendUncertain(expectedScope: Self.scope, operationID: id)
        _ = try home.store.finishAlarmOperation(expectedScope: Self.scope, operationID: id, error: "Update interrupted · Refresh to check")
        try home.draw(at: 5)
        #expect(home.card.commandFeedback == "No answer from the alarm" && title(home) == "Check again")
        #expect(home.card.operation?.onlyChecks == true)
        home.set(Self.panel, "armed_home")
        try home.draw(at: 8)
        #expect(home.key(.panel) == "disarm" && home.card.commandFeedback != "No answer from the alarm")
    }

    @Test("While the Arm is open neither a Disarm nor a second Arm begins, from the new card or the old picture")
    func tapsMeanwhile() throws {
        let (home, id, before) = try tapped()
        #expect(try claim(home, id, at: 1) == .claimed)
        try home.draw(at: 2)
        for action in ["disarm", "armHome", "armAway"] {
            for card in [home.card, before] { #expect(try begin(home, action, on: card, at: 3) == nil, "\(action)") }
        }
        #expect(try home.tap(.panel, at: 3) == nil && title(home) == "Working…")
        #expect(try claim(home, id, at: 3) == .notCurrent, "one send")
        let kept = try #require(try home.store.snapshot().alarmOperation)
        #expect(kept.id == id && kept.pending)
        // The alarm answers: the Disarm is let in.
        _ = try home.store.finishAlarmOperation(expectedScope: Self.scope, operationID: id, error: nil)
        home.set(Self.panel, "armed_home")
        try home.draw(at: 4)
        #expect(home.key(.panel) == "disarm")
        #expect(try home.tap(.panel, at: 6) != nil)
    }

    @Test("A Disarm is never settled by the early read, and has no read of its own at 6 s")
    func disarmAsBefore() throws {
        let home = AlarmKeyHome()
        home.set(Self.panel, "armed_home")
        try home.draw(at: -600)
        let id = try #require(try home.tap(.panel, at: 0))
        #expect(try claim(home, id, at: 1) == .claimed)
        #expect(alarmProgressTimeline(try home.store.snapshot(), now: AlarmKeyHome.at(2)).reloadAt == AlarmKeyHome.at(96))
        home.set(Self.panel, "disarmed")
        #expect(try home.store.settleArm(expectedScope: Self.scope, operationID: id, reading: home.reading(Self.panel, at: 6)) == nil)
    }

    // MARK: The looks

    private static func looks(_ states: [String], early: Bool = true, ends: Bool = false) async throws -> (ending: AlarmActionResult, waits: [String], sends: Int) {
        let waits = Log(), reads = Log(), sends = Log()
        let look: @Sendable (Int) async throws -> Void = { waits.add("\(armCardLooks[$0])") }
        let ending = try await executeAlarmAction(entityID: panel, action: "armHome", isCurrent: { true }, read: {
            defer { reads.add("") }
            return HaStateReading(entityID: panel, json: #"{"entity_id":"\#(panel)","state":"\#(states[min(reads.lines.count, states.count - 1)])","attributes":{"supported_features":63}}"#, checkedAt: Date())
        }, send: { _ in sends.add("") }, wait: { waits.add("2") }, waitForLook: early ? look : nil,
           endsWhileArming: ends, confirmationAttempts: early ? armCardLooks.count : 10)
        return (ending, waits.lines, sends.lines.count)
    }

    @Test("The looks after an Arm come early at first, about 20 s in all as before; one send. Who doesn't ask waits as before")
    func looks() async throws {
        #expect(armCardLooks == [0.3, 0.5, 1.2] + Array(repeating: 2, count: 9) && abs(armCardLooks.reduce(0, +) - 20) < 0.001)
        #expect(armCardLooks.prefix(2).reduce(0, +) < 1.2, "two looks before the action ends")
        let quick = try await Self.looks(["disarmed", "disarmed", "armed_home"])
        #expect(quick.ending == .confirmed && quick.waits == ["0.3", "0.5"] && quick.sends == 1)
        let never = try await Self.looks(["disarmed"])
        #expect(never.ending == .unconfirmed && never.waits.count == 12 && never.sends == 1)
        #expect(try await Self.looks(["disarmed"], early: false).waits == Array(repeating: "2", count: 10))
    }

    @Test("A look that shows the exit delay ends the Arm, so Disarm is there at once; who doesn't ask waits for the end")
    func exitDelay() async throws {
        let arming = try await Self.looks(["disarmed", "arming", "armed_home"], ends: true)
        #expect(arming.ending == .unconfirmed && arming.waits == ["0.3"] && arming.sends == 1)
        let later = try await Self.looks(["disarmed", "disarmed", "disarmed", "arming"], ends: true)
        #expect(later.ending == .unconfirmed && later.waits == ["0.3", "0.5", "1.2"] && later.sends == 1)
        #expect(try await Self.looks(["disarmed", "arming", "armed_home"]).ending == .confirmed)
    }

    @Test("Ended in its exit delay: Disarm on the card, nothing about a failure, one read once the delay is over")
    func cardInTheExitDelay() throws {
        let (home, id, _) = try tapped()
        #expect(try claim(home, id, at: 1) == .claimed)
        home.set(Self.panel, "arming")
        _ = try home.store.observeAlarmOperation(expectedScope: Self.scope, operationID: id, reading: home.reading(Self.panel, at: 1.4))
        _ = try home.store.finishAlarmOperation(expectedScope: Self.scope, operationID: id, error: "Couldn't confirm · Refresh to check")
        try home.draw(at: 1.5)
        #expect(home.key(.panel) == "disarm" && home.card.commandFeedback == nil && home.card.stateWord == "Arming…")
        #expect(try #require(alarmProgressTimeline(try home.store.snapshot(), now: AlarmKeyHome.at(1.5)).reloadAt) < AlarmKeyHome.at(125))
        home.set(Self.panel, "armed_home")
        try home.draw(at: 31)
        #expect(home.key(.panel) == "disarm" && home.card.commandFeedback == nil)
    }

    // MARK: The card's read ends it while Hearth's own part still runs

    /// An Arm sent just now, its alert owed, and the card's read has seen `state`. In real time, as the notifier reads the clock.
    private func endedByTheCard(_ state: String) throws -> (home: AlarmKeyHome, operation: AlarmOperation) {
        let home = AlarmKeyHome(), start = Date().addingTimeInterval(-7)
        let id = try #require(try home.store.beginAlarmOperation(expectedScope: Self.scope, expectedRevision: home.store.snapshot().alarmRevision,
            entityID: Self.panel, action: "armHome", now: start, tappedAt: start)?.alarmOperation?.id)
        #expect(try home.store.beginFirstArmCheck(expectedScope: Self.scope, operationID: id, now: start))
        #expect(try home.store.claimLockStepDispatch(expectedScope: Self.scope, operationID: id, now: start.addingTimeInterval(0.5)) == .claimed)
        #expect(try home.store.settleArm(expectedScope: Self.scope, operationID: id, reading: Self.now(state)) != nil)
        return (home, try #require(try home.store.snapshot().alarmOperation))
    }
    private static func now(_ state: String) -> HaStateReading {
        HaStateReading(entityID: panel, json: #"{"entity_id":"\#(panel)","state":"\#(state)","attributes":{"supported_features":63}}"#, checkedAt: Date())
    }

    @Test("The card's read ends the Arm on the exit delay while the home hasn't answered: Hearth reads on, and no alert is left")
    func followed() async throws {
        let (home, operation) = try endedByTheCard("arming")
        #expect(armEndedByCard(try home.store.snapshot(), scope: Self.scope, operationID: operation.id))
        let log = Log(), reads = Log()
        let notifier = ArmSafetyNotifier(schedule: { _, _ in }, post: { alert, _ in log.add(alert.title) }, cancelScheduled: {},
                                         remove: { log.add("removed") }, enabled: { true }, failed: { Issue.record($0) })
        await followArming(operation, scope: Self.scope, store: home.store, notifier: notifier, read: {
            reads.add("")
            return Self.now(reads.lines.count < 3 ? "arming" : "armed_home")
        }, wait: {})
        #expect(reads.lines.count == 3)
        #expect(log.lines == ["removed"], "nothing told, the owed alert taken away")
        #expect(try home.store.snapshot().armCheck == nil)
    }

    @Test("Nobody follows an Arm that still runs, that a Disarm has replaced, or of another account")
    func notFollowed() throws {
        let (home, operation) = try endedByTheCard("arming")
        #expect(!armEndedByCard(try home.store.snapshot(), scope: "another", operationID: operation.id))
        #expect(!armEndedByCard(nil, scope: Self.scope, operationID: operation.id))
        let disarm = try #require(try home.store.beginAlarmOperation(expectedScope: Self.scope, expectedRevision: home.store.snapshot().alarmRevision,
            entityID: Self.panel, action: "disarm")?.alarmOperation?.id)
        #expect(!armEndedByCard(try home.store.snapshot(), scope: Self.scope, operationID: operation.id))
        #expect(!armEndedByCard(try home.store.snapshot(), scope: Self.scope, operationID: disarm))
        let (running, id, _) = try tapped()
        #expect(try claim(running, id, at: 1) == .claimed)
        #expect(!armEndedByCard(try running.store.snapshot(), scope: Self.scope, operationID: id))
    }

    // MARK: A second tap on the same spot

    /// The Arm key `index` (0 Home, 1 Away) tapped at 0; its Arm over at `over` with the panel in `state`, that card handed to iOS at `drawn`.
    private func armed(_ index: Int, _ state: String = "arming", over: TimeInterval, drawn: TimeInterval) throws -> (home: AlarmKeyHome, id: String, before: AlarmSnapshot) {
        let home = AlarmKeyHome()
        try home.draw(at: -600)
        let before = home.card
        #expect(home.key(.panel, index) == Self.arms[index])
        let id = try #require(try home.tap(.panel, index, at: 0))
        #expect(try claim(home, id, at: 0.1) == .claimed)
        home.set(Self.panel, state)
        _ = try home.store.observeAlarmOperation(expectedScope: Self.scope, operationID: id, reading: home.reading(Self.panel, at: over))
        _ = try home.store.finishAlarmOperation(expectedScope: Self.scope, operationID: id, error: state == "arming" ? "Couldn't confirm · Refresh to check" : nil)
        try home.draw(at: drawn)
        #expect(home.key(.panel) == "disarm")
        return (home, id, before)
    }
    private static let arms = ["armHome", "armAway"]
    /// The command in the store: it stays the Arm (or none, once that is confirmed) while a tap is refused.
    private func command(_ home: AlarmKeyHome) throws -> String? { try home.store.snapshot().alarmOperation?.id }

    @Test("Arm, then a second tap on the same spot at 1.0, 1.5 or 2.5 s: one Arm and nothing else; at 4.1 s Disarm goes out, once",
          arguments: [0, 1], ["arming", "armed"])
    func secondTap(index: Int, state: String) throws {
        let panel = state == "arming" ? state : ["armed_home", "armed_away"][index]
        for drawn in [0.4, 1.0] {
            for second in [1.0, 1.5, 2.5, 3.9] {
                let (home, _, before) = try armed(index, panel, over: 0.3, drawn: drawn)
                let kept = try command(home)
                #expect(try home.tap(.panel, at: second) == nil, "\(drawn) \(second)")
                #expect(try begin(home, Self.arms[index], on: before, at: second) == nil, "from the old picture")
                #expect(try command(home) == kept)
                // The refused tap doesn't hold the next one back, nor does drawing it again.
                try home.draw(at: 4)
                let sent = try #require(try home.tap(.panel, at: 4.1), "\(drawn) \(second)")
                #expect(try home.tap(.panel, at: 4.3) == nil && command(home) == sent)
            }
        }
    }

    @Test("A siren in those seconds: Disarm goes out at once, once", arguments: [0, 1])
    func secondTapInASiren(index: Int) throws {
        let (home, _, _) = try armed(index, over: 0.9, drawn: 1)
        home.set(Self.panel, "triggered")
        try home.draw(at: 1.3)
        let sent = try #require(try home.tap(.panel, at: 1.5))
        #expect(try home.tap(.panel, at: 1.7) == nil && command(home) == sent)
    }

    /// Main, 2026-12-26: the 4 s count after an Arm that wasn't sent too. Who sees nothing happen taps again, and that tap
    /// would disarm a house someone else has armed. The panel's reading is clear here: without one the card has no Disarm.
    @Test("Someone else has armed, so the Arm isn't sent: a second tap at 2 s sends nothing, at 5 s Disarm works, in a siren at once",
          arguments: [0, 1], ["armed_home", "armed_away"])
    func secondTapAfterAnUnsentArm(index: Int, state: String) throws {
        func unsent(handedOver: TimeInterval = 0.3) throws -> AlarmKeyHome {
            let home = AlarmKeyHome()
            try home.draw(at: -600)
            home.set(Self.panel, state)
            let id = try #require(try home.tap(.panel, index, at: 0))
            if state == ["armed_home", "armed_away"][index] {
                _ = try home.store.finishAlarmOperation(expectedScope: Self.scope, operationID: id, error: nil)   // it is as asked
            } else {
                _ = try home.store.finishAlarmNotSent(expectedScope: Self.scope, operationID: id)
            }
            try home.draw(at: 0.3, handedOver: handedOver)
            // Dimmed on every card before 4 s and bright on every one from there, also on those QA-532 draws again.
            #expect(home.card.disarmDimmed == true && home.cards.contains { $0.at == AlarmKeyHome.at(4) })
            for entry in home.cards {
                #expect(alarmKeyCommands(entry.card)["panel"]?.first == "disarm", "\(entry.at)")
                #expect(entry.card.disarmDimmed == (entry.at < AlarmKeyHome.at(4) ? true : nil), "\(entry.at)")
            }
            return home
        }
        let home = try unsent(), kept = try command(home)
        for second in [2, 3.9] { #expect(try home.tap(.panel, at: second) == nil) }
        #expect(try command(home) == kept)
        let sent = try #require(try home.tap(.panel, at: 5), "the refused taps didn't make it longer")
        #expect(try command(home) == sent)
        // It ends with the dimming, 4 s after the Arm's tap, also when the card came after a slow read.
        for handedOver in [0.3, 2.5] {
            let ends = try unsent(handedOver: handedOver)
            #expect(try ends.tap(.panel, at: 3.99) == nil)
            #expect(try ends.tap(.panel, at: 4) != nil, "\(handedOver)")
        }
        let siren = try unsent()
        siren.set(Self.panel, "triggered")
        try siren.draw(at: 1.3)
        #expect(siren.card.disarmDimmed == nil)
        #expect(try siren.tap(.panel, at: 1.4) != nil)
    }

    @Test("The Arm wasn't sent and the panel can't be read: no Disarm on the card, and the 4 s hold none back later", arguments: ["unknown", "unavailable", nil])
    func unreadableAfterAnUnsentArm(state: String?) throws {
        let home = AlarmKeyHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap(.panel, at: 0))
        try home.end(.panel, id, at: 0.2, error: "Action no longer available")
        if let state { home.set(Self.panel, state) }
        for seconds in [0.3, 2, 3.9] {
            try home.draw(at: seconds, unreachable: state == nil)
            #expect(home.cards.allSatisfy { alarmKeyCommands($0.card)["panel"]?.contains("disarm") != true && $0.card.disarmDimmed == nil })
        }
        home.set(Self.panel, "armed_away")
        try home.draw(at: 5)
        #expect(home.key(.panel) == "disarm" && home.card.disarmDimmed == nil)
        #expect(try home.tap(.panel, at: 5.1) != nil)
    }

    @Test("A slow home: Disarm takes no tap for a second after its card is handed over, then it works", arguments: [0, 1], [3.5, 6])
    func secondTapInASlowHome(index: Int, drawn: TimeInterval) throws {
        let (home, _, _) = try armed(index, over: drawn - 0.1, drawn: drawn)
        #expect(try home.tap(.panel, at: drawn + 0.7) == nil)
        #expect(try home.tap(.panel, at: drawn + 1.1) != nil)
    }

    @Test("Disarm that comes by way of Check again waits for the 4 s too")
    func secondTapAfterNoAnswer() throws {
        let (home, id, _) = try tapped()
        #expect(try claim(home, id, at: 0.1) == .claimed)
        try home.store.markLockSendUncertain(expectedScope: Self.scope, operationID: id)
        _ = try home.store.finishAlarmOperation(expectedScope: Self.scope, operationID: id, error: "Update interrupted · Refresh to check")
        try home.draw(at: 1.4)
        #expect(title(home) == "Check again")
        home.set(Self.panel, "armed_home")
        try home.draw(at: 1.8)
        #expect(home.key(.panel) == "disarm")
        #expect(try home.tap(.panel, at: 2.5) == nil)
        #expect(try home.tap(.panel, at: 4.1) != nil)
    }

    // MARK: Disarm looks dimmed while it takes no tap

    @Test("Disarm is dimmed until 4 s after the Arm's tap and bright from there by the same timeline; the clock alone decides about taps",
          arguments: [0, 1], ["arming", "armed"])
    func dimmed(index: Int, state: String) throws {
        let (home, _, _) = try armed(index, state == "arming" ? state : ["armed_home", "armed_away"][index], over: 0.9, drawn: 1)
        // The others are the redraws after this card's own Arm (QA-532).
        #expect(home.cards.map(\.at) == ([1, 3, 4, 11, 31, 61] + (state == "arming" ? [] : [121])).map(AlarmKeyHome.at))
        #expect(home.cards.map(\.card.disarmDimmed) == [true, true] + home.cards.dropFirst(2).map { _ in nil })
        #expect(home.cards.allSatisfy { alarmKeyCommands($0.card)["panel"] == ["disarm"] && !$0.card.commandPending }, "the same live key in both")
        #expect(home.card.alarmKeyTitle(for: "disarm") == nil, "VoiceOver reads plain Disarm")
        #expect(try home.tap(.panel, at: 3.9) == nil)
        // iOS still shows the dimmed card: `home.card` is that one.
        #expect(home.card.disarmDimmed == true)
        let sent = try #require(try home.tap(.panel, at: 4.1))
        #expect(try home.tap(.panel, at: 4.3) == nil && command(home) == sent, "once")
    }

    @Test("A siren that starts while Disarm is dimmed: bright and working with the next drawing", arguments: [0, 1])
    func sirenWhileDimmed(index: Int) throws {
        let (home, _, _) = try armed(index, over: 0.9, drawn: 1)
        #expect(home.card.disarmDimmed == true)
        home.set(Self.panel, "triggered")
        try home.draw(at: 1.3)
        #expect(home.cards.allSatisfy { $0.card.disarmDimmed == nil && alarmKeyCommands($0.card)["panel"] == ["disarm"] })
        #expect(try home.tap(.panel, at: 1.4) != nil)
    }

    @Test("Never dimmed: Disarm in a slow home, after an Arm made elsewhere, and any card without Disarm")
    func notDimmed() throws {
        #expect(try armed(0, over: 5.9, drawn: 6).home.card.disarmDimmed == nil)
        let elsewhere = AlarmKeyHome()
        try elsewhere.draw(at: -600)
        elsewhere.set(Self.panel, "armed_away")
        try elsewhere.draw(at: 1)
        #expect(elsewhere.key(.panel) == "disarm" && elsewhere.card.disarmDimmed == nil && elsewhere.cards.count == 1)
        let (running, _, _) = try tapped()
        try running.draw(at: 1)
        #expect(running.card.commandPending && running.card.disarmDimmed == nil)
    }

    // MARK: Safety alerts' retry after a pause

    /// "disarmed" since `since`, by Home Assistant's own clock.
    private static func off(since: String) -> HaStateReading {
        HaStateReading(entityID: panel, json: #"{"entity_id":"\#(panel)","state":"disarmed","last_changed":"\#(since)","attributes":{"supported_features":63}}"#, checkedAt: Date())
    }

    @Test("iOS paused Hearth, the alarm armed and the person disarmed it at the wall: Safety alerts' retry never arms it again")
    func disarmedDuringAPause() async throws {
        let before = Self.off(since: "2027-01-01T00:00:00+00:00"), after = Self.off(since: "2027-01-01T00:00:41+00:00")
        // The looks saw it.
        var seen = ArmPanelReadings()
        seen.saw(alarmObservation(before, entityID: Self.panel))
        #expect(!seen.moved)
        seen.saw(alarmObservation(before, entityID: Self.panel))
        #expect(!seen.moved, "off all the time")
        let since = try #require(seen.disarmedSince)
        seen.saw(alarmObservation(after, entityID: Self.panel))
        #expect(seen.moved)
        // Only the retry's own reading did. A panel that was off all the time is still sent one more Arm.
        for (reading, sends) in [(after, 0), (before, 1)] {
            let sent = Log()
            _ = await runArmSafetyRetry(entityID: Self.panel, action: "armHome", moved: false, disarmedSince: since, readings: 1, maySend: { true },
                                        read: { reading }, send: { _ in sent.add("arm") }, wait: {})
            #expect(sent.lines.count == sends)
        }
    }

    // MARK: The app's part, read in its source

    @Test("Only an Arm is handed over, only after its request has gone out, and iOS's end of time cancels it only then")
    func wiring() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        func source(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
        let runtime = try source("Shared/AlarmActionRuntime.swift")
        #expect(runtime.contains("guard AlarmAction(rawValue: action)?.isArm == true else {\n            return try await run("))
        #expect(runtime.contains("jammedRetry: jammedRetry, injectedRecord: injectedRecord, armSent: nil)"))
        let handed = try #require(runtime.range(of: "} handedOff: { arm in")), awake = try #require(runtime.range(of: "CpProcessAwake(reason: \"Arm command\")"))
        #expect(handed.upperBound < awake.lowerBound && runtime.contains("            Task { _ = await arm.result; awake.end() }\n            guard await awake.granted() else {"))
        #expect(runtime.contains("                return false\n            }\n            awake.onExpiry {\n"), "without extra time nothing is cancelled")
        #expect(runtime.contains("                arm.cancel()\n            }\n            return true\n"), "a later warning cancels the wait")
        #expect(runtime.contains("if armSent != nil, armEndedByCard(HaConfigStore.context(), scope: scope, operationID: operation.id) {"))
        #expect(runtime.contains("endsWhileArming: armSent != nil,") && runtime.contains("disarmedSince: first.disarmedSince,"))
        #expect(runtime.contains("}, bodySent: bodySent)") && runtime.contains("armSent.map { tell -> (@Sendable () -> Void) in { @Sendable in gone.set(); tell() } }"))
        #expect(runtime.contains("if Task.isCancelled, gone.value {\n                do { try store.markLockSendUncertain("))
        #expect(runtime.components(separatedBy: "ArmHandoff.run").count == 2)
        #expect(runtime.contains("if armSent == nil || changed { await notify() }"), "no redraw for every look")
        let beacon = try source("Shared/AlarmBeaconView.swift")
        #expect(beacon.contains("entityID: snap.entityID)) {\n                        actionLabel(action).opacity(snap.disarmDimmed == true ? PanelMetrics.keyPendingOpacity : 1)"),
                "a dimmed Disarm is still the key")
        let card = try source("Shared/AlarmLiveSnapshot.swift")
        #expect(card.contains("store.settleArm(") && card.contains("AlarmAction(rawValue: arm.action)?.isArm == true, arm.dispatchedAt != nil,"))
        #expect(try !source("Shared/LockStepRuntime.swift").contains("waitForLook"))
        #expect(try !source("HearthKit/Sources/HearthKit/Goodnight/GoodnightRuntime.swift").contains("waitForLook"))
    }
}
