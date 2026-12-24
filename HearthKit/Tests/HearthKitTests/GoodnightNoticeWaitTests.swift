import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// A Goodnight waits for iOS to take its notices once in all, not once for each (QA-407): its Arm left up to 11 s late, and
/// iOS ends a run after about 30 s.
@Suite("Goodnight waits for its notices once in all (QA-407)", .serialized)
struct GoodnightNoticeWaitTests {
    typealias House = GoodnightHouse
    private static let night = "/api/services/alarm_control_panel/alarm_arm_night"
    private final class Noted<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value
        init(_ value: Value) { stored = value }
        var value: Value { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
        func change(_ body: (inout Value) -> Void) { lock.withLock { body(&stored) } }
    }

    /// Notices that iOS answers only once the Arm has gone. If none of that happens for a long while, it answers them all, and `waitedFor`
    /// says that the Arm waited for them: no clock decides, so a busy Mac can't.
    private final class SlowIos: @unchecked Sendable {
        private let lock = NSLock()
        private var (released, gaveUp, names) = (false, false, Set<String>())
        var waitedFor: Bool { lock.withLock { gaveUp } }
        var asked: Set<String> { lock.withLock { names } }
        func armLeft() { lock.withLock { released = true } }
        func takes(_ name: String) async {
            lock.withLock { _ = names.insert(name) }
            for _ in 0..<4_000 {
                if lock.withLock({ released }) { return }
                try? await Task.sleep(for: .milliseconds(5))
            }
            lock.withLock { if !released { (released, gaveUp) = (true, true) } }
        }
    }

    /// iOS takes no notice until the Arm has gone. All the run's notices share one short wait here; each one's own limit is so
    /// long that a notice waiting on that would never let the Arm go.
    @Test(arguments: [["cover.test_left"], ["cover.test_left", "cover.test_right"]])
    func theArmLeavesInTimeHoweverManyNoticesIosIsSlowWith(garages: [String]) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("goodnight-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let house = House(garages.map { House.cover($0, "open", name: $0) } + House.secure)
        let store = GoodnightRunStore(directory: folder), clock = house.clock(), ha = house.haConfig(doors: garages, garage: nil)
        let ios = SlowIos(), waits = NoticeWaits(.milliseconds(50)), usedUp = Noted(false), armedAfter = Noted<Duration?>(nil)
        var own = GoodnightAlert(show: { _, _ in await ios.takes("own") }, remove: {})
        var doors = GoodnightGarageAlert(show: { _, _ in await ios.takes("garages") }, remove: {})
        (own.scheduleLimit, doors.limit) = (.seconds(600), .seconds(600))
        let began = ContinuousClock.now
        house.onItsWay = {
            guard $0 == Self.night else { return }
            armedAfter.value = began.duration(to: .now)
            usedUp.value = waits.isUsedUp
            ios.armLeft()
        }
        _ = await own.covering(clock, home: "home", store: store, steps: GoodnightRuntime.steps(config: GoodnightConfig(enabled: true), haConfig: ha), waits: waits) { [doors] ours, open in
            await house.run(ha: ha, clock: clock, ours: ours, open: open, watch: doors.watch(home: "home", store: store, waits: waits))
        }
        ios.armLeft()
        #expect(house.services().filter { $0 == "cover/close_cover" }.count == garages.count && house.isArmed)
        #expect(!ios.waitedFor, "the Arm left before iOS had answered any of them")
        #expect(usedUp.value, "and the one wait they share was over by then, so none after it was waited for")
        let after = try #require(armedAfter.value)
        print("QA-407: \(garages.count) garage(s): the Arm left after \(after)")
    }

