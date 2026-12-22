import Foundation
import HearthCore

/// One account as the host keeps it: its runtime and its own command queue.
public struct AccountUnit: Sendable {
    public let id: AccountId
    public let runtime: AccountRuntime
    public let commands: CommandQueue
    /// The account's pause, shared with its runtime and its transport.
    public let pause: PauseSwitch

    public init(id: AccountId, runtime: AccountRuntime, commands: CommandQueue, pause: PauseSwitch) {
        self.id = id
        self.runtime = runtime
        self.commands = commands
        self.pause = pause
    }
}

/// Builds the runtime of one account record in its own `directory`, with its pause.
/// Production: `AccountHost.productionFactory`.
public typealias AccountUnitFactory = @Sendable (_ record: AccountRecord, _ directory: URL, _ pause: PauseSwitch)
    async throws -> AccountUnit

/// What a route asks the host for.
public enum AccountLookup: Sendable, Equatable {
    /// An admin route's `/v1/accounts/{id}/…`.
    case account(AccountId)
    /// A phone route's `X-Hearth-Install`.
    case install(UUID)
    /// A legacy `/v1/…` route: the account bound first (the oldest `boundAt`).
    case firstBound
}

/// Why the host refused (the routes' 4xx).
public enum HostRefusal: Error, Sendable, Equatable {
    case unknownAccount
    case notBound
    case accountBound
    case accountsFull
    case badNickname
    case installBound
    /// Another account of this instance holds the same email (spec §3).
    case duplicateEmail
}

