import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// The phone's control of its own Hearth Brain account (spec §6–§7), all through Home Assistant's
// `/api/hearth_brain/{instance}/phone/…` (`HaBrainEndpoint`), with this install's id in
// `X-Hearth-Install`: link (create "Main", or pick an unbound account), the ChargePoint sign-in
// (save, forget), settings and the location search. None has a legacy route: on a 0.2 brain the
// link is `.brainTooOld` and the page keeps today's look. The ChargePoint password goes out in
// the one POST and nowhere else: never logged, never in an error line, never kept.

/// One account the brain offers this install to link to.
public struct HaBrainLinkAccount: Sendable, Equatable, Identifiable {
    public let id: String
    public let nickname: String

    public init(id: String, nickname: String) { self.id = id; self.nickname = nickname }
}

/// `GET /v1/phone/link`, as the phone reads it.
public enum HaBrainLink: Sendable, Equatable {
    /// This install is bound to one account.
    case bound(accountId: String, nickname: String)
    /// Not linked yet: the unbound accounts it may pick, and whether it may create one.
    case unbound(accounts: [HaBrainLinkAccount], canCreate: Bool)
    /// A brain (or integration) from before the phone routes: today's behaviour.
    case brainTooOld

    private struct Wire: Decodable {
        let bound: Bool
        let account: Item?
        let accounts: [Item]
        let canCreate: Bool
    }

    private struct Item: Decodable {
        let id: String
        let nickname: String
    }

    /// Reads Task 0's 4-key reply (`{bound, account, accounts, canCreate}`); nil for one that
    /// contradicts itself (bound with no account, or unbound with one) or names a malformed id.
    public init?(json: Data) {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: json),
              (wire.account.map { [$0] } ?? []).allSatisfy({ HaBrainAccountId.isValid($0.id) }),
              wire.accounts.allSatisfy({ HaBrainAccountId.isValid($0.id) }) else { return nil }
        switch (wire.bound, wire.account) {
        case (true, let account?): self = .bound(accountId: account.id, nickname: account.nickname)
        case (false, nil):
            self = .unbound(accounts: wire.accounts.map { HaBrainLinkAccount(id: $0.id, nickname: $0.nickname) },
                            canCreate: wire.canCreate)
        default: return nil
        }
    }
}

/// The brain's account id shape: `acc_` and 8 Crockford base32 capitals (brain `AccountId`).
enum HaBrainAccountId {
    static let prefix = "acc_"
    static let length = 8
    static let alphabet = Set("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func isValid(_ text: String) -> Bool {
        guard text.hasPrefix(prefix) else { return false }
        let body = text.dropFirst(prefix.count)
        return body.count == length && body.allSatisfy(alphabet.contains)
    }
}

/// A change to the account's settings (`PUT …/phone/settings`): any of location, accept mode,
/// alerts and the excluded chargers. Watch-only is never a setting: it changes only by its commands
/// (ruling T0-3, M7).
public struct CpBrainSettingsPatch: Sendable, Equatable {
    public enum Location: Sendable, Equatable {
        /// No place: the brain forgets the saved one.
        case clear
        /// A site the brain's own search offered (`CpBrainLocation.id`).
        case offered(id: String)
    }

    /// The alerts the brain has, in its order (brain `AlertsChange.names`).
    public static let alertNames = ["offer", "accepted", "snoozed", "second", "move"]

    /// The most chargers the brain excludes (brain `ExcludedChargers.maximum`, 0.3.6).
    public static let maxExcludedChargers = 20

    public var location: Location?
    public var acceptMode: CpAcceptMode?
    public var alerts: [String: Bool]?
    /// The whole list of the saved site's chargers a join leaves out and Auto never accepts
    /// (device ids, brain 0.3.6); empty excludes none.
    public var excludedChargers: [Int64]?
    /// "Avoid shared chargers" (brain 0.3.9): a join also leaves out the shared chargers, less
    /// `includeShared`, and Auto never accepts one.
    public var avoidShared: Bool?
    /// The whole list of shared chargers the owner switched back on (device ids, brain 0.3.9).
    public var includeShared: [Int64]?
    /// "Full speed only" under Accept offers (brain 0.3.9): Auto snoozes an offer on a shared
    /// charger whose other port is in use, while snoozes are left.
    public var fullSpeedOnly: Bool?

