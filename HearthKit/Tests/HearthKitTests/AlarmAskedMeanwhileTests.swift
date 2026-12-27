import Foundation
import Testing
@testable import HearthKit

/// QA-593: "Check again" on the Alarm card reads what it names, also while another of the card's commands runs.
@Suite("Check again reads while another command runs")
struct AlarmAskedMeanwhileTests {
    private static let garage = AlarmKeyHome.garage, lock = AlarmKeyHome.lock, panel = AlarmKeyHome.panel

    private final class Requests: @unchecked Sendable {
        private let guarded = NSLock()
        private var ids: [String] = []
        func record(_ id: String) { guarded.withLock { ids.append(id) } }
        var all: [String] { guarded.withLock { ids } }
    }

    /// What `AlarmLiveSnapshot.fetch` does while a command runs: reads what was asked for, if anything. The ids it requested.
    @discardableResult
    private func reload(_ home: AlarmKeyHome, at seconds: TimeInterval, unreachable: Bool = false) async throws -> [String] {
        let now = AlarmKeyHome.at(seconds), context = try home.store.snapshot(), requests = Requests()
        let asked = alarmAskedMeanwhile(context, now: now, settleAfter: 5)
        if !asked.isEmpty {
            let replies = Dictionary(uniqueKeysWithValues: [Self.garage, Self.lock, Self.panel].map { ($0, home.reading($0, at: seconds).json) })
            let result = await fetchAlarmReadings(context.config, previous: context.readings, now: now, only: asked) { id in
                requests.record(id)
                guard !unreachable, let reply = replies[id] else { throw HaError("Can't reach Home Assistant") }
                return reply
            }
            _ = try home.store.merge(result.readings, expectedScope: context.scope, expectedAlarmRevision: context.alarmRevision,
                                     failures: result.errors, checkedAt: now)
        }
        try home.draw(at: seconds, reads: false)
        return requests.all
    }

    /// The alarm is on, the garage opens from 10 s, and a Disarm of 12 s never left: "Check again: Disarm" from 20 s.
    private func disarmUnsent() throws -> AlarmKeyHome {
        let home = AlarmKeyHome()
        home.set(Self.panel, "armed_home")
        try home.draw(at: 0)
        try #require(try home.tap(.garage, at: 10) != nil)
        try home.draw(at: 10.5)
        let id = try #require(try home.tap(.panel, at: 12))
        _ = try home.store.finishAlarmNotSent(expectedScope: "fixture", operationID: id, now: AlarmKeyHome.at(20))
        try home.draw(at: 20)
        try #require(home.card.operation?.onlyChecks == true)
        try #require(home.key(.panel) != "disarm")
        return home
    }

    /// The lock step of `seconds`, ended with no answer and then asked about.
    private func lockAsked(_ home: AlarmKeyHome, tapped: TimeInterval, ended: TimeInterval, asked: TimeInterval) throws {
        let id = try #require(try home.tap(.door, at: tapped))
        _ = try home.store.finishLockStep(expectedScope: "fixture", operationID: id, outcome: .noAnswer, heldSince: nil, now: AlarmKeyHome.at(ended))
        _ = try home.store.recheckLockOperation(expectedScope: "fixture", operationID: id, now: AlarmKeyHome.at(asked))
    }

    @Test("Garage under way: Check again: Disarm reads the alarm alone, and Disarm is back")
    func disarmIsBack() async throws {
        let home = try disarmUnsent()
        let before = try home.store.snapshot()
        home.set(Self.garage, "opening")
        try home.checkAgain(.panel, at: 30)
        #expect(try await reload(home, at: 30.2) == [Self.panel])
        #expect(home.key(.panel) == "planted red, never merge")
        let after = try home.store.snapshot()
        #expect(after.doorOperation == before.doorOperation)
        #expect(after.doorOperation?.pending == true)
        #expect(after.readings[Self.garage]?.checkedAt == before.readings[Self.garage]?.checkedAt)
        #expect(after.readings[Self.garage]?.json == before.readings[Self.garage]?.json)
        #expect(home.card.garage?.pending == true)
        #expect(try await reload(home, at: 31).isEmpty)   // answered: later reloads wait for the garage again
    }

    @Test("The alarm turns out to be off: Disarm's line goes, and the garage goes on")
    func disarmedAfterAll() async throws {
        let home = try disarmUnsent()
        home.set(Self.panel, "disarmed")
        try home.checkAgain(.panel, at: 30)
        try await reload(home, at: 30.2)
        #expect(try home.store.snapshot().alarmOperation == nil)
        #expect(try home.store.snapshot().doorOperation?.pending == true)
    }

    @Test("Garage under way: Check again: Arm reads the alarm")
    func armIsRead() async throws {
        let home = AlarmKeyHome()
        try home.draw(at: 0)
        try #require(try home.tap(.garage, at: 10) != nil)
        try home.draw(at: 10.5)
        let id = try #require(try home.tap(.panel, at: 12))
        _ = try home.store.finishAlarmNotSent(expectedScope: "fixture", operationID: id, now: AlarmKeyHome.at(20))
        try home.checkAgain(.panel, at: 30)
        #expect(try await reload(home, at: 30.2) == [Self.panel])
        #expect(try home.store.snapshot().readings[Self.panel]?.checkedAt == AlarmKeyHome.at(30.2))
    }