    /// 2 s in all. Used up, a notice still goes to iOS, and nothing waits for it, also if iOS never answers.
    @Test func aUsedUpWaitWaitsForNothing() async {
        #expect(!NoticeWaits().isUsedUp && NoticeWaits().left == .seconds(2))
        let waits = NoticeWaits(.milliseconds(20)), ios = SlowIos()
        await waits.wait { await ios.takes("first") }
        let left = waits.left
        #expect(waits.isUsedUp)
        for name in ["second", "third"] {
            await waits.wait { await ios.takes(name) }
            #expect(waits.left == left, "a wait for the \(name) would have counted")
        }
        #expect(!ios.waitedFor)
        for _ in 0..<2_000 where ios.asked.count < 3 { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(ios.asked == ["first", "second", "third"], "each went to iOS")
        ios.armLeft()
    }

    /// As the app runs it: Goodnight's own notice, two garages' and the one that ends an earlier Disarm share one wait of 2 s.
    @Test func allOfARunsNoticesTogetherHoldTheArmUpTwoSecondsAtMost() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("goodnight-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let garages = ["cover.test_left", "cover.test_right"]
        let house = House(garages.map { House.cover($0, "open", name: $0) } + House.secure)
        let store = GoodnightRunStore(directory: folder), disarms = GoodnightRunStore(directory: folder.appendingPathComponent("Disarm"))
        let clock = house.clock(), ha = house.haConfig(doors: garages, garage: nil)
        _ = try disarms.disarmAlone(House.panel, home: "home", now: House.tap.addingTimeInterval(-20))
        let ios = SlowIos(), usedUp = Noted(false), armedAfter = Noted<Duration?>(nil)
        var own = GoodnightAlert(show: { _, _ in await ios.takes("own") }, remove: { await ios.takes("own") })
        var disarm = GoodnightAlert(show: { _, _ in await ios.takes("disarm") }, remove: { await ios.takes("disarm") })
        var doors = GoodnightGarageAlert(show: { _, _ in await ios.takes("garages") }, remove: { await ios.takes("garages") })
        // A notice that waited on its own limit, not on the shared wait, would never let the Arm go.
        (own.scheduleLimit, disarm.scheduleLimit, doors.limit) = (.seconds(600), .seconds(600), .seconds(600))
        let waits = NoticeWaits()
        let began = ContinuousClock.now
        house.onItsWay = {
            guard $0 == Self.night else { return }
            armedAfter.value = began.duration(to: .now)
            usedUp.value = waits.isUsedUp
            ios.armLeft()
        }
        _ = await own.covering(clock, home: "home", store: store, steps: GoodnightRuntime.steps(config: GoodnightConfig(enabled: true), haConfig: ha), waits: waits) { [doors, disarm] ours, open in
            await house.run(ha: ha, clock: clock, ours: ours, open: open, watch: doors.watch(home: "home", store: store, waits: waits),
                            willArm: { await disarm.superseded(store: disarms, now: clock.now, waits: waits) })
        }
        ios.armLeft()
        let all: Set = ["own", "disarm", "garages"]      // one that nothing waits for may begin after the run
        for _ in 0..<2_000 where ios.asked != all { try await Task.sleep(for: .milliseconds(5)) }
        #expect(ios.asked == all, "iOS was slow with each of them")
        #expect(house.services().filter { $0 == "cover/close_cover" }.count == 2 && house.isArmed)
        let after = try #require(armedAfter.value)
        print("QA-407: all notices, one wait of 2 s: the Arm left after \(after)")
        #expect(after >= .milliseconds(1_950), "it gave them their 2 s: \(after)")
        #expect(!ios.waitedFor && usedUp.value, "and no more: it left before iOS had answered, with the one wait used up")
    }

    /// The notice before the Arm takes 2 s and the sign-in's renewal 2.5 s: the Arm still leaves within 5 s of the panel's reading.
    /// A renewal of more than about 3 s after such a notice is too late, and the Arm isn't sent: a known limit.
    @Test func theArmLeavesInTimeAfterASlowNoticeAndASlowRenewal() async throws {
        let house = House(), panel = "/api/states/" + House.panel
        house.before = { _ in if house.paths.last == panel, !house.paths.contains(Self.night) { house.pass(2.5) } }
        let result = await house.run(ha: house.haConfig(garage: nil), open: { names in
            guard names == [GoodnightNotice.alarm] else { return }
            for _ in 0..<2_000 where house.paths.last != panel { try? await Task.sleep(for: .milliseconds(5)) }
            try? await Task.sleep(for: .milliseconds(200))      // the run has the reading
            house.pass(2)
        })
        let arm = try #require(house.commands.first { $0.service == "alarm_control_panel/alarm_arm_night" })
        #expect(arm.readAge > 4.4 && arm.readAge < 5, "both waits fell between the reading and the Arm: \(arm.readAge)")
        #expect(house.isArmed && result.completed)
    }

    /// The run's wait is used up, and iOS takes the garages' notices late, the oldest last: what is on record then wins.
    @Test(arguments: [false, true]) func theLastGarageStateWinsOnceTheWaitIsUsedUp(another: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("goodnight-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = GoodnightRunStore(directory: folder), log = Noted<[String]>([]), taken = Noted(false)
        let turns = Turns()
        let slow: @Sendable (String) async -> Void = { line in
            let mine = turns.enter()
            for _ in 0..<4_000 where !taken.value || !turns.isNewest(mine) { try? await Task.sleep(for: .milliseconds(2)) }
            log.change { $0.append(line) }
            turns.leave(mine)
        }
        let watch = GoodnightGarageAlert(show: { notice, _ in await slow(notice.title) }, remove: { await slow("removed") })
            .watch(home: "home", store: store, waits: NoticeWaits(.milliseconds(20)))
        #expect(await watch.began("cover.test_left", House.tap))
        await turns.has(1)
        await watch.ended("cover.test_left", House.tap, House.tap.addingTimeInterval(5))
        await turns.has(2)
        if another {
            #expect(await watch.began("cover.test_right", House.tap.addingTimeInterval(6)))
            await turns.has(3)
        }
        #expect(log.value.isEmpty, "nothing waited for iOS")
        taken.value = true
        // Each late one, and once more for each that isn't what is on record by then.
        let (wins, calls) = another ? (GarageSafetyText.unconfirmed, 5) : ("removed", 3)
        for _ in 0..<1_000 where log.value.count < calls || !turns.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        // The garages' notices read the same, so the number of calls shows that each late one was put right.
        #expect(log.value.count == calls && log.value.last == wins && turns.isEmpty, "\(log.value)")
        #expect(try store.garages()?.doors.map(\.id) == (another ? ["cover.test_right"] : nil))
    }

    /// The calls iOS hasn't answered yet, by when they came.
    private final class Turns: @unchecked Sendable {
        private let lock = NSLock()
        private var (last, open) = (0, Set<Int>())
        func enter() -> Int { lock.withLock { last += 1; open.insert(last); return last } }
        func leave(_ turn: Int) { lock.withLock { _ = open.remove(turn) } }
        func isNewest(_ turn: Int) -> Bool { lock.withLock { open.max() == turn } }
        var isEmpty: Bool { lock.withLock { open.isEmpty } }
        func has(_ count: Int) async {
            for _ in 0..<2_000 where lock.withLock({ last }) < count { try? await Task.sleep(for: .milliseconds(5)) }
            #expect(lock.withLock { last } == count, "each one was handed to iOS")
        }
    }

    /// The notice from before the Arm goes to iOS while Goodnight reads the panel. Only the Arm itself waits for it.
    @Test func theNoticeBeforeTheArmGoesUpDuringTheReading() async {
        let house = House()
        let ha = house.haConfig(garage: nil)
        let (read, early, shown) = (Noted(false), Noted(false), Noted(0))
        _ = await house.run(ha: ha, open: { names in
            guard names == [GoodnightNotice.alarm] else { return }
            shown.change { $0 += 1 }
            for _ in 0..<400 where !house.paths.contains("/api/states/" + House.panel) { try? await Task.sleep(for: .milliseconds(5)) }
            read.value = house.paths.contains("/api/states/" + House.panel)
            try? await Task.sleep(for: .milliseconds(100))
            early.value = house.paths.contains(Self.night)
        })
        #expect(shown.value == 1)
        #expect(read.value, "the reading doesn't wait for the notice")
        #expect(!early.value, "the Arm does")
        #expect(house.isArmed)
    }

    /// With no Arm to send, the notice from before it still never comes after the run's end.
    @Test func withNoArmToSendTheNoticeIsStillDoneFirst() async {
        let house = House()
        let done = Noted(false)
        house.onItsWay = { if $0 == "/api/services/lock/lock" { house.set(House.panel, "armed_night") } }
        _ = await house.run(ha: house.haConfig(garage: nil), open: { names in
            guard names == [GoodnightNotice.alarm] else { return }
            try? await Task.sleep(for: .milliseconds(150))
            done.value = true
        })
        #expect(done.value)
        #expect(!house.paths.contains(Self.night))
    }

    @Test func theAppGivesTheRunOneWait() throws {
        func source(_ path: String) throws -> String {
            try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../" + path), encoding: .utf8)
        }
        let intent = try source("Shared/RunGoodnightIntent.swift")
        #expect(intent.components(separatedBy: "NoticeWaits(").count == 2, "one for the whole run")
        #expect(intent.components(separatedBy: "waits: waits)").count == 3, "Goodnight's own notices and its garages'")
        #expect(intent.contains("await GoodnightShared.disarmSuperseded(waits)"), "and the earlier Disarm's")
    }

    /// The card's garage key, wired as `DoorActionRuntime` does it (`theCardsGarageKeyReadsMeanwhile` holds the app to that), with
    /// iOS silent: a garage that is shut already sends nothing and waits for nothing. An open one's Close goes after the notice.
    @Test(arguments: [false, true]) func theCardsGarageKeyWaitsForTheNoticeOnlyToSend(isOpen: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("goodnight-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = GoodnightRunStore(directory: folder), log = Noted<[String]>([]), taken = Noted(false)
        let ha = ProgressFakeHa(entityID: "cover.test_left", initial: isOpen ? "open" : "closed")
        ha.onSend = { _ in [(0.3, "closed")] }
        let silent = GoodnightGarageAlert(show: { _, _ in }, remove: {
            for _ in 0..<4_000 where !taken.value { try? await Task.sleep(for: .milliseconds(5)) }
            log.change { $0.append("removed") }
        })
        #expect(await silent.watch(home: "home", store: store).began(ha.entityID, ha.now))
        let superseded = Task { [now = ha.now] in await silent.superseded(ha.entityID, home: "home", store: store, now: now) }
        let reads = Noted(0)
        let step = Task {
            try await runGarageStep(entityID: ha.entityID, action: "close", startedAt: ha.now, isCurrent: { true }, claimDispatch: { _ in .claimed },
                read: { reads.change { $0 += 1 }; return try ha.reading() },
                send: { command in
                    await superseded.value
                    log.change { $0.append("sent") }
                    try ha.send(command.service)
                },
                sleep: { ha.advance($0) }, now: { ha.now })
        }
        if isOpen {
            for _ in 0..<2_000 where reads.value == 0 { try await Task.sleep(for: .milliseconds(5)) }
            #expect(reads.value == 1, "the reading doesn't wait")
            taken.value = true
        }
        #expect(try await step.value == .confirmed)
        #expect(ha.sends == (isOpen ? ["close_cover"] : []))
        #expect(log.value == (isOpen ? ["removed", "sent"] : []), "shut already: its end waited for nothing")
        taken.value = true
        await superseded.value
        for _ in 0..<2_000 where log.value.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(log.value.first == "removed" && log.value.count == (isOpen ? 2 : 1), "Goodnight's notice about it goes either way")
        #expect(try store.garages() == nil)
    }

    /// The card's garage key: Goodnight's notice about it changes while the door is read, and only the command waits.
    @Test func theCardsGarageKeyReadsMeanwhile() throws {
        let door = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../Shared/DoorActionIntent.swift"), encoding: .utf8)
        let run = try #require(door.components(separatedBy: "private static func run(store: HaStateStore").last)
        let starts = try #require(run.range(of: "let superseded = Task { await GoodnightShared.garageSuperseded(entityID, home: config.baseUrl) }"))
        let reads = try #require(run.range(of: "read: {")), waits = try #require(run.range(of: "await superseded.value"))
        let sends = try #require(run.range(of: "try await client.callService("))
        #expect(starts.lowerBound < reads.lowerBound && reads.lowerBound < waits.lowerBound && waits.lowerBound < sends.lowerBound)
    }
}
