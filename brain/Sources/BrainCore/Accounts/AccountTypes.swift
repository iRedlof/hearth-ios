import Foundation

// The 0.3 account model (spec §3 and §5). An account is data: an id, a nickname, whether it is the
// sandbox's test account, whether it is paused, and the phones (installs) bound to it. A record holds
// no email, password, cookie or token; `InstallBinding.installId` and `haUserId` stay in
// `accounts.json` and never reach a reply (`AccountPhone` drops them).

/// Which add-on instance this process is. Fixed by the add-on's config.yaml `environment`
/// (`HEARTH_BRAIN_ROLE`), never a user option. Anything but the exact `production` is the sandbox,
/// so a missing or mistyped role fails safe. The limits are constants, not options.
public enum BrainRole: String, Codable, Sendable {
    case production, sandbox

    /// The environment variable the add-on's config.yaml sets.
    public static let environmentKey = "HEARTH_BRAIN_ROLE"

    /// Missing or unknown → `.sandbox`. Exact match only: `Production` or ` production` is the sandbox.
    public static func from(environment: [String: String]) -> BrainRole {
        environment[environmentKey] == BrainRole.production.rawValue ? .production : .sandbox
    }

    /// Production holds up to 5 accounts; the sandbox exactly 0 or 1.
    public var maxAccounts: Int {
        switch self {
        case .production: 5
        case .sandbox: 1
        }
    }

    /// The sandbox's one account is always `test`; production never creates a test account.
    public var forcesTest: Bool { self == .sandbox }
}

/// `acc_` + 8 Crockford base32 characters (uppercase, no I, L, O or U), e.g. `acc_7K3M9Q2D`.
/// The only way to name an account on the wire and on disk; a bad id never decodes.
public struct AccountId: RawRepresentable, Hashable, Codable, Sendable {
    public let rawValue: String

    /// Crockford base32: 0-9 and A-Z without I, L, O, U.
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    static let prefix = "acc_"
    static let length = 8

    public init?(rawValue: String) {
        guard rawValue.hasPrefix(Self.prefix) else { return nil }
        let body = rawValue.utf8.dropFirst(Self.prefix.utf8.count)
        guard body.count == Self.length,
              body.allSatisfy({ byte in Self.alphabet.contains { $0.asciiValue == byte } }) else { return nil }
        self.rawValue = rawValue
    }

    private init(validated: String) { rawValue = validated }

    /// A new id from the system's secure random source.
    public static func random() -> AccountId {
        var generator = SystemRandomNumberGenerator()
        let body = (0..<length).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &generator)] }
        return AccountId(validated: prefix + String(body))
    }
}

/// A paused account answers snapshot and requests but makes no ChargePoint call (423 `paused`).
public enum AccountState: String, Codable, Sendable {
    case active, paused
}

/// One phone install bound to an account (`X-Hearth-Install`). Kept only in `accounts.json`: the
/// installId selects an account, so it is a redaction secret and never appears in a reply or log.
public struct InstallBinding: Codable, Sendable, Equatable {
    public let installId: UUID
    public let deviceModel: String?
    public let appVersion: String?
    public let haUserId: String?
    public let boundAt: Date

    public init(installId: UUID, deviceModel: String?, appVersion: String?, haUserId: String?, boundAt: Date) {
        self.installId = installId
        self.deviceModel = deviceModel
        self.appVersion = appVersion
        self.haUserId = haUserId
        self.boundAt = boundAt
    }
}

/// One account in `accounts.json` (spec §5). Holds no email.
public struct AccountRecord: Codable, Sendable, Equatable {
    public let id: AccountId
    public var nickname: String
    public let test: Bool
    public var state: AccountState
    public var bindings: [InstallBinding]
    public let createdAt: Date
    public var lastSeenAt: Date?

    public init(id: AccountId, nickname: String, test: Bool, state: AccountState, bindings: [InstallBinding],
                createdAt: Date, lastSeenAt: Date?) {
        self.id = id
        self.nickname = nickname
        self.test = test
        self.state = state
        self.bindings = bindings
        self.createdAt = createdAt
        self.lastSeenAt = lastSeenAt
    }
}
