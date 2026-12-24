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
    /// For WidgetKit push updates (iOS 26's `WidgetPushHandler`): a `widgets` push reloads the
    /// phone's ChargePoint widget at once. nil on an older iOS, and in a file from before 0.3.2
    /// (left out when nil, so such a file reads and writes the same).
    public let widgetToken: String?
    /// The phone's first registration (a registration again keeps it).
    public let registeredAt: Date
    /// Its latest registration (since 0.2.8; a file from before has none, see `PushBook(loaded:at:)`).
    public let lastRegisteredAt: Date?
    /// When it last sent a brain command (since 0.2.8): the phone in the owner's hand.
    public let lastCommandAt: Date?
    /// When the phone started the newest of its activities, by the phone's clock (0.3.2): the first
    /// push to it must be later, as ActivityKit stamped that start. nil: not sent (an older app, an
    /// activity started by push).
    public let activityStartedAt: Date?

    public init(deviceId: String, environment: PushEnvironment, scope: String, alertToken: String?,
                pushToStartToken: String?, activityTokens: [String], widgetToken: String? = nil,
                registeredAt: Date, lastRegisteredAt: Date? = nil, lastCommandAt: Date? = nil,
                activityStartedAt: Date? = nil) {
        self.deviceId = deviceId
        self.environment = environment
        self.scope = scope
        self.alertToken = alertToken
        self.pushToStartToken = pushToStartToken
        self.activityTokens = activityTokens
        self.widgetToken = widgetToken
        self.registeredAt = registeredAt
        self.lastRegisteredAt = lastRegisteredAt
        self.lastCommandAt = lastCommandAt
        self.activityStartedAt = activityStartedAt
    }

    /// Every token it holds.
    var tokens: [String] {
        [alertToken, pushToStartToken].compactMap { $0 } + activityTokens + [widgetToken].compactMap { $0 }
    }

    var hasNoTokens: Bool { tokens.isEmpty }

    /// When it last registered or sent a command.
    var lastSeenAt: Date { max(lastRegisteredAt ?? registeredAt, lastCommandAt ?? .distantPast) }

    /// When it last registered.
    var registrationTime: Date { lastRegisteredAt ?? registeredAt }

    /// How a log line or event names it: never the whole id (spec §5.7).
    public var label: String { Self.label(deviceId) }

    static func label(_ deviceId: String) -> String { "iPhone (…\(shortId(deviceId)))" }

    /// The last 4 of an install id: all the snapshot and the log ever show of it.
    static func shortId(_ deviceId: String) -> String { String(deviceId.suffix(4)) }

    /// The same device without `token` (APNs said it is no longer valid).
    func dropping(_ token: String) -> PushDevice {
        PushDevice(deviceId: deviceId, environment: environment, scope: scope,
                   alertToken: alertToken == token ? nil : alertToken,
                   pushToStartToken: pushToStartToken == token ? nil : pushToStartToken,
                   activityTokens: activityTokens.filter { $0 != token },
                   widgetToken: widgetToken == token ? nil : widgetToken, registeredAt: registeredAt,
                   lastRegisteredAt: lastRegisteredAt, lastCommandAt: lastCommandAt, activityStartedAt: activityStartedAt)
    }

    /// The same device with no time after `now` (a clock stepped back must not keep a phone, or
    /// show a time to come).
    func clamped(to now: Date) -> PushDevice {
        guard max(registeredAt, lastSeenAt) > now else { return self }
        return timed(registeredAt: min(registeredAt, now), lastRegisteredAt: lastRegisteredAt.map { min($0, now) },
                     lastCommandAt: lastCommandAt.map { min($0, now) })
    }

    /// The same tokens, with these times.
    func timed(registeredAt: Date, lastRegisteredAt: Date?, lastCommandAt: Date?) -> PushDevice {
        PushDevice(deviceId: deviceId, environment: environment, scope: scope, alertToken: alertToken,
                   pushToStartToken: pushToStartToken, activityTokens: activityTokens, widgetToken: widgetToken,
                   registeredAt: registeredAt, lastRegisteredAt: lastRegisteredAt, lastCommandAt: lastCommandAt,
                   activityStartedAt: activityStartedAt)
    }
}

/// A token field of a registration.
enum PushTokenField: String, Sendable, Hashable, CaseIterable {
    case alert, pushToStart, widget, activities

    /// The registration's key for it.
    var wireName: String {
        switch self {
        case .alert: "alertToken"
        case .pushToStart: "pushToStartToken"
        case .widget: "widgetToken"
        case .activities: "activityTokens"
        }
    }
}

