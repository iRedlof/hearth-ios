import Foundation
import Testing
@testable import HearthKit

/// Somebody who tapped Arm and looked away hears about it when the alarm didn't arm, also when iOS stops
/// Hearth on the way, and hears nothing when it did (QA-713).
@Suite("An Arm that failed is told")
struct ArmNoticeTests {
    // MARK: What a run ends with

    @Test("The timed notice is with iOS before anything is sent, 150 s after the tap")
    func scheduledFirst() async throws {
        let home = ArmNoticeHome()
        let arm = try home.tap("armAway")
        await home.keeper.began(arm, store: home.store)
        #expect(home.phone.waitsOnly(for: arm))
        #expect(home.phone.waiting.values.first == "Couldn't confirm the alarm armed")
        #expect(try home.notice(arm).sentAt == nil)
        #expect(try home.notice(arm).dueAt == home.at(150))
        #expect(home.phone.shown.isEmpty)
    }

    @Test("Armed as asked, or arming, as the last thing seen: silent", arguments: ["armed_away", "armed_custom_bypass", "arming", "triggered"])
    func silent(state: String) async throws {
        let home = ArmNoticeHome()
        let arm = try await home.send("armAway")
        try home.look(arm, state, at: 10, changed: 3)
        try await home.end(arm, .open, error: "Couldn't confirm")
        #expect(home.phone.silent)
        #expect(try home.store.snapshot().armNotices.isEmpty)
    }

    @Test("Away asked for and another mode seen, or \"pending\": the timed notice stays until it is armed as asked",
          arguments: ["armed_home", "armed_night", "armed_vacation", "pending"])
    func otherMode(state: String) async throws {
        let home = ArmNoticeHome()
        let arm = try await home.send("armAway")
        try home.look(arm, state, at: 10, changed: 3)
        try await home.end(arm, .open, error: "Couldn't confirm")
        try await home.read(state, at: 60, changed: 3)
        #expect(home.phone.onlyWaits)
        try await home.read("armed_away", at: 92, changed: 70)
        #expect(home.phone.silent)
    }

    @Test("Never sent because it was armed in another mode already: the notice says that it is armed, and how",
          arguments: [("armed_home", "The alarm is already on: Armed home."), ("armed_night", "The alarm is already on: Armed night."),
                      ("unavailable", "Tap to check"), ("disarmed", "Tap to check"), ("pending", "Tap to check")])
    func otherModeBefore(state: String, body: String) async throws {
        let home = ArmNoticeHome()
        let arm = try home.tap("armAway")
        await home.keeper.began(arm, store: home.store)
        try home.look(arm, state, at: 1, changed: -5)
        try await home.end(arm, .open, error: "Action no longer available")
        #expect(home.phone.titles == ["Arm wasn't sent"])
        #expect(home.phone.waiting.isEmpty)
        #expect(home.phone.bodies == [body])
    }

    @Test("Refused by the home: told at once, and only once", arguments: [("armHome", "Home alarm won't arm (Home)"), ("armAway", "Home alarm won't arm (Away)")])
    func refused(action: String, words: String) async throws {
        let home = ArmNoticeHome()
        let arm = try await home.send(action)
        try await home.end(arm, .refused, error: "Refused")
        #expect(home.phone.titles == [words])
        #expect(home.phone.waiting.isEmpty)
        try await home.read("disarmed", at: 60)
        #expect(home.phone.shown.count == 1)
    }

    @Test("Never sent: told as that, whether its deadline or a failed first look stopped it", arguments: [ArmNoticeEnd.notSent, .open])
    func notSent(end: ArmNoticeEnd) async throws {
        let home = ArmNoticeHome()
        let arm = try home.tap("armAway")
        await home.keeper.began(arm, store: home.store)
        try await home.end(arm, end, error: "Not sent")
        #expect(home.phone.titles == ["Arm wasn't sent"])
        #expect(home.phone.waiting.isEmpty)
    }

