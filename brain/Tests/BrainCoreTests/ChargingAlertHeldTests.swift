import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-107: a charging alert waits until power.json says it was told (#279). The move-by alert was
/// lost when no save worked in its 15 minutes, nothing said an alert was held, and a save that
/// landed during a failed one's log line could mark it told, unsent.
@Suite(.serialized) struct ChargingAlertHeldTests {
    typealias P = PowerTrackTests
    static let said = "Charging alert: Move your car by"
    static let held = "Charging alert held (move by): power.json could not be saved"

    /// Charging, a second before the move-by alert is due; `sync` is power.json's directory flush.
    static func beforeMoveBy(_ sync: @escaping OwnerOnlyFile.DirectorySync) async throws -> (h: RuntimeHarness, moveBy: Date) {
        let h = try await P.charging(shared: [], directorySync: sync)
        h.stub.setDefault(.chargingDetail, .http(200, body: P.chargingDetail(
            now: h.clock.now(), elapsed: 600, kw: 6.6, points: P.series(dropAt: 4000, until: 540))))
        await h.runFor(31)
        let moveBy = try #require(await h.runtime.phoneView(at: h.clock.now())?.chargingPower?.moveBy)
        h.clock.set(moveBy - PowerRules.moveByLead - 1)
        return (h, moveBy)
    }

    static func count(_ h: RuntimeHarness, _ words: String) -> Int { h.logs.lines.filter { $0.contains(words) }.count }

    @Test func savesFailingForTheWholeWindowStillSendTheMoveByOnceBeforeIt() async throws {
        let failing = HeldFlag()
        failing.on = false
        let (h, moveBy) = try await Self.beforeMoveBy { _ in failing.on ? EIO : 0 }
        defer { h.cleanup() }
        failing.on = true
        await h.runFor(9 * 60)
        #expect(Self.count(h, Self.said) == 0, "held while a save may still work")
        #expect(Self.count(h, Self.held) == 1, "and said once, not at every step")
        await h.runFor(moveBy.timeIntervalSince(h.clock.now()) - 1)
        #expect(Self.count(h, Self.said) == 1, "sent before the move-by, unsaved")
        await h.runFor(300)
        #expect(Self.count(h, Self.said) == 1, "once")
    }

    /// The other save is queued while the first one fails, and runs at the failure's log line.
    @Test func aSaveThatLandsDuringAFailedOneDoesNotLoseTheAlert() async throws {
        let race = RacingSave()
        let (h, _) = try await Self.beforeMoveBy { _ in race.flush() }
        defer { h.cleanup() }
        h.clock.advance(2)
        let runtime = h.runtime
        race.arm { await runtime.keepPowerIfChanged() }
        await h.runtime.alertMoveByIfDue()
        await race.finished()
        #expect(await h.runtime.powerKeptOnDisk?.moveByTold == true, "the other save kept it as told")
        #expect(await h.runtime.power.moveByTold == true, "so memory agrees")
        #expect(Self.count(h, Self.said) == 1, "and it was told")
    }

    /// Another session begins while the last chance's save fails: the old one's alert is not told for it.
    @Test func anAlertIsNeverToldForAnotherSession() async throws {
        let race = RacingSave()
        let (h, moveBy) = try await Self.beforeMoveBy { _ in race.flush() }
        defer { h.cleanup() }
        h.clock.set(moveBy - 60)
        let runtime = h.runtime
        race.arm { await runtime.beginOtherSession() }
        await h.runtime.alertMoveByIfDue()
        await race.finished()
        #expect(await h.runtime.power.sessionId == AccountRuntime.otherSession)
        #expect(Self.count(h, Self.said) == 0 && Self.count(h, Self.held) == 0)
        #expect(await h.runtime.power.moveByTold == false, "the new session's own alert is still to come")
    }

    @Test func aHeldNotDrawingAlertIsSaidOnceToo() async throws {
        typealias F = PowerNotDrawingFlapTests
        let failing = HeldFlag()
        failing.on = false
        let (h, session) = try await F.charging(F.stopResume, directorySync: { _ in failing.on ? EIO : 0 })
        defer { h.cleanup() }
        var taken = 0
        _ = await F.run(h, session, until: 45, taken: &taken)
        failing.on = true
        _ = await F.run(h, session, until: 56, taken: &taken)
        #expect(Self.count(h, "Charging alert held (not drawing): power.json could not be saved") == 1)
        #expect(await PowerNotDrawingAlertTests.alerts(h).isEmpty, "it has no deadline: it waits for a save")
    }
}

private extension AccountRuntime {
    static let otherSession: Int64 = 4242

    func beginOtherSession() -> Bool {
        power = PowerTrack()
        power.sessionId = Self.otherSession
        return true
    }
}

/// Fails one directory flush, starting `other` and giving it time to queue on the runtime first.
final class RacingSave: @unchecked Sendable {
    private let lock = NSLock()
    private var other: (@Sendable () async -> Bool)?
    private var task: Task<Bool, Never>?

    func arm(_ other: @escaping @Sendable () async -> Bool) { lock.withLock { self.other = other } }

    func flush() -> Int32 {
        guard let work = lock.withLock({ () -> (@Sendable () async -> Bool)? in
            defer { other = nil }
            return other
        }) else { return 0 }
        let running = DispatchSemaphore(value: 0)
        let started = Task(priority: .high) {
            running.signal()
            return await work()
        }
        lock.withLock { task = started }
        // Running first, however busy the machine is; then a moment to queue on the runtime.
        _ = running.wait(timeout: .now() + 20)
        Thread.sleep(forTimeInterval: 0.2)
        return EIO
    }

    func finished() async { _ = await lock.withLock { task }?.value }
}
