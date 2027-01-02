import Foundation
import Testing
@testable import HearthKit

/// Goodnight's Arm says how it ended (QA-669), and a failed one is told also when iOS stops Hearth (QA-714).
@Suite("Goodnight's Arm is told")
struct GoodnightNoticeTests {
    private static let timed = "Couldn't confirm the alarm armed", night = "alarm_control_panel/alarm_arm_night"

    // MARK: What Goodnight says

    @Test("The closing sentence", arguments: [
        (GoodnightArm.armed, true, "Goodnight completed successfully."),
        (.noAlarm, true, "Goodnight finished. No alarm is chosen in Hearth, so nothing was armed."),
        (.noAlarm, false, "The garage didn't get the Close. Look at it. No alarm is chosen in Hearth, so nothing was armed."),
        (.arming, true, "Alarm is arming."),
        (.arming, false, "The garage didn't get the Close. Look at it. Alarm is arming."),
        (.already("armed_home"), true, "The alarm is already on: Armed home."),
        (.already("armed_home"), false, "The garage didn't get the Close. Look at it. The alarm is already on: Armed home."),
        (.refused, true, "Goodnight completed with errors: alarm."),
        (.notSent, true, "Goodnight completed with errors: alarm."),
        (.unknown, false, "Goodnight completed with errors: alarm. The garage didn't get the Close. Look at it."),
    ])
    func closing(arm: GoodnightArm, garages: Bool, words: String) {
        let garage = GoodnightGarage(id: "cover.garage", name: "Garage", isGarage: true, end: garages ? .shut : .notSent, looks: .none)
        #expect(GoodnightResult(garages: [garage], lightsOff: true, locked: true, arm: arm).closing == words)
    }

