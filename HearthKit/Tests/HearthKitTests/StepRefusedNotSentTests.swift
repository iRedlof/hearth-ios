import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import HearthCore
@testable import HearthKit

/// QA-193 (#320 review): a command answered 401 while the sign-in is good says "wasn't sent", but for safety it
/// is a refusal like any other. Run through the real client: a Close still owes its alert, Lock keeps its approved
/// retry and its "won't lock" alert, and nothing else is ever sent again.
@Suite("A 401 on a command keeps every safety alert (QA-193)")
struct StepRefusedNotSentTests {
    static let tap = Date(timeIntervalSince1970: 50_000)
    static let config = HaConfig(baseUrl: "https://home.invalid", token: "", entityId: "alarm_control_panel.home", refreshToken: "inert", lockId: "lock.front",
                                 lockName: "Front Door", doorIdsJson: "[]", doorsChosen: true, garageId: "cover.garage")

    enum Renewal: String, CaseIterable, Sendable {
        case works, refused, unreachable
        var error: (any Error)? {
            switch self {
            case .works: nil
            case .refused: HaError(HaClientText.signedOut, code: 400)
            case .unreachable: URLError(.timedOut)
            }
        }
    }

    /// Reads are answered; every command is answered 401. `then`: the states the reads after a command show, in turn.
    actor Home {
        private var state: String
        private let then: [String]
        private var after: [String]?
        private let readFails: Bool
        private(set) var commands: [String] = []
        init(_ state: String, then: [String] = [], readFails: Bool = false) { self.state = state; self.then = then; self.readFails = readFails }
        func answer(_ request: URLRequest) throws -> (Data, URLResponse) {
            let path = request.url!.path
            func reply(_ code: Int, _ body: String) -> (Data, URLResponse) {
                (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
            }
            if request.httpMethod == "POST" {
                commands.append(String(path.split(separator: "/").last!))
                if after == nil { after = then }
                return reply(401, "401: Unauthorized")
            }
            if after != nil, readFails { throw URLError(.timedOut) }
            if let next = after?.first { state = next; after?.removeFirst() }
            let id = String(path.split(separator: "/").last!)
            return reply(200, #"{"entity_id":"\#(id)","state":"\#(state)","attributes":{"device_class":"garage","supported_features":11}}"#)
        }
    }

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = StepRefusedNotSentTests.tap
        var now: Date { lock.withLock { value } }
        func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
    }
    actor Count { private(set) var value = 0; func next() -> Int { value += 1; return value } }

    static func client(_ home: Home, _ renewal: Renewal) -> HaClient {
        let count = Count()
        let auth = HaAuth(renew: { _, _ in
            let mine = await count.next()
            if mine > 1, let error = renewal.error { throw error }
            return HaTokens(access: "b\(mine)", expiresAt: .greatestFiniteMagnitude, refresh: nil)
        }, nowMilliseconds: { 0 })
        return HaClient(config, auth: auth, transport: { try await home.answer($0) })
    }
    static func send(_ client: HaClient, _ domain: String, _ service: String, _ id: String) async throws {
        try await client.callService(domain: domain, service: service, entityId: id)
    }
    static func lock(_ client: HaClient, _ action: String = "lock") async throws -> LockStepResult {
        let clock = Clock()
        return try await runLockStep(entityID: "lock.front", action: action, startedAt: tap, isCurrent: { true },
            read: { HaStateReading(entityID: "lock.front", json: try await client.stateJson("lock.front"), checkedAt: clock.now) },
            send: { try await send(client, $0.domain, $0.service, $0.entityID) }, sleep: { clock.advance($0) }, now: { clock.now })
    }
    static func garage(_ client: HaClient, _ action: String) async throws -> GarageStepResult {
        let clock = Clock()
        return try await runGarageStep(entityID: "cover.garage", action: action, startedAt: tap, isCurrent: { true },
            claimDispatch: { _ in .claimed },
            read: { HaStateReading(entityID: "cover.garage", json: try await client.stateJson("cover.garage"), checkedAt: clock.now) },
            send: { try await send(client, $0.domain, $0.service, $0.entityID) }, sleep: { clock.advance($0) }, now: { clock.now })
    }
    static func store() throws -> HaStateStore {
        let store = HaStateStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                 initialConfig: config, initialScope: "scope")
        func reading(_ id: String, _ state: String, _ attributes: String) -> HaStateReading {
            HaStateReading(entityID: id, json: #"{"entity_id":"\#(id)","state":"\#(state)","attributes":\#(attributes)}"#, checkedAt: tap - 5)
        }
        _ = try store.merge(["lock.front": reading("lock.front", "unlocked", "{}"),
                             "cover.garage": reading("cover.garage", "open", #"{"device_class":"garage","supported_features":11}"#)],
                            expectedScope: "scope")
        return store
    }

    @Test("Lock with alerts on, answered 401: its approved retry runs and the alert comes", arguments: Renewal.allCases)
    func lockKeepsItsRetryAndAlert(_ renewal: Renewal) async throws {
        let home = Home("unlocked")
        let client = Self.client(home, renewal)
        guard case .held(let outcome, _, false) = try await Self.lock(client) else { Issue.record("not held"); return }
        #expect(outcome == (renewal == .works ? .refusedNotSent : .refused))
        #expect(await home.commands == ["lock"], "the step itself sends once")

        let store = try Self.store()
        let context = try store.snapshot()
        let operation = try #require(try store.beginAlarmOperation(expectedScope: "scope", expectedRevision: context.alarmRevision,
            entityID: "lock.front", action: "lock", now: Self.tap)?.alarmOperation)
        _ = try store.finishLockStep(expectedScope: "scope", operationID: operation.id, outcome: outcome, heldSince: nil, now: Self.tap + 1)
        #expect(try store.snapshot().alarmOperation?.error == (renewal == .works ? "Lock wasn't sent · Check again" : "Didn't lock · Try again"))
        #expect(try store.beginLockSafetyRetry(expectedScope: "scope", operationID: operation.id, now: Self.tap + 1))

        let alerts = Count()
        let ran = await lockSafetyRetry(action: "lock", outcome: outcome, enabled: true,
            execute: { try await Self.send(client, "lock", "lock", "lock.front") },
            verify: { alarmObservation(HaStateReading(entityID: "lock.front", json: try await client.stateJson("lock.front"), checkedAt: Self.tap),
                                       entityID: "lock.front")?.state == "locked" },
            sleep: { _ in }, onFinalFailure: { _ = await alerts.next() })
        #expect(ran)
        #expect(await alerts.value == 1)
        // The retry may have sent, so the card no longer says it wasn't.
        try store.endLockSafetyRetry(expectedScope: "scope", operationID: operation.id, locked: false)
        #expect(try store.snapshot().alarmOperation?.error == "Didn't lock · Try again")
    }

    @Test("Never retried: Unlock, and Lock with alerts off")
    func onlyLockRetries() {
        #expect(!lockSafetyRetryApplies(action: "unlock", outcome: .refusedNotSent, enabled: true))
        #expect(!lockSafetyRetryApplies(action: "lock", outcome: .refusedNotSent, enabled: false))
        #expect(!lockSafetyRetryApplies(action: "lock", outcome: .notSent, enabled: true), "its deadline stopped it: unchanged")
    }

    @Test("Close answered 401: its alert is owed once and \"Can't confirm\" isn't dropped", arguments: Renewal.allCases)
    func closeKeepsItsAlert(_ renewal: Renewal) async throws {
        let home = Home("open")
        let result = try await Self.garage(Self.client(home, renewal), "close")
        let outcome: WidgetHeldOutcome
        switch result {
        case .refusedNotSent: outcome = .refusedNotSent
        case .refused: outcome = .refused
        default: Issue.record("\(result)"); return
        }
        #expect((outcome == .refusedNotSent) == (renewal == .works))
        #expect(await home.commands == ["close_cover"])
        #expect(!garageCloseCancelsUnconfirmed(result))
        #expect(garageCloseCancelsUnconfirmed(.notSent) && garageCloseCancelsUnconfirmed(.confirmed))

        let store = try Self.store()
        let context = try store.snapshot()
        let operation = try #require(try store.beginDoorOperation(expectedScope: "scope", expectedRevision: context.doorActionRevision,
            entityID: "cover.garage", action: "close", now: Self.tap)?.doorOperation)
        _ = try store.finishGarageStep(expectedScope: "scope", operationID: operation.id, outcome: outcome, heldSince: nil, now: Self.tap + 1)
        if renewal == .works { #expect(try store.snapshot().doorOperation?.error == "Close wasn't sent · Check again") }
        #expect(try store.takeGarageCloseAlert(expectedScope: "scope") == operation.id)
        #expect(try store.takeGarageCloseAlert(expectedScope: "scope") == nil)
    }

