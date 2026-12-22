import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

// The multi-account host under test: an in-memory `accounts.json` (`StubRegistry`, Task 1's
// binding rules), a recording gate (`StubGate`, Task 2's surface), and one `RuntimeHarness` per
// account (its own temp directory, stub ChargePoint, store and credentials), all on one manual clock.

/// The phone ids every test host gives (a fixed fake key).
let testPhoneIds = PhoneIds(key: Data(repeating: 0x5a, count: 32))

/// The install a single-account API harness is bound to (never used as a command's deviceId).
let harnessInstall = UUID(uuidString: "0a0a0a0a-1111-4222-8333-444455556666")!

/// `AccountStore`'s rules, in memory.
actor StubRegistry: AccountRegistry {
    enum Refusal: Error, Equatable { case full, unknown, alreadyBound, installBound, badNickname }

    let role: BrainRole
    let root: URL
    let clock: any BrainClock
    private(set) var records: [AccountRecord] = []
    private(set) var touched: [AccountId: Date] = [:]
    /// Ids `create` hands out next (tests name their accounts); random once used up.
    private var nextIds: [AccountId]
    /// `accounts.json` cannot be written: an unlink fails.
    private(set) var unbindFails = false

    init(role: BrainRole, root: URL, clock: any BrainClock, ids: [AccountId] = []) {
        self.role = role
        self.root = root
        self.clock = clock
        nextIds = ids
    }

    func failUnbind(_ fails: Bool) { unbindFails = fails }

    func insert(_ record: AccountRecord) { records.append(record) }

    func load() throws -> [AccountRecord] { records }

    func create(nickname: String) throws -> AccountRecord {
        guard records.count < role.maxAccounts else { throw Refusal.full }
        let id = nextIds.isEmpty ? AccountId.random() : nextIds.removeFirst()
        let record = AccountRecord(id: id, nickname: nickname, test: role.forcesTest, state: .active, bindings: [],
                                   createdAt: clock.now() + TimeInterval(records.count), lastSeenAt: nil)
        records.append(record)
        return record
    }

    func account(forInstall install: UUID) -> AccountId? {
        records.first { $0.bindings.contains { $0.installId == install } }?.id
    }

    func bind(_ install: UUID, to account: AccountId, model: String?, appVersion: String?, haUserId: String?) throws {
        guard let index = records.firstIndex(where: { $0.id == account }) else { throw Refusal.unknown }
        guard self.account(forInstall: install) == nil else { throw Refusal.installBound }
        guard records[index].bindings.isEmpty else { throw Refusal.alreadyBound }
        records[index].bindings = [InstallBinding(installId: install, deviceModel: model, appVersion: appVersion,
                                                  haUserId: haUserId, boundAt: clock.now())]
    }

    func unbind(install: UUID) throws {
        if unbindFails { throw CocoaError(.fileWriteOutOfSpace) }
        records = records.map { record in
            var next = record
            next.bindings = record.bindings.filter { $0.installId != install }
            return next
        }
    }

    func update(_ id: AccountId, nickname: String?, state: AccountState?) throws {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw Refusal.unknown }
        if let nickname { records[index].nickname = nickname }
        if let state { records[index].state = state }
    }

    func touch(_ id: AccountId, at: Date) { touched[id] = at }
    private(set) var flushes = 0
    var touchWriteFailures = 0
    func failTouches(_ count: Int) { touchWriteFailures = count }
    func flush() throws { flushes += 1 }

    private var failRemove = false
    func failNextRemove() { failRemove = true }

    func remove(_ id: AccountId) throws {
        guard records.contains(where: { $0.id == id }) else { throw Refusal.unknown }
        if failRemove {
            failRemove = false
            throw CocoaError(.fileWriteUnknown)
        }
        let directory = directory(for: id)
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
        records.removeAll { $0.id == id }
    }

    nonisolated func directory(for id: AccountId) -> URL {
        root.appendingPathComponent("accounts", isDirectory: true).appendingPathComponent(id.rawValue, isDirectory: true)
    }

    nonisolated func refusal(_ error: any Error) -> AccountRefusal? {
        switch error as? Refusal {
        case .full?: .full
        case .unknown?: .unknown
        case .alreadyBound?: .alreadyBound
        case .installBound?: .installBound
        case .badNickname?: .badNickname
        case nil: nil
        }
    }
}

/// One call as the gate saw it.
struct GateSighting: Sendable, Equatable {
    let account: AccountId
    let path: String
    let lane: GateLane
    /// Whether the lane was set by `CpLane.sending` (not left at the task-local default).
    let explicit: Bool
}

