import Foundation

// The 0.3 admin and phone-link wire shapes (spec §6). `Tests/Fixtures/wire-0.3/` holds one exact
// reply for each, written by `BrainJSON.encoder(timeZone:)`. Every optional is an explicit `null`,
// never left out. No shape here has a field for an email, password, cookie, token, site, push
// token, installId or HA user id.

/// `GET /v1/brain`.
public struct BrainInfo: Codable, Sendable, Equatable, WireBody {
    public let version: String
    public let role: BrainRole
    public let maxAccounts: Int
    /// How many accounts this instance holds.
    public let accounts: Int
    public let gate: GateStatus
    public let ipHold: IpHoldStatus

    public init(version: String, role: BrainRole, accounts: Int, gate: GateStatus, ipHold: IpHold?) {
        self.version = version
        self.role = role
        maxAccounts = role.maxAccounts
        self.accounts = accounts
        self.gate = gate
        self.ipHold = IpHoldStatus(ipHold)
    }
}

/// `GET /v1/accounts`.
public struct AccountList: Codable, Sendable, Equatable, WireBody {
    public let accounts: [AccountSummary]

    public init(accounts: [AccountSummary]) { self.accounts = accounts }
}

/// One account as the admin views see it: `GET /v1/accounts` items and `POST /v1/accounts`' 201.
public struct AccountSummary: Codable, Sendable, Equatable {
    public let id: AccountId
    public let nickname: String
    public let test: Bool
    public let state: AccountState
    public let phones: [AccountPhone]
    public let status: AccountStatus
    public let counts: AccountCounts
    public let lastSeenAt: Date?

    public init(id: AccountId, nickname: String, test: Bool, state: AccountState, phones: [AccountPhone],
                status: AccountStatus, counts: AccountCounts, lastSeenAt: Date?) {
        self.id = id
        self.nickname = nickname
        self.test = test
        self.state = state
        self.phones = phones
        self.status = status
        self.counts = counts
        self.lastSeenAt = lastSeenAt
    }

    /// From the stored record: the bindings become phones without their installId or HA user;
    /// `phoneId` gives each its opaque id (`PhoneIds`), never the installId.
    public init(record: AccountRecord, status: AccountStatus, counts: AccountCounts,
                phoneId: (UUID) -> String) {
        self.init(id: record.id, nickname: record.nickname, test: record.test, state: record.state,
                  phones: record.bindings.map { AccountPhone(binding: $0, id: phoneId($0.installId)) },
                  status: status, counts: counts, lastSeenAt: record.lastSeenAt)
    }

    private enum CodingKeys: String, CodingKey {
        case id, nickname, test, state, phones, status, counts, lastSeenAt
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(nickname, forKey: .nickname)
        try c.encode(test, forKey: .test)
        try c.encode(state, forKey: .state)
        try c.encode(phones, forKey: .phones)
        try c.encode(status, forKey: .status)
        try c.encode(counts, forKey: .counts)
        try c.encodeExplicitly(lastSeenAt, forKey: .lastSeenAt)
    }
}

/// A bound phone, as shown: never its installId or HA user. `id` is opaque and stable (12
/// Crockford base32 characters of an HMAC of the installId under a per-brain key): the admin's
/// `DELETE /v1/accounts/{id}/phones/{phoneId}` names it.
public struct AccountPhone: Codable, Sendable, Equatable {
    public let id: String
    public let deviceModel: String?
    public let appVersion: String?
    public let boundAt: Date

    public init(id: String, deviceModel: String?, appVersion: String?, boundAt: Date) {
        self.id = id
        self.deviceModel = deviceModel
        self.appVersion = appVersion
        self.boundAt = boundAt
    }

    public init(binding: InstallBinding, id: String) {
        self.init(id: id, deviceModel: binding.deviceModel, appVersion: binding.appVersion, boundAt: binding.boundAt)
    }

