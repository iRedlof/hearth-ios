import Foundation

// The 0.3 request bodies (spec §6; plan Tasks 3, 4 and 7). `Tests/Fixtures/wire-0.3/request-*.json`
// holds one exact body for each.
//
// These DTOs are the one validator: the 0.3 routes decode every body with `T.decoded(from:)`
// (`BrainJSON.decoder()`, the strict date rule) and apply no rule of their own. Each DTO applies
// today's `APIInput` rule for its body, in the same order, with the same message:
// - a `WireBodyRefusal` is a 400 with its `message` (its `note`, when set, is the logged note);
// - any other error (not JSON, not an object) is a 400 "The body must be a JSON object". The
//   decoder's own text is never echoed or logged: it may quote the body.
// The route still caps the body at `BrainAPIPolicy.maxBodyBytes` before decoding.
//
// Unlike the replies, an optional a body does not change is left out, never `null`: in `PATCH
// /v1/accounts/{id}` and `PUT …/settings`, absent means "unchanged".

/// `POST /v1/phone/link`: link this install (`X-Hearth-Install`) to an account, by picking an
/// unbound one (`{accountId}`) or creating one (`{create:{nickname}}`), never both.
public struct PhoneLinkRequest: Codable, Sendable, Equatable, WireBody {
    public enum Choice: Sendable, Equatable {
        case pick(AccountId)
        case create(nickname: String)
    }

    public static let choiceRule = "Name exactly one of accountId and create"
    public static let accountIdRule = "accountId must be acc_ and 8 characters"
    public static let deviceRule = "deviceModel and appVersion must be 1 to 64 characters, with no control characters"
    static let deviceLength = 1...64

    public let choice: Choice
    public let deviceModel: String
    public let appVersion: String

    public init(choice: Choice, deviceModel: String, appVersion: String) {
        self.choice = choice
        self.deviceModel = deviceModel
        self.appVersion = appVersion
    }

    private enum CodingKeys: String, CodingKey { case accountId, create, deviceModel, appVersion }
    private enum CreateKeys: String, CodingKey { case nickname }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard c.contains(.accountId) != c.contains(.create) else { throw WireBodyRefusal(Self.choiceRule) }
        if c.contains(.accountId) {
            guard let id = c.lenient(String.self, .accountId).flatMap(AccountId.init(rawValue:)) else {
                throw WireBodyRefusal(Self.accountIdRule)
            }
            choice = .pick(id)
        } else {
            // `try?`: a `create` that is not an object breaks the nickname rule.
            let create = try? c.nestedContainer(keyedBy: CreateKeys.self, forKey: .create)
            guard let nickname = create?.lenient(String.self, .nickname).flatMap(AccountCreateRequest.nickname) else {
                throw WireBodyRefusal(AccountCreateRequest.nicknameRule)
            }
            choice = .create(nickname: nickname)
        }
        guard let model = c.lenient(String.self, .deviceModel).flatMap({ wireTrimmedText($0, length: Self.deviceLength) }),
              let version = c.lenient(String.self, .appVersion).flatMap({ wireTrimmedText($0, length: Self.deviceLength) })
        else { throw WireBodyRefusal(Self.deviceRule) }
        deviceModel = model
        appVersion = version
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch choice {
        case let .pick(id): try c.encode(id, forKey: .accountId)
        case let .create(nickname):
            var create = c.nestedContainer(keyedBy: CreateKeys.self, forKey: .create)
            try create.encode(nickname, forKey: .nickname)
        }
        try c.encode(deviceModel, forKey: .deviceModel)
        try c.encode(appVersion, forKey: .appVersion)
    }
}

/// `POST /v1/accounts`.
public struct AccountCreateRequest: Codable, Sendable, Equatable, WireBody {
    /// A nickname's accepted length in Characters (grapheme clusters, so an emoji is one), counted
    /// after trimming whitespace and newlines; here, in `PATCH` and in `create:{nickname}`.
    public static let nicknameLength = 1...40
    public static let nicknameRule = "nickname must be 1 to 40 characters, with no control characters"

    /// The trimmed nickname, or nil when it breaks `nicknameRule`.
    public static func nickname(_ raw: String) -> String? {
        wireTrimmedText(raw, length: nicknameLength)
    }

    public let nickname: String

    public init(nickname: String) { self.nickname = nickname }

    private enum CodingKeys: String, CodingKey { case nickname }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let nickname = c.lenient(String.self, .nickname).flatMap(Self.nickname) else {
            throw WireBodyRefusal(Self.nicknameRule)
        }
        self.nickname = nickname
    }
}

/// `PATCH /v1/accounts/{id}`: a key left out is unchanged; one of them must be named.
public struct AccountPatchRequest: Codable, Sendable, Equatable, WireBody {
    public static let nothingToChange = "Name nickname or paused to change"
    public static let unknownKey = "Only nickname and paused can be changed"
    public static let pausedRule = "paused must be true or false"

    public let nickname: String?
    public let paused: Bool?

    public init(nickname: String?, paused: Bool?) {
        self.nickname = nickname
        self.paused = paused
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case nickname, paused }

    public init(from decoder: any Decoder) throws {
        let named = Set(try decoder.container(keyedBy: WireAnyKey.self).allKeys.map(\.stringValue))
        guard named.isSubset(of: CodingKeys.allCases.map(\.stringValue)) else { throw WireBodyRefusal(Self.unknownKey) }
        guard !named.isEmpty else { throw WireBodyRefusal(Self.nothingToChange) }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if c.contains(.nickname) {
            guard let nickname = c.lenient(String.self, .nickname).flatMap(AccountCreateRequest.nickname) else {
                throw WireBodyRefusal(AccountCreateRequest.nicknameRule)
            }
            self.nickname = nickname
        } else {
            nickname = nil
        }
        if c.contains(.paused) {
            guard let paused = c.lenient(Bool.self, .paused) else { throw WireBodyRefusal(Self.pausedRule) }
            self.paused = paused
        } else {
            paused = nil
        }
    }
}

/// `POST …/credentials` (legacy, per account and phone): today's `{email, password}` and rules.
/// It never prints either value, so an interpolation or `dump` cannot log them.
public struct CredentialsRequest: Codable, Sendable, Equatable, WireBody, CustomStringConvertible,
    CustomDebugStringConvertible, CustomReflectable {
    public static let requiredRule = "email and password are required"
    public static let emailRule = "Enter a valid email address"
    public static let passwordRule = "The password must be 1 to 256 characters"

    public let email: String
    public let password: String

    public init(email: String, password: String) {
        self.email = email
        self.password = password
    }

    private enum CodingKeys: String, CodingKey { case email, password }

    /// As `APIInput.credentials`: both strings, the email trimmed and email-shaped, the password
    /// `APIInput.passwordLength` characters.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let rawEmail = c.lenient(String.self, .email), let password = c.lenient(String.self, .password) else {
            throw WireBodyRefusal(Self.requiredRule)
        }
        let email = rawEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard APIInput.isEmailShaped(email) else { throw WireBodyRefusal(Self.emailRule) }
        guard APIInput.passwordLength.contains(password.count) else { throw WireBodyRefusal(Self.passwordRule) }
        self.email = email
        self.password = password
    }

    public var description: String { "CredentialsRequest([redacted])" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}