/// How a registration merges with the phone's kept tokens (QA-47, 2026-12-17: a registration with
/// no push-to-start token erased the kept one, and the owner's widget Joins started no Live
/// Activity for 3 days). An alert, push-to-start or widget token the registration leaves out or
/// sends as null keeps the kept token; only a field named in `clears` is cleared. The activity
/// tokens are the phone's showing activities: a registration that sends the list, as a list or
/// as null (both read as "these, or none"), replaces them (an empty list means none is showing,
/// which the lost-activity restore reads); only one that leaves the key out keeps them. A
/// registration with no token at all still forgets the phone, and nothing is merged into a record
/// of another environment or scope (a Debug install replaced by TestFlight's over the top).
struct PushRegistrationMerge: Sendable, Equatable {
    var clears: Set<PushTokenField> = []
    var activitiesGiven = true

    /// The phone as kept: `incoming`'s tokens, with `before`'s for each field it leaves out.
    func merged(_ incoming: PushDevice, over before: PushDevice?) -> (device: PushDevice, kept: [PushTokenField]) {
        guard let before, !incoming.hasNoTokens, before.environment == incoming.environment,
              before.scope == incoming.scope else { return (incoming, []) }
        var kept: [PushTokenField] = []
        func pick(_ new: String?, _ old: String?, _ field: PushTokenField) -> String? {
            if let new { return new }
            guard let old, !clears.contains(field) else { return nil }
            kept.append(field)
            return old
        }
        let alert = pick(incoming.alertToken, before.alertToken, .alert)
        let start = pick(incoming.pushToStartToken, before.pushToStartToken, .pushToStart)
        let widget = pick(incoming.widgetToken, before.widgetToken, .widget)
        let keepActivities = !activitiesGiven && !clears.contains(.activities) && !before.activityTokens.isEmpty
        if keepActivities { kept.append(.activities) }
        let device = PushDevice(deviceId: incoming.deviceId, environment: incoming.environment, scope: incoming.scope,
                                alertToken: alert, pushToStartToken: start,
                                activityTokens: keepActivities ? before.activityTokens : incoming.activityTokens,
                                widgetToken: widget, registeredAt: incoming.registeredAt,
                                lastRegisteredAt: incoming.lastRegisteredAt, lastCommandAt: incoming.lastCommandAt,
                                activityStartedAt: keepActivities ? before.activityStartedAt : incoming.activityStartedAt)
        return (device, kept)
    }
}

/// The registered phones, oldest registration first. A value: each change returns a new book.
struct PushBook: Sendable, Equatable {
    /// More than this many phones is not the owner's household; the one seen least recently goes
    /// (never the run's phone, nor the one registering).
    static let maxDevices = 4
    /// A phone that has neither registered nor sent a command for this long is forgotten (a
    /// reinstall's old id, a phone sold, a test simulator): 30 days. Never the run's phone, and
    /// never the last phone left.
    static let staleAfter: TimeInterval = 30 * 24 * 60 * 60
    /// The latest commander's command time is written at most this often (memory has every one).
    static let commandWriteAfter: TimeInterval = 24 * 60 * 60

    private(set) var devices: [PushDevice] = []

    init(devices: [PushDevice] = []) { self.devices = devices }

    /// The book as the file keeps it, in its order (first registration first). A phone from a
    /// file written before 0.2.8 has no latest registration: it counts as registered `now`, so
    /// the upgrade never forgets the owner's phone because it first registered long ago.
    init(loaded: [PushDevice], at now: Date, keeping keep: String?) {
        let kept = loaded.filter { !$0.hasNoTokens }.map { device in
            guard device.lastRegisteredAt == nil else { return device }
            return device.timed(registeredAt: device.registeredAt, lastRegisteredAt: now,
                                lastCommandAt: device.lastCommandAt)
        }
        self = PushBook(devices: kept).evicting(keeping: [keep].compactMap { $0 })
    }

    /// `device` is that phone's tokens, already merged with the kept ones (`PushRegistrationMerge`);
    /// one with no tokens at all forgets the phone.
    /// Another install holding `device`'s alert token is the same phone reinstalled (APNs keeps a
    /// phone's alert token across installs): it goes, and its last command carries over. Any
    /// other token now registered by `device` leaves the phone that held it, so no phone hears
    /// twice. A phone registering again keeps its place, its first registration time and its last
    /// command: opening Hearth again does not make it "newer" than a phone that first registered
    /// after it. Over `maxDevices`, the phone seen least recently goes, never `keep` (the run's).
    func registering(_ device: PushDevice, keeping keep: String? = nil) -> PushBook {
        let before = self.device(device.deviceId)
        let reinstalled = reinstalls(of: device)
        let lastCommand = ([before].compactMap { $0 } + reinstalled).compactMap(\.lastCommandAt).max()
        let kept = device.timed(registeredAt: before?.registeredAt ?? device.registeredAt,
                                lastRegisteredAt: device.registeredAt, lastCommandAt: lastCommand)
        let gone = Set(reinstalled.map(\.deviceId))
        let next = devices.filter { !gone.contains($0.deviceId) }.compactMap { other -> PushDevice? in
            if other.deviceId == device.deviceId { return device.hasNoTokens ? nil : kept }
            let cleared = device.tokens.reduce(other) { $0.dropping($1) }
            return cleared.hasNoTokens ? nil : cleared
        }
        let added = next.contains { $0.deviceId == device.deviceId } || device.hasNoTokens ? next : next + [kept]
        return PushBook(devices: added).evicting(keeping: [keep, device.deviceId].compactMap { $0 })
    }