    @Test("No alarm chosen and a step that failed: both are named")
    func closingWithoutAlarm() {
        #expect(GoodnightResult(garages: [], lightsOff: false, locked: true, arm: .noAlarm).closing
            == "Goodnight completed with errors: lights. No alarm is chosen in Hearth, so nothing was armed.")
    }

    @Test("An exit delay longer than the three looks: arming, learned as done, no notice")
    func arming() async throws {
        let home = GoodnightNoticeHome(armsTo: "arming")
        let result = await home.run()
        #expect(result.arm == .arming)
        #expect(home.house.services == [Self.night])
        #expect(home.recorded == 1)
        #expect(home.phone.silent)
        #expect(try home.owed.isEmpty)
    }

    @Test("Armed: no notice")
    func armed() async throws {
        let home = GoodnightNoticeHome()
        #expect(await home.run().arm == .armed)
        #expect(home.phone.silent)
        #expect(try home.owed.isEmpty)
    }

    // MARK: When the notice is with iOS

    @Test("The timed notice is with iOS before anything is asked, 270 s after the start")
    func scheduledFirst() async throws {
        let home = GoodnightNoticeHome()
        let seen = GoodnightSeen()
        _ = await home.run { request in
            guard request == 1 else { return }
            seen.keep(home.phone.waiting.values.map { $0 }, try home.owed.first)
        }
        #expect(seen.titles == [Self.timed])
        let notice = try #require(seen.notice)
        let due = notice.dueAt.timeIntervalSince(notice.startedAt)
        #expect(abs(due - 270) < 0.001)
        #expect(notice.sentAt == nil)
    }

    @Test("Only a long exit delay moves it", arguments: [(60.0, 270.0), (180.0, 345.0)])
    func exitDelay(delay: Double, due: Double) throws {
        let home = GoodnightNoticeHome()
        try home.keep("disarmed", exitDelay: delay)
        #expect(try home.store.beginGoodnightNotice("run", entityID: ArmHoldHome.panel, action: "armNight", startedAt: home.start))
        #expect(try home.owed.first?.dueAt == home.start.addingTimeInterval(due))
    }

    @Test("iOS takes long: Goodnight goes on after the limit, and arms")
    func slowPhone() async throws {
        let home = GoodnightNoticeHome(limit: 0.05)
        let answer = home.phone.holdAnswers()
        #expect(await home.run().arm == .armed)
        #expect(home.house.services == [Self.night])
        answer.finish()
        for _ in 0..<200 where home.phone.removedLate == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(home.phone.silent)
    }

    @Test("No store for a notice, or no alarm: no notice, and the lock is locked as before", arguments: [true, false])
    func noNotice(off: Bool) async throws {
        let home = GoodnightNoticeHome()
        let result = await home.run(lock: ArmHoldHome.lock, alarm: off ? ArmHoldHome.panel : "", notices: !off)
        #expect(result.locked)
        #expect(home.house.services == ["lock/lock"] + (off ? [Self.night] : []))
        #expect(home.phone.silent)
        #expect(try home.owed.isEmpty)
    }

    // MARK: How it ends

    @Test("Armed in another mode before: nothing sent, no notice, and the end names the mode")
    func already() async throws {
        let home = GoodnightNoticeHome(panel: "armed_home")
        let result = await home.run()
        #expect(result.arm == .already("armed_home"))
        #expect(home.house.services.isEmpty)
        #expect(home.recorded == 0)
        #expect(home.phone.silent)
    }

    @Test("After the Arm \"pending\" or still disarmed: unknown, the timed notice stays until a card reads it armed, in any mode",
          arguments: ["pending", "disarmed"])
    func unknown(state: String) async throws {
        let home = GoodnightNoticeHome(armsTo: state)
        #expect(await home.run().arm == .unknown)
        #expect(home.phone.onlyWaits)
        try await home.read(state == "pending" ? "armed_night" : "armed_home", at: 60)
        #expect(home.phone.silent)
    }

    @Test("After the Arm the run reads another mode: the house is armed, so no notice and nothing on Goodnight's page", arguments: [true, false])
    func anotherMode(armed: Bool) async throws {
        let home = GoodnightNoticeHome(armsTo: armed ? "armed_home" : "disarmed"), result = await home.run()
        #expect(result.arm == .unknown)
        #expect(home.phone.silent == armed)
        #expect(try home.owed.isEmpty == armed)
        #expect((result.lastRun(startedAt: home.start) == nil) == armed)
    }

    @Test("Safety alerts off: a refused Arm is told all the same, and one that nobody confirmed keeps its timed notice", arguments: [true, false])
    func alertsOff(refused: Bool) async throws {
        let home = GoodnightNoticeHome(armsTo: "disarmed", refused: refused ? [Self.night] : [], alerts: false)
        _ = await home.run()
        #expect(home.phone.titles == (refused ? ["Home alarm won't arm (Night)"] : []))
        #expect(home.phone.waiting.count == (refused ? 0 : 1))
    }

    @Test("Safety alerts are switched off while Goodnight runs: a card's notice goes, Goodnight's stays")
    func switchedOff() async throws {
        let home = GoodnightNoticeHome()
        await home.keeper.began(try home.tap("armHome"), store: home.store)
        home.keeper.switchedOff(home.store)
        #expect(home.phone.silent)
        await home.begin()
        home.keeper.switchedOff(home.store)
        #expect(home.phone.onlyWaits)
    }

    @Test("Going off, before the Arm or after it: no notice, and the end calls the alarm a fault as before", arguments: [true, false])
    func triggered(before: Bool) async throws {
        let home = GoodnightNoticeHome(panel: before ? "triggered" : "disarmed", armsTo: "triggered")
        let result = await home.run()
        #expect(result.closing == "Goodnight completed with errors: alarm.")
        #expect(home.phone.silent)
    }

    @Test("Refused by the home: told at once, and once")
    func refused() async throws {
        let home = GoodnightNoticeHome(refused: [Self.night])
        #expect(await home.run().arm == .refused)
        #expect(home.phone.titles == ["Home alarm won't arm (Night)"])
        #expect(home.phone.waiting.isEmpty)
        try await home.read("disarmed", at: 60)
        #expect(home.phone.shown.count == 1)
    }

    @Test("Never sent, too late or the panel can't be read: told as that, once", arguments: [true, false])
    func notSent(late: Bool) async throws {
        let home = GoodnightNoticeHome(panel: late ? "disarmed" : "unavailable")
        let result = await home.run(heldUp: late ? 121 : 0)
        #expect(result.arm == .notSent)
        #expect(home.house.services.isEmpty)
        #expect(home.phone.titles == ["Arm wasn't sent"])
        #expect(home.phone.bodies == ["Tap to check"])
        #expect(home.phone.waiting.isEmpty)
    }

    /// The fifth request is the Arm: before it come the run's reading of the panel, a look before the lights and one before the
    /// Arm, and the Arm's own reading.
    @Test("The store can't be read when the Arm should leave: a Disarm couldn't be seen, so none leaves, and the timed notice stays")
    func sendNotWritten() async throws {
        let home = GoodnightNoticeHome(armsTo: "disarmed")
        let result = await home.run { request in
            if request == 5 { try home.breakStore(true) }
        }
        #expect(home.failures >= 1)
        #expect(result.arm == .unsure)
        #expect(home.house.services.isEmpty)
        #expect(home.phone.onlyWaits)
    }

    @Test("The Disarm of the siren's card finds the alarm armed again: it doesn't leave, and Goodnight neither locks nor arms after that tap. No text says disarmed")
    func sirensDisarmHeldBack() async throws {
        let home = GoodnightNoticeHome(panel: "triggered"), store = home.store, panel = ArmHoldHome.panel, sends = GoodnightCount()
        try home.keep("triggered")
        let before = try store.snapshot()
        let first = try #require(try store.beginAlarmOperation(expectedScope: before.scope, expectedRevision: before.alarmRevision, entityID: panel,
                                                               action: "disarm", now: home.start.addingTimeInterval(-40))?.alarmOperation?.id)
        #expect(try store.claimLockStepDispatch(expectedScope: before.scope, operationID: first, now: home.start.addingTimeInterval(-39)) == .claimed)
        _ = try #require(try store.finishAlarmStep(expectedScope: before.scope, operationID: first, end: .noAnswer, now: home.start.addingTimeInterval(-20)))
        let result = await home.run(lock: ArmHoldHome.lock, atLights: {
            home.house.setPanel("armed_away")
            do {
                let card = try store.snapshot()
                let started = try #require(try store.beginAlarmOperation(expectedScope: card.scope, expectedRevision: card.alarmRevision, entityID: panel, action: "disarm"))
                let operation = try #require(started.alarmOperation)
                #expect(operation.onlyGoingOff == true)
                let isDone = try await runAlarmStep(
                    store: store, started: started, operation: operation, clock: WidgetDispatchClock(), notices: home.keeper,
                    signals: AlarmStepSignals(handedOver: {}, answered: {}),
                    read: { HaStateReading(entityID: panel, json: home.reading("armed_away", at: 0).json, checkedAt: .now) },
                    send: { _, isAuthorized in if isAuthorized() { sends.add() } }, wait: {}, redraw: {})
                #expect(!isDone)
            } catch { Issue.record(error) }
        })
        #expect(sends.value == 0 && home.house.services.isEmpty, "no Disarm, no Lock, no Arm")
        #expect(result.lockStopped && result.arm == .stopped)
        let after = try store.snapshot(), card = alarmStoredSnapshot(after)
        #expect(after.alarmOperation == nil && card.stateWord == "Armed away")
        #expect(home.phone.titles == ["Goodnight stopped"] && home.phone.bodies == ["Hearth didn't lock the front door. Check it."])
        let note = try #require(result.lastRun(startedAt: home.start, home: after.config)?.note(now: home.start.addingTimeInterval(60), time: { _ in "9:41 PM" }))
        let texts = home.phone.titles + home.phone.bodies + [result.closing, note.title, note.detail, card.railDetail, card.railDetailSpoken]
        #expect(texts.allSatisfy { !$0.localizedCaseInsensitiveContains("disarmed") })
    }

    @Test("The store can be read but not written when the Arm should leave, as with a full disk: no Disarm is seen, so it leaves, and the timed notice stays")
    func sendOnFullDisk() async throws {
        let home = GoodnightNoticeHome(armsTo: "disarmed")
        let result = await home.run { request in
            if request == 5 { try home.home.lockFile(true) }
        }
        try home.home.lockFile(false)       // before anything that can end this test: its folder is deleted at the end
        #expect(home.failures >= 1)
        #expect(result.arm == .unknown)
        #expect(home.house.services == [Self.night])
        #expect(home.phone.onlyWaits)
    }

    @Test("The moment its Arm left couldn't be written down then: it is at the run's end, and the notice waits on")
    func sentWrittenAtTheEnd() async throws {
        let home = GoodnightNoticeHome()
        await home.begin()
        try home.breakStore(true)
        home.sends(at: 20)
        try home.breakStore(false)
        #expect(home.failures == 1)
        #expect(try home.owed.count == 1 && home.owed.first?.sentAt == nil)
        await home.keeper.goodnightEnded("run", .open, action: "armNight", leftAt: home.start.addingTimeInterval(20), store: home.store)
        #expect(try home.owed.first?.sentAt == home.start.addingTimeInterval(20))
        #expect(home.failures == 1 && home.phone.onlyWaits)
    }

    @Test("Nobody can say whether somebody disarmed: no Arm, and that is told at once")
    func unsure() async throws {
        let home = GoodnightNoticeHome(panelFails: 2)
        home.house.stopLog(answers: false)
        home.house.setPanel("unavailable", "disarmed")
        #expect(await home.run().arm == .unsure)
        #expect(home.house.services.isEmpty)
        #expect(home.phone.titles == ["Arm wasn't sent"])
        #expect(home.phone.waiting.isEmpty)
    }

    // MARK: Stopped by iOS, and the card meanwhile

    @Test("Stopped before the Arm or after it: the timed notice stays; \"armed\" decides it at once after the Arm, before it only later",
          arguments: [false, true])
    func stopped(sent: Bool) async throws {
        let home = GoodnightNoticeHome()
        await home.begin()
        if sent { home.keeper.goodnightSends("run", action: "armNight", at: home.start.addingTimeInterval(20), reading: nil, store: home.store) }
        try home.keep("armed_night", at: 60)
        #expect(home.phone.onlyWaits)
        #expect(try home.store.settleArmNotices(now: home.start.addingTimeInterval(60)).map(\.decision) == (sent ? [.silent] : []))
        #expect(try home.store.settleArmNotices(now: home.start.addingTimeInterval(151)).map(\.decision) == (sent ? [] : [.silent]))
    }

    @Test("A card reads it armed in the first 150 s, in any mode, before Goodnight's Arm or after it: iOS has no notice any more",
          arguments: ["armed_night", "armed_home", "armed_away"], [false, true])
    func armedEarly(state: String, sent: Bool) async throws {
        let home = GoodnightNoticeHome()
        await home.begin()
        if sent { home.sends(at: 20) }
        try await home.read(state, at: 60)
        #expect(home.phone.silent)
        #expect(try home.owed.isEmpty == sent, "before its Arm the run may still fail")
    }

    @Test("Read armed before the Arm left, in the store or never again: what the run says at its end decides", arguments: [
        ("nothing newer", ArmNoticeEnd.notSent, String?.none, [String]()), ("disarmed since", .notSent, "disarmed", ["Arm wasn't sent"]),
        ("still armed", .notSent, "armed_home", []), ("somebody disarmed", .heldBack, nil, ["Arm wasn't sent"])])
    func withdrawnEnds(name: String, end: ArmNoticeEnd, last: String?, titles: [String]) async throws {
        let home = GoodnightNoticeHome()
        await home.begin()
        try await home.read("armed_home", at: 60)
        await home.keeper.goodnightEnded("run", end, action: "armNight", leftAt: nil, seen: last.map { home.reading($0, at: 80) }, store: home.store)
        #expect(home.phone.titles == titles)
        #expect(home.phone.bodies.allSatisfy { $0 == "Tap to check" }, "never \"already on\"")
        #expect(home.phone.waiting.isEmpty)
        #expect(try home.owed.isEmpty)
    }

    @Test("Read armed, disarmed again, and then Goodnight's Arm leaves: the timed notice is back with iOS")
    func plannedAgain() async throws {
        let home = GoodnightNoticeHome()
        await home.begin()
        try await home.read("armed_home", at: 60)
        #expect(home.phone.silent)
        home.sends(at: 80)
        for _ in 0..<200 where home.phone.waiting.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(home.phone.onlyWaits)
    }

    @Test("Read armed, then a card reads it disarmed, and iOS has ended Hearth: the timed notice is back", arguments: [80.0, 200])
    func disarmedAgain(after seconds: TimeInterval) async throws {
        let home = GoodnightNoticeHome()
        await home.begin()
        try await home.read("armed_home", at: 60)
        #expect(home.phone.silent)
        try await home.read("unavailable", at: 70)
        #expect(home.phone.silent, "that says nothing about the alarm")
        try await home.read("disarmed", at: seconds)
        #expect(home.phone.onlyWaits)
        try await home.read("armed_night", at: seconds + 5)
        #expect(home.phone.silent, "and it goes again")
    }

    @Test("Read armed, then Disarm is tapped on the card: the timed notice is back before anybody reads the alarm again, and the old reading doesn't count")
    func disarmTapped() async throws {
        let home = GoodnightNoticeHome()
        await home.begin()
        try await home.read("armed_home", at: max(0.000_001, Date.now.timeIntervalSince(home.start)))
        #expect(home.phone.silent)
        await home.keeper.began(try home.tap("disarm"), store: home.store)
        for _ in 0..<200 where home.phone.waiting.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(home.phone.onlyWaits)
        await home.keeper.settle(home.store)
        #expect(home.phone.onlyWaits)
        #expect(try home.store.settleArmNotices(now: home.start.addingTimeInterval(151)).isEmpty)
    }

    @Test("Goodnight is stopped by iOS and started again: once the second one has armed, or is arming, nothing waits", arguments: ["armed_night", "armed_home", "arming"])
    func begunTwice(state: String) async throws {
        let home = GoodnightNoticeHome(armsTo: state)
        await home.begin()
        #expect(home.phone.onlyWaits)
        _ = await home.run()
        #expect(home.phone.silent)
        #expect(try home.owed.isEmpty)
    }

    @Test("A Goodnight's run has seen it armed: that counts for a later one that iOS stopped, also if a card read it disarmed before", arguments: [nil, 10.0])
    func seenByAnother(disarmedAt: TimeInterval?) async throws {
        let home = GoodnightNoticeHome()
        await home.keeper.goodnightBegan("older", entityID: ArmHoldHome.panel, action: "armNight", at: home.start, store: home.store)
        await home.begin()
        #expect(home.phone.onlyWaits)
        if let disarmedAt { try home.keep("disarmed", at: disarmedAt) }
        await home.keeper.goodnightEnded("older", .confirmed, action: "armNight", leftAt: home.start.addingTimeInterval(20),
                                         seen: home.reading("armed_night", at: 25), store: home.store)
        #expect(home.phone.silent)
    }

    @Test("A notice taken back comes again only in the first 30 minutes after Goodnight's start; after that it is settled in silence",
          arguments: [(200, true), (1_799, true), (1_800, false), (28_800, false)] as [(TimeInterval, Bool)])
    func comesBack(seconds: TimeInterval, again: Bool) async throws {
        let home = GoodnightNoticeHome(), now = home.start.addingTimeInterval(seconds)
        await home.begin()
        try await home.read("armed_home", at: 60)
        try home.keep("disarmed", at: seconds)
        #expect(try home.store.planArmNoticesAgain(now: now).count == (again ? 1 : 0))
        #expect(try home.store.settleArmNotices(now: now).map(\.decision) == (again ? [] : [.silent]))
    }

    @Test("Held back after a Disarm: armed again since then, nothing is told; an \"armed\" from before it doesn't count", arguments: [(70, ["Arm wasn't sent"]), (50, [])] as [(TimeInterval, [String])])
    func armedAgain(offSeen: TimeInterval, titles: [String]) async throws {
        let home = GoodnightNoticeHome()
        await home.begin()
        try home.keep("armed_home", at: 60)
        await home.keeper.goodnightEnded("run", .heldBack, action: "armNight", leftAt: nil, offSeen: home.start.addingTimeInterval(offSeen), store: home.store)
        #expect(home.phone.titles == titles)
        #expect(home.phone.bodies.allSatisfy { $0 == "Tap to check" })
        #expect(home.phone.waiting.isEmpty)
    }

    @Test("Disarm is tapped on the card during the run and the alarm is armed again at once: the run stops, and nothing is told", arguments: ["disarmed", "armed_away"])
    func armedAgainAfterTheCard(before: String) async throws {
        let home = GoodnightNoticeHome(panel: before)
        let result = await home.run { request in
            guard request == 2 else { return }
            try home.tap("disarm")
            try home.keep("armed_home", at: Date.now.timeIntervalSince(home.start) + 5)
        }
        #expect(result.arm == .stopped)
        #expect(home.house.services.isEmpty)
        #expect(home.phone.silent)
    }

    @Test("Armed before Goodnight, Disarm tapped on the card, armed again and read by a card: the run ends stopped, and nothing is told. A later Disarm brings it back",
          arguments: [false, true])
    func cardReadsItArmedAgain(disarmsAgain: Bool) async throws {
        let home = GoodnightNoticeHome()
        try home.keep("armed_away")
        await home.begin()
        await home.keeper.began(try home.tap("disarm"), store: home.store)
        try await home.read("armed_home", at: Date.now.timeIntervalSince(home.start))
        #expect(home.phone.silent)
        if disarmsAgain {
            await home.keeper.began(try home.tap("disarm"), store: home.store)
            for _ in 0..<200 where home.phone.waiting.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            #expect(home.phone.onlyWaits)
        }
        await home.keeper.goodnightEnded("run", .heldBack, action: "armNight", leftAt: nil, store: home.store)
        #expect(home.phone.titles == (disarmsAgain ? ["Arm wasn't sent"] : []))
        #expect(home.phone.waiting.isEmpty)
    }

    @Test("The card's Disarm stores its look before it sends: that \"armed\" isn't a new one, neither while it runs nor after its end. One read later is",
          arguments: [(nil, 5, ["Arm wasn't sent"]), (10, 5, ["Arm wasn't sent"]), (10, 20, [])] as [(TimeInterval?, TimeInterval, [String])])
    func disarmLooksFirst(ends: TimeInterval?, readAt: TimeInterval, titles: [String]) async throws {
        let home = GoodnightNoticeHome(), store = home.store
        try home.keep("armed_away")
        await home.begin()
        let before = try store.snapshot()
        let id = try #require(try store.beginAlarmOperation(expectedScope: before.scope, expectedRevision: before.alarmRevision, entityID: ArmHoldHome.panel,
                                                            action: "disarm", now: home.start.addingTimeInterval(2))?.alarmOperation?.id)
        _ = try #require(try store.observeAlarmOperation(expectedScope: before.scope, operationID: id, reading: home.reading("armed_away", at: min(readAt, 5))))
        if let ends { _ = try #require(try store.finishAlarmStep(expectedScope: before.scope, operationID: id, end: .confirmed, now: home.start.addingTimeInterval(ends))) }
        if readAt > 5 { try home.keep("armed_home", at: readAt) }
        await home.keeper.goodnightEnded("run", .heldBack, action: "armNight", leftAt: nil, store: store)
        #expect(home.phone.titles == titles)
        #expect(home.phone.waiting.isEmpty)
    }

    /// As it really goes: the Disarm's own step looks, which still says armed, stores that, and sends. Meanwhile the run ends.
    @Test("The run ends while the card's Disarm is on its way: that the Arm wasn't sent is told, and the Disarm's end takes nothing back")
    func disarmOnItsWay() async throws {
        let home = GoodnightNoticeHome(), store = home.store, sent = GoodnightCount(), before = try store.snapshot()
        try home.keep("armed_away")
        await home.begin()
        let started = try #require(try store.beginAlarmOperation(expectedScope: before.scope, expectedRevision: before.alarmRevision,
                                                                 entityID: ArmHoldHome.panel, action: "disarm"))
        let done = try await runAlarmStep(store: store, started: started, operation: try #require(started.alarmOperation), clock: WidgetDispatchClock(),
            notices: home.keeper, signals: AlarmStepSignals(handedOver: {}, answered: {}), looks: 1,
            read: { home.reading(sent.value == 0 ? "armed_away" : "disarmed", at: Date.now.timeIntervalSince(home.start)) },
            send: { _, isAuthorized in
                #expect(isAuthorized())
                sent.add()
                await home.keeper.goodnightEnded("run", .heldBack, action: "armNight", leftAt: nil, store: store)
            }, wait: {}, redraw: {})
        #expect(done && sent.value == 1)
        #expect(home.phone.titles == ["Arm wasn't sent"])
        #expect(home.phone.waiting.isEmpty)
    }

    @Test("The card's Disarm didn't work and the alarm stayed on: a reading after its end counts again", arguments: [AlarmStepEnd.failed("x"), .noAnswer, .notSent])
    func disarmFailed(end: AlarmStepEnd) async throws {
        let home = GoodnightNoticeHome(), store = home.store
        try home.keep("armed_away")
        await home.begin()
        let before = try store.snapshot()
        let id = try #require(try store.beginAlarmOperation(expectedScope: before.scope, expectedRevision: before.alarmRevision, entityID: ArmHoldHome.panel,
                                                            action: "disarm", now: home.start.addingTimeInterval(2))?.alarmOperation?.id)
        _ = try #require(try store.finishAlarmStep(expectedScope: before.scope, operationID: id, end: end, now: home.start.addingTimeInterval(10)))
        try await home.read("armed_away", at: 9)
        #expect(home.phone.onlyWaits, "asked before its end")
        try await home.read("armed_away", at: 11)
        #expect(home.phone.silent)
    }

    @Test("iOS stopped the card's Disarm in the middle: nothing armed counts until its limit has ended it")
    func disarmStopped() async throws {
        let home = GoodnightNoticeHome(), store = home.store
        try home.keep("armed_away")
        await home.begin()
        let before = try store.snapshot()
        let id = try #require(try store.beginAlarmOperation(expectedScope: before.scope, expectedRevision: before.alarmRevision, entityID: ArmHoldHome.panel,
                                                            action: "disarm", now: home.start.addingTimeInterval(2))?.alarmOperation?.id)
        _ = try #require(try store.observeAlarmOperation(expectedScope: before.scope, operationID: id, reading: home.reading("armed_away", at: 3)))
        #expect(try store.withdrawArmNotices(now: home.start.addingTimeInterval(60)).isEmpty)
        #expect(try store.settleArmNotices(now: home.start.addingTimeInterval(151)).isEmpty)
        _ = try store.expireAlarmOperation(now: home.start.addingTimeInterval(152))
        #expect(try store.settleArmNotices(now: home.start.addingTimeInterval(153)).isEmpty, "the old look still doesn't")
        try home.keep("armed_away", at: 154)
        #expect(try store.settleArmNotices(now: home.start.addingTimeInterval(155)).map(\.decision) == [.silent])
        #expect(home.phone.onlyWaits)       // `home`: its folder must stay until here
    }

    @Test("Disarm is tapped on the card while the Arm step's own look is under way, which still says armed: the run has stopped, and that is told",
          arguments: ["armed_away", "armed_night"])
    func disarmDuringTheLook(panel: String) async throws {
        let home = GoodnightNoticeHome(panel: panel)
        let result = await home.run { request in
            if request == 4 { try home.tap("disarm") }      // the Arm step's own look
        }
        #expect(result.arm == .stopped)
        #expect(home.house.services.isEmpty)
        #expect(home.phone.titles == ["Goodnight stopped"])
        #expect(result.lastRun(startedAt: home.start)?.unarmed != nil)
    }

    @Test("Another front door is chosen while the card's Disarm runs, which ends it without a time: its own look still isn't a new Arm")
    func disarmDropped() async throws {
        let home = GoodnightNoticeHome(), store = home.store
        try home.keep("armed_away")
        await home.begin()
        let before = try store.snapshot()
        let id = try #require(try store.beginAlarmOperation(expectedScope: before.scope, expectedRevision: before.alarmRevision, entityID: ArmHoldHome.panel,
                                                            action: "disarm")?.alarmOperation?.id)
        _ = try #require(try store.observeAlarmOperation(expectedScope: before.scope, operationID: id,
                                                         reading: home.reading("armed_away", at: Date.now.timeIntervalSince(home.start))))
        _ = try #require(try store.editConfig(expectedScope: before.scope) { $0.lockId = "lock.other" })
        await home.keeper.goodnightEnded("run", .heldBack, action: "armNight", leftAt: nil, store: store)
        #expect(home.phone.titles == ["Arm wasn't sent"])
    }

    @Test("iOS takes the notice only after a card has read it armed: it is taken back then")
    func slowPhoneArmed() async throws {
        let home = GoodnightNoticeHome(limit: 0.05)
        let answer = home.phone.holdAnswers()
        await home.begin()
        try await home.read("armed_home", at: 60)
        answer.finish()
        for _ in 0..<200 where home.phone.removedLate == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(home.phone.silent)
    }

    @Test("The card's own Arm is confirmed while Goodnight still runs: no notice of either waits")
    func cardArms() async throws {
        let home = GoodnightNoticeHome()
        await home.begin()
        let arm = try home.tap("armHome")
        await home.keeper.began(arm, store: home.store)
        #expect(home.phone.waiting.count == 2)
        try home.keep("armed_home", at: 60)
        await home.keeper.ended(arm, .confirmed, store: home.store)
        #expect(home.phone.silent)
    }

    @Test("The action passes the notices whatever Safety alerts say")
    func actionPassesNotices() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("Shared/RunGoodnightIntent.swift"), encoding: .utf8)
        #expect(text.contains("notices: notices") && !text.contains("safetyEnabled"))
    }

    @Test("A card that reads \"arming\" while Goodnight still looks decides nothing")
    func cardMeanwhile() async throws {
        let home = GoodnightNoticeHome(armsTo: "disarmed")
        let seen = GoodnightSeen()
        _ = await home.run { request in
            guard request == 6 else { return }
            try home.keep("arming", at: Date.now.timeIntervalSince(home.start) + 0.001)
            seen.keep([], try home.store.settleArmNotices().first)
            try home.keep("disarmed", at: Date.now.timeIntervalSince(home.start) + 0.002)
        }
        #expect(seen.notice == nil)
        #expect(home.phone.onlyWaits)
    }

    @Test("The card reads again 41 s and 91 s after Goodnight's Arm; a stopped Goodnight's only once it may decide")
    func readings() async throws {
        let home = GoodnightNoticeHome(armsTo: "disarmed")
        await home.begin()
        func next(_ seconds: TimeInterval) throws -> TimeInterval? {
            let now = home.start.addingTimeInterval(seconds)
            return alarmProgressTimeline(try home.store.snapshot(), now: now).reloadAt?.timeIntervalSince(home.start)
        }
        home.keeper.goodnightSends("run", action: "armNight", at: home.start.addingTimeInterval(100), reading: nil, store: home.store)
        #expect(try next(101) == 151)                       // stopped, for all the card knows
        await home.keeper.goodnightEnded("run", .open, action: "armNight", leftAt: home.start.addingTimeInterval(100), store: home.store)
        #expect(try next(110) == 141)
        #expect(try next(141) == 191)
        #expect(try next(192) == nil)

        // An early Arm, then stopped: both times are over when the card is drawn, one reading is still planned.
        let early = GoodnightNoticeHome(armsTo: "disarmed")
        await early.begin()
        early.keeper.goodnightSends("run", action: "armNight", at: early.start.addingTimeInterval(5), reading: nil, store: early.store)
        let plan = alarmProgressTimeline(try early.store.snapshot(), now: early.start.addingTimeInterval(100))
        #expect(plan.reloadAt?.timeIntervalSince(early.start) == 151)
    }

    @Test("Disarm tapped on the card before Goodnight's Arm: none leaves, and that is told. Tapped after it: silent",
          arguments: [true, false])
    func disarmMeanwhile(before: Bool) async throws {
        let home = GoodnightNoticeHome(armsTo: "disarmed")
        _ = await home.run { request in
            guard request == (before ? 2 : 6) else { return }
            try home.tap("disarm")
        }
        #expect(home.house.services == (before ? [] : [Self.night]))
        #expect(home.phone.titles == (before ? ["Goodnight stopped"] : []))
        home.keeper.clean(home.store)
        #expect(home.phone.waiting.isEmpty)
    }

    @Test("One notice for the newer Arm: Goodnight after a card's, and a card's after Goodnight's", arguments: [true, false])
    func oneNotice(goodnightLast: Bool) async throws {
        let home = GoodnightNoticeHome(armsTo: "disarmed")
        if goodnightLast { await home.keeper.began(try home.tap("armHome"), store: home.store) }
        _ = await home.run()
        if !goodnightLast { await home.keeper.began(try home.tap("armHome"), store: home.store) }
        let owed = try home.owed
        #expect(owed.map(\.action) == [goodnightLast ? "armNight" : "armHome"])
        #expect(home.phone.waitsOnly(for: owed[0].operationID))
    }

    @Test("The card after Goodnight's Arm: Disarm stands where an Arm key stood, and takes no tap for 8 s")
    func disarmRestsAfterGoodnight() async throws {
        let goodnight = GoodnightNoticeHome(armsTo: "armed_night")
        try goodnight.home.draw(at: -60)
        #expect(goodnight.home.card.actions == [.armHome, .armAway])
        _ = await goodnight.run()
        #expect(goodnight.house.services == [Self.night])
        goodnight.home.set(ArmHoldHome.panel, "armed_night")
        try goodnight.home.draw(at: 0)
        #expect(goodnight.home.card.actions == [.disarm] && goodnight.home.card.disarmDimmed == true)
        #expect(try goodnight.home.tap("disarm", at: 7.9) == nil)
        #expect(try goodnight.home.tap("disarm", at: 8) != nil)
    }

    @Test("Goodnight's notice is time sensitive, a card's isn't")
    func timeSensitive() async throws {
        let home = GoodnightNoticeHome()
        await home.keeper.began(try home.tap("armHome"), store: home.store)
        #expect(home.phone.waiting.keys.map(ArmNoticeText.isTimeSensitive) == [false])
        let goodnight = GoodnightNoticeHome()
        await goodnight.begin()
        #expect(goodnight.phone.waiting.keys.map(ArmNoticeText.isTimeSensitive) == [true])
    }

    @Test("Every run has its own notice")
    func ownID() async throws {
        let home = GoodnightNoticeHome(armsTo: "disarmed")
        _ = await home.run()
        let first = try #require(try home.owed.first)
        _ = await home.run()
        let second = try #require(try home.owed.first)
        #expect(first.id != second.id)
        #expect(home.phone.waitsOnly(for: second.operationID))
    }
}