/// Every account of this brain (spec §4): loads `accounts.json`, builds and runs one
/// `AccountRuntime` per account, and resolves an account id, an install id or "the first bound"
/// to exactly one of them.
///
/// The runtimes share only what the host hands each one: the clock, the `SecretRegistry`, the
/// HTTP client and the `ChargePointGate` (behind each account's transport and sign-ins). Each has
/// its own directory, event store, credentials, session, queue and push devices, and a route
/// only ever reaches the one account it resolved (`lease`).
///
/// - Every route holds a lease on its account while it runs. Removing an account first stops new
///   leases, waits for the ones held, then stops its runtime (the command in flight finishes, the
///   ones waiting are dropped, the loop's step in flight finishes) and only then deletes its
///   directory: nothing of it is ever half-written.
/// - `run()` runs every account's loop, command queue and push queue; a cancellation (the
///   Supervisor's SIGTERM) cancels them all at once, so N accounts stop as fast as one.
public actor AccountHost {
    public nonisolated let role: BrainRole
    public nonisolated let registry: any AccountRegistry
    public nonisolated let gate: any CallGate
    let factory: AccountUnitFactory
    let secrets: SecretRegistry
    let log: BrainLog
    let clock: any BrainClock
    /// Where the brain's one APNs key lives (the data root).
    let keyDirectory: URL
    /// Each bound phone's opaque id (`AccountPhone.id`).
    public nonisolated let phoneIds: PhoneIds

    private var units: [AccountId: AccountUnit] = [:]
    /// Routes running on each account.
    private var leases: [AccountId: Int] = [:]
    private var leaseWaiters: [AccountId: [CheckedContinuation<Void, Never>]] = [:]
    /// Accounts being removed: no new lease is given.
    private var leaving: Set<AccountId> = []
    private var loops: [AccountId: Task<Void, Never>] = [:]
    private var running = false
    /// Every credential save, one at a time across all accounts, so the duplicate-email check
    /// and the save it allows can never interleave with another account's save.
    private var credentialSaves = FIFOGate()
    /// The brain's heartbeat (QA-127).
    private let uptime: BrainUptime
    /// Every push registration, one at a time across all accounts (`registerPush`).
    var pushRegistrations = FIFOGate()
    /// Phones let go at the start whose own account could not save them yet (`keepStrays`).
    var strays: [PushDevice] = []

    public init(role: BrainRole, registry: any AccountRegistry, gate: any CallGate, secrets: SecretRegistry,
                log: BrainLog, clock: any BrainClock, keyDirectory: URL, phoneIds: PhoneIds,
                factory: @escaping AccountUnitFactory) {
        self.phoneIds = phoneIds
        self.role = role
        self.registry = registry
        self.gate = gate
        self.secrets = secrets
        self.log = log
        self.clock = clock
        self.keyDirectory = keyDirectory
        self.factory = factory
        uptime = BrainUptime(directory: keyDirectory, clock: clock, log: log)
    }

    // MARK: - Start, run and stop

    /// Loads `accounts.json` and builds every account's runtime (none runs until `run`). Every
    /// bound install id becomes a secret first: it selects an account, so it is never logged.
    public func start() async throws {
        for record in try await registry.load() where units[record.id] == nil {
            let unit = try await adopt(record, existing: true)
            await uptime.watch(unit.runtime.outageKeeper)
        }
        await settleSharedTokens()
        await log.info("\(units.count) account(s) loaded (\(role.rawValue), at most \(role.maxAccounts))")
    }

    /// `existing`: an account the brain had before this start (not one made now).
    private func adopt(_ record: AccountRecord, existing: Bool = false) async throws -> AccountUnit {
        await registerInstalls(of: record)
        let pause = PauseSwitch(record.state == .paused)
        let unit = try await factory(record, await registry.directory(for: record.id), pause)
        await unit.runtime.follow(uptime, existing: existing)
        units[record.id] = unit
        if running { launch(unit) }
        return unit
    }

    private func registerInstalls(of record: AccountRecord) async {
        await secrets.add(credentials: record.bindings.flatMap {
            Self.secretForms($0.installId) + Self.userSecret($0.haUserId)
        })
    }

    /// The install id as it may appear: lowercase on the wire, uppercase from `UUID`.
    static func secretForms(_ install: UUID) -> [String] {
        [install.uuidString.lowercased(), install.uuidString]
    }

    /// An HA user id (32 hex characters) as a secret; a value too short to be one is not
    /// registered, so it can never mask ordinary words.
    static func userSecret(_ haUserId: String?) -> [String] {
        guard let haUserId, haUserId.count >= 8 else { return [] }
        return [haUserId]
    }

    /// Runs every account until cancelled, then cancels them all at once and returns when every
    /// one has stopped. Accounts created meanwhile start at once.
    public func run() async {
        guard !running else { return }
        running = true
        for unit in units.values { launch(unit) }
        let beats = Task { [uptime] in await uptime.run() }
        let retries = Task { await keepStrays() }
        while !Task.isCancelled {
            // Throws only on cancellation, which ends the wait.
            do { try await Task.sleep(nanoseconds: 3_600_000_000_000) } catch { break }
        }
        running = false
        let stopping = loops
        loops = [:]
        stopping.values.forEach { $0.cancel() }
        for loop in stopping.values { await loop.value }
        beats.cancel()
        retries.cancel()
        await beats.value
        await retries.value
    }

    private func launch(_ unit: AccountUnit) {
        guard loops[unit.id] == nil else { return }
        loops[unit.id] = Task { await Self.runAll(unit) }
    }

    private static func runAll(_ unit: AccountUnit) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await unit.runtime.run() }
            group.addTask { await unit.commands.run(on: unit.runtime) }
            group.addTask { await unit.runtime.pushes.run() }
        }
    }

    /// `lastSeenAt` writes that failed since the last report (`AccountStore.touchWriteFailures`),
    /// logged once per new failure and never with an id.
    private var touchFailuresReported = 0

    private func reportTouchFailures() async {
        let failures = await registry.touchWriteFailures
        guard failures != touchFailuresReported else { return }
        touchFailuresReported = failures
        guard failures > 0 else { return }
        await log.warning("accounts.json: \(failures) last-seen write(s) failed; it is written again with the next change")
    }

    /// After `run` ended: every account's APNs clients are shut down and its store checkpointed,
    /// and `accounts.json` gets its last `lastSeenAt` (`AccountRegistry.flush`).
    public func shutdown() async {
        await uptime.stop()
        await reportTouchFailures()
        do {
            try await registry.flush()
        } catch {
            await log.error("accounts.json could not be flushed at shutdown: \(error)")
        }
        await withTaskGroup(of: Void.self) { group in
            for unit in units.values {
                group.addTask { [log] in
                    await unit.runtime.pushes.shutdown()
                    // The journal's queued lines are written before the process ends.
                    await unit.runtime.journal.close()
                    do {
                        try await unit.runtime.store.checkpoint()
                    } catch {
                        await log.error("The event store of \(unit.id.rawValue) could not be checkpointed: \(error)")
                    }
                }
            }
        }
    }

    // MARK: - Leases (every route)

    /// The account `lookup` resolves to, held for the route until `release`; or why there is
    /// none. A phone's lookup also marks its account seen (`lastSeenAt`).
    public func lease(_ lookup: AccountLookup) async -> Result<AccountUnit, HostRefusal> {
        let resolved: AccountId
        switch lookup {
        case .account(let id):
            guard units[id] != nil, !leaving.contains(id) else { return .failure(.unknownAccount) }
            resolved = id
        case .install(let install):
            guard let id = await registry.account(forInstall: install), units[id] != nil, !leaving.contains(id) else {
                return .failure(.notBound)
            }
            let now = clock.now()
            await registry.touch(id, at: now)
            await reportTouchFailures()
            // A phone called: the account is awake (`DormancyPolicy`); admin routes never count.
            await units[id]?.runtime.notePhoneCall(at: now)
            resolved = id
        case .firstBound:
            guard let id = await firstBound() else { return .failure(.notBound) }
            resolved = id
        }
        // Re-checked after the suspensions above: a removal may have begun meanwhile.
        guard let unit = units[resolved], !leaving.contains(resolved) else {
            return .failure(lookup == .firstBound || lookup.isInstall ? .notBound : .unknownAccount)
        }
        leases[resolved, default: 0] += 1
        return .success(unit)
    }

    public func release(_ id: AccountId) {
        let held = max(0, (leases[id] ?? 0) - 1)
        leases[id] = held == 0 ? nil : held
        guard held == 0, let waiting = leaseWaiters.removeValue(forKey: id) else { return }
        waiting.forEach { $0.resume() }
    }

    /// The account bound first (the oldest `boundAt` of any of its bindings).
    private func firstBound() async -> AccountId? {
        let records: [AccountRecord]
        do {
            records = try await registry.load()
        } catch {
            await log.error("accounts.json could not be read: \(error)")
            return nil
        }
        return records
            .compactMap { record in record.bindings.map(\.boundAt).min().map { (record.id, $0) } }
            .filter { units[$0.0] != nil && !leaving.contains($0.0) }
            .min { $0.1 < $1.1 }?.0
    }

    // MARK: - Admin

    /// Every account the host runs, in id order.
    public func accountIds() -> [AccountId] {
        units.keys.sorted { $0.rawValue < $1.rawValue }
    }

    public func brainInfo() async -> BrainInfo {
        BrainInfo(version: BrainVersion.current, role: role, accounts: units.count, gate: await gate.status,
                  ipHold: await gate.ipHold)
    }

    public func relayHold(_ hold: IpHold) async {
        await gate.applyRelayedHold(hold)
        await log.warning("IP hold relayed from \(hold.source.rawValue) until \(hold.until.formatted(.iso8601))")
    }

    /// Every account, oldest first. No email, password, token, site, push token or install id.
    public func summaries() async throws -> [AccountSummary] {
        var summaries: [AccountSummary] = []
        for record in try await registry.load().sorted(by: { $0.createdAt < $1.createdAt }) {
            if let unit = units[record.id], !leaving.contains(record.id) {
                summaries.append(await summary(record, unit))
            }
        }
        return summaries
    }

    private func summary(_ id: AccountId) async throws -> AccountSummary {
        guard let unit = units[id], let record = try await registry.load().first(where: { $0.id == id }) else {
            throw HostRefusal.unknownAccount
        }
        return await summary(record, unit)
    }

    private func summary(_ record: AccountRecord, _ unit: AccountUnit) async -> AccountSummary {
        let parts = await unit.runtime.summaryParts()
        return AccountSummary(record: record, status: parts.status, counts: parts.counts, phoneId: phoneIds.id)
    }

    /// A new account (`POST /v1/accounts`): its runtime is built and, while the host runs,
    /// started at once.
    public func create(nickname raw: String) async throws -> AccountSummary {
        let record = try await createRecord(nickname: raw)
        return try await summary(record.id)
    }

    private func createRecord(nickname raw: String) async throws -> AccountRecord {
        let nickname = try Self.nickname(raw)
        let record: AccountRecord
        do {
            record = try await registry.create(nickname: nickname)
        } catch {
            throw map(error)
        }
        do {
            _ = try await adopt(record)
        } catch {
            await log.error("The new account \(record.id.rawValue) could not be started: \(error)")
            try? await registry.remove(record.id) // `try?`: the start failure is the one reported.
            throw error
        }
        await log.info("Account \(record.id.rawValue) created")
        return record
    }

    /// `PATCH /v1/accounts/{id}`: a nickname, and pause or resume (no ChargePoint call while paused).
    public func update(_ id: AccountId, nickname raw: String?, paused: Bool?) async throws -> AccountSummary {
        guard let unit = units[id], !leaving.contains(id) else { throw HostRefusal.unknownAccount }
        let nickname = try raw.map(Self.nickname)
        do {
            try await registry.update(id, nickname: nickname, state: paused.map { $0 ? .paused : .active })
        } catch {
            throw map(error)
        }
        if let paused, paused != unit.pause.isOn {
            unit.pause.isOn = paused
            await log.info("Account \(id.rawValue) \(paused ? "paused" : "resumed")")
            await unit.runtime.wakeEarly()
        }
        return try await summary(id)
    }

    /// `DELETE /v1/accounts/{id}`: no new route reaches it, the routes on it finish, its runtime
    /// stops (the command in flight finishes, the waiting ones are dropped), then its directory
    /// is deleted.
    public func remove(_ id: AccountId) async throws {
        guard !leaving.contains(id) else { throw HostRefusal.unknownAccount }
        guard let unit = units[id] else {
            // Its runtime already stopped, but an earlier removal could not delete its files: a
            // retried DELETE finishes it (never a record without a runtime left behind).
            guard try await registry.load().contains(where: { $0.id == id }) else { throw HostRefusal.unknownAccount }
            try await finishRemoval(id)
            return
        }
        leaving.insert(id)
        if (leases[id] ?? 0) > 0 { await withCheckedContinuation { leaseWaiters[id, default: []].append($0) } }
        await unit.commands.close(dropping: unit.runtime)
        await unit.runtime.retire()
        // Its phones' Live Activities end before its pushes stop (the files go with the account).
        let bound = (try? await registry.load().first { $0.id == id }?.bindings) ?? [] // `try?`: none known.
        for binding in bound { await unit.runtime.forgetPhone(binding.installId.uuidString) }
        if let loop = loops.removeValue(forKey: id) {
            loop.cancel()
            await loop.value
        }
        await unit.runtime.pushes.shutdown()
        await unit.runtime.forgetRun()
        units[id] = nil
        leaving.remove(id)
        await gate.forget(account: id)
        try await finishRemoval(id)
    }

    /// Deletes a stopped account's record and directory. On a failure the record stays (no route
    /// reaches it: it has no runtime), and a retried DELETE tries again.
    private func finishRemoval(_ id: AccountId) async throws {
        do {
            try await registry.remove(id)
        } catch {
            await log.error("Account \(id.rawValue) stopped, but its files could not be removed (\(error)); "
                + "DELETE it again")
            throw error
        }
        await log.info("Account \(id.rawValue) removed")
    }

    /// `DELETE /v1/accounts/{id}/bindings/{installId}`: only that account's own binding.
    public func unbind(_ id: AccountId, install: UUID) async throws {
        guard units[id] != nil, !leaving.contains(id) else { throw HostRefusal.unknownAccount }
        guard await registry.account(forInstall: install) == id else { throw HostRefusal.notBound }
        do {
            try await registry.unbind(install: install)
        } catch {
            throw map(error)
        }
        await units[id]?.runtime.forgetPhone(install.uuidString)
        await log.info("A phone was unlinked from \(id.rawValue)")
    }

    /// `DELETE /v1/accounts/{id}/phones/{phoneId}`: the account's own phone with that opaque id.
    public func unlinkPhone(_ id: AccountId, phoneId: String) async throws {
        guard units[id] != nil, !leaving.contains(id) else { throw HostRefusal.unknownAccount }
        guard let record = try await registry.load().first(where: { $0.id == id }),
              let binding = record.bindings.first(where: { phoneIds.id($0.installId) == phoneId }) else {
            throw HostRefusal.notBound
        }
        try await unbind(id, install: binding.installId)
    }

    // MARK: - Phone link

    /// `GET /v1/phone/link`: this install's account, or the unbound ones and whether one can be
    /// created.
    public func link(for install: UUID) async throws -> PhoneLink {
        let records = try await registry.load().sorted(by: { $0.createdAt < $1.createdAt })
        if let id = await registry.account(forInstall: install), let record = records.first(where: { $0.id == id }) {
            return .bound(PhoneLinkAccount(id: record.id, nickname: record.nickname))
        }
        let open = records.filter { $0.bindings.isEmpty && units[$0.id] != nil && !leaving.contains($0.id) }
        return .unbound(accounts: open.map { PhoneLinkAccount(id: $0.id, nickname: $0.nickname) },
                        canCreate: records.count < role.maxAccounts)
    }

    /// `POST /v1/phone/link`: binds this install to an unbound account, or to a new one. An
    /// install already bound, or an account already bound, is refused (`accountBound`): an
    /// admin unlinks first.
    public func link(_ install: UUID, _ request: PhoneLinkRequest, haUserId: String?) async throws -> PhoneLink {
        if let current = await registry.account(forInstall: install) {
            if case .pick(let id) = request.choice, id == current { return try await link(for: install) }
            throw HostRefusal.accountBound
        }
        let target: AccountId
        var created = false
        switch request.choice {
        case .pick(let id):
            guard units[id] != nil, !leaving.contains(id) else { throw HostRefusal.unknownAccount }
            target = id
        case .create(let nickname):
            target = try await createRecord(nickname: nickname).id
            created = true
        }
        do {
            try await registry.bind(install, to: target, model: Self.label(request.deviceModel),
                                    appVersion: Self.label(request.appVersion), haUserId: haUserId)
        } catch {
            // A new account is taken back only while nothing is bound to it (another phone may
            // have picked it meanwhile). `try?`: the bind failure is the one reported.
            if created, try await registry.load().first(where: { $0.id == target })?.bindings.isEmpty == true {
                try? await remove(target)
            }
            throw map(error)
        }
        // A secret once bound (it selects an account from now on), never before it is validated.
        await secrets.add(credentials: Self.secretForms(install) + Self.userSecret(haUserId))
        await log.info("A phone was linked to \(target.rawValue)\(created ? " (new account)" : "")")
        return try await link(for: install)
    }

    /// `DELETE /v1/phone/link`.
    public func unlink(_ install: UUID) async throws {
        guard let id = await registry.account(forInstall: install) else { throw HostRefusal.notBound }
        do {
            try await registry.unbind(install: install)
        } catch {
            throw map(error)
        }
        await units[id]?.runtime.forgetPhone(install.uuidString)
        await log.info("A phone unlinked itself from \(id.rawValue)")
    }

    // MARK: - Credentials (one save at a time, brain-wide)

    /// Saves `credentials` on `unit`'s own store, unless another account of this instance already
    /// holds the same email (trimmed, any case): `duplicateEmail`, and nothing is saved. Saves run
    /// one at a time across every account. The check only compares: no other account's file,
    /// session or log is changed, and nothing of it is returned or logged.
    public func saveCredentials(_ credentials: CpCredentials, on unit: AccountUnit) async throws {
        if !credentialSaves.claim() { await withCheckedContinuation { credentialSaves.wait($0) } }
        defer { credentialSaves.leave() }
        let others = units.values.filter { $0.id != unit.id }.map(\.runtime.credentials)
        do {
            // Compares only: no other account's file, session or log is changed, nothing returned.
            try await AccountStore.requireUniqueEmail(credentials.email, among: others)
        } catch AccountStoreError.duplicateEmail {
            await log.info("Refused credentials for \(unit.id.rawValue): another account has that email")
            throw HostRefusal.duplicateEmail
        }
        try await unit.runtime.saveCredentials(credentials)
    }

    /// Every account's runtime but `id`'s.
    func runtimes(but id: AccountId) -> [AccountRuntime] { units.values.filter { $0.id != id }.map(\.runtime) }

    /// Every account's runtime.
    var runtimes: [AccountRuntime] { units.values.map(\.runtime) }

    // MARK: - The APNs key (one per brain)

    /// The key is kept once, at the root (`PushCenter.storeKey`, the same write the centers use),
    /// and every account's center takes it.
    public func saveKey(_ key: ApnsKey) async throws {
        try await PushCenter.storeKey(key, in: keyDirectory, secrets: secrets)
        for unit in units.values { await unit.runtime.pushes.adoptKey(key) }
        await log.info("APNs key \(key.keyId) saved (team \(key.teamId))")
    }

    public func forgetKey() async throws {
        try PushCenter.eraseKey(in: keyDirectory)
        for unit in units.values { await unit.runtime.pushes.adoptKey(nil) }
        await log.info("APNs key forgotten; no pushes are sent until it is set again")
    }

    // MARK: - Rules

    /// A nickname, trimmed: 1 to 40 characters (`AccountCreateRequest.nicknameLength`).
    static func nickname(_ raw: String) throws -> String {
        guard let nickname = AccountCreateRequest.nickname(raw) else { throw HostRefusal.badNickname }
        return nickname
    }

    /// A phone's model or app version as kept: trimmed, at most 64 characters, nil when empty.
    static func label(_ raw: String) -> String? {
        let trimmed = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        return trimmed.isEmpty ? nil : trimmed
    }

    private func map(_ error: any Error) -> any Error {
        if let refusal = error as? HostRefusal { return refusal }
        switch registry.refusal(error) {
        case .full?: return HostRefusal.accountsFull
        case .unknown?: return HostRefusal.unknownAccount
        case .alreadyBound?: return HostRefusal.accountBound
        case .installBound?: return HostRefusal.installBound
        case .badNickname?: return HostRefusal.badNickname
        case .duplicateEmail?: return HostRefusal.duplicateEmail
        case nil: return error
        }
    }
}

extension AccountLookup {
    var isInstall: Bool {
        if case .install = self { return true }
        return false
    }
}
