import Foundation
import Testing
@testable import HearthKit

/// QA-894. "Check again" after a Disarm that had no answer. Times are seconds since the tap on that Disarm.
@Suite("After Disarm had no answer, Check again and a good reading that says still on bring the key back, and only a tap sends")
struct UnansweredDisarmTests {
    typealias Home = AlarmStepHome
    private static let panel = ArmHoldHome.panel, scope = "fixture"
    private static let on = ["armed_home", "armed_away", "armed_night", "armed_vacation", "armed_custom_bypass", "arming", "pending", "triggered"]

    /// Sent at 2, no answer at 30. The home and the command's id.
    private func unanswered(_ state: String = "armed_away") throws -> (home: Home, id: String) {
        let home = Home(state), step = try home.begin("disarm")
        try home.claim(step, at: 2)
        #expect(try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: step.operation.id, end: .noAnswer, now: ArmHoldHome.at(30)) != nil)
        home.seconds = 30
        return (home, step.operation.id)
    }
    /// The card's reading, asked for at `asked`. Whether it took the record away.
    private func settle(_ home: Home, _ id: String, _ state: String, asked: TimeInterval) throws -> Bool {
        home.seconds = asked
        return try home.store.settleAlarmStep(expectedScope: Self.scope, operationID: id, reading: ArmHoldHome.reading(Self.panel, state, at: asked),
                                              requestedAt: ArmHoldHome.at(asked), now: ArmHoldHome.at(asked)) != nil
    }
    /// A tap on this key of the card. The new command.
    private func tap(_ home: Home, _ action: String = "disarm", on card: AlarmSnapshot, at seconds: TimeInterval) throws -> AlarmOperation? {
        try home.store.beginAlarmOperation(expectedScope: card.requestScope, expectedRevision: card.alarmRevision, entityID: Self.panel,
                                           action: action, now: ArmHoldHome.at(seconds))?.alarmOperation
    }
    /// Disarm is back since 101, and tapped again at 110, sent at 111. The second command's id.
    private func second(_ home: Home, _ id: String) throws -> String {
        try home.store.recheckDisarm(now: ArmHoldHome.at(100))
        #expect(try settle(home, id, "armed_away", asked: 101))
        let next = try #require(try tap(home, on: try home.card(), at: 110)).id
        #expect(next != id)
        #expect(try home.store.claimLockStepDispatch(expectedScope: Self.scope, operationID: next, now: ArmHoldHome.at(111)) == .claimed)
        return next
    }
    private func checksAgain(_ home: Home) throws -> Bool { try home.card().alarmKeyTitle(for: "disarm") == AlarmKeyText.checkAgain }

    // MARK: Disarm comes back

    @Test("Check again, a good reading asked for after it says still on: Disarm is a key again, nothing is sent; then one tap is one Disarm", arguments: on)
    func comesBack(state: String) throws {
        let (home, id) = try unanswered()
        try home.store.recheckDisarm(now: ArmHoldHome.at(100))
        #expect(try checksAgain(home) && home.record()?.id == id)       // the check alone changes no key
        #expect(try settle(home, id, state, asked: 101))
        let card = try home.card()
        #expect(card.actions == [.disarm] && card.alarmKeyTitle(for: "disarm") == nil && card.commandFeedback == nil && card.commandError == nil)
        #expect(try home.record() == nil && home.sends.isEmpty)
        let urgent = ["pending", "triggered"].contains(state)           // there it doesn't rest
        for seconds in [101, 106, 108.9] where !urgent { #expect(try tap(home, on: card, at: seconds) == nil) }
        let sent = try #require(try tap(home, on: card, at: urgent ? 101.1 : 109))
        #expect(sent.action == "disarm" && sent.id != id && sent.pending && sent.dispatchedAt == nil)
        #expect(try tap(home, on: card, at: 110) == nil)
    }

    @Test("Tapped again while it still checks: nothing is sent, and the one good reading brings the key back once", arguments: [30.0, 91.5])
    func checkedTwice(first: TimeInterval) throws {
        let home = Home("armed_away"), step = try home.begin("disarm"), id = step.operation.id
        try home.claim(step, at: 2)
        if first == 30 { _ = try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: id, end: .noAnswer, now: ArmHoldHome.at(30)) }
        for seconds in [first + 0.1, first + 3, first + 8] { try home.store.recheckDisarm(now: ArmHoldHome.at(seconds)) }
        home.seconds = first + 9
        #expect(try checksAgain(home) && home.record()?.id == id && home.sends.isEmpty)
        #expect(try settle(home, id, "armed_away", asked: first + 9))
        #expect(try home.record() == nil && home.card().actions == [.disarm] && home.sends.isEmpty)
        try home.store.recheckDisarm(now: ArmHoldHome.at(first + 9.5))         // a tap on the old picture, after it
        #expect(try home.record() == nil && home.sends.isEmpty)
    }

