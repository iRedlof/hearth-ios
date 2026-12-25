import Foundation
import Testing
@testable import HearthKit

@Suite("Notifications not allowed: nothing is handed to iOS and nothing waits for it, but every check stays (QA-398)")
struct NoticeHandoverTests {
    private static let panel = "alarm_control_panel.home", door = "lock.front", now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let config = HaConfig(baseUrl: "https://home.example", token: "t", entityId: panel, lockId: door)

    /// iOS: whether it says no, how often it was asked, and what it was handed.
    private final class Phone: @unchecked Sendable {
        private let lock = NSLock()
        private var (_denied, _asked, _handed, _taken, _answers, _hangs) = (false, 0, 0, 0, true, false)
        var denied: Bool { get { lock.withLock { _denied } } set { lock.withLock { _denied = newValue } } }
        /// false: it never says whether notifications are allowed.
        var answers: Bool { get { lock.withLock { _answers } } set { lock.withLock { _answers = newValue } } }
        /// It never takes a notice.
        var hangs: Bool { get { lock.withLock { _hangs } } set { lock.withLock { _hangs = newValue } } }
        var asked: Int { lock.withLock { _asked } }
        /// Counted as it gets there, taken or not.
        var handed: Int { lock.withLock { _handed } }
        var taken: Int { lock.withLock { _taken } }
        /// `limit`: so long that only a test that gives its own can reach it; the app's 500 ms are for an iOS that doesn't answer.
        func handOver(limit: Duration = .seconds(600)) async {
            await NoticeHandover.handOver(denied: {
                self.lock.withLock { self._asked += 1 }
                while !self.answers { try? await Task.sleep(for: .milliseconds(2)) }
                return self.denied
            }, limit: limit) {
                self.lock.withLock { self._handed += 1 }
                while self.hangs { try? await Task.sleep(for: .milliseconds(2)) }
                self.lock.withLock { self._taken += 1 }
            }
        }
        var arm: ArmSafetyNotifier {
            ArmSafetyNotifier(schedule: { _, _ in await self.handOver() }, post: { $1() }, cancelScheduled: {}, remove: {},
                              enabled: { true }, failed: { Issue.record($0) })
        }
        var door: LockSafetyNotifier {
            LockSafetyNotifier(schedule: { _, _ in await self.handOver() }, post: { $1() }, cancelScheduled: {}, remove: {},
                               enabled: { true }, failed: { Issue.record($0) })
        }
    }

    private static func begun(_ action: String, _ entityID: String) throws -> (HaStateStore, AlarmOperation) {
        let store = HaStateStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                 initialConfig: config, initialScope: "home")
        let begun = try store.beginAlarmOperation(expectedScope: "home", expectedRevision: try store.snapshot().alarmRevision,
                                                  entityID: entityID, action: action, now: now)
        return (store, try #require(begun?.alarmOperation))
    }

