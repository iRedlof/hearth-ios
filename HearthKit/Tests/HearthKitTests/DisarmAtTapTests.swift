import Foundation
import Testing
@testable import HearthKit

/// A tap on a Disarm that still rests reads the alarm once: in the entry delay, or while it goes off, that tap is the Disarm.
/// Times are seconds since the card with Disarm was handed over.
@Suite("A tap on a resting Disarm reads the alarm, and disarms only in the entry delay or when it goes off")
struct DisarmAtTapTests {
    private static let panel = ArmHoldHome.panel, scope = "fixture"
    private static func reading(_ state: String, at seconds: TimeInterval) -> HaStateReading { ArmHoldHome.reading(panel, state, at: seconds) }

    /// The time, and how often the alarm was asked.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var seconds: TimeInterval, asked = 0
        init(_ seconds: TimeInterval) { self.seconds = seconds }
        var date: Date { lock.withLock { ArmHoldHome.at(seconds) } }
        var now: TimeInterval { lock.withLock { seconds } }
        var reads: Int { lock.withLock { asked } }
        func pass(_ more: TimeInterval) { lock.withLock { seconds += more; asked += 1 } }
    }

    /// The card shows Disarm where the Arm keys stood: armed elsewhere, or by this card's own Arm.
    private func resting(_ state: String = "armed_away", ownArm: Bool = false) throws -> ArmHoldHome {
        let home = ArmHoldHome()
        try home.draw(at: -600)
        if ownArm {
            let id = try #require(try home.tap("armAway", at: -3))
            _ = try #require(try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: id, end: .confirmed, now: ArmHoldHome.at(-1)))
        }
        home.set(Self.panel, state)
        try home.draw(at: 0)
        #expect(home.card.actions == [.disarm] && home.card.disarmDimmed == true)
        return home
    }

    /// A tap on this key of the card as drawn; the alarm answers after `takes`, `says` nil: not at all.
    private func tap(_ home: ArmHoldHome, _ action: String = "disarm", at clock: Clock, says state: String?, takes: TimeInterval = 0.3,
                     meanwhile: @escaping @Sendable () async throws -> Void = {}) async throws -> AlarmTap? {
        try await home.store.beginAlarmTap(expectedScope: home.card.requestScope, expectedRevision: home.card.alarmRevision, entityID: Self.panel,
                                           action: action, now: { clock.date }, instant: { Self.answered }, read: {
            clock.pass(takes)
            do { try await meanwhile() } catch { Issue.record(error) }
            guard let state else { throw HaError("Can't reach home") }
            return Self.reading(state, at: clock.now)
        })
    }

    private static let answered = ContinuousClock().now
    private final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var times: [TimeInterval] = [], looks = 0
        var at: [TimeInterval] { lock.withLock { times } }
        /// How often the step asked the alarm before its send.
        var asked: Int { lock.withLock { looks } }
        func look() { lock.withLock { if times.isEmpty { looks += 1 } } }
        func send(_ seconds: TimeInterval) { lock.withLock { times.append(seconds) } }
    }

    /// Runs the step this tap began, `later` after the tap's answer came. The home needs `takes` for each answer.
    private func run(_ tap: AlarmTap, _ store: HaStateStore, at clock: Clock, takes: TimeInterval = 0.3, later: Duration = .zero,
                     onUse: @escaping @Sendable () -> Void = {}, onRead: @escaping @Sendable () -> Void = {}) async throws -> Sent {
        let sent = Sent(), operation = try #require(tap.started.alarmOperation), start = Self.answered
        let nobody = ArmNoticeKeeper(enabled: { false }, add: { _, _, _, _ in }, remove: { _, _ in }, failed: { _ in })
        _ = try await runAlarmStep(store: store, started: tap.started, operation: operation,
            clock: WidgetDispatchClock(tap: clock.date, now: { (clock.date, start) }, start: start), notices: nobody,
            signals: AlarmStepSignals(handedOver: {}, answered: {}), tapLook: tap.look, instant: { onUse(); return start + later }, looks: 1, now: { clock.date },
            read: {
                onRead()
                sent.look()
                clock.pass(takes)
                return Self.reading(sent.at.isEmpty ? "triggered" : "disarmed", at: clock.now)
            },
            send: { _, isAuthorized in if isAuthorized() { sent.send(clock.now) } }, wait: {}, redraw: {})
        return sent
    }

    @Test("The tap's own answer is the look before the send: however slow the home is, the one Disarm leaves right after it, and only the next look asks again",
          arguments: [0.3, 1.2], ["pending", "triggered"])
    func leavesAtOnce(takes: TimeInterval, state: String) async throws {
        let home = try resting(), clock = Clock(1), tap = try #require(try await tap(home, at: clock, says: state, takes: takes))
        let sent = try await run(tap, home.store, at: clock, takes: takes)
        #expect(sent.at == [1 + takes] && sent.asked == 0 && clock.reads == 2)
        #expect(try home.store.snapshot().alarmOperation == nil)
    }

    @Test("An answer that is a second old, or from the future, is asked again before the send", arguments: [(0, 0), (999, 0), (1_000, 1), (60_000, 1), (-1, 1)])
    func oldAnswer(milliseconds: Int, asked: Int) async throws {
        let home = try resting(), clock = Clock(1), tap = try #require(try await tap(home, at: clock, says: "triggered"))
        let sent = try await run(tap, home.store, at: clock, later: .milliseconds(milliseconds))
        #expect(sent.at.count == 1 && sent.asked == asked)
        #expect(try home.store.snapshot().alarmOperation == nil)       // `home`: its folder must stay until here
    }

    @Test("A command that began or ended since the alarm was asked: it is asked again before the send", arguments: ["lock ends", "lock begins", "Goodnight's Arm"])
    func commandBetween(what: String) async throws {
        let home = ArmHoldHome(), store = home.store, clock = Clock(1)
        home.set(ArmHoldHome.lock, "unlocked")
        try home.draw(at: -600)
        home.set(Self.panel, "armed_away")
        try home.draw(at: 0)
        let keeper = ArmNoticeKeeper(enabled: { true }, add: { _, _, _, _ in }, remove: { _, _ in }, failed: { _ in })
        let lock = what == "lock ends" ? try home.tap("lock", at: 0.5, on: ArmHoldHome.lock) : nil, number = try store.snapshot().alarmRevision
        if what == "Goodnight's Arm" { await keeper.goodnightBegan("run", entityID: Self.panel, action: "armNight", at: ArmHoldHome.at(-20), store: store) }
        let tapped = try await tap(home, at: clock, says: "triggered", meanwhile: {
            switch what {
            case "lock ends":
                let step = try #require(lock)
                _ = try #require(try store.finishLockStep(expectedScope: Self.scope, operationID: step, outcome: nil, heldSince: nil, now: ArmHoldHome.at(1.2)))
            case "lock begins":
                _ = try #require(try store.beginAlarmOperation(expectedScope: Self.scope, expectedRevision: number, entityID: ArmHoldHome.lock, action: "lock",
                                                               now: ArmHoldHome.at(1.1)))
            default: keeper.goodnightSends("run", action: "armNight", at: ArmHoldHome.at(1.1), reading: nil, store: store)
            }
        })
        let begun = try #require(tapped)
        let sent = try await run(begun, store, at: clock)
        #expect(begun.byReading && sent.at.count == 1 && sent.asked == 1)
        #expect(try home.store.snapshot().alarmOperation == nil)
    }

    @Test("Goodnight's Arm leaves after this Disarm began: the alarm is asked again before the send")
    func commandAfter() async throws {
        let home = try resting(), store = home.store, clock = Clock(1)
        let keeper = ArmNoticeKeeper(enabled: { true }, add: { _, _, _, _ in }, remove: { _, _ in }, failed: { _ in })
        await keeper.goodnightBegan("run", entityID: Self.panel, action: "armNight", at: ArmHoldHome.at(-20), store: store)
        let begun = try #require(try await tap(home, at: clock, says: "triggered"))
        #expect(begun.look != nil)
        keeper.goodnightSends("run", action: "armNight", at: ArmHoldHome.at(1.4), reading: nil, store: store)
        let sent = try await run(begun, store, at: clock)
        #expect(sent.at.count == 1 && sent.asked == 1)
        #expect(try home.store.snapshot().alarmOperation == nil)
    }

    @Test("The store can't be read at the moment the answer would count: the alarm is asked, and the one Disarm still leaves")
    func unreadable() async throws {
        let home = try resting(), clock = Clock(1), begun = try #require(try await tap(home, at: clock, says: "triggered"))
        nonisolated(unsafe) let file = home
        @Sendable func version(_ number: Int) { do { try file.editFile { $0["version"] = number } } catch { Issue.record(error) } }
        let sent = try await run(begun, home.store, at: clock, onUse: { version(2) }, onRead: { version(1) })
        #expect(sent.at.count == 1 && sent.asked == 1)
        #expect(try home.store.snapshot().alarmOperation == nil)
    }

    @Test("It counts only while the store knows of nothing newer: no end, no door's command, no later reading")
    func counts() throws {
        let asked = HaStoreSnapshot(config: nil, scope: Self.scope, alarmEndedAt: ArmHoldHome.at(0))
        let look = AlarmTapLook(reading: Self.reading("triggered", at: 1), came: Self.answered, asked: CommandsSoFar(asked))
        func counts(_ now: HaStoreSnapshot) -> Bool { look.counts(at: Self.answered, now) }
        #expect(counts(asked))
        #expect(!counts(HaStoreSnapshot(config: nil, scope: Self.scope, alarmEndedAt: ArmHoldHome.at(1))))
        #expect(!counts(HaStoreSnapshot(config: nil, scope: Self.scope, alarmEndedAt: ArmHoldHome.at(0), lockEndedAt: ArmHoldHome.at(1))))
        let door = DoorOperation(entityID: "cover.one", action: "close", startedAt: ArmHoldHome.at(1), actionRevision: "one")
        #expect(!counts(HaStoreSnapshot(config: nil, scope: Self.scope, doorOperation: door, alarmEndedAt: ArmHoldHome.at(0))))
        for (seconds, still) in [(0.9, true), (1, true), (1.1, false)] {
            let now = HaStoreSnapshot(config: nil, scope: Self.scope, readings: [Self.panel: Self.reading("disarmed", at: seconds)], alarmEndedAt: ArmHoldHome.at(0))
            #expect(counts(now) == still)
        }
    }

    @Test("A Disarm that doesn't rest still asks before its send")
    func ordinaryAsks() async throws {
        let home = try resting(), clock = Clock(8), tap = try #require(try await tap(home, at: clock, says: "armed_away"))
        #expect(!tap.byReading && tap.look == nil)
        let sent = try await run(tap, home.store, at: clock)
        #expect(sent.at.count == 1 && sent.asked == 1)
        #expect(try home.store.snapshot().alarmOperation == nil)
    }

    @Test("In the entry delay, or while it goes off: this tap is the one Disarm, whoever armed, and no other reading decides it",
          arguments: ["pending", "triggered"], [false, true])
    func urgent(state: String, ownArm: Bool) async throws {
        let home = try resting(ownArm: ownArm), clock = Clock(1)
        let tap = try #require(try await tap(home, at: clock, says: state))
        #expect(tap.byReading && clock.reads == 1)
        #expect(tap.started.alarmOperation?.action == "disarm" && tap.started.alarmOperation?.pending == true)
        #expect(tap.started.readings[Self.panel] == Self.reading(state, at: 1.3))
        // The same finger again: this Disarm runs, so no second one begins.
        #expect(try await self.tap(home, at: clock, says: state) == nil)
        #expect(try home.store.snapshot().alarmOperation == tap.started.alarmOperation)
    }

    @Test("Any other answer, or none: nothing is sent and nothing changes", arguments: [
        "armed_home", "armed_away", "armed_night", "armed_vacation", "armed_custom_bypass", "arming", "disarming", "disarmed", "unavailable", "unknown", "", nil,
    ])
    func nothing(state: String?) async throws {
        let home = try resting(), clock = Clock(1), before = try home.store.snapshot()
        #expect(try await tap(home, at: clock, says: state) == nil)
        let after = try home.store.snapshot()
        #expect(clock.reads == 1)
        #expect(after.alarmOperation == nil && after.alarmRevision == before.alarmRevision && after.disarmHold == before.disarmHold)
        #expect(after.readings == before.readings && after.failures[Self.panel] == nil)
        // The 8 s go on as if it hadn't been tapped.
        #expect(try home.tap("disarm", at: 7.9) == nil)
        #expect(try home.tap("disarm", at: 8) != nil)
    }

    @Test("The answer of another device, or one that can't be read, is none")
    func garbage() async throws {
        let home = try resting()
        let wrong = [ArmHoldHome.reading("alarm_control_panel.other", "triggered", at: 1), HaStateReading(entityID: Self.panel, json: "triggered", checkedAt: ArmHoldHome.at(1))]
        for reading in wrong {
            #expect(try await home.store.beginAlarmTap(expectedScope: home.card.requestScope, expectedRevision: home.card.alarmRevision, entityID: Self.panel,
                                                       action: "disarm", now: { ArmHoldHome.at(1) }, read: { reading }) == nil)
        }
        #expect(try home.store.snapshot().alarmOperation == nil)
    }

    @Test("\"pending\" counts only after a reading that said armed: otherwise it may be the exit delay. \"triggered\" always counts", arguments: [
        ("pending", "armed_away", true), ("pending", "arming", false), ("pending", "disarmed", false), ("pending", nil, false),
        ("triggered", "armed_away", true), ("triggered", "arming", true), ("triggered", nil, true), ("armed_away", "armed_away", false),
    ])
    func exitDelay(state: String, before: String?, ends: Bool) async throws {
        #expect(endsDisarmRest(state, lastRead: before) == ends)
        guard before == "arming" else { return }
        let home = try resting("arming", ownArm: true)
        #expect((try await tap(home, at: Clock(1), says: state) != nil) == ends)
    }

    @Test("A panel that says \"pending\" for its exit delay, and a double tap on Arm: one Arm and no Disarm, while it runs and in the rest after it")
    func doubleTapOnArm() async throws {
        let home = ArmHoldHome(), clock = Clock(-2.5)
        try home.draw(at: -600)
        let arm = try #require(try home.tap("armAway", at: -3))
        _ = try #require(try home.store.observeAlarmOperation(expectedScope: Self.scope, operationID: arm, reading: Self.reading("pending", at: -2.6)))
        #expect(try await tap(home, at: clock, says: "pending") == nil)         // the Arm still runs: not even read
        #expect(clock.reads == 0)
        #expect(try home.store.snapshot().alarmOperation?.id == arm)
        // It says "arming" for a moment, which ends the Arm, and then "pending" again.
        _ = try #require(try home.store.finishAlarmStep(expectedScope: Self.scope, operationID: arm, end: .arming, now: ArmHoldHome.at(-1)))
        home.set(Self.panel, "arming")
        try home.draw(at: 0)
        #expect(home.card.actions == [.disarm] && home.card.disarmDimmed == true)
        for seconds in [0.2, 2, 6] { #expect(try await tap(home, at: Clock(seconds), says: "pending") == nil) }
        #expect(try home.store.snapshot().alarmOperation == nil)
    }

    @Test("The siren during the front door's Lock: the store keeps no reading of the alarm meanwhile, and the tap is still the one Disarm")
    func duringLock() async throws {
        let home = ArmHoldHome()
        home.set(ArmHoldHome.lock, "unlocked")
        try home.draw(at: -600)
        home.set(Self.panel, "armed_away")
        try home.draw(at: 0)
        _ = try #require(try home.tap("lock", at: 0.5, on: ArmHoldHome.lock))
        #expect(try home.tap("disarm", at: 0.9) == nil)
        let begun = try #require(try await tap(home, at: Clock(1), says: "triggered"))
        #expect(begun.byReading && begun.started.alarmOperation?.action == "disarm")
        #expect(try await tap(home, at: Clock(2), says: "triggered") == nil)
    }

    @Test("The 8 s end while the alarm is being read, and it says armed: still nothing, this tap was in the rest")
    func restEndsMeanwhile() async throws {
        let home = try resting()
        #expect(try await tap(home, at: Clock(7.9), says: "armed_away", takes: 0.5) == nil)
        #expect(try home.store.snapshot().alarmOperation == nil)
    }

    @Test("An answer that takes longer than the limit never sends; the limit leaves a second for the request")
    func tooLate() async throws {
        #expect(disarmTapReadLimit == 1.5)
        let home = try resting()
        let begun = try await home.store.beginAlarmTap(expectedScope: home.card.requestScope, expectedRevision: home.card.alarmRevision,
            entityID: Self.panel, action: "disarm", limit: 0.05, now: { ArmHoldHome.at(1) }, read: {
                try? await Task.sleep(for: .seconds(1))
                return Self.reading("triggered", at: 1)
            })
        #expect(begun == nil)
        try await Task.sleep(for: .seconds(1.2))                // the answer has come by now
        #expect(try home.store.snapshot().alarmOperation == nil)
    }

    @Test("Within the limit its Disarm begins at most 1.5 s after the tap")
    func inTime() async throws {
        let begun = try #require(try await tap(try resting(), at: Clock(1), says: "triggered", takes: disarmTapReadLimit))
        #expect(begun.started.alarmOperation?.startedAt == ArmHoldHome.at(1 + disarmTapReadLimit))
    }

    @Test("Two taps read at the same time and both hear the siren: one Disarm", arguments: [false, true])
    func twoTaps(firstIsOver: Bool) async throws {
        let home = try resting(), store = home.store, scope = home.card.requestScope, revision = home.card.alarmRevision
        // While the second one still waits for its answer, the first gets its own and begins, or has even ended.
        let second = try await tap(home, at: Clock(1), says: "triggered", meanwhile: {
            let begun = try #require(try store.beginAlarmOperation(expectedScope: scope, expectedRevision: revision, entityID: Self.panel, action: "disarm",
                                                                   seen: Self.reading("triggered", at: 1.1), now: ArmHoldHome.at(1.1))?.alarmOperation)
            if firstIsOver { _ = try store.finishAlarmStep(expectedScope: scope, operationID: begun.id, end: .confirmed, now: ArmHoldHome.at(1.2)) }
        })
        #expect(second == nil)
        #expect(try (store.snapshot().alarmOperation == nil) == firstIsOver)
    }

    @Test("An Arm of the card's, one of Goodnight's, or another alarm in between: nothing is sent", arguments: ["card", "Goodnight", "alarm"])
    func changedMeanwhile(what: String) async throws {
        let home = try resting(), store = home.store, scope = home.card.requestScope, revision = home.card.alarmRevision
        let begun = try await tap(home, at: Clock(1), says: "triggered", meanwhile: {
            switch what {
            case "card":
                let id = try #require(try store.beginAlarmOperation(expectedScope: scope, expectedRevision: revision, entityID: Self.panel, action: "armHome",
                                                                    now: ArmHoldHome.at(200))?.alarmOperation?.id)
                _ = try store.finishAlarmStep(expectedScope: scope, operationID: id, end: .failed("x"), now: ArmHoldHome.at(201))
            case "Goodnight":
                let phone = ArmNoticePhone()
                let keeper = ArmNoticeKeeper(enabled: { true }, add: { try await phone.add($0, $1, $2, $3) }, remove: { phone.remove($0, shown: $1) }, failed: { _ in })
                await keeper.goodnightBegan("run", entityID: Self.panel, action: "armNight", at: ArmHoldHome.at(1), store: store)
                #expect(try store.snapshot().armNotices.count == 1)
            default:
                _ = try store.saveConfig(HaConfig(baseUrl: "https://home.example", token: "fixture", entityId: "alarm_control_panel.other",
                                                  lockId: ArmHoldHome.lock, lockName: "Front Door"))
            }
        })
        #expect(begun == nil)
        #expect(try store.snapshot().alarmOperation?.action != "disarm")
    }

    @Test("A Lock ends while it reads, so the card's number is a new one: the siren still makes this tap the one Disarm", arguments: [false, true])
    func lockEndsMeanwhile(locked: Bool) async throws {
        let home = ArmHoldHome(), store = home.store
        home.set(ArmHoldHome.lock, "unlocked")
        try home.draw(at: -600)
        home.set(Self.panel, "armed_away")
        try home.draw(at: 0)
        let lock = try #require(try home.tap("lock", at: 0.5, on: ArmHoldHome.lock)), number = try store.snapshot().alarmRevision
        let begun = try await tap(home, at: Clock(1), says: "triggered", meanwhile: {
            _ = try #require(try store.finishLockStep(expectedScope: Self.scope, operationID: lock, outcome: locked ? nil : .noAnswer, heldSince: nil,
                                                      now: ArmHoldHome.at(1.2)))
            #expect(try store.snapshot().alarmRevision != number)
        })
        #expect(begun?.byReading == true && begun?.started.alarmOperation?.action == "disarm")
        #expect(try await tap(home, at: Clock(2), says: "triggered") == nil)
    }

    @Test("The same Lock ends, but the alarm only says armed: nothing is sent")
    func lockEndsArmed() async throws {
        let home = ArmHoldHome(), store = home.store
        home.set(ArmHoldHome.lock, "unlocked")
        try home.draw(at: -600)
        home.set(Self.panel, "armed_away")
        try home.draw(at: 0)
        let lock = try #require(try home.tap("lock", at: 0.5, on: ArmHoldHome.lock))
        #expect(try await tap(home, at: Clock(1), says: "armed_away", meanwhile: {
            _ = try store.finishLockStep(expectedScope: Self.scope, operationID: lock, outcome: nil, heldSince: nil, now: ArmHoldHome.at(1.2))
        }) == nil)
        #expect(try store.snapshot().alarmOperation == nil)
    }

    @Test("A notice that was owed before the tap changes while it reads: only a new one counts")
    func noticeSettles() async throws {
        let home = try resting(), store = home.store, phone = ArmNoticePhone()
        let keeper = ArmNoticeKeeper(enabled: { true }, add: { try await phone.add($0, $1, $2, $3) }, remove: { phone.remove($0, shown: $1) }, failed: { _ in })
        await keeper.goodnightBegan("run", entityID: Self.panel, action: "armNight", at: ArmHoldHome.at(-20), store: store)
        let before = try store.snapshot().armNotices
        let begun = try await tap(home, at: Clock(1), says: "triggered", meanwhile: {
            keeper.goodnightSends("run", action: "armNight", at: ArmHoldHome.at(1), reading: nil, store: store)
            let after = try store.snapshot().armNotices
            #expect(after != before && after.map(\.id) == before.map(\.id))
        })
        #expect(begun?.byReading == true)
    }

    @Test("The action is ended while it reads: nothing is sent")
    func cancelled() async throws {
        let home = try resting(), store = home.store, scope = home.card.requestScope, revision = home.card.alarmRevision
        let begun = try await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.beginAlarmTap(expectedScope: scope, expectedRevision: revision, entityID: Self.panel, action: "disarm",
                                                 now: { ArmHoldHome.at(1) }, read: { Self.reading("triggered", at: 1) })
        }.value
        #expect(begun == nil)
        #expect(try store.snapshot().alarmOperation == nil)
    }

    @Test("A key that doesn't rest asks nothing first, and no other held key does: Arm after a Disarm stays held")
    func noReading() async throws {
        let live = try resting(), clock = Clock(8)
        #expect(try await tap(live, at: clock, says: "armed_away")?.byReading == false)
        let off = ArmHoldHome()
        off.set(Self.panel, "armed_home")
        try off.draw(at: -600)
        off.set(Self.panel, "disarmed")
        try off.draw(at: 0)
        #expect(try await tap(off, "armHome", at: clock, says: "triggered") == nil)
        #expect(clock.reads == 0)
    }

    @Test("It reads with the key's own action, and hands the answer on to the step")
    func runtime() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Shared/AlarmActionRuntime.swift"), encoding: .utf8)
        let tap = try #require(source.range(of: "store.beginAlarmTap(")), step = try #require(source.range(of: "try await runAlarmStep("))
        #expect(tap.upperBound < step.lowerBound && !source.contains("store.beginAlarmOperation("))
        #expect(source.contains("look: tap.look, signals: signals)") && source.contains("tapLook: look,"))
        #expect(!source.contains("disarmTapReadLimit") && !source.contains("limit:"))      // the one limit, from the store's own function
    }
}