    @Test("Without the check no reading ends its record, however often the card reads, and only one that says it goes off brings the key back", arguments: on)
    func nobodyChecked(state: String) throws {
        let (home, id) = try unanswered()
        for asked in [31.0, 100, 1000] { #expect(try settle(home, id, state, asked: asked) == false) }
        #expect(try home.record()?.id == id)
        #expect(try checksAgain(home) == (state != "triggered"))        // while it goes off Disarm is back without it (`DisarmAgainTests`)
    }

    @Test("The card's refresh key counts like Check again: the same action, and only a person's tap runs it")
    func refreshKey() throws {
        let (home, id) = try unanswered()
        #expect(try settle(home, id, "armed_away", asked: 100) == false)        // a reading that comes by itself
        try home.store.recheckDisarm(now: ArmHoldHome.at(200))                  // what the refresh key's action does before it reads
        #expect(try settle(home, id, "armed_away", asked: 201))
        #expect(try home.card().actions == [.disarm] && home.sends.isEmpty)

        let card = try CpWidgetRefreshArrowTests.source("Shared/AlarmBeaconView.swift")
        #expect(card.contains(#"private static let kind = "com.rohit.hearth.alarm""#) && card.contains("BeaconPanelBody(title: alarmTitle, kind: Self.kind"))
        #expect(card.components(separatedBy: "Button(intent: WidgetRefreshIntent(Self.kind))").count == 3)      // Check again, alone or on a key
        #expect(try CpWidgetRefreshArrowTests.source("Shared/BeaconFreshness.swift").contains("Button(intent: WidgetRefreshIntent(kind, "))
        // Nothing else in the app or the widgets notes a check.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var callers: [String] = []
        for folder in ["Shared", "Hearth", "HearthWidgets"] {
            let files = try #require(FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" {
                if try String(contentsOf: file, encoding: .utf8).contains("recheckDisarm(") { callers.append(file.lastPathComponent) }
            }
        }
        #expect(callers == ["WidgetRefreshIntent.swift"])
    }

    @Test("A reading from before the first check, a failed one, or one that says nothing certain never brings it back; the next good one does")
    func whichReading() throws {
        let (home, id) = try unanswered()
        try home.store.recheckDisarm(now: ArmHoldHome.at(100))
        #expect(try settle(home, id, "armed_away", asked: 99.9) == false)
        for (state, asked) in [("unavailable", 101.0), ("unknown", 102), ("disarming", 103), ("", 104), ("something_new", 105)] {
            #expect(try settle(home, id, state, asked: asked) == false, "\(state)")
        }
        _ = try home.store.merge([:], expectedScope: Self.scope, failures: [Self.panel: "Can't reach home"], checkedAt: ArmHoldHome.at(106))
        #expect(try home.record()?.id == id)
        try home.store.recheckDisarm(now: ArmHoldHome.at(200))
        #expect(try settle(home, id, "armed_away", asked: 99.9) == false)       // still from before the first one
        #expect(try checksAgain(home))
        #expect(try settle(home, id, "armed_away", asked: 199))
    }

    @Test("Tapped every few seconds in a slow home: an answer asked for after the first tap counts, one from before it doesn't; nothing is sent",
          arguments: on)
    func impatient(state: String) throws {
        let (home, id) = try unanswered()
        for seconds in [100.0, 105, 110] { try home.store.recheckDisarm(now: ArmHoldHome.at(seconds)) }
        #expect(try settle(home, id, state, asked: 99.9) == false)
        #expect(try checksAgain(home) == (state != "triggered") && home.record()?.id == id)
        #expect(try settle(home, id, state, asked: 100.2))
        #expect(try home.record() == nil && home.card().actions == [.disarm] && home.sends.isEmpty)
    }

    @Test("The clock was set back since the first check: the next one counts")
    func clockSetBack() throws {
        let (home, id) = try unanswered()
        try home.store.recheckDisarm(now: ArmHoldHome.at(4000))
        try home.store.recheckDisarm(now: ArmHoldHome.at(400))
        #expect(try settle(home, id, "armed_away", asked: 401))
    }