    /// Runs `work` as a command does before its send, while iOS takes no notice at all: only work that waits for none ends then.
    /// No time decides, as a busy Mac can take 20 s for it (12-24): the looks, a minute at least, only end a test whose work does wait.
    private static func leaves(_ phone: Phone, _ work: @escaping @Sendable () async -> Void) async -> Bool {
        phone.hangs = true
        let ended = Ended()
        let task = Task { await work(); ended.set() }
        for _ in 0..<12_000 where !ended.isSet { try? await Task.sleep(for: .milliseconds(5)) }
        let left = ended.isSet
        phone.hangs = false
        await task.value
        return left
    }
    private final class Ended: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = false
        var isSet: Bool { lock.withLock { stored } }
        func set() { lock.withLock { stored = true } }
    }

    @Test("Denied: an Arm leaves without waiting, nothing is handed over, and its check is saved")
    func deniedArm() async throws {
        let phone = Phone(), (store, arm) = try Self.begun("armAway", Self.panel)
        phone.denied = true
        #expect(await Self.leaves(phone) { _ = await phone.arm.first(arm, scope: "home", store: store, now: Self.now) })
        #expect(phone.asked >= 1 && phone.handed == 0 && phone.taken == 0, "asked, and never handed one")
        #expect(try store.snapshot().armCheck?.operationID == arm.id)
    }

    @Test("Denied: a Lock leaves without waiting, nothing is handed over, and its check is saved")
    func deniedLock() async throws {
        let phone = Phone(), (store, lock) = try Self.begun("lock", Self.door)
        phone.denied = true
        #expect(await Self.leaves(phone) { await phone.door.begin(lock, name: "Front Door", scope: "home", store: store, now: Self.now) })
        #expect(phone.asked >= 1 && phone.handed == 0 && phone.taken == 0, "asked, and never handed one")
        #expect(try store.snapshot().lockCheck?.operationID == lock.id)
    }

    @Test("Denied: a failed Arm still gets its one retry")
    func deniedRetry() async throws {
        let phone = Phone(), (store, arm) = try Self.begun("armAway", Self.panel)
        phone.denied = true
        let first = await phone.arm.first(arm, scope: "home", store: store, now: Self.now)
        #expect(first)
        #expect(try store.claimLockStepDispatch(expectedScope: "home", operationID: arm.id, now: Self.now + 1) == .claimed)
        _ = try store.finishAlarmOperation(expectedScope: "home", operationID: arm.id, error: "Couldn't confirm · Refresh to check")
        #expect(await phone.arm.begin(arm, sent: true, scope: "home", store: store, first: first, now: Self.now + 25))
        #expect(armRetryMaySend(try store.snapshot(), scope: "home", config: Self.config, operationID: arm.id, now: Self.now + 26))
        #expect(phone.taken == 0)
    }

    @Test("Allowed: iOS has the alert before the Arm may leave")
    func allowed() async throws {
        let phone = Phone(), (store, arm) = try Self.begun("armAway", Self.panel)
        #expect(await phone.arm.first(arm, scope: "home", store: store, now: Self.now))
        #expect(phone.taken == 1)
    }

    @Test("iOS doesn't say whether it is allowed: the notice is handed over")
    func noAnswer() async {
        let phone = Phone()
        phone.answers = false
        await phone.handOver(limit: .milliseconds(20))
        #expect(phone.taken == 1)
        phone.answers = true
    }

    @Test("Allowed meanwhile in Settings: the next one is handed over, as iOS is asked each time")
    func allowedLater() async {
        let phone = Phone()
        phone.denied = true
        await phone.handOver()
        #expect(phone.taken == 0)
        phone.denied = false
        await phone.handOver()
        #expect(phone.taken == 1 && phone.asked == 2)
    }

    // MARK: - The card's garage (QA-479)

    /// iOS's notification centre with the card's garage notices, each with an id of its own. It answers only when the test says so.
    private final class Centre: @unchecked Sendable {
        private let lock = NSLock()
        private var (_waiting, _showing, _steps): (Set<String>, [String], [String])
        private var asked: (id: String, taken: @Sendable () -> Void)?
        init(waiting: Set<String>) { (_waiting, _showing, _steps) = (waiting, [], []) }
        /// Still to come.
        var waiting: Set<String> { lock.withLock { _waiting } }
        var showing: [String] { lock.withLock { _showing } }
        /// What Hearth asked of it, in order.
        var steps: [String] { lock.withLock { _steps } }
        func add(_ id: String, taken: @escaping @Sendable () -> Void) { lock.withLock { _steps.append("add"); asked = (id, taken) } }
        func cancel(_ id: String) { lock.withLock { _steps.append("cancel"); _waiting.remove(id) } }
        func answers(refuses: Bool) {
            let taken = lock.withLock { () -> (@Sendable () -> Void)? in
                defer { asked = nil }
                guard let asked, !refuses else { return nil }
                _showing.append(asked.id)
                return asked.taken
            }
            taken?()
        }
        func tells(_ close: String, safetyOn: Bool = true) {
            tellGarageDidntClose(safetyOn: safetyOn, takeBack: { self.cancel(close) }) { self.add(GarageSafetyText.didntCloseID, taken: $0) }
        }
    }
    private static let mine = GarageSafetyText.unconfirmedPrefix + "a", newer = GarageSafetyText.unconfirmedPrefix + "b"

    @Test("The card's garage: \"Garage didn't close\" goes to iOS first, and only once iOS has it is that Close's \"Can't confirm\" cancelled", arguments: [false, true])
    func cardsGarage(refuses: Bool) {
        let centre = Centre(waiting: [Self.mine, Self.newer])
        centre.tells(Self.mine)
        #expect(centre.waiting == [Self.mine, Self.newer], "iOS hasn't answered yet, and may end Hearth now")
        centre.answers(refuses: refuses)
        #expect(centre.steps == (refuses ? ["add"] : ["add", "cancel"]))
        #expect(centre.showing == (refuses ? [] : [GarageSafetyText.didntCloseID]))
        #expect(centre.waiting == (refuses ? [Self.mine, Self.newer] : [Self.newer]), "refused, it still comes; a newer Close's always does")
    }

    @Test("The card's garage with Safety alerts off: nothing is shown, and its \"Can't confirm\" goes")
    func cardsGarageAlertsOff() {
        let centre = Centre(waiting: [Self.mine, Self.newer])
        centre.tells(Self.mine, safetyOn: false)
        #expect(centre.steps == ["cancel"] && centre.showing.isEmpty && centre.waiting == [Self.newer])
    }

    /// This part compiles only with the app.
    @Test("The card's garage: the app tells it this way, with these two notices")
    func cardsGarageWired() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Shared/DoorActionIntent.swift"), encoding: .utf8)
        let owed = try #require(source.components(separatedBy: "static func postOwedAlert(").last?.components(separatedBy: "\n    }\n").first)
        #expect(owed.contains("tellGarageDidntClose(safetyOn: HouseFeaturesStore.safetyEnabled, takeBack: { cancelUnconfirmed(owing) }) {\n            HouseNotify.postImmediate(id: GarageSafetyText.didntCloseID,"))
        #expect(owed.contains("body: GarageSafetyText.didntCloseBody, taken: $0)"))
        #expect(owed.components(separatedBy: "cancelUnconfirmed(").count == 2 && owed.components(separatedBy: "HouseNotify.").count == 2, "nowhere else")
    }

    @Test("Every notice of a command goes this way, and only a clear no skips one")
    func wired() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Shared/HouseNotify.swift"), encoding: .utf8)
        let replace = try #require(source.components(separatedBy: "static func replace(").last?.components(separatedBy: "\n    }\n").first)
        #expect(replace.contains("NoticeHandover.replace(after: seconds, denied: { await authorizationStatus() == .denied }"))
        #expect(replace.components(separatedBy: "removeDeliveredNotifications(").count == 2 && replace.contains("removeShown: { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id]) }"))
        #expect(replace.components(separatedBy: "await add(id: id, title: title, body: body, after: seconds)").count == 2)
        // One for later in its steps (QA-443): the same question, and what is taken away is only asked for.
        let later = try #require(source.components(separatedBy: "static func later(").last?.components(separatedBy: "\n    }\n").first)
        #expect(later.contains("denied: { await NoticeHandover.isDenied { await authorizationStatus() == .denied } }"))
        #expect(later.contains("clearShown: { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id]) }"))
        #expect(later.contains("cancel: { cancel(ids: [id]) }"))
        #expect(later.contains("add: { if wanted() { await add(id: id, title: $0.title, body: $0.body, after: $1) } }"))
        // The last word: whether iOS took it, so that the one still to come goes only then (QA-478).
        #expect(later.contains("guard wanted() else { return false }\n                return await replace(id: id, title: notice.title, body: notice.body, after: nil)"))
        #expect(replace.contains("taken = await add(") && replace.contains("return taken"))
        let now = try #require(source.components(separatedBy: "static func postImmediate(").last)
        #expect(now.contains("let awake = CpProcessAwake(") && now.contains("{ error in\n            defer { awake.end() }"), "not paused before iOS has answered")
        #expect(now.contains("} else { taken() }"))
        #expect(source.components(separatedBy: "await add(id:").count == 3, "nothing else hands one over")
        for (file, id) in [("ArmSafety", "ArmSafetyText.alertID"), ("LockSafety", "LockSafetyText.alertID")] {
            let code = try String(contentsOf: root.appendingPathComponent("Shared/\(file).swift"), encoding: .utf8)
            #expect(code.contains("HouseNotify.postImmediate(id: \(id), title: $0.title, body: $0.body, taken: $1)"), "\(file)")
        }
        let goodnight = try String(contentsOf: root.appendingPathComponent("Shared/GoodnightShared.swift"), encoding: .utf8)
        #expect(goodnight.contains("later: HouseNotify.later(id: GoodnightGarageAlert.id))"))
        for (file, notices) in [("ArmSafety", 1), ("LockSafety", 1), ("GoodnightShared", 3)] {
            let code = try String(contentsOf: root.appendingPathComponent("Shared/\(file).swift"), encoding: .utf8)
            #expect(code.components(separatedBy: "await HouseNotify.replace(id:").count == notices + 1, "\(file)")
        }
    }
}