    @Test("Not sent, and no look after the tap saw it armed: the plain words",
          arguments: ["only an older reading", "the look failed", "stopped after the claim"])
    func notSentPlain(when: String) async throws {
        let home = ArmNoticeHome()
        let arm: String
        if when == "stopped after the claim" {
            arm = try await home.send("armAway")
            #expect(try home.notice(arm).sentAt != nil)
        } else {
            arm = try home.tap("armAway")
            await home.keeper.began(arm, store: home.store)
            try home.editReading("armed_home", at: -30)
        }
        if when == "the look failed" {
            let scope = try home.store.snapshot().scope
            _ = try home.store.failAlarmOperationRead(expectedScope: scope, operationID: arm, message: "No answer", checkedAt: home.at(1))
        }
        try await home.end(arm, when == "stopped after the claim" ? .notSent : .open, error: "Not sent")
        #expect(home.phone.titles == ["Arm wasn't sent"])
        #expect(home.phone.bodies == ["Tap to check"])
        #expect(home.phone.waiting.isEmpty)
    }

    @Test("The words keep the mode seen when it was decided; a notice stored without one still reads")
    func seenKept() throws {
        let home = ArmNoticeHome()
        let arm = try home.tap("armAway")
        let plain = try JSONEncoder().encode(try home.notice(arm))
        let fields = try #require(try JSONSerialization.jsonObject(with: plain) as? [String: Any])
        #expect(fields["seen"] == nil)
        let read = try JSONDecoder().decode(ArmNotice.self, from: plain)
        #expect(read.operationID == arm)
        #expect(read.seen == nil)

        try home.look(arm, "armed_home", at: 1, changed: -5)
        try home.finish(arm, error: "Action no longer available")
        let ended = try home.store.endArmNotice(operationID: arm, .open, now: home.at(2))
        let decided = try #require(ended)
        try home.editReading("armed_night", at: 3)
        let kept = try home.notice(arm)
        #expect(kept == decided)
        #expect(ArmNoticeText.told(kept)?.body == "The alarm is already on: Armed home.")
    }

    @Test("Never sent because it was arming already: silent")
    func alreadyArming() async throws {
        let home = ArmNoticeHome()
        let arm = try home.tap("armAway")
        await home.keeper.began(arm, store: home.store)
        try home.look(arm, "arming", at: 1, changed: -5)
        try await home.end(arm, .open, error: "Action no longer available")
        #expect(home.phone.silent)
    }

    @Test("Ten looks that say disarmed aren't certain: the timed notice stays")
    func looksDisarmed() async throws {
        let home = ArmNoticeHome()
        let arm = try await home.send("armAway")
        for seconds in stride(from: 3.0, through: 21, by: 2) { try home.look(arm, "disarmed", at: seconds) }
        try await home.end(arm, .open, error: "Couldn't confirm")
        #expect(home.phone.onlyWaits)
    }

    @Test("Arming, arming, disarmed: Hearth saw it break off, so the timed notice stays")
    func brokenOff() async throws {
        let home = ArmNoticeHome()
        let arm = try await home.send("armAway")
        try home.look(arm, "arming", at: 3, changed: 2)
        await home.keeper.settle(home.store)                    // another card reads the store meanwhile
        try home.look(arm, "arming", at: 5, changed: 2)
        try home.look(arm, "disarmed", at: 7, changed: 6)
        try await home.end(arm, .open, error: "Couldn't confirm")
        #expect(home.phone.onlyWaits)
        try await home.read("disarmed", at: 60, changed: 6)     // nor does a later card call it "won't arm"
        #expect(home.phone.onlyWaits)
    }

    @Test("An old \"armed\" in the store never silences it")
    func oldReading() async throws {
        let home = ArmNoticeHome()
        let arm = try await home.send("armAway")
        try home.editReading("armed_away", at: -30)
        try await home.end(arm, .open, error: "No answer")
        await home.keeper.settle(home.store)
        #expect(home.phone.waiting.count == 1)
    }

    // MARK: Later readings

