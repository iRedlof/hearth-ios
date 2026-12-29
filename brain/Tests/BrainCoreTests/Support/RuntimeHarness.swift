import Foundation
import HearthCore
import Testing
@testable import BrainCore

// The runtime under test, wired to the stub ChargePoint, a manual clock and temp files.

/// A clock that moves only when the test moves it. `sleep(until:)` waits for that (or for
/// cancellation), so a test can drive `run()` without real sleeping.
final class ManualClock: BrainClock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    private var sleepers: [UUID: (deadline: Date, wake: CheckedContinuation<Void, Error>)] = [:]

    init(_ start: Date) { current = start }

    func now() -> Date { lock.withLock { current } }

    var sleeperCount: Int { lock.withLock { sleepers.count } }

    func set(_ date: Date) {
        let due = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
            current = date
            let ready = sleepers.filter { $0.value.deadline <= date }
            ready.keys.forEach { sleepers[$0] = nil }
            return ready.map(\.value.wake)
        }
        due.forEach { $0.resume() }
    }

    func advance(_ seconds: TimeInterval) { set(now() + seconds) }

    func sleep(until deadline: Date) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, Error>) in
                let ready = lock.withLock { () -> Bool in
                    if Task.isCancelled || current >= deadline { return true }
                    sleepers[id] = (deadline, wake)
                    return false
                }
                if ready { wake.resume() }
            }
        } onCancel: {
            let wake = lock.withLock { sleepers.removeValue(forKey: id)?.wake }
            wake?.resume(throwing: CancellationError())
        }
        try Task.checkCancellation()
    }
}

/// The system's uptime under the test's control: `runFor` moves it with the clock (time passing);
/// setting the clock alone is a wall-clock step.
final class ManualUptime: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval = 1000
    func now() -> TimeInterval { lock.withLock { seconds } }
    func advance(_ by: TimeInterval) { lock.withLock { seconds += max(0, by) } }
}

/// The NTP gate under the test's control.
final class ManualClockSync: BrainClockSync, @unchecked Sendable {
    private let lock = NSLock()
    private var synced: Bool
    init(_ synced: Bool) { self.synced = synced }
    var isSynced: Bool { get { lock.withLock { synced } } set { lock.withLock { synced = newValue } } }
    func synchronizedBy() async -> ClockSyncRule? { isSynced ? .kernel : nil }
}

/// Every line the runtime logs.
final class LogCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [String] = []
    var lines: [String] { lock.withLock { kept } }
    var sink: BrainLog.Sink { { [self] line in lock.withLock { kept.append(line) } } }
}

/// Each change of the published Auto owner announced (F-90), in order: the owner it announced.
final class LeaseEventRecorder: AutoLeaseEvents, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [(AccountId, Bool)] = []
    var owners: [Bool] { lock.withLock { kept.map(\.1) } }
    var accounts: [AccountId] { lock.withLock { kept.map(\.0) } }
    func leaseChanged(account: AccountId, owner: Bool) { lock.withLock { kept.append((account, owner)) } }
}

/// The account every single-account harness is.
let harnessAccount = AccountId(rawValue: "acc_TEST0001")!

struct RuntimeHarness {
    let dir: URL
    let stub: StubChargePoint
    let clock: ManualClock
    let sync: ManualClockSync
    let secrets: SecretRegistry
    let store: EventStore
    let credentials: CredentialStore
    let runtime: AccountRuntime
    let logs: LogCapture
    /// The stubbed APNs: every push the runtime sends lands here, never at Apple.
    let apns: StubAPNs
    /// The account's pause, shared with its runtime (`AccountHost` flips it).
    let pause: PauseSwitch
    let role: BrainRole
    let admission: any SignInAdmission
    /// The run's cadence (`engineTests` unless a test pins production's).
    let runCadence: RunCadence
    /// The system's uptime the runtime sees (shared by a restart: the same boot).
    let uptime: ManualUptime
    /// Every change of the published Auto owner the runtime announced (F-90), this process only.
    let leaseEvents: LeaseEventRecorder

    var dbPath: String { dir.appendingPathComponent("brain.sqlite").path }
    func file(_ name: String) -> URL { dir.appendingPathComponent(name) }

    static func make(
        start: Date = t0, saved: CpCredentials? = StubAccount.credentials, synced: Bool = true,
        stub: StubChargePoint = StubChargePoint(), directorySync: OwnerOnlyFile.DirectorySync? = nil,
        keptFiles: KeptFileOps? = nil, role: BrainRole = .production, id: AccountId = harnessAccount,
        admission: any SignInAdmission = OpenAdmission(), transport: CpClient.Transport? = nil,
        clock: ManualClock? = nil, phoneSeenAt: Date? = nil, stationInfo: StationInfoBook? = nil,
        runCadence: RunCadence = .engineTests
    ) async throws -> RuntimeHarness {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brain-runtime-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let secrets = SecretRegistry()
        let credentials = CredentialStore(path: dir.appendingPathComponent("credentials.json"), secrets: secrets)
        if let saved { _ = try await credentials.save(saved) }
        return try await open(dir: dir, stub: stub, clock: clock ?? ManualClock(start), sync: ManualClockSync(synced),
                              secrets: secrets, credentials: credentials, directorySync: directorySync,
                              keptFiles: keptFiles, role: role, id: id, admission: admission, transport: transport,
                              phoneSeenAt: phoneSeenAt, stationInfo: stationInfo, runCadence: runCadence)
    }