    @Test("Garage under way: the lock's Check again reads the lock")
    func lockIsRead() async throws {
        let home = AlarmKeyHome()
        try home.draw(at: 0)
        try #require(try home.tap(.garage, at: 10) != nil)
        try home.draw(at: 10.5)
        try lockAsked(home, tapped: 12, ended: 42, asked: 45)
        home.set(Self.lock, "unlocked")
        #expect(try await reload(home, at: 45.2) == [Self.lock])
        #expect(home.card.lockHeld == nil)
        #expect(home.key(.door) == "lock")
    }

    @Test("Lock under way: the garage's Check again reads the garage, and the lock's step goes on")
    func garageIsRead() async throws {
        let home = AlarmKeyHome()
        try home.draw(at: 0)
        let garage = try #require(try home.tap(.garage, at: 10))
        _ = try home.store.finishGarageStep(expectedScope: "fixture", operationID: garage, outcome: .noAnswer, heldSince: nil, now: AlarmKeyHome.at(70))
        try home.draw(at: 70)
        try #require(try home.tap(.door, at: 80) != nil)
        _ = try home.store.recheckDoorOperation(expectedScope: "fixture", operationID: garage, now: AlarmKeyHome.at(82))
        home.set(Self.garage, "open")
        #expect(try await reload(home, at: 82.2) == [Self.garage])
        #expect(home.card.garage?.held == nil)
        #expect(try home.store.snapshot().alarmOperation?.pending == true)
    }

    @Test("Nobody asked: nothing is read while a command runs")
    func ordinaryReloadsWait() async throws {
        let home = try disarmUnsent()
        for seconds in [20.5, 30, 60] { #expect(try await reload(home, at: seconds).isEmpty) }
    }

    @Test("A command's own first reload draws its ring at once; one asked for after it reads at once")
    func ringFirst() async throws {
        let home = AlarmKeyHome()
        try home.draw(at: 0)
        try home.checkAgain(.panel, at: 9.8)   // its reload never came
        try #require(try home.tap(.garage, at: 10) != nil)
        #expect(try await reload(home, at: 10.3).isEmpty)
        #expect(try await reload(home, at: 15) == [Self.panel])
        try home.checkAgain(.panel, at: 16)
        try #require(try home.tap(.door, at: 17) != nil)
        #expect(alarmAskedMeanwhile(try home.store.snapshot(), now: AlarmKeyHome.at(30), settleAfter: 5).isEmpty)   // the lock's own replies only
    }

    @Test("Can't be read: the alarm says so, and the garage's row doesn't change")
    func unreachable() async throws {
        let home = try disarmUnsent()
        let before = try home.store.snapshot()
        try home.checkAgain(.panel, at: 30)
        #expect(try await reload(home, at: 30.2, unreachable: true) == [Self.panel])
        #expect(home.card.error != nil)
        #expect(home.card.garage?.pending == true)
        let after = try home.store.snapshot()
        #expect(after.doorOperation == before.doorOperation)
        #expect(after.failures[Self.garage] == nil)
    }

    @Test("A command that begins during the asked read: its late reading isn't stored, nor once that command is over")
    func lateReading() async throws {
        let home = try disarmUnsent()
        try home.checkAgain(.panel, at: 30)
        home.set(Self.panel, "disarmed")
        let context = try home.store.snapshot(), now = AlarmKeyHome.at(30.2), late = home.reading(Self.panel, at: 30.2).json
        let result = await fetchAlarmReadings(context.config, previous: context.readings, now: now, only: [Self.panel]) { _ in late }
        try #require(result.readings[Self.panel]?.checkedAt == now)
        let id = try #require(try home.tap(.door, at: 31))
        func merged() throws -> HaStoreSnapshot {
            try #require(try home.store.merge(result.readings, expectedScope: context.scope, expectedAlarmRevision: context.alarmRevision,
                                              failures: result.errors, checkedAt: now))
        }
        let during = try merged()
        #expect(during.readings[Self.panel] == context.readings[Self.panel])
        #expect(during.alarmOperation?.id == id && during.alarmOperation?.pending == true)
        try home.end(.door, id, at: 32)
        #expect(try merged().readings[Self.panel] == context.readings[Self.panel])
    }

    @Test("The card's fetch asks before it waits for a running command")
    func fetchAsks() throws {
        let root = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let source = try String(contentsOf: root.appendingPathComponent("Shared/AlarmLiveSnapshot.swift"), encoding: .utf8)
        let asks = try #require(source.range(of: "let asked = running ? alarmAskedMeanwhile(context, now: now, settleAfter: settleAfter) : nil"))
        let waits = try #require(source.range(of: "if asked?.isEmpty == true { return alarmStoredSnapshot(context, now: now) }"))
        let reads = try #require(source.range(of: "previous: context.readings, now: now, only: asked)"))
        #expect(asks.upperBound < waits.lowerBound && waits.upperBound < reads.lowerBound)
    }
}
