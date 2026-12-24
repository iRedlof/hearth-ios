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
        private(set) var commands: [String] = []
        /// Reads after a command that still answer; nil: all.
        private var answers: Int?
        init(_ state: String, then: [String] = [], readFails: Bool = false, failsAfter: Int? = nil) {
            self.state = state; self.then = then; answers = readFails ? 0 : failsAfter
        }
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
            if after != nil, let left = answers {
                guard left > 0 else { throw URLError(.timedOut) }
                answers = left - 1
            }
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
                             "alarm_control_panel.home": reading("alarm_control_panel.home", "disarmed", #"{"supported_features":11}"#),
                             "cover.garage": reading("cover.garage", "open", #"{"device_class":"garage","supported_features":11}"#)],
                            expectedScope: "scope")
        return store
    }

    @Test("Lock with alerts on, answered 401: its approved retry runs and the alert comes", arguments: Renewal.allCases)
    func lockKeepsItsRetryAndAlert(_ renewal: Renewal) async throws {
        let home = Home("unlocked")
        let client = Self.client(home, renewal)
        guard case .held(let outcome, _, false) = try await Self.lock(client) else { Issue.record("not held"); return }
        #expect(outcome == .refusedNotSent)
        #expect(await home.commands == ["lock"], "the step itself sends once")

        let store = try Self.store()
        let context = try store.snapshot()
        let operation = try #require(try store.beginAlarmOperation(expectedScope: "scope", expectedRevision: context.alarmRevision,
            entityID: "lock.front", action: "lock", now: Self.tap)?.alarmOperation)
        _ = try store.finishLockStep(expectedScope: "scope", operationID: operation.id, outcome: outcome, heldSince: nil, now: Self.tap + 1)
        #expect(try store.snapshot().alarmOperation?.error == "Lock wasn't sent · Check again")
        #expect(try store.beginLockSafetyRetry(expectedScope: "scope", operationID: operation.id, now: Self.tap + 1))

        let alerts = Count()
        let ran = await lockSafetyRetry(action: "lock", outcome: outcome, enabled: true,
            execute: {
                guard try store.claimLockSafetyRetrySend(expectedScope: "scope", operationID: operation.id, now: Self.tap + 1) else { return }
                // Killed from here on, the card must not say it wasn't sent.
                let left = try store.snapshot().alarmOperation
                #expect(left?.error == "Didn't lock · Try again" && left?.outcome == .refused)
                try await Self.send(client, "lock", "lock", "lock.front")
            },
            verify: { alarmObservation(HaStateReading(entityID: "lock.front", json: try await client.stateJson("lock.front"), checkedAt: Self.tap),
                                       entityID: "lock.front")?.state == "locked" },
            sleep: { _ in }, onFinalFailure: { _ = await alerts.next() })
        #expect(ran)
        #expect(await alerts.value == 1)
        #expect(await home.commands == ["lock", "lock", "lock"], "the approved retry, up to twice")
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
        #expect(result == .noAnswer)
        #expect(await home.commands == ["close_cover"])
        #expect(!garageCloseCancelsUnconfirmed(result))
        #expect(garageCloseCancelsUnconfirmed(.notSent) && garageCloseCancelsUnconfirmed(.confirmed))

        let store = try Self.store()
        let context = try store.snapshot()
        let operation = try #require(try store.beginDoorOperation(expectedScope: "scope", expectedRevision: context.doorActionRevision,
            entityID: "cover.garage", action: "close", now: Self.tap)?.doorOperation)
        _ = try store.finishGarageStep(expectedScope: "scope", operationID: operation.id, outcome: .refusedNotSent, heldSince: nil, now: Self.tap + 1)   // one an earlier version kept
        #expect(try store.snapshot().doorOperation?.error == "Close wasn't sent · Check again")
        #expect(try store.takeGarageCloseAlert(expectedScope: "scope") == operation.id)
        #expect(try store.takeGarageCloseAlert(expectedScope: "scope") == nil)
    }

    @Test("Open and Unlock answered 401: sent once, no alert")
    func openAndUnlock() async throws {
        let garage = Home("closed"), front = Home("locked")
        #expect(try await Self.garage(Self.client(garage, .works), "open") == .noAnswer)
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
        // "closing" and then "open": the garage may only have said so. The readings after the window tell.
        #expect(try await Self.garage(Self.client(Home("open", then: ["closing", "open"]), .works), "close") == .noAnswer)
    }

    @Test("It started, then nothing could be read: can't confirm, never \"Didn't lock\"; Lock still owes its retry and alert")
    func startedThenSilent() async throws {
        for (action, start, moving) in [("lock", "unlocked", "locking"), ("unlock", "locked", "unlocking")] {
            let end = try await Self.lock(Self.client(Home(start, then: [moving], failsAfter: 1), .works), action)
            #expect(end == .held(.refusedUnconfirmed, baseline: nil, uncertain: false))
        }
    }

    @Test("The read is cancelled: can't confirm, and still a refusal for safety")
    func readCancelled() async throws {
        let clock = Clock(), sent = Count()
        @Sendable func read(_ id: String, _ state: String) async throws -> HaStateReading {
            if await sent.value > 0 { throw CancellationError() }
            return HaStateReading(entityID: id, json: #"{"entity_id":"\#(id)","state":"\#(state)","attributes":{"device_class":"garage","supported_features":11}}"#, checkedAt: clock.now)
        }
        @Sendable func refuse() async throws { _ = await sent.next(); throw HaError(HaClientText.notSent, code: 401) }
        #expect(try await runLockStep(entityID: "lock.front", action: "lock", startedAt: Self.tap, isCurrent: { true },
            read: { try await read("lock.front", "unlocked") }, send: { _ in try await refuse() },
            sleep: { clock.advance($0) }, now: { clock.now }) == .held(.refusedUnconfirmed, baseline: nil, uncertain: false))
        #expect(lockSafetyRetryApplies(action: "lock", outcome: .refusedUnconfirmed, enabled: true))
    }

    /// One command answered 401 with the sign-in good, and what the reads after it show.
    struct Case: CustomTestStringConvertible, Sendable {
        let action: String, start: String, then: [String]?   // nil: the read fails
        let words: String?
        var alert = Alert.none
        var testDescription: String { "\(action): \(then?.joined(separator: ", ") ?? "read fails")" }
    }
    /// What Safety alerts still owes. Only Lock's comes with a retry that sends.
    enum Alert: Sendable { case none, lockRetryThenWontLock, didntClose, cantConfirmClosed }

    static let cases: [Case] = [
        Case(action: "lock", start: "unlocked", then: ["locked"], words: nil),
        Case(action: "lock", start: "unlocked", then: ["locking", "unlocked"], words: "Didn't lock · Try again", alert: .lockRetryThenWontLock),
        Case(action: "lock", start: "unlocked", then: ["locking"], words: "No answer from the lock · Check again", alert: .lockRetryThenWontLock),
        Case(action: "lock", start: "unlocked", then: ["unlocked"], words: "Lock wasn't sent · Check again", alert: .lockRetryThenWontLock),
        Case(action: "lock", start: "unlocked", then: ["unavailable"], words: "No answer from the lock · Check again", alert: .lockRetryThenWontLock),
        Case(action: "lock", start: "unlocked", then: ["jammed"], words: "Lock jammed · Try again", alert: .lockRetryThenWontLock),
        Case(action: "lock", start: "unlocked", then: nil, words: "No answer from the lock · Check again", alert: .lockRetryThenWontLock),
        Case(action: "unlock", start: "locked", then: ["unlocked"], words: nil),
        Case(action: "unlock", start: "locked", then: ["unlocking", "locked"], words: "Didn't unlock · Try again"),
        Case(action: "unlock", start: "locked", then: ["unlocking"], words: "No answer from the lock · Check again"),
        Case(action: "unlock", start: "locked", then: ["locked"], words: "Unlock wasn't sent · Check again"),
        Case(action: "unlock", start: "locked", then: ["unavailable"], words: "No answer from the lock · Check again"),
        Case(action: "unlock", start: "locked", then: ["jammed"], words: "Lock jammed · Try again"),
        Case(action: "unlock", start: "locked", then: nil, words: "No answer from the lock · Check again"),
        Case(action: "open", start: "closed", then: ["open"], words: nil),
        Case(action: "open", start: "closed", then: ["opening", "closed"], words: "No answer from the garage · Check again"),
        Case(action: "open", start: "closed", then: ["closed"], words: "No answer from the garage · Check again"),
        Case(action: "open", start: "closed", then: ["unavailable"], words: "No answer from the garage · Check again"),
        Case(action: "open", start: "closed", then: nil, words: "No answer from the garage · Check again"),
        Case(action: "close", start: "open", then: ["closed"], words: nil),
        Case(action: "close", start: "open", then: ["closing", "open"], words: "No answer from the garage · Check again", alert: .cantConfirmClosed),
        Case(action: "close", start: "open", then: ["closing"], words: "No answer from the garage · Check again", alert: .cantConfirmClosed),
        Case(action: "close", start: "open", then: ["open"], words: "No answer from the garage · Check again", alert: .cantConfirmClosed),
        Case(action: "close", start: "open", then: ["unavailable"], words: "No answer from the garage · Check again", alert: .cantConfirmClosed),
        Case(action: "close", start: "open", then: nil, words: "No answer from the garage · Check again", alert: .cantConfirmClosed),
        Case(action: "stop", start: "closing", then: ["open"], words: nil),
        Case(action: "stop", start: "closing", then: ["closing"], words: "Couldn't confirm · Refresh to check"),
        Case(action: "stop", start: "closing", then: ["opening"], words: "Couldn't confirm · Refresh to check"),
        Case(action: "stop", start: "closing", then: ["unavailable"], words: "Couldn't confirm · Refresh to check"),
        Case(action: "stop", start: "closing", then: nil, words: "Couldn't confirm · Refresh to check"),
        Case(action: "armHome", start: "disarmed", then: ["armed_home"], words: nil),
        Case(action: "armHome", start: "disarmed", then: ["arming", "disarmed"], words: "No answer from the alarm"),
        Case(action: "armHome", start: "disarmed", then: ["disarmed"], words: "No answer from the alarm"),
        Case(action: "armHome", start: "disarmed", then: ["unavailable"], words: "No answer from the alarm"),
        Case(action: "armHome", start: "disarmed", then: nil, words: "No answer from the alarm"),
        Case(action: "disarm", start: "armed_home", then: ["disarmed"], words: nil),
        Case(action: "disarm", start: "armed_home", then: ["disarming", "armed_home"], words: "No answer from the alarm"),
        Case(action: "disarm", start: "armed_home", then: ["armed_home"], words: "Didn't disarm"),
        Case(action: "disarm", start: "armed_home", then: ["unavailable"], words: "No answer from the alarm"),
        Case(action: "disarm", start: "armed_home", then: nil, words: "No answer from the alarm"),
    ]

    @Test("Every command and every first read after a 401: sent once, the words, and what Safety alerts owes, whether or not the sign-in could be renewed (QA-292)", arguments: cases, Renewal.allCases)
    func everyCase(_ row: Case, _ renewal: Renewal) async throws {
        let home = Home(row.start, then: row.then ?? [], readFails: row.then == nil)
        let client = Self.client(home, renewal), store = try Self.store(), end = Self.tap + 60
        let shown: (words: String?, alert: Alert)
        switch row.action {
        case "lock", "unlock": shown = try await Self.lockEnding(row.action, client, store, end)
        case "open", "close", "stop": shown = try await Self.garageEnding(row.action, client, store, end)
        default: shown = try await Self.alarmEnding(row.action, home, store, renewal)
        }
        #expect(shown.words == row.words)
        #expect(shown.alert == row.alert)
        #expect(await home.commands.count == 1, "never sent again by the step")
    }

    /// A Close answered 401. `reads`: what the door shows at a time after the tap; nil: no answer.
    static func close(_ reads: @escaping @Sendable (TimeInterval) -> String?) async throws -> (result: GarageStepResult, ended: Date) {
        let clock = Clock(), sent = Count(), unknown = Count()
        let result = try await runGarageStep(entityID: "cover.garage", action: "close", startedAt: tap, isCurrent: { true }, claimDispatch: { _ in .claimed },
            read: {
                guard let state = await sent.value == 0 ? "open" : reads(clock.now.timeIntervalSince(tap)) else { throw URLError(.timedOut) }
                return reading(state, at: clock.now)
            },
            send: { _ in _ = await sent.next(); throw HaError(HaClientText.notSent, code: 401) },
            deliveryUnknown: { _ = await unknown.next() }, sleep: { clock.advance($0) }, now: { clock.now })
        let counts = (await sent.value, await unknown.value)
        #expect(counts == (1, 1))
        return (result, clock.now)
    }
    static func reading(_ state: String, at: Date) -> HaStateReading {
        HaStateReading(entityID: "cover.garage", json: #"{"entity_id":"cover.garage","state":"\#(state)","attributes":{"device_class":"garage","supported_features":11}}"#,
                       checkedAt: at)
    }

    /// Some garages say "closing" for 25 s after a Close without looking at the door, so neither that nor an early
    /// "open" says how it went.
    @Test("A Close answered 401 is read on to the window's end, and only then said to have failed (QA-292)")
    func aRefusedCloseIsReadOn() async throws {
        let thatClose: [@Sendable (TimeInterval) -> String?] = [{ $0 < 20 ? "open" : "closed" }, { $0 < 25 ? "closing" : "closed" },
                                                                { $0 == 0 ? nil : $0 < 20 ? "open" : "closed" }]
        for reads in thatClose {
            let ended = try await Self.close(reads)
            #expect(ended.result == GarageStepResult.confirmed)
            #expect(ended.ended >= Self.tap + 20)
        }
        #expect(try await Self.close({ _ in "closed" }).ended == Self.tap, "read at once")
        let thatDont: [@Sendable (TimeInterval) -> String?] = [{ _ in "open" }, { $0 < 25 ? "closing" : "open" }, { $0 == 0 ? nil : "open" }, { _ in nil }]
        for reads in thatDont {
            let ended = try await Self.close(reads)
            #expect(ended.result == GarageStepResult.noAnswer)
            #expect(ended.ended >= Self.tap + 59)
            let store = try Self.store()
            let id = try #require(try store.beginDoorOperation(expectedScope: "scope", expectedRevision: store.snapshot().doorActionRevision,
                entityID: "cover.garage", action: "close", now: Self.tap)?.doorOperation).id
            _ = try store.finishGarageStep(expectedScope: "scope", operationID: id, outcome: .noAnswer, heldSince: nil, now: ended.ended)
            let operation = try #require(try store.snapshot().doorOperation), alertAt = try #require(garageCloseUnconfirmedAt(operation))
            // Until the scheduled alert comes, a later reading still decides: closed takes it away, open is told.
            #expect(garageCloseFollowUp(operation, reading: Self.reading("closed", at: alertAt - 2), now: alertAt - 2) == .closed)
            #expect(garageCloseFollowUp(operation, reading: Self.reading("open", at: Self.tap + 62), now: Self.tap + 62) == .didntClose)
            #expect(garageCloseFollowUp(operation, reading: Self.reading("closing", at: alertAt - 2), now: alertAt - 2) == .waiting)
        }
    }

    static func lockEnding(_ action: String, _ client: HaClient, _ store: HaStateStore, _ end: Date) async throws -> (String?, Alert) {
        let context = try store.snapshot()
        let id = try #require(try store.beginAlarmOperation(expectedScope: "scope", expectedRevision: context.alarmRevision,
            entityID: "lock.front", action: action, now: tap)?.alarmOperation).id
        guard case .held(let outcome, _, let uncertain) = try await lock(client, action) else { return (nil, .none) }
        #expect(!uncertain)
        _ = try store.finishLockStep(expectedScope: "scope", operationID: id, outcome: outcome, heldSince: nil, now: end)
        let words = try store.snapshot().alarmOperation?.error
        let retries = lockSafetyRetryApplies(action: action, outcome: outcome, enabled: true)
        #expect(try store.beginLockSafetyRetry(expectedScope: "scope", operationID: id, now: end) == retries)
        return (words, retries ? .lockRetryThenWontLock : .none)
    }

    static func garageEnding(_ action: String, _ client: HaClient, _ store: HaStateStore, _ end: Date) async throws -> (String?, Alert) {
        let result = try await garage(client, action)
        guard result != .confirmed else { return (nil, .none) }
        guard WidgetProgressAction(garage: action) != nil else {
            // Stop has no step: its words are the runtime's (`GarageStepRuntime`).
            switch result {
            case .noAnswer: return ("Couldn't confirm · Refresh to check", .none)
            default: Issue.record("\(result)"); return (nil, .none)
            }
        }
        let outcome: WidgetHeldOutcome
        switch result {
        case .noAnswer: outcome = .noAnswer
        case .didntClose: outcome = .wrongEnd
        default: Issue.record("\(result)"); return (nil, .none)
        }
        let id = try #require(try store.beginDoorOperation(expectedScope: "scope", expectedRevision: store.snapshot().doorActionRevision,
            entityID: "cover.garage", action: action, now: tap)?.doorOperation).id
        _ = try store.finishGarageStep(expectedScope: "scope", operationID: id, outcome: outcome, heldSince: nil, now: end)
        let operation = try #require(try store.snapshot().doorOperation)
        let owed = try store.takeGarageCloseAlert(expectedScope: "scope") == id
        #expect(action != "close" || !garageCloseCancelsUnconfirmed(result))
        return (operation.error, owed ? .didntClose : operation.followUpUntil != nil ? .cantConfirmClosed : .none)
    }

    /// The store calls are `AlarmActionRuntime`'s for each ending.
    static func alarmEnding(_ action: String, _ home: Home, _ store: HaStateStore, _ renewal: Renewal) async throws -> (String?, Alert) {
        let id = try #require(try store.beginAlarmOperation(expectedScope: "scope", expectedRevision: store.snapshot().alarmRevision,
            entityID: "alarm_control_panel.home", action: action, now: tap)?.alarmOperation).id
        do {
            let result = try await arm(home, renewal, action: action)
            #expect(!alarmSafetyRetryApplies(result, action: action, sendUncertain: false, enabled: true))
            if result == .confirmed { return (nil, .none) }
            #expect(result == .refusedUnconfirmed)
            try store.markLockSendUncertain(expectedScope: "scope", operationID: id)
            _ = try store.finishAlarmOperation(expectedScope: "scope", operationID: id, error: "Couldn't confirm · Refresh to check")
        } catch let error as HaError {      // the runtime's last branch
            _ = try store.finishAlarmOperation(expectedScope: "scope", operationID: id, error: error.message)
        }
        var card = AlarmSnapshot.sample
        card.entityID = "alarm_control_panel.home"
        card = alarmApplyingOperation(card, try store.snapshot().alarmOperation)
        // An Arm is never offered again. A Disarm read as still on is, and tapping it twice does no harm.
        #expect(card.alarmKeyTitle(for: action) == (card.commandFeedback == "Didn't disarm" ? "Try again" : "Check again"))
        return (card.commandFeedback, .none)
    }

    @Test("The retry never got to send: the card still says it wasn't sent")
    func retryThatNeverSent() throws {
        let store = try Self.store()
        let id = try #require(try store.beginAlarmOperation(expectedScope: "scope", expectedRevision: store.snapshot().alarmRevision,
            entityID: "lock.front", action: "lock", now: Self.tap)?.alarmOperation).id
        _ = try store.finishLockStep(expectedScope: "scope", operationID: id, outcome: .refusedNotSent, heldSince: nil, now: Self.tap + 1)
        #expect(try store.beginLockSafetyRetry(expectedScope: "scope", operationID: id, now: Self.tap + 1))
        try store.endLockSafetyRetry(expectedScope: "scope", operationID: id, locked: false)
        #expect(try store.snapshot().alarmOperation?.error == "Lock wasn't sent · Check again")
    }

    /// The runtime is compiled only with the app, so its Arm branch is checked in the source.
    @Test("The app's Arm: a 401 it can't confirm never reaches the retry")
    func armRuntime() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Shared/AlarmActionRuntime.swift"), encoding: .utf8)
        let branch = try #require(source.components(separatedBy: "case .refusedUnconfirmed:").dropFirst().first?
            .components(separatedBy: "case .rejected, .unconfirmed:").first)
        #expect(branch.contains("markLockSendUncertain") && branch.contains("throw HaError(") && !branch.contains("safetyRetry("))
    }

    static func arm(_ home: Home, _ renewal: Renewal = .works, action: String = "armHome") async throws -> AlarmActionResult {
        let client = client(home, renewal)
        return try await executeAlarmAction(entityID: "alarm_control_panel.home", action: action, isCurrent: { true },
            read: { HaStateReading(entityID: "alarm_control_panel.home", json: try await client.stateJson("alarm_control_panel.home"), checkedAt: tap) },
            send: { command in try await widgetSendClassifying({ try await send(client, command.domain, command.service, command.entityID) },
                                                              unknown: { Issue.record("its delivery is known") }) },
            wait: {})
    }

    @Test("Arm answered 401: the readings after it decide, and it is sent once")
    func arm401() async throws {
        let home = Home("disarmed")
        #expect(try await Self.arm(home) == .refusedUnconfirmed)
        #expect(await home.commands == ["alarm_arm_home"])
        #expect(try await Self.arm(Home("disarmed", then: ["armed_home"])) == .confirmed)
        #expect(try await Self.arm(Home("disarmed", then: ["arming", "arming", "armed_home"])) == .confirmed)
        // It started and never got there, or nothing could be read: unconfirmed, and never sent again.
        for home in [Home("disarmed", then: ["arming", "disarmed"]), Home("disarmed", readFails: true), Home("disarmed", then: ["arming"], failsAfter: 1)] {
            #expect(try await Self.arm(home) == .refusedUnconfirmed)
            #expect(await home.commands == ["alarm_arm_home"])
        }
        #expect(!alarmSafetyRetryApplies(.refusedUnconfirmed, action: "armHome", sendUncertain: false, enabled: true))
        #expect(try await Self.arm(Home("disarmed"), .refused) == .refusedUnconfirmed)
    }
}