    /// The other installs holding `device`'s alert token: the same phone, reinstalled.
    func reinstalls(of device: PushDevice) -> [PushDevice] {
        guard let alert = device.alertToken else { return [] }
        return devices.filter { $0.deviceId != device.deviceId && $0.alertToken == alert }
    }

    /// The book once another account's phone holds `tokens`, `alert` its alert token (QA-48): the
    /// phone with that alert token is that same phone, so it goes whole; any other phone only
    /// loses the tokens named, and stays unless none is left.
    func releasing(_ tokens: [String], alert: String?) -> (book: PushBook, gone: [PushDevice]) {
        let kept = devices.compactMap { device -> PushDevice? in
            if let alert, device.alertToken == alert { return nil }
            let cleared = tokens.reduce(device) { $0.dropping($1) }
            return cleared.hasNoTokens ? nil : cleared
        }
        let keptIds = Set(kept.map(\.deviceId))
        return (PushBook(devices: kept), devices.filter { !keptIds.contains($0.deviceId) })
    }

    /// The book with `deviceId`'s last command at `now`; unchanged for a phone not registered.
    func commanded(by deviceId: String, at now: Date) -> PushBook {
        PushBook(devices: devices.map { device in
            guard device.deviceId == deviceId else { return device }
            return device.timed(registeredAt: device.registeredAt, lastRegisteredAt: device.lastRegisteredAt,
                                lastCommandAt: now)
        })
    }

    /// The book with no time after `now`, without the phones silent for `staleAfter` (never
    /// `keep`, the run's phone; with every phone silent, the one seen last stays), and those phones.
    func pruning(at now: Date, keeping keep: String?) -> (book: PushBook, gone: [PushDevice]) {
        let clamped = devices.map { $0.clamped(to: now) }
        let fresh = clamped.filter { $0.deviceId == keep || now.timeIntervalSince($0.lastSeenAt) <= Self.staleAfter }
        let kept = fresh.isEmpty ? clamped.max { $0.lastSeenAt < $1.lastSeenAt }.map { [$0] } ?? [] : fresh
        let keptIds = Set(kept.map(\.deviceId))
        return (PushBook(devices: kept), clamped.filter { !keptIds.contains($0.deviceId) })
    }

    /// The book within `maxDevices`: the phones seen least recently go first, never one of `keep`.
    func evicting(keeping keep: [String]) -> PushBook {
        let excess = devices.count - Self.maxDevices
        guard excess > 0 else { return self }
        let candidates = devices.filter { !keep.contains($0.deviceId) }.sorted { $0.lastSeenAt < $1.lastSeenAt }
        let dropped = Set(candidates.prefix(excess).map(\.deviceId))
        return PushBook(devices: devices.filter { !dropped.contains($0.deviceId) })
    }

    func device(_ id: String?) -> PushDevice? {
        guard let id else { return nil }
        return devices.first { $0.deviceId == id }
    }

    /// The phone that first registered last.
    var newest: PushDevice? { devices.last }

    /// Where a run started off the phone (the dashboard, Auto) is told: the phone that last sent a
    /// brain command, else the one that first registered last. A snapshot read names no install
    /// (`?client=iphone` only), so it never chooses.
    var offPhoneTarget: PushDevice? { latestCommander ?? newest }

    /// The phone that sent a brain command last, if any did.
    var latestCommander: PushDevice? {
        let commanded = devices.compactMap { device in device.lastCommandAt.map { (device, $0) } }
        return commanded.max { $0.1 < $1.1 }?.0
    }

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

/// What the snapshot says about pushes: whether the APNs key is set, how many phones registered,
/// and the phone the pushes go to.
public struct PushStatus: Sendable, Equatable {
    public let configured: Bool
    public let devices: Int
    /// The run's phone during a run, else where a run started off the phone would go; nil with none.
    public let target: PushTarget?

    public init(configured: Bool, devices: Int, target: PushTarget? = nil) {
        self.configured = configured
        self.devices = devices
        self.target = target
    }
}

/// The snapshot's `push.target`: the phone by the last 4 of its install id only, never a token,
/// and when it last registered or sent a command.
public struct PushTarget: Sendable, Equatable {
    public let deviceId: String
    public let lastSeenAt: Date

    public init(deviceId: String, lastSeenAt: Date) {
        self.deviceId = deviceId
        self.lastSeenAt = lastSeenAt
    }

    init(_ device: PushDevice) {
        self.init(deviceId: PushDevice.shortId(device.deviceId), lastSeenAt: device.lastSeenAt)
    }
}