/// `ChargePointGate`'s surface: it records every call it wraps, with its account and lane, and
/// admits sign-ins as the test says.
actor StubGate: CallGate {
    private let lock = NSLock()
    nonisolated(unsafe) private var seen: [GateSighting] = []
    private(set) var relayed: [IpHold] = []
    private(set) var signIns: [(AccountId, Date)] = []
    private(set) var admissions: [(AccountId, Bool)] = []
    /// The lane each sign-in was asked about on (`GateLane.current` at `admitSignIn`).
    private(set) var admissionLanes: [GateLane] = []
    var refuseSignInsUntil: Date?
    var stagger: TimeInterval = 0

    nonisolated var sightings: [GateSighting] { lock.withLock { seen } }

    nonisolated func transport(_ base: @escaping CpClient.Transport, account: AccountId) -> CpClient.Transport {
        { [self] request in
            let sighting = GateSighting(account: account, path: request.url?.path ?? "", lane: GateLane.current,
                                        explicit: CpLane.explicit)
            lock.withLock { seen.append(sighting) }
            return try await base(request)
        }
    }

    func admitSignIn(account: AccountId, background: Bool) -> Date? {
        admissions.append((account, background))
        admissionLanes.append(GateLane.current)
        return refuseSignInsUntil
    }

    func recordSignIn(account: AccountId, at: Date) { signIns.append((account, at)) }
    func peekSignIn(account: AccountId, background: Bool) -> Date? { refuseSignInsUntil }
    func applyRelayedHold(_ hold: IpHold) { relayed.append(hold) }
    private(set) var forgotten: [AccountId] = []
    func forget(account: AccountId) { forgotten.append(account) }
    var ipHold: IpHold? { relayed.last }
    var status: GateStatus { GateStatus(callsLastMinute: sightings.count, signInsThisHour: signIns.count, signInCap: 10) }
    func staggerOffset(account: AccountId, period: TimeInterval) -> TimeInterval { stagger }
    func setRefusal(_ until: Date?) { refuseSignInsUntil = until }
}

extension RuntimeHarness {
    /// A host holding this one runtime as its only account, bound to `harnessInstall`, so the
    /// legacy routes reach it (`APIHarness`, `BrainServer`).
    func singleHost(commands: CommandQueue = CommandQueue(), log: BrainLog? = nil) async throws -> AccountHost {
        let registry = StubRegistry(role: role, root: dir, clock: clock)
        await registry.insert(AccountRecord(
            id: runtime.id, nickname: "Main", test: role.forcesTest, state: pause.isOn ? .paused : .active,
            bindings: [InstallBinding(installId: harnessInstall, deviceModel: "iPhone17,1", appVersion: "1.4.0",
                                      haUserId: nil, boundAt: t0)],
            createdAt: t0, lastSeenAt: nil))
        let unit = AccountUnit(id: runtime.id, runtime: runtime, commands: commands, pause: pause)
        let host = AccountHost(role: role, registry: registry, gate: StubGate(), secrets: secrets,
                               log: log ?? BrainLog(secrets: secrets, clock: clock, sink: logs.sink), clock: clock,
                               keyDirectory: dir, phoneIds: testPhoneIds, factory: { _, _, _ in unit })
        try await host.start()
        return host
    }
}

/// Several accounts on one host: each its own `RuntimeHarness` (directory, stub, store), built by
/// the host's factory as the add-on builds them, sharing one secret registry, clock and gate.
struct HostHarness {
    let root: URL
    let clock: ManualClock
    let secrets: SecretRegistry
    let registry: StubRegistry
    let gate: StubGate
    let host: AccountHost
    let api: BrainAPI
    let logs: LogCapture
    let accounts: Accounts

    /// The runtimes the factory built, by account.
    final class Accounts: @unchecked Sendable {
        private let lock = NSLock()
        private var built: [AccountId: RuntimeHarness] = [:]
        private var queues: [AccountId: CommandQueue] = [:]
        func add(_ h: RuntimeHarness, _ queue: CommandQueue) {
            lock.withLock {
                built[h.runtime.id] = h
                queues[h.runtime.id] = queue
            }
        }
        subscript(_ id: AccountId) -> RuntimeHarness? { lock.withLock { built[id] } }
        func queue(_ id: AccountId) -> CommandQueue? { lock.withLock { queues[id] } }
        var all: [RuntimeHarness] { lock.withLock { Array(built.values) } }
    }