    @Test("Disarmed and unchanged since before the send, read 30 s after it: won't arm. Sooner, changed, or no earlier time: not certain")
    func laterDisarmed() async throws {
        func after(_ seconds: TimeInterval, changed: TimeInterval?, before: TimeInterval? = -900) async throws -> [String] {
            let home = ArmNoticeHome()
            let arm = try await home.send("armAway", changedBefore: before)
            try await home.end(arm, .open, error: "No answer")
            try await home.read("disarmed", at: seconds, changed: changed)
            let notices = home.phone.waiting.count + home.phone.shown.count
            #expect(notices == 1)
            return home.phone.titles
        }
        #expect(try await after(32, changed: -900) == ["Home alarm won't arm (Away)"])
        #expect(try await after(31, changed: -900).isEmpty)         // sent at 2 s
        #expect(try await after(60, changed: 20).isEmpty)
        #expect(try await after(60, changed: 1).isEmpty)            // before the phone's send time by the home's slow clock
        #expect(try await after(60, changed: nil, before: nil).isEmpty)
    }

    @Test("Stopped by iOS before the send, after it or while arming: the timed notice stays until a card reads that it armed",
          arguments: ["before", "after", "arming"])
    func stopped(when: String) async throws {
        let home = ArmNoticeHome()
        let arm: String
        if when == "before" {
            arm = try home.tap("armAway")
            await home.keeper.began(arm, store: home.store)
        } else { arm = try await home.send("armAway") }
        if when == "arming" { try home.look(arm, "arming", at: 4, changed: 3) }
        await home.keeper.settle(home.store)
        #expect(home.phone.waiting.count == 1)
        _ = try home.store.expireAlarmOperation(now: home.at(91))
        try await home.read("armed_away", at: 91, changed: 40)
        #expect(home.phone.silent)
    }

    @Test("Once it was due nothing more is told, and one already shown goes when the alarm is armed")
    func afterDue() async throws {
        let home = ArmNoticeHome(tapped: -200)
        let arm = try await home.send("armAway")
        try await home.end(arm, .open, error: "No answer")
        home.phone.fire()
        try await home.read("disarmed", at: 170)
        #expect(home.phone.titles == ["Couldn't confirm the alarm armed"])
        try await home.read("armed_away", at: 180, changed: 175)
        #expect(home.phone.shown.isEmpty)
    }

    @Test("The card reads again at 41 s and just after 90 s, and not once it is decided or due")
    func readings() async throws {
        let home = ArmNoticeHome()
        let arm = try await home.send("armAway")
        func next(_ seconds: TimeInterval) throws -> Date? { alarmProgressTimeline(try home.store.snapshot(), now: home.at(seconds)).reloadAt }
        #expect(try next(7) == home.at(41))                         // the first one, at 6 s, is the running command's own
        #expect(try next(41) == home.at(91))                        // also while the stopped command still counts as running
        #expect(try next(92) == nil)
        try await home.end(arm, .confirmed)
        #expect(try next(1) == nil)
        let late = ArmNoticeHome()
        _ = try await late.send("armAway", at: 14)
        let timeline = alarmProgressTimeline(try late.store.snapshot(), now: late.at(42))
        #expect(timeline.reloadAt == late.at(45))
    }

    @Test("A long exit delay moves it, a short one doesn't", arguments: [(180.0, 225.0), (60.0, 150.0)])
    func exitDelay(delay: Double, due: Double) async throws {
        let home = ArmNoticeHome(exitDelay: delay)
        let arm = try home.tap("armAway")
        #expect(try home.notice(arm).dueAt == home.at(due))
    }

    // MARK: Several commands

    @Test("Arm 1 ends late, while Arm 2 runs: Arm 2's notice stays")
    func twoArms() async throws {
        let home = ArmNoticeHome()
        let first = try await home.send("armHome")
        try home.finish(first, error: "No answer")
        let second = try home.tap("armAway", at: 10)
        await home.keeper.began(second, store: home.store)
        #expect(home.phone.waitsOnly(for: second))
        await home.keeper.ended(first, .confirmed, store: home.store)
        await home.keeper.ended(first, .refused, store: home.store)
        #expect(home.phone.waitsOnly(for: second))
    }

    @Test("Stopped right after the success was written, or a Lock tap took the command's place: \"armed\" still silences it",
          arguments: [true, false])
    func commandGone(success: Bool) async throws {
        let home = ArmNoticeHome()
        let arm = try await home.send("armAway")
        try home.finish(arm, error: success ? nil : "No answer")
        if !success {
            let lock = try home.tap("lock", at: 20, on: ArmHoldHome.lock)
            try home.finish(lock, error: nil)
        }
        try await home.read("armed_away", at: 45, changed: 30)
        #expect(home.phone.silent)
    }

