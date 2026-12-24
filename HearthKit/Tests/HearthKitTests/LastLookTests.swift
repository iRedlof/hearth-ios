import Foundation
import Testing
@testable import HearthKit

/// What each command asks right before it is sent, each check on its own: with one gone, a test here fails. Where two
/// checks cover the same moment, the test fails when both go.
@Suite("Last looks before a command is sent")
struct LastLookTests {
    private static let tap = Date(timeIntervalSince1970: 1_793_400_000)
    private static let lock = "lock.test_front", garage = "cover.test_garage"

    private final class Step: @unchecked Sendable {
        private let mutex = NSLock()
        private var _current = true, _sends = 0, _kept = 0, _claims = 0
        var current: Bool { get { mutex.withLock { _current } } set { mutex.withLock { _current = newValue } } }
        var sends: Int { mutex.withLock { _sends } }
        var kept: Int { mutex.withLock { _kept } }
        func send() { mutex.withLock { _sends += 1 } }
        var claims: Int { mutex.withLock { _claims } }
        func claim() { mutex.withLock { _claims += 1 } }
        func keep() { mutex.withLock { _kept += 1 } }
    }

    enum Kind: CaseIterable { case alarm, lock, garage }
    enum Moment { case read, kept, claimed }
    private struct Stopped: Error {}

    /// Runs the real step against a device its command suits. `at` is called while the device is read, while that
    /// reading is kept, and while the store lets the step send. `done`: the device is already as asked. After a send the step is no longer current, so it ends.
    private static func run(_ kind: Kind, _ step: Step, claim: WidgetDispatchClaim = .claimed,
                            answers: String? = nil, done: Bool = false, at: @escaping @Sendable (Moment) -> Void = { _ in }) async throws -> String {
        let isCurrent: @Sendable () -> Bool = { step.current && step.sends == 0 }
        let id = switch kind { case .alarm: "alarm_control_panel.test"; case .lock: lock; case .garage: garage }
        let state = switch kind { case .alarm: done ? "disarmed" : "armed_away"; case .lock: done ? "locked" : "unlocked"; case .garage: done ? "closed" : "open" }
        let json = #"{"entity_id":"\#(answers ?? id)","state":"\#(state)","attributes":{"supported_features":3,"device_class":"garage"}}"#
        let read: @Sendable () async throws -> HaStateReading = {
            at(.read)
            return HaStateReading(entityID: id, json: json, checkedAt: tap)
        }
        let observe: @Sendable (HaStateReading) async throws -> Void = { _ in
            step.keep()
            at(.kept)
        }
        let claimDispatch: @Sendable (Date) throws -> WidgetDispatchClaim = { _ in
            step.claim()
            at(.claimed)
            return claim
        }
        switch kind {
        case .alarm:
            return String(describing: try await executeAlarmAction(entityID: id, action: "disarm", isCurrent: isCurrent, read: read,
                                                   send: { _ in step.send() }, observe: observe, wait: {}))
        case .lock:
            return String(describing: try await runLockStep(entityID: id, action: "lock", startedAt: tap, isCurrent: isCurrent, claimDispatch: claimDispatch, read: read,
                                            send: { _ in step.send() }, observe: observe, sleep: { _ in }, now: { tap }))
        case .garage:
            return String(describing: try await runGarageStep(entityID: id, action: "close", startedAt: tap, isCurrent: isCurrent, claimDispatch: claimDispatch, read: read,
                                              send: { _ in step.send() }, observe: observe, sleep: { _ in }, now: { tap }))
        }
    }

    /// Without this the tests below would pass for the wrong reason.
    @Test(arguments: Kind.allCases) func withNothingInTheWayItIsSentOnce(kind: Kind) async throws {
        let step = Step()
        _ = try await Self.run(kind, step)
        #expect(step.sends == 1 && step.kept == 1)
    }

    /// Another device or home chosen while the device is read: nothing of it is kept, and nothing sent.
    @Test(arguments: Kind.allCases) func chosenAnewDuringTheReading(kind: Kind) async throws {
        let step = Step()
        #expect(try await Self.run(kind, step) { if $0 == .read { step.current = false } } == "obsolete")
        #expect(step.sends == 0 && step.kept == 0)
    }

    /// The same while the reading is kept.
    @Test(arguments: Kind.allCases) func chosenAnewWhileItIsKept(kind: Kind) async throws {
        let step = Step()
        #expect(try await Self.run(kind, step) { if $0 == .kept { step.current = false } } == "obsolete")
        #expect(step.sends == 0 && step.kept == 1)
    }

    /// The same when the device is already as asked: another device's step never reads as done.
    @Test(arguments: Kind.allCases) func chosenAnewWhileAlreadyDone(kind: Kind) async throws {
        #expect(try await Self.run(kind, Step(), done: true) == "confirmed")
        let step = Step()
        #expect(try await Self.run(kind, step, done: true) { if $0 == .kept { step.current = false } } == "obsolete")
        #expect(step.sends == 0)
    }

    /// iOS takes the time back just before the send.
    @Test(arguments: Kind.allCases) func cancelledBeforeTheSend(kind: Kind) async {
        let step = Step()
        let task = Task { try await Self.run(kind, step) { if $0 == .kept { withUnsafeCurrentTask { $0?.cancel() } } } }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(step.sends == 0 && step.claims == 0)   // nor is a lock or garage step's one permission to send used up
    }

    /// iOS takes the time back while the store lets the garage step send.
    @Test func cancelledDuringTheClaim() async {
        let step = Step()
        let task = Task { try await Self.run(.garage, step) { if $0 == .claimed { withUnsafeCurrentTask { $0?.cancel() } } } }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(step.sends == 0 && step.claims == 1)
    }