    /// `ids` are handed out by `create` in order; `saved` are each new account's credentials.
    /// `wrap`, when given, sits between the gate and each account's stub (a test's latch).
    static func make(role: BrainRole = .production, ids: [AccountId], saved: CpCredentials? = StubAccount.credentials,
                     stubs: [AccountId: StubChargePoint] = [:],
                     wrap: (@Sendable (AccountId, @escaping CpClient.Transport) -> CpClient.Transport)? = nil)
        async throws -> HostHarness {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("brain-host-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let clock = ManualClock(t0)
        let registry = StubRegistry(role: role, root: root, clock: clock, ids: ids)
        return try await open(role: role, root: root, clock: clock, registry: registry, saved: saved, stubs: stubs,
                              wrap: wrap)
    }

    /// The brain started again on the same files, accounts and clock: a new process.
    func restarted(stubs: [AccountId: StubChargePoint] = [:]) async throws -> HostHarness {
        try await Self.open(role: host.role, root: root, clock: clock, registry: registry, saved: nil, stubs: stubs)
    }

    private static func open(role: BrainRole, root: URL, clock: ManualClock, registry: StubRegistry,
                             saved: CpCredentials?, stubs: [AccountId: StubChargePoint],
                             wrap: (@Sendable (AccountId, @escaping CpClient.Transport) -> CpClient.Transport)? = nil)
        async throws -> HostHarness {
        let secrets = SecretRegistry()
        await secrets.add(credentials: [apiSecret])
        let gate = StubGate()
        let logs = LogCapture()
        let accounts = Accounts()
        let runs = ActiveRuns()
        let factory: AccountUnitFactory = { record, directory, pause in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let stub = stubs[record.id] ?? StubChargePoint()
            let h = try await RuntimeHarness.forHost(
                dir: directory, secrets: secrets, clock: clock, saved: saved, stub: stub, role: role, id: record.id,
                admission: gate, transport: gate.transport(wrap?(record.id, stub.transport) ?? stub.transport,
                                                           account: record.id), pause: pause,
                phoneSeenAt: record.lastSeenAt ?? record.createdAt, runs: runs)
            let queue = CommandQueue()
            accounts.add(h, queue)
            return AccountUnit(id: record.id, runtime: h.runtime, commands: queue, pause: pause)
        }
        let log = BrainLog(secrets: secrets, clock: clock, sink: logs.sink)
        let host = AccountHost(role: role, registry: registry, gate: gate, secrets: secrets, log: log, clock: clock,
                               keyDirectory: root, phoneIds: testPhoneIds, factory: factory)
        try await host.start()
        let api = BrainAPI(host: host, secret: apiSecret, log: log, timeZone: losAngeles)
        return HostHarness(root: root, clock: clock, secrets: secrets, registry: registry, gate: gate, host: host,
                           api: api, logs: logs, accounts: accounts)
    }

    func test<T: Sendable>(_ body: @Sendable (any TestClientProtocol) async throws -> T) async throws -> T {
        try await Application(responder: api.responder()).test(.router) { client in try await body(client) }
    }

    /// Creates an account through the admin route and binds `install` to it (the phone's link).
    func linked(_ install: UUID, nickname: String) async throws -> AccountId {
        let link = try await host.link(install, PhoneLinkRequest(choice: .create(nickname: nickname),
                                                                 deviceModel: "iPhone17,1", appVersion: "1.4.0"),
                                       haUserId: "0123456789abcdef0123456789abcdef")
        guard case .bound(let account) = link else { throw StubRegistry.Refusal.unknown }
        return account.id
    }

    /// Every log line: the host's and every account's.
    var allLogs: [String] { logs.lines + accounts.all.flatMap(\.logs.lines) }

    func cleanup() {
        accounts.all.forEach { $0.cleanup() }
        try? FileManager.default.removeItem(at: root)
    }
}

/// Headers for a phone route: the bearer, JSON, and the install id.
func phone(_ install: UUID, user: String? = nil) -> HTTPFields {
    var fields = authorized()
    fields[.init("X-Hearth-Install")!] = install.uuidString.lowercased()
    if let user { fields[.init("X-Hearth-User")!] = user }
    return fields
}

/// Holds calls until opened (a ChargePoint call in flight, for as long as a test needs).
final class Latch: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var held = 0

    func arm() { lock.withLock { armed = true } }

    var heldCount: Int { lock.withLock { held } }

    /// Waits while armed.
    func pass() async {
        await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
            let go = lock.withLock { () -> Bool in
                guard armed else { return true }
                held += 1
                waiting.append(next)
                return false
            }
            if go { next.resume() }
        }
    }

    func open() {
        let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            armed = false
            defer { waiting = [] }
            return waiting
        }
        ready.forEach { $0.resume() }
    }
}