    @Test("An accepted Disarm silences it and owes none itself")
    func disarm() async throws {
        let home = ArmNoticeHome()
        let arm = try await home.send("armAway")
        try home.finish(arm, error: "No answer")
        let disarm = try home.tap("disarm", at: 20)
        await home.keeper.began(disarm, store: home.store)
        try await home.end(disarm, .refused, error: "Refused")
        #expect(home.phone.silent)
    }

    @Test("A tap refused by the hold, or while a command runs, sets nothing and cancels nothing")
    func refusedTaps() async throws {
        let home = ArmNoticeHome()
        let arm = try await home.send("armAway")
        #expect(try home.accepted("armHome", at: 5) == nil)         // the first still runs
        try home.finish(arm, error: "No answer")
        try home.hold(at: 6)
        #expect(try home.accepted("armHome", at: 7) == nil)
        await home.keeper.settle(home.store)
        #expect(home.phone.waitsOnly(for: arm))
        #expect(try home.store.snapshot().armNotices.map(\.operationID) == [arm])
    }

    @Test("Another alarm, another home, or Safety alerts off: silent; another lock changes nothing",
          arguments: ["alarm", "home", "off", "lock"])
    func changed(what: String) async throws {
        let home = ArmNoticeHome()
        let arm = try await home.send("armAway")
        try home.finish(arm, error: "No answer")
        var config = try #require(try home.store.snapshot().config)
        switch what {
        case "alarm": config.entityId = "alarm_control_panel.other"
        case "home": config.baseUrl = "https://other.example"
        case "lock": config.lockId = "lock.other"
        default: home.keeper.switchedOff(home.store)
        }
        if what != "off" { try home.store.saveConfig(config) }
        home.keeper.clean(home.store)
        #expect(what == "lock" ? home.phone.onlyWaits : home.phone.silent)
    }

    @Test("Safety alerts off: no notice at all")
    func off() async throws {
        let home = ArmNoticeHome()
        let arm = try home.tap("armAway", owes: false)
        await home.keeper.began(arm, store: home.store)
        try await home.end(arm, .refused, error: "Refused")
        #expect(home.phone.silent)
    }

    // MARK: iOS slow, or stopping Hearth at the worst moment

    @Test("iOS takes long: the Arm waits only its limit, and a notice nobody owes any more goes when iOS has it")
    func slowPhone() async throws {
        let home = ArmNoticeHome(limit: 0.05)
        let answer = home.phone.holdAnswers()
        let arm = try home.tap("armAway")
        await home.keeper.began(arm, store: home.store)             // returns although iOS hasn't answered
        #expect(home.phone.waiting.isEmpty)
        try await home.end(arm, .confirmed)
        answer.finish()
        for _ in 0..<200 where home.phone.removedLate == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(home.phone.waiting.isEmpty)
        #expect(home.phone.removedLate == 1)
    }

    @Test("Decided \"won't arm\", then stopped before iOS heard of it: the timed notice stays")
    func stoppedBeforeTelling() async throws {
        let home = ArmNoticeHome()
        let arm = try await home.send("armAway")
        try home.finish(arm, error: "Refused")
        #expect(try home.store.endArmNotice(operationID: arm, .refused, now: home.at(5))?.decision == .wontArm)
        await home.keeper.settle(home.store)
        #expect(home.phone.onlyWaits)
        #expect(try home.store.snapshot().armNotices.isEmpty)
    }

    @Test("Decided silent, then stopped before iOS heard of it: the next reading takes it back")
    func stoppedBeforeCancel() async throws {
        let home = ArmNoticeHome()
        let arm = try await home.send("armAway")
        try home.finish(arm, error: nil)
        _ = try home.store.endArmNotice(operationID: arm, .confirmed)
        #expect(home.phone.waiting.count == 1)
        await home.keeper.settle(home.store)
        #expect(home.phone.waiting.isEmpty)
    }

    @Test("iOS doesn't take \"won't arm\": the timed notice stays")
    func phoneRefuses() async throws {
        let home = ArmNoticeHome()
        let arm = try await home.send("armAway")
        home.phone.refuses = true
        try await home.end(arm, .refused, error: "Refused")
        #expect(home.phone.onlyWaits)
    }

