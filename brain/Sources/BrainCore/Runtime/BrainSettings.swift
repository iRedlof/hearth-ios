import Foundation
import HearthCore

/// Which alerts the owner wants: HearthCore's `CpAlertPrefs` fields, kept by the brain (ruling Q2:
/// `CpAlertPrefs` is not Codable and HearthCore is not changed for it). A key a file does not have
/// reads as on, HearthCore's default.
public struct BrainAlertPrefs: Codable, Sendable, Equatable {
    public var offer: Bool
    public var accepted: Bool
    public var snoozed: Bool
    public var second: Bool
    public var move: Bool

    public init(_ prefs: CpAlertPrefs = CpAlertPrefs()) {
        offer = prefs.offer
        accepted = prefs.accepted
        snoozed = prefs.snoozed
        second = prefs.second
        move = prefs.move
    }

    /// Whether the owner gets any alert at all (the run-moved notice is not sent with all off).
    var anyOn: Bool { offer || accepted || snoozed || second || move }

    /// The prefs as HearthCore's rules (`cpAlertAllowed`) take them.
    public var cpPrefs: CpAlertPrefs {
        CpAlertPrefs(offer: offer, accepted: accepted, snoozed: snoozed, second: second, move: move)
    }

    private enum CodingKeys: String, CodingKey { case offer, accepted, snoozed, second, move }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = CpAlertPrefs()
        offer = try c.decodeIfPresent(Bool.self, forKey: .offer) ?? defaults.offer
        accepted = try c.decodeIfPresent(Bool.self, forKey: .accepted) ?? defaults.accepted
        snoozed = try c.decodeIfPresent(Bool.self, forKey: .snoozed) ?? defaults.snoozed
        second = try c.decodeIfPresent(Bool.self, forKey: .second) ?? defaults.second
        move = try c.decodeIfPresent(Bool.self, forKey: .move) ?? defaults.move
    }
}

/// The owner's settings, in `/data/settings.json` (0600, kept in backups).
///
/// Fail-safe by construction:
/// - `watchOnly` defaults to on, and a file without the key reads as on;
/// - a file that is not wholly valid (any key of the wrong type, an unknown older version) is
///   damaged, and a damaged, unreadable or newer file means the defaults, so watch-only on: it is
///   never half-trusted (`AccountRuntime.loadSettingsAndRun`);
/// - an accept mode this build does not know reads as the iOS default (`CpAcceptMode(stored:)`).
public struct BrainSettings: Codable, Sendable, Equatable {
    static let currentVersion = 1

    /// While on, the brain never acts on ChargePoint (Global Constraints: on by default).
    public var watchOnly: Bool
    /// Where `join` waits; nil until the owner picks one on the dashboard.
    public var location: CpLocation?
    /// When Auto accepts an offer (ruling P1: the iOS default, Right away).
    public var acceptMode: CpAcceptMode
    public var alerts: BrainAlertPrefs
    /// The saved location's chargers a join leaves out and Auto never accepts (0.3.6); a file
    /// without the key excludes none.
    public var excludedChargers: [Int64] = []
    /// "Avoid shared chargers" (0.3.9): a join also leaves out the site's shared chargers, less
    /// `includeShared`, and Auto never accepts an offer for one (`SharedChargersPolicy`). Off in a
    /// file without the key.
    public var avoidShared = false
    /// Shared chargers the owner switched back on (0.3.9), sorted; none in a file without the key.
    public var includeShared: [Int64] = []
    /// "Full speed only" under Accept offers (0.3.9): Auto snoozes an offer on a shared charger whose
    /// other port is in use while snoozes are left. Off in a file without the key.
    public var fullSpeedOnly = false

    public init(watchOnly: Bool = true, location: CpLocation? = nil,
                acceptMode: CpAcceptMode = .iosDefault, alerts: BrainAlertPrefs = BrainAlertPrefs()) {
        self.watchOnly = watchOnly
        self.location = location
        self.acceptMode = acceptMode
        self.alerts = alerts
    }

    private enum CodingKeys: String, CodingKey {
        case version, watchOnly, location, acceptMode, alerts, excludedChargers, avoidShared, includeShared, fullSpeedOnly
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try KeptFileVersion.check(c.decode(Int.self, forKey: .version), current: Self.currentVersion)
        let defaults = BrainSettings()
        watchOnly = try c.decodeIfPresent(Bool.self, forKey: .watchOnly) ?? defaults.watchOnly
        location = try c.decodeIfPresent(CpLocation.self, forKey: .location)
        acceptMode = CpAcceptMode(stored: try c.decodeIfPresent(String.self, forKey: .acceptMode))
        alerts = try c.decodeIfPresent(BrainAlertPrefs.self, forKey: .alerts) ?? defaults.alerts
        excludedChargers = try c.decodeIfPresent([Int64].self, forKey: .excludedChargers) ?? []
        avoidShared = try c.decodeIfPresent(Bool.self, forKey: .avoidShared) ?? false
        includeShared = try c.decodeIfPresent([Int64].self, forKey: .includeShared) ?? []
        fullSpeedOnly = try c.decodeIfPresent(Bool.self, forKey: .fullSpeedOnly) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .version)
        try c.encode(watchOnly, forKey: .watchOnly)
        try c.encodeExplicitly(location, forKey: .location)
        try c.encode(acceptMode.rawValue, forKey: .acceptMode)
        try c.encode(alerts, forKey: .alerts)
        try c.encode(excludedChargers, forKey: .excludedChargers)
        try c.encode(avoidShared, forKey: .avoidShared)
        try c.encode(includeShared, forKey: .includeShared)
        try c.encode(fullSpeedOnly, forKey: .fullSpeedOnly)
    }
}

/// Why a kept file (settings.json, run.json) was refused while decoding. Names no contents.
struct KeptFileError: Error, CustomStringConvertible {
    let description: String
}

/// A kept file a newer brain wrote (this one was downgraded).
struct KeptFileNewer: Error {
    let version: Int
}

enum KeptFileVersion {
    /// A newer version is not read (an older build must not guess at it) and not damaged either:
    /// it is left in place. Any other version is damaged.
    static func check(_ version: Int, current: Int) throws {
        if version > current { throw KeptFileNewer(version: version) }
        guard version == current else { throw KeptFileError(description: "unknown version \(version)") }
    }
}
