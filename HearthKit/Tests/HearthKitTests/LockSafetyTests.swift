import Foundation
import HearthCore
import Testing
@testable import HearthKit

@Suite("A Lock's one alert: with the phone before the send, gone once a reading proves it (QA-234)")
struct LockSafetyTests {
    static let door = "lock.front", panel = "alarm_control_panel.home", now = Date(timeIntervalSince1970: 1_800_000_000)
    static let config = HaConfig(baseUrl: "https://home.example", token: "t", entityId: panel, lockId: door)

    /// The phone's notifications under the Lock's two ids.
    final class Phone: @unchecked Sendable {
        private let lock = NSLock()
        private var _due = [String: Date](), _showing = [(id: String, title: String)](), _posts = 0, _removes = 0, _schedules = 0
        var enabled = true
        /// Every one it showed, each of them a sound.
        var alerts: [String] { lock.withLock { _alerts } }
        private var _alerts = [String]()
        /// iOS takes none for later.
        var refusesLater = false
        /// A newer command's alert gets to iOS.
        func gets(_ date: Date) { lock.withLock { _due[LockSafetyText.secondID] = date } }
        /// All still to come, and all showing (QA-492).
        var waiting: [Date] { lock.withLock { _due.values.sorted() } }
        var notices: [String] { lock.withLock { _showing.map { $0.title } } }
        /// How often iOS was left without any, as Hearth asked for it.
        var gaps: Int { lock.withLock { _gaps } }
        private var _gaps = 0
        private func change(_ change: () -> Void) { lock.withLock { change(); if _due.isEmpty && _showing.isEmpty { _gaps += 1 } } }
        /// What iOS does with one to show at once, before Hearth hears of it. By default it has it.
        var takes: (_ taken: @escaping @Sendable () -> Void) -> Void = { $0() }
        /// The next to come, and the last shown.
        var due: Date? { lock.withLock { _due.values.min() } }
        var showing: String? { lock.withLock { _showing.last?.title } }
        var posts: Int { lock.withLock { _posts } }
        var removes: Int { lock.withLock { _removes } }
        var schedules: Int { lock.withLock { _schedules } }
        func pass() {
            lock.withLock {
                for (id, _) in _due.sorted(by: { $0.value < $1.value }) { show(id, "Couldn't confirm Front Door locked") }
                _due = [:]
            }
        }
        /// In place of the one showing with this id.
        private func show(_ id: String, _ title: String) {
            _showing = _showing.filter { $0.id != id } + [(id, title)]
            _alerts.append(title)
        }

        var notifier: LockSafetyNotifier {
            // For later, it takes one that is showing with this id away too, as the app's (`NoticeHandover.replace`).
            LockSafetyNotifier(schedule: { id, _, date in
                                   self.change { self._showing.removeAll { $0.id == id }; self._schedules += 1; if !self.refusesLater { self._due[id] = date } }
                                   return !self.refusesLater
                               },
                               post: { id, alert, taken in self.change { self.show(id, alert.title); self._posts += 1 }; self.takes(taken) },     // one still to come stays (QA-478)
                               cancelScheduled: { id in self.change { self._due[id] = nil } },
                               remove: { id in
                                   self.change {
                                       if self._due[id] != nil || self._showing.contains(where: { $0.id == id }) { self._removes += 1 }
                                       self._due[id] = nil
                                       self._showing.removeAll { $0.id == id }
                                   }
                               },
                               enabled: { self.enabled }, failed: { Issue.record($0) })
        }
    }

    struct House {
        let phone = Phone()
        let store = HaStateStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                 initialConfig: config, initialScope: "home")