    // MARK: The rest

    @Test("Only a clear no counts as refused", arguments: [(400, true), (403, true), (404, true), (401, false), (408, false), (500, false), (0, false)])
    func refusals(code: Int, refused: Bool) {
        #expect(armRefused(HaError("made up", code: code)) == refused)
        #expect(armRefused(URLError(.timedOut)) == false)
    }

    @Test("They show with Hearth open, and a tap opens Hearth, not ChargePoint")
    func tapping() {
        let id = ArmNoticeText.idPrefix + "op"
        #expect(houseSafetyAlertPresentsInForeground(id))
        #expect(CpBrainPushAlerts.opensChargePoint(threadId: "", identifier: id, pushed: false) == false)
    }

    @Test("A file from before this, or with a notice this version can't read, keeps the home")
    func files() throws {
        for value in [nil, "unreadable"] as [String?] {
            let home = ArmHoldHome()
            try home.draw(at: 0)
            try home.editFile { $0["armNotices"] = value }
            let snapshot = try home.store.snapshot()
            #expect(snapshot.armNotices.isEmpty)
            #expect(snapshot.config != nil)
            #expect(snapshot.readings.isEmpty == false)
        }
    }
}

/// What iOS holds.
final class ArmNoticePhone: @unchecked Sendable {
    private let lock = NSLock()
    private var _waiting: [String: String] = [:], _shown: [(id: String, title: String)] = [], _refuses = false, _removedLate = 0
    private var answers: AsyncStream<Void>?, _bodies: [String] = []
    var waiting: [String: String] { lock.withLock { _waiting } }
    var shown: [(id: String, title: String)] { lock.withLock { _shown } }
    var titles: [String] { shown.map(\.title) }
    var silent: Bool { waiting.isEmpty && shown.isEmpty }
    var onlyWaits: Bool { waiting.count == 1 && shown.isEmpty }
    func waitsOnly(for arm: String) -> Bool { onlyWaits && [ArmNoticeText.idPrefix, ArmNoticeText.goodnightPrefix].contains { waiting[$0 + arm] != nil } }
    /// Of those shown at once.
    var bodies: [String] { lock.withLock { _bodies } }
    var removedLate: Int { lock.withLock { _removedLate } }
    var refuses: Bool { get { lock.withLock { _refuses } } set { lock.withLock { _refuses = newValue } } }

    func holdAnswers() -> AsyncStream<Void>.Continuation {
        let (stream, answer) = AsyncStream.makeStream(of: Void.self)
        lock.withLock { answers = stream }
        return answer
    }
    func add(_ id: String, _ title: String, _ body: String, _ after: TimeInterval?) async throws {
        if let answers = lock.withLock({ answers }) { for await _ in answers {} }
        try lock.withLock {
            if _refuses { throw HaError("not allowed") }
            // Showing one leaves the waiting one with its id (QA-478).
            if after == nil { _shown.append((id, title)); _bodies.append(body) } else { _waiting[id] = title }
        }
    }
    func remove(_ id: String, shown: Bool) {
        lock.withLock {
            if _waiting.removeValue(forKey: id) != nil, answers != nil { _removedLate += 1 }
            if shown { _shown.removeAll { $0.id == id } }
        }
    }
    /// The time of the waiting ones has come.
    func fire() { lock.withLock { _shown += _waiting.map { (id: $0.key, title: $0.value) }; _waiting = [:] } }
}

/// The made-up home, with an alarm tapped now: the keeper asks the real clock whether a notice is already due.
private final class ArmNoticeHome {
    let phone: ArmNoticePhone
    let keeper: ArmNoticeKeeper
    private let home = ArmHoldHome()
    private let start: Date
    private let attributes: String
    var store: HaStateStore { home.store }

