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
        private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("disarm-" + UUID().uuidString)
        private let lock = NSLock()
        private var all: [String] = []
        private var _looks = 0
        private var card: Task<AlarmActionResult?, Never>?

        init(_ house: House) {
            self.house = house
            ha = house.haConfig(garage: nil, lock: "")
            store = HaStateStore(directory: folder, initialConfig: ha, initialScope: "scope")
            runs = GoodnightRunStore(directory: folder)
        }
        deinit { try? FileManager.default.removeItem(at: folder) }

        var log: [String] { lock.withLock { all } }
        /// The notification as it stands: shown, or still to come. nil: none.
        var notice: String? { log.last.flatMap { $0 == "removed" ? nil : $0 } }
        /// How often the card looked whether the Arm had ended.
        var looks: Int { lock.withLock { _looks } }
        private func add(_ line: String) { lock.withLock { all.append(line) } }
        var alert: GoodnightAlert {
            GoodnightAlert(show: { self.add("\($1 == nil ? "now" : "later"): \($0.title) / \($0.body)") }, remove: { self.add("removed") })
        }

        func goodnight() async -> String {
            let clock = house.clock()
            return await alert.covering(clock, home: "home", store: runs) { ours in
                await self.house.run(ha: self.ha, clock: clock, ours: ours, commanded: { try self.store.personCommand($0, since: $1) }, arms: self.store)
            }
        }

        /// As `AlarmActionRuntime` does it. nil: it ended with an error.
        func disarm() async -> AlarmActionResult? {
            let now: @Sendable () -> Date = { self.house.clock().now }
            let client = house.client(ha), panel = House.panel
            let revision = try! store.snapshot().alarmRevision
            #expect((try? store.beginAlarmOperation(expectedScope: "scope", expectedRevision: revision, entityID: panel, action: "disarm", now: now())) != nil)
            let disarm = CardDisarm(store: store, alert: alert, runs: runs, now: now, sleep: {
                self.lock.withLock { self._looks += 1 }
                self.house.pass($0)
                try await Task.sleep(for: .milliseconds(3))      // the Goodnight beside it gets its turn
            })
            await disarm.began()
            let send: @Sendable (AlarmCommand) async throws -> Void = {
                try await client.callService(domain: $0.domain, service: $0.service, entityId: $0.entityID, isAuthorized: { true })
            }
            do {
                let late = try await disarm.lateArm(panel, again: send)
                let result = try await executeAlarmAction(entityID: panel, action: "disarm", isCurrent: { true },
                    read: { HaStateReading(entityID: panel, json: try await client.stateJson(panel), checkedAt: now()) },
                    send: { command in
                        try await widgetSendClassifying({ try await send(command) }, unknown: {})
                        disarm.sent()
                    },
                    observe: { disarm.saw($0) }, wait: { self.house.pass(2) }, lateArm: late)
                await disarm.ended(confirmed: result == .confirmed)
                return result
            } catch {
                await disarm.ended(confirmed: false)
                return nil
            }
        }

        func tap() { lock.withLock { card = Task { await self.disarm() } } }
        /// Until the card has looked `times` times, or a while if it never does.
        func waits(_ times: Int) async {
            for _ in 0..<2_000 where looks < times { try? await Task.sleep(for: .milliseconds(1)) }
            #expect(looks >= times, "the card waits for the Arm")
        }
        func tapped() async -> AlarmActionResult? { await lock.withLock { card }?.value }
        func settle() async { await alert.settle(by: house.alarmReading, home: "home", store: runs, now: house.clock().now) }
        var state: String? { AlarmState.fromJson(house.alarmReading.json)?.state }
    }

    /// The panel alone, with its commands taking `exit` to arm.
    private static func phone(_ exit: TimeInterval = 0, lost: Bool = false) -> Phone {
        let house = House([(id: House.panel, state: "disarmed", more: #","supported_features":7"#)])
        house.exitDelay = exit
        if lost { house.status = [armPath: 504] }
        return Phone(house)
    }

    /// Tapped at each point up to the Arm's own request: the Arm never leaves, and the Disarm is as always.
    @Test func beforeTheArmLeavesItNeverDoes() async {
        for at in 0..<5 {
            let phone = Self.phone()
            phone.house.before = {
                guard $0 == at else { return }
                let done = DispatchSemaphore(value: 0)
                Thread.detachNewThread { Task { #expect(await phone.disarm() == .confirmed); done.signal() } }
                done.wait()
            }
            let answer = await phone.goodnight()
            // Request 4 is the first reading after the Arm.
            #expect(phone.house.services() == (at < 4 ? [] : [Self.arm, Self.disarm]), "at \(at)")
            #expect(answer == (at < 4 ? "Goodnight didn't finish. You disarmed the alarm, so Goodnight didn't arm it."
                                      : "Goodnight didn't finish. The alarm isn't armed."))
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

    /// The Arm's reply is lost and it reaches the panel only after the Disarm: the card disarms once more.
    /// Later still, Goodnight's own readings find it, and the person is told.
    @Test(arguments: [(1.0, 2, nil), (8, 1, "now: The alarm is still armed / Your Disarm didn't go through. Check the alarm.")])
    func aLostArmThatLandsAfterTheDisarm(lands: TimeInterval, disarms: Int, notice: String?) async {
        let phone = Self.phone(lost: true)
        phone.house.armLands = lands
        phone.house.before = {
            guard $0 == 4 else { return }        // its first reading after the lost reply
            let done = DispatchSemaphore(value: 0)
            Thread.detachNewThread { Task { #expect(await phone.disarm() == .confirmed); done.signal() } }
            done.wait()
        }
        _ = await phone.goodnight()
        #expect(phone.house.services() == [Self.arm] + Array(repeating: Self.disarm, count: disarms))
        #expect(phone.notice == notice)
        #expect((phone.state == "disarmed") == (notice == nil))
    }

    /// Goodnight saw it arming, and then the card disarmed it: that reading is no Arm that came later.
    @Test func anArmSeenBeforeTheDisarmIsOver() async throws {
        let phone = Self.phone(60)
        phone.house.before = {
            guard $0 == 5 else { return }        // its second reading after the Arm
            let done = DispatchSemaphore(value: 0)
            Thread.detachNewThread { Task { #expect(await phone.disarm() == .confirmed); done.signal() } }
            done.wait()
        }
        #expect(await phone.goodnight() == "Goodnight didn't finish. The alarm isn't armed.")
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

    /// In the exit delay, with the run over: the Disarm is as always, and Goodnight's notice goes with it.
    @Test func duringTheExitDelay() async throws {
        let phone = Self.phone(60)
        #expect(await phone.goodnight() == "Alarm is arming.")
        #expect(phone.notice == "later: Goodnight / Couldn't confirm the alarm armed · Check again")
        #expect(await phone.disarm() == .confirmed)
        #expect(phone.house.services() == [Self.arm, Self.disarm] && phone.looks == 0)
        phone.house.pass(200)
        #expect(phone.state == "disarmed" && phone.notice == nil)
        #expect(try phone.runs.check() == nil)
    }

    /// The panel doesn't take the Disarm: twice at most, then one notification that says how it reads.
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
        #expect(disarms == (["armed_night", "arming"].contains(state) ? 2 : 1), "never a third")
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
        await phone.alert.disarmBegan(store: phone.runs, now: phone.house.clock().now)
        let waiting = "later: Couldn't confirm the alarm is disarmed / Check the alarm."
        #expect(phone.notice == waiting)
        phone.house.set(House.panel, "disarmed")
        await phone.settle()
        #expect(phone.notice == waiting, "nothing was sent yet")
        phone.house.set(House.panel, ends)
        await phone.settle()
        #expect(phone.notice == waiting)
        phone.house.pass(120)
        await phone.settle()
        #expect(phone.notice == notice)
        #expect(try phone.runs.check() == nil)
        #expect(try phone.runs.endings().allSatisfy { $0.value == 0 })
    }

    /// The run ends while the card's Disarm is still going: its notification is there before the run is over.
    @Test func aRunThatEndsDuringTheDisarmLeavesTheNotice() async throws {
        for exit in [0.0, 60] {
            let phone = Self.phone(exit)
            let clock = phone.house.clock()
            _ = await phone.alert.covering(clock, home: "home", store: phone.runs) { ours in
                let result = await phone.house.run(ha: phone.ha, clock: clock, ours: ours, arms: phone.store)
                await phone.alert.disarmBegan(store: phone.runs, now: clock.now)
                return result
            }
            #expect(phone.notice == "later: Couldn't confirm the alarm is disarmed / Check the alarm.")
            #expect(phone.log.count == 2, "never taken away in between")
            await phone.alert.disarmEnded(.off(clock.now), metArm: true, store: phone.runs, now: clock.now)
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

    /// Left by a run iOS ended: from 10 s on, or with the clock moved back, it holds nothing up.
    @Test(arguments: [10.0, 3_600, -5, -86_400]) func anOldRecordIsIgnored(age: TimeInterval) async throws {
        let phone = Self.phone()
        #expect(try phone.store.claimHearthArm("old", entityID: House.panel, since: House.tap, now: House.tap.addingTimeInterval(-age)))
        #expect(await requests(phone) == ["/api/states/" + House.panel])
    }

    /// Its end is never written: the Disarm goes 10 s after the Arm left, also if the clock is set back.
    @Test(arguments: [(1.0, 0.0), (1, -3_600), (0, -1)]) func anArmThatNeverEndsIsNotWaitedForLonger(age: TimeInterval, jump: TimeInterval) async throws {
        let phone = Self.phone()
        #expect(try phone.store.claimHearthArm("lost", entityID: House.panel, since: House.tap, now: House.tap.addingTimeInterval(-age)))
        phone.tap()
        await phone.waits(5)
        phone.house.pass(wall: jump, continuous: 0)
        #expect(await phone.tapped() == .confirmed)
        #expect(phone.house.services() == [Self.disarm], "sent though it reads disarmed")
        #expect(try #require(phone.house.commands.first).at <= 10.5)
        #expect(phone.looks <= 40)
        // An ending written late would be there by now: nothing earlier confirms it.
        if jump == 0 { #expect(phone.house.elapsed >= 14) }
    }

    // MARK: - The record

    @Test func theArmAndTheTapSeeEachOther() throws {
        let phone = Self.phone(), t = House.tap, panel = House.panel
        #expect(try phone.store.claimHearthArm("a", entityID: panel, since: t, now: t))
        #expect(try phone.store.hearthArm(panel)?.ending == nil && phone.store.hearthArm("alarm_control_panel.other") == nil)
        try phone.store.endHearthArm("b", .accepted)
        #expect(try phone.store.hearthArm(panel)?.ending == nil, "another Arm's end")
        try phone.store.endHearthArm("a", .unknown)
        #expect(try phone.store.hearthArm(panel)?.ending == .unknown)
        try phone.store.endHearthArm("a", nil)
        #expect(try phone.store.hearthArm(panel) == nil)
        _ = try phone.store.beginAlarmOperation(expectedScope: "scope", expectedRevision: phone.store.snapshot().alarmRevision,
                                                entityID: panel, action: "disarm", now: t)
        #expect(try !phone.store.claimHearthArm("c", entityID: panel, since: t, now: t))
        #expect(try phone.store.hearthArm(panel) == nil)
        #expect(try phone.store.claimHearthArm("d", entityID: panel, since: t.addingTimeInterval(1), now: t))
        _ = try phone.store.saveConfig(HaConfig(baseUrl: "https://other.invalid", token: "inert", entityId: panel, lockId: ""))
        #expect(try phone.store.hearthArm(panel) == nil, "another home")
    }

    @Test func theCardIsWired() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Shared/AlarmActionRuntime.swift"), encoding: .utf8)
        let perform = try #require(source.components(separatedBy: "store.beginAlarmOperation(").last)
        func at(_ text: String) throws -> String.Index { try #require(perform.range(of: text), "\(text)").lowerBound }
        #expect(try at("await disarm.began()") < at("await notify()"))
        #expect(try at("await notify()") < at("try await disarm?.lateArm(entityID)"), "the card says so before it waits")
        #expect(try at("isAuthorized: { isCurrent() && attempt.inTime(id: operation.id) }") < at("executeAlarmAction("))
        #expect(try at("unknown: {") < at("disarm?.sent()"))
        #expect(try at("disarm?.sent()") < at("disarm?.saw(reading)"))
        #expect(perform.contains("lateArm: lateArm)"))
        #expect(perform.contains("case .confirmed:\n                await disarm?.ended(confirmed: true)"))
        #expect(perform.components(separatedBy: "await disarm?.ended(confirmed: false)").count == 4, "each other ending")
        let shared = try String(contentsOf: root.appendingPathComponent("Shared/GoodnightShared.swift"), encoding: .utf8)
        #expect(shared.contains("title: $0.title, body: $0.body, after: $1)"))
    }
}
