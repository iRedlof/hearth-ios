import Foundation
import HearthCore
import Testing
@testable import HearthKit

@Suite("A failed Arm's alert: shown, taken away, and never two (QA-213)")
struct ArmSafetyNotifierTests {
    private static let panel = "alarm_control_panel.home", now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let config = HaConfig(baseUrl: "https://home.example", token: "t", entityId: panel, lockId: "lock.front")

    /// The phone's notifications under the alert's one id.
    private final class Phone: @unchecked Sendable {
        private let lock = NSLock()
        private var _due: Date?, _showing: String?, _posts = 0
        var enabled = true
        var due: Date? { lock.withLock { _due } }
        var showing: String? { lock.withLock { _showing } }
        var posts: Int { lock.withLock { _posts } }
        /// The scheduled alert comes.
        func pass() { lock.withLock { if _due != nil { _due = nil; _showing = ArmSafetyText.cantConfirm.title } } }

        var notifier: ArmSafetyNotifier {
            ArmSafetyNotifier(schedule: { _, date in self.lock.withLock { self._due = date } },
                              post: { alert in self.lock.withLock { self._due = nil; self._showing = alert.title; self._posts += 1 } },
                              cancelScheduled: { self.lock.withLock { self._due = nil } },
                              remove: { self.lock.withLock { self._due = nil; self._showing = nil } },
                              enabled: { self.enabled }, failed: { Issue.record($0) })
        }
    }

    private struct House {
        let phone = Phone()
        let store = HaStateStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                 initialConfig: config, initialScope: "home")

