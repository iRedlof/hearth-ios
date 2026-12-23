import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

/// Everything one `AccountRuntime` is built from (spec §4): its id and directory, its own event
/// store, credentials, ChargePoint udid and push files, and the shared parts it is handed
/// (the clock, the secret registry, and the gate behind its transport and sign-ins).
///
/// Nothing in it is shared with another account except `clock`, `secrets` and `admission` (the
/// brain-wide gate): the store, the credentials, the directory and the pause switch are this
/// account's alone.
public struct AccountContext: Sendable {
    public let id: AccountId
    /// Production or sandbox: the sandbox's limits (`SandboxRules`) apply when it is `.sandbox`.
    public let role: BrainRole
    /// `accounts/<id>/`: session.json, signin.json, settings.json, run.json, push-tokens.json.
    public let directory: URL
    /// Where the one APNs key of the brain lives (`apns-key.json`, at the data root).
    public let keyDirectory: URL
    public let store: EventStore
    /// `SealedCredentialStore` in production (0.3); any `CredentialVault`.
    public let credentials: any CredentialVault
    /// Every ChargePoint call of this account. Production: the no-redirect transport, wrapped by
    /// the shared gate and by `pause` (`AccountHost`).
    public let transport: CpClient.Transport
    public let clock: any BrainClock
    /// This account's own ChargePoint device id (its `device.json`).
    public let udid: String
    public let secrets: SecretRegistry
    /// The gate's say before a password sign-in (brain-wide cap, spacing, the DataDome hold).
    public let admission: any SignInAdmission
    /// Whether the owner paused this account (no ChargePoint call while on).
    public let pause: PauseSwitch
    /// How long the first periodic reads after boot wait: this account's slot
    /// (`CallGate.staggerOffset`), so several accounts never read at once.
    public let readStagger: TimeInterval
    /// When a phone last called this account (`AccountRecord.lastSeenAt`, else its creation); nil:
    /// now. Seven days after it, with no run, the account is dormant (`DormancyPolicy`).
    public let phoneSeenAt: Date?
    /// The station details of the saved sites (0.3.9), shared by every account of the brain.
    public let stationInfo: StationInfoBook
    /// Which accounts have a run, shared by every account of the brain (QA-181).
    public let runs: ActiveRuns

    public init(id: AccountId, role: BrainRole, directory: URL, keyDirectory: URL? = nil, store: EventStore,
                credentials: any CredentialVault, transport: @escaping CpClient.Transport, clock: any BrainClock,
                udid: String, secrets: SecretRegistry, admission: any SignInAdmission = OpenAdmission(),
                pause: PauseSwitch = PauseSwitch(), readStagger: TimeInterval = 0, phoneSeenAt: Date? = nil,
                stationInfo: StationInfoBook = StationInfoBook(), runs: ActiveRuns = ActiveRuns()) {
        self.id = id
        self.role = role
        self.directory = directory
        self.keyDirectory = keyDirectory ?? directory
        self.store = store
        self.credentials = credentials
        self.transport = transport
        self.clock = clock
        self.udid = udid
        self.secrets = secrets
        self.admission = admission
        self.pause = pause
        self.readStagger = max(0, readStagger)
        self.phoneSeenAt = phoneSeenAt
        self.stationInfo = stationInfo
        self.runs = runs
    }
}

/// An account's pause (`PATCH /v1/accounts/{id} {"paused":true}`), read by its runtime and its
/// transport alike: while on, no ChargePoint call leaves (`guarding`).
public final class PauseSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var on: Bool

    public init(_ on: Bool = false) { self.on = on }

    public var isOn: Bool {
        get { lock.withLock { on } }
        set { lock.withLock { on = newValue } }
    }

    /// `base`, refusing every call while paused (`AccountPaused`, a call that never left).
    public func guarding(_ base: @escaping CpClient.Transport) -> CpClient.Transport {
        { [self] request in
            guard !isOn else { throw AccountPaused() }
            return try await base(request)
        }
    }
}

