import Foundation

/// Why an account change was refused. Carries account ids only, never an email or an installId.
public enum AccountStoreError: Error, Equatable {
    /// The role's maximum (`BrainRole.maxAccounts`) is reached.
    case full
    case unknown(AccountId)
    /// The account already has its phone; an admin Unlink comes first.
    case alreadyBound(AccountId)
    /// The install is already bound, to this account.
    case installBound(AccountId)
    /// Another account in this instance holds the same email.
    case duplicateEmail
    /// Breaks `AccountCreateRequest.nicknameRule`: 1 to 40 Characters after trimming, no control
    /// characters.
    case badNickname
}

/// `accounts.json` and the per-account directories `accounts/<id>/` (spec §5).
///
/// - `accounts.json` is written last by `Migration03`; a missing file means the migration has not
///   run, and is an error (never quietly created, which would mark the migration done).
/// - A damaged file is an error and never overwritten.
/// - An install is bound to at most one account, and an account to at most one install.
/// - `touch` keeps `lastSeenAt` in memory and writes it at most once a minute; every other change
///   writes at once (with any pending touch).
/// - Every file write goes through `OwnerOnlyFile`; directories are 0700.
public actor AccountStore {
    public static let fileName = "accounts.json"
    public static let directoryName = "accounts"
    /// The wire's limit (`AccountCreateRequest.nicknameLength`), in Characters after trimming.
    public static let maxNicknameLength = AccountCreateRequest.nicknameLength.upperBound
    /// The longest kept phone model, app version or HA user id.
    static let maxDetailLength = 64
    static let touchFlushInterval: TimeInterval = 60

    private let dataDirectory: URL
    private let role: BrainRole
    private let clock: any BrainClock
    private let writeFile: @Sendable (Data, URL) throws -> Void
    private var records: [AccountRecord]?
    private var lastTouchFlush: Date?
    /// `touch` writes that failed in a row (0 after any successful write). The runtime logs it;
    /// the store has no log, and the count names no path or account.
    public private(set) var touchWriteFailures = 0

    public init(dataDirectory: URL, role: BrainRole, clock: any BrainClock) {
        self.init(dataDirectory: dataDirectory, role: role, clock: clock,
                  writeFile: { try OwnerOnlyFile.write($0, to: $1) })
    }

    /// `writeFile` is `OwnerOnlyFile.write` (a test's full disk in tests).
    init(dataDirectory: URL, role: BrainRole, clock: any BrainClock,
         writeFile: @escaping @Sendable (Data, URL) throws -> Void) {
        self.dataDirectory = dataDirectory
        self.role = role
        self.clock = clock
        self.writeFile = writeFile
    }

    private var file: URL { dataDirectory.appendingPathComponent(Self.fileName) }
    private var accountsRoot: URL { dataDirectory.appendingPathComponent(Self.directoryName, isDirectory: true) }

    /// The accounts. The first call reads `accounts.json` and removes any account directory it
    /// does not list (left by a crash in `create` or `remove`); later calls return the current list.
    public func load() throws -> [AccountRecord] {
        try loaded()
    }

    public func create(nickname: String) throws -> AccountRecord {
        let current = try loaded()
        let name = try Self.cleanNickname(nickname)
        guard current.count < role.maxAccounts else { throw AccountStoreError.full }
        let id = Self.newId(excluding: Set(current.map(\.id)))
        let record = AccountRecord(id: id, nickname: name, test: role.forcesTest, state: .active, bindings: [],
                                   createdAt: now(), lastSeenAt: nil)
        let directory = directory(for: id)
        try OwnerOnlyDirectory.create(accountsRoot)
        // Not listed, so anything there is an orphan: start empty.
        try OwnerOnlyFile.remove(directory)
        try OwnerOnlyDirectory.create(directory)
        do {
            try save(current + [record])
        } catch {
            // `try?`: the save's error is the one reported; a directory left here is swept at load.
            try? OwnerOnlyFile.remove(directory)
            throw error
        }
        return record
    }

    /// The account `install` is bound to. Nil when it is not bound, or before `load()` succeeded
    /// (a damaged `accounts.json` resolves no install: fails closed).
    public func account(forInstall install: UUID) -> AccountId? {
        records?.first { record in record.bindings.contains { $0.installId == install } }?.id
    }

    public func bind(_ install: UUID, to id: AccountId, model: String?, appVersion: String?, haUserId: String?) throws {
        let current = try loaded()
        guard let target = current.first(where: { $0.id == id }) else { throw AccountStoreError.unknown(id) }
        if let owner = account(forInstall: install) { throw AccountStoreError.installBound(owner) }
        guard target.bindings.isEmpty else { throw AccountStoreError.alreadyBound(id) }
        let binding = InstallBinding(installId: install, deviceModel: Self.cleanDetail(model),
                                     appVersion: Self.cleanDetail(appVersion), haUserId: Self.cleanDetail(haUserId),
                                     boundAt: now())
        try save(current.map { record in
            guard record.id == id else { return record }
            var bound = record
            bound.bindings = record.bindings + [binding]
            return bound
        })
    }

    /// Unbinds `install` from its account; an install that is not bound changes nothing.
    public func unbind(install: UUID) throws {
        let current = try loaded()
        guard account(forInstall: install) != nil else { return }
        try save(current.map { record in
            var unbound = record
            unbound.bindings = record.bindings.filter { $0.installId != install }
            return unbound
        })
    }

    public func update(_ id: AccountId, nickname: String?, state: AccountState?) throws {
        let current = try loaded()
        guard current.contains(where: { $0.id == id }) else { throw AccountStoreError.unknown(id) }
        let name = try nickname.map(Self.cleanNickname)
        try save(current.map { record in
            guard record.id == id else { return record }
            var updated = record
            updated.nickname = name ?? record.nickname
            updated.state = state ?? record.state
            return updated
        })
    }

    /// Notes that the account's phone called at `at` (never moving `lastSeenAt` back). Written at
    /// most once a minute; a write that fails is counted (`touchWriteFailures`) and retried by the
    /// next touch after the minute, or written by the next change or `flush()`. An unknown id, or
    /// a store not yet loaded, is ignored.
    public func touch(_ id: AccountId, at: Date) {
        guard let current = records else { return }
        let seen = AccountStorage.wholeSecond(at)
        let next = current.map { record in
            guard record.id == id, record.lastSeenAt.map({ $0 < seen }) ?? true else { return record }
            var touched = record
            touched.lastSeenAt = seen
            return touched
        }
        guard next != current else { return }
        records = next
        let clockNow = clock.now()
        if let last = lastTouchFlush, clockNow.timeIntervalSince(last) < Self.touchFlushInterval { return }
        lastTouchFlush = clockNow
        // Not thrown: the phone's call must not fail on it. The value stays in memory, the next
        // write carries it, and `touchWriteFailures` counts the failures for the runtime to log.
        do {
            try write(next)
        } catch {
            touchWriteFailures += 1
        }
    }

    /// Writes any `lastSeenAt` that `touch` has not written yet (at shutdown).
    public func flush() throws {
        guard let records else { return }
        try write(records)
    }

    /// Removes the account: its record (and so its phone binding), then its whole directory.
    public func remove(_ id: AccountId) throws {
        let current = try loaded()
        guard current.contains(where: { $0.id == id }) else { throw AccountStoreError.unknown(id) }
        try save(current.filter { $0.id != id })
        try OwnerOnlyFile.remove(directory(for: id))
    }

    public func directory(for id: AccountId) -> URL {
        accountsRoot.appendingPathComponent(id.rawValue, isDirectory: true)
    }

    /// Refuses `email` when one of `others` (the instance's other accounts) holds the same one,
    /// compared lowercased and trimmed (spec §3).
    public static func requireUniqueEmail(_ email: String, among others: [any CredentialVault]) async throws {
        let wanted = normalizedEmail(email)
        for vault in others {
            let saved: CpCredentials?
            do {
                saved = try await vault.load()
            } catch CredentialStoreError.unreadable {
                // A file that does not open holds no email to compare; the owner saves it again.
                continue
            }
            if let saved, normalizedEmail(saved.email) == wanted { throw AccountStoreError.duplicateEmail }
        }
    }

    // MARK: - File

    private func loaded() throws -> [AccountRecord] {
        if let records { return records }
        guard let data = try OwnerOnlyFile.read(file) else {
            throw BrainFileError.cannotRead(path: file.path, reason: "missing (the 0.3 migration has not run)")
        }
        let decoded: [AccountRecord]
        do {
            decoded = try AccountStorage.decode(data)
        } catch {
            throw BrainFileError.cannotRead(path: file.path, reason: "not an accounts list")
        }
        guard Self.isConsistent(decoded, maxAccounts: role.maxAccounts) else {
            throw BrainFileError.cannotRead(path: file.path,
                                            reason: "more accounts than the role allows, or a repeated id or install")
        }
        try sweepOrphans(keeping: Set(decoded.map(\.id)))
        records = decoded
        return decoded
    }

    private func save(_ next: [AccountRecord]) throws {
        try write(next)
        records = next
    }

    private func write(_ next: [AccountRecord]) throws {
        try writeFile(try AccountStorage.encode(next), file)
        touchWriteFailures = 0
    }

    /// Removes every `accounts/<valid id>/` not in `keeping`. Other names are never touched.
    private func sweepOrphans(keeping: Set<AccountId>) throws {
        guard OwnerOnlyDirectory.exists(accountsRoot) else { return }
        for name in try OwnerOnlyDirectory.list(accountsRoot) {
            guard let id = AccountId(rawValue: name), !keeping.contains(id) else { continue }
            try OwnerOnlyFile.remove(directory(for: id))
        }
    }

    /// At most `maxAccounts` accounts, each id once, and each install bound once across them all.
    private static func isConsistent(_ records: [AccountRecord], maxAccounts: Int) -> Bool {
        let installs = records.flatMap { $0.bindings.map(\.installId) }
        return records.count <= maxAccounts && Set(records.map(\.id)).count == records.count
            && Set(installs).count == installs.count
    }

    // MARK: - Values

    private func now() -> Date { AccountStorage.wholeSecond(clock.now()) }

    private static func newId(excluding taken: Set<AccountId>) -> AccountId {
        var id = AccountId.random()
        while taken.contains(id) { id = AccountId.random() }
        return id
    }

    /// The trimmed nickname under the wire's own rule, so the store and the API never disagree.
    static func cleanNickname(_ nickname: String) throws -> String {
        guard let name = AccountCreateRequest.nickname(nickname) else { throw AccountStoreError.badNickname }
        return name
    }

    /// A phone detail trimmed, without control characters and capped; nil when nothing is left.
    static func cleanDetail(_ detail: String?) -> String? {
        guard let detail else { return nil }
        let scalars = detail.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let clean = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? nil : String(clean.prefix(maxDetailLength))
    }

    private static func normalizedEmail(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