    public init(location: Location? = nil, acceptMode: CpAcceptMode? = nil, alerts: [String: Bool]? = nil,
                excludedChargers: [Int64]? = nil, avoidShared: Bool? = nil, includeShared: [Int64]? = nil,
                fullSpeedOnly: Bool? = nil) {
        self.location = location; self.acceptMode = acceptMode; self.alerts = alerts
        self.excludedChargers = excludedChargers
        self.avoidShared = avoidShared; self.includeShared = includeShared; self.fullSpeedOnly = fullSpeedOnly
    }

    /// The most shared chargers the brain keeps switched back on (brain `LocationPolicy.maxChargers`).
    public static let maxIncludedShared = 250

    /// The body, keys sorted; a part left nil is left out (unchanged). Throws for an empty change,
    /// an alert the brain does not have, a location id it never hands out, or an excluded list the
    /// brain would refuse (more than 20, or an id that is not a positive whole number).
    public func body() throws -> Data {
        var payload: [String: Any] = [:]
        switch location {
        case .clear?: payload["location"] = NSNull()
        case .offered(let id)?:
            guard CpBrainLocation.isId(id) else { throw HaError(HaBrainText.unknownLocation) }
            payload["location"] = ["id": id]
        case nil: break
        }
        if let acceptMode { payload["acceptMode"] = acceptMode.rawValue }
        if let alerts {
            guard !alerts.isEmpty, Set(alerts.keys).isSubset(of: Self.alertNames) else {
                throw HaError(HaBrainText.commandRefused)
            }
            payload["alerts"] = alerts
        }
        if let excludedChargers {
            let ids = Array(Set(excludedChargers)).sorted()
            guard ids.count <= Self.maxExcludedChargers else { throw HaError(HaBrainText.tooManyExcluded) }
            guard ids.allSatisfy({ $0 > 0 }) else { throw HaError(HaBrainText.commandRefused) }
            payload["excludedChargers"] = ids.map { NSNumber(value: $0) }
        }
        if let avoidShared { payload["avoidShared"] = avoidShared }
        if let fullSpeedOnly { payload["fullSpeedOnly"] = fullSpeedOnly }
        if let includeShared {
            let ids = Array(Set(includeShared)).sorted()
            guard ids.count <= Self.maxIncludedShared, ids.allSatisfy({ $0 > 0 }) else {
                throw HaError(HaBrainText.commandRefused)
            }
            payload["includeShared"] = ids.map { NSNumber(value: $0) }
        }
        guard !payload.isEmpty else { throw HaError(HaBrainText.commandRefused) }
        return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }
}

/// One site the brain's search offered (`GET …/phone/locations`): what the owner picks from.
public struct CpBrainLocation: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let address: String
    public let chargers: Int

    public init(id: String, name: String, address: String, chargers: Int) {
        self.id = id; self.name = name; self.address = address; self.chargers = chargers
    }

    static let idPrefix = "loc-"
    static let idHexDigits = 16

    /// The shape of an id the brain hands out (brain `LocationPolicy.isID`).
    static func isId(_ text: String) -> Bool {
        guard text.hasPrefix(idPrefix) else { return false }
        let digits = text.dropFirst(idPrefix.count)
        return digits.count == idHexDigits && digits.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// The reply's sites, skipping any the phone can't read (or would not be able to save).
    static func list(_ data: Data) -> [CpBrainLocation]? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let sites = object["locations"] as? [[String: Any]] else { return nil }
        return sites.compactMap { site in
            guard let id = site["id"] as? String, isId(id), let name = site["name"] as? String else { return nil }
            let chargers = (site["chargers"] as? NSNumber).flatMap { $0.isJSONBoolean ? nil : $0.intValue } ?? 0
            return CpBrainLocation(id: id, name: name, address: site["address"] as? String ?? "", chargers: chargers)
        }
    }
}