/// A call refused before it left the brain (a paused account, the gate's hold): never a
/// ChargePoint answer, so an action refused this way was certainly not sent.
public protocol CallNotSent: Error {}

/// The account is paused: the call was not sent.
public struct AccountPaused: CallNotSent, Equatable {
    public init() {}
}

// MARK: - The shared parts (Task 1's store and Task 2's gate conform)

/// The gate's sign-in rules (`ChargePointGate`): asked before every password sign-in.
public protocol SignInAdmission: Sendable {
    /// Nil: go. Otherwise when the next one may try. `background`: not for an owner's action.
    func admitSignIn(account: AccountId, background: Bool) async -> Date?
    /// A password sign-in was sent at `at` (it counts toward the brain-wide cap).
    func recordSignIn(account: AccountId, at: Date) async
    /// Read-only (QA-45): until when a sign-in asked now would be refused (nil: it would go). It
    /// reserves and counts nothing; `admitSignIn` still decides when one is actually asked.
    func peekSignIn(account: AccountId, background: Bool) async -> Date?
}

/// No brain-wide rule: every sign-in may go (one account alone, as before 0.3).
public struct OpenAdmission: SignInAdmission {
    public init() {}
    public func admitSignIn(account: AccountId, background: Bool) async -> Date? { nil }
    public func recordSignIn(account: AccountId, at: Date) async {}
    public func peekSignIn(account: AccountId, background: Bool) async -> Date? { nil }
}

/// The brain-wide ChargePoint gate as the host uses it (Task 2's `ChargePointGate`).
public protocol CallGate: Actor, SignInAdmission {
    /// Wraps one account's transport: every call waits for its lane's turn (`GateLane.current`).
    nonisolated func transport(_ base: @escaping CpClient.Transport, account: AccountId) -> CpClient.Transport
    func applyRelayedHold(_ hold: IpHold)
    /// The account is gone: the gate drops what it kept for it.
    func forget(account: AccountId)
    var ipHold: IpHold? { get }
    var status: GateStatus { get }
    func staggerOffset(account: AccountId, period: TimeInterval) -> TimeInterval
}

/// Why the account store refused (Task 1's `AccountStoreError`, as the routes answer it).
public enum AccountRefusal: Sendable, Equatable {
    case full, unknown, alreadyBound, installBound, duplicateEmail, badNickname
}

/// `accounts.json` as the host uses it (Task 1's `AccountStore`).
public protocol AccountRegistry: Actor {
    func load() throws -> [AccountRecord]
    func create(nickname: String) throws -> AccountRecord
    func account(forInstall install: UUID) -> AccountId?
    func bind(_ install: UUID, to account: AccountId, model: String?, appVersion: String?, haUserId: String?) throws
    func unbind(install: UUID) throws
    func update(_ id: AccountId, nickname: String?, state: AccountState?) throws
    func touch(_ id: AccountId, at: Date)
    func remove(_ id: AccountId) throws
    /// Writes what `touch` kept in memory (at shutdown).
    func flush() throws
    /// `touch` writes that failed (logged by the host, never with an id).
    var touchWriteFailures: Int { get }
    func directory(for id: AccountId) -> URL
    /// What a thrown error means to the routes; nil: an unexpected failure (500).
    nonisolated func refusal(_ error: any Error) -> AccountRefusal?
}

// MARK: - Task 1's store as the host's registry

extension AccountStore: AccountRegistry {
    public nonisolated func refusal(_ error: any Error) -> AccountRefusal? {
        switch error as? AccountStoreError {
        case .full?: .full
        case .unknown?: .unknown
        case .alreadyBound?: .alreadyBound
        case .installBound?: .installBound
        case .duplicateEmail?: .duplicateEmail
        case .badNickname?: .badNickname
        case nil: nil
        }
    }
}

// MARK: - Task 2's gate as the host's gate

extension ChargePointGate: CallGate {}

/// The gate's hold refused the call before it left.
extension GateRefusal: CallNotSent {}
