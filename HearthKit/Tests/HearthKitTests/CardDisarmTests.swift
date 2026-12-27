import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// The card's Disarm wins over a Goodnight's Arm in fact (QA-206): whenever it is tapped, the alarm ends
/// disarmed, or the person gets one notification. Real store, run file, Goodnight and card steps.
@Suite("The card's Disarm and Goodnight's Arm (QA-206)")
struct CardDisarmTests {
    typealias House = GoodnightHouse
    private static let arm = "alarm_control_panel/alarm_arm_night", disarm = "alarm_control_panel/alarm_disarm"
    private static let armPath = "/api/services/" + arm, disarmPath = "/api/services/" + disarm

    private final class Phone: @unchecked Sendable {
        let house: House, ha: HaConfig, store: HaStateStore, runs: GoodnightRunStore
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("disarm-" + UUID().uuidString)
        private let lock = NSLock()
        private var all: [String] = []
        private var _looks = 0
        private var beforeSend: (@Sendable () async -> Void)?
        /// While true, a card whose Disarm worked hasn't put that on record yet.
        private var unrecorded = false
        var recordsLate: Bool { get { lock.withLock { unrecorded } } set { lock.withLock { unrecorded = newValue } } }
        private var card: Task<AlarmActionResult?, Never>?

        init(_ house: House, garage: String? = nil) {
            self.house = house
            ha = house.haConfig(garage: garage, lock: "")
            store = HaStateStore(directory: folder, initialConfig: ha, initialScope: "scope")
            runs = GoodnightRunStore(directory: folder)
            ownRuns = GoodnightRunStore(directory: folder.appendingPathComponent("Disarm"))
        }
        deinit { try? FileManager.default.removeItem(at: folder) }

        var log: [String] { lock.withLock { all } }
        /// The notification as it stands: shown, or still to come. nil: none.
        var notice: String? { log.last.flatMap { $0 == "removed" ? nil : $0 } }
        /// How often the card looked whether the Arm had ended.
        var looks: Int { lock.withLock { _looks } }
        private func add(_ line: String) { lock.withLock { all.append(line) } }
        var alert: GoodnightAlert {
            GoodnightAlert(show: { await self.hangs(); self.add("\($1 == nil ? "now" : "later"): \($0.title) / \($0.body)") },
                           remove: { await self.hangs(); self.add("removed") },
                           tellsDisarm: { await self.ownAlert.superseded(store: self.ownRuns, now: self.house.clock().now) },
                           later: .init(denied: { false }, clearShown: {}, cancel: { if self.log.last?.hasPrefix("later: ") == true { self.add("removed") } },
                                        add: { notice, _ in await self.hangs(); self.add("later: \(notice.title) / \(notice.body)") }))
        }

        /// iOS answers no call about a notification until this is off again.
        var iosHangs: Bool { get { lock.withLock { hanging } } set { lock.withLock { hanging = newValue } } }
        private var hanging = false
        /// How long the card's notifications may take, if not as in the app.
        var alertsHave: Duration?
        private func hangs() async { while iosHangs { try? await Task.sleep(for: .milliseconds(5)) } }

        /// The Disarm's own notification, until a Goodnight tells it (QA-224).
        private var own: [String] = []
        /// iOS is slow: each show waits until it is let go, and then the oldest comes last, over the newer ones.
        var iosIsSlow = false { didSet { lock.withLock { held = iosIsSlow } } }
        private var held = false
        func iosTakesThem() async throws {
            lock.withLock { held = false }
            for _ in 0..<1_000 where lock.withLock({ !waiting.isEmpty }) { try await Task.sleep(for: .milliseconds(5)) }
            try await Task.sleep(for: .milliseconds(50))
            for _ in 0..<1_000 where lock.withLock({ !waiting.isEmpty }) { try await Task.sleep(for: .milliseconds(5)) }
        }
        private var (waiting, shows) = (Set<Int>(), 0)
        var safetyAlerts = true
        let ownRuns: GoodnightRunStore
        var ownLog: [String] { lock.withLock { own } }
        var ownNotice: String? { ownLog.last.flatMap { $0 == "removed" ? nil : $0 } }
        private func addOwn(_ line: String) { lock.withLock { own.append(line) } }
        /// How many of its own iOS has been handed, taken or not.
        var ownHanded: Int { lock.withLock { shows } }
        var ownAlert: GoodnightAlert {
            let show: @Sendable (GoodnightNotice, TimeInterval?) async -> Void = {
                await self.hangs()
                let mine = self.lock.withLock { self.shows += 1; self.waiting.insert(self.shows); return self.shows }
                defer { _ = self.lock.withLock { self.waiting.remove(mine) } }
                for _ in 0..<2_500 where self.lock.withLock({ self.held || self.waiting.max() != mine }) { try? await Task.sleep(for: .milliseconds(2)) }     // never for ever
                self.addOwn("\($1 == nil ? "now" : "later"): \($0.title) / \($0.body)")
            }
            var alert = GoodnightAlert(show: show, remove: { await self.hangs(); self.addOwn("removed") },
                                       later: .init(denied: { false }, clearShown: {}, cancel: { if self.ownLog.last?.hasPrefix("later: ") == true { self.addOwn("removed") } },
                                                    add: { await show($0, $1) }))
            if iosIsSlow { alert.scheduleLimit = .milliseconds(20) }
            return alert
        }

        /// iOS has exactly these notifications, now or soon: no Disarm waits until it has them (QA-398).
        func comes(goodnights: String? = nil, own: String? = nil) async -> Bool {
            for _ in 0..<2_000 where notice != goodnights || ownNotice != own { try? await Task.sleep(for: .milliseconds(5)) }
            return notice == goodnights && ownNotice == own
        }
        /// The Disarm is on record as asked for and not sent yet.
        func isAsked(_ runs: GoodnightRunStore) -> Bool { (try? runs.check())?.disarm == .asked }

        func goodnight() async -> String {
            let clock = house.clock()
            return await alert.covering(clock, home: "home", store: runs, steps: ["the alarm"]) { ours, open in
                await self.house.run(ha: self.ha, clock: clock, ours: ours, commanded: { try self.store.personCommand($0, since: $1) }, arms: self.store, open: open)
            }
        }

        /// As `AlarmActionRuntime` does it. nil: it ended with an error.
        func disarm() async -> AlarmActionResult? {
            let now: @Sendable () -> Date = { self.house.clock().now }
            house.hold(true)
            defer { house.hold(false) }
            let client = house.client(ha), panel = House.panel
            let revision = try! store.snapshot().alarmRevision
            let clock = house.clock().step()
            let operation = try! store.beginAlarmOperation(expectedScope: "scope", expectedRevision: revision, entityID: panel,
                                                           action: "disarm", now: now())!.alarmOperation!
            let disarm = CardDisarm(store: store, alert: alert, runs: runs, home: "home",
                                    alone: .init(entityID: panel, alert: ownAlert, runs: ownRuns), safetyAlerts: safetyAlerts, now: now, sleep: {
                self.lock.withLock { self._looks += 1 }
                self.house.pass($0)
                try await Task.sleep(for: .milliseconds(3))      // the Goodnight beside it gets its turn
            })
            if let alertsHave { disarm.alertsHave = alertsHave }
            disarm.began()
            do {
                let waited = Date()
                let late = try await disarm.lateArm(panel)
                if iosHangs { house.pass(Date().timeIntervalSince(waited)) }      // a real wait counts for the send's limit
                let result = try await executeAlarmAction(entityID: panel, action: "disarm", isCurrent: { true },
                    read: { HaStateReading(entityID: panel, json: try await client.stateJson(panel), checkedAt: now()) },
                    send: { command in
                        await self.lock.withLock { self.beforeSend }?()
                        let preflight = now()
                        guard clock.claimed(try self.store.claimLockStepDispatch(expectedScope: "scope", operationID: operation.id, now: now(),
                                preflightEnded: preflight, monotonicAge: clock.monotonicAge), preflight: preflight, id: operation.id) == .claimed
                        else { throw WidgetNotSent() }
                        try await widgetSendClassifying({
                            do {
                                try await client.callService(domain: command.domain, service: command.service, entityId: command.entityID,
                                                             isAuthorized: { clock.inTime(id: operation.id) })
                            } catch where clock.expiredAtBoundary { throw WidgetNotSent() } catch {
                                disarm.failed(error)
                                throw error
                            }
                        }, unknown: {})
                        disarm.sent()
                        self.house.hold(false)
                    },
                    observe: {
                        disarm.saw($0)
                        let kept = try self.store.observeAlarmOperation(expectedScope: "scope", operationID: operation.id, reading: $0)
                        #expect(kept != nil, "still this card's")
                    },
                    wait: { self.house.pass(2) }, lateArm: late)
                for _ in 0..<6_000 where self.recordsLate { try? await Task.sleep(for: .milliseconds(5)) }     // never for ever
                #expect(!self.recordsLate, "Goodnight ends without waiting for the card")
                await disarm.ended(confirmed: result == .confirmed)
                return result
            } catch {
                await disarm.ended(confirmed: false)
                return nil
            }
        }

        /// The Disarm leaves only once Goodnight has read the panel after its Arm: the order the table is for (QA-305).
        func lookFirst() {
            lock.withLock {
                beforeSend = {
                    for _ in 0..<5_000 where !self.house.readAfterArm { try? await Task.sleep(for: .milliseconds(1)) }
                    #expect(self.house.readAfterArm, "Goodnight reads after its Arm")
                }
            }
        }
        func tap() { lock.withLock { card = Task { await self.disarm() } } }
        /// Until the card has looked `times` times, or a while if it never does.
        func waits(_ times: Int) async {
            for _ in 0..<2_000 where looks < times { try? await Task.sleep(for: .milliseconds(1)) }
            #expect(looks >= times, "the card waits for the Arm")
        }
        func tapped() async -> AlarmActionResult? { await lock.withLock { card }?.value }
        func settle() async {
            await alert.settle(by: house.alarmReading, home: "home", store: runs, now: house.clock().now)
            await ownAlert.settle(by: house.alarmReading, home: "home", store: ownRuns, now: house.clock().now)
        }
        var state: String? { AlarmState.fromJson(house.alarmReading.json)?.state }
    }