/// The ChargePoint sign-in on its way to the brain. Its description, debug description and
/// mirror hide both values, so no print, log or dump can show them.
public struct HaBrainCredentials: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// The brain's password rule (brain `APIInput.passwordLength`).
    static let passwordLength = 1...256

    let email: String
    let password: String

    /// The email is trimmed; the password is kept exactly as typed.
    public init(email: String, password: String) {
        self.email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        self.password = password
    }

    public var description: String { "HaBrainCredentials(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }

    /// Only a sign-in the brain could take is sent.
    var isSendable: Bool {
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty
            && !email.contains(where: \.isWhitespace) && Self.passwordLength.contains(password.count)
    }

    func body() throws -> Data {
        try JSONSerialization.data(withJSONObject: ["email": email, "password": password], options: [.sortedKeys])
    }

    /// A refusal line that carries neither value; one that does (an echo) is the plain line.
    func safeLine(_ line: String) -> String {
        let lowered = line.lowercased()
        guard !lowered.contains(email.lowercased()), !line.contains(password) else { return HaBrainText.signInRefused }
        return line
    }
}

extension HaBrainText {
    /// The brain refused the sign-in without a line the phone may show.
    public static let signInRefused = "Hearth Brain couldn’t save that sign-in — check it and try again"
    /// A nickname the brain would refuse (1 to 40 characters).
    public static let badNickname = "Name the account in 1 to 40 characters"
}

extension HaBrainPath {
    /// The longest account nickname the brain takes (brain `AccountCreateRequest.nicknameLength`).
    static let nicknameLength = 1...40

    /// A coordinate as the brain's rule takes it: plain decimal, 6 places (about 10 cm), never an
    /// exponent, always a `.`.
    static func coordinate(_ value: Double) -> String { String(format: "%.6f", value) }
}

extension HaClient {
    /// This install's link: bound, or the accounts it may pick and whether it may create one;
    /// `.brainTooOld` on a brain or integration from before the phone routes.
    public func brainLink(_ instance: HaBrainInstance, install: String) async throws -> HaBrainLink {
        let (data, code) = try await accountSend("GET", .link, body: nil, instance: instance, install: install)
        if Self.isPhoneRouteMissing(code, data) { return .brainTooOld }
        guard (200..<300).contains(code) else { throw Self.accountFailure(code, data) }
        guard let link = HaBrainLink(json: data) else { throw HaError(HaBrainText.brainError, code: code) }
        HaContactStore.recordContact(Date())
        return link
    }

    /// Creates an account (the phone's is "Main") and binds this install to it.
    public func brainLinkCreate(_ instance: HaBrainInstance, install: String, nickname: String, model: String,
                                appVersion: String) async throws {
        let name = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard HaBrainPath.nicknameLength.contains(name.count) else { throw HaError(HaBrainText.badNickname) }
        try await link(["create": ["nickname": name]], instance: instance, install: install, model: model,
                       appVersion: appVersion)
    }

    /// Binds this install to an unbound account the link offered.
    public func brainLinkPick(_ instance: HaBrainInstance, install: String, accountId: String, model: String,
                              appVersion: String) async throws {
        guard HaBrainAccountId.isValid(accountId) else { throw HaError(HaBrainText.commandRefused) }
        try await link(["accountId": accountId], instance: instance, install: install, model: model,
                       appVersion: appVersion)
    }

    private func link(_ choice: [String: Any], instance: HaBrainInstance, install: String, model: String,
                      appVersion: String) async throws {
        let payload = choice.merging(["deviceModel": model, "appVersion": appVersion]) { first, _ in first }
        let body = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        let (data, code) = try await accountSend("POST", .link, body: body, instance: instance, install: install)
        guard (200..<300).contains(code) else { throw Self.accountFailure(code, data) }
        HaContactStore.recordContact(Date())
    }

    /// Saves the account's ChargePoint sign-in in the brain (it seals it there). The password is
    /// in this one request body only; no error line carries it or the email.
    public func brainSaveCredentials(_ instance: HaBrainInstance, install: String, email: String,
                                     password: String) async throws {
        let credentials = HaBrainCredentials(email: email, password: password)
        guard credentials.isSendable else { throw HaError(HaBrainText.signInRefused) }
        let (data, code) = try await accountSend("POST", .credentials, body: try credentials.body(), instance: instance,
                                                 install: install)
        guard (200..<300).contains(code) else {
            // The brain's rule text (400) or its pacing (429) is never shown for a sign-in: the
            // plain line only. The 409 words and the outages keep their own lines.
            if code == 400 || code == 429 { throw HaError(HaBrainText.signInRefused, code: code) }
            let failure = Self.accountFailure(code, data)
            throw HaError(credentials.safeLine(failure.message), code: failure.code)
        }
        HaContactStore.recordContact(Date())
    }

