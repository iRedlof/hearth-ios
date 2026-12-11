import Foundation
import HearthCore

// INTERIM (Task 3 stands in for Tasks 1 and 2 until they merge; delete this file then):
// - `InterimAccountRegistry` for Task 1's `AccountStore` (`extension AccountStore: AccountRegistry`);
// - `InterimGate` for Task 2's `ChargePointGate` (`extension ChargePointGate: CallGate {}`).
// Both keep the binding rules of the plan so the host and the routes are exercised against them.

/// `accounts.json` as `[AccountRecord]` (0600, atomic), with Task 1's binding rules: an install is
/// bound to at most one account, an account to at most one install; `create` past the role's
/// maximum is refused; the sandbox's accounts are `test`.
public actor InterimAccountRegistry: AccountRegistry {
    public enum Refusal: Error, Equatable {
        case full, unknown(AccountId), alreadyBound(AccountId), installBound(AccountId), badNickname
    }

    private let dataDirectory: URL
    private let role: BrainRole
    private let clock: any BrainClock
    private var records: [AccountRecord]?

    public init(dataDirectory: URL, role: BrainRole, clock: any BrainClock) {
        self.dataDirectory = dataDirectory
        self.role = role
        self.clock = clock
    }

    private var file: URL { dataDirectory.appendingPathComponent("accounts.json") }

    public func load() throws -> [AccountRecord] {
        if let records { return records }
        let loaded = try OwnerOnlyFile.read(file).map { try JSONDecoder().decode([AccountRecord].self, from: $0) } ?? []
        records = loaded
        return loaded
    }

    public func create(nickname: String) throws -> AccountRecord {
        let all = try load()
        guard all.count < role.maxAccounts else { throw Refusal.full }
        guard (1...40).contains(nickname.count) else { throw Refusal.badNickname }
        var id = AccountId.random()
        while all.contains(where: { $0.id == id }) { id = AccountId.random() }
        let record = AccountRecord(id: id, nickname: nickname, test: role.forcesTest, state: .active, bindings: [],
                                   createdAt: clock.now(), lastSeenAt: nil)
        try save(all + [record])
        return record
    }

    public func account(forInstall install: UUID) -> AccountId? {
        records?.first { $0.bindings.contains { $0.installId == install } }?.id
    }

    public func bind(_ install: UUID, to account: AccountId, model: String?, appVersion: String?,
                     haUserId: String?) throws {
        var all = try load()
        guard let index = all.firstIndex(where: { $0.id == account }) else { throw Refusal.unknown(account) }
        if let other = all.first(where: { $0.bindings.contains { $0.installId == install } }) {
            throw Refusal.installBound(other.id)
        }
        guard all[index].bindings.isEmpty else { throw Refusal.alreadyBound(account) }
        all[index].bindings = [InstallBinding(installId: install, deviceModel: model, appVersion: appVersion,
                                              haUserId: haUserId, boundAt: clock.now())]
        try save(all)
    }

    public func unbind(install: UUID) throws {
        let all = try load()
        try save(all.map { record in
            var next = record
            next.bindings = record.bindings.filter { $0.installId != install }
            return next
        })
    }

    public func update(_ id: AccountId, nickname: String?, state: AccountState?) throws {
        var all = try load()
        guard let index = all.firstIndex(where: { $0.id == id }) else { throw Refusal.unknown(id) }
        if let nickname {
            guard (1...40).contains(nickname.count) else { throw Refusal.badNickname }
            all[index].nickname = nickname
        }
        if let state { all[index].state = state }
        try save(all)
    }

    public func touch(_ id: AccountId, at: Date) {
        guard var all = records, let index = all.firstIndex(where: { $0.id == id }) else { return }
        all[index].lastSeenAt = at
        records = all // kept in memory; written with the next change
    }

    public func remove(_ id: AccountId) throws {
        let all = try load()
        guard all.contains(where: { $0.id == id }) else { throw Refusal.unknown(id) }
        let directory = directory(for: id)
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
        try save(all.filter { $0.id != id })
    }

    public func flush() throws {
        if let records { try save(records) }
    }

    public nonisolated func directory(for id: AccountId) -> URL {
        dataDirectory.appendingPathComponent("accounts", isDirectory: true)
            .appendingPathComponent(id.rawValue, isDirectory: true)
    }

    public nonisolated func refusal(_ error: any Error) -> AccountRefusal? {
        switch error as? Refusal {
        case .full?: .full
        case .unknown?: .unknown
        case .alreadyBound?: .alreadyBound
        case .installBound?: .installBound
        case .badNickname?: .badNickname
        case nil: nil
        }
    }

    private func save(_ next: [AccountRecord]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try OwnerOnlyFile.write(try encoder.encode(next), to: file)
        records = next
    }
}

/// No pacing and no breaker (0.2's behaviour, one account): every call goes at once on its lane.
/// It keeps a relayed hold for `GET /v1/brain` and refuses every lane while it holds, as the
/// sandbox must under a production hold.
public actor InterimGate: CallGate {
    private var relayed: IpHold?
    private let clock: any BrainClock

    public init(clock: any BrainClock) { self.clock = clock }

    public nonisolated func transport(_ base: @escaping CpClient.Transport, account: AccountId) -> CpClient.Transport {
        base
    }

    public func admitSignIn(account: AccountId, background: Bool) -> Date? {
        guard let relayed, relayed.until > clock.now() else { return nil }
        return relayed.until
    }

    public func recordSignIn(account: AccountId, at: Date) {}

    public func forget(account: AccountId) {}

    public func applyRelayedHold(_ hold: IpHold) {
        if relayed.map({ $0.until < hold.until }) ?? true { relayed = hold }
    }

    public var ipHold: IpHold? {
        guard let relayed, relayed.until > clock.now() else { return nil }
        return relayed
    }

    public var status: GateStatus { GateStatus(callsLastMinute: 0, signInsThisHour: 0, signInCap: 10) }

    public func staggerOffset(account: AccountId, period: TimeInterval) -> TimeInterval { 0 }
}