    private enum CodingKeys: String, CodingKey { case id, deviceModel, appVersion, boundAt }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeExplicitly(deviceModel, forKey: .deviceModel)
        try c.encodeExplicitly(appVersion, forKey: .appVersion)
        try c.encode(boundAt, forKey: .boundAt)
    }
}

/// The account's runtime at a glance. `health` is null before the account's sign-in machine loads.
/// `dormant`: no phone has called for 7 days and there is no run, so the brain makes no
/// background ChargePoint call for it until a phone calls again (spec §4).
public struct AccountStatus: Codable, Sendable, Equatable {
    public let health: SignInHealth?
    public let inLine: Bool
    public let charging: Bool
    public let autoOn: Bool
    public let watchOnly: Bool
    public let dormant: Bool
    /// F-83/F-83a (QA-32): the brain would act on this account's offers and holds now (the same
    /// predicate as Auto's steps, `autoWouldActSkip`) AND its lease is set and in the future.
    /// Android defers to it while true.
    public let autoOwner: Bool
    /// Until when the brain vouches for itself with no further read: its next planned map read +
    /// 60 s, renewed on each usable read. Null at once whenever it would not act. On the wire in
    /// UTC with a "Z" (`yyyy-MM-ddTHH:mm:ssZ`).
    public let autoLeaseUntil: Date?
    /// The first 16 hex of SHA-256("hearth-cp-account:v1:" + the ChargePoint userId): a pseudonym
    /// to match the account on Android, NOT a privacy boundary (a numeric userId can be brute-forced
    /// from it; only the owner's HA users can read it). Never the userId or the email. Null with no
    /// session.
    public let cpAccountKey: String?

    public init(health: SignInHealth?, inLine: Bool, charging: Bool, autoOn: Bool, watchOnly: Bool,
                dormant: Bool, autoOwner: Bool = false, autoLeaseUntil: Date? = nil, cpAccountKey: String? = nil) {
        self.health = health
        self.inLine = inLine
        self.charging = charging
        self.autoOn = autoOn
        self.watchOnly = watchOnly
        self.dormant = dormant
        self.autoOwner = autoOwner
        self.autoLeaseUntil = autoLeaseUntil
        self.cpAccountKey = cpAccountKey
    }

    private enum CodingKeys: String, CodingKey {
        case health, inLine, charging, autoOn, watchOnly, dormant, autoOwner, autoLeaseUntil, cpAccountKey
    }

    /// A status from before 0.3.35 has none of the F-83 fields: not the owner, no lease, no key.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        health = try c.decodeIfPresent(SignInHealth.self, forKey: .health)
        inLine = try c.decode(Bool.self, forKey: .inLine)
        charging = try c.decode(Bool.self, forKey: .charging)
        autoOn = try c.decode(Bool.self, forKey: .autoOn)
        watchOnly = try c.decode(Bool.self, forKey: .watchOnly)
        dormant = try c.decode(Bool.self, forKey: .dormant)
        autoOwner = try c.decodeIfPresent(Bool.self, forKey: .autoOwner) ?? false
        autoLeaseUntil = try c.decodeIfPresent(String.self, forKey: .autoLeaseUntil).flatMap(AutoLeasePolicy.fromWire)
        cpAccountKey = try c.decodeIfPresent(String.self, forKey: .cpAccountKey)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeExplicitly(health, forKey: .health)
        try c.encode(inLine, forKey: .inLine)
        try c.encode(charging, forKey: .charging)
        try c.encode(autoOn, forKey: .autoOn)
        try c.encode(watchOnly, forKey: .watchOnly)
        try c.encode(dormant, forKey: .dormant)
        try c.encode(autoOwner, forKey: .autoOwner)
        try c.encodeExplicitly(autoLeaseUntil.map(AutoLeasePolicy.wireTime), forKey: .autoLeaseUntil)
        try c.encodeExplicitly(cpAccountKey, forKey: .cpAccountKey)
    }
}