    init(tapped: TimeInterval = 0, exitDelay: Double? = nil, limit: TimeInterval = 5) {
        let phone = ArmNoticePhone()
        self.phone = phone
        start = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down) + tapped)
        attributes = #"{"supported_features":3"# + (exitDelay.map { ",\"exit_delay\":\($0)" } ?? "") + "}"
        keeper = ArmNoticeKeeper(enabled: { true }, add: { try await phone.add($0, $1, $2, $3) },
                                 remove: { phone.remove($0, shown: $1) }, failed: { _ in }, limit: limit)
    }
    func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    private func reading(_ state: String, at seconds: TimeInterval, changed: TimeInterval?) -> HaStateReading {
        let when = changed.map { #","last_changed":"\#(at($0).ISO8601Format())""# } ?? ""
        return HaStateReading(entityID: ArmHoldHome.panel,
            json: #"{"entity_id":"\#(ArmHoldHome.panel)","state":"\#(state)","attributes":\#(attributes)\#(when)}"#, checkedAt: at(seconds))
    }

    /// What the store owes for this Arm.
    func notice(_ id: String) throws -> ArmNotice {
        let owed = try store.snapshot().armNotices
        return try #require(owed.first { $0.operationID == id })
    }

    func tap(_ action: String, at seconds: TimeInterval = 0, on id: String = ArmHoldHome.panel, owes: Bool = true) throws -> String {
        try #require(try accepted(action, at: seconds, on: id, owes: owes))
    }
    /// The command's id; nil: the store refused the tap.
    func accepted(_ action: String, at seconds: TimeInterval, on id: String = ArmHoldHome.panel, owes: Bool = true) throws -> String? {
        var before = try store.snapshot()
        if before.readings[ArmHoldHome.panel] == nil {
            before = try #require(try store.merge([ArmHoldHome.panel: reading("disarmed", at: -60, changed: -900)], expectedScope: before.scope))
        }
        return try store.beginAlarmOperation(expectedScope: before.scope, expectedRevision: before.alarmRevision, entityID: id,
            action: action, owesNotice: owes, now: at(seconds))?.alarmOperation?.id
    }
    /// Tapped, looked at once and sent at `seconds`.
    func send(_ action: String, at seconds: TimeInterval = 2, changedBefore: TimeInterval? = -900) async throws -> String {
        let id = try tap(action)
        await keeper.began(id, store: store)
        try look(id, "disarmed", at: seconds - 1, changed: changedBefore)
        let claim = try store.claimLockStepDispatch(expectedScope: store.snapshot().scope, operationID: id, now: at(seconds))
        #expect(claim == .claimed)
        return id
    }
    func look(_ id: String, _ state: String, at seconds: TimeInterval, changed: TimeInterval? = -900) throws {
        _ = try #require(try store.observeAlarmOperation(expectedScope: store.snapshot().scope, operationID: id,
                                                        reading: reading(state, at: seconds, changed: changed)))
    }
    func finish(_ id: String, error: String?) throws {
        _ = try #require(try store.finishAlarmOperation(expectedScope: store.snapshot().scope, operationID: id, error: error))
    }
    func end(_ id: String, _ end: ArmNoticeEnd, error: String? = nil) async throws {
        try finish(id, error: error)
        await keeper.ended(id, end, store: store)
    }
    /// A card's own later reading.
    func read(_ state: String, at seconds: TimeInterval, changed: TimeInterval? = -900) async throws {
        _ = try #require(try store.merge([ArmHoldHome.panel: reading(state, at: seconds, changed: changed)], expectedScope: store.snapshot().scope))
        await keeper.settle(store)
    }
    /// The stored reading, replaced by an older one.
    func editReading(_ state: String, at seconds: TimeInterval) throws {
        let old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(reading(state, at: seconds, changed: seconds)))
        try home.editFile { stored in
            var readings = try #require(stored["readings"] as? [String: Any])
            readings[ArmHoldHome.panel] = old
            stored["readings"] = readings
        }
    }
    /// Arm has just taken Disarm's place.
    func hold(at seconds: TimeInterval) throws {
        let disarm = KeyHold().showing(old: true, new: false, at: at(seconds - 1), now: at(seconds - 1), holds: KeyHold.armHolds)
        let arm = disarm.showing(old: false, new: true, at: at(seconds), now: at(seconds), holds: KeyHold.armHolds)
        let hold = try JSONSerialization.jsonObject(with: JSONEncoder().encode(arm))
        try home.editFile { $0["armHold"] = hold }
    }
}