    /// The panel alone, with its commands taking `exit` to arm.
    private static func phone(_ exit: TimeInterval = 0, lost: Bool = false, signedIn: Bool = false) -> Phone {
        let house = House([(id: House.panel, state: "disarmed", more: #","supported_features":7"#)])
        house.exitDelay = exit
        house.signedIn = signedIn
        if lost { house.status = [armPath: 504] }
        return Phone(house)
    }

    /// Tapped at each point up to the Arm's own request: the Arm never leaves, and the Disarm is as always.
    @Test func beforeTheArmLeavesItNeverDoes() async {
        for at in 0..<5 {
            let phone = Self.phone()
            phone.house.before = {
                guard $0 == at else { return }
                #expect(await phone.disarm() == .confirmed)
            }
            let answer = await phone.goodnight()
            // Request 4 is the first reading after the Arm. This Goodnight never saw it on, so "disarmed" may be
            // from before the Arm for all it knows; the card saw it on.
            #expect(phone.house.services() == (at < 4 ? [] : [Self.arm, Self.disarm]), "at \(at)")
            #expect(answer == (at < 4 ? "Goodnight didn't finish. You disarmed the alarm, so Goodnight didn't arm it."
                                      : "You disarmed the alarm."))
            #expect(phone.state == "disarmed" && phone.notice == nil)
        }
    }

    /// While the request is on its way: the card waits for its end, then disarms.
    @Test(arguments: [0.0, 60], [false, true]) func duringTheArmsRequest(exit: TimeInterval, lost: Bool) async throws {
        let phone = Self.phone(exit, lost: lost)
        phone.house.onItsWay = { path in
            guard path == Self.armPath else { return }
            phone.tap()
            await phone.waits(3)
            #expect(phone.house.services() == [Self.arm], "it waits")
        }
        _ = await phone.goodnight()
        #expect(await phone.tapped() == .confirmed)
        #expect(phone.house.services() == [Self.arm, Self.disarm])
        #expect(phone.state == "disarmed")
        phone.house.pass(200)
        await phone.settle()
        #expect(phone.state == "disarmed" && phone.notice == nil)
        #expect(try phone.runs.check() == nil)
    }

    // MARK: - Every order

    enum Tap: String, CaseIterable { case onItsWay, afterTheReply, afterTheRun, afterAKilledRun }

    /// One Arm, one Disarm tapped after it left, and every order of the rest: its reply comes or is lost, the
    /// panel shows it at once, 3 s or 40 s later, with an exit delay or not, and the run goes on, is over or was
    /// ended by iOS. The alarm ends disarmed, or one notification says it didn't, and there is one from the
    /// moment both the card and the run are over.
    @Test(arguments: Tap.allCases, [false, true]) func everyOrderEndsDisarmedOrTold(tap: Tap, lost: Bool) async throws {
        for (behind, exit) in [(0.0, 0.0), (0, 60), (3, 0), (3, 60), (40, 0), (40, 60)] {
            let phone = Self.phone(exit, lost: lost), house = phone.house, name = Comment(rawValue: "\(tap) lost \(lost) behind \(behind) exit \(exit)")
            house.armLands = behind
            switch tap {
            case .onItsWay:
                house.onItsWay = { path in
                    guard path == Self.armPath else { return }
                    phone.tap()
                    await phone.waits(3)
                }
            case .afterTheReply:
                house.before = {
                    guard $0 == 4 else { return }
                    _ = await phone.disarm()
                }
            case .afterTheRun, .afterAKilledRun: break
            }
            if tap == .afterAKilledRun {
                // It scheduled its notice and sent its Arm; the rest never ran.
                _ = try phone.runs.begin(now: House.tap)
                await phone.alert.show(GoodnightNotice.mayNotHaveFinished, GoodnightAlert.delay)
                #expect(try phone.store.claimHearthArm("a", entityID: House.panel, target: "armed_night", since: House.tap, now: House.tap))
                try? await house.client(phone.ha).callService(domain: "alarm_control_panel", service: "alarm_arm_night", entityId: House.panel)
                house.pass(12)
            } else {
                let answer = await phone.goodnight()
                #expect(tap == .afterTheRun || !answer.contains("completed"), name)
            }
            if tap == .onItsWay { _ = await phone.tapped() }
            if tap == .afterTheRun || tap == .afterAKilledRun { _ = await phone.disarm() }
            #expect(house.services() == [Self.arm, Self.disarm], name)
            #expect(!house.isArmed || phone.notice != nil, name)
            if let at = try phone.runs.check()?.readAt { house.pass(max(0, at.timeIntervalSince(house.clock().now)) + 1) }
            await phone.settle()
            #expect(!house.isArmed || phone.notice != nil, name)
            house.pass(200)
            await phone.settle()
            #expect(house.services() == [Self.arm, Self.disarm], name)
            if tap == .afterAKilledRun {
                #expect(phone.notice == "later: Goodnight may not have finished / Check the doors and the alarm.", name)
            } else if phone.state == "disarmed" {
                #expect(phone.notice == nil, name)
            } else {
                #expect(behind > 0 && phone.notice?.hasPrefix("now: The alarm is still ") == true, name)
            }
        }
    }

    /// The panel is behind. Shown while the card reads: that is told. Later: the notification waits, as "disarmed"
    /// may still be from before the Arm, until a reading more than 60 s after it decides.
    @Test(arguments: [false, true]) func aPanelThatIsBehindConfirmsNothing(lost: Bool) async throws {
        for (behind, ends) in [(3.0, "armed"), (40, "armed"), (40, "disarmed")] {
            let phone = Self.phone(lost: lost)
            phone.house.armLands = behind
            phone.house.before = {
                guard $0 == 4 else { return }
                #expect(await phone.disarm() == .unconfirmed)
            }
            #expect(await phone.goodnight() == "Goodnight didn't finish. " + (behind == 3 ? "The alarm is still armed." : "Couldn't confirm the alarm armed."))
            #expect(phone.house.record == nil)
            let armed = "now: The alarm is still armed / Your Disarm didn't go through. Check the alarm."
            #expect(phone.notice == (behind == 3 ? armed : "later: Couldn't confirm the alarm is disarmed / Check the alarm."))
            guard behind == 40 else { continue }
            if ends == "disarmed" { phone.house.set(House.panel, "disarmed") }     // the Arm never got there
            let check = try #require(try phone.runs.check())
            #expect(check.readAt > check.sentAt.addingTimeInterval(60))
            phone.house.pass(5)
            if ends == "disarmed" {
                await phone.settle()
                #expect(phone.notice?.hasPrefix("later: ") == true, "too early to tell")
            }
            phone.house.pass(check.readAt.timeIntervalSince(phone.house.clock().now) + 1)
            await phone.settle()
            #expect(phone.notice == (ends == "armed" ? armed : nil))
        }
    }

    /// The run is over, and its notification tells of the door. The Disarm's warning has its own beside it, so the door's never leaves
    /// and alerts once (QA-443). With Safety alerts off the Disarm has none of its own: it borrows Goodnight's and gives it back.
    @Test(arguments: [true, false]) func whatTheRunToldIsntLost(alerts: Bool) async throws {
        let phone = Self.phone(), door = "now: Goodnight didn't finish / Door wasn't locked."
        phone.safetyAlerts = alerts
        phone.alertsHave = .seconds(600)     // the order is what counts here; `onlyTheEndWaitsForTheNotifications` has the app's 2 s
        let id = try #require(try phone.runs.begin(now: House.tap)).id
        #expect(try phone.store.claimHearthArm("a", entityID: House.panel, target: "armed_night", since: House.tap, now: House.tap))
        await phone.alert.show(GoodnightNotice(title: GoodnightNotice.didntFinish, body: "Door wasn't locked."), nil)
        _ = try phone.runs.end(id, check: nil, untold: "Door wasn't locked.", confirmed: true, now: House.tap)
        phone.house.set(House.panel, "armed_night")
        phone.house.pass(12)
        let borrowed = Self.couldnt + " Door wasn't locked."
        phone.house.onItsWay = {
            guard $0 == Self.disarmPath else { return }
            #expect(await phone.comes(goodnights: alerts ? door : borrowed, own: alerts ? Self.couldnt : nil), "\(phone.log) \(phone.ownLog)")
        }
        #expect(await phone.disarm() == .confirmed)
        #expect(phone.log == (alerts ? [door] : [door, borrowed, door]))
        #expect(phone.ownNotice == nil && phone.ownLog.isEmpty != alerts)
        #expect(try phone.ownRuns.check() == nil && phone.runs.check() == nil)
    }

    /// QA-443, the fault as it is: iOS takes the warning for later only once the Disarm that worked has ended. By order, not by the clock.
    @Test func aWarningTakenAfterTheDisarmEndedTellsTheDoorOnce() async throws {
        final class Held: @unchecked Sendable {
            private let lock = NSLock()
            private var (free, came) = (false, 0)
            var asked: Int { lock.withLock { came } }
            func open() { lock.withLock { free = true } }
            func pass() async {
                lock.withLock { came += 1 }
                for _ in 0..<12_000 where !lock.withLock({ free }) { try? await Task.sleep(for: .milliseconds(5)) }     // never for ever
            }
        }
        let phone = Self.phone(), held = Held(), t = House.tap
        defer { held.open() }
        let id = try #require(try phone.runs.begin(now: t)).id
        #expect(try phone.store.claimHearthArm("a", entityID: House.panel, target: "armed_night", since: t, now: t))
        _ = try phone.runs.end(id, check: nil, untold: "Door wasn't locked.", confirmed: true, now: t)
        phone.house.set(House.panel, "armed_night")
        phone.house.pass(12)
        let slow = GoodnightAlert(show: { await phone.alert.show($0, $1) }, remove: { await phone.alert.remove() },
                                  later: .init(denied: { false }, clearShown: {}, cancel: { phone.alert.later.cancel() },
                                               add: { await held.pass(); await phone.alert.later.add($0, $1) }))
        let card = CardDisarm(store: phone.store, alert: slow, runs: phone.runs, home: "home", now: { phone.house.clock().now })
        card.alertsHave = .milliseconds(20)     // used up, as by a slow iOS
        card.began()
        #expect(try await card.lateArm(House.panel) != nil)
        for _ in 0..<2_000 where held.asked == 0 { try await Task.sleep(for: .milliseconds(5)) }
        card.saw(phone.house.alarmReading)
        card.sent()
        phone.house.set(House.panel, "disarmed")
        card.saw(phone.house.alarmReading)
        await card.ended(confirmed: true)
        let door = "now: Goodnight didn't finish / Door wasn't locked."
        #expect(held.asked == 1)
        #expect(phone.log == [door], "the end tells it while iOS still holds the other")
        held.open()
        for _ in 0..<2_000 where phone.log.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(phone.log == [door, Self.couldnt + " Door wasn't locked.", "removed"], "QA-443: taken back before it came, and the door isn't told again")
    }

    /// It isn't news again long after the run: by then the door may be locked, and only the alarm is told.
    @Test(arguments: [(300.0, "now: Goodnight didn't finish / Door wasn't locked."), (7 * 3600, nil)] as [(TimeInterval, String?)])
    func whatTheRunToldIsntNewsHoursLater(later: TimeInterval, says: String?) async throws {
        let phone = Self.phone()
        phone.safetyAlerts = false      // so Goodnight's tells both
        let id = try #require(try phone.runs.begin(now: House.tap)).id
        #expect(try phone.store.claimHearthArm("a", entityID: House.panel, target: "armed_night", since: House.tap, now: House.tap))
        _ = try phone.runs.end(id, check: nil, untold: "Door wasn't locked.", confirmed: true, now: House.tap)
        phone.house.set(House.panel, "armed_night")
        phone.house.ignored = [House.panel]
        phone.house.pass(12)
        _ = await phone.disarm()
        #expect(phone.notice == "now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. Door wasn't locked.")
        phone.house.pass(later)
        phone.house.set(House.panel, "disarmed")
        await phone.alert.settle(by: phone.house.alarmReading, home: "home", store: phone.runs, now: phone.house.clock().now)
        #expect(phone.notice == says)
    }

    /// One tap, one Disarm (F-63), whatever the panel shows after it, and none after a pause: paused before it
    /// goes, it never does; after it, someone's own Arm stands.
    @Test(arguments: ["armed_night", "arming", "armed_home", "armed_away"], [0.0, 60])
    func aDisarmIsNeverSentAgain(state: String, pause: TimeInterval) async throws {
        for beforeIt in [false, true] {
            let phone = Self.phone()
            #expect(try phone.store.claimHearthArm("a", entityID: House.panel, target: "armed_night", since: House.tap, now: House.tap))
            try phone.store.endHearthArm("a", .unknown)
            let read = "/api/states/" + House.panel
            let once = Once()
            phone.house.onItsWay = {
                guard $0 == (beforeIt ? read : Self.disarmPath), once.first() else { return }
                phone.house.set(House.panel, state)
                phone.house.pass(pause)
            }
            _ = await phone.disarm()
            #expect(phone.house.services() == (beforeIt && pause > 0 ? [] : [Self.disarm]))
            if !beforeIt || pause > 0 { #expect(phone.state == state) }
        }
    }
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func first() -> Bool { lock.withLock { defer { done = true }; return !done } }
    }

    /// Goodnight saw it arming, and then the card disarmed it: that reading is no Arm that came later.
    @Test func anArmSeenBeforeTheDisarmIsOver() async throws {
        let phone = Self.phone(60)
        phone.house.before = {
            guard $0 == 5 else { return }        // its second reading after the Arm
            #expect(await phone.disarm() == .confirmed)
        }
        #expect(await phone.goodnight() == "You disarmed the alarm.")
        #expect(phone.state == "disarmed" && phone.notice == nil)
        #expect(try phone.runs.check() == nil)
    }

    /// Sent, and nothing can be read after it: what it read before says nothing about how it ended.
    @Test func aDisarmNothingReadableConfirmsSaysSo() async {
        let phone = Self.phone(60)
        _ = await phone.goodnight()
        phone.house.onItsWay = { if $0 == Self.disarmPath { phone.house.status = ["/api/states/" + House.panel: 502] } }
        #expect(await phone.disarm() == nil)
        #expect(phone.notice == "later: Couldn't confirm the alarm is disarmed / Check the alarm.")
    }

    /// Its own reply is lost: the readings after it decide, and it isn't sent again.
    @Test(arguments: [false, true]) func aDisarmWithoutAReplyIsRead(works: Bool) async {
        let phone = Self.phone()
        _ = await phone.goodnight()
        phone.house.status = [Self.disarmPath: 504]
        // It got there, or it never did.
        phone.house.onItsWay = { if $0 == Self.disarmPath { phone.house.set(House.panel, works ? "disarmed" : "armed_night") } }
        #expect(await phone.disarm() == (works ? .confirmed : .unconfirmed))
        #expect(phone.house.services() == [Self.arm, Self.disarm])
        #expect(phone.notice == (works ? nil : "now: The alarm is still armed / Your Disarm didn't go through. Check the alarm."))
    }

    /// It worked, was answered 401, and nothing can be read after it: the reading from before the Disarm says
    /// nothing about it (QA-193).
    @Test(arguments: [401, 400], [false, true]) func aDisarmAnswered401ThatNothingCanConfirm(status: Int, signedIn: Bool) async {
        let phone = Self.phone(signedIn: signedIn)
        _ = await phone.goodnight()
        phone.house.status = [Self.disarmPath: status]
        phone.house.onItsWay = {
            guard $0 == Self.disarmPath else { return }
            phone.house.set(House.panel, status == 401 ? "disarmed" : "armed_night")
            phone.house.status = ["/api/states/" + House.panel: 502]
        }
        #expect(await phone.disarm() != .confirmed)
        #expect(phone.house.services() == [Self.arm, Self.disarm], "sent once")
        // Any other 4xx is a refusal: it is on, as last read.
        #expect(phone.notice == (status == 401 ? "later: Couldn't confirm the alarm is disarmed / Check the alarm."
            : "now: The alarm is still armed / Your Disarm didn't go through. Check the alarm."))
    }

    /// In the exit delay, with the run over: the Disarm is as always, and Goodnight's notice goes with it.
    @Test func duringTheExitDelay() async throws {
        let phone = Self.phone(60)
        #expect(await phone.goodnight() == "Alarm is arming.")
        #expect(phone.notice == "later: Couldn't confirm the alarm armed / Check the alarm.")
        #expect(await phone.disarm() == .confirmed)
        #expect(phone.house.services() == [Self.arm, Self.disarm] && phone.looks == 0)
        phone.house.pass(200)
        #expect(phone.state == "disarmed" && phone.notice == nil)
        #expect(try phone.runs.check() == nil)
    }

    /// The panel doesn't take the Disarm: one notification that says how it reads.
    @Test(arguments: [("armed_night", "The alarm is still armed / Your Disarm didn't go through. Check the alarm."),
                      ("arming", "The alarm is still arming / Your Disarm didn't go through. Check the alarm."),
                      ("triggered", "The alarm is going off / Your Disarm didn't go through."),
                      ("unavailable", "Couldn't confirm the alarm is disarmed / Check the alarm.")])
    func aDisarmThatFailsIsToldOnce(state: String, words: String) async throws {
        let phone = Self.phone(60)
        phone.house.status = [Self.disarmPath: 400]
        phone.house.onItsWay = { path in
            guard path == Self.armPath else { return }
            phone.tap()
            await phone.waits(3)
            phone.house.set(House.panel, state)
        }
        _ = await phone.goodnight()
        #expect(await phone.tapped() == .unconfirmed)
        let disarms = phone.house.services().filter { $0 == Self.disarm }.count
        #expect(disarms == 1)
        #expect(phone.house.services().filter { $0 == Self.arm }.count == 1)
        phone.house.pass(100)
        #expect(phone.notice?.hasSuffix(": " + words) == true, "\(phone.log)")
        // One found off later was disarmed after all.
        guard state == "unavailable", try phone.runs.check() != nil else { return }
        phone.house.set(House.panel, "disarmed")
        await phone.settle()
        #expect(phone.notice == nil)
    }

    /// iOS ends the card before it can say how it went: the notification was already with the system, and a
    /// later reading decides it. One from before the Disarm went proves nothing.
    @Test(arguments: [("disarmed", nil), ("armed_night", "now: The alarm is still armed / Your Disarm didn't go through. Check the alarm.")])
    func aCardEndedMidwayIsStillTold(ends: String, notice: String?) async throws {
        let phone = Self.phone(60)
        _ = await phone.goodnight()
        await phone.alert.disarmBegan(store: phone.runs, now: phone.house.clock().now).show()
        let waiting = "later: Couldn't confirm the alarm is disarmed / Check the alarm."
        #expect(phone.notice == waiting)
        phone.house.set(House.panel, "disarmed")
        await phone.settle()
        #expect(phone.notice == waiting, "nothing was sent yet")
        phone.house.set(House.panel, ends)
        await phone.settle()
        #expect(phone.notice == waiting)
        phone.house.pass(130)
        await phone.settle()
        #expect(phone.notice == notice)
        #expect(try (phone.runs.check() == nil) == (ends == "disarmed"), "still on, it is watched until it is off")
        phone.house.set(House.panel, "disarmed")
        phone.house.pass(1)
        await phone.settle()
        #expect(phone.notice == nil)
        #expect(try phone.runs.check() == nil)
        #expect(try phone.runs.endings().allSatisfy { $0.value == 0 })
    }

    /// The run ends while the card's Disarm is still going: its notification is there before the run is over.
    @Test func aRunThatEndsDuringTheDisarmLeavesTheNotice() async throws {
        for exit in [0.0, 60] {
            let phone = Self.phone(exit)
            let clock = phone.house.clock()
            _ = await phone.alert.covering(clock, home: "home", store: phone.runs, steps: ["the alarm"]) { ours, _ in
                let result = await phone.house.run(ha: phone.ha, clock: clock, ours: ours, arms: phone.store)
                await phone.alert.disarmBegan(store: phone.runs, now: clock.now).show()
                return result
            }
            #expect(phone.notice == "later: Couldn't confirm the alarm is disarmed / Check the alarm.")
            #expect(phone.log.count == 2, "never taken away in between")
            await phone.alert.disarmEnded(.off(clock.now), after: nil, store: phone.runs, now: clock.now)
            #expect(phone.notice == nil)
        }
    }

    // MARK: - No Arm on its way

    private func requests(_ phone: Phone) async -> [String] {
        let before = phone.house.paths.count
        #expect(await phone.disarm() == .confirmed)
        #expect(phone.looks == 0 && phone.log.isEmpty)
        return Array(phone.house.paths.dropFirst(before))
    }

    /// As before Goodnight had any part in it: off already, one reading; armed, one Disarm and one reading.
    @Test func withoutAGoodnightItIsAsAlways() async {
        let read = "/api/states/" + House.panel
        #expect(await requests(Self.phone()) == [read])
        let armed = Self.phone()
        armed.house.set(House.panel, "armed_away")
        #expect(await requests(armed) == [read, Self.disarmPath, read])
        let refused = Self.phone()
        refused.house.set(House.panel, "armed_away")
        refused.house.status = [Self.disarmPath: 400]
        #expect(await refused.disarm() == nil && refused.log.isEmpty)
        #expect(refused.house.services() == [Self.disarm])
    }

    /// From 60 s on, or with the clock moved back, an Arm no longer changes anything.
    @Test(arguments: [60.0, 3_600, -5, -86_400]) func anOldRecordIsIgnored(age: TimeInterval) async throws {
        let phone = Self.phone()
        #expect(try phone.store.claimHearthArm("old", entityID: House.panel, target: "armed_night", since: House.tap, now: House.tap.addingTimeInterval(-age)))
        #expect(await requests(phone) == ["/api/states/" + House.panel])
    }

    /// Home Assistant refused the Arm: it can't arm the panel any more.
    @Test func aRefusedArmChangesNothing() async throws {
        let phone = Self.phone()
        #expect(try phone.store.claimHearthArm("a", entityID: House.panel, target: "armed_night", since: House.tap, now: House.tap))
        try phone.store.endHearthArm("a", .refused)
        #expect(await requests(phone) == ["/api/states/" + House.panel])
    }

    /// The same when the card was already waiting for it.
    @Test func anArmRefusedWhileTheCardWaitsChangesNothing() async {
        let phone = Self.phone()
        phone.house.status = [Self.armPath: 400]
        phone.house.onItsWay = { path in
            guard path == Self.armPath else { return }
            phone.tap()
            await phone.waits(3)
        }
        _ = await phone.goodnight()
        #expect(await phone.tapped() == .confirmed)
        #expect(!phone.house.paths.contains(Self.disarmPath))
        #expect(phone.state == "disarmed" && phone.notice == nil)
    }

    /// Read off, then on, then off within the 60 s: the Arm has been there, so it is over.
    @Test func anArmShownAfterTheDisarmAndThenOffIsOver() async throws {
        let states = Readings(["disarmed", "arming", "disarmed", "armed_night"])
        let result = try await executeAlarmAction(entityID: House.panel, action: "disarm", isCurrent: { true }, read: {
            HaStateReading(entityID: House.panel, json: #"{"entity_id":"\#(House.panel)","state":"\#(states.next())"}"#, checkedAt: House.tap)
        }, send: { _ in }, wait: {}, lateArm: LateArm(mayLand: { true }))
        #expect(result == .confirmed && states.left == 1)
    }
    private final class Readings: @unchecked Sendable {
        private let lock = NSLock()
        private var states: [String]
        init(_ states: [String]) { self.states = states }
        func next() -> String { lock.withLock { states.count > 1 ? states.removeFirst() : states[0] } }
        var left: Int { lock.withLock { states.count } }
    }

    /// Left by a run iOS ended: it holds nothing up after 10 s, and still counts until its 60 s are over.
    @Test(arguments: [10.0, 59]) func anArmOfAKilledRunStillCounts(age: TimeInterval) async throws {
        let phone = Self.phone()
        #expect(try phone.store.claimHearthArm("old", entityID: House.panel, target: "armed_night", since: House.tap, now: House.tap.addingTimeInterval(-age)))
        #expect(await phone.disarm() == (age == 59 ? .confirmed : .unconfirmed))
        #expect(phone.looks == 0 && phone.house.services() == [Self.disarm])
        #expect(phone.notice == (age == 59 ? nil : "later: Couldn't confirm the alarm is disarmed / Check the alarm."))
    }

    /// Its end is never written: the Disarm goes 10 s after the Arm left, also if the clock is set back a little. Set back an
    /// hour, no tap's age can be told and nothing may be sent (F-61): then it's told, and never called disarmed.
    @Test(arguments: [(1.0, 0.0), (1, -3_600), (0, -1)]) func anArmThatNeverEndsIsNotWaitedForLonger(age: TimeInterval, jump: TimeInterval) async throws {
        let phone = Self.phone()
        #expect(try phone.store.claimHearthArm("lost", entityID: House.panel, target: "armed_night", since: House.tap, now: House.tap.addingTimeInterval(-age)))
        phone.tap()
        await phone.waits(5)
        phone.house.pass(wall: jump, continuous: 0)
        let result = await phone.tapped()
        #expect(phone.looks <= 40)
        guard jump > -3_600 else {
            #expect(result == nil && phone.house.services().isEmpty)
            #expect(phone.notice == "later: Couldn't confirm the alarm is disarmed / Check the alarm.")
            return
        }
        #expect(result == .unconfirmed)
        #expect(phone.house.services() == [Self.disarm], "sent though it reads disarmed")
        #expect(try #require(phone.house.commands.first).at <= 10.5)
    }

    // MARK: - After it was told

    /// "The alarm is still armed" goes once a later reading finds the alarm off, told by the card, by the run's
    /// end or by a reading. One from before it was told proves nothing.
    @Test(arguments: [When.aLaterStep, .afterTheRun]) func aLaterReadingTakesStillArmedAway(when: When) async throws {
        let phone = try await Self.told(when)
        #expect(phone.notice?.hasPrefix("now: The alarm is still armed / ") == true)
        let told = phone.log.count
        await phone.settle()
        phone.house.pass(700)
        await phone.settle()
        #expect(phone.log.count == told, "still on: said once")
        var early = phone.house.alarmReading
        early = HaStateReading(entityID: early.entityID, json: early.json.replacingOccurrences(of: "armed_night", with: "disarmed"), checkedAt: House.tap)
        await phone.alert.settle(by: early, home: "home", store: phone.runs, now: phone.house.clock().now)
        #expect(phone.log.count == told)
        phone.house.set(House.panel, "disarmed")
        await phone.settle()
        #expect(phone.log.dropFirst(told) == ["removed"])
        #expect(try phone.runs.check() == nil)
    }

    /// A Disarm that failed, told.
    private static func told(_ when: When) async throws -> Phone {
        let house = House([(id: House.panel, state: "disarmed", more: #","supported_features":7"#),
                           (id: House.garage, state: "open", more: #","device_class":"garage""#)])
        if when != .afterTheRun { house.ignored = [House.garage] }
        let phone = Phone(house, garage: House.garage), once = Once()
        house.onItsWay = {
            guard when != .afterTheRun, $0 == "/api/states", house.services().contains(Self.arm), once.first() else { return }
            house.ignored = [House.garage, House.panel]
            _ = await phone.disarm()
            house.set(House.garage, "closed")
        }
        _ = await phone.goodnight()
        if when == .afterTheRun { house.ignored = [House.panel]; _ = await phone.disarm() }
        return phone
    }

    /// Armed another way than Goodnight's Arm and than before the Disarm: someone armed it since, so the Disarm
    /// isn't said to have failed.
    @Test(arguments: [("armed_away", "The alarm is armed / Check the alarm."),
                      ("armed_night", "The alarm is still armed / Your Disarm didn't go through. Check the alarm."),
                      ("arming", "The alarm is still arming / Your Disarm didn't go through. Check the alarm."),
                      ("triggered", "The alarm is going off / Your Disarm didn't go through.")])
    func someoneElsesArmIsNotAFailedDisarm(state: String, words: String) async throws {
        let phone = Self.phone()
        #expect(try phone.store.claimHearthArm("a", entityID: House.panel, target: "armed_night", since: House.tap, now: House.tap))
        try phone.store.endHearthArm("a", .accepted)
        phone.house.onItsWay = { if $0 == Self.disarmPath { phone.house.set(House.panel, state) } }
        #expect(await phone.disarm() == .unconfirmed)
        #expect(phone.notice == "now: " + words)
        // Away already before the Disarm: that is what it didn't change.
        let on = GoodnightDisarm.on("armed_away", before: "armed_away", at: House.tap)
        #expect(on.notice(target: "armed_night").title == "The alarm is still armed")
    }

    /// Goodnight itself never saw it on, and the card did: what the card confirmed is the answer.
    @Test func whatTheCardConfirmedIsTheAnswer() async {
        let phone = Self.phone()
        phone.house.before = {
            guard $0 == 4 else { return }
            #expect(await phone.disarm() == .confirmed)
        }
        #expect(await phone.goodnight() == "You disarmed the alarm.")
        #expect(phone.notice == nil && phone.house.record == nil)
    }

    // MARK: - A 401 (QA-193)

    /// The Arm was answered 401: it may have begun, so it can still land. The Disarm is sent, once, and an early
    /// "disarmed" confirms nothing.
    @Test(arguments: [false, true]) func anArmAnswered401MayStillLand(lands: Bool) async throws {
        let phone = Self.phone()
        phone.house.status = [Self.armPath: 401]
        phone.house.before = {
            guard $0 == 4 else { return }
            #expect(await phone.disarm() == .unconfirmed)
        }
        #expect(await phone.goodnight() == "Goodnight didn't finish. Couldn't confirm the alarm armed.")
        #expect(phone.house.services() == [Self.arm, Self.disarm])
        #expect(phone.notice == "later: Couldn't confirm the alarm is disarmed / Check the alarm.")
        if lands { phone.house.set(House.panel, "armed_night") }
        phone.house.pass(100)
        await phone.settle()
        #expect(phone.notice == (lands ? "now: The alarm is still armed / Your Disarm didn't go through. Check the alarm." : nil))
        #expect(phone.house.services() == [Self.arm, Self.disarm])
    }

    /// Every step answered 401 goes once, and a reading settles it, with a pasted token as with a
    /// sign-in, also one that can't be renewed just then.
    @Test(arguments: [("cover/close_cover", House.garage, "closed", "No answer from the garage."), ("lock/lock", House.door, "locked", "No answer from the lock."),
                      ("light/turn_off", "light.test_lamp", "off", "Lights weren't turned off."),
                      ("alarm_control_panel/alarm_arm_night", House.panel, "armed_night", "Couldn't confirm the alarm armed.")], [(false, true), (true, true), (true, false)])
    func aStepAnswered401IsRead(step: (service: String, id: String, done: String, words: String), signIn: (signedIn: Bool, renews: Bool)) async {
        let signedIn = signIn.signedIn
        for works in [true, false] {
            let house = House(House.usual.filter { $0.id != "light.test_spot" }), path = "/api/services/" + step.service
            house.signedIn = signedIn
            house.renewalUnavailable = !signIn.renews
            house.status = [path: 401]
            if works { house.onItsWay = { if $0 == path { house.set(step.id, step.done) } } }
            let result = await house.run()
            #expect(house.paths.filter { $0 == path }.count == 1)
            #expect(result.summary == (works ? "Goodnight completed successfully." : "Goodnight didn't finish. " + step.words))
        }
        // A sign-in that is really refused still says so.
        let house = House()
        house.signedIn = signedIn
        house.renewalRefused = true
        house.status = ["/api/states/" + House.panel: 401]
        await #expect { try await house.client(house.haConfig()).stateJson(House.panel) } throws: {
            ($0 as? HaError)?.message == (signedIn ? "Signed out: sign in again" : "Sign-in rejected: check the token")
        }
    }

    /// The card's Disarm lands just after Goodnight's last look: it looks again.
    @Test func aDisarmStillOnItsWayIsWaitedFor() async {
        final class Taps: @unchecked Sendable { var reads = 0 }
        let house = House([(id: House.panel, state: "armed_home", more: #","supported_features":7"#)]), taps = Taps()
        house.onItsWay = {
            guard $0 == "/api/states/" + House.panel else { return }
            taps.reads += 1
            if taps.reads == 2 { house.set(House.panel, "disarmed") }
        }
        let result = await house.run(ha: house.haConfig(garage: nil, lock: ""),
                                     commanded: { _, _ in taps.reads > 0 ? PersonCommand(action: "disarm", at: House.tap) : nil })
        #expect(result.summary == "Goodnight didn't finish. The alarm isn't armed.")
        #expect(taps.reads == 3 && house.services().isEmpty)
    }

    /// The last looks tell nothing. Off when the run began and nothing sent: the Disarm is the reason, as always.
    /// Going off a moment ago is not going off now.
    @Test(arguments: [("disarmed", 0, "You disarmed the alarm, so Goodnight didn't arm it."),
                      ("triggered", 2, "Couldn't confirm the alarm armed.")])
    func anAlarmThatCantBeReadAnyMore(start: String, reads: Int, words: String) async {
        final class Count: @unchecked Sendable { var reads = 0 }
        let house = House([(id: House.panel, state: start, more: #","supported_features":7"#)]), count = Count()
        let read = "/api/states/" + House.panel
        if reads == 0 { house.status = [read: 502] }
        house.onItsWay = {
            guard $0 == read else { return }
            count.reads += 1
            if count.reads == reads { house.status = [read: 502] }
        }
        let result = await house.run(ha: house.haConfig(garage: nil, lock: ""),
                                     commanded: { _, _ in reads == 0 || count.reads > 0 ? PersonCommand(action: "disarm", at: House.tap) : nil })
        #expect(result.summary == "Goodnight didn't finish. " + words)
        #expect(count.reads == reads + (reads == 0 ? 3 : 2) && house.services().isEmpty)
    }

    /// Its own Arm, read on, then off after the person's Disarm: off is the answer, also when nothing can be read after it.
    @Test func offIsKeptWhenNothingCanBeReadAfterIt() async {
        final class Count: @unchecked Sendable { var reads = 0 }
        let house = House([(id: House.panel, state: "disarmed", more: #","supported_features":7"#)]), count = Count()
        house.exitDelay = 60
        let read = "/api/states/" + House.panel
        house.onItsWay = {
            guard $0 == read, house.services() == [Self.arm] else { return }
            count.reads += 1
            if count.reads == 1 { house.set(House.panel, "disarmed") }      // it answered "arming"
            if count.reads == 2 { house.status = [read: 502] }
        }
        let result = await house.run(ha: house.haConfig(garage: nil, lock: ""),
                                     commanded: { _, _ in count.reads > 0 ? PersonCommand(action: "disarm", at: House.tap) : nil })
        #expect(result.summary == "Goodnight didn't finish. The alarm isn't armed.")
        #expect(count.reads > 2 && house.services() == [Self.arm])
    }

    /// Arming from the person's own Arm, which has its own answer, until they tap Disarm and it fails: that is told.
    @Test(arguments: [false, true]) func aDisarmAfterTheirOwnArmIsTold(disarms: Bool) async {
        let house = House([(id: House.panel, state: "arming", more: #","supported_features":7"#)])
        let result = await house.run(ha: house.haConfig(garage: nil, lock: ""), commanded: { _, since in
            if disarms, house.elapsed > 2 { return PersonCommand(action: "disarm", at: House.tap.addingTimeInterval(2)) }
            let theirs = House.tap.addingTimeInterval(-20)
            return since <= theirs ? PersonCommand(action: "arm_night", at: theirs) : nil
        })
        #expect((result.arm != nil) == disarms)
        #expect(house.services().isEmpty)
    }

    /// Off when the run began and disarmed by the person; then someone else arms it and it goes off: that is said.
    @Test func anAlarmGoingOffAfterTheirDisarmIsSaid() async {
        let house = House([(id: House.panel, state: "disarmed", more: #","supported_features":7"#)])
        house.before = { if $0 == 1 { house.set(House.panel, "triggered") } }      // after the run's first reading
        let result = await house.run(ha: house.haConfig(garage: nil, lock: ""),
                                     commanded: { _, _ in PersonCommand(action: "disarm", at: House.tap) })
        #expect(result.summary == "Goodnight didn't finish. The alarm is going off, so Goodnight didn't change it.")
        #expect(house.services().isEmpty)
    }

    // MARK: - No Goodnight (QA-224)

    /// On from before, no Goodnight near: the Disarm has a notification of its own.
    private static func armed(_ state: String = "armed_away") -> Phone {
        let phone = phone()
        phone.house.set(House.panel, state)
        return phone
    }
    private static let couldnt = "later: Couldn't confirm the alarm is disarmed / Check the alarm."
    private static let stillArmed = "now: The alarm is still armed / Your Disarm didn't go through. Check the alarm."

    @Test func aDisarmThatWorksLeavesNothing() async throws {
        let phone = Self.armed()
        phone.house.onItsWay = {
            guard $0 == Self.disarmPath else { return }
            #expect(phone.isAsked(phone.ownRuns), "on record before it leaves")
            #expect(await phone.comes(own: Self.couldnt), "and with the system while it is on its way: \(phone.ownLog)")
        }
        #expect(await phone.disarm() == .confirmed)
        #expect(phone.ownLog == [Self.couldnt, "removed"] && phone.log.isEmpty)
        #expect(try phone.ownRuns.check() == nil)
    }

    /// Still on: told now, and gone once it is read off.
    @Test(arguments: [("armed_away", stillArmed), ("triggered", "now: The alarm is going off / Your Disarm didn't go through.")])
    func aDisarmThatFailsIsTold(state: String, notice: String) async throws {
        let phone = Self.armed(state)
        phone.house.ignored = [House.panel]
        _ = await phone.disarm()
        #expect(phone.ownNotice == notice && phone.log.isEmpty)
        phone.house.pass(5)
        phone.house.set(House.panel, "disarmed")
        await phone.settle()
        #expect(phone.ownNotice == nil)
    }

    /// iOS ends Hearth before the card could say it: the notification is with the system, and a later reading decides.
    @Test(arguments: [("disarmed", nil), ("armed_away", stillArmed), ("armed_night", "now: The alarm is armed / Check the alarm.")])
    func aCardEndedMidwayIsTold(ends: String, notice: String?) async throws {
        let phone = Self.armed()
        let now = phone.house.clock().now
        let card = CardDisarm(store: phone.store, alert: phone.alert, runs: phone.runs, home: "home",
                              alone: .init(entityID: House.panel, alert: phone.ownAlert, runs: phone.ownRuns), now: { now })
        card.began()
        #expect(try await card.lateArm(House.panel) == nil)
        card.saw(phone.house.alarmReading)
        card.sent()                 // and nothing after it: `ended` never comes
        #expect(await phone.comes(own: Self.couldnt))
        phone.house.pass(100)
        phone.house.set(House.panel, ends)
        await phone.settle()
        #expect(phone.ownNotice == notice)
    }

    /// iOS ends Hearth while the Disarm's request is on its way, so no send is on record: any reading after the tap that
    /// finds the alarm off says that it worked (QA-409). One from before the tap says nothing.
    @Test(arguments: [(-1.0, false), (5, true), (100, true)]) func oneThatWorkedIsNotToldWithNoSendOnRecord(after: TimeInterval, over: Bool) async throws {
        let phone = Self.armed()
        let now = phone.house.clock().now
        let card = CardDisarm(store: phone.store, alert: phone.alert, runs: phone.runs, home: "home",
                              alone: .init(entityID: House.panel, alert: phone.ownAlert, runs: phone.ownRuns), now: { now })
        card.began()
        #expect(try await card.lateArm(House.panel) == nil)
        card.saw(phone.house.alarmReading)      // and nothing after it: neither `sent` nor `ended` comes
        for _ in 0..<400 where phone.ownNotice == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(phone.ownNotice == Self.couldnt)
        phone.house.set(House.panel, "disarmed")
        let off = HaStateReading(entityID: House.panel, json: phone.house.alarmReading.json, checkedAt: now.addingTimeInterval(after))
        await phone.ownAlert.settle(by: off, home: "home", store: phone.ownRuns, now: now.addingTimeInterval(max(after, 1)))
        #expect(phone.ownNotice == (over ? nil : Self.couldnt))
        #expect(try (phone.ownRuns.check() == nil) == over)
    }

    /// iOS ends Hearth while the Disarm still waits for Hearth's own Arm, so its check doesn't know of that Arm yet. "Disarmed" is
    /// then from before the Arm: Hearth takes no reading of the alarm while the Disarm is pending, 90 s, and by then the Arm has landed.
    @Test(arguments: [("armed_night", "now: The alarm is armed / Check the alarm."), ("disarmed", nil)])
    func endedWhileItWaitsForHearthsArmAnEarlyDisarmedTakesNothingAway(later: String, notice: String?) async throws {
        let phone = Self.phone(), tap = phone.house.clock().now
        #expect(try phone.store.claimHearthArm("a", entityID: House.panel, target: "armed_night", since: tap, now: tap))
        _ = try #require(try phone.store.beginAlarmOperation(expectedScope: "scope", expectedRevision: phone.store.snapshot().alarmRevision,
                                                             entityID: House.panel, action: "disarm", now: tap))
        let card = CardDisarm(store: phone.store, alert: phone.alert, runs: phone.runs, home: "home",
                              alone: .init(entityID: House.panel, alert: phone.ownAlert, runs: phone.ownRuns), now: { tap }, sleep: { _ in throw CancellationError() })
        card.began()
        await #expect(throws: CancellationError.self) { _ = try await card.lateArm(House.panel) }     // and nothing after it
        #expect(await phone.comes(own: Self.couldnt))

        /// As `AlarmLiveSnapshot.fetch` does it.
        func reads(_ state: String, at age: TimeInterval) async throws {
            let now = tap.addingTimeInterval(age)
            let context = try phone.store.expireAlarmOperation(now: now)
            let json = #"{"entity_id":"\#(House.panel)","state":"\#(state)","attributes":{}}"#
            let merged = try #require(try phone.store.merge([House.panel: HaStateReading(entityID: House.panel, json: json, checkedAt: now)],
                                                            expectedScope: "scope", expectedAlarmRevision: context.alarmRevision, checkedAt: now))
            await phone.ownAlert.settle(by: merged.readings[House.panel], home: "home", store: phone.ownRuns, now: now)
        }
        for age in [1.0, 5, 30, 59, 89] {
            try await reads("disarmed", at: age)
            #expect(try phone.ownNotice == Self.couldnt && phone.ownRuns.check() != nil, "\(age) s after the tap")
        }
        try await reads(later, at: 100)
        #expect(phone.ownNotice == notice, "\(phone.ownLog)")
    }

    /// After an Arm of Hearth's own that may still land, "disarmed" can be from before it: that check waits as before.
    @Test func afterAnArmOfHearthsAnEarlyDisarmedStillSaysNothing() throws {
        let t = House.tap
        let arm = GoodnightArm(entityID: House.panel, target: "armed_night", sentAt: t)
        let check = GoodnightArmCheck(arm, home: "home", untold: nil, now: t).disarming(.asked, now: t.addingTimeInterval(1))
        let off = HaStateReading(entityID: House.panel, json: #"{"entity_id":"\#(House.panel)","state":"disarmed","attributes":{}}"#, checkedAt: t.addingTimeInterval(5))
        #expect(check.settled(by: off, home: "home", now: t.addingTimeInterval(5)) == .waiting)
    }

    /// A Goodnight iOS ended midway says what to check, not that the Disarm failed: both are told.
    @Test func afterAGoodnightIosEndedBothAreTold() async throws {
        let phone = Self.armed("armed_night")
        _ = try phone.runs.begin(now: House.tap)
        await phone.alert.show(GoodnightNotice.mayNotHaveFinished, GoodnightAlert.delay)
        phone.house.pass(40)
        phone.house.ignored = [House.panel]
        _ = await phone.disarm()
        #expect(phone.ownNotice == Self.stillArmed)
        #expect(phone.notice == "later: Goodnight may not have finished / Check the doors and the alarm.")
    }

    /// The Safety alerts switch decides about this notification. The card says it either way.
    @Test(arguments: [false, true]) func itFollowsTheSafetyAlertsSwitch(on: Bool) async throws {
        let phone = Self.armed()
        phone.safetyAlerts = on
        phone.house.ignored = [House.panel]
        #expect(await phone.disarm() == .unconfirmed)
        #expect(phone.ownNotice == (on ? Self.stillArmed : nil) && phone.ownLog.isEmpty != on)
        #expect(try (phone.ownRuns.check() != nil) == on)
        let id = try #require(try phone.store.snapshot().alarmOperation?.id)
        _ = try phone.store.finishAlarmOperation(expectedScope: "scope", operationID: id, error: "Couldn't confirm · Refresh to check")
        let card = alarmStoredSnapshot(try phone.store.snapshot(), now: phone.house.clock().now)
        #expect(card.commandFeedback == "Didn't disarm" && card.alarmKeyTitle(for: "disarm") == AlarmKeyText.tryAgain)
    }

    /// Switched off during the Disarm, or before a later reading finds it still on: nothing more comes.
    @Test(arguments: [false, true], [false, true]) func switchedOffLaterItIsOver(during: Bool, slow: Bool) async throws {
        let phone = Self.armed()
        phone.house.ignored = [House.panel]
        phone.iosIsSlow = slow
        phone.house.onItsWay = {
            guard $0 == Self.disarmPath else { return }
            if during { await phone.ownAlert.superseded(store: phone.ownRuns, now: phone.house.clock().now) }
            else { phone.house.status = ["/api/states/" + House.panel: 502] }       // not known at its end
        }
        _ = await phone.disarm()
        if !during { await phone.ownAlert.superseded(store: phone.ownRuns, now: phone.house.clock().now) }
        try await phone.iosTakesThem()
        #expect(phone.ownNotice == nil, "\(phone.ownLog)")
        phone.house.status = [:]
        phone.house.pass(120)
        await phone.settle()
        #expect(try phone.ownNotice == nil && phone.ownRuns.check() == nil)
    }

    /// Goodnight's own notification doesn't depend on it.
    @Test func goodnightsStaysWithTheSwitchOff() async {
        let phone = Self.phone(60)
        phone.safetyAlerts = false
        _ = await phone.goodnight()
        phone.house.ignored = [House.panel]
        _ = await phone.disarm()
        #expect(phone.notice == "now: The alarm is still arming / Your Disarm didn't go through. Check the alarm." && phone.ownLog.isEmpty)
    }

    private static let failed = "The alarm is still armed / Your Disarm didn't go through. Check the alarm."

    /// iOS ended a Goodnight shortly before the tap, or during the Disarm, and its end never comes: the Disarm's own
    /// notification is there all along, whichever way the Disarm goes.
    @Test(arguments: [0.0, 5, 29, 40], [false, true]) func aGoodnightIosEndsNeverHidesIt(age: TimeInterval, during: Bool) async throws {
        for ends in [Ends.fails, .noAnswer, .works] {
            let phone = Self.armed()
            let id = try #require(try phone.runs.begin(now: House.tap)).id
            phone.house.pass(age)
            if ends == .fails { phone.house.ignored = [House.panel] }
            phone.house.onItsWay = {
                guard $0 == Self.disarmPath else { return }
                #expect(phone.isAsked(phone.ownRuns), "on record before it leaves")
                #expect(await phone.comes(own: Self.couldnt), "and with the system while it is on its way: \(phone.ownLog)")
                if during { _ = try? phone.runs.heard(id, now: phone.house.clock().now) }
                if ends == .noAnswer { phone.house.status = ["/api/states/" + House.panel: 502] }
            }
            _ = await phone.disarm()
            switch ends {
            case .fails: #expect(phone.ownNotice?.hasSuffix(": " + Self.failed) == true, "\(phone.ownLog)")
            case .noAnswer: #expect(phone.ownNotice == Self.couldnt)
            default: #expect(phone.ownNotice == nil)
            }
            #expect(phone.house.services() == [Self.disarm] && phone.log.isEmpty)
        }
    }

    /// A Goodnight that ends without an Arm to watch says nothing about the Disarm. One that has it takes it over.
    @Test(arguments: [false, true]) func onlyAnEndThatTellsItTakesItAway(tells: Bool) async throws {
        let phone = Self.armed("armed_night"), clock = phone.house.clock()
        phone.house.ignored = [House.panel]
        _ = await phone.alert.covering(clock, home: "home", store: phone.runs, steps: []) { _, _ in
            _ = await phone.disarm()
            #expect(phone.ownNotice == "later: " + Self.failed, "iOS may still end this run")
            return GoodnightResult(garages: [], lights: .done, lock: .done, alarm: .noAnswer,
                                   arm: tells ? GoodnightArm(entityID: House.panel, target: "armed_night", sentAt: House.tap) : nil)
        }
        #expect(phone.ownNotice == (tells ? nil : "later: " + Self.failed))
        #expect(phone.log.contains("now: " + Self.failed) == tells)
        #expect(try (phone.ownRuns.check() == nil) == tells)
    }

    /// With Goodnight's notification already waiting to tell it, in the exit delay or once its Arm can't land any more:
    /// never two at a time.
    @Test(arguments: [0.0, 70]) func whileGoodnightTellsItItHasNoneOfItsOwn(later: TimeInterval) async throws {
        let phone = Self.phone(60)
        _ = await phone.goodnight()
        phone.house.pass(later)
        phone.house.ignored = [House.panel]
        phone.house.onItsWay = {
            guard $0 == Self.disarmPath else { return }
            #expect(phone.isAsked(phone.runs), "on Goodnight's record before it leaves")
            #expect(await phone.comes(goodnights: Self.couldnt), "\(phone.log) \(phone.ownLog)")
            #expect(phone.ownLog.allSatisfy { $0 == "removed" }, "never two at a time: \(phone.ownLog)")
        }
        _ = await phone.disarm()
        #expect(phone.house.services() == [Self.arm, Self.disarm])
        #expect(phone.notice != nil && phone.ownNotice == nil)
    }

    /// Hearth's own Arm may still land, and iOS ends the Goodnight and the card: "disarmed" may only be from before that Arm,
    /// so it takes nothing away until the Arm's time is over.
    @Test func anArmThatMayStillLandKeepsIt() async throws {
        let phone = Self.armed("disarmed")
        #expect(try phone.store.claimHearthArm("a", entityID: House.panel, target: "armed_night", since: House.tap, now: House.tap))
        try phone.store.endHearthArm("a", .unknown)
        _ = try phone.runs.begin(now: House.tap)
        let card = CardDisarm(store: phone.store, alert: phone.alert, runs: phone.runs, home: "home",
                              alone: .init(entityID: House.panel, alert: phone.ownAlert, runs: phone.ownRuns), now: { phone.house.clock().now })
        card.began()
        #expect(try await card.lateArm(House.panel) != nil)
        card.saw(phone.house.alarmReading)
        card.sent()                 // and nothing after it
        #expect(await phone.comes(own: Self.couldnt))
        phone.house.pass(20)
        await phone.settle()
        #expect(phone.ownNotice == Self.couldnt)
        phone.house.pass(60)
        await phone.settle()
        #expect(await phone.comes())        // it was handed over twice, and the second may land late
    }

    /// iOS ends the Goodnight right after it kept what it will tell, before it took this one away: the card does.
    @Test(arguments: [false, true]) func aGoodnightEndedBeforeItTookItAway(answers: Bool) async throws {
        let phone = Self.armed("armed_night")
        let id = try #require(try phone.runs.begin(now: House.tap)).id
        phone.house.ignored = [House.panel]
        phone.house.onItsWay = {
            guard $0 == Self.disarmPath else { return }
            #expect(phone.isAsked(phone.ownRuns), "on record before it leaves")
            #expect(await phone.comes(own: Self.couldnt), "\(phone.ownLog)")
            let arm = GoodnightArmCheck(GoodnightArm(entityID: House.panel, target: "armed_night", sentAt: House.tap), home: "home", untold: nil, now: House.tap)
            _ = try? phone.runs.end(id, check: nil, arm: arm, confirmed: false, now: phone.house.clock().now)
            if !answers { phone.house.status = ["/api/states/" + House.panel: 502] }
        }
        _ = await phone.disarm()
        #expect(try phone.runs.check()?.disarm != nil, "Goodnight's tells it")
        #expect(try phone.ownNotice == nil && phone.ownRuns.check() == nil, "\(phone.ownLog)")
    }

    /// Tapped while Goodnight still reads the house: that run leaves the alarm alone, so its coming Arm takes nothing away.
    @Test(arguments: [false, true]) func aGoodnightThatWontArmLeavesIt(taps: Bool) async throws {
        let phone = Self.armed(), once = Once(), called = Once()
        phone.house.ignored = [House.panel]
        phone.house.onItsWay = { _ in
            guard taps, once.first() else { return }
            _ = await phone.disarm()
        }
        _ = await phone.house.run(ha: phone.ha, commanded: { try phone.store.personCommand($0, since: $1) }, arms: phone.store,
                                  willArm: { _ = called.first() })
        #expect(called.first() == taps, "asked for only without a newer Disarm")
        #expect(phone.house.services().contains(Self.disarm) == taps)
    }

    enum Before: String, CaseIterable { case nothing, stuckArm, stuckArmAndGoodnightsCheck, goodnightsCheck }

    /// iOS answers no call about a notification before the Disarm has left, with Hearth's own Arm stuck too: it leaves all the
    /// same, once, without waiting for one (QA-398), and what iOS takes later says how it ended.
    @Test(arguments: Before.allCases) func whateverTheNotificationsDoTheDisarmLeaves(before: Before) async throws {
        await House.quietMac()
        let phone = Self.armed("armed_night")
        if [.stuckArm, .stuckArmAndGoodnightsCheck].contains(before) {
            #expect(try phone.store.claimHearthArm("a", entityID: House.panel, target: "armed_night", since: House.tap, now: House.tap))
        }
        if [.goodnightsCheck, .stuckArmAndGoodnightsCheck].contains(before) {
            let id = try #require(try phone.runs.begin(now: House.tap)).id
            let arm = GoodnightArm(entityID: House.panel, target: "armed_night", sentAt: House.tap)
            _ = try phone.runs.end(id, check: GoodnightArmCheck(arm, home: "home", untold: nil, now: House.tap), confirmed: false, now: House.tap)
        }
        phone.iosHangs = true
        phone.alertsHave = .seconds(20)      // a Disarm that waits for them is far too late, on a busy Mac too
        let tapped = Date()
        phone.house.onItsWay = {
            guard $0 == Self.disarmPath else { return }
            #expect(phone.log.isEmpty && phone.ownLog.isEmpty, "sent before iOS had any")
            #expect(Date().timeIntervalSince(tapped) < 10, "it waited for a notification")
            phone.iosHangs = false
        }
        _ = await phone.disarm()
        #expect(phone.house.services() == [Self.disarm] && phone.state == "disarmed")
        for _ in 0..<400 where phone.log.isEmpty && phone.ownLog.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(phone.notice == nil && phone.ownNotice == nil, "\(phone.log) \(phone.ownLog)")
    }

    /// Nothing before the Disarm waits for them. Its end does, for `alertsHave` at most, and it comes back with iOS still silent.
    /// No time decides here: iOS stays silent until the test has looked (QA-422).
    @Test(arguments: [false, true]) func onlyTheEndWaitsForTheNotifications(stuckArm: Bool) async throws {
        final class Reached: @unchecked Sendable {
            private let lock = NSLock()
            private var reached = false
            var isSo: Bool { lock.withLock { reached } }
            func set() { lock.withLock { reached = true } }
        }
        /// The Disarm up to its end, with iOS silent from the tap on. `limit`: how long one notification waits for iOS by itself.
        func tapped(each limit: Duration) async throws -> (phone: Phone, card: CardDisarm, told: GoodnightRunStore) {
            let phone = Self.armed("armed_night"), before = Reached()
            if stuckArm { #expect(try phone.store.claimHearthArm("a", entityID: House.panel, target: "armed_night", since: House.tap, now: House.tap)) }
            phone.iosHangs = true
            var (goodnights, own) = (phone.alert, phone.ownAlert)
            (goodnights.scheduleLimit, own.scheduleLimit) = (limit, limit)
            let card = CardDisarm(store: phone.store, alert: goodnights, runs: phone.runs, home: "home",
                                  alone: .init(entityID: House.panel, alert: own, runs: phone.ownRuns), now: { phone.house.clock().now }, sleep: {
                phone.house.pass($0)
                try await Task.sleep(for: .milliseconds(3))
            })
            #expect(card.alertsHave == .seconds(2), "in the app")
            card.began()
            let late = Task { () async throws -> Bool in
                defer { before.set() }
                return try await card.lateArm(House.panel) != nil
            }
            for _ in 0..<4_000 where !before.isSo { try await Task.sleep(for: .milliseconds(5)) }
            #expect(before.isSo, "nothing before the Disarm waits for them")
            if !before.isSo { phone.iosHangs = false }
            #expect(try await late.value == stuckArm)
            let told = stuckArm ? phone.runs : phone.ownRuns
            #expect(try told.check() != nil)
            return (phone, card, told)
        }

        // How it ended goes on record, and to iOS, only once those from before it have had their time: here as long as iOS is silent.
        do {
            let (phone, card, told) = try await tapped(each: .seconds(600)), began = Reached()
            defer { phone.iosHangs = false }
            card.alertsHave = .seconds(600)
            let end = Task { began.set(); await card.ended(confirmed: true) }
            for _ in 0..<4_000 where !began.isSo { try await Task.sleep(for: .milliseconds(5)) }
            for _ in 0..<40 { try await Task.sleep(for: .milliseconds(5)) }
            #expect(began.isSo)
            #expect(try told.check() != nil, "its end waits for them")
            phone.iosHangs = false
            await end.value
            #expect(try told.check() == nil)
        }
        // Their time is all it waits, though not one of them would give up by itself.
        do {
            let (phone, card, told) = try await tapped(each: .seconds(600))
            defer { phone.iosHangs = false }
            card.alertsHave = .milliseconds(20)
            let end = Task { await card.ended(confirmed: true) }
            for _ in 0..<4_000 where try told.check() != nil { try await Task.sleep(for: .milliseconds(5)) }
            #expect(try told.check() == nil, "its end waits no longer than they have")
            #expect(phone.log.isEmpty && phone.ownLog.isEmpty)
            phone.iosHangs = false
            await end.value
        }
        // The last one waits for iOS as every other does, and then the Disarm is over with iOS still silent.
        do {
            let (phone, card, _) = try await tapped(each: .milliseconds(20)), over = Reached()
            defer { phone.iosHangs = false }
            card.alertsHave = .milliseconds(20)
            let end = Task { await card.ended(confirmed: true); over.set() }
            for _ in 0..<4_000 where !over.isSo { try await Task.sleep(for: .milliseconds(5)) }
            #expect(over.isSo && phone.log.isEmpty && phone.ownLog.isEmpty, "it comes back with iOS still silent")
            phone.iosHangs = false
            await end.value
        }
        // Longer with more and shorter with less, as above. In the app nothing but that one value of 2 s sets it, counted from the tap on.
        let code = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/HearthKit/CardDisarm.swift"), encoding: .utf8)
        #expect(code.contains("    var alertsHave = Duration.seconds(2)\n"))
        #expect(code.components(separatedBy: "alertsHave").count == 3, "set once and read once")
        #expect(code.contains("""
                    let left = alertsHave - tappedAt.duration(to: .now)
                    if left > .zero { await waitAtMost(left) { for alert in alerts { await alert.value } } }
            """))
        #expect(code.components(separatedBy: "waitAtMost(").count == 2 && code.components(separatedBy: "await alertsTaken()").count == 2, "no other wait")
        #expect(code.contains("tappedAt = .now }") && code.components(separatedBy: "tappedAt = ").count == 2)
    }

    /// iOS holds the notifications it gets until this opens.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var (isOpen, came) = (false, 0)
        var asked: Int { lock.withLock { came } }
        func open() { lock.withLock { isOpen = true } }
        func pass() async {
            lock.withLock { came += 1 }
            while !lock.withLock({ isOpen }) { try? await Task.sleep(for: .milliseconds(5)) }
        }
        /// `alert` behind the gate, with no limit that could end first.
        func holds(_ alert: GoodnightAlert) -> GoodnightAlert {
            var held = GoodnightAlert(show: { await self.pass(); await alert.show($0, $1) }, remove: { await self.pass(); await alert.remove() },
                                      tellsDisarm: alert.tellsDisarm,
                                      later: .init(denied: alert.later.denied, clearShown: alert.later.clearShown, cancel: alert.later.cancel,
                                                   add: { await self.pass(); await alert.later.add($0, $1) }))
            held.scheduleLimit = .seconds(600)
            return held
        }
    }
    private static func reading(_ phone: Phone, _ state: String) -> HaStateReading {
        HaStateReading(entityID: House.panel, json: #"{"entity_id":"\#(House.panel)","state":"\#(state)"}"#, checkedAt: phone.house.clock().now)
    }

    /// iOS still holds the Disarm's first notification when the Disarm has ended: how it ended is on record all the same, so a
    /// Goodnight that ends then tells it. What iOS takes late changes nothing about that, and nothing is told twice.
    @Test(arguments: [true, false]) func aGoodnightThatEndsBeforeIosHasThemTellsTheDisarm(works: Bool) async throws {
        let phone = Self.armed("armed_night"), gate = Gate(), clock = phone.house.clock()
        defer { gate.open() }
        let card = CardDisarm(store: phone.store, alert: phone.alert, runs: phone.runs, home: "home",
                              alone: .init(entityID: House.panel, alert: gate.holds(phone.ownAlert), runs: phone.ownRuns), now: { phone.house.clock().now })
        card.alertsHave = .seconds(600)
        let onRecord: @Sendable () -> Bool = {
            switch try? phone.runs.change({ $0.run?.disarm }) {
            case .off?: works
            case .on("armed_night", _, _)?: !works
            default: false
            }
        }
        let ending = Ending()
        let answer = await phone.alert.covering(clock, home: "home", store: phone.runs, steps: ["the alarm"]) { _, _ in
            let sentAt = phone.house.clock().now
            phone.house.pass(1)
            card.began()
            card.sent()
            phone.house.pass(1)
            card.saw(Self.reading(phone, works ? "disarmed" : "armed_night"))
            ending.task = Task { await card.ended(confirmed: works) }
            for _ in 0..<1_000 where !onRecord() { try? await Task.sleep(for: .milliseconds(5)) }
            #expect(onRecord(), "on record before iOS has any of them")
            #expect(phone.ownLog.isEmpty, "iOS still holds it")
            return GoodnightResult(garages: [], lights: .done, lock: .done, alarm: .noAnswer,
                                   arm: GoodnightArm(entityID: House.panel, target: "armed_night", sentAt: sentAt))
        }
        if works { #expect(answer == "You disarmed the alarm.") }
        #expect(phone.notice == (works ? nil : Self.stillArmed), "\(phone.log)")
        gate.open()
        await ending.task?.value
        #expect(await phone.comes(goodnights: works ? nil : Self.stillArmed), "\(phone.log) \(phone.ownLog)")
        #expect(phone.log.filter { $0 == Self.stillArmed }.count == (works ? 0 : 1), "told once: \(phone.log)")
        #expect(try phone.ownRuns.check() == nil)
    }
    private final class Ending: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Task<Void, Never>?
        var task: Task<Void, Never>? { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
    }

    /// The last notification goes to iOS only once iOS has the one from before it.
    @Test func theLastNotificationComesAfterTheHeldOne() async throws {
        let phone = Self.armed("armed_night"), gate = Gate()
        defer { gate.open() }
        let card = CardDisarm(store: phone.store, alert: phone.alert, runs: phone.runs, home: "home",
                              alone: .init(entityID: House.panel, alert: gate.holds(phone.ownAlert), runs: phone.ownRuns), now: { phone.house.clock().now })
        card.alertsHave = .seconds(600)
        card.began()
        // iOS has to hold it before the end comes: one that starts later isn't handed over any more (QA-443), and there is nothing to wait for.
        for _ in 0..<2_000 where gate.asked == 0 { try await Task.sleep(for: .milliseconds(5)) }
        card.saw(Self.reading(phone, "armed_night"))     // as the card does: on before it goes, so nobody armed it since
        card.sent()
        card.saw(Self.reading(phone, "armed_night"))
        let end = Task { await card.ended(confirmed: false) }
        for _ in 0..<40 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(gate.asked == 1 && phone.ownLog.isEmpty, "the last one waits for it")
        gate.open()
        await end.value
        #expect(await phone.comes(own: Self.stillArmed), "\(phone.ownLog)")
    }

    /// A Goodnight that begins after the Disarm failed, while iOS still holds a notification from before, keeps its own notice.
    @Test func aGoodnightThatBeginsMeanwhileKeepsItsNotice() async throws {
        let phone = Self.armed("armed_night"), gate = Gate()
        defer { gate.open() }
        #expect(try phone.store.claimHearthArm("a", entityID: House.panel, target: "armed_night", since: House.tap, now: House.tap))
        try phone.store.endHearthArm("a", .unknown)
        let card = CardDisarm(store: phone.store, alert: gate.holds(phone.alert), runs: phone.runs, home: "home", now: { phone.house.clock().now })
        card.alertsHave = .seconds(600)
        card.began()
        #expect(try await card.lateArm(House.panel) != nil)
        card.sent()
        card.saw(Self.reading(phone, "armed_night"))
        let end = Task { await card.ended(confirmed: false) }
        for _ in 0..<2_000 where gate.asked == 0 { try await Task.sleep(for: .milliseconds(5)) }
        let now = phone.house.clock().now
        let id = try #require(try phone.runs.begin(now: now)).id
        #expect(try phone.runs.shows(id, open: ["the alarm"], dueAt: now.addingTimeInterval(40), now: now))
        gate.open()
        await end.value
        #expect(phone.notice?.hasPrefix("later: Goodnight may not have finished") == true, "\(phone.log)")
    }

    /// Once Goodnight's notification tells the Disarm, its own goes, also if iOS ends Hearth before the Disarm has ended.
    /// `waiting`: Goodnight's check was there already; else it comes with Hearth's own Arm.
    @Test(arguments: [false, true]) func toldByGoodnightItsOwnGoes(waiting: Bool) async throws {
        let phone = Self.armed("armed_night")
        if waiting {
            let id = try #require(try phone.runs.begin(now: House.tap)).id
            let arm = GoodnightArm(entityID: House.panel, target: "armed_night", sentAt: House.tap)
            _ = try phone.runs.end(id, check: GoodnightArmCheck(arm, home: "home", untold: nil, now: House.tap), confirmed: false, now: House.tap)
        } else {
            #expect(try phone.store.claimHearthArm("a", entityID: House.panel, target: "armed_night", since: House.tap, now: House.tap))
            try phone.store.endHearthArm("a", .unknown)
        }
        let card = CardDisarm(store: phone.store, alert: phone.alert, runs: phone.runs, home: "home",
                              alone: .init(entityID: House.panel, alert: phone.ownAlert, runs: phone.ownRuns), now: { phone.house.clock().now })
        card.began()
        #expect(try await (card.lateArm(House.panel) == nil) == waiting)
        // The Disarm doesn't wait for them, so they may still be on their way.
        for _ in 0..<1_000 {
            if try phone.notice == Self.couldnt && phone.ownNotice == nil && phone.ownRuns.check() == nil { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(phone.notice == Self.couldnt && phone.ownNotice == nil)
        #expect(try phone.runs.check()?.disarm != nil)
        #expect(try phone.ownRuns.check() == nil)
    }

    /// Taken away late, only the check it was meant for goes.
    @Test func aNewerDisarmsCheckStays() throws {
        let runs = Self.phone().ownRuns
        let old = try runs.disarmAlone(House.panel, home: "home", now: House.tap)
        let new = try runs.disarmAlone(House.panel, home: "home", now: House.tap.addingTimeInterval(20))
        #expect(try runs.supersede(old, now: House.tap.addingTimeInterval(21)) == nil)
        #expect(try runs.check() == new)
        #expect(try runs.supersede(new, now: House.tap.addingTimeInterval(22)) == new)
        #expect(try runs.check() == nil)
    }

    /// iOS slow to take the notification: the Disarm doesn't wait for it, and what comes late says how it ended.
    @Test(arguments: [false, true], [false, true]) func aSlowIosNeverHoldsTheDisarmUp(works: Bool, afterAnArm: Bool) async throws {
        let phone = Self.armed("armed_night")
        phone.iosIsSlow = true
        if afterAnArm {
            #expect(try phone.store.claimHearthArm("a", entityID: House.panel, target: "armed_night", since: House.tap, now: House.tap))
            try phone.store.endHearthArm("a", .unknown)
            _ = try phone.runs.begin(now: House.tap)        // so the Disarm keeps its own check
        }
        if !works { phone.house.ignored = [House.panel] }
        phone.house.onItsWay = {
            guard $0 == Self.disarmPath else { return }
            for _ in 0..<2_000 where phone.ownHanded == 0 { try? await Task.sleep(for: .milliseconds(5)) }     // one that starts after the end isn't handed over
            #expect(phone.ownLog.isEmpty, "sent before iOS had it")
        }
        _ = await phone.disarm()
        #expect(phone.house.services() == [Self.disarm])
        try await phone.iosTakesThem()
        #expect(phone.ownLog.contains(Self.couldnt), "it came late")
        if works { #expect(phone.ownNotice == nil) } else { #expect(phone.ownNotice?.hasSuffix(": " + Self.failed) == true, "\(phone.ownLog)") }
    }

    /// Until the card's 90 s are over no other reading settles anything, so the widget's own comes after them.
    @Test func theReadingBeforeTheNotificationCounts() throws {
        let phone = Self.armed(), t = House.tap
        _ = try phone.store.beginAlarmOperation(expectedScope: "scope", expectedRevision: phone.store.snapshot().alarmRevision,
                                                entityID: House.panel, action: "disarm", now: t)
        let check = try phone.ownRuns.disarmAlone(House.panel, home: "home", now: t)
        #expect(try phone.store.expireAlarmOperation(now: check.readAt).alarmOperation?.pending == false)
        #expect(check.readAt < check.noticeAt)
    }

    /// Never sent, as iOS paused Hearth first: someone turned the alarm off since, and any reading of that counts.
    @Test func oneThatWasNeverSentGoesOnceItReadsOff() async throws {
        let phone = Self.armed()
        phone.house.onItsWay = { if $0 == "/api/states/" + House.panel { phone.house.pass(60) } }
        _ = await phone.disarm()
        #expect(phone.house.services().isEmpty && phone.ownNotice != nil)
        phone.house.onItsWay = { _ in }
        phone.house.pass(1)
        phone.house.set(House.panel, "disarmed")
        await phone.settle()
        #expect(phone.ownNotice == nil)
    }

    /// The same once the card has given up early: such a reading doesn't wait for the notification's time.
    @Test func oneThatWasNeverSentGoesBeforeItsTime() async throws {
        let phone = Self.armed()
        let card = CardDisarm(store: phone.store, alert: phone.alert, runs: phone.runs, home: "home",
                              alone: .init(entityID: House.panel, alert: phone.ownAlert, runs: phone.ownRuns), now: { phone.house.clock().now })
        card.began()
        #expect(try await card.lateArm(House.panel) == nil)
        phone.house.pass(20)
        await card.ended(confirmed: false)      // nothing read, nothing sent
        #expect(phone.ownNotice == Self.couldnt)
        phone.house.pass(1)
        phone.house.set(House.panel, "disarmed")
        await phone.settle()
        #expect(phone.ownNotice == nil)
    }

    /// A newer Arm from Hearth: the earlier Disarm is over.
    @Test func aNewerArmEndsIt() async throws {
        let phone = Self.armed()
        phone.house.ignored = [House.panel]
        _ = await phone.disarm()
        await phone.ownAlert.superseded(store: phone.ownRuns, now: phone.house.clock().now)
        #expect(try phone.ownNotice == nil && phone.ownRuns.check() == nil)
    }

    // MARK: - The whole table

    enum Start: String, CaseIterable { case disarmed, arming, armed_home, armed_away, armed_night, triggered, unavailable }
    enum When: String, CaseIterable { case beforeTheArm, atTheArm, aLaterStep, afterTheRun }
    enum Ends: String, CaseIterable { case works, fails, a401, noAnswer }

    /// The alarm at the start | when Disarm is tapped | how it ends | Goodnight's answer | the notification | Disarms sent.
    /// `NOT DONE:` stands for "Goodnight didn't finish."; the garage stays open until the tap, so there is a
    /// later step to wait for.
    /// `a401`: Home Assistant answers the Disarm 401 and the panel stays as it was.
    /// Not in it, as they can't happen: a Disarm of an alarm that is off isn't sent before Goodnight's Arm, so it
    /// neither fails nor stays without an answer; nor is one sent to an alarm that can't be read.
    /// After the run, Goodnight's answer is from before the tap, and a failed Disarm of an alarm Hearth didn't
    /// arm has a notification of its own (`own`, QA-224).
    private static let table = """
        disarmed | beforeTheArm | works | NOT DONE: You disarmed the alarm, so Goodnight didn't arm it. | - | 0
        disarmed | atTheArm | works | You disarmed the alarm. | - | 1
        disarmed | atTheArm | fails | NOT DONE: The alarm is still armed. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        disarmed | atTheArm | a401 | NOT DONE: The alarm is still armed. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        disarmed | atTheArm | noAnswer | NOT DONE: Couldn't confirm the alarm armed. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 1
        disarmed | aLaterStep | works | You disarmed the alarm. | - | 1
        disarmed | aLaterStep | fails | NOT DONE: The alarm is still armed. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        disarmed | aLaterStep | a401 | NOT DONE: The alarm is still armed. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        disarmed | aLaterStep | noAnswer | NOT DONE: Couldn't confirm the alarm armed. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 1
        disarmed | afterTheRun | works | Goodnight completed successfully. | - | 1
        disarmed | afterTheRun | fails | Goodnight completed successfully. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        disarmed | afterTheRun | a401 | Goodnight completed successfully. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        disarmed | afterTheRun | noAnswer | Goodnight completed successfully. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 1

        arming | beforeTheArm | works | NOT DONE: You disarmed the alarm, so Goodnight didn't arm it. | - | 1
        arming | beforeTheArm | fails | NOT DONE: Garage wasn't closed. The alarm was already arming. | now: The alarm is still arming / Your Disarm didn't go through. Check the alarm. | 1
        arming | beforeTheArm | a401 | NOT DONE: The alarm was already arming. | now: The alarm is still arming / Your Disarm didn't go through. Check the alarm. | 1
        arming | beforeTheArm | noAnswer | NOT DONE: Couldn't confirm the alarm armed. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 1
        arming | atTheArm | works | You disarmed the alarm. | - | 1
        arming | atTheArm | fails | NOT DONE: The alarm was already arming. | now: The alarm is still arming / Your Disarm didn't go through. Check the alarm. | 1
        arming | atTheArm | a401 | NOT DONE: The alarm was already arming. | now: The alarm is still arming / Your Disarm didn't go through. Check the alarm. | 1
        arming | atTheArm | noAnswer | NOT DONE: Couldn't confirm the alarm armed. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 1
        arming | aLaterStep | works | You disarmed the alarm. | - | 1
        arming | aLaterStep | fails | NOT DONE: The alarm was already arming. | now: The alarm is still arming / Your Disarm didn't go through. Check the alarm. | 1
        arming | aLaterStep | a401 | NOT DONE: The alarm was already arming. | now: The alarm is still arming / Your Disarm didn't go through. Check the alarm. | 1
        arming | aLaterStep | noAnswer | NOT DONE: Couldn't confirm the alarm armed. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 1
        arming | afterTheRun | works | NOT DONE: The alarm was already arming. | - | 1
        arming | afterTheRun | fails | NOT DONE: The alarm was already arming. | now: The alarm is still arming / Your Disarm didn't go through. Check the alarm. | 1
        arming | afterTheRun | a401 | NOT DONE: The alarm was already arming. | now: The alarm is still arming / Your Disarm didn't go through. Check the alarm. | 1
        arming | afterTheRun | noAnswer | NOT DONE: The alarm was already arming. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 1

        armed_home | beforeTheArm | works | NOT DONE: You disarmed the alarm, so Goodnight didn't arm it. | - | 1
        armed_home | beforeTheArm | fails | NOT DONE: Garage wasn't closed. The alarm is armed Home, not Night. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        armed_home | beforeTheArm | a401 | NOT DONE: The alarm is armed Home, not Night. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        armed_home | beforeTheArm | noAnswer | NOT DONE: Couldn't confirm the alarm armed. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 1
        armed_home | atTheArm | works | You disarmed the alarm. | - | 1
        armed_home | atTheArm | fails | NOT DONE: The alarm is armed Home, not Night. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        armed_home | atTheArm | a401 | NOT DONE: The alarm is armed Home, not Night. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        armed_home | atTheArm | noAnswer | NOT DONE: Couldn't confirm the alarm armed. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 1
        armed_home | aLaterStep | works | You disarmed the alarm. | - | 1
        armed_home | aLaterStep | fails | NOT DONE: The alarm is armed Home, not Night. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        armed_home | aLaterStep | a401 | NOT DONE: The alarm is armed Home, not Night. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        armed_home | aLaterStep | noAnswer | NOT DONE: Couldn't confirm the alarm armed. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 1
        armed_home | afterTheRun | works | Goodnight completed successfully. The alarm was already armed Home, so it wasn't changed to Night. | - | 1
        armed_home | afterTheRun | fails | Goodnight completed successfully. The alarm was already armed Home, so it wasn't changed to Night. | - | 1
        armed_home | afterTheRun | a401 | Goodnight completed successfully. The alarm was already armed Home, so it wasn't changed to Night. | - | 1
        armed_home | afterTheRun | noAnswer | Goodnight completed successfully. The alarm was already armed Home, so it wasn't changed to Night. | - | 1

        armed_away | beforeTheArm | works | NOT DONE: You disarmed the alarm, so Goodnight didn't arm it. | - | 1
        armed_away | beforeTheArm | fails | NOT DONE: Garage wasn't closed. The alarm is armed Away, not Night. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        armed_away | beforeTheArm | a401 | NOT DONE: The alarm is armed Away, not Night. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        armed_away | beforeTheArm | noAnswer | NOT DONE: Couldn't confirm the alarm armed. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 1
        armed_away | atTheArm | works | You disarmed the alarm. | - | 1
        armed_away | atTheArm | fails | NOT DONE: The alarm is armed Away, not Night. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        armed_away | atTheArm | a401 | NOT DONE: The alarm is armed Away, not Night. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        armed_away | atTheArm | noAnswer | NOT DONE: Couldn't confirm the alarm armed. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 1
        armed_away | aLaterStep | works | You disarmed the alarm. | - | 1
        armed_away | aLaterStep | fails | NOT DONE: The alarm is armed Away, not Night. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        armed_away | aLaterStep | a401 | NOT DONE: The alarm is armed Away, not Night. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        armed_away | aLaterStep | noAnswer | NOT DONE: Couldn't confirm the alarm armed. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 1
        armed_away | afterTheRun | works | Goodnight completed successfully. The alarm was already armed Away, so it wasn't changed to Night. | - | 1
        armed_away | afterTheRun | fails | Goodnight completed successfully. The alarm was already armed Away, so it wasn't changed to Night. | - | 1
        armed_away | afterTheRun | a401 | Goodnight completed successfully. The alarm was already armed Away, so it wasn't changed to Night. | - | 1
        armed_away | afterTheRun | noAnswer | Goodnight completed successfully. The alarm was already armed Away, so it wasn't changed to Night. | - | 1

        armed_night | beforeTheArm | works | NOT DONE: You disarmed the alarm, so Goodnight didn't arm it. | - | 1
        armed_night | beforeTheArm | fails | NOT DONE: Garage wasn't closed. The alarm is still armed. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        armed_night | beforeTheArm | a401 | NOT DONE: The alarm is still armed. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        armed_night | beforeTheArm | noAnswer | NOT DONE: Couldn't confirm the alarm armed. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 1
        armed_night | atTheArm | works | You disarmed the alarm. | - | 1
        armed_night | atTheArm | fails | NOT DONE: The alarm is still armed. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        armed_night | atTheArm | a401 | NOT DONE: The alarm is still armed. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        armed_night | atTheArm | noAnswer | NOT DONE: Couldn't confirm the alarm armed. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 1
        armed_night | aLaterStep | works | You disarmed the alarm. | - | 1
        armed_night | aLaterStep | fails | NOT DONE: The alarm is still armed. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        armed_night | aLaterStep | a401 | NOT DONE: The alarm is still armed. | now: The alarm is still armed / Your Disarm didn't go through. Check the alarm. | 1
        armed_night | aLaterStep | noAnswer | NOT DONE: Couldn't confirm the alarm armed. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 1
        armed_night | afterTheRun | works | Goodnight completed successfully. | - | 1
        armed_night | afterTheRun | fails | Goodnight completed successfully. | - | 1
        armed_night | afterTheRun | a401 | Goodnight completed successfully. | - | 1
        armed_night | afterTheRun | noAnswer | Goodnight completed successfully. | - | 1

        triggered | beforeTheArm | works | NOT DONE: You disarmed the alarm, so Goodnight didn't arm it. | - | 1
        triggered | beforeTheArm | fails | NOT DONE: Garage wasn't closed. The alarm is going off, so Goodnight didn't change it. | now: The alarm is going off / Your Disarm didn't go through. | 1
        triggered | beforeTheArm | a401 | NOT DONE: The alarm is going off, so Goodnight didn't change it. | now: The alarm is going off / Your Disarm didn't go through. | 1
        triggered | beforeTheArm | noAnswer | NOT DONE: Couldn't confirm the alarm armed. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 1
        triggered | atTheArm | works | You disarmed the alarm. | - | 1
        triggered | atTheArm | fails | NOT DONE: The alarm is going off, so Goodnight didn't change it. | now: The alarm is going off / Your Disarm didn't go through. | 1
        triggered | atTheArm | a401 | NOT DONE: The alarm is going off, so Goodnight didn't change it. | now: The alarm is going off / Your Disarm didn't go through. | 1
        triggered | atTheArm | noAnswer | NOT DONE: Couldn't confirm the alarm armed. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 1
        triggered | aLaterStep | works | You disarmed the alarm. | - | 1
        triggered | aLaterStep | fails | NOT DONE: The alarm is going off, so Goodnight didn't change it. | now: The alarm is going off / Your Disarm didn't go through. | 1
        triggered | aLaterStep | a401 | NOT DONE: The alarm is going off, so Goodnight didn't change it. | now: The alarm is going off / Your Disarm didn't go through. | 1
        triggered | aLaterStep | noAnswer | NOT DONE: Couldn't confirm the alarm armed. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 1
        triggered | afterTheRun | works | NOT DONE: The alarm is going off, so Goodnight didn't change it. | - | 1
        triggered | afterTheRun | fails | NOT DONE: The alarm is going off, so Goodnight didn't change it. | - | 1
        triggered | afterTheRun | a401 | NOT DONE: The alarm is going off, so Goodnight didn't change it. | - | 1
        triggered | afterTheRun | noAnswer | NOT DONE: The alarm is going off, so Goodnight didn't change it. | - | 1

        unavailable | beforeTheArm | noAnswer | NOT DONE: Couldn't confirm the alarm armed. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 0
        unavailable | atTheArm | noAnswer | NOT DONE: Couldn't confirm the alarm armed. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 0
        unavailable | aLaterStep | noAnswer | NOT DONE: Couldn't confirm the alarm armed. | later: Couldn't confirm the alarm is disarmed / Check the alarm. | 0
        unavailable | afterTheRun | noAnswer | NOT DONE: Alarm wasn't armed. | - | 0
        """

    @Test func theTableIsWhole() {
        let rows = Self.table.split(separator: "\n").map { $0.components(separatedBy: " | ") }
        #expect(rows.count == 97 && Set(rows.map { $0[0...2].joined() }).count == 97)
    }

    @Test(arguments: Start.allCases) func everyTapEveryEnd(of start: Start) async throws {
        for row in Self.table.split(separator: "\n").map({ $0.components(separatedBy: " | ") }) where row[0] == start.rawValue {
            let when = try #require(When(rawValue: row[1])), ends = try #require(Ends(rawValue: row[2]))
            let (answer, phone, sent, recorded) = try await Self.cell(start, when, ends), notice = phone.notice
            let name = Comment(rawValue: row[0...2].joined(separator: " "))
            #expect(answer == row[3].replacingOccurrences(of: "NOT DONE:", with: "Goodnight didn't finish."), name)
            #expect(notice ?? "-" == row[4], name)
            #expect(phone.ownNotice == Self.own(start, when, ends, goodnights: notice), name)
            #expect(sent == Int(row[5]), name)
            #expect(recorded == (answer == "Goodnight completed successfully."), name)
        }
    }

    /// A 401 may come after it worked. With no reading after it, only the next good one says that it didn't.
    @Test func aDisarmAnswered401WithNoReadingIsToldByTheNextOne() async throws {
        let (_, phone, sent, _) = try await Self.cell(.armed_home, .aLaterStep, .a401, unread: true)
        #expect(phone.notice == "later: Couldn't confirm the alarm is disarmed / Check the alarm." && sent == 1)
        phone.house.status = [:]
        phone.house.pass(100)
        await phone.settle()
        #expect(phone.notice == "now: The alarm is still armed / Your Disarm didn't go through. Check the alarm.")
        #expect(phone.house.services().filter { $0 == Self.disarm }.count == 1)
    }

    /// The same for the Disarm's own notification, once Goodnight is over: with no reading it stays "Couldn't confirm".
    @Test func aDisarmAfterTheRunAnswered401WithNoReadingStaysUnconfirmed() async throws {
        let (_, phone, sent, _) = try await Self.cell(.armed_home, .afterTheRun, .a401, unread: true)
        #expect(phone.notice == nil && phone.ownNotice == "later: Couldn't confirm the alarm is disarmed / Check the alarm." && sent == 1)
    }

    /// The Disarm's own notification: only when it didn't work and no Goodnight tells about it.
    private static func own(_ start: Start, _ when: When, _ ends: Ends, goodnights: String?) -> String? {
        guard when == .afterTheRun, ends != .works, goodnights == nil else { return nil }
        guard ends != .noAnswer else { return "later: Couldn't confirm the alarm is disarmed / Check the alarm." }
        return switch start {
        case .triggered: "now: The alarm is going off / Your Disarm didn't go through."
        case .arming: "now: The alarm is still arming / Your Disarm didn't go through. Check the alarm."
        default: "now: The alarm is still armed / Your Disarm didn't go through. Check the alarm."
        }
    }

    /// Signed in, the card reads once more after a 401: that reading tells it at once.
    @Test(arguments: [(Start.armed_home, "now: The alarm is still armed / Your Disarm didn't go through. Check the alarm."),
                      (.armed_away, "now: The alarm is still armed / Your Disarm didn't go through. Check the alarm."),
                      (.arming, "now: The alarm is still arming / Your Disarm didn't go through. Check the alarm."),
                      (.triggered, "now: The alarm is going off / Your Disarm didn't go through.")])
    func aDisarmAnswered401SignedInIsReadAtOnce(start: Start, words: String) async throws {
        let (_, phone, sent, _) = try await Self.cell(start, .aLaterStep, .a401, signedIn: true)
        #expect(phone.notice == words && sent == 1)
    }

    /// Goodnight may read the alarm off and end before the card has put its Disarm on record as worked: it was the person's all the same.
    @Test func aDisarmTheCardHasntRecordedYetIsStillThePersons() async throws {
        let (answer, phone, sent, _) = try await Self.cell(.disarmed, .atTheArm, .works, recordsLate: true)
        #expect(answer == "You disarmed the alarm.")
        #expect(sent == 1 && phone.state == "disarmed")
        #expect(phone.notice == nil && phone.ownNotice == nil, "once the card has recorded it, nothing is left to tell")
    }

    /// "You disarmed the alarm" only for their Disarm in this run, sent after its Arm and before the reading that found the alarm
    /// off. Seconds after the tap; the Arm left at 5.
    @Test(arguments: [(10.0, 20.0, true), (10, 8, false), (10, 10, false), (10, nil, false), (3, 20, false), (nil, 20, false)] as [(TimeInterval?, TimeInterval?, Bool)])
    func onlyAReadingAfterTheirDisarmSaysTheyDisarmedIt(sent: TimeInterval?, off: TimeInterval?, theirs: Bool) async throws {
        let phone = Self.phone(), t = House.tap
        let answer = await phone.alert.covering(phone.house.clock(), home: "home", store: phone.runs, steps: []) { _, _ in
            #expect(throws: Never.self) {
                _ = try phone.runs.disarmBegan(now: t)
                if let sent { try phone.runs.disarmSent(before: "armed_night", now: t.addingTimeInterval(sent)) }
            }
            return Self.isOff(armAt: t.addingTimeInterval(5), off: off.map(t.addingTimeInterval))
        }
        #expect(answer == (theirs ? "You disarmed the alarm." : "Goodnight didn't finish. The alarm isn't armed."))
    }

    /// Tapped, but it never left or Home Assistant refused it: whoever turned the alarm off later, it wasn't that Disarm.
    @Test func aDisarmThatNeverLeftIsntWhatTurnedItOff() async throws {
        let phone = Self.phone(), t = House.tap
        let answer = await phone.alert.covering(phone.house.clock(), home: "home", store: phone.runs, steps: []) { _, _ in
            #expect(throws: Never.self) {
                _ = try phone.runs.disarmBegan(now: t)
                _ = try phone.runs.disarmEnded(nil, now: t.addingTimeInterval(10))
            }
            return Self.isOff(armAt: t.addingTimeInterval(5), off: t.addingTimeInterval(20))
        }
        #expect(answer == "Goodnight didn't finish. The alarm isn't armed.")
    }

    /// A Disarm from before this Goodnight says nothing about how its Arm ended.
    @Test func aDisarmFromBeforeTheRunDoesntCount() async throws {
        let phone = Self.armed("armed_night"), t = House.tap
        #expect(await phone.disarm() == .confirmed)
        try phone.runs.disarmSent(before: "armed_night", now: t.addingTimeInterval(10))
        let answer = await phone.alert.covering(phone.house.clock(), home: "home", store: phone.runs, steps: []) { _, _ in
            Self.isOff(armAt: t.addingTimeInterval(5), off: t.addingTimeInterval(20))
        }
        #expect(answer == "Goodnight didn't finish. The alarm isn't armed.")
    }

    /// The panel refused the Arm and nobody disarmed it.
    @Test func aRefusedArmIsNobodysDisarm() async {
        let phone = Self.phone()
        phone.house.status = [Self.armPath: 400]
        #expect(await phone.goodnight() == "Goodnight didn't finish. Alarm wasn't armed.")
    }

    private static func isOff(armAt: Date, off: Date?) -> GoodnightResult {
        var arm = GoodnightArm(entityID: House.panel, target: "armed_night", sentAt: armAt)
        arm.seenOff = off
        return GoodnightResult(garages: [], lights: .done, lock: .done, alarm: .armedOther(GoodnightResult.isNotArmed), arm: arm)
    }

    private static func cell(_ start: Start, _ when: When, _ ends: Ends, signedIn: Bool = false,
                             unread: Bool = false, recordsLate: Bool = false) async throws -> (String, Phone, Int, Bool) {
        let house = House([(id: House.panel, state: start.rawValue, more: #","supported_features":7"#),
                           (id: House.garage, state: "open", more: #","device_class":"garage""#)])
        house.signedIn = signedIn
        if when != .afterTheRun { house.ignored = [House.garage] }      // something to wait for
        let phone = Phone(house, garage: House.garage), once = Once(), read = "/api/states/" + House.panel
        @Sendable func disarm() async {
            if ends == .fails { house.ignored = [House.garage, House.panel] }
            if ends == .a401 { house.status = [Self.disarmPath: 401] }
            _ = await phone.disarm()
            house.set(House.garage, "closed")
        }
        house.onItsWay = { path in
            if path == Self.disarmPath, ends == .noAnswer || unread { house.status = [read: 502] }
            let now = switch when {
            case .beforeTheArm: path == "/api/states/" + House.garage
            case .atTheArm: path == (start == .disarmed ? Self.armPath : read)
            case .aLaterStep: path == "/api/states" && house.paths.contains(read)
            case .afterTheRun: false
            }
            guard now, once.first() else { return }
            // While the Arm is on its way the card waits for it.
            if when == .atTheArm, start == .disarmed {
                phone.lookFirst()
                if ends == .fails { house.ignored = [House.garage, House.panel] }
                if ends == .a401 { house.status = [Self.disarmPath: 401] }
                phone.tap()
                await phone.waits(3)
                house.set(House.garage, "closed")
            } else { await disarm() }
        }
        phone.recordsLate = recordsLate
        let answer = await phone.goodnight()
        phone.recordsLate = false
        _ = await phone.tapped()
        if when == .afterTheRun { await disarm() }
        return (answer, phone, house.services().filter { $0 == Self.disarm }.count, house.record != nil)
    }

    /// More than 60 s after the Arm, "disarmed" still says nothing from before the Disarm went.
    @Test func aReadingFromBeforeTheDisarmProvesNothing() {
        let t = House.tap
        func reading(_ at: TimeInterval) -> HaStateReading {
            HaStateReading(entityID: House.panel, json: #"{"entity_id":"\#(House.panel)","state":"disarmed"}"#, checkedAt: t.addingTimeInterval(at))
        }
        let check = GoodnightArmCheck(GoodnightArm(entityID: House.panel, target: "armed_night", sentAt: t), home: "home", untold: nil, now: t)
            .disarming(.sent(t.addingTimeInterval(80), before: nil), now: t.addingTimeInterval(70))
        #expect(check.settled(by: reading(75), home: "home", now: t.addingTimeInterval(90)) == .waiting)
        #expect(check.settled(by: reading(81), home: "home", now: t.addingTimeInterval(90)) == .disarmed)
        // Read still on: "disarmed" from before that reading doesn't take the notice away.
        let on = check.stillOn(.on("armed_night", before: nil, at: t.addingTimeInterval(85)), now: t.addingTimeInterval(85))
        #expect(on.settled(by: reading(84), home: "home", now: t.addingTimeInterval(90)) == .waiting)
        #expect(on.settled(by: reading(86), home: "home", now: t.addingTimeInterval(90)) == .disarmed)
        // With no Arm before it there is none to wait for.
        var own = GoodnightArmCheck(disarmOf: House.panel, home: "home", now: t)
        own.disarm = .sent(t.addingTimeInterval(2), before: nil)
        #expect(own.settled(by: reading(1), home: "home", now: t.addingTimeInterval(5)) == .waiting)
        #expect(own.settled(by: reading(3), home: "home", now: t.addingTimeInterval(5)) == .disarmed)
    }

    /// A panel with a short exit delay: the reading before the notification still comes after the 60 s.
    @Test func theNotificationWaitsUntilAReadingCanTell() {
        let t = House.tap
        let arm = GoodnightArm(entityID: House.panel, target: "armed_night", sentAt: t, exitDelay: 10)
        let check = GoodnightArmCheck(arm, home: "home", untold: nil, now: t).disarming(.asked, now: t)
        #expect(check.readAt > t.addingTimeInterval(60) && check.noticeAt == t.addingTimeInterval(120))
    }

    /// While iOS takes "still armed", another reading of Hearth's finds it off: the late notice goes again.
    @Test func foundOffWhileItIsShownItGoes() async throws {
        let phone = Self.phone(), once = Once(), t = House.tap, now = t.addingTimeInterval(100)
        let id = try #require(try phone.runs.begin(now: t)).id
        let arm = GoodnightArm(entityID: House.panel, target: "armed_night", sentAt: t)
        _ = try phone.runs.end(id, check: GoodnightArmCheck(arm, home: "home", untold: nil, now: t), confirmed: false, now: t)
        _ = try phone.runs.disarmBegan(now: t.addingTimeInterval(80))
        try phone.runs.disarmSent(before: "armed_night", now: t.addingTimeInterval(81))
        let off = HaStateReading(entityID: House.panel, json: #"{"entity_id":"\#(House.panel)","state":"disarmed"}"#, checkedAt: now.addingTimeInterval(1))
        let slow = GoodnightAlert(show: { notice, after in
            if once.first() { await phone.alert.settle(by: off, home: "home", store: phone.runs, now: now.addingTimeInterval(1)) }
            await phone.alert.show(notice, after)
        }, remove: { await phone.alert.remove() })
        await slow.disarmEnded(.on("armed_night", before: "armed_night", at: now), after: nil, store: phone.runs, now: now)
        #expect(phone.log == ["removed", "now: The alarm is still armed / Your Disarm didn't go through. Check the alarm.", "removed"])
        #expect(try phone.runs.check() == nil)
    }

    /// Goodnight's answer: read on after the card had confirmed the Disarm, it isn't called disarmed.
    @Test(arguments: [(3.0, GoodnightOutcome.disarmed), (8, .done)]) func onAgainAfterItIsntCalledDisarmed(seen: TimeInterval, alarm: GoodnightOutcome) {
        var arm = GoodnightArm(entityID: House.panel, target: "armed_night", sentAt: House.tap)
        arm.seenOn = .init(state: "armed_night", at: House.tap.addingTimeInterval(seen))
        let result = GoodnightResult(garages: [], lights: .done, lock: .done, alarm: .done, arm: arm)
        #expect(result.disarmed(at: House.tap.addingTimeInterval(5)).alarm == alarm)
    }
    /// The run itself saw it on after the card had confirmed the Disarm: that is told. Seen on before, it's over.
    @Test func onAgainAfterAConfirmedDisarmIsTold() throws {
        let t = House.tap
        for (seen, ends) in [(8.0, "armed_night"), (3, nil)] as [(Double, String?)] {
            let runs = Self.phone().runs
            let id = try #require(try runs.begin(now: t)).id
            _ = try runs.disarmBegan(now: t.addingTimeInterval(2))
            _ = try runs.disarmEnded(.off(t.addingTimeInterval(5)), now: t.addingTimeInterval(5))
            let arm = GoodnightArmCheck(GoodnightArm(entityID: House.panel, target: "armed_night", sentAt: t), home: "home", untold: nil, now: t)
            let end = try runs.end(id, check: nil, arm: arm, seenOn: .init(state: "armed_night", at: t.addingTimeInterval(seen)),
                                   confirmed: false, now: t.addingTimeInterval(9))
            if ends == nil { #expect(end == .dropped) } else {
                guard case .stillOn(let check) = end else { Issue.record("not told"); continue }
                #expect(check.notice().title == "The alarm is still armed")
            }
        }
    }

    // MARK: - The record

    /// Taps that can't be read are as old as the file, and that is kept: a run that began after them isn't held up.
    @Test func lostTapsAreAsOldAsTheirFile() throws {
        let phone = Self.phone(), file = phone.folder.appendingPathComponent("ha-state.json")
        for _ in 0..<2 { _ = try phone.store.snapshot() }       // the second may still add what an old file lacks
        var stored = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        stored["personCommands"] = [House.panel: ["action": "disarm"]]
        try JSONSerialization.data(withJSONObject: stored).write(to: file)
        func written(_ date: Date) throws { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path) }
        try written(Date().addingTimeInterval(-3_600))
        for _ in 0..<2 {
            #expect(try phone.store.personCommand(House.panel, since: Date().addingTimeInterval(-1_800)) == nil)
            #expect(throws: (any Error).self) { try phone.store.personCommand(House.panel, since: Date().addingTimeInterval(-7_200)) }
            try written(Date())     // the first look has kept the time
        }
    }

    /// A record this version can't read, such as from before a field was added: the store still opens and the
    /// alarm can be disarmed. Taps that can't be read stop Goodnight's own commands, not the person's.
    @Test(arguments: ["hearthArm", "personCommands"]) func anUnreadableRecordLeavesTheAlarmWorking(record: String) async throws {
        let phone = Self.phone()
        phone.house.set(House.panel, "armed_away")
        #expect(try phone.store.claimHearthArm("a", entityID: House.panel, target: "armed_night", since: House.tap, now: House.tap))
        let file = phone.folder.appendingPathComponent("ha-state.json")
        var stored = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        if record == "hearthArm" {
            var arm = try #require(stored[record] as? [String: Any])
            #expect(arm.removeValue(forKey: "target") != nil)
            stored[record] = arm
        } else {
            stored[record] = [House.panel: ["action": "disarm"]]
        }
        try JSONSerialization.data(withJSONObject: stored).write(to: file)

        #expect(try phone.store.snapshot().config == phone.ha)
        if record == "hearthArm" {
            #expect(try phone.store.hearthArm(House.panel) == nil)
        } else {
            let runBegan = Date().addingTimeInterval(-60)      // when it was lost is the real time
            for _ in 0..<2 {
                #expect(throws: (any Error).self) { try phone.store.personCommand(House.panel, since: runBegan) }
                #expect(throws: (any Error).self) {
                    try phone.store.claimHearthArm("b", entityID: House.panel, target: "armed_night", since: runBegan, now: runBegan)
                }
                try phone.store.endHearthArm("a", .accepted)      // written once: still not taken for "no taps"
            }
            #expect(try phone.store.personCommand(House.panel, since: Date().addingTimeInterval(60)) == nil, "a later run isn't held up")
        }
        #expect(await phone.disarm() == .confirmed)
        #expect(phone.state == "disarmed" && phone.house.services() == [Self.disarm])
        #expect(try phone.store.personCommand(House.panel, since: House.tap)?.action == "disarm")
    }


    @Test func theArmAndTheTapSeeEachOther() throws {
        let phone = Self.phone(), t = House.tap, panel = House.panel
        #expect(try phone.store.claimHearthArm("a", entityID: panel, target: "armed_night", since: t, now: t))
        #expect(try phone.store.hearthArm(panel)?.ending == nil && phone.store.hearthArm("alarm_control_panel.other") == nil)
        try phone.store.endHearthArm("b", .accepted)
        #expect(try phone.store.hearthArm(panel)?.ending == nil, "another Arm's end")
        try phone.store.endHearthArm("a", .unknown)
        #expect(try phone.store.hearthArm(panel)?.ending == .unknown)
        try phone.store.endHearthArm("a", nil)
        #expect(try phone.store.hearthArm(panel) == nil)
        _ = try phone.store.beginAlarmOperation(expectedScope: "scope", expectedRevision: phone.store.snapshot().alarmRevision,
                                                entityID: panel, action: "disarm", now: t)
        #expect(try !phone.store.claimHearthArm("c", entityID: panel, target: "armed_night", since: t, now: t))
        #expect(try phone.store.hearthArm(panel) == nil)
        #expect(try phone.store.claimHearthArm("d", entityID: panel, target: "armed_night", since: t.addingTimeInterval(1), now: t))
        _ = try phone.store.saveConfig(HaConfig(baseUrl: "https://other.invalid", token: "inert", entityId: panel, lockId: ""))
        #expect(try phone.store.hearthArm(panel) == nil, "another home")
    }

    @Test func theCardIsWired() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Shared/AlarmActionRuntime.swift"), encoding: .utf8)
        let perform = try #require(source.components(separatedBy: "store.beginAlarmOperation(").last)
        func at(_ text: String) throws -> String.Index { try #require(perform.range(of: text), "\(text)").lowerBound }
        #expect(try at("disarm.began()") < at("await notify()"))
        #expect(try at("await notify()") < at("try await disarm?.lateArm(entityID)"), "the card says so before it waits")
        let card = try #require(perform.components(separatedBy: "private static func safetyReadings(").first)
        #expect(card.components(separatedBy: "client.callService(").count == 2, "one Disarm")
        #expect(try at("if disarm?.readsDisarmed == true {") < at("throw HaError(outcome == .rejected"))
        #expect(try at("unknown: {") < at("disarm?.sent()"))
        #expect(perform.contains("if left.value { disarm?.failed(error) }\n                            throw error"), "only a request that left")
        #expect(try at("disarm?.sent()") < at("disarm?.saw(reading)"))
        #expect(perform.contains("lateArm: lateArm)"))
        #expect(perform.contains("case .confirmed:\n                await disarm?.ended(confirmed: true)"))
        #expect(perform.components(separatedBy: "await disarm?.ended(confirmed: false)").count == 4, "each other ending")
        let shared = try String(contentsOf: root.appendingPathComponent("Shared/GoodnightShared.swift"), encoding: .utf8)
        #expect(shared.contains("title: $0.title, body: $0.body, after: $1)"))
        #expect(shared.contains("remove: { HouseNotify.remove(id: GoodnightAlert.id) }, tellsDisarm: { await disarmSuperseded() },\n        later: HouseNotify.later(id: GoodnightAlert.id))"))
        #expect(shared.contains("remove: { HouseNotify.remove(id: GoodnightAlert.disarmID) },\n        later: HouseNotify.later(id: GoodnightAlert.disarmID) { disarmHasItsOwn })"))
        #expect(shared.contains("alone: disarmStore.map { .init(entityID: entityID, alert: disarmAlert, runs: $0) }, safetyAlerts: disarmHasItsOwn)"))
        #expect(shared.contains("var disarmHasItsOwn: Bool { HouseFeaturesStore.safetyEnabled }"))
        #expect(shared.contains("guard disarmHasItsOwn else { return }      // switched off since it began\n            await HouseNotify.replace(id: GoodnightAlert.disarmID"))
        let page = try String(contentsOf: root.appendingPathComponent("Hearth/Settings/SafetyAlertsPage.swift"), encoding: .utf8)
        #expect(page.contains("HouseFeaturesStore.safetyEnabled = newValue\n                            if !newValue { ArmSafety.switchedOff() }"))
        #expect(shared.contains("await disarmAlert.settle(by: reading, home: config.baseUrl, store: disarmStore)"))
        #expect(shared.contains("[store, disarmStore].compactMap { (try? $0?.check())?.readAt }"))
        #expect(shared.contains("await alert.superseded(store: store) }\n        await disarmSuperseded()"))
        let intent = try String(contentsOf: root.appendingPathComponent("Shared/RunGoodnightIntent.swift"), encoding: .utf8)
        #expect(intent.contains("willArm: { ArmSafety.superseded(); await GoodnightShared.disarmSuperseded(waits) },"))
    }
}