    /// One account of a `HostHarness`: in `dir`, on the host's shared registry and clock.
    static func forHost(dir: URL, secrets: SecretRegistry, clock: ManualClock, saved: CpCredentials?,
                        stub: StubChargePoint, role: BrainRole, id: AccountId, admission: any SignInAdmission,
                        transport: @escaping CpClient.Transport, pause: PauseSwitch,
                        phoneSeenAt: Date? = nil, runs: ActiveRuns = ActiveRuns()) async throws -> RuntimeHarness {
        let credentials = CredentialStore(path: dir.appendingPathComponent("credentials.json"), secrets: secrets)
        if let saved { _ = try await credentials.save(saved) }
        return try await open(dir: dir, stub: stub, clock: clock, sync: ManualClockSync(true), secrets: secrets,
                              credentials: credentials, role: role, id: id, admission: admission,
                              transport: transport, pause: pause, phoneSeenAt: phoneSeenAt, runs: runs)
    }

    private static func open(
        dir: URL, stub: StubChargePoint, clock: ManualClock, sync: ManualClockSync,
        secrets: SecretRegistry, credentials: CredentialStore, directorySync: OwnerOnlyFile.DirectorySync? = nil,
        keptFiles: KeptFileOps? = nil, role: BrainRole = .production, id: AccountId = harnessAccount,
        admission: any SignInAdmission = OpenAdmission(), transport: CpClient.Transport? = nil,
        pause: PauseSwitch = PauseSwitch(), phoneSeenAt: Date? = nil, stationInfo: StationInfoBook? = nil,
        runCadence: RunCadence = .engineTests, uptime: ManualUptime = ManualUptime(),
        runs: ActiveRuns = ActiveRuns()
    ) async throws -> RuntimeHarness {
        let store = try await EventStore(path: dir.appendingPathComponent("brain.sqlite").path,
                                         timeZone: losAngeles, secrets: { await secrets.all() }, now: clock.now())
        let logs = LogCapture()
        var config = BrainRuntimeConfig(timeZone: losAngeles, retentionDays: 90, clockSync: sync, logSink: logs.sink,
                                        runCadence: runCadence)
        if let directorySync { config.directorySync = directorySync }
        config.uptime = { uptime.now() }
        if let keptFiles { config.keptFiles = keptFiles }
        let apns = StubAPNs()
        config.apnsClients = apns.factory
        config.pushPause = { _ in }
        let leaseEvents = LeaseEventRecorder()
        config.leaseEvents = leaseEvents
        let context = AccountContext(id: id, role: role, directory: dir, store: store, credentials: credentials,
                                     transport: pause.guarding(transport ?? stub.transport), clock: clock,
                                     udid: StubAccount.udid, secrets: secrets, admission: admission, pause: pause,
                                     phoneSeenAt: phoneSeenAt,
                                     // The brain-wide cache on disk, as production keeps it (a restart reads it).
                                     stationInfo: stationInfo
                                         ?? StationInfoBook(url: dir.appendingPathComponent("station-info.json")),
                                     runs: runs)
        let runtime = AccountRuntime(context: context, config: config)
        return RuntimeHarness(dir: dir, stub: stub, clock: clock, sync: sync, secrets: secrets, store: store,
                              credentials: credentials, runtime: runtime, logs: logs, apns: apns, pause: pause,
                              role: role, admission: admission, runCadence: runCadence, uptime: uptime,
                              leaseEvents: leaseEvents)
    }

    /// The brain restarted: a new process (fresh registry, store, credential store and runtime)
    /// on the same files, the same stub and the same clock. The old one's journal lines are written
    /// first: two brains never write one journal, and a late line would land after the new one's.
    func restarted(directorySync: OwnerOnlyFile.DirectorySync? = nil) async throws -> RuntimeHarness {
        await runtime.journal.flush()
        let secrets = SecretRegistry()
        let credentials = CredentialStore(path: file("credentials.json"), secrets: secrets)
        return try await Self.open(dir: dir, stub: stub, clock: clock, sync: sync, secrets: secrets,
                                   credentials: credentials, directorySync: directorySync, role: role,
                                   id: runtime.id, admission: admission, pause: pause, runCadence: runCadence,
                                   uptime: uptime)
    }

    /// Drives the runtime the way `run()` does, from now until `seconds` later (exclusive):
    /// tick, then jump the clock to the wake time it returned.
    func runFor(_ seconds: TimeInterval, sourceLocation: SourceLocation = #_sourceLocation) async {
        let end = clock.now() + seconds
        for _ in 0..<100_000 {
            let wake = await runtime.tick()
            if wake <= clock.now() {
                Issue.record("tick returned a wake time that is not in the future", sourceLocation: sourceLocation)
                return
            }
            guard wake < end else {
                uptime.advance(end.timeIntervalSince(clock.now()))
                clock.set(end)
                return
            }
            uptime.advance(wake.timeIntervalSince(clock.now()))
            clock.set(wake)
        }
        Issue.record("runFor did not reach its end", sourceLocation: sourceLocation)
    }

    func count(_ sql: String) throws -> Int64 { try scalar(sql, path: dbPath) }

    func events(kind: String) throws -> [String] {
        try scalarStrings("SELECT payload FROM events WHERE kind = '\(kind)' ORDER BY id", path: dbPath)
    }

    func cleanup() { try? FileManager.default.removeItem(at: dir) }
}

extension RunCadence {
    /// The engine's tests: the add-on defaults (30 s, 5 s) without the production floors, so Auto,
    /// the run and the pushes are driven reading by reading. The cadence pins use `production`.
    static let engineTests = RunCadence(floored: false)
    /// Production's cadence from its shipped options (`active_read_seconds: 30`,
    /// `deadline_read_seconds: 5`), floored as it runs.
    static let production = RunCadence()
}