        /// An Arm that failed, with its alert scheduled and its retry still to run.
        func failedArm(_ action: String = "armHome") throws -> AlarmOperation {
            let begun = try store.beginAlarmOperation(expectedScope: "home", expectedRevision: try store.snapshot().alarmRevision,
                                                      entityID: panel, action: action, now: now)
            phone.notifier.replaced()
            let arm = try #require(begun?.alarmOperation)
            #expect(phone.notifier.begin(arm, scope: "home", store: store, now: now))
            _ = try store.finishAlarmOperation(expectedScope: "home", operationID: arm.id, error: "Couldn't confirm · Refresh to check")
            #expect(phone.due == now + 150)
            return arm
        }
        func maySend(_ arm: AlarmOperation) throws -> Bool {
            armRetryMaySend(try store.snapshot(), scope: "home", config: config, operationID: arm.id, now: now + 5)
        }
        func save(_ change: (inout HaConfig) -> Void) throws {
            let before = try store.snapshot()
            let after = try #require(try store.editConfig(expectedScope: "home", edit: change))
            phone.notifier.saved(before: before, after: after)
        }
        func end(_ ending: ArmRetryEnding, _ arm: AlarmOperation) { phone.notifier.ended(ending, arm, scope: "home", store: store) }
    }

    // MARK: Goodnight

    @Test("A Goodnight that arms: the earlier Arm is never sent again and never alerts")
    func goodnightArms() async throws {
        let house = House(), arm = try house.failedArm()
        #expect(try house.maySend(arm))
        let before = Counter()
        let result = await Self.goodnight(alarm: Self.panel, house, before)
        #expect(result.armed)
        #expect(before.value == 1)   // before the garage, its first command
        #expect(try !house.maySend(arm))
        for ending in [ArmRetryEnding.notArmed, .otherMode("armed_night"), .stillArming, .unknown] { house.end(ending, arm) }
        #expect(house.phone.due == nil && house.phone.showing == nil && house.phone.posts == 0)
    }

    @Test("A Goodnight without an alarm step leaves the earlier Arm's retry and alert alone")
    func goodnightWithoutAlarm() async throws {
        let house = House(), arm = try house.failedArm(), before = Counter()
        _ = await Self.goodnight(alarm: "", house, before)
        #expect(before.value == 0)
        #expect(try house.maySend(arm))
        #expect(house.phone.due == Self.now + 150)
        house.end(.notArmed, arm)
        #expect(house.phone.showing == "Home alarm won't arm (Home)")
    }

    /// Goodnight's real runtime with a garage and `alarm`. `before`: how often it announced its Arm before any command.
    private static func goodnight(alarm: String, _ house: House, _ before: Counter) async -> GoodnightResult {
        let sent = Counter()
        return await GoodnightRuntime.run(config: GoodnightConfig(enabled: true),
            haConfig: HaConfig(baseUrl: "https://home.example", token: "t", entityId: alarm, lockId: "", garageId: "cover.garage"), now: now,
            willArm: {
                if sent.value == 0 { before.add() }
                house.phone.notifier.superseded(scope: "home", store: house.store)
            },
            injectedFetchState: { _ in ([], true) }, injectedCloseCover: { _ in sent.add() }, injectedTurnOffLights: { _ in sent.add() },
            injectedLock: { sent.add(); return true }, injectedArm: { _ in sent.add(); return true }, injectedRecord: { _ in })
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func add() { lock.withLock { count += 1 } }
    }

    // MARK: Settings

    @Test("Another alarm panel, or another account, takes the scheduled alert away; anything else leaves it")
    func settings() throws {
        for (change, gone) in [({ $0.entityId = "alarm_control_panel.other" }, true), ({ $0.token = "another" }, true),
                               ({ $0.entityId = "" }, true), ({ $0.lockId = "lock.back" }, false), ({ $0.climateId = "climate.x" }, false),
        ] as [((inout HaConfig) -> Void, Bool)] {
            let house = House(), arm = try house.failedArm()
            try house.save(change)
            #expect((house.phone.due == nil) == gone)
            #expect(try house.maySend(arm) == false || !gone)
            // It had shown already.
            let shown = House()
            _ = try shown.failedArm()
            shown.phone.pass()
            try shown.save(change)
            #expect((shown.phone.showing == nil) == gone)
        }
    }

    @Test("Signing out takes it away, also when the record couldn't be read; an alert already told stays through other saves")
    func signOut() throws {
        let house = House()
        _ = try house.failedArm()
        house.phone.notifier.saved(before: try house.store.snapshot(), after: try house.store.replaceConfig(nil))
        #expect(house.phone.due == nil)

        let unread = House()
        _ = try unread.failedArm()
        unread.phone.notifier.saved(before: nil, after: try unread.store.replaceConfig(nil))
        #expect(unread.phone.due == nil)

        let told = House(), arm = try told.failedArm()
        told.end(.notArmed, arm)
        try told.save { $0.climateId = "climate.x" }
        #expect(told.phone.showing == "Home alarm won't arm (Home)")
    }

    // MARK: The retry's end

    @Test("The store holds no check any more: the retry's end takes the scheduled alert away", arguments: [ArmRetryEnding.unknown, .stillArming, .notArmed, .armed])
    func nobodys(_ ending: ArmRetryEnding) throws {
        let house = House(), arm = try house.failedArm()
        // Saved by a process that ended before it could take the alert away.
        _ = try house.store.editConfig(expectedScope: "home") { $0.entityId = "alarm_control_panel.other" }
        #expect(house.phone.due != nil)
        house.end(ending, arm)
        #expect(house.phone.due == nil && house.phone.posts == 0)
    }

    @Test("Another Arm's check exists by then: its alert is left alone", arguments: [ArmRetryEnding.unknown, .stillArming, .notArmed, .armed])
    func anothers(_ ending: ArmRetryEnding) throws {
        let house = House(), first = try house.failedArm()
        _ = try house.failedArm("armAway")
        house.end(ending, first)
        #expect(house.phone.due == Self.now + 150 && house.phone.posts == 0)
        #expect(try house.store.snapshot().armCheck?.action == "armAway")
    }

    @Test("Told by another reading first: the retry's end neither repeats it nor takes it away")
    func toldOnce() throws {
        let house = House(), arm = try house.failedArm()
        let reading = HaStateReading(entityID: Self.panel, json: #"{"entity_id":"alarm_control_panel.home","state":"disarmed"}"#, checkedAt: Self.now + 151)
        // `last_changed` is missing, so the read's own time counts: soon enough only while the alert isn't due.
        house.phone.notifier.settle(reading, scope: "home", store: house.store, now: Self.now + 151)
        #expect(house.phone.posts == 0)
        let since = HaStateReading(entityID: Self.panel, json: #"{"entity_id":"alarm_control_panel.home","state":"disarmed","last_changed":"2027-01-15T08:00:00+00:00"}"#, checkedAt: Self.now + 152)
        house.phone.notifier.settle(since, scope: "home", store: house.store, now: Self.now + 152)
        #expect(house.phone.showing == "Home alarm won't arm (Home)" && house.phone.posts == 1)
        house.end(.notArmed, arm)
        #expect(house.phone.showing == "Home alarm won't arm (Home)" && house.phone.posts == 1)
    }

    @Test("No answer keeps it scheduled; armed later takes it away, also once it shows; Safety alerts off posts nothing")
    func later() throws {
        func armed(_ seconds: TimeInterval) -> HaStateReading {
            HaStateReading(entityID: Self.panel, json: #"{"entity_id":"alarm_control_panel.home","state":"armed_home"}"#, checkedAt: Self.now + seconds)
        }
        let house = House(), arm = try house.failedArm()
        house.end(.unknown, arm)
        #expect(house.phone.due == Self.now + 150)
        house.phone.pass()
        house.phone.notifier.settle(armed(300), scope: "home", store: house.store, now: Self.now + 300)
        #expect(house.phone.showing == nil && house.phone.posts == 0)

        let off = House(), other = try off.failedArm()
        off.phone.enabled = false
        off.end(.notArmed, other)
        #expect(off.phone.due == nil && off.phone.showing == nil && off.phone.posts == 0)
    }
}