    /// Open goes only to a closed garage and Close only to an open one, never to one that is moving.
    @Test(arguments: ["closed", "open", "opening", "closing"]) func aGarageIsSentOnlyWhatSuitsIt(state: String) {
        let json = #"{"entity_id":"\#(Self.garage)","state":"\#(state)","attributes":{"supported_features":3,"device_class":"garage"}}"#
        let reading = HaStateReading(entityID: Self.garage, json: json, checkedAt: Self.tap)
        #expect((doorCommand(reading, entityID: Self.garage, action: "open", now: Self.tap) != nil) == (state == "closed"))
        #expect((doorCommand(reading, entityID: Self.garage, action: "close", now: Self.tap) != nil) == (state == "open"))
    }

    /// The answer is about another device than the one asked for.
    @Test(arguments: Kind.allCases) func anotherDevicesAnswer(kind: Kind) async {
        let step = Step()
        let other = switch kind { case .alarm: "alarm_control_panel.other"; case .lock: "lock.other"; case .garage: "cover.other_garage" }
        await #expect(throws: (any Error).self) { try await Self.run(kind, step, answers: other) }
        #expect(step.sends == 0 && step.kept == 0)
    }

    @Test(arguments: [Kind.lock, .garage]) func theStoreRefusesTheClaim(kind: Kind) async throws {
        let step = Step()
        #expect(try await Self.run(kind, step, claim: .notCurrent) == "obsolete")
        #expect(step.sends == 0)
        _ = try await Self.run(kind, step, claim: .late(nil))
        #expect(step.sends == 0)
    }

    // MARK: - The store's claim

    /// One tap, one send: a second claim is refused, and so is one of a step that has ended.
    @Test(arguments: [false, true]) func aStepIsClaimedOnceAndOnlyWhileItIsGoing(ended: Bool) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lastlook-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let config = HaConfig(baseUrl: "https://home.invalid", token: "inert", entityId: "alarm_control_panel.test", lockId: Self.lock, garageId: Self.garage)
        let store = HaStateStore(directory: folder, initialConfig: config, initialScope: "scope"), soon = Self.tap.addingTimeInterval(1)
        let lock = try #require(try store.beginAlarmOperation(expectedScope: "scope", expectedRevision: store.snapshot().alarmRevision,
                                                              entityID: Self.lock, action: "lock", now: Self.tap)?.alarmOperation)
        if ended {
            _ = try store.finishLockStep(expectedScope: "scope", operationID: lock.id, outcome: .refused, heldSince: nil, now: soon)
        } else {
            #expect(try store.claimLockStepDispatch(expectedScope: "scope", operationID: lock.id, now: soon) == .claimed)
        }
        #expect(try store.claimLockStepDispatch(expectedScope: "scope", operationID: lock.id, now: soon) == .notCurrent)
        #expect(try store.claimLockStepDispatch(expectedScope: "scope", operationID: "another", now: soon) == .notCurrent)
    }

    // MARK: - The app's own files, which only build on a Mac: their text is read

    /// Without its comment lines, so a check that is commented out counts as gone.
    private static func source(_ name: String) throws -> String {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        return try String(contentsOf: root.appendingPathComponent("Shared/\(name).swift"), encoding: .utf8)
            .components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
    }

    /// Renewing the sign-in can take a while, so every send of the cards' alarm, lock and garage steps, and each of
    /// their retries, asks once more as its request leaves: still the chosen device, and still in time. Goodnight's own
    /// sends aren't among these.
    @Test(arguments: [("AlarmActionRuntime", ["isAuthorized: { guard isCurrent(), clock.inTime(id: operation.id) else { return false }", "isAuthorized: allowed)"]),
                      ("LockStepRuntime", ["isAuthorized: { isCurrent() && clock.inTime(id: ",
                                           "isAuthorized: { stillOurs() && HouseFeaturesStore.safetyEnabled && attempt.inTime(id: "]),
                      ("DoorActionIntent", ["isAuthorized: { isCurrent() && clock.inTime(id: "])])
    func everySendIsAskedAtTheRequest(file: String, checks: [String]) throws {
        let sends = Self.oneLine(try Self.source(file)).components(separatedBy: ".callService(").dropFirst()
        #expect(sends.count == checks.count)
        for (send, check) in zip(sends, checks) {
            #expect(send.prefix(400).contains(check))
        }
    }

    /// The Arm retry's `allowed` comes from `sendArmRetry`, which asks both of these (`ArmNewerCommandTests`).
    @Test func theArmRetryIsAskedWithItsOwnChecks() throws {
        let text = Self.oneLine(try Self.source("AlarmActionRuntime"))
        #expect(text.contains("let maySend: @Sendable () -> Bool = { armRetryMaySend(HaConfigStore.context(), "))
        #expect(text.contains("try await sendArmRetry(operation, target: command.target, store: store, maySend: maySend, inTime: { attempt.inTime(id: id) }, "))
        #expect(text.components(separatedBy: "{ allowed in").count == 2)
    }

    private static func oneLine(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    /// The lock screen's Goodnight runs only while it is on and within its hours.
    @Test(arguments: ["guard config.enabled else {", "guard goodnightActive(now: "])
    func goodnightsButtonChecksBeforeItRuns(check: String) throws {
        let text = try Self.source("RunGoodnightIntent")
        let checked = try #require(text.range(of: check)), acted = try #require(text.range(of: "GoodnightRuntime.run("))
        #expect(checked.upperBound < acted.lowerBound)
    }
}
