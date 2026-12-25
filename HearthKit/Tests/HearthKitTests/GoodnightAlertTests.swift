import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// QA-206: Goodnight's one notification, the alarm still in its exit delay when the run ends, and two
/// runs at once.
@Suite("Goodnight's notification and its alarm check (QA-206)")
struct GoodnightAlertTests {
    typealias House = GoodnightHouse
    private static let night = "alarm_control_panel/alarm_arm_night"
    private static let scheduled = "scheduled"

    /// One phone: the shared folder, the notification, and what it was told.
    private final class Phone: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        let store: GoodnightRunStore
        private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("goodnight-" + UUID().uuidString)
        init() { store = GoodnightRunStore(directory: folder) }
        deinit { try? FileManager.default.removeItem(at: folder) }

        /// Everything the notification was, in order.
        var every: [String] { lock.withLock { all } }
        /// The same, with the notice for an ended run as one line however often its names changed, and a
        /// notice taken away twice in a row once.
        var log: [String] {
            every.reduce(into: []) { log, line in
                let line = line.contains(": Goodnight may not have finished. ") ? "scheduled" : line
                if !(line == "scheduled" && log.contains(line)), log.last != line { log.append(line) }
            }
        }
        private func add(_ line: String) { lock.withLock { all.append(line) } }
        var alert: GoodnightAlert {
            var alert = GoodnightAlert(show: { notice, after in
                self.add("\(after.map { "in \(Int($0.rounded()))" } ?? "now"): \(notice.title == GoodnightAlert.title ? "" : notice.title + ". ")\(notice.body)")
            },
                           remove: { self.add("removed") })
            // This iOS answers at once: a busy Mac that takes longer than the app's 2 s isn't a slow iOS.
            alert.scheduleLimit = .seconds(600)
            return alert
        }
        func goodnight(_ house: House, ha: HaConfig? = nil,
                       commanded: @escaping @Sendable (String, Date) throws -> PersonCommand? = { _, _ in nil }) async -> String {
            let clock = house.clock()
            let ha = ha ?? house.haConfig()
            return await alert.covering(clock, home: "home", store: store, steps: GoodnightRuntime.steps(config: GoodnightConfig(enabled: true), haConfig: ha)) { ours, open in
                await house.run(ha: ha, clock: clock, ours: ours, commanded: commanded, open: open)
            }
        }
        func read(_ house: House, home: String = "home") async {
            await alert.settle(by: house.alarmReading, home: home, store: store, now: house.clock().now)
        }
        func counted() throws -> [GoodnightRunStore.Ending: Int] { try store.endings().filter { $0.value > 0 } }
    }

    /// Only the alarm, arming for `exitDelay` seconds; the panel reports it or not.
    private static func arming(_ exitDelay: TimeInterval, reported: Bool = true) -> House {
        let house = House([(id: House.panel, state: "disarmed",
                            more: #","supported_features":7"# + (reported ? #","delay":\#(Int(exitDelay))"# : ""))])
        house.exitDelay = exitDelay
        return house
    }
    private static func alarmOnly(_ house: House) -> HaConfig { house.haConfig(garage: nil, lock: "") }

    // MARK: - The run's end

    @Test func theAlertIsScheduledBeforeAnythingIsSentAndGoesWithASeenResult() async throws {
        let (house, phone) = (House(), Phone())
        house.before = { if $0 == 0 { #expect(phone.log == [Self.scheduled]) } }
        #expect(await phone.goodnight(house) == "Goodnight completed successfully.")
        #expect(phone.log == [Self.scheduled, "removed"])
        #expect(try phone.counted() == [.confirmedInRun: 1])
        #expect(GoodnightAlert.delay > GoodnightClock.runLimit)
        #expect(houseSafetyAlertPresentsInForeground(GoodnightAlert.id) && houseSafetyAlertPresentsInForeground(GoodnightAlert.disarmID))
    }

    /// Its answer came too late to be seen: the notification says what failed, and nothing when all is as asked.
    @Test func aLateEndReplacesTheAlertWithTheResult() async {
        for (pause, at, last) in [(400.0, 2, "now: Goodnight didn't finish. Test garage didn't close. Lights weren't turned off. Door wasn't locked. Alarm wasn't armed."),
                                  (31, 0, "removed")] {
            let (house, phone) = (House(), Phone())
            house.closing = 3
            house.before = { if $0 == at { house.pass(pause) } }
            _ = await phone.goodnight(house)
            #expect(phone.log == [Self.scheduled, last])
        }
    }

    // MARK: - The exit delay

    /// Armed inside the run: done, with no notice. 20 s is well past the three looks it once had.
    @Test func aShortExitDelayEndsInTheRun() async throws {
        let (house, phone) = (Self.arming(20), Phone())
        #expect(await phone.goodnight(house, ha: Self.alarmOnly(house)) == "Goodnight completed successfully.")
        #expect(house.services() == [Self.night])
        #expect(phone.log == [Self.scheduled, "removed"])
        #expect(try phone.store.check() == nil)
        #expect(try phone.counted() == [.confirmedInRun: 1])
        #expect(house.record != nil)
    }

    /// Still arming at the end: neither armed nor failed, and one notice takes over from the first, 30 s
    /// after the reported exit delay or 120 s after the Arm.
    @Test(arguments: [(true, 90), (false, 120)]) func stillArmingIsWatched(reported: Bool, after: TimeInterval) async throws {
        let (house, phone) = (Self.arming(60, reported: reported), Phone())
        #expect(await phone.goodnight(house, ha: Self.alarmOnly(house)) == "Alarm is arming.")
        #expect(house.services() == [Self.night], "sent once")
        #expect(house.elapsed >= 25 && house.elapsed < 30)
        #expect(house.record == nil)
        let check = try #require(try phone.store.check())
        #expect(check.noticeAt == check.sentAt.addingTimeInterval(after))
        let left = Int(check.noticeAt.timeIntervalSince(house.clock().now).rounded())
        #expect(phone.log == [Self.scheduled, "in \(left): Couldn't confirm the alarm armed. Check the alarm."])
        #expect(check.readAt < check.noticeAt)
    }

    @Test func anotherFailureIsStillSaidWithTheArming() async {
        let (house, phone) = (House([House.cover(House.garage, "opening")] + House.secure), Phone())
        house.exitDelay = 60
        #expect(await phone.goodnight(house) == "Goodnight didn't finish. Garage wasn't closed. Alarm is arming.")
        #expect(phone.log.last?.hasSuffix(": Couldn't confirm the alarm armed. Check the alarm.") == true, "the answer told the rest")
    }

    // MARK: - A later reading

    @Test func aReadingThatFindsItArmedTakesTheNoticeAway() async throws {
        for (wait, ending) in [(40.0, [GoodnightRunStore.Ending.removedByRead: 1]), (3_600, [.shown: 1, .shownThenArmed: 1])] {
            let (house, phone) = (Self.arming(60), Phone())
            _ = await phone.goodnight(house, ha: Self.alarmOnly(house))
            await phone.read(house)
            #expect(phone.log.count == 2, "still arming: nothing changes")
            house.pass(wait)
            await phone.read(house, home: "another home")
            #expect(phone.log.count == 2)
            await phone.read(house)
            await phone.read(house)
            #expect(phone.log.dropFirst(2) == ["removed"], "once")
            #expect(try phone.counted() == ending)
        }
    }

    /// "Wasn't armed" only from a reading that shows it: `disarmed`, soon after. In the morning it may
    /// have been disarmed by hand.
    @Test func onlyAReadingThatShowsItSaysItWasntArmed() async throws {
        let (house, phone) = (Self.arming(60), Phone())
        house.endsAs = "disarmed"
        _ = await phone.goodnight(house, ha: Self.alarmOnly(house))
        house.pass(40)
        await phone.read(house)
        #expect(phone.log.last == "now: Goodnight didn't arm the alarm. The alarm isn't armed.")
        #expect(try phone.counted() == [.notArmedByRead: 1])

        for (ends, words) in [("armed_home", "Home"), ("armed_away", "Away"), ("armed_custom_bypass", "Custom bypass")] {
            let (house, phone) = (Self.arming(60), Phone())
            house.endsAs = ends
            _ = await phone.goodnight(house, ha: Self.alarmOnly(house))
            house.pass(40)
            await phone.read(house)
            #expect(phone.log.last == "now: Goodnight didn't finish. The alarm is armed \(words), not Night.")
        }

        for (ends, wait) in [("disarmed", 9 * 3600.0), ("armed_home", 9 * 3600), ("unavailable", 40), ("triggered", 40)] {
            let (house, phone) = (Self.arming(60), Phone())
            house.endsAs = ends
            _ = await phone.goodnight(house, ha: Self.alarmOnly(house))
            house.pass(wait)
            await phone.read(house)
            #expect(phone.log.count == 2, "\(ends): the notice stands as it is")
        }
    }

    /// A reading from before the Arm says nothing about it.
    @Test func anOlderReadingSettlesNothing() async throws {
        let (house, phone) = (Self.arming(60), Phone())
        let old = HaStateReading(entityID: House.panel, json: #"{"entity_id":"\#(House.panel)","state":"disarmed"}"#, checkedAt: House.tap)
        house.pass(1)
        _ = await phone.goodnight(house, ha: Self.alarmOnly(house))
        await phone.alert.settle(by: old, home: "home", store: phone.store, now: house.clock().now)
        await phone.alert.settle(by: nil, home: "home", store: phone.store, now: house.clock().now)
        #expect(phone.log.count == 2)
    }

    /// Nobody saw the answer: what else failed is in the notice, and stays told once the alarm is armed.
    @Test func anUnseenFailureIsNotLostWithTheNotice() async {
        let (house, phone) = (House([House.cover(House.garage, "opening")] + House.secure), Phone())
        house.exitDelay = 60
        house.before = { if $0 == 0 { house.pass(70) } }
        _ = await phone.goodnight(house)
        #expect(phone.log.last?.hasSuffix(": Goodnight didn't finish. Test garage didn't close. Couldn't confirm the alarm armed.") == true)
        house.pass(60)
        await phone.read(house)
        #expect(phone.log.last == "now: Goodnight didn't finish. Test garage didn't close.")
    }

    // MARK: - Lost replies and other modes

    /// The Arm's reply is lost: the alarm is read again, and never armed again.
    @Test func aLostReplyIsReadAgainAndNeverSentAgain() async {
        let ends: [(TimeInterval, String?, String)] = [
            (0, nil, "Goodnight completed successfully."), (60, nil, "Alarm is arming."),
            (0, "disarmed", "Goodnight didn't finish. Couldn't confirm the alarm armed.")]
        for (exit, state, summary) in ends {
            let (house, phone) = (Self.arming(exit), Phone())
            house.endsAs = state
            house.status = ["/api/services/\(Self.night)": 502]
            #expect(await phone.goodnight(house, ha: Self.alarmOnly(house)) == summary)
            #expect(house.services() == [Self.night])
        }
    }

    @Test(arguments: [0.0, 10]) func anotherModeIsNotCalledArmed(exit: TimeInterval) async {
        let (house, phone) = (Self.arming(exit), Phone())
        house.endsAs = "armed_home"
        #expect(await phone.goodnight(house, ha: Self.alarmOnly(house)) == "Goodnight didn't finish. The alarm is armed Home, not Night.")
        #expect(house.services() == [Self.night])
        #expect(house.record == nil)
    }

    // MARK: - Two at once

    /// The second starts at each point of the first: it sends nothing and leaves the notice alone.
    @Test func onlyOneGoodnightRuns() async {
        for at in 0..<9 {
            let (house, phone) = (House(), Phone())
            let (second, answer) = (House(), Answer())
            let first = house.clock()
            house.before = {
                guard $0 == at else { return }
                second.pass(house.elapsed)
                // The first run goes on only after this: a store that made the second wait would hang here.
                answer.set(await phone.goodnight(second))
            }
            let summary = await phone.alert.covering(first, home: "home", store: phone.store, steps: ["the alarm"]) { await house.run(clock: first, ours: $0, open: $1) }
            #expect(answer.value == "Goodnight may still be running. Try again in 30 seconds.")
            #expect(second.paths.isEmpty && house.commands.count == 4)
            #expect(summary == "Goodnight completed successfully.")
            #expect(phone.log == [Self.scheduled, "removed"])
        }
    }
    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: String?
        var value: String? { lock.withLock { stored } }
        func set(_ new: String) { lock.withLock { stored = new } }
    }

    /// A run iOS ended doesn't block the next one for long, and one that was only paused sends nothing
    /// once another has taken over, nor touches its notice.
    @Test func aSilentRunIsTakenOver() async throws {
        let (house, phone) = (House(), Phone())
        let taken = Answer()
        let send = 6     // right before the lock is read
        house.before = {
            guard $0 == send else { return }
            #expect((try? phone.store.begin(now: house.clock().now)) == nil)
            house.pass(31)
            taken.set((try? phone.store.begin(now: house.clock().now))?.id.uuidString ?? "")
        }
        _ = await phone.goodnight(house)
        #expect(house.services() == ["cover/close_cover", "light/turn_off"])
        #expect(phone.log == [Self.scheduled], "the notice is the newer run's")
        let id = try #require(taken.value.flatMap(UUID.init(uuidString:)))
        #expect(try phone.store.heard(id, now: house.clock().now), "and the newer run is still going")
    }

    /// Replaced while it reads that the door locked: that name is the newer run's notice to change.
    @Test func aReplacedRunDoesntRenameTheNewerRunsNotice() async throws {
        let usual = House()
        _ = await usual.run()
        let read = try #require(usual.paths.lastIndex(of: "/api/states/\(House.door)"))
        let (house, phone) = (House(), Phone())
        house.before = {
            guard $0 == read else { return }
            house.pass(31)
            _ = try? phone.store.begin(now: house.clock().now)
        }
        _ = await phone.goodnight(house)
        #expect(house.services().last == "lock/lock")
        #expect(phone.every.count == 2 && phone.every.last?.hasSuffix(": Goodnight may not have finished. Check Test garage, Test Door and the alarm.") == true)
    }

    /// The same with iOS holding its first notice past the limit: the run goes on, and its new name never gets to iOS. The first one
    /// comes late, not yet due, and is put right at once by the newer run's (`shown`), or that one is only about to put its own up.
    @Test(arguments: [true, false]) func aReplacedRunsHeldNoticeNeverStaysOverTheNewerRuns(shown: Bool) async throws {
        let usual = House()
        _ = await usual.run()
        let read = try #require(usual.paths.lastIndex(of: "/api/states/\(House.door)"))
        let (house, phone, shows, released) = (House(), Phone(), Counter(), Counter())
        defer { _ = released.next() }
        let clock = house.clock(), ha = house.haConfig()
        // The newer run takes over 31 s later; its notice is due 200 s after that.
        let newers = ": Goodnight may not have finished. Check Test Door.", due = Due()
        house.before = {
            guard $0 == read else { return }
            house.pass(31)
            due.at = clock.now.addingTimeInterval(200)
            guard let id = try? phone.store.begin(now: clock.now)?.id, shown else { return }
            #expect((try? phone.store.shows(id, open: ["Test Door"], dueAt: due.at, now: clock.now)) == true)
            await phone.alert.show(.pending(["Test Door"])!, 200)
        }
        var alert = GoodnightAlert(show: { notice, after in
            if shows.next() == 1 { while released.count == 0 { try? await Task.sleep(for: .milliseconds(5)) } }
            await phone.alert.show(notice, after)
        }, remove: { await phone.alert.remove() })
        alert.scheduleLimit = .milliseconds(20)
        _ = await alert.covering(clock, home: "home", store: phone.store, steps: GoodnightRuntime.steps(config: GoodnightConfig(enabled: true), haConfig: ha)) {
            await house.run(ha: ha, clock: clock, ours: $0, open: $1)
        }
        #expect(house.services().last == "lock/lock")
        #expect(phone.every == (shown ? ["in 200" + newers] : []), "the run is over, and iOS still holds its first notice")
        _ = released.next()
        let count = shown ? 3 : 1
        for _ in 0..<2_000 where phone.every.count < count { try await Task.sleep(for: .milliseconds(5)) }
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(phone.every.count == count && phone.every.allSatisfy { $0.hasPrefix("in ") }, "none is due at once: \(phone.every)")
        #expect(!phone.every.contains { $0.contains("Check Test garage") }, "its new name never came: \(phone.every)")
        if shown { #expect(phone.every.last?.hasSuffix(newers) == true, "\(phone.every)") }
        #expect(try phone.store.up(now: clock.now) == (shown ? .run(open: ["Test Door"], dueAt: due.at) : .begun))
    }
    private final class Due: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = Date.distantPast
        var at: Date { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
    }

    /// Paused right at its start and replaced there: it schedules nothing, or gives the notice back.
    @Test func aRunReplacedAtItsStartLeavesNoNotice() async throws {
        // Before its notice goes up: the clock's third look is right before it is scheduled.
        let (house, phone) = (House(), Phone())
        let (base, looks) = (house.clock(), Counter())
        let start = ContinuousClock().now
        let clock = GoodnightClock(now: {
            if looks.next() == 3 { house.pass(31); _ = try? phone.store.begin(now: base.now) }
            return (base.now, start.advanced(by: .seconds(house.elapsed)))
        })
        let answer = await phone.alert.covering(clock, home: "home", store: phone.store, steps: ["the alarm"]) { await house.run(clock: clock, ours: $0, open: $1) }
        #expect(answer == "Goodnight is already running.")
        #expect(phone.log.isEmpty && house.paths.isEmpty)

        // While it goes up: a newer run still going keeps it, one that has ended has none, or gets its own back.
        let check = GoodnightArmCheck(GoodnightArm(entityID: House.panel, target: "armed_night", sentAt: House.tap), home: "home",
                                      untold: nil, now: House.tap)
        for (ends, watching, last) in [(false, false, Self.scheduled), (true, false, "removed"),
                                       (true, true, "in 89: Couldn't confirm the alarm armed. Check the alarm.")] {
            let (house, phone, calls) = (House(), Phone(), Counter())
            let clock = house.clock()
            let alert = GoodnightAlert(show: { notice, after in
                if calls.next() == 1 {
                    house.pass(31)
                    let id = try! phone.store.begin(now: clock.now)!.id
                    if ends { _ = try! phone.store.end(id, check: watching ? check : nil, confirmed: false, now: clock.now) }
                }
                await phone.alert.show(notice, after)
            }, remove: { await phone.alert.remove() })
            _ = await alert.covering(clock, home: "home", store: phone.store, steps: ["the alarm"]) { await house.run(clock: clock, ours: $0, open: $1) }
            #expect(phone.log.last == last)
            #expect(house.paths.isEmpty)
        }
    }
    /// Paused with its notice on the way to iOS, and replaced: the newer run gets its own back. `removes` 1: as the last
    /// step is seen done; 2: at the run's end.
    @Test(arguments: [0, 1, 2]) func aReplacedRunsLateWriteGivesTheNewerRunItsNoticeBack(removes: Int) async throws {
        let (house, phone, once, removed) = (House(), Phone(), Counter(), Counter())
        let clock = house.clock()
        @Sendable func replaced() {
            guard once.next() == 1 else { return }
            house.pass(31)
            let id = try! phone.store.begin(now: clock.now)!.id
            #expect(try! phone.store.shows(id, open: ["Test Door"], dueAt: clock.now.addingTimeInterval(200), now: clock.now))
        }
        let alert = GoodnightAlert(show: { notice, after in
            if removes == 0, phone.every.count == 1 { replaced() }
            await phone.alert.show(notice, after)
        }, remove: {
            if removes > 0, removed.next() == removes { replaced() }
            await phone.alert.remove()
        })
        _ = await alert.covering(clock, home: "home", store: phone.store, steps: ["the garage", "the alarm"]) { await house.run(clock: clock, ours: $0, open: $1) }
        #expect(once.next() > 1)
        #expect(phone.every.last == "in 200: Goodnight may not have finished. Check Test Door.")
        #expect(try phone.store.current().running, "and it is still going")
    }

    enum Late: String, CaseIterable { case reading, notArmed, stillOn, newerArm, disarmBegan, disarmEnded, pausedRun }
    enum Newer: String, CaseIterable { case going, failed, leftACheck, wentWell }

    /// QA-225: while an old check, or a run iOS had paused, puts up or takes away its notice, a newer Goodnight begins or
    /// also ends. What that one has to say is what stays.
    @Test(arguments: Late.allCases, Newer.allCases) func aNewerGoodnightsNoticeStays(late: Late, newer: Newer) async throws {
        let (house, phone, once) = (Self.arming(60), Phone(), Counter())
        let clock = house.clock(), t = clock.now
        func check(_ at: Date) -> GoodnightArmCheck {
            GoodnightArmCheck(GoodnightArm(entityID: House.panel, target: "armed_night", sentAt: at), home: "home", untold: nil, now: at)
        }
        let failed = GoodnightNotice(title: GoodnightNotice.didntFinish, body: "Test Door wasn't locked.")
        let now = t.addingTimeInterval(late == .disarmBegan ? 700 : 100), newCheck = check(now)
        // The newer run's own way to iOS isn't slow: only what the older one does is.
        @Sendable func newerRuns() async {
            let id = try! phone.store.begin(now: now.addingTimeInterval(late == .pausedRun ? 31 : 0))!.id
            #expect(try! phone.store.shows(id, open: ["Test Door"], dueAt: now.addingTimeInterval(200), now: now))
            await phone.alert.show(.pending(["Test Door"])!, 200)
            switch newer {
            case .going: break
            case .failed:
                await phone.alert.show(failed, nil)
                _ = try! phone.store.end(id, check: nil, left: failed, confirmed: false, now: now)
            case .leftACheck:
                await phone.alert.show(newCheck.notice(), 120)
                _ = try! phone.store.end(id, check: newCheck, confirmed: false, now: now)
            case .wentWell:
                await phone.alert.remove()
                _ = try! phone.store.end(id, check: nil, confirmed: true, now: now)
            }
        }
        let alert = GoodnightAlert(show: { notice, after in
            if once.next() == 1 { await newerRuns() }
            await phone.alert.show(notice, after)
        }, remove: {
            if once.next() == 1 { await newerRuns() }
            await phone.alert.remove()
        })
        func reading(_ state: String) -> HaStateReading {
            HaStateReading(entityID: House.panel, json: #"{"entity_id":"\#(House.panel)","state":"\#(state)"}"#, checkedAt: now)
        }
        if late != .pausedRun {
            let id = try #require(try phone.store.begin(now: t)).id
            _ = try phone.store.end(id, check: check(t), confirmed: false, now: t)
        }
        switch late {
        case .reading: await alert.settle(by: reading("armed_night"), home: "home", store: phone.store, now: now)
        case .notArmed: await alert.settle(by: reading("disarmed"), home: "home", store: phone.store, now: now)
        case .newerArm: await alert.superseded(store: phone.store, now: now)
        case .disarmBegan:
            let recorded = alert.disarmBegan(store: phone.store, now: now)
            #expect(!recorded.tells)
            await recorded.show()
        case .stillOn, .disarmEnded:
            _ = try phone.store.disarmBegan(now: t)
            try phone.store.disarmSent(before: "armed_night", now: t)
            await alert.disarmEnded(late == .stillOn ? .on("armed_night", before: "armed_night", at: now) : .off(now), after: nil, store: phone.store, now: now)
        case .pausedRun:
            let instant = ContinuousClock().now, old = GoodnightClock(now: { (now, instant) })
            #expect(await alert.covering(old, home: "home", store: phone.store, steps: ["the alarm"]) { await house.run(clock: old, ours: $0, open: $1) }
                    == GoodnightAlert.alreadyRunning)
        }
        #expect(once.count >= 1)
        let stays: [Newer: String] = [.going: "in 200: Goodnight may not have finished. Check Test Door.",
                                      .failed: "now: Goodnight didn't finish. Test Door wasn't locked.",
                                      .leftACheck: "in 120: Couldn't confirm the alarm armed. Check the alarm.", .wentWell: "removed"]
        #expect(phone.every.last == stays[newer])
    }

    /// A Goodnight's result nobody saw, then a Disarm with a check of its own, then a newer Arm: only what the door didn't do
    /// is still told, not what that result said about the alarm.
    @Test func aNewerArmLeavesOnlyWhatTheDoorsDidnt() async throws {
        let phone = Phone(), t = House.tap
        let id = try #require(try phone.store.begin(now: t)).id
        let told = GoodnightNotice(title: GoodnightNotice.didntFinish, body: "Test Door wasn't locked. Alarm wasn't armed.")
        _ = try phone.store.end(id, check: nil, untold: "Test Door wasn't locked.", left: told, confirmed: false, now: t)
        let arm = HearthArm(id: "a", entityID: House.panel, target: "armed_night", sentAt: t)
        #expect(phone.alert.disarmFollows(arm, home: "home", store: phone.store, now: t.addingTimeInterval(20)).tells)
        await phone.alert.superseded(store: phone.store, now: t.addingTimeInterval(30))
        #expect(phone.every == ["now: Goodnight didn't finish. Test Door wasn't locked."])
        #expect(try phone.store.check() == nil)
    }

    /// Hours later that run's result isn't news any more: it isn't said a second time.
    @Test func aPausedRunHoursLaterRepeatsNothing() throws {
        let phone = Phone(), t = House.tap
        let id = try #require(try phone.store.begin(now: t)).id
        let notice = GoodnightNotice(title: GoodnightNotice.didntFinish, body: "Test Door wasn't locked.")
        _ = try phone.store.end(id, check: nil, left: notice, confirmed: false, now: t)
        #expect(try phone.store.up(now: t.addingTimeInterval(600)) == .left(.init(notice: notice, at: t)))
        #expect(try phone.store.up(now: t.addingTimeInterval(601)) == .nothing)
        _ = try phone.store.begin(now: t.addingTimeInterval(60))
        #expect(try phone.store.up(now: t.addingTimeInterval(61)) == .begun, "nor over the next one's")
    }

    /// iOS pauses Hearth while it takes an old check's notice, and a newer Goodnight fails meanwhile. Seconds later that is
    /// still told; hours later it isn't news, so nothing alerts about it.
    @Test(arguments: [(5.0, true), (4 * 3600.0, false)]) func aPauseOfHoursTellsNoOldResult(pause: TimeInterval, told: Bool) async throws {
        let (phone, once, waited) = (Phone(), Counter(), Counter()), t = House.tap, now = t.addingTimeInterval(100)
        let failed = GoodnightNotice(title: GoodnightNotice.didntFinish, body: "Test Door wasn't locked.")
        let check = GoodnightArmCheck(GoodnightArm(entityID: House.panel, target: "armed_night", sentAt: t), home: "home", untold: nil, now: t)
        let first = try #require(try phone.store.begin(now: t)).id
        _ = try phone.store.end(first, check: check, confirmed: false, now: t)
        var alert = GoodnightAlert(show: { notice, after in
            if once.next() == 1 {
                let newer = try! phone.store.begin(now: now)!.id
                _ = try! phone.store.end(newer, check: nil, left: failed, confirmed: false, now: now)
                _ = waited.next()
            }
            await phone.alert.show(notice, after)
        }, remove: { await phone.alert.remove() })
        alert.wall = { t.addingTimeInterval(waited.count == 0 ? 0 : pause) }
        let off = HaStateReading(entityID: House.panel, json: #"{"entity_id":"\#(House.panel)","state":"disarmed"}"#, checkedAt: now)
        await alert.settle(by: off, home: "home", store: phone.store, now: now)
        #expect(phone.every.count == 2)
        #expect(phone.every.last == (told ? "now: Goodnight didn't finish. Test Door wasn't locked." : "removed"))
    }

    /// The pause alone takes nothing away: a notice that nobody has seen yet stays.
    @Test func aPauseOfHoursKeepsTheNoticeItWasPutUpFor() async throws {
        let (phone, waited) = (Phone(), Counter()), t = House.tap, now = t.addingTimeInterval(100)
        let check = GoodnightArmCheck(GoodnightArm(entityID: House.panel, target: "armed_night", sentAt: t), home: "home", untold: nil, now: t)
        let first = try #require(try phone.store.begin(now: t)).id
        _ = try phone.store.end(first, check: check, confirmed: false, now: t)
        var alert = GoodnightAlert(show: { notice, after in _ = waited.next(); await phone.alert.show(notice, after) }, remove: { await phone.alert.remove() })
        alert.wall = { t.addingTimeInterval(waited.count == 0 ? 0 : 4 * 3600) }
        let off = HaStateReading(entityID: House.panel, json: #"{"entity_id":"\#(House.panel)","state":"disarmed"}"#, checkedAt: now)
        await alert.settle(by: off, home: "home", store: phone.store, now: now)
        #expect(phone.every.count == 1 && phone.every.first?.hasPrefix("now: ") == true)
    }

    /// iOS takes no notice until the Arm has gone: the Arm doesn't wait for it, and the late one never comes over the end's.
    @Test func theArmDoesntWaitForIOSToTakeANotice() async throws {
        let (house, phone, held, shows, armWaited, runEnded) = (House(), Phone(), Counter(), Counter(), Counter(), Counter())
        house.onItsWay = { if $0.hasSuffix(Self.night) { _ = held.next() } }
        var alert = GoodnightAlert(show: { notice, after in
            if shows.next() == 1 {
                for _ in 0..<2_000 where held.count == 0 { try? await Task.sleep(for: .milliseconds(5)) }
                if held.count == 0 { _ = armWaited.next() }
                // Then 1 s from the run's end on: after the end's, if that one didn't wait for its turn. In few sleeps, as a busy Mac
                // makes each one longer.
                for _ in 0..<2_000 where runEnded.count == 0 { try? await Task.sleep(for: .milliseconds(5)) }
                for _ in 0..<10 where !phone.every.contains("removed") { try? await Task.sleep(for: .milliseconds(100)) }
            }
            await phone.alert.show(notice, after)
        }, remove: { await phone.alert.remove() })
        #expect(alert.scheduleLimit == .seconds(2))
        alert.scheduleLimit = .milliseconds(20)
        let clock = house.clock()
        let answer = await alert.covering(clock, home: "home", store: phone.store, steps: ["the garage", "the alarm"]) {
            defer { _ = runEnded.next() }
            return await house.run(clock: clock, ours: $0, open: $1)
        }
        #expect(answer == "Goodnight completed successfully." && house.isArmed)
        #expect(armWaited.count == 0)
        try await Task.sleep(for: .milliseconds(200))
        #expect(phone.log == [Self.scheduled, "removed"])
        #expect(phone.every.drop { $0 != "removed" }.allSatisfy { $0 == "removed" }, "the late one never came after it, not even for a moment: \(phone.every)")
    }
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var counted = 0
        var count: Int { lock.withLock { counted } }
        func next() -> Int { lock.withLock { counted += 1; return counted } }
    }

    /// The shared file fails while a run is going: it can't know it is still the one, so nothing more goes.
    @Test func aRunThatCantReadTheSharedFileSendsNothingMore() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("goodnight-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (house, phone) = (House(), Phone())
        let store = GoodnightRunStore(directory: folder)
        let clock = house.clock()
        house.before = {
            guard $0 == 3 else { return }     // after the garage's close
            try? FileManager.default.removeItem(at: folder)
            try? Data().write(to: folder)
        }
        let summary = await phone.alert.covering(clock, home: "home", store: store, steps: ["the alarm"]) { await house.run(clock: clock, ours: $0, open: $1) }
        #expect(house.services() == ["cover/close_cover"])
        #expect(summary.hasPrefix("Goodnight didn't finish."))
    }

    /// A second Goodnight while the first one's alarm is arming keeps watching it.
    @Test func theNextGoodnightKeepsWatchingTheArming() async throws {
        let (house, phone) = (Self.arming(80), Phone())
        _ = await phone.goodnight(house, ha: Self.alarmOnly(house))
        let check = try phone.store.check()
        #expect(await phone.goodnight(house, ha: Self.alarmOnly(house)) == "Goodnight didn't finish. The alarm was already arming.")
        #expect(house.services() == [Self.night], "still one Arm")
        #expect(check != nil)
        #expect(try phone.store.check() == check)
        house.pass(80)
        await phone.read(house)
        #expect(phone.log.last == "removed")
    }

    /// Found arming, by a keypad or Home Assistant: nothing is sent, and it is watched to its end like
    /// Goodnight's own.
    @Test(arguments: [("armed_night", "removed"), ("disarmed", "now: Goodnight didn't arm the alarm. The alarm isn't armed."),
                      ("armed_away", "now: Goodnight didn't finish. The alarm is armed Away, not Night.")])
    func anAlarmFoundArmingIsWatched(ends: String, last: String) async throws {
        let (house, phone) = (House(), Phone())
        house.set(House.panel, "arming")
        #expect(await phone.goodnight(house, ha: Self.alarmOnly(house)) == "Goodnight didn't finish. The alarm was already arming.")
        #expect(!house.services().contains(Self.night))
        #expect(try phone.store.check() != nil)
        #expect(phone.log.last?.hasSuffix(": Couldn't confirm the alarm armed. Check the alarm.") == true)
        house.set(House.panel, ends)
        house.pass(5)
        await phone.read(house)
        #expect(phone.log.last == last)
        #expect(try phone.store.check() == nil)
    }

    @Test(arguments: [("armed_night", "Goodnight completed successfully."),
                      ("armed_home", "Goodnight didn't finish. The alarm is armed Home, not Night."),
                      ("disarmed", "Goodnight didn't finish. The alarm isn't armed.")])
    func anAlarmFoundArmingMayEndInTheRun(ends: String, summary: String) async throws {
        let (house, phone) = (House(), Phone())
        house.set(House.panel, "arming")
        house.before = { _ in if house.elapsed > 5 { house.set(House.panel, ends) } }
        #expect(await phone.goodnight(house, ha: Self.alarmOnly(house)) == summary)
        #expect(!house.services().contains(Self.night))
        #expect(phone.log == [Self.scheduled, "removed"])
        #expect(try phone.store.check() == nil)
    }

    /// Armed from Hearth's own card a moment before: that Arm has its own answer, so no second notice. An
    /// older one, or a Disarm, isn't what is arming now.
    @Test(arguments: [("armNight", 30.0, false), ("armAway", 30, false), ("armNight", 700, true), ("disarm", 30, true)])
    func theCardsOwnArmingIsNotWatchedTwice(action: String, ago: TimeInterval, watched: Bool) async throws {
        let (house, phone) = (House(), Phone())
        house.set(House.panel, "arming")
        let tapped = PersonCommand(action: action, at: House.tap.addingTimeInterval(-ago))
        let summary = await phone.goodnight(house, ha: Self.alarmOnly(house), commanded: { $1 <= tapped.at ? tapped : nil })
        #expect(summary == "Goodnight didn't finish. The alarm was already arming.")
        #expect(try (phone.store.check() != nil) == watched)
    }

    /// An Arm from the card ends the watch, waiting or while Goodnight still runs: it has its own answer.
    @Test func theCardsOwnArmEndsTheWatch() async throws {
        let (house, phone) = (Self.arming(60), Phone())
        _ = await phone.goodnight(house, ha: Self.alarmOnly(house))
        await phone.alert.superseded(store: phone.store, now: house.clock().now)
        #expect(phone.log.last == "removed")
        #expect(try phone.store.check() == nil)

        let (during, other) = (Self.arming(60), Phone())
        let clock = during.clock()
        _ = await other.alert.covering(clock, home: "home", store: other.store, steps: ["the alarm"]) { ours, _ in
            let result = await during.run(ha: Self.alarmOnly(during), clock: clock, ours: ours)
            await other.alert.superseded(store: other.store, now: during.clock().now)
            return result
        }
        #expect(other.log.last == "removed")
        #expect(try other.store.check() == nil)
    }

    /// Another Arm's retry is stopped once, before the first command, and only by a run that will arm.
    @Test func onlyAnAcceptedRunWithAnAlarmStepStopsOtherArms() async {
        for (panel, late, times) in [(House.panel, 0.0, 1), ("", 0, 0), (House.panel, 121, 0)] {
            let (house, calls) = (House(), Calls())
            let clock = house.clock()
            house.pass(late)
            _ = await house.run(ha: house.haConfig(panel: panel), clock: clock, willArm: { calls.add(house.commands.count) })
            #expect(calls.values == Array(repeating: 0, count: times))
        }
    }
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [Int] = []
        var values: [Int] { lock.withLock { all } }
        func add(_ value: Int) { lock.withLock { all.append(value) } }
    }

    @Test func theExitDelayIsReadInTheAgreedOrder() {
        func delay(_ attributes: String) -> TimeInterval? { goodnightExitDelay(#"{"state":"arming","attributes":{\#(attributes)}}"#) }
        #expect(delay(#""delay":30,"exit_delay":60"#) == 60)
        #expect(delay(#""delay":30,"exit_delay":0"#) == 30)
        #expect(delay(#""delay":null"#) == nil)
        #expect(delay(#""delay":100000"#) == nil)
    }

    @Test func withoutASharedFolderItStillRuns() async {
        for store in [nil, GoodnightRunStore(directory: URL(fileURLWithPath: "/dev/null/none"))] {
            let (house, phone) = (House(), Phone())
            let clock = house.clock()
            _ = await phone.alert.covering(clock, home: "home", store: store, steps: ["the alarm"]) { await house.run(clock: clock, ours: $0, open: $1) }
            #expect(house.commands.count == 4)
        }
    }

    // MARK: - The app's side

    @Test func theIntentUsesTheClockTheAlertAndTheSavedKeepOn() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let intent = try String(contentsOf: root.appendingPathComponent("Shared/RunGoodnightIntent.swift"), encoding: .utf8)
        let perform = try #require(intent.components(separatedBy: "func perform() async throws -> some IntentResult {").last)
        #expect(try #require(perform.range(of: "let clock = GoodnightClock()")).lowerBound
            < (try #require(perform.range(of: "GoodnightStore.load()"))).lowerBound)
        let start = try #require(perform.range(of: "GoodnightClock()")), stamp = try #require(perform.range(of: "WidgetChange.perform("))
        #expect(start.lowerBound < stamp.lowerBound, "the limits count from the tap, not from after the widgets' stamp")
        #expect(perform.contains("await GoodnightShared.alert.covering(clock, home: haConfig.baseUrl, store: GoodnightShared.store,"))
        #expect(perform.contains("steps: GoodnightRuntime.steps(config: config, haConfig: haConfig), waits: waits) { ours, open in"))
        #expect(perform.contains("arms: HaConfigStore.store, open: open,\n"))
        #expect(perform.contains("clock: clock, latest: { GoodnightStore.load() }, ours: ours,"))
        #expect(perform.contains(#".result(dialog: "\(answer)")"#))
        let notify = try String(contentsOf: root.appendingPathComponent("Shared/HouseNotify.swift"), encoding: .utf8)
        let replace = try #require(notify.components(separatedBy: "static func replace(").last)
        #expect(replace.prefix(1200).contains("try await UNUserNotificationCenter.current().add("), "waits until the system has it")
    }

    /// Each alarm reading of the app and the widgets settles the check, and a tap opens the Alarm page.
    @Test func readsAndTapsAreWired() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
        let fetch = try #require(source("Shared/AlarmLiveSnapshot.swift").components(separatedBy: "static func fetch(").last)
        #expect(try #require(fetch.range(of: "store.merge(")).lowerBound < (try #require(fetch.range(of: "await GoodnightShared.settle(merged)"))).lowerBound)
        #expect(try source("HearthWidgets/HearthWidgetBundle.swift").contains("GoodnightShared.readAt()].compactMap { $0 }.min()!"))
        let remove = try #require(source("Shared/HouseNotify.swift").components(separatedBy: "static func remove(id: String) {").last)
        #expect(remove.prefix(200).contains("cancel(ids: [id])") && remove.prefix(200).contains("removeDeliveredNotifications(withIdentifiers: [id])"))
        let card = try #require(source("Shared/AlarmActionRuntime.swift").components(separatedBy: "store.beginAlarmOperation(").last)
        #expect(card.prefix(700).contains("if let disarm { disarm.began() } else { await GoodnightShared.superseded() }"))
        let tap = try #require(source("Hearth/CpPushCenter.swift").components(separatedBy: "didReceive response: UNNotificationResponse").last)
        #expect(tap.prefix(500).contains("[GoodnightAlert.id, GoodnightAlert.disarmID, GoodnightGarageAlert.id].contains(request.identifier) {\n            await MainActor.run { AlarmPageRequest.shared.request = UUID() }"))
        let app = try #require(source("Hearth/HearthApp.swift").components(separatedBy: ".onChange(of: alarmPage.request, initial: true) {").last)
        #expect(app.prefix(450).contains("presentedSheet = .widgetPage(.alarm, UUID())"))
    }
}