/// `counts`: today and the last 7 days.
public struct AccountCounts: Codable, Sendable, Equatable {
    public let today: AccountCountTotals
    public let week: AccountCountTotals

    public init(today: AccountCountTotals, week: AccountCountTotals) {
        self.today = today
        self.week = week
    }
}

public struct AccountCountTotals: Codable, Sendable, Equatable {
    public let requests: Int
    public let failed: Int
    public let dropped: Int
    public let signIns: Int

    public init(requests: Int, failed: Int, dropped: Int, signIns: Int) {
        self.requests = requests
        self.failed = failed
        self.dropped = dropped
        self.signIns = signIns
    }
}

/// An account as a phone may see it while linking: its id and nickname only.
public struct PhoneLinkAccount: Codable, Sendable, Equatable {
    public let id: AccountId
    public let nickname: String

    public init(id: AccountId, nickname: String) {
        self.id = id
        self.nickname = nickname
    }
}

/// `GET /v1/phone/link`: this install's account, or the unbound accounts and whether one can be
/// created. The wire always carries all four keys, `{bound, account, accounts, canCreate}` (`account`
/// is required even when null); a body
/// whose `bound` disagrees with `account` does not decode.
public enum PhoneLink: Codable, Sendable, Equatable, WireBody {
    case bound(PhoneLinkAccount)
    case unbound(accounts: [PhoneLinkAccount], canCreate: Bool)

    private enum CodingKeys: String, CodingKey { case bound, account, accounts, canCreate }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let bound = try c.decode(Bool.self, forKey: .bound)
        // The key is required even when its value is null.
        guard c.contains(.account) else {
            throw DecodingError.keyNotFound(CodingKeys.account, .init(codingPath: c.codingPath,
                                                                      debugDescription: "account is required"))
        }
        let account = try c.decodeIfPresent(PhoneLinkAccount.self, forKey: .account)
        let accounts = try c.decode([PhoneLinkAccount].self, forKey: .accounts)
        let canCreate = try c.decode(Bool.self, forKey: .canCreate)
        switch (bound, account) {
        case let (true, account?) where accounts.isEmpty && !canCreate:
            self = .bound(account)
        case (false, nil):
            self = .unbound(accounts: accounts, canCreate: canCreate)
        default:
            throw DecodingError.dataCorruptedError(forKey: .bound, in: c,
                                                   debugDescription: "bound disagrees with account")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .bound(account):
            try c.encode(true, forKey: .bound)
            try c.encode(account, forKey: .account)
            try c.encode([PhoneLinkAccount](), forKey: .accounts)
            try c.encode(false, forKey: .canCreate)
        case let .unbound(accounts, canCreate):
            try c.encode(false, forKey: .bound)
            try c.encodeNil(forKey: .account)
            try c.encode(accounts, forKey: .accounts)
            try c.encode(canCreate, forKey: .canCreate)
        }
    }
}

/// The 0.3 refusals, `{"error": code}`.
public enum BrainErrorCode: String, Codable, Sendable, CaseIterable {
    /// 409: this install (or, for the legacy routes, any install) has no account.
    case notBound = "not-bound"
    /// 501, from the integration: the brain answered 404 on `/v1/phone/*` (0.2.x).
    case brainTooOld = "brain-too-old"
    /// 409: `POST /v1/phone/link` picked an account another install is bound to.
    case accountBound = "account-bound"
    /// 409, from the integration: the email is saved in the other instance.
    case accountInOtherInstance = "account-in-other-instance"
    /// 409: the instance already holds `maxAccounts`.
    case accountsFull = "accounts-full"
    /// 404: no account has this id.
    case unknownAccount = "unknown-account"
    /// 423: the account is paused.
    case paused
}

public struct BrainErrorReply: Codable, Sendable, Equatable, WireBody {
    public let error: BrainErrorCode

    public init(_ error: BrainErrorCode) { self.error = error }
}