    /// Forgets the account's ChargePoint sign-in in the brain.
    public func brainForgetCredentials(_ instance: HaBrainInstance, install: String) async throws {
        let (data, code) = try await accountSend("DELETE", .credentials, body: nil, instance: instance, install: install)
        guard (200..<300).contains(code) else { throw Self.accountFailure(code, data) }
        HaContactStore.recordContact(Date())
    }

    /// Changes the account's settings (never watch-only: `CpBrainSettingsPatch`).
    public func brainSettings(_ instance: HaBrainInstance, install: String, _ patch: CpBrainSettingsPatch) async throws {
        let (data, code) = try await accountSend("PUT", .settings, body: try patch.body(), instance: instance,
                                                 install: install)
        guard (200..<300).contains(code) else { throw Self.accountFailure(code, data) }
        HaContactStore.recordContact(Date())
    }

    /// The ChargePoint sites near a point, from the brain's own search (the biggest first).
    public func brainLocations(_ instance: HaBrainInstance, install: String, lat: Double,
                               lon: Double) async throws -> [CpBrainLocation] {
        guard lat.isFinite, lon.isFinite, (-90...90).contains(lat), (-180...180).contains(lon) else {
            throw HaError(HaBrainText.commandRefused)
        }
        let query = "?lat=\(HaBrainPath.coordinate(lat))&lon=\(HaBrainPath.coordinate(lon))"
        let (data, code) = try await accountSend("GET", .locations, query: query, body: nil, instance: instance,
                                                 install: install)
        guard (200..<300).contains(code) else { throw Self.accountFailure(code, data) }
        guard let sites = CpBrainLocation.list(data) else { throw HaError(HaBrainText.brainError, code: code) }
        HaContactStore.recordContact(Date())
        return sites
    }

    /// An account call: only with a valid install id, only on the phone route.
    func accountSend(_ method: String, _ endpoint: HaBrainEndpoint, query: String = "", body: Data?,
                             instance: HaBrainInstance, install: String) async throws -> (Data, Int) {
        guard HaBrainPath.install(install) != nil else { throw HaError(HaBrainText.noInstall) }
        return try await brainSend(method, endpoint, query: query, body: body, instance: instance, install: install)
    }

    /// The owner line for a refused account call: the brain's 0.3 words, then the brain's own
    /// rule for a 400 or 429, then the shared outage lines.
    static func accountFailure(_ code: Int, _ data: Data) -> HaError {
        let reason = brainReason(data)
        let words: [String: String] = [
            HaBrainReason.accountBound: HaBrainText.accountBound,
            HaBrainReason.accountsFull: HaBrainText.accountsFull,
            HaBrainReason.accountInOtherInstance: HaBrainText.accountInOtherInstance,
            HaBrainReason.duplicateEmail: HaBrainText.duplicateEmail,
            HaBrainReason.unknownLocation: HaBrainText.unknownLocation,
            HaBrainReason.runActive: HaBrainText.runActive,
            HaBrainReason.unknownCharger: HaBrainText.unknownCharger,
            HaBrainReason.noLocation: HaBrainText.noStationsLocation,
        ]
        if code == 409, let reason, let line = words[reason] { return HaError(line, code: code) }
        if code == 404, reason == HaBrainReason.unknownAccount { return HaError(HaBrainText.accountGone, code: code) }
        // Each names what to update: a plain 404 is Home Assistant's (the integration has no such
        // route), the integration's 501 `brain-too-old` is the add-on's.
        if code == 404, reason == nil { return HaError(HaBrainText.integrationTooOld, code: code) }
        if code == 501, reason == HaBrainPath.tooOldReason { return HaError(HaBrainText.addOnTooOld, code: code) }
        switch code {
        case 400, 429: return HaError(reason ?? HaBrainText.commandRefused, code: code)
        case 502 where reason == "chargepoint unavailable": return HaError(HaBrainText.chargePointUnavailable, code: code)
        default: return brainFailure(code, data)
        }
    }
}
