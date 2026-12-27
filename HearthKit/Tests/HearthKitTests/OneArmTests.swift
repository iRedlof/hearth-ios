import Foundation
import HearthCore
import Testing
@testable import HearthKit

/// Hearth never sends a second Arm by itself (QA-546): one tap sends one Arm, and a lost one is told.
@Suite("One tap sends one Arm (QA-546)")
struct OneArmTests {
    private static let panel = "alarm_control_panel.home"
    private static let start = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 600).rounded())

    /// What iOS holds of the one alert: when "Couldn't confirm" is due, and what was posted.
    private final class Phone: @unchecked Sendable {
        private let lock = NSLock()
        private var _due: Date?, _posts: [String] = []
        var due: Date? { get { lock.withLock { _due } } set { lock.withLock { _due = newValue } } }
        var posts: [String] { lock.withLock { _posts } }
        var notifier: ArmSafetyNotifier {
            ArmSafetyNotifier(schedule: { _, at in self.due = at }, post: { alert, taken in self.lock.withLock { self._posts.append(alert.title) }; taken() },
                              cancelScheduled: { self.due = nil }, remove: { self.due = nil }, enabled: { true }, failed: { Issue.record($0) })
        }
    }

    /// A clock that only `wait` moves, and a panel that does whatever any further Arm asks.
    private final class Home: @unchecked Sendable {
        private let lock = NSLock()
        private let states: @Sendable (TimeInterval) -> String?
        private var _seconds: TimeInterval, _arms = 0
        init(at seconds: TimeInterval, _ states: @escaping @Sendable (TimeInterval) -> String?) { _seconds = seconds; self.states = states }
        var seconds: TimeInterval { lock.withLock { _seconds } }
        var arms: Int { lock.withLock { _arms } }
        func wait() { lock.withLock { _seconds += 2 } }
        func arm() { lock.withLock { _arms += 1 } }
        var state: String? { arms > 0 ? "armed_home" : states(seconds) }
        func read() throws -> HaStateReading {
            guard let state else { throw URLError(.timedOut) }
            return HaStateReading(entityID: panel, json: #"{"entity_id":"\#(panel)","state":"\#(state)","attributes":{"supported_features":63}}"#, checkedAt: start + seconds)
        }
    }

    private struct Told: Equatable { let furtherArms: Int, panel: String?, alerts: [String], at: TimeInterval, due: TimeInterval? }

    /// "Arm home" is tapped at 0 and its step ends without "armed" at `ends`; `sent`: its request left at 1. Then what Safety
    /// alerts do, as `AlarmActionRuntime` puts it together. `lockedAt`: when Lock is tapped on the same card.
    private static func failedArm(sent: Bool, ends: TimeInterval, lockedAt: TimeInterval? = nil, _ states: @escaping @Sendable (TimeInterval) -> String?) async throws -> Told {
        let store = HaStateStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                 initialConfig: HaConfig(baseUrl: "https://home.example", token: "t", entityId: panel, lockId: "lock.front"), initialScope: "home")
        let phone = Phone(), home = Home(at: ends, states)
        let arm = try #require(try store.beginAlarmOperation(expectedScope: "home", expectedRevision: try store.snapshot().alarmRevision,
                                                             entityID: panel, action: "armHome", now: start)?.alarmOperation)
        #expect(await phone.notifier.first(arm, scope: "home", store: store, now: start))
        if sent { #expect(try store.claimLockStepDispatch(expectedScope: "home", operationID: arm.id, now: start + 1) == .claimed) }
        #expect(await phone.notifier.begin(arm, sent: sent, scope: "home", store: store, first: true, now: start + ends))
        _ = try store.finishAlarmOperation(expectedScope: "home", operationID: arm.id, error: "Couldn't confirm · Refresh to check")
        let config = try #require(try store.snapshot().config)
        let ending = await follow(home, sent: sent, ours: {
            let context = try? store.snapshot()
            return armRetryMaySend(context, scope: "home", config: config, operationID: arm.id, now: start + home.seconds)
        }) { reading in
            if let lockedAt, home.seconds >= lockedAt, let now = try? store.snapshot(), now.alarmOperation?.id == arm.id {
                let lock = try? store.beginAlarmOperation(expectedScope: "home", expectedRevision: now.alarmRevision, entityID: "lock.front",
                                                          action: "lock", now: start + home.seconds)
                #expect(lock?.alarmOperation?.action == "lock")
            }
            await phone.notifier.settle(reading, scope: "home", store: store, now: start + home.seconds)
        }
        phone.notifier.ended(ending, arm, scope: "home", store: store)
        return Told(furtherArms: home.arms, panel: home.state, alerts: phone.posts, at: home.seconds, due: phone.due.map { $0.timeIntervalSince(start) })
    }

    private static func follow(_ home: Home, sent: Bool, ours: @escaping @Sendable () -> Bool, _ settle: @escaping @Sendable (HaStateReading) async -> Void) async -> ArmRetryEnding {
        await runArmSafetyRetry(entityID: panel, action: "armHome", moved: false, maySend: ours, read: {
            let reading = try home.read()
            await settle(reading)
            return reading
        }, send: { _ in home.arm() }, wait: { home.wait() })
    }

    /// The panel reads "disarmed" after the tap: whatever the reason, Hearth sends nothing more and tells it.
    @Test("The panel reads disarmed all the time: nothing more is sent, and it is told 20 s after its step")
    func staysOff() async throws {
        #expect(try await Self.failedArm(sent: true, ends: 20) { _ in "disarmed" }
            == Told(furtherArms: 0, panel: "disarmed", alerts: ["Home alarm won't arm (Home)"], at: 40, due: nil))
    }

    /// The first reading is "unavailable": nothing is sent, not then and not later.
    @Test("The panel can't be read at the tap and reads disarmed later: no Arm leaves, and \"Arm wasn't sent\" comes once, with that reading", arguments: [
        ("unavailable", 1.0), ("unavailable", 5), ("unavailable", 21), ("unknown", 5), (nil, 5),
    ] as [(String?, TimeInterval)])
    func unreadableAtTheTap(_ before: String?, _ readable: TimeInterval) async throws {
        #expect(try await Self.failedArm(sent: false, ends: 1) { $0 < readable ? before : "disarmed" }
            == Told(furtherArms: 0, panel: "disarmed", alerts: ["Arm wasn't sent"], at: readable, due: nil))
    }

    @Test("Not readable for 20 s either: nothing is sent, and \"Couldn't confirm\" stays due")
    func neverReadable() async throws {
        #expect(try await Self.failedArm(sent: false, ends: 1) { _ in "unavailable" }
            == Told(furtherArms: 0, panel: "unavailable", alerts: [], at: 21, due: 151))
    }

    @Test("A slow panel that arms 20 to 40 s after the tap: no alert, and none is left to come", arguments: [20.0, 22, 30, 40])
    func slowPanel(_ arms: TimeInterval) async throws {
        #expect(try await Self.failedArm(sent: true, ends: 20) { $0 < arms ? "disarmed" : "armed_home" }
            == Told(furtherArms: 0, panel: "armed_home", alerts: [], at: arms, due: nil))
    }

    @Test("It armed, or began to, and is off again: told with that reading")
    func fallsBack() async throws {
        #expect(try await Self.failedArm(sent: true, ends: 20) { $0 < 24 ? "disarmed" : $0 < 28 ? "arming" : "disarmed" }
            == Told(furtherArms: 0, panel: "disarmed", alerts: ["Home alarm won't arm (Home)"], at: 28, due: nil))
    }

    /// Lock and Unlock share the card's one record with Arm. They say nothing about the alarm, so its readings go on.
    @Test("The door is locked from the card meanwhile and the panel arms later: no alert", arguments: [20.0, 26])
    func lockThenArmed(_ locked: TimeInterval) async throws {
        #expect(try await Self.failedArm(sent: true, ends: 20, lockedAt: locked) { $0 < 30 ? "disarmed" : "armed_home" }
            == Told(furtherArms: 0, panel: "armed_home", alerts: [], at: 30, due: nil))
    }

    @Test("The door is locked from the card meanwhile and the alarm stays off: told once, at the same time as without", arguments: [20.0, 26])
    func lockAndOff(_ locked: TimeInterval) async throws {
        #expect(try await Self.failedArm(sent: true, ends: 20, lockedAt: locked) { _ in "disarmed" }
            == Told(furtherArms: 0, panel: "disarmed", alerts: ["Home alarm won't arm (Home)"], at: 40, due: nil))
    }

    @Test("The step ended late, so its tap is over 90 s old: the readings still go on for 20 s", arguments: [("armed_home", 105.0), ("disarmed", 115)])
    func oldTap(_ later: String, _ told: TimeInterval) async throws {
        #expect(try await Self.failedArm(sent: true, ends: 95) { $0 < 105 ? "disarmed" : later }
            == Told(furtherArms: 0, panel: later, alerts: later == "disarmed" ? ["Home alarm won't arm (Home)"] : [], at: told, due: nil))
    }

    /// The runtime is compiled only with the app, so its source is read: the card's own command is the only one there.
    @Test("The card sends a command to the alarm in one place only")
    func oneSend() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let runtime = try String(contentsOf: root.appendingPathComponent("Shared/AlarmActionRuntime.swift"), encoding: .utf8)
        #expect(runtime.components(separatedBy: "callService(").count == 2)
        #expect(runtime.components(separatedBy: "HaClient(").count == 2)
    }
}