    @Test("Open and Unlock answered 401: sent once, no alert")
    func openAndUnlock() async throws {
        let garage = Home("closed"), front = Home("locked")
        #expect(try await Self.garage(Self.client(garage, .works), "open") == .refusedNotSent)
        guard case .held(.refusedNotSent, _, false) = try await Self.lock(Self.client(front, .works), "unlock") else { Issue.record("not held"); return }
        #expect(await garage.commands == ["open_cover"])
        #expect(await front.commands == ["unlock"])
    }

    @Test("It happened anyway: the read says so, never \"wasn't sent\"")
    func happenedAnyway() async throws {
        #expect(try await Self.lock(Self.client(Home("unlocked", then: ["locked"]), .works)) == .confirmed)
        #expect(try await Self.lock(Self.client(Home("unlocked", then: ["locking", "locking", "locked"]), .works)) == .confirmed)
        #expect(try await Self.garage(Self.client(Home("open", then: ["closed"]), .works), "close") == .confirmed)
        #expect(try await Self.garage(Self.client(Home("open", then: ["closing", "closing", "closed"]), .works), "close") == .confirmed)
        // It started and came back: a definite failure, as after any send.
        #expect(try await Self.garage(Self.client(Home("open", then: ["closing", "open"]), .works), "close") == .didntClose)
    }

