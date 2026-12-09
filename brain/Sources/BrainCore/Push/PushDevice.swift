import Foundation

/// Which APNs a phone's tokens belong to, as the phone reports it: a Debug build's are sandbox;
/// TestFlight's and the App Store's are production. The brain never guesses.
public enum PushEnvironment: String, Codable, Sendable, CaseIterable {
    case sandbox, production
}

/// One phone's push tokens, from its last registration (`POST /v1/push/register`). Every token is
/// a secret: kept only in `/data/push-tokens.json` (0600, backup-excluded), registered with the
/// `SecretRegistry`, and never put in run.json, an event, the snapshot or a log line.
public struct PushDevice: Codable, Sendable, Equatable {
    /// The phone's install id (a random lowercase UUID): what a command's `deviceId` names.
    public let deviceId: String
    public let environment: PushEnvironment
    /// The phone's Home Assistant account scope. A pushed Live Activity's keys carry it
    /// (`CpBrainKeyOrigin`), so the phone takes them as its own card's.
    public let scope: String
    /// For alert pushes (`registerForRemoteNotifications`).
    public let alertToken: String?
    /// For starting the Live Activity by push (`pushToStartTokenUpdates`).
    public let pushToStartToken: String?
    /// The update token of each Live Activity showing on the phone (`pushTokenUpdates`).
    public let activityTokens: [String]
    public let registeredAt: Date

    public init(deviceId: String, environment: PushEnvironment, scope: String, alertToken: String?,
                pushToStartToken: String?, activityTokens: [String], registeredAt: Date) {
        self.deviceId = deviceId
        self.environment = environment
        self.scope = scope
        self.alertToken = alertToken
        self.pushToStartToken = pushToStartToken
        self.activityTokens = activityTokens
        self.registeredAt = registeredAt
    }

    /// Every token it holds.
    var tokens: [String] { [alertToken, pushToStartToken].compactMap { $0 } + activityTokens }

    var hasNoTokens: Bool { tokens.isEmpty }

    /// How a log line or event names it: never the whole id (spec §5.7).
    public var label: String { Self.label(deviceId) }

    static func label(_ deviceId: String) -> String { "iPhone (…\(deviceId.suffix(4)))" }

    /// The same device without `token` (APNs said it is no longer valid).
    func dropping(_ token: String) -> PushDevice {
        PushDevice(deviceId: deviceId, environment: environment, scope: scope,
                   alertToken: alertToken == token ? nil : alertToken,
                   pushToStartToken: pushToStartToken == token ? nil : pushToStartToken,
                   activityTokens: activityTokens.filter { $0 != token }, registeredAt: registeredAt)
    }
}

/// The registered phones, oldest registration first. A value: each change returns a new book.
struct PushBook: Sendable, Equatable {
    /// More than this many phones is not the owner's household; the oldest registration goes.
    static let maxDevices = 4

    private(set) var devices: [PushDevice] = []

    init(devices: [PushDevice] = []) { self.devices = devices }

    /// The book as the file keeps it, in its order (first registration first).
    init(loaded: [PushDevice]) {
        devices = Array(loaded.filter { !$0.hasNoTokens }.suffix(Self.maxDevices))
    }

    /// `device` replaces that phone's tokens as a whole (a registration is the phone's whole push
    /// state); one with no tokens at all forgets the phone.
    /// A token now registered by `device` leaves any other phone that held it (a reinstall gets a
    /// new install id but can keep its alert token), so no phone hears twice. A phone registering
    /// again keeps its place and its first registration time: opening Hearth again does not make
    /// it "newer" than a phone that first registered after it.
    func registering(_ device: PushDevice) -> PushBook {
        let first = self.device(device.deviceId)?.registeredAt ?? device.registeredAt
        let kept = PushDevice(deviceId: device.deviceId, environment: device.environment, scope: device.scope,
                              alertToken: device.alertToken, pushToStartToken: device.pushToStartToken,
                              activityTokens: device.activityTokens, registeredAt: first)
        let next = devices.compactMap { other -> PushDevice? in
            if other.deviceId == device.deviceId { return device.hasNoTokens ? nil : kept }
            let cleared = device.tokens.reduce(other) { $0.dropping($1) }
            return cleared.hasNoTokens ? nil : cleared
        }
        let added = next.contains { $0.deviceId == device.deviceId } || device.hasNoTokens ? next : next + [kept]
        return PushBook(devices: Array(added.suffix(Self.maxDevices)))
    }

    func device(_ id: String?) -> PushDevice? {
        guard let id else { return nil }
        return devices.first { $0.deviceId == id }
    }

    /// The phone that first registered last: where a run started off the phone is told.
    var newest: PushDevice? { devices.last }

    /// The book without `token`, and the device that held it.
    func dropping(_ token: String) -> (book: PushBook, device: PushDevice?) {
        guard let holder = devices.first(where: { $0.tokens.contains(token) }) else { return (self, nil) }
        let kept = devices.map { $0.deviceId == holder.deviceId ? $0.dropping(token) : $0 }.filter { !$0.hasNoTokens }
        return (PushBook(devices: kept), holder)
    }

    var allTokens: [String] { devices.flatMap(\.tokens) }
}

/// `/data/push-tokens.json`.
struct PushTokenFile: Codable {
    static let currentVersion = 1

    let devices: [PushDevice]

    init(devices: [PushDevice]) { self.devices = devices }

    private enum CodingKeys: String, CodingKey { case version, devices }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try KeptFileVersion.check(c.decode(Int.self, forKey: .version), current: Self.currentVersion)
        devices = try c.decode([PushDevice].self, forKey: .devices)
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .version)
        try c.encode(devices, forKey: .devices)
    }
}

/// What the snapshot says about pushes: whether the APNs key is set, and how many phones registered.
public struct PushStatus: Sendable, Equatable {
    public let configured: Bool
    public let devices: Int

    public init(configured: Bool, devices: Int) {
        self.configured = configured
        self.devices = devices
    }
}