/// What a request of the run saw.
private final class GoodnightSeen: @unchecked Sendable {
    private let lock = NSLock()
    private var _titles: [String] = [], _notice: ArmNotice?
    var titles: [String] { lock.withLock { _titles } }
    var notice: ArmNotice? { lock.withLock { _notice } }
    func keep(_ titles: [String], _ notice: ArmNotice?) { lock.withLock { _titles = titles; _notice = notice } }
}

/// A made-up home whose Goodnight runs its real alarm step, with the store the card uses and what iOS holds.
private final class GoodnightNoticeHome: @unchecked Sendable {
    let phone: ArmNoticePhone
    let keeper: ArmNoticeKeeper
    let house: GoodnightTestHouse
    let start: Date
    let home = ArmHoldHome()
    private let lock = NSLock(), errors: GoodnightCount
    private var requests = 0, records = 0, late: TimeInterval = 0
    var store: HaStateStore { home.store }
    var recorded: Int { lock.withLock { records } }
    var failures: Int { errors.value }
    var owed: [ArmNotice] { get throws { try store.snapshot().armNotices } }

    init(panel: String = "disarmed", armsTo: String? = nil, refused: Set<String> = [], panelFails: Int = 0, limit: TimeInterval = 5,
         alerts: Bool = true) {
        let phone = ArmNoticePhone(), errors = GoodnightCount()
        self.phone = phone
        self.errors = errors
        start = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down))
        house = GoodnightTestHouse(panel: panel, refused: refused, armsTo: armsTo, panelFails: panelFails)
        keeper = ArmNoticeKeeper(enabled: { alerts }, add: { try await phone.add($0, $1, $2, $3) },
                                 remove: { phone.remove($0, shown: $1) }, failed: { _ in errors.add() }, limit: limit)
    }

    /// Goodnight for Night. `heldUp`: so many seconds pass at the lights; `atLights` happens there. `request` runs before each request, counted from 1.
    func run(lock door: String = "", alarm: String = ArmHoldHome.panel, notices: Bool = true, heldUp: TimeInterval = 0,
             request: @escaping @Sendable (Int) throws -> Void = { _ in }, atLights: @escaping @Sendable () async -> Void = {}) async -> GoodnightResult {
        let config = HaConfig(baseUrl: "https://home.example", token: "fixture", entityId: alarm, lockId: door, garageId: "")
        let client = house.client(config) {
            let count = self.lock.withLock { self.requests += 1; return self.requests }
            do { try request(count) } catch { Issue.record(error) }
        }
        // The clock moves only by `heldUp`: how busy the Mac is decides nothing.
        let began = (Date.now, ContinuousClock().now)
        return await GoodnightRuntime.run(
            config: GoodnightConfig(enabled: true, armMode: .night), haConfig: config, now: start,
            injectedFetchState: { _ in (["light.test"], true) },
            injectedTurnOffLights: { _ in
                self.lock.withLock { self.late += heldUp }
                await atLights()
            },
            injectedRecord: { _ in self.lock.withLock { self.records += 1 } },
            client: client, notices: notices ? (keeper: keeper, store: store) : nil, store: store, wait: {},
            clock: {
                let late = self.lock.withLock { self.late }
                return (began.0.addingTimeInterval(late), began.1.advanced(by: .seconds(late)))
            })
    }

    /// Goodnight has begun; iOS stops it before it does more.
    func begin() async {
        await keeper.goodnightBegan("run", entityID: ArmHoldHome.panel, action: "armNight", at: start, store: store)
    }

    /// The store keeps this reading of the panel, as a card's.
    func keep(_ state: String, at seconds: TimeInterval = -60, exitDelay: Double? = nil) throws {
        let delay = exitDelay.map { #","exit_delay":\#($0)"# } ?? ""
        let scope = try store.snapshot().scope
        _ = try #require(try store.merge([ArmHoldHome.panel: reading(state, at: seconds, more: delay)], expectedScope: scope))
    }
    func reading(_ state: String, at seconds: TimeInterval, more: String = "") -> HaStateReading {
        let json = #"{"entity_id":"\#(ArmHoldHome.panel)","state":"\#(state)","attributes":{"supported_features":7\#(more)}}"#
        return HaStateReading(entityID: ArmHoldHome.panel, json: json, checkedAt: start.addingTimeInterval(seconds))
    }
    func sends(at seconds: TimeInterval) {
        keeper.goodnightSends("run", action: "armNight", at: start.addingTimeInterval(seconds), reading: nil, store: store)
    }
    func read(_ state: String, at seconds: TimeInterval) async throws {
        try keep(state, at: seconds)
        await keeper.settle(store)
    }

    /// A tap on the card, which ends without an answer.
    @discardableResult func tap(_ action: String) throws -> String {
        let before = try store.snapshot()
        let begun = try store.beginAlarmOperation(expectedScope: before.scope, expectedRevision: before.alarmRevision,
                                                  entityID: ArmHoldHome.panel, action: action, owesNotice: true)
        let id = try #require(begun?.alarmOperation?.id)
        _ = try store.finishAlarmOperation(expectedScope: before.scope, operationID: id, error: "No answer")
        return id
    }

    /// Nothing can be read from or written to the store meanwhile.
    func breakStore(_ broken: Bool) throws { try home.editFile { $0["version"] = broken ? 2 : 1 } }
}

private final class GoodnightCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}