    @Test("No answer to that read: wasn't sent, and still a refusal for safety")
    func readFails() async throws {
        guard case .held(.refusedNotSent, nil, false) = try await Self.lock(Self.client(Home("unlocked", readFails: true), .works)) else {
            Issue.record("not held"); return
        }
        #expect(try await Self.garage(Self.client(Home("open", readFails: true), .works), "close") == .refusedNotSent)
    }

    static func arm(_ home: Home, _ renewal: Renewal = .works) async throws -> AlarmActionResult {
        let client = client(home, renewal)
        return try await executeAlarmAction(entityID: "alarm_control_panel.home", action: "armHome", isCurrent: { true },
            read: { HaStateReading(entityID: "alarm_control_panel.home", json: try await client.stateJson("alarm_control_panel.home"), checkedAt: tap) },
            send: { command in try await widgetSendClassifying({ try await send(client, command.domain, command.service, command.entityID) },
                                                              unknown: { Issue.record("its delivery is known") }) },
            wait: {})
    }

    @Test("Arm answered 401: one read decides, and it is sent once")
    func armReadsOnce() async throws {
        let home = Home("disarmed")
        await #expect(throws: WidgetNotSent.self) { _ = try await Self.arm(home) }
        #expect(await home.commands == ["alarm_arm_home"])
        #expect(try await Self.arm(Home("disarmed", then: ["armed_home"])) == .confirmed)
        #expect(try await Self.arm(Home("disarmed", then: ["arming", "arming", "armed_home"])) == .confirmed)
        // It started and never got there: unconfirmed, so Safety alerts' own Arm retry and alert follow, as today.
        #expect(try await Self.arm(Home("disarmed", then: ["arming", "disarmed"])) == .unconfirmed)
        #expect(alarmSafetyRetryApplies(.unconfirmed, action: "armHome", sendUncertain: false, enabled: true))
        await #expect(throws: HaError.self) { _ = try await Self.arm(Home("disarmed"), .refused) }
    }
}