    @Test("The check's own reading fails: the check stays valid, and a later good reading brings the key back without a second tap; nothing is sent",
          arguments: ["armed_away", "pending", "triggered"])
    func failedCheck(state: String) throws {
        let (home, id) = try unanswered()
        try home.store.recheckDisarm(now: ArmHoldHome.at(100))
        _ = try home.store.merge([:], expectedScope: Self.scope, failures: [Self.panel: "Can't reach home"], checkedAt: ArmHoldHome.at(101))
        home.seconds = 101
        #expect(try settle(home, id, "unavailable", asked: 102) == false)       // and an unclear one
        #expect(try checksAgain(home) && home.record()?.id == id)
        #expect(try settle(home, id, state, asked: 300))
        let card = try home.card()
        #expect(card.actions == [.disarm] && card.alarmKeyTitle(for: "disarm") == nil && card.commandFeedback == nil)
        #expect(try home.record() == nil && home.sends.isEmpty)
        if state == "armed_away" { #expect(try tap(home, on: card, at: 307.9) == nil) }
        let next = try #require(try tap(home, on: card, at: state == "armed_away" ? 308 : 300.1))
        #expect(next.action == "disarm" && next.pending && next.id != id)
    }

    @Test("Off after the check: the card is the alarm's again, without a word and without Disarm")
    func isOff() throws {
        let (home, id) = try unanswered()
        try home.store.recheckDisarm(now: ArmHoldHome.at(100))
        #expect(try settle(home, id, "disarmed", asked: 101))
        let card = try home.card()
        #expect(card.actions == [.armHome, .armAway] && card.commandFeedback == nil)
        #expect(try home.record() == nil && home.sends.isEmpty)
    }

    @Test("iOS stopped its task: Check again on the card for the limit counts too, before anything has ended the record")
    func atTheLimit() throws {
        let home = Home("armed_away"), step = try home.begin("disarm")
        try home.claim(step, at: 2)
        home.seconds = 91
        #expect(try checksAgain(home) && home.record()?.pending == true)
        try home.store.recheckDisarm(now: ArmHoldHome.at(91.5))
        #expect(try settle(home, step.operation.id, "armed_away", asked: 92))
        #expect(try home.card().actions == [.disarm] && home.card().alarmKeyTitle(for: "disarm") == nil)
    }

    @Test("While that Disarm still runs a check changes nothing")
    func stillRuns() throws {
        let home = Home("armed_away"), step = try home.begin("disarm")
        try home.claim(step, at: 2)
        let before = try home.record()
        try home.store.recheckDisarm(now: ArmHoldHome.at(20))
        #expect(try settle(home, step.operation.id, "armed_away", asked: 21) == false)
        #expect(try home.record() == before)
    }

    @Test("A Lock or Unlock past its limit that nothing has ended: the check leaves it, and the reading then ends it as done", arguments: ["lock", "unlock"])
    func doorPastLimit(action: String) throws {
        let home = Home("armed_away"), door = ArmHoldHome.lock
        let id = try #require(try home.store.beginAlarmOperation(expectedScope: Self.scope, expectedRevision: try home.store.snapshot().alarmRevision,
            entityID: door, action: action, now: ArmHoldHome.at(0))?.alarmOperation).id
        #expect(try home.store.claimLockStepDispatch(expectedScope: Self.scope, operationID: id, now: ArmHoldHome.at(1)) == .claimed)
        let before = try home.store.snapshot()
        try home.store.recheckDisarm(now: ArmHoldHome.at(40))
        let after = try home.store.snapshot()
        #expect(after.alarmOperation == before.alarmOperation && after.alarmRevision == before.alarmRevision && after.alarmOperation?.pending == true)
        // The door had changed long before the check.
        let json = #"{"entity_id":"\#(door)","state":"\#(action)ed","last_changed":"\#(ArmHoldHome.at(5).ISO8601Format())","attributes":{}}"#
        #expect(try home.store.settleLockStep(expectedScope: Self.scope, operationID: id,
            reading: HaStateReading(entityID: door, json: json, checkedAt: ArmHoldHome.at(41)), now: ArmHoldHome.at(41)) != nil)
        #expect(try home.record() == nil)
    }

    @Test("An Arm past its limit that nothing has ended: the same", arguments: ["armHome", "armAway"])
    func armPastLimit(action: String) throws {
        let home = Home("disarmed"), step = try home.begin(action)
        try home.claim(step, at: 2)
        let before = try home.store.snapshot()
        try home.store.recheckDisarm(now: ArmHoldHome.at(100))
        let after = try home.store.snapshot()
        #expect(after.alarmOperation == before.alarmOperation && after.alarmRevision == before.alarmRevision && after.alarmOperation?.pending == true)
        #expect(try settle(home, step.operation.id, action == "armHome" ? "armed_home" : "armed_away", asked: 101))
        #expect(try home.record() == nil)
    }

    @Test("An Arm without an answer stays as it is", arguments: ["armHome", "armAway"])
    func unansweredArm(action: String) throws {
        let home = Home("disarmed"), step = try home.begin(action)
        try home.claim(step, at: 2)
        _ = try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: step.operation.id, end: .noAnswer, now: ArmHoldHome.at(30))
        let before = try home.record()
        try home.store.recheckDisarm(now: ArmHoldHome.at(100))
        #expect(try home.record() == before)
        #expect(try settle(home, step.operation.id, "disarmed", asked: 101) == false)
        #expect(try home.card().alarmKeyTitle(for: action) == AlarmKeyText.checkAgain)
    }

    @Test("The card's keys from before that Disarm, and its old task, send nothing afterwards")
    func oldKeyAndTask() throws {
        let home = Home("armed_away")
        try home.read("armed_away", at: 0)
        let old = try home.card(), step = try home.begin("disarm"), working = try home.card()
        try home.claim(step, at: 2)
        _ = try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: step.operation.id, end: .noAnswer, now: ArmHoldHome.at(30))
        try home.store.recheckDisarm(now: ArmHoldHome.at(100))
        #expect(try settle(home, step.operation.id, "armed_away", asked: 101))
        for card in [old, working] { #expect(try tap(home, on: card, at: 110) == nil) }
        #expect(try home.store.claimLockStepDispatch(expectedScope: Self.scope, operationID: step.operation.id, now: ArmHoldHome.at(110)) == .notCurrent)
    }

    // MARK: The first Disarm comes late, or did work

    @Test("The first Disarm arrives late, before another tap: the card says disarmed, and nothing more is sent")
    func lateBeforeTap() throws {
        let (home, id) = try unanswered()
        try home.store.recheckDisarm(now: ArmHoldHome.at(100))
        #expect(try settle(home, id, "armed_away", asked: 101))
        try home.read("disarmed", at: 103)
        #expect(try home.card().actions == [.armHome, .armAway] && home.record() == nil && home.sends.isEmpty)
    }

    @Test("It arrives late, while the second one runs: that one ends as done")
    func lateWhileSecondRuns() throws {
        let (home, id) = try unanswered(), next = try second(home, id)
        #expect(try settle(home, next, "armed_away", asked: 112) == false)
        #expect(try home.record()?.pending == true)
        #expect(try settle(home, next, "disarmed", asked: 116))
        #expect(try home.record() == nil && home.card().commandFeedback == nil)
    }

    @Test("The home answers the second one with an error because the alarm is off: disarmed once the reading says so, no failure")
    func refusedBecauseOff() throws {
        let (home, id) = try unanswered(), next = try second(home, id)
        _ = try #require(try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: next, end: .failed("Home Assistant replied 400"), now: ArmHoldHome.at(112)))
        #expect(try home.card().alarmKeyTitle(for: "disarm") == AlarmKeyText.tryAgain)
        #expect(try settle(home, next, "disarmed", asked: 110) == false)      // asked for before it was sent
        #expect(try settle(home, next, "disarmed", asked: 113))
        let card = try home.card()
        #expect(try home.record() == nil && card.commandFeedback == nil && card.commandError == nil && card.actions == [.armHome, .armAway])
    }

    @Test("Refused and still on: it stays a failure, and Try again is a person's tap", arguments: ["armed_away", "triggered", "unavailable"])
    func refusedAndOn(state: String) throws {
        let (home, id) = try unanswered(), next = try second(home, id)
        _ = try #require(try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: next, end: .failed("Home Assistant replied 400"), now: ArmHoldHome.at(112)))
        #expect(try settle(home, next, state, asked: 113) == false)
        #expect(try home.record()?.id == next && home.card().commandFeedback == alarmFailureWord("disarm"))
    }

    @Test("Only the Disarm right after it: once another Arm or Disarm has begun, a refused one keeps today's words", arguments: ["armAway", "disarm"])
    func onlyTheNext(between: String) throws {
        let (home, id) = try unanswered()
        try home.store.recheckDisarm(now: ArmHoldHome.at(100))
        #expect(try settle(home, id, "armed_away", asked: 101))
        let other = try #require(try home.store.beginAlarmOperation(expectedScope: Self.scope, expectedRevision: try home.store.snapshot().alarmRevision,
            entityID: Self.panel, action: between, now: ArmHoldHome.at(110))?.alarmOperation)
        #expect((other.afterUnanswered == true) == (between == "disarm"))
        _ = try #require(try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: other.id, end: .confirmed, now: ArmHoldHome.at(112)))
        try home.read("armed_away", at: 200)
        let last = try #require(try tap(home, on: try home.card(), at: 210))
        #expect(last.afterUnanswered == nil)
        #expect(try home.store.claimLockStepDispatch(expectedScope: Self.scope, operationID: last.id, now: ArmHoldHome.at(211)) == .claimed)
        _ = try #require(try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: last.id, end: .failed("x"), now: ArmHoldHome.at(212)))
        #expect(try settle(home, last.id, "disarmed", asked: 213) == false)
        #expect(try home.record()?.id == last.id)
    }
}