        /// A tap on Lock or Unlock, up to before its send.
        func tap(_ action: String = "lock", at seconds: TimeInterval = 0) async throws -> AlarmOperation {
            let operation = try begins(action, at: seconds)
            await phone.notifier.begin(operation, name: "Front Door", scope: "home", store: store, now: now + seconds)
            return operation
        }
        /// Its record, as the app writes it before anything else.
        func begins(_ action: String = "lock", at seconds: TimeInterval = 0) throws -> AlarmOperation {
            let begun = try store.beginAlarmOperation(expectedScope: "home", expectedRevision: try store.snapshot().alarmRevision,
                                                      entityID: LockAction(rawValue: action) == nil ? panel : door, action: action, now: now + seconds)
            let operation = try #require(begun?.alarmOperation)
            if LockAction(rawValue: action) == .unlock { phone.notifier.replaced() }
            return operation
        }
        func send(_ operation: AlarmOperation, at seconds: TimeInterval = 1) throws {
            #expect(try store.claimLockStepDispatch(expectedScope: "home", operationID: operation.id, now: now + seconds) == .claimed)
        }
        /// The card's step ends with a held line.
        func hold(_ operation: AlarmOperation, _ outcome: WidgetHeldOutcome, at seconds: TimeInterval = 30) throws {
            _ = try store.finishLockStep(expectedScope: "home", operationID: operation.id, outcome: outcome, heldSince: nil, now: now + seconds)
        }
        func end(_ ending: LockSafetyEnding, _ operation: AlarmOperation) {
            phone.notifier.ended(ending, operation, scope: "home", store: store)
        }
        /// `now`: when the card looks at it, if later than it was read.
        func read(_ state: String, at seconds: TimeInterval, changed: TimeInterval = -600, now later: TimeInterval? = nil) async {
            await phone.notifier.settle(reading(state, at: seconds, changed: changed), scope: "home", store: store, now: now + (later ?? seconds))
        }
        func save(_ change: (inout HaConfig) -> Void) throws {
            let before = try store.snapshot()
            let after = try #require(try store.editConfig(expectedScope: "home", edit: change))
            phone.notifier.saved(before: before, after: after)
        }
    }

    static func reading(_ state: String, at seconds: TimeInterval, changed: TimeInterval = -600) -> HaStateReading {
        let date = ISO8601DateFormatter().string(from: now + changed)
        return HaStateReading(entityID: door, json: #"{"entity_id":"\#(door)","state":"\#(state)","last_changed":"\#(date)"}"#, checkedAt: now + seconds)
    }

    @Test("Killed before the send, or right after it: the alert comes")
    func killed() async throws {
        for sent in [false, true] {
            let house = House(), lock = try await house.tap()
            #expect(house.phone.due == Self.now + 150)
            if sent { try house.send(lock) }
            house.phone.pass()
            #expect(house.phone.showing == "Couldn't confirm Front Door locked")
        }
    }

    @Test("The words claim only what is known, with the lock's own name")
    func words() {
        #expect(LockSafetyText.cantConfirm("Front Door") == LockSafetyAlert(title: "Couldn't confirm Front Door locked", body: "Check the door."))
        #expect(LockSafetyText.didntLock("Front Door") == LockSafetyAlert(title: "Front Door didn't lock", body: "Tap to check"))
        #expect(LockSafetyText.wontLock("Front Door") == LockSafetyAlert(title: "Front Door won't lock", body: "Tap to check"))
        #expect(houseSafetyAlertPresentsInForeground(LockSafetyText.alertID) && houseSafetyAlertPresentsInForeground(LockSafetyText.secondID))
    }

    @Test("Never sent, and someone else locked it: gone, but only once nothing can be sent")
    func lockedByHand() async throws {
        let house = House()
        _ = try await house.tap()
        await house.read("locked", at: 149)
        #expect(house.phone.due != nil)
        house.phone.pass()
        for state in ["unlocked", "jammed"] { await house.read(state, at: 151) }
        #expect(house.phone.showing == "Couldn't confirm Front Door locked" && house.phone.posts == 0)
        await house.read("locked", at: 200, changed: 190)
        #expect(house.phone.showing == nil && house.phone.posts == 0)
    }

    @Test("Locked, read after the send, takes it away; read before the send, it doesn't")
    func readings() async throws {
        let house = House(), lock = try await house.tap()
        await house.read("locked", at: 0.5)
        #expect(house.phone.due != nil)
        try house.send(lock, at: 1)
        await house.read("locked", at: 0.9)
        #expect(house.phone.due != nil)
        await house.read("locked", at: 5)
        #expect(house.phone.due == nil && house.phone.posts == 0)
        #expect(try house.store.snapshot().lockCheck == nil)
    }

    @Test("Locked also takes away an alert already showing")
    func showing() async throws {
        let house = House(), lock = try await house.tap()
        try house.send(lock)
        house.phone.pass()
        await house.read("locked", at: 200)
        #expect(house.phone.showing == nil && house.phone.posts == 0)
    }

    @Test("Killed after the send: a later reading of the door decides", arguments: [
        ("unlocked", 60, -600, nil),                          // the step may still run
        ("unlocked", 151, -600, "Front Door didn't lock"),
        ("jammed", 151, 5, "Front Door didn't lock"),
        ("unlocked", 151, 90, nil),                           // it may have locked, and someone opened it
        ("locking", 151, 5, nil), ("unavailable", 151, 5, nil),
    ] as [(String, TimeInterval, TimeInterval, String?)])
    func later(_ state: String, _ at: TimeInterval, _ changed: TimeInterval, _ told: String?) async throws {
        let house = House(), lock = try await house.tap()
        try house.send(lock)
        await house.read(state, at: at, changed: changed)
        #expect(house.phone.showing == told)
        #expect((house.phone.due == nil) == (told != nil))
        await house.read(state, at: at + 10, changed: changed)
        #expect(house.phone.posts == (told == nil ? 0 : 1))   // told once
    }

    @Test("No answer after the send keeps it: a later reading decides at once, as nothing more is sent")
    func lostAnswer() async throws {
        let house = House(), lock = try await house.tap()
        try house.send(lock)
        try house.hold(lock, .noAnswer)
        house.end(.unknown, lock)
        #expect(house.phone.due == Self.now + 150 && house.phone.posts == 0)
        await house.read("unlocked", at: 60)
        #expect(house.phone.showing == "Front Door didn't lock" && house.phone.due == nil)
    }

    @Test("A kept reading from before the door locked never says it didn't", arguments: ["unlocked", "jammed"])
    func keptReading(_ state: String) async throws {
        for (over, look) in [(false, 200), (true, 31)] as [(Bool, TimeInterval)] {
            let house = House(), lock = try await house.tap()
            try house.send(lock)
            if over {
                try house.hold(lock, .noAnswer)
                house.end(.unknown, lock)
            }
            await house.read(state, at: 3, now: look)
            #expect(house.phone.posts == 0 && house.phone.due != nil)
            await house.read("locked", at: look + 1, changed: 4)
            #expect(house.phone.posts == 0 && house.phone.due == nil && house.phone.showing == nil)
        }
    }

    @Test("A reading from while the step may still have run decides nothing, however late it is looked at", arguments: ["unlocked", "jammed"])
    func keptReadingFromDuringTheStep(_ state: String) async throws {
        let house = House(), lock = try await house.tap()
        try house.send(lock)
        await house.read(state, at: 60, now: 200)
        #expect(house.phone.posts == 0 && house.phone.due != nil)
        await house.read(state, at: 151, now: 200)
        #expect(house.phone.showing == "Front Door didn't lock" && house.phone.posts == 1)
    }

    @Test("Not locked counts from 30 s after the last send")
    func tooSoon() async throws {
        let house = House(), lock = try await house.tap()
        try house.send(lock)
        try house.hold(lock, .noAnswer, at: 5)
        house.end(.unknown, lock)
        await house.read("unlocked", at: 30.5)
        #expect(house.phone.posts == 0)
        await house.read("unlocked", at: 31)
        #expect(house.phone.posts == 1)
    }

    @Test("A door that doesn't say when it last changed isn't told as didn't lock")
    func noLastChanged() async throws {
        let house = House(), lock = try await house.tap()
        try house.send(lock)
        let reading = HaStateReading(entityID: Self.door, json: #"{"entity_id":"lock.front","state":"unlocked"}"#, checkedAt: Self.now + 200)
        await house.phone.notifier.settle(reading, scope: "home", store: house.store, now: Self.now + 200)
        #expect(house.phone.posts == 0 && house.phone.due != nil)
    }

    @Test("Locked after all: a shown \"didn't lock\" or \"won't lock\" goes, and the card's line with it")
    func lockedAfterAll() async throws {
        for repeated in [false, true] {
            let house = House(), lock = try await house.tap()
            try house.send(lock)
            try house.hold(lock, .noAnswer)
            if repeated { house.end(.wontLock, lock) } else { await house.read("unlocked", at: 151) }
            #expect(house.phone.showing != nil)
            await house.read("unlocked", at: 4_000_000)
            #expect(house.phone.showing != nil && house.phone.posts == 1)
            await house.read("locked", at: 4_000_001)
            #expect(house.phone.showing == nil && house.phone.posts == 1)
            #expect(try house.store.snapshot().alarmOperation == nil)
        }
        // A newer Unlock ended that already: a later "locked" is about something else.
        let house = House(), lock = try await house.tap()
        try house.send(lock)
        try house.hold(lock, .noAnswer)
        house.end(.wontLock, lock)
        _ = try await house.tap("unlock", at: 40)
        #expect(try house.store.snapshot().toldFailures.isEmpty)
    }

    @Test("Refused before iOS took the alert: someone is told all the same")
    func refusedBeforeTheAlert() async throws {
        for beginsLast in [false, true] {
            let house = House()
            let begun = try house.store.beginAlarmOperation(expectedScope: "home", expectedRevision: try house.store.snapshot().alarmRevision,
                                                            entityID: Self.door, action: "lock", now: Self.now)
            let lock = try #require(begun?.alarmOperation)
            try house.send(lock)
            try house.hold(lock, .refused, at: 2)
            if beginsLast { house.end(.wontLock, lock) }
            await house.phone.notifier.begin(lock, name: "Front Door", scope: "home", store: house.store, now: Self.now + 3)
            if !beginsLast { house.end(.wontLock, lock) }
            #expect(house.phone.posts == (beginsLast ? 0 : 1))
            #expect((house.phone.due != nil) == beginsLast)
        }
    }

    @Test("An alert iOS takes late: none after one was told, after Goodnight took over, or if nothing was sent")
    func lateBegin() async throws {
        for ending in ["told", "goodnight", "not sent"] {
            let house = House(), lock = try await house.tap()
            if ending != "not sent" { try house.send(lock) }
            if ending == "goodnight" { house.phone.notifier.superseded(scope: "home", store: house.store) }
            try house.hold(lock, ending == "not sent" ? .notSent : .refused, at: 2)
            if ending == "told" { house.end(.wontLock, lock) }
            if ending == "not sent" { house.end(.notSent, lock) }
            await house.phone.notifier.begin(lock, name: "Front Door", scope: "home", store: house.store, now: Self.now + 3)
            #expect(house.phone.due == nil, "\(ending)")
            #expect(house.phone.posts == (ending == "told" ? 1 : 0), "\(ending)")
        }
    }

    @Test("A failure takes the scheduled alert's place in one step: never a moment without one")
    func oneStep() async throws {
        let house = House(), lock = try await house.tap(), before = house.phone.removes
        try house.send(lock)
        try house.hold(lock, .wrongEnd)
        house.end(.wontLock, lock)
        #expect(house.phone.posts == 1 && house.phone.removes == before)
    }

    @Test("The failure is shown: \"Couldn't confirm\" goes only once iOS has it, and stays if iOS refuses or a newer Lock put up its own (QA-478)",
          arguments: ["has it", "refuses", "newer"])
    func oneLeft(_ ios: String) async throws {
        let house = House(), lock = try await house.tap(), store = house.store, phone = house.phone
        try house.send(lock)
        try house.hold(lock, .wrongEnd)
        phone.takes = { taken in
            #expect(phone.due == Self.now + 150, "not before iOS has the new one")
            if ios == "newer" {
                do {
                    let begun = try store.beginAlarmOperation(expectedScope: "home", expectedRevision: try store.snapshot().alarmRevision,
                                                              entityID: Self.door, action: "lock", now: Self.now + 40)
                    #expect(begun != nil)
                } catch { Issue.record(error) }
                phone.gets(Self.now + 190)
            }
            if ios != "refuses" { taken() }
        }
        house.end(.wontLock, lock)
        #expect(phone.posts == 1)
        let left: Date? = switch ios { case "refuses": Self.now + 150; case "newer": Self.now + 190; default: nil }
        #expect(phone.due == left)
    }

    @Test("An older Lock's late alert doesn't cancel the one a newer Lock is just scheduling")
    func olderLate() async throws {
        let house = House(), first = try await house.tap()
        try house.send(first)
        try house.hold(first, .noAnswer)
        let newer = try house.store.beginAlarmOperation(expectedScope: "home", expectedRevision: try house.store.snapshot().alarmRevision,
                                                        entityID: Self.door, action: "lock", now: Self.now + 40)
        #expect(newer?.alarmOperation?.pending == true)
        await house.phone.notifier.begin(first, name: "Front Door", scope: "home", store: house.store, now: Self.now + 40)
        #expect(house.phone.due != nil)
    }

    @Test("Nothing was sent: it goes, whatever ended the step")
    func notSent() async throws {
        for ending in [LockSafetyEnding.notSent, .unknown] {
            let house = House(), lock = try await house.tap()
            house.end(ending, lock)
            #expect(house.phone.due == nil && house.phone.posts == 0)
        }
        // Claimed, and stopped at the last check.
        let house = House(), lock = try await house.tap()
        try house.send(lock)
        house.end(.notSent, lock)
        #expect(house.phone.due == nil)
    }

    @Test("The repeat moves the same alert before it sends, and a kill during it is told")
    func killedInTheRepeat() async throws {
        let house = House(), lock = try await house.tap()
        try house.send(lock)
        try house.hold(lock, .wrongEnd)
        await house.phone.notifier.sends(lock, scope: "home", store: house.store, now: Self.now + 45)
        #expect(house.phone.due == Self.now + 165)
        await house.read("locked", at: 44)                    // from before the repeat's send: it came back
        #expect(house.phone.due == Self.now + 165)
        await house.read("locked", at: 46)
        #expect(house.phone.due == nil && house.phone.posts == 0)
        let other = House(), second = try await other.tap()
        try other.send(second)
        await other.phone.notifier.sends(second, scope: "home", store: other.store, now: Self.now + 20)
        #expect(other.phone.due == Self.now + 150)            // never earlier
        other.phone.pass()
        #expect(other.phone.showing == "Couldn't confirm Front Door locked" && other.phone.posts == 0)
    }

    @Test("Locked for a moment while the repeat runs: its own ending is still told, and so is a kill")
    func bouncesInTheRepeat() async throws {
        for killed in [false, true] {
            let house = House(), lock = try await house.tap()
            try house.send(lock)
            try house.hold(lock, .wrongEnd)
            #expect(try house.store.beginLockSafetyRetry(expectedScope: "home", operationID: lock.id, now: Self.now + 31))
            await house.phone.notifier.sends(lock, scope: "home", store: house.store, now: Self.now + 32)
            await house.read("locked", at: 35)
            #expect(house.phone.due != nil)
            if killed {
                await house.read("locked", at: 80)            // no sign of life from the repeat any more
                #expect(house.phone.due == nil && house.phone.posts == 0)
            } else {
                house.end(.wontLock, lock)
                #expect(house.phone.showing == "Front Door won't lock" && house.phone.posts == 1)
            }
        }
    }

    @Test("Locked for a moment just before the repeat begins: its failure is still told, and so is a kill")
    func bouncesBeforeTheRepeat() async throws {
        for killed in [false, true] {
            let house = House(), lock = try await house.tap()
            try house.send(lock)
            try house.hold(lock, .wrongEnd)
            await house.read("locked", at: 30.5)
            #expect(house.phone.due == nil)
            #expect(try house.store.beginLockSafetyRetry(expectedScope: "home", operationID: lock.id, now: Self.now + 31))
            await house.phone.notifier.repeats(lock, name: "Front Door", scope: "home", store: house.store, now: Self.now + 31)
            #expect(house.phone.due == Self.now + 181)
            if killed {
                house.phone.pass()
                #expect(house.phone.showing == "Couldn't confirm Front Door locked")
            } else {
                house.end(.wontLock, lock)
                #expect(house.phone.showing == "Front Door won't lock" && house.phone.posts == 1)
            }
        }
        // Its check still there: the alert keeps its time.
        let house = House(), lock = try await house.tap()
        try house.send(lock)
        try house.hold(lock, .wrongEnd)
        await house.phone.notifier.repeats(lock, name: "Front Door", scope: "home", store: house.store, now: Self.now + 31)
        #expect(house.phone.due == Self.now + 150)
    }

    @Test("The repeat's known failure takes its place; locked ends it")
    func repeatEnds() async throws {
        for (ending, told) in [(LockSafetyEnding.wontLock, "Front Door won't lock"), (.locked, nil)] as [(LockSafetyEnding, String?)] {
            let house = House(), lock = try await house.tap()
            try house.send(lock)
            try house.hold(lock, .wrongEnd)
            house.end(ending, lock)
            #expect(house.phone.due == nil && house.phone.showing == told)
            #expect(try house.store.snapshot().lockCheck == nil)
        }
    }

    @Test("Lock, then Unlock at once: the Lock's alert goes and stays away")
    func lockThenUnlock() async throws {
        let house = House(), lock = try await house.tap()
        try house.send(lock)
        try house.hold(lock, .noAnswer)
        _ = try await house.tap("unlock", at: 40)
        #expect(house.phone.due == nil)
        for ending in [LockSafetyEnding.wontLock, .unknown, .locked] { house.end(ending, lock) }
        await house.phone.notifier.sends(lock, scope: "home", store: house.store, now: Self.now + 45)
        await house.read("unlocked", at: 400)
        #expect(house.phone.due == nil && house.phone.showing == nil && house.phone.posts == 0)
    }

    @Test("Lock again: the older one's ending never takes the newer one's alert")
    func lockTwice() async throws {
        let house = House(), first = try await house.tap()
        try house.send(first)
        try house.hold(first, .noAnswer)
        let second = try await house.tap(at: 40)
        #expect(house.phone.waiting == [Self.now + 150, Self.now + 190], "the first's stays until the second has left (QA-492)")
        try house.send(second, at: 41)
        try house.hold(second, .noAnswer, at: 70)
        house.end(.unknown, second)
        #expect(house.phone.waiting == [Self.now + 190])
        for ending in [LockSafetyEnding.notSent, .wontLock, .unknown, .locked] { house.end(ending, first) }
        #expect(house.phone.due == Self.now + 190 && house.phone.posts == 0)
    }

    @Test("A tap on the alarm leaves the Lock's alert alone")
    func armAfterLock() async throws {
        let house = House(), lock = try await house.tap()
        try house.send(lock)
        try house.hold(lock, .noAnswer)
        _ = try await house.tap("armHome", at: 40)
        #expect(house.phone.due == Self.now + 150)
        await house.read("locked", at: 60)
        #expect(house.phone.due == nil)
    }

    @Test("Safety alerts off: nothing is scheduled and the Lock may go")
    func off() async throws {
        let house = House()
        house.phone.enabled = false
        let lock = try await house.tap()
        #expect(house.phone.due == nil && house.phone.schedules == 0, "not even for a moment")
        #expect(try house.store.snapshot().lockCheck == nil)
        try house.send(lock)
        house.end(.wontLock, lock)
        #expect(house.phone.posts == 0)
    }

    @Test("Switched off later: what is scheduled goes")
    func switchedOff() async throws {
        let house = House(), lock = try await house.tap()
        try house.send(lock)
        house.phone.enabled = false
        house.phone.notifier.switchedOff(scope: "home", store: house.store)
        #expect(house.phone.due == nil)
        #expect(try house.store.snapshot().lockCheck == nil)
        #expect(goesWithSafetyAlerts(LockSafetyText.alertID) && goesWithSafetyAlerts(LockSafetyText.secondID))
    }

    @Test("Another lock or account takes it away; another alarm panel doesn't")
    func settings() async throws {
        for (change, gone) in [({ $0.lockId = "lock.back" }, true), ({ $0.token = "another" }, true),
                               ({ $0.entityId = "alarm_control_panel.other" }, false)] as [((inout HaConfig) -> Void, Bool)] {
            let house = House()
            _ = try await house.tap()
            try house.save(change)
            #expect((house.phone.due == nil) == gone)
        }
    }

    /// No clock, as a busy Mac can hold a test up for long: iOS takes the alert only when the test lets it. The time
    /// limit only ends a run in which `waitAtMost` waits for the wrong thing.
    @Test("An alert iOS doesn't take in time never holds the command up", .timeLimit(.minutes(5)))
    func slowPhone() async throws {
        let (taken, take) = AsyncStream<Void>.makeStream(), (ended, end) = AsyncStream<Void>.makeStream()
        let done = LockedCount()
        await waitAtMost(.milliseconds(50)) {
            for await _ in taken {}
            if !Task.isCancelled { done.add() }
            end.finish()
        }
        #expect(done.value == 0, "it came back while iOS still had the alert")
        take.finish()
        for await _ in ended {}
        #expect(done.value == 1, "the alert goes on by itself")
    }

    @Test("An alert iOS takes at once: the command goes on then, not at the limit", .timeLimit(.minutes(5)))
    func quickPhone() async throws {
        let done = LockedCount()
        await waitAtMost(.seconds(3600)) { done.add() }
        #expect(done.value == 1)
    }

    @Test("Saved only after the Lock left: it still counts as sent")
    func savedLate() async throws {
        let house = House()
        let begun = try house.store.beginAlarmOperation(expectedScope: "home", expectedRevision: try house.store.snapshot().alarmRevision,
                                                        entityID: Self.door, action: "lock", now: Self.now)
        let lock = try #require(begun?.alarmOperation)
        try house.send(lock)
        await house.phone.notifier.begin(lock, name: "Front Door", scope: "home", store: house.store, now: Self.now + 3)
        await house.read("locked", at: 5)
        #expect(house.phone.due == nil)
        // And after the step is over, none is left behind.
        _ = try house.store.finishLockStep(expectedScope: "home", operationID: lock.id, outcome: nil, heldSince: nil)
        await house.phone.notifier.begin(lock, name: "Front Door", scope: "home", store: house.store, now: Self.now + 6)
        #expect(house.phone.due == nil)
    }

    @Test("Goodnight's own Lock takes over: one notice for one failure", arguments: [true, false])
    func goodnight(_ locks: Bool) async throws {
        let house = House(), lock = try await house.tap(), home = GoodnightHouse(), order = LockedCount()
        try house.send(lock)
        try house.hold(lock, .noAnswer)
        var ha = home.haConfig()
        if !locks { ha.lockId = "" }
        _ = await home.run(ha: ha, willLock: {
            if home.commands.isEmpty { order.add() }
            house.phone.notifier.superseded(scope: "home", store: house.store)
        })
        #expect(order.value == (locks ? 1 : 0))
        #expect((house.phone.due == nil) == locks)
        house.end(.wontLock, lock)
        #expect(house.phone.posts == (locks ? 0 : 1))
    }

    @Test("The Alarm widget reads shortly before the alert is due")
    func widgetReads() async throws {
        let house = House(), lock = try await house.tap()
        try house.send(lock)
        try house.hold(lock, .noAnswer)
        #expect(alarmProgressTimeline(try house.store.snapshot(), now: Self.now + 40).reloadAt == Self.now + 125)
    }

    @Test("A record from before QA-492 has its alert under the first id, and none before it")
    func oldRecord() throws {
        let check = try JSONDecoder().decode(LockSafetyCheck.self, from: Data(#"{"operationID":"a","entityID":"lock.front","name":"Front Door","noticeAt":0,"over":false}"#.utf8))
        #expect(check.noticeID == LockSafetyText.alertID && check.earlier == nil)
        let told = try JSONDecoder().decode(ToldFailure.self, from: Data(#"{"operationID":"a","target":"locked","at":0}"#.utf8))
        #expect(told.lockNoticeID == LockSafetyText.alertID)
    }

    /// The runtime compiles only with the app.
    @Test("The Lock's runtime: alert first, then the send; every ending is told")
    func runtime() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let code = try String(contentsOf: root.appendingPathComponent("Shared/LockStepRuntime.swift"), encoding: .utf8)
        let begin = try #require(code.range(of: "await waitAtMost(LockSafetyText.scheduleLimit) {"))
        let step = try #require(code.range(of: "result = try await runLockStep("))
        #expect(begin.upperBound < step.lowerBound)
        let moves = try #require(code.range(of: "await LockSafety.notifier.sends("))
        let claim = try #require(code.range(of: "try store.claimLockSafetyRetrySend("))
        #expect(moves.upperBound < claim.lowerBound)
        #expect(!code.contains("HouseNotify."))   // only the notifier tells
        // Once readings no longer count, and before the repeat's first read.
        let marked = try #require(code.range(of: "began = try store.beginLockSafetyRetry(")), owed = try #require(code.range(of: "LockSafety.notifier.repeats("))
        let runs = try #require(code.range(of: "let ran = await lockSafetyRetry("))
        #expect(marked.upperBound < owed.lowerBound && owed.upperBound < runs.lowerBound)
        // Interrupted: its alert stays.
        let interrupted = try #require(code.range(of: "case .obsolete:")), next = try #require(code.range(of: "case .rejected:", range: interrupted.upperBound..<code.endIndex))
        #expect(!code[interrupted.upperBound..<next.lowerBound].contains("ended("))
        for ending in ["ended(.locked)", "ended(.unknown)", "ended(outcome == .notSent ? .notSent : .unknown)", "ended(.notSent)", "ended(.wontLock,",
                       "ended(locked.value ? .locked : .unknown,", "LockSafety.notifier.replaced()"] { #expect(code.contains(ending), "\(ending)") }
        // The alert is with the system when `schedule` returns, not some time after.
        let alerts = try String(contentsOf: root.appendingPathComponent("Shared/LockSafety.swift"), encoding: .utf8)
        #expect(alerts.contains("""
                    if id == LockSafetyText.secondID {
                        return await HouseNotify.replace(id: LockSafetyText.secondID, title: alert.title, body: alert.body, after: due.timeIntervalSinceNow)
                    }
                    return await HouseNotify.replace(id: LockSafetyText.alertID, title: alert.title, body: alert.body, after: due.timeIntervalSinceNow)
                },
        """), "each id gets its own, and the answer is iOS's")
        #expect(alerts.components(separatedBy: "HouseNotify.replace(").count == 3)
        let settings = try String(contentsOf: root.appendingPathComponent("Shared/HaConfigStore.swift"), encoding: .utf8)
        #expect(settings.components(separatedBy: "LockSafety.notifier.saved(before: before, after: saved)").count == 4)   // save, edit, clear
        let live = try String(contentsOf: root.appendingPathComponent("Shared/AlarmLiveSnapshot.swift"), encoding: .utf8)
        #expect(live.contains("LockSafety.notifier.settle(merged.readings[config.lockId], scope: merged.scope, store: store)"))
        let off = try String(contentsOf: root.appendingPathComponent("Shared/ArmSafety.swift"), encoding: .utf8)
        #expect(off.contains("LockSafety.notifier.switchedOff(scope: scope, store: store)"))
        let goodnight = try String(contentsOf: root.appendingPathComponent("Shared/RunGoodnightIntent.swift"), encoding: .utf8)
        #expect(goodnight.contains("willLock: { LockSafety.superseded() }"))
    }
}

final class LockedCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}
