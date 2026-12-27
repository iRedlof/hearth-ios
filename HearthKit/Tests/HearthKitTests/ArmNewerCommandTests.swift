import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// An Arm of the person's that failed, and everyone else: a newer command wins, someone else's Arm is never told
/// as a failed one, and no check is ever without its alert (F-61b, QA-213).
@Suite("A failed Arm and everyone else (QA-213)")
struct ArmNewerCommandTests {
    private static let panel = "alarm_control_panel.home"
    /// A minute ago: when taps are found unreadable is the real time.
    private static let now = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 60).rounded())
    private static let config = HaConfig(baseUrl: "https://home.example", token: "t", entityId: panel, lockId: "lock.front")

    private struct House {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store: HaStateStore
        init() { store = HaStateStore(directory: folder, initialConfig: config, initialScope: "home") }

        @discardableResult
        func tap(_ action: String, at seconds: TimeInterval = 0, _ entity: String = panel) throws -> AlarmOperation {
            try #require(try store.beginAlarmOperation(expectedScope: "home", expectedRevision: try store.snapshot().alarmRevision,
                                                       entityID: entity, action: action, now: now + seconds)?.alarmOperation)
        }
        /// A card takes no newer tap while one is on its way.
        func fail(_ arm: AlarmOperation) throws {
            _ = try store.finishAlarmOperation(expectedScope: "home", operationID: arm.id, error: "Couldn't confirm · Refresh to check")
        }
        /// An Arm that failed, with the readings after it still to come.
        func failedArm(sent: Bool = true) throws -> AlarmOperation {
            let arm = try tap("armHome")
            #expect(try store.beginArmCheck(expectedScope: "home", operationID: arm.id, sent: sent, now: now))
            try fail(arm)
            return arm
        }
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        var lines: [String] { lock.withLock { all } }
        func add(_ line: String) { lock.withLock { all.append(line) } }
    }

    // MARK: A first Arm answered 401

    /// It may have been sent: whatever the readings say, its alert waits for a later one (QA-193).
    @Test("A first Arm answered 401, signed in or with a pasted token, isn't read on for", arguments: [
        HaClientText.notSent, HaClientText.signedOut, HaClientText.unavailable, "Sign-in rejected: check the token",
    ], [["disarmed"], ["unavailable"], ["disarmed", "arming"], ["arming", "disarmed"], ["armed_away"], ["armed_home"], []])
    func firstArm401(_ message: String, _ after: [String]) async throws {
        nonisolated(unsafe) var sends = 0, reads = 0
        var result: AlarmActionResult?
        do {
            result = try await executeAlarmAction(entityID: Self.panel, action: "armHome", isCurrent: { true }, read: {
                defer { reads += 1 }
                if reads > 0, after.isEmpty { throw URLError(.timedOut) }
                let state = reads == 0 ? "disarmed" : after[min(reads, after.count) - 1]
                return HaStateReading(entityID: Self.panel, json: #"{"entity_id":"\#(Self.panel)","state":"\#(state)","attributes":{"supported_features":7}}"#,
                                      checkedAt: Date(timeIntervalSince1970: TimeInterval(reads)))
            }, send: { _ in sends += 1; throw HaError(message, code: 401) }, wait: {})
        } catch { #expect(after.first == "disarmed", "only a panel read as disarmed ends as not armed: \(error)") }
        #expect(sends == 1)
        if let result { #expect(!alarmSafetyRetryApplies(result, action: "armHome", sendUncertain: false, enabled: true), "\(result)") }
        #expect((result == .confirmed) == (after == ["armed_home"]))
    }

    // MARK: An Arm of Hearth's own

    /// Goodnight's Arm and the card's Disarm meet in one locked step.
    @Test("A Disarm while an Arm of Hearth's own is on its way waits for it, then is sent though the panel reads disarmed")
    func disarmMeetsIt() async throws {
        let house = House(), seen = Seen()
        let card = CardDisarm(store: house.store, alert: GoodnightAlert(show: { _, _ in }, remove: {}), runs: nil, home: "home",
                              now: { Self.now + 6 }, sleep: { _ in })
        #expect(try house.store.claimHearthArm("goodnight", entityID: Self.panel, target: "armed_home", since: Self.now, now: Self.now + 5))
        try house.tap("disarm", at: 6)
        try house.store.endHearthArm("goodnight", .accepted)
        let late = try #require(try await card.lateArm(Self.panel))
        let states = Seen()
        let result = try await executeAlarmAction(entityID: Self.panel, action: "disarm", isCurrent: { true }, read: {
            states.add("read")
            return Self.reading(states.lines.count == 2 ? "armed_home" : "disarmed")
        }, send: { seen.add($0.service) }, wait: {}, lateArm: late)
        #expect(result == .confirmed)
        #expect(seen.lines == ["alarm_disarm"])
        #expect(states.lines.count == 3)   // not by the first "disarmed"
    }

    @Test("A Disarm answered 401 while that Arm may still land isn't confirmed by \"disarmed\"")
    func disarm401() async throws {
        let late = LateArm(mayLand: { true })
        let result = try await executeAlarmAction(entityID: Self.panel, action: "disarm", isCurrent: { true }, read: { Self.reading("disarmed") },
            send: { _ in throw HaError(HaClientText.notSent, code: 401) }, wait: {}, lateArm: late)
        #expect(result == .refusedUnconfirmed)
    }

    // MARK: Someone else's Arm

    private static func reading(_ state: String?) -> HaStateReading {
        HaStateReading(entityID: panel, json: #"{"entity_id":"\#(panel)","state":"\#(state ?? "unavailable")","attributes":{"supported_features":63}}"#, checkedAt: now)
    }

    @Test("Home Assistant refuses the Arm: how the panel then is decides, and it is sent once", arguments: [
        (["armed_home"], .confirmed, 1),                              // someone armed it as asked
        (["disarmed", "armed_home"], .confirmed, 2),                  // Home Assistant was behind
        (["arming", "armed_home"], .confirmed, 2),
        (["armed_away"], .refusedLeft("armed_away"), 1),
        (["triggered"], .refusedLeft("triggered"), 1),
        ([nil], .refusedUnconfirmed, 3), (["arming"], .refusedUnconfirmed, 11), (["pending"], .refusedUnconfirmed, 11),
        (["disarmed"], nil, 3), ([nil, nil, "disarmed"], nil, 3),     // nil: its own refusal
    ] as [([String?], AlarmActionResult?, Int)])
    func refused(_ states: [String?], _ expected: AlarmActionResult?, _ reads: Int) async throws {
        let sends = Seen(), read = Seen()
        func arm() async throws -> AlarmActionResult {
            try await executeAlarmAction(entityID: Self.panel, action: "armHome", isCurrent: { true }, read: {
                defer { if !sends.lines.isEmpty { read.add("") } }
                return Self.reading(sends.lines.isEmpty ? "disarmed" : states[min(read.lines.count, states.count - 1)])
            }, send: { sends.add($0.service); throw HaError("Service rejected", code: 400) }, wait: {})
        }
        if let expected { #expect(try await arm() == expected) } else {
            await #expect(throws: HaError.self) { try await arm() }
        }
        #expect(sends.lines == ["alarm_arm_home"] && read.lines.count == reads)
        if let expected { #expect(!alarmSafetyRetryApplies(expected, action: "armHome", sendUncertain: false, enabled: true)) }
    }

    @Test("A refused Disarm or Lock keeps its own words at once", arguments: [("disarm", Self.panel, "armed_home"), ("lock", "lock.front", "unlocked")])
    func otherRefusals(_ action: String, _ entity: String, _ state: String) async {
        let reads = Seen()
        await #expect(throws: HaError.self) {
            try await executeAlarmAction(entityID: entity, action: action, isCurrent: { true }, read: {
                reads.add("")
                return HaStateReading(entityID: entity, json: #"{"entity_id":"\#(entity)","state":"\#(state)"}"#, checkedAt: Self.now)
            }, send: { _ in throw HaError("Service rejected", code: 400) }, wait: {})
        }
        #expect(reads.lines.count == 1)
    }

    @Test("Never sent: going off is said, someone else's Arm is no failure, and only an unreadable panel is read on for")
    func neverSent() {
        #expect(armNeverSent("triggered") == .left("triggered"))
        for state in ["armed_away", "armed_home", "arming", "pending", "disarmed", "disarming"] { #expect(armNeverSent(state) == .notSent) }
        for state in [nil, "unknown", "unavailable"] { #expect(armNeverSent(state) == .unread) }
        #expect(ArmSafetyText.alert(.otherMode("armed_away"), action: "armHome", sent: false) == nil)
        #expect(ArmSafetyText.alert(.notArmed, action: "armHome", sent: false)?.title == "Arm wasn't sent")
        #expect(ArmSafetyText.alert(.triggered, action: "armHome", sent: true) == nil)
    }

    @Test("The card says why, never \"Didn't arm\", and only while the panel is still so")
    func words() throws {
        for (state, words) in [("triggered", "The alarm is going off, so it wasn't changed."),
                               ("armed_away", "The alarm was already armed Away, so it wasn't changed to Home.")] {
            let house = House(), arm = try house.tap("armHome")
            let ended = try #require(try house.store.finishArmLeft(expectedScope: "home", operationID: arm.id, state: state)?.alarmOperation)
            func card(_ now: String) -> AlarmSnapshot {
                var snapshot = AlarmSnapshot.sample
                snapshot.entityID = Self.panel
                snapshot.stateWord = statusFor(now).title
                return alarmApplyingOperation(snapshot, ended)
            }
            #expect(card(state).railDetail == words && card(state).railDetailSpoken == words)
            #expect(card(state).alarmKeyTitle(for: "armHome") == nil)
            #expect(card("disarmed").operation == nil && card("disarmed").railDetail == AlarmSnapshot.sample.railDetail)
            #expect(try house.store.finishArmLeft(expectedScope: "home", operationID: arm.id, state: state) == nil)   // over already
        }
    }

    // MARK: The alert before its check

    private static func notifier(_ seen: Seen, _ store: HaStateStore) -> ArmSafetyNotifier {
        ArmSafetyNotifier(schedule: { _, at in
            seen.add("due \(Int(at.timeIntervalSince(now))), \((try? store.snapshot())?.armCheck == nil ? "no check" : "check")")
        }, post: { seen.add($0.title); $1() }, cancelScheduled: { seen.add("cancelled") }, remove: { seen.add("removed") },
                          enabled: { true }, failed: { _ in seen.add("error") })
    }

    @Test("The system has the alert before the check is saved, wherever iOS stops Hearth")
    func alertFirst() async throws {
        let house = House(), arm = try house.tap("armHome"), seen = Seen()
        #expect(await Self.notifier(seen, house.store).begin(arm, sent: true, scope: "home", store: house.store, now: Self.now))
        #expect(seen.lines == ["due 150, no check"])
        #expect(try house.store.snapshot().armCheck != nil)
    }

    @Test("A check that isn't saved: replaced by a newer command its alert goes, or gets that one's time; after an error it stays")
    func notSaved() async throws {
        let none = House(), first = try none.tap("armHome"), gone = Seen()
        try none.fail(first)
        try none.tap("disarm", at: 1)
        #expect(await !Self.notifier(gone, none.store).begin(first, sent: true, scope: "home", store: none.store, now: Self.now + 2))
        #expect(gone.lines == ["due 152, no check", "cancelled"])

        let newer = House(), old = try newer.tap("armHome"), seen = Seen()
        try newer.fail(old)
        let arm = try newer.tap("armAway", at: 1)
        #expect(try newer.store.beginArmCheck(expectedScope: "home", operationID: arm.id, sent: true, now: Self.now + 1))
        #expect(await !Self.notifier(seen, newer.store).begin(old, sent: true, scope: "home", store: newer.store, now: Self.now + 2))
        #expect(seen.lines == ["due 152, check", "due 151, check"])

        let broken = House(), lost = try broken.tap("armHome"), kept = Seen()
        for name in try FileManager.default.contentsOfDirectory(atPath: broken.folder.path) where name.hasSuffix(".json") {
            try Data("damaged".utf8).write(to: broken.folder.appendingPathComponent(name))
        }
        #expect(await !Self.notifier(kept, broken.store).begin(lost, sent: true, scope: "home", store: broken.store, now: Self.now))
        #expect(kept.lines == ["due 150, no check", "error"])
    }

    // MARK: A newer Arm whose check isn't saved yet (QA-396)

    /// What iOS holds: when "Couldn't confirm" is due. `before` runs while iOS takes an alert, `after` once it has it.
    private final class Phone: @unchecked Sendable {
        private let lock = NSLock()
        private var _due: Date?
        var due: Date? { get { lock.withLock { _due } } set { lock.withLock { _due = newValue } } }
        func notifier(before: @escaping @Sendable () throws -> Void = {}, after: @escaping @Sendable () throws -> Void = {}) -> ArmSafetyNotifier {
            ArmSafetyNotifier(schedule: { _, at in
                do { try before(); self.due = at; try after() } catch { Issue.record(error) }
            }, post: { $1() }, cancelScheduled: { self.due = nil }, remove: { self.due = nil }, enabled: { true },
                              failed: { Issue.record($0) })
        }
    }

    enum Newer: CaseIterable, Sendable { case pending, uncertain, armed, notSent, left, told }

    /// How far the newer Arm has come without its check saved (`told`: it was, and its failure was told).
    private static func bring(_ arm: AlarmOperation, to state: Newer, _ store: HaStateStore) throws {
        func send() throws { #expect(try store.claimLockStepDispatch(expectedScope: "home", operationID: arm.id, now: now + 2) == .claimed) }
        func fail() throws { _ = try store.finishAlarmOperation(expectedScope: "home", operationID: arm.id, error: "Couldn't confirm · Refresh to check") }
        switch state {
        case .pending: break
        case .uncertain: try send(); try fail()
        case .armed: try send(); _ = try store.finishAlarmOperation(expectedScope: "home", operationID: arm.id, error: nil)
        case .notSent: _ = try store.finishAlarmNotSent(expectedScope: "home", operationID: arm.id)
        case .left: _ = try store.finishArmLeft(expectedScope: "home", operationID: arm.id, state: "armed_home")
        case .told:
            #expect(try store.beginFirstArmCheck(expectedScope: "home", operationID: arm.id, now: now + 1))
            try send(); try fail()
            #expect(try store.endFirstArmCheck(expectedScope: "home", operationID: arm.id, .refused, now: now + 3) != nil)
        }
    }

    @Test("An old Arm's readings end in between: the newer Arm keeps its alert at its own time while it may owe one, else none is left", arguments: Newer.allCases, [false, true])
    func oldRetryInTheGap(_ state: Newer, _ endsFirst: Bool) async throws {
        let house = House(), old = try house.failedArm(), phone = Phone(), store = house.store
        let arm = try house.tap("armAway", at: 1)
        let owes = state == .pending || state == .uncertain
        #expect(await phone.notifier(after: {
            if endsFirst { phone.notifier().ended(.notArmed, old, scope: "home", store: store) }
            try Self.bring(arm, to: state, store)
            if !endsFirst { phone.notifier().ended(.notArmed, old, scope: "home", store: store) }
        }).first(arm, scope: "home", store: store, now: Self.now + 1) == owes)
        #expect(phone.due == (owes ? Self.now + 151 : nil))
        #expect(try store.snapshot().armCheck?.noticeAt == (owes ? Self.now + 151 : nil))
        guard owes else { return }
        // Armed after all: it goes.
        if state == .pending { #expect(try store.claimLockStepDispatch(expectedScope: "home", operationID: arm.id, now: Self.now + 3) == .claimed) }
        let armed = HaStateReading(entityID: Self.panel, json: #"{"entity_id":"\#(Self.panel)","state":"armed_away"}"#, checkedAt: Self.now + 10)
        await phone.notifier().settle(armed, scope: "home", store: store, now: Self.now + 10)
        #expect(phone.due == nil)
    }

    @Test("An old Arm's later time lands in between: the newer Arm's alert comes at its own time, or none is left", arguments: Newer.allCases, [false, true])
    func oldPostponeInTheGap(_ state: Newer, _ landsFirst: Bool) async throws {
        let house = House(), phone = Phone(), store = house.store, newer = Taps()
        _ = try house.failedArm()
        let owes = state == .pending || state == .uncertain
        // A long exit delay moves the old Arm's alert to 212, and iOS takes that only after the newer tap.
        let arming = HaStateReading(entityID: Self.panel, json: #"{"entity_id":"\#(Self.panel)","state":"arming","attributes":{"exit_delay":180}}"#, checkedAt: Self.now + 2)
        await phone.notifier(before: {
            guard newer.arm == nil else { return }   // only while the old one waits for iOS
            let arm = try house.tap("armAway", at: 2)
            newer.arm = arm
            phone.due = Self.now + 152
            if !landsFirst { try Self.bring(arm, to: state, store) }
        }).settle(arming, scope: "home", store: store, now: Self.now + 2)
        let arm = try #require(newer.arm)
        if landsFirst {
            #expect(phone.due == Self.now + 152)
            try Self.bring(arm, to: state, store)
        } else { #expect(phone.due == (owes ? Self.now + 152 : nil)) }
        guard owes || state != .told else { return }
        // The newer Arm's own step goes on where it was: iOS has its alert, and now its check is saved.
        let late = phone.due
        let step = phone.notifier(before: { #expect(phone.due == late) })
        #expect(await step.first(arm, scope: "home", store: store, now: Self.now + 2) == owes)
        #expect(phone.due == (owes ? Self.now + 152 : nil))
    }

    @Test("The newer Arm reads as armed while an old alert still waits for iOS: once its step is over none is left")
    func armedWhileTheOldOneWaits() async throws {
        let house = House(), phone = Phone(), store = house.store, newer = Taps()
        _ = try house.failedArm()
        let arming = HaStateReading(entityID: Self.panel, json: #"{"entity_id":"\#(Self.panel)","state":"arming","attributes":{"exit_delay":180}}"#, checkedAt: Self.now + 2)
        await phone.notifier(before: {
            guard newer.arm == nil else { return }
            let arm = try house.tap("armAway", at: 2)
            newer.arm = arm
            #expect(try store.beginFirstArmCheck(expectedScope: "home", operationID: arm.id, now: Self.now + 2))
            #expect(try store.claimLockStepDispatch(expectedScope: "home", operationID: arm.id, now: Self.now + 3) == .claimed)
            let armed = HaStateReading(entityID: Self.panel, json: #"{"entity_id":"\#(Self.panel)","state":"armed_away"}"#, checkedAt: Self.now + 4)
            #expect(try store.settleArmCheck(expectedScope: "home", reading: armed, now: Self.now + 4).result == .ended(.armed))
        }).settle(arming, scope: "home", store: store, now: Self.now + 2)
        let arm = try #require(newer.arm)
        _ = try store.finishAlarmOperation(expectedScope: "home", operationID: arm.id, error: nil)
        phone.notifier().firstEnded(.armed, arm, scope: "home", store: store)
        #expect(phone.due == nil)
    }

    private final class Taps: @unchecked Sendable {
        private let lock = NSLock()
        private var _arm: AlarmOperation?
        var arm: AlarmOperation? { get { lock.withLock { _arm } } set { lock.withLock { _arm = newValue } } }
    }

    @Test("A newer Disarm or Lock, or nothing newer: the old alert still goes", arguments: ["disarm", "lock", nil] as [String?])
    func oldAlertGoes(_ newer: String?) throws {
        for ending in [ArmRetryEnding.notArmed, .unknown, .armed] {
            let house = House(), old = try house.failedArm(), seen = Seen()
            if let newer { try house.tap(newer, at: 1, newer == "lock" ? "lock.front" : Self.panel) }
            try house.store.dropArmCheck(expectedScope: "home")
            Self.notifier(seen, house.store).ended(ending, old, scope: "home", store: house.store)
            #expect(seen.lines == ["cancelled"], "\(ending)")
        }
    }

    @Test("Never sent, and someone else arms it another way: nothing is posted; one that was sent says it", arguments: [(false, 0), (true, 1)])
    func someoneElsesMode(_ sent: Bool, _ posts: Int) async throws {
        let house = House(), arm = try house.failedArm(sent: sent), seen = Seen()
        Self.notifier(seen, house.store).ended(.otherMode("armed_away"), arm, scope: "home", store: house.store)
        // Told, the one still to come goes only once iOS has the new one: never a moment without one (QA-478).
        #expect(seen.lines == (posts == 0 ? ["removed"] : ["Armed away instead", "cancelled"]))
    }
}
